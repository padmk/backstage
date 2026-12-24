#!/usr/bin/env python3
"""Starts, reads and quits the real apps of this Mac through Backstage and says for which of them that fails.

usage: python3 bench/apps/survey.py [app …] [--out FILE]
It changes nothing in them and keeps only counts, never what a window says. An app that runs already is only read and
left as it is. It stops at the first real input, like trial.py.
"""
import argparse, json, pathlib, re, subprocess, tempfile, time, types

from trial import COMMAND, HERE, UserIsBack, Witness

# One or more of every kind: AppKit, SwiftUI, Catalyst, WebKit, Qt, Electron, and views that are only drawn.
# Left out: what starts the camera, a call or a system change, and apps whose start alone does something for the user.
APPS = """Activity Monitor;App Store;Audio MIDI Setup;Automator;Books;Calculator;Calendar;Chess;Clock;ColorSync Utility;Console;Contacts;Dictionary;
Digital Color Meter;Disk Utility;Font Book;Freeform;Grapher;Home;Image Capture;Maps;Music;News;Notes;Photos;Podcasts;Preview;Print Center;
QuickTime Player;Reminders;Safari;Script Editor;Shortcuts;Stickies;Stocks;System Information;System Settings;TV;Terminal;TextEdit;Tips;VoiceMemos;
Weather;Finder""".replace("\n", "").split(";")
# Backstage must refuse these before it touches them.
REFUSED = ["Passwords", "Keychain Access", "1Password", "Electrum", "Yubico Authenticator"]


# Asked before every call whether anybody is at the Mac.
require_nobody = None


def call(tool, arguments, timeout=60):
    require_nobody()
    began = time.time()
    try:
        done = subprocess.run([COMMAND, "call", tool, json.dumps(arguments), "--session", "survey"], capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return {"ok": False, "out": "", "error": "no answer", "seconds": timeout}
    # Only the code: a message can hold what a window says.
    return {"ok": done.returncode == 0, "out": done.stdout, "error": done.stderr.split(":")[0].strip()[:60], "seconds": round(time.time() - began, 2)}


def is_running(app):
    out = call("list_apps", {"app": app})["out"]
    return json.loads(out)["app"]["running"] if out else None


def look(app):
    row = {"app": app}
    was_running = is_running(app)
    if was_running is None:
        return row | {"skipped": "not installed"}
    row["was_running"] = was_running
    if not was_running:
        started = call("launch_app", {"app": app})
        row["start"] = {"ok": started["ok"], "seconds": started["seconds"], "error": started["error"]}
        if not started["ok"]:
            return row
        row["hidden"] = json.loads(started["out"]).get("hidden")
        # Somebody else started it meanwhile, so it stays.
        was_running = row["was_running"] = "already_running" in started["out"]
        time.sleep(1)
    window = call("get_window_state", {"app": app, "full": True})
    lines = [line for line in window["out"].splitlines() if re.match(r"\s*\d+ ", line)]
    row["read"] = {"ok": window["ok"], "seconds": window["seconds"], "error": window["error"], "elements": len(lines), "characters": len(window["out"]),
                   "partial": "partial" in window["out"][-200:].lower(), "nameless_buttons": sum(bool(re.match(r"\s*\d+ Button(\(\w+\))? \[", line)) for line in lines)}
    card = call("describe_app", {"app": app})
    row["menus"] = {"ok": card["ok"], "seconds": card["seconds"], "error": card["error"], "commands": card["out"].count(";") + card["out"].count("\n  ")}
    require_nobody()
    with tempfile.NamedTemporaryFile(suffix=".png") as picture:
        shot = subprocess.run([COMMAND, "call", "screenshot", json.dumps({"app": app, "text": True}), "--out", picture.name, "--session", "survey"], capture_output=True, text=True)
        row["picture"] = {"ok": shot.returncode == 0, "error": shot.stderr.split(":")[0].strip()[:60], "lines": shot.stdout.count("confidence")}
    if not was_running:
        ended = call("close", {"app": app, "quit": True})
        until = time.time() + 5
        while (running := is_running(app)) is not False and time.time() < until:
            time.sleep(0.2)
        row["quit"] = {"ok": ended["ok"] and running is False, "error": ended["error"] or "" if running is False else "still running, or not told"}
    return row


def main():
    global require_nobody
    parser = argparse.ArgumentParser()
    parser.add_argument("apps", nargs="*")
    parser.add_argument("--out", type=pathlib.Path)
    args = parser.parse_args()
    rows = []
    build = HERE.parent.parent / ".build"
    build.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="survey-", dir=build) as folder:
        witness = Witness(pathlib.Path(folder))
        require_nobody = witness.require_nobody
        try:
            if not args.apps:
                for app in REFUSED:
                    answers = [call(tool, {"app": app})["error"] for tool in ("get_window_state", "launch_app", "screenshot")]
                    print(f'{app:22} {"pass" if all(x in ("not_allowed", "app_not_found") for x in answers) else "FAIL"} {answers}', flush=True)
            for app in args.apps or APPS:
                began = time.time()
                row = look(app)
                time.sleep(0.3)
                row["incidents"] = witness.since(began, types.SimpleNamespace(title=app))
                rows.append(row)
                parts = [f'{key} {"ok" if row[key]["ok"] else "FAIL " + row[key]["error"]} {row[key].get("seconds", "")}'.strip() for key in ("start", "read", "menus", "picture", "quit") if key in row]
                counts = f'{row["read"]["elements"]} elements, {row["picture"]["lines"]} lines seen, {row["menus"]["commands"]} commands' if "read" in row else row.get("skipped", "")
                print(f'{app:22} {" | ".join(parts)} | {counts}' + "".join(f"\n{'':23}seen: {x}" for x in row["incidents"][:4]), flush=True)
                witness.require_nobody()
        except UserIsBack:
            print("stopped: somebody is using this Mac")
        finally:
            witness.process.terminate()
    if args.out:
        args.out.write_text(json.dumps(rows, indent=1))


if __name__ == "__main__":
    main()
