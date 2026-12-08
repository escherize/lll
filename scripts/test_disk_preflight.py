"""The gate stops at the start when the disk is nearly full (LLL-920).

scripts/disk_preflight.py runs as `mise run disk-check`, which build and test
depend on. These tests simulate free space with GATE_FREE_GB; none fills a
disk. The gate cases run the real `mise run gate` and are skipped without
mise: under the threshold it must stop at disk-check before anything builds.

scripts/go_cache_trim.sh is exercised on a fake cache directory named through
GOCACHE, never on the real one.
"""

import os
import shutil
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
PREFLIGHT = REPO / "scripts" / "disk_preflight.py"
TRIM = REPO / "scripts" / "go_cache_trim.sh"


def env(**extra):
    e = {k: v for k, v in os.environ.items() if not k.startswith("GATE_")}
    e.update(extra)
    return e


def preflight(**extra):
    return subprocess.run(
        ["python3", str(PREFLIGHT)], capture_output=True, text=True, env=env(**extra), timeout=60
    )


class Preflight(unittest.TestCase):
    def test_stops_under_the_threshold_and_says_what_to_do(self):
        r = preflight(GATE_FREE_GB="1")
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        for needle in (
            "STOP. 1.0 GB free",
            "simulated by GATE_FREE_GB",
            "Go build cache",
            "worktree",
            "at least 10 GB free (GATE_MIN_FREE_GB)",
            "mise run go-cache-trim",
            "mise run worktree-reap",
            "tmutil listlocalsnapshots /",
        ):
            self.assertIn(needle, r.stderr)

    def test_passes_above_the_threshold(self):
        r = preflight(GATE_FREE_GB="50")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("50.0 GB free", r.stdout)
        self.assertIn("threshold 10 GB", r.stdout)

    def test_threshold_is_overridable(self):
        self.assertEqual(preflight(GATE_FREE_GB="1", GATE_MIN_FREE_GB="0.5").returncode, 0)
        self.assertEqual(preflight(GATE_FREE_GB="50", GATE_MIN_FREE_GB="60").returncode, 1)
        off = preflight(GATE_FREE_GB="0", GATE_MIN_FREE_GB="0")
        self.assertEqual(off.returncode, 0)
        self.assertIn("off", off.stdout)

    def test_a_bad_setting_is_an_error_not_a_pass(self):
        for name in ("GATE_MIN_FREE_GB", "GATE_FREE_GB"):
            for bad in ("ten", "-1", "nan", "inf"):
                r = preflight(**{name: bad})
                self.assertEqual(r.returncode, 2, f"{name}={bad}: {r.stdout}{r.stderr}")
                self.assertIn(name, r.stderr)

    def test_measures_the_real_disk(self):
        # A tiny threshold so the test does not depend on this machine's disk.
        r = preflight(GATE_MIN_FREE_GB="0.001")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("GB free on /", r.stdout)
        self.assertNotIn("simulated", r.stdout)
        self.assertIn(str(REPO), r.stdout)


@unittest.skipUnless(shutil.which("mise"), "mise not on PATH")
class Gate(unittest.TestCase):
    def test_gate_stops_before_building_under_the_threshold(self):
        # GATE_LOG keeps this inner gate off the outer gate's target/gate.log.
        log = Path(tempfile.mkdtemp(prefix="lll-gatelog-")) / "gate.log"
        self.addCleanup(shutil.rmtree, log.parent, True)
        r = subprocess.run(
            ["mise", "run", "gate"], cwd=REPO, capture_output=True, text=True,
            env=env(GATE_FREE_GB="1", GATE_LOG=str(log)), timeout=120,
        )
        out = r.stdout + r.stderr
        self.assertEqual(r.returncode, 1, out)
        # LLL-943: the gate records its own result, last on stdout and in its
        # log, so `mise run gate | tail` and `tail -1 target/gate.log` both
        # show the real exit, not tail's.
        self.assertEqual(r.stdout.splitlines()[-1], "GATE_EXIT=1", out)
        text = log.read_text()
        self.assertEqual(text.splitlines()[-1], "GATE_EXIT=1", text)
        self.assertIn("STOP. 1.0 GB free", text)
        self.assertIn("[disk-check]", out)
        self.assertIn("STOP. 1.0 GB free", out)
        # Nothing after the check ran: no build, no unit tests, no e2e.
        for task in ("[build]", "[test]", "[e2e]"):
            self.assertNotIn(task, out)
        self.assertNotIn("gate green", out)

    def test_build_and_test_depend_on_the_check(self):
        for task in ("build", "test"):
            r = subprocess.run(
                ["mise", "tasks", "deps", task], cwd=REPO, capture_output=True, text=True, timeout=60
            )
            self.assertIn("disk-check", r.stdout, f"{task}: {r.stdout}{r.stderr}")


GO_README = """This directory holds cached build artifacts from the Go build system.
Run "go clean -cache" if the directory is getting too large.
"""


@unittest.skipUnless(shutil.which("go"), "go not on PATH")
class Trim(unittest.TestCase):
    def setUp(self):
        self.cache = Path(tempfile.mkdtemp(prefix="lll-gocache-"))
        self.addCleanup(shutil.rmtree, self.cache, True)

    def put(self, name, minutes_old, body="x"):
        p = self.cache / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(body)
        t = time.time() - minutes_old * 60
        os.utime(p, (t, t))
        return p

    def trim(self, **extra):
        e = env(GOCACHE=str(self.cache), **extra)
        return subprocess.run(["sh", str(TRIM)], capture_output=True, text=True, env=e, timeout=60)

    def test_deletes_only_entries_unused_for_two_hours(self):
        readme = self.put("README", 600, GO_README)
        trimtxt = self.put("trim.txt", 600, "0")
        testexpire = self.put("testexpire.txt", 600, "0")
        old = self.put("ab/old-a", 180)
        recent = self.put("ab/recent-a", 90)
        fresh = self.put("cd/fresh-d", 0)
        r = self.trim()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertFalse(old.exists())
        for kept in (readme, trimtxt, testexpire, recent, fresh):
            self.assertTrue(kept.exists(), kept)
        self.assertTrue((self.cache / "ab").is_dir())
        self.assertIn("deleted 1 files", r.stdout)

    def test_refuses_an_age_under_two_hours(self):
        self.put("README", 0, GO_README)
        old = self.put("ab/old-a", 90)
        r = self.trim(GO_CACHE_TRIM_MINUTES="60")
        self.assertEqual(r.returncode, 2)
        self.assertTrue(old.exists())

    def test_refuses_a_directory_that_is_not_a_go_cache(self):
        old = self.put("notes.txt", 600)
        r = self.trim()
        self.assertEqual(r.returncode, 1)
        self.assertIn("refusing", r.stderr)
        self.assertTrue(old.exists())


if __name__ == "__main__":
    unittest.main()
