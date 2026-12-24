"""One serial MCP client for the trial app. A lost answer stops the run, never repeats a change."""

import base64, json, os, select, subprocess, time


class Client:
    def __init__(self, command):
        self.command = command
        self.process = None
        self.serial = 0
        self.pending = bytearray()

    def close(self):
        if self.process is None:
            return
        try:
            self.process.stdin.close()
        except BrokenPipeError:
            pass  # The failed request already stopped the run.
        try:
            self.process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        finally:
            self.process.stdout.close()

    def request(self, method, params):
        self.serial += 1
        message = {"jsonrpc": "2.0", "id": self.serial, "method": method, "params": params}
        stream = self.process
        stream.stdin.write(json.dumps(message).encode() + b"\n")
        stream.stdin.flush()
        end = time.monotonic() + 90
        while True:
            offset = 0
            while (at := self.pending.find(b"\n", offset)) < 0:
                remaining = end - time.monotonic()
                if remaining <= 0 or not select.select([stream.stdout], [], [], remaining)[0]:
                    raise subprocess.TimeoutExpired(stream.args, 90)
                chunk = os.read(stream.stdout.fileno(), 65536)
                if not chunk:
                    raise RuntimeError(f"MCP ended during {method}")
                offset = len(self.pending)
                self.pending.extend(chunk)
            answer = json.loads(self.pending[:at])
            del self.pending[:at + 1]
            if "id" not in answer and "method" in answer:
                continue  # Server notification, e.g. the tool list changed.
            if answer.get("id") != self.serial or "result" not in answer:
                raise RuntimeError(f"Unexpected MCP reply to {method}: {answer.get('error', answer.get('id'))}")
            return answer["result"]

    def call(self, tool, arguments, picture):
        if self.process is None:
            self.process = subprocess.Popen([self.command, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
            self.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "trial", "version": "1"}})
            self.process.stdin.write(b'{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
        # Match CallCommand.swift, including full reads, multipart plans and their nonzero exit on failure.
        if tool == "get_window_state":
            arguments.setdefault("full", True)
        result = self.request("tools/call", {"name": tool, "arguments": arguments})
        return reply(tool, result, picture)


def reply(tool, result, picture):
    lines = []
    failed = result.get("isError", False)
    for part in result["content"]:
        if part["type"] == "image":
            with open(picture, "wb", opener=lambda path, flags: os.open(path, flags, 0o600)) as file:
                file.write(base64.b64decode(part["data"], validate=True))
            lines.append(str(picture))
        else:
            lines.append(part["text"])
    text = "".join(line + "\n" for line in lines)
    if failed:
        return {"status": 1, "out": "", "error": text.strip()}
    stopped = tool == "run_actions" and "failed" in json.loads(lines[0])
    return {"status": int(stopped), "out": text, "error": ""}
