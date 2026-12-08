# Shared scaffolding for the e2e suites. Source it, never run it:
#
#   set -euo pipefail
#   . "$(dirname "$0")/lib.sh"
#   e2e_begin
#
# Sourcing cds to the checkout root and records it as REPO_ROOT, so a script can
# use repo-relative paths however it was invoked. seed.sh, scratch.sh and
# dx-review.sh stay there. The e2e suites do NOT: e2e_begin cds them out of the
# checkout entirely and they address the repo through REPO_ROOT (LLL-369).
cd "$(dirname "${BASH_SOURCE[0]}")/.."
REPO_ROOT=$PWD

# A random port that is actually free. Binding proves it, unlike a liveness
# probe: an occupied port makes a health poll succeed against a STRANGER's
# server, and the suite then dies much later naming something unrelated.
free_port() { # low high
  python3 -c '
import random, socket, sys
lo, hi = int(sys.argv[1]), int(sys.argv[2])
for _ in range(200):
    p = random.randint(lo, hi)
    s = socket.socket()
    try:
        s.bind(("127.0.0.1", p))
    except OSError:
        continue
    finally:
        s.close()
    print(p)
    sys.exit(0)
sys.exit("no free port in range")
' "$1" "$2"
}

# Poll an HTTP endpoint until it answers, at 0.1s intervals. Returns 1 when it
# never does, so the caller is the one that says which server it waited for.
wait_ok() { # url [tries=100]
  for _ in $(seq 1 "${2:-100}"); do
    curl -sf "$1" >/dev/null 2>&1 && return 0
    sleep 0.1
  done
  return 1
}

# The tail of every log the suite registered in E2E_LOGS (in order, most
# specific first). Split out of fail() so the EXIT trap can print the same
# thing for a death that never reached an assertion (TASK-121).
e2e_log_tails() {
  for _log in ${E2E_LOGS:-}; do
    [ -f "$_log" ] || continue
    echo "--- ${_log##*/} ---" >&2
    tail -20 "$_log" >&2 || true
  done
}

# Name the assertion, then show the logs.
#
# The marker file is for the trap: fail() has already said everything there is
# to say, so e2e_diagnose must not say it twice. A FILE and not a variable
# because fail() can run inside a command substitution, where a variable it
# sets dies with the subshell but the exit status still reaches the trap.
fail() { # message
  echo "FAIL: $1" >&2
  : > "${DATA_DIR:-${TMPDIR:-/tmp}}/.e2e_failed" 2>/dev/null || true
  e2e_log_tails
  exit 1
}

# Run a fixture write and fail NAMING IT if the server did not accept it
# (TASK-162). Prints the response body, so a caller can still pipe it to jq.
#
# `curl -sf` on a seed is not enough. It exits non-zero on a 4xx and `set -e`
# then aborts the suite, but it aborts MUTELY: no FAIL line, no log tail,
# nothing that says which write died — the silent red a later agent re-runs
# blind. And `-f` throws the body away, so even a manual re-run does not learn
# WHY PocketBase refused it. The other half of the complaint is the seed that
# is lost in a pipeline or an `|| true`: nothing aborts, the fixture simply is
# not there, and the assertion it was setting up fails several sections later
# blaming a feature that is fine.
#
# So: no -f. Ask for the status code explicitly, judge it here, and put the
# server's own error body in the failure message. Reads do NOT go through this
# — they are asserted on directly, and wrapping them would be churn.
seed() { # label curl-args... -> the response body
  local label=$1 out status=0 code
  shift
  out=$(curl -sS -w '\n%{http_code}' "$@" 2>&1) || status=$?
  code=${out##*$'\n'}   # the -w line
  out=${out%$'\n'*}     # everything before it: the body, or curl's own error
  [ "$status" = 0 ] || fail "seed '$label' never reached the server (curl exit $status): $out"
  case "$code" in
    2*) ;;
    *) fail "seed '$label' was refused with HTTP $code: $out" ;;
  esac
  printf '%s' "$out"
}

assert_contains() { # haystack needle label
  # No -q: with pipefail, grep -q exits on the first match and the writer
  # eats EPIPE for the bytes after it — a matching haystack then FAILS when
  # the needle sits early in a large page (seen on a loaded CI runner, where
  # the scheduler widens that window). Reading everything is the fix; the
  # match status is unchanged.
  printf '%s' "$1" | grep -F -- "$2" >/dev/null || fail "$3: expected '$2' in output:
$1"
  _e2e_prove "$1"
}

# Assert on what a CLI READ returned, keeping two failures apart (LLL-412).
#
# `"$LIN" member list | grep -q X || fail "..."` throws away the read's exit
# status, so a transient failure prints nothing, grep matches nothing, and the
# suite reports the absence as if it were the finding: "the refused removal
# deleted the member anyway" when nothing was deleted and the read simply
# failed. The negative form is worse - it PASSES, hiding the regression it
# exists to catch.
#
# These also avoid `grep -q` for the reason assert_contains documents below:
# under pipefail it exits on the first match and the writer takes EPIPE, so a
# matching haystack can fail when the needle lands early in a large page.
#
# Pattern is a basic regex, so the existing '^name\tvalue' anchors still work.
assert_cli_contains() { # label pattern command...
  local label=$1 pattern=$2 out status=0
  shift 2
  out=$("$@" 2>&1) || status=$?
  [ "$status" -eq 0 ] || fail "$label: the read itself failed (exit $status): $*
$out"
  printf '%s\n' "$out" | grep -- "$pattern" >/dev/null || fail "$label: expected '$pattern' from: $*
$out"
}

# Run a command from another directory, for assert_cli_* (which take a command,
# not a shell line). The cd happens in the read's own subshell.
in_dir() { # dir command...
  cd "$1" && shift && "$@"
}

assert_cli_lacks() { # label pattern command...
  local label=$1 pattern=$2 out status=0
  shift 2
  out=$("$@" 2>&1) || status=$?
  [ "$status" -eq 0 ] || fail "$label: the read itself failed (exit $status): $*
$out"
  printf '%s\n' "$out" | grep -- "$pattern" >/dev/null && fail "$label: did not expect '$pattern' from: $*
$out"
  return 0
}

# A negative assertion needs proof that the response it reads is the real
# page (LLL-944). Absence from an empty body, a 500 page, a login page or a
# dead stream reads as "correctly hidden", and many of these guard team-scope
# leaks. So assert_not_contains refuses an empty haystack, and refuses one
# that no assert_contains has matched yet: check something the response must
# hold (the positive sentinel) before checking what it must not.
#
# assert_contains records each haystack it matched in a small ring; the
# negative compares by content, so a refetch is a new response that needs its
# own sentinel. Plain indexed loops: macOS bash 3.2 errors on "${a[@]}" of an
# empty array under set -u.
_E2E_PROVEN_MAX=32
_E2E_PROVEN_N=0
_e2e_prove() { # haystack
  local last=$(((_E2E_PROVEN_N + _E2E_PROVEN_MAX - 1) % _E2E_PROVEN_MAX))
  [ "$_E2E_PROVEN_N" -gt 0 ] && [ "${_E2E_PROVEN[$last]}" == "$1" ] && return 0
  _E2E_PROVEN[$((_E2E_PROVEN_N % _E2E_PROVEN_MAX))]=$1
  _E2E_PROVEN_N=$((_E2E_PROVEN_N + 1))
}
_e2e_proven() { # haystack -> 0 when a positive assertion matched it
  local i n=$_E2E_PROVEN_N
  [ "$n" -le "$_E2E_PROVEN_MAX" ] || n=$_E2E_PROVEN_MAX
  for ((i = 0; i < n; i++)); do
    [ "${_E2E_PROVEN[$i]}" == "$1" ] && return 0
  done
  return 1
}

assert_not_contains() { # haystack needle label
  [ -n "$1" ] || fail "$3: the response is empty, so the absence of '$2' proves nothing (did the read fail?)"
  _e2e_proven "$1" || fail "$3: no assert_contains has matched this response, so the absence of '$2' proves nothing; assert something it must hold first (LLL-944):
$1"
  printf '%s' "$1" | grep -F -- "$2" >/dev/null &&
    fail "$3: did not expect '$2' in output:
$1" || true
}

# Gate a browser section on playwright-cli (LLL-945). A missing tool used to
# print "skipped" to stderr and let the suite exit 0, so a gate without it
# said green after skipping every realtime DOM check. Missing now fails;
# LLL_SKIP_BROWSER=1 is the deliberate skip, it prints SKIPPED and returns 1,
# and `mise run gate` refuses to run with it. browser_session.require_browser
# is the Python twin.
have_browser() { # section -> 0 when playwright-cli can run it
  command -v playwright-cli >/dev/null 2>&1 && return 0
  if [ "${LLL_SKIP_BROWSER:-}" = 1 ]; then
    echo "SKIPPED: $1 (LLL_SKIP_BROWSER=1 and playwright-cli not found); this run proves nothing about the browser" >&2
    return 1
  fi
  fail "$1: playwright-cli not found. Install it (mise install), or set LLL_SKIP_BROWSER=1 to skip browser checks knowingly; the gate refuses that."
}

# --- TASK-181: every collection rule is authenticated-only now --------------
# PocketBase answers nothing useful to a tokenless request, so every suite
# drives the server with a member token. pb_superuser_token is the admin API
# (the local fallback credentials `lll up` upserts); pb_member_token runs the
# same auth-with-password round trip a human login does: find-or-create a
# member whose password the suite knows, then exchange identity+password for
# the member token the CLI itself sends as LLL_TOKEN.
pb_superuser_token() { # url [password]; a boot with no LLL_ADMIN_* generates its own (LLL-676)
  jq -n --arg p "${2:-admin-local-123}" '{identity: "admin@local.dev", password: $p}' \
    | curl -sf -X POST "$1/api/collections/_superusers/auth-with-password" \
        -H 'Content-Type: application/json' -d @- | jq -r '.token'
}

pb_member_token() { # url name email password [admin password] -> prints the member token
  local url=$1 name=$2 email=$3 pass=$4 atok id
  atok=$(pb_superuser_token "$url" "${5:-}")
  [ -n "$atok" ] && [ "$atok" != "null" ] || return 1
  id=$(curl -sf -G "$url/api/collections/members/records" \
    --data-urlencode "filter=(name='$name')" -H "Authorization: Bearer $atok" \
    | jq -r '(.items[0] // {}).id // ""')
  if [ -z "$id" ]; then
    id=$(curl -sf -X POST "$url/api/collections/members/records" \
      -H 'Content-Type: application/json' -H "Authorization: Bearer $atok" \
      -d "{\"name\":\"$name\",\"email\":\"$email\",\"password\":\"$pass\",\"passwordConfirm\":\"$pass\"}" \
      | jq -r '.id // ""')
  else
    # Left over from an earlier run of this suite: reset to the known
    # password so auth-with-password below always succeeds.
    curl -sf -X PATCH "$url/api/collections/members/records/$id" \
      -H 'Content-Type: application/json' -H "Authorization: Bearer $atok" \
      -d "{\"password\":\"$pass\",\"passwordConfirm\":\"$pass\"}" >/dev/null
  fi
  [ -n "$id" ] && [ "$id" != "null" ] || return 1
  curl -sf -X POST "$url/api/collections/members/auth-with-password" \
    -H 'Content-Type: application/json' \
    -d "{\"identity\":\"$email\",\"password\":\"$pass\"}" | jq -r '.token'
}

# A scratch DATA_DIR, a scratch E2E_HOME, and hermeticity: a developer's own
# config must not leak into assertions. It is announced by name because the
# reverse — a stray config quietly steering a run — once cost hours (TASK-143).
#
# E2E_HOME exists because config now LAYERS (TASK-168): ~/.config/lll/lll.toml
# is read on every run, under the repo file rather than instead of it, and
# `lll up` WRITES 'me' there on a first boot. Any invocation that boots lll up
# or asserts on config must pass HOME="$E2E_HOME", so a suite neither reads
# nor rewrites the developer's own.
e2e_begin() {
  # The suites write fixtures into whatever LLL_URL names. An inherited
  # non-local LLL_URL would run the whole write-heavy gate against a live
  # server (the deployed board, TASK-171), so an allowlist of loopback hosts
  # is the guard: anything unrecognizable is refused, named, up front.
  case "${LLL_URL:-}" in
    "" | http://127.0.0.1:* | http://localhost:* | http://\[::1\]:* | http://\[::1\]) ;;
    *)
      echo "refusing non-local LLL_URL '$LLL_URL' — the gate writes fixtures; unset it or point it at 127.0.0.1" >&2
      exit 1
      ;;
  esac
  DATA_DIR="$(mktemp -d)"
  E2E_HOME="$DATA_DIR/e2e_home"
  # The suite owns its superuser identity. `lll up` upserts whatever
  # LLL_ADMIN_EMAIL/LLL_ADMIN_PASSWORD name, and a developer shell that exports
  # the PRODUCTION pair (as this machine's does) made every e2e boot upsert the
  # prod admin into a scratch database, while pb_superuser_token still logged in
  # as admin@local.dev - "Failed to authenticate" at the very first step, on a
  # tree where nothing had changed. Same class as the HOME pin below: an env
  # var the gate never asked for steering an assertion. Pinned to the values
  # lib.sh sends, so the two cannot disagree.
  export LLL_ADMIN_EMAIL=admin@local.dev
  export LLL_ADMIN_PASSWORD=admin-local-123
  # And NOT its identity: env beats every file, so exporting LLL_ME here
  # would override the home-file 'me' that the precedence assertions test.
  # The developer's own LLL_ME is the leak (it reached e2e_web.sh's plain CLI
  # calls, named a member absent from the scratch database, and after TASK-309
  # made an unmatched 'me' a refusal the suite died at its first comment). The
  # suite must start from a KNOWN environment, not a pinned-one-var-at-a-time
  # one: unset every LLL_* it does not set itself. Three leaks in one session
  # (LLL_ADMIN_*, then LLL_ME) is the class; this closes it.
  # LLL-400 added two more ways to choose the config root, so pinning HOME is
  # no longer enough on its own. This machine exports XDG_CONFIG_HOME, and with
  # it live the suite read the DEVELOPER'S OWN ~/.config/lll/lll.toml while HOME
  # pointed at a scratch directory - "startup credential: token from
  # file:/Users/.../.config/lll/lll.toml" in a run that was supposed to be
  # hermetic. Unset both here, so e2e_pin_home's HOME decides again.
  unset LLL_ME LLL_TOKEN LLL_SORT LLL_WEB_URL LLL_BOARD_TOKEN LLL_BIND LLL_WORK_HOST LLL_AGENT \
    LLL_CONFIG_HOME XDG_CONFIG_HOME
  mkdir -p "$E2E_HOME/.config/lll"
  # LLL-619: and until e2e_pin_home, HOME is still the REAL one - deliberately,
  # so `lis build` keeps its warm caches, and e2e.sh starts e2e_web.sh and
  # e2e_up.sh with HOME=$E2E_REAL_HOME for the same reason. An `lll up` in that
  # window wrote web_url to the developer's ~/.config/lll/lll.toml. So the
  # config root is the scratch one from here on: LLL_CONFIG_HOME names it until
  # the pin, then HOME does (e2e_pin_home unsets this again, because the config
  # assertions choose their own HOME and test XDG_CONFIG_HOME's precedence).
  export LLL_CONFIG_HOME="$E2E_HOME/.config"
  e2e_refuse_real_config e2e_begin
  # LLL-369: the suite runs from a temp directory OUTSIDE the checkout, which is
  # what makes it hermetic. The config walk goes up from the cwd and stops at a
  # repository root, so from here it finds neither the repo's .lll.toml nor
  # anything else of the developer's (HOME is pinned by e2e_pin_home below).
  #
  # This replaces moving the repo's .lll.toml aside and restoring it on exit
  # (TASK-143/115/311). That worked, but it mutated a TRACKED file in the
  # developer's working tree for the length of the run: every `lll` command in
  # the checkout failed with "no team configured" while the gate ran, a
  # concurrent diff reported a tracked file as deleted, and each interruption was
  # a chance to lose it for good - which TASK-311 records happening when a child
  # suite's restore raced the parent's. Not moving it needs no marker, no
  # restore, and no trap to get right.
  #
  # A stray .lll.toml written DURING the run (`lll up` with no configured team
  # writes one into the current directory) now lands in this run directory, where
  # e2e_end reports it. That diagnostic is the part of TASK-143 worth keeping:
  # the accident it names once cost a gate failure reading 'FAIL: seeding teams'.
  mkdir -p "$DATA_DIR/run"
  cd "$DATA_DIR/run"
}

# Kill a list of PIDs and WAIT for them to actually be gone (TASK-153).
#
# The waiting is the point. `kill` only delivers the signal; a bare `kill`
# followed by e2e_end's `rm -rf "$DATA_DIR"` races the server's own shutdown,
# and PocketBase loses that race often enough to have been seen in the wild:
# the --pb-dir vanishes, the process keeps running on its port with deleted
# files, and it outlives the suite as an orphan. Orphans have to be hunted by
# PID here, because `pkill -f "bin/lll up"` would kill a sibling agent's
# server, so the suite that started one is the only thing that can end it.
#
# Empty and already-reaped PIDs are normal (the non-trap paths kill and clear
# their own), hence the guards: `wait` on a non-child is an error we do not
# care about, and under `set -e` an unguarded non-zero here would abort the
# trap before e2e_end ran.
#
# The wait is BOUNDED. PocketBase's TERM handler is its own graceful shutdown,
# which is normally instant but is not contractually instant, and a cleanup
# trap that blocked forever would trade a loud failure for a silent hang - the
# opposite of what TASK-121 wants. The bound is a detached watchdog that sends
# KILL after E2E_REAP_GRACE seconds, so the `wait` below always returns. It
# cannot be a poll on `kill -0`, because a child that has already died but not
# been waited for is a zombie, and signalling a zombie succeeds: the only
# thing that distinguishes dead from alive here is `wait` itself.
E2E_REAP_GRACE=${E2E_REAP_GRACE:-10}
e2e_reap() { # pid...
  local _pid _pids="" _guard
  for _pid in "$@"; do
    [ -n "$_pid" ] || continue
    _pids="$_pids $_pid"
  done
  [ -n "$_pids" ] || return 0
  # A shell subshell inherits the suite's EXIT trap: reaping that watchdog
  # can run cleanup and delete the still-live data directory (LLL-342).
  # Spawn one external process directly, with no trapped shell or sleep child.
  # Read the PID as a readiness handshake: cancelling before exec can still
  # run an inherited Bash trap, even for an external command.
  read -r _guard < <(exec python3 -c '
import os, signal, sys, time
print(os.getpid(), flush=True)
time.sleep(float(sys.argv[1]))
for pid in sys.argv[2:]:
    try:
        os.kill(int(pid), signal.SIGKILL)
    except ProcessLookupError:
        pass
' "$E2E_REAP_GRACE" $_pids)
  # Arm the deadline before signalling any child or blocking in wait.
  for _pid in $_pids; do
    kill "$_pid" 2>/dev/null || true
  done
  for _pid in $_pids; do
    wait "$_pid" 2>/dev/null || true
  done
  kill "$_guard" 2>/dev/null || true
  wait "$_guard" 2>/dev/null || true
}

# The failure path must never be silent (TASK-121).
#
# A run once exited 1 having printed only its two `lis build` lines: no FAIL,
# no assertion, no log tail, nothing for the next agent to read. Any death
# that does not go through fail() looks like that - a `set -e` abort on a bare
# command, a signal from outside the suite - because only fail() prints.
#
# So the EXIT trap says the two things that are always available: the status,
# and the tail of every registered log. It runs FIRST in each trap, before the
# kills and before e2e_end removes DATA_DIR (the logs live in there), and it
# stays quiet on both the success path and after fail(), which has already
# printed all of this and left its marker.
#
# Nothing in here may abort: a failure inside the trap would swallow the very
# message the trap exists to print, so every step is unconditional or guarded.
e2e_diagnose() { # exit-status
  [ "${1:-0}" -ne 0 ] 2>/dev/null || return 0
  [ ! -f "${DATA_DIR:-${TMPDIR:-/tmp}}/.e2e_failed" ] || return 0
  echo "FAIL: ${0##*/} exited $1 without naming an assertion - the tails below are all there is" >&2
  e2e_log_tails || true
}

# Install a suite's cleanup on EXIT and on the signals that otherwise skip it.
#
# EXIT alone is not enough for TASK-121: bash runs no EXIT trap for a TERM it
# has no trap for, so a suite killed from outside (the suspected cause in that
# report - a sibling's pkill) dies printing nothing at all and leaks its
# server on top. Re-raising with the default handler after cleanup keeps the
# exit status honest: 130 for INT, 143 for TERM, not a laundered 0.
#
# The status passed on a signal is the conventional 128+signo rather than `$?`,
# which inside a signal trap is whatever the interrupted command last set -
# frequently 0, which would make e2e_diagnose stay silent on exactly the death
# it is here to report.
e2e_trap_cleanup() { # cleanup-function-name
  # Bash can inherit these traps in a fork before exec. A subshell must never
  # remove its parent's data directory or signal $$ (which still names parent).
  local _owner='[ "${BASH_SUBSHELL:-0}" -eq 0 ]'
  trap "_e2e_status=\$?; if $_owner; then $1 \$_e2e_status; fi" EXIT
  # Bash 3.2 loses the re-raised signal when EXIT is removed inside a signal
  # handler. A no-op EXIT preserves termination without running cleanup twice.
  trap "if $_owner; then $1 130; trap : EXIT; trap - INT;  kill -INT  \$\$; fi" INT
  trap "if $_owner; then $1 143; trap : EXIT; trap - TERM; kill -TERM \$\$; fi" TERM
  trap "if $_owner; then $1 129; trap : EXIT; trap - HUP;  kill -HUP  \$\$; fi" HUP
}

# TASK-187: pin HOME for the REST of the suite, so plain CLI invocations stop
# reading the developer's own ~/.config/lll/lll.toml. Config LAYERS (TASK-168),
# so that file is consulted on every run; the individual `HOME="$E2E_HOME"`
# spellings cover `lll up` and the config assertions, but the bulk of plain
# invocations still inherited the real one. Today they mostly survive because
# they pin LLL_URL/LLL_TEAM in env and env outranks files - a home config
# setting 'sort' or 'me' steers any assertion that pins neither, and the gate
# then fails for exactly one person. Worse, a home config with a deployed
# 'url' plus a 'token' aims an unpinned command at a live server.
#
# CALL THIS AFTER `lis build`, NEVER BEFORE. The lis, go and mise caches all
# live under HOME (~/.lisette, ~/Library/Caches/go-build, ~/go/pkg/mod), so
# exporting a scratch HOME first moves every one of them and each run
# recompiles from scratch. The build is the only step that wants the real one.
#
# E2E_REAL_HOME is recorded for the same reason: e2e.sh ends by running
# e2e_web.sh and e2e_up.sh, and each of those runs its own `lis build` before
# calling this itself. A child that inherited the pinned HOME would build
# against a cold cache, so e2e.sh hands the real one back when it invokes them.
e2e_pin_home() {
  E2E_REAL_HOME="$HOME"
  export HOME="$E2E_HOME"
  # Same root e2e_begin named, now reached through HOME (LLL-619).
  unset LLL_CONFIG_HOME
  e2e_refuse_real_config e2e_pin_home
}

# LLL-680: stop the suite if the environment its lll processes get reaches the
# developer's real config. Called wherever lib.sh settles that environment.
e2e_refuse_real_config() { # who
  python3 "$REPO_ROOT/scripts/real_config_guard.py" "$1" || exit 1
}

# The tail of every suite's EXIT trap. The checkout needs no repair here: the run
# never had its cwd inside it and never moved its .lll.toml (LLL-369).
e2e_end() {
  # TASK-143/115: a .lll.toml in the run directory was WRITTEN by this run -
  # `lll up` with no configured team writes one into the current directory. Name
  # it while it can still be attributed. Before LLL-369 this accident landed at
  # the repo root, where it survived to poison a later run that could only manage
  # to say 'FAIL: seeding teams'; now it lands in a directory that is about to be
  # deleted, so reporting it is all that is left to do.
  if [ -f "${DATA_DIR:-}/run/.lll.toml" ]; then
    echo "e2e: a .lll.toml was written into the run directory (something wrote it):" >&2
    echo "e2e:   $(tr '\n' ' ' < "$DATA_DIR/run/.lll.toml")" >&2
  fi
  # Leave the tree before removing it: the cwd is inside it.
  cd "$REPO_ROOT" || cd /
  rm -rf "$DATA_DIR"
}
