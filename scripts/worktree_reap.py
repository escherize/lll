"""Remove finished agent worktrees under .claude/worktrees (LLL-949).

`mise run worktree-reap` lists each worktree under the main checkout's
.claude/worktrees and says whether it would go and why. Nothing is removed
unless you pass --remove (`mise run worktree-reap -- --remove`). On 2026-12-08
that directory held 162 worktrees (9.8 GB), 104 older than 30 days, and the
disk preflight (scripts/disk_preflight.py) refused to build.

A worktree is removed only when every check below passes:

  - it is registered with git, sits under <main checkout>/.claude/worktrees,
    and is not the main checkout or the worktree this runs from;
  - it is not locked (`git worktree lock`);
  - no running process has its working directory inside it (lsof);
  - git has seen no activity in it (HEAD, its reflog, the worktree root) for
    WORKTREE_REAP_MIN_AGE_HOURS hours (default 24), so an agent that has just
    created a worktree from origin/main and not yet committed keeps it;
  - `git status --porcelain --untracked-files=all` is empty (ignored files,
    such as target/, go with it);
  - its work is on origin, one of two ways:
      merged:    HEAD is an ancestor of origin/main, so every commit in it is
                 on origin (merge-commit PRs, fast-forwards, no commits yet);
      squashed:  its branch is gone from origin, and a merged pull request
                 (`gh pr list --state merged`) has that branch as its head at
                 exactly this HEAD, so nothing local was left unpushed.

Removal is `git worktree remove` without --force, so git refuses on its own
if anything changed since the check. Local branches are kept. After removing,
it runs `git worktree prune` for entries whose directory is already gone (the
dry run prints what `git worktree prune --dry-run` would prune).

Options:
  --remove     remove the worktrees listed as "reap"; without it, a dry run
  --no-fetch   skip `git fetch origin` (origin/main may then be stale)

Environment:
  WORKTREE_REAP_MIN_AGE_HOURS  minimum idle time in hours (default 24)

Exit status: 0 done (including "nothing to reap"), 1 a removal failed,
2 bad usage or not inside a git checkout.
"""

import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

DEFAULT_MIN_AGE_HOURS = 24.0


def git(*args, cwd=None, check=True):
    r = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True)
    if check and r.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)}: {r.stderr.strip()}")
    return r


def parse_worktrees(porcelain: str):
    entries, cur = [], {}
    for line in porcelain.splitlines() + [""]:
        if not line:
            if cur:
                entries.append(cur)
            cur = {}
            continue
        key, _, value = line.partition(" ")
        cur[key] = value if value else True
    return entries


def process_cwds():
    """Working directories of running processes, or None if lsof is missing."""
    if not shutil.which("lsof"):
        return None
    r = subprocess.run(["lsof", "-a", "-d", "cwd", "-Fn"], capture_output=True, text=True)
    return [Path(line[1:]) for line in r.stdout.splitlines() if line.startswith("n/")]


def inside(path: Path, root: Path) -> bool:
    return path == root or root in path.parents


def last_activity(wt: Path, gitdir: Path) -> float:
    stamps = []
    for p in (gitdir / "HEAD", gitdir / "logs" / "HEAD", wt):
        try:
            stamps.append(p.stat().st_mtime)
        except OSError:
            pass
    return max(stamps, default=time.time())


def size(path: Path) -> str:
    r = subprocess.run(["du", "-sh", str(path)], capture_output=True, text=True)
    return r.stdout.split("\t")[0].strip() if r.returncode == 0 and r.stdout else "?"


class MergedPRs:
    """head branch name -> set of head OIDs of merged PRs, fetched once."""

    def __init__(self, cwd):
        self.cwd, self.heads, self.error = cwd, None, None

    def has(self, branch: str, oid: str):
        if self.heads is None and self.error is None:
            if not shutil.which("gh"):
                self.error = "gh is not installed"
            else:
                r = subprocess.run(
                    ["gh", "pr", "list", "--state", "merged", "--limit", "5000",
                     "--json", "headRefName,headRefOid"],
                    cwd=self.cwd, capture_output=True, text=True,
                )
                if r.returncode != 0:
                    self.error = f"gh pr list failed: {r.stderr.strip()[:200]}"
                else:
                    self.heads = {}
                    for pr in json.loads(r.stdout or "[]"):
                        self.heads.setdefault(pr["headRefName"], set()).add(pr["headRefOid"])
        if self.heads is None:
            return None
        return oid in self.heads.get(branch, set())


def main(argv) -> int:
    remove = "--remove" in argv
    fetch = "--no-fetch" not in argv
    unknown = [a for a in argv if a not in ("--remove", "--no-fetch")]
    if unknown:
        print(f"worktree-reap: unknown argument {unknown[0]!r} (use --remove, --no-fetch)", file=sys.stderr)
        return 2
    raw_age = os.environ.get("WORKTREE_REAP_MIN_AGE_HOURS", "").strip()
    try:
        min_age = float(raw_age) if raw_age else DEFAULT_MIN_AGE_HOURS
        if min_age < 0:
            raise ValueError
    except ValueError:
        print(f"worktree-reap: WORKTREE_REAP_MIN_AGE_HOURS={raw_age!r} is not a number of hours", file=sys.stderr)
        return 2

    r = git("rev-parse", "--path-format=absolute", "--git-common-dir", "--show-toplevel", check=False)
    if r.returncode != 0:
        print("worktree-reap: not inside a git checkout", file=sys.stderr)
        return 2
    common_dir, here = (Path(p).resolve() for p in r.stdout.splitlines()[:2])
    main_checkout = common_dir.parent
    root = main_checkout / ".claude" / "worktrees"

    if fetch:
        f = git("fetch", "--quiet", "origin", cwd=main_checkout, check=False)
        if f.returncode != 0:
            print(f"worktree-reap: git fetch origin failed, using local refs: {f.stderr.strip()}", file=sys.stderr)
    if git("rev-parse", "--verify", "--quiet", "origin/main", cwd=main_checkout, check=False).returncode != 0:
        print("worktree-reap: no origin/main ref; cannot tell what is merged", file=sys.stderr)
        return 2
    ls = git("ls-remote", "--heads", "origin", cwd=main_checkout, check=False)
    remote_heads = None
    if ls.returncode == 0:
        remote_heads = {line.split("\trefs/heads/", 1)[1] for line in ls.stdout.splitlines() if "\trefs/heads/" in line}

    entries = parse_worktrees(git("worktree", "list", "--porcelain", cwd=main_checkout).stdout)
    cwds = process_cwds()
    prs = MergedPRs(main_checkout)
    now = time.time()

    registered = set()
    reap, keep = [], []
    for e in entries:
        wt = Path(e["worktree"])
        wt_real = wt.resolve() if wt.exists() else wt
        registered.add(wt_real)
        if wt_real == main_checkout or not inside(wt_real, root) or wt_real == root:
            continue  # the main checkout, or a worktree outside .claude/worktrees: not ours
        name = wt_real.relative_to(root)

        def skip(reason):
            keep.append((name, reason))

        if e.get("prunable"):
            continue  # directory gone; git worktree prune handles it
        if wt_real == here:
            skip("this run's own worktree")
            continue
        if e.get("locked"):
            skip("locked")
            continue
        if cwds is None:
            skip("lsof missing: cannot tell whether a process is using it")
            continue
        if any(inside(c, wt_real) for c in cwds):
            skip("a running process has its working directory here")
            continue
        gitdir = Path(git("rev-parse", "--path-format=absolute", "--git-dir", cwd=wt_real).stdout.strip())
        idle_h = (now - last_activity(wt_real, gitdir)) / 3600
        if idle_h < min_age:
            skip(f"active {idle_h:.1f}h ago (under {min_age:g}h)")
            continue
        status = git("status", "--porcelain", "--untracked-files=all", cwd=wt_real, check=False)
        if status.returncode != 0:
            skip(f"git status failed: {status.stderr.strip()[:120]}")
            continue
        if status.stdout.strip():
            n = len(status.stdout.splitlines())
            skip(f"uncommitted changes ({n} path{'s' if n != 1 else ''})")
            continue
        head = e.get("HEAD", "")
        if git("merge-base", "--is-ancestor", head, "origin/main", cwd=main_checkout, check=False).returncode == 0:
            reap.append((name, wt_real, "merged into origin/main"))
            continue
        branch = e.get("branch", "")
        if not branch:
            skip("detached HEAD not on origin/main")
            continue
        local = branch.removeprefix("refs/heads/")
        upstream = git("config", "--get", f"branch.{local}.merge", cwd=main_checkout, check=False).stdout.strip()
        # A branch made with `git worktree add -b X ... origin/main` tracks
        # main; its own name on origin is then its local name.
        remote_name = upstream.removeprefix("refs/heads/")
        if remote_name in ("", "main"):
            remote_name = local
        if remote_heads is None:
            skip("not merged into origin/main; git ls-remote failed, cannot check origin")
            continue
        if remote_name in remote_heads:
            skip(f"not merged into origin/main; origin/{remote_name} still exists")
            continue
        merged = prs.has(remote_name, head)
        if merged is None:
            skip(f"not merged into origin/main and {prs.error}")
        elif merged:
            reap.append((name, wt_real, f"merged PR from {remote_name}, branch deleted on origin"))
        else:
            skip("unpushed or unmerged commits: no merged PR has this HEAD")

    unregistered = sorted(
        p.name for p in (root.iterdir() if root.is_dir() else [])
        if p.is_dir() and p.resolve() not in registered
    )

    mode = "removing" if remove else "dry run; pass --remove to remove"
    print(f"worktree-reap: {root} ({mode}; idle at least {min_age:g}h)")
    for name, reason in sorted(keep, key=lambda k: str(k[0])):
        print(f"  keep  {name}: {reason}")
    for name in unregistered:
        print(f"  keep  {name}: not a registered git worktree (left alone)")

    failed = 0
    for name, wt, reason in sorted(reap, key=lambda k: str(k[0])):
        print(f"  reap  {name}: {reason} ({size(wt)})")
        if remove:
            rm = git("worktree", "remove", str(wt), cwd=main_checkout, check=False)
            if rm.returncode != 0:
                failed += 1
                print(f"        not removed: {rm.stderr.strip()}", file=sys.stderr)

    prune = git("worktree", "prune", "--verbose", *([] if remove else ["--dry-run"]), cwd=main_checkout, check=False)
    for line in (prune.stdout + prune.stderr).splitlines():
        print(f"  prune {line}")

    verb = "removed" if remove else "would remove"
    print(f"worktree-reap: {verb} {len(reap) - failed} of {len(reap) + len(keep)} worktrees; kept {len(keep) + failed}")
    if remove:
        df = shutil.disk_usage(main_checkout)
        print(f"worktree-reap: {df.free / 1024**3:.1f} GB free on the checkout's volume")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
