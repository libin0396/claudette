import json
from pathlib import Path
import tempfile
import unittest

from bridge import Protocol, launch_args, session_env, validate_project


def request(rid, tool="Bash", data=None):
    return {"type": "control_request", "request_id": rid, "request": {
        "subtype": "can_use_tool", "tool_name": tool,
        "input": data if data is not None else {"command": "pwd"}}}


class BridgeTest(unittest.TestCase):
    def setUp(self):
        self.sent, self.events = [], []
        self.p = Protocol(self.sent.append, lambda *v: self.events.append(v))

    def begin(self):
        self.p.initialize()
        self.assertEqual(self.sent[-1]["request"]["subtype"], "initialize")
        self.assertFalse(self.p.prompt("not ready"))
        self.p.inbound({"type": "control_response", "response": {
            "subtype": "success", "request_id": "desktop-init", "response": {}}})
        self.assertTrue(self.p.prompt("查看项目"))
        self.assertFalse(self.p.prompt("while running"))

    def test_session_and_single_permission(self):
        self.begin()
        self.p.inbound(request("1"))
        self.assertIn(("approval", ("1", "Bash", '{\n  "command": "pwd"\n}')), self.events)
        self.assertEqual(len(self.sent), 2)
        self.assertTrue(self.p.approve("1", True))
        self.assertEqual(self.sent[-1]["response"]["response"], {
            "behavior": "allow", "updatedInput": {"command": "pwd"}})
        self.assertFalse(self.p.approve("1", True))
        self.p.inbound(request("1"))
        self.assertEqual(len(self.sent), 3)
        self.p.inbound(request("2"))
        self.assertTrue(self.p.approve("2", False))
        self.assertEqual(self.sent[-1]["response"]["response"]["behavior"], "deny")

    def test_cancel_never_approves_old_id(self):
        self.begin()
        self.p.inbound(request("1"))
        self.p.inbound({"type": "control_cancel_request", "request_id": "1"})
        self.assertIn(("clear", "1"), self.events)
        self.assertFalse(self.p.approve("1", True))
        self.p.inbound(request("2"))
        self.p.close()
        self.assertFalse(self.p.approve("2", True))
        self.assertEqual(len(self.sent), 2)

    def test_unknown_and_oversized_requests_denied(self):
        self.begin()
        self.p.inbound(request("external", "AttachOtherHost"))
        self.assertEqual(self.sent[-1]["response"]["response"]["behavior"], "deny")
        self.p.inbound(request("long", "Write", {"content": "x" * 20001}))
        self.assertEqual(self.sent[-1]["response"]["response"]["behavior"], "deny")
        self.assertFalse(self.p.pending)

    def test_assistant_and_second_turn(self):
        self.begin()
        self.p.inbound({"type": "assistant", "message": {"content": [
            {"type": "text", "text": "已完成"}, {"type": "tool_use", "name": "Bash"}]}})
        self.assertIn(("assistant", "已完成"), self.events)
        self.p.inbound({"type": "result", "subtype": "success"})
        self.assertTrue(self.p.prompt("下一条"))

    def test_env_and_arguments(self):
        env = session_env("bob@example.test", {
            "HOME": "/tmp/fixture", "SSH_AUTH_SOCK": "/tmp/agent",
            "ANTHROPIC_API_KEY": "never-forward", "CLAUDETTE_SSH": "ignored",
            "CLAUDETTE_LOG": "ignored", "CLAUDE_CONFIG_DIR": "ignored",
        })
        self.assertEqual(env["CLAUDETTE_FORWARD_CLAUDE_ENV"], "false")
        self.assertEqual(env["CLAUDETTE_FORWARD_ENV"], ",")
        self.assertEqual(env["CLAUDETTE_LOG"], "/dev/null")
        self.assertIn("StrictHostKeyChecking=yes", env["CLAUDETTE_SSH"])
        self.assertNotIn("never-forward", env.values())
        for invalid in ["", "-F", "name with space", "user@-host", "host;name"]:
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                session_env(invalid, {})
        args = launch_args("/tmp/test")
        self.assertIn("--setting-sources=", args)
        self.assertIn("--strict-mcp-config", args)
        self.assertIn("--permission-mode=default", args)
        ask = json.loads(next(v.split("=", 1)[1] for v in args if v.startswith("--settings=")))
        self.assertEqual(set(ask["permissions"]["ask"]),
                         {"mcp__cc__Bash", "mcp__cc__Edit", "mcp__cc__Write", "mcp__cc__NotebookEdit"})

    def test_project(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(validate_project(d), str(Path(d).resolve()))
            with self.assertRaises(FileNotFoundError):
                validate_project(d + "/missing")
        for invalid in ["", "/", str(Path.home())]:
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                validate_project(invalid)


if __name__ == "__main__":
    unittest.main()
