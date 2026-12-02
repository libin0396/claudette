import json
from pathlib import Path
import subprocess
import sys
import tempfile
from threading import Thread
import unittest

from bridge import Protocol, launch_args, session_env
from test_window import FAKE


class ProcessTest(unittest.TestCase):
    def test_chat_round_trip_and_gate_against_child_fixture(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp) / "project"
            project.mkdir()
            binary = Path(tmp) / "fixture-client"
            binary.write_text("#!" + sys.executable + "\n" + FAKE, encoding="utf-8")
            binary.chmod(0o700)
            env = session_env("fixture")
            check = subprocess.run(launch_args(str(binary), True), cwd=project, env=env,
                                   check=True, capture_output=True, timeout=5)
            self.assertIn(b"fixture doctor: OK", check.stdout)
            with subprocess.Popen(launch_args(str(binary)), cwd=project, env=env,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
                observed = []
                errors = []

                def send(frame):
                    child.stdin.write((json.dumps(frame) + "\n").encode())
                    child.stdin.flush()

                p = Protocol(send, lambda *v: observed.append(v))

                def run():
                    try:
                        p.initialize()
                        for line in child.stdout:
                            p.inbound(json.loads(line))
                            if p.ready and p.finished is False and len(observed) == 1:
                                p.prompt("测试假项目")
                            for rid in tuple(p.pending):
                                self.assertFalse((project / "must-not-exist").exists())
                                self.assertTrue(p.approve(rid, rid != "two"))
                            if ("assistant", f"fixture cwd: {project.resolve()}") in observed and not p.busy:
                                break
                    except Exception as e:
                        errors.append(e)

                worker = Thread(target=run, daemon=True)
                worker.start()
                worker.join(5)
                if worker.is_alive() or errors:
                    child.kill()
                    worker.join(2)
                    self.fail(str(errors) or "fixture exceeded timeout")
                child.stdin.close()
                self.assertEqual(child.wait(timeout=5), 0, child.stderr.read().decode())
                self.assertIn(("assistant", f"fixture cwd: {project.resolve()}"), observed)
                self.assertEqual((project / "approved.txt").read_text(), "allowed")
                self.assertFalse((project / "must-not-exist").exists())


if __name__ == "__main__":
    unittest.main()
