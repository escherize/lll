#!/usr/bin/env bash
# e2e: the `lll up` web board against an ephemeral PocketBase.
# Covers: board page grouped by the six states with cards in the right
# columns, issue page (detail, comments, forms), the app shell's rail (one
# template, same on every page, absent from every broadcast), actions
# (/create, /state,
# /comment) persisting to PB and visible via the CLI, server-side validation,
# the /events SSE stream emitting datastar-patch-elements frames on
# CLI-driven changes (board scope and issue scope), workspace-wide favorites
# patching the rail's own group on every open page, static CSS serving, and —
# when playwright-cli is available — a real-browser check that a CLI-created
# issue appears on an open board without reload, and the zero-JavaScript
# /issues table (server-side sort and filter through query params, honest row
# count, bad params degrading to the flash strip), /search filtering as it is
# typed (results patched in with no page load, the address bar following the
# query, the X clearing both), the /projects list with its rail row, issue
# counts and project filter on /issues, the create-more dialog keeping
# its state through back-to-back creates (task-159), and the board ordering
# picker (?order=, TASK-209: per-column server-side ordering, order-scoped
# SSE morphs, positional drops disabled off-manual).
# Standalone (boots its own PB), also invoked by e2e.sh.
set -euo pipefail
# A Linux/release artifact can exercise exactly this suite without Lisette.
LIN=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --prebuilt)
      [ "$#" -ge 2 ] && [ -x "$2" ] || { echo "--prebuilt requires an executable" >&2; exit 2; }
      LIN=$(python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$2")
      shift 2 ;;
    --require-browser)
      command -v playwright-cli >/dev/null || { echo "browser verification requires playwright-cli" >&2; exit 1; }
      shift ;;
    *) echo "usage: bash scripts/e2e_web.sh [--prebuilt BINARY] [--require-browser]" >&2; exit 2 ;;
  esac
done
. "$(dirname "$0")/lib.sh"   # Resolve user paths before this changes directory.
e2e_begin

PB_PORT=$(free_port 20000 39999)
WEB_PORT=$(free_port 40000 59999)
export LLL_URL="http://127.0.0.1:$PB_PORT"
export LLL_TEAM=ENG
WEB="http://127.0.0.1:$WEB_PORT"
# --- TASK-182: the board is gated --------------------------------------------
# Every route — pages, POSTs, /events, /static — answers only requests that
# carry the board token. The suite pins its own (LLL_BOARD_TOKEN) so the
# assertions are deterministic; the generated-token path (a fresh token per
# boot, printed as a login URL in the banner) is e2e_up.sh's section. The
# cookie is the browser's one login; wcurl is every authenticated request
# below. Anonymous curls stay plain `curl`.
BOARD_TOKEN=lll-web-e2e-board-token
BOARD_COOKIE="Cookie: lll_board=$BOARD_TOKEN"
# -L: the bare board/issue/search paths 303 to their team-routed twins
# (/t/ENG/..., TASK-198); every authenticated fetch follows the hop. The
# redirect itself is asserted in the TASK-198 section below.
# Origin: the board refuses any non-GET without its own Origin (LLL-630),
# as a browser on the board's page would send.
WCURL=(curl -L -H "$BOARD_COOKIE" -H "Origin: $WEB")
wcurl() { "${WCURL[@]}" "$@"; }

# A board WRITE, judged (LLL-393). The same bargain lib.sh's seed() makes for
# fixture writes, and for the same reason its comment gives: a write that is
# "lost in a pipeline or an `|| true`" leaves the fixture absent, and the
# assertion it was setting up fails several sections later blaming a feature
# that is fine.
#
# `wcurl -sf -X POST ... >/dev/null` lost both halves. `-f` throws the body
# away, so a refusal explains nothing; discarding the exit status meant the
# suite simply carried on. CI then reported "creating a member from /settings
# did not persist" about a member the board had declined to create, with
# nothing anywhere saying why it declined.
#
# So: no -f, ask for the status explicitly, and put the board's own body in the
# failure. Reads do NOT go through this - they are asserted on directly, which
# is the same line seed() draws.
#
# Handled refusals come back 200 with a flash fragment, so the cases that
# deliberately provoke one still pass through here untouched; a non-2xx is the
# unexpected refusal this exists to name.
web_post() { # label url curl-args... -> the response body
  local label=$1 url=$2 out status=0 code
  shift 2
  out=$("${WCURL[@]}" -sS -w '\n%{http_code}' -X POST "$url" "$@" 2>&1) || status=$?
  code=${out##*$'\n'}
  out=${out%$'\n'*}
  [ "$status" = 0 ] || fail "$label never reached the board (curl exit $status): $out"
  case "$code" in
    2*) ;;
    *) fail "$label was refused with HTTP $code: $out" ;;
  esac
  printf '%s' "$out"
}
# Background streams launch WCURL directly: a trapped shell-function wrapper
# can outlive its tracked PID as an orphan curl, corrupting reused log files.
PB_LOG="$DATA_DIR/pb.log"
E2E_LOGS="$PB_LOG"
BROWSER_SESSION=$(python3 "$REPO_ROOT"/scripts/browser_session.py)

# PocketBase is embedded in lll; one `lll up` is both the database and the
# board this suite exercises. Built here because it has to exist first.
if [ -z "$LIN" ]; then
  (cd "$REPO_ROOT" && lis build >/dev/null)
  LIN="$REPO_ROOT/target/.lisette/bin/lll"
fi

# TASK-227 (the half of TASK-187 this suite never got): pin HOME for the rest
# of the run, AFTER lis build so the lis/go/mise caches under the real HOME
# stay warm. Without it every plain CLI call here read the developer's own
# ~/.config/lll/lll.toml - which on this machine names a member that does not
# exist in the scratch database. That was silent while an unmatched 'me' was
# accepted as anon; TASK-309 made it a refusal and this suite died at its
# first comment, naming the developer's own identity.
e2e_pin_home

# USER is pinned: a first boot seeds a member named after it (task-31), and
# the board assertions must not depend on who runs this suite. HOME is pinned
# because that first boot WRITES 'me' to the home config now (TASK-168).
env -u LLL_TOKEN LLL_WEB_URL="$WEB" LLL_BOARD_TOKEN="$BOARD_TOKEN" USER=e2e HOME="$E2E_HOME" "$LIN" up --no-open \
  --pb-dir "$DATA_DIR/pb_data" --port "$WEB_PORT" \
  </dev/null >"$PB_LOG" 2>&1 &
PB_PID=$!
CURL_PID=""
cleanup() { # exit-status
  # Diagnose first: e2e_diagnose reads the logs, and e2e_end deletes the
  # directory they live in (TASK-121). e2e_reap kills AND waits, so the
  # server is gone before its --pb-dir is (TASK-153).
  e2e_diagnose "$1"
  if command -v playwright-cli >/dev/null 2>&1; then
    playwright-cli -s="$BROWSER_SESSION" close >/dev/null 2>&1 || true
  fi
  e2e_reap "$CURL_PID" "${PANEL_PID:-}" "${OPS_SSE_PID:-}" "${ENG_SSE_PID:-}" "$PB_PID"
  e2e_end
}
e2e_trap_cleanup cleanup

# The column's section markup for a state, for asserting card placement.
column() { # html state
  printf '%s' "$1" | python3 -c '
import sys
html = sys.stdin.read()
state = sys.argv[1]
try:
    print(html.split(f"id=\"col-{state}\"")[1].split("</section>")[0])
except IndexError:
    pass
' "$2"
}

# A free-port probe releases its socket before startup. If another listener
# wins that race, up can relocate the board; a 200 from the planned URL then
# proves nothing about our process. Verify its post-bind announcement first.
python3 "$REPO_ROOT"/scripts/board_startup.py "$PB_LOG" "$WEB"
wait_ok "$LLL_URL/api/health" || fail "PocketBase did not start"

# --- TASK-181: the suite rides a member token --------------------------------
# The rules refuse tokenless requests now. The board itself keeps rendering
# because `lll up` defaults ITS process to the superuser token (the TASK-182
# handoff); the CLI verbs and the direct PB fixtures below use the member
# token a human login would get.
# TASK-317: the token decides identity and 'me' may only agree. The board
# booted as e2e (USER above) and renders its rail for that member, so the
# suite's token is e2e's too; pb_member_token finds the boot's record by
# name and gives it a password.
# The boot seeds that member a beat after /api/health answers; minting
# before it lands makes the helper create a second e2e and lose the race.
_su=$(pb_superuser_token "$LLL_URL")
for _ in $(seq 1 100); do
  curl -sf -G "$LLL_URL/api/collections/members/records" --data-urlencode "filter=(name='e2e')" \
    -H "Authorization: Bearer $_su" | jq -e '.items | length > 0' >/dev/null && break
  sleep 0.1
done
WEB_TOKEN=$(pb_member_token "$LLL_URL" e2e e2e@members.invalid web-e2e-pass-123) \
  || fail "bootstrapping the web e2e member token"
[ -n "$WEB_TOKEN" ] && [ "$WEB_TOKEN" != "null" ] || fail "pb_member_token returned no token"
export LLL_TOKEN="$WEB_TOKEN"
AUTH_HDR="Authorization: Bearer $WEB_TOKEN"

python3 "$REPO_ROOT"/scripts/test_login_discovery.py "$LIN" "$LLL_URL" "$WEB"

curl -sf -H "$AUTH_HDR" -X POST "$LLL_URL/api/collections/teams/records" \
  -H 'Content-Type: application/json' \
  -d '{"key":"ENG","name":"Engineering"}' >/dev/null || true   # lll up already created ENG

"$LIN" issue create -t "Web board issue" --priority 2 >/dev/null
"$LIN" issue create -t "Already in progress" >/dev/null
"$LIN" issue update ENG-2 --state in-progress >/dev/null
"$LIN" issue comment ENG-1 -b "seed comment" >/dev/null
# A member with no issues, for the filter-that-matches-nothing assertions:
# a valid value the catalogue can name, carrying zero board cards (task-116).
"$LIN" member add --confirm-admin -n "No Issues Here" >/dev/null

# the board came up with PocketBase above
wcurl -sf "$WEB/" >/dev/null || fail "lll up board did not start"

# --- TASK-182: the gate refuses the anonymous and admits the cookie ----------
anon_code=$(curl -s -o /dev/null -w '%{http_code}' "$WEB/")
[ "$anon_code" = "401" ] || fail "anonymous board fetch: expected 401, got $anon_code"
anon_page=$(curl -s "$WEB/")
assert_contains "$anon_page" "board_token" "401 page says how to get in"
assert_contains "$anon_page" "LLL_BOARD_TOKEN" "401 page names the env override"

# LLL-370: the page offers a field rather than only describing the token. The
# form carries no action, so it submits ?board_token= to whatever path was
# refused - the same handoff asserted below, reached by pasting instead of by
# hand-editing a URL. Assert the field NAME: it is what ties the two together,
# and a rename would silently produce a form that logs nobody in.
assert_contains "$anon_page" "<form method='get'" "401 page offers a form"
assert_contains "$anon_page" "name='board_token'" "the field submits the accepted parameter"
assert_contains "$anon_page" "type='submit'" "the form can be submitted"
assert_not_contains "$anon_page" "/static/" "the 401 page stays self-contained"

# A wrong paste must say so. Without this the form looks inert: the gate
# re-renders the same 401 and nothing on it acknowledges the attempt.
wrong_paste=$(curl -s -w '\n%{http_code}' "$WEB/?board_token=NOT_THE_BOARD_TOKEN")
assert_contains "$wrong_paste" "401" "a wrong token is still refused"
assert_contains "$wrong_paste" "not accepted" "a wrong token says it was not accepted"
assert_contains "$wrong_paste" "name='board_token'" "a wrong token leaves the form to retry in"
# And the anonymous page, which nobody submitted, must NOT accuse them.
assert_not_contains "$anon_page" "not accepted" "an untried 401 page reports no failure"

# A POST with no token is refused before any write happens.
anon_post=$(curl -s -o /dev/null -w '%{http_code}' -X POST -H "Origin: $WEB" \
  -d "key=ENG-1&body=anonymous comment" "$WEB/comment")
[ "$anon_post" = "401" ] || fail "anonymous POST: expected 401, got $anon_post"

# The SSE endpoint sits behind the same gate.
anon_sse=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$WEB/events?page=board")
[ "$anon_sse" = "401" ] || fail "anonymous /events: expected 401, got $anon_sse"

# Static assets too: the 401 page is self-contained, so nothing else serves.
anon_static=$(curl -s -o /dev/null -w '%{http_code}' "$WEB/static/theme.css")
[ "$anon_static" = "401" ] || fail "anonymous /static: expected 401, got $anon_static"

# The query param is the bootstrap handoff: a GET that logs in with it is
# handed the cookie and redirected to the same URL without the token, so the
# token does not linger in the address bar.
login=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$WEB/?board_token=$BOARD_TOKEN")
assert_contains "$login" "303" "query-param login redirects"
assert_contains "$login" "$WEB/" "redirect strips the token from the URL"
login_hdrs=$(curl -si "$WEB/?board_token=$BOARD_TOKEN")
assert_contains "$login_hdrs" "Set-Cookie: lll_board=$BOARD_TOKEN" \
  "query-param login sets the board cookie"
assert_not_contains "$login_hdrs" "board_token=$BOARD_TOKEN" "redirect URL drops the token"

# Reopening a handoff with a current cookie must still clean the URL. An
# obsolete query token also gets removed when the cookie admits the browser.
for query_token in "$BOARD_TOKEN" OBSOLETE_TOKEN; do
  repeat_login=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' \
    -H "$BOARD_COOKIE" "$WEB/t/ENG/?board_token=$query_token&order=priority")
  [ "$repeat_login" = "303 $WEB/t/ENG/?order=priority" ] \
    || fail "authenticated handoff did not strip token and preserve order"
done

# TASK-202: a stale cookie must not veto a valid ?board_token= (and the valid
# link refreshes the cookie); a stale cookie alone stays refused.
stale=$(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: lll_board=STALE_TOKEN_FROM_A_PAST_BOOT" "$WEB/?board_token=$BOARD_TOKEN")
[ "$stale" = "303" ] || fail "stale cookie + valid token: expected 303, got $stale"
curl -s -D - -o /dev/null -H "Cookie: lll_board=STALE_TOKEN_FROM_A_PAST_BOOT" "$WEB/?board_token=$BOARD_TOKEN" \
  | grep -qi "^set-cookie: lll_board=$BOARD_TOKEN" || fail "valid token did not refresh the stale cookie"
stale_only=$(curl -s -o /dev/null -w '%{http_code}' -H "Cookie: lll_board=STALE_TOKEN_FROM_A_PAST_BOOT" "$WEB/")
[ "$stale_only" = "401" ] || fail "stale cookie alone: expected 401, got $stale_only"

# With the cookie, the gate lets everything through — the first authenticated
# fetch below is the suite's own liveness probe.

# --- board page: six columns, cards in the right ones ---
board=$(wcurl -sf "$WEB/")
for state in backlog todo in-progress in-review done cancelled; do
  assert_contains "$board" "id=\"col-$state\"" "board has column $state"
done
assert_contains "$(column "$board" todo)" "ENG-1" "ENG-1 in todo column"
assert_contains "$(column "$board" todo)" "Web board issue" "ENG-1 title on card"
assert_contains "$(column "$board" in-progress)" "ENG-2" "ENG-2 in in-progress column"
assert_contains "$board" 'id="new-issue"' "board has new-issue form"
assert_contains "$board" "datastar" "board loads Datastar"
wcurl -sf "$WEB/static/theme.css" >/dev/null || fail "static css served"
# LLL-1047: the design specimens exist on `lll up --scratch` only.
[ "$(wcurl -s -o /dev/null -w '%{http_code}' "$WEB/_design")" = "404" ] || fail "a normal board serves /_design"

# LLL-1023: content validators revalidate assets without bypassing login.
for asset in theme.css datastar.js mermaid.min.js; do
  url="$WEB/static/$asset"
  headers=$(wcurl -sfI "$url")
  etag=$(printf '%s\n' "$headers" | tr -d '\r' | sed -n 's/^[Ee][Tt][Aa][Gg]: //p')
  [ -n "$etag" ] || fail "$asset has no ETag"
  printf '%s\n' "$headers" | grep -qi '^cache-control: no-cache' || fail "$asset must revalidate"
  conditional=$(wcurl -s -o /dev/null -w '%{http_code} %{size_download}' -H "If-None-Match: $etag" "$url")
  [ "$conditional" = "304 0" ] || fail "$asset conditional request: $conditional"
  stale=$(wcurl -s -o /dev/null -w '%{http_code}' -H 'If-None-Match: "obsolete"' "$url")
  [ "$stale" = "200" ] || fail "$asset stale validator: $stale"
  anonymous=$(curl -s -o /dev/null -w '%{http_code}' -H "If-None-Match: $etag" "$url")
  [ "$anonymous" = "401" ] || fail "$asset anonymous conditional request: $anonymous"
done


# --- card presentation: relative age + server-rendered hover preview ---
assert_contains "$board" 'class="age"' "cards carry an age row"
assert_contains "$board" "just now" "card age is relative"
assert_contains "$board" 'class="card-pop"' "cards carry a hover preview"

ENG1_ID=$("$LIN" issue view ENG-1 --json | jq -r '.id')
ENG2_ID=$("$LIN" issue view ENG-2 --json | jq -r '.id')
[ -n "$ENG1_ID" ] && [ -n "$ENG2_ID" ] || fail "resolving issue ids for snippet seeds"
seed "ENG-1 snippet description" -H "$AUTH_HDR" \
  -X PATCH "$LLL_URL/api/collections/issues/records/$ENG1_ID" \
  -H 'Content-Type: application/json' \
  -d '{"description":"First preview line.\n\nSecond preview line.\nThird line never previewed."}' >/dev/null
LONG_DESC=$(printf 'a%.0s' $(seq 1 200))
seed "ENG-2 long description" -H "$AUTH_HDR" \
  -X PATCH "$LLL_URL/api/collections/issues/records/$ENG2_ID" \
  -H 'Content-Type: application/json' \
  -d "{\"description\":\"$LONG_DESC\"}" >/dev/null

board=$(wcurl -sf "$WEB/")
assert_contains "$board" "First preview line. Second preview line." "snippet joins the first two non-empty lines"
assert_not_contains "$board" "Third line never previewed" "snippet drops lines past the second"
assert_contains "$board" "$(printf 'a%.0s' $(seq 1 159))…" "long snippet truncated with an ellipsis"
assert_not_contains "$board" "$LONG_DESC" "full long description stays off the board"

# --- issue page ---
issue=$(wcurl -sf "$WEB/issue/ENG-1")
assert_contains "$issue" 'id="issue-detail"' "issue page has detail"
assert_contains "$issue" "Web board issue" "issue page has title"
assert_contains "$issue" "seed comment" "issue page has seed comment"
assert_contains "$issue" 'id="comment-form"' "issue page has comment form"
assert_contains "$issue" 'id="state-form"' "issue page has state control"
wcurl -s -o /dev/null -w '%{http_code}' "$WEB/issue/ENG-99" | grep -q 404 \
  || fail "unknown issue is a 404"

# --- TASK-205: the work-site slot on the web surfaces -------------------------
# `issue start --branch` stamps work_branch/work_host/work_path; the props panel shows
# the whole site and the board hover shows the branch, both straight off the
# issue's own fields (so SSE morphs carry them for free). The fields are
# seeded the fixture way (a direct PATCH) — the start->stamp write path is
# e2e.sh's section. Without a claim the site is history and renders dimmed
# "(last seen)"; a claim row makes it current.
seed "ENG-2 work site" -H "$AUTH_HDR" \
  -X PATCH "$LLL_URL/api/collections/issues/records/$ENG2_ID" \
  -H 'Content-Type: application/json' \
  -d '{"work_branch":"eng-2-already-in-progress","work_host":"webhost","work_path":"/tmp/wt-eng-2"}' >/dev/null
issue=$(wcurl -sf "$WEB/issue/ENG-2")
assert_contains "$issue" '>Work</span>' "props panel has a Work row"
assert_contains "$issue" "eng-2-already-in-progress @ webhost:/tmp/wt-eng-2" "props panel shows the site"
assert_contains "$issue" "(last seen)" "an unclaimed site renders as last seen"
board=$(wcurl -sf "$WEB/")
assert_contains "$board" 'class="cp-work work-stale"' "hover preview carries the branch, dimmed"
assert_contains "$board" "eng-2-already-in-progress" "hover preview shows the branch"

# a claim makes the site current: no dimming on either surface
# The suite's own member holds it, so the release below is the holder's
# (LLL-512: anyone else would need force, and force leaves a comment).
W205_MID=$(curl -sf -G -H "$AUTH_HDR" "$LLL_URL/api/collections/members/records" \
  --data-urlencode "filter=(name='e2e')" | jq -r '.items[0].id')
# Raw fixtures preserve this issue's unrelated assignment; only superusers
# can create these directly (LLL-515). Member actions use /claim.
W205_CLAIM=$(seed "work-site claim" -H "Authorization: Bearer $_su" \
  -X POST "$LLL_URL/api/collections/claims/records" \
  -H 'Content-Type: application/json' \
  -d "{\"issue\":\"$ENG2_ID\",\"member\":\"$W205_MID\"}" | jq -r '.id')
[ -n "$W205_CLAIM" ] && [ "$W205_CLAIM" != "null" ] || fail "seeding the work-site claim"
issue=$(wcurl -sf "$WEB/issue/ENG-2")
assert_contains "$issue" "eng-2-already-in-progress @ webhost:/tmp/wt-eng-2" "props panel keeps the site"
assert_not_contains "$issue" "(last seen)" "a claimed site is not dimmed"
board=$(wcurl -sf "$WEB/")
assert_contains "$board" 'class="cp-work"' "hover branch is undimmed while claimed"
# put the claim back so later sections see the board they always saw; a
# claim leaves through /release, since direct DELETE is superuser-only (LLL-512)
seed "releasing the work-site claim" -H "$AUTH_HDR" \
  -X POST "$LLL_URL/api/lll/issues/$ENG2_ID/release" \
  -H 'Content-Type: application/json' \
  -d "{\"claim_id\":\"$W205_CLAIM\"}" >/dev/null

# --- app shell: one rail template, the same on every page (task-81) ---
# The <nav id="rail"> block, for diffing one page's shell against another's.
rail() { # html
  printf '%s' "$1" | python3 -c '
import sys
html = sys.stdin.read()
try:
    print(html.split("<nav id=\"rail\"")[1].split("</nav>")[0])
except IndexError:
    pass
'
}
board=$(wcurl -sf "$WEB/")
board_rail=$(rail "$board")
[ -n "$board_rail" ] || fail "board page has no rail"
[ "$board_rail" = "$(rail "$issue")" ] || fail "the rail differs between the board and issue pages:
$(diff <(printf '%s' "$board_rail") <(rail "$issue") || true)"
assert_contains "$board_rail" 'href="/t/ENG/?assignee=e2e"' \
  "rail has a My issues row (the board's own URL encoding, team-routed)"
assert_contains "$board_rail" 'id="rail-views"' "rail carries the saved views group"
# The version is a build literal (src/buildinfo/version.lis); the CLI e2e
# checks it against lisette.toml. Match the footer to this binary's version
# so the assertion stays valid across release bumps.
assert_contains "$board_rail" "v$("$LIN" --version | sed 's/^lll //')" \
  "rail footer carries the version"

# The FAVORITES group ships in the rail even when empty, and says out loud
# that a star belongs to the workspace — auth is deferred (task-32), so the
# UI must not imply these are private.
assert_contains "$board_rail" 'id="rail-favorites"' "rail carries the favorites group"
assert_contains "$board_rail" "Shared by everyone here" "favorites are labelled shared, not personal"
assert_contains "$board_rail" "Star an issue to pin it here for the whole workspace." \
  "empty favorites group explains the star"

# My issues is a URL, not a special mode: the rail row is the board at
# /?assignee=e2e (the board's own query-param encoding — there is no
# ?mine=1 any more). The page marks the row current and seeds the chip the
# URL implies.
mine=$(wcurl -sf "$WEB/?assignee=e2e")
assert_contains "$mine" '<a data-g="m" href="/t/ENG/?assignee=e2e" title="Issues assigned to e2e" class="active" aria-current="page">' \
  "the My issues URL marks the My issues row current"
assert_contains "$mine" 'data-signals:flt="[&#34;assignee:e2e&#34;]"' \
  "the My issues URL seeds the assignee filter chip"
# ...and because the columns are server-filtered by the URL's filter, an
# issue outside the filter is absent from the fragment entirely — the
# client-side $flt data-show guard exists for the SSE morphs, not the
# first paint.
mine_todo=$(column "$mine" todo)
assert_contains "$mine_todo" "Todo" "the URL-filtered board still renders its todo column"
assert_not_contains "$mine_todo" "ENG-1" "a URL-filtered board filters its own columns"

# A filter whose valid value matches nothing still renders its chip (active,
# count 0) and the bar says so out loud — the rescue affordance lives
# wherever the URL can point. "No Issues Here" is a real member; the board
# just carries no card for them (task-116's ?mine=1 scenario).
nomatch=$(wcurl -sf "$WEB/?assignee=No+Issues+Here")
assert_contains "$nomatch" 'No issues match these filters.' \
  "a filter matching nothing says so in the filter bar"
assert_contains "$nomatch" '<span class="dim">Assignee</span> No Issues Here <svg' \
  "a filter matching nothing still renders its own chip"

# A value the catalogue cannot name is dropped with a readable flash, never
# a 500 and never a silently half-applied filter.
nomember=$(wcurl -sf "$WEB/?assignee=nobody")
assert_contains "$nomember" "no member named &#39;nobody&#39;" \
  "an unknown assignee is said out loud in the flash"


# Hidden lanes ride the same URL: ?hide=done hides the done lane, and the
# lane's hide signal is seeded from the query param, not localStorage.
hidden=$(wcurl -sf "$WEB/?hide=done")
unhidden=$(wcurl -sf "$WEB/")
assert_contains "$unhidden" 'class="main"' "an unhidden board renders no lane hidden"
assert_not_contains "$unhidden" 'class="main hc-done"' \
  "the done lane is present on an unhidden board"
# The binding expression for the hidden class is rendered on every board;
# what differs is the class attribute and the seeded signal value.
assert_contains "$unhidden" "'hc-done': \$hide_done" "the lane's hide binding exists"
assert_contains "$hidden" "\$hide_done = true" "?hide=done seeds the lane's hide signal"

# LLL-375: the browser's saved view rides a cookie the server reads, so the
# bare board URL — the way anyone opens it — paints the hidden lanes on the
# FIRST render, where the old localStorage restore painted them second.
viewed=$(curl -sf -H "Cookie: lll_board=$BOARD_TOKEN; lll_view_ENG=done" "$WEB/t/ENG/")
assert_contains "$viewed" 'class="main hc-done"' \
  "a saved-view cookie hides the lane on the first paint"
assert_not_contains "$viewed" "location.replace" \
  "a cookie-restored board embeds no localStorage redirect"
assert_contains "$unhidden" "lllView" \
  "a browser with no view cookie still carries the one-time migration hook"
viewed_multi=$(curl -sf -H "Cookie: lll_board=$BOARD_TOKEN; lll_view_ENG=done%2Ctodo" "$WEB/t/ENG/")
assert_contains "$viewed_multi" 'class="main hc-done hc-todo"' \
  "the saved view may hide several lanes"
urlwins=$(curl -sf -H "Cookie: lll_board=$BOARD_TOKEN; lll_view_ENG=todo" "$WEB/t/ENG/?hide=done")
assert_contains "$urlwins" 'class="main hc-done"' "an explicit ?hide= still wins over the cookie"
curl -s -D - -o /dev/null -H "Cookie: lll_board=$BOARD_TOKEN; lll_view_ENG=todo" "$WEB/t/ENG/?hide=done" \
  | grep -qi "^set-cookie: lll_view_ENG=done" \
  || fail "an explicit ?hide= did not rewrite the saved-view cookie"
# A slug the catalogue cannot name is dropped silently — there is no URL to
# fix, so a renamed state must not become a permanent flash.
stale_slug=$(curl -sf -H "Cookie: lll_board=$BOARD_TOKEN; lll_view_ENG=bogus,done" "$WEB/t/ENG/")
assert_contains "$stale_slug" 'class="main hc-done"' "a stale slug in the cookie is dropped silently"
assert_contains "$stale_slug" '<div id="flash" class="flash" hidden role="alert" aria-atomic="true">' \
  "a stale cookie slug raises no flash"
# Any other param'd URL is a full view statement (TASK-94): it clears the
# cookie; an explicit empty ?hide= clears it too.
curl -s -D - -o /dev/null -H "Cookie: lll_board=$BOARD_TOKEN; lll_view_ENG=done" "$WEB/t/ENG/?state=todo" \
  | grep -qi "^set-cookie: lll_view_ENG=;" || fail "a param'd URL without hide did not clear the saved view"
curl -s -D - -o /dev/null -H "Cookie: lll_board=$BOARD_TOKEN; lll_view_ENG=done" "$WEB/t/ENG/?hide=" \
  | grep -qi "^set-cookie: lll_view_ENG=;" || fail "an explicit empty ?hide= did not clear the saved view"
# Saving a view makes it the browser's view: the POST writes the same cookie
# a board GET would, so a bare reload honors what was just saved.
curl -s -D - -o /dev/null -X POST "$WEB/views/save" -H "$BOARD_COOKIE" -H "Origin: $WEB" \
  --data-urlencode "name=Cookie probe" --data-urlencode "team=ENG" \
  --data-urlencode "query=?hide=todo" \
  | grep -qi "^set-cookie: lll_view_ENG=todo" \
  || fail "saving a view did not write the saved-view cookie"
# The query lives in the URL, so a result is shareable and curl-able.
search_results() { # html
  python3 - "$1" <<'PY'
import sys
html = sys.argv[1]
marker = '<div id="search-results"'
if marker in html:
    print(html.split(marker, 1)[1].split('</body>', 1)[0])
PY
}
search=$(wcurl -sf "$WEB/search?q=Already")
search_body=$(search_results "$search")
assert_contains "$search_body" "ENG-2" "search finds the matching issue"
assert_contains "$search_body" "<mark>Already</mark> in progress" "search result highlights the title"
# The proof that this is not the board's client-side filter: a non-matching
# issue is ABSENT from the results markup, not shipped and hidden with CSS.
# Scope to #search-results so static example keys in #cmdk-agent-text do not
# masquerade as a search hit.
assert_not_contains "$search_body" "ENG-1" "search omits non-matching issues from the markup"
assert_not_contains "$search_body" "Web board issue" "search omits non-matching issue titles from the markup"
assert_contains "$search" 'value="Already"' "the query round-trips into the field"
assert_not_contains "$search" 'id="board"' "search results are not the board fragment"
assert_not_contains "$search" "/events" "the search page opens no SSE stream to be morphed by"
assert_contains "$board_rail" 'href="/t/ENG/search"' "rail has a Search row"
assert_contains "$(rail "$search")" 'href="/t/ENG/search" class="active" aria-current="page"' \
  "the search page marks its own rail row current"
empty=$(wcurl -sf "$WEB/search?q=zzzznope")
empty_body=$(search_results "$empty")
assert_contains "$empty_body" "matches <b>zzzznope</b>" "an empty result says so"
assert_not_contains "$empty_body" "ENG-1" "an empty result lists nothing"
assert_not_contains "$empty_body" "Web board issue" "an empty result lists no issue title"
assert_contains "$(wcurl -sf "$WEB/search")" 'class="search-bar"' \
  "/search with no query still renders the field"

# Typing (task-110) asks the SAME handler for the results fragment alone, as
# one datastar-patch-elements event, so the list on screen and the list that
# URL serves are rendered from one q by one code path.
assert_contains "$search" "data-bind:q" "the field binds the query to a signal"
assert_contains "$search" 'class="search-clear" href="/t/ENG/search"' \
  "the field carries an X back to the empty page"
frag=$(wcurl -sf "$WEB/search?fragment=1&q=Already")
assert_contains "$frag" "event: datastar-patch-elements" \
  "the live fragment is a datastar patch"
assert_contains "$frag" 'id="search-results"' \
  "the live fragment patches the results by id"
assert_contains "$frag" "ENG-2" "the live fragment carries the match"
assert_not_contains "$frag" "ENG-1" "the live fragment omits non-matching issues"
assert_not_contains "$frag" 'class="rail"' "the live fragment is not a whole page"
assert_contains "$(wcurl -sf "$WEB/search?fragment=1")" "Searches every issue" \
  "the live fragment with an empty query is the empty state"

# --- actions persist to PB and show via the CLI ---
out=$(wcurl -s -w '\n%{http_code}' -X POST \
  -d "title=Created from the board&state=todo" -d team=ENG "$WEB/create")
printf '%s' "$out" | tail -1 | grep -q 200 || fail "/create should return 200"
assert_contains "$out" 'id="flash" class="flash" hidden' "/create success clears flash"
out=$("$LIN" issue list)
assert_contains "$out" "Created from the board" "web-created issue in lll issue list"

code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  -d "key=ENG-3&state=in-review" "$WEB/state")
[ "$code" = 200 ] || fail "/state returned $code, want 200"
out=$("$LIN" issue view ENG-3)
assert_contains "$out" "in-review" "web state change in lll issue view"
board=$(wcurl -sf "$WEB/")
assert_contains "$(column "$board" in-review)" "ENG-3" "ENG-3 moved to in-review column"

code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  -d "key=ENG-3&body=comment from the board" "$WEB/comment")
[ "$code" = 200 ] || fail "/comment returned $code, want 200"
out=$("$LIN" issue comment ENG-3)
assert_contains "$out" "comment from the board" "web comment in lll issue comment"

# --- issue detail editing: /priority and /title persist, validate, render ---
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  -d "key=ENG-3&priority=urgent" "$WEB/priority")
[ "$code" = 200 ] || fail "/priority returned $code, want 200"
out=$("$LIN" issue view ENG-3)
assert_contains "$out" "Priority:  urgent" "web priority change in lll issue view"

out=$(wcurl -s -X POST -d "key=ENG-3&priority=bogus" "$WEB/priority")
assert_contains "$out" "unknown priority &#39;bogus&#39;" "bogus priority message"
out=$(wcurl -s -X POST -d "key=ENG-99&priority=high" "$WEB/priority")
assert_contains "$out" "not found" "/priority unknown issue message"

code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode "title=Renamed from the board" \
  "$WEB/title")
[ "$code" = 200 ] || fail "/title returned $code, want 200"
out=$("$LIN" issue view ENG-3)
assert_contains "$out" "ENG-3 Renamed from the board" "web title change in lll issue view"

out=$(wcurl -s -X POST --data-urlencode "key=ENG-3" --data-urlencode "title=  " "$WEB/title")
assert_contains "$out" "title is required" "blank title message"
out=$("$LIN" issue view ENG-3)
assert_contains "$out" "ENG-3 Renamed from the board" "blank title left the title alone"

# titles with JSON-hostile characters survive the round trip
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode 'title=Quote " and \ slash' \
  "$WEB/title")
[ "$code" = 200 ] || fail "/title with quotes returned $code, want 200"
out=$("$LIN" issue view ENG-3)
assert_contains "$out" 'Quote " and \ slash' "quoted title persisted verbatim"

# --- /description (LLL-784): the board's editor, guarded by the source it opened from ---
desc_of() { "$LIN" issue view ENG-3 --json | python3 -c 'import json,sys; sys.stdout.write(json.load(sys.stdin)["description"])'; }
base=$(desc_of)
# The editor opens from ?description: the source alone, not the rendered page.
[ "$(wcurl -sf "$WEB/issue/ENG-3?description")" = "$base" ] || fail "?description did not return the stored source"
# A browser submits textarea newlines as CRLF; the stored body is LF.
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode "base=$base" \
  --data-urlencode "description=$(printf 'Line one\r\nLine two')" "$WEB/description")
[ "$code" = 200 ] || fail "/description returned $code, want 200"
[ "$(desc_of)" = "$(printf 'Line one\nLine two')" ] || fail "board description not stored as LF: $(desc_of | od -c | head -2)"
# Another field moving does not make the editor's base stale.
"$LIN" issue update ENG-3 --emoji 🧪 >/dev/null
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode "base=$(printf 'Line one\r\nLine two')" \
  --data-urlencode "description=Second save" "$WEB/description")
[ "$code" = 200 ] || fail "/description after a title edit returned $code, want 200"
[ "$(desc_of)" = "Second save" ] || fail "description after a title edit: $(desc_of)"
# A base that no longer matches is refused, and the stored body is kept.
out=$(wcurl -s -X POST --data-urlencode "key=ENG-3" --data-urlencode "base=stale" \
  --data-urlencode "description=Clobber" "$WEB/description")
assert_contains "$out" "the description changed since you opened the editor" "stale description base refused"
[ "$(desc_of)" = "Second save" ] || fail "stale description save overwrote: $(desc_of)"

# --- /emoji: the picker's write path, including the way back to none ---
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode "emoji=🚀" "$WEB/emoji")
[ "$code" = 200 ] || fail "/emoji returned $code, want 200"
out=$("$LIN" issue view ENG-3)
assert_contains "$out" "Emoji:     🚀" "web emoji change in lll issue view"

# A picker with no way back to none is a trap: an empty value clears it.
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode "emoji=" "$WEB/emoji")
[ "$code" = 200 ] || fail "/emoji clear returned $code, want 200"
out=$("$LIN" issue view ENG-3)
if printf '%s' "$out" | grep -q "^Emoji:"; then
  fail "empty emoji did not clear the marker"
fi

out=$(wcurl -s -X POST --data-urlencode "key=ENG-3" \
  --data-urlencode "emoji=not one emoji" "$WEB/emoji")
assert_contains "$out" "an issue takes one emoji" "sentence-shaped emoji rejected"
out=$(wcurl -s -X POST --data-urlencode "key=ENG-99" --data-urlencode "emoji=🚀" "$WEB/emoji")
assert_contains "$out" "not found" "/emoji unknown issue message"

# issue page markup: the picker ships with the page, searchable by name, and
# its chrome is sprite icons — the glyphs are only the candidates themselves.
issue=$(wcurl -sf "$WEB/issue/ENG-3")
assert_contains "$issue" 'id="emo-pop"' "issue page carries the emoji picker"
assert_contains "$issue" 'class="emo-trigger"' "properties panel has the picker trigger"
assert_contains "$issue" 'placeholder="Search by name"' "picker searches by name"
assert_contains "$issue" 'data-n="bug insect beetle broken"' "candidates carry search terms"
assert_contains "$issue" 'Remove emoji' "picker offers the way back to none"
assert_contains "$issue" 'href="#ic-close"' "picker chrome uses the shared sprite"
# The catalogue is page-only: a broadcast of #issue-detail must not carry it.
assert_contains "$(printf '%s' "$issue" | sed -n '/id="issue-detail"/,/<\/article>/p')" \
  "class=\"emo-trigger\"" "the trigger is inside the morph boundary"
if printf '%s' "$issue" | sed -n '/id="issue-detail"/,/<\/article>/p' | grep -q 'emo-cell'
then
  fail "the emoji grid leaked inside #issue-detail"
fi

# issue page markup: priority select (No priority label) + title editor
issue=$(wcurl -sf "$WEB/issue/ENG-3")
assert_contains "$issue" 'id="prio-form"' "issue page has priority control"
assert_contains "$issue" '>No priority</option>' "priority none reads No priority"
assert_contains "$issue" 'value="urgent" selected' "priority select reflects current value"
assert_contains "$issue" 'id="title-form"' "issue page has title editor"
board=$(wcurl -sf "$WEB/")
assert_contains "$board" 'Priority</span> No priority <span class="count">' \
  "board filter labels none as No priority (a navigation, not a button)"

# --- TASK-151: the issue page edits Assignee, Project and Labels ---
# The Properties panel gets the same controls the create dialog has: a
# select per scalar relation, chip checkboxes for the rel-multi. Every
# write below is re-verified by re-fetching the page — and the page only
# ever changes through the /events issue-detail broadcast, so those
# re-fetches are the repaint proof (AC#4); the POST itself answers with
# the flash strip alone.
"$LIN" project create -n "Panel Project" --status planned >/dev/null
"$LIN" label create -n "props-label" -c '#4cb782' >/dev/null
"$LIN" member add --confirm-admin -n "Panel Member" >/dev/null
PANEL_PROJECT=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/projects/records?perPage=200" \
  | jq -r '.items[] | select(.name=="Panel Project") | .id')
PANEL_MEMBER=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/members/records?perPage=200" \
  | jq -r '.items[] | select(.name=="Panel Member") | .id')
PANEL_LABEL=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/labels/records?perPage=200" \
  | jq -r '.items[] | select(.name=="props-label") | .id')
[ -n "$PANEL_PROJECT" ] && [ -n "$PANEL_MEMBER" ] && [ -n "$PANEL_LABEL" ] \
  || fail "resolving Panel fixtures (project/member/label) for the issue page tests"

# AC#1: POST /project moves ENG-3 into a project; the re-fetched page
# links the new project.
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode "project=$PANEL_PROJECT" "$WEB/project")
[ "$code" = 200 ] || fail "/project returned $code, want 200"
issue=$(wcurl -sf "$WEB/issue/ENG-3")
# LLL-426: the link carries the issue's OWN team, not the configured one.
assert_contains "$issue" 'href="/t/ENG/issues?project=Panel&#43;Project"' "issue page links the new project into its team"
assert_contains "$issue" "value=\"$PANEL_PROJECT\" selected" "project select reflects the move"
assert_contains "$("$LIN" issue view ENG-3)" "Project:   Panel Project" "POST /project persisted"

# AC#2: the assignee is changeable from the issue page, and back to none.
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode "assignee=$PANEL_MEMBER" "$WEB/assignee")
[ "$code" = 200 ] || fail "/assignee returned $code, want 200"
issue=$(wcurl -sf "$WEB/issue/ENG-3")
assert_contains "$issue" "value=\"$PANEL_MEMBER\" selected" "assignee select reflects the change"
assert_contains "$("$LIN" issue view ENG-3)" "Assignee:  Panel Member" "POST /assignee persisted"
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode "assignee=" "$WEB/assignee")
[ "$code" = 200 ] || fail "/assignee clear returned $code, want 200"
assert_contains "$("$LIN" issue view ENG-3)" "Assignee:  none" "empty assignee unassigns"

# The page renders all three editors from the catalogues.
issue=$(wcurl -sf "$WEB/issue/ENG-3")
assert_contains "$issue" 'id="assignee-form"' "issue page has an assignee select"
assert_contains "$issue" 'id="project-form"' "issue page has a project select"
assert_contains "$issue" 'id="labels-form"' "issue page has the label chips"

# AC#3: add a label, then remove it. Each chip posts only itself (LLL-519):
# `label` is its id, `on=true` adds and anything else removes.
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode "label=$PANEL_LABEL" --data-urlencode "on=true" "$WEB/labels")
[ "$code" = 200 ] || fail "/labels add returned $code, want 200"
issue=$(wcurl -sf "$WEB/issue/ENG-3")
assert_contains "$issue" ">props-label</span>" "the added label renders as a chip"
assert_contains "$issue" "value=\"$PANEL_LABEL\" checked" "the added label comes back checked"
assert_contains "$("$LIN" issue view ENG-3)" "Labels:    props-label" "POST /labels persisted"
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode "label=$PANEL_LABEL" --data-urlencode "on=false" "$WEB/labels")
[ "$code" = 200 ] || fail "/labels remove returned $code, want 200"
assert_contains "$("$LIN" issue view ENG-3)" "Labels:    none" "/labels on=false removed the label"
issue=$(wcurl -sf "$WEB/issue/ENG-3")
if printf '%s' "$issue" | grep -q "value=\"$PANEL_LABEL\" checked"; then
  fail "/labels on=false left the chip checked"
fi
assert_contains "$(wcurl -s -X POST --data-urlencode "key=ENG-3" "$WEB/labels")" \
  "got no label" "/labels without a label is refused, not read as clear-all"

# --- scalable label picker (TASK-207): the labels row defaults to the
# issue's own chips plus one "+" affordance; the full candidate list rides
# every render (so morphs re-carry it) but sits in a hidden panel, narrowed
# client-side by each candidate's lowercased data-n terms. Curl-level: the
# split between checked chips and unchecked candidates, and the terms.
"$LIN" label create -n "Picker-Extra" -c '#8d7ce6' >/dev/null
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST \
  --data-urlencode "key=ENG-3" --data-urlencode "label=$PANEL_LABEL" --data-urlencode "on=true" "$WEB/labels")
[ "$code" = 200 ] || fail "/labels picker re-add returned $code, want 200"
issue=$(wcurl -sf "$WEB/issue/ENG-3")
assert_contains "$issue" 'class="lab-add"' "labels row has the add affordance"
assert_contains "$issue" 'class="lab-pick"' "labels row carries the picker panel"
assert_contains "$issue" 'data-bind:lab_q' "the picker has the type-to-filter input"
assert_contains "$issue" 'data-n="picker-extra"' "candidates carry lowercased filter terms"
cands=$(printf '%s' "$issue" | grep 'class="lab-cands"')
assert_contains "$cands" 'data-show="!$lab_lc || el.dataset.n.includes($lab_lc)"' \
  "candidates filter client-side via their own data-show"
if printf '%s' "$cands" | grep -q "value=\"$PANEL_LABEL\""; then
  fail "a label the issue carries leaked into the candidate list"
fi
chips=$(printf '%s' "$issue" | grep 'id="labels-form"')
assert_contains "$chips" "value=\"$PANEL_LABEL\" checked" "the issue's own label renders as a checked chip"
if printf '%s' "$chips" | grep -q 'data-n='; then
  fail "a candidate leaked onto the chips row"
fi
PICKER_EXTRA=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/labels/records?perPage=200" \
  | jq -r '.items[] | select(.name=="Picker-Extra") | .id')
# LLL-519: a chip toggle writes only its own label. Picker-Extra is added
# through the CLI after the page above rendered; toggling props-label off
# and on again from that page must not drop it.
"$LIN" issue update ENG-3 --add-label Picker-Extra >/dev/null
wcurl -s -o /dev/null -X POST --data-urlencode "key=ENG-3" --data-urlencode "label=$PANEL_LABEL" "$WEB/labels"
wcurl -s -o /dev/null -X POST --data-urlencode "key=ENG-3" --data-urlencode "label=$PANEL_LABEL" --data-urlencode "on=true" "$WEB/labels"
labels519=$("$LIN" issue view ENG-3 --json | jq -r '[.expand.labels[]?.name] | sort | join(",")')
[ "$labels519" = "Picker-Extra,props-label" ] \
  || fail "LLL-519: a chip toggle dropped a label the CLI added: got '$labels519'"
# Restore the fixtures: ENG-3 back to no labels, the extra label gone.
wcurl -s -o /dev/null -X POST --data-urlencode "key=ENG-3" --data-urlencode "label=$PANEL_LABEL" "$WEB/labels"
"$LIN" issue update ENG-3 --remove-label Picker-Extra >/dev/null
web_post "POST settings/label" "$WEB/t/ENG/settings/label?del=1" -d "id=$PICKER_EXTRA" -d confirmed=1 -d expected=0 >/dev/null

# --- related findings on the issue page (TASK-103): unprompted, server-
# rendered with the page. A finding whose area names a label the issue
# carries surfaces with no link and no click; a finding explicitly linked
# to the issue always shows; an issue with no matches renders no section at
# all — no empty-heading clutter.
printf 'Migrations collide when two agents mint one.' | "$LIN" doc new \
  -s web-migrations -t "Migration collisions" -k finding -a props --paths "pb/pb_migrations" -b - >/dev/null
printf 'Bindgen needs darwin.' | "$LIN" doc new -s darwin-only -t "Gate is darwin-only" -k finding --paths "gopb" -b - >/dev/null
"$LIN" issue link ENG-2 darwin-only >/dev/null
"$LIN" label create -n props >/dev/null
"$LIN" issue update ENG-1 --label props >/dev/null

issue=$(wcurl -sf "$WEB/issue/ENG-1")
assert_contains "$issue" 'id="related-findings"' "issue page renders the related findings section"
assert_contains "$issue" "web-migrations" "an area-matched finding surfaces unprompted"
assert_not_contains "$issue" "darwin-only" "an unlinked, unmatched finding stays off the issue"
issue=$(wcurl -sf "$WEB/issue/ENG-2")
assert_contains "$issue" "darwin-only" "a linked finding shows on its own issue's page"

# The raw form carries the same list — everything is curl-able (task-104).
raw=$(wcurl -sf "$WEB/issue/ENG-1?raw")
assert_contains "$raw" "## Related findings" "issue raw carries related findings"
assert_contains "$raw" "web-migrations (props): Migration collisions" "issue raw lists the finding"

issue=$(wcurl -sf "$WEB/issue/ENG-3")
if printf '%s' "$issue" | grep -q 'id="related-findings"'; then
  fail "an issue with no matches renders no findings section"
fi

# Unknown ids are refused, in the flash strip's voice.
out=$(wcurl -s -X POST --data-urlencode "key=ENG-3" --data-urlencode "project=bogus" "$WEB/project")
assert_contains "$out" "unknown project" "unknown project message"
out=$(wcurl -s -X POST --data-urlencode "key=ENG-3" --data-urlencode "assignee=nosuchid" "$WEB/assignee")
assert_contains "$out" "unknown member" "unknown member message"
out=$(wcurl -s -X POST --data-urlencode "key=ENG-3" --data-urlencode "label=nosuchid" --data-urlencode "on=true" "$WEB/labels")
assert_contains "$out" "unknown label" "unknown label message"

# AC#4: the repaint is the existing broadcast. The write path (the POST)
# answers with the flash strip alone — no markup, so the page cannot have
# been repainted by the response — and the issue-scope SSE frame is what
# carries the new value to the open page.
PANEL_EVENTS="$DATA_DIR/events-panel.txt"
"${WCURL[@]}" -sN "$WEB/events?page=issue&key=ENG-3" >"$PANEL_EVENTS" &
PANEL_PID=$!
sleep 0.5
wcurl -s -o /dev/null -X POST --data-urlencode "key=ENG-3" \
  --data-urlencode "project=$PANEL_PROJECT" "$WEB/project"
for _ in $(seq 1 50); do
  grep -q "value=\"$PANEL_PROJECT\" selected" "$PANEL_EVENTS" 2>/dev/null && break
  sleep 0.1
done
e2e_reap "$PANEL_PID"
PANEL_PID=""
panel_events=$(cat "$PANEL_EVENTS")
assert_contains "$panel_events" 'id="issue-detail"' "issue broadcast morphs #issue-detail"
assert_contains "$panel_events" "value=\"$PANEL_PROJECT\" selected" \
  "the broadcast carries the repainted editor"
assert_contains "$panel_events" 'class="lab-cands"' \
  "the broadcast re-carries the label candidates (TASK-207)"
resp=$(wcurl -s -X POST --data-urlencode "key=ENG-3" --data-urlencode "assignee=$PANEL_MEMBER" "$WEB/assignee")
assert_contains "$resp" 'id="flash"' "the write path answers with the flash strip"
assert_not_contains "$resp" 'id="issue-detail"' "the POST ships no markup — no double update"

# --- drag-and-drop path: /state accepts query params with an empty body ---
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST "$WEB/state?key=ENG-3&state=done")
[ "$code" = 200 ] || fail "query-param /state returned $code, want 200"
out=$("$LIN" issue view ENG-3)
assert_contains "$out" "done" "query-param state change persisted"

# --- markdown comments render; raw HTML stays inert ---
"$LIN" issue comment ENG-1 -b "has **bold** and \`code\` <script>alert(1)</script>" >/dev/null
issue=$(wcurl -sf "$WEB/issue/ENG-1")
assert_contains "$issue" "<strong>bold</strong>" "markdown bold rendered"
assert_contains "$issue" "<code>code</code>" "markdown code rendered"
printf '%s' "$issue" | grep -qF "<script>alert(1)</script>" && fail "raw HTML not neutralized in comment"

# --- hard wraps: one newline is a line break, the way GitHub comments do it
# (task-45). CommonMark would collapse it to a space.
"$LIN" issue comment ENG-1 -b "wrapped line one
wrapped line two" >/dev/null
issue=$(wcurl -sf "$WEB/issue/ENG-1")
assert_contains "$issue" "wrapped line one<br>" "single newline in a comment becomes a line break"

# --- validation: errors arrive as visible flash patches, never silence ---
out=$(wcurl -s -X POST -d "title=&state=todo" "$WEB/create")
assert_contains "$out" "datastar-patch-elements" "empty title patches flash"
assert_contains "$out" "title is required" "empty title message"
out=$(wcurl -s -X POST -d "key=ENG-3&state=bogus" "$WEB/state")
assert_contains "$out" "unknown state" "bogus state message"
out=$(wcurl -s -X POST -d "key=ENG-3&body=" "$WEB/comment")
assert_contains "$out" "comment body is required" "empty comment message"

# --- no team configured: up refuses rather than booting half-configured ---
NOTEAM_PORT=$(free_port 40000 59999)
# The invariant is that the refusal changes nothing — not that the file is
# absent. HOME is pinned so the developer's own config cannot supply a team
# and turn the refusal into a boot: config layers now (TASK-168).
TOML_BEFORE=$(cat .lll.toml 2>/dev/null || true)
if out=$(env -u LLL_TEAM LLL_TEAM="" HOME="$E2E_HOME" "$LIN" up --no-open --port "$NOTEAM_PORT" </dev/null 2>&1); then
  fail "lll up with no team should exit non-zero, got: $out"
fi
assert_contains "$out" "no team configured" "no-team boot refused"
assert_contains "$out" "LLL_TEAM=ENG" "refusal suggests the existing team"
[ "$(cat .lll.toml 2>/dev/null || true)" = "$TOML_BEFORE" ] \
  || fail "refused boot wrote to .lll.toml: $(cat .lll.toml)"

# --- /events: board scope gets a patch frame after a CLI-driven update ---
EVENTS_FILE="$DATA_DIR/events.txt"
"${WCURL[@]}" -sN "$WEB/events?page=board" >"$EVENTS_FILE" &
CURL_PID=$!
sleep 0.5
"$LIN" issue update ENG-1 --state done >/dev/null
for _ in $(seq 1 50); do
  grep -q "datastar-patch-elements" "$EVENTS_FILE" 2>/dev/null && break
  sleep 0.1
done
e2e_reap "$CURL_PID"
CURL_PID=""
events=$(cat "$EVENTS_FILE")
assert_contains "$events" "event: datastar-patch-elements" "SSE patch frame emitted"
assert_contains "$events" 'data: elements <main id="board"' "patch morphs #board"
assert_contains "$events" 'id="col-done"' "patch contains the target column"
# Broadcasts are fragments, never pages: the shell is composed by the page
# handlers alone, so no broadcast path can construct a rail (task-81).
assert_not_contains "$events" 'id="rail"' "broadcast fragments carry no shell"

# --- /events: issue scope gets comments patch after a CLI comment ---
"${WCURL[@]}" -sN "$WEB/events?page=issue&key=ENG-1" >"$EVENTS_FILE" &
CURL_PID=$!
sleep 0.5
"$LIN" issue comment ENG-1 -b "live comment over sse" >/dev/null
for _ in $(seq 1 50); do
  grep -q "live comment over sse" "$EVENTS_FILE" 2>/dev/null && break
  sleep 0.1
done
e2e_reap "$CURL_PID"
CURL_PID=""
events=$(cat "$EVENTS_FILE")
assert_contains "$events" "event: datastar-patch-elements" "issue-scope patch frame emitted"
assert_contains "$events" 'id="comments"' "patch morphs #comments"
assert_contains "$events" "live comment over sse" "patch carries the new comment"

# --- dnd v2: manual ordering (sort field, /state?before=, fractional midpoints) ---
# Card keys of a column in rendered order, e.g. "ENG-4,ENG-5".
col_order() { # html state
  column "$1" "$2" | grep -o 'ENG-[0-9]*' | awk '!seen[$0]++' | paste -sd, -
}
issue_id() { # title
  "$LIN" issue list --json | jq -r ".items[] | select(.title==\"$1\") | .id"
}

# New issues land at the end of their column in creation order (hook default).
"$LIN" issue create -t "Order A" >/dev/null # ENG-4
"$LIN" issue create -t "Order B" >/dev/null # ENG-5
"$LIN" issue create -t "Order C" >/dev/null # ENG-6
# Render order alone also passes when every sort ties at zero. Inspect the
# stored defaults so removing the hook cannot leave this assertion green.
"$LIN" issue list --json | jq -e '
  [.items[] | select(.number >= 4 and .number <= 6)] | sort_by(.number) |
  length == 3 and (.[0].sort < .[1].sort) and (.[1].sort < .[2].sort)
' >/dev/null || fail "new issues must receive strictly increasing stored sort values"
board=$(wcurl -sf "$WEB/")
got=$(col_order "$board" todo)
[ "$got" = "ENG-4,ENG-5,ENG-6" ] || fail "new issues in creation order: got '$got'"

A_ID=$(issue_id "Order A"); B_ID=$(issue_id "Order B")
[ -n "$A_ID" ] && [ -n "$B_ID" ] || fail "resolving Order A/B record ids"

# Reorder to the top of the column.
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST "$WEB/state?key=ENG-6&state=todo&before=$A_ID")
[ "$code" = 200 ] || fail "/state with before returned $code, want 200"
got=$(col_order "$(wcurl -sf "$WEB/")" todo)
[ "$got" = "ENG-6,ENG-4,ENG-5" ] || fail "reorder to top: got '$got'"

# Reorder to the middle (fractional midpoint between two neighbors).
wcurl -s -o /dev/null -X POST "$WEB/state?key=ENG-6&state=todo&before=$B_ID"
got=$(col_order "$(wcurl -sf "$WEB/")" todo)
[ "$got" = "ENG-4,ENG-6,ENG-5" ] || fail "reorder to middle: got '$got'"

# No `before` means end of column.
wcurl -s -o /dev/null -X POST "$WEB/state?key=ENG-4&state=todo"
got=$(col_order "$(wcurl -sf "$WEB/")" todo)
[ "$got" = "ENG-6,ENG-5,ENG-4" ] || fail "reorder to end: got '$got'"

# Cross-column drop with a position: state and sort change in one action.
wcurl -s -o /dev/null -X POST "$WEB/state?key=ENG-2&state=todo&before=$B_ID"
board=$(wcurl -sf "$WEB/")
got=$(col_order "$board" todo)
[ "$got" = "ENG-6,ENG-2,ENG-5,ENG-4" ] || fail "cross-column drop with position: got '$got'"
printf '%s' "$(column "$board" in-progress)" | grep -qF "ENG-2" \
  && fail "ENG-2 still in in-progress column after cross-column drop" || true

# --json mirrors the board order: sort drives todo's rendered sequence.
got=$("$LIN" issue list --json | jq -r '[.items[] | select(.state=="todo")] | sort_by(.sort) | map(.title) | join(",")')
[ "$got" = "Order C,Already in progress,Order B,Order A" ] \
  || fail "--json sort order: got '$got'"

# A stale drop target (deleted between drop and request) falls back to column end.
"$LIN" issue create -t "Doomed" >/dev/null # ENG-7
DOOMED_ID=$(issue_id "Doomed")
"$LIN" issue delete ENG-7 --yes >/dev/null
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST "$WEB/state?key=ENG-6&state=todo&before=$DOOMED_ID")
[ "$code" = 200 ] || fail "/state with stale before returned $code, want 200"
got=$(col_order "$(wcurl -sf "$WEB/")" todo)
[ "$got" = "ENG-2,ENG-5,ENG-4,ENG-6" ] || fail "stale before falls back to end: got '$got'"

# --- TASK-209: board ordering (?order=) ---------------------------------------
# The ordering lives in the URL, like every other piece of board view state:
# the server renders each column in the requested order, the picker's options
# are navigations, and the /events scope carries the order so a broadcast
# morph arrives already sorted for this client.
#
# Priorities are set in a known sequence, so all three non-manual orders are
# deterministic against the manual baseline just asserted (ENG-2,5,4,6):
# updated-desc is the update sequence reversed, and ENG-2 (last touched by the
# cross-column drop above) trails every ordering it has no rank in.
"$LIN" issue update ENG-4 --priority 1 >/dev/null
"$LIN" issue update ENG-6 --priority 2 >/dev/null
"$LIN" issue update ENG-5 --priority 4 >/dev/null

got=$(col_order "$(wcurl -sf "$WEB/?order=priority")" todo)
[ "$got" = "ENG-4,ENG-6,ENG-5,ENG-2" ] || fail "?order=priority: got '$got'"
got=$(col_order "$(wcurl -sf "$WEB/?order=created")" todo)
[ "$got" = "ENG-6,ENG-5,ENG-4,ENG-2" ] || fail "?order=created (newest first): got '$got'"
got=$(col_order "$(wcurl -sf "$WEB/?order=updated")" todo)
[ "$got" = "ENG-5,ENG-6,ENG-4,ENG-2" ] || fail "?order=updated (newest first): got '$got'"
got=$(col_order "$(wcurl -sf "$WEB/")" todo)
[ "$got" = "ENG-2,ENG-5,ENG-4,ENG-6" ] || fail "bare board keeps manual order: got '$got'"

# The picker: four options, the active one marked, Manual dropping the param
# (the default needs no URL to say so), and a filter riding along unharmed.
ordered=$(wcurl -sf "$WEB/?state=todo&order=priority")
assert_contains "$ordered" 'class="op-opt on" href="/t/ENG/?state=todo&amp;order=priority"' \
  "order picker marks the active option"
assert_contains "$ordered" 'class="op-opt" href="/t/ENG/?state=todo"' \
  "order picker's Manual option drops the param and keeps the filter"
assert_contains "$ordered" "order=created" "order picker offers created"
assert_contains "$ordered" "order=updated" "order picker offers updated"

# Positional drops are disabled under a non-manual order (Linear's choice):
# the columns render append-only drag handlers — no drop-position indicator,
# whole-column .drop-append feedback, a drop posting /state WITHOUT `before`
# — while the manual board keeps the positional ones. "&before=" is the
# marker: it appears only in the positional column drop handler.
assert_not_contains "$ordered" "&before=" "non-manual board has no positional drop handlers"
assert_contains "$ordered" "drop-append" "non-manual board signals append-only drops"
assert_contains "$(wcurl -sf "$WEB/")" "&before=" "manual board keeps positional drop handlers"

# A bad value flashes and falls back to manual instead of 500ing.
bad=$(wcurl -sf "$WEB/?order=zorp")
assert_contains "$bad" "unknown order &#39;zorp&#39;" "bad order value says so in the flash"
got=$(col_order "$bad" todo)
[ "$got" = "ENG-2,ENG-5,ENG-4,ENG-6" ] || fail "bad order falls back to manual: got '$got'"

# The SSE morph respects the connected client's order: a client whose /events
# URL asked for priority receives a #board fragment already in priority order.
"${WCURL[@]}" -sN "$WEB/events?page=board&team=ENG&order=priority" >"$EVENTS_FILE" &
CURL_PID=$!
sleep 0.5
"$LIN" issue update ENG-2 --title "Already in progress (renamed)" >/dev/null
for _ in $(seq 1 50); do
  grep -q "datastar-patch-elements" "$EVENTS_FILE" 2>/dev/null && break
  sleep 0.1
done
e2e_reap "$CURL_PID"
CURL_PID=""
got=$(col_order "$(cat "$EVENTS_FILE")" todo)
[ "$got" = "ENG-4,ENG-6,ENG-5,ENG-2" ] \
  || fail "priority-scoped SSE morph not in priority order: got '$got'"

# LLL-523: Project is a board dimension like the others. The URL speaks the
# project's NAME (the /issues vocabulary); the card and the $flt seed key on
# the record id, because the board fetch does not expand the relation.
"$LIN" project create -n "Board Alpha" >/dev/null
"$LIN" project create -n "Board Beta" >/dev/null
PJ_ALPHA_KEY=$("$LIN" issue create -t "Alpha board card" --project "Board Alpha" --json \
  | jq -r '.expand.team.key + "-" + (.number | tostring)')
PJ_BETA_KEY=$("$LIN" issue create -t "Beta board card" --project "Board Beta" --json \
  | jq -r '.expand.team.key + "-" + (.number | tostring)')
PJ_ALPHA_ID=$(curl -sf -G -H "$AUTH_HDR" "$LLL_URL/api/collections/projects/records" \
  --data-urlencode "filter=(name='Board Alpha')" | jq -r '.items[0].id')
[ -n "$PJ_ALPHA_ID" ] && [ "$PJ_ALPHA_ID" != null ] || fail "resolving the Board Alpha project id"
pj_board=$(wcurl -sf "$WEB/?project=Board+Alpha")
assert_contains "$pj_board" '<span class="dim">Project</span> Board Alpha <svg' \
  "a ?project= board renders its chip"
assert_contains "$pj_board" "data-signals:flt=\"[&#34;project:$PJ_ALPHA_ID&#34;]\"" \
  "a ?project= board seeds the filter signal with the project id"
assert_contains "$(column "$pj_board" todo)" "$PJ_ALPHA_KEY" \
  "a ?project= board keeps that project's cards"
assert_not_contains "$(column "$pj_board" todo)" "$PJ_BETA_KEY" \
  "a ?project= board drops another project's cards"
# ENG-2 is a todo card with no project (the col_order check above pins it in
# todo); the precondition keeps this assert from passing on an absent card.
assert_contains "$(column "$(wcurl -sf "$WEB/")" todo)" 'href="/issue/ENG-2"' \
  "precondition: ENG-2 is a todo card on the unfiltered board"
[ "$("$LIN" issue view ENG-2 --json | jq -r .project)" = "" ] \
  || fail "precondition: ENG-2 must have no project"
assert_not_contains "$(column "$pj_board" todo)" 'href="/issue/ENG-2"' \
  "a ?project= board drops cards with no project"
assert_contains "$pj_board" "|project:$PJ_ALPHA_ID|" \
  "a card in a project carries the key its data-show matches"
assert_contains "$(wcurl -sf "$WEB/")" 'href="/t/ENG/?project=Board&#43;Beta"' \
  "the chooser offers the team's projects as navigations"
nopj=$(wcurl -sf "$WEB/?project=No+Such+Project")
assert_contains "$nopj" "no project named" "an unknown project is said out loud in the flash"
# A ?project= URL is a view statement, so it clears the hide-only saved view
# just as ?state= does rather than leaving the URL "bare" (LLL-375).
curl -s -D - -o /dev/null -H "Cookie: lll_board=$BOARD_TOKEN; lll_view_ENG=done" "$WEB/t/ENG/?project=Board+Alpha" \
  | grep -qi "^set-cookie: lll_view_ENG=;" || fail "a ?project= URL did not clear the saved view"

# --- browser-level: CLI create appears on an open board without reload ---
if have_browser "browser-level realtime, filter and /search checks"; then
  "$LIN" member create --confirm-admin -n "A very long member name that should fit inside the full create dialog on a mobile screen" >/dev/null
  "$LIN" project create -n "A very long project name that should fit inside the full create dialog on a mobile screen" >/dev/null
  # Read the page, and read it again until it says what we are waiting for.
  #
  # Polled, not slept: a browser-side change (an SSE morph, a fragment patch,
  # a navigation settling) lands on the browser's schedule, and a fixed sleep
  # is how a green suite turns red on a loaded machine (TASK-120). The poll
  # only decides WHEN to look; the assertions below still judge what it saw,
  # so a timed-out poll fails on the assertion rather than passing by default.
  #
  # page_until is also what keeps a mid-navigation eval from being believed:
  # such an eval returns no `### Result` line at all, so page_state yields the
  # empty string, the needle cannot match, and the loop looks again instead of
  # asserting against nothing and blaming the feature.
  page_state() { # js -> the eval's result line
    playwright-cli -s="$BROWSER_SESSION" eval "$1" \
      | sed -n '/### Result/{n;p;}' | tr -d '\\'
  }
  page_until() { # js needle -> the last result seen, after up to 10s of polling
    python3 "$REPO_ROOT"/scripts/browser_poll.py "$BROWSER_SESSION" "$1" "$2"
  }
  # A captured playwright-cli call that names its step (LLL-917). Prints the
  # output for the caller's assertions. A non-zero exit fails here, with the
  # step's name and what playwright-cli said: a bare
  # `x=$(playwright-cli ... run-code ...)` that exits non-zero (0.1.22 does,
  # on a thrown error) trips errexit inside the substitution, so the suite
  # used to stop before the assertion after it could say which step died.
  # fail() leaves its marker file, so the EXIT trap stays quiet even though
  # this runs inside $(...). The echoed source after "### Ran Playwright code"
  # is cut: it is the script, not evidence of what it did.
  pw_step() { # step-name playwright-cli-args... -> output
    local _step=$1 _out _rc=0
    shift
    _out=$(playwright-cli -s="$BROWSER_SESSION" "$@" 2>&1) || _rc=$?
    if [ "$_rc" -ne 0 ]; then
      _out=$(printf '%s\n' "${_out//$BOARD_TOKEN/[redacted]}" | sed '/^### Ran Playwright code/,$d' | tail -60)
      fail "$_step: playwright-cli $1 exited $_rc
$_out"
    fi
    printf '%s\n' "$_out"
  }
  # The gate: the browser logs in through the banner's handoff URL once —
  # the 303 sets the cookie — and every later navigation rides it.
  open_out=$(playwright-cli -s="$BROWSER_SESSION" open "$WEB/?board_token=$BOARD_TOKEN" 2>&1) \
    || fail "playwright: opening board: ${open_out//$BOARD_TOKEN/[redacted]}"
  tab_titles=$(pw_step "browser: page titles" run-code "async page => {
    for (const [path, title] of [
      ['/', 'lll - ENG board'],
      ['/?assignee=e2e', 'lll - ENG my issues'],
      ['/issue/ENG-1', 'lll - ENG-1 · Web board issue'],
      ['/issues', 'lll - ENG all issues'],
      ['/projects', 'lll - ENG projects'],
      ['/settings', 'lll - ENG settings'],
      ['/search', 'lll - ENG search'],
      ['/search?q=auth', 'lll - ENG search \\\"auth\\\"']
    ]) {
      await page.goto('$WEB' + path);
      const actual = await page.title();
      if (actual !== title) throw new Error(path + ': title ' + actual + ', expected ' + title);
    }
    await page.evaluate(() => localStorage.clear());
    await page.goto('$WEB/');
    return 'tab titles verified';
  }")
  assert_contains "$tab_titles" 'tab titles verified' "page tabs identify the app and their team"
  # LLL-424: ENG-1 carries an area-matched finding (above) and a comment, so
  # its page is the one that renders both .thread sections. The overlap this
  # guards against was invisible to every markup assertion the suite has.
  "$LIN" issue comment ENG-1 -b "A comment, so the page renders both threads." >/dev/null
  thread_layout=$(pw_step "browser: thread layout (browser_thread_layout.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_thread_layout.js)")
  assert_contains "$thread_layout" 'thread sections stack without overlapping' \
    "browser: related findings and comments do not overlap"
  playwright-cli -s="$BROWSER_SESSION" goto "$WEB/" >/dev/null 2>&1 \
    || fail "playwright: return to board after thread layout check"
  title_sort=$(pw_step "browser: title sorting (browser_issue_sort.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_issue_sort.js)")
  assert_contains "$title_sort" 'title header sorting verified' "browser: title sorting in both directions"
  playwright-cli -s="$BROWSER_SESSION" goto "$WEB/" >/dev/null 2>&1 || fail "playwright: return to board after title sort"
  # LLL-383: the unhide round trip. The ?hide= assertions above all passed
  # while the rail's own "Show X column" button could not show the last hidden
  # one - the saved view restored the hide before the page settled.
  hidden_cols=$(pw_step "browser: hidden column round trip (browser_hidden_columns.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_hidden_columns.js)")
  assert_contains "$hidden_cols" 'hidden column round trip verified' "browser: a hidden column can be shown again"
  # Shared navigation must remain reachable on a phone, including keyboard close,
  # and LLL-1037 phone topbar touch controls for jump palette and composer.
  mobile_nav=$(pw_step "browser: phone navigation" run-code 'async page => {
    await page.setViewportSize({width:390,height:844});
    const toggle = page.getByRole("button", {name:"Navigation",exact:true});
    const searchBtn = page.locator("#mobile-search");
    const composeBtn = page.locator("#mobile-compose");
    if (await page.locator("meta[name=viewport]").getAttribute("content") !== "width=device-width, initial-scale=1") throw new Error("missing device viewport");
    if (await page.locator("#rail").isVisible()) throw new Error("mobile navigation starts open");
    if (!await searchBtn.isVisible() || !await composeBtn.isVisible()) throw new Error("mobile topbar controls missing at 390px");
    if (await page.locator("#new-issue").isVisible()) throw new Error("board composer starts open on phone");
    // Search button opens jump palette by tap without opening the rail.
    await searchBtn.click();
    await page.locator("#cmdk[open]").waitFor();
    if (await page.locator("#rail").isVisible()) throw new Error("rail opened for mobile search");
    await page.keyboard.press("Escape");
    await page.locator("#cmdk").waitFor({state:"hidden"});
    // + button opens the board one-line composer and focuses its title field.
    await composeBtn.click();
    await page.locator("#new-issue").waitFor({state:"visible"});
    await page.waitForFunction(() => document.activeElement?.id === "new-title");
    await page.keyboard.press("Escape");
    await page.locator("#new-issue").waitFor({state:"hidden"});
    await toggle.click();
    await page.locator("#rail").waitFor({state:"visible"});
    await page.locator("#rail").getByRole("link", {name:"Projects",exact:true}).click();
    await page.waitForURL("**/projects");
    // On a non-board page, + opens the shell one-line composer.
    await composeBtn.click();
    await page.locator("#shell-composer").waitFor({state:"visible"});
    await page.waitForFunction(() => document.activeElement?.id === "shell-composer-title");
    await page.keyboard.press("Escape");
    await page.locator("#shell-composer").waitFor({state:"hidden"});
    await toggle.click();
    await page.locator("#rail").getByRole("link", {name:"Settings",exact:true}).focus();
    await page.keyboard.press("Escape");
    await page.locator("#rail").waitFor({state:"hidden"});
    if (await toggle.getAttribute("aria-expanded") !== "false" || !await toggle.evaluate(el => el === document.activeElement)) throw new Error("navigation close focus");
    await toggle.click();
    await page.locator("#rail").getByRole("link", {name:"Board",exact:true}).click();
    await page.waitForURL("**/");
    await page.setViewportSize({width:1440,height:900});
    await page.locator("#rail").waitFor({state:"visible"});
    // Navigation and responsive styles must settle before asserting desktop state.
    await toggle.waitFor({state:"hidden"});
    await searchBtn.waitFor({state:"hidden"});
    await composeBtn.waitFor({state:"hidden"});
    await page.locator("#new-issue").waitFor({state:"visible"});
    return "phone navigation passed";
  }')
  assert_contains "$mobile_nav" 'phone navigation passed' "browser: phone navigation"
  # The probe marks the live rail node: a morph that replaced or re-rendered
  # the rail would take the attribute with it (task-81).
  before=$(pw_step "browser: probing the rail before the SSE morph" eval \
    "() => { document.getElementById('rail').dataset.probe = 'kept'; return document.querySelectorAll('.card').length }" \
    | sed -n '/### Result/{n;p;}')
  "$LIN" issue create -t "Born while browser open" >/dev/null
  # The morph arrives over SSE, so wait for the card by name rather than for a
  # fixed two seconds (TASK-120): the old sleep was long enough on an idle box
  # and short enough to lose on a loaded one, and losing it read as "the board
  # did not update" rather than "we looked too early".
  result=$(page_until \
    "() => JSON.stringify({cards: document.querySelectorAll('.card').length, navs: performance.getEntriesByType('navigation').length, rail: document.getElementById('rail').dataset.probe || 'LOST', titles: [...document.querySelectorAll('.card .title')].map(e => e.textContent)})" \
    "Born while browser open")
  assert_contains "$result" "Born while browser open" "browser: new card appeared"
  assert_contains "$result" '"navs":1' "browser: no reload happened"
  assert_contains "$result" '"rail":"kept"' "browser: the SSE morph left the rail alone"
  case "$result" in
    *"\"cards\":$((before + 1))"*) ;;
    *) fail "browser: card count did not go from $before to $((before + 1)): $result" ;;
  esac
  # --- Board, My issues, Board (task-109) in the URL era ---
  # The original bug: a seeded chip hid every card while rendering NO chip to
  # explain or undo it. Chip and filter signal are both derived from the URL
  # now, so the sequence asserts the affordance survives the whole round
  # trip: filter, leave, come back, clear.
  seq_probe() { # -> {visible, chips}
    playwright-cli -s="$BROWSER_SESSION" eval \
      "() => JSON.stringify({visible: [...document.querySelectorAll('.card')].filter(c => c.offsetParent !== null).length, chips: [...document.querySelectorAll('.flt-chip')].filter(c => c.offsetParent !== null).length})" \
      | sed -n '/### Result/{n;p;}' | tr -d '\\'
  }
  # Datastar mounts on load; settle before probing so a slow box does not
  # read the chips before the signals exist.
  seq_goto() { playwright-cli -s="$BROWSER_SESSION" goto "$1" >/dev/null 2>&1 || fail "playwright: goto $1"; sleep 0.5; }

  # One issue actually assigned to `me`, so the filter has something to match.
  "$LIN" issue create -t "Assigned to me" --assignee e2e >/dev/null

  seq_goto "$WEB/"
  playwright-cli -s="$BROWSER_SESSION" eval "() => localStorage.clear()" >/dev/null 2>&1
  seq_goto "$WEB/"
  step1=$(seq_probe)
  all=$(printf '%s' "$step1" | sed -n 's/.*"visible":\([0-9]*\).*/\1/p')
  [ "${all:-0}" -gt 0 ] || fail "task-109 step 1: board opened with no visible cards ($step1)"
  assert_contains "$step1" '"chips":0' "task-109 step 1: Board opens unfiltered"

  seq_goto "$WEB/?assignee=e2e"
  step2=$(seq_probe)
  assert_contains "$step2" '"chips":1' "task-109 step 2: My issues shows the assignee chip"
  mine_visible=$(printf '%s' "$step2" | sed -n 's/.*"visible":\([0-9]*\).*/\1/p')
  [ "${mine_visible:-0}" -lt "$all" ] \
    || fail "task-109 step 2: My issues did not actually filter ($step2 vs $all)"

  # Coming back to a bare / used to restore the LAST VIEW from localStorage —
  # filters and ordering swept in with the hide. Since LLL-375 the persisted
  # view is only the hidden lanes, on a cookie the server reads: filters live
  # in the URL and named views, so a bare arrival stays bare — no chips, no
  # redirect, every card visible.
  seq_goto "$WEB/"
  step3=$(seq_probe)
  assert_contains "$step3" '"chips":0' \
    "task-109 step 3: a bare arrival restores no filter — the saved view is hide-only"
  restored=$(pw_step "browser: task-109 step 3 location" eval "() => location.pathname + location.search" \
    | sed -n '/### Result/{n;p;}' | tr -d '\\')
  assert_contains "$restored" "/t/ENG/" \
    "task-109 step 3: the bare arrival stays bare — no localStorage redirect"
  assert_contains "$step3" "\"visible\":$all" \
    "task-109 step 3: the bare arrival actually shows the whole board"

  # The hide half of the saved view DOES come back on the bare URL — painted
  # by the server from the cookie, with the hidden rail as its visible undo,
  # and without the URL ever changing (no redirect to wait behind).
  seq_goto "$WEB/?hide=done"
  seq_goto "$WEB/"
  step3b=$(seq_probe)
  assert_contains "$step3b" '"chips":0' "the restored hide carries no chips"
  hides=$(pw_step "browser: restored hide lane and hidden rail" eval \
    "() => getComputedStyle(document.getElementById('col-done')).display === 'none' && getComputedStyle(document.getElementById('hidden-rail')).display !== 'none'" \
    | sed -n '/### Result/{n;p;}' | tr -d '\\')
  assert_contains "$hides" "true" \
    "the restored view hides its lane and shows the hidden rail"
  restored_hide=$(pw_step "browser: hide restore location" eval "() => location.pathname + location.search" \
    | sed -n '/### Result/{n;p;}' | tr -d '\\')
  assert_contains "$restored_hide" "/t/ENG/" \
    "the hide restore does not rewrite the URL"

  # LLL-451: the option rows one level into the filter menu are <a>, not the
  # <button> the root menu uses, and only the button had a rule — so every
  # option list rendered as raw underlined link-blue. The root menu looked
  # fine, which is why nobody caught it. Assert the rows are styled, not that
  # the CSS file contains a selector.
  seq_goto "$WEB/"
  playwright-cli -s="$BROWSER_SESSION" click ".flt-plus" >/dev/null 2>&1 \
    || fail "playwright: opening the filter menu"
  sleep 0.3
  playwright-cli -s="$BROWSER_SESSION" eval \
    "() => { const b = [...document.querySelectorAll('.flt-menu button')].find(x => x.textContent.trim() === 'Label'); if (b) b.click(); return !!b }" >/dev/null 2>&1 \
    || fail "playwright: opening the Label options"
  sleep 0.3
  opt_style=$(pw_step "browser: filter option row style" eval \
    "() => { const m = [...document.querySelectorAll('.flt-menu')].find(x => x.offsetParent !== null); const a = m && m.querySelector('.flt-opt'); if (!a) return 'NO_OPTION'; const cs = getComputedStyle(a); return JSON.stringify({deco: cs.textDecorationLine, display: cs.display, color: cs.color}) }" \
    | sed -n '/### Result/{n;p;}' | tr -d '\\')
  assert_contains "$opt_style" '"display":"flex"' "filter options lay out as menu rows"
  assert_not_contains "$opt_style" "NO_OPTION" "the Label dimension lists its options"
  assert_not_contains "$opt_style" "underline" "filter options are not raw underlined links"
  assert_not_contains "$opt_style" "rgb(0, 0, 238)" "filter options do not use the UA link colour"

  # LLL-455: with enough labels the list ran past the bottom of the viewport
  # with no way to reach the last one. The options scroll inside .flt-opts and
  # the menu must stay on screen. Assert geometry, not the declaration.
  menu_fit=$(pw_step "browser: filter menu fit" eval \
    "() => { const m = [...document.querySelectorAll('.flt-menu')].find(x => x.offsetParent !== null); const o = m.querySelector('.flt-opts'); const cs = getComputedStyle(o); return JSON.stringify({fits: m.getBoundingClientRect().bottom <= window.innerHeight, contained: cs.overscrollBehaviorY, scrolls: cs.overflowY}) }" \
    | sed -n '/### Result/{n;p;}' | tr -d '\\')
  assert_contains "$menu_fit" '"fits":true' "the filter menu stays inside the viewport"
  assert_contains "$menu_fit" '"contained":"contain"' "the option list does not chain its scroll to the board"
  assert_contains "$menu_fit" '"scrolls":"auto"' "the option list scrolls rather than overflowing"

  # Type-to-filter. The fixture's Label dimension is short, so the search box
  # may be absent here; when it is present it must narrow the list. Both
  # outcomes are asserted rather than skipped silently.
  flt_search=$(pw_step "browser: filter menu search box" eval \
    "() => { const m = [...document.querySelectorAll('.flt-menu')].find(x => x.offsetParent !== null); const i = m.querySelector('.flt-search input'); const n = m.querySelectorAll('.flt-opt').length; if (!i) return JSON.stringify({box: false, opts: n}); const first = m.querySelector('.flt-opt').dataset.n; i.focus(); i.value = first; i.dispatchEvent(new Event('input', {bubbles: true})); return JSON.stringify({box: true, opts: n, typed: first}) }" \
    | sed -n '/### Result/{n;p;}' | tr -d '\\')
  if printf '%s' "$flt_search" | grep -q '"box":true'; then
    sleep 0.4
    narrowed=$(pw_step "browser: typing a label name into the filter search" eval \
      "() => [...[...document.querySelectorAll('.flt-menu')].find(x => x.offsetParent !== null).querySelectorAll('.flt-opt')].filter(a => a.offsetParent !== null).length" \
      | sed -n '/### Result/{n;p;}' | tr -d '\\')
    [ "$narrowed" -ge 1 ] || fail "typing a label name hid every option: $narrowed"
    total=$(printf '%s' "$flt_search" | sed -n 's/.*"opts":\([0-9]*\).*/\1/p')
    [ "$narrowed" -lt "$total" ] || fail "typing a label name narrowed nothing ($narrowed of $total)"
  else
    # A short dimension must NOT wear a search box (LLL-455 AC#5).
    assert_contains "$flt_search" '"box":false' "a short dimension renders no search box"
  fi

  # Escape belongs to every chooser, including short dimensions without a search box.
  filter_escape=$(pw_step "browser: filter Escape dismissal" run-code "async page => {
    await page.keyboard.press('Escape');
    const trigger = page.getByRole('button', {name: 'Filter', exact: true});
    await trigger.click();
    await page.locator('.flt-menu:visible').getByRole('button', {name: 'State', exact: true}).click();
    const option = page.locator('.flt-opt:visible').first();
    await option.focus();
    await option.press('Escape');
    await page.waitForFunction(() => !document.querySelector('.flt-menu') || [...document.querySelectorAll('.flt-menu')].every(el => el.offsetParent === null));
    await page.waitForFunction(() => document.activeElement?.classList.contains('flt-plus'));
    await trigger.press('Enter');
    await page.locator('.flt-menu:visible').getByRole('button', {name: 'State', exact: true}).waitFor();
    await page.keyboard.press('Escape');
    await page.waitForFunction(() => document.activeElement?.classList.contains('flt-plus'));
    return 'filter Escape and keyboard reopening passed';
  }")
  assert_contains "$filter_escape" 'filter Escape and keyboard reopening passed' "all filter menus dismiss from keyboard"

  # The chip IS the undo: clicking it toggles its value out of the URL.
  seq_goto "$WEB/?assignee=e2e"
  playwright-cli -s="$BROWSER_SESSION" click ".flt-chip" >/dev/null 2>&1 \
    || fail "playwright: clicking the chip"
  sleep 0.5
  assert_contains "$(seq_probe)" '"chips":0' "clicking the chip clears the filter"
  assert_contains "$(seq_probe)" "\"visible\":$all" "clearing the chip brings every card back"

  # Clear removes the last-view record too, so the next bare / stays bare.
  seq_goto "$WEB/?assignee=e2e"
  playwright-cli -s="$BROWSER_SESSION" click ".flt-clear" >/dev/null 2>&1 \
    || fail "playwright: clicking Clear"
  sleep 0.5
  assert_contains "$(seq_probe)" '"chips":0' "Clear resets the board"
  seq_goto "$WEB/"
  assert_contains "$(seq_probe)" '"chips":0' "Clear also cleared the last-view record"

  # --- LLL-523: a project filter survives a live broadcast ---
  # /events sends ONE unfiltered #board, so cards from another project (and
  # cards with none) do arrive in the DOM; only the card's data-show, keyed
  # on the project id the URL seeded into $flt, keeps them hidden. Beta and
  # the loose card are created BEFORE the Alpha one: broadcasts land in
  # order, so once the Alpha card shows, the other two have been morphed in.
  seq_goto "$WEB/?project=Board+Alpha"
  pj_before=$(seq_probe)
  assert_contains "$pj_before" '"chips":1' "LLL-523: ?project= renders its chip in the browser"
  assert_contains "$pj_before" '"visible":1' "LLL-523: ?project= shows only that project's card"
  "$LIN" issue create -t "Beta born while filtered" --project "Board Beta" >/dev/null
  "$LIN" issue create -t "Loose born while filtered" >/dev/null
  "$LIN" issue create -t "Alpha born while filtered" --project "Board Alpha" >/dev/null
  pj_live=$(page_until \
    "() => { const shown = t => { const c = [...document.querySelectorAll('.card')].find(c => c.querySelector('.title')?.textContent === t); return c ? (c.offsetParent !== null ? 'shown' : 'hidden') : 'absent' }; return JSON.stringify({alpha: shown('Alpha born while filtered'), beta: shown('Beta born while filtered'), loose: shown('Loose born while filtered'), navs: performance.getEntriesByType('navigation').length}) }" \
    '"alpha":"shown"')
  assert_contains "$pj_live" '"alpha":"shown"' "LLL-523: a broadcast card in the project shows"
  assert_contains "$pj_live" '"beta":"hidden"' "LLL-523: a broadcast card in another project stays hidden"
  assert_contains "$pj_live" '"loose":"hidden"' "LLL-523: a broadcast card with no project stays hidden"
  assert_contains "$pj_live" '"navs":1' "LLL-523: the broadcast arrived without a reload"
  # Clear drops the project with everything else; back walks to the filter.
  playwright-cli -s="$BROWSER_SESSION" click ".flt-clear" >/dev/null 2>&1 \
    || fail "playwright: clicking Clear on the project filter"
  sleep 0.5
  assert_contains "$(seq_probe)" '"chips":0' "LLL-523: Clear drops the project filter"
  playwright-cli -s="$BROWSER_SESSION" go-back >/dev/null 2>&1 || fail "playwright: go-back"
  sleep 0.5
  pj_back=$(seq_probe)
  assert_contains "$pj_back" '"chips":1' "LLL-523: back restores the project chip"
  assert_contains "$pj_back" '"visible":2' "LLL-523: back restores the project-filtered cards"

  # --- /search filters as you type, and the X clears it (task-110) ---
  # A SEQUENCE, not an end state: the probe on <body> survives a fragment
  # morph and dies in a page load, so it is what tells "typed and the list
  # was patched" apart from "the form submitted and the page came back".
  # The patch lands on the browser's schedule, so this block reads through
  # page_until (defined at the top of the browser section) rather than sleeping.
  playwright-cli -s="$BROWSER_SESSION" goto "$WEB/search" >/dev/null 2>&1 \
    || fail "playwright: opening /search"
  playwright-cli -s="$BROWSER_SESSION" eval \
    "() => { document.body.dataset.probe = 'kept'; return 'ok' }" >/dev/null 2>&1
  playwright-cli -s="$BROWSER_SESSION" type "Already" >/dev/null 2>&1 \
    || fail "playwright: typing in the search field"
  typed=$(page_until \
    "() => JSON.stringify({url: location.pathname + location.search, doc: document.body.dataset.probe || 'RELOADED', rows: [...document.querySelectorAll('.sr-title')].map(e => e.textContent), x: getComputedStyle(document.querySelector('.search-clear')).display})" \
    "Already in progress")
  assert_contains "$typed" "Already in progress" "browser: typing filtered without Enter"
  assert_not_contains "$typed" "Web board issue" "browser: non-matching issues stay out of the list"
  assert_contains "$typed" '"doc":"kept"' "browser: typing patched the results, it did not reload"
  assert_contains "$typed" '"url":"/t/ENG/search?q=Already"' "browser: the address bar carries what was typed"
  assert_not_contains "$typed" '"x":"none"' "browser: the clear X shows once there is a query"
  # The X is a link to the empty page, so this navigation IS the behaviour:
  # it empties the field and puts the URL back to a bare /search.
  playwright-cli -s="$BROWSER_SESSION" click ".search-clear" >/dev/null 2>&1 \
    || fail "playwright: clicking the clear X"
  cleared=$(page_until \
    "() => JSON.stringify({url: location.pathname + location.search, field: document.querySelector('.search-bar input').value, rows: document.querySelectorAll('.sr-title').length, note: document.querySelector('.search-note').textContent})" \
    '"field":""')
  assert_contains "$cleared" '"url":"/t/ENG/search"' "browser: the X returns to the bare /search URL"
  assert_contains "$cleared" '"field":""' "browser: the X empties the field"
  assert_contains "$cleared" '"rows":0' "browser: the X clears the results"
  assert_contains "$cleared" "Searches every issue in the team" "browser: the X returns the empty state"
  search_ordering=$(pw_step "browser: search ordering (browser_search.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_search.js)")
  assert_contains "$search_ordering" 'search ordering and titles verified' "browser: search cancellation and live titles"
  # --- task-94: the save-view affordance in a real browser -----------------
  # Reveal the form, name the view, submit: the rail gains the view without
  # a reload (the SSE patch does the pinning), and clicking the view
  # navigates to the filtered board.
  seq_goto "$WEB/?prio=urgent"
  playwright-cli -s="$BROWSER_SESSION" eval "() => localStorage.clear()" >/dev/null 2>&1
  seq_goto "$WEB/?prio=urgent"
  playwright-cli -s="$BROWSER_SESSION" click ".flt-save" >/dev/null 2>&1 \
    || fail "playwright: clicking Save view"
  # The reveal is a signal flip; give Datastar a beat before typing.
  sleep 0.3
  playwright-cli -s="$BROWSER_SESSION" click ".sv-form input[name=name]" >/dev/null 2>&1 \
    || fail "playwright: focusing the view name field"
  playwright-cli -s="$BROWSER_SESSION" type "Browser urgent" >/dev/null 2>&1 \
    || fail "playwright: naming the view"
  playwright-cli -s="$BROWSER_SESSION" click ".sv-form button[type=submit]" >/dev/null 2>&1 \
    || fail "playwright: submitting the view"
  saved_view=$(page_until "() => JSON.stringify({rail: document.getElementById('rail-views').textContent, navs: performance.getEntriesByType('navigation').length})" "Browser urgent")
  assert_contains "$saved_view" "Browser urgent" "browser: saving a view pins it in the rail"
  assert_contains "$saved_view" '"navs":1' "browser: saving a view did not reload the page"
  playwright-cli -s="$BROWSER_SESSION" eval "() => document.querySelector('#rail-views a').click()" >/dev/null 2>&1 \
    || fail "playwright: clicking the saved view"
  clicked_view=$(page_until "() => JSON.stringify({url: location.pathname + location.search, chips: [...document.querySelectorAll('.flt-chip')].length})" '"chips":1')
  assert_contains "$clicked_view" '"url":"/t/ENG/?prio=urgent"' \
    "browser: clicking a saved view navigates to its URL (via the boot-team redirect)"

  # --- create more: the dialog stays open for the next issue (task-159) ---
  # The toggle is a preference signal on #ni-modal, outside the morph and
  # the form reset. Submitting with it on posts the SAME /create, the
  # server closes the dialog as always, and the client reopens it ---
  # clearing title and description, keeping the scoping fields. The board
  # repaint is the existing broadcast: navs stays 1 throughout.
  seq_goto "$WEB/"
  more_js="() => JSON.stringify({open: getComputedStyle(document.querySelector('.ni-shade')).display !== 'none', title: document.getElementById('ni-title').value, desc: document.getElementById('ni-desc').value, focused: document.activeElement === document.getElementById('ni-title'), more: document.getElementById('ni-more').checked, assignee: document.querySelector('#ni-form select[name=assignee]').value, one: [...document.querySelectorAll('.card .title')].some(e => e.textContent === 'Create more one'), two: [...document.querySelectorAll('.card .title')].some(e => e.textContent === 'Create more two'), off: [...document.querySelectorAll('.card .title')].some(e => e.textContent === 'Create more off'), navs: performance.getEntriesByType('navigation').length, flash: document.getElementById('ni-flash').textContent})"
  # A submit click can be swallowed while the page is still settling after
  # the last-view restore redirect (seen under e2e load: playwright reports
  # the click, the button's handler never runs, the POST is never sent).
  # Click again until the probe shows the POST went through --- an extra
  # click is harmless, an empty title just refocuses the field.
  ni_submit() { # needle --- click create until the probe matches
    python3 "$REPO_ROOT"/scripts/browser_poll.py "$BROWSER_SESSION" "$more_js" "$1" \
      --click '#ni-create' --timeout 40
  }
  playwright-cli -s="$BROWSER_SESSION" click "#ni-expand" >/dev/null 2>&1 \
    || fail "playwright: opening the create dialog"
  sleep 0.4
  playwright-cli -s="$BROWSER_SESSION" click "#ni-more" >/dev/null 2>&1 \
    || fail "playwright: enabling Create more"
  scoped=$(pw_step "browser: Create more assignee select" eval \
    "() => { const s = document.querySelector('#ni-form select[name=assignee]'); if (s.options.length > 1) s.selectedIndex = 1; s.dispatchEvent(new Event('change', {bubbles: true})); return s.value }" \
    | sed -n '/### Result/{n;p;}' | tr -d '\\' | tr -d '"')
  playwright-cli -s="$BROWSER_SESSION" fill "#ni-title" "Create more one" >/dev/null 2>&1 \
    || fail "playwright: typing the first Create-more title"
  first=$(ni_submit '"one":true')
  assert_contains "$first" '"open":true' "task-159: submitting with Create more keeps the dialog open"
  assert_contains "$first" '"title":""' "task-159: the title is cleared for the next issue"
  assert_contains "$first" '"desc":""' "task-159: the description is cleared for the next issue"
  assert_contains "$first" "\"assignee\":\"$scoped\"" "task-159: the scoping select survives the submit"
  assert_contains "$first" '"one":true' "task-159: the new card repainted behind the open dialog"
  assert_contains "$first" '"navs":1' "task-159: the repaint came from the broadcast, not a reload"
  playwright-cli -s="$BROWSER_SESSION" fill "#ni-title" "Create more two" >/dev/null 2>&1 \
    || fail "playwright: typing the second Create-more title"
  second=$(ni_submit '"two":true')
  assert_contains "$second" '"open":true' "task-159: the dialog is still open for a third entry"
  assert_contains "$second" "\"assignee\":\"$scoped\"" "task-159: the scoping select survives the second submit"
  # Toggle off: the old behavior returns --- submit closes the dialog.
  playwright-cli -s="$BROWSER_SESSION" click "#ni-more" >/dev/null 2>&1 \
    || fail "playwright: disabling Create more"
  playwright-cli -s="$BROWSER_SESSION" fill "#ni-title" "Create more off" >/dev/null 2>&1 \
    || fail "playwright: typing the toggle-off title"
  turned_off=$(ni_submit '"off":true')
  assert_contains "$turned_off" '"open":false' "task-159: with the toggle off the dialog closes as before"
  # The preference is a signal, not a form field: it outlives opens and
  # closes without a reload (el.reset() re-applies it on every open).
  playwright-cli -s="$BROWSER_SESSION" click "#ni-expand" >/dev/null 2>&1 \
    || fail "playwright: reopening the create dialog"
  sleep 0.4
  playwright-cli -s="$BROWSER_SESSION" click "#ni-more" >/dev/null 2>&1 \
    || fail "playwright: re-enabling Create more"
  playwright-cli -s="$BROWSER_SESSION" press Escape >/dev/null 2>&1
  sleep 0.3
  playwright-cli -s="$BROWSER_SESSION" click "#ni-expand" >/dev/null 2>&1 \
    || fail "playwright: reopening the create dialog"
  sleep 0.4
  assert_contains "$(page_until "$more_js" '"open":true')" '"more":true' \
    "task-159: the toggle keeps its state across dialog opens"
  # A failed create must not clear anything: a hidden first `state` field
  # makes the server answer "unknown state 'bogus'" through the flash.
  playwright-cli -s="$BROWSER_SESSION" eval \
    "() => { const h = document.createElement('input'); h.type = 'hidden'; h.name = 'state'; h.value = 'bogus'; document.getElementById('ni-form').prepend(h); return 'ok' }" >/dev/null 2>&1
  playwright-cli -s="$BROWSER_SESSION" fill "#ni-title" "Create more doomed" >/dev/null 2>&1 \
    || fail "playwright: typing the doomed title"
  playwright-cli -s="$BROWSER_SESSION" fill "#ni-desc" "Repro details stay here — unsaved" >/dev/null 2>&1 \
    || fail "playwright: typing the rejected create description"
  rejected=$(ni_submit 'unknown state')
  assert_contains "$rejected" '"title":"Create more doomed"' "task-159: a failed create keeps the typed title"
  assert_contains "$rejected" '"open":true' "task-159: a failed create keeps the dialog open"
  assert_contains "$rejected" '"focused":true' "task-159: a failed create returns focus to the title"
  assert_contains "$rejected" '"desc":"Repro details stay here — unsaved"' "failed create keeps the typed description"
  playwright-cli -s="$BROWSER_SESSION" run-code "async page => { await page.screenshot({path: '/tmp/lll-131-create.png'}); }" >/dev/null 2>&1
  create_failure=$(pw_step "browser: create failure (browser_create_failure.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_create_failure.js)")
  assert_contains "$create_failure" 'create error readable inside dialog; keyboard retry and fresh-open clearing passed' "browser: create failure stays accessible inside dialog"
  assert_cli_lacks "task-159: a failed Create-more submit wrote a record" "Create more doomed" \
    "$LIN" issue list

  # --- task-206: props-panel controls stay inside the panel ---------------
  # A select sizes to its widest option, so one long member or project name
  # used to push the Assignee/Project controls past the panel's right edge.
  # Measured in a real browser, at desktop width and the 720px stacked
  # layout, against names built to be absurd.
  "$LIN" member add --confirm-admin -n "task-206 member with an absurdly long display name for the overflow probe" >/dev/null
  "$LIN" project create -n "task-206 project with an equally absurd name for the same overflow probe" >/dev/null
  out=$("$LIN" issue create -t "task-206 overflow probe" \
    --assignee "task-206 member with an absurdly long display name for the overflow probe" \
    --project "task-206 project with an equally absurd name for the same overflow probe")
  key206=$(printf '%s' "$out" | sed -n 's/^Created \([A-Z][A-Z0-9]*-[0-9]*\):.*/\1/p')
  [ -n "$key206" ] || fail "task-206: could not create the overflow-probe issue: $out"
  seq_goto "$WEB/issue/$key206"
  overflow_js='() => { const p = document.querySelector(".props").getBoundingClientRect(); const n = [...document.querySelectorAll(".prop, .prop *")].filter(el => el.getBoundingClientRect().right > p.right + 1).length; return JSON.stringify({w: innerWidth, overflow: n}) }'
  for w in 1280 700; do
    playwright-cli -s="$BROWSER_SESSION" resize "$w" 900 >/dev/null 2>&1 \
      || fail "playwright: resizing to ${w}px"
    assert_contains "$(page_state "$overflow_js")" '"overflow":0' \
      "task-206: props controls stay inside the panel at ${w}px"
  done
  playwright-cli -s="$BROWSER_SESSION" resize 1280 800 >/dev/null 2>&1
  # LLL-131: submit a real browser state change that the server rejects.
  state_before=$("$LIN" issue view "$key206" --json | jq -r '.state')
  state_failure=$(pw_step "browser: state failure (browser_state_failure.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_state_failure.js)")
  assert_contains "$state_failure" 'state failure shown in browser and stored state unchanged' "browser: failed state action shows server flash and preserves persisted state"
  printf '%s\n' "$state_failure" > /tmp/lll-131-state-result.log
  [ "$("$LIN" issue view "$key206" --json | jq -r '.state')" = "$state_before" ] \
    || fail "browser rejected state action changed persisted state"
  # The probe issue would skew the count-sensitive table sections below.
  "$LIN" issue delete "$key206" --yes >/dev/null

  # LLL-519: a chip toggle on a page rendered before another writer added a
  # label must keep that label. /events is aborted so the live morph cannot
  # refresh the page first: the click lands on exactly the stale read the
  # race needs, every run. Before the fix the picker posted the page's whole
  # checked set and race-b was dropped.
  "$LIN" label create -n race-a >/dev/null
  "$LIN" label create -n race-b >/dev/null
  out=$("$LIN" issue create -t "LLL-519 label race")
  key519=$(printf '%s' "$out" | sed -n 's/^Created \([A-Z][A-Z0-9]*-[0-9]*\):.*/\1/p')
  [ -n "$key519" ] || fail "LLL-519: could not create the race issue: $out"
  seq_goto "$WEB/issue/$key519"
  frozen=$(pw_step "browser: LLL-519 freezing the race page" run-code "async page => {
    await page.route(u => u.pathname === '/events', r => r.abort());
    await page.goto(page.url(), {waitUntil: 'domcontentloaded'});
    await page.locator('#labels-form .lab-add').waitFor();
    return 'race page frozen';
  }")
  assert_contains "$frozen" 'race page frozen' "LLL-519: issue page loaded without live updates"
  "$LIN" issue update "$key519" --add-label race-b >/dev/null
  race=$(pw_step "browser: LLL-519 race toggle" run-code "async page => {
    try {
      const form = page.locator('#labels-form');
      if (await form.locator('input:checked').count() !== 0) throw new Error('page was not stale: race-b already rendered');
      await form.locator('.lab-add').click();
      const posted = page.waitForResponse(r => r.url().split('?')[0].endsWith('/labels') && r.request().method() === 'POST');
      await form.locator('.lab-cands label', {hasText: 'race-a'}).click();
      const r = await posted;
      if (r.status() !== 200) throw new Error('labels POST answered ' + r.status());
      return 'race toggle posted';
    } finally {
      await page.unrouteAll();
    }
  }")
  assert_contains "$race" 'race toggle posted' "LLL-519: the board toggled race-a on the stale page"
  labels519=$("$LIN" issue view "$key519" --json | jq -r '[.expand.labels[]?.name] | sort | join(",")')
  [ "$labels519" = "race-a,race-b" ] \
    || fail "LLL-519: board toggle dropped the label the CLI added after the page rendered: got '$labels519'"
  "$LIN" issue delete "$key519" --yes >/dev/null
  "$LIN" label delete race-a >/dev/null
  "$LIN" label delete race-b >/dev/null

  "$LIN" team create --key ASGN -n "Assignment browser" >/dev/null
  "$LIN" issue create --team ASGN -t "Claimed assignment browser" >/dev/null
  "$LIN" issue claim ASGN-1 >/dev/null
  assignment_browser=$(pw_step "browser: assignment (browser_assignment.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_assignment.js)")
  assert_contains "$assignment_browser" "Assignment browser passed:" "assignment browser result"
  assert_not_contains "$assignment_browser" "### Error" "assignment browser errors"
  "$LIN" issue view ASGN-1 --json | python3 -c 'import json,sys; row=json.load(sys.stdin); assert row["claim"] is None and row["assignee"] == ""'

  # LLL-837: an open ask is a badge on the card, in whatever column, and a
  # question with an answer form on the issue page; answering there closes it.
  "$LIN" team create --key ASKB -n "Asks browser" >/dev/null
  "$LIN" issue create --team ASKB -t "Needs a human browser" >/dev/null
  "$LIN" issue update ASKB-1 --state in-review >/dev/null
  # LLL-910: the label needs a login whose person allowed agents.
  ASK_HOME="$DATA_DIR/asks-allowed"
  mkdir -p "$ASK_HOME/lll"
  printf 'url = "%s"\ntoken = "%s"\nagents = "allow"\n' "$LLL_URL" "$LLL_TOKEN" > "$ASK_HOME/lll/lll.toml"
  chmod 600 "$ASK_HOME/lll/lll.toml"
  env -u LLL_TOKEN LLL_CONFIG_HOME="$ASK_HOME" "$LIN" issue ask ASKB-1 "Ship behind a flag?" --agent wt-a >/dev/null
  # LLL-1016: the reload-only table and its raw output mark the same issue.
  assert_contains "$(wcurl -sf "$WEB/t/ASKB/issues")" 'class="card-ask" title="Ship behind a flag?">Needs human' "issues table shows open ask"
  assert_contains "$(wcurl -sf "$WEB/t/ASKB/issues?raw")" 'Needs a human browser · Needs human' "raw table shows open ask"
  asks_browser=$(pw_step "browser: asks (browser_asks.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_asks.js)")
  assert_contains "$asks_browser" "Asks browser passed" "asks browser result"
  assert_not_contains "$asks_browser" "### Error" "asks browser errors"
  "$LIN" issue view ASKB-1 --json | python3 -c 'import json,sys; row=json.load(sys.stdin); assert row["needs_human"] is False and row["open_asks"] == [] and row["state"] == "in-review", row'
  "$LIN" issue ask ASKB-1 --json | python3 -c 'import json,sys; ask=json.load(sys.stdin)["items"][0]; assert ask["status"] == "answered" and ask["answer"] == "Ship behind the flag." and ask["answered_by"], ask'
  answered_table=$(wcurl -sf "$WEB/t/ASKB/issues")
  assert_contains "$answered_table" 'Needs a human browser' "answered issue stays in issues table"
  assert_not_contains "$answered_table" 'class="card-ask"' "answered ask no longer marked in issues table"
  answered_raw=$(wcurl -sf "$WEB/t/ASKB/issues?raw")
  assert_contains "$answered_raw" 'Needs a human browser' "answered issue stays in raw table"
  assert_not_contains "$answered_raw" '· Needs human' "answered ask no longer marked in raw table"


  # LLL-1006: a create whose connection drops is sent again, and stored once.
  "$LIN" team create --key KEYW -n "Keyed writes browser" >/dev/null
  "$LIN" issue create --team KEYW -t "Keyed writes browser" >/dev/null
  keyed_writes=$(pw_step "browser: keyed writes (browser_keyed_writes.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_keyed_writes.js)")
  assert_contains "$keyed_writes" 'keyed writes passed' "browser: a resent create is stored once"
  assert_not_contains "$keyed_writes" "### Error" "keyed writes browser errors"

  # LLL-1043: a write confirms itself without taking focus or a draft.
  toasts_js=$(sed -e "s|__TEAM__|KEYW|g" "$REPO_ROOT"/scripts/browser_toasts.js)
  toasts=$(pw_step "browser: toasts (browser_toasts.js)" run-code "$toasts_js")
  assert_contains "$toasts" 'toasts confirm writes and keep focus and drafts' "browser: toasts"

  # LLL-1007: a write that cannot reach the server says so, then lands.
  stalled_write=$(pw_step "browser: stalled write (browser_stalled_write.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_stalled_write.js)")
  assert_contains "$stalled_write" 'stalled write passed' "browser: a write that cannot reach the server says so"
  assert_not_contains "$stalled_write" "### Error" "stalled write browser errors"

  # LLL-1022: delayed write buttons mark aria-busy, dim, keep focus, survive
  # live morphs, block duplicate clicks and recover on refusal or failure.
  BUSY_PROBE=$("$LIN" issue create --team KEYW -t "Busy button probe" --json)
  BUSY_KEY=$(printf '%s' "$BUSY_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  env -u LLL_TOKEN LLL_CONFIG_HOME="$ASK_HOME" "$LIN" issue ask "$BUSY_KEY" "Should we ship busy buttons?" --agent wt-a >/dev/null
  busy_js=$(sed -e "s|__WEB__|$WEB|" -e "s|__KEY__|$BUSY_KEY|" "$REPO_ROOT"/scripts/browser_busy_buttons.js)
  busy_browser=$(pw_step "browser: busy write buttons (browser_busy_buttons.js)" run-code "$busy_js")
  assert_contains "$busy_browser" 'busy buttons browser passed' "browser: write buttons stay busy through slow requests and live morphs"
  assert_not_contains "$busy_browser" "### Error" "busy buttons browser errors"

  # LLL-101: save/reorder one row while other rows have unsaved drafts.
  for suffix in A B; do
    "$LIN" label create -n "Draft label $suffix" >/dev/null
    "$LIN" project create -n "Draft project $suffix" >/dev/null
  done
  seq_goto "$WEB/settings/labels"
  "$LIN" member create --confirm-admin -n "A long agent member name that needs to stay inside a narrow settings form" >/dev/null
  drafts_browser=$(pw_step "browser: settings drafts (browser_settings_drafts.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_settings_drafts.js)")
  assert_contains "$drafts_browser" 'settings drafts survive reordered label and project saves' "browser: settings row drafts survive saves and reordering"
  for prefix in "Z saved" "Unsaved"; do
    suffix=A
    [ "$prefix" = "Unsaved" ] && suffix=B
    "$LIN" label delete "$prefix label $suffix" >/dev/null
    "$LIN" project delete "$prefix project $suffix" >/dev/null
  done

  "$LIN" project create -n "Layout browser project" >/dev/null
  LAYOUT_PROBE=$("$LIN" issue create -t "Layout browser issue" --project "Layout browser project" --json)
  LAYOUT_KEY=$(printf '%s' "$LAYOUT_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  seq_goto "$WEB/t/ENG/issues"
  python3 "$REPO_ROOT/scripts/browser_saved_view_dialogs.py" "$BROWSER_SESSION" "$WEB/t/ENG/"
  saved_views_browser=$(pw_step "browser: saved views (browser_saved_views.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_saved_views.js)")
  assert_contains "$saved_views_browser" 'saved view deletion and project layouts browser passed' "browser: saved view deletion and project layouts"
  assert_not_contains "$saved_views_browser" "### Error" "saved views browser errors"
  "$LIN" issue delete "$LAYOUT_KEY" --yes >/dev/null
  "$LIN" project delete "Layout browser project" --yes >/dev/null

  for entry in 'Alpha planned' 'Beta planned' 'Started started' 'Paused paused' 'Completed completed' 'Cancelled cancelled'; do
    read -r name status <<< "$entry"
    "$LIN" project create -n "Grouping $name" --status "$status" >/dev/null
  done
  "$LIN" team create --key PGP -n "Grouping other team" >/dev/null
  "$LIN" project create --team PGP -n "Grouping Other team" --status started >/dev/null
  "$LIN" team create --key PG0 -n "Grouping empty team" >/dev/null
  seq_goto "$WEB/t/ENG/projects"
  project_groups_browser=$(pw_step "browser: project grouping (browser_project_groups.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_project_groups.js)")
  assert_contains "$project_groups_browser" 'project grouping passed:' "browser: project grouping and remembered collapse state"
  assert_not_contains "$project_groups_browser" "### Error" "project grouping browser errors"
  for name in Alpha Beta Started Paused Completed Cancelled; do
    "$LIN" project delete "Grouping $name" --yes >/dev/null
  done
  "$LIN" project delete --team PGP "Grouping Other team" --yes >/dev/null
  "$LIN" team delete PGP --yes >/dev/null
  "$LIN" team delete PG0 --yes >/dev/null

  # LLL-233: exercise the actual row morph, cancellation and confirmation.
  "$LIN" project create -n "Deletion browser project" >/dev/null
  "$LIN" member add --confirm-admin -n "Deletion browser member" >/dev/null
  DELETE_PROBE=$("$LIN" issue create -t "Deletion browser issue" --project "Deletion browser project" --assignee "Deletion browser member" --json)
  DELETE_KEY=$(printf '%s' "$DELETE_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  seq_goto "$WEB/settings/projects"
  deletion_browser=$(pw_step "browser: settings deletion (browser_settings_delete.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_settings_delete.js)")
  assert_contains "$deletion_browser" 'settings deletion browser passed' "browser: settings deletion review and cancellation"
  "$LIN" issue view "$DELETE_KEY" --json | jq -e '.project == "" and .assignee == ""' >/dev/null \
    || fail "browser deletion should preserve issue and clear project and assignee"
  "$LIN" issue delete "$DELETE_KEY" --yes >/dev/null

  # LLL-447, LLL-1042: the ⌘K palette, on every page, ranked by the search engine,
  # plus safe commands (New issue and Copy agent instructions) including when
  # competing issue search hits arrive and on a non-boot team's non-board page.
  CMDK_PROBE=$("$LIN" issue create -t "Palette landing probe" --json)
  CMDK_KEY=$(printf '%s' "$CMDK_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  CMDK_NI_PROBE=$("$LIN" issue create -t "New issue button is misaligned" --json)
  CMDK_NI_KEY=$(printf '%s' "$CMDK_NI_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  CMDK_CP_PROBE=$("$LIN" issue create -t "Copy agent instructions says wrong team" --json)
  CMDK_CP_KEY=$(printf '%s' "$CMDK_CP_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  "$LIN" team create --key CMDK2 -n "Palette second team" >/dev/null
  cmdk_js=$(sed -e "s|__WEB__|$WEB|" -e "s|__KEY__|$CMDK_KEY|" -e "s|__QUERY__|Palette landing|" -e "s|__OTHER_TEAM__|CMDK2|" \
    -e "s|__NI_HIT_KEY__|$CMDK_NI_KEY|" -e "s|__CP_HIT_KEY__|$CMDK_CP_KEY|" \
    "$REPO_ROOT"/scripts/browser_cmdk.js)
  cmdk_browser=$(pw_step "browser: cmd+K palette" run-code "$cmdk_js")
  assert_contains "$cmdk_browser" 'cmdk palette browser passed' "browser: the cmd+K palette opens, filters, searches and lands"
  CMDK2_LIST=$("$LIN" issue list --team CMDK2)
  assert_contains "$CMDK2_LIST" "Palette shell composer issue" "palette New issue on non-board page created issue in that page's team"
  "$LIN" issue delete "$CMDK_KEY" --yes >/dev/null
  "$LIN" issue delete "$CMDK_NI_KEY" --yes >/dev/null
  "$LIN" issue delete "$CMDK_CP_KEY" --yes >/dev/null
  "$LIN" issue delete CMDK2-1 --yes >/dev/null
  "$LIN" team delete CMDK2 --yes >/dev/null

  # LLL-718/719, LLL-1008: the hidden agent line, the copy button on board and issue,
  # and the bot prompt copy fallback when navigator.clipboard is absent.
  COPY_PROBE=$("$LIN" issue create -t "Agent copy probe" --json)
  COPY_KEY=$(printf '%s' "$COPY_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  copy_js=$(sed -e "s|__WEB__|$WEB|" -e "s|__TEAM__|$LLL_TEAM|" -e "s|__KEY__|$COPY_KEY|" \
    -e "s|__MEMBER_TOKEN__|$WEB_TOKEN|" "$REPO_ROOT"/scripts/browser_agent_copy.js)
  copy_browser=$(pw_step "browser: Copy agent instructions" run-code "$copy_js")
  assert_contains "$copy_browser" 'agent copy browser passed' "browser: Copy agent instructions copies the scoped text"
  "$LIN" bot remove --confirm-admin bot-copy-http-probe --yes >/dev/null
  "$LIN" issue delete "$COPY_KEY" --yes >/dev/null

  # LLL-531/532: '?' sheet, '/' search and g-chords, including the keys that must not act.
  shortcuts_js=$(sed -e "s|__WEB__|$WEB|" "$REPO_ROOT"/scripts/browser_shortcuts.js)
  shortcuts_browser=$(pw_step "browser: keyboard shortcuts sheet" run-code "$shortcuts_js")
  assert_contains "$shortcuts_browser" 'keyboard shortcuts browser passed' "browser: ? sheet, / search and g-chords, never while typing"

  # LLL-1029: native modal <dialog> focus trap, Escape, 390px scroll, and plain-HTTP bot copy.
  modal_js=$(sed -e "s|__WEB__|$WEB|" -e "s|__TEAM__|$LLL_TEAM|" -e "s|__BOARD_TOKEN__|$BOARD_TOKEN|" -e "s|__MEMBER_TOKEN__|$WEB_TOKEN|" \
    "$REPO_ROOT"/scripts/browser_modal_dialogs.js)
  modal_browser=$(pw_step "browser: modal dialogs (browser_modal_dialogs.js)" run-code "$modal_js")
  assert_contains "$modal_browser" 'modal dialogs browser passed' "browser: new-issue and bot-prompt modal dialogs"

  # LLL-94: title and state changes refresh favorites on both realtime pages.
  FAV_PROBE=$("$LIN" issue create -t "Favorite live original" --json)
  FAV_KEY=$(printf '%s' "$FAV_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  web_post "POST favorite" "$WEB/favorite?key=$FAV_KEY&on=true" >/dev/null
  fav_js="() => { const a = document.querySelector('#rail-favorites a[href=\"/issue/$FAV_KEY\"]'); return JSON.stringify({title: a?.querySelector('.rg-title')?.textContent || '', state: a?.querySelector('use')?.getAttribute('href') || '', rail: document.getElementById('rail').dataset.probe, navs: performance.getEntriesByType('navigation').length}); }"
  for fav_page in "$WEB/" "$WEB/issue/$FAV_KEY"; do
    if [ "$fav_page" = "$WEB/" ]; then fav_kind=board; fav_state=done; else fav_kind=issue; fav_state=in-progress; fi
    fav_ready=$(pw_step "browser: favorite stream registration" run-code "async page => { const ready = page.waitForResponse(r => r.url().startsWith('$WEB/events?page=$fav_kind')); await page.goto('$fav_page'); await ready; await page.locator('#rail-favorites a[href=\"/issue/$FAV_KEY\"]').waitFor(); await page.locator('#rail').evaluate(el => el.dataset.probe = 'favorite-rail-kept'); return 'favorite stream ready'; }")
    assert_contains "$fav_ready" 'favorite stream ready' "browser: favorite stream registered"
    "$LIN" issue update "$FAV_KEY" --title "Favorite live $fav_state" --state "$fav_state" >/dev/null
    fav_live=$(page_until "$fav_js" "#st-$fav_state")
    assert_contains "$fav_live" "Favorite live $fav_state" "browser: favorite title follows issue changes"
    assert_contains "$fav_live" "#st-$fav_state" "browser: favorite state icon follows issue changes"
    assert_contains "$fav_live" '"rail":"favorite-rail-kept"' "browser: favorite update preserves outer rail"
    assert_contains "$fav_live" '"navs":1' "browser: favorite update needs no reload"
  done
  playwright-cli -s="$BROWSER_SESSION" run-code "async page => { await page.locator('#rail-favorites').scrollIntoViewIfNeeded(); await page.screenshot({path:'/tmp/lll-94-favorites.png'}); }" >/dev/null 2>&1
  "$LIN" issue delete "$FAV_KEY" --yes >/dev/null
  fav_deleted=$(page_until "$fav_js" '"title":""')
  assert_contains "$fav_deleted" '"title":""' "browser: deleted favorite leaves the open rail"
  assert_contains "$fav_deleted" '"rail":"favorite-rail-kept"' "browser: favorite deletion preserves outer rail"

  # LLL-1048: live updates briefly highlight any card that moves column or position,
  # and keep the highlight off when prefers-reduced-motion: reduce is active.
  MOVE_A=$("$LIN" issue create -t "Card move probe A" --json)
  MOVE_A_ID=$(printf '%s' "$MOVE_A" | jq -r '.id')
  MOVE_A_KEY=$(printf '%s' "$MOVE_A" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  MOVE_B=$("$LIN" issue create -t "Card move probe B" --json)
  MOVE_B_ID=$(printf '%s' "$MOVE_B" | jq -r '.id')
  MOVE_B_KEY=$(printf '%s' "$MOVE_B" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  move_ready=$(pw_step "browser: card move highlight setup" run-code "async page => {
    await page.emulateMedia({reducedMotion: 'no-preference'});
    const ready = page.waitForResponse(r => r.url().startsWith('$WEB/events?page=board'));
    await page.goto('$WEB/');
    await ready;
    await page.locator('#col-todo #issue-$MOVE_A_ID').waitFor();
    await page.locator('#col-todo #issue-$MOVE_B_ID').waitFor();
    await page.evaluate(() => {
      window.__cardMoveLog = [];
      const seen = new Map();
      const record = () => {
        for (const el of document.querySelectorAll('#board .card[id]')) {
          const on = el.classList.contains('card-moved');
          const prev = seen.get(el.id) || false;
          if (on !== prev) {
            seen.set(el.id, on);
            window.__cardMoveLog.push({id: el.id, on, t: Date.now()});
          }
        }
      };
      record();
      window.__cardMoveObs = new MutationObserver(record);
      window.__cardMoveObs.observe(document.getElementById('board'), {
        subtree: true, childList: true, attributes: true, attributeFilter: ['class']
      });
    });
    return 'card move ready';
  }")
  assert_contains "$move_ready" 'card move ready' "browser: card move observer attached"
  "$LIN" issue update "$MOVE_A_KEY" --state in-progress >/dev/null
  move_col=$(pw_step "browser: card move cross-column highlight" run-code "async page => {
    await page.locator('#col-in-progress #issue-$MOVE_A_ID').waitFor();
    await page.waitForFunction((id) => {
      const evs = window.__cardMoveLog.filter(e => e.id === id);
      return evs.some(e => e.on) && evs.some(e => !e.on);
    }, 'issue-$MOVE_A_ID', {timeout: 5000});
    const result = await page.evaluate(([aId, bId]) => {
      const aEvs = window.__cardMoveLog.filter(e => e.id === aId);
      const bEvs = window.__cardMoveLog.filter(e => e.id === bId);
      const onEv = aEvs.find(e => e.on);
      const offEv = aEvs.find(e => !e.on && e.t >= onEv.t);
      return {
        applied: Boolean(onEv),
        removed: Boolean(offEv),
        stillOn: document.getElementById(aId)?.classList.contains('card-moved') || false,
        durationMs: offEv ? offEv.t - onEv.t : -1,
        siblingHighlighted: bEvs.some(e => e.on),
      };
    }, ['issue-$MOVE_A_ID', 'issue-$MOVE_B_ID']);
    if (!result.applied || !result.removed || result.stillOn) throw new Error('cross-column highlight failed: ' + JSON.stringify(result));
    if (result.durationMs < 700 || result.durationMs > 2500) throw new Error('highlight duration out of ~1s range: ' + JSON.stringify(result));
    if (result.siblingHighlighted) throw new Error('stationary sibling highlighted on column move: ' + JSON.stringify(result));
    await page.evaluate(() => { window.__cardMoveLog = []; });
    await page.emulateMedia({reducedMotion: 'reduce'});
    return 'cross-column highlight passed';
  }")
  assert_contains "$move_col" 'cross-column highlight passed' "browser: card move highlights ~1s and clears"
  "$LIN" issue update "$MOVE_A_KEY" --state in-review >/dev/null
  move_reduced=$(pw_step "browser: card move reduced motion" run-code "async page => {
    await page.locator('#col-in-review #issue-$MOVE_A_ID').waitFor();
    await page.waitForTimeout(250);
    const anyHighlight = await page.evaluate(() => window.__cardMoveLog.some(e => e.on));
    await page.emulateMedia({reducedMotion: 'no-preference'});
    await page.evaluate(() => { window.__cardMoveObs?.disconnect(); });
    if (anyHighlight) throw new Error('card highlighted despite prefers-reduced-motion: reduce');
    return 'reduced motion passed';
  }")
  assert_contains "$move_reduced" 'reduced motion passed' "browser: card move highlight stays off for reduced motion"
  "$LIN" issue delete "$MOVE_A_KEY" --yes >/dev/null
  "$LIN" issue delete "$MOVE_B_KEY" --yes >/dev/null

  # LLL-1052: each card has a ··· safe actions menu (keyboard + touch), and
  # the issue page has a Copy key button.
  MENU_PROBE=$("$LIN" issue create -t "Card menu probe" --json)
  MENU_KEY=$(printf '%s' "$MENU_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  menu_js=$(sed -e "s|__WEB__|$WEB|" -e "s|__TEAM__|$LLL_TEAM|" -e "s|__KEY__|$MENU_KEY|" \
    "$REPO_ROOT"/scripts/browser_card_menu.js)
  menu_browser=$(pw_step "browser: card menu and Copy key (browser_card_menu.js)" run-code "$menu_js")
  assert_contains "$menu_browser" 'card menu browser passed' "browser: card ··· menu (keyboard + touch) and issue Copy key button"
  "$LIN" issue delete "$MENU_KEY" --yes >/dev/null

  # LLL-1053: one-line "Add child" field on the issue page creates children on Enter
  # and updates the children list and done/total live with no progress bar.
  ADDCHILD_PROBE=$("$LIN" issue create -t "Add child parent probe" --json)
  ADDCHILD_KEY=$(printf '%s' "$ADDCHILD_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  addchild_js=$(sed -e "s|__WEB__|$WEB|" -e "s|__TEAM__|$LLL_TEAM|" -e "s|__KEY__|$ADDCHILD_KEY|" \
    "$REPO_ROOT"/scripts/browser_add_child.js)
  addchild_browser=$(pw_step "browser: issue page Add child field (browser_add_child.js)" run-code "$addchild_js")
  assert_contains "$addchild_browser" 'add child browser passed' "browser: issue page Add child creates children live"
  ADDCHILD_COUNT=$("$LIN" issue list --parent "$ADDCHILD_KEY" --json | jq '.items | length')
  [ "$ADDCHILD_COUNT" = "2" ] || fail "browser: Add child persisted two children under parent (got $ADDCHILD_COUNT)"
  # Cross-team parent refusal: creating in another team with this parent must fail and create nothing.
  "$LIN" team create --key XPAR -n "Cross-team parent guard" >/dev/null
  xpar_resp=$(web_post "POST cross-team parent" "$WEB/create" \
    --data-urlencode "team=XPAR" --data-urlencode "parent=$ADDCHILD_KEY" --data-urlencode "title=Rejected cross-team child")
  assert_contains "$xpar_resp" "same team" "create_write refuses parent from another team"
  XPAR_COUNT=$("$LIN" issue list --team XPAR --json | jq '.items | length')
  [ "$XPAR_COUNT" = "0" ] || fail "cross-team parent refusal created no issue (got $XPAR_COUNT)"
  "$LIN" team delete XPAR --yes >/dev/null
  for cid in $("$LIN" issue list --parent "$ADDCHILD_KEY" --json | jq -r '.items[] | .expand.team.key + "-" + (.number | tostring)'); do
    "$LIN" issue delete "$cid" --yes >/dev/null
  done
  "$LIN" issue delete "$ADDCHILD_KEY" --yes >/dev/null

  # LLL-1068: fold runs of >= 5 consecutive bot comments on issue page (newest open,
  # Show all N), never hiding asks or human replies, while keeping ?raw and search full.
  FOLD_PROBE=$("$LIN" issue create -t "Bot fold thread probe" --json)
  FOLD_KEY=$(printf '%s' "$FOLD_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  FOLD_BOT_TOKEN=$("$LIN" bot create bot-fold-probe --json | jq -r '.token')
  FOLD_NEEDLE="foldtoken1068alpha"
  LLL_TOKEN="$FOLD_BOT_TOKEN" "$LIN" issue comment "$FOLD_KEY" -b "Bot progress 1 $FOLD_NEEDLE" >/dev/null
  for n in 2 3 4 5 6; do
    LLL_TOKEN="$FOLD_BOT_TOKEN" "$LIN" issue comment "$FOLD_KEY" -b "Bot progress $n" >/dev/null
  done
  "$LIN" issue comment "$FOLD_KEY" -b "Human reply stays visible" >/dev/null
  LLL_TOKEN="$FOLD_BOT_TOKEN" "$LIN" issue ask "$FOLD_KEY" --agent fold-bot -b "Should we ship this?" >/dev/null
  fold_js=$(sed -e "s|__WEB__|$WEB|" -e "s|__TEAM__|$LLL_TEAM|" -e "s|__KEY__|$FOLD_KEY|" -e "s|__NEEDLE__|$FOLD_NEEDLE|" \
    "$REPO_ROOT"/scripts/browser_bot_fold.js)
  fold_browser=$(pw_step "browser: bot comment fold (browser_bot_fold.js)" run-code "$fold_js")
  assert_contains "$fold_browser" 'bot fold browser passed' "browser: bot comment fold, Show all, ?raw and search"
  # Live arrivals on an open page: 4 visible bot comments stay visible when #5 and #6 arrive live.
  LIVEFOLD_PROBE=$("$LIN" issue create -t "Bot live arrivals probe" --json)
  LIVEFOLD_KEY=$(printf '%s' "$LIVEFOLD_PROBE" | jq -r '.expand.team.key + "-" + (.number | tostring)')
  for n in 1 2 3 4; do
    LLL_TOKEN="$FOLD_BOT_TOKEN" "$LIN" issue comment "$LIVEFOLD_KEY" -b "Live bot $n" >/dev/null
  done
  livefold_ready=$(pw_step "browser: live bot arrivals setup" run-code "async page => {
    const ready = page.waitForResponse(r => r.url().startsWith('$WEB/events?page=issue'));
    await page.goto('$WEB/t/$LLL_TEAM/issue/$LIVEFOLD_KEY');
    await ready;
    for (let i = 1; i <= 4; i++) await page.locator('#comments .comment', {hasText: 'Live bot ' + i}).waitFor({state: 'visible'});
    return 'livefold-ready';
  }")
  assert_contains "$livefold_ready" 'livefold-ready' "browser: 4 bot comments start visible"
  LLL_TOKEN="$FOLD_BOT_TOKEN" "$LIN" issue comment "$LIVEFOLD_KEY" -b "Live bot 5" >/dev/null
  LLL_TOKEN="$FOLD_BOT_TOKEN" "$LIN" issue comment "$LIVEFOLD_KEY" -b "Live bot 6" >/dev/null
  livefold_after=$(pw_step "browser: live bot arrivals stay visible" run-code "async page => {
    await page.locator('#comments .comment', {hasText: 'Live bot 6'}).waitFor({state: 'visible'});
    for (let i = 1; i <= 6; i++) {
      if (!await page.locator('#comments .comment', {hasText: 'Live bot ' + i}).isVisible()) {
        throw new Error('Live bot ' + i + ' was hidden on live arrival');
      }
    }
    return 'livefold-passed';
  }")
  assert_contains "$livefold_after" 'livefold-passed' "browser: already-visible and live-arrived bot comments stay visible"
  "$LIN" issue delete "$LIVEFOLD_KEY" --yes >/dev/null
  "$LIN" issue delete --confirm-admin "$FOLD_KEY" --force --reason "e2e cleanup" --yes >/dev/null
  "$LIN" bot remove --confirm-admin bot-fold-probe --force --yes >/dev/null

  playwright-cli -s="$BROWSER_SESSION" close >/dev/null 2>&1 || true
  echo "e2e_web: browser-level realtime check passed"
  echo "e2e_web: browser-level /search live-typing check passed"
fi

# --- issue descriptions render markdown, like comments (task-21) ---
"$LIN" issue update ENG-1 --description '## Heading

Some **bold** text and `code`.

<script>alert(1)</script>' >/dev/null
page=$(wcurl -sf "$WEB/issue/ENG-1")
assert_contains "$page" '<div id="issue-description" class="issue-desc md">' "description uses the shared markdown container"
assert_contains "$page" "<h2>Heading</h2>" "description renders a markdown heading"
assert_contains "$page" "<strong>bold</strong>" "description renders bold"
assert_contains "$page" "<code>code</code>" "description renders inline code"
assert_not_contains "$page" "<script>alert" "raw HTML in a description stays out of the page"

# --- descriptions hard-wrap too, and raw HTML stays dropped (task-45) ---
"$LIN" issue update ENG-1 --description 'desc line one
desc line two

<b>raw</b> markup' >/dev/null
page=$(wcurl -sf "$WEB/issue/ENG-1")
assert_contains "$page" "desc line one<br>" "single newline in a description becomes a line break"
assert_not_contains "$page" "<b>raw</b>" "raw HTML in a description is still dropped with hard wraps on"

# --- GFM, syntax highlighting, and mermaid (task-42) ---
"$LIN" issue update ENG-1 --description '| pick | why |
| --- | --- |
| goldmark | GFM |

~~dropped~~ and https://example.com/gfm and

- [x] shipped

```go
func main() {}
```

```mermaid
graph TD; A-->B;
```' >/dev/null
page=$(wcurl -sf "$WEB/issue/ENG-1")
assert_contains "$page" "<th>pick</th>" "GFM table renders as a table"
assert_not_contains "$page" "| pick | why |" "GFM table is not left as literal pipes"
assert_contains "$page" "<del>dropped</del>" "GFM strikethrough renders"
assert_contains "$page" '<a href="https://example.com/gfm">' "GFM autolink renders"
assert_contains "$page" 'type="checkbox"' "GFM task list renders a checkbox"
assert_contains "$page" 'class="chroma"' "fenced code is highlighted server-side"
assert_not_contains "$page" 'style="color:#' "chroma emits classes, not inline colors"
assert_contains "$page" '<code class="language-mermaid">' "a mermaid fence is left plain for the client"
assert_contains "$page" '/static/mermaid-init.js' "the issue page loads the mermaid initializer"
wcurl -sfI "$WEB/static/mermaid.min.js" >/dev/null || fail "vendored mermaid.min.js is not served"
wcurl -sfI "$WEB/static/mermaid-init.js" >/dev/null || fail "mermaid-init.js is not served"


# --- /issues: a sortable, filterable, bookmarkable table (task-82) ---
# The point of the table is that its whole state is in the URL, so every
# assertion below is one curl of a URL an agent could type.
issues=$(wcurl -sf "$WEB/issues") || fail "/issues did not serve"
assert_contains "$issues" '<table id="issues" class="itbl">' "the issues page renders a table"
assert_contains "$issues" 'href="/issue/ENG-1"' "the table links rows to their issue pages"
assert_contains "$issues" 'href="/t/ENG/issues?sort=-created"' "column headers sort server-side through the URL"
assert_contains "$issues" 'href="/t/ENG/issues?sort=-priority"' "priority is a sortable column"
assert_contains "$issues" 'href="/t/ENG/issues?sort=-title"' "title is a sortable column"
assert_contains "$issues" 'aria-sort="descending"' "the sorting column says so to a screen reader"

# Table data needs no JavaScript: only the shared navigation script loads.
# A page that subscribed would be morphed into the unfiltered #board.
assert_not_contains "$issues" "/static/datastar.js" "the issues page loads no Datastar"
assert_contains "$issues" "/static/navigation.js" "the issues page has phone navigation"
assert_not_contains "$issues" "data-on:" "the issues page binds no client-side handlers"
assert_not_contains "$issues" "data-init" "the issues page opens no SSE connection"

# Sorting is server-side: ascending and descending disagree about the first row.
first_row() { # url
  wcurl -sf "$WEB$1" | python3 -c '
import re, sys
keys = re.findall(r"class=\"c-id\"><a href=\"/issue/([A-Z]+-[0-9]+)\"", sys.stdin.read())
print(keys[0] if keys else "")
'
}
asc=$(first_row "/issues?sort=number")
desc=$(first_row "/issues?sort=-number")
[ -n "$asc" ] && [ -n "$desc" ] || fail "the sorted table returned no rows: '$asc' / '$desc'"
[ "$asc" != "$desc" ] || fail "?sort=number and ?sort=-number both start at $asc"
[ "$asc" = "ENG-1" ] || fail "?sort=number should start at ENG-1, got $asc"

# Filters are query params, so a filtered view is a shareable URL.
todo=$(wcurl -sf "$WEB/issues?state=todo")
assert_contains "$todo" 'href="/t/ENG/issues?state=todo&amp;sort=-title"' "title sorting preserves the state filter"
assert_contains "$todo" '<option value="todo" selected>' "the chooser shows the filter the URL asked for"
assert_contains "$todo" 'class="itbl-clear"' "a filtered table offers a way back to all issues"
# A dedicated pair, so the filter assertion does not depend on what earlier
# sections left the shared issues in.
"$LIN" issue create -t "Table filter subject" >/dev/null
subject=$("$LIN" issue list --search "Table filter subject" | awk '{print $1}' | head -1)
"$LIN" issue update "$subject" --state in-review >/dev/null
in_review=$(wcurl -sf "$WEB/issues?state=in-review")
assert_contains "$in_review" "Table filter subject" "?state=in-review keeps the in-review issue"
assert_contains "$in_review" 'value="in-review" selected' "the state chooser reflects the URL"
"$LIN" issue update "$subject" --state done >/dev/null
gone=$(wcurl -sf "$WEB/issues?state=in-review")
assert_contains "$gone" 'value="in-review" selected' "the refetched table still reflects the filter"
assert_not_contains "$gone" "Table filter subject" "?state=in-review drops it once it moves on"

# The count is honest rather than a bare row tally.
assert_contains "$issues" 'class="itbl-count"' "the table states how many issues it is showing"

# A stale bookmark degrades to the unfiltered table plus the flash strip — the
# system's one error voice — never a 500.
bad=$(wcurl -sf "$WEB/issues?sort=bogus") || fail "a bad sort param returned an error status"
assert_contains "$bad" 'class="flash"' "an unknown sort field is reported in the flash strip"
assert_contains "$bad" "unknown sort field" "the flash names the rejected field"
assert_contains "$bad" '<table id="issues"' "an unknown sort field still serves the table"
bad_state=$(wcurl -sf "$WEB/issues?state=nope") || fail "a bad state param returned an error status"
assert_contains "$bad_state" "unknown state" "an unknown state is reported too"

# One rail template: the same rows on every page, differing only in which row
# reads as current. Adding this page did not touch the board's template.
issues_rail=$(rail "$issues")
rail_rows() { printf '%s' "$1" | grep -o 'href="[^"]*"' | sort; }
# The rail is live data now (favorites, saved views), so both sides are
# fetched at the same moment — a snapshot from before the browser block
# would legitimately differ by the views saved since.
board_rail_now=$(rail "$(wcurl -sf "$WEB/")")
[ "$(rail_rows "$issues_rail")" = "$(rail_rows "$board_rail_now")" ] \
  || fail "the board and issues rails offer different destinations:
$(diff <(rail_rows "$board_rail_now") <(rail_rows "$issues_rail") || true)"
assert_contains "$issues_rail" 'href="/t/ENG/issues"' "the rail has an All issues row"
assert_contains "$board_rail" 'href="/t/ENG/issues"' "the board's rail has it too"
assert_contains "$issues_rail" '<a data-g="i" href="/t/ENG/issues" class="active" aria-current="page">' "the All issues row is current on its own page"
assert_not_contains "$issues_rail" 'href="/t/ENG/" class="active"' "and the board row is not"
# --- /t/ENG/doc/SLUG: the document page (LLL-405) ---
# Decisions and findings were the one record kind with no URL: reachable only
# through `lll doc view`, which needs a terminal. Every assertion here is a
# read path onto the record the CLI already prints.
"$LIN" doc new -s board-render-decision -t "Render on the server" -k decision \
  -a web --paths web/templates \
  -b "The board renders **server-side**.

## Rejected

- A client framework: the board must work with JavaScript off." >/dev/null

doc_page=$(wcurl -sf "$WEB/t/ENG/doc/board-render-decision") \
  || fail "/t/ENG/doc/SLUG did not serve"
assert_contains "$doc_page" 'id="doc-detail"' "the doc page carries its stable id"
assert_contains "$doc_page" "Render on the server" "the page shows the title"
assert_contains "$doc_page" "board-render-decision" "the page shows the slug a reader cites"
assert_contains "$doc_page" "Decision" "the page names the kind"
assert_contains "$doc_page" "<strong>server-side</strong>" "the body is rendered markdown, not source"
assert_contains "$doc_page" "<h2>Rejected</h2>" "markdown headings render"
assert_contains "$doc_page" "web/templates" "the retrieval paths are shown"

# Same bargain as /projects and /issues: one unfiltered #board fragment goes to
# every board-scoped client, so a page that subscribed would be morphed into
# the board.
assert_not_contains "$doc_page" "/static/datastar.js" "the doc page loads no Datastar"
assert_not_contains "$doc_page" "data-init" "the doc page opens no SSE connection"
assert_contains "$doc_page" "/static/navigation.js" "the doc page has phone navigation"

# ?raw is the address bar's view source, as on every other route. The body is
# markdown already, so raw is the SOURCE - the one place the two forms could
# drift is doc_vm, which builds both.
doc_raw=$(wcurl -sf "$WEB/t/ENG/doc/board-render-decision?raw")
assert_contains "$doc_raw" "The board renders **server-side**." "raw serves the markdown source"
assert_contains "$doc_raw" "Kind: decision" "raw names the kind"
assert_not_contains "$doc_raw" "<strong>" "raw is not the rendered html"

# An unknown slug is a 404 whose body names the team and the way out, which is
# `lll doc view`'s own message.
doc_404=$(curl -s -o /dev/null -w '%{http_code}' -H "$BOARD_COOKIE" \
  "$WEB/t/ENG/doc/no-such-decision")
[ "$doc_404" = "404" ] || fail "unknown doc slug: expected 404, got $doc_404"
doc_404_body=$(curl -s -H "$BOARD_COOKIE" "$WEB/t/ENG/doc/no-such-decision")
assert_contains "$doc_404_body" "lll doc list" "the 404 says how to find the right slug"

# Behind the same gate as every other board route (criterion #2).
doc_anon=$(curl -s -o /dev/null -w '%{http_code}' "$WEB/t/ENG/doc/board-render-decision")
[ "$doc_anon" = "401" ] || fail "anonymous doc fetch: expected 401, got $doc_anon"

# --- docs are searchable from the board (LLL-398) ---
# The CLI's `lll search` ranked docs from the start; the board searched issues
# and comments only, because a doc hit had nowhere to land. LLL-405 gave it
# somewhere. Searching for a word that appears ONLY in the doc's body is what
# separates "the engine reaches docs" from "the title happened to match".
doc_search=$(wcurl -sf "$WEB/t/ENG/search?q=JavaScript")
assert_contains "$doc_search" "board-render-decision" "board search finds a doc by its body"
assert_contains "$doc_search" 'href="/t/ENG/doc/board-render-decision"' \
  "the doc result links to the doc page, not to nothing"
assert_contains "$doc_search" "Render on the server" "the doc result carries its title"
assert_contains "$doc_search" "decision" "the doc result says which kind it is"
# Issues must not have been displaced by docs joining the corpus.
issue_search=$(wcurl -sf "$WEB/t/ENG/search?q=Already")
assert_contains "$issue_search" "ENG-2" "issues still rank after docs joined the search"
# The empty-state copy promises what is actually searched.
assert_contains "$(wcurl -sf "$WEB/t/ENG/search?q=zzzznope")" "issues, comments or docs" \
  "the empty state names docs among what was searched"

# The bare path lands on the selected team: slugs are unique per team, so it
# cannot resolve one by itself.
doc_bare=$(curl -s -o /dev/null -w '%{http_code}' -H "$BOARD_COOKIE" \
  "$WEB/doc/board-render-decision")
[ "$doc_bare" = "303" ] || fail "bare /doc/SLUG: expected 303, got $doc_bare"

# --- /t/ENG/docs: the docs index (LLL-643) ---
# A doc had an address but nothing listed it. ENG now holds the decision above
# and the web-migrations finding from the related-findings section.
docs=$(wcurl -sf "$WEB/t/ENG/docs") || fail "/t/ENG/docs did not serve"
assert_contains "$docs" 'id="docs"' "the docs page carries its stable id"
assert_contains "$docs" 'href="/t/ENG/doc/board-render-decision"' "each row links to its doc page"
assert_contains "$docs" "Render on the server" "the row shows the title"
assert_contains "$docs" "web-migrations" "every kind is listed by default"
assert_contains "$(rail "$docs")" '<a data-g="d" href="/t/ENG/docs" class="active" aria-current="page">' \
  "the Docs row is current on its own page"
assert_contains "$board_rail_now" 'href="/t/ENG/docs"' "the board's rail has a Docs row"
assert_not_contains "$docs" "data-init" "the docs page opens no SSE connection"
docs_kind=$(wcurl -sf "$WEB/t/ENG/docs?kind=decision&raw")
assert_contains "$docs_kind" "board-render-decision" "?kind= keeps docs of that kind"
assert_not_contains "$docs_kind" "web-migrations" "?kind= drops the other kinds"
docs_q=$(wcurl -sf "$WEB/t/ENG/docs?q=MIGRATIONS&raw")
assert_contains "$docs_q" "web-migrations" "?q= matches slug text, ignoring case"
assert_not_contains "$docs_q" "board-render-decision" "?q= drops docs that do not match"
docs_bad=$(wcurl -sf "$WEB/t/ENG/docs?kind=memo") || fail "an unknown kind returned an error status"
assert_contains "$docs_bad" "unknown kind &#39;memo&#39;" "an unknown kind is reported in the flash strip"
assert_contains "$docs_bad" "board-render-decision" "an unknown kind still lists every doc"
docs_bare=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H "$BOARD_COOKIE" "$WEB/docs?kind=wiki")
assert_contains "$docs_bare" "303 $WEB/t/ENG/docs?kind=wiki" "bare /docs lands on the selected team, query kept"

# --- /projects: the read path a project never had (task-113) ---
# Projects have been in the schema since the start and issues have always
# related to them, but until this page the only place one was ever SHOWN was
# the settings row that manages it. Every assertion here is a read path.
"$LIN" project create -n "Ship the board" --status started \
  -d "The web board and everything it needs." >/dev/null
"$LIN" issue create -t "Project member issue" --project "Ship the board" >/dev/null
pj_key=$("$LIN" issue list --search "Project member issue" | awk '{print $1}' | head -1)
[ -n "$pj_key" ] || fail "the issue created into a project was not found"

projects=$(wcurl -sf "$WEB/projects") || fail "/projects did not serve"
assert_contains "$projects" 'id="projects"' "the projects page carries its stable id"
assert_contains "$projects" "Ship the board" "the project is listed by name"
assert_contains "$projects" "Started" "the list shows the project status"
assert_contains "$projects" "The web board and everything it needs." \
  "the list shows the description only the CLI could write"
assert_contains "$projects" 'href="/t/ENG/issues?project=Ship&#43;the&#43;board"' \
  "each row links into the issues table filtered to that project"
assert_contains "$projects" "1 issue" "the row counts the issues pointing at it"
assert_contains "$projects" 'var(--st-in-progress)' \
  "a started project borrows a state hue rather than a new colour"

# Same reasoning as /issues and /settings: the bridge broadcasts one
# unfiltered #board to every board-scoped client, so this page subscribes to
# nothing; the shared navigation script makes no data requests.
assert_not_contains "$projects" "/static/datastar.js" "the projects page loads no Datastar"
assert_contains "$projects" "/static/navigation.js" "the projects page has phone navigation"
assert_not_contains "$projects" "data-init" "the projects page opens no SSE connection"

# The rail row is what makes a project reachable from the board at all.
projects_rail=$(rail "$projects")
assert_contains "$board_rail_now" 'href="/t/ENG/projects"' "the board's rail has a Projects row"
assert_contains "$projects_rail" '<a data-g="p" href="/t/ENG/projects" class="active" aria-current="page">' \
  "the Projects row is current on its own page"
board_rail_projects=$(rail "$(wcurl -sf "$WEB/")")
[ "$(rail_rows "$projects_rail")" = "$(rail_rows "$board_rail_projects")" ] \
  || fail "the board and projects rails offer different destinations"

# The project filter is one more param on the encoding /issues already has,
# so it composes with the others and survives a sort link.
pj_filtered=$(wcurl -sf "$WEB/issues?project=Ship+the+board")
assert_contains "$pj_filtered" "Project member issue" "?project= keeps the issue in that project"
assert_contains "$pj_filtered" '<option value="Ship the board" selected>' \
  "the project chooser reflects the URL"
assert_contains "$pj_filtered" 'href="/t/ENG/issues?project=Ship&#43;the&#43;board&amp;sort=-created"' \
  "a sort link keeps the project filter"
pj_done=$(wcurl -sf "$WEB/issues?project=Ship+the+board&state=done")
assert_contains "$pj_done" '<option value="Ship the board" selected>' "the composed filter keeps the project"
assert_not_contains "$pj_done" \
  "Project member issue" "?project= composes with ?state= instead of replacing it"
pj_only=$(wcurl -sf "$WEB/issues?project=Ship+the+board")
assert_contains "$pj_only" "Project member issue" "?project= alone lists the project's issue"
assert_not_contains "$pj_only" \
  "Table filter subject" "?project= drops issues in no project"

# A stale bookmark degrades to the flash strip, never a 500 — same contract as
# every other rejected param on this page.
bad_pj=$(wcurl -sf "$WEB/issues?project=nosuchproject") \
  || fail "an unknown project param returned an error status"
assert_contains "$bad_pj" 'class="flash"' "an unknown project is reported in the flash strip"
assert_contains "$bad_pj" "no project named" "the flash names the rejected project"
assert_contains "$bad_pj" '<table id="issues"' "an unknown project still serves the table"

# An issue says which project it belongs to, and the name is the way in.
pj_issue=$(wcurl -sf "$WEB/issue/$pj_key")
assert_contains "$pj_issue" '<a href="/t/ENG/issues?project=Ship&#43;the&#43;board">Ship the board</a>' \
  "the issue page links its project to that project's issues"
assert_contains "$(wcurl -sf "$WEB/issue/ENG-1")" \
  '<option value="" selected>No project</option>' \
  "an issue with no project says so in its select"

# --- ?raw: every view answers its URL with markdown (task-104) ------------
# The URL is the API: the same URL with ?raw is the view in markdown, built
# from the same view models the HTML renders. One-shot fetches; nothing here
# subscribes. Dedicated fixtures, because earlier sections moved the shared
# issues between states.
"$LIN" issue create -t "Raw todo subject" \
  -d "Raw description line one.

Raw description line three." >/dev/null
raw_todo=$("$LIN" issue list --search "Raw todo subject" | awk '{print $1}' | head -1)
[ -n "$raw_todo" ] || fail "the raw fixture issue was not found"
"$LIN" issue comment "$raw_todo" -b "raw seed comment" >/dev/null
"$LIN" issue create -t "Raw done subject" >/dev/null
raw_done=$("$LIN" issue list --search "Raw done subject" | awk '{print $1}' | head -1)
[ -n "$raw_done" ] || fail "the raw done fixture was not found"
"$LIN" issue update "$raw_done" --state done >/dev/null

raw_board=$(wcurl -sf "$WEB/?raw") || fail "board ?raw did not serve"
assert_contains "$raw_board" "# Board" "board raw opens with a markdown heading"
assert_contains "$raw_board" "## Todo" "board raw carries columns as headings"
assert_contains "$raw_board" "- [$raw_todo](/issue/$raw_todo) | Raw todo subject | todo |" \
  "board raw card lines have the stable shape"

# A filtered board's raw output honors the URL's filter.
raw_filtered=$(wcurl -sf "$WEB/?state=todo&raw") || fail "filtered board ?raw did not serve"
assert_contains "$raw_filtered" "Raw todo subject" "filtered board raw keeps the matching card"
assert_not_contains "$raw_filtered" "Raw done subject" "filtered board raw drops the non-matching card"

# Hidden lanes honor ?hide= exactly as the HTML columns do.
raw_hidden=$(wcurl -sf "$WEB/?hide=todo&raw") || fail "hidden-lane ?raw did not serve"
assert_contains "$raw_hidden" "# Board" "hidden-lane raw is still the board"
assert_not_contains "$raw_hidden" "## Todo" "a hidden lane gets no raw column"
assert_not_contains "$raw_hidden" "Raw todo subject" "a hidden lane's cards are not listed"

# The issues table as markdown: the HTML's columns, the URL's filter, and a
# row shape an agent can parse without reading the HTML first.
raw_issues=$(wcurl -sf "$WEB/issues?state=todo&raw") || fail "issues ?raw did not serve"
assert_contains "$raw_issues" "| ID | Title | State | Priority | Labels | Assignee | Created | Updated |" \
  "issues raw is a markdown table with the HTML's columns"
assert_contains "$raw_issues" "| [$raw_todo](/issue/$raw_todo) | Raw todo subject | todo |" \
  "issues raw rows have the stable shape"
assert_not_contains "$raw_issues" "Raw done subject" "issues raw honors the URL's state filter"
ct=$(wcurl -s -o /dev/null -w '%{content_type}' "$WEB/issues?state=todo&raw")
printf '%s' "$ct" | grep -q "text/markdown" || fail "raw answers as text/markdown, got: $ct"

# The issue page: the same spirit as lll issue view --raw — properties as a
# list, the full description (not the hover snippet), then comments.
raw_issue=$(wcurl -sf "$WEB/issue/$raw_todo?raw") || fail "issue ?raw did not serve"
assert_contains "$raw_issue" "# $raw_todo: Raw todo subject" "issue raw opens with a markdown H1"
assert_contains "$raw_issue" "- State: todo" "issue raw lists properties"
assert_contains "$raw_issue" "Raw description line three." \
  "issue raw carries the description as-is, not the snippet"
assert_contains "$raw_issue" "raw seed comment" "issue raw carries comments"

# Unknown issue is a 404 in raw mode too.
code=$(wcurl -s -o /dev/null -w '%{http_code}' "$WEB/issue/ENG-99?raw")
[ "$code" = "404" ] || fail "unknown issue in raw mode is a $code, not a 404"

# Projects, search, settings.
raw_projects=$(wcurl -sf "$WEB/projects?raw") || fail "projects ?raw did not serve"
assert_contains "$raw_projects" "Ship the board" "projects raw lists the project"
assert_contains "$raw_projects" "1 issue" "projects raw carries the issue count"
raw_search=$(wcurl -sf "$WEB/search?q=Raw+todo&raw") || fail "search ?raw did not serve"
assert_contains "$raw_search" "Raw todo subject" "search raw lists the hit"
raw_nohit=$(wcurl -sf "$WEB/search?q=zzzznope&raw") || fail "no-hit search ?raw did not serve"
assert_contains "$raw_nohit" "zzzznope" "a no-hit search raw names the query"
assert_not_contains "$raw_nohit" "Raw todo subject" "a no-hit search raw lists nothing"
# LLL-446: ?raw answers for ONE section, like the page. An empty list now
# means the section is empty rather than "not the section you asked for".
raw_settings=$(wcurl -sf "$WEB/settings/identity?raw") || fail "settings ?raw did not serve"
# The display name rides a seed race (`lll up` may create ENG before the
# rename POST lands), so assert on the stable key, not the name.
assert_contains "$raw_settings" "(ENG)" "settings raw names the team it answered for"
assert_contains "$raw_settings" "Key: ENG" "settings identity raw carries the team"
assert_not_contains "$raw_settings" "No Issues Here" "identity raw does not carry another section's records"
raw_members=$(wcurl -sf "$WEB/settings/members?raw") || fail "settings members ?raw did not serve"
assert_contains "$raw_members" "No Issues Here" "settings members raw lists the members"

# LLL-720: Accept preferring text/markdown is a second way into the ?raw
# branch - same handler, same body, same auth, same no-store. Bodies carry
# relative times, so a mismatch is refetched once before it counts.
for path in "/" "/issues?state=todo" "/issue/$raw_todo" "/t/ENG/doc/board-render-decision" "/t/ENG/docs"; do
  sep='?'; case "$path" in *\?*) sep='&' ;; esac
  for _ in 1 2; do
    want=$(wcurl -sf "$WEB$path${sep}raw") || fail "$path ?raw did not serve"
    got=$(wcurl -sf -H 'Accept: text/markdown' "$WEB$path") || fail "$path Accept: text/markdown did not serve"
    [ "$got" = "$want" ] && break
  done
  [ "$got" = "$want" ] || fail "Accept: text/markdown on $path is not the ?raw body"
done
md_head=$(wcurl -s -o /dev/null -D - -H 'Accept: text/markdown, */*;q=0.1' "$WEB/")
assert_contains "$md_head" "text/markdown" "Accept: text/markdown answers as text/markdown"
assert_contains "$md_head" "no-store" "the negotiated raw form is no-store like ?raw"
assert_contains "$md_head" "Vary: Accept" "the negotiated raw form says it varies on Accept"
browser_accept='text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8'
html_head=$(wcurl -s -o /dev/null -D - -H "Accept: $browser_accept" "$WEB/")
assert_contains "$html_head" "text/html" "a browser's Accept still gets HTML"
assert_contains "$html_head" "Vary: Accept" "the HTML the choice was made for varies on Accept too"
assert_contains "$(wcurl -sf -H 'Accept: text/markdown, text/html' "$WEB/")" "<html" \
  "a tie between markdown and html goes to HTML"
# Auth is the ?raw route's own: without the board cookie both answer alike.
anon_raw=$(curl -s -o /dev/null -w '%{http_code}' "$WEB/?raw")
anon_md=$(curl -s -o /dev/null -w '%{http_code}' -H 'Accept: text/markdown' "$WEB/")
[ "$anon_md" = "$anon_raw" ] && [ "$anon_md" = "401" ] || fail "unauthenticated Accept: text/markdown ($anon_md) differs from ?raw ($anon_raw)"

# --- /settings: server-side, shared, CLI-only things (task-83) ---
# The id of the row a section rendered for a named record, so the assertions
# below can edit and delete the record the page itself is showing.
row_id() { # html kind name
  printf '%s' "$1" | python3 -c '
import re, sys
html, kind, name = sys.stdin.read(), sys.argv[1], sys.argv[2]
m = re.search(r"id=\"set-%s-([a-z0-9]+)\"><form class=\"set-row\" data-name=\"%s\"" % (kind, re.escape(name)), html)
print(m.group(1) if m else "")
' "$2" "$3"
}

# LLL-446: six sections, six URLs, grouped by what a write there reaches.
settings=$(wcurl -sf "$WEB/settings/identity") || fail "/settings/identity did not respond"
assert_contains "$settings" 'id="settings"' "settings page has its morph target"
assert_contains "$(rail "$settings")" 'href="/t/ENG/settings" class="active" aria-current="page"' \
  "the rail's Settings row is current on a settings section"
assert_contains "$settings" 'id="team-form"' "settings identity edits the team"
assert_contains "$settings" 'name="accent"' "settings identity edits the team accent"
assert_contains "$settings" 'href="/t/ENG/settings/labels"' "the section nav links the team's other sections"
assert_contains "$settings" 'href="/t/ENG/settings/members"' "the section nav links the server-wide sections"
assert_contains "$settings" 'class="active" aria-current="page"' "the nav marks the open section"
# Each section fetches only its own records: that is the point of the split.
assert_not_contains "$settings" 'aria-label="Member name"' "identity does not carry the members list"
members_page=$(wcurl -sf "$WEB/settings/members")
assert_contains "$members_page" 'href="/t/ENG/settings/labels"' "the members section renders its nav"
assert_not_contains "$members_page" 'aria-label="Label name"' "members does not carry the labels list"
# An unknown section is a 404 that names the ones that exist. (The bare path
# redirects first, like every other bare path, and 404s on the team route.)
bogus=$(curl -s -o /dev/null -w '%{http_code}' -H "$BOARD_COOKIE" "$WEB/t/ENG/settings/nope")
assert_contains "$bogus" "404" "an unknown settings section 404s"
assert_contains "$(curl -s -H "$BOARD_COOKIE" "$WEB/t/ENG/settings/nope")" "identity, labels" \
  "the 404 names the sections that do exist"
# Per-browser state and unwritable config must not appear here.
# Scope to #settings so the shell palette's #cmdk-agent-text (which names the
# board URL for coding agents) does not trip the server-port check.
settings_body=$(python3 - "$settings" <<'PY'
import sys
html = sys.argv[1]
marker = '<div id="settings"'
if marker in html:
    print(html.split(marker, 1)[1].split('</body>', 1)[0])
PY
)
assert_contains "$settings_body" 'id="team-form"' "settings body holds the section form"
assert_not_contains "$settings_body" "Hidden columns" "settings does not duplicate the board's per-browser column state"
assert_not_contains "$settings_body" "pb-dir" "settings does not offer config the running process cannot change"
assert_not_contains "$settings_body" "$WEB" "settings does not offer the port it is served on"

# Labels, members and projects are creatable and editable from the page.
web_post "POST settings/label" "$WEB/t/ENG/settings/label" -d 'name=web-made' -d 'color=#4cb782' >/dev/null
assert_cli_contains "creating a label from /settings did not reach PocketBase" '^web-made	#4cb782' "$LIN" label list
LABEL_ID=$(row_id "$(wcurl -sf "$WEB/settings/labels")" label web-made)
[ -n "$LABEL_ID" ] || fail "/settings did not render the label it just created"
web_post "POST settings/label" "$WEB/t/ENG/settings/label" -d "id=$LABEL_ID" -d 'name=web-renamed' -d 'color=#8d7ce6' >/dev/null
assert_cli_contains "renaming and recoloring a label from /settings did not persist" '^web-renamed	#8d7ce6' "$LIN" label list
web_post "POST settings/label" "$WEB/t/ENG/settings/label?del=1" -d "id=$LABEL_ID" -d confirmed=1 -d expected=0 >/dev/null
assert_cli_lacks "deleting a label from /settings did not persist" 'web-renamed' "$LIN" label list

web_post "POST settings/member" "$WEB/t/ENG/settings/member" -d 'name=Web Member' -d 'email=web@example.com' >/dev/null
assert_cli_contains "creating a member from /settings did not persist" '^Web Member	web@example.com' "$LIN" member list
MEMBER_ID=$(row_id "$(wcurl -sf "$WEB/settings/members")" member "Web Member")
# The name is the settings-editable half; the email is the member's login
# identity (task-180) and the page says so when a row tries to move it.
# The board writes as its own member, and only a superuser or the member
# itself renames a member (LLL-682), so the row refuses with that reason.
refused_rename=$(wcurl -sf -X POST "$WEB/t/ENG/settings/member" -d "id=$MEMBER_ID" -d 'name=Web Member Renamed' -d 'email=web@example.com')
assert_contains "$refused_rename" 'only a superuser or the member itself can rename a member' \
  "renaming another member from /settings is refused with the reason"
assert_cli_contains "a refused rename from /settings changed the member" '^Web Member	web@example.com' "$LIN" member list
rejected_member=$(wcurl -sf -X POST "$WEB/t/ENG/settings/member" -d "id=$MEMBER_ID" -d 'name=Rejected member name' -d 'email=moved@example.com')
assert_contains "$rejected_member" 'login identity' "moving a member email is refused with the reason"
assert_contains "$rejected_member" 'Access → Member sign-in' "the refusal names the supported email-change surface"
assert_contains "$rejected_member" 'No changes saved.' "combined name/email rejection reports no write"
assert_not_contains "$rejected_member" '(name saved)' "rejection must not claim a partial save"
assert_cli_contains "rejected combined edit changed the stored member name or email" \
  '^Web Member	web@example.com' "$LIN" member list
assert_cli_lacks "rejected combined edit still saved its name" \
  '^Rejected member name	' "$LIN" member list

web_post "POST settings/project" "$WEB/t/ENG/settings/project" -d 'name=Web Project' -d 'status=planned' >/dev/null
assert_cli_contains "creating a project from /settings did not persist" '^Web Project	planned' "$LIN" project list
PROJECT_ID=$(row_id "$(wcurl -sf "$WEB/settings/projects")" project "Web Project")
web_post "POST settings/project" "$WEB/t/ENG/settings/project" -d "id=$PROJECT_ID" -d 'name=Web Project' -d 'status=started' >/dev/null
assert_cli_contains "changing a project status from /settings did not persist" '^Web Project	started' "$LIN" project list

# Validation speaks through the one flash strip, and writes nothing.
assert_contains "$(wcurl -sf -X POST "$WEB/t/ENG/settings/label" -d 'name=   ')" \
  'id="flash"' "an empty label name answers with the flash strip"
assert_contains "$(wcurl -sf -X POST "$WEB/t/ENG/settings/label" -d 'name=x' -d 'color=nope')" \
  'not a #rrggbb colour' "a malformed colour is refused"
assert_contains "$(wcurl -sf -X POST "$WEB/t/ENG/settings/project" -d "id=$PROJECT_ID" -d 'name=Web Project' -d 'status=bogus')" \
  "unknown project status" "an unknown project status is refused"
assert_cli_lacks "a refused label write still created a record" '^x	' "$LIN" label list

# --- LLL-447: the palette's markup and its fragment ------------------------
# The dialog rides the rail template, so every page that has a rail has it.
for page in "/" "/issues" "/projects" "/search" "/settings/identity" "/issue/ENG-1"; do
  html=$(wcurl -sf "$WEB$page")
  assert_contains "$html" 'id="cmdk"' "$page carries the jump palette"
  assert_contains "$html" 'id="cmdk-goto"' "$page carries the palette's destinations"
  assert_contains "$html" 'href="/t/ENG/settings/access"' "$page's palette links the settings sections"
done
# The palette asks the search route, which answers one fragment for its id.
palette=$(wcurl -sf "$WEB/search?palette=1&q=Raw+todo")
assert_contains "$palette" 'id="cmdk-results"' "the palette fragment owns its id"
# Plain HTML, not an SSE patch: /issues loads no Datastar and the palette is
# on it like every other page.
assert_not_contains "$palette" 'datastar-patch-elements' "the palette fragment needs no Datastar"
assert_contains "$palette" '<mark>Raw</mark> <mark>todo</mark> subject' "the palette fragment highlights the hit"
assert_not_contains "$palette" 'id="search-results"' "the palette fragment is not the search page's"
assert_contains "$(wcurl -sf "$WEB/search?palette=1&q=zzzznope")" 'matches' \
  "a no-hit palette query says so"

# LLL-1030: highlight title and snippet matches, keeping raw output plain.
"$LIN" team create --key HILI -n "Search highlighting" >/dev/null
"$LIN" issue create --team HILI -t 'Claim EXPIRY fixture' -b 'CLAIM expiry in the description' >/dev/null
"$LIN" issue create --team HILI -t '日本語クイックスタート' -b '日本語の説明' >/dev/null
"$LIN" issue create --team HILI -t '<script>hi</script>' -b '<script>alert(1)</script>' >/dev/null
highlight=$(wcurl -sf "$WEB/t/HILI/search?q=claim+expiry")
assert_contains "$highlight" '<mark>Claim</mark> <mark>EXPIRY</mark> fixture' "title highlights both words"
assert_contains "$highlight" '<mark>CLAIM</mark> <mark>expiry</mark> in the description' "snippet highlights both words"
highlight_raw=$(wcurl -sf "$WEB/t/HILI/search?q=claim+expiry&raw")
assert_contains "$highlight_raw" 'Claim EXPIRY fixture' "raw keeps the original title"
assert_contains "$highlight_raw" 'CLAIM expiry in the description' "raw keeps the original snippet"
assert_not_contains "$highlight_raw" '<mark>' "raw search contains no markup"
japanese=$(wcurl -sfG "$WEB/t/HILI/search" --data-urlencode 'q=日本語')
assert_contains "$japanese" '<mark>日本語</mark>クイックスタート' "highlight Unicode substring"
escaped=$(wcurl -sfG "$WEB/t/HILI/search" --data-urlencode 'q=<script>')
assert_contains "$escaped" '&lt;<mark>script</mark>&gt;hi&lt;/<mark>script</mark>&gt;' "highlight escapes authored markup"
assert_not_contains "$escaped" '<script>alert(1)</script>' "authored script is never HTML"

# --- Access (task-204): superuser actions behind per-action re-auth ---------
# /settings is board-token-reachable, but minting an agent token and
# credentialing a member are superuser-power actions: each form carries the
# admin password, verified server-side per action, so the board cookie alone
# must refuse. `lll up` above booted without LLL_ADMIN_*, so the superuser is
# the printed default pair.
ADMIN_PASS="${LLL_ADMIN_PASSWORD:-admin-local-123}"

settings=$(wcurl -sf "$WEB/settings/access")
assert_contains "$settings" 'id="access-token-form"' "settings page carries the mint form"
assert_contains "$settings" 'id="access-credential-form"' "settings page carries the credential form"
assert_contains "$settings" 'id="access-token-result"' "settings page carries the token result placeholder"

# Refusals first: no admin password, then a wrong one. Neither may answer a token.
out=$(wcurl -sf -X POST "$WEB/t/ENG/settings/access/token" -d "member=$MEMBER_ID")
assert_contains "$out" "admin password is required" "minting without the admin password is refused"
assert_not_contains "$out" "access-token-value" "a refused mint shows no token"
out=$(wcurl -sf -X POST "$WEB/t/ENG/settings/access/token" -d "member=$MEMBER_ID" -d 'admin_password=not-the-password')
assert_contains "$out" "wrong admin password" "minting with a wrong admin password is refused"
assert_not_contains "$out" "access-token-value" "a wrong-password mint shows no token"

# The right password mints a working member token: shown once in the response
# patch, and honored by PocketBase's authenticated-only rules.
out=$(wcurl -sf -X POST "$WEB/t/ENG/settings/access/token" -d "member=$MEMBER_ID" -d "admin_password=$ADMIN_PASS")
assert_contains "$out" 'id="access-token-result"' "a mint answers with the token patch"
MINTED=$(printf '%s' "$out" | python3 -c '
import re, sys
m = re.search(r"access-token-value\">([^<]+)<", sys.stdin.read())
print(m.group(1) if m else "")
')
[ -n "$MINTED" ] || fail "the mint response carried no token"
curl -sf -H "Authorization: Bearer $MINTED" "$LLL_URL/api/collections/members/records?perPage=1" >/dev/null \
  || fail "the minted token is not honored by PocketBase"

# Credential a member. Without the admin password: refused, and the login it
# tried to set must not work.
out=$(wcurl -sf -X POST "$WEB/t/ENG/settings/access/member" -d "member=$MEMBER_ID" \
  -d 'email=cred@example.com' -d 'password=cred-pass-12345' -d 'password_confirm=cred-pass-12345')
assert_contains "$out" "admin password is required" "credentialing without the admin password is refused"
curl -s "$LLL_URL/api/collections/members/auth-with-password" -H 'Content-Type: application/json' \
  -d '{"identity":"cred@example.com","password":"cred-pass-12345"}' | grep -q '"token"' \
  && fail "a refused credential still changed the member's login" || true

# Mismatched passwords are refused before anything is verified or written.
out=$(wcurl -sf -X POST "$WEB/t/ENG/settings/access/member" -d "member=$MEMBER_ID" \
  -d 'password=cred-pass-12345' -d 'password_confirm=other' -d "admin_password=$ADMIN_PASS")
assert_contains "$out" "do not match" "mismatched passwords are refused"

# The right admin password credentials the member: the settings patch and the
# success flash ride back, and the member auth round-trip answers a token.
out=$(wcurl -sf -X POST "$WEB/t/ENG/settings/access/member" -d "member=$MEMBER_ID" \
  -d 'email=cred@example.com' -d 'password=cred-pass-12345' -d 'password_confirm=cred-pass-12345' \
  -d "admin_password=$ADMIN_PASS")
assert_contains "$out" 'id="settings"' "a credential patches the settings body back"
assert_contains "$out" 'flash-ok' "a credential says its success in the flash strip"
assert_contains "$out" 'role="status"' "success confirmation exposes status semantics"
assert_contains "$out" 'aria-atomic="true"' "success confirmation is atomic"
curl -sf "$LLL_URL/api/collections/members/auth-with-password" -H 'Content-Type: application/json' \
  -d '{"identity":"cred@example.com","password":"cred-pass-12345"}' | grep -q '"token"' \
  || fail "the credentialed member cannot log in"

# --- the team accent drives --accent and the favicon (task-83) ---
# Nothing stored means DESIGN.md's canonical orange, so theme.css's own
# tokens are left byte-identical: the injected rule is empty.
assert_contains "$(wcurl -sf "$WEB/")" '<style id="accent"></style>' \
  "an unset accent overrides nothing"
assert_contains "$(wcurl -sf "$WEB/")" 'id="favicon"' "the board carries a generated favicon"

web_post "POST settings/team" "$WEB/t/ENG/settings/team" -d 'name=Engineering' -d 'accent=#3ea0f0' >/dev/null
for page in "/" "/issue/ENG-1" "/settings/identity" "/issues" "/search" "/projects"; do
  html=$(wcurl -sf "$WEB$page")
  assert_contains "$html" '--accent:#3ea0f0' "$page wears the team accent"
  # The whole family is derived from that one hex, so hover, ink, deep and
  # dim move with it instead of staying orange.
  assert_contains "$html" '--accent-hover:#55abf2' "$page derives the hover accent"
  assert_contains "$html" '--accent-ink:#061018' "$page derives the ink accent"
  assert_contains "$html" '--accent-dim:rgba(62,160,240,0.16)' "$page derives the dim accent"
  assert_contains "$html" 'fill=%27%233ea0f0%27' "$page draws its favicon in the team accent"
  assert_not_contains "$html" 'fill=%27%23f0883e%27' "$page's favicon is not the default orange"
done

if have_browser "browser team-accent and docs-index checks"; then
  open_out=$(playwright-cli -s="$BROWSER_SESSION" open "$WEB/search?board_token=$BOARD_TOKEN" 2>&1) \
    || fail "playwright: open search for team accent verification: ${open_out//$BOARD_TOKEN/[redacted]}"
  accent_browser=$(pw_step "browser: team accent/favicon" run-code "async page => {
    for (const path of ['/search', '/issues', '/settings', '/projects']) {
      await page.goto('$WEB' + path);
      const head = await page.evaluate(() => ({
        accent: getComputedStyle(document.documentElement).getPropertyValue('--accent').trim(),
        favicon: document.querySelector('link[rel=icon]')?.getAttribute('href') || ''
      }));
      if (head.accent !== '#3ea0f0' || !decodeURIComponent(head.favicon).includes(\"fill='#3ea0f0'\")) {
        throw new Error(path + ': incorrect team accent/favicon: ' + JSON.stringify(head));
      }
      await page.screenshot({path: '/tmp/lll-123' + path.replace('/', '-') + '.png'});
    }
    return 'team accent verified';
  }")
  assert_contains "$accent_browser" 'team accent verified' "search and issues apply the team accent in the browser"
  # LLL-643: the docs index, reached from the rail, filtered, at both widths.
  docs_browser=$(pw_step "browser: docs index (browser_docs_index.js)" run-code "$(cat "$REPO_ROOT"/scripts/browser_docs_index.js)")
  assert_contains "$docs_browser" 'docs index verified' "browser: the docs index filters and fits a phone"
  playwright-cli -s="$BROWSER_SESSION" close >/dev/null 2>&1 || true
fi

# A save answers with the head fragment too, so an open page recolors without
# a reload.
saved=$(wcurl -sf -X POST "$WEB/t/ENG/settings/team" -d 'name=Engineering' -d 'accent=#3ea0f0')
assert_contains "$saved" 'id="settings"' "a settings save patches the page body back"
assert_contains "$saved" 'id="accent"' "a settings save patches the head's accent rule"

# An unparseable stored accent falls back rather than emitting broken CSS.
# The field's max of 7 already keeps a whole CSS rule from fitting, so this
# writes the longest junk PocketBase will accept.
TEAM_ID=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/teams/records?filter=$(python3 -c "import urllib.parse;print(urllib.parse.quote(\"key='ENG'\"))")" | jq -r '.items[0].id')
seed "unparseable stored accent" -H "$AUTH_HDR" \
  -X PATCH "$LLL_URL/api/collections/teams/records/$TEAM_ID" \
  -H 'Content-Type: application/json' -d '{"accent":"};z{a:b"}' >/dev/null
assert_contains "$(wcurl -sf "$WEB/")" '<style id="accent"></style>' \
  "an unparseable stored accent falls back to the canonical orange"

# Choosing the canonical orange back stores nothing, so theme.css decides again.
web_post "POST settings/team" "$WEB/t/ENG/settings/team" -d 'name=Engineering' -d 'accent=#f0883e' >/dev/null
assert_contains "$(wcurl -sf "$WEB/")" '<style id="accent"></style>' \
  "picking the default orange clears the stored accent"

# --- favorites (task-84): a workspace-wide star, pinned into the rail ---
# The rail group, for asserting its contents.
favgroup() { # html
  printf '%s' "$1" | python3 -c '
import sys
html = sys.stdin.read()
try:
    print(html.split("id=\"rail-favorites\"")[1].split("</div>")[0])
except IndexError:
    pass
'
}

# The star is a set, not a toggle: the button posts the state it just moved
# to, so a repeat is a no-op instead of an unstar.
code=$(wcurl -s -o /dev/null -w '%{http_code}' -X POST "$WEB/favorite?key=ENG-1&on=true")
[ "$code" = 200 ] || fail "/favorite on returned $code, want 200"
board=$(wcurl -sf "$WEB/")
assert_contains "$(favgroup "$board")" 'href="/issue/ENG-1"' "starred issue is in the rail"
assert_not_contains "$(favgroup "$board")" "Star an issue to pin it here" \
  "a non-empty group drops the empty-state line"
# The issue page seeds the star's signal from the server.
assert_contains "$(wcurl -sf "$WEB/issue/ENG-1")" 'data-signals:fav="true"' \
  "issue page opens with the star lit"

wcurl -s -o /dev/null -X POST "$WEB/favorite?key=ENG-1&on=true"
count=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/favorites/records?perPage=200" | jq '.items | length')
[ "$count" = 1 ] || fail "starring twice made $count rows, want 1"

# The record shape is what makes per-user favorites (task-32) a migration
# rather than a redesign: the member relation already exists, and is empty
# because a star currently belongs to the workspace.
row=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/favorites/records?perPage=1" | jq -r '.items[0]')
printf '%s' "$row" | jq -e 'has("member")' >/dev/null || fail "favorite has no member field"
[ "$(printf '%s' "$row" | jq -r '.member')" = "" ] || fail "favorite is not workspace-wide"

# Unstarring removes the row, and is equally idempotent.
wcurl -s -o /dev/null -X POST "$WEB/favorite?key=ENG-1&on=false"
wcurl -s -o /dev/null -X POST "$WEB/favorite?key=ENG-1&on=false"
count=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/favorites/records?perPage=200" | jq '.items | length')
[ "$count" = 0 ] || fail "unstarring left $count rows, want 0"
assert_contains "$(favgroup "$(wcurl -sf "$WEB/")")" "Star an issue to pin it here" \
  "the group is empty again after unstarring"
assert_contains "$(wcurl -sf "$WEB/issue/ENG-1")" 'data-signals:fav="false"' \
  "issue page opens with the star dark"

out=$(wcurl -s -X POST "$WEB/favorite?key=ENG-99&on=true")
assert_contains "$out" "not found" "/favorite unknown issue message"

# The rail is outside every morph boundary, but the favorites group is its
# OWN boundary inside it, so a star patches the group alone on every open
# page — board scope included, which is why the broadcast scope is "*".
"${WCURL[@]}" -sN "$WEB/events?page=board" >"$EVENTS_FILE" &
CURL_PID=$!
sleep 0.5
wcurl -s -o /dev/null -X POST "$WEB/favorite?key=ENG-1&on=true"
for _ in $(seq 1 50); do
  grep -q "rail-favorites" "$EVENTS_FILE" 2>/dev/null && break
  sleep 0.1
done
e2e_reap "$CURL_PID"
CURL_PID=""
events=$(cat "$EVENTS_FILE")
assert_contains "$events" 'data: elements <div id="rail-favorites"' \
  "a star patches the rail's favorites group into a board-scope client"
assert_contains "$events" 'href="/issue/ENG-1"' "the patched group carries the starred issue"
# Still a fragment, never the shell: the rail around the group is untouched.
assert_not_contains "$events" 'id="rail"' "the favorites patch carries no shell"

# Deleting the issue cascades the star away, and that reaches the rail too.
"$LIN" issue create -t "Starred then deleted" >/dev/null
STARRED_KEY=$("$LIN" issue list --json | jq -r '.items[] | select(.title=="Starred then deleted") | "ENG-" + (.number|tostring)')
wcurl -s -o /dev/null -X POST "$WEB/favorite?key=$STARRED_KEY&on=true"
assert_contains "$(favgroup "$(wcurl -sf "$WEB/")")" "Starred then deleted" "second star pinned"
"$LIN" issue delete "$STARRED_KEY" --yes >/dev/null
# The whole page, not just the group: a deleted issue is nowhere on it.
after_delete=$(wcurl -sf "$WEB/")
assert_contains "$after_delete" 'id="rail-favorites"' "the rail still carries the favorites group"
assert_not_contains "$after_delete" "Starred then deleted" \
  "deleting an issue cascades its star out of the rail"
# ...and it is really gone from PB, not merely filtered out of the render:
# cascadeDelete is what keeps the rail from accumulating dead links.
count=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/favorites/records?perPage=200" | jq '.items | length')
[ "$count" = 1 ] || fail "cascade left $count favorites, want 1 (ENG-1's)"
wcurl -s -o /dev/null -X POST "$WEB/favorite?key=ENG-1&on=false"


# --- task-94 half two: a saved view is a NAME plus a QUERY STRING -----------
# The rail group, for asserting its contents.
viewgroup() { # html
  printf '%s' "$1" | python3 -c '
import sys
html = sys.stdin.read()
try:
    print(html.split("id=\"rail-views\"")[1].split("</div>")[0])
except IndexError:
    pass
'
}

# The browser block above saved "Browser urgent", so the group already has a
# row: the group header and its shared-by-everyone note still render.
assert_contains "$(viewgroup "$(wcurl -sf "$WEB/")")" "Shared by everyone here" \
  "the views group labels itself shared, not personal"

# The flashing() wrapper answers every POST with a flash-strip fragment;
# success is the empty flash, errors carry the message (asserted below).
wcurl -s -o /dev/null -X POST "$WEB/views/save" \
  -d "name=Todo lane" --data-urlencode "query=?state=todo"

# Saving captures the query string, not a filter model: the record is two
# fields, and the rail navigates back to the URL.
vg=$(viewgroup "$(wcurl -sf "$WEB/")")
assert_contains "$vg" "Todo lane" "a saved view appears in the rail"
assert_contains "$vg" 'href="/?state=todo"' "the saved view navigates to its URL"

# Navigating to the view's URL reproduces the filter, in a fresh fetch —
# the same assertion a bookmark, a link, or an agent's curl makes. Fresh
# fixtures, because earlier suites moved the seeds between lanes.
"$LIN" issue create -t "Views fixture todo" >/dev/null
"$LIN" issue create -t "Views fixture other" >/dev/null
OTHER_KEY=$("$LIN" issue list --json | jq -r '.items[] | select(.title=="Views fixture other") | "ENG-" + (.number|tostring)')
"$LIN" issue update "$OTHER_KEY" --state in-progress >/dev/null
view_page=$(wcurl -sf "$WEB/?state=todo")
assert_contains "$(column "$view_page" todo)" "Views fixture todo" \
  "a saved view reproduces its filter (matching issue present)"
assert_not_contains "$(column "$view_page" todo)" "Views fixture other" \
  "a saved view reproduces its filter (other states stay out)"

# Views are workspace-wide until auth (task-32): member is empty on the row.
row=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/views/records?perPage=200" | jq -c '.items[0]')
[ "$(printf '%s' "$row" | jq -r '.member')" = "" ] || fail "a view is not workspace-wide"

# A duplicate name is a readable error in the flash strip, not a 500.
dup=$(wcurl -s -X POST "$WEB/views/save" -d "name=Todo lane" --data-urlencode "query=?state=todo")
assert_contains "$dup" "already exists" "a duplicate view name is said out loud"

# The SSE bridge patches the views group alone on every open board page.
"${WCURL[@]}" -sN "$WEB/events?page=board" >"$EVENTS_FILE" &
CURL_PID=$!
sleep 0.5
wcurl -s -o /dev/null -X POST "$WEB/views/save" -d "name=Urgent lane" --data-urlencode "query=?prio=urgent"
for _ in $(seq 1 50); do
  grep -q "rail-views" "$EVENTS_FILE" 2>/dev/null && break
  sleep 0.1
done
e2e_reap "$CURL_PID"
CURL_PID=""
events=$(cat "$EVENTS_FILE")
assert_contains "$events" 'data: elements <div id="rail-views"' \
  "saving a view patches the rail's views group into a board-scope client"
assert_contains "$events" "Urgent lane" "the patched group carries the new view"
assert_not_contains "$events" 'id="rail"' "the views patch carries no shell"


# --- TASK-173: one server, many projects — the web scopes past issues -----
# OPS is the second project sharing this server. A chooser, a chip list or a
# settings row that offered its records would either filter this board to
# nothing or write a record no view can explain.
env LLL_TEAM=OPS "$LIN" team create --key OPS -n Operations >/dev/null 2>&1 || true
env LLL_TEAM=OPS "$LIN" label create -n foreign-label -c '#ff0000' >/dev/null
env LLL_TEAM=OPS "$LIN" project create -n "Foreign Project" >/dev/null

page=$(wcurl -sf "$WEB/issues")
assert_contains "$page" 'value="Ship the board"' "/issues project chooser lists the team's project"
assert_not_contains "$page" 'value="foreign-label"' "/issues label chooser is team-scoped"
assert_not_contains "$page" 'value="Foreign Project"' "/issues project chooser is team-scoped"
labels_page=$(wcurl -sf "$WEB/settings/labels")
assert_contains "$labels_page" 'href="/t/ENG/settings/labels"' "/settings/labels renders"
assert_not_contains "$labels_page" "foreign-label" "/settings is team-scoped"
projects_page=$(wcurl -sf "$WEB/projects")
assert_contains "$projects_page" "Ship the board" "/projects lists the team's project"
assert_not_contains "$projects_page" "Foreign Project" "/projects is team-scoped"
issue_page=$(wcurl -sf "$WEB/issue/ENG-1")
assert_contains "$issue_page" 'id="issue-detail"' "the issue page renders"
assert_not_contains "$issue_page" "foreign-label" "issue page label chips are team-scoped"

# A posted id from the other team is as unknown as a deleted one, whatever
# markup it came from.
FOREIGN_LABEL=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/labels/records?perPage=200" \
  | jq -r '.items[] | select(.name=="foreign-label") | .id')
FOREIGN_PROJECT=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/projects/records?perPage=200" \
  | jq -r '.items[] | select(.name=="Foreign Project") | .id')
assert_contains "$(wcurl -s -X POST --data-urlencode "key=ENG-1" \
  --data-urlencode "label=$FOREIGN_LABEL" --data-urlencode "on=true" "$WEB/labels")" \
  "unknown label" "POST /labels refuses another team's label"
assert_contains "$(wcurl -s -X POST --data-urlencode "key=ENG-1" \
  --data-urlencode "project=$FOREIGN_PROJECT" "$WEB/project")" \
  "unknown project" "POST /project refuses another team's project"

# Labels and projects are required to name a team, so the settings writes
# have to supply one — and an update must not blank it.
web_post "POST settings/label" "$WEB/t/ENG/settings/label" -d 'name=scoped-label' -d 'color=#4cb782' >/dev/null
SCOPED=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/labels/records?perPage=200&expand=team" \
  | jq -r '.items[] | select(.name=="scoped-label") | .expand.team.key')
[ "$SCOPED" = "ENG" ] || fail "a web-created label landed on team '$SCOPED', want ENG"
SCOPED_ID=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/labels/records?perPage=200" \
  | jq -r '.items[] | select(.name=="scoped-label") | .id')
web_post "POST settings/label" "$WEB/t/ENG/settings/label" -d "id=$SCOPED_ID" -d 'name=scoped-label' -d 'color=#8d7ce6' >/dev/null
KEPT=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/labels/records/$SCOPED_ID?expand=team" | jq -r '.expand.team.key')
[ "$KEPT" = "ENG" ] || fail "a settings update blanked the label's team (got '$KEPT')"
web_post "POST settings/label" "$WEB/t/ENG/settings/label?del=1" -d "id=$SCOPED_ID" >/dev/null


# --- task-114: /create takes everything `lll issue create` does ------------
# The board's full create form is a modal over the board, and it posts to the
# SAME POST /create as the topbar's one-line composer. One path is what keeps
# the CLI and the web in agreement and avoids a second update racing the
# broadcast, so the assertions below are all against /create.
# The label row only renders when the workspace has labels, and /settings
# deleted the one it made above, so seed one first.
"$LIN" label create -n dialog-label -c '#8d7ce6' >/dev/null
board=$(wcurl -sf "$WEB/")
assert_contains "$board" 'id="ni-modal"' "board carries the create dialog"
assert_contains "$board" 'id="ni-form"' "the dialog is a form"
assert_contains "$board" 'name="description"' "the dialog takes a description"
assert_contains "$board" 'name="labels"' "the dialog takes labels"
assert_contains "$board" '>Unassigned</option>' "the dialog offers an assignee"
assert_contains "$board" '>No project</option>' "the dialog offers a project"
assert_contains "$board" 'id="new-issue"' "the one-line composer is still there"

DL_LABEL=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/labels/records?perPage=200" \
  | jq -r '.items[] | select(.name=="dialog-label") | .id')
DL_MEMBER=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/members/records?perPage=200" \
  | jq -r '.items[] | select(.name=="Web Member") | .id')
DL_PROJECT=$(curl -sf -H "$AUTH_HDR" "$LLL_URL/api/collections/projects/records?perPage=200" \
  | jq -r '.items[] | select(.name=="Web Project") | .id')
[ -n "$DL_LABEL" ] && [ -n "$DL_MEMBER" ] && [ -n "$DL_PROJECT" ] \
  || fail "seeding the create-dialog assertions"

out=$(wcurl -s -w '\n%{http_code}' -X POST \
  --data-urlencode "title=Created from the dialog" \
  --data-urlencode "description=A **real** description." \
  -d "state=in-progress" -d "priority=high" \
  -d "assignee=$DL_MEMBER" -d "project=$DL_PROJECT" -d "labels=$DL_LABEL" \
  -d team=ENG "$WEB/create")
printf '%s' "$out" | tail -1 | grep -q 200 || fail "/create with every field should return 200"
assert_contains "$out" 'id="flash" class="flash" hidden' "a full create clears the flash"
# Only a success closes the dialog, and the server is what says so.
assert_contains "$out" 'signals {"ni_open": false' "a successful create closes the dialog"

DIALOG_KEY=$("$LIN" issue list --json \
  | jq -r '.items[] | select(.title=="Created from the dialog") | "ENG-" + (.number|tostring)')
[ -n "$DIALOG_KEY" ] || fail "the dialog's issue is not in lll issue list"
view=$("$LIN" issue view "$DIALOG_KEY")
assert_contains "$view" "A **real** description." "description reached PocketBase"
assert_contains "$view" "in-progress" "state reached PocketBase"
assert_contains "$view" "Priority:  high" "priority reached PocketBase"
assert_contains "$view" "Web Member" "assignee reached PocketBase"
assert_contains "$view" "Web Project" "project reached PocketBase"
assert_contains "$view" "dialog-label" "labels reached PocketBase"

# The fast path is the point of not making everyone pay for the full form:
# a title and the team it goes to are a complete request, and it lands in
# todo like the CLI's. A request naming no team is refused (LLL-664): it
# used to land in whatever team the server started with.
out=$(wcurl -s -w '\n%{http_code}' -X POST -d "title=Title and nothing else" -d team=ENG "$WEB/create")
printf '%s' "$out" | tail -1 | grep -q 200 || fail "/create with only a title should return 200"
FAST_KEY=$("$LIN" issue list --json \
  | jq -r '.items[] | select(.title=="Title and nothing else") | "ENG-" + (.number|tostring)')
assert_contains "$("$LIN" issue view "$FAST_KEY")" "todo" "a title-only create defaults to todo"

# A rejected create writes nothing AND leaves the dialog open, so a typed
# description survives the failure.
out=$(wcurl -s -X POST -d "title=Never written" -d "priority=bogus" -d team=ENG "$WEB/create")
assert_contains "$out" "unknown priority &#39;bogus&#39;" "a bad priority answers through the flash"
assert_not_contains "$out" "ni_open" "a failed create does not close the dialog"
assert_cli_lacks "a refused create still wrote a record" "Never written" "$LIN" issue list

# task-159: the handler is stateless — two creates back to back both land,
# each on its own closing the dialog (the same one write path, unchanged).
for n in 1 2; do
  out=$(wcurl -s -w '\n%{http_code}' -X POST -d "title=Create more curl $n" -d team=ENG "$WEB/create")
  printf '%s' "$out" | tail -1 | grep -q 200 || fail "/create number $n of two back-to-back should return 200"
  assert_contains "$out" 'signals {"ni_open": false' "create number $n of two back-to-back closes the dialog"
done
# Assert against the PB records API — the write's source of truth — not a
# CLI rendering pass; poll briefly so a loaded runner cannot read stale.
back_to_back_written() { # n --- the record exists in PocketBase
  for _ in 1 2 3 4 5; do
    curl -sf -H "$AUTH_HDR" --get "$LLL_URL/api/collections/issues/records" \
      --data-urlencode "filter=title='Create more curl $1'" \
      --data-urlencode "perPage=1" | jq -e '.items | length == 1' >/dev/null && return 0
    sleep 0.5
  done
  return 1
}
back_to_back_written 1 || fail "the first back-to-back create wrote nothing"
back_to_back_written 2 || fail "the second back-to-back create wrote nothing"

# --- TASK-198: one server, every team — /t/KEY/ routes and per-team SSE ---
# The server has always been multi-team; the board now views one team per
# URL. Bare / is a shareable 303 to the boot team's board, /t/KEY/ is any
# team's, the rail switcher lists them all, and the SSE bridge scopes each
# #board morph to the clients viewing that record's team. OPS exists from
# the TASK-173 section above; the create-or-ignore keeps this section
# standalone-ordered anyway.
env LLL_TEAM=OPS "$LIN" team create --key OPS -n Operations >/dev/null 2>&1 || true
env LLL_TEAM=OPS "$LIN" issue create -t "Ops only card" >/dev/null

# Bare paths are 303s to their team-routed twins, query string kept. Plain
# curl (no -L): the hop itself is the assertion.
redir=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H "$BOARD_COOKIE" "$WEB/")
assert_contains "$redir" "303 $WEB/t/ENG/" "bare / redirects to the boot team's board"
redir=$(curl -s -o /dev/null -w '%{redirect_url}' -H "$BOARD_COOKIE" "$WEB/?state=todo")
assert_contains "$redir" "/t/ENG/?state=todo" "the redirect keeps the query string"
redir=$(curl -s -o /dev/null -w '%{redirect_url}' -H "$BOARD_COOKIE" "$WEB/issue/OPS-1")
assert_contains "$redir" "/t/OPS/issue/OPS-1" "a bare issue URL routes to the team its key names"
redir=$(curl -s -o /dev/null -w '%{redirect_url}' -H "$BOARD_COOKIE" "$WEB/search?q=x")
assert_contains "$redir" "/t/ENG/search?q=x" "a bare search URL routes to the boot team's"

# Each team's board carries its own cards and no other team's.
eng_board=$(wcurl -sf "$WEB/t/ENG/")
ops_board=$(wcurl -sf "$WEB/t/OPS/")
assert_contains "$ops_board" "Ops only card" "the routed team's cards render"
assert_not_contains "$ops_board" "Web board issue" "another team's cards stay off the routed board"
assert_contains "$ops_board" '<title>lll - OPS board</title>' "a routed board names its own team in the tab"
assert_contains "$eng_board" '<title>lll - ENG board</title>' "the boot team's board renders"
assert_not_contains "$eng_board" "Ops only card" "the boot team's board stays scoped too"
code=$(wcurl -s -o /dev/null -w '%{http_code}' "$WEB/t/NOPE/")
[ "$code" = "404" ] || fail "an unknown team key should 404, got $code"
# The gate still fronts the team routes (TASK-182 unchanged).
code=$(curl -s -o /dev/null -w '%{http_code}' "$WEB/t/OPS/")
[ "$code" = "401" ] || fail "anonymous /t/OPS/: expected 401, got $code"

# The rail switcher lists every team, marking the routed one, on every team.
assert_contains "$eng_board" 'id="rail-teams"' "the rail carries the team switcher"
assert_contains "$eng_board" 'href="/t/OPS/"' "the switcher links the other team's board"
assert_contains "$ops_board" 'href="/t/OPS/" title="OPS · Operations" class="active" aria-current="true"' \
  "the switcher marks the routed team current"
assert_not_contains "$eng_board" 'href="/t/OPS/" title="OPS · Operations" class="active"' \
  "the boot team's board does not mark OPS current"

# LLL-427: a team's glyph, beside its key in that switcher. Set and cleared
# here rather than in the fixture, because the assertion that matters as much
# as the glyph is that a team WITHOUT one renders exactly as it did before.
assert_not_contains "$eng_board" 'rt-emoji' "no team has an emoji before one is set"
"$LIN" team set-emoji OPS "🛠" >/dev/null || fail "team set-emoji did not set"
emoji_rail=$(wcurl -sf "$WEB/t/ENG/")
assert_contains "$emoji_rail" '<span class="rt-emoji">🛠</span><span class="rt-key">OPS</span>' \
  "the switcher shows the glyph beside the key"
assert_not_contains "$emoji_rail" '<span class="rt-emoji">🛠</span><span class="rt-key">ENG</span>' \
  "a team without an emoji is untouched by another team having one"
assert_cli_contains "team view reports the glyph" "🛠" "$LIN" team view OPS
# The emoji rule is a rune COUNT, so markup short enough to pass it must still
# be escaped where it lands: the favicon SVG carries no escaping of its own.
"$LIN" team set-emoji OPS '</text>' >/dev/null || fail "a 7-rune mark was refused"
escaped_rail=$(wcurl -sf "$WEB/t/OPS/")
assert_contains "$escaped_rail" '&lt;/text&gt;' "a markup mark is escaped in the rail"
assert_not_contains "$escaped_rail" '<span class="rt-emoji"></text>' \
  "a markup mark does not reach the page as markup"
"$LIN" team set-emoji OPS "" >/dev/null || fail "team set-emoji did not clear"
eng_board=$(wcurl -sf "$WEB/t/ENG/")
assert_contains "$eng_board" '<span class="rt-key">ENG</span>' "the switcher still lists the team"
assert_not_contains "$eng_board" 'rt-emoji' "clearing the glyph returns the switcher to what it was"

# LLL-426: the table, the projects list and settings answer for the team in
# the URL. They used to take the CONFIGURED team, so on this very server -
# two teams, ENG configured - OPS had no identity surface at all: its name
# and accent were uneditable on the web, and "All issues" from its board
# listed ENG's.
env LLL_TEAM=OPS "$LIN" label create -n ops-only -c '#2ea043' >/dev/null 2>&1 || true
env LLL_TEAM=OPS "$LIN" project create -n "Ops Project" >/dev/null 2>&1 || true

ops_settings=$(wcurl -sf "$WEB/t/OPS/settings/identity") || fail "/t/OPS/settings did not serve"
assert_contains "$ops_settings" 'id="set-key" value="OPS"' "settings shows the ROUTED team's key"
assert_contains "$(rail "$ops_settings")" 'href="/t/OPS/" title="OPS · Operations" class="active" aria-current="true"' \
  "the current team does not change when you open its settings"
# LLL-446: the server-wide sections are routed under the team too, so the
# rail keeps the board you came from while you edit accounts every team shares.
ops_members=$(wcurl -sf "$WEB/t/OPS/settings/members") || fail "/t/OPS/settings/members did not serve"
assert_contains "$(rail "$ops_members")" 'href="/t/OPS/" title="OPS · Operations" class="active" aria-current="true"' \
  "a server-wide section does not switch the team you are standing in"
ops_labels=$(wcurl -sf "$WEB/t/OPS/settings/labels")
assert_contains "$ops_labels" 'value="ops-only"' "settings lists the routed team's labels"
assert_not_contains "$ops_labels" 'value="web-renamed"' "another team's labels stay off it"

ops_issues=$(wcurl -sf "$WEB/t/OPS/issues")
assert_contains "$ops_issues" "Ops only card" "the table lists the routed team's issues"
assert_not_contains "$ops_issues" "Web board issue" "and not the configured team's"
assert_contains "$ops_issues" 'href="/t/OPS/issues?sort=' "its sort links stay inside the team"
ops_projects=$(wcurl -sf "$WEB/t/OPS/projects")
assert_contains "$ops_projects" "Ops Project" "the projects list is the routed team's"
assert_not_contains "$ops_projects" "Ship the board" "and not the configured team's"

# A write from that page reaches THAT team. This is the half that was
# impossible before: OPS's accent could only be set from the CLI.
web_post "POST t/OPS/settings/team" "$WEB/t/OPS/settings/team" \
  --data-urlencode "name=Operations" --data-urlencode "accent=#2ea043" >/dev/null
assert_contains "$(wcurl -sf "$WEB/t/OPS/")" "--accent:#2ea043" \
  "an accent saved on the routed settings page reaches that team's board"
eng_board=$(wcurl -sf "$WEB/t/ENG/")
assert_contains "$eng_board" '<title>lll - ENG board</title>' "the configured team's board renders"
assert_not_contains "$eng_board" "--accent:#2ea043" "and not the configured team's board"

# The bare paths keep working, landing on the configured team.
for bare in issues projects; do
  redir=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H "$BOARD_COOKIE" "$WEB/$bare")
  assert_contains "$redir" "303 $WEB/t/ENG/$bare" "bare /$bare redirects to the configured team"
done
# Settings lands on its first section; a bookmarked bare section keeps its own.
redir=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H "$BOARD_COOKIE" "$WEB/settings")
assert_contains "$redir" "303 $WEB/t/ENG/settings/identity" "bare /settings redirects to the first section"
redir=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H "$BOARD_COOKIE" "$WEB/settings/access")
assert_contains "$redir" "303 $WEB/t/ENG/settings/access" "a bare section keeps its section"
redir=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H "$BOARD_COOKIE" "$WEB/t/OPS/settings")
assert_contains "$redir" "303 $WEB/t/OPS/settings/identity" "a team's bare settings keeps its team"

# LLL-100: the scope control. A label or project was stuck in the team it was
# created in - the only way out was delete and remake, which loses every issue
# that referenced it. The move is refused while issues OUTSIDE the destination
# still reference the record, the LLL-341 precedent, and the row's select is
# the same rule as `lll label move` because both call one function.
web_post "POST settings/label" "$WEB/t/ENG/settings/label" -d 'name=movable' -d 'color=#4cb782' >/dev/null
MOVE_ID=$(row_id "$(wcurl -sf "$WEB/t/ENG/settings/labels")" label movable)
[ -n "$MOVE_ID" ] || fail "/settings did not render the label to move"
assert_contains "$(wcurl -sf "$WEB/t/ENG/settings/labels")" '<select name="team"' "each row carries a team select"
# Unreferenced: the move goes through and the label is the other team's.
web_post "POST settings/label" "$WEB/t/ENG/settings/label" \
  -d "id=$MOVE_ID" -d 'name=movable' -d 'color=#4cb782' -d 'team=OPS' >/dev/null
assert_cli_contains "a label moved from /settings did not reach the other team" \
  '^movable' env LLL_TEAM=OPS "$LIN" label list
assert_cli_lacks "the moved label is still in the team it left" \
  '^movable' env LLL_TEAM=ENG "$LIN" label list
# Referenced by an issue outside the destination: refused, and it says which.
env LLL_TEAM=OPS "$LIN" issue update OPS-1 --label movable >/dev/null
refused_move=$(wcurl -sf -X POST "$WEB/t/OPS/settings/label" \
  -d "id=$MOVE_ID" -d 'name=movable' -d 'color=#4cb782' -d 'team=ENG')
assert_contains "$refused_move" "still reference the label" "a blocked move is refused in the flash"
assert_contains "$refused_move" "OPS-1" "the refusal names the issue that blocks it"
assert_cli_contains "a refused move relocated the label anyway" \
  '^movable' env LLL_TEAM=OPS "$LIN" label list
# And the CLI refuses identically, because it is the same function.
set +e
cli_refusal=$(env LLL_TEAM=OPS "$LIN" label move movable --to ENG 2>&1)
cli_rc=$?
set -e
[ "$cli_rc" -ne 0 ] || fail "lll label move should refuse while OPS-1 carries the label"
assert_contains "$cli_refusal" "OPS-1" "the CLI refusal names the blocking issue too"

# The board posts the team it is viewing: a create from /t/OPS/ lands in
# OPS, and an unknown team answers through the flash, not a write.
wcurl -s -o /dev/null -X POST -d "title=Created on the ops board" -d "team=OPS" "$WEB/create"
assert_cli_contains "a create carrying team=OPS did not land in OPS" \
  "Created on the ops board" env LLL_TEAM=OPS "$LIN" issue list
assert_cli_lacks "a create carrying team=OPS leaked into ENG" \
  "Created on the ops board" env LLL_TEAM=ENG "$LIN" issue list
out=$(wcurl -s -X POST -d "title=never written" -d "team=NOPE" "$WEB/create")
assert_contains "$out" "no team with key &#39;NOPE&#39;" \
  "an unknown create team answers through the flash"

# Realtime lands on the right team's view: two board streams, one CLI-driven
# event per team, each morph reaching only its own team's clients.
OPS_EVENTS="$DATA_DIR/events-ops.txt"
ENG_EVENTS="$DATA_DIR/events-eng.txt"
"${WCURL[@]}" -sN "$WEB/events?page=board&team=OPS" >"$OPS_EVENTS" &
OPS_SSE_PID=$!
"${WCURL[@]}" -sN "$WEB/events?page=board&team=ENG" >"$ENG_EVENTS" &
ENG_SSE_PID=$!
sleep 0.5
env LLL_TEAM=OPS "$LIN" issue create -t "Ops realtime probe" >/dev/null
for _ in $(seq 1 50); do
  grep -q "Ops realtime probe" "$OPS_EVENTS" 2>/dev/null && break
  sleep 0.1
done
env LLL_TEAM=ENG "$LIN" issue create -t "Eng realtime probe" >/dev/null
for _ in $(seq 1 50); do
  grep -q "Eng realtime probe" "$ENG_EVENTS" 2>/dev/null && break
  sleep 0.1
done
e2e_reap "$OPS_SSE_PID" "$ENG_SSE_PID"
OPS_SSE_PID=""
ENG_SSE_PID=""
ops_events=$(cat "$OPS_EVENTS")
eng_events=$(cat "$ENG_EVENTS")
assert_contains "$ops_events" 'data: elements <main id="board"' "the OPS stream carries #board morphs"
assert_contains "$ops_events" "Ops realtime probe" "an OPS event morphs the OPS board view"
assert_not_contains "$ops_events" "Eng realtime probe" "an ENG event stays off the OPS view"
assert_contains "$eng_events" "Eng realtime probe" "an ENG event morphs the ENG board view"
assert_not_contains "$eng_events" "Ops realtime probe" "an OPS event stays off the ENG view"

# --- TASK-210: archived teams — off the rail, readable by URL, read-only ---
# Archive OPS: the switcher and default lists drop it, /t/OPS/ still renders
# with the banner and its data, and every write against it refuses with the
# unarchive hint. The Settings Teams section is where the web archives and
# unarchives, behind the Access sections' per-action admin re-auth.
out=$(env LLL_TEAM=OPS "$LIN" issue create -t "Archived probe")
ARCH_KEY=$(printf '%s' "$out" | sed -n 's/^Created \(OPS-[0-9]*\):.*/\1/p')
[ -n "$ARCH_KEY" ] || fail "could not create the archive probe issue: $out"
env LLL_TEAM=OPS "$LIN" team archive OPS >/dev/null

eng_board=$(wcurl -sf "$WEB/t/ENG/")
assert_contains "$eng_board" '<title>lll - ENG board</title>' "the live team's board renders"
eng_rail=$(rail "$eng_board")
assert_contains "$eng_rail" '<span class="rt-key">ENG</span>' "the rail switcher still lists the live team"
assert_not_contains "$eng_rail" 'href="/t/OPS/"' "an archived team leaves the rail switcher"
assert_not_contains "$eng_board" 'id="archived-banner"' \
  "a live team's board wears no archive banner"
ops_board=$(wcurl -sf "$WEB/t/OPS/") || fail "/t/OPS/ stopped rendering after archive"
assert_contains "$ops_board" 'id="archived-banner"' \
  "an archived board still renders, wearing the banner"
assert_contains "$ops_board" "lll team unarchive OPS" "the banner names the way back"
assert_contains "$ops_board" "Archived probe" "the archived board still shows its cards"
assert_contains "$(wcurl -sf "$WEB/t/OPS/?raw")" "archived" "the raw board says archived too"

# Writes refuse with the hint, and nothing lands.
out=$(wcurl -s -X POST -d "title=never written" -d "team=OPS" "$WEB/create")
assert_contains "$out" "team OPS is archived" "creating into an archived team is refused"
assert_cli_lacks "a refused create still landed in the archived team" \
  "never written" env LLL_TEAM=OPS "$LIN" issue list
out=$(wcurl -s -X POST "$WEB/state?key=$ARCH_KEY&state=done")
assert_contains "$out" "team OPS is archived" \
  "a state write on an archived team's issue is refused"
assert_cli_lacks "the refused state write still landed" \
  "$ARCH_KEY" env LLL_TEAM=OPS "$LIN" issue list --state done
out=$(wcurl -s -X POST -d "key=$ARCH_KEY" -d "body=nope" "$WEB/comment")
assert_contains "$out" "team OPS is archived" \
  "a comment on an archived team's issue is refused"

# LLL-660: the server refuses too, on the records API and the claim routes,
# so a writer that skips the CLI's and the board's own checks still fails.
set +e
out=$(env LLL_TEAM=OPS "$LIN" issue comment "$ARCH_KEY" -b "nope" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "a CLI comment on an archived team's issue succeeded"
assert_contains "$out" "OPS is archived" "the server refuses a comment on an archived team"
assert_contains "$out" "'lll team unarchive OPS'" "the server's refusal names the way back"
set +e
out=$(env LLL_TEAM=OPS "$LIN" issue claim "$ARCH_KEY" 2>&1)
rc=$?
set -e
[ "$rc" -ne 0 ] || fail "claiming an archived team's issue succeeded"
assert_contains "$out" "OPS is archived" "the claim route refuses an archived team"
ARCH_ID=$(env LLL_TEAM=OPS "$LIN" issue view "$ARCH_KEY" --json | jq -r .id)
code=$(curl -s -o /dev/null -w '%{http_code}' -X PATCH -H "$AUTH_HDR" -H 'Content-Type: application/json' \
  -d '{"title":"raw write"}' "$LLL_URL/api/collections/issues/records/$ARCH_ID")
[ "$code" = 403 ] || fail "a raw PATCH to an archived team's issue answered $code, want 403"
assert_cli_lacks "the refused raw PATCH still landed" "raw write" env LLL_TEAM=OPS "$LIN" issue view "$ARCH_KEY"

# The Settings Teams section: every team, archived marked, counts shown.
settings=$(wcurl -sf "$WEB/settings/teams")
assert_contains "$settings" 'id="set-teams"' "settings page carries the Teams section"
assert_contains "$settings" "· archived" "the archived team's row is marked"
OPS_TEAM_ID=$(row_id "$settings" team OPS)
[ -n "$OPS_TEAM_ID" ] || fail "the settings Teams section did not render the OPS row"

# Unarchive from settings runs the Access re-auth: no admin password and a
# wrong one both refuse and change nothing; the right one unarchives.
out=$(wcurl -sf -X POST "$WEB/t/ENG/settings/teams/archive" -d "id=$OPS_TEAM_ID" -d 'archived=0')
assert_contains "$out" "admin password is required" \
  "unarchiving without the admin password is refused"
out=$(wcurl -sf -X POST "$WEB/t/ENG/settings/teams/archive" -d "id=$OPS_TEAM_ID" -d 'archived=0' \
  -d 'admin_password=not-the-password')
assert_contains "$out" "wrong admin password" \
  "unarchiving with a wrong admin password is refused"
assert_cli_lacks "a refused unarchive still unarchived" "OPS" "$LIN" team list
out=$(wcurl -sf -X POST "$WEB/t/ENG/settings/teams/archive" -d "id=$OPS_TEAM_ID" -d 'archived=0' \
  -d "admin_password=$ADMIN_PASS")
assert_contains "$out" 'flash-ok' "an unarchive says its success in the flash strip"
assert_contains "$out" 'role="status"' "success confirmation exposes status semantics"
assert_contains "$out" 'aria-atomic="true"' "success confirmation is atomic"
assert_contains "$out" 'id="settings"' "an unarchive patches the settings body back"
assert_cli_contains "unarchiving from settings did not persist" "OPS" "$LIN" team list

# And archive from settings, the same gate.
out=$(wcurl -sf -X POST "$WEB/t/ENG/settings/teams/archive" -d "id=$OPS_TEAM_ID" -d 'archived=1' \
  -d "admin_password=$ADMIN_PASS")
assert_contains "$out" 'flash-ok' "an archive says its success in the flash strip"
assert_contains "$out" 'role="status"' "success confirmation exposes status semantics"
assert_contains "$out" 'aria-atomic="true"' "success confirmation is atomic"
assert_cli_lacks "archiving from settings did not persist" "OPS" "$LIN" team list
assert_cli_contains "the settings-archived team is gone entirely" "OPS" "$LIN" team list --archived
env LLL_TEAM=OPS "$LIN" team unarchive OPS >/dev/null   # leave the suite as it found OPS

# LLL-664: an issue renders only under its own team's route, with its
# canonical key; a write that names no team is refused, not sent to the boot
# team.
redir=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' -H "$BOARD_COOKIE" "$WEB/t/OPS/issue/ENG-1?raw")
assert_contains "$redir" "303" "another team's issue under /t/OPS/ redirects"
assert_contains "$redir" "/t/ENG/issue/ENG-1?raw" "the redirect lands on the issue's own team, query kept"
redir=$(curl -s -o /dev/null -w '%{redirect_url}' -H "$BOARD_COOKIE" "$WEB/t/ENG/issue/eng-001")
assert_contains "$redir" "/t/ENG/issue/ENG-1" "a non-canonical key redirects to the canonical one"
out=$(wcurl -s -X POST -d "title=Nobody's team" "$WEB/create")
assert_contains "$out" "names its team" "a create naming no team is refused"
assert_cli_lacks "a teamless create still landed" "Nobody's team" "$LIN" issue list
out=$(wcurl -s -X POST -d 'name=bare-write' -d 'color=#4cb782' "$WEB/settings/label")
assert_contains "$out" "names no team" "a bare settings write is refused"
assert_cli_lacks "a bare settings write still created a label" "bare-write" "$LIN" label list

# --- TASK-208: the Labels section is an inventory — usage counts, busiest ---
# first, and the create form says check-first. Fresh fixtures with distinct
# counts, so the assertions do not depend on what earlier sections labeled.
"$LIN" label create -n usage-hot >/dev/null
"$LIN" label create -n usage-cold >/dev/null
"$LIN" issue create -t "Usage probe one" --label usage-hot >/dev/null
"$LIN" issue create -t "Usage probe two" --label usage-hot >/dev/null
# One label row's whole markup, so the count assertion cannot match another
# row's span.
label_row() { # html name
  printf '%s' "$1" | python3 -c '
import re, sys
html, name = sys.stdin.read(), sys.argv[1]
m = re.search(r"<div id=\"set-label-[a-z0-9]+\"><form class=\"set-row\" data-name=\"%s\">.*?</form>" % re.escape(name), html, re.S)
print(m.group(0) if m else "")
' "$2"
}
settings=$(wcurl -sf "$WEB/settings/labels")
assert_contains "$(label_row "$settings" usage-hot)" "2 issues" \
  "a label row counts the issues carrying it"
assert_contains "$(label_row "$settings" usage-cold)" "0 issues" \
  "an unused label row says 0 issues"
printf '%s' "$settings" | python3 -c '
import sys
html = sys.stdin.read()
hot = html.find("data-name=\"usage-hot\"")
cold = html.find("data-name=\"usage-cold\"")
sys.exit(0 if 0 <= hot < cold else 1)
' || fail "the Labels section is not sorted busiest first"
assert_contains "$settings" "reuse beats near-duplicates" \
  "the web label-create form carries the check-first hint"
# The raw twin carries the same counts, on the label's own line.
usage_raw=$(wcurl -sf "$WEB/settings/labels?raw")
printf '%s' "$usage_raw" > /tmp/lll-344-settings-raw.txt
assert_contains "$usage_raw" "usage-hot (2 issues)" \
  "settings raw carries the label's usage count"

# --- TASK-241: the API answers on the board's port, ungated ------------------
# The failure this pins is TASK-213's: a user set url to the BOARD host, got a
# bare "404 page not found" from a host that plainly answers, and burned a
# debugging loop. There is one address now, so pointing a client at the board
# has to work rather than 404.
#
# No cookie on purpose. /api/ is deliberately outside the board gate - see
# serve.lis api_proxy - because PocketBase's collection rules are the
# authorization, and gating it would break every non-browser client instead.
assert_contains "$(curl -sf "$WEB/api/health")" '"code":200' \
  "the API answers on the board's port with no board cookie"
# Proxied, not reimplemented: the same request to PocketBase directly must give
# the same answer, or the two addresses have started to disagree.
assert_contains "$(curl -sf "$WEB/api/collections/issues/records?perPage=1" -H "Authorization: Bearer $WEB_TOKEN")" \
  '"items"' "an authed API request works through the board's port"
# The gate is still on for BOARD routes - the proxy must not have opened those.
code=$(curl -s -o /dev/null -w '%{http_code}' "$WEB/")
[ "$code" = 401 ] || fail "the board itself must still be gated, got $code"

# SSE is text. A NUL here indicates a writer survived log truncation/reuse;
# fail instead of letting command substitution silently discard the evidence.
python3 - "$EVENTS_FILE" "$PANEL_EVENTS" "$OPS_EVENTS" "$ENG_EVENTS" <<'PY'
from pathlib import Path
import sys
for name in sys.argv[1:]:
    assert b'\0' not in Path(name).read_bytes(), f'NUL bytes in SSE log: {name}'
print('SSE logs: no NUL bytes after stream cleanup')
PY

LLL_TEST_BOARD_TOKEN="$BOARD_TOKEN" python3 "$REPO_ROOT"/scripts/test_settings_delete.py "$LLL_URL" "$WEB"
LLL_TEST_BOARD_TOKEN="$BOARD_TOKEN" python3 "$REPO_ROOT"/scripts/test_filter_names.py "$LIN" "$LLL_URL" "$WEB"
LLL_TEST_BOARD_TOKEN="$BOARD_TOKEN" python3 "$REPO_ROOT"/scripts/test_provenance.py "$LIN" "$LLL_URL" "$WEB"

LLL_TEST_BOARD_TOKEN="$BOARD_TOKEN" python3 "$REPO_ROOT"/scripts/test_attachments.py "$LIN" "$LLL_URL" "$WEB"

LLL_TEST_BOARD_TOKEN="$BOARD_TOKEN" python3 "$REPO_ROOT"/scripts/test_issue_stream.py "$LIN" "$LLL_URL" "$WEB"

LLL_TEST_BOARD_TOKEN="$BOARD_TOKEN" LLL_TEST_SUPERUSER_TOKEN=$(pb_superuser_token "$LLL_URL") \
  python3 "$REPO_ROOT"/scripts/test_board_claims.py "$LIN" "$LLL_URL" "$WEB"

LLL_TEST_BOARD_TOKEN="$BOARD_TOKEN" LLL_TEST_SUPERUSER_TOKEN=$(pb_superuser_token "$LLL_URL") \
  python3 "$REPO_ROOT"/scripts/test_author_kind.py "$LIN" "$LLL_URL" "$WEB"

LLL_TEST_BOARD_TOKEN="$BOARD_TOKEN" LLL_TEST_SUPERUSER_TOKEN=$(pb_superuser_token "$LLL_URL") \
  python3 "$REPO_ROOT"/scripts/test_doc_author.py "$LIN" "$LLL_URL" "$WEB"

LLL_TEST_BOARD_TOKEN="$BOARD_TOKEN" python3 "$REPO_ROOT"/scripts/test_board_pagination.py "$LIN" "$LLL_URL" "$WEB"

python3 "$REPO_ROOT"/scripts/test_issue_tree.py "$LIN" "$LLL_URL"
LLL_TEST_BOARD_TOKEN="$BOARD_TOKEN" python3 "$REPO_ROOT"/scripts/test_issue_tree_stream.py "$LIN" "$LLL_URL" "$WEB"

python3 "$REPO_ROOT"/scripts/test_issue_idempotency.py "$LIN" "$LLL_URL"

python3 "$REPO_ROOT"/scripts/test_comment_idempotency.py "$LIN" "$LLL_URL"

LLL_TEST_SUPERUSER_TOKEN=$(pb_superuser_token "$LLL_URL") python3 "$REPO_ROOT"/scripts/test_audit_log.py "$LIN" "$LLL_URL"

# The Linux artifact gate runs this suite too: prove SIGPIPE recovery on both platforms.
python3 "$REPO_ROOT"/scripts/test_token_output_loss.py "$LIN" "$LLL_URL"

echo "e2e_web: all assertions passed"
