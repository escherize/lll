"""`mise run worktree-reap` removes only finished agent worktrees (LLL-949).

Every case runs scripts/worktree_reap.py against a throwaway repository: a
bare "origin", a clone standing in for the main checkout, and worktrees under
its .claude/worktrees. A fake `gh` on PATH answers `gh pr list --state merged`
for the squash-merge case. Nothing here touches the real .claude/worktrees.
"""

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REAP = Path(__file__).resolve().parent / "worktree_reap.py"


class WorktreeReap(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="lll-worktree-reap-")).resolve()
        self.addCleanup(shutil.rmtree, self.tmp, ignore_errors=True)
        bin_dir = self.tmp / "bin"
        bin_dir.mkdir()
        self.prs_file = self.tmp / "prs.json"
        self.prs_file.write_text("[]")
        gh = bin_dir / "gh"
        gh.write_text(f"#!/bin/sh\ncat '{self.prs_file}'\n")
        gh.chmod(0o755)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "WORKTREE_REAP_"))}
        self.env.update(
            PATH=f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
            HOME=str(self.tmp),
            GIT_CONFIG_GLOBAL=os.devnull,
            GIT_CONFIG_NOSYSTEM="1",
            GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.invalid",
            GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.invalid",
        )
        self.origin = self.tmp / "origin.git"
        self.main = self.tmp / "main"
        self.root = self.main / ".claude" / "worktrees"
        self.git("init", "--quiet", "--bare", "-b", "main", str(self.origin), cwd=self.tmp)
        self.git("clone", "--quiet", str(self.origin), str(self.main), cwd=self.tmp)
        (self.main / ".gitignore").write_text(".claude/\ntarget/\n")
        (self.main / "f.txt").write_text("base\n")
        self.git("add", ".")
        self.git("commit", "--quiet", "-m", "base")
        self.git("push", "--quiet", "-u", "origin", "main")

    def git(self, *args, cwd=None):
        r = subprocess.run(["git", *args], cwd=cwd or self.main, env=self.env, capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, f"git {args}: {r.stderr}")
        return r.stdout.strip()

    def worktree(self, name, branch=None):
        path = self.root / name
        self.git("worktree", "add", "--quiet", "-b", branch or name, str(path), "origin/main")
        return path

    def commit(self, wt, text):
        (wt / f"{text}.txt").write_text(text + "\n")
        self.git("add", ".", cwd=wt)
        self.git("commit", "--quiet", "-m", text, cwd=wt)
        return self.git("rev-parse", "HEAD", cwd=wt)

    def reap(self, *args, min_age="0"):
        env = dict(self.env, WORKTREE_REAP_MIN_AGE_HOURS=min_age)
        return subprocess.run(
            ["python3", str(REAP), *args], cwd=self.main, env=env, capture_output=True, text=True, timeout=120
        )

    def build_fleet(self):
        """One worktree per rule; returns the names that must be reaped."""
        # merged: pushed, then fast-forwarded into main. Ignored build output goes with it.
        merged = self.worktree("merged")
        self.commit(merged, "merged")
        self.git("push", "--quiet", "-u", "origin", "merged", cwd=merged)
        self.git("push", "--quiet", "origin", "merged:main", cwd=merged)
        (merged / "target").mkdir()
        (merged / "target" / "big.bin").write_text("x" * 1000)
        # never committed: sits at origin/main
        self.worktree("fresh")
        # squashed: PR squash-merged, branch deleted on origin, HEAD == PR head
        squashed = self.worktree("squashed", "fix/squashed")
        oid = self.commit(squashed, "squashed")
        self.git("push", "--quiet", "-u", "origin", "fix/squashed", cwd=squashed)
        # squashed-ahead: same, but a commit was added after the merge
        ahead = self.worktree("squashed-ahead")
        ahead_pr = self.commit(ahead, "ahead")
        self.git("push", "--quiet", "-u", "origin", "squashed-ahead", cwd=ahead)
        self.commit(ahead, "ahead-later")
        self.prs_file.write_text(json.dumps([
            {"headRefName": "fix/squashed", "headRefOid": oid},
            {"headRefName": "squashed-ahead", "headRefOid": ahead_pr},
        ]))
        self.git("push", "--quiet", "origin", "--delete", "fix/squashed", "squashed-ahead")
        self.git("fetch", "--quiet", "--prune", "origin")
        # dirty: merged, then a tracked file edited
        dirty = self.worktree("dirty")
        (dirty / "f.txt").write_text("edited\n")
        # untracked: merged, plus a new file not yet added
        untracked = self.worktree("untracked")
        (untracked / "notes.md").write_text("wip\n")
        # unpushed: a local commit, branch never pushed
        unpushed = self.worktree("unpushed")
        self.commit(unpushed, "unpushed")
        # open: pushed, not merged, branch still on origin
        opened = self.worktree("open")
        self.commit(opened, "open")
        self.git("push", "--quiet", "-u", "origin", "open", cwd=opened)
        # locked
        self.worktree("locked")
        self.git("worktree", "lock", str(self.root / "locked"))
        # a stray directory git does not know about
        (self.root / "stray").mkdir()
        (self.root / "stray" / "keep.txt").write_text("mine\n")
        return {"merged", "fresh", "squashed"}

    def test_dry_run_lists_candidates_and_removes_nothing(self):
        expected = self.build_fleet()
        before = sorted(p.name for p in self.root.iterdir())
        r = self.reap()
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("dry run", r.stdout)
        reaped = {line.split()[1].rstrip(":") for line in r.stdout.splitlines() if line.startswith("  reap ")}
        self.assertEqual(reaped, expected, r.stdout)
        self.assertEqual(sorted(p.name for p in self.root.iterdir()), before)
        for needle in (
            "dirty: uncommitted changes",
            "untracked: uncommitted changes",
            "unpushed: unpushed or unmerged commits",
            "squashed-ahead: unpushed or unmerged commits",
            "open: not merged into origin/main; origin/open still exists",
            "locked: locked",
            "stray: not a registered git worktree",
        ):
            self.assertIn(needle, r.stdout)
        self.assertNotIn(str(self.main) + ":", r.stdout)

    def test_remove_takes_only_the_candidates_and_prunes(self):
        expected = self.build_fleet()
        gone = self.worktree("deleted-by-hand")
        shutil.rmtree(gone)
        r = self.reap("--remove")
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        left = {p.name for p in self.root.iterdir()}
        self.assertEqual(
            left, {"dirty", "untracked", "unpushed", "squashed-ahead", "open", "locked", "stray"}, r.stdout
        )
        self.assertTrue(expected.isdisjoint(left))
        listed = self.git("worktree", "list", "--porcelain")
        for name in expected | {"deleted-by-hand"}:
            self.assertNotIn(str(self.root / name) + "\n", listed + "\n")
        self.assertIn(f"worktree {self.main}\n", listed + "\n")
        self.assertTrue((self.main / "f.txt").exists())
        self.assertEqual((self.root / "untracked" / "notes.md").read_text(), "wip\n")
        self.assertEqual((self.root / "dirty" / "f.txt").read_text(), "edited\n")
        # branches are kept, so commits stay reachable
        self.assertIn("merged", self.git("branch", "--list", "merged"))

    def test_recent_activity_and_a_running_process_protect_a_worktree(self):
        self.worktree("fresh")
        r = self.reap("--remove", min_age="1")
        self.assertIn("fresh: active", r.stdout)
        self.assertTrue((self.root / "fresh").is_dir())
        if not shutil.which("lsof"):
            self.skipTest("lsof missing")
        proc = subprocess.Popen(["sleep", "60"], cwd=self.root / "fresh")
        self.addCleanup(proc.wait)
        self.addCleanup(proc.kill)
        r = self.reap("--remove")
        self.assertIn("fresh: a running process has its working directory here", r.stdout)
        self.assertTrue((self.root / "fresh").is_dir())

    def test_never_removes_the_worktree_it_runs_from(self):
        wt = self.worktree("self")
        env = dict(self.env, WORKTREE_REAP_MIN_AGE_HOURS="0")
        r = subprocess.run(["python3", str(REAP), "--remove"], cwd=wt, env=env, capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("self: this run's own worktree", r.stdout)
        self.assertTrue(wt.is_dir())

    def test_bad_arguments(self):
        self.assertEqual(self.reap("--force").returncode, 2)
        self.assertEqual(self.reap(min_age="soon").returncode, 2)


if __name__ == "__main__":
    unittest.main()
