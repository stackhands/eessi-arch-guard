"""Numeric year frontends in the validated loaded-module list."""

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness  # noqa: E402


class SyslogHostileTargetTests(unittest.TestCase):
    def test_syslog_ignores_directory_fifo_and_oversized_socket_paths(self):
        with tempfile.TemporaryDirectory(prefix="eessi-syslog-hostile-") as tmp:
            root = Path(tmp)
            sock_dir = root / "sockdir"
            sock_dir.mkdir()
            sock_fifo = root / "sockfifo"
            os.mkfifo(sock_fifo)
            overlong = "/" + "a" * 200
            env = {
                "PATH": "/usr/bin:/bin",
                "LC_ALL": "C",
                "EESSI_ARCH_GUARD_SYSLOG_ALL": "1",
            }
            for target in (
                f"unix://{sock_dir}",
                f"journal+unix://{sock_dir}",
                f"unix://{sock_fifo}",
                f"journal+unix://{sock_fifo}",
                f"unix://{overlong}",
            ):
                with self.subTest(target=target):
                    proc = harness.run_guard(env, ["--syslog", target, "--json"])
                    self.assertEqual(proc.returncode, 0, proc.stderr)
                    self.assertEqual(proc.stderr, "")
                    doc = json.loads(proc.stdout)
                    self.assertEqual(doc["decision"], "skip")
