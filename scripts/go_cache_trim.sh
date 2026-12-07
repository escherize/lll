# Run by `mise run go-cache-trim`. POSIX sh. LLL-920.
#
# Deletes Go build cache entries unused for 2 hours or more, and nothing else.
# Parallel worktree gates share one cache (`go env GOCACHE`; on macOS
# ~/Library/Caches/go-build) and each compiles different Go into it: on
# 2026-12-07 seven of them grew it to 22 GB and filled the disk. Trimming
# entries unused for 2 hours took it to 5.3 GB.
#
# Why this is safe while other gates run, and `go clean -cache` is not: go
# refreshes an entry's mtime when it uses it, at most once an hour. An entry
# older than 120 minutes has therefore not been used for at least an hour,
# so a build in progress is not reading it; if a later build wants it, go
# compiles it again. `go clean -cache` deletes everything, including what a
# running build just wrote.
#
# GO_CACHE_TRIM_MINUTES raises the age (default 120). Values below 120 are
# refused for the reason above. Nothing calls this automatically; the gate's
# disk check (scripts/disk_preflight.py) only suggests it.
#
# On macOS the freed space can stay in use while a Time Machine local snapshot
# holds the deleted files: `tmutil listlocalsnapshots /` lists them.

set -eu

minutes=${GO_CACHE_TRIM_MINUTES:-120}
case "$minutes" in
  '' | *[!0-9]*)
    echo "go-cache-trim: GO_CACHE_TRIM_MINUTES=$minutes is not a whole number of minutes" >&2
    exit 2
    ;;
esac
if [ "$minutes" -lt 120 ]; then
  echo "go-cache-trim: refusing GO_CACHE_TRIM_MINUTES=$minutes; below 120 a running build's entries can go" >&2
  exit 2
fi

cache=$(go env GOCACHE 2>/dev/null || true)
if [ -z "$cache" ] || [ "$cache" = off ]; then
  echo "go-cache-trim: go env GOCACHE gave no cache directory; nothing to trim" >&2
  exit 1
fi
if [ ! -d "$cache" ]; then
  echo "go-cache-trim: $cache does not exist; nothing to trim"
  exit 0
fi
# Refuse anything that does not look like a Go cache, so a bad GOCACHE cannot
# point this find at a home directory.
if [ ! -f "$cache/README" ] || ! grep -qi "go build" "$cache/README"; then
  echo "go-cache-trim: $cache has no Go cache README; refusing to delete from it" >&2
  exit 1
fi

size() { du -sh "$1" 2>/dev/null | awk '{print $1}'; }

echo "go-cache-trim: $cache is $(size "$cache"); deleting entries unused for $minutes minutes or more"
# README and trim.txt are go's own bookkeeping; testexpire.txt records a
# `go clean -testcache`, and deleting it would revive expired test results.
# One find both deletes and counts, so the count matches what went.
count=$(find "$cache" -type f -mmin +"$minutes" ! -name README ! -name trim.txt ! -name testexpire.txt \
  -print -exec rm -f {} + | wc -l | tr -d ' ')
echo "go-cache-trim: deleted $count files; $cache is now $(size "$cache")"
df -h "$cache" | tail -n 1 | awk '{print "go-cache-trim: " $4 " free on " $NF}'
if [ "$(uname -s)" = Darwin ]; then
  echo "go-cache-trim: if free space did not grow, a Time Machine local snapshot may hold the files: tmutil listlocalsnapshots /"
fi
