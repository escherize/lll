"""The Claude Code hooks in .claude/hooks (LLL-939, LLL-941, LLL-942).

Each test feeds a hook the JSON Claude Code sends on stdin and checks the
decision it prints. Repositories are built in temp directories: a primary
checkout with two worktrees, and a bare "origin" that moves ahead. Nothing
touches this checkout's refs or the network.
"""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
HOOKS = REPO / ".claude" / "hooks"


def hook_env(**extra):
    env = {
        k: v
        for k, v in os.environ.items()
        if not k.startswith(("GIT_", "LLL_", "CLAUDE_"))
    }
    env.update(
        GIT_AUTHOR_NAME="t",
        GIT_AUTHOR_EMAIL="t@example.invalid",
        GIT_COMMITTER_NAME="t",
        GIT_COMMITTER_EMAIL="t@example.invalid",
        GIT_CONFIG_GLOBAL=os.devnull,
        GIT_CONFIG_NOSYSTEM="1",
    )
    env.update(extra)
    return env


def run_hook(name, payload, **env):
    out = subprocess.run(
        [sys.executable, str(HOOKS / name)],
        input=json.dumps(payload),
        capture_output=True,
        text=True,
        env=hook_env(**env),
        timeout=60,
    )
    if out.returncode != 0:
        raise AssertionError(f"{name} exited {out.returncode}: {out.stderr}")
    return json.loads(out.stdout) if out.stdout.strip() else None


def denied(result):
    return (
        result is not None
        and result["hookSpecificOutput"]["permissionDecision"] == "deny"
    )


def git(cwd, *args):
    subprocess.run(
        ["git", "-C", str(cwd), *args],
        check=True,
        capture_output=True,
        env=hook_env(),
    )


def commit(cwd, msg):
    git(cwd, "commit", "--allow-empty", "-q", "-m", msg)


class Repos(unittest.TestCase):
    """A primary checkout on main with worktrees `mine` and `other`."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        base = Path(os.path.realpath(self._tmp.name))
        self.base = base
        self.primary = base / "lll"
        self.primary.mkdir()
        git(self.primary, "init", "-q", "-b", "main")
        commit(self.primary, "root")
        wt = self.primary / ".claude" / "worktrees"
        self.mine = wt / "mine"
        self.other = wt / "other"
        git(self.primary, "worktree", "add", "-q", "-b", "feat/mine", str(self.mine))
        git(self.primary, "worktree", "add", "-q", "-b", "feat/other", str(self.other))
        self.outside = base / "scratch"
        self.outside.mkdir()


class EditGuard(Repos):
    def edit(self, cwd, path, tool="Edit", **env):
        key = "notebook_path" if tool == "NotebookEdit" else "file_path"
        return run_hook(
            "edit_guard.py",
            {
                "hook_event_name": "PreToolUse",
                "tool_name": tool,
                "cwd": str(cwd),
                "tool_input": {key: str(path)},
            },
            **env,
        )

    def test_edit_in_own_worktree_is_allowed(self):
        self.assertIsNone(self.edit(self.mine, self.mine / "src" / "main.lis"))
        self.assertIsNone(self.edit(self.mine, "src/main.lis", tool="Write"))

    def test_edit_outside_the_repo_is_allowed(self):
        self.assertIsNone(self.edit(self.mine, self.outside / "notes.md"))

    def test_lll_413_edit_in_primary_from_a_worktree_is_refused(self):
        # LLL-413: a subagent in a worktree wrote release.yml in the main checkout.
        target = self.primary / ".github" / "workflows" / "release.yml"
        result = self.edit(self.mine, target)
        self.assertTrue(denied(result))
        reason = result["hookSpecificOutput"]["permissionDecisionReason"]
        self.assertIn(str(self.mine), reason)

    def test_edit_in_a_sibling_worktree_is_refused(self):
        self.assertTrue(denied(self.edit(self.mine, self.other / "src" / "x.lis")))

    def test_relative_escape_is_refused(self):
        self.assertTrue(denied(self.edit(self.mine, "../other/src/x.lis")))

    def test_symlink_into_primary_is_refused(self):
        link = self.mine / "link"
        link.symlink_to(self.primary)
        self.assertTrue(denied(self.edit(self.mine, link / "AGENTS.md")))

    def test_edit_in_the_primary_checkout_is_refused(self):
        result = self.edit(self.primary, self.primary / "AGENTS.md")
        self.assertTrue(denied(result))
        self.assertIn("worktree", result["hookSpecificOutput"]["permissionDecisionReason"])

    def test_primary_session_may_still_write_outside_the_repo(self):
        self.assertIsNone(self.edit(self.primary, self.outside / "plan.md"))

    def test_private_sidecar_is_refused(self):
        self.assertTrue(denied(self.edit(self.mine, self.mine / ".private" / "notes.md")))

    def test_target_is_refused_except_verify(self):
        self.assertTrue(denied(self.edit(self.mine, self.mine / "target" / "main.go")))
        self.assertTrue(denied(self.edit(self.mine, self.mine / "target" / "verifyx.txt")))
        self.assertIsNone(
            self.edit(self.mine, self.mine / "target" / "verify" / "LLL-941" / "log.txt")
        )

    def test_notebook_edit_is_checked(self):
        self.assertTrue(
            denied(self.edit(self.mine, self.other / "n.ipynb", tool="NotebookEdit"))
        )

    def test_guard_can_be_turned_off(self):
        self.assertIsNone(
            self.edit(self.primary, self.primary / "AGENTS.md", LLL_EDIT_GUARD="off")
        )


class BashGuard(Repos):
    def bash(self, command, cwd=None):
        return run_hook(
            "bash_guard.py",
            {
                "hook_event_name": "PreToolUse",
                "tool_name": "Bash",
                "cwd": str(cwd or self.mine),
                "tool_input": {"command": command},
            },
        )

    def assertRefused(self, command, cwd=None):
        self.assertTrue(denied(self.bash(command, cwd)), f"not refused: {command!r}")

    def assertAllowed(self, command, cwd=None):
        self.assertIsNone(self.bash(command, cwd), f"refused: {command!r}")

    def test_stash_is_refused(self):
        for c in (
            "git stash",
            "git stash pop",
            "git stash push -u -m tag",
            "git -C /tmp/x stash",
            "cd web && git stash",
            "echo $(git stash)",
            "bash -c 'git stash pop'",
            "FOO=1 git stash",
        ):
            self.assertRefused(c)

    def test_stash_read_only_is_allowed(self):
        self.assertAllowed("git stash list --format='%H %gs'")
        self.assertAllowed("git stash show -p stash@{0}")

    def test_force_push_is_refused(self):
        for c in (
            "git push --force origin feat/mine",
            "git push -f origin feat/mine",
            "git push -uf origin feat/mine",
            "git push --force-with-lease origin feat/mine",
            "git push origin +feat/mine",
            "git push --mirror origin",
        ):
            self.assertRefused(c)

    def test_push_to_main_is_refused(self):
        for c in (
            "git push origin main",
            "git push origin HEAD:main",
            "git push origin feat/mine:refs/heads/main",
            "git push origin --delete main",
            "git push origin :main",
            "git push --all origin",
        ):
            self.assertRefused(c)

    def test_bare_push_on_main_is_refused(self):
        self.assertRefused("git push", cwd=self.primary)
        self.assertRefused("git push origin HEAD", cwd=self.primary)

    def test_feature_branch_push_is_allowed(self):
        for c in (
            "git push",
            "git push -u origin feat/mine",
            "git push -u origin HEAD",
            "git push origin feat/mine:feat/mine",
            "git push origin --delete feat/old",
        ):
            self.assertAllowed(c)

    def test_hq_worktree_workflow_is_allowed(self):
        for c in (
            "git worktree add .claude/worktrees/lll-1 -b feat/x origin/main",
            "git worktree remove .claude/worktrees/lll-1",
            "git worktree prune",
            "git fetch origin && git rev-list --left-right --count main...origin/main",
            "gh pr merge 12 --merge",
        ):
            self.assertAllowed(c, cwd=self.primary)

    def test_pkill_lll_is_refused(self):
        self.assertRefused('pkill -f "bin/lll up"')
        self.assertRefused("killall lll")
        self.assertAllowed("kill 12345")

    def test_go_clean_cache_is_refused(self):
        self.assertRefused("go clean -cache")
        self.assertRefused("go -C gopb clean -modcache")
        self.assertAllowed("go clean -testcache")
        self.assertAllowed("go -C gopb test ./...")

    def test_gh_merge_delete_branch_is_refused(self):
        self.assertRefused("gh pr merge 12 --merge --delete-branch")
        self.assertRefused("gh pr merge 12 -d")

    def test_pathless_lis_format_is_refused(self):
        self.assertRefused("lis format")
        self.assertRefused("lis format --check")
        self.assertAllowed("lis format src/commands/issue.lis")
        self.assertAllowed("lis format src/a.lis --check")

    def test_mentions_in_data_are_allowed(self):
        for c in (
            'git commit -m "Refuse git stash and git push --force"',
            "grep -rn 'git stash' .claude/skills",
            "echo 'never pkill -f bin/lll up'",
            "git commit -F - <<'EOF'\nNever git stash.\ngit push origin main\nEOF\n",
        ):
            self.assertAllowed(c)


class SessionFreshness(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        base = Path(os.path.realpath(self._tmp.name))
        self.origin = base / "origin.git"
        git(base, "init", "-q", "--bare", "-b", "main", str(self.origin))
        seed = base / "seed"
        git(base, "clone", "-q", str(self.origin), str(seed))
        (seed / "lisette.toml").write_text('[project]\nversion = "1.12.0"\n')
        git(seed, "add", "lisette.toml")
        commit(seed, "root")
        git(seed, "push", "-q", "origin", "HEAD:main")
        self.seed = seed
        self.clone = base / "clone"
        git(base, "clone", "-q", str(self.origin), str(self.clone))
        self.stub = base / "lll"
        self.set_lll("1.12.0")

    def set_lll(self, version):
        self.stub.write_text(f"#!/bin/sh\necho 'lll {version}'\n")
        self.stub.chmod(0o755)

    def start(self, cwd=None):
        return run_hook(
            "session_freshness.py",
            {"hook_event_name": "SessionStart", "source": "startup", "cwd": str(cwd or self.clone)},
            LLL_FRESHNESS_LLL=str(self.stub),
        )

    def test_current_checkout_is_silent(self):
        self.assertIsNone(self.start())

    def test_behind_checkout_warns_with_count(self):
        for i in range(3):
            commit(self.seed, f"ahead {i}")
        git(self.seed, "push", "-q", "origin", "HEAD:main")
        result = self.start()
        self.assertIsNotNone(result)
        text = result["hookSpecificOutput"]["additionalContext"]
        self.assertIn("3 commits behind origin/main", text)
        self.assertEqual(result["systemMessage"], text)

    def test_worktree_reports_stale_local_main(self):
        wt = self.clone.parent / "wt"
        git(self.clone, "worktree", "add", "-q", "-b", "feat/x", str(wt))
        commit(self.seed, "ahead")
        git(self.seed, "push", "-q", "origin", "HEAD:main")
        git(wt, "fetch", "-q", "origin")
        git(wt, "reset", "-q", "--hard", "origin/main")
        text = self.start(wt)["hookSpecificOutput"]["additionalContext"]
        self.assertNotIn("(feat/x) is", text)
        self.assertIn("Local `main` is 1 commits behind", text)

    def test_old_lll_binary_warns(self):
        self.set_lll("1.11.0")
        text = self.start()["hookSpecificOutput"]["additionalContext"]
        self.assertIn("1.11.0", text)
        self.assertIn("1.12.0", text)

    def test_outside_git_is_silent(self):
        self.assertIsNone(self.start(self.clone.parent))


class Settings(unittest.TestCase):
    def test_settings_wire_each_hook(self):
        settings = json.loads((REPO / ".claude" / "settings.json").read_text())
        commands = json.dumps(settings["hooks"])
        for name in ("session_freshness.py", "edit_guard.py", "bash_guard.py"):
            self.assertIn(name, commands)
            self.assertTrue((HOOKS / name).is_file())


if __name__ == "__main__":
    unittest.main()
