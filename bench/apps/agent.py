#!/usr/bin/env python3
"""A real agent doing everyday tasks in real apps through the installed Backstage, scored by logs, files and macOS, never by its words.

usage: python3 bench/apps/agent.py <label> [--runs N] [--model MODEL] [--task NAME] [--runtimes FOLDER] [--out FILE]
Compare two builds by installing one after the other. It uses the Claude Code login and its quota. A task whose app is open already
is skipped, since that app is the user's.
"""
import argparse, json, pathlib, statistics, subprocess, tempfile, time

import trial

FORM = 'put "Warsaw" into the field Plain, choose Blue in the list Colour, tick Agree, set the slider Volume to 70, then press "Press Me" once'
LETTER = "Dear Anna,\nthe parcel came today.\nThank you!"


def form(app):
    last = {x["event"]: x["detail"] for x in app.entries()}
    return (last.get("plain"), last.get("colour"), last.get("agree"), last.get("volume"), app.events("press", ever=True)) == ("Warsaw", "Blue", "true", "70", ["1"])


# Apps made for the trials, of three kinds, and what their log must show.
MADE = {
    "web form": ("chrome", f"On the page that is open, {FORM}.", form),
    "web list": ("chrome", "On the page that is open, a small list holds Row 1 to Row 60. Click Row 47 in it.", lambda app: app.events("row", ever=True) == ["47"]),
    "web notes": ("chrome", f"On the page that is open, replace the text of the field Notes with these three lines:\n{LETTER}",
                  lambda app: (app.events("notes", ever=True) or [""])[-1] == LETTER),
    "electron form": ("electron", f"In its window, {FORM}.", form),
    "native form": ("native", f"In its window, {FORM}.", form),
}


def text_of(path):
    return subprocess.run(["textutil", "-convert", "txt", "-stdout", str(path)], capture_output=True, text=True).stdout.strip() if path.exists() else ""


# Apps of macOS: the name of the process, what is asked, and what must be true then. `place` is a folder of the run.
APPLE = {
    "document": ("TextEdit", 'In TextEdit, make a new document with the text "Milk, bread and 6 eggs" and save it as Shopping in the folder {place}. Leave TextEdit open.',
                 lambda place, answer: any(text_of(x) == "Milk, bread and 6 eggs" for x in place.glob("Shopping*"))),
    "about this Mac": ("System Settings", "Look in System Settings, under General > About, what the serial number of this Mac is, and tell me only its last three characters.",
                       lambda place, answer: serial()[-3:] in answer),
}


def serial():
    listed = subprocess.run(["ioreg", "-c", "IOPlatformExpertDevice", "-d", "2"], capture_output=True, text=True).stdout
    return next(line.split('"')[3] for line in listed.splitlines() if "IOPlatformSerialNumber" in line)


def running(process):
    return [int(x) for x in subprocess.run(["pgrep", "-x", process], capture_output=True, text=True).stdout.split()]


def quit_app(pid):
    """Asks this one process to quit, as its menu does, so nothing unsaved is lost; not while the user has it in front."""
    script = f'''ObjC.import("AppKit")
    const app = $.NSRunningApplication.runningApplicationWithProcessIdentifier({pid})
    if (!app.isNil() && !app.active) app.terminate'''
    subprocess.run(["osascript", "-l", "JavaScript", "-e", script], capture_output=True, timeout=20)
    until = time.time() + 5
    while subprocess.run(["ps", "-p", str(pid)], capture_output=True).returncode == 0:
        if time.time() > until:
            print(f"    process {pid} stays open, in front or with something unsaved: look at it and quit it", flush=True)
            return
        time.sleep(0.1)


def ask(prompt, args, folder):
    config = json.dumps({"mcpServers": {"backstage": {"command": trial.COMMAND, "args": ["mcp"]}}})
    # From an empty folder and with no settings, so no project or user instructions steer the agent.
    empty = folder / "empty"
    empty.mkdir(exist_ok=True)
    began = time.time()
    try:
        output = subprocess.run(
            ["claude", "-p", prompt, "--model", args.model, "--mcp-config", config, "--strict-mcp-config", "--setting-sources", "", "--tools", "",
             "--allowedTools", "mcp__backstage", "--output-format", "stream-json", "--verbose", "--no-session-persistence"],
            cwd=empty, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=180).stdout
    except subprocess.TimeoutExpired as late:
        output = (late.stdout or b"").decode()
    calls, result = [], {}
    for line in output.splitlines():
        message = json.loads(line) if line.startswith("{") and line.endswith("}") else {}
        if message.get("type") == "assistant":
            calls += [x["name"].removeprefix("mcp__backstage__") for x in message["message"]["content"] if x.get("type") == "tool_use"]
        if message.get("type") == "result":
            result = message
    usage = result.get("usage", {})
    return {"seconds": round(time.time() - began, 1), "calls": calls, "answer": str(result.get("result", "did not end")),
            "tokens_in": sum(usage.get(x, 0) for x in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"))}


def made(task, folder, args):
    kind, prompt, passed = MADE[task]
    app = trial.App(kind, folder, args.runtimes)
    client = trial.trial_mcp.Client(trial.COMMAND)
    try:
        started = app.start(lambda tool, fields=None: client.call(tool, {"app": app.name, **(fields or {})}, folder / "picture.png"))
        # Without its own app the agent would work in whatever else has that bundle id.
        if started["status"] or not app.events("ready", ever=True):
            raise SystemExit(f"{task}: the app for the trial did not start: {started}")
        row = ask(f"In the running Mac app with the bundle id or pid {app.name}: {prompt} Say done when it is.", args, folder)
        time.sleep(1)
        return row | {"passed": passed(app)}, app.title
    finally:
        client.close()
        app.stop()


def apple(task, folder, args):
    process, prompt, passed = APPLE[task]
    if running(process):
        return None, process
    place = folder / "place"
    place.mkdir()
    # Started here, so the process to end is known to be the trial's and never one the user opened meanwhile.
    client = trial.trial_mcp.Client(trial.COMMAND)
    try:
        started = client.call("launch_app", {"app": process}, folder / "picture.png")
    finally:
        client.close()
    if started["status"]:
        raise SystemExit(f"{task}: {process} did not start: {started['error']}")
    reply = json.loads(started["out"].splitlines()[0])
    if "already_running" in reply:
        return None, process
    try:
        row = ask(prompt.format(place=place), args, folder)
        time.sleep(1)
        return row | {"passed": passed(place, row["answer"])}, process
    finally:
        quit_app(reply["pid"])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("label")
    parser.add_argument("--runs", type=int, default=2)
    parser.add_argument("--model", default="sonnet")
    parser.add_argument("--task", choices=[*MADE, *APPLE], action="append")
    parser.add_argument("--runtimes", type=pathlib.Path)
    parser.add_argument("--out", type=pathlib.Path)
    args = parser.parse_args()
    rows, build = [], trial.HERE.parent.parent / ".build"
    build.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="agent-", dir=build) as temporary:
        root = pathlib.Path(temporary).resolve()
        witness = trial.Witness(root)
        try:
            for task in args.task or [*MADE, *APPLE]:
                for run in range(args.runs):
                    folder = root / f"{task}-{run}".replace(" ", "-")
                    folder.mkdir()
                    # The browser is started by the witness beside the trial's folder.
                    (folder / "witness").symlink_to(root / "witness")
                    began = time.time()
                    row, title = (made if task in MADE else apple)(task, folder, args)
                    if row is None:
                        print(f"{task:16} skipped: {title} is open already", flush=True)
                        break
                    with witness.condition:
                        shown = [x for x in witness.seen if x["at"] >= began and title in (x.get("owner"), x.get("app"))]
                    row |= {"task": task, "run": run, "shown": [{k: v for k, v in x.items() if k != "at"} for x in shown]}
                    rows.append(row)
                    print(f'{task:16} {"pass" if row["passed"] else "FAIL"} {row["seconds"]:6.1f} s {len(row["calls"]):3} calls {row["tokens_in"]:8} in, shown {len(shown)}'
                          + ("" if row["passed"] else f'\n    {row["answer"][:300]}'), flush=True)
        finally:
            witness.process.terminate()
    version = subprocess.run([trial.COMMAND, "version"], capture_output=True, text=True).stdout.strip()
    summary = {"label": args.label, "version": version, "model": args.model, "passed": sum(x["passed"] for x in rows), "of": len(rows),
               "median_seconds": statistics.median(x["seconds"] for x in rows), "median_calls": statistics.median(len(x["calls"]) for x in rows),
               "median_tokens_in": statistics.median(x["tokens_in"] for x in rows), "shown": sum(len(x["shown"]) for x in rows)}
    print(json.dumps(summary))
    if args.out:
        args.out.write_text(json.dumps(summary | {"rows": rows}, indent=1, ensure_ascii=False) + "\n")


if __name__ == "__main__":
    main()
