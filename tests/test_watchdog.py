"""The time limit when a call of the guard's own does not return.

The deadline of a decision is checked between its steps and in its waits for
a command and for the cache lock. A system call of the guard itself is none
of those: a stat on a stalled mount blocks in the guard, not in a child. A
watchdog thread ends such a run five seconds after the time limit, with the
skip line and status 0, so the task starts.

No test can stall a mount, so the blocked call here is a write: the guard
warns on stderr about a refused ``--chain`` before it decides, and stderr is a
pipe that is full and that nobody reads.
"""

from __future__ import annotations

import os
import subprocess
import sys
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness  # noqa: E402

STRICT_FAILURE_EXIT = 78
ZEN2 = "x86_64/amd/zen2"
ZEN4 = "x86_64/amd/zen4"
TIMEOUT = 0.3
# watchdog_grace_ms of zig/main.zig, in seconds.
GRACE = 5.0
SKIP_LINE = (
    "eessi-arch-guard: skipped, TimeoutError: "
    "the time limit passed in a call that did not return\n"
)


def full_pipe():
    """A pipe that takes no more bytes: its read end and its write end."""
    read_fd, write_fd = os.pipe()
    os.set_blocking(write_fd, False)
    try:
        while True:
            os.write(write_fd, b"x" * 4096)
    except BlockingIOError:
        pass
    # The flag is on the open file, which the guard inherits: without this
    # its write would fail instead of blocking.
    os.set_blocking(write_fd, True)
    return read_fd, write_fd


class WatchdogTests(unittest.TestCase):
    def setUp(self):
        self.site = harness.Site()
        self.addCleanup(self.site.close)
        for cpu in (ZEN2, ZEN4):
            self.site.add_cpu(cpu)
            self.site.add_module(cpu, "R/4.4.2")
        self.site.write_cpuinfo("zen2")
        self.env = harness.base_env(self.site, ZEN4, ["R/4.4.2"], gpu="none")

    def run_blocked(self, args):
        """Run the guard with a stderr it blocks on; status, stdout, seconds."""
        read_fd, write_fd = full_pipe()
        self.addCleanup(os.close, read_fd)
        try:
            started = time.monotonic()
            proc = subprocess.run(
                [*harness.GUARD_ARGV, "--timeout", str(TIMEOUT), "--chain", "relative", *args],
                env=self.env,
                stdout=subprocess.PIPE,
                stderr=write_fd,
                encoding="utf-8",
                timeout=60,
                check=False,
            )
            elapsed = time.monotonic() - started
        finally:
            os.close(write_fd)
        return proc.returncode, proc.stdout, elapsed

    def test_a_blocked_call_ends_as_a_skip_after_the_time_limit(self):
        # strict flag, expected status
        for strict, code in (([], 0), (["--strict"], STRICT_FAILURE_EXIT)):
            with self.subTest(strict=strict):
                status, stdout, elapsed = self.run_blocked(strict)
                self.assertEqual(status, code)
                self.assertEqual(stdout, "print " + SKIP_LINE)
                self.assertGreaterEqual(elapsed, TIMEOUT + GRACE - 0.5)
                self.assertLess(elapsed, TIMEOUT + GRACE + 15.0)
        self.assertEqual(harness.log_lines(self.site.log), [])

    def test_a_blocked_stderr_in_shell_mode_ends_without_the_line(self):
        # --shell sends the skip line to stderr, the pipe that is full: the
        # watchdog leaves the line out and still ends the run with status 0.
        status, stdout, elapsed = self.run_blocked(["--shell"])
        self.assertEqual(status, 0)
        self.assertEqual(stdout, "")
        self.assertLess(elapsed, TIMEOUT + GRACE + 15.0)

    def test_the_watchdog_leaves_a_decision_in_time_alone(self):
        proc = harness.run_guard(self.env, ["--timeout", "30"])
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("EESSI_SOFTWARE_SUBDIR=%s" % ZEN2, proc.stdout)
        self.assertNotIn("skipped", proc.stdout)


if __name__ == "__main__":
    unittest.main()
