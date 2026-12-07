---
name: pocketbase
description: How this project uses PocketBase - the local gopb wrapper, embedded JS migrations, Go hooks, collection rules and their public-by-default trap, realtime subscriptions, and token-based auth. Use before changing anything under pb/ or gopb/, before adding a collection or field, before touching collection rules or auth, and whenever a PocketBase API call 404s or returns unexpected data. Triggers on "add a collection", "add a field", "migration", "collection rule", "realtime", "subscription", "auth", "api key", "token", "PocketBase", "gopb", "Missing collection context".
---

# PocketBase in lll

lll embeds PocketBase in-process. There is no separate server to install or run:
`lll up` starts it, applies migrations, upserts the superuser, then serves the board.

**Standing guidance from the user (2026-08-28): prefer PocketBase's own tools —
filters, realtime subscription options, hooks, the admin UI, collection rules,
auth — over reimplementing the same thing in lll code.** PocketBase is a large
piece of software that has already solved most of what an issue tracker needs.
Reach for lll code only when PocketBase genuinely has no answer.

## The layout

- `pb/pb_migrations/*.js` — schema as code. Applied automatically before the
  server starts listening.
- `pb/pb_data/` — the SQLite database (`data.db` + WAL) and `auxiliary.db` for
  PocketBase's own logs. Gitignored. Move it with `lll up --pb-dir`.
- `pb/embed.go` — embeds the migrations in the binary. `gopb` materializes
  them under the selected data directory before applying them.
- `gopb/` — a **nested Go module** wrapping PocketBase behind one `Serve` function;
  Go hooks own per-team issue numbering, defaults and write enforcement.

## gopb: a nested Go module, no longer commit-pinned

`gopb/` is its own Go module (`github.com/escherize/lll/gopb`) wrapping
PocketBase behind one `Serve` function.

The adapter keeps PocketBase's transitive types out of Lisette's bindgen.
Keep PocketBase calls behind this Go boundary rather than binding PocketBase
directly in `.lis` files.

`lisette.toml` declares this module with `{ path = "gopb" }`, alongside the
local `web`, `pb` and `skills` modules. Edit the local source and run
`mise run build` or `mise run gate`; no commit, push or dependency re-pin is
needed to test a gopb change. The old public pseudo-version loop is retired.

## Schema changes

Add a migration file under `pb/pb_migrations/`, named `<unix-ts>_<what>.js`,
matching the style of `1756400000_init.js`. It applies on the next `lll up`.
Use a timestamp no other file has, and never rename a shipped one: PocketBase
records applied migrations by file name (LLL-657,
`scripts/test_migration_names.py`). To change a collection rule, add or
remove one clause with `pb/pb_migrations/lib/rules.js` (see `pb/README.md`)
rather than assigning the whole string; `scripts/fixtures/collection_rules.json`
pins every final rule.

**Migrations are a merge hazard between concurrent agents.** Filenames are
timestamp-ordered and two agents both minting one for the same feature area will
collide or apply in a surprising order. Before writing one, check whether another
in-progress task also adds a field (`lll issue list --state in-progress`),
and prefer extending an unapplied migration over adding a second.

Use `lll api --schema` for the generated collection and field reference;
[`docs/api.md`](../../../docs/api.md) documents the API. Regenerate
`src/commands/api_schema.lis` with
`mise run api-schema` in the same change as schema edits; the gate checks it
against the migrations. `issues` is UNIQUE on `(team, number)`.

**Issue keys like `ENG-1` are derived, never stored** — every display site builds
them from `team.key + "-" + number`. Renaming a team rewrites every key for free.
The exception: `ENG-1` typed into a description or comment body is stored text and
goes stale.

## Collection rules: `""` is public, not private

In PocketBase, an empty-string rule means **anyone**, and `null` means
**superuser only**. That inversion is the trap: a collection created with
default rules is wide open, and it reads like the opposite.

`init.js` shipped public rules; `1788400000_collection_rules.js` first
required authentication. Later migrations added per-team visibility and
read/write modes, bounded by the member's human owner. AUTH alone is historical,
not the current authorization policy. Use
`scripts/fixtures/collection_rules.json` for the complete current rules and
`lll api --schema` for the collection reference; do not replace scoped clauses
with a blanket authentication check.

Custom Go routes bypass collection rules when reading through `core.App`, so
they must enforce equivalent access themselves (`effectiveAccess` and
`issueWritable` in `gopb/team_scope.go`). Worker creation also respects its
creating bot: `created_by` is server-owned, and `narrowCreated` cascades a
creator's narrowing into its workers. Do not assume the owner rule alone
implements that bound. Projects group records within a team. A project
grant (`members.projects`, LLL-547) reads one project's issues without the
team: in Go ask `seesIssue(team, project)`, `seesProject` or `readsTeam`,
never `sees(team)`, for anything a project grant reaches. In a rule, a
project term must name a non-empty value (`project != "" && ...`):
PocketBase compares a missing relation as "", so `@request.auth.projects.id
?= project` alone admits every no-project issue to a member with no grants.

Some mutations remain server-owned:

- `claims.updateRule` is `null`. A member who could PATCH a claim could set its
  `member` to themselves and steal the hold; claims move through gopb's
  transactional route instead.
- `claims.createRule` is `null` (`1791265600_claim_create_admin.js`, LLL-515).
  `/claim` authenticates the holder and writes assignment atomically; a direct
  POST would skip both. Superuser fixtures can still create raw claim records.
- `claims.deleteRule` is `null` (`1789800000_claim_delete_admin.js`, LLL-512).
  `/release` lets only the holder release without force, and a direct DELETE
  would skip that check. The expiry sweep deletes through the Go app, which
  collection rules do not apply to.
- `members.deleteRule` is `null` (`1789200000_member_delete_admin.js`, LLL-341).
  Generic account deletion is a superuser act. Owned-bot disable/remove use
  dedicated routes in `gopb/bot_lifecycle.go`: fresh caller token key, current
  owner and ID/name binding are checked inside the write transaction. Creator
  status alone grants no lifecycle authority. Removal checks PocketBase relation
  metadata; explicit force permits native reference clearing and claim release.
  Keep the generic rule locked; a browser-only check would leave an API bypass.
- `users` is `null` across the board. lll does not use that collection, and
  PocketBase's stock `createRule` is public self-registration nobody asked for.

**A new collection does not inherit any of this.** Add one and you must set its
rules in the same migration, or it ships public.

**The members roster is scoped too** (`1791900000_member_roster_scope.js`,
LLL-551). A member narrower than every team lists itself, members sharing a
team and full-access people, and reads no email but its own: every member is
stored with `emailVisibility` false, and `gopb/roster.go` shows emails again to
full-access callers and strips hidden team ids. Two traps came out of it:

- **A rule does not cover the far side of a multi-match filter.** PocketBase
  applies a related collection's list rule to a joined row, but not inside the
  subquery a plain operator on a multi-valued relation or `x_via_y`
  back-relation compiles to. `labels.name ~ "ae%"` reads hidden labels' names
  (finding `pb-relation-filters-skip-target-rules`, LLL-634). `roster.go`
  refuses any filter or sort that walks into or out of `members` for a narrow
  caller, on the list endpoint and on realtime subscriptions, and
  `readsHiddenRows` refuses a plain operator through any multi-valued
  relation, back-relation or `@collection`. A new filter a scoped caller
  needs must use `?=`/`?~` there.
- **A reference stays inside one team** (LLL-631, `gopb/team_refs.go`). The
  check runs on every save, superusers included. A new relation from a
  team-owned collection to another goes in `scopedRefs` (`team_scope.go`),
  or it is unchecked.
- **An archived team is read-only** (LLL-660, `gopb/team_writes.go`).
  Request hooks refuse records-API writes to issues, comments, claims, docs,
  labels, projects and webhooks, and `issueWritable` refuses the `/api/lll`
  routes. Model saves are not checked, on purpose: deleting a member clears
  its assignments through them. A new collection relating to teams or issues
  goes in `archivedGuarded` or in the exempt list of
  `scripts/test_archived_guard.py`, which fails on an unclassified one.
- **An assignee can see the issue's team** (LLL-670, same file), checked on
  every save that sets the assignee or moves the issue.
- **The board reads as its viewer** (LLL-658). Every page, raw view, search
  and live fragment is fetched with the viewer's own credential, so the
  collection rules are the only owner of what a scoped viewer sees: a member
  reads with its token, a `KEY.MAC` team link with its team's
  `link_viewers` record (`gopb/link_viewers.go`, a read-only scoped identity
  only gopb mints tokens for), the board token as the board's member. Board
  code keeps only presentation: an id that did not expand renders as
  "hidden member" or is dropped. A board read must never use the process
  client for a scoped viewer.

## Auth (shipped)

`members` IS an auth collection (`1788300000_members_auth.js`); every actor -
human or agent - is one member record.

**Identity is the token** (LLL-445, decision `board-identity-is-a-member-token`).
A member token determines authorship. `me` and `LLL_ME` are no longer settings;
legacy file keys are ignored. A superuser token has no member identity, so
optional CLI authorship is empty and claims require a member token. `lll up`
uses admin credentials to bootstrap, then impersonates a member from `$USER`
(`local` when absent). The board and automatic renewals keep that member's identity.

- Humans: email + password, PocketBase's built-in auth.
- Bots: a static, non-refreshable token from
  `POST /api/collections/members/impersonate/{id}` with `{"duration": <seconds>}`.
  Superuser-only. Duration <= 0 falls back to the collection's configured
  lifetime. (Verified in v0.40.1: `apis/record_auth_impersonate.go`,
  `core/record_tokens.go`.) This is the API-key mechanism — do not build a
  key table.
- The native impersonation endpoint above is superuser-only. Member-facing
  bot creation and rotation use lll's authorized lifecycle; see
  `gopb/members.go` and its `/api/lll/bots/rotate` route. Do not grant a member
  superuser credentials to provision a worker. Owner/creator checks, current
  access and token revocation belong on the server.

`issues.assignee` already relates to `members`, so `@request.auth.id` *is* a
member id — "my issues" is one filter, and authorship stops being a convention.

## Realtime

The board holds **one** PocketBase subscription for everything, bridged to
browsers over a single SSE stream (`run_server` in `src/serve/serve.lis`).

Issue subscriptions are team-scoped at most and **never state-filtered**:
PocketBase emits nothing when an update moves a record *out* of a subscription
filter, so a filtered column would silently go stale. Filter in the view, not in
the subscription.

The shared subscription carries invalidations, not permission to show its
records to every browser. Fragment reads use the viewer's credential and the
current collection rules, as page reads do. Keep viewer authorization at that
read boundary; a shared bridge does not justify weakening scoped rules.

## Gotchas

- **`404 "Missing collection context"`** means the API cannot resolve the
  requested collection. Check the configured server and collection name,
  then the startup migration log. `lll up` embeds its migrations via
  `pb.Migrations()` and materializes them under the selected data directory;
  its issue hooks are registered in Go. Running outside the checkout is
  supported and does not prevent migrations from applying.
- **One process per database file.** Never point two `lll up` instances at the
  same `pb_data`, especially over a network filesystem.
- **`field+` / `field-` modifiers are not atomic.** PocketBase reads the record,
  applies the modifier in memory and saves the whole value. Sixteen concurrent
  `issues+` PATCHes kept as few as one edge. `serializeRecordUpdates`
  (`gopb/issue_writes.go`) locks each `issues` and `docs` record for the whole
  request (LLL-513). If another collection needs modifiers, add it there.
  Keep the Batch API disabled (PocketBase's default): `/api/batch` sub-requests
  skip router middleware, so they bypass this lock.
- JS migrations run in goja, not Node. Runtime issue hooks are Go in `gopb/`.
- PocketBase installs its own SIGINT/SIGTERM handler, which suppresses Go's
  default die-on-signal for the whole process. `up.lis` runs `Serve` in a task and
  exits when it returns.
