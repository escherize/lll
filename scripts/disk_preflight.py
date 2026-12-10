"""Stop a build before it starts when the disk is nearly full (LLL-920).

`mise run build` and `mise run test` depend on the `disk-check` task, which
runs this script, so `mise run gate` and every task that builds checks free
space before it compiles anything. On 2026-12-07 about seven parallel worktree
gates grew the shared Go build cache to 22 GB, the disk reached 330 MB free,
and a gate failed halfway with "no space left on device". A gate that stops at
the start with a message naming the fix costs seconds; one that fails halfway
costs the whole run and can break sibling agents' runs too.

The script checks every volume that holds the Go build cache (`go env
GOCACHE`) or this checkout. Below the threshold it exits 1 and names the free
space, the threshold and what to do. It deletes nothing: trimming the cache is
the explicit `mise run go-cache-trim` task.

Environment:
  GATE_MIN_FREE_GB  threshold in GB (default 10). 0 turns the check off.
  GATE_FREE_GB      pretend every checked volume has this many GB free. For
                    tests and demonstrations: it simulates low space without
                    filling the disk.

Exit status: 0 enough space, 1 too little, 2 a setting is not a number.
"""

import math
import os
import shutil
import subprocess
import sys
from pathlib import Path

DEFAULT_MIN_FREE_GB = 10.0
GB = 1024**3  # the unit `df -h` prints, so the numbers match what people check


def go_cache_dir() -> Path:
    try:
        out = subprocess.run(
            ["go", "env", "GOCACHE"], capture_output=True, text=True, timeout=30
        )
        value = out.stdout.strip()
        if out.returncode == 0 and value and value != "off":
            return Path(value)
    except (OSError, subprocess.TimeoutExpired):
        pass
    # go is missing: fall back to Go's own default location.
    if os.environ.get("GOCACHE"):
        return Path(os.environ["GOCACHE"])
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Caches" / "go-build"
    base = os.environ.get("XDG_CACHE_HOME") or str(Path.home() / ".cache")
    return Path(base) / "go-build"


def existing(path: Path) -> Path:
    """The path itself, or its nearest ancestor that exists."""
    path = path.absolute()
    while not path.exists() and path != path.parent:
        path = path.parent
    return path


def mount_point(path: Path) -> Path:
    """The mount point df reports for path (on macOS, /System/Volumes/Data
    rather than the /Users firmlink)."""
    path = existing(path)
    try:
        out = subprocess.run(["df", "-P", str(path)], capture_output=True, text=True, timeout=30)
        lines = out.stdout.strip().splitlines()
        if out.returncode == 0 and len(lines) >= 2:
            return Path(lines[-1].split(None, 5)[-1])
    except (OSError, subprocess.TimeoutExpired):
        pass
    path = path.resolve()
    dev = path.stat().st_dev
    while path != path.parent and path.parent.stat().st_dev == dev:
        path = path.parent
    return path


def parse_gb(name: str, default):
    raw = os.environ.get(name, "").strip()
    if not raw:
        return default
    try:
        value = float(raw)
    except ValueError:
        value = -1.0
    if not math.isfinite(value) or value < 0:
        print(f"disk preflight: {name}={raw!r} is not a number of GB (for example 10)", file=sys.stderr)
        sys.exit(2)
    return value


def main() -> int:
    threshold = parse_gb("GATE_MIN_FREE_GB", DEFAULT_MIN_FREE_GB)
    simulated = parse_gb("GATE_FREE_GB", None)
    if threshold == 0:
        print("disk preflight: off (GATE_MIN_FREE_GB=0)")
        return 0

    cache = go_cache_dir()
    checkout = Path(__file__).resolve().parent.parent
    roles = {}  # mount point -> what lives there
    for label, path in (("Go build cache", cache), ("worktree", checkout)):
        roles.setdefault(mount_point(path), []).append(f"{label} {path}")

    low = []
    for mount, what in roles.items():
        if simulated is not None:
            free = simulated
            how = " (simulated by GATE_FREE_GB)"
        else:
            free = shutil.disk_usage(mount).free / GB
            how = ""
        line = f"{free:.1f} GB free on {mount}{how}: {', '.join(what)}"
        if free < threshold:
            low.append(line)
        else:
            print(f"disk preflight: {line} (threshold {threshold:g} GB)")

    if not low:
        return 0

    print("", file=sys.stderr)
    for line in low:
        print(f"disk preflight: STOP. {line}", file=sys.stderr)
    print(
        f"""disk preflight: a build needs at least {threshold:g} GB free (GATE_MIN_FREE_GB).
Stopping now, before anything compiles, so this run does not fail halfway with
"no space left on device" and take sibling worktrees' builds down with it.

To free space:
  mise run worktree-reap        list finished agent worktrees under .claude/worktrees
                                (clean, merged, nothing unpushed); add -- --remove
                                to delete them. Dry run by default.
  mise run go-cache-trim        delete Go build cache entries unused for 2 hours;
                                safe while other gates run ({cache})
  tmutil listlocalsnapshots /   macOS: Time Machine local snapshots keep deleted
                                files' space in use until the snapshot goes. Check
                                df again after trimming; if the space did not come
                                back, a snapshot is holding it (tmutil
                                deletelocalsnapshots <date> removes one).
  rm -rf target/                in worktrees you have finished with

To run anyway with a lower bar: GATE_MIN_FREE_GB=5 mise run gate""",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
