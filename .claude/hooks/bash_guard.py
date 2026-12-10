#!/usr/bin/env python3
"""PreToolUse guard for Bash: a deny-list of commands that hurt other agents
working in the same repository (LLL-942).

Refused:

- `git stash` (except `list` and `show`): the stash stack is shared by every
  worktree and session. Set work aside with a WIP commit.
- `git push --force`, `-f`, `--force-with-lease`, `+refspec`, `--mirror`:
  refs are shared; a force-push rewrites what another agent builds on.
- `git push` that updates `main` (or `master`): an explicit `main` refspec,
  `--all`, or a refspec-less push while `main` is checked out.
- `pkill`/`killall` naming lll: every worktree's binary has the same path, so
  the pattern kills siblings' servers.
- `go clean -cache` / `-modcache`: the Go caches are shared by every worktree.
- `gh pr merge --delete-branch`/`-d`: fails from a worktree once main is
  checked out elsewhere (merge-gate).
- `lis format` with no path: rewrites the whole project (LLL-461).

Pushing a feature branch, `git worktree add/remove`, and everything else pass.
The command is split into simple commands at `;`, `&&`, `||`, `|`, newlines
and subshell parentheses; `bash -c`/`sh -c`/`eval` strings are checked too.
Heredoc bodies and quoted arguments are data, not commands.
"""

import json
import os
import re
import shlex
import subprocess
import sys

SEPARATORS = {";", "&&", "||", "|", "&", "(", ")", "|&", ";;", "\n"}
WRAPPERS = {"command", "builtin", "exec", "nohup", "time", "sudo", "env", "nice"}
SHELLS = {"bash", "sh", "zsh"}
PROTECTED = {"main", "master"}

HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")


def strip_heredocs(command):
    """Drop heredoc bodies so their lines are not read as commands."""
    out = []
    pending = []
    for line in command.split("\n"):
        if pending:
            if line.strip() == pending[0]:
                pending.pop(0)
            continue
        out.append(line)
        pending.extend(m.group(2) for m in HEREDOC.finditer(line))
    return "\n".join(out)


def tokens(command):
    lex = shlex.shlex(strip_heredocs(command), posix=True, punctuation_chars=True)
    lex.whitespace = " \t\r"
    lex.wordchars += "$:+@%^,./-=~*?[]{}"
    try:
        return list(lex)
    except ValueError:
        # Unbalanced quotes: fall back to a plain split rather than allow
        # everything.
        return command.replace(";", " ; ").replace("&&", " && ").split()


def simple_commands(command):
    current = []
    for tok in tokens(command):
        if tok in SEPARATORS or tok == "$" or set(tok) <= set(";&|()\n"):
            if current:
                yield current
            current = []
        else:
            current.append(tok)
    if current:
        yield current


def unwrap(argv):
    """Drop env assignments and wrapper commands in front of the real one."""
    i = 0
    while i < len(argv):
        word = argv[i]
        if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", word):
            i += 1
        elif os.path.basename(word) in WRAPPERS:
            i += 1
            # skip the wrapper's own options (env -i, nice -n 5, sudo -u x)
            while i < len(argv) and argv[i].startswith("-"):
                i += 2 if argv[i] in ("-n", "-u") else 1
        else:
            break
    return argv[i:]


def git_split(argv, cwd):
    """Return (repo_dir, subcommand, args) for a git argv."""
    i = 1
    repo = cwd
    while i < len(argv) and argv[i].startswith("-"):
        opt = argv[i]
        if opt == "-C" and i + 1 < len(argv):
            repo = os.path.join(repo, argv[i + 1])
            i += 2
        elif opt in ("-c", "--git-dir", "--work-tree", "--namespace") and i + 1 < len(argv):
            i += 2
        else:
            i += 1
    if i >= len(argv):
        return repo, None, []
    return repo, argv[i], argv[i + 1:]


def current_branch(repo):
    try:
        out = subprocess.run(
            ["git", "-C", repo, "symbolic-ref", "--quiet", "--short", "HEAD"],
            capture_output=True,
            text=True,
            timeout=5,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    return out.stdout.strip() if out.returncode == 0 else None


def dest_of(refspec, repo):
    ref = refspec.lstrip("+")
    dest = ref.split(":", 1)[1] if ":" in ref else ref
    if dest == "HEAD" or (dest == "" and ":" not in ref):
        return current_branch(repo) or dest
    if dest.startswith("refs/heads/"):
        dest = dest[len("refs/heads/"):]
    return dest


def check_push(args, repo):
    positional = []
    skip_next = False
    for a in args:
        if skip_next:
            skip_next = False
            continue
        if a in ("-f", "--force", "--mirror") or a.startswith("--force"):
            return "force-push rewrites refs other agents build on; push a new branch instead"
        if re.match(r"^-[a-zA-Z]*f[a-zA-Z]*$", a):
            return "force-push rewrites refs other agents build on; push a new branch instead"
        if a == "--all":
            return "`git push --all` pushes main; push your feature branch by name"
        if a in ("--repo", "-o", "--push-option", "--receive-pack", "--exec"):
            skip_next = True
            continue
        if a.startswith("-"):
            continue
        positional.append(a)
    refspecs = positional[1:]
    for spec in refspecs:
        if spec.startswith("+"):
            return f"`{spec}` is a force-push refspec; push without `+`"
        if dest_of(spec, repo) in PROTECTED:
            return f"`{spec}` pushes to main; push a feature branch and open a pull request"
    if not refspecs:
        branch = current_branch(repo)
        if branch in PROTECTED:
            return f"`git push` with {branch} checked out pushes {branch}; push a feature branch"
    return None


def check(argv, cwd, depth=0):
    argv = unwrap(argv)
    if not argv:
        return None
    name = os.path.basename(argv[0])

    if name in SHELLS and depth < 3:
        for i, a in enumerate(argv[1:], 1):
            if a == "-c" or (a.startswith("-") and "c" in a and not a.startswith("--")):
                if i + 1 < len(argv):
                    return check_string(argv[i + 1], cwd, depth + 1)
        return None
    if name == "eval" and depth < 3:
        return check_string(" ".join(argv[1:]), cwd, depth + 1)

    if name == "git":
        repo, sub, args = git_split(argv, cwd)
        if sub == "stash":
            if args[:1] in (["list"], ["show"]):
                return None
            return (
                "`git stash` uses the stack every worktree and session shares; "
                "make a WIP commit on your branch instead (parallel-work)"
            )
        if sub == "push":
            return check_push(args, repo)
        return None

    if name in ("pkill", "killall"):
        if any("lll" in a for a in argv[1:]):
            return (
                f"`{name}` matching lll kills every worktree's server (same binary "
                "path); kill only PIDs you started"
            )
        return None

    if name == "go":
        rest = argv[1:]
        while rest[:1] == ["-C"]:
            rest = rest[2:]
        if rest[:1] == ["clean"] and any(a in ("-cache", "-modcache") for a in rest[1:]):
            return (
                "`go clean -cache`/`-modcache` empties the cache every worktree "
                "builds from; use `mise run go-cache-trim`"
            )
        return None

    if name == "gh":
        if argv[1:3] == ["pr", "merge"] and any(
            a in ("--delete-branch", "-d") or a.startswith("--delete-branch=") for a in argv[3:]
        ):
            return (
                "`gh pr merge --delete-branch` fails from a worktree; merge without it "
                "and delete the branch with `git push origin --delete <branch>`"
            )
        return None

    if name == "lis" and argv[1:2] == ["format"]:
        paths = [a for a in argv[2:] if not a.startswith("-")]
        if not paths:
            return "`lis format` without a path rewrites the whole project; name each file"
        return None

    return None


def check_string(command, cwd, depth=0):
    for argv in simple_commands(command):
        reason = check(argv, cwd, depth)
        if reason:
            return reason
    return None


def decide(payload):
    if payload.get("tool_name") not in (None, "Bash"):
        return None
    command = (payload.get("tool_input") or {}).get("command") or ""
    cwd = payload.get("cwd") or os.getcwd()
    reason = check_string(command, cwd)
    if reason:
        return f"Refused by .claude/hooks/bash_guard.py: {reason}."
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
