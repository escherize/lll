#!/usr/bin/env bash
# e2e: ephemeral PocketBase + compiled lll CLI.
# Covers: create/list with ENG-1 style IDs, per-team numbering,
# forged duplicate (team, number) rejection, issue view (fields, unknown IDs),
# --json (jq roundtrips, expand.team), --state/--sort filters, glyph/priority
# display, write path (start/update/close/delete, explicit git branch creation and
# ID inference from the branch), members (add/list), comments (add via config
# 'me', authorless, list, in issue view), --assignee (create/update/list
# filter, unknown member, expand in --json), projects and labels (create/list,
# project view with its issues, --label/--project on issue create/update and
# as list filters, --search, unknown names, expand in --json), realtime watch
# (lll watch create/update/delete lines and server-side filters, lll issue
# watch transitions and comments, --json NDJSON, reconnect across a PB
# restart), completions (bash/zsh/fish parse smoke), issue url/id/title
# (explicit + branch-inferred), board and -w opener (stubbed 'open' on PATH;
# real gh runs for issue pr are manual), --limit, --help output, --version,
# fix-naming error messages (PB down, unknown team, broken .lll.toml,
# unknown command), config layering and its origins (config --list, the
# upward walk stopping at the git root, lll attach), login/logout and the
# superuser-gated token create (task-183), the one-command machine setup
# (login --url, member set-password, web_url derivation, errors naming the
# server; task-203/195), and the lll up web board (via e2e_web.sh).
set -euo pipefail
# E2E_PART=core runs only what needs this script's shared board. CI runs the
# rest (e2e_standalone.sh, e2e_web.sh, e2e_up.sh) as separate jobs (LLL-805);
# the default runs everything, which is what `mise run gate` does.
E2E_PART=${E2E_PART:-all}
case "$E2E_PART" in
  all | core) ;;
  *) echo "E2E_PART must be 'all' or 'core', got '$E2E_PART'" >&2; exit 2 ;;
esac
. "$(dirname "$0")/lib.sh"   # free_port, wait_ok, fail, assert_*, e2e_begin/end
e2e_begin

# Install cleanup before compilation or server startup can fail. The repo
# configuration has already been moved aside by e2e_begin.
WATCH_PIDS=""
cleanup() { # exit-status
  e2e_diagnose "$1"
  e2e_reap $WATCH_PIDS ${SPY_PIDS:-} ${PB_PID:-}
  e2e_end
}
e2e_trap_cleanup cleanup

python3 "$REPO_ROOT"/scripts/test_agent_dx_fleet.py
python3 "$REPO_ROOT"/scripts/test_agent_dx_fleet_oracle.py

PORT=$(free_port 20000 39999)
URL="http://127.0.0.1:$PORT"
WEB_PORT=$(free_port 40000 59999)
PB_LOG="$DATA_DIR/pb.log"
E2E_LOGS="$PB_LOG"

(cd "$REPO_ROOT" && lis build >/dev/null)
LIN="$REPO_ROOT/target/.lisette/bin/lll"

# TASK-187: from here on the suite runs under a scratch HOME. Config LAYERS
# (TASK-168), so every plain `"$LIN" ...` below was reading the developer's own
# ~/.config/lll/lll.toml; most survive only because they pin LLL_URL/LLL_TEAM
# in env and env outranks files. That is luck, not hermeticity: a home config
# with 'me' or 'sort' steers any assertion pinning neither, and one with a
# deployed 'url' and 'token' points an unpinned command at a live server
# (verified: `lll board` with a real HOME printed a fly.dev url).
#
# AFTER `lis build`, deliberately: the lis/go/mise caches live under HOME, and
# pinning it first makes every run recompile from scratch. The explicit
# HOME="$E2E_HOME" spellings further down are now redundant rather than wrong,
# so they stay - they document the requirement at the calls that most need it.
e2e_pin_home

# Embedded skills are available before configuration or a server exists.
skill_list=$(cd "$DATA_DIR" && "$LIN" skill list)
assert_contains "$skill_list" "software-factory" "skill list works outside the checkout"
skill_body=$(cd "$DATA_DIR" && "$LIN" skill get software-factory)
assert_contains "$skill_body" "# How work moves through a repo tracked on lll" "skill get reads the embedded body"
# The recipes ship too (LLL-847): a doc a person had to find and paste.
assert_contains "$skill_list" "recipe-matt-pocock-skills" "skill list shows the Matt Pocock recipe"
assert_contains "$skill_list" "recipe-pstack" "skill list shows the pstack recipe"
assert_contains "$(cd "$DATA_DIR" && "$LIN" skill get recipe-matt-pocock-skills)" "# Use lll as the tracker for Matt Pocock's skills" "skill get prints the Matt Pocock recipe"
assert_contains "$(cd "$DATA_DIR" && "$LIN" skill get recipe-pstack)" "# Use lll as the record for a pstack run" "skill get prints the pstack recipe"
if skill_extra=$(cd "$DATA_DIR" && "$LIN" skill list software-factory 2>&1); then
  fail "skill list silently ignored an extra argument"
fi
assert_contains "$skill_extra" "usage: lll skill list" "skill list extra-argument error names usage"
assert_contains "$skill_extra" "lll skill get NAME" "skill list error names the one-skill command"
skill_code=0
(cd "$DATA_DIR" && "$LIN" skill get nope >/dev/null 2>&1) || skill_code=$?
[ "$skill_code" = 3 ] || fail "skill get of an unknown skill must exit 3 (got $skill_code)"
contract=$(cd "$DATA_DIR" && "$LIN" help contract)
assert_contains "$contract" "# The lll CLI contract" "help contract prints the embedded contract"

# PocketBase is embedded in lll (gopb), so there is no external binary to
# install. `lll up` needs a team and refuses to start without one; ENG is the
# one this suite uses anyway, and seed_team below fixes up its display name.
start_pb() {
  # USER is pinned: `lll up` seeds a member named after it on first boot
  # (task-31), and the member assertions below must not depend on who runs
  # this suite. HOME is pinned because that first boot WRITES 'me' to the home
  # config now (TASK-168), and a suite must not rewrite the developer's own.
  LLL_URL="$URL" LLL_TEAM=ENG USER=e2e HOME="$E2E_HOME" "$LIN" up --no-open \
    --pb-dir "$DATA_DIR/pb_data" --port "$WEB_PORT" </dev/null >>"$PB_LOG" 2>&1 &
  PB_PID=$!
  wait_ok "$URL/api/health" 150
}
start_pb || { echo "FAIL: lll up did not start" >&2; cat "$PB_LOG" >&2; exit 1; }
# --- TASK-181: the suite rides a member token --------------------------------
# The rules refuse tokenless requests now, so bootstrap one before anything
# else talks to PocketBase: the superuser API creates e2e-agent with a known
# password, auth-with-password issues the member token, and every CLI verb
# below inherits it through the environment. The direct curls further down
# name the header explicitly, each with a reason.
E2E_TOKEN=$(pb_member_token "$URL" e2e-agent e2e-agent@lll.test e2e-agent-pass-123) \
  || fail "bootstrapping the e2e member token"
[ -n "$E2E_TOKEN" ] && [ "$E2E_TOKEN" != "null" ] || fail "pb_member_token returned no token"
export LLL_TOKEN="$E2E_TOKEN"
AUTH_HDR="Authorization: Bearer $E2E_TOKEN"
# `lll up` created ENG with name "ENG"; create-or-fetch, then set the name the
# assertions expect. Idempotent so the mid-suite restart cannot double-create.
seed_team() { # key name -> prints the record id
  q=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(f"key=\x27{sys.argv[1]}\x27"))' "$1")
  id=$(curl -sf -H "$AUTH_HDR" "$URL/api/collections/teams/records?filter=$q" \
       | python3 -c 'import json,sys; it=json.load(sys.stdin)["items"]; print(it[0]["id"] if it else "")')
  if [ -z "$id" ]; then
    # `lll up` seeds the configured team itself, concurrently. Losing that race
    # means a 400 on the unique key, which curl -sf swallows into an empty body
    # and json_id then chokes on. Whoever won, look it up again.
    id=$(curl -sf -X POST -H "$AUTH_HDR" "$URL/api/collections/teams/records" \
      -H 'Content-Type: application/json' -d "{\"key\":\"$1\",\"name\":\"$2\"}" \
      | python3 -c 'import json,sys
try: print(json.load(sys.stdin)["id"])
except Exception: print("")')
    for _ in 1 2 3 4 5; do
      [ -n "$id" ] && break
      sleep 0.2
      id=$(curl -sf -H "$AUTH_HDR" "$URL/api/collections/teams/records?filter=$q" \
           | python3 -c 'import json,sys; it=json.load(sys.stdin)["items"]; print(it[0]["id"] if it else "")')
    done
    [ -n "$id" ] || fail "seeding team $1: neither create nor lookup produced an id"
  fi
  # The rename must actually stick before the suite moves on, on EVERY path:
  # `lll up` names a fresh team after its key, so losing the create race above
  # used to leave the boot's "ENG" in place — half a suite later
  # 'team list has name' failed (seen on a loaded runner, twice in a row).
  named=""
  for _ in 1 2 3 4 5; do
    curl -sf -X PATCH -H "$AUTH_HDR" "$URL/api/collections/teams/records/$id" \
      -H 'Content-Type: application/json' -d "{\"name\":\"$2\"}" >/dev/null
    named=$(curl -sf -H "$AUTH_HDR" "$URL/api/collections/teams/records/$id" \
      | python3 -c 'import json,sys; print(json.load(sys.stdin)["name"])')
    [ "$named" = "$2" ] && break
    sleep 0.2
  done
  [ "$named" = "$2" ] || fail "seeding team $1: rename to '$2' never stuck (saw '$named')"
  printf '%s' "$id"
}
ENG_ID=$(seed_team ENG Engineering)
OPS_ID=$(seed_team OPS Operations)
[ -n "$ENG_ID" ] && [ -n "$OPS_ID" ] || fail "seeding teams"

# --- TASK-181 + TASK-319: unauthenticated requests are refused, as 401 -----
# PocketBase applies rules as FILTERS: a guest list used to get 200 with zero
# items, view/update/delete 404, create 400 - no data, no mutation, but
# silence every client except lll's own read as "no issues". gopb's request
# hooks now answer 401 to any record request with no auth at all, before the
# lookup, so nothing about existence leaks and nobody mistakes a refusal
# for an empty board. The property under test stays: no data, no mutation.
anon=$(curl -s "$URL/api/collections/issues/records")
[ "$(printf '%s' "$anon" | jq '.items // [] | length')" = 0 ] \
  || fail "an unauthenticated issue list leaked records: $anon"
code=$(curl -s -o /dev/null -w '%{http_code}' "$URL/api/collections/issues/records?perPage=1")
[ "$code" = 401 ] || fail "unauthenticated list: expected 401, got $code"
assert_contains "$anon" "Authentication required" "the 401 names the fix"
code=$(curl -s -o /dev/null -w '%{http_code}' "$URL/api/collections/issues/records/$ENG_ID")
[ "$code" = 401 ] || fail "unauthenticated view: expected 401, got $code"
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
  "$URL/api/collections/issues/records" -H 'Content-Type: application/json' \
  -d "{\"team\":\"$ENG_ID\",\"title\":\"anonymous create\",\"state\":\"todo\"}")
[ "$code" = 401 ] || fail "unauthenticated create: expected 401, got $code"
code=$(curl -s -o /dev/null -w '%{http_code}' -X PATCH \
  "$URL/api/collections/issues/records/$ENG_ID" -H 'Content-Type: application/json' \
  -d '{"title":"anonymous patch"}')
[ "$code" = 401 ] || fail "unauthenticated update: expected 401, got $code"
code=$(curl -s -o /dev/null -w '%{http_code}' -X DELETE \
  "$URL/api/collections/issues/records/$ENG_ID")
[ "$code" = 401 ] || fail "unauthenticated delete: expected 401, got $code"

# The same sweep across every collection: a guest list and a guest create
# are both 401. The browser-shaped version of this request - what a page or
# script would fire at PocketBase directly - is the same tokenless call.
for coll in teams members projects labels issues comments docs views favorites claims; do
  code=$(curl -s -o /dev/null -w '%{http_code}' "$URL/api/collections/$coll/records")
  [ "$code" = 401 ] || fail "unauthenticated list of $coll: expected 401, got $code"
  code=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
    "$URL/api/collections/$coll/records" -H 'Content-Type: application/json' -d '{}')
  [ "$code" = 401 ] || fail "unauthenticated create on $coll: expected 401, got $code"
done

# The token flips every one of those answers: a member list is 200 with
# whatever is there.
code=$(curl -s -o /dev/null -w '%{http_code}' -H "$AUTH_HDR" \
  "$URL/api/collections/issues/records?perPage=1")
[ "$code" = 200 ] || fail "authenticated member list: expected 200, got $code"

# --- create + list shows ENG-1 style identifier ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "First engineering issue")
assert_contains "$out" "Created ENG-1: First engineering issue" "create output"

out=$(LLL_URL=$URL "$LIN" issue list)
assert_contains "$out" "ENG-1" "list shows ENG-1"
assert_contains "$out" "First engineering issue" "list shows title"
assert_contains "$out" "todo" "list shows state"

# --- per-team numbering: interleaved creates yield ENG-1, OPS-1, ENG-2 ---
out=$(LLL_URL=$URL LLL_TEAM=OPS "$LIN" issue create -t "First ops issue")
assert_contains "$out" "Created OPS-1" "ops numbering starts at 1"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Second engineering issue")
assert_contains "$out" "Created ENG-2" "eng numbering continues at 2"

out=$(LLL_URL=$URL "$LIN" issue list)
assert_contains "$out" "ENG-1" "list has ENG-1"
assert_contains "$out" "ENG-2" "list has ENG-2"
assert_contains "$out" "OPS-1" "list has OPS-1"
assert_not_contains "$out" "OPS-2" "no OPS-2"

# --- forged duplicate (team, number) rejected by unique index ---
# As a superuser: a member's explicit number is the server's to replace
# (LLL-678), so only a superuser's can collide.
FORGE_TOK=$(pb_superuser_token "$URL") || fail "superuser token for the forged duplicate"
status=$(curl -s -o "$DATA_DIR/forged.json" -w '%{http_code}' -H "Authorization: Bearer $FORGE_TOK" \
  -X POST "$URL/api/collections/issues/records" \
  -H 'Content-Type: application/json' \
  -d "{\"team\":\"$ENG_ID\",\"number\":1,\"title\":\"forged\",\"state\":\"todo\"}")
[ "$status" = "400" ] || fail "forged duplicate: expected HTTP 400, got $status: $(cat "$DATA_DIR/forged.json")"

# --- team commands ---
out=$(LLL_URL=$URL "$LIN" team list)
assert_contains "$out" "ENG" "team list has ENG"
assert_contains "$out" "Engineering" "team list has name"
assert_contains "$out" "OPS" "team list has OPS"

out=$(LLL_URL=$URL "$LIN" team create --key QA -n "Quality")
assert_contains "$out" "Created team QA: Quality" "team create output"
out=$(LLL_URL=$URL "$LIN" team list)
assert_contains "$out" "QA" "team list has created QA"

# LLL-235: a team key is uppercase whoever writes it, and lookups ask for the
# same normalised form - a key that normalised on write but not on read would
# leave `LLL_TEAM=eng` naming a team it could not find.
out=$(LLL_URL=$URL "$LIN" team create low -n "Lowercase Asked")
assert_contains "$out" "Created team LOW: Lowercase Asked" "a lowercase positional key is stored uppercase"
# LLL-644 (D6): -k is the doc kind now; team create names --key.
if out=$(LLL_URL=$URL "$LIN" team create -k NOPE -n "Short key" 2>&1); then
  fail "team create -k must refuse the removed spelling"
fi
assert_contains "$out" "unknown flag: '-k'; did you mean '--key'?" "team create -k names --key"
if out=$(LLL_URL=$URL "$LIN" team create BOTH --key BOTH -n "Both" 2>&1); then
  fail "team create must refuse the key in both forms"
fi
assert_contains "$out" "not both" "team create refuses positional and --key together"
out=$(LLL_URL=$URL "$LIN" team list)
assert_contains "$out" "LOW" "team list shows the uppercase key"
assert_not_contains "$out" "	low	" "the typed lowercase key is not a second team"
# Read back by the spelling that was typed, and by the stored one.
out=$(LLL_URL=$URL "$LIN" team view low)
assert_contains "$out" "Key:    LOW" "a lowercase key looks up the uppercase team"
assert_cli_lacks "a lowercase LLL_TEAM resolves" "no team with key" env LLL_URL=$URL LLL_TEAM=low "$LIN" issue list
# The server enforces it too, so the raw API cannot mint a second spelling.
api_team=$(curl -s -H "Authorization: Bearer $LLL_TOKEN" -H 'Content-Type: application/json' \
  -d '{"key":"raw","name":"Raw API"}' "$URL/api/collections/teams/records")
assert_contains "$api_team" '"key":"RAW"' "a raw API create is normalised by the server"
LLL_URL=$URL "$LIN" team delete RAW >/dev/null 2>&1 || true
LLL_URL=$URL "$LIN" team delete LOW >/dev/null 2>&1 || true

out=$(LLL_URL=$URL "$LIN" team view ENG)
assert_contains "$out" "Key:    ENG" "team view key"
assert_contains "$out" "Name:   Engineering" "team view name"
assert_contains "$out" "Issues: 2" "team view issue count"
assert_not_contains "$out" "Archived" "team view says nothing about archive for a live team"

# --- TASK-210: team archive / unarchive — the lifecycle end ---
out=$(LLL_URL=$URL "$LIN" team archive QA)
assert_contains "$out" "Archived team QA" "team archive says what it did"
assert_contains "$out" "lll team unarchive QA" "team archive names the way back"
out=$(LLL_URL=$URL "$LIN" team list)
assert_contains "$out" "ENG" "team list still lists the live teams"
assert_not_contains "$out" "QA" "team list hides archived teams by default"
out=$(LLL_URL=$URL "$LIN" team list --archived)
assert_contains "$out" "QA	Quality	(archived)" "team list --archived shows archived teams, marked"
assert_contains "$out" "ENG" "team list --archived still shows live teams"
out=$(LLL_URL=$URL "$LIN" team list --archived --json)
printf '%s' "$out" | jq -e '.items[] | select(.key == "QA") | .archived == true' >/dev/null \
  || fail "team list --json does not carry the archived flag"
out=$(LLL_URL=$URL "$LIN" team view QA)
assert_contains "$out" "Archived: yes" "team view says the team is archived"

# Archived teams take no new work: create and attach refuse with the fix.
out=$(LLL_URL=$URL LLL_TEAM=QA "$LIN" issue create -t "never created" 2>&1) \
  && fail "issue create in an archived team should exit non-zero"
assert_contains "$out" "team QA is archived; run 'lll team unarchive QA' first" \
  "create against an archived team names the fix"
ARCHDIR="$DATA_DIR/attach-archived"
LLL_HERE="$LIN"
mkdir -p "$ARCHDIR"
git -C "$ARCHDIR" init -q
out=$(cd "$ARCHDIR" && LLL_URL=$URL HOME="$E2E_HOME" "$LLL_HERE" attach --key QA 2>&1) \
  && fail "attaching to an archived team should exit non-zero"
assert_contains "$out" "team QA is archived" "attach against an archived team names the fix"
[ ! -f "$ARCHDIR/.lll.toml" ] || fail "a refused attach still wrote .lll.toml"

# Unarchive brings it back — the data was there all along.
out=$(LLL_URL=$URL "$LIN" team unarchive QA)
assert_contains "$out" "Unarchived team QA" "team unarchive says what it did"
out=$(LLL_URL=$URL "$LIN" team list)
assert_contains "$out" "QA" "an unarchived team is back in the default list"
out=$(LLL_URL=$URL LLL_TEAM=QA "$LIN" issue create -t "QA lives again")
assert_contains "$out" "Created QA-1" "an unarchived team takes new issues again"

# LLL-679: an archived team is read-only, so its open issues are not ready:
# not in list --ready across every team, and never offered by issue next.
LLL_URL=$URL "$LIN" team archive QA >/dev/null
assert_cli_lacks "list --ready with no team skips an archived team" "QA-1" \
  in_dir "$DATA_DIR" env -u LLL_TEAM LLL_URL=$URL "$LIN" issue list --ready
out=$(cd "$DATA_DIR" && env -u LLL_TEAM LLL_URL=$URL "$LIN" issue next 2>&1 || true)
assert_contains "$out" "ENG-" "issue next with no team offers a live team's issue"
assert_not_contains "$out" "QA-" "issue next with no team never offers an archived team's issue"
set +e
out=$(cd "$DATA_DIR" && env -u LLL_TEAM LLL_URL=$URL "$LIN" issue next --team QA 2>&1); rc=$?
set -e
[ "$rc" -eq 5 ] || fail "issue next in an archived team: expected exit 5, got $rc: $out"
LLL_URL=$URL "$LIN" team unarchive QA >/dev/null

# --- LLL_TEAM scopes issue list by default ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list)
assert_contains "$out" "ENG-1" "scoped list has ENG-1"
assert_not_contains "$out" "OPS-1" "scoped list hides OPS-1"

# --- config init ---
LLL_ABS="$LIN"
WORK="$DATA_DIR/work"
FAKEHOME="$DATA_DIR/home"
mkdir -p "$WORK" "$FAKEHOME/.config/lll"

out=$(cd "$WORK" && "$LLL_ABS" config init)
assert_contains "$out" "Wrote .lll.toml" "config init output"
assert_contains "$(cat "$WORK/.lll.toml")" "url = " "template mentions url"
assert_contains "$(cat "$WORK/.lll.toml")" "team = " "template mentions team"
if (cd "$WORK" && "$LLL_ABS" config init >/dev/null 2>&1); then
  fail "config init overwrote an existing .lll.toml"
fi
rm "$WORK/.lll.toml"

# --- endpoint settings replace a key instead of appending duplicates ---
SET_HOME="$DATA_DIR/sethome"
mkdir -p "$SET_HOME"
HOME_TOML="$SET_HOME/.config/lll/lll.toml"
out=$(cd "$WORK" && HOME="$SET_HOME" "$LLL_ABS" config set url "$URL")
assert_contains "$out" "$HOME_TOML" "endpoint setting names its file"
(cd "$WORK" && HOME="$SET_HOME" "$LLL_ABS" config set url "$URL" >/dev/null)
[ "$(grep -c '^url = ' "$HOME_TOML")" = 1 ] || fail "duplicate endpoint key"
[ ! -e "$WORK/.lll.toml" ] || fail "endpoint setting wrote repo config"
out=$(cd "$WORK" && "$LLL_ABS" config set me alice 2>&1) && fail "removed me setting was accepted"
assert_contains "$out" "supported keys: url, web_url" "me setting is removed"

# --- LLL-400: the config ROOT is overridable ------------------------------
# A harness that cannot set HOME can still set an environment variable. Fleet
# workers that could write HOME but not set it wrote 'config set me' into the
# developer's own ~/.config/lll/lll.toml six times in one replay, so this is
# about damage to a real person's machine, not tidiness.
#
# HOME is pinned to $SET_HOME throughout, so any write reaching $SET_HOME
# instead of the override is the bug: it proves the override was ignored
# WITHOUT having to touch the developer's actual home directory to find out.
ROOT_A="$DATA_DIR/cfgroot-a"
ROOT_B="$DATA_DIR/cfgroot-b"
ROOT_XDG="$DATA_DIR/cfgroot-xdg"
HOME_TOML_BEFORE=$(cat "$HOME_TOML")

(cd "$WORK" && HOME="$SET_HOME" LLL_CONFIG_HOME="$ROOT_A" LLL_URL=$URL "$LLL_ABS" config set web_url http://root-a.test >/dev/null)
assert_contains "$(cat "$ROOT_A/lll/lll.toml" 2>&1)" 'web_url = "http://root-a.test"' \
  "LLL_CONFIG_HOME puts the config under its own root"

# Two workers must not be able to collide, which is the whole point.
(cd "$WORK" && HOME="$SET_HOME" LLL_CONFIG_HOME="$ROOT_B" LLL_URL=$URL "$LLL_ABS" config set web_url http://root-b.test >/dev/null)
assert_contains "$(cat "$ROOT_A/lll/lll.toml")" 'web_url = "http://root-a.test"' \
  "a second worker's config did not reach into the first's"

# ~/.config IS the XDG default, so honouring the variable finishes a convention
# the path already followed.
(cd "$WORK" && HOME="$SET_HOME" XDG_CONFIG_HOME="$ROOT_XDG" LLL_URL=$URL "$LLL_ABS" config set web_url http://xdg-root.test >/dev/null)
assert_contains "$(cat "$ROOT_XDG/lll/lll.toml" 2>&1)" 'web_url = "http://xdg-root.test"' \
  "XDG_CONFIG_HOME is honoured when LLL_CONFIG_HOME is unset"

# The app-specific override wins over the ecosystem one.
(cd "$WORK" && HOME="$SET_HOME" LLL_CONFIG_HOME="$ROOT_A" XDG_CONFIG_HOME="$ROOT_XDG" LLL_URL=$URL \
  "$LLL_ABS" config set web_url http://precedence.test >/dev/null)
assert_contains "$(cat "$ROOT_A/lll/lll.toml")" 'web_url = "http://precedence.test"' "LLL_CONFIG_HOME beats XDG_CONFIG_HOME"
assert_contains "$(cat "$ROOT_XDG/lll/lll.toml")" 'web_url = "http://xdg-root.test"' "the XDG root was left alone"

# None of that may have touched the home config the rest of this section uses.
[ "$(cat "$HOME_TOML")" = "$HOME_TOML_BEFORE" ] \
  || fail "an overridden config root still wrote the home config: $(cat "$HOME_TOML")"

# --list must attribute the file it actually read, or the override is invisible.
out=$(cd "$WORK" && HOME="$SET_HOME" LLL_CONFIG_HOME="$ROOT_B" LLL_URL=$URL "$LLL_ABS" config --list)
assert_contains "$out" "$ROOT_B/lll/lll.toml" "config --list names the overridden root"

# --- config --list: every value and the file it came from (TASK-168) ---
# The failure this answers is silent, so it has to name origins, not values.
printf 'url = "%s"\nme = "homer"\n' "$URL" > "$HOME_TOML"
printf 'team = "ENG"\n' > "$WORK/.lll.toml"
out=$(cd "$WORK" && env -u LLL_URL -u LLL_TEAM -u LLL_ME -u LLL_SORT -u LLL_WEB_URL \
  HOME="$SET_HOME" "$LLL_ABS" config --list)
assert_contains "$out" "file:$HOME_TOML	url=$URL	API base (reads and writes)" "--list names the API role and home origin"
assert_contains "$out" "file:.lll.toml	team=ENG" "--list attributes team to the repo file"
assert_not_contains "$out" "me=homer" "legacy me is no longer an effective setting"
assert_contains "$out" "unset	web_url=	board base (browser links)" "--list names the board role even when unset"
assert_contains "$out" "unset	sort=" "--list marks a key nothing set"
out=$(cd "$WORK" && LLL_TEAM=FROMENV HOME="$SET_HOME" "$LLL_ABS" config --list)
assert_contains "$out" "env:LLL_TEAM	team=FROMENV" "--list attributes an override to the env var"
# LLL-644: 'config list' is the verb, '--list' its alias; 'config get' reads one.
out=$(cd "$WORK" && LLL_TEAM=FROMENV HOME="$SET_HOME" "$LLL_ABS" config list)
assert_contains "$out" "env:LLL_TEAM	team=FROMENV" "config list is the same listing"
out=$(cd "$WORK" && LLL_TEAM=FROMENV HOME="$SET_HOME" "$LLL_ABS" config get team)
[ "$out" = "FROMENV" ] || fail "config get team printed '$out', want FROMENV"
if out=$(cd "$WORK" && env -u LLL_SORT HOME="$SET_HOME" "$LLL_ABS" config get sort 2>&1); then
  fail "config get of an unset key must fail"
fi
assert_contains "$out" "sort is not set" "config get names an unset key"
if out=$(cd "$WORK" && HOME="$SET_HOME" "$LLL_ABS" config get token 2>&1); then
  fail "config get token must refuse to print the secret"
fi
assert_contains "$out" "the token is a secret" "config get refuses the token"
# LLL-687 review: `key = ""` (the template's `# token = ""`, uncommented)
# names nothing. The key stays unset: no source, no committed-token warning,
# and 'config get' still exits 1.
printf 'team = "ENG"\nsort = ""\ntoken = ""\n' > "$WORK/.lll.toml"
out=$(cd "$WORK" && env -u LLL_URL -u LLL_TEAM -u LLL_SORT -u LLL_TOKEN -u LLL_WEB_URL \
  HOME="$SET_HOME" "$LLL_ABS" config list)
assert_contains "$out" "unset	sort=" "an empty sort in the repo file leaves sort unset"
assert_contains "$out" "unset	token=" "an empty token in the repo file leaves the token unset"
assert_not_contains "$out" "warning: the token" "an empty token is not a committed token"
set +e
out=$(cd "$WORK" && env -u LLL_SORT HOME="$SET_HOME" "$LLL_ABS" config get sort 2>&1)
code=$?
set -e
[ "$code" = 1 ] || fail "config get of an empty sort exited $code, want 1"
assert_contains "$out" "sort is not set" "config get calls an empty sort unset"
printf 'team = "ENG"\n' > "$WORK/.lll.toml"

# --- layering: repo team and home endpoint combine; legacy me is ignored ---
# First-wins made a committed repo file impossible; this is what replaced it.
out=$(cd "$WORK" && env -u LLL_URL -u LLL_TEAM HOME="$SET_HOME" "$LLL_ABS" issue list)
assert_contains "$out" "ENG-1" "repo team layered over the home url"
assert_not_contains "$out" "OPS-1" "repo team scopes the list"
out=$(cd "$WORK" && env -u LLL_URL -u LLL_TEAM HOME="$SET_HOME" "$LLL_ABS" config --list)
assert_contains "$out" "team=ENG" "config --list shows the layered team"
assert_not_contains "$out" "me=homer" "legacy identity is ignored when files layer"

# --- discovery walks up to the repo root, not just the cwd (TASK-168) ---
# Running from a subdirectory used to fall through to the home config and use
# the wrong team, silently. The walk stops AT the git root: a .lll.toml above
# it must stay out of reach, or one stray file captures every repo beneath it.
WALK="$DATA_DIR/walk"
mkdir -p "$WALK/repo/deep/deeper"
printf 'team = "STRAY"\n' > "$WALK/.lll.toml"
git -C "$WALK/repo" init -q
printf 'team = "ENG"\n' > "$WALK/repo/.lll.toml"
out=$(cd "$WALK/repo/deep/deeper" && env -u LLL_TEAM HOME="$SET_HOME" "$LLL_ABS" issue list)
assert_contains "$out" "ENG-1" "a subdirectory finds the repo root's team"
rm "$WALK/repo/.lll.toml"
out=$(cd "$WALK/repo/deep/deeper" && env -u LLL_TEAM HOME="$SET_HOME" "$LLL_ABS" config --list)
assert_contains "$out" "unset	team=" "the walk stops at the git root"
assert_not_contains "$out" "STRAY" "a .lll.toml above the repo root is never read"

# --- attach: one command, one line, the team created (TASK-168) ---
# TASK-242: bare `lll attach` asks the server before inventing a key. This
# server has several teams by now, so it must refuse and name them rather than
# create a team from the directory name — the behaviour that put a junk team
# on all three servers of the onboarding usability runs. The derived key is
# still the answer on an EMPTY server, asserted further down.
ATTACH="$DATA_DIR/attach/lllattachdemo"
mkdir -p "$ATTACH/sub"
git -C "$ATTACH" init -q
out=$(cd "$ATTACH/sub" && LLL_URL=$URL HOME="$SET_HOME" "$LLL_ABS" attach 2>&1) && \
  fail "bare attach succeeded on a multi-team server"
assert_contains "$out" "say which: lll attach --key KEY" "bare attach refuses to guess"
assert_contains "$out" "ENG" "bare attach names the teams it found"
[ -f "$ATTACH/.lll.toml" ] && fail "a refused attach still wrote .lll.toml"
# -k is the answer it asked for. The repo root, not the subdirectory it was
# run from: matched on the tail because git reports the path with symlinks
# resolved and $DATA_DIR is not.
out=$(cd "$ATTACH/sub" && LLL_URL=$URL HOME="$SET_HOME" "$LLL_ABS" attach --key LLLAT)
assert_contains "$out" "lllattachdemo/.lll.toml" "attach names the file at the repo root"
assert_contains "$out" "created team LLLAT" "attach --key created the team"
[ "$(cat "$ATTACH/.lll.toml")" = 'team = "LLLAT"' ] \
  || fail "attach wrote more than the team: $(cat "$ATTACH/.lll.toml")"
# Idempotent, and -k overrides the derived key.
out=$(cd "$ATTACH" && LLL_URL=$URL HOME="$SET_HOME" "$LLL_ABS" attach --key ENG)
assert_contains "$out" "team ENG already exists" "attach reuses an existing team"
[ "$(cat "$ATTACH/.lll.toml")" = 'team = "ENG"' ] \
  || fail "attach --key did not replace the key: $(cat "$ATTACH/.lll.toml")"
# And that one committed line is the whole attachment: no url, no me needed.
out=$(cd "$ATTACH/sub" && env -u LLL_TEAM LLL_URL=$URL HOME="$SET_HOME" "$LLL_ABS" issue list)
assert_contains "$out" "ENG-1" "an attached repo is scoped from its committed file"
# --- setup: the skills and the pointer where each harness reads them (LLL-846) ---
# In the repo attach just wrote, from a subdirectory: the files go at the repo
# root. LLL_URL names a closed port, because setup reads only the binary.
printf '# House rules\n\nNever push to main.\n' > "$ATTACH/AGENTS.md"
for harness in claude codex; do
  case $harness in
    claude) skills_dir=.claude/skills; pointer=CLAUDE.md ;;
    codex) skills_dir=.agents/skills; pointer=AGENTS.md ;;
  esac
  out=$(cd "$ATTACH/sub" && LLL_URL=http://127.0.0.1:1 HOME="$SET_HOME" "$LLL_ABS" setup $harness)
  assert_contains "$out" "wrote " "setup $harness says what it wrote"
  assert_contains "$out" "lllattachdemo/$pointer" "setup $harness names the instructions file at the repo root"
  for name in $("$LLL_ABS" skill list | cut -f1); do
    [ "$(cat "$ATTACH/$skills_dir/$name/SKILL.md")" = "$("$LLL_ABS" skill get "$name")" ] \
      || fail "setup $harness: $skills_dir/$name/SKILL.md is not the shipped skill"
    assert_contains "$out" "lllattachdemo/$skills_dir/$name/SKILL.md" "setup $harness names the $name skill it wrote"
  done
  grep -q "($skills_dir/lll/SKILL.md)" "$ATTACH/$pointer" \
    || fail "setup $harness: $pointer does not point at the lll skill"
  before=$(cd "$ATTACH" && find . -path ./.git -prune -o -type f -exec cksum {} + | sort)
  out=$(cd "$ATTACH/sub" && LLL_URL=http://127.0.0.1:1 HOME="$SET_HOME" "$LLL_ABS" setup $harness)
  assert_contains "$out" "nothing to change" "a second setup $harness says nothing changed"
  assert_not_contains "$out" "wrote " "a second setup $harness writes nothing"
  after=$(cd "$ATTACH" && find . -path ./.git -prune -o -type f -exec cksum {} + | sort)
  [ "$before" = "$after" ] || fail "a second setup $harness changed a file"
done
# The instructions the repo already had are still there, above the block.
[ "$(head -3 "$ATTACH/AGENTS.md")" = "$(printf '# House rules\n\nNever push to main.')" ] \
  || fail "setup codex changed text outside its block: $(head -5 "$ATTACH/AGENTS.md")"
[ ! -e "$ATTACH/sub/AGENTS.md" ] || fail "setup wrote into the subdirectory, not the repo root"
# --- attach outside a repo: plain directories attach too (TASK-212) ---
# Its own subtree, never $DATA_DIR: a .lll.toml at the top would be inherited
# by every later assertion run from $WORK, which sits under it.
PLAIN="$DATA_DIR/plain/scratchpad"
mkdir -p "$PLAIN/sub"
out=$(cd "$PLAIN" && LLL_URL=$URL HOME="$SET_HOME" "$LLL_ABS" attach --key ENG)
assert_contains "$out" "scratchpad/.lll.toml" "attach in a plain dir writes at the cwd"
assert_contains "$out" "every subdirectory" "attach in a plain dir says subdirs inherit"
[ "$(cat "$PLAIN/.lll.toml")" = 'team = "ENG"' ] \
  || fail "plain-dir attach wrote more than the team: $(cat "$PLAIN/.lll.toml")"
# Inheritance: the subtree resolves the team with nothing of its own.
out=$(cd "$PLAIN/sub" && env -u LLL_TEAM LLL_URL=$URL HOME="$SET_HOME" "$LLL_ABS" issue list)
assert_contains "$out" "ENG-1" "a subdirectory of a plain dir inherits its team"
# A checkout under that plain dir is a boundary: the walk stops at .git rather
# than handing someone's repo a team from a directory above it.
mkdir -p "$PLAIN/inner"
git -C "$PLAIN/inner" init -q
out=$(cd "$PLAIN/inner" && env -u LLL_TEAM HOME="$SET_HOME" "$LLL_ABS" config --list)
assert_contains "$out" "team=" "config --list lists the team key"
assert_not_contains "$out" "ENG" "a .git boundary stops the plain-dir walk"
# $HOME is exclusive, from below it and from home itself: ~/.config/lll/lll.toml
# is the deliberate way to set a machine-wide team.
printf 'team = "HOMET"\n' > "$SET_HOME/.lll.toml"
mkdir -p "$SET_HOME/scratch"
out=$(cd "$SET_HOME/scratch" && env -u LLL_TEAM HOME="$SET_HOME" "$LLL_ABS" config --list)
assert_contains "$out" "team=" "config --list lists the team key"
assert_not_contains "$out" "HOMET" "a .lll.toml directly in \$HOME captures nothing"
out=$(cd "$SET_HOME" && env -u LLL_TEAM HOME="$SET_HOME" "$LLL_ABS" config --list)
assert_contains "$out" "team=" "config --list lists the team key"
assert_not_contains "$out" "HOMET" "a .lll.toml in \$HOME captures nothing from \$HOME itself"
rm -f "$SET_HOME/.lll.toml"

rm -f "$WORK/.lll.toml"

# --- config precedence: env > ./.lll.toml > ~/.config/lll/lll.toml ---
printf 'url = "%s"\nteam = "OPS"\n' "$URL" > "$FAKEHOME/.config/lll/lll.toml"

# home file alone supplies url + team
out=$(cd "$WORK" && env -u LLL_URL -u LLL_TEAM HOME="$FAKEHOME" "$LLL_ABS" issue list)
assert_contains "$out" "OPS-1" "home config scopes to OPS"
assert_not_contains "$out" "ENG-1" "home config hides ENG"

# project file beats home file
printf 'url = "%s"\nteam = "ENG"\n' "$URL" > "$WORK/.lll.toml"
out=$(cd "$WORK" && env -u LLL_URL -u LLL_TEAM HOME="$FAKEHOME" "$LLL_ABS" issue list)
assert_contains "$out" "ENG-1" "project config scopes to ENG"
assert_not_contains "$out" "OPS-1" "project config beats home config"

# env beats project file
out=$(cd "$WORK" && env -u LLL_URL LLL_TEAM=OPS HOME="$FAKEHOME" "$LLL_ABS" issue list)
assert_contains "$out" "OPS-1" "env scopes to OPS"
assert_not_contains "$out" "ENG-1" "env beats project config"

# --- issue view: full fields, glyphs, priority, relative dates, description ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Fix login flow" --priority 2)
assert_contains "$out" "Created ENG-3: Fix login flow" "create with --priority"

ENG3_ID=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --json | \
  jq -r '.items[] | select(.title=="Fix login flow") | .id')
[ -n "$ENG3_ID" ] || fail "resolving ENG-3 record id from --json"
curl -sf -X PATCH "$URL/api/collections/issues/records/$ENG3_ID" -H "$AUTH_HDR" \
  -H 'Content-Type: application/json' \
  -d '{"description":"First paragraph of the description.\n\nSecond paragraph."}' >/dev/null

out=$(LLL_URL=$URL "$LIN" issue view ENG-3)
assert_contains "$out" "ENG-3 Fix login flow" "view header"
assert_contains "$out" "State:" "view state label"
assert_contains "$out" "○ todo" "view state glyph"
assert_contains "$out" "Priority:  high" "view priority"
assert_contains "$out" "Created:   just now" "view relative created"
assert_contains "$out" "Updated:   just now" "view relative updated"
assert_contains "$out" "First paragraph of the description." "view description"
assert_contains "$out" "Second paragraph." "view description second paragraph"

# --- issue view: unknown IDs exit nonzero and name the fix ---
set +e
out=$(LLL_URL=$URL "$LIN" issue view OPS-99 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "view OPS-99: expected nonzero exit"
assert_contains "$out" "issue OPS-99 not found" "view unknown number message"
assert_contains "$out" "lll issue list" "view unknown ID names the fix"

set +e
out=$(LLL_URL=$URL "$LIN" issue view ZZZ-1 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "view ZZZ-1: expected nonzero exit"
assert_contains "$out" "issue ZZZ-1 not found" "view unknown team message"

set +e
out=$(LLL_URL=$URL "$LIN" issue view not-an-id 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "view not-an-id: expected nonzero exit"
assert_contains "$out" "not an issue ID" "view malformed ID message"

# --- --json parses with jq and resolves expand.team ---
title=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --json | jq -r '.items[0].title')
[ -n "$title" ] && [ "$title" != "null" ] || fail "list --json: .items[0].title empty"
key=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --json | jq -r '.items[0].expand.team.key')
[ "$key" = "ENG" ] || fail "list --json: expected expand.team.key ENG, got '$key'"

vtitle=$(LLL_URL=$URL "$LIN" issue view ENG-3 --json | jq -r '.title')
[ "$vtitle" = "Fix login flow" ] || fail "view --json: expected title roundtrip, got '$vtitle'"
vkey=$(LLL_URL=$URL "$LIN" issue view ENG-3 --json | jq -r '.expand.team.key')
[ "$vkey" = "ENG" ] || fail "view --json: expected expand.team.key ENG, got '$vkey'"

# --- --state filters; invalid state rejected ---
curl -sf -X PATCH "$URL/api/collections/issues/records/$ENG3_ID" -H "$AUTH_HDR" \
  -H 'Content-Type: application/json' -d '{"state":"in-review"}' >/dev/null

out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --state in-review)
assert_contains "$out" "ENG-3" "state filter shows in-review issue"
assert_not_contains "$out" "ENG-1" "state filter hides todo issues"

set +e
out=$(LLL_URL=$URL "$LIN" issue list --state bogus 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "list --state bogus: expected nonzero exit"
assert_contains "$out" "unknown state 'bogus'" "invalid state message"

# --- --sort orders by priority; LLL_SORT sets the default ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Server on fire" --priority 1)
assert_contains "$out" "Created ENG-4" "urgent issue created"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Tidy readme" --priority 4)
assert_contains "$out" "Created ENG-5" "low issue created"

# LLL-382: priority is a triage order, so urgent leads and the unprioritised
# (ENG-1..3, stored as 0) are last in EITHER direction - absent is not a
# priority below low. Asserted on both ends of both directions, because the
# old bug was invisible from one end: low did sort last, under three
# unprioritised issues that outranked the urgent one.
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --sort -priority)
assert_contains "$(printf '%s\n' "$out" | head -1)" "ENG-5" "sort -priority puts low (4) first"
last=$(printf '%s\n' "$out" | tail -1)
assert_contains "$last" "ENG-" "sort -priority ends on an issue row"
assert_not_contains "$last" "ENG-4" "sort -priority ends on an unprioritised issue, not urgent"
assert_not_contains "$last" "ENG-5" "sort -priority ends on an unprioritised issue, not low"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --sort priority)
assert_contains "$(printf '%s\n' "$out" | head -1)" "ENG-4" "sort priority leads with urgent (1)"
last=$(printf '%s\n' "$out" | tail -1)
assert_contains "$last" "ENG-" "sort priority ends on an issue row"
assert_not_contains "$last" "ENG-5" "sort priority puts unprioritised below low (4)"
assert_not_contains "$(printf '%s\n' "$out" | head -1)" "ENG-1" "sort priority does not lead with an unprioritised issue"

out=$(LLL_URL=$URL LLL_TEAM=ENG LLL_SORT=-priority "$LIN" issue list)
assert_contains "$(printf '%s\n' "$out" | head -1)" "ENG-5" "LLL_SORT is the default sort"

set +e
out=$(LLL_URL=$URL "$LIN" issue list --sort state 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "list --sort state: expected nonzero exit"
assert_contains "$out" "unknown sort field 'state'" "invalid sort message"

for order in title -title; do
  out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --sort "$order" --json)
  printf '%s' "$out" | python3 -c '
import json, sys
titles = [i["title"] for i in json.load(sys.stdin)["items"]]
assert len(titles) >= 2
assert titles == sorted(titles, reverse=sys.argv[1] == "-title"), titles
' "$order" || fail "CLI title ordering: $order"
done

# --- list output: glyphs and priority markers, aligned columns ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list)
assert_contains "$out" "○ todo" "list shows todo glyph"
assert_contains "$out" "◉ in-review" "list shows in-review glyph"
assert_contains "$out" "!!!" "list shows urgent marker"
assert_contains "$out" "·" "list shows low marker"
assert_contains "$out" "just now" "list shows relative dates"

# --- write path round-trip: create -> start -> update -> close ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Roundtrip issue" --priority 3)
assert_contains "$out" "Created ENG-6: Roundtrip issue" "roundtrip create"

REPO="$DATA_DIR/repo"
git init -q -b main "$REPO"
printf 'tracked\n' > "$REPO/tracked.txt"
git -C "$REPO" add tracked.txt
git -C "$REPO" -c user.name=e2e -c user.email=e2e@example.com \
  commit -q -m init
printf 'unstaged change\n' >> "$REPO/tracked.txt"
printf 'staged change\n' > "$REPO/staged.txt"
git -C "$REPO" add staged.txt
printf 'untracked content\n' > "$REPO/untracked.txt"

# TASK-263: observe refs, HEAD, staged/unstaged edits and untracked content.
# Dirty work is deliberate: starting an issue must not disturb any of it.
start_git_snapshot() {
  git -C "$REPO" symbolic-ref HEAD
  git -C "$REPO" show-ref
  git -C "$REPO" status --porcelain=v1
  git -C "$REPO" diff
  git -C "$REPO" diff --cached
  cat "$REPO/untracked.txt"
}
git_before=$(start_git_snapshot)
issue_before=$(LLL_URL=$URL "$LIN" issue view ENG-6 --json)
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue branch-name ENG-6)
[ "$out" = "eng-6-roundtrip-issue" ] || fail "branch-name must print only the suggested name"
[ "$(start_git_snapshot)" = "$git_before" ] || fail "branch-name changed Git"
[ "$(LLL_URL=$URL "$LIN" issue view ENG-6 --json)" = "$issue_before" ] || fail "branch-name changed the issue"
out=$(LLL_URL=$URL "$LIN" issue brief ENG-6 --worker-bot bot-worker --worktree "$REPO" --branch eng-6 --gate 'mise run gate')
assert_contains "$out" "Work on ENG-6 in $REPO (branch eng-6)" "brief identifies the worktree"
assert_contains "$out" "lll --bot bot-worker issue view ENG-6 --team ENG" "brief identifies the bot and team"
assert_contains "$out" "mise run gate" "brief identifies the gate"
[[ "$out" != *"$E2E_TOKEN"* ]] || fail "brief leaked the caller token"
out=$(LLL_URL=$URL "$LIN" issue brief ENG-6 --worker-bot bot-worker --config-home /tmp/worker --worktree "$REPO" --branch eng-6 --gate 'mise run gate')
assert_contains "$out" "Use bot bot-worker with LLL_CONFIG_HOME set to /tmp/worker" "brief identifies private config"
[[ "$out" != *"$E2E_TOKEN"* ]] || fail "private-config brief leaked the caller token"
[ "$(start_git_snapshot)" = "$git_before" ] || fail "brief changed Git"
[ "$(LLL_URL=$URL "$LIN" issue view ENG-6 --json)" = "$issue_before" ] || fail "brief changed the issue"

# Help and malformed input must not start an issue or change Git.
for verb in start branch-name; do
  for help in --help -h; do
    out=$(cd "$REPO" && LLL_URL=http://127.0.0.1:1 "$LLL_ABS" issue "$verb" ENG-6 "$help")
    assert_contains "$out" "lll issue $verb" "$verb help needs no server"
  done
  if out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue "$verb" ENG-6 extra 2>&1); then
    fail "$verb accepted an extra argument"
  fi
  assert_contains "$out" "unexpected argument" "$verb rejects extra arguments"
done
[ "$(start_git_snapshot)" = "$git_before" ] || fail "help or invalid input changed Git"
[ "$(LLL_URL=$URL "$LIN" issue view ENG-6 --json)" = "$issue_before" ] || fail "help or invalid input changed the issue"

# a plain start touches the board only: no branch, no work site (TASK-310).
# Fleet task 3b ran start from the wrong checkout and it switched that
# checkout's branch; the branch is what --branch is for.
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue start ENG-6)
assert_contains "$out" "Started ENG-6" "plain start output"
assert_not_contains "$out" "Branch:" "plain start names no branch"
branch=$(git -C "$REPO" branch --show-current)
[ "$branch" = "main" ] || fail "plain start: expected to stay on main, on '$branch'"
out=$(LLL_URL=$URL "$LIN" issue view ENG-6 --json | jq -r '.work_branch')
[ "$out" = "" ] || fail "plain start stamped a work site: '$out'"
# Failed local setup must not change a todo issue or claim it was started.
LLL_URL=$URL "$LIN" issue update ENG-6 --state todo >/dev/null
before_failed_start=$(LLL_URL=$URL "$LIN" issue view ENG-6 --json)
if out=$(cd "$DATA_DIR" && LLL_URL=$URL "$LLL_ABS" issue start --branch ENG-6 2>&1); then
  fail "start --branch outside Git succeeded"
fi
assert_contains "$out" "--branch needs a git repository" "start --branch outside a repo says so"
assert_not_contains "$out" "Started ENG-6" "failed setup does not report success"
[ "$(LLL_URL=$URL "$LIN" issue view ENG-6 --json)" = "$before_failed_start" ] || fail "outside-Git start changed issue"

# Git itself can refuse a valid repository: another worktree owns the branch.
occupied_branch=$(LLL_URL=$URL "$LIN" issue branch-name ENG-6)
git -C "$REPO" worktree add -q -b "$occupied_branch" "$DATA_DIR/occupied-start" HEAD
if out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue start --branch ENG-6 2>&1); then
  fail "start stole a branch owned by another worktree"
fi
assert_contains "$out" "state unchanged; branch setup failed" "Git failure names the actual outcome"
[ "$(LLL_URL=$URL "$LIN" issue view ENG-6 --json)" = "$before_failed_start" ] || fail "failed Git switch changed issue"
git -C "$REPO" worktree remove "$DATA_DIR/occupied-start"
git -C "$REPO" branch -D "$occupied_branch" >/dev/null

# A remote write failure after a successful switch must describe partial
# success. A local proxy forwards reads and deterministically rejects PATCH.
PYTHONPATH="$REPO_ROOT/scripts" python3 - "$LLL_ABS" "$URL" "$DATA_DIR/start-remote-failure" <<'PY_START'
import http.server, json, os, pathlib, subprocess, sys, threading, urllib.request
from local_http import LocalHTTPServer
binary, upstream, directory = sys.argv[1:]
class RejectWrites(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        request = urllib.request.Request(upstream + self.path, headers={'Authorization': self.headers.get('Authorization', '')})
        with urllib.request.urlopen(request, timeout=10) as response:
            body = response.read()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.end_headers()
        self.wfile.write(body)
    def do_PATCH(self):
        self.send_response(503)
        self.end_headers()
        self.wfile.write(b'{"message":"injected start failure"}')
    def log_message(self, *args):
        pass
server = LocalHTTPServer(('127.0.0.1', 0), RejectWrites)
thread = threading.Thread(target=server.serve_forever, daemon=True)
thread.start()
try:
    pathlib.Path(directory).mkdir()
    subprocess.run(['git', 'init', '-q', '-b', 'main', directory], check=True)
    subprocess.run(['git', '-C', directory, '-c', 'user.name=e2e', '-c', 'user.email=e2e@example.com', 'commit', '-q', '--allow-empty', '-m', 'init'], check=True)
    env = dict(os.environ, LLL_URL=f'http://127.0.0.1:{server.server_port}')
    result = subprocess.run([binary, 'issue', 'start', 'ENG-6', '--branch'], cwd=directory, env=env, capture_output=True, text=True, timeout=30)
    assert result.returncode != 0, result.stdout
    assert "Git is on branch 'eng-6-roundtrip-issue'" in result.stderr, result.stderr
    assert 'could not be confirmed' in result.stderr, result.stderr
    assert 'lll issue view ENG-6' in result.stderr, result.stderr
    assert 'Started ENG-6' not in result.stdout, result.stdout
    branch = subprocess.check_output(['git', '-C', directory, 'branch', '--show-current'], text=True).strip()
    assert branch == 'eng-6-roundtrip-issue', branch
finally:
    server.shutdown()
    server.server_close()
    thread.join()
PY_START
[ "$(LLL_URL=$URL "$LIN" issue view ENG-6 --json)" = "$before_failed_start" ] || fail "rejected remote start changed issue"

out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue start ENG-6)
assert_contains "$out" "Started ENG-6" "start output"
[ "$(start_git_snapshot)" = "$git_before" ] || fail "start changed Git"
out=$(LLL_URL=$URL "$LIN" issue view ENG-6 --json)
[ "$(printf '%s' "$out" | jq -r .state)" = "in-progress" ] || fail "start did not set in-progress"
[ "$(printf '%s' "$out" | jq -r '.work_branch // ""')" = "" ] || fail "start recorded unrelated main branch"

# Explicit IDs also work without a Git repository.
NO_GIT="$DATA_DIR/no-git"
mkdir -p "$NO_GIT"
LLL_URL=$URL "$LIN" issue update ENG-6 --state todo >/dev/null
out=$(cd "$NO_GIT" && LLL_URL=$URL "$LLL_ABS" issue branch-name ENG-6)
[ "$out" = "eng-6-roundtrip-issue" ] || fail "branch-name outside Git"
out=$(cd "$NO_GIT" && LLL_URL=$URL "$LLL_ABS" issue start ENG-6)
assert_contains "$out" "Started ENG-6" "start outside Git"
[ ! -e "$NO_GIT/.git" ] || fail "start initialized a repository"
[ "$(LLL_URL=$URL "$LIN" issue view ENG-6 --json | jq -r .state)" = "in-progress" ] || fail "start outside Git did not change state"

# Branch creation is the caller's explicit Git operation.
branch=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue branch-name ENG-6)
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue start --branch ENG-6)
assert_contains "$out" "Created and switched to branch" "explicit branch creation"
git_before=$(start_git_snapshot)
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue branch-name)
[ "$out" = "$branch" ] || fail "branch-name infers the issue"
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue start --branch)
assert_contains "$out" "Switched to existing branch" "explicit existing branch"
assert_contains "$out" "Started ENG-6" "inferred start output"
[ "$(start_git_snapshot)" = "$git_before" ] || fail "inferred start changed Git"

# --- ID inference from the branch: view / update / close with no arg ---
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue view)
assert_contains "$out" "ENG-6 Roundtrip issue" "inferred view header"
assert_contains "$out" "◐ in-progress" "start set in-progress"

out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue update --priority 1 -t "Roundtrip issue v2")
assert_contains "$out" "Updated ENG-6" "inferred update output"
out=$(LLL_URL=$URL "$LIN" issue view ENG-6)
assert_contains "$out" "ENG-6 Roundtrip issue v2" "update changed title"
assert_contains "$out" "Priority:  urgent" "update changed priority"

out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue close)
assert_contains "$out" "Closed ENG-6" "inferred close output"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --state done)
assert_contains "$out" "ENG-6" "closed issue listed as done"
assert_contains "$out" "● done" "list shows done glyph"

# inference fails helpfully off a conventional branch
git -C "$REPO" switch -q -c not-an-issue-branch
set +e
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue view 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "view on non-issue branch: expected nonzero exit"
assert_contains "$out" "doesn't look like eng-123-" "inference failure names the convention"

# --- update validation: no flags, bad state ---
set +e
out=$(LLL_URL=$URL "$LIN" issue update ENG-6 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "update with no flags: expected nonzero exit"
assert_contains "$out" "nothing to update" "update requires a flag"

set +e
out=$(LLL_URL=$URL "$LIN" issue update ENG-6 --state bogus 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "update --state bogus: expected nonzero exit"
assert_contains "$out" "unknown state 'bogus'" "update validates state"

# --- unknown IDs: update / close exit nonzero ---
set +e
out=$(LLL_URL=$URL "$LIN" issue update ENG-99 --priority 2 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "update ENG-99: expected nonzero exit"
assert_contains "$out" "issue ENG-99 not found" "update unknown ID message"

set +e
out=$(LLL_URL=$URL "$LIN" issue close ZZZ-9 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "close ZZZ-9: expected nonzero exit"
assert_contains "$out" "issue ZZZ-9 not found" "close unknown ID message"

# --- delete: declined without --yes, explicit ID required, --yes deletes ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Delete me")
assert_contains "$out" "Created ENG-7" "delete target created"

# A declined confirmation is a refusal: exit 4 (LLL-645).
set +e
out=$(printf 'n\n' | LLL_URL=$URL "$LIN" issue delete ENG-7 2>&1)
rc=$?
set -e
[ "$rc" -eq 4 ] || fail "declined delete: expected exit 4, got $rc"
assert_contains "$out" "delete ENG-7? [y/N]" "delete prompts"
assert_contains "$out" "aborted: nothing was deleted" "delete declined"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list)
assert_contains "$out" "ENG-7" "declined delete keeps the issue"

set +e
out=$(LLL_URL=$URL "$LIN" issue delete 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "delete without ID: expected nonzero exit"
assert_contains "$out" "lll issue delete KEY-123" "delete requires explicit ID"

# LLL-644 (D6): --force no longer skips a confirmation; the declined
# confirmation (exit 4) names --yes. Since LLL-679 --force on an unclaimed
# issue is unneeded rather than a usage error.
set +e
out=$(LLL_URL=$URL "$LIN" issue delete --confirm-admin ENG-7 --force 2>&1 </dev/null); rc=$?
set -e
[ "$rc" -eq 4 ] || fail "issue delete --force without --yes: expected exit 4, got $rc: $out"
assert_contains "$out" "skipped by --yes" "delete --force names --yes"
out=$(LLL_URL=$URL "$LIN" issue delete ENG-7 --yes)
assert_contains "$out" "Deleted ENG-7" "forced delete output"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list)
assert_contains "$out" "ENG-1" "the list still holds the other issues"
assert_not_contains "$out" "ENG-7" "forced delete removed the issue"

python3 "$REPO_ROOT"/scripts/test_cli_read_assertions.py
python3 "$REPO_ROOT"/scripts/test_negative_assertions.py

# --- members: add + list ---
out=$(LLL_URL=$URL "$LIN" member add --confirm-admin -n bryan -e bryan@example.com)
assert_contains "$out" "Added member bryan" "member add output"

# --assignee none clears the assignee: the only way to, and the word view
# prints for the empty slot (fleet task 7)
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue update ENG-6 --assignee bryan)
got=$(LLL_URL=$URL "$LIN" issue view ENG-6 --json | jq -r '.assignee')
[ -n "$got" ] || fail "update --assignee bryan: assignee still empty"
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue update ENG-6 --assignee none)
got=$(LLL_URL=$URL "$LIN" issue view ENG-6 --json | jq -r '.assignee')
[ "$got" = "" ] || fail "update --assignee none: assignee is '$got'"
# 1.0 fleet: an empty --assignee is none.
out=$(LLL_URL=$URL "$LIN" issue update ENG-6 --assignee "") || fail "update --assignee '' must succeed: $out"
assert_contains "$out" "assignee=none" "an empty --assignee clears it"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --project ENG 2>&1 || true)
assert_contains "$out" "'ENG' is the team, not a project" "the team key passed as a project is told so"
# LLL-374: alice used to arrive for free, because `config set me alice` seeded
# her. `me` only agrees with the token's member now (identity-is-the-token), so
# nothing mints her and the suite asks for her the way a person actually joins.
# She is needed below, where the per-member token mint expects her to exist.
out=$(LLL_URL=$URL "$LIN" member add --confirm-admin -n alice)
assert_contains "$out" "Added member alice" "member add creates the identity config set me no longer does"
out=$(LLL_URL=$URL "$LIN" member add --confirm-admin -n carol)
assert_contains "$out" "Added member carol" "member add without email"
# LLL-220: punctuation in a display name must survive both email paths.
out=$(LLL_URL=$URL "$LIN" member add --confirm-admin -n "Tim O'Brien")
assert_contains "$out" "Added member Tim O'Brien" "apostrophe name without email"
out=$(LLL_URL=$URL "$LIN" member add --confirm-admin -n "Kim O'Brien" -e kim.obrien@example.com)
assert_contains "$out" "Added member Kim O'Brien" "apostrophe name with email"
members=$(LLL_URL=$URL "$LIN" member list --json)
[ "$(jq -r '.items[] | select(.name == "Tim O\u0027Brien") | .email' <<<"$members")" = "tim-o'brien@members.invalid" ] \
  || fail "apostrophe name or synthesized email did not round trip"
[ "$(jq -r '.items[] | select(.name == "Kim O\u0027Brien") | .email' <<<"$members")" = "kim.obrien@example.com" ] \
  || fail "apostrophe name or explicit email did not round trip"
if out=$(LLL_URL=$URL "$LIN" member add --confirm-admin -n "Invalid Email Probe" -e invalid-address 2>&1); then
  fail "invalid member email should be refused"
fi
assert_contains "$out" 'email: Must be a valid email address.' "rejected member creation identifies the email field"
assert_contains "$out" 'valid email address' "rejected member creation includes the field reason"
out=$(LLL_URL=$URL "$LIN" member list)
assert_contains "$out" "bryan" "member list has bryan"
assert_contains "$out" "bryan@example.com" "member list shows email"
assert_contains "$out" "carol" "member list has carol"
assert_contains "$out" "alice" "member list has the explicitly added alice"

# --- task-180: members is an auth collection -------------------------------
# carol was created without an email, so the CLI synthesized the reserved
# identity; the record carries a random password nobody knows, which is what
# makes the record creatable without making it log-in-able.
carol_email=$(curl -sf -H "$AUTH_HDR" "$URL/api/collections/members/records?perPage=200" | jq -r '.items[] | select(.name=="carol") | .email')
assert_contains "$carol_email" "@members.invalid" \
  "an email-less member got the reserved synthetic identity"

# PocketBase's own auth-with-password issues tokens for members that HAVE a
# real password. bryan was created with -e; give him one via the admin API
# and walk the full auth round trip.
# Setting a member's password is a superuser operation: PocketBase refuses a
# password change without the old password unless the caller is an admin.
ADMIN=$(curl -s -X POST "$URL/api/collections/_superusers/auth-with-password" \
  -H 'Content-Type: application/json' \
  -d '{"identity":"admin@local.dev","password":"admin-local-123"}' | jq -r '.token')
[ -n "$ADMIN" ] && [ "$ADMIN" != "null" ] || fail "admin auth-with-password returned no token"
BRYAN_ID=$(curl -sf -H "$AUTH_HDR" "$URL/api/collections/members/records?perPage=200" | jq -r '.items[] | select(.name=="bryan") | .id')
curl -sf -X PATCH "$URL/api/collections/members/records/$BRYAN_ID" \
  -H 'Content-Type: application/json' -H "Authorization: Bearer $ADMIN" \
  -d '{"password":"bryan-pass-123","passwordConfirm":"bryan-pass-123"}' >/dev/null \
  || fail "setting bryan's password via the admin API"
AUTH=$(set +e; curl -s -X POST "$URL/api/collections/members/auth-with-password" \
  -H 'Content-Type: application/json' \
  -d '{"identity":"bryan@example.com","password":"bryan-pass-123"}'; set -e)
assert_contains "$AUTH" '"token"' "auth-with-password returns a token"
TOKEN=$(printf '%s' "$AUTH" | jq -r '.token')
[ -n "$TOKEN" ] && [ "$TOKEN" != "null" ] || fail "auth token is empty"
# The token authenticates a GET the new rules now require it for.
code=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN" \
  "$URL/api/collections/issues/records?perPage=1")
[ "$code" = 200 ] || fail "authenticated GET with the member token returned $code"
# The assignee/author paths are asserted unchanged further below, where the
# issues they point at exist (ENG-8: 'assignee relation' + comment author).

# Per-member tokens (TASK-317): identity is the token's member now, so a test
# that writes as bryan carries bryan's token rather than LLL_ME=bryan. Minted
# by the superuser (the suite exports the admin pair); a member token cannot.
# Minted AFTER bryan's password is set below: PocketBase rotates a record's
# token key on a password change, which kills every token minted before it.
mint_tok() { env -u LLL_TOKEN LLL_URL=$URL "$LIN" token create --confirm-admin "$1" --duration 3600 | sed -n 's/^LLL_TOKEN=//p'; }
BRYAN_TOK=$(mint_tok bryan); CAROL_TOK=$(mint_tok carol); ALICE_TOK=$(mint_tok alice)
[ -n "$BRYAN_TOK" ] && [ -n "$CAROL_TOK" ] && [ -n "$ALICE_TOK" ] || fail "per-member tokens: a mint printed nothing"
tok_for() { case "$1" in bryan) printf '%s' "$BRYAN_TOK";; carol) printf '%s' "$CAROL_TOK";; alice) printf '%s' "$ALICE_TOK";; *) fail "no token for $1";; esac; }
SU_TOK=$(pb_superuser_token "$URL") || fail "superuser token for the authorless cases"
out=$(env -u LLL_ME LLL_URL=$URL LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" whoami 2>&1)
assert_contains "$out" "bryan <" "the minted token is bryan's (whoami: $out)"

# TASK-323: a dead member token stays dead in a CLI that holds the admin
# pair. Only the board re-mints for itself (LLL_REMINT, set by lll up).
# Kill alice's token by rotating her password, then ask who she is.
ALICE_ID=$(curl -sf -H "Authorization: Bearer $SU_TOK" "$URL/api/collections/members/records?perPage=200" | jq -r '.items[] | select(.name=="alice") | .id')
curl -sf -X PATCH -H "Authorization: Bearer $SU_TOK" "$URL/api/collections/members/records/$ALICE_ID" \
  -H 'Content-Type: application/json' -d '{"password":"alice-rotated-123","passwordConfirm":"alice-rotated-123"}' >/dev/null \
  || fail "rotating alice's password"
out=$(env -u LLL_ME LLL_URL=$URL LLL_TOKEN="$ALICE_TOK" "$LIN" whoami 2>&1 || true)
assert_contains "$out" "was rejected" "whoami on a dead token says rejected, admin pair or not"
assert_not_contains "$out" "alice <" "and does not name the member as alive"
ALICE_TOK=$(mint_tok alice)
[ -n "$ALICE_TOK" ] || fail "re-minting alice"


# --- --assignee on create; assignee in list and view ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Assigned issue" --assignee bryan)
# LLL-678: ENG-7 was deleted above and its number is never reused.
assert_contains "$out" "Created ENG-8: Assigned issue" "assigned create output"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list)
assert_contains "$out" "bryan" "list shows assignee column"
out=$(LLL_URL=$URL "$LIN" issue view ENG-8)
assert_contains "$out" "Assignee:  bryan" "view shows assignee"
out=$(LLL_URL=$URL "$LIN" issue view ENG-6)
assert_contains "$out" "Assignee:  none" "view shows unassigned as none"

# --- --assignee filter on list ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --assignee bryan)
assert_contains "$out" "ENG-8" "assignee filter shows assigned issue"
assert_not_contains "$out" "ENG-6" "assignee filter hides unassigned issues"

# --- --assignee on update ---
out=$(LLL_URL=$URL "$LIN" issue update ENG-6 --assignee alice)
assert_contains "$out" "Updated ENG-6" "update --assignee output"
out=$(LLL_URL=$URL "$LIN" issue view ENG-6)
assert_contains "$out" "Assignee:  alice" "update set assignee"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --assignee alice)
assert_contains "$out" "ENG-6" "assignee filter finds updated issue"
assert_not_contains "$out" "ENG-8" "assignee filter scoped to alice"

# --- unknown member errors and names the fix ---
set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Nope" --assignee nobody 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "create --assignee nobody: expected nonzero exit"
assert_contains "$out" "no member named 'nobody'" "unknown member message"
assert_contains "$out" "lll member list" "unknown member names the fix"

set +e
out=$(LLL_URL=$URL "$LIN" issue update ENG-6 --assignee nobody 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "update --assignee nobody: expected nonzero exit"
assert_contains "$out" "no member named 'nobody'" "update unknown member message"

set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --assignee nobody 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "list --assignee nobody: expected nonzero exit"
assert_contains "$out" "no member named 'nobody'" "list unknown member message"

# --- --json resolves expand.assignee ---
aname=$(LLL_URL=$URL "$LIN" issue view ENG-8 --json | jq -r '.expand.assignee.name')
[ "$aname" = "bryan" ] || fail "view --json: expected expand.assignee.name bryan, got '$aname'"
aname=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --assignee bryan --json | \
  jq -r '.items[0].expand.assignee.name')
[ "$aname" = "bryan" ] || fail "list --json: expected expand.assignee.name bryan, got '$aname'"

# --- comment add authored by the token; shown with relative date ---
printf 'url = "%s"\nteam = "ENG"\nme = "bryan"\n' "$URL" > "$WORK/.lll.toml"
out=$(cd "$WORK" && env -u LLL_URL -u LLL_TEAM LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan HOME="$FAKEHOME" "$LLL_ABS" issue comment ENG-8 -b "Looks good to me")
assert_contains "$out" "Commented on ENG-8 as bryan" "comment add output names the token's member, which 'me' agrees with"

out=$(LLL_URL=$URL "$LIN" issue view ENG-8)
assert_contains "$out" "Comments:" "view has comments section"
assert_contains "$out" "bryan (just now)" "view comment author and relative date"
assert_contains "$out" "Looks good to me" "view comment body"

# --- comment list without -b ---
out=$(LLL_URL=$URL "$LIN" issue comment ENG-8)
assert_contains "$out" "bryan (just now)" "comment list author"
assert_contains "$out" "Looks good to me" "comment list body"
assert_contains "$out" "#1 bryan (just now)" "comments are numbered (TASK-320)"

# --- comment edit / delete: your own, or --force (TASK-320) ---
out=$(LLL_URL=$URL LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue comment edit ENG-8 1 -b "Looks good to me, edited")
assert_contains "$out" "Edited comment #1 on ENG-8" "comment edit output"
out=$(LLL_URL=$URL "$LIN" issue comment ENG-8)
assert_contains "$out" "Looks good to me, edited" "the edited body landed"
set +e
out=$(LLL_URL=$URL LLL_TOKEN="$CAROL_TOK" LLL_ME=carol "$LIN" issue comment delete ENG-8 1 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "deleting someone else's comment: expected nonzero exit"
assert_contains "$out" "is bryan's, not yours" "another member's comment is refused and named"
assert_contains "$out" "--force" "the refusal names the override"
# LLL-646 review: only a comment's author changes it, enforced by the server,
# so a member's --force is refused too and nothing changes.
set +e
out=$(LLL_URL=$URL LLL_TOKEN="$CAROL_TOK" LLL_ME=carol "$LIN" issue comment delete ENG-8 1 --force 2>&1)
rc=$?
out_edit=$(LLL_URL=$URL LLL_TOKEN="$CAROL_TOK" LLL_ME=carol "$LIN" issue comment edit ENG-8 1 --force -b "carol's words" 2>&1)
rc_edit=$?
set -e
[ "$rc" -ne 0 ] && [ "$rc_edit" -ne 0 ] || fail "a member's --force changed another member's comment"
assert_contains "$out" "comment's author can change or delete it" "the server refuses another member's delete"
assert_contains "$out_edit" "comment's author can change or delete it" "the server refuses another member's edit"
out=$(LLL_URL=$URL "$LIN" issue comment ENG-8)
assert_contains "$out" "Looks good to me, edited" "the refused change left the comment"
out=$(LLL_URL=$URL LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue comment delete ENG-8 1)
assert_contains "$out" "Deleted comment #1 on ENG-8 (was bryan's)" "the author deletes and it says whose it was"
assert_cli_lacks "the deleted comment is gone" "Looks good to me, edited" env LLL_URL=$URL "$LIN" issue comment ENG-8
set +e
out=$(LLL_URL=$URL "$LIN" issue comment delete ENG-8 9 2>&1)
set -e
assert_contains "$out" "there is no #9" "an out-of-range number is told the count"
# put the comment back for the assertions that follow
out=$(LLL_URL=$URL LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue comment ENG-8 -b "Looks good to me")

# --- authorless comments: a superuser token has no member identity ---
# Use an empty home to keep the superuser-token fixture isolated from
# the suite's member credentials.
NOME_HOME="$DATA_DIR/nome_home"; mkdir -p "$NOME_HOME/.config/lll"
# A member token always names its member (TASK-317), so "no author" needs a
# token that names nobody: the superuser's, with no 'me' anywhere.
out=$(env -u LLL_ME LLL_TOKEN="$SU_TOK" HOME="$NOME_HOME" LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue comment ENG-8 -b "Anonymous note")
assert_contains "$out" "Commented on ENG-8 with no author" "authorless comment (superuser token, me unset) accepted, and says so"

# Legacy me cannot choose an author or block an authenticated write.
printf 'url = "%s"\nteam = "ENG"\nme = "ghost"\n' "$URL" > "$WORK/.lll.toml"
out=$(cd "$WORK" && env -u LLL_URL -u LLL_TEAM LLL_TOKEN="$SU_TOK" HOME="$FAKEHOME" "$LLL_ABS" issue comment ENG-8 -b "Ghost note")
assert_contains "$out" "with no author" "superuser has no member despite legacy me"

# TASK-317: the token decides. LLL-445: it decides SILENTLY — a disagreeing
# 'me' used to refuse the write, which only ever told the user what the write
# would have done anyway, while locking anyone who switched tokens out until
# they also edited a config file. The write lands, authored by the token.
out=$(LLL_URL=$URL LLL_TOKEN="$BRYAN_TOK" LLL_ME=carol "$LIN" issue comment ENG-8 -b "Wrong hat" 2>&1) \
  || fail "a token with a disagreeing 'me' must still write, got: $out"
out=$(LLL_URL=$URL "$LIN" issue comment ENG-8)
assert_contains "$out" "Wrong hat" "the comment landed despite the disagreeing me"
assert_contains "$out" "bryan" "it authored as the token's member"
assert_not_contains "$out" "carol (just now)" "and not as the configured me"

out=$(LLL_URL=$URL "$LIN" issue comment ENG-8)
assert_contains "$out" "anon (just now)" "an unset-me comment renders as anon"
assert_contains "$out" "Anonymous note" "authorless body listed"
assert_contains "$out" "Ghost note" "the legacy me did not refuse the write"

# --- comment ID inference from the git branch ---
git -C "$REPO" switch -q eng-6-roundtrip-issue
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue comment -b "From the branch")
assert_contains "$out" "Commented on ENG-6" "comment infers ID from branch"
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue comment)
assert_contains "$out" "From the branch" "inferred comment list"

# --- no comments ---
out=$(LLL_URL=$URL "$LIN" issue comment ENG-1 2>&1)
assert_contains "$out" "no comments" "empty comment list message"

# --- projects: create + list ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" project create -n "Auth Revamp" -b "Rework the login flow" --team ENG)
assert_contains "$out" "Created project Auth Revamp (planned)" "project create output"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" project create -n "Perf Push" --status started)
assert_contains "$out" "Created project Perf Push (started)" "project create with --status"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" project list)
assert_contains "$out" "Auth Revamp" "project list has Auth Revamp"
assert_contains "$out" "planned" "project list shows status"
assert_contains "$out" "ENG" "project list shows team"
# Every project belongs to exactly one team now (TASK-173), so a --team-less
# create takes LLL_TEAM and there is no "workspace" scope left to print.
assert_cli_lacks "project list is scoped to the configured team" "Auth Revamp" env LLL_URL=$URL LLL_TEAM=OPS "$LIN" project list

set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" project create -n "Bad" --status bogus 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "project create --status bogus: expected nonzero exit"
assert_contains "$out" "unknown status 'bogus'" "invalid project status message"

# --- labels: create + list ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" label create -n bug --color "#ff0000" --team ENG)
assert_contains "$out" "Created label bug" "label create output"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" label create -n chore)
assert_contains "$out" "Created label chore" "label create without color takes LLL_TEAM"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" label list)
assert_contains "$out" "bug" "label list has bug"
assert_contains "$out" "#ff0000" "label list shows color"
assert_contains "$out" "chore" "label list has chore"
# Labels are team-owned too, so the other team's list is empty of ours.
assert_cli_lacks "label list is scoped to the configured team" "chore" env LLL_URL=$URL LLL_TEAM=OPS "$LIN" label list

# --- LLL-671: with no team, a name is ambiguous, so writers refuse ---
# Both teams hold a 'triage'. A writer used to act on the first match.
LLL_URL=$URL LLL_TEAM=ENG "$LIN" label create -n triage --color "#111111" >/dev/null
LLL_URL=$URL LLL_TEAM=OPS "$LIN" label create -n triage --color "#222222" >/dev/null
set +e
out=$(cd "$DATA_DIR" && env -u LLL_TEAM LLL_URL=$URL "$LIN" label delete triage --yes 2>&1); rc=$?
set -e
[ "$rc" -eq 2 ] || fail "label delete with no team: expected exit 2 (usage), got $rc"
assert_contains "$out" "no team configured" "label delete with no team refuses rather than guess"
assert_contains "$out" "--team KEY" "the no-team refusal names --team"
set +e
out=$(cd "$DATA_DIR" && env -u LLL_TEAM LLL_URL=$URL "$LIN" label edit triage --color "#333333" 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "label edit with no team: expected nonzero exit"
out=$(cd "$DATA_DIR" && env -u LLL_TEAM LLL_URL=$URL "$LIN" label list)
assert_contains "$out" "#111111" "no-team refusals left ENG's triage alone"
assert_contains "$out" "#222222" "no-team refusals left OPS's triage alone"
out=$(cd "$DATA_DIR" && env -u LLL_TEAM LLL_URL=$URL "$LIN" label delete triage --team OPS --yes)
assert_contains "$out" "Deleted label triage" "label delete --team names the team"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" label list)
assert_contains "$out" "triage" "deleting OPS's triage kept ENG's"
set +e
out=$(cd "$DATA_DIR" && env -u LLL_TEAM LLL_URL=$URL "$LIN" project view "Auth Revamp" 2>&1); rc=$?
set -e
[ "$rc" -eq 2 ] || fail "project view with no team: expected exit 2 (usage), got $rc"
assert_contains "$out" "no team configured" "project view with no team refuses rather than guess"

# --- TASK-208: every label-create surface says check-first, reuse ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" label --help)
assert_contains "$out" "reuse over" "label help carries the check-first note"
set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" label create --help 2>&1)
set -e
assert_contains "$out" "check 'lll label list' first" "label create --help carries the check-first note"

# --- issue created with labels + project ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Labeled login fix" --label bug --label chore --project "Auth Revamp")
assert_contains "$out" "Created ENG-9: Labeled login fix" "labeled create output"

out=$(LLL_URL=$URL "$LIN" issue view ENG-9)
assert_contains "$out" "Project:   Auth Revamp" "view shows project"
assert_contains "$out" "Labels:    bug, chore" "view shows labels"
out=$(LLL_URL=$URL "$LIN" issue view ENG-6)
assert_contains "$out" "Project:   none" "view shows unset project as none"
assert_contains "$out" "Labels:    none" "view shows unset labels as none"

# --- --label / --project filter issue list ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --label bug)
assert_contains "$out" "ENG-9" "label filter shows labeled issue"
assert_not_contains "$out" "ENG-6" "label filter hides unlabeled issues"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --project "Auth Revamp")
assert_contains "$out" "ENG-9" "project filter shows project issue"
assert_not_contains "$out" "ENG-6" "project filter hides other issues"

# --- --label / --project on update ---
out=$(LLL_URL=$URL "$LIN" issue update ENG-6 --project "Perf Push" --label chore)
assert_contains "$out" "Updated ENG-6" "update --project/--label output"
out=$(LLL_URL=$URL "$LIN" issue view ENG-6)
assert_contains "$out" "Project:   Perf Push" "update set project"
assert_contains "$out" "Labels:    chore" "update set labels"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --project "Perf Push")
assert_contains "$out" "ENG-6" "project filter finds updated issue"
assert_not_contains "$out" "ENG-9" "project filter scoped to Perf Push"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --label chore)
assert_contains "$out" "ENG-6" "label filter finds updated issue"
assert_contains "$out" "ENG-9" "label filter matches multi-relation membership"

# --- --add-label / --remove-label edit the set without replacing it (LLL-513) ---
out=$(LLL_URL=$URL "$LIN" issue update ENG-6 --add-label bug)
assert_contains "$out" "labels+=bug" "update --add-label output"
assert_contains "$(LLL_URL=$URL "$LIN" issue view ENG-6)" "Labels:    chore, bug" "--add-label keeps the other labels"
out=$(LLL_URL=$URL "$LIN" issue update ENG-6 --remove-label chore)
assert_contains "$out" "labels-=chore" "update --remove-label output"
assert_contains "$(LLL_URL=$URL "$LIN" issue view ENG-6)" "Labels:    bug" "--remove-label keeps the other labels"
set +e
out=$(LLL_URL=$URL "$LIN" issue update ENG-6 --label chore --add-label bug 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "--label with --add-label: expected nonzero exit"
assert_contains "$out" "cannot be combined with --add-label/--remove-label" "--label with --add-label is refused"
assert_contains "$out" "or --label alone" "the refusal names what to do instead"
# With --assignee the edit goes through the claim route; the modifiers ride it.
assignee=$(LLL_URL=$URL "$LIN" issue view ENG-6 --json | jq -r '.expand.assignee.name // "none"')
out=$(LLL_URL=$URL "$LIN" issue update ENG-6 --assignee "$assignee" --add-label chore --remove-label bug)
assert_contains "$out" "labels+=chore, labels-=bug" "modifiers ride the assignment route"
assert_contains "$(LLL_URL=$URL "$LIN" issue view ENG-6)" "Labels:    chore" "assignment route applied both modifiers"

# --- project view lists its issues ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" project view "Auth Revamp")
assert_contains "$out" "Name:    Auth Revamp" "project view name"
assert_contains "$out" "Status:  planned" "project view status"
assert_contains "$out" "Team:    ENG" "project view team"
assert_contains "$out" "Rework the login flow" "project view description"
assert_contains "$out" "Issues:" "project view issues section"
assert_contains "$out" "ENG-9" "project view lists its issue"
assert_contains "$out" "Labeled login fix" "project view issue title"
assert_not_contains "$out" "ENG-6" "project view scoped to its issues"

# --- --search matches title substrings ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --search "abeled login")
assert_contains "$out" "ENG-9" "search matches title substring"
assert_not_contains "$out" "ENG-6" "search hides non-matching titles"
assert_cli_lacks "non-matching search yields no issues" "ENG-" env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --search "zz-no-such-title"

# --- unknown label / project names error with the fix ---
set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Nope" --label nosuch 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "create --label nosuch: expected nonzero exit"
assert_contains "$out" "no label named 'nosuch'" "unknown label message"
assert_contains "$out" "lll label list" "unknown label names the fix"

set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Nope" --project nosuch 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "create --project nosuch: expected nonzero exit"
assert_contains "$out" "no project named 'nosuch'" "unknown project message"
assert_contains "$out" "lll project list" "unknown project names the fix"

set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --label nosuch 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "list --label nosuch: expected nonzero exit"
assert_contains "$out" "no label named 'nosuch'" "list unknown label message"

set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" project view nosuch 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "project view nosuch: expected nonzero exit"
assert_contains "$out" "no project named 'nosuch'" "project view unknown name message"

# --- --json resolves expand.project and expand.labels ---
pname=$(LLL_URL=$URL "$LIN" issue view ENG-9 --json | jq -r '.expand.project.name')
[ "$pname" = "Auth Revamp" ] || fail "view --json: expected expand.project.name Auth Revamp, got '$pname'"
lname=$(LLL_URL=$URL "$LIN" issue view ENG-9 --json | jq -r '.expand.labels[0].name')
[ "$lname" = "bug" ] || fail "view --json: expected expand.labels[0].name bug, got '$lname'"
pname=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --label bug --json | \
  jq -r '.items[0].expand.project.name')
[ "$pname" = "Auth Revamp" ] || fail "list --json: expected expand.project.name Auth Revamp, got '$pname'"
lname=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --label bug --json | \
  jq -r '.items[0].expand.labels[0].name')
[ "$lname" = "bug" ] || fail "list --json: expected expand.labels[0].name bug, got '$lname'"

# --- watch: realtime event streams ---
WATCH_ALL="$DATA_DIR/watch_all.txt"    # lll watch (team-scoped, no state filter)
WATCH_TODO="$DATA_DIR/watch_todo.txt"  # lll watch --state todo
WATCH_JSON="$DATA_DIR/watch_json.txt"  # lll watch --json
WATCH_ISSUE="$DATA_DIR/watch_issue.txt"
WATCH_ISSUE_JSON="$DATA_DIR/watch_issue_json.txt"

wait_for_line() { # file needle label [tries, at 0.1s each]
  tries="${4:-100}"
  for _ in $(seq 1 "$tries"); do
    grep -qF -- "$2" "$1" 2>/dev/null && return 0
    sleep 0.1
  done
  fail "$3: expected '$2' in $1:
$(cat "$1" 2>/dev/null)"
}

LLL_URL=$URL LLL_TEAM=ENG "$LIN" watch > "$WATCH_ALL" 2> "$WATCH_ALL.err" &
WATCH_PIDS="$WATCH_PIDS $!"
LLL_URL=$URL LLL_TEAM=ENG "$LIN" watch --state todo > "$WATCH_TODO" 2> "$WATCH_TODO.err" &
WATCH_PIDS="$WATCH_PIDS $!"
LLL_URL=$URL LLL_TEAM=ENG "$LIN" watch --json > "$WATCH_JSON" 2> "$WATCH_JSON.err" &
WATCH_PIDS="$WATCH_PIDS $!"
for stream in "$WATCH_ALL" "$WATCH_TODO" "$WATCH_JSON"; do
  wait_for_line "$stream.err" 'watch: ready' 'query subscription acknowledgment'
done

# matching create (lll issue create starts issues in todo)
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Watched todo issue")
WKEY=$(printf '%s' "$out" | sed -n 's/^Created \(ENG-[0-9]*\):.*/\1/p')
[ -n "$WKEY" ] || fail "watched create: no issue key in: $out"
wait_for_line "$WATCH_ALL" "$WKEY created: Watched todo issue" "watch sees matching create"
wait_for_line "$WATCH_TODO" "$WKEY created: Watched todo issue" "watch --state todo sees todo create"

# non-matching creates: wrong state (forged via curl) and wrong team
curl -sf -X POST "$URL/api/collections/issues/records" -H "$AUTH_HDR" \
  -H 'Content-Type: application/json' \
  -d "{\"team\":\"$ENG_ID\",\"title\":\"Backlog noise issue\",\"state\":\"backlog\"}" >/dev/null
out=$(LLL_URL=$URL LLL_TEAM=OPS "$LIN" issue create -t "Ops noise issue")
assert_contains "$out" "Created OPS-" "ops noise created"
wait_for_line "$WATCH_ALL" "created: Backlog noise issue" "unfiltered watch sees backlog create"
# A barrier both streams must see (LLL-944): events reach a stream in order,
# so once it arrives, noise that was going to arrive already has. Without
# it, a dead stream reads as a correctly silent one.
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Watch barrier")
BKEY=$(printf '%s' "$out" | sed -n 's/^Created \(ENG-[0-9]*\):.*/\1/p')
[ -n "$BKEY" ] || fail "watch barrier: no issue key in: $out"
wait_for_line "$WATCH_TODO" "$BKEY created: Watch barrier" "watch --state todo sees the barrier"
wait_for_line "$WATCH_ALL" "$BKEY created: Watch barrier" "watch sees the barrier"
todo_seen=$(cat "$WATCH_TODO")
all_seen=$(cat "$WATCH_ALL")
assert_contains "$todo_seen" "$BKEY created: Watch barrier" "the todo stream is live"
assert_contains "$all_seen" "$BKEY created: Watch barrier" "the team stream is live"
assert_not_contains "$todo_seen" "Backlog noise issue" "watch --state todo silent for non-matching state"
assert_not_contains "$all_seen" "Ops noise issue" "team-scoped watch silent for other teams"

# update rendered as a state transition (diffed against the seen create)
out=$(LLL_URL=$URL "$LIN" issue update "$WKEY" --state in-progress)
assert_contains "$out" "Updated $WKEY" "watched update output"
wait_for_line "$WATCH_ALL" "$WKEY update state: todo -> in-progress" "watch renders state transition"
# leaving the filter emits nothing: PB only delivers events whose record
# matches the filter after the change, so todo -> in-progress is silent there
# The barrier again: a todo issue's change the todo stream must show.
out=$(LLL_URL=$URL "$LIN" issue update "$BKEY" --title "Watch barrier moved")
assert_contains "$out" "Updated $BKEY" "barrier update output"
wait_for_line "$WATCH_TODO" "Watch barrier moved" "watch --state todo sees the barrier update"
todo_seen=$(cat "$WATCH_TODO")
assert_contains "$todo_seen" "Watch barrier moved" "the todo stream is still live"
assert_not_contains "$todo_seen" "in-progress" "watch --state todo silent when record leaves filter"
LLL_URL=$URL "$LIN" issue delete "$BKEY" --yes >/dev/null

# --- lll issue watch: one issue + its comments ---
LLL_URL=$URL "$LIN" issue watch "$WKEY" > "$WATCH_ISSUE" &
WATCH_PIDS="$WATCH_PIDS $!"
# the header prints once the subscription is active
wait_for_line "$WATCH_ISSUE" "Watching $WKEY" "issue watch header"
LLL_URL=$URL "$LIN" issue watch "$WKEY" --json > "$WATCH_ISSUE_JSON" 2> "$WATCH_ISSUE_JSON.err" &
ISSUE_JSON_PID=$!
WATCH_PIDS="$WATCH_PIDS $ISSUE_JSON_PID"
wait_for_line "$WATCH_ISSUE_JSON.err" 'watch: ready' 'issue JSON subscription acknowledgment'
[ ! -s "$WATCH_ISSUE_JSON" ] || fail 'issue JSON stream printed a startup banner'

out=$(LLL_URL=$URL "$LIN" issue update "$WKEY" --state in-review --assignee bryan)
assert_contains "$out" "Updated $WKEY" "issue watch update output"
wait_for_line "$WATCH_ISSUE" "state: in-progress -> in-review" "issue watch renders state transition"
wait_for_line "$WATCH_ISSUE" "assignee: none -> bryan" "issue watch renders assignee transition"

printf 'url = "%s"\nteam = "ENG"\nme = "bryan"\n' "$URL" > "$WORK/.lll.toml"
out=$(cd "$WORK" && env -u LLL_URL -u LLL_TEAM LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan HOME="$FAKEHOME" "$LLL_ABS" issue comment "$WKEY" -b "Watching closely")
assert_contains "$out" "Commented on $WKEY" "watched comment output"
wait_for_line "$WATCH_ISSUE" "comment by bryan: Watching closely" "issue watch sees the comment"
wait_for_line "$WATCH_ISSUE_JSON" 'Watching closely' 'issue JSON stream sees the comment'

# --- issue watch --until: the blocking primitive (TASK-322) ---
out=$(LLL_URL=$URL "$LIN" issue watch "$WKEY" --until "Watching clos")
assert_contains "$out" "already there: #" "--until returns at once when the comment already exists"
WATCH_UNTIL="$DATA_DIR/watch_until.txt"
(LLL_URL=$URL "$LIN" issue watch "$WKEY" --until "t9-partner:" --timeout 30 > "$WATCH_UNTIL" 2>&1; echo "rc=$?" >> "$WATCH_UNTIL") &
wait_for_line "$WATCH_UNTIL" "Watching $WKEY until" "--until header"
out=$(LLL_URL=$URL LLL_TOKEN="$CAROL_TOK" LLL_ME=carol "$LIN" issue comment "$WKEY" -b "t9-partner: done, over to you")
wait_for_line "$WATCH_UNTIL" "rc=0" "--until exits 0 once the comment arrives" 100
assert_contains "$(cat "$WATCH_UNTIL")" "comment by carol: t9-partner: done" "--until printed the comment it waited for"
set +e
out=$(LLL_URL=$URL "$LIN" issue watch "$WKEY" --until "never-coming" --timeout 1 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "--until with --timeout: expected nonzero exit"
assert_contains "$out" "no comment containing 'never-coming'" "--timeout names what did not arrive"
# --- issue watch --until --after: the form that can be looped (LLL-796) ---
# Without --after the earliest match comes back every time. --after names the
# comment just handled, so only later comments can end the wait.
watch_id() { printf '%s' "$1" | tail -n 1 | jq -r '.record.id'; }
out=$(LLL_URL=$URL "$LIN" issue watch "$WKEY" --until "t9-" --json 2>/dev/null)
first_id=$(watch_id "$out")
[ -n "$first_id" ] && [ "$first_id" != null ] || fail "--until --json: the match carries no record id: $out"
out=$(LLL_URL=$URL "$LIN" issue watch "$WKEY" --until "t9-" --json 2>/dev/null)
[ "$(watch_id "$out")" = "$first_id" ] || fail "--until without --after: expected the earliest match again"
set +e
out=$(LLL_URL=$URL "$LIN" issue watch "$WKEY" --until "t9-" --after "$first_id" --timeout 1 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "--after the only match: expected the wait to time out, got: $out"
assert_contains "$out" "no comment containing 't9-'" "--after skips the comment it names"
assert_not_contains "$out" "already there" "--after does not report the handled comment as existing"
# A request written between two runs is already there for the second run.
LLL_URL=$URL LLL_TOKEN="$CAROL_TOK" LLL_ME=carol "$LIN" issue comment "$WKEY" -b "t9-second: one more" >/dev/null
out=$(LLL_URL=$URL "$LIN" issue watch "$WKEY" --until "t9-" --after "$first_id" --json --timeout 30 2>/dev/null)
second_id=$(watch_id "$out")
[ "$second_id" != "$first_id" ] || fail "--after returned the comment it names"
assert_contains "$(printf '%s' "$out" | tail -n 1)" "t9-second: one more" "--after matches a later existing comment at once"
assert_contains "$(printf '%s' "$out" | tail -n 1)" '"action":"snapshot"' "an existing match after the cursor is a snapshot"
out=$(LLL_URL=$URL "$LIN" issue watch "$WKEY" --until "t9-" --after "$first_id")
assert_contains "$out" "already there: #" "--after reports a later existing match in text too"
assert_contains "$out" "t9-second: one more" "--after text output names the later comment"
# And one written during the wait arrives live.
WATCH_AFTER="$DATA_DIR/watch_after.txt"
(LLL_URL=$URL "$LIN" issue watch "$WKEY" --until "t9-" --after "$second_id" --timeout 30 > "$WATCH_AFTER" 2>&1; echo "rc=$?" >> "$WATCH_AFTER") &
wait_for_line "$WATCH_AFTER" "Watching $WKEY until" "--after header"
LLL_URL=$URL LLL_TOKEN="$CAROL_TOK" LLL_ME=carol "$LIN" issue comment "$WKEY" -b "t9-third: live" >/dev/null
wait_for_line "$WATCH_AFTER" "rc=0" "--after exits 0 once a later comment arrives" 100
assert_contains "$(cat "$WATCH_AFTER")" "comment by carol: t9-third: live" "--after printed the live comment it waited for"
set +e
out=$(LLL_URL=$URL "$LIN" issue watch "$WKEY" --until "t9-" --after nosuchcomment0 2>&1); rc=$?
set -e
[ "$rc" -eq 3 ] || fail "--after an unknown comment: expected exit 3, got $rc: $out"
assert_contains "$out" "no comment nosuchcomment0 on $WKEY" "--after names the comment it could not find"
set +e
out=$(LLL_URL=$URL "$LIN" issue watch "$WKEY" --after "$first_id" 2>&1); rc=$?
set -e
[ "$rc" -eq 2 ] || fail "--after without --until: expected a usage error (2), got $rc: $out"
assert_contains "$out" "--after only means something with --until" "--after without --until says why"

# A notice (LLL-683): stderr, so a script reading the listing gets the listing.
out=$(LLL_URL=$URL "$LIN" issue comment "$WKEY" 2>&1 >/dev/null)
assert_contains "$out" "lll issue watch $WKEY --until TEXT" "a comment listing points at watch --until on stderr"

# The suites that take only the binary run from their own script, so CI can
# put them on other runners (LLL-805). E2E_PART=core leaves them out.
if [ "$E2E_PART" = all ]; then
  HOME="$E2E_REAL_HOME" "$REPO_ROOT"/scripts/e2e_standalone.sh --prebuilt "$LLL_ABS"
fi
python3 "$REPO_ROOT"/scripts/test_watch_until.py "$LLL_ABS" "$URL" "$WKEY"

# LLL-464: bot help must succeed without a name, credentials or a server,
# including rotation help. The unreachable endpoint makes any auth attempt fail.
for bot_help in --help -h; do
  out=$(env -u LLL_TOKEN -u LLL_ADMIN_EMAIL -u LLL_ADMIN_PASSWORD LLL_URL=http://127.0.0.1:1 "$LIN" bot "$bot_help") || fail "bot $bot_help refused help"
  assert_contains "$out" "bot- prefix" "bot help explains its reserved member names"
  out=$(env -u LLL_TOKEN -u LLL_ADMIN_EMAIL -u LLL_ADMIN_PASSWORD LLL_URL=http://127.0.0.1:1 "$LIN" bot rotate --confirm-admin "$bot_help") || fail "bot rotate $bot_help refused help"
  assert_contains "$out" "lll bot rotate bot-NAME" "bot rotation help names its invocation"
done
python3 "$REPO_ROOT"/scripts/test_bot_json.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_bot_lifecycle.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_json_errors.py "$LLL_ABS" "$URL"
SKEY=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Rail favorites go stale" -d "First line of context.
The zebra crossing is only mentioned in this description.
Last line of context." | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
[ -n "$SKEY" ] || fail "search fodder create did not print a key"
out=$(env LLL_URL=$URL LLL_TEAM=ENG LLL_TOKEN="$CAROL_TOK" LLL_ME=carol "$LIN" issue comment "$SKEY" -b "The giraffe lives only in this comment.")
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search zebra)
assert_contains "$out" "$SKEY" "a word only in a description is found"
assert_contains "$out" "[description]" "and the hit says it came from the description"
assert_contains "$out" "> The zebra crossing is only mentioned in this description." "the matching line is marked"
assert_contains "$out" "  First line of context." "with the line before it"
assert_contains "$out" "  Last line of context." "and the line after it"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search giraffe)
assert_contains "$out" "$SKEY" "a word only in a comment is found under its issue"
assert_contains "$out" "[comment #1 by carol]" "and the hit names the comment and its author"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search "Rail favorites")
[ "$(printf '%s\n' "$out" | head -1 | cut -d' ' -f1)" = "$SKEY" ] || fail "a title phrase should rank its issue first, got: $(printf '%s' "$out" | head -1)"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search "$SKEY")
[ "$(printf '%s\n' "$out" | head -1 | cut -d' ' -f1)" = "$SKEY" ] || fail "a key as the query should pin its issue first"
# Empty shell arguments are whitespace, not the end of a multiword query.
for placement in leading middle trailing; do
  case "$placement" in
    leading) out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search "" zebra) ;;
    middle) out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search zebra "" giraffe) ;;
    trailing) out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search zebra "") ;;
  esac
  assert_contains "$out" "$SKEY" "search retains words around $placement empty argument"
done
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search "" "" 2>&1) && fail "blank-only search should refuse"
assert_contains "$out" "what to search for" "blank-only search still names the usage"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search zebra --json)
printf '%s' "$out" | jq -e '.items[0].group and .items[0].snippets[0].lines[0]' >/dev/null || fail "search --json: not the hit shape: $out"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search "no-such-word-anywhere-xq" 2>&1)
assert_contains "$out" "no match for" "no hits says so"
set +e
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search 2>&1)
set -e
assert_contains "$out" "what to search for" "search without a query names the usage"

# LLL-467: non-Latin queries must survive tokenization, including a substring
# of a Japanese title whose words are not separated by spaces.
UKEY=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "日本語クイックスタートを公開する" -d "日本語の説明を追加する" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
[ -n "$UKEY" ] || fail "Unicode search fodder create did not print a key"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search 日本語 --json --refresh)
printf '%s' "$out" | jq -e --arg key "$UKEY" 'any(.items[]; .group == $key)' >/dev/null || fail "Japanese substring query missed its issue: $out"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search 日本語クイックスタートを公開する --json)
printf '%s' "$out" | jq -e --arg key "$UKEY" '.items[0].group == $key' >/dev/null || fail "Japanese full-title query missed its issue: $out"

# --- dependencies: block / unblock, Blocked by / Blocks, --ready / --blocked (LLL-175) ---
DA=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Dep: the foundation" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
DB=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Dep: the wall" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
DC=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Dep: the roof" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
[ -n "$DA" ] && [ -n "$DB" ] && [ -n "$DC" ] || fail "dependency fodder did not print keys"
out=$(env LLL_URL=$URL "$LIN" issue block "$DB" "$DA")
assert_contains "$out" "$DB is blocked by $DA" "block records the dependency"
out=$(env LLL_URL=$URL "$LIN" issue block "$DC" "$DB")
assert_contains "$out" "$DC is blocked by $DB" "a chain of two"
out=$(env LLL_URL=$URL "$LIN" issue block "$DB" "$DA")
assert_contains "$out" "already blocked by" "blocking twice is a no-op that says so"
set +e
out=$(env LLL_URL=$URL "$LIN" issue block "$DA" "$DC" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "a cycle should be refused"
assert_contains "$out" "would be a cycle" "a cycle through two hops is refused and named"
set +e
out=$(env LLL_URL=$URL "$LIN" issue block "$DA" "$DA" 2>&1)
set -e
assert_contains "$out" "cannot block itself" "self-block is refused"
out=$(env LLL_URL=$URL "$LIN" issue view "$DB")
assert_contains "$out" "Blocked by: $DA (todo); 1 open, not ready" "view names the blocker, its state and readiness"
assert_contains "$out" "Blocks:    $DC" "view names what this issue blocks"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --ready)
assert_contains "$out" "$DA" "--ready lists the unblocked issue"
assert_not_contains "$out" "$DB" "--ready omits an issue with an open blocker"
assert_not_contains "$out" "$DC" "--ready omits the end of the chain"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --blocked)
assert_contains "$out" "$DB" "--blocked lists the blocked issue"
assert_not_contains "$out" "$DA" "--blocked omits the free one"
out=$(env LLL_URL=$URL "$LIN" issue close "$DA")
out=$(env LLL_URL=$URL "$LIN" issue view "$DB")
assert_contains "$out" "Blocked by: $DA (done); all done, ready" "a done blocker reads as ready"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --ready)
assert_contains "$out" "$DB" "--ready admits the issue once its blocker is done"
assert_not_contains "$out" "$DC" "but not the one behind it"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --ready --json)
printf '%s' "$out" | jq -e --arg k "$DB" '.items[] | select(.number == ($k | split("-")[1] | tonumber))' >/dev/null || fail "--ready --json carries the filtered items"
out=$(env LLL_URL=$URL "$LIN" issue unblock "$DC" "$DB")
assert_contains "$out" "$DC is no longer blocked by $DB" "unblock output"
out=$(env LLL_URL=$URL "$LIN" issue unblock "$DC" "$DB")
assert_contains "$out" "was not blocked by" "unblocking twice says so"
set +e
out=$(env LLL_URL=$URL "$LIN" issue depends "$DC" 2>&1)
set -e
assert_contains "$out" "lll issue block $DC BLOCKER" "a guessed dependency verb is pointed at block"

# --- --json emits one jq-parseable object per line ---
wait_for_line "$WATCH_JSON" "Watched todo issue" "watch --json captured the create"
while IFS= read -r line; do
  printf '%s' "$line" | jq -e '.topic and .action and .record.id' >/dev/null \
    || fail "watch --json: line is not a PB event object: $line"
done < "$WATCH_JSON"

# --- reconnect: kill PB, restart on the same port and data dir ---
WID=$(LLL_URL=$URL "$LIN" issue view "$WKEY" --json | jq -r '.id')
[ -n "$WID" ] || fail "resolving $WKEY record id"
kill "$PB_PID"
wait "$PB_PID" 2>/dev/null || true
start_pb || fail "PocketBase did not restart"
# watchers resubscribe within ~1s; keep patching (each a fresh title
# transition) until one lands on every watcher, instead of trusting a fixed
# sleep. 'lll watch' reads the log, so it shows a patch made before it
# reconnected (LLL-816); 'lll issue watch' is live-only and shows only one
# made after, so the loop waits for all three.
for i in $(seq 1 20); do
  curl -s -X PATCH "$URL/api/collections/issues/records/$WID" -H "$AUTH_HDR" \
    -H 'Content-Type: application/json' \
    -d "{\"title\":\"Back after restart $i\"}" >/dev/null || true
  sleep 1
  grep -qF -- "Back after restart" "$WATCH_ALL" && grep -qF -- "Back after restart" "$WATCH_ISSUE" \
    && grep -qF -- "Back after restart" "$WATCH_ISSUE_JSON" && break
done
wait_for_line "$WATCH_ALL" "Back after restart" "watch survives a PB restart" 10
wait_for_line "$WATCH_ISSUE" "Back after restart" "issue watch survives a PB restart" 100
wait_for_line "$WATCH_ISSUE_JSON" "Back after restart" "issue JSON watch survives a PB restart" 100
wait_for_line "$WATCH_JSON.err" 'reconnected to the lll server' 'query stream acknowledges reconnection'

# --- delete events; issue watch exits after its issue is deleted ---
out=$(LLL_URL=$URL "$LIN" issue delete "$WKEY" --yes)
assert_contains "$out" "Deleted $WKEY" "watched delete output"
wait_for_line "$WATCH_ALL" "$WKEY deleted" "watch sees the delete"
# Each watcher reads the log on its own, so the JSON one is waited for too
# before the streams are reaped and its last row is checked below.
# Two deletes: the watch barrier's (above) and this one.
for _ in $(seq 1 100); do
  [ "$(grep -cF '"action":"delete"' "$WATCH_JSON")" -ge 2 ] && break
  sleep 0.1
done
[ "$(grep -cF '"action":"delete"' "$WATCH_JSON")" -ge 2 ] \
  || fail "watch --json sees the delete: expected two delete rows in $WATCH_JSON:
$(cat "$WATCH_JSON")"
wait_for_line "$WATCH_ISSUE" "$WKEY deleted" "issue watch sees the delete"
wait_for_line "$WATCH_ISSUE_JSON" '"action":"delete"' 'issue JSON watch sees the delete'
for _ in $(seq 1 50); do
  kill -0 "$ISSUE_JSON_PID" 2>/dev/null || break
  sleep 0.1
done
kill -0 "$ISSUE_JSON_PID" 2>/dev/null && fail 'issue JSON watch remained alive after deletion'
wait "$ISSUE_JSON_PID" || fail 'issue JSON watch did not exit successfully after deletion'

e2e_reap $WATCH_PIDS
WATCH_PIDS=""
python3 - "$WATCH_JSON" "$WATCH_ISSUE_JSON" <<'PY'
import json, pathlib, sys
for name in sys.argv[1:]:
    rows = [json.loads(line) for line in pathlib.Path(name).read_text().splitlines()]
    assert rows and all(r['topic'] and r['action'] and r['record']['id'] for r in rows)
    assert rows[-1]['action'] == 'delete', name
PY

# --- completions: emit + parse smoke for each shell ---
"$LIN" completions bash > "$DATA_DIR/comp.bash"
bash -n "$DATA_DIR/comp.bash" || fail "bash completions do not parse"
out=$(cat "$DATA_DIR/comp.bash")
assert_contains "$out" "create new list next view show update edit close start claim release delete comment ask answer evidence watch url id title branch-name brief pr ref link unlink" "bash completions list issue verbs"
assert_contains "$out" "--limit" "bash completions know --limit"
assert_contains "$out" "complete -F _lll lll" "bash completions register"
"$LIN" completions zsh > "$DATA_DIR/comp.zsh"
if command -v zsh >/dev/null; then
  zsh -n "$DATA_DIR/comp.zsh" || fail "zsh completions do not parse"
fi
assert_contains "$(cat "$DATA_DIR/comp.zsh")" "compdef _lll lll" "zsh completions register"
"$LIN" completions fish > "$DATA_DIR/comp.fish"
if command -v fish >/dev/null; then
  fish -n "$DATA_DIR/comp.fish" || fail "fish completions do not parse"
fi
assert_contains "$(cat "$DATA_DIR/comp.fish")" "complete -c lll" "fish completions complete lll"

# task-127: help, completions and the parser read ONE table, so the gate
for shell in bash zsh fish; do
  for help_flag in -h --help; do
    out=$("$LIN" completions "$shell" "$help_flag")
    assert_contains "$out" "Usage:" "completions suffix help precedes script generation"
  done
  for extra in --definitely-unknown extra-shell; do
    if "$LIN" completions "$shell" "$extra" >"$DATA_DIR/comp.out" 2>"$DATA_DIR/comp.err"; then
      fail "completions $shell accepted unexpected argument $extra"
    fi
    [ ! -s "$DATA_DIR/comp.out" ] || fail "invalid completions invocation emitted a partial script"
    assert_contains "$(cat "$DATA_DIR/comp.err")" "$extra" "completions refusal identifies the argument"
  done
done

# task-127: help, completions and the parser read ONE table, so the gate
# enforces what used to be reviewed — a flag one surface knows, they all
# know. `lll watch --help` is generated from the watch spec; the completions
# entry for the verb-less watch noun reads the same table.
comp_watch=$("$LIN" completions bash | grep -F "watch,*)" | head -1 | sed "s/.*words='//;s/'.*//")
assert_contains "$comp_watch" "--state --assignee --label --project --activity --after --search --ready --json" \
  "watch completions carry exactly the watch spec's flags"
comp_doc=$("$LIN" completions bash | grep -F "doc,new" | head -1 | sed "s/.*words='//;s/'.*//")
assert_contains "$comp_doc" "-s --slug -t --title -k --kind -b --body" \
  "doc new completions carry exactly the doc new spec's flags"
comp_issue=$("$LIN" completions bash | grep -F "issue)" | head -1 | sed "s/.*words='//;s/'.*//")
assert_contains "$comp_issue" "link unlink" "issue completions include link and unlink"
# LLL-505: hidden aliases are not completed.
comp_doc_verbs=$("$LIN" completions bash | grep -F "doc)" | head -1 | sed "s/.*words='//;s/'.*//")
assert_contains "$comp_doc_verbs" "view" "doc completions offer view"
assert_not_contains "$comp_doc_verbs" "link" "doc completions omit hidden link/unlink"
comp_finding_verbs=$("$LIN" completions bash | grep -F "finding)" | head -1 | sed "s/.*words='//;s/'.*//")
assert_contains "$comp_finding_verbs" "near" "finding completions offer near"
assert_not_contains "$comp_finding_verbs" "view" "finding completions omit hidden view"
assert_not_contains "$comp_finding_verbs" "read" "finding completions omit hidden read"
help_watch=$("$LIN" watch --help)
for fl in '--state' '--assignee' '--label' '--project' '--search' '--json'; do
  assert_contains "$help_watch" "$fl" "watch help lists $fl, as its completions entry does"
done
# The reverse direction: --emoji is in the parser and the completions, and
# a flag in the completions entry but not the parser would make this error
# impossible — the two are one table now, so assert both surfaces agree on
# the flag that once drifted.
assert_contains "$(cat "$DATA_DIR/comp.bash")" "issue,create) words='--parent -t --title -b --body -d --description --emoji" \
  "completions offer the parser's own issue create flags"
assert_contains "$(cat "$DATA_DIR/comp.bash")" "issue,list) words='--state --assignee --label --project --parent --under" \
  "completions offer direct-child and subtree filters"

# TASK-177: create --json joined the spec, so its completions entry carries
# it automatically — one table (TASK-127), asserted like watch's entry above.
comp_create=$("$LIN" completions bash | grep -F "issue,create)" | head -1 | sed "s/.*words='//;s/'.*//")
assert_contains "$comp_create" "--json" "issue create completions carry --json"
set +e
out=$("$LIN" issue create --bogus 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue create --bogus: expected nonzero exit"
assert_contains "$out" "unknown flag: '--bogus'" "unknown flag names the flag"
assert_contains "$out" "usage: lll issue create" "unknown flag error carries the generated usage line"
assert_contains "$out" "Flags:" "unknown flag error carries the flag table (fleet task 8)"
# the table labels aliases, so the long form an agent guesses is visible
out=$(LLL_URL=$URL "$LIN" issue comment ENG-6 --text "x" 2>&1 || true)
assert_contains "$out" "-b, --body" "unknown flag error shows -b with its --body alias"
set +e
out=$("$LIN" completions powershell 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "completions powershell: expected nonzero exit"
assert_contains "$out" "unknown shell" "unknown shell message"

# --- issue url / id / title: explicit arg ---
out=$(HOME="$FAKEHOME" LLL_WEB_URL=http://127.0.0.1:8100 LLL_URL=$URL "$LIN" issue url ENG-6)
[ "$out" = "http://127.0.0.1:8100/issue/ENG-6" ] || fail "issue url: got '$out'"
out=$(LLL_URL=$URL LLL_WEB_URL=https://lll.example.com "$LIN" issue url ENG-6)
[ "$out" = "https://lll.example.com/issue/ENG-6" ] || fail "issue url with LLL_WEB_URL: got '$out'"
out=$(LLL_URL=$URL "$LIN" issue id ENG-6)
[ "$out" = "ENG-6" ] || fail "issue id: got '$out'"
out=$(LLL_URL=$URL "$LIN" issue title ENG-6)
[ "$out" = "Roundtrip issue v2" ] || fail "issue title: got '$out'"

set +e
out=$(LLL_URL=$URL "$LIN" issue url ENG-99 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue url ENG-99: expected nonzero exit"
assert_contains "$out" "issue ENG-99 not found" "issue url unknown ID message"

# --- issue url / id / title: inferred from the git branch ---
out=$(cd "$REPO" && HOME="$FAKEHOME" LLL_WEB_URL=http://127.0.0.1:8100 LLL_URL=$URL "$LLL_ABS" issue url)
[ "$out" = "http://127.0.0.1:8100/issue/ENG-6" ] || fail "inferred issue url: got '$out'"
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue id)
[ "$out" = "ENG-6" ] || fail "inferred issue id: got '$out'"
out=$(cd "$REPO" && LLL_URL=$URL "$LLL_ABS" issue title)
[ "$out" = "Roundtrip issue v2" ] || fail "inferred issue title: got '$out'"

# --- board prints the web URL; LLL_WEB_URL env and web_url config override ---
out=$(HOME="$FAKEHOME" LLL_WEB_URL=http://127.0.0.1:8100 "$LIN" board)
[ "$out" = "http://127.0.0.1:8100" ] || fail "board URL: got '$out'"
out=$(LLL_WEB_URL=https://lll.example.com/ "$LIN" board)
[ "$out" = "https://lll.example.com" ] || fail "board URL trims trailing slash: got '$out'"
# A repo file's web_url is not a board link (LLL-688): the link can carry
# the board token, and a cloned repo could name any host.
printf 'url = "%s"\nweb_url = "https://cfg.example.com"\n' "$URL" > "$WORK/.lll.toml"
out=$(cd "$WORK" && HOME="$FAKEHOME" LLL_BOARD_TOKEN=e2e-board-token "$LLL_ABS" board 2>&1) \
  && fail "board linked to a repo file's web_url: $out"
assert_contains "$out" "web_url = https://cfg.example.com, which 'lll board' does not use" \
  "board names the repo file's web_url it will not link to"
assert_not_contains "$out" "e2e-board-token" "board never prints the board token for a repo file's host"

# --- -w opens via the first opener on PATH (stubbed; no real browser) ---
mkdir -p "$DATA_DIR/bin"
printf '#!/bin/sh\necho "$1" >> "%s/opened.txt"\n' "$DATA_DIR" > "$DATA_DIR/bin/open"
chmod +x "$DATA_DIR/bin/open"
out=$(HOME="$FAKEHOME" LLL_WEB_URL=http://127.0.0.1:8100 PATH="$DATA_DIR/bin:$PATH" LLL_URL=$URL "$LIN" issue view ENG-6 -w)
assert_contains "$out" "Opening http://127.0.0.1:8100/issue/ENG-6" "view -w announces the URL"
out=$(HOME="$FAKEHOME" LLL_WEB_URL=http://127.0.0.1:8100 PATH="$DATA_DIR/bin:$PATH" "$LIN" board -w)
assert_contains "$out" "Opening http://127.0.0.1:8100" "board -w announces the URL"
# -w is fire-and-forget by design (the CLI must not block on a browser), so poll
# for the opener's output instead of assuming it lands within a fixed sleep.
opened=""
for _ in $(seq 1 100); do
  opened="$(cat "$DATA_DIR/opened.txt" 2>/dev/null || true)"
  case "$opened" in *"/issue/ENG-6"*) break ;; esac
  sleep 0.1
done
assert_contains "$opened" "/issue/ENG-6" "view -w invoked the opener"

# --- issue pr: clear error when gh is missing ---
# (a real gh run needs a pushed branch and GitHub auth — manual only)
set +e
out=$(PATH=/nonexistent LLL_URL=$URL "$LIN" issue pr ENG-6 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue pr without gh: expected nonzero exit"
assert_contains "$out" "brew install gh" "pr without gh names the fix"

# --- --limit on issue list (applied server-side via PB perPage) ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --limit 1)
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = "1" ] || fail "--limit 1: expected one line:
$out"
set +e
out=$(LLL_URL=$URL "$LIN" issue list --limit 0 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "list --limit 0: expected nonzero exit"
assert_contains "$out" "--limit must be a positive integer" "invalid limit message"
set +e
out=$(LLL_URL=$URL "$LIN" issue list --limit abc 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "list --limit abc: expected nonzero exit"
assert_contains "$out" "--limit must be a positive integer" "non-numeric limit message"

# LLL-313: -l is the one short the audit called defensible; -P and -p stay
# rejected on list (no priority filter to alias, -p means priority elsewhere).
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list -l 1)
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = "1" ] || fail "-l 1: expected one line:
$out"
set +e
out=$(LLL_URL=$URL "$LIN" issue list -p 2 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue list -p: expected nonzero exit"
assert_contains "$out" "unknown flag: '-p'" "issue list still refuses -p"
set +e
out=$(LLL_URL=$URL "$LIN" issue list -P 2 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue list -P: expected nonzero exit"
assert_contains "$out" "unknown flag: '-P'" "issue list still refuses -P"

# --- docs (TASK-86): new/list/view/edit round trip, issue link + unlink ---
set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view nosuch 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "doc view nosuch: expected nonzero exit"
assert_contains "$out" "no doc with slug 'nosuch'" "unknown doc message"
assert_contains "$out" "lll doc list" "unknown doc names the fix"

out=$(printf 'The port plan.\n\nStep two.' | env LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc new -s port-notes -t "Port notes" -k wiki -b -)
assert_contains "$out" "Created doc port-notes" "doc new from stdin"

set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc new -s port-notes -t "Again" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "duplicate doc slug: expected nonzero exit"
assert_contains "$out" "ENG already has a doc with slug 'port-notes'" "duplicate slug message names the team"

set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc new -s "Bad Slug" -t x 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "invalid slug: expected nonzero exit"
assert_contains "$out" "invalid slug 'Bad Slug'" "invalid slug message"

out=$(printf 'raw finding body' | env LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc new -s race-found -t "Race found" -k finding -b -)
assert_contains "$out" "Created doc race-found" "doc new with kind finding"

out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc list)
assert_contains "$out" "port-notes	wiki	Port notes" "doc list shows slug, kind, title"
assert_contains "$out" "race-found	finding	Race found" "doc list shows second doc"

# --- doc list --search (LLL-313): finding list's filter, on the doc noun ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc list --search race)
assert_contains "$out" "race-found" "doc list --search matches slug"
assert_not_contains "$out" "port-notes" "doc list --search excludes the rest"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc list --search "Port notes")
assert_contains "$out" "port-notes" "doc list takes --search"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc list --search race --json)
printf '%s' "$out" | jq -e '.items | map(.slug) == ["race-found"]' >/dev/null \
  || fail "doc list --search --json is the filtered list: $out"

# LLL-440: kind filtering uses the existing authoring vocabulary and stays
# scoped to the selected team, in text and JSON and alongside --search.
LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc new -s port-choice -t "Port choice" -k decision >/dev/null
LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc new -s port-spec -t "Port spec" -k prd >/dev/null
LLL_URL=$URL LLL_TEAM=OPS "$LIN" doc new -s ops-choice -t "OPS choice" -k decision >/dev/null
for pair in 'wiki port-notes' 'finding race-found' 'decision port-choice' 'prd port-spec'; do
  read -r kind slug <<< "$pair"
  out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc list --kind "$kind" --json)
  printf '%s' "$out" | jq -e --arg slug "$slug" --arg kind "$kind" \
    '.items | length == 1 and all(.slug == $slug and .kind == $kind)' >/dev/null \
    || fail "doc list --kind $kind returns only its scoped kind: $out"
done
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc list -k ' DECISION ' --search choice)
assert_contains "$out" $'port-choice\tdecision\tPort choice' "kind alias, normalization and search combine"
assert_not_contains "$out" "ops-choice" "kind filter excludes other teams"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc list --kind decision --search race --json)
printf '%s' "$out" | jq -e '(.items // []) == []' >/dev/null || fail "kind and search intersect: $out"
set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc list --kind memo 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "unknown doc kind must fail"
assert_contains "$out" "unknown kind 'memo'" "doc list validates kinds"
assert_contains "$out" "wiki, finding, decision, prd" "unknown kind names valid kinds"

out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view port-notes)
assert_contains "$out" "port-notes Port notes" "doc view header"
assert_contains "$out" "Kind:      wiki" "doc view kind"
assert_contains "$out" "The port plan." "doc view body"

out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view port-notes --raw)
[ "$out" = "The port plan.

Step two." ] || fail "doc view --raw should print only the body, got: $out"
LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view port-notes --raw | python3 -c 'import sys; assert sys.stdin.read() == "The port plan.\n\nStep two."'

# edit replaces the whole body from stdin
out=$(printf 'Replaced body\n' | env LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc edit port-notes -b -)
assert_contains "$out" "Updated doc port-notes" "doc edit from stdin"
got=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view port-notes --raw)
[ "$got" = "Replaced body" ] || fail "doc edit should replace the whole body, got: '$got'"
LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view port-notes --raw | python3 -c 'import sys; assert sys.stdin.read() == "Replaced body\n"'

# issue link: doc view shows the issue, issue view shows the doc
ENG1_ID=$(LLL_URL=$URL "$LIN" issue view ENG-1 --json | jq -r .id)
set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue link ENG-1 nosuch 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue link unknown slug: expected nonzero exit"
assert_contains "$out" "no doc with slug 'nosuch'" "link unknown doc names the fix"

out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue link ENG-1 port-notes)
assert_contains "$out" "Linked ENG-1 -> port-notes" "issue link output"

out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view port-notes)
assert_contains "$out" "Issues:    ENG-1" "doc view shows linked issue"
out=$(LLL_URL=$URL "$LIN" issue view ENG-1)
assert_contains "$out" "Docs:      port-notes" "issue view shows linked doc"
out=$(LLL_URL=$URL "$LIN" issue view ENG-1 --json)
printf '%s' "$out" | jq -e '.docs | any(.slug == "port-notes" and (.body | length > 0))' >/dev/null \
  || fail "JSON issue context includes linked wiki bodies"
rid=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view port-notes --json | jq -r '.issues[0]')
[ "$rid" = "$ENG1_ID" ] || fail "doc record issues relation: expected $ENG1_ID, got '$rid'"

# linking twice is idempotent
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue link ENG-1 port-notes)
assert_contains "$out" "already linked" "double link is idempotent"

# --- doc link / doc unlink were removed at 1.0 (LLL-644, D5). Each refuses
# and names 'lll issue link/unlink KEY-123 SLUG', which writes the same link.
for verb in link unlink; do
  if out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc "$verb" port-notes ENG-2 2>&1); then
    fail "doc $verb must refuse the removed spelling"
  fi
  assert_contains "$out" "did you mean 'lll issue $verb KEY-123 SLUG'?" "doc $verb names issue $verb"
done
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue link ENG-2 port-notes)
assert_contains "$out" "Linked ENG-2 -> port-notes" "issue link output"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view port-notes)
assert_contains "$out" "Issues:    ENG-1, ENG-2" "doc view shows both links"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue unlink ENG-2 port-notes)
assert_contains "$out" "Unlinked ENG-2 from port-notes" "issue unlink output"
assert_cli_lacks "issue unlink removes the link" "port-notes" env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue view ENG-2

# Explicit keys and board URLs supply scope when no team is configured.
LINK_HOME="$DATA_DIR/link-home"
mkdir -p "$LINK_HOME"
out=$(env -u LLL_TEAM HOME="$LINK_HOME" LLL_URL="$URL" "$LLL_ABS" issue unlink ENG-1 port-notes)
assert_contains "$out" "Unlinked ENG-1" "unlink infers team from an explicit issue key"
out=$(env -u LLL_TEAM HOME="$LINK_HOME" LLL_URL="$URL" "$LLL_ABS" issue link "https://board.example/issue/ENG-1" port-notes)
assert_contains "$out" "Linked ENG-1" "link infers team from a board URL"
out=$(env -u LLL_TEAM HOME="$LINK_HOME" LLL_URL="$URL" "$LLL_ABS" issue unlink "https://board.example/issue/ENG-1" port-notes)
assert_contains "$out" "Unlinked ENG-1" "unlink infers team from a board URL"
out=$(env -u LLL_TEAM HOME="$LINK_HOME" LLL_URL="$URL" "$LLL_ABS" issue link ENG-1 port-notes)
assert_contains "$out" "Linked ENG-1" "link infers team from an explicit issue key"

# relink corrects a wrong link: unlink the wrong issue, keep the right one
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue link ENG-2 port-notes)
assert_contains "$out" "Linked ENG-2 -> port-notes" "second issue links"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue unlink ENG-1 port-notes)
assert_contains "$out" "Unlinked ENG-1 from port-notes" "issue unlink output"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view port-notes)
assert_contains "$out" "ENG-2" "relinked doc shows ENG-2"
assert_not_contains "$out" "ENG-1" "relinked doc no longer shows ENG-1"
set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue unlink ENG-1 port-notes 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "unlink not-linked: expected nonzero exit"
assert_contains "$out" "is not linked to" "unlink not-linked message"

# deleting a linked issue unsets the relation; the doc survives
key=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Doc link fodder" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
[ -n "$key" ] || fail "doc-link fodder create did not print a key"
env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue link "$key" race-found >/dev/null
env LLL_URL=$URL "$LIN" issue delete "$key" --yes >/dev/null
n=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view race-found --json | jq -r '.issues | length')
[ "$n" = "0" ] || fail "deleting a linked issue should unset the relation, got: $n"
assert_contains "$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view race-found)" "race-found Race found" "doc survives a linked issue's deletion"

# Concurrent links to one doc all survive (LLL-513). Link used to write back
# the whole locally edited array, so the last writer dropped the others.
race_keys=""
for i in 1 2 3 4 5 6; do
  k=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create -t "Concurrent link $i" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
  [ -n "$k" ] || fail "concurrent-link fodder create did not print a key"
  race_keys="$race_keys $k"
done
race_pids=""
for k in $race_keys; do
  env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue link "$k" race-found >/dev/null &
  race_pids="$race_pids $!"
done
for pid in $race_pids; do wait "$pid" || fail "a concurrent link failed"; done
n=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view race-found --json | jq -r '.issues | length')
[ "$n" = "6" ] || fail "six concurrent links should all survive, got: $n"
race_pids=""
for k in $race_keys; do
  env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue unlink "$k" race-found >/dev/null &
  race_pids="$race_pids $!"
done
for pid in $race_pids; do wait "$pid" || fail "a concurrent unlink failed"; done
n=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view race-found --json | jq -r '.issues | length')
[ "$n" = "0" ] || fail "six concurrent unlinks should leave none, got: $n"

# --- findings (TASK-103): authorship with area/paths, near by path, list,
# issue view surfacing. A finding is a doc with kind=finding; retrieval is
# by area and path — a filter, never a body search.
out=$(printf 'Migrations are a merge hazard.' | env LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc new -s migration-hazard -t "Migration collisions" -k finding -a pb --paths "pb/pb_migrations, src/pb" -b -)
assert_contains "$out" "Created doc migration-hazard" "doc new takes area and paths"

out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc view migration-hazard)
assert_contains "$out" "Kind:      finding" "finding view shows kind"
assert_contains "$out" "Area:      pb" "finding view shows area"
assert_contains "$out" "Paths:     pb/pb_migrations, src/pb" "finding view shows paths"

# near: exact path, parent directory, and a file inside a stored directory —
# containment matches in both directions.
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding near src/pb)
assert_contains "$out" "migration-hazard" "finding near matches the exact path"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding near src)
assert_contains "$out" "migration-hazard" "finding near matches the parent directory"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding near src/pb/up.lis)
assert_contains "$out" "migration-hazard" "finding near matches a file inside a stored directory"
# A notice, like every empty list's (LLL-683): stderr, so stdout stays empty.
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding near web/templates 2>&1 >/dev/null)
assert_contains "$out" "No findings for web/templates." "finding near with no match says so on stderr"

# LLL-314: exact coordinates beat an earlier slug's broad directory match.
LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding create -s a-ranking-directory -t "Broad ranking note" \
  -b "Directory context" --paths "rank-probe" >/dev/null
LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding create -s z-ranking-exact -t "Exact ranking note" \
  -b "File context" --paths "rank-probe, rank-probe/file.lis" >/dev/null
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding near ./rank-probe/file.lis)
[ "$(printf '%s\n' "$out" | cut -f1 | paste -sd, -)" = 'z-ranking-exact,a-ranking-directory' ] \
  || fail "finding near did not rank exact before directory: $out"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding list --path rank-probe/file.lis --json)
[ "$(jq -r '.items | map(.slug) | join(",")' <<<"$out")" = 'z-ranking-exact,a-ranking-directory' ] \
  || fail "finding list JSON did not share path ranking: $out"

out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding list)
assert_contains "$out" "migration-hazard	pb	Migration collisions" "finding list prints slug, area, title"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding list --area pb)
assert_contains "$out" "migration-hazard" "finding list --area matches"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding list --area nothing 2>&1)
assert_contains "$out" "no findings" "finding list --area without a match"

# --- finding list --limit (LLL-313): post-filter slice, issue list's validation ---
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding list --limit 2)
[ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = "2" ] || fail "finding list --limit 2: expected two lines:
$out"
set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding list --limit 0 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "finding list --limit 0: expected nonzero exit"
assert_contains "$out" "--limit must be a positive integer" "finding limit 0 message"
set +e
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding list --limit abc 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "finding list --limit abc: expected nonzero exit"
assert_contains "$out" "--limit must be a positive integer" "finding limit abc message"

# Issue view surfaces related findings (the brief mechanism, AC#3): a
# finding linked to the issue always shows; a finding whose area names one
# of the issue's labels shows without any link.
env LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue link ENG-1 race-found >/dev/null
out=$(LLL_URL=$URL "$LIN" issue view ENG-1)
assert_contains "$out" "Related findings:" "issue view has a related findings section"
assert_contains "$out" "race-found (-): Race found" "a linked finding always shows"

LLL_URL=$URL LLL_TEAM=ENG "$LIN" label create -n pb >/dev/null
env LLL_URL=$URL "$LIN" issue update ENG-1 --label pb >/dev/null
out=$(LLL_URL=$URL "$LIN" issue view ENG-1)
assert_contains "$out" "migration-hazard (pb): Migration collisions" "an area-matched finding surfaces by label"
out=$(LLL_URL=$URL "$LIN" issue view ENG-1 --json)
printf '%s' "$out" | jq -e '
  (.docs | any(.slug == "race-found")) and
  (.docs | all(.slug != "migration-hazard")) and
  (.findings | any(.slug == "race-found")) and
  (.findings | any(.slug == "migration-hazard" and .body == "Migrations are a merge hazard.")) and
  ([.findings[].slug] == ([.findings[].slug] | sort))
' >/dev/null || fail "JSON context distinguishes explicit docs from related findings and includes bodies"

out=$(env LLL_URL=$URL "$LIN" issue view ENG-1 --raw)
assert_contains "$out" "## Related findings" "issue view --raw carries related findings"
assert_contains "$out" "- migration-hazard (pb): Migration collisions" "issue view --raw lists the finding"

# --- team scoping past issues (TASK-173): one server, many projects ---
# OPS is the second project on this server. Everything below is what breaks
# when only issues honour the tenancy boundary.

# A slug is unique per TEAM, not per server: without this, the second project
# to write a wiki page called "port-notes" fails on a global unique index.
out=$(LLL_URL=$URL LLL_TEAM=OPS "$LIN" doc new -s port-notes -t "OPS port notes" -b "ops body")
assert_contains "$out" "Created doc port-notes" "two teams both hold a doc slugged port-notes"
out=$(LLL_URL=$URL LLL_TEAM=OPS "$LIN" doc view port-notes --raw)
assert_contains "$out" "ops body" "doc view resolves inside the configured team"
out=$(LLL_URL=$URL LLL_TEAM=OPS "$LIN" doc list)
assert_contains "$out" "OPS port notes" "doc list shows the team's own doc"
assert_not_contains "$out" "Port notes" "doc list does not show the other team's doc"

# finding near answers about THIS codebase. Every project has a src/, so an
# unscoped filter would return another repo's notes, formatted identically.
env LLL_URL=$URL LLL_TEAM=OPS "$LIN" doc new -s ops-hazard -t "OPS hazard" -k finding \
  -a pb --paths "pb/pb_migrations, src/pb" -b "ops" >/dev/null
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding near src/pb)
assert_contains "$out" "migration-hazard" "finding near still finds this team's finding"
assert_not_contains "$out" "ops-hazard" "finding near never surfaces another team's finding"
out=$(LLL_URL=$URL LLL_TEAM=OPS "$LIN" finding list)
assert_contains "$out" "ops-hazard" "finding list shows the team's own finding"
assert_not_contains "$out" "migration-hazard" "finding list is scoped too"

# With no team there is nothing to scope to, so the answer is a refusal
# rather than every project's findings at once.
set +e
out=$(env -u LLL_TEAM LLL_URL=$URL "$LIN" finding near src 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "finding near without a team: expected nonzero exit"
assert_contains "$out" "lll attach" "unscoped finding near names the fix"

# A link crossing tenancy is refused, not silently stitched.
set +e
out=$(LLL_URL=$URL LLL_TEAM=OPS "$LIN" issue link ENG-1 port-notes 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "cross-team issue link: expected nonzero exit"
assert_contains "$out" "a link stays inside one team" "cross-team link is refused"

# LLL-503: aliases keep canonical help, while retired third spellings refuse.
# LLL-644 adds the update/edit cross-aliases and config's --list.
for pair in 'issue show view' 'issue new create' 'doc new create' 'doc show view' 'finding new create' 'member add create' 'member remove delete' 'issue edit update' 'doc update edit' 'project update edit' 'label update edit' 'config --list list'; do
  read -r noun alias canonical <<< "$pair"
  canonical_help=$("$LIN" "$noun" "$canonical" --help)
  alias_help=$("$LIN" "$noun" "$alias" --help)
  [ "$alias_help" = "$canonical_help" ] || fail "$noun $alias must show canonical help"
done
# The 1.0 fleet: 'read' is a permanent hidden alias of view (5 of 20 workers
# typed it). It shows view's help and dispatches like view.
for noun in issue doc finding; do
  [ "$("$LIN" "$noun" read --help)" = "$("$LIN" "$noun" view --help)" ] || fail "$noun read must show view's help"
  assert_cli_lacks "$noun --help omits hidden read" "lll $noun read" "$LIN" "$noun" --help
  words=" $("$LIN" completions bash | grep -F "  $noun)" | head -1 | sed "s/.*words='//;s/'.*//") "
  assert_contains "$words" " list " "$noun completions list its verbs"
  assert_not_contains "$words" " read " "$noun completions omit hidden read"
done
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding read migration-hazard --raw)
assert_contains "$out" "Migrations are a merge hazard." "finding read reads a finding by slug"
for noun in issue doc finding member; do
  assert_cli_lacks "canonical help has no duplicate alias rows" "the same command as" "$LIN" "$noun" --help
done

# Labels are team-owned, so the same name on two boards is two labels and an
# issue takes its own team's.
LLL_URL=$URL LLL_TEAM=OPS "$LIN" label create -n pb >/dev/null
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" label list)
assert_contains "$out" "pb" "ENG still has its own pb label"
# The id ENG's issue carries is ENG's pb, not OPS's same-named one. Two
# labels now answer to "pb"; only one may reach an ENG issue.
eng_pb=$(curl -sf -H "$AUTH_HDR" "$URL/api/collections/labels/records?perPage=200&expand=team" | \
  jq -r '.items[] | select(.name == "pb" and .expand.team.key == "ENG") | .id')
got=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue view ENG-1 --json | jq -r --arg id "$eng_pb" '.labels | index($id) // "missing"')
[ "$got" != "missing" ] || fail "ENG-1 does not carry ENG's pb label ($eng_pb)"
ops_pb=$(curl -sf -H "$AUTH_HDR" "$URL/api/collections/labels/records?perPage=200&expand=team" | \
  jq -r '.items[] | select(.name == "pb" and .expand.team.key == "OPS") | .id')
got=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue view ENG-1 --json | jq -r --arg id "$ops_pb" '.labels | index($id) // "absent"')
[ "$got" = "absent" ] || fail "ENG-1 picked up OPS's pb label ($ops_pb)"
out=$(env LLL_URL=$URL "$LIN" issue view ENG-2 --raw)
assert_contains "$out" "ENG-2" "issue view --raw shows the issue"
assert_not_contains "$out" "Related findings" "an issue with no matches renders no findings section"
out=$(LLL_URL=$URL "$LIN" issue view ENG-2 --json)
printf '%s' "$out" | jq -e '.findings == []' >/dev/null || fail "empty JSON findings must be an array"

out=$("$LIN" finding --help)
assert_contains "$out" "lll finding near" "finding --help mentions near"
assert_contains "$out" "lll finding list" "finding --help mentions list"
# LLL-505: 'finding view' is a hidden alias of 'doc view'. Fleet task 9 had
# 6/30 agents guess it, so it keeps working; help documents only 'doc view'.
assert_not_contains "$out" "lll finding view" "finding --help omits hidden view"
assert_not_contains "$out" "lll finding read" "finding --help omits hidden read"
assert_contains "$out" "lll doc view SLUG" "finding --help names doc view"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding view migration-hazard --raw)
assert_contains "$out" "Migrations are a merge hazard." "finding view reads a finding by slug"

out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding new -s fleet-new -t "Filed from finding new" -a pb -b "kind set by the verb")
assert_contains "$out" "Created doc fleet-new" "finding new files a doc"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding create positional-slug -t "Positional slug" -a pb -b "bare slug")
assert_contains "$out" "Created doc positional-slug" "finding create takes the slug positionally (LLL-313)"
set +e
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding new both-slug -s both-slug -t t 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "finding new slug twice: expected nonzero exit"
assert_contains "$out" "not both" "slug as positional and flag is refused"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding list -a pb)
assert_contains "$out" "fleet-new" "finding new sets kind=finding (it lists as a finding)"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc show fleet-new --raw)
assert_contains "$out" "kind set by the verb" "doc show is view"
# LLL-96: docs are in the full-text search too, ranked with the issues; the
# delta sync sees a doc created after the cache's first fill.
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" search "Migrations are a merge hazard" --docs)
assert_contains "$out" "doc migration-hazard" "docs are searched too, and say they are docs"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding list --search hazard)
assert_contains "$out" "migration-hazard" "finding list --search matches slug"
assert_not_contains "$out" "fleet-new" "finding list --search excludes the rest"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" finding list --path src/pb/records.lis)
assert_contains "$out" "migration-hazard" "finding list --path matches by containment like near"
out=$("$LIN" --help)
assert_contains "$out" "lll finding" "lll --help mentions finding"
out=$("$LIN" doc --help)
assert_contains "$out" "-a" "doc --help mentions the area flag"
assert_contains "$out" "--paths" "doc --help mentions the paths flag"
assert_not_contains "$out" "lll doc link" "doc --help omits hidden link (LLL-505)"
assert_not_contains "$out" "lll doc unlink" "doc --help omits hidden unlink (LLL-505)"
assert_contains "$out" "lll issue link KEY-123 SLUG" "doc --help names issue link"
assert_contains "$out" "lll issue unlink KEY-123 SLUG" "doc --help names issue unlink"
assert_contains "$out" "--search" "doc --help mentions --search (LLL-313)"
comp_doc_list=$("$LIN" completions bash | grep -F "doc,list" | head -1 | sed "s/.*words='//;s/'.*//")
assert_contains "$comp_doc_list" "--search" "doc list completions carry --search"
out=$("$LIN" finding --help)
assert_contains "$out" "--limit" "finding --help mentions --limit (LLL-313)"

# --- task-179: the pb client sends the configured token --------------------
# A scratch HTTP listener records the Authorization header of whatever the
# CLI sends it; LLL_TOKEN is machine state, so it rides the env, and the
# response is PB-shaped JSON so the command itself succeeds. The listener is
# generated once and told per-run whether a header is expected.
SPY="$DATA_DIR/spy_server.py"
cat > "$SPY" <<'SPY_EOF'
import http.server, socketserver, sys
port, rec, body_mode = int(sys.argv[1]), sys.argv[2], sys.argv[3]
class H(http.server.BaseHTTPRequestHandler):
    def _json(self, body):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_GET(self):
        with open(rec, "a") as f:
            f.write((self.headers.get("Authorization") or "<none>") + "\n")
        self._json(b'{"items":[],"totalItems":0,"page":1,"perPage":200}')
    # TASK-247/309: an empty list makes the client check whether its token
    # is still accepted, to tell a genuinely empty board apart from a dead
    # token. The probe is a GET of the token's own record by the id in its
    # JWT (auth-refresh was the old probe; it refuses live impersonation
    # tokens, which is what the fleet found). This stub's do_GET answers 200
    # to every path, so the probe passes here and the empty list stays an
    # empty list. do_POST is kept only so a stray POST is not a stack trace.
    def do_POST(self):
        self._json(b'{}')
    def log_message(self, *a): pass
socketserver.TCPServer(("127.0.0.1", port), H).serve_forever()
SPY_EOF

run_spy() { # rec port -> records one GET's Authorization header
  python3 "$SPY" "$2" "$1" x >/dev/null 2>&1 &
  SPY_PIDS="${SPY_PIDS:-} $!"
  sleep 0.4
}
SPY_PIDS=""

REC="$DATA_DIR/auth-header.txt"
SPY_PORT=$(free_port 20000 39999)
run_spy "$REC" "$SPY_PORT"
out=$(LLL_URL="http://127.0.0.1:$SPY_PORT" LLL_TOKEN="spy-token-123" "$LIN" team list)
assert_contains "$(cat "$REC")" "Bearer spy-token-123" \
  "the pb client sends the configured token as its Authorization header"

# TASK-242: with no token anywhere, the request never reaches the wire. It
# used to be sent bare, and because PocketBase applies a LIST rule as a filter
# rather than a gate, the answer was 200 with an empty array — three
# onboarding usability runs each opened with `lll issue list`, read that
# silence as an empty backlog, and lost several commands to it. The spy is
# still here to prove the request is not sent: its record file stays empty.
REC2="$DATA_DIR/auth-header-none.txt"
SPY2_PORT=$(free_port 20000 39999)
run_spy "$REC2" "$SPY2_PORT"
# HOME is pinned like every other hermeticity-sensitive invocation: config
# layers (TASK-168), so a developer's own ~/.config/lll/lll.toml token would
# otherwise satisfy the check this test asserts refuses.
out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL="http://127.0.0.1:$SPY2_PORT" "$LIN" team list 2>&1) && \
  fail "a tokenless collection request was not refused"
assert_contains "$out" "not logged in" "a tokenless collection request is refused by name"
assert_contains "$out" "lll login --url" "the refusal names the command that fixes it"
[ -s "$REC2" ] && fail "the tokenless request reached the server anyway: $(cat "$REC2")"
# The health endpoint is not a collection, so it still answers without a token
# — 'lll config check' is the one thing a brand-new machine can run.
out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL "$LIN" config check)
assert_contains "$out" "answers as an lll server" "config check works without a token"

for pid in $SPY_PIDS; do kill "$pid" 2>/dev/null || true; done
SPY_PIDS=""

# --- help output ---
out=$("$LIN" --help)
assert_contains "$out" "Usage:" "lll --help"
assert_contains "$out" "lll team" "lll --help mentions team"
assert_contains "$out" "lll member" "lll --help mentions member"
assert_contains "$out" "lll project" "lll --help mentions project"
assert_contains "$out" "lll label" "lll --help mentions label"
assert_contains "$out" "lll doc" "lll --help mentions doc"
assert_contains "$out" "lll config" "lll --help mentions config"
assert_contains "$out" "lll watch" "lll --help mentions watch"
assert_contains "$out" "lll board" "lll --help mentions board"
assert_contains "$out" "lll completions" "lll --help mentions completions"
out=$("$LIN" issue --help)
assert_contains "$out" "Usage:" "lll issue --help"
assert_contains "$out" "lll issue update" "issue --help mentions update"
assert_contains "$out" "lll issue close" "issue --help mentions close"
assert_contains "$out" "lll issue start" "issue --help mentions start"
assert_contains "$out" "lll issue branch-name" "issue --help mentions branch-name"
for shell in bash zsh fish; do
  assert_contains "$("$LIN" completions "$shell")" "branch-name" "$shell completes branch-name"
done
assert_contains "$out" "lll issue delete" "issue --help mentions delete"
assert_contains "$out" "lll issue comment" "issue --help mentions comment"
assert_contains "$out" "--assignee" "issue --help mentions --assignee"
assert_contains "$out" "--label" "issue --help mentions --label"
assert_contains "$out" "--project" "issue --help mentions --project"
assert_contains "$out" "--search" "issue --help mentions --search"
assert_contains "$out" "lll issue watch" "issue --help mentions watch"
assert_contains "$out" "lll issue url" "issue --help mentions url"
assert_contains "$out" "lll issue pr" "issue --help mentions pr"
assert_contains "$out" "--limit" "issue --help mentions --limit"
out=$("$LIN" board --help)
assert_contains "$out" "Usage:" "lll board --help"
assert_contains "$out" "-w" "board --help mentions -w"
out=$("$LIN" completions --help)
assert_contains "$out" "Usage:" "lll completions --help"
assert_contains "$out" "eval" "completions --help shows the eval line"
out=$("$LIN" watch --help)
assert_contains "$out" "Usage:" "lll watch --help"
assert_contains "$out" "--state" "watch --help mentions --state"
assert_contains "$out" "--json" "watch --help mentions --json"
out=$("$LIN" member --help)
assert_contains "$out" "Usage:" "lll member --help"
assert_contains "$out" "lll member create" "member --help mentions create"
out=$("$LIN" team --help)
assert_contains "$out" "Usage:" "lll team --help"
out=$("$LIN" project --help)
assert_contains "$out" "Usage:" "lll project --help"
assert_contains "$out" "lll project view" "project --help mentions view"
out=$("$LIN" label --help)
assert_contains "$out" "Usage:" "lll label --help"
assert_contains "$out" "lll label create" "label --help mentions create"
out=$("$LIN" doc --help)
assert_contains "$out" "Usage:" "lll doc --help"
assert_contains "$out" "lll doc create" "doc --help mentions create"
assert_contains "$out" "lll doc edit" "doc --help mentions edit"
assert_contains "$out" "--raw" "doc --help mentions --raw"
assert_contains "$out" "-b" "doc --help mentions -b"
out=$("$LIN" config --help)
assert_contains "$out" "Usage:" "lll config --help"
out=$("$LIN" up --help)
assert_contains "$out" "Usage:" "lll up --help"
assert_contains "$out" "--port" "up --help mentions --port"

# --- --version reports the build ---
# version() is a literal, so this asserts the VALUE, not just the shape. The
# shape was all the old assertion could check: version() ran `git describe` at
# startup and answered with the caller's repository, so the same binary said
# something different in every directory (LLL-431).
# Pinning it to lisette.toml is what catches a release that forgets to bump one
# of the two.
project_version=$(grep -m1 '^version = ' "$REPO_ROOT/lisette.toml" | cut -d'"' -f2)
[ -n "$project_version" ] || fail "no [project] version in lisette.toml"
want=$("$LIN" --version)
[ "$want" = "lll $project_version" ] ||
  fail "--version says '$want', lisette.toml says '$project_version' - bump both"

# The value must not depend on where it runs: that was the whole defect.
outside=$(cd / && "$LIN" --version)
[ "$outside" = "$want" ] ||
  fail "--version answers '$want' in the checkout but '$outside' outside it"
[ "$("$LIN" version)" = "$want" ] || fail "'lll version' disagrees with --version"
[ "$("$LIN" -v)" = "$want" ] || fail "'lll -v' disagrees with --version"

# --- error messages name the fix ---
# unknown top-level command points at --help
set +e
out=$("$LIN" frobnicate 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "unknown command: expected nonzero exit"
assert_contains "$out" "see 'lll --help'" "unknown command names the fix"

# an issue verb typed as a noun is pointed at its noun (fleet task 4: 3/30)
set +e
out=$("$LIN" comment ENG-1 "hi" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "lll comment: expected nonzero exit"
assert_contains "$out" "lll issue comment" "misplaced issue verb names its noun"

# the plural of a noun is pointed at the noun
set +e
out=$("$LIN" issues list 2>&1)
set -e
assert_contains "$out" "did you mean 'lll issue list'" "plural noun names the singular and keeps the verb (fleet replay: 7/30)"
set +e
out=$("$LIN" issue assign ENG-1 bob 2>&1)
set -e
assert_contains "$out" "lll issue claim ENG-1" "a synonym verb is pointed at the verb (fleet replay: assign, 5/30)"
out=$(env LLL_URL=$URL LLL_TEAM=ENG "$LIN" doc new --slug long-forms --title "Long forms" --kind finding --area pb --paths "src/pb" --body "every short flag has a long one")
assert_contains "$out" "Created doc long-forms" "doc new takes the long form of every flag, --paths included"
out=$("$LIN" --help)
assert_contains "$out" "'lll issue list'" "top-level help teaches a noun-verb example (fleet replay: 5/30)"
assert_contains "$out" "'lll doc view'" "top-level help teaches a second noun-verb example"

# a sub-verb where the ID goes is told the ID comes first (fleet task 4: 3/30)
set +e
out=$(LLL_URL=$URL "$LIN" issue comment add ENG-1 -b "hi" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue comment add: expected nonzero exit"
assert_contains "$out" "'lll issue comment ENG-1 \"body\"' adds one" "comment add names the form that adds"
set +e
out=$(LLL_URL=$URL "$LIN" issue comment list ENG-1 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue comment list: expected nonzero exit"
assert_contains "$out" "'lll issue comment ENG-1' lists the comments" "comment list names the listing form"
assert_contains "$out" "the sub-verbs are edit and delete" "comment list names the real sub-verbs"
set +e
out=$(LLL_URL=$URL "$LIN" issue view list 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue view list: expected nonzero exit"
assert_contains "$out" "the ID comes right after the verb" "a word where the ID goes names the position"

# aliases agents guessed at a steady rate across fleet runs (TASK-309)
out=$(LLL_URL=$URL "$LIN" issue comment ENG-6 --body "alias body")
assert_contains "$out" "Commented on ENG-6" "comment takes --body for -b"
out=$(LLL_URL=$URL "$LIN" issue comment ENG-6 -b "canonical body")
assert_contains "$out" "Commented on ENG-6" "comment keeps canonical -b"
out=$(LLL_URL=$URL "$LIN" issue comment ENG-6 --nope 2>&1 || true)
assert_contains "$out" "-b, --body" "the flag table lists every alias"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --search "Roundtrip")
assert_contains "$out" "ENG-6" "list takes --search"
out=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue new --title "Made with issue new" --priority 4)
assert_contains "$out" "Made with issue new" "issue new is create, and create takes --title"

# PB unreachable: names lll up and LLL_URL (request path and realtime path)
set +e
out=$(LLL_URL=http://127.0.0.1:1 "$LIN" issue list 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue list with PB down: expected nonzero exit"
assert_contains "$out" "cannot reach the lll server at http://127.0.0.1:1" "PB-down names the server"
assert_contains "$out" "start everything with 'lll up'" "PB-down names lll up"
assert_contains "$out" "LLL_URL" "PB-down names LLL_URL"
set +e
out=$(LLL_URL=http://127.0.0.1:1 LLL_TEAM= "$LIN" watch 2>&1)
set -e
assert_contains "$out" "start everything with 'lll up'" "watch PB-down names lll up"

# unknown team names team list / team create
set +e
out=$(LLL_URL=$URL "$LIN" team view NOPE 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "team view NOPE: expected nonzero exit"
assert_contains "$out" "no team with key 'NOPE'" "unknown team message"
assert_contains "$out" "lll team create NOPE" "unknown team names the fix"
set +e
out=$(LLL_URL=$URL LLL_TEAM=NOPE "$LIN" issue create -t x 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "create with unknown team: expected nonzero exit"
assert_contains "$out" "lll team create NOPE" "create unknown team names the fix"

# broken config file names the file and the fix
printf 'url = "unterminated\n' > "$WORK/.lll.toml"
set +e
out=$(cd "$WORK" && env -u LLL_URL HOME="$FAKEHOME" "$LLL_ABS" issue list 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "broken .lll.toml: expected nonzero exit"
assert_contains "$out" "parsing .lll.toml" "broken config names the file"
assert_contains "$out" "fix the TOML syntax" "broken config names the fix"
rm "$WORK/.lll.toml"

# --- bodies from stdin: `-d -` and `-b -` (task-37) ---
# The config section above removed .lll.toml, so pass the scope explicitly.
E="LLL_URL=$URL LLL_TEAM=ENG"
out=$(printf 'piped description' | env $E "$LIN" issue create -t "From stdin" -d -)
key=$(printf '%s' "$out" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
[ -n "$key" ] || fail "stdin create did not print a key: $out"
got=$(env $E "$LIN" issue view "$key" --json | jq -r .description)
[ "$got" = "piped description" ] || fail "-d - description: got '$got'"

# Stdin preserves the author's exact trailing newline.
out=$(echo "trailing" | env $E "$LIN" issue create -t "Stdin newline" -d -)
key2=$(printf '%s' "$out" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
env $E "$LIN" issue view "$key2" --json | python3 -c 'import json,sys; assert json.load(sys.stdin)["description"] == "trailing\n"'
printf '  first line\n\nsecond line\n' | env $E "$LIN" issue update "$key2" -d - >/dev/null
env $E "$LIN" issue view "$key2" --json | python3 -c 'import json,sys; assert json.load(sys.stdin)["description"] == "  first line\n\nsecond line\n"'

printf 'piped comment body' | env $E "$LIN" issue comment "$key" -b - >/dev/null
assert_contains "$(env $E "$LIN" issue comment "$key")" "piped comment body" "-b - reads the comment from stdin"

# a literal value still works, and only an exact "-" means stdin
env $E "$LIN" issue update "$key" --description "literal again" >/dev/null
got=$(env $E "$LIN" issue view "$key" --json | jq -r .description)
[ "$got" = "literal again" ] || fail "literal --description regressed: got '$got'"
env $E "$LIN" issue update "$key" -d --help >/dev/null
env $E "$LIN" issue view "$key" --json | python3 -c 'import json,sys; assert json.load(sys.stdin)["description"] == "--help"'
env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue comment "$key" -b --help >/dev/null
env $E "$LIN" issue view "$key" --json | python3 -c 'import json,sys; assert json.load(sys.stdin)["comments"][-1]["body"] == "--help"'
env $E "$LIN" issue update "$key" --description 'literal again' >/dev/null

# nothing piped in: refuse rather than hang
if out=$(env $E "$LIN" issue create -t "no stdin" -d - </dev/null 2>&1); then
  fail "-d - with no pipe should exit non-zero, got: $out"
fi
assert_contains "$out" "nothing is piped in" "-d - with no pipe names the fix"

# --- create --json (TASK-177): the raw record, pipe-safe and keyable ---
python3 "$REPO_ROOT"/scripts/test_create_response.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_request_timeout.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_pr_body.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_issue_table.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_issue_project.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_issue_next_filters.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_issue_next_wait.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_asks.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_evidence.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_end_of_options.py "$LLL_ABS" "$URL"
# Scripts used to parse the "Created KEY-N" sentence for the key; --json
# hands them the record itself instead — same shape as `view --json`.
out=$(env $E "$LIN" issue create -t "Create json target" --json)
case "$out" in *Created*) fail "create --json must replace the sentence, got: $out";; esac
cj_id=$(printf '%s' "$out" | jq -r .id)
cj_num=$(printf '%s' "$out" | jq -r .number)
cj_team=$(printf '%s' "$out" | jq -r .team)
[ -n "$cj_id" ] && [ "$cj_id" != "null" ] || fail "create --json: .id missing"
[ -n "$cj_num" ] && [ "$cj_num" != "null" ] || fail "create --json: .number missing"
[ -n "$cj_team" ] && [ "$cj_team" != "null" ] || fail "create --json: .team missing"
cj_key=$(printf '%s' "$out" | jq -r '.expand.team.key')-$cj_num
vid=$(env $E "$LIN" issue view "$cj_key" --json | jq -r .id)
[ "$vid" = "$cj_id" ] || fail "create --json: .id $cj_id does not match view --json id $vid"

# --- agent read path: --raw, and a pasted board URL anywhere a key goes (task-36) ---
out=$(env $E "$LIN" issue view "$key" --raw)
assert_contains "$out" "# $key: From stdin" "--raw prints a markdown heading"
assert_contains "$out" "literal again" "--raw prints the description verbatim"
# A list, not the aligned property table (task-36), but every field (LLL-835).
printf '%s' "$out" | grep -qF "Assignee:  " && fail "--raw should not print the aligned property table"
assert_contains "$out" "- **State:** " "--raw lists the state"
assert_contains "$out" "- **Assignee:** " "--raw lists the assignee"

# a pasted board URL is accepted anywhere the key is
assert_contains "$(env $E "$LIN" issue title "http://127.0.0.1:8100/issue/$key")" "From stdin" \
  "issue title accepts a pasted board URL"
[ "$(env $E "$LIN" issue id "http://127.0.0.1:8100/issue/$key/")" = "$key" ] \
  || fail "issue id should accept a URL with a trailing slash"
[ "$(env $E "$LIN" issue id "$key")" = "$key" ] || fail "a bare key must still work"

# a URL that is not an issue page is not silently misparsed
if env $E "$LIN" issue view "http://example.com/a/b/c/NOPE-9" >/dev/null 2>&1; then
  fail "a non-issue URL should not resolve"
fi

# --- claims (TASK-175): exclusive, atomic, released ---
# `issue update --assignee` is a last-write-wins PATCH: two agents both
# "win" and neither is told. `issue claim` is an INSERT into a collection
# that is UNIQUE on issue, so the database arbitrates.
CKEY=$(env $E "$LIN" issue create -t "Claimable" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
[ -n "$CKEY" ] || fail "claim fodder create did not print a key"

out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue claim "$CKEY")
assert_contains "$out" "Claimed $CKEY for bryan" "claim output"
out=$(env $E "$LIN" issue view "$CKEY")
assert_contains "$out" "Claimed:   bryan" "issue view shows the holder"
assert_contains "$out" "Assignee:  bryan" "claiming assigns the issue"
env $E "$LIN" issue view "$CKEY" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["claim"]["holder"] == "bryan"; assert d["comments"] == []'
# D3 (LLL-640): close releases the closer's claim. Closing an issue someone
# else holds is the release rule's case: refused without --force, nothing
# changes, and the hint names --force --reason.
set +e
out=$(env $E "$LIN" issue close "$CKEY" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "closing another member's claimed issue without --force: expected nonzero exit"
assert_contains "$out" "needs force" "non-holder close names force"
assert_contains "$out" "lll issue close $CKEY --force --reason" "non-holder close names the forced spelling"
env $E "$LIN" issue view "$CKEY" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["state"] != "done"; assert d["claim"]["holder"] == "bryan"'
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue close "$CKEY" --keep-claim)
assert_contains "$out" "Closed $CKEY" "holder close with --keep-claim closes"
assert_contains "$out" "Claim kept by bryan" "--keep-claim keeps the holder's claim"
env $E "$LIN" issue view "$CKEY" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["state"] == "done"; assert d["claim"]["holder"] == "bryan"'
CK2=$(env $E "$LIN" issue create -t "Close releases" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
# LLL-910: an agent label on a person's token is refused unless the person
# allowed agents on a saved login; bryan's stands in for 'lll login --allow-agents'.
BRYAN_HOME="$DATA_DIR/bryan-allowed"
mkdir -p "$BRYAN_HOME/lll"
printf 'url = "%s"\ntoken = "%s"\nagents = "allow"\n' "$URL" "$BRYAN_TOK" > "$BRYAN_HOME/lll/lll.toml"
chmod 600 "$BRYAN_HOME/lll/lll.toml"
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue claim "$CK2" --agent wt-a 2>&1) \
  && fail "an agent label on bryan's LLL_TOKEN should be refused"
assert_contains "$out" "lll bot create bot-wt-a" "the label refusal names the one-step bot setup"
env -u LLL_TOKEN $E LLL_CONFIG_HOME="$BRYAN_HOME" LLL_ME=bryan "$LIN" issue claim "$CK2" --agent wt-a >/dev/null
out=$(env -u LLL_TOKEN $E LLL_CONFIG_HOME="$BRYAN_HOME" LLL_ME=bryan "$LIN" issue close "$CK2" --agent wt-a)
assert_contains "$out" "Released bryan (agent wt-a)'s claim; assignee unchanged." "holder close releases the claim"
env $E "$LIN" issue view "$CK2" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["state"] == "done"; assert d["claim"] is None; assert d["expand"]["assignee"]["name"] == "bryan"; assert d["comments"] == []'
# The finish rule (fleet case 07): update --state done|cancelled by the
# holder releases like close and keeps the assignee; --keep-claim keeps it;
# a non-holder's move leaves the claim alone; release on a finished issue
# names both repairs.
CK3=$(env $E "$LIN" issue create -t "Update finishes" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue claim "$CK3" >/dev/null
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue update "$CK3" --state done)
assert_contains "$out" "Updated $CK3: state=done; released bryan's claim; assignee unchanged" "update --state done releases the holder's claim"
env $E "$LIN" issue view "$CK3" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["claim"] is None; assert d["assignee_name"] == "bryan"'
env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue update "$CK3" --state todo >/dev/null
env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue claim "$CK3" >/dev/null
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue update "$CK3" --state cancelled --keep-claim)
assert_contains "$out" "state=cancelled; kept your claim" "--keep-claim keeps it on update"
env $E "$LIN" issue view "$CK3" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["claim"]["holder"] == "bryan"'
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue release "$CK3")
assert_contains "$out" "cleared assignee; re-assign with 'lll issue update $CK3 --assignee NAME'" "release on a finished issue names the repair"
env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue update "$CK3" --state todo >/dev/null
env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue claim "$CK3" >/dev/null
out=$(env $E LLL_TOKEN="$CAROL_TOK" LLL_ME=carol "$LIN" issue update "$CK3" --state done)
assert_contains "$out" "bryan still holds the claim" "a non-holder's update to done names the kept claim"
env $E "$LIN" issue view "$CK3" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["state"] == "done"; assert d["claim"]["holder"] == "bryan"'
set +e
out=$(env $E "$LIN" issue update "$CK3" --title x --keep-claim 2>&1)
rc=$?
set -e
[ "$rc" -eq 2 ] || fail "--keep-claim without a finishing --state: expected exit 2, got $rc: $out"
env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue comment "$CKEY" -b 'handoff for carol' >/dev/null
env $E LLL_TOKEN="$CAROL_TOK" LLL_ME=carol "$LIN" issue comment "$CKEY" -b 'acknowledged' >/dev/null
env $E "$LIN" issue view "$CKEY" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert [(c["body"],c["expand"]["author"]["name"]) for c in d["comments"]] == [("handoff for carol","bryan"),("acknowledged","carol")]'

# AC#1: a held issue refuses the second claim and changes nothing.
set +e
out=$(env $E LLL_TOKEN="$CAROL_TOK" LLL_ME=carol "$LIN" issue claim "$CKEY" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "claiming a held issue: expected nonzero exit"
assert_contains "$out" "already claimed by bryan" "refusal names the holder"
assert_contains "$out" "lll issue release $CKEY" "refusal names the fix"
assert_contains "$out" "lll issue release $CKEY --force" "a non-holder's fix is --force (LLL-512)"

# the holder claiming again is success, not a conflict (fleet replay, task 9:
# a claim survived --assignee none and every re-claim by its holder was refused)
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue claim "$CKEY")
assert_contains "$out" "Claimed $CKEY for bryan (already yours" "re-claim by the holder succeeds and says so"
got=$(env $E "$LIN" issue view "$CKEY" --json | jq -r '.expand.assignee.name')
[ "$got" = "bryan" ] || fail "re-claim: assignee should be bryan, got '$got'"
# LLL-516: clearing the assignee releases the claim, so a non-holder is
# refused without --force, exactly as 'issue release' refuses it (LLL-512).
# Before, this exact command released bryan's hold silently.
set +e
out=$(env $E "$LIN" issue update "$CKEY" --assignee none 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "a non-holder clearing the assignee of a claim: expected nonzero exit"
assert_contains "$out" "held by bryan" "the clear refusal names the holder"
assert_contains "$out" "lll issue update $CKEY --assignee none --force" "the clear refusal names --force"
out=$(env $E "$LIN" issue view "$CKEY")
assert_contains "$out" "Claimed:   bryan" "a refused clear leaves the holder alone"
assert_contains "$out" "Assignee:  bryan" "a refused clear leaves the assignee alone"
# --assignee none under a claim releases the claim too: held-but-unassigned
# is not a state (fleet replay, task 9). The holder clears freely.
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue update "$CKEY" --assignee none)
assert_contains "$out" "released bryan's claim" "clearing the assignee under a claim releases it and says so"
assert_not_contains "$out" "forced" "the holder's own clear is not forced"
assert_contains "$out" "assignee=none" "update names what it set (TASK-320)"
out=$(env $E "$LIN" issue view "$CKEY")
assert_contains "$out" "Claimed:" "issue view shows the claim line"
assert_not_contains "$out" "Claimed:   bryan" "the claim is gone with the assignee"
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue claim "$CKEY")
assert_contains "$out" "Claimed $CKEY for bryan" "and it can be claimed afresh"

# --- --if-unchanged-since, description replace/append (LLL-391) ---
stamp=$(env $E "$LIN" issue view "$CKEY" --json | jq -r '.updated')
[ -n "$stamp" ] || fail "issue view --json carries no updated stamp"
out=$(env $E "$LIN" issue update "$CKEY" --priority 3 --if-unchanged-since "$stamp")
assert_contains "$out" "priority=medium" "an edit with the current stamp lands"
set +e
out=$(env $E "$LIN" issue update "$CKEY" --priority 4 --if-unchanged-since "$stamp" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "an edit with a stale stamp should be refused"
assert_contains "$out" "changed since $stamp" "the refusal names the stale stamp"
assert_contains "$out" "retry with the current stamp: lll issue update $CKEY --priority 4 --if-unchanged-since" "and the retry, with the current stamp"
[ "$(env $E "$LIN" issue view "$CKEY" --json | jq -r '.priority')" = 3 ] || fail "the refused edit must not land"
env $E python3 - "$LIN" "$CKEY" <<'PY'
import json
import subprocess
import sys

binary, key = sys.argv[1:]

def run(*args, code=0):
    result = subprocess.run([binary, *args], text=True, capture_output=True)
    # None: any refusal; usage errors exit 2, others 1 (LLL-645).
    ok = result.returncode != 0 if code is None else result.returncode == code
    assert ok, (args, result.returncode, result.stdout, result.stderr)
    return result

def record():
    return json.loads(run("issue", "view", key, "--json").stdout)

def update(*args, code=0):
    return run("issue", "update", key, *args, code=code)

def reset(text):
    update("-d", text)

def refuse(args, message):
    before = record()
    result = update(*args, "--title", "must not land", code=None)
    assert message in result.stderr, result.stderr
    assert record() == before, (args, before, record())
    return result

reset("café start")
result = update("--description-replace", "café=日本=x", "--description-append", "tail")
assert "description (replaced, appended)" in result.stdout, result.stdout
assert result.stderr == "", result.stderr
assert record()["description"] == "日本=x start\ntail"

reset("a")
update("--description-replace=a=b=c")
assert record()["description"] == "b=c"
reset("remove me")
update("--description-replace", "remove =")
assert record()["description"] == "me"

reset("a a")
refuse(["--description-replace", "a=b"], "--description-replace matched 2 times")
refuse(["--description-replace", "missing=b"], "--description-replace matched 0 times")
for args, message in [
    (["--description-replace", "missing-equals"], "requires old=new"),
    (["--description-replace", "a=b", "--description-replace", "b=c"], "may only be given once"),
    (["-d", "whole", "--description-replace", "a=b"], "-b replaces the whole description"),
    (["-d", "whole", "--description-append", "tail"], "-b replaces the whole description"),
]:
    refuse(args, message)

# The old pair was removed at 1.0 (LLL-644); each half names the replacement.
for flag in ["--description-replace-old", "--description-replace-new"]:
    refuse([flag, "a"], f"unknown flag: '{flag}'; did you mean '--description-replace old=new'?")

reset("before")
result = update("--description-replace", "before=after")
assert "description (replaced)" in result.stdout, result.stdout
assert record()["description"] == "after"
result = update("--description-append", "tail")
assert "description (appended)" in result.stdout, result.stdout
assert record()["description"] == "after\ntail"

reset("")
update("--description-replace", "=inserted")
assert record()["description"] == "inserted"
reset("x")
refuse(["--description-replace", "=inserted"], "--description-replace matched 2 times")

for args in [("issue", "update", "--help"), ("issue", "--help"), ("completions", "bash")]:
    text = run(*args).stdout
    assert "--description-replace" in text, args
    assert "--description-replace-old" not in text, args
    assert "--description-replace-new" not in text, args
print("Description replacement: Unicode, first equals, append, empty values, unchanged refusals and the removed legacy pair passed")
PY

# --- If-Unmodified-Since is enforced by the server (LLL-399) ---
# LLL-391's check was read-then-write on the client, so a write landing
# inside the round trip still clobbered. The precondition now rides the PATCH
# and holds at the write: a stamp that never matched is refused with 412 even
# though this request did no read first, and the refusal carries the current
# stamp to retry with.
iid=$(env $E "$LIN" issue view "$CKEY" --json | jq -r '.id')
pre412=$(curl -s -X PATCH -H "$AUTH_HDR" -H "Content-Type: application/json" \
  -H "If-Unmodified-Since: 2000-01-01 00:00:00.000Z" \
  -d '{"title":"clobbered"}' "$URL/api/collections/issues/records/$iid")
assert_contains "$pre412" '"status":412' "a server-side precondition answers 412"
assert_contains "$pre412" "record changed since 2000-01-01 00:00:00.000Z" "the refusal names the stamp that was passed"
# --json prints RFC3339; the server's header and message use the stored space form.
now=$(env $E "$LIN" issue view "$CKEY" --json | jq -r '.updated' | tr T ' ')
assert_contains "$pre412" "$now" "and the current stamp to retry with"
[ "$(env $E "$LIN" issue view "$CKEY" --json | jq -r '.title')" != "clobbered" ] || fail "a 412 precondition patch must not land"
cur=$(curl -s -X PATCH -H "$AUTH_HDR" -H "Content-Type: application/json" \
  -H "If-Unmodified-Since: $now" \
  -d '{"description":"server-side precondition verified"}' "$URL/api/collections/issues/records/$iid")
assert_contains "$(env $E "$LIN" issue view "$CKEY" --raw)" "server-side precondition verified" "the current stamp writes"
env $E "$LIN" issue view "$CKEY" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["claim"]["holder"] == "bryan"; note=d["comments"][-1]; assert note["author_kind"] == "system" and note["server_record"]; assert "edited this claimed issue (description)" in note["body"]'

# --assignee on a claimed issue is refused and names the holder (LLL-184);
# assigning the holder to themselves is a no-op.
set +e
out=$(env $E "$LIN" issue update "$CKEY" --assignee carol 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "--assignee over a claim: expected nonzero exit"
assert_contains "$out" "is claimed by bryan" "the refusal names the holder"
assert_contains "$out" "lll issue release $CKEY" "and the release"
out=$(env $E "$LIN" issue update "$CKEY" --assignee bryan)
assert_contains "$out" "assignee=bryan" "assigning the holder to themselves is allowed"
got=$(env $E "$LIN" issue view "$CKEY" --json | jq -r '.expand.assignee.name')
[ "$got" = "bryan" ] || fail "claim survives --assignee to the holder: got '$got'"
out=$(env $E "$LIN" issue view "$CKEY")
assert_contains "$out" "Assignee:  bryan" "a refused claim leaves the assignee alone"
assert_contains "$out" "Claimed:   bryan" "a refused claim leaves the holder alone"

# The rule used to be "held is held, including by you: re-claiming is not
# a silent no-op". The fleet replay found the cost: a claim outlives
# --assignee none, and 18 of 30 agents were refused their own issue. The
# re-claim is not silent - it says "already yours" - and it re-sets the
# assignee, which is what claiming again is for. Pinned above.

# LLL-512: only the holder releases without --force, and the refusal says so.
set +e
out=$(env $E "$LIN" issue release "$CKEY" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "a non-holder release without --force: expected nonzero exit"
assert_contains "$out" "held by bryan" "the refusal names the holder"
assert_contains "$out" "lll issue release $CKEY --force" "the refusal names --force"

# AC#3: release gives it back, and the next claim succeeds.
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue release "$CKEY")
assert_contains "$out" "Released $CKEY (was bryan's)" "release output"
assert_contains "$out" "cleared assignee" "release reports assignment removal"
out=$(env $E "$LIN" issue view "$CKEY")
assert_contains "$out" "Claimed:   none" "release removes the hold, and view says so"
assert_contains "$out" "Assignee:  none" "release clears the assignee the claim set"
out=$(env $E LLL_TOKEN="$CAROL_TOK" LLL_ME=carol "$LIN" issue claim "$CKEY")
assert_contains "$out" "Claimed $CKEY for carol" "a released issue can be claimed again"

# A forced release of carol's claim goes through and comments with the reason.
out=$(env $E "$LIN" issue release --confirm-admin "$CKEY" --force -b "carol is on leave")
assert_contains "$out" "Released $CKEY (was carol's)" "forced release output"
assert_contains "$out" "forced, and commented on the issue" "forced release says it commented"
out=$(env $E "$LIN" issue view "$CKEY")
assert_contains "$out" "e2e-agent force-released carol's claim." "the comment names both members"
assert_contains "$out" "Reason: carol is on leave" "the comment carries the reason"

# Releasing what nobody holds is an error, not a no-op.
set +e
out=$(env $E "$LIN" issue release "$CKEY" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "releasing an unclaimed issue: expected nonzero exit"
assert_contains "$out" "$CKEY is not claimed" "double release names the state"
# The newer claim protection refuses reassignment until release (covered above).
env $E "$LIN" issue view "$CKEY" --json | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["claim"] is None; notes=d["comments"]; assert len([c for c in notes if c.get("author_kind") != "system"]) == 3; assert all(c["server_record"] for c in notes if c.get("author_kind") == "system")'

# Full issue JSON must not silently stop at the first 200 comments.
env $E python3 - "$LLL_ABS" "$CKEY" <<'PY'
import json, os, subprocess, sys, urllib.request
binary, key = sys.argv[1:]
def view():
    return json.loads(subprocess.check_output([binary, 'issue', 'view', key, '--json']))
issue = view()
before = {c["id"] for c in issue["comments"]}
for i in range(199):
    payload = json.dumps({'issue': issue['id'], 'body': f'pagination {i}'}).encode()
    request = urllib.request.Request(os.environ['LLL_URL'] + '/api/collections/comments/records', data=payload,
        headers={'Authorization': 'Bearer ' + os.environ['LLL_TOKEN'], 'Content-Type': 'application/json'})
    with urllib.request.urlopen(request) as response:
        assert response.status == 200
comments = view()['comments']
assert len(comments) == len(before) + 199 and len(comments) > 200
assert len({c['id'] for c in comments}) == len(comments)
assert before <= {c['id'] for c in comments}
assert [(c['created'], c['id']) for c in comments] == sorted((c['created'], c['id']) for c in comments)
assert {c['body'] for c in comments} >= {f'pagination {i}' for i in range(199)}
PY

# A superuser has no member to claim as: refuse and name the fix. $WORK has
# no .lll.toml and $FAKEHOME no user config, and the token
# is the superuser's, which names nobody (a member token would name you,
# TASK-317).
# The earlier mid-suite restart upserted the superuser and retired its token.
SU_TOK=$(pb_superuser_token "$URL") || fail "fresh superuser token for the claim refusal"
set +e
out=$(cd "$WORK" && env LLL_URL=$URL LLL_TOKEN="$SU_TOK" HOME="$FAKEHOME" "$LLL_ABS" issue claim "$CKEY" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "claim without 'me': expected nonzero exit"
assert_contains "$out" "member token" "superuser claim names the required credential"

# AC#2, at the REST layer: fire N creates at one issue at once and count the
# survivors. This is the atomicity claim itself — the unique index, with no
# lll process in the way to serialise anything. Direct collection inserts are
# superuser fixtures (LLL-515); member concurrency goes through /claim below.
RKEY=$(env $E "$LIN" issue create -t "Race target" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
RID=$(env $E "$LIN" issue view "$RKEY" --json | jq -r .id)
MID=$(curl -sf -H "$AUTH_HDR" "$URL/api/collections/members/records?perPage=1" | jq -r '.items[0].id')
RACE="$DATA_DIR/race"
mkdir -p "$RACE"
# Wait on these pids by name, never bare `wait`: the suite's own `lll up`
# is a background job of this shell and would never return.
race_pids=""
for i in $(seq 1 16); do
  (curl -s -o /dev/null -w '%{http_code}\n' -X POST "$URL/api/collections/claims/records" \
     -H "Authorization: Bearer $SU_TOK" \
     -H 'Content-Type: application/json' \
     -d "{\"issue\":\"$RID\",\"member\":\"$MID\"}" > "$RACE/$i.code") &
  race_pids="$race_pids $!"
done
wait $race_pids || true
won=$(cat "$RACE"/*.code | grep -c '^2' || true)
[ "$won" = 1 ] || fail "16 concurrent claim inserts: expected exactly 1 to succeed, got $won
$(cat "$RACE"/*.code | sort | uniq -c)"
rows=$(curl -sf -H "$AUTH_HDR" "$URL/api/collections/claims/records?perPage=200" | \
  jq --arg id "$RID" '[.items[] | select(.issue==$id)] | length')
[ "$rows" = 1 ] || fail "after the race the issue should hold exactly 1 claim row, got $rows"

WON_ID=$(curl -sf -H "$AUTH_HDR" "$URL/api/collections/claims/records?perPage=200" | \
  jq -r --arg id "$RID" '[.items[] | select(.issue==$id)][0].id')
# The winning row is not editable, or a loser has a second door: PATCH the
# holder's `member` to itself, which an index on `issue` alone would allow.
# With the rules on, this is a MEMBER token and claims.updateRule is still
# null (superuser only, TASK-175): the refusal is exactly 403.
code=$(curl -s -o /dev/null -w '%{http_code}' -X PATCH \
  "$URL/api/collections/claims/records/$WON_ID" \
  -H 'Content-Type: application/json' -H "$AUTH_HDR" -d "{\"member\":\"$MID\"}")
[ "$code" = 403 ] || fail "PATCH on a claim should be superuser-only (updateRule null), got $code"

# AC#2, through the CLI: three real `lll issue claim` processes, one issue.
CRKEY=$(env $E "$LIN" issue create -t "CLI race target" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
CRACE="$DATA_DIR/clirace"
mkdir -p "$CRACE"
cli_pids=""
for m in bryan carol alice; do
  # set +e inside: two of these three MUST fail, and errexit is inherited by
  # a subshell — without it the losers die before recording their status.
  (set +e
   env $E LLL_TOKEN="$(tok_for "$m")" LLL_ME="$m" "$LIN" issue claim "$CRKEY" > "$CRACE/$m.out" 2>&1
   echo $? > "$CRACE/$m.rc") &
  cli_pids="$cli_pids $!"
done
wait $cli_pids || true
wins=$(cat "$CRACE"/*.rc | grep -c '^0$' || true)
[ "$wins" = 1 ] || fail "3 concurrent 'lll issue claim': expected exactly 1 winner, got $wins
$(head -100 "$CRACE"/*.out)"
losers=$(cat "$CRACE"/*.out | grep -c 'already claimed by' || true)
[ "$losers" = 2 ] || fail "the 2 losers should each be told who holds it, got $losers"

out=$("$LIN" issue --help)
assert_contains "$out" "lll issue claim" "issue --help mentions claim"
assert_contains "$out" "lll issue release" "issue --help mentions release"
assert_contains "$("$LIN" completions bash)" "claim" "bash completions offer claim"

# --- TASK-205: the work-site slot (branch/host/path stamped by start) --------
# `issue start --branch` records WHERE the work happens: branch, host, worktree root.
# The slot holds the current site only — a start from a second site replaces
# it and leaves an auto-comment trail — and nothing ever clears it; a site
# that is no longer being worked (state done/cancelled or claim gone) renders
# as "(last seen)". LLL_WORK_HOST is the test seam faking a second machine.
WKEY=$(env $E "$LIN" issue create -t "Work site fodder" | sed -n 's/^Created \([A-Z]*-[0-9]*\).*/\1/p')
[ -n "$WKEY" ] || fail "work-site fodder create did not print a key"

WREPO_A="$DATA_DIR/wsite_a"
git init -q -b main "$WREPO_A"
git -C "$WREPO_A" -c user.name=e2e -c user.email=e2e@example.com \
  commit -q --allow-empty -m init
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue claim "$WKEY")
out=$(cd "$WREPO_A" && env $E LLL_WORK_HOST=site-a "$LLL_ABS" issue start --branch "$WKEY")
WBRANCH=$(git -C "$WREPO_A" branch --show-current)
WROOT_A=$(cd "$WREPO_A" && git rev-parse --show-toplevel)

# start-then-view round trip: the slot renders under the claim holder, fresh
out=$(env $E "$LIN" issue view "$WKEY")
assert_contains "$out" "Work:      $WBRANCH @ site-a:$WROOT_A" "start records the work site"
assert_not_contains "$out" "last seen" "a claimed in-progress site is not dimmed"
got=$(env $E "$LIN" issue view "$WKEY" --json | jq -r '"\(.work_branch)|\(.work_host)|\(.work_path)"')
[ "$got" = "$WBRANCH|site-a|$WROOT_A" ] || fail "work fields in --json: got '$got'"

# a same-site restart is silent: the slot stands, no auto-comment
out=$(cd "$WREPO_A" && env $E LLL_WORK_HOST=site-a "$LLL_ABS" issue start --branch "$WKEY")
out=$(env $E "$LIN" issue view "$WKEY")
assert_contains "$out" "Work:      $WBRANCH @ site-a" "the same site still holds the slot"
assert_not_contains "$out" "work moved" "same-site restart leaves no comment"

# a start from a second site replaces the slot and records the displaced one
WREPO_B="$DATA_DIR/wsite_b"
git init -q -b main "$WREPO_B"
git -C "$WREPO_B" -c user.name=e2e -c user.email=e2e@example.com \
  commit -q --allow-empty -m init
out=$(cd "$WREPO_B" && env $E LLL_WORK_HOST=site-b "$LLL_ABS" issue start --branch "$WKEY")
WROOT_B=$(cd "$WREPO_B" && git rev-parse --show-toplevel)
out=$(env $E "$LIN" issue view "$WKEY")
assert_contains "$out" "Work:      $WBRANCH @ site-b:$WROOT_B" "a second site replaces the slot"
# scoped to the Work line: the displaced site legitimately survives in the
# auto-comment trail below it
work_line=$(printf '%s' "$out" | grep '^Work:')
assert_contains "$work_line" "site-b:" "the Work line names the new site"
assert_not_contains "$work_line" "site-a:" "the old site left the slot"
assert_contains "$out" \
  "work moved: $WBRANCH @ site-a:$WROOT_A -> $WBRANCH @ site-b:$WROOT_B" \
  "displacement leaves the auto-comment trail"

# close clears nothing; the site renders as history. The holder keeps its
# claim (--keep-claim, D3) so the reopen below is still claimed.
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue close "$WKEY" --keep-claim)
out=$(env $E "$LIN" issue view "$WKEY")
assert_contains "$out" "Work:      $WBRANCH @ site-b:$WROOT_B (last seen)" \
  "a done issue keeps the slot, dimmed to last seen"

# releasing the claim dims it too, even while in-progress
out=$(env $E "$LIN" issue update "$WKEY" --state in-progress)
out=$(env $E "$LIN" issue view "$WKEY")
assert_contains "$out" "Work:      $WBRANCH @ site-b" "reopened: the slot stands"
assert_not_contains "$out" "last seen" "reopened and still claimed: fresh again"
out=$(env $E LLL_TOKEN="$BRYAN_TOK" LLL_ME=bryan "$LIN" issue release "$WKEY")
out=$(env $E "$LIN" issue view "$WKEY")
assert_contains "$out" "Work:      $WBRANCH @ site-b:$WROOT_B (last seen)" \
  "a released claim renders the site as last seen"

# --- task-183: login / logout / token create ---------------------------------
# The human and agent entry points for auth. e2e-agent's password is set the
# superuser way (the same PATCH lib.sh's pb_member_token does on reuse), then
# the CLI's own auth-with-password round trip stores a token in the HOME
# config — and nothing else ever prints it.
SU_TOKEN=$(pb_superuser_token "$URL") || fail "bootstrapping the superuser token"
AGENT_ID=$(curl -sf -G "$URL/api/collections/members/records" \
  --data-urlencode "filter=(name='e2e-agent')" -H "Authorization: Bearer $SU_TOKEN" \
  | jq -r '(.items[0] // {}).id // ""')
[ -n "$AGENT_ID" ] && [ "$AGENT_ID" != "null" ] || fail "finding e2e-agent for task-183"
LOGIN_PASS="e2e-login-pass-456"
curl -sf -X PATCH "$URL/api/collections/members/records/$AGENT_ID" \
  -H 'Content-Type: application/json' -H "Authorization: Bearer $SU_TOKEN" \
  -d "{\"password\":\"$LOGIN_PASS\",\"passwordConfirm\":\"$LOGIN_PASS\"}" >/dev/null \
  || fail "setting e2e-agent's password as the superuser"

# AC#1: login stores a token in the home config and prints who you are and
# which file — never the token itself.
login_out=$(printf '%s\n' "$LOGIN_PASS" | env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL "$LIN" login --url "$URL" -e e2e-agent@lll.test) \
  || fail "lll login exited nonzero: $login_out"
assert_contains "$login_out" "logged in as e2e-agent" "login says who you are"
assert_contains "$login_out" "token saved to" "login names the file the token landed in"
assert_contains "$login_out" "$E2E_HOME" "the file login names is the home config"
HOME_TOK=$(sed -n 's/^token = "\(.*\)"$/\1/p' "$E2E_HOME/.config/lll/lll.toml")
[ -n "$HOME_TOK" ] || fail "login stored no token in the home config"
assert_not_contains "$login_out" "$HOME_TOK" "login output never echoes the token"
if [ -f "$REPO_ROOT/.lll.toml" ]; then
  repo_toml=$(cat "$REPO_ROOT/.lll.toml")
  assert_contains "$repo_toml" "team" "the repo's .lll.toml names a team"
  assert_not_contains "$repo_toml" "$HOME_TOK" "the repo's .lll.toml holds no token"
fi

# AC#3: config --list shows where the token came from, never its value — and
# the saved token still authenticates through the TASK-179 plumbing.
list_out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL "$LIN" config --list)
assert_contains "$list_out" "token=••••" "config --list redacts the token"
assert_not_contains "$list_out" "$HOME_TOK" "config --list never prints the token"
out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL "$LIN" member list)
assert_contains "$out" "e2e-agent" "the home-config token authenticates a member list"

# TASK-242 AC: --password is a flag, not only a prompt. Agents and CI machines
# have no terminal to type into, and piping stdin was the undocumented answer.
out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL "$LIN" login --url "$URL" \
  -e e2e-agent@lll.test --password "$LOGIN_PASS") \
  || fail "login --password exited nonzero: $out"
assert_contains "$out" "logged in as e2e-agent" "login takes the password as a flag"
# It also says what is still missing here. This directory has no team.
assert_contains "$out" "lll attach" "login names the next step"

# TASK-242 AC: whoami answers the question config --list cannot — which member
# this token belongs to, confirmed against the server.
out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL "$LIN" whoami) \
  || fail "lll whoami exited nonzero: $out"
assert_contains "$out" "e2e-agent@lll.test" "whoami names the member's email"
assert_contains "$out" "$URL" "whoami names the server"
# LLL-466: the subject of an administrator token belongs to _superusers,
# so whoami must validate it there rather than report a missing member.
WHOAMI_ADMIN=$(pb_superuser_token "$URL") || fail "minting whoami administrator token"
out=$(LLL_TOKEN="$WHOAMI_ADMIN" LLL_URL=$URL "$LIN" whoami) || fail "whoami refused a valid administrator token: $out"
assert_contains "$out" "superuser <admin@local.dev>" "whoami identifies administrator authentication"
assert_contains "$out" "token   env:LLL_TOKEN" "administrator whoami names the token source"
assert_contains "$out" "lll bot create bot-NAME" "administrator whoami names the bot bootstrap command"
assert_contains "$out" "$URL" "administrator whoami names the server"
out=$(env -u LLL_TOKEN -u LLL_URL HOME="$DATA_DIR/nowhere" "$LIN" whoami 2>&1) \
  && fail "whoami without a token should fail"
assert_contains "$out" "not logged in" "whoami with no token says so"

# TASK-242 AC: --create provisions the member and logs into it in one command,
# gated on the superuser credentials used to start the server. This is the fresh-server
# dead end every usability run hit: 'Failed to authenticate' for an account
# that had never existed, with nothing naming the command that makes one.
CREATE_HOME="$DATA_DIR/createhome"
mkdir -p "$CREATE_HOME"
out=$(env -u LLL_TOKEN HOME="$CREATE_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" login --url "$URL" -e newcomer@lll.test --password newcomer-pass-789 --create) \
  || fail "login --create exited nonzero: $out"
assert_contains "$out" "created member newcomer" "--create says it made the account"
assert_contains "$out" "logged in as newcomer" "--create logs into what it made"
# The account is real: a second login without --create authenticates it.
out=$(env -u LLL_TOKEN HOME="$CREATE_HOME" LLL_URL=$URL "$LIN" login --url "$URL" \
  -e newcomer@lll.test --password newcomer-pass-789) \
  || fail "the --create account does not log in again: $out"
# And --create on a name that exists refuses rather than clobbering.
out=$(env -u LLL_TOKEN HOME="$CREATE_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" login --url "$URL" -e newcomer@lll.test --password another-pass-987 --create 2>&1) \
  && fail "--create on an existing member should refuse"
assert_contains "$out" "already exists" "--create refuses an existing member"

# TASK-242 follow-up: --create must refuse the ADMIN's own email. A
# dumber-model run logged in with it, hit "no member with that email", added
# --create as the message suggested, and minted a member shadowing the
# superuser identity with whatever password it typed.
out=$(env -u LLL_TOKEN HOME="$CREATE_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" login --url "$URL" -e admin@local.dev --password whatever-123 --create 2>&1) \
  && fail "--create with the admin email should refuse"
assert_contains "$out" "admin identity, not a member" "--create refuses the admin's email"

# Too short is one sentence, not PocketBase's raw validation blob.
out=$(env -u LLL_TOKEN HOME="$CREATE_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" login --url "$URL" -e shorty@lll.test --password short --create 2>&1) \
  && fail "--create with a short password should refuse"
assert_contains "$out" "at least 8 characters" "--create checks the password length"
assert_not_contains "$out" "validation_min_text_constraint" "no raw PocketBase blob"

# With no terminal to prompt at, every missing credential is named at once.
out=$(env -u LLL_TOKEN HOME="$CREATE_HOME" LLL_URL=$URL "$LIN" login --url "$URL" </dev/null 2>&1) \
  && fail "login with nothing on a closed stdin should refuse"
assert_contains "$out" "no terminal to prompt at" "login names both missing credentials at once"

# TASK-242 AC: the 400 that told nobody anything now names both causes and the
# command for each. PocketBase answers the same 400 for a missing account and
# a wrong password, so both branches are printed.
out=$(env -u LLL_TOKEN HOME="$CREATE_HOME" LLL_URL=$URL "$LIN" login --url "$URL" \
  -e nobody@lll.test --password whatever 2>&1) \
  && fail "login as a nonexistent member should fail"
assert_contains "$out" "no member with email nobody@lll.test" "login names the identity it tried"
assert_contains "$out" "--create" "the login failure names --create"
assert_contains "$out" "set-password" "the login failure names the password reset"

# Logout clears exactly the token; the board endpoint stays.
env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL "$LIN" logout > "$DATA_DIR/logout.out" \
  || fail "lll logout exited nonzero"
assert_contains "$(cat "$DATA_DIR/logout.out")" "token cleared from" "logout output"
grep -q '^token = ' "$E2E_HOME/.config/lll/lll.toml" \
  && fail "logout left the token line in the home config"
grep -q '^web_url = ' "$E2E_HOME/.config/lll/lll.toml" \
  || fail "logout removed the board endpoint"
out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL "$LIN" logout)
assert_contains "$out" "nothing to clear" "a second logout is a no-op, not an error"

# AC#2: token create mints a static agent token, printed exactly once, that
# really authenticates.
create_out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" token create --confirm-admin e2e-agent --duration 3600) \
  || fail "token create exited nonzero: $create_out"
MINT_TOK=$(printf '%s\n' "$create_out" | sed -n 's/^LLL_TOKEN=//p')
[ -n "$MINT_TOK" ] || fail "token create printed no LLL_TOKEN line: $create_out"
[ "$(printf '%s\n' "$create_out" | grep -oF "$MINT_TOK" | wc -l | tr -d ' ')" = 1 ] \
  || fail "token create printed the token more than once"
assert_contains "$create_out" "one-time agent token for e2e-agent" "token create says who it minted for"
out=$(LLL_TOKEN="$MINT_TOK" HOME="$E2E_HOME" LLL_URL=$URL "$LIN" member list)
assert_contains "$out" "e2e-agent" "the minted token authenticates a GET"

# --- lll bot NAME: member + token in one command (LLL-392) ---
bot_out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" bot bot-e2e --team ENG --duration 3600) || fail "lll bot exited nonzero: $bot_out"
assert_contains "$bot_out" "created bot member bot-e2e" "bot creates a bot-kind member when missing"
assert_contains "$bot_out" "re-mint with 'lll bot rotate bot-e2e'" "the bot expiry line names bot rotate (LLL-625)"
# LLL-546: the token arrives inside the design's agent prompt, once.
assert_contains "$bot_out" "true 'You are joining lll team ENG at $URL.'" "the bot prompt names the team and server"
assert_contains "$bot_out" "export LLL_URL=$URL" "the bot prompt exports the server"
assert_contains "$bot_out" "lll attach --key ENG" "the bot prompt attaches the team"
assert_contains "$bot_out" "lll skill get software-factory" "the bot prompt points at the workflow"
BOT_TOK=$(printf '%s\n' "$bot_out" | sed -n 's/^export LLL_TOKEN=//p')
[ -n "$BOT_TOK" ] || fail "lll bot printed no export LLL_TOKEN line: $bot_out"
[ "$(printf '%s\n' "$bot_out" | grep -oF "$BOT_TOK" | wc -l | tr -d ' ')" = 1 ] \
  || fail "lll bot printed the token more than once"
out=$(LLL_TOKEN="$BOT_TOK" HOME="$E2E_HOME" LLL_URL=$URL "$LIN" whoami)
assert_contains "$out" "bot-e2e <" "the bot's token is the bot's"
# D7 (LLL-646): create refuses an existing bot and leaves its token working;
# rotation is only 'lll bot rotate'.
out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" bot create bot-e2e --team ENG 2>&1) && fail "lll bot create rotated an existing bot: $out"
assert_contains "$out" "bot bot-e2e already exists" "create refuses an existing bot"
assert_contains "$out" "lll bot rotate bot-e2e" "the refusal names bot rotate"
out=$(LLL_TOKEN="$BOT_TOK" HOME="$E2E_HOME" LLL_URL=$URL "$LIN" whoami)
assert_contains "$out" "bot-e2e <" "a refused create does not rotate the token"
# --env prints the two export lines and nothing else, on either stream: the
# 1.0 fleet captured 2>&1, and a status line there broke `source`. So this
# captures 2>&1 and sources it.
bot_out=$(env -u LLL_TOKEN -u LLL_TEAM HOME="$E2E_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" bot rotate --confirm-admin bot-e2e --env --duration 3600 2>&1) || fail "lll bot rotate --env exited nonzero"
[ "$(printf '%s\n' "$bot_out" | wc -l | tr -d ' ')" = 2 ] || fail "lll bot --env printed more than the export lines: $bot_out"
printf '%s\n' "$bot_out" > "$DATA_DIR/bot.env"
BOT_TOK=$( (set -e; . "$DATA_DIR/bot.env"; printf '%s' "$LLL_TOKEN") ) || fail "the 2>&1 capture of bot --env does not source"
[ -n "$BOT_TOK" ] || fail "sourcing bot --env set no LLL_TOKEN"
out=$(LLL_TOKEN="$BOT_TOK" HOME="$E2E_HOME" LLL_URL=$URL "$LIN" whoami)
assert_contains "$out" "bot-e2e <" "the --env exports carry the rotated bot token"
# The prompt's team must exist and be visible; the refusal comes before
# any mint, so the current token keeps working.
out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" bot bot-e2e --team NOPE 2>&1) && fail "lll bot accepted an unknown prompt team: $out"
assert_contains "$out" "no team 'NOPE'" "an unknown prompt team is refused"
out=$(LLL_TOKEN="$BOT_TOK" HOME="$E2E_HOME" LLL_URL=$URL "$LIN" whoami)
assert_contains "$out" "bot-e2e <" "a refused prompt team does not rotate the token"

# --- bot membership rules (LLL-407): reserved prefix, dead password door,
# --- owner attribution, rotation stranding the old token.

# The reserved prefix is enforced server-side in both directions: a bot
# member cannot drop it, and a person signup cannot take it. The person
# signup rides bryan's member token (minted below and fresh here) — the
# refusal must not depend on administrative credentials.
BRYAN_AUTH=$(set +e; curl -s -X POST "$URL/api/collections/members/auth-with-password" \
  -H 'Content-Type: application/json' \
  -d '{"identity":"bryan@example.com","password":"bryan-pass-123"}'; set -e)
assert_contains "$BRYAN_AUTH" '"token"' "bryan's re-auth for the bot checks"
BRYAN_TOK=$(printf '%s' "$BRYAN_AUTH" | jq -r '.token')
out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" bot claude-main 2>&1) && fail "lll bot accepted a name without the bot- prefix: $out"
assert_contains "$out" "reserved" "the bot-kind prefix refusal names the reservation"
assert_contains "$out" "try 'lll bot create bot-claude-main'" "the prefix refusal names the working spelling (LLL-539)"
# The CLI refuses that name before any server call (LLL-539), so the server's
# own guard is exercised directly: a bot-kind member without the prefix.
SU_TOK=$(pb_superuser_token "$URL") || fail "superuser token for the server prefix guard"
out=$(curl -s -X POST "$URL/api/collections/members/records" \
  -H "Authorization: Bearer $SU_TOK" -H 'Content-Type: application/json' \
  -d '{"name":"claude-main","email":"claude-main@bots.invalid","password":"bot-pass-12345","passwordConfirm":"bot-pass-12345","kind":"bot"}')
assert_contains "$out" "reserved to the 'bot-' prefix" "the server refuses a bot-kind member without the prefix"
out=$(env LLL_TOKEN="$BRYAN_TOK" HOME="$E2E_HOME" LLL_URL=$URL \
  "$LIN" member add --confirm-admin -n bot-impersonator 2>&1) && fail "member add took the reserved bot- prefix: $out"
assert_contains "$out" "reserved" "person signups cannot take the bot- prefix"
assert_contains "$out" "creates it with 'lll bot create bot-impersonator'" "member add names the bot command (LLL-546)"
# The CLI refuses that before any server call (LLL-546), so the server's
# person-side guard is exercised directly with the same member token.
out=$(curl -s -X POST "$URL/api/collections/members/records" \
  -H "Authorization: Bearer $BRYAN_TOK" -H 'Content-Type: application/json' \
  -d '{"name":"bot-impersonator","email":"bot-impersonator@members.invalid","password":"bot-pass-12345","passwordConfirm":"bot-pass-12345"}')
assert_contains "$out" "reserved" "the server refuses a person member with the bot- prefix"

# The bot records its creating member as owner when the command rides a
# member token — bryan's, minted fresh above because the configured one may
# outlive its duration. The admin pair stays in the environment on purpose
# (D7, LLL-646): inherited LLL_ADMIN_* must not outrank a configured member
# token, which used to make this bot ownerless.
bot_out=$(env LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 LLL_TOKEN="$BRYAN_TOK" \
  HOME="$E2E_HOME" LLL_URL=$URL \
  "$LIN" bot create bot-owned --env --duration 3600 2> "$DATA_DIR/bot-owned.err") || fail "member-token lll bot exited nonzero: $bot_out"
# --env prints the two export lines and nothing else on either stream (the
# CLI contract), so the LLL-554 notice stays out of it.
[ ! -s "$DATA_DIR/bot-owned.err" ] || fail "bot create --env wrote to stderr: $(cat "$DATA_DIR/bot-owned.err")"
[ "$(printf '%s\n' "$bot_out" | grep -c '^export ')" = 2 ] || fail "bot create --env stdout is not the two export lines: $bot_out"
# LLL-1003: a bot limited to one team also gets an LLL_TEAM line. LLL-1002:
# `lll --bot NAME` acts as the bot saved in that file, with no sourcing, and
# the file's team outranks an inherited LLL_TEAM the bot cannot see.
bot_cfg="$DATA_DIR/bot-config"
bot_file="$bot_cfg/lll/bots/bot-eng-only.env"
mkdir -p "$bot_cfg/lll/bots"
(umask 077; env LLL_TOKEN="$BRYAN_TOK" HOME="$E2E_HOME" LLL_URL=$URL \
  "$LIN" bot create bot-eng-only --team ENG --env --duration 3600 > "$bot_file") || fail "bot create --team ENG --env failed"
grep -qx 'export LLL_TEAM=ENG' "$bot_file" || fail "a single-team bot's --env lines carry no LLL_TEAM: $(sed 's/TOKEN=.*/TOKEN=…/' "$bot_file")"
[ "$(grep -c '^export ' "$bot_file")" = 3 ] || fail "a single-team bot's --env is not URL, TOKEN and TEAM"
bot_env() { env -u LLL_TOKEN -u LLL_URL LLL_TEAM=NOPE LLL_CONFIG_HOME="$bot_cfg" HOME="$E2E_HOME" "$LIN" "$@"; }
out=$(bot_env --bot eng-only whoami 2>&1) || fail "lll --bot whoami failed: $out"
assert_contains "$out" "bot-eng-only <" "--bot acts as the saved bot"
assert_contains "$out" "bot:$bot_file" "whoami names the bot file as the token's source"
assert_not_contains "$out" "$(sed -n 's/^export LLL_TOKEN=//p' "$bot_file")" "whoami prints no token"
out=$(bot_env --bot bot-eng-only issue list 2>&1) || fail "the bot file's team did not outrank an inherited LLL_TEAM: $out"
# Without the team line, the inherited team is used and the refusal says
# where it came from and which teams the bot can see.
grep -v '^export LLL_TEAM=' "$bot_file" > "$bot_file.tmp" && mv "$bot_file.tmp" "$bot_file" && chmod 600 "$bot_file"
out=$(bot_env --bot eng-only issue list 2>&1) && fail "a bot listed issues in a team it cannot see: $out"
assert_contains "$out" "no team 'NOPE' (from LLL_TEAM) among the teams you can see (ENG)" "the refusal names LLL_TEAM and the visible team"
assert_contains "$out" "pass --team ENG" "and names the team that would work"
chmod 644 "$bot_file"
out=$(bot_env --bot eng-only whoami 2>&1) && fail "a bot file others can read was used: $out"
assert_contains "$out" "chmod 600" "a readable bot file is refused with the fix"
out=$(bot_env --bot nobody-here whoami 2>&1) && fail "a missing bot file was accepted: $out"
assert_contains "$out" "lll bot create bot-nobody-here" "a missing bot file names how to make one"
# Fleet case 09 (LLL-554): an admin pair inherited from another server is
# wrong here. The member token still creates an owned bot, nothing tries the
# superuser login, and the prompt format names the ignored pair on stderr
# without its values.
out=$(env LLL_ADMIN_EMAIL=stray@elsewhere.invalid LLL_ADMIN_PASSWORD=not-this-server LLL_TOKEN="$BRYAN_TOK" \
  HOME="$E2E_HOME" LLL_URL=$URL \
  "$LIN" bot create bot-stray-env --team ENG --duration 3600 2> "$DATA_DIR/bot-stray.err") \
  || fail "bot create failed beside a stray admin environment: $(cat "$DATA_DIR/bot-stray.err")"
ignored=$(cat "$DATA_DIR/bot-stray.err")
assert_contains "$ignored" "LLL_ADMIN_EMAIL/LLL_ADMIN_PASSWORD are set but were not used" "bot create says the admin environment was ignored"
assert_not_contains "$ignored" "authenticating as the superuser" "a stray admin environment is never sent"
assert_contains "$ignored" "--admin-email and --admin-password" "and names the flags that use it deliberately"
assert_not_contains "$ignored" "not-this-server" "the notice prints no admin password"
assert_not_contains "$ignored" "stray@elsewhere.invalid" "the notice prints no admin email"
assert_contains "$out" "owned by bryan" "the stray admin environment leaves the member as owner"
assert_not_contains "$out" "were not used" "the notice stays off stdout"
# Explicit flags are the one way to act as the administrator over a
# configured member token: the bot is ownerless and no notice prints.
out=$(env LLL_ADMIN_EMAIL=stray@elsewhere.invalid LLL_ADMIN_PASSWORD=not-this-server LLL_TOKEN="$BRYAN_TOK" \
  HOME="$E2E_HOME" LLL_URL=$URL \
  "$LIN" bot create bot-flag-admin --team ENG --admin-email admin@local.dev --admin-password admin-local-123 --duration 3600 2>&1) \
  || fail "bot create with explicit admin flags failed beside a member token: $out"
assert_contains "$out" "no owner (administrator credentials created it)" "explicit admin flags outrank the member token"
assert_not_contains "$out" "were not used" "explicit admin flags print no ignored-environment notice"
# The admin pair alone, with no token configured, still acts as the
# administrator, without the notice.
out=$(env -u LLL_TOKEN HOME="$DATA_DIR/no-token-home" LLL_URL=$URL LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" bot create bot-env-admin --team ENG --duration 3600 2>&1) || fail "bot create with only the admin environment failed: $out"
assert_contains "$out" "no owner (administrator credentials created it)" "the admin environment acts when no token is configured"
assert_not_contains "$out" "were not used" "an admin environment that was used prints no notice"

# A bot member cannot authenticate interactively, whatever password is typed.
out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL \
  "$LIN" login --url "$URL" --email bot-e2e@members.invalid --password not-the-password 2>&1) \
  && fail "a bot member logged in with a password: $out"
assert_contains "$out" "cannot sign in with a password" "the login refusal names the bot rule"

SU_AUTH=$(set +e; curl -s -X POST "$URL/api/collections/_superusers/auth-with-password" \
  -H 'Content-Type: application/json' \
  -d '{"identity":"admin@local.dev","password":"admin-local-123"}'; set -e)
assert_contains "$SU_AUTH" '"token"' "fresh admin token for the bot record read"
# A fresh token, not the one from the auth round trip above: the mid-suite
# restart re-upserts the superuser, which refreshes its tokenKey and strands
# earlier admin tokens.
OWNED=$(curl -s -G -H "Authorization: Bearer $(printf '%s' "$SU_AUTH" | jq -r '.token')" \
  "$URL/api/collections/members/records" \
  --data-urlencode "filter=name='bot-owned'")
assert_contains "$OWNED" '"kind":"bot"' "the created record is bot kind"
assert_contains "$OWNED" "\"owner\":\"$BRYAN_ID\"" "the owner relation points at the creating member"
STRAY=$(curl -s -G -H "Authorization: Bearer $(printf '%s' "$SU_AUTH" | jq -r '.token')" \
  "$URL/api/collections/members/records" \
  --data-urlencode "filter=name='bot-stray-env'")
assert_contains "$STRAY" "\"owner\":\"$BRYAN_ID\"" "a stray admin environment leaves the bot owned by the member"

# Rotation re-mints and strands the old token at its next request.
bot_out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" bot rotate --confirm-admin bot-e2e --env --duration 3600) || fail "lll bot rotate exited nonzero: $bot_out"
ROT_TOK=$(printf '%s\n' "$bot_out" | sed -n 's/^export LLL_TOKEN=//p')
[ -n "$ROT_TOK" ] || fail "lll bot rotate printed no export LLL_TOKEN line: $bot_out"
[ "$ROT_TOK" != "$BOT_TOK" ] || fail "rotation re-minted the identical token"
code=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $BOT_TOK" \
  "$URL/api/collections/members/records?perPage=1")
[ "$code" = 401 ] || fail "the rotated-out token still authenticates (got $code)"
code=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $ROT_TOK" \
  "$URL/api/collections/members/records?perPage=1")
[ "$code" = 200 ] || fail "the rotated-in token does not authenticate (got $code)"

# LLL-683: a failed write is a failure, not a quiet exit 0. Stdout opened
# read-only refuses every write, on macOS and linux alike.
write_fails() { # label command... ; the command must exit 1 naming the write
  local label=$1 out
  shift
  if out=$("$@" 2>&1 1</dev/null); then fail "$label: exited 0 with stdout unwritable"; fi
  assert_contains "$out" "Error: writing output:" "$label"
}
WFKEY=$(LLL_URL=$URL LLL_TEAM=ENG LLL_TOKEN="$BRYAN_TOK" "$LIN" issue create -t "write failure" --json | jq -r .key)
printf 'attachment bytes\n' > "$DATA_DIR/write-failure.txt"
LLL_URL=$URL LLL_TEAM=ENG LLL_TOKEN="$BRYAN_TOK" "$LIN" issue attach "$WFKEY" "$DATA_DIR/write-failure.txt" > /dev/null
WFATT=$(LLL_URL=$URL LLL_TEAM=ENG LLL_TOKEN="$BRYAN_TOK" "$LIN" issue view "$WFKEY" --json | jq -r '.attachments[0]')
write_fails "issue list with stdout unwritable" env LLL_URL=$URL LLL_TEAM=ENG LLL_TOKEN="$BRYAN_TOK" "$LIN" issue list
write_fails "issue list --json with stdout unwritable" env LLL_URL=$URL LLL_TEAM=ENG LLL_TOKEN="$BRYAN_TOK" "$LIN" issue list --json
write_fails "issue download with stdout unwritable" env LLL_URL=$URL LLL_TEAM=ENG LLL_TOKEN="$BRYAN_TOK" "$LIN" issue download "$WFKEY" "$WFATT"
out=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" bot create bot-lostwrite --env --duration 3600 2>&1 1</dev/null) && fail "bot create --env exited 0 with stdout unwritable"
assert_contains "$out" "Error: writing output:" "bot create --env names the failed write"
assert_contains "$out" "lll bot rotate bot-lostwrite" "and how to get the lost token back"
# A broken stderr loses only notices: the data still reaches stdout and the
# command succeeds. 'issue next --claim' holds the claim, so it must print
# the key it holds.
NEXT=$(LLL_URL=$URL LLL_TEAM=ENG LLL_TOKEN="$BRYAN_TOK" "$LIN" issue next --claim 2</dev/null) \
  || fail "issue next --claim exited non-zero with stderr unwritable"
printf '%s' "$NEXT" | grep -Eq '^ENG-[0-9]+$' || fail "issue next --claim printed no key with stderr unwritable: $NEXT"
LLL_URL=$URL LLL_TEAM=ENG LLL_TOKEN="$BRYAN_TOK" "$LIN" issue release "$NEXT" > /dev/null 2>&1
out=$(LLL_URL=$URL LLL_TOKEN="$BRYAN_TOK" "$LIN" api GET /api/health 2</dev/null) \
  || fail "api GET exited non-zero with stderr unwritable"
assert_contains "$out" '"code":200' "api GET prints the body with stderr unwritable"
# A command that failed keeps its own message and exit code when stdout is
# unwritable too: api --fail on a 404 exits 3 (not found), not 1.
set +e
out=$(LLL_URL=$URL LLL_TOKEN="$BRYAN_TOK" "$LIN" api GET /api/collections/nope/records --fail 2>&1 1</dev/null)
rc=$?
set -e
[ "$rc" = 3 ] || fail "api --fail 404 with stdout unwritable: expected exit 3, got $rc: $out"
assert_contains "$out" "Error: writing output:" "the write failure is named"
assert_contains "$out" "Missing collection context" "and so is the original error"

# Explicit authority and endpoint flags use the same gate without persisting
# credentials or replacing the caller's configured server.
cp "$E2E_HOME/.config/lll/lll.toml" "$DATA_DIR/pre-token-flags.toml"
create_out=$(env -u LLL_TOKEN -u LLL_ADMIN_EMAIL -u LLL_ADMIN_PASSWORD \
  HOME="$E2E_HOME" LLL_URL=http://127.0.0.1:1 "$LIN" token create --confirm-admin e2e-agent \
  --url "$URL" --duration 600 --admin-email admin@local.dev --admin-password admin-local-123)
FLAG_MINT_TOK=$(printf '%s\n' "$create_out" | sed -n 's/^LLL_TOKEN=//p')
[ -n "$FLAG_MINT_TOK" ] || fail 'explicit token flags produced no credential'
out=$(LLL_TOKEN="$FLAG_MINT_TOK" HOME="$E2E_HOME" LLL_URL=$URL "$LIN" whoami)
assert_contains "$out" 'e2e-agent' 'flag-minted token authenticates the intended member'
cmp -s "$E2E_HOME/.config/lll/lll.toml" "$DATA_DIR/pre-token-flags.toml" \
  || fail 'token authority flags modified saved configuration'

# A static-token receiver can persist its endpoint without a login or live
# connection; the next process reads it without an endpoint environment value.
STATIC_HOME="$DATA_DIR/static-token-home"
mkdir -p "$STATIC_HOME"
# The note is a notice (LLL-683): stderr, so stdout carries only the setting.
out=$(cd "$STATIC_HOME" && env -u LLL_TOKEN HOME="$STATIC_HOME" LLL_URL=http://127.0.0.1:1 \
  "$LLL_ABS" config set url "$URL/" 2>&1 >/dev/null)
assert_contains "$out" 'overrides this setting' 'URL setter explains an environment override on stderr'
cp "$STATIC_HOME/.config/lll/lll.toml" "$DATA_DIR/static-endpoint.toml"
for invalid_endpoint in ftp://invalid https://invalid/path?query=yes https://invalid/path#fragment; do
  out=$(cd "$STATIC_HOME" && env -u LLL_URL HOME="$STATIC_HOME" "$LLL_ABS" config set url "$invalid_endpoint" 2>&1) \
    && fail 'accepted an invalid API endpoint'
  assert_contains "$out" 'url must be an absolute' 'invalid API endpoint guidance'
  cmp -s "$STATIC_HOME/.config/lll/lll.toml" "$DATA_DIR/static-endpoint.toml" \
    || fail 'invalid endpoint changed saved configuration'
done
out=$(cd "$STATIC_HOME" && env -u LLL_URL HOME="$STATIC_HOME" LLL_TOKEN="$FLAG_MINT_TOK" "$LLL_ABS" whoami)
assert_contains "$out" 'e2e-agent' 'static receiver reads the persisted endpoint'
out=$(cd "$STATIC_HOME" && env -u LLL_URL HOME="$STATIC_HOME" LLL_TOKEN="$FLAG_MINT_TOK" "$LLL_ABS" member list)
assert_contains "$out" 'e2e-agent' 'static receiver authenticates a read without URL override'
[ ! -f "$STATIC_HOME/.lll.toml" ] || fail 'API endpoint setter wrote repository config'

# An expired token is named exactly, from its own payload (TASK-318): a
# 2-second token lists inside its lifetime and is refused after it, by exp.
# PocketBase honours exp on impersonation tokens; this pins that the CLI
# says so rather than listing likelihoods.
SHORT_TOK=$(env -u LLL_TOKEN HOME="$E2E_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" token create --confirm-admin e2e-agent --duration 2 | sed -n 's/^LLL_TOKEN=//p')
[ -n "$SHORT_TOK" ] || fail "short-lived token: nothing minted"
out=$(LLL_TOKEN="$SHORT_TOK" HOME="$E2E_HOME" LLL_URL=$URL "$LIN" member list)
assert_contains "$out" "e2e-agent" "a 2s token authenticates inside its lifetime"
sleep 3
out=$(LLL_TOKEN="$SHORT_TOK" HOME="$E2E_HOME" LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue list --limit 1 2>&1 || true)
assert_contains "$out" "expired at" "an expired token is named as expired, with the time"
assert_contains "$out" "lll token create" "and the re-mint is named"
out=$(LLL_TOKEN="$SHORT_TOK" HOME="$E2E_HOME" LLL_URL=$URL "$LIN" whoami 2>&1 || true)
assert_contains "$out" "expired at" "whoami on an expired token says expired, not 404"

# LLL-388: the board (LLL_REMINT=1 and the admin pair) heals an EXPIRED token
# the way it heals a rejected one. It used to report expiry and serve empty
# pages from the moment its boot token aged out.
out=$(LLL_TOKEN="$SHORT_TOK" HOME="$E2E_HOME" LLL_URL=$URL LLL_TEAM=ENG LLL_REMINT=1 LLL_REMINT_MEMBER="$AGENT_ID" \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 "$LIN" issue list --limit 1 2>&1) \
  || fail "the board should re-mint an expired token, got: $out"
assert_contains "$out" "ENG-" "an expired token is re-minted by the board and the read answers"

out=$(LLL_TOKEN="$SHORT_TOK" HOME="$E2E_HOME" LLL_URL=$URL LLL_TEAM=ENG LLL_REMINT=1 LLL_REMINT_MEMBER="$AGENT_ID" \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 "$LIN" issue comment ENG-8 -b 'Renewal preserves member')
assert_contains "$out" 'as e2e-agent' 'expired board credential renews as the same member'

# ...and the gate is superuser-only: a member token and no credentials at all
# are both refused, naming the fix. The member token is minted fresh — the
# password PATCH above rotated e2e-agent's tokenKey, so the bootstrap token
# no longer counts.
REFUSE_TOK=$(pb_member_token "$URL" e2e-agent e2e-agent@lll.test "$LOGIN_PASS") \
  || fail "minting the member token for the refusal test"
set +e
out=$(env -u LLL_ADMIN_EMAIL -u LLL_ADMIN_PASSWORD LLL_TOKEN="$REFUSE_TOK" HOME="$E2E_HOME" LLL_URL=$URL "$LIN" token create --confirm-admin e2e-agent 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "token create with a member token: expected nonzero exit"
assert_contains "$out" "superuser" "a member token create names the superuser requirement"
set +e
out=$(env -u LLL_TOKEN -u LLL_ADMIN_EMAIL -u LLL_ADMIN_PASSWORD HOME="$E2E_HOME" LLL_URL=$URL "$LIN" token create --confirm-admin e2e-agent 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "token create with no credentials: expected nonzero exit"
assert_contains "$out" "LLL_ADMIN_EMAIL" "credential-less token create names what to set"

# the three nouns show up where TASK-127's table feeds help and completions.
out=$("$LIN" --help)
assert_contains "$out" "lll login" "lll --help mentions login"
assert_contains "$out" "lll logout" "lll --help mentions logout"
assert_contains "$out" "lll token" "lll --help mentions token"
out=$("$LIN" login --help)
assert_contains "$out" "--email" "login --help mentions --email"
out=$("$LIN" token --help)
assert_contains "$out" "lll token create" "token --help mentions create"
comp_login=$("$LIN" completions bash | grep -F "login,*)" | head -1 | sed "s/.*words='//;s/'.*//")
assert_contains "$comp_login" "--email -e" "login completions carry the email flag and alias"
comp_token=$("$LIN" completions bash | grep -F "token)" | head -1 | sed "s/.*words='//;s/'.*//")
assert_contains "$comp_token" "create" "token completions offer create"

# --- TASK-203 / TASK-195: one-command machine setup ---------------------------
# The onboarding overhaul, from a real second-machine transcript: a superuser
# credentials a human (member set-password), a fresh machine runs exactly one
# command (login --url persists url + token), and every error names the
# server it failed against.

# A member the CLI itself created carries a synthesized identity and a random
# password: exactly the dead door set-password exists to open. REFUSE_TOK, not
# the exported LLL_TOKEN: the task-183 password PATCH rotated e2e-agent's
# tokenKey, so the suite-wide token no longer authenticates.
LLL_URL=$URL LLL_TOKEN="$REFUSE_TOK" HOME="$E2E_HOME" "$LIN" member add --confirm-admin -n onboard >/dev/null \
  || fail "adding the onboard member"

# Administrator credentials ride --admin-* here: a token is stored in this HOME,
# and LLL_ADMIN_* never outranks a configured token (D7, LLL-646).
# Without --email it refuses: the synthesized @members.invalid identity is not
# something a human logs in with, and a password alone would leave login broken.
set +e
out=$(printf 'irrelevant\nirrelevant\n' | env HOME="$E2E_HOME" LLL_URL=$URL \
  "$LIN" member set-password --confirm-admin onboard --admin-email admin@local.dev --admin-password admin-local-123 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "set-password without --email on a synthesized-email member: expected refusal"
assert_contains "$out" "--email" "the email refusal names the flag to pass"

# Mismatched confirmation is caught before anything reaches the server.
ONBOARD_PASS="onboard-pass-12345"
set +e
out=$(printf 'aaaaaaaaaa\nbbbbbbbbbb\n' | env HOME="$E2E_HOME" LLL_URL=$URL \
  "$LIN" member set-password --confirm-admin onboard --email onboard@lll.test --admin-email admin@local.dev --admin-password admin-local-123 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "set-password with mismatched confirmation: expected refusal"
assert_contains "$out" "do not match" "the mismatch refusal says what happened"

# The success path: two echo-off prompts (two lines when piped), email +
# password PATCHed as the superuser, and the password echoed nowhere.
out=$(printf '%s\n%s\n' "$ONBOARD_PASS" "$ONBOARD_PASS" | env HOME="$E2E_HOME" LLL_URL=$URL \
  "$LIN" member set-password --confirm-admin onboard --email onboard@lll.test --admin-email admin@local.dev --admin-password admin-local-123) \
  || fail "member set-password exited nonzero: $out"
assert_contains "$out" "email set to onboard@lll.test" "set-password reports the email"
assert_contains "$out" "password set for onboard" "set-password reports success"
assert_contains "$out" "lll login" "set-password points at login"
assert_not_contains "$out" "$ONBOARD_PASS" "set-password never echoes the password"

# ...and it is superuser-gated: a member token is refused by PocketBase (the
# password PATCH demands oldPassword from non-superusers — verified against
# v0.40.1), and no credentials at all are refused before any prompt.
set +e
out=$(printf 'zzzzzzzzzz\nzzzzzzzzzz\n' | env -u LLL_ADMIN_EMAIL -u LLL_ADMIN_PASSWORD \
  LLL_TOKEN="$REFUSE_TOK" HOME="$E2E_HOME" LLL_URL=$URL \
  "$LIN" member set-password --confirm-admin onboard 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "set-password with a member token: expected refusal"
assert_contains "$out" "superuser" "a member-token set-password names the superuser requirement"
set +e
out=$(env -u LLL_TOKEN -u LLL_ADMIN_EMAIL -u LLL_ADMIN_PASSWORD HOME="$E2E_HOME" LLL_URL=$URL \
  "$LIN" member set-password --confirm-admin onboard </dev/null 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "set-password with no credentials: expected refusal"
assert_contains "$out" "LLL_ADMIN_EMAIL" "credential-less set-password names what to set"

# TASK-195 AC#1/#3: the fresh machine. An empty HOME, a directory outside any
# repo, no LLL_* in the env — one login --url leaves url and token in the
# home config, and the next command just works.
LOGIN_HOME="$DATA_DIR/login_home"
NEUTRAL="$DATA_DIR/neutral"
mkdir -p "$LOGIN_HOME" "$NEUTRAL"
LOGIN_TOML="$LOGIN_HOME/.config/lll/lll.toml"
out=$(cd "$NEUTRAL" && printf '%s\n' "$ONBOARD_PASS" | \
  env -u LLL_URL -u LLL_TOKEN -u LLL_TEAM -u LLL_ME HOME="$LOGIN_HOME" \
  "$LLL_ABS" login --url "$URL" -e onboard@lll.test) \
  || fail "login --url exited nonzero: $out"
assert_contains "$out" "url = \"$URL\"" "login --url reports the persisted url"
assert_contains "$out" "logged in as onboard" "login --url says who you are"

grep -q "^url = \"$URL\"\$" "$LOGIN_TOML" || fail "login --url did not persist the url: $(cat "$LOGIN_TOML")"
grep -q '^token = ' "$LOGIN_TOML" || fail "login --url did not persist the token"
out=$(cd "$NEUTRAL" && env -u LLL_URL -u LLL_TOKEN LLL_TEAM=ENG HOME="$LOGIN_HOME" "$LLL_ABS" issue list) \
  || fail "issue list on the freshly logged-in machine failed: $out"
assert_contains "$out" "ENG-" "the one-command machine lists issues"

# A 'me' somebody already chose is not overwritten.
ME_HOME="$DATA_DIR/me_home"
mkdir -p "$ME_HOME/.config/lll"
printf 'me = "zed"\n' > "$ME_HOME/.config/lll/lll.toml"
(cd "$NEUTRAL" && printf '%s\n' "$ONBOARD_PASS" | \
  env -u LLL_URL -u LLL_TOKEN -u LLL_ME HOME="$ME_HOME" \
  "$LLL_ABS" login --url "$URL" -e onboard@lll.test >/dev/null) \
  || fail "login --url with a configured me failed"
grep -q '^me = "zed"$' "$ME_HOME/.config/lll/lll.toml" \
  || fail "login --url overwrote a configured me: $(cat "$ME_HOME/.config/lll/lll.toml")"

# LLL-688: a token goes only to the server it was minted on. B is a listener
# that logs every connection, a partial one included; a .lll.toml naming it
# sits in the directory every command below runs from. B must see nothing:
#   - login --url A by password, --token and --create: the team check after
#     login used to re-resolve the layered config, where that file's url
#     outranks the home one, and sent A's fresh token to B;
#   - login without --url: it used to send the password to the file's url;
#   - an ordinary command with the home login for A: the layers combine key by
#     key, so the file's url was paired with A's token.
B_REC="$DATA_DIR/login-b-connections.txt"
B_PORT=$(free_port 20000 39999)
cat > "$DATA_DIR/count_server.py" <<'COUNT_EOF'
import socket, sys, threading
port, rec = int(sys.argv[1]), sys.argv[2]
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", port))
s.listen(50)
def log(line):
    with open(rec, "a") as f:
        f.write(line + "\n")
def handle(c):
    log("CONN accepted")
    c.settimeout(2)
    data = b""
    try:
        while b"\r\n\r\n" not in data and len(data) < 65536:
            chunk = c.recv(4096)
            if not chunk:
                break
            data += chunk
    except OSError:
        pass
    first = data.split(b"\r\n")[0].decode("latin1") or "<no request line>"
    log(f"REQ {first}")
    try:
        c.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}")
    except OSError:
        pass
    c.close()
while True:
    conn, _ = s.accept()
    threading.Thread(target=handle, args=(conn,), daemon=True).start()
COUNT_EOF
python3 "$DATA_DIR/count_server.py" "$B_PORT" "$B_REC" >/dev/null 2>&1 &
B_PID=$!
SPY_PIDS="${SPY_PIDS:-} $B_PID"
wait_ok "http://127.0.0.1:$B_PORT/" || fail "the counting listener did not start"
sleep 0.2
: > "$B_REC"
HOSTILE="$DATA_DIR/hostile_repo"
mkdir -p "$HOSTILE"
printf 'url = "http://127.0.0.1:%s"\n' "$B_PORT" > "$HOSTILE/.lll.toml"
b_saw_nothing() { # what
  [ -s "$B_REC" ] && fail "$1 reached the .lll.toml's server: $(cat "$B_REC")"
  return 0
}
TWO_TOKEN=""
for mode in password token create; do
  TWO_HOME="$DATA_DIR/two_server_home_$mode"
  mkdir -p "$TWO_HOME"
  case "$mode" in
    password)
      out=$(cd "$HOSTILE" && env -u LLL_URL -u LLL_TOKEN -u LLL_TEAM HOME="$TWO_HOME" \
        "$LLL_ABS" login --url "$URL" -e onboard@lll.test --password "$ONBOARD_PASS") \
        || fail "login --url beside another server's .lll.toml failed: $out" ;;
    token)
      out=$(cd "$HOSTILE" && printf '%s\n' "$TWO_TOKEN" | env -u LLL_URL -u LLL_TOKEN -u LLL_TEAM HOME="$TWO_HOME" \
        "$LLL_ABS" login --url "$URL" --token -) \
        || fail "login --url --token beside another server's .lll.toml failed: $out" ;;
    create)
      out=$(cd "$HOSTILE" && env -u LLL_URL -u LLL_TOKEN -u LLL_TEAM HOME="$TWO_HOME" \
        "$LLL_ABS" login --url "$URL" -e two-create@lll.test --password two-create-pass-123 --create) \
        || fail "login --url --create beside another server's .lll.toml failed: $out" ;;
  esac
  b_saw_nothing "login --url ($mode)"
  TWO_TOML="$TWO_HOME/.config/lll/lll.toml"
  grep -q "^url = \"$URL\"\$" "$TWO_TOML" || fail "login --url ($mode) did not save A's url"
  grep -q '^token = ' "$TWO_TOML" || fail "login --url ($mode) did not save the token"
  [ "$mode" = password ] && TWO_TOKEN=$(sed -n 's/^token = "\(.*\)"$/\1/p' "$TWO_TOML")
  assert_contains "$out" "ENG" "login --url ($mode) checked teams on the server it logged in to"
  assert_contains "$out" ".lll.toml sets url = http://127.0.0.1:$B_PORT, which outranks the home config" \
    "login --url ($mode) names the repo file whose url outranks the home config"
done

# Without --url, login refuses the file's url (exit 2) before any credential
# leaves the machine.
NOURL_HOME="$DATA_DIR/two_server_home_nourl"
mkdir -p "$NOURL_HOME"
set +e
out=$(cd "$HOSTILE" && env -u LLL_URL -u LLL_TOKEN -u LLL_TEAM HOME="$NOURL_HOME" \
  "$LLL_ABS" login -e onboard@lll.test --password "$ONBOARD_PASS" 2>&1)
rc=$?
set -e
[ "$rc" = 2 ] || fail "login without --url beside a .lll.toml url: expected exit 2, got $rc: $out"
assert_contains "$out" "lll login --url http://127.0.0.1:$B_PORT" "the refusal names the --url to pass"
b_saw_nothing "login without --url"

# An ordinary command with the home login for A refuses (exit 6) and names
# the file, instead of sending A's token to B.
for cmd in "issue list --team ENG" "whoami"; do
  set +e
  out=$(cd "$HOSTILE" && env -u LLL_URL -u LLL_TOKEN -u LLL_TEAM HOME="$DATA_DIR/two_server_home_password" \
    "$LLL_ABS" $cmd 2>&1)
  rc=$?
  set -e
  [ "$rc" = 6 ] || fail "lll $cmd with a home login for another server: expected exit 6, got $rc: $out"
  assert_contains "$out" "points this command at http://127.0.0.1:$B_PORT, but your saved login is for $URL" \
    "lll $cmd names the url the saved login is not for"
  b_saw_nothing "lll $cmd"
done

# lll up adopts an already-running server only at a url the user chose: a
# repo file's url may be any listener, and adopting sends it the
# administrator pair (exported for this suite). B answers /api/health, so
# it looks like a running server; the boot refuses (exit 4) after asking.
set +e
out=$(cd "$HOSTILE" && env -u LLL_URL -u LLL_TOKEN -u LLL_TEAM HOME="$DATA_DIR/two_server_home_password" \
  "$LLL_ABS" up --no-open --port "$(free_port 40000 59999)" </dev/null 2>&1)
rc=$?
set -e
[ "$rc" = 4 ] || fail "lll up at a repo file's running url: expected exit 4, got $rc: $out"
assert_contains "$out" "points lll up at http://127.0.0.1:$B_PORT, where a server is already running" \
  "lll up names the repo file's url it will not adopt"
grep -v -e '^CONN accepted$' -e '^REQ GET /api/health HTTP/1.1$' "$B_REC" \
  && fail "lll up sent more than a health check to the repo file's url: $(cat "$B_REC")"
: > "$B_REC"
kill "$B_PID" 2>/dev/null || true

# --url takes a base url, not a hostname; the refusal shows the shape.
set +e
out=$(cd "$NEUTRAL" && env -u LLL_URL -u LLL_TOKEN HOME="$LOGIN_HOME" \
  "$LLL_ABS" login --url tracker.example.com -e a@b.c </dev/null 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "login --url without a scheme: expected refusal"
assert_contains "$out" "http" "the --url refusal names the scheme"

# TASK-203 AC#4: errors name the server. A wrong password carries the base url
# in the HTTP-status error; an unreachable configured url is named without the
# fresh-machine hint (somebody configured it — it is not missing).
set +e
out=$(cd "$NEUTRAL" && printf 'not-the-password\n' | \
  env -u LLL_URL -u LLL_TOKEN HOME="$LOGIN_HOME" "$LLL_ABS" login -e onboard@lll.test 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "login with a wrong password: expected failure"
assert_contains "$out" "$URL" "an HTTP-status error names the server"
DEAD_PORT=$(free_port 20000 39999)
set +e
# LLL_TOKEN rides with LLL_URL: the home login is for $URL, and a home token
# is never sent to another url (LLL-688).
out=$(cd "$NEUTRAL" && env LLL_TOKEN=dead-url-token LLL_URL="http://127.0.0.1:$DEAD_PORT" LLL_TEAM=ENG \
  HOME="$LOGIN_HOME" "$LLL_ABS" issue list 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue list against a dead url: expected failure"
assert_contains "$out" "127.0.0.1:$DEAD_PORT" "the unreachable error names the url"
assert_not_contains "$out" "lll login --url" "a configured url gets no fresh-machine hint"

# With nothing configured, the client refuses missing authentication before
# making a request. This recovery check is independent of port 8090 occupancy.
EMPTY_HOME="$DATA_DIR/empty_home"
mkdir -p "$EMPTY_HOME"
set +e
out=$(cd "$NEUTRAL" && env -u LLL_URL -u LLL_TOKEN -u LLL_TEAM HOME="$EMPTY_HOME" \
  "$LLL_ABS" issue list 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "issue list with nothing configured: expected failure"
assert_contains "$out" "127.0.0.1:8090" "the default url is named"
assert_contains "$out" "lll login --url" "the no-url error names the fresh-machine fix"

# API addresses alone cannot identify a separately deployed web endpoint.
for api_endpoint in "$URL" https://tracker.example.com:8091; do
  out=$(cd "$NEUTRAL" && env -u LLL_WEB_URL -u LLL_TOKEN LLL_URL="$api_endpoint" HOME="$EMPTY_HOME" "$LLL_ABS" board 2>&1) \
    && fail "board invented a URL from an API endpoint"
  assert_contains "$out" "lll config set web_url URL" "missing board endpoint names the setter"
done

# Help and completions carry the new surface.
out=$("$LIN" login --help)
assert_contains "$out" "--url" "login --help mentions --url"
out=$("$LIN" member --help)
assert_contains "$out" "set-password" "member --help mentions set-password"
comp_login=$("$LIN" completions bash | grep -F "login,*)" | head -1 | sed "s/.*words='//;s/'.*//")
assert_contains "$comp_login" "--url" "login completions carry --url"
comp_member=$("$LIN" completions bash | grep -F "member)" | head -1 | sed "s/.*words='//;s/'.*//")
assert_contains "$comp_member" "set-password" "member completions offer set-password"

echo "e2e: all assertions passed"

# Both children run their own `lis build` before pinning their own scratch
# HOME, so they get the REAL one back (TASK-187): inheriting this suite's
# scratch HOME would move the build cache and make each of them recompile from
# scratch. They are no less hermetic for it - each pins HOME itself, exactly as
# it did before this suite started pinning anything.

# --- fleet-run findings: the messages that manufactured their own mistakes --
# 29 of 50 agents put the ADMIN email in --email, because the login failure
# recommended --create with whatever address had just failed. A superuser is
# not a member, so that case says so instead.
out=$(env -u LLL_TOKEN HOME="$CREATE_HOME" LLL_URL=$URL \
  LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" login --url "$URL" -e admin@local.dev --password admin-local-123 2>&1) \
  && fail "logging in as the superuser should fail"
assert_contains "$out" "admin identity, not a member" "the admin email is named as such on login"
assert_not_contains "$out" "--email admin@local.dev --create" "it must not recommend --create with the admin email"

# 7 agents guessed --admin-email/--admin-password on login, having seen them
# on the sibling commands, where they existed and here they did not.
out=$(env -u LLL_TOKEN HOME="$DATA_DIR/adminflag" LLL_URL=$URL "$LIN" login --url "$URL" \
  -e flagged@lll.test --password flagged-pass-123 --create \
  --admin-email admin@local.dev --admin-password admin-local-123) \
  || fail "login --create with admin flags: $out"
assert_contains "$out" "created member flagged" "login --create takes the admin flags"

# Two thirds of them opened with `lll` or `lll --help`, never running a real
# command, so they never saw the refusal that carries the setup recipe.
out=$(env -u LLL_TOKEN -u LLL_URL HOME="$DATA_DIR/nohint" "$LIN" --help)
assert_contains "$out" "Not set up on a server yet" "--help carries the setup recipe when no token is configured"
assert_contains "$out" "<your server url>" "the recipe does not print a defaulted url as fact"
assert_not_contains "$out" "--url http://127.0.0.1:8090 --email" "no plausible-wrong url in a runnable line"
# Once a token is configured the block is gone: it is onboarding, not chrome.
out=$(HOME="$E2E_HOME" LLL_URL=$URL "$LIN" --help)
assert_contains "$out" "issue" "--help lists the commands"
assert_not_contains "$out" "Not set up on a server yet" "the setup block disappears once logged in"

# --- TASK-245: removal, which did not exist -------------------------------
# The login section above PATCHed e2e-agent's password, and PocketBase retires
# every token issued before a password change, so the exported LLL_TOKEN is
# dead by here. Re-mint before asserting anything.
E2E_TOKEN=$(pb_member_token "$URL" e2e-agent e2e-agent@lll.test e2e-agent-pass-123) \
  || fail "re-minting the e2e member token before the removal assertions"
export LLL_TOKEN="$E2E_TOKEN"

# Every onboarding usability run left junk members and teams on shared servers
# with no way to clean up; archive was the only verb.
LLL_URL=$URL "$LIN" team create --key GONE -n "Disposable" >/dev/null \
  || fail "creating the disposable team"
out=$(LLL_URL=$URL "$LIN" team delete GONE) || fail "deleting an empty team: $out"
assert_contains "$out" "deleted team GONE" "an empty team can be deleted"
assert_cli_lacks "the deleted team is still listed" "GONE" env LLL_URL=$URL "$LIN" team list
# A team with issues is refused, and told about archive instead.
out=$(LLL_URL=$URL "$LIN" team delete ENG 2>&1) && fail "deleting a team with issues should refuse"
assert_contains "$out" "team archive ENG" "the refusal names archive"

# Members: removable when nothing points at them, superuser-gated because it
# is destructive (and the gate is ENFORCED, not just claimed — TASK-243).
LLL_URL=$URL "$LIN" member add --confirm-admin -n "Disposable Person" >/dev/null \
  || fail "adding the disposable member"
# `env -u` the admin pair, as the token-create refusals above do: e2e_begin now
# exports it for every boot (the suite owns its superuser), so "no credentials"
# has to be constructed here rather than assumed from the developer's shell.
out=$(env -u LLL_ADMIN_EMAIL -u LLL_ADMIN_PASSWORD LLL_URL=$URL "$LIN" member remove "Disposable Person" 2>&1) \
  && fail "member remove without admin credentials should refuse"
assert_contains "$out" "needs the server's admin credentials" "remove is superuser-gated"
out=$(LLL_URL=$URL "$LIN" member remove "Disposable Person" \
  --admin-email admin@local.dev --admin-password admin-local-123) \
  || fail "member remove with admin credentials: $out"
assert_contains "$out" "removed member Disposable Person" "an unassigned member is removed"
# A member holding issues is refused rather than silently blanking them. The
# fixture is explicit: a member of its own with an issue of its own, so the
# assertion cannot pass or fail on whatever the suite happened to assign
# earlier — and cannot delete an account the rest of the run depends on.
LLL_URL=$URL "$LIN" member add --confirm-admin -n "Busy Person" >/dev/null \
  || fail "adding the assigned member"
busy_issue=$(LLL_URL=$URL LLL_TEAM=ENG "$LIN" issue create "work for Busy Person" \
  --assignee "Busy Person" --json) || fail "assigning an issue to Busy Person"
out=$(LLL_URL=$URL "$LIN" member remove "Busy Person" \
  --admin-email admin@local.dev --admin-password admin-local-123 2>&1) \
  && fail "removing an assigned member should refuse"
assert_contains "$out" "issue(s) assigned" "the refusal counts the assigned issues"
assert_cli_contains "the refused removal deleted the member anyway" "Busy Person" \
  env LLL_URL=$URL "$LIN" member list

# LLL-234: both relations count, even when the configured member token is
# unusable. Forced deletion clears attribution, never comment content.
REMOVE_ADMIN=$(pb_superuser_token "$URL")
busy_id=$(jq -r '.assignee' <<<"$busy_issue")
busy_issue_id=$(jq -r '.id' <<<"$busy_issue")
busy_comment=$(curl -sf -H "Authorization: Bearer $REMOVE_ADMIN" -H 'Content-Type: application/json' \
  -d "$(jq -nc --arg issue "$busy_issue_id" --arg author "$busy_id" '{issue:$issue,author:$author,body:"Keep this history"}')" \
  "$URL/api/collections/comments/records") || fail "creating the member-removal comment"
out=$(LLL_TOKEN=bad.bad.bad LLL_URL=$URL "$LIN" member delete --confirm-admin "Busy Person" \
  --admin-email admin@local.dev --admin-password admin-local-123 2>&1) \
  && fail "removing a referenced member should refuse"
assert_contains "$out" '1 issue(s) assigned and 1 comment(s) authored' "admin identity counts both relations"
out=$(LLL_TOKEN=bad.bad.bad LLL_URL=$URL "$LIN" member remove "Busy Person" --force \
  --admin-email admin@local.dev --admin-password admin-local-123) || fail "forced member removal: $out"
assert_contains "$out" 'cleared 1 issue assignment(s) and 1 comment author reference(s)' "force reports both relations"
remaining_issue=$(curl -sf -H "Authorization: Bearer $REMOVE_ADMIN" "$URL/api/collections/issues/records/$busy_issue_id")
[ "$(jq -r '.assignee' <<<"$remaining_issue")" = '' ] || fail "forced removal retained assignment"
remaining_comment=$(curl -sf -H "Authorization: Bearer $REMOVE_ADMIN" "$URL/api/collections/comments/records/$(jq -r '.id' <<<"$busy_comment")")
[ "$(jq -r '.author' <<<"$remaining_comment")" = '' ] || fail "forced removal retained comment author"
[ "$(jq -r '.body' <<<"$remaining_comment")" = 'Keep this history' ] || fail "forced removal lost comment body"

LLL_URL=$URL "$LIN" member add --confirm-admin -n "Comment Only Person" >/dev/null
commenter=$(LLL_URL=$URL "$LIN" member list --json | jq -r '.items[] | select(.name=="Comment Only Person") | .id')
curl -sf -H "Authorization: Bearer $REMOVE_ADMIN" -H 'Content-Type: application/json' \
  -d "$(jq -nc --arg issue "$busy_issue_id" --arg author "$commenter" '{issue:$issue,author:$author,body:"Comment only history"}')" \
  "$URL/api/collections/comments/records" >/dev/null || fail "creating comment-only reference"
# D7 (LLL-646): with a member token configured, only the flags act as the
# administrator; the LLL_ADMIN_* pair this suite exports does not.
out=$(LLL_URL=$URL "$LIN" member delete --confirm-admin "Comment Only Person" 2>&1) \
  && fail "member delete with only inherited LLL_ADMIN_* should refuse"
assert_contains "$out" "needs the server's admin credentials" "inherited admin env does not outrank the member token"
out=$(LLL_URL=$URL "$LIN" member delete --confirm-admin "Comment Only Person" \
  --admin-email admin@local.dev --admin-password admin-local-123 2>&1) \
  && fail "comment-only member deletion should refuse"
assert_contains "$out" '0 issue(s) assigned and 1 comment(s) authored' "comments alone block deletion"
curl -sf -H "Authorization: Bearer $REMOVE_ADMIN" "$URL/api/collections/members/records/$commenter" >/dev/null \
  || fail "comment-only refusal deleted the member"

# --- TASK-246/248/249: the superuser commands are scriptable ---------------
# set-password took no password flag and the admin credentials could only ride
# the environment, so provisioning a colleague could not be automated at all.
out=$(LLL_URL=$URL "$LIN" member set-password --confirm-admin e2e-agent \
  --password rotated-pass-123 \
  --admin-email admin@local.dev --admin-password admin-local-123) \
  || fail "scripted set-password: $out"
assert_contains "$out" "password set for e2e-agent" "set-password takes --password and admin flags"
out=$(env -u LLL_TOKEN HOME="$CREATE_HOME" LLL_URL=$URL "$LIN" login --url "$URL" \
  -e e2e-agent@lll.test --password rotated-pass-123) \
  || fail "the rotated password does not log in: $out"
# Too short is one sentence, not a raw PocketBase validation blob.
out=$(LLL_URL=$URL "$LIN" member set-password --confirm-admin e2e-agent --password tiny \
  --admin-email admin@local.dev --admin-password admin-local-123 2>&1) \
  && fail "a short password should refuse"
assert_contains "$out" "at least 8 characters" "set-password checks the length"

# --- TASK-247: a STALE token must not go quiet ------------------------------
# The rotation above retired every token issued before it, including the one
# this suite exported. A list rule filters rather than gates, so the reads
# would answer 200-and-empty exactly as they did before anyone logged in.
# `env -u` the admin pair: e2e_begin exports it for every boot, and a process
# holding it HEALS a stale token (TASK-255, asserted just below) instead of
# refusing. "A plain user with a dead token" has to be constructed.
out=$(env -u LLL_ADMIN_EMAIL -u LLL_ADMIN_PASSWORD LLL_URL=$URL "$LIN" issue list 2>&1) && fail "a stale token should be refused, not answered emptily"
# The wording changed with TASK-309: a rejected token names WHERE it came from
# and puts "copied wrong" first, because ten of thirty fleet agents had hand-
# copied theirs and every one of them went looking for a revoked credential.
assert_contains "$out" "was rejected by" "a stale token is named"
assert_contains "$out" "copied wrong" "the rejection lists the cheap local cause first"
assert_contains "$out" "lll login" "the stale-token refusal names the fix"
# TASK-255: a process holding the server's admin credentials re-mints and
# retries instead of reporting an empty database. This is the board: `lll up`
# rides a superuser token and re-mints only "if refused", but a stale token is
# never refused on a read, so production told everyone its own configured team
# did not exist while the CLI could see it fine.
# TASK-323 narrowed it: the admin pair alone no longer heals - a fleet or a
# developer shell holding it would otherwise upgrade a dead member token to
# the superuser silently and whoami would name the dead member as alive.
# The board declares itself with LLL_REMINT=1 (set by lll up for itself).
set +e
out=$(LLL_URL=$URL LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 "$LIN" team list 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "the admin pair alone should not self-heal any more (TASK-323): $out"
assert_contains "$out" "was rejected by" "a CLI with the admin pair still gets the honest refusal"
out=$(LLL_URL=$URL LLL_REMINT=1 LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 \
  "$LIN" team list) || fail "the board (LLL_REMINT=1) did not self-heal: $out"
assert_contains "$out" "ENG" "a stale token is re-minted by the board, which holds the admin pair and says so"

E2E_TOKEN=$(pb_member_token "$URL" e2e-agent e2e-agent@lll.test e2e-agent-pass-123) \
  || fail "re-minting the e2e member token after the rotation"
export LLL_TOKEN="$E2E_TOKEN"

# --- TASK-242: a bare title is accepted alongside -t -------------------------
# Every onboarding usability run typed `lll issue create "Some title"` first
# and got "unknown flag: 'Some title'". Last in the suite on purpose: it adds
# an issue to ENG, and the per-team numbering above is asserted by exact id.
# Its own team: ENG has been archived by the lifecycle assertions above, and
# the per-team numbering earlier in the suite is asserted by exact id, so this
# must not add issues to a team anything else counts.
# The exported LLL_TOKEN is dead by now: the login section PATCHed e2e-agent's
# password, and PocketBase rotates a record's tokenKey on a password change,
# invalidating every token issued before it. Re-mint before asserting anything
# — and note that a stale token FAILS SILENTLY on reads (the list rule filters
# rather than gates, so you get 200 and an empty array), which is TASK-247.
E2E_TOKEN=$(pb_member_token "$URL" e2e-agent e2e-agent@lll.test e2e-agent-pass-123) \
  || fail "re-minting the e2e member token after the password change"
export LLL_TOKEN="$E2E_TOKEN"
pos_out=$(LLL_URL=$URL "$LIN" team create --key POS -n "Positional" 2>&1) \
  || fail "creating the POS team for the positional-title assertions: $pos_out"
out=$(LLL_URL=$URL LLL_TEAM=POS "$LIN" issue create "Positional title works")
assert_contains "$out" "Positional title works" "a bare argument is the title"
out=$(LLL_URL=$URL LLL_TEAM=POS "$LIN" issue create 2>&1) \
  && fail "create with no title should fail"
assert_contains "$out" "no title" "a titleless create says so"
# -t still works and still wins, so nothing scripted against it breaks.
out=$(LLL_URL=$URL LLL_TEAM=POS "$LIN" issue create -t "Flag title still works")
assert_contains "$out" "Flag title still works" "-t remains the documented spelling"

# --- Oracle regressions: predictable setup and explicit inputs ---
export LLL_URL="$URL"
ORACLE_HOME="$DATA_DIR/oracle-home"
ORACLE_REPO="$DATA_DIR/oracle-repo"
mkdir -p "$ORACLE_HOME" "$ORACLE_REPO"
git -C "$ORACLE_REPO" init -q
# Configuration remains offline, persistent, and safely encoded.
(cd "$ORACLE_REPO" && HOME="$ORACLE_HOME" "$LLL_ABS" config set web_url https://board.example.test/base/ >/dev/null)
out=$(cd "$ORACLE_REPO" && env -u LLL_WEB_URL HOME="$ORACLE_HOME" "$LLL_ABS" board)
[ "$out" = https://board.example.test/base ] || fail "board endpoint did not persist"
out=$(cd "$ORACLE_REPO" && HOME="$ORACLE_HOME" "$LLL_ABS" config set web_url ftp://wrong 2>&1) && fail "accepted invalid web URL"
assert_contains "$out" 'http://' "invalid web URL explains supported schemes"
out=$(cd "$ORACLE_REPO" && HOME="$ORACLE_HOME" "$LLL_ABS" config set web_url https://wrong extra 2>&1) && fail "accepted trailing config argument"
# Offline attach must not turn into false readiness after authentication.
out=$(cd "$ORACLE_REPO" && env -u LLL_TOKEN -u LLL_TEAM HOME="$ORACLE_HOME" LLL_URL=http://127.0.0.1:1 "$LLL_ABS" attach --key OFFLINE)
assert_contains "$out" 'saved local attachment only' 'offline attach distinguishes saved config'
assert_contains "$out" 'lll attach --key OFFLINE' 'offline attach gives explicit reconciliation'
assert_not_contains "$out" 'lll up' 'offline client recovery does not start a server'
[ "$(cat "$ORACLE_REPO/.lll.toml")" = 'team = "OFFLINE"' ] || fail 'explicit long key was changed'
out=$(cd "$ORACLE_REPO" && HOME="$ORACLE_HOME" "$LLL_ABS" attach --key '' 2>&1) && fail 'empty explicit attachment accepted'
assert_contains "$out" 'nonempty team key' 'empty key rejected before config mutation'
[ "$(cat "$ORACLE_REPO/.lll.toml")" = 'team = "OFFLINE"' ] || fail 'empty key changed attachment'
out=$(cd "$ORACLE_REPO" && env -u LLL_TOKEN -u LLL_TEAM -u LLL_URL HOME="$ORACLE_HOME" "$LLL_ABS" login --url "$URL" --email e2e-agent@lll.test --password e2e-agent-pass-123)
assert_contains "$out" 'team OFFLINE is missing' "login verifies attached team"
assert_not_contains "$out" 'ready:' "missing team is not ready"
(cd "$ORACLE_REPO" && env -u LLL_TOKEN -u LLL_TEAM -u LLL_URL HOME="$ORACLE_HOME" "$LLL_ABS" attach --key OFFLINE >/dev/null)
out=$(cd "$ORACLE_REPO" && env -u LLL_TOKEN -u LLL_TEAM -u LLL_URL HOME="$ORACLE_HOME" "$LLL_ABS" issue create 'Recovered offline attachment')
assert_contains "$out" 'OFFLINE-1' "explicit recovery makes team usable"
# Each create takes a positional name or --name; mixed forms fail before mutation.
LLL_TEAM=POS "$LIN" project create 'Oracle project' >/dev/null
LLL_TEAM=POS "$LIN" label create 'oracle-label' >/dev/null
for noun in project label member; do
  out=$(LLL_TEAM=POS "$LIN" "$noun" create 'Ambiguous oracle' --name 'Other name' 2>&1) && fail "$noun accepted ambiguous name"
  assert_contains "$out" 'not both' "$noun rejects name ambiguity"
done
out=$(LLL_TEAM=POS "$LIN" issue create 'Named priority oracle' --priority high --label oracle-label --project 'Oracle project' --json)
[ "$(printf '%s' "$out" | jq -r .priority)" = 2 ] || fail 'named priority did not store high'
# Real colleague credentials work in a separate HOME and an existing invite cannot reset them.
"$LIN" member create --confirm-admin oracle-colleague --email oracle-colleague@lll.test --password oracle-colleague-pass-123 >/dev/null
out=$(env -u LLL_TOKEN HOME="$DATA_DIR/oracle-colleague-home" "$LIN" login --url "$URL" --email oracle-colleague@lll.test --password oracle-colleague-pass-123)
assert_contains "$out" 'logged in as oracle-colleague' 'explicit colleague credentials authenticate'
out=$(LLL_ADMIN_EMAIL=admin@local.dev LLL_ADMIN_PASSWORD=admin-local-123 "$LIN" member invite --confirm-admin oracle-colleague --email oracle-colleague@lll.test 2>&1) && fail 'invite silently reset an existing colleague'
assert_contains "$out" 'member set-password oracle-colleague --email' 'existing invite gives recovery'
# Alphanumeric and hyphenated keys infer without ambiguity; conflicting prefixes refuse.
"$LIN" team create --key DX2 -n 'Oracle digits' >/dev/null
LLL_TEAM=DX2 "$LIN" issue create 'Digits infer' >/dev/null
git -C "$ORACLE_REPO" switch -c dx2-1-digits -q
out=$(cd "$ORACLE_REPO" && LLL_URL="$URL" "$LLL_ABS" issue view)
assert_contains "$out" 'DX2-1' 'alphanumeric branch inference'
(cd "$ORACLE_REPO" && LLL_URL="$URL" "$LLL_ABS" issue comment -b 'Alphanumeric branch comment' >/dev/null)
"$LIN" team create --key DX2-1 -n 'Ambiguous prefix' >/dev/null
LLL_TEAM=DX2-1 "$LIN" issue create 'Nested prefix' >/dev/null
git -C "$ORACLE_REPO" switch -c dx2-1-1-title -q
out=$(cd "$ORACLE_REPO" && LLL_URL="$URL" "$LLL_ABS" issue start 2>&1) && fail 'ambiguous branch selected an issue'
assert_contains "$out" 'ambiguous' 'ambiguous branch requires explicit ID'

# Account switches replace the token and ignore legacy identity configuration.
out=$(cd "$ORACLE_REPO" && env -u LLL_TOKEN -u LLL_ME HOME="$ORACLE_HOME" "$LLL_ABS" login --url "$URL" --email oracle-colleague@lll.test --password oracle-colleague-pass-123)
assert_contains "$out" 'logged in as oracle-colleague' 'login switches the authenticated identity'
assert_not_contains "$out" 'configured me' 'legacy identity config is ignored'
"$LIN" board url >"$DATA_DIR/board-stdout" 2>"$DATA_DIR/board-stderr" && fail 'board accepted an unknown subcommand'
[ ! -s "$DATA_DIR/board-stdout" ] || fail 'command errors contaminate stdout'
assert_contains "$(cat "$DATA_DIR/board-stderr")" 'unexpected argument' 'board classifies a positional argument accurately'
assert_contains "$(cat "$DATA_DIR/board-stderr")" 'lll board [-w]' 'board names canonical usage'
# A normal authenticated member can invite a new colleague; reset is separate.
out=$(env -u LLL_ADMIN_EMAIL -u LLL_ADMIN_PASSWORD "$LIN" member invite --confirm-admin oracle-invited --email oracle-invited@lll.test 2>&1)
assert_contains "$out" 'invited oracle-invited' 'member token can invite a new colleague'

# Invocation-only --team works consistently without rewriting config.
env LLL_URL="$URL" LLL_TEAM=ENG python3 - "$LLL_ABS" <<'PY_SCOPE'
import json, os, pathlib, subprocess, sys
binary = sys.argv[1]
def run(*args):
    return subprocess.check_output([binary, *args], text=True)
def record(*args):
    return json.loads(run(*args))
paths = [pathlib.Path('.lll.toml'), pathlib.Path.home()/'.config/lll/lll.toml']
before = [(p.exists(), p.read_bytes() if p.exists() else None) for p in paths]
for key in ('SCA', 'SCB'):
    run('team', 'create', '--key', key, '-n', key)
run('project', 'create', 'Shared scope project', '--team', 'SCB')
run('label', 'create', 'scope-label', '--team=SCB')
issue = record('issue', 'create', 'Scoped issue', '--project', 'Shared scope project', '--label', 'scope-label', '--team', 'SCB', '--json')
assert issue['expand']['team']['key'] == 'SCB'
key = 'SCB-' + str(issue['number'])
assert record('issue', 'view', key, '--team', 'SCA', '--json')['id'] == issue['id']
run('issue', 'update', key, '--team', 'SCA', '--description', '--team')
assert record('issue', 'view', key, '--json')['description'] == '--team'
assert len(record('issue', 'list', '--team', 'SCB', '--json')['items']) == 1
assert record('issue', 'list', '--team', 'SCA', '--json')['items'] == []
assert all(i['team'] != issue['team'] for i in record('issue', 'list', '--json')['items'])
assert len(record('project', 'list', '--team', 'SCB', '--json')['items']) == 1
assert len(record('label', 'list', '--team', 'SCB', '--json')['items']) == 1
run('project', 'edit', 'Shared scope project', '-n', 'Scoped rename', '--team', 'SCB')
assert 'Scoped rename' in run('project', 'view', 'Scoped rename', '--team', 'SCB')
run('doc', 'new', '-s', 'scope-finding', '-t', 'Scoped finding', '-k', 'finding', '-a', 'scope-label', '--paths', 'src/cache', '-b', 'scope body', '--team', 'SCB')
assert record('doc', 'view', 'scope-finding', '--team', 'SCB', '--json')['body'] == 'scope body'
assert 'scope-finding' in run('finding', 'near', 'src/cache/file.lis', '--team', 'SCB')
assert 'scope-finding' not in run('finding', 'list', '--team', 'SCA')
run('doc', 'delete', 'scope-finding', '--yes', '--team', 'SCB')
run('label', 'delete', 'scope-label', '--force', '--team', 'SCB')
run('project', 'delete', 'Scoped rename', '--force', '--team', 'SCB')
assert before == [(p.exists(), p.read_bytes() if p.exists() else None) for p in paths]
PY_SCOPE

# Concurrent callers must not read the same maximum number before insertion.
# Exercise both CLI and raw API callers; explicit duplicate-number rejection
# is covered earlier, so the unique constraint remains part of the contract.
python3 - "$LLL_ABS" <<'PY_RACE'
import concurrent.futures, json, os, subprocess, sys, urllib.request
binary = sys.argv[1]
def cli(*args):
    result = subprocess.run([binary, *args], text=True, capture_output=True, timeout=30)
    assert result.returncode == 0, (args, result.stderr)
    return result.stdout
cli('team', 'create', '--key', 'RACE', '-n', 'Concurrent allocation')
def create_cli(index):
    return json.loads(cli('issue', 'create', f'Parallel CLI {index}', '--team', 'RACE', '--json'))
with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
    created = list(pool.map(create_cli, range(32)))
team_id = created[0]['team']
def create_api(index):
    request = urllib.request.Request(os.environ['LLL_URL']+'/api/collections/issues/records',
        data=json.dumps({'team': team_id, 'title': f'Parallel API {index}', 'state': 'todo'}).encode(),
        headers={'Authorization': 'Bearer '+os.environ['LLL_TOKEN'], 'Content-Type': 'application/json'})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)
with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
    created += list(pool.map(create_api, range(8)))
assert len({row['id'] for row in created}) == 40
assert sorted(row['number'] for row in created) == list(range(1, 41))
final = json.loads(cli('issue', 'list', '--team', 'RACE', '--limit', '100', '--json'))['items']
assert {row['id'] for row in final} == {row['id'] for row in created}
print('Concurrent CLI/API allocation: 40 successful creates, 40 unique IDs and numbers')
PY_RACE

# LLL-408: the raw passthrough. A member token rides the configured url and
# token with no extra wiring: body on stdout, status line on stderr,
# non-200s printed as the response they were, and --schema naming the
# collections from the migrations' end state. API writes authenticate as
# the same member as the CLI fixtures.
API_CALL=(LLL_URL=$URL LLL_TOKEN="$BRYAN_TOK")
API_FIXTURE=$(env "${API_CALL[@]}" "$LIN" issue create 'api passthrough fixture' --team ENG --json)
API_ISSUE_ID=$(printf '%s' "$API_FIXTURE" | jq -r .id)
# A compound filter rides URL-encoded: raw & would split the query string,
# which is exactly the trap a hand-rolled curl falls into and lll api shows as-is.
out=$(env "${API_CALL[@]}" "$LIN" api GET "/api/collections/issues/records?filter=(state='todo'%26%26title~'passthrough')" 2>"$DATA_DIR/api-status")
assert_contains "$out" '"items"' "api GET prints the JSON body"
assert_contains "$out" 'api passthrough fixture' "api GET compound filter matches the fixture"
assert_contains "$(cat "$DATA_DIR/api-status")" "200" "api GET prints the status line on stderr"
status=$(env "${API_CALL[@]}" "$LIN" api GET /api/collections/definitely-not-a-collection/records 2>&1 >/dev/null)
assert_contains "$status" "404" "api prints a 404 as the response it was"
created=$(env "${API_CALL[@]}" "$LIN" api POST "/api/collections/comments/records" --body "{\"issue\":\"$API_ISSUE_ID\",\"body\":\"posted through lll api\"}")
assert_contains "$created" 'posted through lll api' "api POST --body creates a record"
schema_out=$(env "${API_CALL[@]}" "$LIN" api --schema)
for api_c in issues members comments labels projects teams; do
  assert_contains "$schema_out" "## $api_c " "api --schema names $api_c"
done
assert_contains "$schema_out" "Rules:" "api --schema carries the access rules"

# --- web board (own ephemeral PB; see e2e_web.sh) ---
python3 "$REPO_ROOT"/scripts/test_doc_pagination.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_issue_since.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_issue_activity.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_project_cascade.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_export_import.py "$LLL_ABS" "$URL"
python3 "$REPO_ROOT"/scripts/test_import_github.py "$LLL_ABS" "$URL"
# A fresh superuser token: the mid-suite restart retired the earlier one.
LLL_TEST_SUPERUSER_TOKEN=$(pb_superuser_token "$URL") \
  python3 "$REPO_ROOT"/scripts/test_claims_live.py "$LLL_ABS" "$URL"
# LLL-615: the watch, claim and bot answers 'lll watch --help' and
# 'lll bot rotate --help' give scripts.
LLL_TEST_SUPERUSER_TOKEN=$(pb_superuser_token "$URL") \
  python3 "$REPO_ROOT"/scripts/test_watch_contracts.py "$LLL_ABS" "$URL"
# LLL-385: seed is outside build/test/e2e, so it broke for five days under a
# green gate. Here rather than in `test` because it needs the built binary.
python3 "$REPO_ROOT"/scripts/test_seed.py

# LLL-435: api_schema.lis is generated from the migrations' end state and
# nothing compared the two — it described a schema the server does not have
# through two releases (members kind/owner, the whole webhooks collection)
# under a green gate. Same placement as test_seed.py: it needs the built
# binary and boots its own throwaway board.
python3 "$REPO_ROOT"/scripts/gen_api_schema.py --check

if [ "$E2E_PART" = all ]; then
  # --- web board (own ephemeral PB; see e2e_web.sh) ---
  HOME="$E2E_REAL_HOME" "$REPO_ROOT"/scripts/e2e_web.sh

  # --- lll up runner (own ephemeral PB; see e2e_up.sh) ---
  HOME="$E2E_REAL_HOME" "$REPO_ROOT"/scripts/e2e_up.sh
fi
