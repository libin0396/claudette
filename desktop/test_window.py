from pathlib import Path
import sys
import tempfile
import time
import tkinter as tk
import unittest
from unittest.mock import patch

from app import App


FAKE = '''
import json, os, pathlib, sys

def recv():
    return json.loads(input())

def send(value):
    print(json.dumps(value, separators=(",", ":")), flush=True)

if sys.argv[1:] == ["+doctor"]:
    print("fixture doctor: OK", flush=True)
    raise SystemExit(0)
assert "--permission-mode=default" in sys.argv and "--strict-mcp-config" in sys.argv
assert os.environ["CLAUDETTE_HOST"] == "fixture"
assert os.environ["CLAUDETTE_FORWARD_CLAUDE_ENV"] == "false"
assert recv()["request"]["subtype"] == "initialize"
send({"type": "control_response", "response": {"subtype": "success", "request_id": "desktop-init"}})
assert recv()["message"]["role"] == "user"
script = [("one", "Bash", {"command": "pwd"}),
          ("two", "Write", {"file_path": str(pathlib.Path.cwd() / "must-not-exist"), "content": "denied"}),
          ("three", "Write", {"file_path": str(pathlib.Path.cwd() / "approved.txt"), "content": "allowed"})]
for rid, tool, args in script:
    send({"type": "control_request", "request_id": rid, "request": {
        "subtype": "can_use_tool", "tool_name": tool, "input": args}})
    response = recv()["response"]
    assert response["request_id"] == rid
    decision = response["response"]
    if decision["behavior"] == "allow":
        assert decision["updatedInput"] == args and "updatedPermissions" not in decision
        if tool == "Write":
            pathlib.Path(args["file_path"]).write_text(args["content"])
    if rid == "two":
        assert decision["behavior"] == "deny"
send({"type": "assistant", "message": {"content": [{"type": "text", "text": "fixture cwd: " + os.getcwd()}]}})
send({"type": "result", "subtype": "success"})
for _ in sys.stdin:
    pass
'''


class WindowTest(unittest.TestCase):
    def test_doctor_chat_denial_and_local_write(self):
        try:
            root = tk.Tk()
        except tk.TclError as e:
            self.skipTest(str(e))
        with tempfile.TemporaryDirectory() as tmp, patch("app.messagebox.askokcancel", return_value=True):
            try:
                binary = Path(tmp) / "fixture-claudette"
                binary.write_text("#!" + sys.executable + "\n" + FAKE, encoding="utf-8")
                binary.chmod(0o700)
                project = Path(tmp) / "project"
                project.mkdir()
                app = App(root)
                for key, value in (("binary", binary), ("host", "fixture"), ("project", project)):
                    app.fields[key].delete(0, "end")
                    app.fields[key].insert(0, str(value))
                app.check.invoke()
                self.wait(root, lambda: app.child is None)
                self.assertEqual(app.status.get(), "连接检查通过")
                app.connect.invoke()
                self.wait(root, lambda: app.protocol and app.protocol.ready)
                app.input.insert("1.0", "测试")
                app.send_button.invoke()
                for rid, button in [("one", 0), ("two", 1), ("three", 0)]:
                    self.wait(root, lambda: rid in app.approvals)
                    self.assertFalse((project / "must-not-exist").exists())
                    app.approvals[rid].winfo_children()[button].invoke()
                self.wait(root, lambda: not app.protocol.busy)
                self.assertIn(f"fixture cwd: {project.resolve()}", app.chat.get("1.0", "end"))
                self.assertEqual((project / "approved.txt").read_text(), "allowed")
                self.assertFalse((project / "must-not-exist").exists())
                app.stop_button.invoke()
                self.wait(root, lambda: app.child is None)
            finally:
                if "app" in locals() and app.child and app.child.poll() is None:
                    app.child.kill()
                    app.child.wait(timeout=2)
                root.destroy()

    def wait(self, root, condition):
        deadline = time.monotonic() + 5
        while not condition():
            root.update()
            if time.monotonic() >= deadline:
                self.fail("GUI fixture timed out")
            time.sleep(0.01)


if __name__ == "__main__":
    unittest.main()
