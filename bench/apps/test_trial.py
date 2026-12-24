"""Dry checks for trial.py. No installed app, compiler, real windows or input."""

import io, json, os, pathlib, shutil, tempfile, threading, unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

import trial, trial_build, trial_mcp


def names(kind, quick=None, full_screen=False):
    args = SimpleNamespace(quick=quick, only=None, full_screen=full_screen)
    return [name for name, _, _ in trial.selected(kind, args)]


class Trials(unittest.TestCase):
    def test_order_and_prerequisites(self):
        for kind in trial.ALL:
            all_names = [name for name, _, _, kinds in trial.TRIALS if kind in kinds]
            self.assertEqual(names(kind, full_screen=True), all_names)
            self.assertEqual(names(kind, list(trial.QUICK), True), all_names)
            for group in trial.QUICK:
                chosen = names(kind, [group])
                self.assertEqual(chosen, [name for name in all_names if name in chosen])
                self.assertNotIn("full screen", chosen)
                self.assertEqual(chosen[-1], "close")
                for name, setup in (("put away in the Dock,", "put away in the Dock"),
                                    ("put away in the Dock, typing", "put away in the Dock, a text"),
                                    ("type at the end", "set text"), ("return in a field", "type at the end"),
                                    ("select in one call", "type at the end"), ("type over it", "select in one call"),
                                    ("scroll", "list row"), ("replace part of a text by a key", "type at the end"), ("read a text in the picture", "replace part of a text"),
                                    ("picture of a hidden", "show behind the others")):
                    if any(item.startswith(name) for item in chosen):
                        self.assertIn(setup, chosen, (kind, group, name))

    def test_rearranged_desktop_is_told(self):
        before = {"front": "A", "windows": ["A 1", "B 2", "C 3"]}
        self.assertEqual(trial.rearranged(before, {"front": "A", "windows": ["D 9", "A 1", "C 3"]}), [])
        self.assertEqual(len(trial.rearranged(before, {"front": "B", "windows": ["B 2", "A 1", "C 3"]})), 2)

    def test_unverified_window_fails(self):
        reply = {"status": 0, "out": '{"verified":false}', "error": ""}
        self.assertEqual(trial.confirmed("set_window", reply)["status"], 1)
        self.assertEqual(trial.confirmed("press", reply)["status"], 0)
        self.assertEqual(trial.confirmed("set_window", {**reply, "out": '{"verified":true}'})["status"], 0)

    def test_late_event_fails_refusal(self):
        app = Mock(kind="native", number=None, folder=pathlib.Path("."))
        app.start.return_value = {"status": 0}
        app.events.side_effect = lambda name=None: {"ready": [""], "form": ["3"]}.get(name, [])
        witness = Mock(posting=[])
        def observe(earliest, latest):
            if app.number == 3 and app.entries.called:
                self.assertGreaterEqual(earliest - trial.time.time(), 0.45)
                app.events.side_effect = lambda *args: ["late press"]
        witness.settle.side_effect = observe
        witness.since.return_value = []
        app.entries.return_value = []
        args = SimpleNamespace(command=trial.COMMAND, cli=False, quick=None, full_screen=False, only=["same name alone"], verbose=False)
        rows = []
        with patch.object(trial_mcp.Client, "call", return_value={"status": 1, "error": "ambiguous: many", "out": ""}) as call, \
             patch("builtins.print"), patch("subprocess.Popen", side_effect=AssertionError("unexpected process")):
            trial.try_app(app, witness, args, rows)
        call.assert_called_once()
        self.assertEqual([row["passed"] for row in rows], [True, False])
        app.stop.assert_called_once()

    def test_witness_keeps_input_and_incidents_before_checkpoint(self):
        witness = trial.Witness.__new__(trial.Witness)
        witness.used, witness.seen, witness.posting, witness.guarded, witness.is_back = [], [], [], 0, False
        witness.condition = threading.Condition()
        witness.process = Mock(stdout=['{"event":"covers","at":1.1}', '{"event":"pointer","at":1.2}',
                                       '{"event":"samples","at":1.5,"changed":1.1}'])
        witness.process.poll.return_value = None
        witness.follow()
        with patch("time.time", return_value=1.3):
            witness.settle(1.25, 1.5)
        app = Mock(title="Backstage Native Trial")
        self.assertEqual([x["event"] for x in witness.since(1, app)], ["covers", "pointer"])
        # The hand on the mouse, and another app coming up at a click, are the user's. The trial app over their windows is not.
        with patch.object(witness, "used", [1.15]):
            self.assertEqual(witness.since(1, app), [])
            witness.seen[0]["owner"] = app.title
            self.assertEqual([x["event"] for x in witness.since(1, app)], ["covers"])
        with self.assertRaises(trial.UserIsBack):
            witness.require_nobody()

    def test_swift_cache_copies_and_invalidates(self):
        with tempfile.TemporaryDirectory() as work:
            root = pathlib.Path(work)
            source, output = root / "test.swift", root / "trial"
            def compile_swift(command, check):
                pathlib.Path(command[command.index("-o") + 1]).write_bytes(pathlib.Path(command[-1]).read_bytes())
            with patch.object(trial_build, "HERE", root), patch.object(trial_build, "CACHE", root / "cache"), \
                 patch.object(trial_build, "toolchain", return_value="sdk") as sdk, patch("subprocess.run", side_effect=compile_swift) as build:
                source.write_text("first")
                trial_build.swift(source.name, output)
                output.write_text("signed")
                trial_build.swift(source.name, output)
                self.assertEqual(output.read_text(), "first")
                source.write_text("second")
                trial_build.swift(source.name, output)
                self.assertEqual(output.read_text(), "second")
                sdk.return_value = "new sdk"
                trial_build.swift(source.name, output)
                self.assertEqual(build.call_count, 3)

    def test_mcp_session_and_eof(self):
        client = trial_mcp.Client("unused")
        read, write = os.pipe()
        with os.fdopen(read, "rb") as output, io.BytesIO() as sent:
            process = Mock(stdout=output, stdin=sent)
            os.write(write, b'{"id":1,"result":{}}\n{"method":"notifications/tools/list_changed"}\n'
                            b'{"id":2,"result":{"content":[{"type":"text","text":"window"}]}}\n')
            os.close(write)
            with patch("subprocess.Popen", return_value=process) as start:
                self.assertEqual(client.call("get_window_state", {}, None)["out"], "window\n")
                with self.assertRaises(RuntimeError):
                    client.call("press", {}, None)
            start.assert_called_once()
            calls = [json.loads(line) for line in sent.getvalue().splitlines()]
            self.assertTrue(calls[2]["params"]["arguments"]["full"])
            self.assertEqual(len(calls), 4)

    def test_mcp_output_like_call(self):
        text = lambda value: {"type": "text", "text": value}
        failure = trial_mcp.reply("press", {"content": [text("ambiguous: many")], "isError": True}, None)
        self.assertEqual(failure, {"out": "", "status": 1, "error": "ambiguous: many"})
        plan = trial_mcp.reply("run_actions", {"content": [text('{"failed":{}}'), text("Step 1")]}, None)
        self.assertEqual(plan, {"out": '{"failed":{}}\nStep 1\n', "status": 1, "error": ""})
        with tempfile.TemporaryDirectory() as work:
            path = pathlib.Path(work) / "picture.png"
            shot = trial_mcp.reply("screenshot", {"content": [{"type": "image", "data": "YWJj"}, text("{}")]}, path)
            self.assertEqual(shot["out"], f"{path}\n{{}}\n")
            self.assertEqual(path.read_bytes(), b"abc")
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)


if __name__ == "__main__":
    unittest.main()
