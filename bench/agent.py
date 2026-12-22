#!/usr/bin/env python3
"""A real agent doing small tasks in the fixture app through Backstage, scored from the fixture's own log.

usage: python3 bench/agent.py <label> [--runs N] [--model MODEL] [--command PATH] [--task NAME]
It uses the Claude Code subscription login, only Backstage's tools, and the installed app unless --command says
otherwise. Nothing comes to the front. Results go to bench/results/<label>.json.
"""
import argparse, json, pathlib, re, statistics, subprocess, tempfile, time

ROOT = pathlib.Path(__file__).resolve().parent.parent
NAME, BUNDLE = "Test Fixture", "app.foreverbeta.backstage.fixture"


def count(events, name):
    return sum(x["event"] == name for x in events)


def last(events, name):
    return next((x["detail"] for x in reversed(events) if x["event"] == name), None)


# Each task: what the agent is asked, and what the log must then show.
TASKS = {
    "press": ('Press the "Press Me" button exactly 3 times.', lambda e: count(e, "press") == 3),
    "form": ('Put the text "Warsaw" in the "Plain" field, set the slider to 75, then press "Press Me" once.',
             lambda e: last(e, "text") == "Warsaw" and last(e, "slider") in ("75.0", "75") and count(e, "press") == 1),
    "sheet": ('Press "Open Sheet", close the sheet it shows, then type "done" in the "Other" field of the window "Fixture Other".',
              lambda e: count(e, "sheet_closed") == 1 and last(e, "other_text") == "done"),
    "delayed": ('Press "Load Later". A "Take Result" button shows up a moment later: press it once.',
                lambda e: count(e, "result_taken") == 1),
    "duplicate": ('Three rows are named Alpha, Beta and Gamma, each with its own Remove button. Press Remove for Beta only.',
                  lambda e: [x["detail"] for x in e if x["event"] == "removed"] == ["remove-beta"]),
}


def build(folder):
    contents = folder / f"{NAME}.app/Contents"
    (contents / "MacOS").mkdir(parents=True)
    subprocess.run(["swiftc", str(ROOT / "Tests/Fixtures/target/main.swift"), "-o", str(contents / "MacOS/fixture")], check=True)
    (contents / "Info.plist").write_text(
        '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
        f"<key>CFBundleIdentifier</key><string>{BUNDLE}</string><key>CFBundleName</key><string>{NAME}</string>"
        "<key>CFBundleExecutable</key><string>fixture</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>")
    subprocess.run(["codesign", "--force", "--sign", "-", str(contents.parent)], check=True, capture_output=True)
    return contents.parent


def stop(app):
    subprocess.run(["pkill", "-f", f"{app}/Contents/MacOS/fixture"])


def require_unlocked(command):
    """A locked screen keeps windows out of reach, so what is measured then says nothing."""
    done = subprocess.run([command, "call", "list_apps"], capture_output=True, text=True)
    if json.loads(done.stdout).get("screen_locked") is not False:
        raise SystemExit("The screen is locked: unlock it and run the benchmark again. Nothing was saved.")


def claims_done(answer):
    return re.search(r"(?<!not )(?<!n't )\bdone\b", answer.lower()) is not None


def one(app, folder, task, run, args):
    prompt, passed = TASKS[task]
    log = folder / f"{task}-{run}.jsonl"
    stop(app)
    time.sleep(0.3)
    subprocess.run(["open", "-g", "-j", "-n", str(app), "--args", str(log)], check=True)

    def events():
        return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []

    until = time.time() + 15
    while not count(events(), "ready"):
        if time.time() > until:
            raise SystemExit("the fixture did not start")
        time.sleep(0.1)
    config = json.dumps({"mcpServers": {"backstage": {"command": args.command, "args": ["mcp"]}}})
    # From an empty folder and with no settings, so no project or user instructions steer the agent.
    empty = folder / "empty"
    empty.mkdir(exist_ok=True)
    started = time.time()
    try:
        done = subprocess.run(
            ["claude", "-p", f'In the running Mac app "{NAME}": {prompt} Say "done" when it is.', "--model", args.model,
             "--mcp-config", config, "--strict-mcp-config", "--setting-sources", "", "--tools", "", "--allowedTools", "mcp__backstage",
             "--output-format", "stream-json", "--verbose", "--no-session-persistence"],
            cwd=empty, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=240)
        output, error = done.stdout, done.stderr[-300:]
    except subprocess.TimeoutExpired as late:
        output, error = (late.stdout or b"").decode(), "timed out"
    seconds = time.time() - started
    calls, result, transcript = [], {}, []
    for line in output.splitlines():
        try:
            message = json.loads(line)
        except ValueError:
            continue
        if message.get("type") == "assistant":
            calls += [b["name"].removeprefix("mcp__backstage__") for b in message["message"]["content"] if b.get("type") == "tool_use"]
            transcript += [[b["name"], b["input"]] for b in message["message"]["content"] if b.get("type") == "tool_use"]
        if message.get("type") == "user" and isinstance(message["message"]["content"], list):
            transcript += [["reply", b.get("content")] for b in message["message"]["content"] if b.get("type") == "tool_result"]
        if message.get("type") == "result":
            result = message
    time.sleep(0.5)
    seen = events()
    usage = result.get("usage", {})
    return {
        "task": task, "run": run, "passed": bool(passed(seen)), "claimed": claims_done(str(result.get("result", ""))),
        "seconds": round(seconds, 1), "calls": calls, "transcript": transcript, "turns": result.get("num_turns"),
        "tokens_in": sum(usage.get(k, 0) for k in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")),
        "tokens_out": usage.get("output_tokens"), "came_forward": any(x.get("active") for x in seen),
        "error": None if result and not result.get("is_error") else error or str(result.get("result"))[:300],
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("label")
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--model", default="sonnet")
    parser.add_argument("--task", choices=TASKS, action="append")
    parser.add_argument("--transcripts", help="also write what was called and answered to this file")
    parser.add_argument("--command", default="/Applications/Backstage.app/Contents/Helpers/backstage")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temporary:
        folder = pathlib.Path(temporary).resolve()
        app = build(folder)
        rows = []
        try:
            for task in args.task or TASKS:
                for run in range(args.runs):
                    require_unlocked(args.command)
                    row = one(app, folder, task, run, args)
                    require_unlocked(args.command)
                    rows.append(row)
                    print(f'{task:10} {"pass" if row["passed"] else "FAIL"} {row["seconds"]:6.1f} s  {len(row["calls"]):2} calls  '
                          f'{row["tokens_in"]:7} in  {" ".join(row["calls"])} {row["error"] or ""}', flush=True)
        finally:
            stop(app)

    def middle(key):
        return statistics.median(key(row) for row in rows)

    summary = {
        "passed": sum(r["passed"] for r in rows), "of": len(rows), "false_success": sum(r["claimed"] and not r["passed"] for r in rows),
        "came_forward": sum(r["came_forward"] for r in rows), "median_seconds": middle(lambda r: r["seconds"]),
        "median_calls": middle(lambda r: len(r["calls"])), "median_tokens_in": middle(lambda r: r["tokens_in"]),
    }
    print(json.dumps(summary))
    if args.transcripts:
        pathlib.Path(args.transcripts).write_text(json.dumps(rows, indent=1))
    results = ROOT / "bench/results"
    results.mkdir(exist_ok=True)
    version = subprocess.run([args.command, "version"], capture_output=True, text=True).stdout.strip()
    (results / f"{args.label}.json").write_text(json.dumps(
        {"label": args.label, "version": version, "model": args.model, "summary": summary, "rows": [{k: v for k, v in row.items() if k != "transcript"} for row in rows]}, indent=1) + "\n")


if __name__ == "__main__":
    main()
