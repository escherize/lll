#!/usr/bin/env bash
# e2e: `lll up` — one-command runner. Covers: booting its own in-process PB
# (isolated --pb-dir, auto-increment from a taken configured port), the
# private default admin creds working against the admin API, web-port auto-increment
# with the move printed, SIGINT stopping both servers (one process now: PB
# shuts down gracefully, taking the board with it), and the reuse path (a
# healthy external PB at the configured URL is used, not restarted, and
# survives lll up's exit; that external PB is a second lll up instance), and
# first-boot identity (a member seeded from $USER, authenticated by a member
# token without changing CLI credentials), and the TASK-182 board gate: with no
# LLL_BOARD_TOKEN the boot generates one, prints its login URL in the banner,
# and refuses every anonymous request with a 401 that names the fix.
#
# Every lll up here runs with HOME="$E2E_HOME" so the suite reads and writes
# only its isolated CLI configuration.
set -euo pipefail
. "$(dirname "$0")/lib.sh"   # free_port, wait_ok, fail, assert_*, e2e_begin/end
e2e_begin

DB_PORT=$(free_port 20000 39999)
WEB_PORT=$(free_port 40000 59999)
UP_LOG="$DATA_DIR/up.log"
E2E_LOGS="$UP_LOG"

cleanup() { # exit-status
  # Diagnose first: e2e_diagnose reads the logs, and e2e_end deletes the
  # directory they live in (TASK-121). e2e_reap kills AND waits, so the
  # servers are gone before their --pb-dir is (TASK-153) - this suite runs
  # two `lll up` processes at once, and it is the one whose orphans were
  # actually observed still holding their ports minutes later.
  e2e_diagnose "$1"
  e2e_reap "${UP_PID:-}" "${BLOCK_PID:-}" "${EXT_PB_PID:-}" "${OUTSIDE_PID:-}"
  e2e_end
}
e2e_trap_cleanup cleanup

(cd "$REPO_ROOT" && lis build >/dev/null)
python3 "$REPO_ROOT"/scripts/test_board_startup.py "$REPO_ROOT"/target/.lisette/bin/lll
python3 "$REPO_ROOT"/scripts/test_up_port_ownership.py "$REPO_ROOT"/target/.lisette/bin/lll
python3 "$REPO_ROOT"/scripts/test_up_port_ownership.py "$REPO_ROOT"/target/.lisette/bin/lll --neighbor-board-race
python3 "$REPO_ROOT"/scripts/test_up_errors.py "$REPO_ROOT"/target/.lisette/bin/lll
python3 "$REPO_ROOT"/scripts/test_server_surface.py "$REPO_ROOT"/target/.lisette/bin/lll
python3 "$REPO_ROOT"/scripts/test_first_run.py "$REPO_ROOT"/target/.lisette/bin/lll
python3 "$REPO_ROOT"/scripts/test_board_identity.py "$REPO_ROOT"/target/.lisette/bin/lll
python3 "$REPO_ROOT"/scripts/test_scratch.py
python3 "$REPO_ROOT"/scripts/test_demo.py

# TASK-227 (the half of TASK-187 this suite never got): pin HOME for the rest
# of the run, AFTER lis build so the lis/go/mise caches under the real HOME
# stay warm. Without it every plain CLI call here read the developer's own
# ~/.config/lll/lll.toml - which on this machine names a member that does not
# exist in the scratch database. That was silent while an unmatched 'me' was
# accepted as anon; TASK-309 made it a refusal and this suite died at its
# first comment, naming the developer's own identity.
e2e_pin_home
LLL="$REPO_ROOT"/target/.lisette/bin/lll
LLL_ABS="$LLL"

# Occupy the configured db port and the web port so both must auto-increment.
# free_port only probed them, so another process may have taken one since:
# on EADDRINUSE the holder takes a fresh port from the same range and reports
# the pair it actually holds, which the rest of the suite then uses.
BLOCKED="$DATA_DIR/blocked-ports"
python3 -c "
import errno, os, random, socket, sys, time
def hold(port, lo, hi):
    for _ in range(200):
        s = socket.socket()
        try:
            s.bind(('127.0.0.1', port))
        except OSError as e:
            s.close()
            if e.errno != errno.EADDRINUSE:
                raise
            port = random.randint(lo, hi)
            continue
        s.listen(1)
        return s, port
    sys.exit('no free port to occupy in %d-%d' % (lo, hi))
s1, db = hold($DB_PORT, 20000, 39999)
s2, web = hold($WEB_PORT, 40000, 59999)
with open('$BLOCKED.tmp', 'w') as f:
    f.write('%d %d\n' % (db, web))
os.rename('$BLOCKED.tmp', '$BLOCKED')
time.sleep(60)
" &
BLOCK_PID=$!
for _ in $(seq 50); do [ -s "$BLOCKED" ] && break; sleep 0.1; done
[ -s "$BLOCKED" ] || fail "could not occupy the preferred ports"
read -r DB_PORT WEB_PORT <"$BLOCKED"

# --- own path: skips occupied preferred ports, default creds ---
set -m
env -u LLL_ADMIN_EMAIL -u LLL_ADMIN_PASSWORD -u LLL_TOKEN \
  LLL_URL="http://127.0.0.1:$DB_PORT" LLL_TEAM=E2E USER=e2euser HOME="$E2E_HOME" \
  "$LLL" up --no-open --port "$WEB_PORT" --pb-dir "$DATA_DIR/pb_data" >"$UP_LOG" 2>&1 &
UP_PID=$!
set +m

endpoints=$(python3 "$REPO_ROOT"/scripts/board_startup.py --endpoints "$UP_LOG") \
  || fail "own process did not announce its endpoints"
DB2=$(jq -r '.db_url | split(":")[-1]' <<<"$endpoints")
WEB2=$(jq -r '.board_url | split(":")[-1]' <<<"$endpoints")
[ "$DB2" -gt "$DB_PORT" ] || fail "own PB did not skip occupied port $DB_PORT"
[ "$WEB2" -gt "$WEB_PORT" ] || fail "own board did not skip occupied port $WEB_PORT"
wait_ok "http://127.0.0.1:$DB2/api/health" || fail "owned announced PB is not healthy"

# --- TASK-182: no LLL_BOARD_TOKEN here — the boot generates one per boot and
# prints its login URL in the banner. Parse it out; the gate refuses every
# other request, so the suite's own liveness probes must log in like a
# browser does.
BOARD_TOKEN=$(jq -r '.board_token' <<<"$endpoints")
[ -n "$BOARD_TOKEN" ] || fail "banner did not print a board login URL"
BOARD_COOKIE="Cookie: lll_board=$BOARD_TOKEN"
anon=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$WEB2/")
[ "$anon" = "401" ] || fail "anonymous board fetch: expected 401, got $anon"
anon_page=$(curl -s "http://127.0.0.1:$WEB2/")
printf '%s' "$anon_page" | grep -q "board_token" || fail "401 page does not say how to get in"
curl -sf -H "$BOARD_COOKIE" "http://127.0.0.1:$WEB2/" >/dev/null || fail "board not on incremented port $WEB2"
# LLL-648, LLL-676: one truth about the administrator pair. A boot with no
# LLL_ADMIN_* generates a password, keeps it 0600 in the data directory and
# names that file, never the password (help, README and the landing page say
# so); the administration UI address appears only with --admin-ui.
ADMIN_FILE="$(cd "$DATA_DIR/pb_data" && pwd)/.lll-admin.json"
grep -qF "admin  admin@local.dev; generated password in $ADMIN_FILE " "$UP_LOG" || fail "generated admin line not in the banner"
grep -q 'admin-local-123' "$UP_LOG" && fail "banner still names the well-known fallback password"
# Not `stat -f '%Lp' || stat -c '%a'`: GNU stat reads -f as "file system",
# prints that status and fails, so the fallback's 600 was appended to it.
ADMIN_MODE=$(python3 -c 'import os, sys; print(format(os.stat(sys.argv[1]).st_mode & 0o777, "o"))' "$ADMIN_FILE")
[ "$ADMIN_MODE" = "600" ] || fail "generated admin file is $ADMIN_MODE, not 0600"
ADMIN_PASS=$(jq -r .password "$ADMIN_FILE")
[ "${#ADMIN_PASS}" -ge 40 ] || fail "generated admin password is short"
# LLL-699: a --pb-dir boot leaves the CLI logged out, so the banner closes
# with only the bot hint: no agent prompt, and no secret beside it.
for _ in $(seq 1 50); do
  grep -qF 'agent  own identity: ' "$UP_LOG" && break
  sleep 0.1
done
grep -qxF 'agent  own identity: lll bot create bot-NAME --env > agent.env' "$UP_LOG" \
  || fail "--pb-dir banner lacks the bot hint: $(cat "$UP_LOG")"
grep -qF 'paste this into your agent' "$UP_LOG" && fail "--pb-dir banner printed the agent prompt"
grep -qF "$ADMIN_PASS" "$UP_LOG" && fail "--pb-dir banner printed the admin password"
grep -q '/_/' "$UP_LOG" && fail "default banner advertised administration UI"
grep -q "port $WEB_PORT taken" "$UP_LOG" || fail "web port move not printed"
# LLL-648: on this machine 'lll board' prints a link that signs the browser in.
resolved_board=$(env -u LLL_WEB_URL -u LLL_BOARD_TOKEN HOME="$E2E_HOME" "$LLL" board)
[ "$resolved_board" = "http://127.0.0.1:$WEB2/?board_token=$BOARD_TOKEN" ] || fail "lll board did not print the login link for the actual board port: $resolved_board"

jq -n --arg p "$ADMIN_PASS" '{identity: "admin@local.dev", password: $p}' \
  | curl -sf -X POST "http://127.0.0.1:$DB2/api/collections/_superusers/auth-with-password" \
      -H 'Content-Type: application/json' -d @- >/dev/null \
  || fail "generated admin creds do not authenticate"
fallback=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:$DB2/api/collections/_superusers/auth-with-password" \
  -H 'Content-Type: application/json' -d '{"identity":"admin@local.dev","password":"admin-local-123"}')
[ "$fallback" = "400" ] || fail "the well-known fallback admin pair answered $fallback"
# LLL-676: no "*" CORS on the API or the board's /api/ proxy, and a loopback
# listener refuses a DNS-rebinding Host.
for port in "$DB2" "$WEB2"; do
  acao=$(curl -s -D - -o /dev/null -H 'Origin: http://evil.example' "http://127.0.0.1:$port/api/health" | tr -d '\r' | grep -i '^access-control-allow-origin' || true)
  [ -z "$acao" ] || fail "port $port answered a foreign origin: $acao"
  rebind=$(curl -s -o /dev/null -w '%{http_code}' -H "Host: rebind.attacker.example:$port" "http://127.0.0.1:$port/api/health")
  [ "$rebind" = "403" ] || fail "port $port answered a rebinding Host with $rebind"
done

# TASK-181: the rules are authenticated-only, and the boot says so: up
# applied the superuser token to its own process (seeding + the board's
# server-side writes — the TASK-182 handoff), and the CLI side of this suite
# rides a member token from the same server.
grep -q "auth   rules are authenticated-only" "$UP_LOG" \
  || fail "lll up did not apply the superuser token to its own process"
# The boot seeds e2euser and authenticates as that member. Wait for it before
# minting the suite's CLI token, or the helper loses the race on the name.
_su=$(pb_superuser_token "http://127.0.0.1:$DB2" "$ADMIN_PASS")
for _ in $(seq 1 100); do
  curl -sf -G "http://127.0.0.1:$DB2/api/collections/members/records" --data-urlencode "filter=(name='e2euser')" \
    -H "Authorization: Bearer $_su" | jq -e '.items | length > 0' >/dev/null && break
  sleep 0.1
done
E2E_TOKEN=$(pb_member_token "http://127.0.0.1:$DB2" e2euser e2euser@members.invalid e2e-up-pass-123 "$ADMIN_PASS") \
  || fail "bootstrapping the e2e_up member token"
export LLL_TOKEN="$E2E_TOKEN"
AUTH_HDR="Authorization: Bearer $E2E_TOKEN"

# --- first boot settles an identity without asking (task-31) ---
grep -q 'created member e2euser' "$UP_LOG" || fail "first boot did not seed member"
grep -q '^member e2euser' "$UP_LOG" || fail "first boot did not use member identity"
HOME_TOML="$E2E_HOME/.config/lll/lll.toml"
grep -q '^me = ' "$HOME_TOML" && fail "boot wrote removed me setting"
[ ! -e .lll.toml ] || fail "first boot wrote the repo's .lll.toml: $(cat .lll.toml)"
curl -sf -H "$AUTH_HDR" "http://127.0.0.1:$DB2/api/collections/members/records?filter=name%3D%27e2euser%27" \
  | grep -q '"name":"e2euser"' || fail "seeded member not in the members collection"

# The seeded member is usable as an assignee straight away: the point of it.
out=$(LLL_URL="http://127.0.0.1:$DB2" LLL_TEAM=E2E \
  "$LLL" issue create -t "assign on first boot" --assignee e2euser)
printf '%s' "$out" | grep -q "Created E2E-" || fail "assignment to the seeded member failed: $out"

# SIGINT: the board and the in-process PB must both die with the process.
# The up may have already exited (it has after the banner, twice on loaded
# runners — TASK-153's orphan class): a kill of nothing is success, the
# assertion below judges whether the external PB outlived it.
kill -INT -- "-$UP_PID" 2>/dev/null || kill -INT "$UP_PID" 2>/dev/null || true
for _ in $(seq 1 50); do
  curl -sf -H "$BOARD_COOKIE" "http://127.0.0.1:$WEB2/" >/dev/null 2>&1 || break
  sleep 0.1
done
curl -sf -H "$BOARD_COOKIE" "http://127.0.0.1:$WEB2/" >/dev/null 2>&1 && fail "board survived SIGINT"
curl -sf "http://127.0.0.1:$DB2/api/health" >/dev/null 2>&1 && fail "in-process PB survived SIGINT"
UP_PID=""

# --- reuse path: healthy PB at the configured URL is used, and outlives up ---
EXT_PORT=$((DB_PORT + 5))
# A genuinely separate server, so the reuse path is tested against a PocketBase
# this `lll up` did not start: a second lll up, its own process and data dir.
EXT_WEB=$((WEB_PORT + 7))
EXT_LOG="$DATA_DIR/external.log"
E2E_LOGS="$E2E_LOGS $EXT_LOG"
env -u LLL_TOKEN LLL_URL="http://127.0.0.1:$EXT_PORT" LLL_TEAM=E2E HOME="$E2E_HOME" \
  "$LLL_ABS" up --no-open --port "$EXT_WEB" --pb-dir "$DATA_DIR/ext_pb_data" \
  </dev/null >"$EXT_LOG" 2>&1 &
EXT_PB_PID=$!
endpoints=$(python3 "$REPO_ROOT"/scripts/board_startup.py --endpoints "$EXT_LOG") \
  || fail "external owned process did not announce its endpoints"
EXT_PORT=$(jq -r '.db_url | split(":")[-1]' <<<"$endpoints")
wait_ok "http://127.0.0.1:$EXT_PORT/api/health" || fail "the external PB never came up"
# LLL-925: a data directory that is another board (pb_data booted above)
# does not adopt the external server: exit 4, and nothing is sent to it.
refused_rc=0
env -u LLL_TOKEN LLL_URL="http://127.0.0.1:$EXT_PORT" LLL_TEAM=E2E HOME="$E2E_HOME" \
  "$LLL" up --no-open --port "$WEB_PORT" --pb-dir "$DATA_DIR/pb_data" >"$UP_LOG" 2>&1 || refused_rc=$?
[ "$refused_rc" = 4 ] || fail "lll up adopted a server that is another board (exit $refused_rc): $(cat "$UP_LOG")"
grep -q "did not adopt it" "$UP_LOG" || fail "the adoption refusal did not say why: $(cat "$UP_LOG")"
# The reuse path proper: the server's own data directory, so it is this board.
set -m
env -u LLL_TOKEN LLL_URL="http://127.0.0.1:$EXT_PORT" LLL_TEAM=E2E HOME="$E2E_HOME" \
  "$LLL" up --no-open --port "$WEB_PORT" --pb-dir "$DATA_DIR/ext_pb_data" >"$UP_LOG" 2>&1 &
UP_PID=$!
set +m
endpoints=$(python3 "$REPO_ROOT"/scripts/board_startup.py --endpoints "$UP_LOG") \
  || fail "reuse process did not announce its endpoints"
WEB2=$(jq -r '.board_url | split(":")[-1]' <<<"$endpoints")
BOARD_TOKEN2=$(jq -r '.board_token' <<<"$endpoints")
[ -n "$BOARD_TOKEN2" ] || fail "the reuse boot did not print a board login URL"
curl -sf -H "Cookie: lll_board=$BOARD_TOKEN2" "http://127.0.0.1:$WEB2/" >/dev/null \
  || fail "reuse-path board not serving (or gate broke)"
grep -q "(already running)" "$UP_LOG" || fail "reuse path not taken"
grep -q "auth   rules are authenticated-only" "$UP_LOG" \
  || fail "the reuse path did not authenticate against the external server"
grep -q "^member " "$UP_LOG" || fail "reuse boot did not authenticate as member"
# The up may have already exited (it has after the banner, twice on loaded
# runners — TASK-153's orphan class): a kill of nothing is success, the
# assertion below judges whether the external PB outlived it.
kill -INT -- "-$UP_PID" 2>/dev/null || kill -INT "$UP_PID" 2>/dev/null || true
sleep 0.5
UP_PID=""
curl -sf "http://127.0.0.1:$EXT_PORT/api/health" >/dev/null \
  || fail "external PB was killed by lll up's exit"

# --- outside the checkout: BOOTS, because the migrations ship in the binary ---
# task-30 asserted the opposite here: `lll up` outside the checkout had to fail
# fast, naming pb/pb_migrations, rather than boot a database with no collections
# whose first API call returned 404 "Missing collection context". TASK-80 keeps
# that goal and removes the need for the guard - pb/embed.go carries the
# migrations, so there is no directory to be missing. The property under test is
# unchanged (never an unmigrated database); only the mechanism moved, so the
# assertion is inverted rather than deleted.
OUTSIDE="$DATA_DIR/outside"
mkdir -p "$OUTSIDE"
# Two ports, because they are two servers: --port is the BOARD, and PocketBase
# takes the one LLL_URL names. Passing one number for both makes `lll up` print
# "port N taken - board moving to N+1" and the assertions then talk to whichever
# server answered first.
OUT_PB_PORT=$(free_port 40000 49999)
OUT_WEB_PORT=$(free_port 50000 59999)
OUT_URL="http://127.0.0.1:$OUT_PB_PORT"
OUT_LOG="$DATA_DIR/outside.log"
# This is a different server, so do not reuse the earlier member token.
# LLL-298: fresh HOME, no configured team, and a deliberately long mixed-case
# answer prove the interactive first boot preserves explicit identifiers - it
# does not truncate to five characters or drop what it cannot derive.
# LLL-235 narrows that: the CASE is normalised, because a team key is
# uppercase whoever writes it, so 'Platform42' is stored and echoed as
# PLATFORM42 with its length and characters intact.
mkdir -p "$OUTSIDE/home"
printf '%s\n' 'Platform42' >"$OUTSIDE/team-answer"
# TASK-250: `exec`, so $! is the SERVER and not the subshell wrapping it.
# Without it, e2e_reap killed the subshell and left `lll up` running with a
# --pb-dir that e2e_end then deleted — orphans holding ports indefinitely,
# four of them found alive on a developer machine after a day of runs.
( cd "$OUTSIDE" && exec env -u LLL_TOKEN -u LLL_TEAM HOME="$OUTSIDE/home" LLL_URL="$OUT_URL" \
    "$LLL_ABS" up --no-open --port "$OUT_WEB_PORT" --pb-dir "$OUTSIDE/pb_data" <"$OUTSIDE/team-answer" ) \
  >"$OUT_LOG" 2>&1 &
OUTSIDE_PID=$!
endpoints=$(python3 "$REPO_ROOT"/scripts/board_startup.py --endpoints "$OUT_LOG") \
  || fail "outside process did not announce its endpoints"
OUT_URL=$(jq -r '.db_url' <<<"$endpoints")
wait_ok "$OUT_URL/api/health" 150 \
  || fail "lll up outside the checkout should boot now that migrations are embedded: $(cat "$OUT_LOG")"
# Migrated, not merely listening: an empty database answers /api/health too, and
# a collection query is what task-30's 404 actually came from.
out=$(curl -sf "$OUT_URL/api/collections/teams/records" \
  -H "Authorization: Bearer $(pb_superuser_token "$OUT_URL")" 2>&1) \
  || fail "the teams collection should exist outside the checkout, got: $out (log: $(cat "$OUT_LOG"))"
printf '%s' "$out" | grep -qF "Missing collection context" \
  && fail "booted unmigrated outside the checkout: $out"
# Health can be ready before the prompt/seed finishes. Wait for the completed
# board boot before checking the persisted key, not an arbitrary sleep.
for _ in $(seq 1 100); do
  grep -qF 'board  login ' "$OUT_LOG" && break
  sleep 0.1
done
grep -qF 'board  login ' "$OUT_LOG" || fail "interactive first boot did not finish: $(cat "$OUT_LOG")"
out=$(curl -sf "$OUT_URL/api/collections/teams/records" \
  -H "Authorization: Bearer $(pb_superuser_token "$OUT_URL")")
[ "$(jq -r '.items | length' <<<"$out")" = 1 ] || fail "interactive boot created unexpected teams: $out"
[ "$(jq -r '.items[0].key' <<<"$out")" = 'PLATFORM42' ] || fail "interactive boot mangled the typed team key: $out"
assert_contains "$(cat "$OUT_LOG")" 'created team PLATFORM42' "first-boot transcript echoes the key as stored"
e2e_reap "$OUTSIDE_PID"

echo "e2e_up: all assertions passed"
