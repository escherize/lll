#!/usr/bin/env python3
"""PreToolUse guard for Edit, Write and NotebookEdit (LLL-941).

Refuses a file edit when the target:

- is in the primary checkout (work happens in a worktree);
- is in this repository but outside the session's own worktree (another
  worktree, or the primary checkout seen from a worktree; LLL-413);
- is under `.private/` (the archived sidecar);
- is under `target/`, except `target/verify/` (compiler output; evidence goes
  in `target/verify/<KEY>/`).

Paths outside the repository and its worktrees (the scratchpad, Claude's
memory directory, /tmp) are allowed. The session's worktree is the Git
toplevel of the hook's `cwd`. Set LLL_EDIT_GUARD=off in the environment that
starts Claude Code to turn the guard off for a session.

Input is the hook JSON on stdin. A refusal is printed as a PreToolUse
`deny` decision; anything else prints nothing and exits 0.
"""

import json
import os
import subprocess
import sys


def git(cwd, *args):
    try:
        out = subprocess.run(
            ["git", "-C", cwd, *args],
            capture_output=True,
            text=True,
            timeout=5,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if out.returncode != 0:
        return None
    return out.stdout.strip()


def real(path):
    return os.path.realpath(path)


def under(path, root):
    return path == root or path.startswith(root.rstrip(os.sep) + os.sep)


def worktree_roots(cwd):
    roots = []
    listing = git(cwd, "worktree", "list", "--porcelain") or ""
    for line in listing.splitlines():
        if line.startswith("worktree "):
            roots.append(real(line[len("worktree "):]))
    return roots


def target_path(tool_input):
    return tool_input.get("file_path") or tool_input.get("notebook_path") or ""


def decide(payload):
    """Return a refusal reason, or None to allow."""
    if os.environ.get("LLL_EDIT_GUARD") == "off":
        return None
    cwd = payload.get("cwd") or os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    raw = target_path(payload.get("tool_input") or {})
    if not raw:
        return None
    if not os.path.isabs(raw):
        raw = os.path.join(cwd, raw)
    path = real(raw)

    top = git(cwd, "rev-parse", "--show-toplevel")
    if top is None:
        return None
    top = real(top)
    git_dir = git(cwd, "rev-parse", "--absolute-git-dir")
    common = git(cwd, "rev-parse", "--path-format=absolute", "--git-common-dir")
    if git_dir is None or common is None:
        return None
    primary = real(os.path.dirname(real(common)))
    in_primary = real(git_dir) == real(common)

    repo_roots = [primary] + worktree_roots(cwd)
    in_repo = any(under(path, r) for r in repo_roots)

    if in_primary and in_repo:
        return (
            f"Refused: {path} is in the primary checkout ({primary}). "
            "Edit in a worktree: `git worktree add .claude/worktrees/<name> "
            "-b <branch> origin/main`, then work there. "
            "See .claude/skills/parallel-work/SKILL.md."
        )
    if in_repo and not under(path, top):
        return (
            f"Refused: {path} is outside this session's worktree ({top}). "
            "Edit only files under your own worktree; another worktree or the "
            "primary checkout belongs to someone else (LLL-413)."
        )
    if not in_repo:
        return None

    rel = os.path.relpath(path, top)
    parts = rel.split(os.sep)
    if ".private" in parts:
        return (
            f"Refused: {rel} is under .private/, the archived read-only "
            f"sidecar. New work goes on the lll board. Worktree: {top}."
        )
    if parts[0] == "target" and not (len(parts) > 1 and parts[1] == "verify"):
        return (
            f"Refused: {rel} is under target/, which the compiler generates. "
            f"Only target/verify/<KEY>/ takes hand-written evidence. Worktree: {top}."
        )
    return None


def main():
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return 0
    reason = decide(payload)
    if reason:
        json.dump(
            {
                "hookSpecificOutput": {
                    "hookEventName": "PreToolUse",
                    "permissionDecision": "deny",
                    "permissionDecisionReason": reason,
                }
            },
            sys.stdout,
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
