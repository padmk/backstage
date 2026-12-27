#!/usr/bin/env python3
"""Every tool against apps of every kind, checked by what the apps log and by an independent watch over the screen.

usage: python3 bench/apps/trial.py native|webkit|electron|chrome|qt ... [--only WORD] [--out FILE] [--verbose]
It needs an unlocked Mac, which somebody may be using: what they do themselves is told apart from what an agent's work
does. Only a full screen trial stops at real input. electron and qt take the runtimes from --runtimes, a folder with electron/node_modules/electron and qt/.venv.
"""
import argparse, http.server, json, os, pathlib, plistlib, shutil, signal, subprocess, sys, tempfile, threading, time

import trial_build, trial_mcp

HERE = pathlib.Path(__file__).resolve().parent
REGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
COMMAND = "/Applications/Backstage.app/Contents/Helpers/backstage"
ID = "app.foreverbeta.backstage.trial"


# The number of the run ends each bundle id: macOS keeps an older copy with the same id in mind and may start that one.


class UserIsBack(Exception):
    pass


# How long what the app logs may take. A page of a busy Chrome in the background sends its lines seconds late.
LOG_SECONDS = 4


class Witness:
    """The screen watch, as the incidents since a moment."""

    def __init__(self, folder):
        binary = folder / "witness"
        trial_build.swift("witness.swift", binary)
        self.binary = binary
        self.process = subprocess.Popen([str(binary)], stdout=subprocess.PIPE, text=True)
        self.seen, self.used = [], []
        self.condition = threading.Condition()
        self.sample, self.changed = 0, 0
        # Input before this moment stops nothing. Once somebody is back at the Mac after it, it stays theirs.
        self.guarded, self.is_back = 0, False
        # When calls ran that post keys, clicks or the wheel, which count as input like those of a person.
        self.posting = []
        threading.Thread(target=self.follow, daemon=True).start()
        try:
            self.settle(0, 0)
        except BaseException:
            self.process.terminate()
            raise

    def follow(self):
        for line in self.process.stdout:
            entry = json.loads(line)
            with self.condition:
                if entry["event"] == "samples":
                    self.sample, self.changed = entry["at"], entry["changed"]
                    self.condition.notify()
                elif entry["event"] == "user":
                    self.used.append(entry["at"])
                elif entry["event"] != "watching":
                    self.seen.append(entry)

    def settle(self, earliest, latest):
        """Through a fresh sample, allowing a window or focus change 250 ms to settle."""
        now = time.time()
        def caught_up():
            return self.sample >= max(now, min(latest, max(earliest, self.changed + 0.25)))
        with self.condition:
            if not self.condition.wait_for(caught_up, timeout=5):
                raise RuntimeError("The screen witness stopped sampling.")

    def order(self):
        """The app in front and the user's windows, front to back."""
        return json.loads(subprocess.run([str(self.binary), "order"], capture_output=True, text=True, check=True, timeout=5).stdout)

    def windows(self, app):
        """The app's windows: their number and size, whether each shows, how much of it is free to see and whether it is alone on its display."""
        return self.look(app)["all"]

    def look(self, app):
        pids = app.processes(only_app=True)
        if not pids:
            return {"all": [], "hidden": False}
        return json.loads(subprocess.run([str(self.binary), "windows", str(pids[0])], capture_output=True, text=True, check=True, timeout=5).stdout)

    def shows(self, app):
        return any(x["number"] == app.number and x["shows"] for x in self.windows(app))

    def since(self, moment, app):
        with self.condition:
            seen, inputs = [x for x in self.seen if x["at"] >= moment], self.by_the_user()
        return [{k: v for k, v in x.items() if k != "at"} | {"after": round(x["at"] - moment, 2)} for x in seen if not self.is_the_users(x, app, inputs)]

    def require_nobody(self):
        """Stops what needs the Mac for itself at real input since `guarded`. While a call posts some, and right after, only the pointer tells."""
        if self.is_back:
            raise UserIsBack("seen before")
        if self.process.poll() is not None:
            raise RuntimeError("The screen witness exited.")
        with self.condition:
            moved = any(x["event"] == "pointer" and x["at"] >= self.guarded for x in self.seen)
        self.is_back = moved or any(at >= self.guarded for at in self.by_the_user())
        if self.is_back:
            raise UserIsBack("the pointer moved" if moved else "a key, click or wheel")

    def by_the_user(self):
        """When there was input that no call posted."""
        return [at for at in self.used if not any(began <= at <= ended + 0.3 for began, ended in self.posting)]

    def is_the_users(self, entry, app, inputs):
        """Whether they did it themselves: the pointer moved with their hand on it, or another app than the trial's came up as they clicked."""
        if entry["event"] == "pointer":
            # macOS notes the time of input only about twice a second.
            return any(abs(entry["at"] - at) <= 1 for at in self.used)
        return app.title not in (entry.get("owner"), entry.get("app")) and any(-0.1 <= entry["at"] - at <= 1 for at in inputs)


class App:
    """One trial app: how it starts, what Backstage calls it and what it logged."""

    def __init__(self, kind, folder, runtimes):
        self.kind, self.folder, self.log = kind, folder / kind, folder / kind / "trial.jsonl"
        self.folder.mkdir()
        # How long the log was as the trial that runs now began.
        self.mark = 0
        self.title = {"chrome": "Google Chrome for Testing", "webkit": "Backstage WebKit Trial"}.get(kind, f"Backstage {kind.capitalize()} Trial")
        self.process, self.name, self.number = None, f"{ID}.{kind}{os.getpid()}", None
        getattr(self, "make_" + kind)(runtimes)

    def bundle(self, name, executable):
        contents = self.folder / f"{name}.app/Contents"
        (contents / "MacOS").mkdir(parents=True, exist_ok=True)
        info = {"CFBundleIdentifier": self.name, "CFBundleName": name, "CFBundleExecutable": executable, "CFBundlePackageType": "APPL", "NSHighResolutionCapable": True}
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        return contents

    def register(self, bundle):
        subprocess.run(["codesign", "--force", "--deep", "--sign", "-", str(bundle)], check=True, capture_output=True)
        subprocess.run([REGISTER, "-f", str(bundle)], check=True)
        self.path = bundle

    def make_native(self, _):
        contents = self.bundle("Backstage Native Trial", "trial")
        trial_build.swift("native.swift", contents / "MacOS/trial", "-swift-version", "6")
        self.register(contents.parent)

    def make_webkit(self, _):
        contents = self.bundle("Backstage WebKit Trial", "trial")
        (contents / "Resources").mkdir()
        shutil.copy(HERE / "page.html", contents / "Resources")
        trial_build.swift("webkit.swift", contents / "MacOS/trial", "-swift-version", "6")
        self.register(contents.parent)

    def make_electron(self, runtimes):
        bundle = self.folder / "Backstage Electron Trial.app"
        subprocess.run(["cp", "-Rc", str(runtimes / "electron/node_modules/electron/dist/Electron.app"), str(bundle)], check=True)
        inside = bundle / "Contents/Resources/app"
        shutil.copytree(HERE / "electron", inside)
        shutil.copy(HERE / "page.html", inside)
        # The log lies beside the app's code, inside the bundle.
        self.log = inside.parent / "trial.jsonl"
        info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        info.update(CFBundleIdentifier=self.name, CFBundleName="Backstage Electron Trial", CFBundleDisplayName="Backstage Electron Trial")
        (bundle / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        self.register(bundle)

    def make_qt(self, runtimes):
        contents = self.bundle("Backstage Qt Trial", "trial")
        script = contents / "MacOS/trial"
        script.write_text(f'#!/bin/sh\nexec "{runtimes}/qt/.venv/bin/python" "{HERE}/qt.py" "{self.log}"\n')
        script.chmod(0o755)
        self.register(contents.parent)

    def make_chrome(self, _):
        found = sorted(pathlib.Path.home().glob("Library/Caches/ms-playwright/chromium-*/chrome-mac-arm64/Google Chrome for Testing.app"))
        self.path, self.name = found[-1], "com.google.chrome.for.testing"
        self.serve()

    def serve(self):
        log = self.log

        class Page(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path == "/slow":
                    with open(log, "a") as file:
                        file.write(json.dumps({"event": "request", "detail": self.path}) + "\n")
                    time.sleep(3)
                    page = b"<title>Trial destination</title><p>Slow destination arrived</p><a href='/'>Back to the trial</a>"
                else:
                    page = (HERE / "page.html").read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.end_headers()
                self.wfile.write(page)

            def do_POST(self):
                entry = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                with open(log, "a") as file:
                    file.write(json.dumps(entry) + "\n")
                self.send_response(204)
                self.end_headers()

            def log_message(self, *_):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.address = f"http://127.0.0.1:{server.server_port}/"

    def start(self, call):
        if self.kind == "chrome":
            if self.running_chromes():
                raise SystemExit("Chrome for Testing runs already, for something else: end it first.")
            subprocess.run([str(self.folder.parent / "witness"), "launch", str(self.path), f"--user-data-dir={self.folder}/profile", "--use-mock-keychain", "--no-first-run",
                            "--no-default-browser-check", "--window-position=30,60", "--window-size=800,800", self.address], check=True, timeout=20)
            reply = call("set_window", {"state": "shown"})
        else:
            reply = call("launch_app")
            if "already_running" in reply["out"]:
                raise SystemExit(f"{self.name} runs already, from another trial: end it first.")
            if reply["status"]:
                return reply
        until = time.time() + 20
        while not self.events("ready") and time.time() < until:
            time.sleep(0.025)
        if self.kind == "chrome":
            # Never fall back to the shared bundle id if our browser disappeared during startup.
            own = self.processes(only_app=True)
            if len(own) != 1:
                return {"status": 1, "error": "Could not identify the trial browser"}
            self.name = str(own[0])
        return reply

    def running_chromes(self):
        listed = subprocess.run(["ps", "-axo", "command="], capture_output=True, text=True, check=True).stdout
        return [line for line in listed.splitlines() if line.startswith(f"{self.path}/Contents/MacOS/")]

    def stop(self):
        """Ends only the processes that run from the trial's own folder, or with its own profile, each checked by its number."""
        # The app itself first: one that loses its helpers crashes, and macOS then shows a dialog about it.
        for only_app in (True, False):
            pids = self.processes(only_app)
            if not pids:
                continue
            for pid in pids:
                try:
                    os.kill(pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
            until = time.time() + 5
            while self.processes(only_app) and time.time() < until:
                time.sleep(0.1)
        if self.kind != "chrome":
            subprocess.run([REGISTER, "-u", str(self.path)], capture_output=True)

    def processes(self, only_app=False):
        # Never by a word in the command line: "trial-hand" is in the "--field-trial-handle" of every Chromium app.
        listed = subprocess.run(["ps", "-axo", "pid=,command="], capture_output=True, text=True, check=True).stdout
        found = []
        for line in listed.splitlines():
            pid, _, command = line.strip().partition(" ")
            command = command.strip()
            own = command.startswith(f"{self.folder}/")
            if self.kind == "chrome":
                own = command.startswith(f"{self.path}/Contents/MacOS/") and f"--user-data-dir={self.folder}/profile" in command
            if self.kind == "qt":
                own = command.endswith(f"{HERE}/qt.py {self.log}")
            if own and not (only_app and " --type=" in command) and int(pid) != os.getpid():
                found.append(int(pid))
        return found

    def entries(self):
        # A check may race the last append. A truncated log cannot prove that nothing happened.
        data = self.log.read_bytes() if self.log.exists() else b""
        if data and not data.endswith(b"\n"):
            until = time.monotonic() + 0.5
            while not data.endswith(b"\n"):
                if time.monotonic() >= until:
                    raise RuntimeError(f"Incomplete trial log for {self.kind}")
                time.sleep(0.01)
                data = self.log.read_bytes()
        return [json.loads(line) for line in data.splitlines()]

    def events(self, name=None, ever=False):
        """What the app logged since the trial that runs now began, or ever."""
        return [x["detail"] for x in self.entries()[0 if ever else self.mark :] if name in (None, x["event"])]

    def last_before(self, name):
        return next((x["detail"] for x in reversed(self.entries()[: self.mark]) if x["event"] == name), None)


WEB, ALL = {"electron", "chrome", "webkit"}, {"native", "electron", "chrome", "webkit", "qt"}
TEXT = "Zażółć gęślą jaźń 🦊"
LONG = " and a message as long as people write them in a chat, with commas and dots." * 2 + "Its end."


def plain_spaces(details):
    """Formatted text holds some of its spaces as ones that do not break."""
    return [x.replace("\xa0", " ") for x in details]


def said(event, wanted=None):
    """The call went well and the app logged the event during it, last with this detail."""
    return lambda app, reply: reply["status"] == 0 and bool(app.events(event)) and wanted in (None, str(app.events(event)[-1]))


def slow_link(app, call, _):
    reply = call("press", {"name": "Slow destination", "role": "Link"})
    if not reply["status"]:
        reply["arrived"] = call("wait_for", {"text": "Slow destination arrived", "timeout": 8})
        # The trials after this one work in the page again.
        call("press", {"name": "Back to the trial", "role": "Link"})
        reply["returned"] = call("wait_for", {"text": "Press Me", "timeout": 8})
    return reply


def loading_reported(app, reply):
    if reply["status"] or reply["arrived"]["status"] or not found(app, reply["returned"]):
        return False
    state = json.loads(reply["out"]).get("state", {})
    return (app.events("request") == ["/slow"] and state.get("settled") is False
            and "loading" in state.get("note", "") and found(app, reply["arrived"]))


def pressed(app, reply):
    return reply["status"] == 0 and len(app.events("press")) == 1


def found(app, reply):
    """In time: what an app says that may be old comes with timed_out."""
    told = json.loads(reply["out"])
    return reply["status"] == 0 and told["found"] and "timed_out" not in told


def says(text):
    def check(app, reply):
        return reply["status"] == 0 and text in reply["out"]
    check.no_poll = True
    return check


def refused(code, text=""):
    """The call failed for this reason, and nothing at all happened in the app, also a moment later."""

    def check(app, reply):
        told = json.loads(reply["out"].splitlines()[0])["failed"] if reply["out"] else dict(zip(("code", "message"), reply["error"].split(": ", 1)))
        return reply["status"] != 0 and told["code"] == code and text in told["message"] and not app.events()

    check.expects_failure = True
    check.no_poll = True
    check.quiet = 0.5
    return check


def plan(*steps):
    return "run_actions", {"steps": [dict(tool=tool, **arguments) for tool, arguments in steps]}


def step_by_step(app, call, witness, steps, worked):
    """Calls after each of which the app's window must show, or be hidden or in the Dock, as the witness sees it."""
    replies = []
    for tool, arguments, wanted in steps:
        reply = call(tool, arguments)
        replies.append(f"{tool}: {(reply['error'] or reply['out'])[:200]}")
        # A transition can finish early. A window that must *stay* hidden or minimized gets the full watch.
        if tool != "set_window":
            time.sleep(0.4)
        until = time.monotonic() + LOG_SECONDS
        while True:
            view = witness.look(app)
            shown = any(x["number"] == app.number and x["shows"] for x in view["all"])
            state = "shown" if shown else "hidden" if view["hidden"] else "in the Dock" if in_dock(app, call) else "gone"
            if state == wanted or reply["status"] or tool != "set_window" or time.monotonic() >= until:
                break
            time.sleep(0.04)
        if reply["status"] or state != wanted:
            return {"status": 1, "out": "\n            ".join([*replies, f"the window is {state} and not {wanted}"]), "error": ""}
    # The page may tell of the last step late; the step itself is never repeated.
    until = time.monotonic() + LOG_SECONDS
    while not (good := worked(app, {"status": 0, "out": ""})) and time.monotonic() < until:
        time.sleep(0.025)
    return {"status": not good, "out": "\n            ".join(replies), "error": ""}


def confirmed(tool, reply):
    """A window that Backstage did not see as asked fails the trial, whatever the trial itself looks at."""
    if tool != "set_window" or reply["status"] or json.loads(reply["out"]).get("verified") is True:
        return reply
    return {**reply, "status": 1, "error": "not verified"}


def in_dock(app, call):
    """Only Accessibility tells it, so this one is Backstage's word."""
    reply = call("list_windows")
    return not reply["status"] and any(x["id"] == app.number and x.get("minimized") for x in json.loads(reply["out"])["windows"])


def own_window(app):
    """Names the window the witness looks at, where there are several."""
    return {"window": "Trial Form"} if app.kind == "native" else {}


def hidden(app, call, witness):
    steps = [("set_window", {"state": "hidden"}, "hidden"), ("press", {"name": "Press Me", **own_window(app)}, "hidden"), ("set_window", {"state": "shown"}, "shown")]
    return step_by_step(app, call, witness, steps, pressed)


def clicked_after_hiding(app, call, _):
    """Chromium takes itself for the app in front after a click, and once hidden and shown again it dropped the next ones."""
    steps = [("press", {"name": "Drawing"}), ("set_window", {"state": "hidden"}), ("set_window", {"state": "shown"}), ("press", {"name": "Drawing"})]
    replies = [call(*step) for step in steps]
    until = time.time() + 2
    while len(app.events("canvas")) < 2 and time.time() < until:
        time.sleep(0.05)
    return {"status": len(app.events("canvas")) != 2, "out": f"{len(app.events('canvas'))} of 2 clicks: {replies[-1]['out'][:300]}", "error": " ".join(reply["error"] for reply in replies)}


def move_unseen(app, call, witness):
    """Hidden meanwhile: at another place it would lie over other windows there."""
    steps = [("set_window", {"state": "hidden"}, "hidden"), ("set_window", {"layout": "center", **own_window(app)}, "hidden"), ("set_window", {"state": "shown"}, "shown")]
    return step_by_step(app, call, witness, steps, lambda app, reply: True)


def in_the_dock(app, call, witness):
    """It stays there for the trials after this one."""
    return step_by_step(app, call, witness, [("set_window", {"minimized": True, **own_window(app)}, "in the Dock"), ("press", {"name": "Press Me", **own_window(app)}, "in the Dock")], pressed)


def dock_text(app, call, witness):
    return step_by_step(app, call, witness, [("set_value", {"name": "Plain", "value": "from the Dock", **own_window(app)}, "in the Dock")], said("plain", "from the Dock"))


def dock_typing(app, call, witness):
    return step_by_step(app, call, witness, [("type_text", {"name": "Plain", "text": ", typed", **own_window(app)}, "in the Dock")], said("plain", "from the Dock, typed"))


def dock_slider(app, call, witness):
    return step_by_step(app, call, witness, [("set_value", {"name": "Volume", "value": "30", **own_window(app)}, "in the Dock")], said("volume", "30"))


def replaced_under_the_pointer(app, call, _):
    """Refused, or lost where the page was quicker. The other button gets nothing either way."""
    reply = call("click_at", {"name": "Shy Button"})
    until = time.monotonic() + 0.5
    while not app.events("replaced") and time.monotonic() < until:
        time.sleep(0.025)
    shown = call("get_window_state", {"query": "Bold Button"})
    time.sleep(max(0, until - time.monotonic()))
    is_there = shown["status"] == 0 and 'Button "Bold Button"' in shown["out"]
    good = app.events("replaced") and not app.events("bold") and is_there and (reply["status"] == 0 or reply["error"].startswith(("stale_element", "point_covered")))
    return {**reply, "status": not good}


def texts(reply):
    """Where the picture shows each text."""
    return {x["text"]: x["frame"] for x in json.loads(reply["out"].split("\n", 1)[1])["text"]}


def stopped_after_one(app, reply):
    """The first click made another command of the button, which the second one must not run."""
    return reply["error"].startswith("outcome_unknown") and app.events() == ["Go On"]


stopped_after_one.expects_failure = True
stopped_after_one.quiet = 0.5


def stopped_before_press(event, length):
    """The plan ends at a field that did not take the whole text, so what comes next does not happen."""

    def check(app, reply):
        failed = json.loads(reply["out"] or "{}").get("failed", {})
        return (failed.get("step"), failed.get("tool")) == (1, "type_text") and failed.get("code") in ("outcome_unknown", "value_differs") and not app.events("press") and len((app.events(event) or [""])[-1]) == length

    check.expects_failure = check.no_poll = True
    check.quiet = 0.5
    return check


def picture_with_a_sheet(app, call, _):
    """A sheet wider than its window is in its picture too, and everything else stays at its place."""
    window = {"window": "Trial AppKit"}
    before = texts(call("screenshot", {"text": True, **window}))
    opened = call("press", {"name": "Save Trial…", **window})
    time.sleep(1)
    seen = call("screenshot", {"text": True, **window})
    after = texts(seen)
    closed = call("press", {"name": "Cancel", "timeout": 8})
    # By its middle, since recognition puts the frame closer around the text one time than another.
    shift = max(abs((a + c / 2) - (b + d / 2)) for a, c, b, d in ((before["Drawing"][i], before["Drawing"][i + 2], *(after.get("Drawing", [9999] * 4)[j] for j in (i, i + 2))) for i in (0, 1)))
    good = not (opened["status"] or seen["status"] or closed["status"]) and "Cancel" in after and shift <= 3
    return {"status": not good, "out": f"moved by {shift}: {before['Drawing']} to {after.get('Drawing')}, {seen['out'][:500]}", "error": opened["error"] + seen["error"] + closed["error"]}


def panel_point(app, call, _):
    """A click at a point of a panel macOS draws would raise the app, so it is refused, and the panel stays."""
    window = {"window": "Trial AppKit"}
    opened = call("press", {"name": "Save Trial…", **window})
    clicked = call("click_at", {"name": "Cancel"})
    closed = call("press", {"name": "Cancel"})
    good = not (opened["status"] or closed["status"]) and "needs_foreground" in clicked["error"]
    return {"status": not good, "out": clicked["out"], "error": opened["error"] + clicked["error"] + closed["error"]}


def interrupted(app, call, _):
    """A plan whose agent goes away in the middle: what was to come after must not happen, and the app is free at once."""
    steps = plan(("set_value", {"name": "Plain", "value": "before"}), ("wait_for", {"text": "never there", "timeout": 4, "optional": True}), ("set_value", {"name": "Plain", "value": "after"}))
    process = call(*steps, waits=False)
    until = time.time() + 6
    while app.events("plain")[-1:] != ["before"] and time.time() < until:
        time.sleep(0.05)
    has_begun = app.events("plain")[-1:] == ["before"]
    began = time.time()
    process.terminate()
    free = call("get_window_state")
    waited = time.time() - began
    process.communicate(timeout=10)
    # Even a successful read does not prove a disconnected plan will not resume
    # after its optional wait times out. Give it all four seconds after the read.
    time.sleep(4)
    good = has_begun and free["status"] == 0 and "Window" in free["out"] and waited < 1.5 and app.events("plain")[-1:] == ["before"]
    return {"status": not good, "out": f"free after {waited:.2f} s, began {has_begun}: {free['out'][:200]}", "error": free["error"]}


def interrupted_read(app, call, _):
    """The same while a table of 120 rows is read, which takes seconds."""
    began = time.time()
    whole = call("wait_for", {"text": "never there", "gone": True, "window": "Trial AppKit"})
    long, reads = time.time() - began, len(app.events("reads_all_rows"))
    process = call("wait_for", {"text": "never there", "gone": True, "window": "Trial AppKit"}, waits=False)
    until = time.time() + 5
    while len(app.events("reads_all_rows")) == reads and time.time() < until:
        time.sleep(0.02)
    was_reading = len(app.events("reads_all_rows")) > reads > 0 and process.poll() is None
    began = time.time()
    process.terminate()
    free = call("get_window_state")
    waited = time.time() - began
    process.communicate(timeout=10)
    good = whole["status"] == 0 and "timed_out" not in whole["out"] and was_reading and free["status"] == 0 and waited < max(1, long / 2)
    return {"status": not good, "out": f"free after {waited:.2f} s of a read of {long:.2f} s, was reading {was_reading}", "error": free["error"]}


def front_app():
    """The app the user has in front, as the path that opens it."""
    number = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()
    told = subprocess.run(["lsappinfo", "info", "-only", "bundlepath", number], capture_output=True, text=True).stdout
    return told.split('"')[-2] if '"' in told else None


def another_selection(app, call, _):
    """What one agent selected is not typed over, or with, once another has selected something else in the same field."""
    chosen = call("select_text", {"name": "Notes", "text": "first"})
    between = call("select_text", {"name": "Notes", "text": "2nd"}, session="other")
    typed = call("type_text", {"name": "Notes", "text": "x"})
    time.sleep(0.5)
    refused_it = typed["status"] and "since its text was selected" in typed["error"]
    return {"status": chosen["status"] or between["status"] or not refused_it or bool(app.events("notes")), "out": typed["out"], "error": chosen["error"] + between["error"] + typed["error"]}


def formatted(text):
    """What the field says once a step is done, line by line, and that the step which wrote it confirmed that by itself."""
    def check(app, reply):
        if reply["status"]: return False
        answer = json.loads(reply["out"])
        written = answer["steps"][-1] if "steps" in answer else answer
        return "failed" not in answer and written.get("verified") is True and plain_spaces(app.events("lines")[-1:]) == [text]
    return check


def moved_on(app, call, _):
    """A page that moves the focus after the first letter does not get the others into the next field."""
    reply = call("type_text", {"name": "Mover", "text": "ABCDEF"})
    time.sleep(0.5)
    good = reply["status"] and "moved the focus" in reply["error"] and not app.events("plain") and len(app.events("mover")) == 1
    return {"status": not good, "out": reply["out"], "error": reply["error"]}


def drawn_since(app, call, witness):
    """The picture shows what has just changed, also in a window that others cover whole. The reply says whether they did."""
    window = own_window(app)
    free = [x["free"] for x in witness.windows(app) if x["number"] == app.number]
    done = call("press", {"name": "Press Me"})
    seen = call("screenshot", {"text": True, **window})
    is_new = len(app.events("press")) == 1 and f"presses: {app.events('press')[-1]}" in seen["out"]
    return {"status": done["status"] or seen["status"] or not is_new, "out": seen["out"][:900], "error": done["error"] + seen["error"], "note": "covered" if free == [0] else f"not covered: {free}"}


def drawn_hidden(app, call, witness):
    """Of a hidden window the picture shows it too, or in Qt, which draws nothing there, says that it may be old. A press shows an app of
    SwiftUI that Backstage started, behind the user's windows."""
    put = call("set_window", {"state": "hidden"})
    is_hidden = witness.look(app)["hidden"]
    done = call("press", {"name": "Press Me"})
    seen = call("screenshot", {"text": True, **own_window(app)})
    is_right = '"note":"This app draws only' in seen["out"] if app.kind == "qt" else f"presses: {(app.events('press') or ['none'])[-1]}" in seen["out"]
    good = is_hidden and len(app.events("press")) == 1 and is_right and (app.kind != "qt" or witness.look(app)["hidden"])
    return {"status": put["status"] or done["status"] or seen["status"] or not good, "out": seen["out"][:900], "error": put["error"] + done["error"] + seen["error"]}


def hidden_first(app, call, _):
    """Hidden before anybody read it, a page is not there yet. The reply says so, and once the app shows the first read has it."""
    put = call("set_window", {"state": "hidden"})
    unseen, gone = call("get_window_state"), call("wait_for", {"text": "never there", "gone": True, "timeout": 1})
    shown = call("set_window", {"state": "shown"})
    seen = call("get_window_state", {"full": True})
    good = put["status"] == 0 and "only the frame" in unseen["out"] and '"timed_out":true' in gone["out"] and shown["status"] == 0 and '"Press Me"' in seen["out"]
    return {"status": not good, "out": f"{unseen['out'][-300:]}\n{gone['out'][:200]}\n{seen['out'][-300:]}", "error": put["error"] + unseen["error"] + seen["error"]}


def full_screen(app, call, witness):
    """In full screen, which has a Space of its own: worked in while it shows, and again from the user's Space."""
    before, replies, last = front_app(), [], []
    witness.guarded = time.time()

    def take(tool, **arguments):
        began = time.time()
        reply = call(tool, {**own_window(app), **arguments})
        last[:] = [reply["out"]]
        replies.append(f"{tool} {time.time() - began:.2f} s: {(reply['error'] or reply['out'])[:260]}")
        return reply["status"]

    def is_alone():
        return any(x["alone"] for x in witness.windows(app) if x["number"] == app.number)

    def return_to_user(away):
        witness.require_nobody()
        subprocess.run(["open", "-a", before or "Finder"])
        until = time.monotonic() + 4
        while time.monotonic() < until:
            witness.require_nobody()
            if front_app() == before and (not away or not witness.shows(app)):
                break
            time.sleep(0.05)
        # macOS switches focus before the Space stops sliding.
        now = time.time()
        witness.settle(now + 0.25, now + 1)

    pictures = []

    def picture():
        failed = take("screenshot", text=True)
        seen = " ".join(texts({"out": last[0]})) if not failed else ""
        # What was done right before, or the word that the picture may be older than that.
        pictures.append(f"presses: {(app.events('press') or ['none'])[-1]}" in seen or '"note":"This app draws only' in last[0])
        return failed

    good, bad, places = False, 0, {}
    try:
        was_small = not is_alone()
        bad = take("set_window", fullscreen=True, foreground=True)
        places["in full screen"] = was_small and is_alone()
        bad += take("press", name="Press Me") + take("set_value", name="Plain", value="in full screen") + picture()
        shown = (len(app.events("press")), app.events("plain")[-1:])
        # Back to where the user was.
        return_to_user(away=True)
        places["away"] = not witness.shows(app)
        bad += take("press", name="Press Me") + take("set_value", name="Plain", value="from afar") + picture()
        afar = (len(app.events("press")), app.events("plain")[-1:])
        places["stayed away"] = not witness.shows(app) and front_app() == before
        good = shown == (1, ["in full screen"]) and afar == (2, ["from afar"]) and pictures == [True, True]
    finally:
        # Somebody who has come back keeps what is in front.
        if not witness.is_back:
            try:
                bad += take("set_window", fullscreen=False, foreground=True)
                places["a window again"] = not is_alone() and witness.shows(app)
            finally:
                if not witness.is_back:
                    return_to_user(away=False)
    return {"status": bad or not good or not all(places.values()), "out": "\n            ".join([*replies, f"{places}, pictures {pictures}"]), "error": ""}


# What is tried: a name, the call, what shows that it worked, and the kinds it is for.
TRIALS = [
    ("hidden before the first read", hidden_first, None, {"electron", "chrome"}),
    ("first read", ("get_window_state", {"full": True}), says("Press Me"), ALL),
    ("press", ("press", {"name": "Press Me"}), pressed, ALL),
    ("custom control", ("press", {"name": "Custom Control"}), said("custom"), WEB),
    ("set text", ("set_value", {"name": "Plain", "value": TEXT}), said("plain", TEXT), ALL),
    ("address of a link", ("read_text", {"name": "Trial Link"}), says('"url":"https://example.com/trial?of=links"'), WEB),
    # What is typed next must still go to its end.
    ("set the same text again", ("set_value", {"name": "Plain", "value": TEXT}), lambda app, reply: '"unchanged"' in reply["out"] and not app.events(), ALL),
    ("type at the end", ("type_text", {"name": "Plain", "text": " more"}), said("plain", TEXT + " more"), ALL),
    ("return in a field", ("press_key", {"key": "return"}), said("enter"), ALL),
    ("replace part of a text", plan(("select_text", {"name": "Notes", "text": "second"}), ("type_text", {"name": "Notes", "text": "2nd"})), said("notes", "first line\n2nd line"), ALL),
    # The other field has the focus or had it last, and the key is not for that one.
    ("replace part of a text by a key", plan(("select_text", {"name": "Plain", "text": "more"}), ("select_text", {"name": "Notes", "text": " line", "suffix": "\n"}), ("press_key", {"key": "delete"}), ("type_text", {"text": " line"})),
     lambda app, reply: "first\n2nd line" in app.events("notes") and app.events("notes")[-1:] == ["first line\n2nd line"], ALL),
    ("type into formatted text", ("type_text", {"name": "Rich", "text": "ABC"}), lambda app, reply: reply["status"] == 0 and app.events("rich") and "ABC" in app.events("rich")[-1] and "[bold]" in app.events("rich")[-1], WEB),
    ("lines into formatted text", ("set_value", {"name": "Rich", "value": "bold textABC\nline a\nline b"}), formatted("bold textABC\nline a\nline b"), WEB),
    ("add to the last line", ("type_text", {"name": "Rich", "text": "!"}), formatted("bold textABC\nline a\nline b!"), WEB),
    ("set several lines of formatted text", ("set_value", {"name": "Rich", "value": "one\ntwo\n\nthree 3"}), formatted("one\ntwo\n\nthree 3"), WEB),
    ("a place in formatted text is refused", ("select_text", {"name": "Rich", "text": "two"}), refused("not_settable", "formatted text"), WEB),
    ("lines after formatted text are refused", ("type_text", {"name": "Rich", "text": "a\nb"}), refused("invalid_request", "shift+return"), {"electron", "chrome"}),
    ("formatted text that takes only a part", plan(("type_text", {"name": "Brief", "text": "ABCDEF"}), ("press", {"name": "Press Me"})), stopped_before_press("brief", 3), WEB),
    ("formatted text that takes nothing", plan(("type_text", {"name": "Closed", "text": "ABC"}), ("press", {"name": "Press Me"})), stopped_before_press("closed", 0), WEB),
    ("formatted text that moves the focus", moved_on, None, {"electron", "chrome"}),
    ("formatted text of one line", ("set_value", {"name": "Single", "value": "one line"}), lambda app, reply: '"verified":true' in reply["out"] and app.events("single")[-1:] == ["one line"], WEB),
    ("type a long formatted text", ("type_text", {"name": "Single", "text": LONG}), lambda app, reply: '"verified":true' in reply["out"] and plain_spaces(app.events("single")[-1:]) == ["one line" + LONG], WEB),
    ("a block of a larger document is refused", ("set_value", {"name": "Block", "value": "all new"}), refused("not_settable", "a larger document"), WEB),
    ("typing into such a block is refused", ("type_text", {"name": "Block", "text": "new"}), refused("not_settable", "a larger document"), WEB),
    ("formatted text beside a picture", ("type_text", {"name": "Smile", "text": "after it"}), lambda app, reply: '"verified":true' in reply["out"] and app.events("smile")[-1:] == ["[picture]after it"], WEB),
    ("lines beside a picture are refused", ("type_text", {"name": "Wave", "text": "one\ntwo"}), refused("invalid_request", "one line at a time"), WEB),
    ("formatted text set beside a picture", ("set_value", {"name": "Frame", "value": "new"}), lambda app, reply: app.events("frame")[-1:] == ["new"] and '"verified":true' in reply["out"] or "[picture]" in (app.events("frame") or [""])[-1] and "is still there" in reply["out"], WEB),
    ("formatted text emptied beside a picture", ("set_value", {"name": "Shot", "value": ""}), lambda app, reply: app.events("shot")[-1:] in ([""], ["\n"]) and '"verified":true' in reply["out"] or "is still there" in reply["out"], WEB),
    ("formatted text that ends in a picture", ("type_text", {"name": "Wave", "text": "again"}), lambda app, reply: '"verified":true' in reply["out"] and app.events("wave")[-1:] == ["hello[picture]again"], WEB),
    ("formatted text after empty lines", ("type_text", {"name": "Hollow", "text": "X"}), lambda app, reply: '"verified":true' in reply["out"] and app.events("hollow")[-1:] == ["||X"], WEB),
    ("formatted text of empty lines is emptied", ("set_value", {"name": "Void", "value": ""}), lambda app, reply: '"verified":true' in reply["out"] and (app.events("void") or ["X"])[-1] == "", WEB),
    ("lines out of a text area of breaks", ("set_value", {"name": "Gaps", "value": ""}), said("gaps", ""), {"electron", "chrome"}),
    ("lines into an empty text area", ("set_value", {"name": "Empty", "value": "first\nsecond"}), lambda app, reply: '"verified":true' in reply["out"] and app.events("empty")[-1:] == ["first\nsecond"], WEB),
    ("set formatted text", ("set_value", {"name": "Rich", "value": "XYZ is 1"}), formatted("XYZ is 1"), WEB),
    ("lines into an empty field", plan(("set_value", {"name": "Notes", "value": ""}), ("type_text", {"name": "Notes", "text": "first line\n2nd line"})), said("notes", "first line\n2nd line"), WEB),
    ("what is selected is told", plan(("select_text", {"name": "Notes", "text": "first"}), ("get_window_state", {})), says('selected_text="first"'), {"electron", "chrome"}),
    ("two selections in one field", another_selection, None, ALL),
    ("read a text", ("read_text", {"name": "Notes"}), says("first line"), ALL),
    ("secret stays secret", plan(("set_value", {"name": "Secret", "value": "hunter2"}), ("get_window_state", {})), lambda app, reply: '"completed":2' in reply["out"] and app.events("secret")[-1:] == ["hunter2"] and "hunter2" not in json.dumps(reply), ALL),
    # Dots look the same for both.
    ("another secret as long", ("set_value", {"name": "Secret", "value": "monkey7"}), lambda app, reply: reply["status"] == 0 and app.events("secret")[-1:] == ["monkey7"] and "monkey7" not in json.dumps(reply), ALL),
    ("a text the page shortens stops a plan", plan(("set_value", {"name": "Short", "value": "123456"}), ("press", {"name": "Custom Control"})), refused("value_differs"), WEB),
    ("checkbox", ("press", {"name": "Agree"}), said("agree", "true"), ALL),
    ("radio button", ("press", {"name": "Option B"}), said("option", "B"), ALL),
    ("pop-up", ("set_value", {"name": "Colour", "value": "Green"}), said("colour", "Green"), WEB),
    ("press of a pop-up is refused", ("press", {"name": "Colour"}), refused("menu_requires_user"), WEB),
    # SwiftUI attaches no menu to its pop-ups and Qt lets nobody reach its own, so one opens only over the user's work, with consent.
    ("pop-up without a menu is refused", ("set_value", {"name": "Colour", "value": "Green"}), refused("menu_requires_user"), {"native", "qt"}),
    ("pop-up, two titles that begin alike", ("set_value", {"name": "Colour", "value": "Dark Blue"}), said("colour", "Dark Blue"), {"electron", "chrome"}),
    # There a space opens the list.
    ("pop-up, a title with a space is refused", ("set_value", {"name": "Colour", "value": "Dark Blue"}), refused("menu_requires_user"), {"webkit"}),
    ("slider", ("set_value", {"name": "Volume", "value": "75"}), said("volume", "75"), ALL),
    # Pages keep it as a number that is not quite the one given.
    ("slider with fractions", ("set_value", {"name": "Opacity", "value": "0.3"}), lambda app, reply: said("opacity", "0.3")(app, reply) and '"verified":true' in reply["out"], WEB),
    ("slider with fractions, already there", ("set_value", {"name": "Opacity", "value": "0.3"}), lambda app, reply: '"unchanged"' in reply["out"] and not app.events("opacity"), WEB),
    ("control that comes later", plan(("press", {"name": "Load Later"}), ("press", {"name": "Take Result", "timeout": 5})), said("result"), ALL),
    ("same name in rows", ("press", {"name": "Remove", "near": "Beta"}), lambda app, reply: app.events("removed") == ["Beta"], ALL),
    ("same name alone is refused", ("press", {"name": "Remove"}), refused("ambiguous"), ALL),
    ("dialog", plan(("press", {"name": "Open Dialog"}), ("press", {"name": "Close Dialog"})), said("dialog", "closed"), ALL),
    ("tab", plan(("press", {"name": "Second"}), ("press", {"name": "Inside Second"})), said("second"), ALL),
    ("list row", ("press", {"name": "Row 3"}), said("row", "3"), ALL),
    ("row out of view", ("press", {"name": "Row 40"}), said("row", "40"), ALL - {"qt"}),
    # These tell only of the rows in view.
    ("row out of view, after scrolling", plan(("scroll", {"name": "Row 3", "direction": "down", "pages": 12}), ("press", {"name": "Row 40"})), said("row", "40"), {"qt"}),
    ("scroll", ("scroll", {"name": "Row 3", "direction": "down"}), said("scrolled"), WEB),
    ("scroll", ("scroll", {"name": "Row 40", "direction": "up"}), said("scrolled"), {"qt"}),
    ("menu command", ("press", {"menu": "Trial > Run Command"}), said("menu"), {"native", "electron", "webkit", "qt"}),
    ("menu command of the document", ("press", {"menu": "Trial > Keep Document"}), said("kept"), {"native"}),
    ("menu command of the document by its shortcut", ("press_key", {"key": "cmd+k"}), said("kept"), {"native"}),
    ("picture", ("screenshot", {"text": True}), says("Press Me"), ALL),
    ("picture of what has just changed", drawn_since, None, ALL),
    ("picture of a hidden window", drawn_hidden, None, {"native", "qt"}),
    ("show behind the others", ("set_window", {"state": "shown"}), None, {"native", "qt"}),
    ("drawn control", ("press", {"name": "Drawing"}), said("canvas"), WEB | {"qt"}),
    ("drag", ("drag", {"from_name": "Handle", "to_name": "Target"}), said("drag", "target"), WEB),
    ("drag to what is out of view is refused", ("drag", {"from_name": "Handle", "to_name": "Far Target"}), refused("point_covered"), WEB),
    ("click on what a layer covers is refused", ("click_at", {"name": "Under Layer"}), refused("point_covered"), WEB),
    ("what takes the place of a button under the pointer is not clicked", replaced_under_the_pointer, None, WEB),
    ("a second click on what the first has changed", ("click_at", {"name": "Go On", "count": 2}), stopped_after_one, WEB),
    ("a second click on what the first has changed", ("click_at", {"name": "Go On", "count": 2, "window": "Trial AppKit"}), stopped_after_one, {"native"}),
    ("drawn control, native", ("press", {"name": "Drawing", "window": "Trial AppKit"}), said("canvas"), {"native"}),
    ("date", ("set_value", {"name": "Day", "value": "2026-02-01 09:15", "window": "Trial AppKit"}), says("2026-02-01 09:15"), {"native"}),
    ("table row", ("press", {"name": "File 5", "window": "Trial AppKit"}), said("file", "5"), {"native"}),
    ("popover", plan(("press", {"name": "Show Popover", "window": "Trial AppKit"}), ("press", {"name": "Inside Popover"})), said("popover"), {"native"}),
    ("menu bar item, read", ("get_window_state", {"menu_extras": True}), says("Status Command"), {"native"}),
    ("menu bar item, command", ("press", {"name": "Status Command"}), said("status"), {"native"}),
    ("minimized window", ("press", {"name": "Press Small", "window": "Trial Minimized"}), said("small_pressed", "true"), {"native"}),
    ("window on another Space, listed", ("list_windows", {}), lambda app, reply: "Trial Away" in reply["out"] and app.events("away_shows", ever=True) == ["false"], {"native"}),
    ("window on another Space", ("press", {"name": "Press Away", "window": "Trial Away"}), said("away_pressed", "false"), {"native"}),
    ("window on another Space, its picture", ("screenshot", {"window": "Trial Away", "text": True}), says("Press Away"), {"native"}),
    ("window on another Space, a value", ("set_value", {"name": "Far", "value": "far away", "window": "Trial Away"}), said("far", "far away"), {"native"}),
    ("window on another Space, typing", plan(("set_value", {"name": "Far", "value": "far away", "window": "Trial Away"}), ("type_text", {"name": "Far", "text": " and back", "window": "Trial Away"})), said("far", "far away and back"), {"native"}),
    ("window on another Space, a point", ("click_at", {"name": "Press Away", "window": "Trial Away"}), said("away_pressed", "false"), {"native"}),
    # Older windows may have said it all along, so they are only mentioned when the time is up.
    ("wait for what an older window says", ("wait_for", {"text": "Press Small", "timeout": 2}),
     lambda app, reply: '"found":false' in reply["out"] and "Trial Minimized" in reply["out"] and reply["seconds"] >= 2, {"native"}),
    ("wait for what the window acted in says already", plan(("press", {"name": "Press Small", "window": "Trial Minimized"}), ("wait_for", {"text": "Press Small", "timeout": 6})),
     lambda app, reply: '"completed":2' in reply["out"] and reply["seconds"] < 5, {"native"}),
    ("wait in a window that is not open yet", plan(("press", {"name": "Open Later", "window": "Trial AppKit"}), ("wait_for", {"text": "Came Later", "window": "Trial Later", "timeout": 10})),
     lambda app, reply: '"completed":2' in reply["out"] and 1.5 <= reply["seconds"] < 9, {"native"}),
    ("wait for what an older window says anew", plan(("press", {"name": "Tell Later", "window": "Trial AppKit"}), ("wait_for", {"text": "Told At Last", "timeout": 15})),
     lambda app, reply: '"completed":2' in reply["out"] and '"window":"Trial AppKit"' in reply["out"] and 3 <= reply["seconds"] < 9, {"native"}),
    ("save panel", plan(("press", {"name": "Save Trial…", "window": "Trial AppKit"}), ("press", {"name": "Save", "timeout": 8})), lambda app, reply: reply["status"] == 0 and app.events("saved")[-1:] != [] and app.events("saved")[-1].endswith("/trial"), {"native"}),
    ("save panel, a name typed and Return", plan(("press", {"name": "Save Trial…", "window": "Trial AppKit"}), ("type_text", {"text": "typed name"}), ("press_key", {"key": "return"})),
     lambda app, reply: reply["status"] == 0 and app.events("saved")[-1:] != [] and app.events("saved")[-1].endswith("/typed name"), {"native"}),
    ("save panel, Escape", plan(("press", {"name": "Save Trial…", "window": "Trial AppKit"}), ("press_key", {"key": "escape"})), said("saved", "cancelled"), {"native"}),
    ("save panel, a click at a point is refused", panel_point, None, {"native"}),
    ("picture of a window with a sheet", picture_with_a_sheet, None, {"native"}),
    ("open panel", plan(("press", {"name": "Open Trial…", "window": "Trial AppKit"}), ("press", {"name": "Cancel", "timeout": 8})), said("opened", "cancelled"), {"native"}),
    ("hidden app", hidden, None, ALL),
    ("hidden app, a click after it", clicked_after_hiding, None, WEB),
    ("wait for text", ("wait_for", {"text": "presses: ", "timeout": 5}), found, ALL - {"native"}),
    # Its other windows may be in front by now.
    ("wait for text", ("wait_for", {"text": "presses: ", "timeout": 5, "window": "Trial Form"}), found, {"native"}),
    ("a plan stopped in the middle", interrupted, None, ALL),
    ("a long read stopped in the middle", interrupted_read, None, {"native"}),
    # The page listens on the row, on what fills it, and on one of several things in it. They lie far down, and the page stays
    # scrolled to them, so they come after what needs its top.
    ("list row that listens itself", ("press", {"name": "Whole Place"}), said("place", "whole"), WEB),
    ("list row, what fills it listens", ("press", {"role": "Row", "name": "Inner Place"}), said("place", "inner"), WEB),
    ("list row, a part of it listens", ("press", {"role": "Row", "name": "Part Place Mute"}), said("place", "part"), WEB),
    # While the window can be seen: in the Dock a browser does not tell of a new page.
    ("a link to a slow destination", slow_link, loading_reported, {"chrome"}),
    ("move the window", move_unseen, None, ALL),
    ("put away in the Dock", in_the_dock, None, ALL),
    ("put away in the Dock, a text", dock_text, None, ALL),
    ("put away in the Dock, typing", dock_typing, None, ALL),
    ("put away in the Dock, formatted text is refused", ("set_value", {"name": "Rich", "value": "from the Dock"}), refused("action_failed", "in the Dock"), {"electron", "chrome"}),
    ("put away in the Dock, a slider", dock_slider, None, ALL),
    ("full screen", full_screen, None, ALL),
    ("close", ("close", {"quit": True}), None, ALL),
]


# Name prefixes include their setup. In particular do not separate Return from typing, a scroll from
# its list, a read of an edited field from the edit, or any of the Dock trials from minimizing.
QUICK = {
    "smoke": ("show behind", "set the same", "type at the end", "return in a field", "picture of what has just changed"),
    "text": ("set the same", "type ", "return in", "replace part", "lines ", "formatted ", "a place in", "a block of", "typing into", "set formatted", "set several", "add to",
             "address of a link", "what is selected is told", "read a text", "select in", "secret ", "another secret", "a secret", "two fields", "two selections", "a key after", "a text ",
             "window on another Space", "hidden app", "put away in the Dock"),
    "controls": ("show behind", "custom control", "checkbox", "radio button", "pop-up", "slider", "control that",
                 "same name", "dialog", "tab", "list row", "row out", "scroll", "table row", "popover", "drawn control", "date"),
    "pointer": ("show behind", "list row", "row out", "scroll", "drawn control", "drag", "click", "what takes", "a second click", "window on another Space"),
    "pictures": ("picture", "show behind", "window on another Space", "type at the end", "replace part", "read a text in the picture", "drawn control"),
    "menus": ("menu ", "pop-up", "save panel", "open panel"),
    "windows": ("hidden ", "picture of a hidden", "show behind", "minimized", "window on another Space", "move the window",
                "popover", "dialog", "save panel", "picture of a window with a sheet", "open panel", "put away in the Dock"),
    "dock": ("hidden app", "move the window", "put away in the Dock"),
    "wait": ("a link to a slow destination", "control that", "wait for", "wait in", "a plan stopped", "a long read stopped"),
    "cancel": ("a plan stopped", "a long read stopped"),
}


def selected(kind, args):
    prefixes = tuple(prefix for group in args.quick or [] for prefix in QUICK[group])
    for name, step, worked, kinds in TRIALS:
        if kind not in kinds or step is full_screen and not args.full_screen:
            continue
        if args.only and not any(word in name for word in args.only):
            continue
        # A first press in SwiftUI and a first write in WebKit can show an app started hidden.
        if prefixes and name not in ("first read", "press", "set text", "close", "full screen") and not name.startswith(prefixes):
            continue
        yield name, step, worked


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("kinds", nargs="+", choices=sorted(ALL))
    subset = parser.add_mutually_exclusive_group()
    subset.add_argument("--only", action="append", help="only trials with this in their name")
    subset.add_argument("--quick", choices=sorted(QUICK), action="append", help="run a related group with its setup, repeat to combine")
    parser.add_argument("--list", action="store_true", help="print the chosen trials without building or opening anything")
    parser.add_argument("--cli", action="store_true", help="use a fresh backstage call process for every request")
    parser.add_argument("--runtimes", type=pathlib.Path)
    parser.add_argument("--command", default=COMMAND)
    parser.add_argument("--out", type=pathlib.Path)
    parser.add_argument("--full-screen", action="store_true", help="also try full screen, which switches Spaces and takes the front for some seconds")
    parser.add_argument("--verbose", action="store_true")
    args = parser.parse_args()
    if args.list:
        for kind in args.kinds:
            print(f"{kind}: start")
            for name, _, _ in selected(kind, args):
                print(f"  {name}")
        return
    # Ended from outside, it still puts its apps away.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit("stopped"))
    rows, was_stopped = [], False
    awake = subprocess.Popen(["caffeinate", "-d", "-w", str(os.getpid())])
    # macOS finds no apps in the temporary folders.
    build = HERE.parent.parent / ".build"
    build.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="trial-", dir=build) as temporary:
        folder = pathlib.Path(temporary).resolve()
        witness = Witness(folder)
        try:
            for kind in args.kinds:
                began = time.time()
                started = time.monotonic()
                app = App(kind, folder, args.runtimes)
                prepared = time.monotonic()
                before = witness.order()
                try_app(app, witness, args, rows)
                # Somebody at the Mac arranges it themselves.
                if not any(at >= began for at in witness.by_the_user()) and (other := rearranged(before, witness.order())) and not args.full_screen:
                    rows.append({"app": kind, "trial": "the desktop as it was", "passed": True, "seen": True, "seconds": 0, "reply": {}, "incidents": other})
                    print(f"{kind:9} SEEN  the desktop is not as it was: {'; '.join(other)}")
                print(f"{kind}: prepared in {prepared - started:.2f} s, ran and cleaned up in {time.monotonic() - prepared:.2f} s")
        except UserIsBack as why:
            was_stopped = True
            print(f"stopped: somebody is using this Mac ({why})")
        finally:
            witness.process.terminate()
            awake.terminate()
            if args.out:
                args.out.write_text(json.dumps(rows, indent=1, ensure_ascii=False))
    good = sum(row["passed"] for row in rows)
    seen = sum(row["seen"] for row in rows)
    print(f"{good} of {len(rows)} worked, {seen} disturbed the screen")
    sys.exit(2 if was_stopped else good != len(rows) or seen > 0)


# These post no events, so input meanwhile is the user's.
QUIET = {"get_window_state", "read_text", "screenshot", "wait_for", "list_windows"}


def rearranged(before, after):
    """What of the user's desktop is not as it was, also where nothing was seen to move. Windows that came or went are theirs."""
    kept = [[x for x in one["windows"] if x in other["windows"]] for one, other in ((before, after), (after, before))]
    told = [] if before["front"] == after["front"] else [f"{before['front']} was in front, and now {after['front']}"]
    return told if kept[0] == kept[1] else [*told, f"the windows lay {kept[0]}, and now {kept[1]}"]


def try_app(app, witness, args, rows):
    client = trial_mcp.Client(args.command)
    # A custom --command may implement only 'call'. Keep the disconnect tests (including
    # their follow-up reads) and the two-agent test on the original shell sessions.
    use_cli = args.cli or args.command != COMMAND

    def call(tool, arguments=None, waits=True, session=""):
        fields = {"app": app.name, **(arguments or {})}
        if waits and not session and not use_cli:
            began = time.time()
            reply = client.call(tool, fields, app.folder / "picture.png")
            if tool not in QUIET:
                witness.posting.append((began, time.time()))
            return confirmed(tool, reply)
        command = [args.command, "call", tool, json.dumps(fields), "--session", f"trial-{os.getpid()}{session}"]
        if tool == "screenshot":
            command += ["--out", str(app.folder / "picture.png")]
        began = time.time()
        # One that is not waited for posts keys until it ends.
        if not waits:
            process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            if tool not in QUIET:
                posting = [began, float("inf")]
                witness.posting.append(posting)
                threading.Thread(target=lambda: posting.__setitem__(1, process.wait() * 0 + time.time()), daemon=True).start()
            return process
        done = subprocess.run(command, capture_output=True, text=True, timeout=90)
        if tool not in QUIET:
            witness.posting.append((began, time.time()))
        return confirmed(tool, {"status": done.returncode, "out": done.stdout, "error": done.stderr.strip()})

    def note(name, began, passed, reply):
        incidents = witness.since(began, app)
        # An agent's work must never show, however briefly and however well it went. Full screen is asked for with a switch of its own.
        is_seen = bool(incidents) and name != "full screen"
        rows.append({"app": app.kind, "trial": name, "passed": passed, "seen": is_seen, "seconds": round(reply.get("seconds", 0), 2), "reply": reply, "incidents": incidents})
        if not passed:
            rows[-1]["log"] = app.events()[-4:]
        print(f'{app.kind:9} {"FAIL" if not passed else "SEEN" if is_seen else "pass"} {reply.get("seconds", 0):5.2f} s  {name}' + (f" ({reply['note']})" if "note" in reply else "") + ("" if passed and not args.verbose else f'\n            {(reply.get("error") or reply.get("out") or "")[:600]}' + ("" if passed else f"\n            logged: {rows[-1]['log']}"))
              + "".join(f"\n            seen: {x}" for x in incidents[:6]), flush=True)

    try:
        began = time.time()
        reply = app.start(call)
        # Wait for the actual window after ready, without priming the first Accessibility read.
        until = time.monotonic() + 2
        while not reply.get("status") and app.events("ready") and time.monotonic() < until:
            if app.kind == "native":
                app.number = int(app.events("form")[0])
                break
            if windows := witness.windows(app):
                app.number = max(windows, key=lambda x: x["width"] * x["height"])["number"]
                break
            time.sleep(0.04)
        now = time.time()
        witness.settle(now + 0.25, now + 0.75)
        note("start", began, app.number is not None, {"seconds": time.time() - began, "out": str(reply)})
        if app.number is None:
            return
        for name, step, worked in selected(app.kind, args):
            use_cli = args.cli or args.command != COMMAND or step in (interrupted, interrupted_read)
            app.mark = len(app.entries())
            began = time.time()
            reply = step(app, call, witness) if callable(step) else call(*step)
            reply["seconds"] = time.time() - began
            as_expected = (reply["status"] != 0) == getattr(worked, "expects_failure", False)
            ended = time.time()
            # Confirmation and observation run together. An absence can only pass after its
            # whole interval. Do not retry a refusal or a failed check of a fixed reply.
            quiet = getattr(worked, "quiet", 0)
            if worked and as_expected and not getattr(worked, "no_poll", False):
                until = time.monotonic() + LOG_SECONDS
                while not worked(app, reply) and time.monotonic() < until:
                    time.sleep(0.025)
            # Backstage itself waits for a stable read after actions. Give ordinary replies
            # one more confirmation interval and window-producing actions the old full tail.
            window = name.startswith(("secret", "another secret", "dialog", "popover", "save panel", "open panel", "move the window", "show behind"))
            delay = quiet or (0.25 if not as_expected or not worked or window else 0.1)
            witness.settle(ended + delay, ended + max(delay, 0.25))
            passed = as_expected and (worked is None or bool(worked(app, reply)))
            note(name, began, passed, reply)
    finally:
        try:
            client.close()
        finally:
            app.stop()


if __name__ == "__main__":
    main()
