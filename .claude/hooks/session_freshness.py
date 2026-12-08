#!/usr/bin/env python3
"""SessionStart: warn when this checkout is behind origin/main (LLL-939).

Claude Code loads `.claude/skills` and AGENTS.md from the checkout it starts
in. On 2026-12-08 the primary checkout was 215 commits behind origin/main and
agents followed guidance that origin had already corrected. This hook fetches
origin/main, then reports:

- how many commits HEAD and local `main` lack from origin/main;
- whether the `lll` on PATH is older than the version origin/main ships
  (`lisette.toml`).

It prints nothing when everything is current. A failed fetch (offline, lock
contention with a sibling session) is reported once and does not block the
session. LLL_FRESHNESS_FETCH=0 skips the fetch and compares with the
origin/main already present; LLL_FRESHNESS_LLL names the lll binary to ask
(tests point it at a stub).
"""

import json
import os
import re
import shutil
import subprocess
import sys

FETCH_TIMEOUT = 8


def run(cmd, cwd, timeout=5):
    try:
        out = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        return None
    if out.returncode != 0:
        return None
    return out.stdout.strip()


def behind(cwd, ref):
    out = run(["git", "rev-list", "--count", f"{ref}..origin/main"], cwd)
    return int(out) if out and out.isdigit() else None


def version_tuple(text):
    m = re.search(r"(\d+)\.(\d+)\.(\d+)", text or "")
    return tuple(int(x) for x in m.groups()) if m else None


def lll_check(cwd):
    manifest = run(["git", "show", "origin/main:lisette.toml"], cwd)
    if manifest is None:
        return None
    m = re.search(r'^version\s*=\s*"([^"]+)"', manifest, re.M)
    if not m:
        return None
    latest = version_tuple(m.group(1))
    binary = os.environ.get("LLL_FRESHNESS_LLL") or shutil.which("lll")
    if not binary:
        return None
    have = version_tuple(run([binary, "--version"], cwd))
    if latest and have and have < latest:
        return (
            f"`lll` on PATH is {'.'.join(map(str, have))}; origin/main ships "
            f"{m.group(1)}. Skills from `lll skill get` may be out of date "
            "(`brew upgrade lll`)."
        )
    return None


def report(cwd):
    if run(["git", "rev-parse", "--is-inside-work-tree"], cwd) != "true":
        return []
    notes = []
    if os.environ.get("LLL_FRESHNESS_FETCH") != "0":
        try:
            fetched = subprocess.run(
                ["git", "fetch", "--quiet", "--no-tags", "origin", "main"],
                cwd=cwd,
                capture_output=True,
                text=True,
                timeout=FETCH_TIMEOUT,
            ).returncode == 0
        except (OSError, subprocess.SubprocessError):
            fetched = False
        if not fetched:
            notes.append(
                "`git fetch origin main` failed; the counts below compare with "
                "the last fetched origin/main."
            )
    if run(["git", "rev-parse", "--verify", "--quiet", "origin/main"], cwd) is None:
        return []

    branch = run(["git", "symbolic-ref", "--quiet", "--short", "HEAD"], cwd) or "HEAD"
    head_behind = behind(cwd, "HEAD")
    lines = []
    if head_behind:
        lines.append(
            f"This checkout ({branch}) is {head_behind} commits behind origin/main. "
            "AGENTS.md and .claude/skills here may be stale: read guidance from "
            "origin/main (`git show origin/main:<path>`) and branch new work from "
            "origin/main."
        )
    if branch != "main" and run(["git", "rev-parse", "--verify", "--quiet", "main"], cwd):
        main_behind = behind(cwd, "main")
        if main_behind:
            lines.append(
                f"Local `main` is {main_behind} commits behind origin/main; sessions "
                "started in the primary checkout read that stale tree."
            )
    stale_lll = lll_check(cwd)
    if stale_lll:
        lines.append(stale_lll)
    if not lines:
        return []
    return notes + lines


def main():
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        payload = {}
    cwd = payload.get("cwd") or os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
    lines = report(cwd)
    if not lines:
        return 0
    text = "Freshness check (LLL-939):\n- " + "\n- ".join(lines)
    json.dump(
        {
            "systemMessage": text,
            "hookSpecificOutput": {
                "hookEventName": "SessionStart",
                "additionalContext": text,
            },
        },
        sys.stdout,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
