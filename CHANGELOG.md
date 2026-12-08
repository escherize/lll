# Changelog

All notable changes to lll. The format follows Keep a Changelog; versions
follow SemVer, with 0.x meaning the CLI surface can still move between
minors. Issue keys are on the project's own board (`lll issue view KEY`).

Unreleased changes are files in [changelog.d/](changelog.d/README.md), one
per change; the release prep step moves them into a version section here, so
the [Unreleased] heading below stays empty.

## [Unreleased]

## [1.12.0] - 2026-12-07

### Added

- In this repository, `mise run build` and `mise run test`, and so the gate
  and CI, first run `disk-check`. Below 10 GB free on the volume holding the
  Go build cache or the checkout, it stops before anything compiles, and
  names the free space, the threshold and what to do. `GATE_MIN_FREE_GB`
  sets the threshold (`0` turns the check off); `GATE_FREE_GB` simulates
  the free space for tests (LLL-920).
- `mise run go-cache-trim` deletes Go build cache entries unused for 2 hours
  or more, so it is safe while other worktrees' gates run, unlike
  `go clean -cache` (LLL-920).

### Changed

- A write that uses a person's token with an agent label (`--agent` or
  `LLL_AGENT`) is refused, exit 4, as the 1.11 warning announced. A login
  saved by `lll login` is now interactive-only: it also refuses writes with
  no terminal on stdin. The person allows agents on their own login with
  `lll login --allow-agents`, which needs a terminal. Logins saved earlier,
  `LLL_TOKEN` and tokens saved by `lll up` keep running unlabelled
  non-interactive writes with the warning until the person logs in again.
  `lll bot create` is never refused, and every refusal prints the one
  command that creates and loads a bot. `lll whoami` shows the setting
  (LLL-910).
- Behaviour change for scripts: `lll bot disable`, `lll bot rotate` and
  `lll bot remove` on a person's token are refused with no terminal (or with
  an agent label) unless given `--confirm-admin`. Add the flag to any script
  or CI job that runs them. The same rule covers the other admin commands
  (`--force` on `issue release`, `close`, `update` and `delete`; member
  management; `token create`), which ask for confirmation at a terminal.
  Confirmed, they run on any login with no person-token warning, since a
  bot cannot do them; 1.11.0 printed the "create and load a bot token"
  warning on `bot rotate --env` and `member invite` (LLL-910).
- The shipped `lll` and `merge-gate` skills say to add a changelog entry as
  its own file, named after the issue, instead of appending to a shared
  "Unreleased" section, which conflicts on almost every parallel merge. lll's
  own unreleased entries now live in `changelog.d/` and are assembled into
  `CHANGELOG.md` at release (LLL-919).
- README and `docs/setup.md` say what runs: one server that the CLI and the
  board both talk to, why it runs even locally instead of writing to SQLite
  directly, local versus hosted, one server for many projects, and moving a
  board with export and import (LLL-927, LLL-928).
- Behaviour change: backlog now means "not yet". `lll issue next` (with or
  without `--claim` and `--wait`), `lll issue list --ready` and
  `lll watch --ready` offer todo issues only. When only backlog issues are
  left, `issue next` exits 5 and its stderr counts them and says to move one
  to todo. Agent loops that relied on taking backlog issues must move those
  issues to todo. A backlog issue still blocks, can be blocked, and counts
  toward unblock counts (LLL-929).

### Fixed

- Two local boards on one machine no longer get each other's tokens or
  writes. Each server has a board id, sent in an `Lll-Board` header. For a
  local url the CLI reads it from `/api/health` before sending a token,
  refuses when `.lll.toml`'s `board` names another board (the message names
  both), and sends only the login saved for the board that answered
  (logins.toml keys are now `"url#board"`). Files and logins without a board
  id learn it on first contact; a server with no id where one is recorded
  is refused. Every request that carries a token (including `lll api`,
  realtime and login renewal) passes this check. `lll login` to a local
  board records its id. `lll up` and `lll new` print a warning with the fix
  when the API moves off the configured port (LLL-925).
- Compatibility: an lll older than this release does not read the
  `"url#board"` keys in logins.toml. In a directory whose login is marked,
  it reports "not logged in" and sends no token (LLL-925).
- `lll import dir` brings back every comment `lll export` wrote. The importing
  member posts each one, in its original order, and its body opens with one
  line crediting the original author, time and board:
  `Imported from HOST · originally by NAME, YYYY-MM-DD HH:MM UTC`. A
  `--replace` re-import does not duplicate them. Claims, asks and activity
  history still stay behind; `lll import dir --help` lists both sides. A
  comments file from an older export has no comment boundaries, so import skips
  it and names it; export the source board again to bring those comments
  (LLL-926).

## [1.11.0] - 2026-12-07

### Added

- The audit log keeps a forced write's reason. `audit_events` has a
  `reason` field, filled from the request's `?reason=` (or a route's
  `reason`) on every row the write appends. Deleting an issue over an open
  ask with `lll issue delete KEY --force --reason "why"` (or
  `DELETE ...?force=true&reason=...`) now leaves the reason on the rows of
  the ask closing and the delete, where 1.10.0 kept it nowhere. `lll activity`
  and `lll watch` end such a line with `(reason: ...)`; their `--json`
  events carry `reason`. `lll project delete --cascade` takes no reason: an
  open ask still blocks it (LLL-856).
- Project grants: a member can be granted single projects instead of a whole
  team (`members.projects`, set by a superuser through the records API). A
  project-only member reads the project's issues and their comments, claims,
  asks, evidence, attachments, favorites and activity, writes them under mode
  `rw`, and of the rest of the team reads only the team record and its labels.
  Moving an issue out of a granted project needs read access to the
  destination. `lll whoami` names project grants, `/api/lll/access` reports
  them with the team role `project`, and the permissions API lists them and
  refuses a team-role change that would make them read-only
  (`project_grants_mode`). See docs/permissions.md (LLL-547). Closing a parent
  with open descendants is still refused, but the message counts only the
  descendants the caller reads and adds "and others you cannot see", with no
  number, when hidden ones exist (LLL-915).
- The board names the session behind a write. A recorded agent label shows
  as "via <label>" beside the member's name on comments, claim details,
  board cards, asks and audit history; a labelled claim uses the card's full
  width so the label is not clipped. Labels are self-asserted, not
  authenticated identities (LLL-882).

### Changed

- `lll issue next` breaks ties by what finishing an issue actually frees. It
  used to count every open issue naming the candidate as a blocker, including
  ones that still wait on another open blocker. It now ranks by transitive
  unblocks (everything that becomes ready once the issue finishes, and in turn
  what those free), then direct unblocks (open issues whose only open blocker
  it is). A hidden or cross-team blocker that is not finished counts as open.
  The ranking order is otherwise unchanged: unclaimed, priority, age, then
  unblocks (LLL-900). Idea and reference implementation from
  [visua-lll](https://github.com/dpsutton/visua-lll) by
  [dpsutton](https://github.com/dpsutton).
- A board write that uses a person's token with an agent label (`--agent` or
  `LLL_AGENT`), or without a terminal on stdin, prints a warning on stderr:
  such writes will be refused in the next minor release, and the warning
  names the one-step fix, `eval "$(lll bot create bot-<label> --team KEY
  --env)"`. It prints with `--json`, `--env` and `--json-errors` too, and
  changes neither stdout nor the exit code. `lll bot create` is exempt, so a
  worker can provision its own token without a terminal.
  docs/working-with-agents.md says a bot token limits only what an agent can
  do on lll: with `--auto`, a worker still runs shell commands with the
  launching person's access (LLL-882).

### Fixed

- CLI help, recovery hints, agent prompts and documentation teach stdin
  bodies with a quoted heredoc or fixed-format printf, so shell command
  substitutions and variables in literal Markdown are not expanded before
  lll receives the text (LLL-883).
- `lll issue block`, `unblock`, `ref`, `link`, `unlink`, `attach`, `detach`
  and `pr` refused `--agent` with a usage error, so a session that passes
  `--agent` on every write had to leave it off these eight. They now take it:
  the label is recorded in the audit log for the write in place of
  `LLL_AGENT`, and a malformed label is refused before any request, as on
  the other write verbs (LLL-850).
- Deleting an issue wrote audit rows for the comments, asks and other records
  deleted with it without the issue's team, number or project, so
  `lll activity` did not list them. Those rows now carry the deleted issue's
  team, number and project, and `lll activity` shows them (LLL-857).
- `lll issue ask` against a server that predates asks reported the issue as
  not found (exit 3). It now says the server does not support asks and to
  update it, exits 1, and writes nothing. `issue answer`, `issue ask KEY` and
  `issue ask KEY --wait` say the same instead of "Missing collection
  context." A 404 from a server that has asks still reads as not found
  (LLL-881).
- `lll watch` no longer exits when a read of the activity log fails
  transiently (the server unreachable, a 5xx or 429, an answer cut short).
  It reads the same page again every second, prints each distinct failure
  once on stderr and `watch: activity log read again` when it recovers, and
  never prints an event twice. Other failures still end the watch; the
  `--json` stream is unchanged (LLL-885).
- `lll watch --help` said a rejected token exits 1; watch exits 6, the
  CLI's code for a token the server does not accept, and the help now says
  so (LLL-886).

## [1.10.0] - 2026-12-05

### Added

- `lll bot create --team KEY` (repeatable) and `--read-only` set the new
  bot's teams and mode in the create request, so the bot never exists with
  wider access than asked and its token is minted after. In each team it
  keeps, the bot gets its creator's role there unless `--read-only` is given.
  A team the creator cannot see is refused and nothing is created. Without
  these flags the bot still starts with its creator's teams and mode.
  Previously `--team` on create only chose the team in the paste-in prompt's
  `lll attach` line; it now also limits access, and the prompt attaches to
  the first `--team`. `--env --team` is now accepted on create. `lll bot
  rotate --team` is unchanged (LLL-875).
- Evidence: a typed record of a command that was run for an issue. `lll issue
  evidence KEY --command "CMD" --exit-code N [--artifact FILE]` records the
  command, the exit code it returned and, optionally, one file it produced;
  `lll issue close KEY --evidence "CMD" --exit-code N` records one and then
  closes. `--exit-code` is required and a nonzero code is recorded like any
  other. The server sets who recorded the entry from the token, and an entry
  cannot be edited afterwards, by a superuser either. `lll issue evidence
  KEY` lists the entries (`--json` for the list envelope, `--download ID` for
  an artifact), `lll issue view` shows them, and `lll issue view --json`
  carries them as `evidence`. The API is `POST /api/lll/issues/{id}/evidence`
  and the `evidence` collection, which an issue filter reads through
  `evidence_via_issue`. Each entry writes an audit row, shown by `lll
  activity` and `lll watch --activity`. Closing without evidence is unchanged
  (LLL-437).
- Asks: a question on an issue that a person has to answer. `lll issue ask KEY
  "question"` (or `-b -` for stdin) opens one, and `lll issue answer KEY
  "answer"` closes it with the answer stored on it. An issue needs a human
  exactly while it has an open ask, in any state: `lll issue list
  --needs-human` lists those issues, `--json` adds `needs_human` and
  `open_asks` to every issue object, `lll issue view` shows the open asks, and
  the board shows a "Needs human" badge on the card and an answer form on the
  issue page. `lll issue ask KEY "question" --wait DURATION` blocks until the
  ask is answered and prints the answer; it exits 5 when the wait ends first.
  The session that asked cannot answer its own ask: the same member under the
  same agent label is refused (code `own_ask`). Moving an issue to done or
  cancelled over an open ask is refused (exit 4, code `open_asks`) and prints
  the question; `--force --reason "why"` finishes anyway, closes the ask as
  unanswered and leaves a comment. Over an open ask `--force` needs the
  reason. Opening, answering and force-closing an ask each write an audit
  row, shown by `lll activity` and `lll watch --activity` (LLL-837).
- Two recipes ship in the binary as skills. `lll skill get
  recipe-matt-pocock-skills` prints the recipe that makes Matt Pocock's
  `to-spec`, `to-tickets`, `triage` and `wayfinder` publish to an lll board;
  it was a docs page only. `lll skill get recipe-pstack` is new: a rule block
  and worker kickoff lines that record a pstack run's task, claims, proof and
  review verdicts on the board, written from `cursor/plugins` at commit
  `4d5593e`. `lll skill list` shows eight skills. Each recipe's docs page is
  now generated from its skill, and the gate fails when they differ (LLL-847).

- `lll setup claude` and `lll setup codex` install the shipped skills and a
  tracker pointer into the files that harness reads, in one command. Claude
  Code gets `.claude/skills/NAME/SKILL.md` and a block in `CLAUDE.md`; Codex
  gets `.agents/skills/NAME/SKILL.md` and a block in `AGENTS.md`. The command
  prints one line per file. A second run changes nothing and says so. In the
  instructions file it changes only the block between its own markers, and it
  keeps a skill file that already exists with other content (LLL-846).

### Changed

- `lll issue close --force` and `lll issue update --state done|cancelled
  --force` print what the force overrode: open descendants, open asks, or
  both. On an issue with an open ask a bare `--force` is now refused, naming
  the asks, until `--reason` is given; forcing past open descendants alone
  is unchanged (LLL-837).
- `lll bot rotate --help` says that `--team` excludes `--env`; the usage
  listed both with nothing saying so. The pair is still refused with exit 2,
  now while parsing, before any login is renewed (LLL-815).
- `lll issue view --raw` prints every field the plain view shows, as a
  markdown list with absolute times: state, priority, assignee, work site,
  project, labels (`none` when empty), linked docs, blockers with readiness,
  dependents, emoji, created and updated. An issue without comments ends with
  `## Comments` and `none` instead of no section. `issue view --help` says
  what `--raw` prints (LLL-835).
- `lll issue url`, `issue view -w` and `issue pr` follow the board address
  the server advertises at `/.well-known/lll` when no `web_url` is
  configured, as invites already do. An agent configured only by `LLL_URL`
  and `LLL_TOKEN` was refused with "board URL is not configured" on the
  hosted board. A configured `web_url` still wins; `lll board`, whose link
  carries the board token, is unchanged (LLL-827).
- Deleting an issue that has an open ask is refused (exit 4, code
  `open_asks`), naming the question: the ask used to be deleted with the
  issue, unanswered. `lll issue delete KEY --force --reason "why"` deletes it
  anyway and closes the ask as unanswered first, so the audit log keeps the
  ask closing and the delete; a raw record delete takes
  `?force=true&reason=...`. The reason is required and not stored. An issue
  whose asks are all closed deletes as before. `lll project delete
  --cascade` refuses a project holding an issue with an open ask, as it
  refuses a claimed one; the preview lists it as an `asks.issue` blocker
  (LLL-856).

### Fixed

- A command run with a token that the server rejects now names retirement
  among the causes: `lll bot rotate` replaced it, `lll bot disable` stopped
  the bot, the member was removed, or the token was revoked. Before, the
  causes listed a copying mistake first and never mentioned rotation, so a
  rotated token looked like a typo. The server answers both the same way;
  the exit code stays 6 (LLL-832).
- The first line of `lll bot rotate --help` named only the owner and
  administrator credentials. It now also names the bot that created the
  target, as the "Who may rotate" section of the same page already did
  (LLL-834).
- `lll watch --activity` called a row from a collection it has no wording
  for a claim, so a CLI older than the server printed `claim acquired` for
  evidence or an ask nobody claimed. Such a row now names its collection,
  for example `SCRAT-3 reviews create by ada` (LLL-860).

## [1.9.0] - 2026-11-25

### Added

- `lll issue next --wait DURATION` waits for an issue to become ready instead
  of exiting 5 at once. A worker can idle on `lll issue next --claim --wait 10m`
  and receive the key of an issue that is created, unblocked or released during
  the wait. The command exits 5 when the wait ends with nothing to offer. When
  several workers wait with `--claim`, one new issue goes to exactly one of
  them and the others keep waiting (LLL-820).

- `lll issue watch KEY --until TEXT --after COMMENT_ID` lets only comments
  after the named one end the wait, so a wait-act-reply loop gets the next
  request instead of the one it just handled. The id is the `record.id` of the
  `--json` match; an id that is not a comment on the issue exits 3 (LLL-796).

- The Permissions page opens on an overview: every member against every team,
  with workspace Admins, bots and their owners, and the members who still hold
  an all-team grant. A name filter narrows it and a row opens that member
  (LLL-812).

- `lll watch --after CURSOR` resumes a stream without losing an event. Every
  `--json` event carries a `cursor`, and watch prints its starting cursor on
  stderr. `--after` first prints every matching event after the cursor, in
  order, then keeps streaming, and a reconnect now catches up on its own. A
  cursor that is malformed, from another board, ahead of the log or older
  than retained events is refused with the reason (LLL-816).

### Changed

- `lll bot create` and `lll bot rotate` print a stderr notice when
  `LLL_ADMIN_EMAIL`/`LLL_ADMIN_PASSWORD` are set beside a configured token.
  The token has outranked that pair since 0.9.0; the notice names the ignored
  variables and no values, and `--env` and `--json` stay silent. Operators who
  want the administrator while a token is configured pass `--admin-email` and
  `--admin-password` (LLL-554).

- `lll watch` reads the server's activity log instead of relaying live record
  events. `--json` events keep `topic`, `action`, `record` and `key` and gain
  `cursor`, `seq`, `created` and `changes`; issue events now carry the author
  fields too. On an update, `record` is the record as read, and `changes`
  holds what the event did. Filters are judged against the issue as it is
  when the event is read. Text lines name a transition on the first update of
  a record, and issue deletions and activity on deleted issues are no longer
  dropped. A write that changes nothing, such as adding a label the issue
  already has, no longer prints an event. `watch --ready` is unchanged and stays live-only. A server without
  the activity log is refused with a message to upgrade (LLL-816).
- Team lifecycle is limited to people. Only a workspace Admin or an
  independent person with the legacy all-team read-write grant can create,
  rename, archive, unarchive or delete a team, or change its accent or emoji.
  In 1.8.0 a bot under an all-team owner, a worker that bot created and an
  unowned all-team bot could too. After upgrading, existing all-team bot
  tokens and their workers lose team lifecycle and are refused with the
  reason (exit 4); their access to team content is unchanged. Move automation
  that manages teams to a person's credential first. The permissions API
  reports `legacy_management` as false for bots (LLL-799).

### Fixed

- On the Permissions page, changing a team role for a member who holds an
  all-team grant now opens a conversion preview. It lists every resulting team
  role and what is lost. Before, the first attempt failed with an error naming
  an API field unless a checkbox was ticked (LLL-810).
- The Permissions page refuses a non-admin inside the board, with a way back
  and a form to sign in as a member, which replaces the browser's current
  login. An unknown member answers 404 with the member picker. A stale change
  says so in plain words and keeps the edited team open (LLL-811).
- A member without team-management authority who tries to create, rename,
  archive or delete a team is refused with the cause and who can do it
  (exit 4). Before, the CLI printed a bare record error and exited 1 or 3
  (LLL-800).
- An owner whose access is limited to some teams can see a bot they own after
  disabling it. Before, the disabled bot left `lll member list` and
  `lll member access` answered that no such member existed (LLL-798).
- `lll bot --help` and the top-level help list `bot disable` and
  `bot remove`. The administrator-only member commands name those two when
  the target is a bot (LLL-797).
- `lll up --bind ADDR` checks that its ports are free on ADDR. Before, it
  checked loopback, so a port held on another interface failed the start with
  "address already in use" (LLL-826).

## [1.8.0] - 2026-11-14

### Added

- Per-team Viewer/Editor grants and a separate workspace Admin responsibility,
  with revision-guarded previews and permission-change audit records (LLL-793).
- Admins can inspect and change grants with `lll member permissions` and `member access
  --role` / `--workspace-role`, or use the mobile Permissions page. Login hints
  and issue editing controls follow the selected team's role (LLL-793).

### Fixed

- Queued issue, record, invitation, management and bot-token writes recheck
  current identity, ownership and credential state inside the write transaction;
  committed narrowing or token retirement cannot retain stale authority (LLL-793).
- Invitations accepted by existing people merge grants per team without
  upgrading or downgrading unrelated teams (LLL-793).

### Changed

- The additive permissions migration preserves existing grants, credentials and
  all-team coverage of future teams. Admin promotion and conversion are explicit;
  conversion previews lost future coverage and legacy management. Unsafe
  downgrades refuse, with upgrade/restart and backup restoration rehearsed
  (LLL-793).
- Claim, native record, invitation, membership and project cascade writes
  consume resource-bound authorization values inside their transaction. Lifetime
  guards reject use after the scope closes (LLL-793).
- Permission documentation distinguishes identity, team access, bot ownership
  and infrastructure operators, and labels earlier designs as history (LLL-791).

## [1.7.0] - 2026-11-13

### Added

- Edit an issue's description directly on the board (LLL-784).
- Install Linux releases as Flatpak bundles for x86-64 and ARM64. Packages
  include the CLI, local server and browser board, keep their own data and
  configuration, and allow explicit per-project filesystem access. Release
  automation verifies installation and saved-board persistence on both
  architectures before publication (LLL-789).

### Fixed

- Shared board-token sign-in lasts a year instead of seven days. Visits renew
  existing cookies without another login; rotated tokens still refuse access
  immediately (LLL-785).

### Changed

- Verification documentation leads with the full research scale and retains
  linked evidence and limitations (LLL-783).

## [1.6.1] - 2026-11-11

### Fixed

- Reopening a named board shared with `lll new --share` accepts its saved
  network attachment when a private login proves ownership of the cached
  database. Data and identity survive port changes; foreign attachments and
  missing or invalid proof still refuse before startup (LLL-778).

### Changed

- Homebrew describes lll as a shared record for people and coding agents,
  matching the installed CLI and current website (LLL-780).
- Shipped agent guidance explains shared named-board restarts and the
  missing-proof recovery boundary (LLL-781).
- The landing page shows recent release audits and security, retry and
  upgrade checks, with dated counts, retained misses and linked evidence.
  The older replay is clearly historical (LLL-782).

## [1.6.0] - 2026-11-08

### Added

- Read current comments and claims in bulk with `comment list` and `claim list`.
  Scoped pages carry opaque continuation cursors; they are current records,
  not an activity log or a snapshot (LLL-769).
- Request typed failures on stderr with the first-argument prefix
  `--json-errors`. Exit codes and stdout stay unchanged; one-time output
  failures include a fixed recovery code without echoing request values.
  Shell completions recognize the prefix (LLL-771).
- Owners can disable their bots, retiring credentials while keeping their
  work, or remove them with explicit reference checks. Authority follows the
  current human owner; creating a bot is not deletion authority. Existing
  worker ownership does not widen access (LLL-775).
- Preview project deletion with `project delete --cascade --dry-run`, then
  require that exact revision with `--if-preview`. Claims, changed previews
  and external references refuse the atomic deletion. Existing `--force`
  continues to detach issues (LLL-776).

### Fixed

- `whoami` classifies malformed local identity tokens as authentication
  failures (exit 6), matching the documented contract (LLL-777).

### Changed

- The landing page leads with the next agent's context and one start path.
  Replay, historical evidence and secondary references remain available in
  native disclosures (LLL-759).
- Setup is a shorter start/join/invite/share guide, with server operation
  details in a separate reference. Existing setup anchors remain valid;
  navigation wraps with enlarged text on narrow screens (LLL-758).
- Portable agent guidance explains bulk cursors, diagnostic streams, bot
  lifecycle boundaries and revision-guarded project deletion (LLL-779).
- The paired-edit DX case states its exact three-line artifact requirement
  without requiring an unstated terminal newline (LLL-774).

## [1.5.0] - 2026-11-06

### Added

- Break work into parent/child issues with `issue create/update --parent`,
  list direct children with `--parent` or a whole subtree with `--under`,
  and see parent links and child progress on the board. Trees stay within
  one team; closing with open descendants requires explicit force. Mirror
  exports preserve parent links across restored issue numbering (LLL-177).
- Request bot credentials with `bot create/rotate --json`, including the
  bare `bot NAME --json` spelling. Output is one packet with name, URL,
  token and optional explicit team context. Team context changes no grants;
  mixed output formats refuse before contacting the server (LLL-766).
- Issue JSON carries `last_activity` for committed issue, comment and claim
  activity, including renewal and expiry. Scripts can check inactivity
  without per-issue reads. Comment/claim-only changes leave `updated` and
  `issue list --since` semantics intact; older servers omit the field.
  Backfill uses retained history (LLL-770).

### Fixed

- A closed stdout pipe no longer bypasses one-time credential recovery.
  Bot create/rotate report lost output and name the recovery command in
  the requested format without printing the token to stderr (LLL-767).
- Bot rotation help now describes current ownership restrictions rather
  than warning about an already-prevented ownership transfer (LLL-765).
- Mirror documentation explains that restored issues receive new numbers
  while relation links are reconstructed from saved keys (LLL-763).

### Changed

- Setup, agent-workflow and release guides have diagrams, in-page maps
  and less repeated explanation (LLL-760).
- Fleet verification includes scoped credential helpers, paired reader
  barriers, guarded replacement checks and strict activity-date allowances.
  Timeout checks measure the intended transfer phase, and the environment
  guard distinguishes enum match arms from assignments (LLL-696, LLL-762,
  LLL-768, LLL-772).

## [1.4.1] - 2026-11-06

### Fixed

- Archived-team checks share the native records write transaction and read
  the current source team. Claim, release, renewal, assignment and close
  recheck access inside their transaction after waiting for the issue lock
  (LLL-751, LLL-752).
- Invalid assignee ids and members without access produce the same refusal,
  so assignment errors do not expose hidden member existence (LLL-754).
- Project groups save collapse/reopen choices during activation, before
  navigation. Storage-error browser checks isolate each case's starting state
  (LLL-748).
- Board event subscriptions normalize team keys for initial snapshots and
  live updates while preserving visibility checks (LLL-741).
- HEAD requests support board login, confirmation and scoped page reads with
  empty bodies; write and stream restrictions remain enforced (LLL-745).
- Homebrew no longer says a checkout is needed to run the embedded server
  (LLL-747).

### Changed

- Published documentation has a reading layout, navigation and mobile table
  scrolling at escherize.com/lll/docs/ (LLL-698).
- Repo guidance explains shared-token session labels, current scoped
  PocketBase rules, clean fleet launch environments and the Lisette field-doc
  formatting trap (LLL-749, LLL-750, LLL-744, LLL-725).

## [1.4.0] - 2026-11-06

### Fixed

- Access prompts verify that the selected identity can read the advertised
  team, including current bot-owner limits, and explain incompatible selections
  without widening access (LLL-742).

- Serialize member creation with owner changes so concurrent administrator
  writes cannot form a forbidden ownership chain (LLL-622).

- Non-interactive password-login hints show the existing private-file/stdin
  path, keeping passwords out of command arguments and shell history (LLL-732).

- Fleet wrappers leave the agent label unset instead of attributing every
  worker to Codex, and still discard inherited controller labels (LLL-727).

- The DX fleet controller refuses a second live case with an error reply,
  preserving the active case and its audit evidence instead of exiting. Its
  run guide no longer refers to an absent tally script (LLL-729).

- First-boot team answers are normalized before being used or saved, keeping
  the board, repository config and CLI on the same key without shortening
  explicit identifiers (LLL-669).

- Identity recovery explains an unreachable server before an expired token,
  leads saved-token recovery with token-stdin login, and labels a missing
  board endpoint as optional. Credential precedence and exit codes stay the
  same (LLL-728).

- Scoped members and their bots can move unreferenced records between teams
  they can access, while source, destination and owner limits still apply
  (LLL-668).

- Unknown-command recovery prints the declared one-line usage when its
  suggestion selects a single command, including aliases and nested verbs;
  ambiguous and noun-only suggestions remain concise (LLL-555).

- Viewer-read tests count access checks for a fresh viewer identity, so
  unrelated page and live-stream activity cannot trigger a false duplicate
  assertion; a genuine duplicate still fails (LLL-708).

- Browser-poll observation-retention tests use controlled time and responses,
  avoiding false failures when subprocess startup exceeds 0.2 seconds under
  load; real process timeout and descendant cleanup coverage stays (LLL-724).

- CI and release builds use the supported macOS 15 runner after GitHub retired
  macOS 14, preserving the arm64 Go-emission and Linux/browser checks (LLL-737).

- `lll up` allows up to two minutes for server startup, so slow migrations
  are not interrupted after five seconds. It reports when it is still waiting;
  PocketBase startup failures continue to exit immediately.

- A team invite accepted by a signed-in person adds access to that account,
  keeping its identity, token and existing teams. The form no longer asks
  existing users to create another person, and acceptance opens the invited
  team. Mixed read/write grants that would change unrelated teams are refused
  without spending the invite (LLL-731).

### Added

- Access-page token minting offers a one-time, copyable agent prompt with the
  viewed team and actual board address (LLL-507).

- The workspace board login can delete shared saved views from the sidebar.
  Project views offer List/Board links that retain filters, and Projects groups
  rows by status with per-team browser collapse preferences (LLL-738; PR #387).

- The shipped workflow skills describe concise interruption handoffs, relevant
  findings and decisions before edits, and evidence marked passed, failed or
  untested against acceptance cases. Recording guidance distinguishes progress
  comments from reusable findings and consequential decisions (LLL-736).

- `lll invite create --team ENG --for Sloan --for Maksym` prints a ready-to-send
  group message with one labelled single-use link per person. Partial failures
  retain completed links and name pending recipients; JSON reports completion
  explicitly. Invite links use the contacted server's advertised board address
  rather than a stale local setting. Joined members get token-login guidance,
  an optional repository attachment step and their own scoped bot setup command
  on `/me` (LLL-730). See `docs/inviting.md`.

- `--help` for `issue next`, `claim`, `comment`, `close`, `update` and
  `watch`, `search` and `bot create` ends with one real example invocation
  under `Example:`. The doc-example check runs every example in the binary's
  help against a scratch board, so an example that stops working fails the
  gate (LLL-702).
- `lll issue update --help` names `lll issue block` for blockers (LLL-695).
- An audit log: every create, update and delete of an issue, comment or
  claim appends an `audit_events` row in the same transaction, with the
  member, agent label, origin host and the changed fields before and after.
  The claim-expiry sweep is recorded as the server, a superuser write as an
  administrator. Rows are append-only and readable per team under the issues
  rule. `lll activity [--since CURSOR] [--project NAME] [--limit N] [--json]`
  reads them in order after a cursor, so a client keeps one number instead of
  diffing snapshots, and sees comments and claims that `issue list --since`
  misses. The CLI now sends `X-LLL-Agent` (from `LLL_AGENT`) and
  `X-LLL-Origin-Host` on every request (LLL-609).
- `lll usage [--days N] [--json]` reads the audit log over the last N days
  (default 7) and counts, per member and agent label, the claims taken,
  issues closed, claims handed off (released without closing) and claims
  failed (expired, or force-released by someone else) (LLL-705).

### Changed

- Make the shipped factory guides portable across repositories, clarify
  labelled claim continuation and PR handoff, and cover protocol/access races
  without prescribing writes into generated build output (LLL-711).

- README and top-level help lead with shared agent memory and one new-owner
  path. The owner guide connects tasks, findings and decisions; setup explains
  invitation-token login and optional agent workflows (LLL-735).

- `lll issue next --claim` hands back the caller's own held ready issue, exit
  0 with the key on stdout and `Resuming KEY: already claimed by ...` on
  stderr, when it has nothing new to offer, instead of exiting 5. A loop that
  crashed after claiming now resumes its own work (LLL-693). Own means the same
  member under the same `--agent` label, or an unlabelled hold; a sibling
  session's labelled hold is never handed out, and an unlabelled caller does
  not get a labelled hold. Unclaimed work is still offered first. Plain
  `lll issue next` is unchanged.
- Recovery hints echo the issue key you typed instead of `KEY-123`:
  `lll issue assign DEMO-4` suggests `lll issue claim DEMO-4`. `lll comment
  add DEMO-4` now suggests `lll issue comment DEMO-4 "text"` (LLL-695).
- `lll issue update KEY --state done|cancelled` words the claim release as
  `lll issue close` does, naming the holder: `released bryan (agent wt-a)'s
  claim; assignee unchanged` replaces `released your claim (assignee kept)`
  (LLL-695).

## [1.3.0] - 2026-10-17

### Upgrading from 1.2

No migrations, exit codes, covered JSON fields or command spellings change.
Upgrade the server before clients, as for 1.2 (`docs/upgrading.md`).
A Homebrew install now runs `brew upgrade lll` in the background when its
server is newer; set `LLL_AUTO_UPDATE=0` or `auto_update = false` to keep the
warning only. `lll logout` now also removes a login saved in `logins.toml` for
the url it would reach.

### Added

- A Homebrew install updates itself (LLL-721). When the daily version check
  finds the server newer, lll starts `brew upgrade lll` in the background,
  logs it to `auto-update.log` beside the config and prints one stderr line.
  The command's output and exit code do not change. Switch it off with
  `LLL_AUTO_UPDATE=0` or `auto_update = false`. It is off under `CI` and on
  a machine that runs the server. Other installs keep the warning.
- `GET /llms.txt` on the board serves plain-text instructions for an agent:
  install, sign in, the issue loop, the teams this login can see and the
  `?raw` Markdown form of every page. It is gated like every board page and
  carries no credential. The text shares one source with `lll up`'s agent
  prompt (LLL-717).
- Every board page's HTML carries one hidden line for agents: append `?raw`
  for Markdown, see `/llms.txt`, the CLI is `lll`. It is invisible and
  `aria-hidden`, and absent from `?raw` output (LLL-718).
- The board and issue pages have a "Copy agent instructions" button in the
  topbar. It copies the `/llms.txt` text scoped to the page's team and, on an
  issue page, to that issue. It also works on a board served over plain HTTP
  (LLL-719).
- Board pages answer `Accept: text/markdown` with their `?raw` Markdown form
  (LLL-720). Markdown wins only when the header names `text/markdown` with a
  higher q than `text/html` gets (from `text/html`, `text/*` or `*/*`); a tie
  and every browser get HTML. Same handler, auth and `no-store` as `?raw`, and
  these routes now send `Vary: Accept`.
- `lll new "Title"` starts a board in one command, with no env var and no
  mkdir: it derives the team key from the title (`--key` overrides), keeps the
  data in `boards/<key>` beside the lll config file, writes `.lll.toml` in the
  current directory, then boots exactly as `lll up`. Running it again with the
  same title reopens the board; a key held by another title exits 4.
  `--share` listens on the LAN address and, when Tailscale is connected, the
  Tailscale address (never every interface) and prints a sign-in link for
  each, the MagicDNS name included. The README quickstart now leads with it
  (LLL-722).
- `lll new` works beside a login for another server (LLL-726). It writes the
  board's `url` and `web_url` to `.lll.toml` and saves the board's token in
  `logins.toml` beside the home config (0600, one token per server url). A
  command whose url has no token from another layer uses the login saved for
  exactly that url. So `lll new X && lll issue create -t hi` makes X-1 on the
  new board, and other directories keep the home config's login, which is
  never rewritten. A named board no longer tries the home config's token
  against its own new API. `lll new` refuses (exit 4) to rewrite a
  `.lll.toml` that attaches the directory to another team or server, naming
  the file and what it holds; a file it wrote for the same board reopens.
  `lll logout` also removes the login `logins.toml` holds for the url it
  would reach, and says so; when that login was the one in use, the home
  config's token is kept.

## [1.2.0] - 2026-10-16

### Upgrading from 1.1

Upgrade the server before clients and keep a stopped pre-upgrade data backup;
see `docs/upgrading.md` for the tested-pair rehearsal and restore procedure.
Comment/claim activity is opt-in: use `watch --activity` or
`webhook add URL --activity`. Existing watches and registrations stay issue-only.
New keyed writes and activity webhook registrations check server capabilities
before writing. Older clients can ignore the added JSON fields.

This release also fixes two security issues: identities escaping their owner's
access, and stale self-updates undoing token rotation or access narrowing.
Human-owned bots may provision workers owned by the same human; no automatic
ownership migration is performed for existing bots.

### Added

- Shipped agent skills explain activity delivery and its reconciliation limits,
  covered JSON fields, safe retries, capabilities, worker ownership and the full
  release-to-installation workflow. Release fleet guidance distinguishes the
  five-worker release check from historical research runs.

- The server's `GET /.well-known/lll` lists its `capabilities`
  (`issues.idempotency`, `comments.idempotency`, `webhooks.activity`). Before
  `issue create --idempotency-key`, `issue comment --idempotency-key` or
  `webhook add --activity` writes anything, the CLI checks the list and
  refuses a missing capability with exit 1: "this server (VERSION) does not
  support ...; upgrade the server". A server without the list (1.1.0 and
  older, or a board `lll up` started over an API it adopted) is still asked
  through each feature's support route, as before. The version-skew warning
  is unchanged (LLL-710).

- Query watch and webhook registrations with `--activity` deliver comment
  and claim activity within the selected team/project/filter, including renewals and releases without an
  issue update. Activity includes the issue key and authenticated actor;
  forced release preserves the holder separately and expiry identifies the
  system. Old-server attribution is explicitly unknown (LLL-642).

- Issue view and next JSON include covered blocker refs (using each visible
  blocker's own team key), comment author names and explicit server-written
  comment markers. Hidden identities remain hidden (LLL-691).

- Predictable upgrade guidance and a loopback-only binary-to-binary migration
  and stopped-backup restore rehearsal, with exact tested-pair hashes (LLL-706).

- JSON watch issue events carry covered key, priority name and creator name
  beside the raw record, including ready transitions (LLL-694).

- The board answers a short issue address: `/t/KEY/7` redirects (303, query
  kept) to `/t/KEY/issue/KEY-7`, so an issue number is a URL you can type
  (LLL-704). Only digits match. A viewer who cannot see the team gets the
  same 404 the issue page gives, and a signed-out request the same 401.
- `lll issue comment --idempotency-key KEY` reuses a comment when the same
  issue, key and comment body are retried, and refuses a changed body with 409
  (exit 4). Keys are scoped per issue: the same key on another issue makes a
  separate comment. A keyed comment checks server support before writing, so a
  1.1.0 or older server refuses it with "upgrade the server" instead of
  ignoring the key; unkeyed comments keep their existing behavior (LLL-700).
- A read-write bot with a human owner can run `lll bot create bot-NAME`, so a
  coordinator bot mints its own worker bots (LLL-709). The new bot is owned by
  the coordinator's owner, not by the coordinator, so ownership stays one hop
  and every access rule is unchanged. It starts with the coordinator's teams
  and mode and can never have more: the server refuses a wider one (code
  `bot_exceeds_owner`), and narrowing the coordinator narrows the bots it
  created. The server records the coordinator in the member's new
  `created_by` field (members cannot set it), `lll member list` and
  `lll member access` show it, and the coordinator may rotate those bots'
  tokens while it can write. When the coordinator loses or changes its owner,
  is deleted, or its owner is deleted, the bots it created are detached:
  `created_by` is cleared, they
  are narrowed, and every token minted for them stops working, so the owner
  re-mints with `lll bot rotate`. A read-only bot is still refused, and a bot with no owner still gets
  "a bot cannot own a bot". The board's "Add a bot" is unchanged.

### Fixed

- Bots and owned identities cannot create person identities that escape their
  owner's access and survive its revocation (LLL-712). Ordinary human
  provisioning remains available.
- Fleet preflight clears inherited credentials before intentional overrides and
  names the owned login URL, keeping fixture checks isolated. Invitation
  fixtures use a person rather than relying on bot-created people (LLL-715).
- A member's own update (a bot may PATCH itself) no longer writes back a
  stale copy of its record. A leaked bot token spamming self-updates could
  survive its owner's `lll bot rotate`, and could undo a narrowing that
  landed while the update was in flight. Member updates now run in one
  transaction, and a save keeps the committed owner, creator, access, token
  key and password it did not itself change (LLL-713).

## [1.1.0] - 2026-10-13

### Upgrading from 1.0

Three exit codes change, each to the code the contract already named (see
Changed below): `member access NAME --json` and `skill list --json` now exit 0
instead of 2, and `issue attach`, `issue detach` and `issue download` without a
file name exit 2 (usage) instead of 1. A script that matched the old codes for
those commands needs updating. Every other exit code, `--json` field and
spelling is unchanged.

### Added

- `lll up` closes its banner with a prompt to paste into a local coding agent
  when it has just logged the CLI in (LLL-699). The prompt names the team and
  the API url, attaches the agent's directory to the team (the saved login
  does not carry the team), points at `lll skill get software-factory` and
  claims with `lll issue next --claim`; every command works as printed from
  another directory on the same machine. A last line, `agent  own identity:
  lll bot create bot-NAME --env > agent.env`, shows how to give the agent its
  own member. A boot that does not log the CLI in (`--pb-dir`, a host bind, or
  a CLI already logged in or kept on another server) prints only that hint, as
  does a boot whose shell would not use the saved login (an `LLL_TOKEN` in the
  environment, or an `LLL_URL` or repo url naming another server).
  The banner prints no token or password for either case.
- `member access NAME --json` prints the member as the object
  `member list --json` prints per item, and `skill list --json` prints the
  list envelope of `{name, description}` (LLL-684). Both exited 2 before.

### Changed

- One command table and one parser read every command line before any
  verb runs (LLL-684):
  - `--help` and `-h` exit 0 on every noun and verb, print to stdout, and run
    nothing.
  - Usage lines list every flag the verb takes, with the values of a flag
    that has a closed set (`[--state backlog|todo|...]`).
  - A missing argument, an unknown flag or verb, and a value outside a
    closed set (`--priority 9`) exit 2 before the verb runs.
  - Recovery hints come from one rule, with the same wording everywhere.
- Exit codes:
  - `issue attach KEY`, `issue detach KEY` and `issue download KEY` with no
    file name exit 2 (usage) instead of 1.
  - `member access NAME --json` and `skill list --json` exit 0 instead of 2.

### Fixed

- `lll attach --key 'bad!'` is refused with exit 2, as LLL-628 intended; the
  key check ran only for a retired spelling (LLL-684).
- `lll skill get software-factory` no longer sends agents in other repos to
  skills only this repo has (LLL-703). Stage 4 now names `verify-gate`, which
  ships in generic form (`lll skill list` shows six skills); stage 3 tells the
  agent to use the list its own repo keeps and, when there is none, to say so
  and run `codebase-skills`. lll's own stage 2-4 skills are indexed in a
  repo-local overlay, and its board-driving specifics moved to a repo-only
  `lll-verify`. The gate's skill check now refuses any relative link and any
  repo-only skill name, bare or backticked, in a shipped skill; before, a bare
  list of names inside the stage table passed it. Binaries before 0.9.0, and
  any `.claude/skills` copy saved from one with `lll skill get`, still carry
  the old map: upgrade and re-save.
- The shipped `lll` skill's finding example used `-p scripts/e2e.sh` and said
  "`-p` takes comma-separated paths"; `finding create` has no `-p`, so the
  example was refused with exit 2 and filed nothing. It now uses `--paths`
  (LLL-690). The gate's flag check now reads a command continued with a
  trailing backslash, which is how this example slipped past it.

## [1.0.1] - 2026-10-12

### Fixed

- A server that accepts the connection and never answers no longer hangs a
  command forever (LLL-623). An ordinary request now fails after 30 seconds
  with exit 1, the same code as an unreachable server, and says "the lll
  server at URL accepted the connection but did not answer within 30s".
  Uploads, downloads and the realtime stream have no total limit, so a large
  attachment on a slow link still completes; they must connect within 10
  seconds and the server must start answering within 30 seconds. An upload's
  or download's answer that stops arriving for 60 seconds fails with exit 1
  and says so, and a watch whose stream goes silent for 90 seconds after the
  server's first keepalive reconnects (5.5 minutes before one arrives, so a
  1.0 server's own 5-minute cycle is unchanged).
- An idle `lll watch` no longer drops and reconnects every five minutes
  (LLL-692). PocketBase closed realtime streams that carried no event for
  five minutes; the server now sends a keepalive every 30 seconds. A stream
  stays open past PocketBase's 30-minute lifetime only while its token is
  valid: the server closes it within 30 seconds of the token being revoked,
  rotated or expiring, so a watch still exits naming the dead token
  (LLL-617). The token is read as PocketBase reads it, so a lowercase
  `bearer` prefix works. A stream with no authenticated subscription gets no
  keepalive, so PocketBase's 5-minute idle close still ends an anonymous
  connection. The keepalive runs in one goroutine per stream that owns its own
  channel and exits with the connection, so a closing client can neither
  block it nor make it panic. This fix is in the server: upgrade the server
  to stop the reconnects.

## [1.0.0] - 2026-10-09

1.0 promises SemVer for the surface in `docs/cli-contract.md`: exit codes,
the `--json` fields it names, the list envelope, and command, verb and flag
spellings with their permanent aliases. A change that breaks a script built
on them needs 2.0. Message wording and help text are not covered.

The surface is the 0.9 surface with the changes listed below. The internals
have been restructured: PocketBase's rules are the one owner of access, one
write layer makes every record write, values are parsed into types where
they arrive, and no credential or scope travels through the environment.

### Upgrading from 0.9

Read this list before you upgrade a server, a script or an agent prompt.
Details are in the sections below.

**Your saved login is now tied to its server.** The token in your home
config is sent only to the url saved beside it. If a repo `.lll.toml`,
`LLL_URL` or `--url` points a command at another server, the command exits 6
and names where that url came from. `lll login` without `--url` refuses a
url that only a repo file or `LLL_URL` chose (exit 2). Scripts that pair
`LLL_URL` with `LLL_TOKEN` are unaffected. See Security (LLL-688).

**Deploy the server before the clients.** The server runs five migrations
on its first boot: per-team issue counters, the board's link viewers,
identity-field rules, self-only member rename, and the doc `last_editor`
field. Back up the server's data directory first. A 1.0 CLI against a 0.9
server reports a bot-owner refusal as an administrator-credentials refusal,
and refuses a description edit combined with `--assignee` ("invalid
assignment update fields").

Exit codes.

- `lll issue update KEY --assignee NAME` (or `--assignee none`) on an issue
  that another session's claim holds, refused for needing `--force`, exits 4
  (refused). It exited 1.
- `lll member access` recognizes the bot-owner refusal (a bot wider than
  its owner) by its stable code `bot_exceeds_owner` and relays the server's
  message (exit 1), as before. A 0.9 server sends no code, so against it a
  1.0 CLI reports that refusal as needing administrator credentials (exit 4).

Command line.

- An issue key with a signed number (`ENG-+3`) is refused as not an issue ID
  (exit 2). The CLI used to read it as `ENG-3`.
- `--team` given twice on one command is refused (exit 2). It used to keep
  the last value.
- `lll login` without `--url` refuses when `LLL_URL` or a repo file names a
  server other than the one in the home config. Pass `--url` to switch the
  home config.

Issue numbers.

- An issue key is never reused. Deleting a team's highest-numbered issue no
  longer hands its number to the next issue, so after such a delete the next
  key is one higher than it would have been in 0.9.
- **Breaking for member restores:** `lll import dir` keeps a mirror's issue
  numbers only with a superuser token. Run as a member, it imports under new
  numbers and prints which keys changed (`ENG-5 -> ENG-9`).
- A member cannot choose or change an issue's number. Moving an issue to
  another team gives it a fresh number there.

Who may change what.

- Only a superuser or the member itself renames a member. A bot is renamed
  by a superuser only.
- An issue's `creator` and `origin`, a member's owner, and a favorite's or
  saved view's member are set when the record is created and cannot be
  changed by a member. A comment's issue cannot be changed by anyone.

Output and the board.

- `lll doc view` and `lll finding view` print `Edited by:` when the last
  editor is not the author; `doc view --json` has `last_editor`.
- Board form posts refuse an unknown or out-of-team label, project or member
  id by name, instead of passing the raw id to the server.

### Added

- `issue comments KEY` is a hidden alias of `issue comment`: it lists the
  comments. A final-replay agent's poll loop never saw the old hint.
- `read` is a permanent hidden alias of `view` on `issue`, `doc` and
  `finding`: it dispatches, but has no help row and no completion. Five of
  twenty agents in the 1.0 fleet typed `lll issue read KEY`. This reverses
  the 1.0 retirement of `read`.
- `lll help contract` prints the CLI contract (docs/cli-contract.md),
  carried in the binary. `lll --help` points at it.
- `--json` on the write verbs that lacked it: `issue attach`, `detach`,
  `release`, `ref`, `block`, `unblock` (the issue), `issue link` and
  `unlink`, `doc edit`, `finding confirm` and `refute` (the doc),
  `project create`, `edit` and `move`, `label edit` and `move`, `team
  rename`, `set-accent`, `set-emoji`, `archive` and `unarchive` (the
  record). A test lists every verb that still has none, with the reason.
- `doc create -k finding` takes `--confidence suspected|confirmed`, as
  `finding create` does (LLL-641). On another kind it exits 2.
- `--assignee ''` means `none` on `issue update`. It exited 2.
- `doc edit --confidence suspected|confirmed` on a finding, the write
  `finding confirm` makes (the note is cleared). `--confidence refuted` is
  refused with the verb that refutes, `finding refute SLUG -b WHY`; on a
  doc that is not a finding, `--confidence` exits 2.
- Issue `--json` names its members and catalogues beside the ids:
  `creator_name`, `assignee_name`, `project_name`, `label_names`. Doc and
  finding `--json` add `author_name` and `last_editor_name`. A member you
  cannot see is `"hidden member"`. The ids and `expand` are unchanged.
- `issue view` (and `--raw`, which now lists labels) prints a label's team
  beside a name another team you can see also uses: `Labels: bug (OPS)`.
- `issue update --keep-claim`, with `--state done|cancelled`, keeps your
  claim (see Changed).
- `config show` is a permanent hidden alias of `config list`.
- Every noun's `--help` ends with the exit-code legend `lll --help` has.
  The `issue next` row says the key is alone on stdout, notices go to
  stderr, and exit 5 means nothing is ready.
- `--admin-password -` reads stdin, as the other password flags do. Only
  one password flag per command can read stdin.
- `issue next --ready` is accepted, hidden: next only offers ready issues.
- `lll issue next --help` states its output contract: stdout is the key (or
  one JSON object), stderr the notices, exit 5 when nothing is ready.
- The contract covers which stream carries what: data on stdout, notices on
  stderr, and with `--json` exactly one JSON value on stdout.
- Docs record who last edited them. `last_editor` is set by the server from
  the caller: the author on create, then the member whose update changes the
  doc's content (slug, title, kind, body, area or paths). Linking an issue
  and confirming or refuting a finding do not count. A member cannot send
  it. When it is not the author, `lll doc view` and `lll finding view` print
  `Edited by:`, and the board's doc page and docs index show it, with a
  bot's owner and "hidden member" as for the author. `doc view --json` has a
  `last_editor` field. Existing docs get their author as last editor. The
  docs index's `?raw` author column reads `alice, edited by bob` for such a
  doc. (LLL-682)
- A per-team issue counter that only increases (`issue_counters`, in
  `lll api --schema`). A superuser repairs one with
  `POST /api/lll/teams/{team}/issue-counter` (`{"last": N, "reason": "..."}`);
  the server logs who changed it, from what, and why, and refuses a value
  below the team's highest live issue. Issue numbers are capped at
  999,999,999; a team that reaches the cap is told which issue holds the
  highest number. (LLL-678)

### Changed

- Commands return their output and one renderer prints it (LLL-683).
  A failed write of a command's output exits 1
  with `Error: writing output: ...` on stderr, for text, `--json` and
  `--env` alike; it exited 0 with a truncated file. `bot create --env`,
  `bot rotate` and `token create` name the command that mints a fresh token
  when the one-time token could not be written. A broken stderr costs only
  notices, never data. These notices moved from stdout to stderr: the
  `config set` override note, `issue update --assignee`'s "assigned, not
  claimed", the `issue comment KEY` pointer, `finding near`'s "No findings",
  the `config list`/`config check` committed-token warning, and `login`'s
  LLL_TOKEN note. When a command fails, output it already produced prints
  first, then the error. (Entry added after the v1.0.0 tag; the behaviour
  shipped in v1.0.0.)
- `issue update --priority` confirms the name it set (`priority=high`), not
  the wire number.
- Recovery hints from the final 1.0 fleet replay name the next command:
  - a read verb a noun lacks (`view`, `show`, `read`, `ls`) points at
    `lll <noun> list` (`config view`);
  - `member read/get` and `bot show/read` point at `lll member access`;
  - a second issue key on a one-key verb says "one key per call";
  - a title typed where the key goes points at `lll search "<title>"`;
  - after a key typed as the command, the next word picks the verb:
    `review`/`--status`/`mark` name `issue update KEY --state in-review`,
    `comment`/`note` name `issue comment KEY "text"`;
  - `issue set`, `mark` and any word containing `review` name the state
    change; a stray `status` after `issue update KEY` names `--state`;
  - a redirected `comment` or `update` shows its full form.
- `issue next` says why it has nothing to offer when the reason is not an
  empty board (LLL-685): ready issues all claimed by someone else are named
  as claimed, and open issues all waiting on blockers are named as blocked,
  pointing at `lll issue list --blocked` ("no other ready issues" when
  you hold a ready one yourself). Both used to read "the agenda is
  empty". The all-assigned and own-claims wordings are unchanged.
- Breaking, toward less surprise: one rule for finishing a claimed issue.
  When the holder moves it to done or cancelled by any path (`issue close`,
  `issue update --state done|cancelled`, the board's state picker, a native
  PATCH or `/assignment`), the server releases the claim in the same
  transaction and keeps the assignee, as close already did. `--keep-claim`
  (`keep_claim` on the routes, `?keep_claim=true` on a PATCH) opts out.
  Before, only close released, so workers followed `update --state done`
  with `issue release`, which also cleared the assignee. Text output says
  so: `Updated FLEET-4: state=done; released your claim (assignee kept)`.
  A move by anyone else (another member, or another agent label on your
  token) leaves the claim as before, and update's output now names who
  still holds it. The board signs in as its operator's member, so a drag to
  Done there releases a claim that member holds under any agent label.
- `issue release` on a done or cancelled issue that clears the assignee
  names the repair on the same line, `issue update KEY --assignee NAME`,
  and the finish that would have kept it (`issue close KEY` on a done
  issue).
- Exit 5 (nothing to do) prints `Nothing to do: ` on stderr, not
  `Error: `. The exit code is unchanged.
- A password flag given `-` on a terminal prompts with echo off; it read a
  plain line and echoed the secret. Piped empty stdin is a usage error (exit
  2), `--password -: stdin was empty`, for `login` and `member set-password`
  alike.
- `lll version`, `--version` and `-v`: `--help` prints help, and any other
  argument exits 2. They printed the version and exited 0.
- `bot create|rotate --env --team KEY` exits 2: `--env` prints no prompt, so
  `--team` had been ignored unchecked.
- An unsupported `--url` names what sets the url: LLL_URL or a repo
  `.lll.toml` outranks `lll config set url`, so it is only suggested when it
  would take effect. The server-wide `--team` refusal names `lll api`, not
  `lll api METHOD`.
- `lll --help` shows `lll issue claim KEY` in its examples.
- `issue update KEY --assignee <yourself>` adds one line to its text
  output: assigned is not claimed, and `lll issue claim KEY` holds the
  issue. `--json` output is unchanged.
- `doc view` and `finding view` print `Confidence: <word>` for every
  finding, confirmed included; `finding list` and `finding near` tag every
  line with its confidence, `[confirmed]` included.
- A rename names the old and new names: `Renamed label regresion ->
  regression`, `Renamed project A -> B`, `Renamed team ENG -> PLAT`.
- `finding create --help` describes `-k` as defaulting to finding.
- `issue next --claim --json` prints no "Claimed" notice, and `issue start
  --branch --json` no Git lines: the JSON carries both.
- `bot create --env` and `bot rotate --env` print nothing on stderr, so a
  `2>&1` capture sources cleanly. Four of ten fleet agents captured that
  way; the expiry line broke `source` and the next command ran as the owner.
- `issue next` with nothing to offer names the ready issues it skipped for
  being assigned, and how to offer one (`--assignee none`). `issue release`
  of an assigned, unclaimed issue says the same.
- An expired or rejected token's message adds `lll login --token -` for a
  caller who holds a valid token, then `lll config check`. `whoami` with an
  expired token also reports a server that does not answer.
- A refused connection names where the url came from and the fix for that
  source: `lll config set url URL` or `lll login --url URL` for the machine
  file, the url line for a repo `.lll.toml`, the variable for LLL_URL. A
  token from LLL_TOKEN is told to fix the variable, since a login would not
  outrank it.
- `lll config --help` names `lll login --token -` for saving a token, and
  `lll config set token` refuses with that pointer (exit 2).
- `lll bot WORD`, where WORD is another noun's verb (`list`, `read`), is an
  unknown command (exit 2) that names create, rotate and `lll member list`.
  It suggested creating a bot named after the verb.
- An unknown verb that is a top-level command names it: `lll member whoami`
  says "did you mean 'lll whoami'?".
- `issue view` always prints the claim row, `Claimed:   none` when nothing
  is held, and `--raw` prints `- **Claimed:** none`. Two fleet agents read
  a missing row as claimed.
- A refused `--if-unchanged-since` update prints the same command with the
  issue's current stamp, ready to rerun. `--description-append` help says it
  applies at write time and needs no stamp beside concurrent appends.
- `lll issue priority` (or `state`, `assignee`, `label`, `project`) names
  `lll issue update KEY --priority <name>`.
- `lll login --password -`, `member set-password --password -` and
  `--old-password -` read the password from stdin. `-` was taken as the
  password itself.
- `--help` answers on every verb before a required flag is checked: `lll
  invite create --help` exited 2. A test drives `--help` on every noun and
  verb from the command table and checks no page lists a flag twice.
- `lll member view` names `lll member access NAME`.
- `--team` on a server-wide command (`member`, `team`, `token`, ...) says the
  command is server-wide; it offered an LLL_TEAM override that filters
  nothing. `member list` adds that its last column shows each member's teams.
- A rejected `--old-password` says only an administrator can reset a
  password you do not know.
- Usage lines list enum values, generated from the enums: `--state
  backlog|todo|...`, `--priority none|urgent|...|0-4`, `--sort`, project
  `--status` and doc `-k`.
- `lll issue --help` lists `--reason` once; its help says `issue release`
  also takes it as `-b`.
- `issue update --claim` exits 2 with "to claim, run: lll issue claim KEY"
  instead of the update usage.
- Every secret flag reads `-` the same way (LLL-686): `--password`,
  `--old-password`, `--admin-password`, `--token` and `webhook add
  --secret`. On a terminal it prompts with echo off; otherwise it reads one
  line from stdin, and an empty one exits 2 naming the flag. `member create
  --password -` and `webhook add --secret -` took `-` as the value.
  `login --token -` printed `Token: ` into a pipe and, on empty stdin, said
  the token was missing.
- Ctrl-C at a hidden password or token prompt restores terminal echo and
  exits 130; it left the shell with echo off. `member create --password -`
  on a terminal asks twice and refuses a mismatch. `--admin-password -`
  followed by a prompt (`member set-password` without `--password`, `login
  --create` without `--password`) reads the prompt's answer from the same
  stdin; the answer was lost and the command said there was no password.
- Issue numbers are never reused. Deleting a team's highest-numbered issue
  used to hand its number, and so its key, to the next issue created; a key
  in a commit message or PR then named a different issue. An upgrade starts
  each team's counter at its highest existing number, so a number deleted
  before the upgrade can still come back once. (LLL-678)
- The server chooses issue numbers. A member's create that names a
  `number` gets the next number instead, and a member cannot change an
  issue's number. Moving an issue to another team gives it a fresh number
  there. A superuser may still name a number. (LLL-678)
- **Breaking for member restores:** `lll import dir` keeps a mirror's issue
  numbers only when it runs with a superuser token (`LLL_TOKEN` from
  `lll token create` is a member's; use the administrator's). Run as a
  member, it imports the issues in mirror order under new numbers, links
  blockers and docs to the right issues anyway, and prints which keys
  changed (`Numbered by the server, ...: ENG-5 -> ENG-9`). Before this, any
  member could create an issue under any number, including a deleted one.
  (LLL-678)
- Only a superuser or the member itself renames a member. A full member can
  no longer rename another member, which let it rename someone and take the
  freed name. A bot is renamed by a superuser only, not by its owner or with
  its own token. The board's Members settings row refuses with that reason.
  (LLL-682)
- `--team` given twice on one command is refused with exit 2 (usage).
  It used to keep the last value silently. (LLL-486)
- An unknown team key is attributed to `--team` only when `--team` was
  typed. An inherited `LLL_TEAM` is now reported as `LLL_TEAM`. (LLL-486)
- `lll login` without `--url` refuses when `LLL_URL` or a repo file points
  it at a server other than the one the home config's url names. It used to
  save that server's token, and the board endpoint it discovered, beside the
  other server's url. Pass `--url` to switch the home config. (LLL-680)
- `lll up` saves its board address as `web_url` only into a home config
  whose url names that board's server, or names no server (`localhost`,
  `127.0.0.1` and `[::1]` count as one host). A boot run beside a hosted
  login replaced that login's `web_url` with the local board's address. Such
  a boot now leaves `web_url` alone and says so. `lll up --scratch` also
  refuses to start if its config path is outside its own directory.
  (LLL-680)

### Security

- `member invite` printed the temporary password twice: on its own line
  and inside the set-password hint, so redacting the first line still
  leaked it. The hint now says `--old-password -`, which prompts with echo
  off, and the password appears once.
- A token goes only to the server it was saved for (LLL-688). The config
  layers combine key by key, so a `.lll.toml` naming only `url = B`, or
  `LLL_URL=B`, paired B with the home config's token for A: every command
  run there, and the team check after `lll login --url A`, sent A's token
  to B. A cloned repo could collect tokens that way. Now:
  - the home config's token is sent only when the effective url is the
    home config's url (a trailing slash aside; `localhost` and `127.0.0.1`
    differ), or the default when it names none. Otherwise a command that
    needs it exits 6, names the file, variable or flag that chose the url,
    and leads with removing it; logging in there is offered last, with what
    it sends and replaces. A token from `LLL_TOKEN` or a repo file still
    goes to the url configured with it;
  - `lll login` sends every request after it holds a token to the server it
    logged in to, and says when a repo file or `LLL_URL` will send later
    commands elsewhere. `lll up` says the same after it saves its CLI login;
  - `lll login` without `--url` exits 2 when a repo file or `LLL_URL` chose
    the url, instead of sending the password or token there;
  - `lll member invite` sends the superuser token to, and prints, only a
    `web_url` saved in the home config for this server, or given by flag;
  - `lll board` (and `--team`, `-w`) no longer puts the board token in a
    link to a repo file's `web_url`: that `web_url` counts as none;
  - `lll up` no longer adopts a server already running at a url a repo file
    chose, which received the administrator pair (including the generated
    one in `./pb/pb_data`), unless the home config names the same url. It
    exits 4, leads with removing the repo's url line, and offers
    `LLL_URL=<url> lll up` only for a server that is yours, saying it sends
    the admin credentials. With nothing running there it starts its own
    server, as before;
  - requests no longer follow redirects. Go's default client kept the
    `Authorization` header for the same host on another port and re-sent a
    login POST body on 307. A redirect is now an error naming its target.
- lll no longer writes its environment. `--team`, tokens, the board
  token and the administrator pair used to be set as environment variables
  for the rest of the process, so child processes (`gh` for
  `issue pr`, `git`, the browser opener) inherited values that their
  parent shell never had. Configuration is now built once from flags, the
  environment and the config files, and passed down as a value. A child
  process sees only what lll's own parent gave it. (LLL-486)
- The web board reads as its viewer. Pages, raw views, search, docs and live
  updates used to be read as the board's own member and then filtered by
  hand for a team-scoped viewer, so one missed filter showed another team's
  data. They are now fetched with the viewer's own credential: a member's
  token, or for a view-only team link a read-only server-side identity for
  that one team (the new `link_viewers` collection; only the server mints
  its tokens, and they never leave it). PocketBase's collection rules are
  the only thing deciding what a scoped viewer sees, and the hand-written
  filters are gone. A page load asks the server for the viewer's access once
  instead of about five times. Nothing a viewer sees changes, with one
  exception: a member with access to every team now gets the redirect the
  board token gets for an issue under another team's address, instead of a
  404. (LLL-658)
- Fields that say who made or owns a record can no longer be forged by a
  member. Superusers still set them, to repair attribution and to import.
  (LLL-681)
  - An issue's `creator` and `origin` cannot be changed after it is
    created. Any read-write member could re-attribute an issue to another
    member or rewrite where it came from. A PATCH naming either field now
    answers 404.
  - A member a member creates is a bot it owns or a person with no owner. A
    full member could create a bot owned by another member, an ownerless
    bot, or a person with an owner, which signs in with a password and
    shows as that owner's.
  - A favorite or saved view is created for its own member or for the
    workspace (no member). Its member cannot be changed, and only its own
    member edits one that has a member. A full member could star an issue
    or save a view in another member's name, move one between members, or
    rewrite another member's. A full member still deletes anyone's.
- A comment's issue cannot be changed after it is created. A PATCH that
  moves a comment to another issue answers 400, for every caller including a
  superuser. (LLL-678)
- The e2e suites, the doc-examples check and the agent-dx fleet wrapper
  refuse to run when the environment they give lll reaches the developer's
  real config. The real home comes from the password database, not from
  `HOME`. (LLL-680)

### Fixed

- Every bad command line exits 2, as the contract says. These exited 1: an
  unknown argument to `whoami` or `logout`; an unknown `skill` verb,
  `completions` shell, `help` topic or `config get` key; `doc link` and
  `doc unlink`; a `bot` name without the `bot-` prefix; `config set`
  without its two arguments; an `issue` verb with no ID and no branch to
  infer one from; `issue create` with no title; a malformed value: `doc
  create -k` or `--confidence`, `project --status`, a `team set-accent`
  colour, a `webhook add` URL, `login --url`, `--web-url` and `config set`
  URLs, `issue comment` numbers, `up --bind 0.0.0.0`, `member create
  --password ""`, and `member access --read-only --read-write`; `config set`
  of an unknown key; two `member access` team selectors at once; `login
  --token` with `--email`, or with an empty token; a malformed team key on
  `team create` or `team rename`; a malformed doc slug; a label or project
  name with a comma; `lll api METHOD` without a PATH (it printed help and
  exited 0).
- `lll skill get NAME` for an unknown skill exits 3 (not found). It exited 1.
- An expired or rejected token from a repo `.lll.toml`, and the notice
  after a password change, say to remove that file's token line. They said
  to run `lll login`, which saves to the home config the repo file
  outranks (LLL-687).
- A refused superuser login names where the url came from (`LLL_URL`, the
  config file, or `--url`). It said `--url` whatever set the url (LLL-687).
- `lll config list` and the hints attribute a key to the repo `.lll.toml`
  whenever it names that key. When it repeated the home config's value,
  the key was attributed to the home config, whose edits the repo file
  overrides (LLL-687).
- `lll issue update KEY --assignee NAME` (or `--assignee none`) on an issue
  another session's claim holds, refused for needing force, exits 4
  (refused) like every other claim refusal. It exited 1: the refusal's kind
  was lost when the message was reworded. (LLL-675)
- The server's refusal of a bot wider than its owner carries the stable
  code `bot_exceeds_owner`, and `lll member access` relays it by that code;
  a wrong `--old-password` is read from PocketBase's `oldPassword` field.
  Both used to be found by matching the message text. Upgrade the server
  with the CLI: an older server's bot-owner refusal has no code, and the
  new CLI reports it as an administrator-credentials refusal. (LLL-675)
- An issue key with a signed number (`lll issue view ENG-+3`, the board's
  `/issue/ENG-+3`) is refused as not an issue ID (exit 2; 404 on the board).
  The CLI used to read it as ENG-3 while the board's gate said it belonged
  to no team: the two now share one parser. (LLL-659)
- `lll issue update --description-append` and `--description-replace` no
  longer lose a concurrent edit. Both derive the new description from the
  issue they read, and the write now lands only if the issue is still that
  version; when it changed in between, the update reads it again and
  re-applies the edit. Two agents appending at once both keep their text.
  With `--assignee` as well, the edit goes through the claim route, which now
  checks the same condition; a server older than this release refuses that
  combination ("invalid assignment update fields") instead of risking a lost
  edit. (LLL-665)
- Board forms refuse a label, project or member id outside what the viewer
  may pick for the issue's team (create, and the settings rows' label and
  project updates, included), naming it, instead of handing the raw id to
  the server. (LLL-675)
- The board's live stream ignores an event on a topic it did not subscribe
  to by name. It used to read any unknown topic as an issue. (LLL-675)
- `lll project view` and `lll webhook list` read every page; they stopped
  at the first 200 items. The board's saved-view name check reads every page
  too. (LLL-659)
- `pb/pb_migrations/lib/rules.js` read a collection's rule as one opaque
  clause, because PocketBase hands a rule to a migration as a Go string
  pointer. Removing a clause failed, and adding one skipped the duplicate
  and top-level `||` checks. No shipped migration was affected: this is the
  first to call it. (LLL-681)

### Internal

No command, flag, page or output changed by these, except as listed above.

- One write layer, `src/writes/`, makes every create, update and delete of a
  lll record, for the CLI and the board alike. Bodies are typed values
  encoded with encoding/json. An issue edit is an `IssuePatch`, where "not
  given" is `None` or `Keep` and the contradictory combinations have no
  constructor. `scripts/test_write_layer.py` holds it. (LLL-659)
- The web board is its own module, `src/serve`, and never imports
  `commands`; shared helpers moved to the modules that own them.
  `scripts/test_module_deps.py` holds it. (LLL-659)
- Typed internals: errors are `pb.CliError` values with a kind, status and
  server code; record ids are one type per collection; "every team" is
  `query.TeamScope.Every`; issue state and priority, member access and kind,
  and realtime events are enums parsed once where text arrives.
  `scripts/test_typed_boundaries.py` holds it. (LLL-675)
- Migrations: `scripts/fixtures/collection_rules.json` pins every
  collection's final rules, and the gate fails when the migrations build
  anything else. `pb/pb_migrations/lib/rules.js` adds or removes one rule
  clause. `scripts/test_migration_names.py` refuses a new shared timestamp
  and a renamed shipped migration. (LLL-657)

## [0.9.0] - 2026-10-08

0.9 is the release candidate for the 1.0 surface. `docs/cli-contract.md` now
lists what 1.0 will promise: exit codes, the `--json` fields it names, the
list envelope, and command, verb and flag spellings with their permanent
aliases. Scripts can build against it now. 1.0 follows once the internals
are restructured; until then this surface can still change, but only with
a CHANGELOG entry that says so. Message wording and help text are never
covered.

### Upgrading from 0.8

Read this list before you upgrade a server, a script or an agent prompt.
Details are in the sections below.

**Deploy the server before the clients.** The 1.0 CLI calls a new route
(`POST /api/lll/issues/{issue}/close`), and the server runs three migrations
on its first boot: comment authorship, webhook creators, and a one-time log
of team keys that break the new key rule. A 1.0 `lll issue close` against a
0.8 server is refused with "update the server". Back up the server's data
directory first.

Flags and commands. A removed spelling fails with exit 2 and names its
replacement.

- `-t` is the title everywhere. For a team on `invite create` and
  `member invite`, use `--team`.
- `-k` is the doc kind. For a team key on `team create`, `team rename` and
  `lll attach`, use `--key` (or the bare argument on `team create`).
- `-p` is the priority. For a password on `lll login` and
  `member set-password`, use `--password`. For paths, use `--paths` on
  `doc create`, `doc edit` and `finding create`, and `--path` on
  `finding list`.
- `--yes` skips a delete confirmation; `--force` on `issue delete` and
  `doc delete` no longer does. `--force` now only overrides ownership or
  references, and `issue delete --force` releases a claim first. `team`,
  `label`, `project`, `member` and comment deletes now ask on a terminal.
- `issue update -b` is the new description, as on `issue create`. The reason
  for a forced action is `--reason`, on `issue release --force`,
  `issue update --assignee none --force` and `issue close --force`.
  `issue update --force -b "why"` is refused and names `--reason`.
  `issue release -b` still works.
- `--description-replace-old` and `--description-replace-new` are now one
  flag: `--description-replace old=new`.
- `lll doc link` and `lll doc unlink` are now `lll issue link KEY SLUG` and
  `lll issue unlink KEY SLUG`. `lll finding read` is now `lll doc view SLUG`.

Exit codes. Every failure exited 1. Now: 0 ok, 1 error, 2 usage, 3 not
found, 4 refused or conflict, 5 nothing to do, 6 not authenticated.

- A declined delete confirmation exits 4. It printed `Aborted.` and exited 0.
- An empty `lll issue next` exits 5.
- A command that needs a team and has none exits 2.
- A missing, expired or revoked token exits 6.
- `lll api` still exits 0 on any HTTP answer; add `--fail` to map the status.

JSON and output.

- Every `list --json` prints `{items, page, perPage, totalItems,
  totalPages}`. `finding list` and `search` printed a bare array, several
  lists printed `{items}`, and `items` is now `[]` when empty, never `null`.
- Every `--json` timestamp is RFC3339 with milliseconds
  (`2026-10-08T03:02:11.982Z`), not `2026-10-08 03:02:11.982Z`.
- Every issue object carries `key` (`ENG-12`) and `claim`. `claim` is
  `{id, member, holder, agent, claimed, renewed}` or `null`, not the raw
  claim record with `expand.member`. `issue next --json` prints the
  `issue view --json` object.
- Errors print the server's message, not the method, URL and JSON body.
- An empty list prints `no labels` (or similar) on stderr and nothing on
  stdout.
- Messages no longer contain em-dashes. A script that matches message text
  may need updating: for example `issue view` prints
  `Blocked by: ENG-1 (todo); 1 open, not ready`. Message text was never
  covered and is not covered by 1.0 either.

Behavior.

- `lll issue close` releases your claim. `--keep-claim` keeps it. Closing an
  issue that someone else holds needs `--force`. Agents no longer need
  `lll issue release` after a close.
- `lll bot create bot-NAME` refuses a bot that already exists (exit 4). To
  re-mint a bot's token, use `lll bot rotate bot-NAME`. `lll bot bot-NAME` is
  an alias of `create`, so a script that used it to rotate must switch.
- A configured token always outranks `LLL_ADMIN_EMAIL` and
  `LLL_ADMIN_PASSWORD`. Only the `--admin-email` and `--admin-password` flags
  act as the administrator when a token is configured.
- With no team configured, `label edit`, `label delete`, `project edit`,
  `project delete`, `project view`, `bot create` and `bot rotate` refuse
  (exit 2). Pass `--team KEY` or run `lll attach`.
- An archived team is read-only for every writer, superusers included. Its
  issues are never ready. Run `lll team unarchive KEY` to write to it.
- The web board refuses every non-GET request whose `Origin` is not the
  board's own address. A `curl` POST to a board page must send
  `-H "Origin: <board url>"`. `POST /create` needs a `team` field, and the
  settings writes live under `/t/KEY/settings/...`.
- The API no longer answers `Access-Control-Allow-Origin: *`. A browser app
  that reads the API from another origin must be listed in
  `LLL_ALLOWED_ORIGINS` (exact `scheme://host[:port]`, comma-separated). On a
  loopback bind, the server answers only loopback host names.
- `lll up` no longer uses the well-known password `admin-local-123`. With
  `LLL_ADMIN_EMAIL` and `LLL_ADMIN_PASSWORD` unset, the first boot generates
  a password for `admin@local.dev` and keeps it in the data directory's
  `.lll-admin.json` (0600). An existing local board that still has
  `admin-local-123` loses it on the next boot; read the new password from
  that file. Setting only one of the two variables is refused.
- Permissions are tighter. Only a member with read-write access to every
  team can create an invite. Only a comment's author can edit or delete it.
  A webhook's secret is never returned, and webhooks cannot be edited
  through the API (remove and add them). See Security.

### Added

- `docs/cli-contract.md`: exit codes, covered JSON fields, the list
  envelope, permanent aliases, and what `lll api` does and does not cover.
  `lll --help` and the README link it (LLL-645).
- `lll --help` opens with a "Start here" block (`lll up`, `lll login`,
  `lll attach`, `lll issue create`) and defines a team in one line (LLL-649).
- The board has a docs index at `/t/KEY/docs`: a team's docs newest first,
  filtered by `?kind=` and `?q=`, with a Docs row in the rail, the jump
  palette and `g d`. Bare `/docs` redirects to it (LLL-643).
- `/me` on the board: a member's boards and a "Show my CLI login" button.
  The token shows only after that same-origin POST, never on a GET. An
  invite link lands there after joining. The rail links to `/me` on every
  page (LLL-648, LLL-649).
- A loopback `lll up` logs the CLI in as its member when the home config
  holds no token and no other server's url, so `lll issue list` works
  straight after the first boot. It never replaces an existing token. A
  `--pb-dir` boot leaves the CLI's login alone (LLL-648).
- `lll login --token TOKEN` (or `--token -` to be prompted) logs in with a
  member token (LLL-648).
- `lll member set-password NAME --old-password CURRENT` lets a member change
  its own password. It logs in again and saves the new token, because the
  change revokes the old one. `lll member invite` prints this line with the
  temporary password (LLL-648).
- `--json` on `whoami`, `team view`, `team create`, `project view`,
  `finding near`, `config list`, `doc create`, `label create`,
  `invite create`, `issue update`, `issue close`, `issue start`,
  `issue claim`, and `issue comment KEY` (LLL-645).
- `lll api --fail`: an HTTP answer of 400 or above exits with the code its
  status maps to (LLL-645).
- `issue list` shows the claim: the text list names the holder, agent label
  and claim age, and `--json` carries `claim` on every item (LLL-651).
- `issue view --raw` prints a `Claimed:` line with the holder, agent label,
  and when the claim was taken and last renewed (LLL-638).
- Claim refusals carry a stable code in the error's `data.code`:
  `claim_held`, `needs_force`, `claim_changed` or `not_claimed`.
- `--agent NAME` on `issue create` (recorded as the origin tool), `issue
  close` and `issue start` (labels the moved-work-site comment).
- Comments carry `author_kind`: `"system"` on the claim-expiry note that the
  server writes on its own, omitted otherwise. The CLI, the board and
  exports show a system comment's author as `system`. Existing comments are
  not relabelled (LLL-654).
- `lll config list` and `lll config get KEY` (url, web_url, team or sort).
  `lll config --list` still works.
- `lll team create KEY -n "Name"` takes the key as the bare argument, like
  `project create` and `label create`.
- Long forms: `--key` and `--name` on `team create` and `team rename`,
  `--name` on `project edit` and `label edit`, `--color` on `label edit`,
  `--web` for `-w` on `issue view` and `lll board`, `-b` for `--body` on
  `lll api`.
- `edit` and `update` are aliases of each other on `issue`, `doc`, `project`
  and `label`.
- `lll doc list --limit N`.
- `lll watch --label` may be repeated, matching any of the labels.
- The invite page warns when the browser is already signed in, because
  joining replaces that login in this browser (LLL-632).
- `lll member create --help` names `lll bot create` for agents (LLL-636).

### Changed

- Every short flag has one meaning, and help, messages and docs use one
  canonical spelling: `-b`/`--body` is the long text everywhere (with
  `-d`/`--description` as aliases on `issue`, `project create` and
  `project edit`), and `--read-only` is canonical on `invite create`, with
  `--ro` as an alias that `member invite` and `member access` accept too.
  See Upgrading for the removed meanings (LLL-644).
- `lll issue close` releases the closer's claim under the release rule and
  keeps the assignee. Before, close kept every claim, and agents that forgot
  `issue release` left finished work held (LLL-640, LLL-646).
- `lll bot create` refuses an existing bot and `lll bot rotate` is the only
  way to rotate a bot's token (D7).
- Administrator credentials never outrank a configured token. Before,
  inherited admin variables made `lll bot` authenticate as the superuser,
  and the bot came out with no owner (D7).
- Exit codes, the list envelope, RFC3339 timestamps, the issue `key` and
  `claim` fields, error text and empty-list lines follow
  `docs/cli-contract.md`; see Upgrading. `doc view --json` and
  `lll watch --json` use RFC3339 too. An HTTP error body counts as the API's
  error only when it names its own `status`; a gateway's
  `{"message": ...}` keeps the request and exits 1 (LLL-645).
- `issue list --since` and `issue update --if-unchanged-since` accept
  RFC3339 in any offset and the space form, and compare instants (LLL-645).
- `lll issue delete` refuses a claimed issue (exit 4). `--force` releases the
  claim first; on an unclaimed issue the delete goes ahead without it
  (LLL-662, LLL-679).
- The board's Release button forces only with a reason typed into the form,
  and its assignee picker never forces. Before, both always forced, so a
  team-scoped member could take any claim without a reason (LLL-662).
- The board's bare write paths no longer fall back to the team the server
  started with (LLL-664).
- `lll board` prints the board's login link (`?board_token=...`) for a
  loopback board on the same machine, because the bare URL answers 401. Do
  not log its output. Every boot saves that link privately beside the home
  config, so `lll member invite --team` prints a board link on a loopback
  boot too (LLL-648).
- `lll member invite` prints the board's address in the colleague's
  `lll login --url` line when the board proves it serves the same server
  (LLL-649).
- `lll login` names a read in its ready line for a read-only member (LLL-648).
- `lll upgrade` installs the download as a new file moved into place, which
  leaves running `lll up` and `lll watch` processes alive. It says to back up
  a server's data directory first and to upgrade the server and its clients
  together (LLL-655).
- A team key is a letter followed by up to 15 letters, digits, `_` or `-`
  (`^[A-Z][A-Z0-9_-]{0,15}$` after uppercasing), on create and rename.
  Existing keys are not rewritten; the server logs each non-conforming key
  once. A key derived from a directory name keeps only ASCII letters and
  digits and starts with a letter (LLL-628).
- Help, messages, the board, the shipped skills and the landing page no
  longer use em-dashes or cite internal ticket keys. The board shows `-` in
  an empty cell (LLL-649, LLL-650).
- The skills shipped in the binary read correctly for any team in any repo:
  no references to lll's own team, board, gate or repo-only skills, and the
  `lll` skill gains a "Record it" block (LLL-647).
- Help fixes: `lll --help` lists `lll bot rotate` and every noun that takes
  `--team`; `lll bot --help` shows the rotate usage; `lll login --help` shows
  every flag; `lll import dir` shows `--team`; `lll skill --help` prints its
  page once; `lll up --help` no longer mentions `--local`;
  `lll finding --help` teaches `lll finding create`.
- `lll issue comment list KEY` and similar guesses name the real forms.
- README: Homebrew first, a quickstart that runs as written on a fresh
  machine, and separate Upgrade and Share sections. README and landing page
  examples are run against a scratch board in CI (LLL-649).

### Removed

- `-t` for a team, `-k` for a team key, `-p` for a password or paths.
- `--force` as the confirmation skip on `issue delete` and `doc delete`.
- `--description-replace-old` and `--description-replace-new`.
- `lll doc link`, `lll doc unlink` and `lll finding read`.

Upgrading names the replacement for each.

### Security

- The API no longer answers `Access-Control-Allow-Origin: *`, and `lll up`
  no longer uses the well-known administrator pair `admin@local.dev` /
  `admin-local-123`. Together they let any web page that the user visited
  log in to a local board as the superuser and read the token (LLL-676).
  - Cross-origin browser reads of the API, direct or through the board's
    `/api/`, are refused unless `LLL_ALLOWED_ORIGINS` lists the origin. The
    board, `/join`, `/me` and the CLI need none.
  - On a loopback bind, the board and the API answer only `localhost`,
    `127.0.0.1` and `[::1]`, so a DNS-rebinding page gets 403.
  - The first boot generates the administrator password into
    `.lll-admin.json`, and the banner names the file, not the password. A
    boot that sets `LLL_ADMIN_PASSWORD=admin-local-123` explicitly keeps it
    and is warned on every boot. A server that `lll up` reuses rather than
    starts keeps its old password until `lll up` starts it. Rotation does not
    undo what a page may already have done with the old password: review the
    superusers, members and tokens of a board that ran on it.
- The web board refuses every request other than GET or HEAD unless its
  `Origin` is the board's own address. Before, a page on another port of the
  same host counted as the same site and could change issues, settings and
  bots with the viewer's board cookie. A request with no `Origin`,
  `Origin: null`, or `Sec-Fetch-Site` other than `same-origin` is refused.
  The API under `/api/` is unchanged. The invite name form and the sign-in
  confirm page send `Referrer-Policy: same-origin`, which also fixes the
  confirm page's "Sign in" button (LLL-630).
- An archived team is read-only on the server for every writer. Writes to
  its issues, comments, claims, docs, labels, projects and webhooks, and
  moves into or out of it, answer 403 naming `lll team unarchive KEY`. A
  claim held when the team is archived cannot be released or renewed until
  it is unarchived; the hourly sweep still frees it (LLL-660).
- An issue can be assigned only to a member who can see its team, by every
  route. A member narrowed later keeps the issues already assigned (LLL-670).
- The board renders an issue only under its own team's route; other paths
  redirect, and a scoped viewer who cannot see the team gets 404. Favorites
  and saved views are written only by the board login, as itself (LLL-664).
- Only a person with read-write access to every team, or a superuser, can
  create an invite. Invites that a narrower member made earlier and nobody
  has used no longer redeem, and narrowing a full member voids its unused
  invites (LLL-629).
- A reference stays inside one team for every writer: an issue's labels,
  project and blockers, a doc's issues and a webhook's project. Moving a
  record to another team is refused while it would reference across teams.
  Older references remain; `scripts/audit_cross_team_refs.py` lists them
  (LLL-631).
- A team-scoped member can no longer read another team's label names or
  issue titles through a relation filter. Through a multi-valued relation, a
  back-relation or `@collection`, a filter needs an any-match operator
  (`labels.name ?~ 'x'`); a stored relation id may only be matched exactly;
  neither can be sorted on. A filter through favorites or saved views is
  refused for team-scoped and read-only members. This covers record lists
  and realtime subscriptions (LLL-634).
- Team keys can no longer carry quotes, `$( )`, spaces or control
  characters into URLs, filenames and shell-pasted bot prompts (LLL-628).
- A webhook's secret is write-only: the API, realtime and the CLI never
  return it. `lll webhook add` prints a generated secret once, or takes
  yours with `--secret`. Upgrading hides existing secrets but does not
  rotate them, so remove and add any webhook whose secret a guest could read
  (LLL-661).
- A webhook records its creator and delivers only while that member can read
  the webhook's team. Webhooks created before this change deliver while their
  team exists. Deliveries are not queued (LLL-661).
- A member's comment is authored by that member, and only its author may
  edit or delete it; a superuser still moderates.
  `lll issue comment edit/delete --force` works only with a superuser token.
- Comments the server writes (the forced-release record and the expiry note)
  are locked: no request may edit one, and no member may delete one
  (LLL-512). `author_kind` cannot be set by any request (LLL-654).
- A forced-release or expiry comment names a member only when everyone who
  sees the issue's team may see that member (LLL-633).
- An API delete of a claimed issue is refused for every caller (LLL-662).
- `--admin-password` and `--admin-email` are no longer copied into the
  process environment, where child processes inherited them (LLL-646).

### Fixed

- With no team configured, `label edit`, `label delete`, `project edit`,
  `project delete` and `project view` acted on the first team's record with
  that name, so `lll label delete bug` could delete another team's label.
  The list verbs' name filters (`issue list --label`, `--project`,
  `watch --label`, `issue next --exclude-label`) now match in every team
  (LLL-671).
- `issue list --ready`, `--blocked`, `issue next` and `watch --ready` use one
  readiness rule. A blocker that the reader cannot see counts as open, and
  `issue view` shows it as "a hidden issue" (LLL-672). Issues in archived
  teams are never ready (LLL-679).
- `issue list --ready` and `--blocked` read every page before filtering,
  instead of only the first 200 issues (LLL-673).
- `issue view` prints each blocker under its own team's key (LLL-674).
- `lll issue next` skips a claimed issue even when its assignee was moved or
  cleared (LLL-662).
- Live board updates no longer go stale after the board's realtime stream
  reconnects, and one slow refresh no longer holds up every viewer
  (LLL-666).
- The hourly claim-expiry sweep re-checks each claim inside its transaction,
  so a renewal that lands mid-sweep keeps the claim (LLL-663).
- A doc stored with no kind renders on the board instead of failing
  (LLL-635).
- The API port's `/.well-known/lll` always answers `service` and `version`,
  so a CLI pointed at the API port warns about version skew too (LLL-652).
- Login token renewal runs when `LLL_URL` names exactly the home config's
  url (LLL-653).
- `lll up` names the repo's `.lll.toml` token first when that is the one
  refused, instead of only `lll logout` (LLL-649).
- The expiry line under a bot token names `lll bot rotate bot-NAME`, not the
  superuser-only `lll token create` (LLL-625).
- `member set-password --old-password` with a revoked or expired token exits
  6 with the not-authenticated message (LLL-679).

## [0.8.0] - 2026-10-07

Scoped access is complete for teams: a single-use link invites a person to
chosen teams, the web board signs them in as themselves and shows only those
teams, they can add their own agents from the board, and they see only the
members they share a team with.

### Added

- `lll invite create --team KEY [--ro]` prints a single-use `/join/<code>`
  link that expires after 7 days. Opening it creates a person member with
  exactly the invite's teams and mode and signs the browser in. Only a
  read-write member can mint one, and never for more than it can see itself
  (LLL-544).
- The web board accepts a member's own token as its cookie. A scoped member
  sees only its teams in the rail, pages, search and live updates; another
  team answers like a missing one. A read-only member cannot write. Removing
  or narrowing a member closes its open live stream within seconds (LLL-545).
- "Add a bot" on the board creates `bot-NAME` owned by the signed-in member,
  with the member's teams and mode, and shows a copyable agent prompt once
  (LLL-546).
- `lll member --help` has a "Who sees whom" section.

### Changed

- A team-scoped member now sees only itself, members who share a team with
  it, and people with access to every team. Bots appear only when they share
  a team, and the only email it sees is its own. Anyone else prints as
  `hidden member` in the CLI and on the board. Full-access members see what
  they saw before (LLL-551).
- `lll bot` prints the token inside a paste-ready agent prompt. Use
  `lll bot bot-NAME --env` for only the two `export` lines, for example
  `lll bot bot-x --env > agent.env`. Scripts that parsed the old
  `LLL_TOKEN=` line must switch to `--env` (LLL-546).
- `lll member add bot-x` refuses before any server call and names
  `lll bot bot-x` (LLL-546).
- Board sign-in from a link is a confirm page and a POST with an origin check,
  so another site cannot sign your browser in to someone else's board
  (LLL-545).

### Known issues

- Comments the server writes on a forced release or claim expiry contain the
  holder's name, so a scoped member can read a hidden holder's name there
  (LLL-633).

## [0.7.0] - 2026-10-07

Members can be scoped to teams, one member can run a fleet of labelled agents,
and a `lll login` token now renews itself instead of dying after five days.
Several retired flag spellings are gone; see Removed before upgrading scripts.

### Added

- `lll upgrade` upgrades lll the way it was installed: a Homebrew install runs
  `brew upgrade lll`; a release download or a checkout build prints the
  command to run. lll never replaces its own binary. `--dry-run` prints only.
  The version-skew warning now points at it (LLL-608).
- The CLI warns when the server is newer than it, so a missing command reads
  as version skew rather than a typo (LLL-607).
- A `lll login` token is renewed and saved when a command runs in its last
  24 hours, so an agent session no longer stops mid-work five days after
  login. Tokens from `LLL_TOKEN` or `lll token create` are left alone
  (LLL-441).
- Members can be scoped to teams: `lll member invite NAME --email E --team KEY`
  gives a person one team, read-write or read-only, and a scoped board link.
  Existing members keep access to every team. Bots inherit their owner's
  scope (LLL-522, LLL-542, LLL-543).
- `--agent NAME` labels claims and comments, so one member can run a fleet of
  agents and still tell them apart (LLL-521).
- Comments and docs record an author kind (person or bot) and the bot's owner,
  shown in the CLI and on the board (LLL-610, LLL-618).
- `lll issue claim --renew` extends a claim you hold. Only the holder releases
  a claim; `--force` takes someone else's and comments on the issue
  (LLL-512, LLL-535).
- `lll issue next` takes `--project`, `--label` and exclusion filters, and
  `--json` returns the claimed card in one packet (LLL-611).
- The board: a Project filter, keyboard shortcuts (`?` for the sheet, `/` for
  search, `g` chords), and settings, search and create dialogs that fit a
  phone (LLL-523, LLL-531, LLL-532).
- Unknown flags name the nearest real flag, and `issue view` prints
  `Comments: none` (LLL-553).

### Changed

- `issue update --description-replace "old=new"` replaces exactly one match
  and composes with `--description-append`. The legacy old/new pair remains
  accepted for one release, hidden from help, with a deprecation hint (LLL-506).
- `finding view`/`finding read` and `doc link`/`doc unlink` are hidden
  aliases: they still run, but no longer appear in help, completions or docs.
  The documented spellings are `doc view SLUG` and
  `issue link/unlink KEY-123 SLUG`. `finding read` runs again after LLL-503
  retired it (LLL-505).
- Creation and deletion read `create` and `delete` on every noun. `new`, `add`
  and `remove` still run as aliases (LLL-504).
- `lll up` refuses a non-loopback bind when no `LLL_BOARD_TOKEN` is set.
  `lll up --bind` is unaffected because it sets one (LLL-450).
- `lll export` reads the team's comments once instead of once per issue
  (LLL-540).
- `lll watch` on a revoked token now fails loudly instead of reporting itself
  reconnected (LLL-617).
- `issue update --assignee none` no longer releases another member's claim
  without `--force` (LLL-516).
- The board label picker adds and removes single labels, so it no longer
  drops a label added concurrently from the CLI (LLL-519).
- The home config (`~/.config/lll/lll.toml`) is written to a temp file and
  renamed into place, so a concurrent reader never sees it empty; a symlinked
  config is written through its link (LLL-441).

### Removed

- Retired alternate spellings (LLL-503). Use the canonical form:
  `--assign` -> `--assignee`; `-m`/`--message` -> `-b`; `--query` ->
  `--search`; `--for` -> `--until`; `read` -> `view`; `lll up --local` ->
  `lll up --scratch`.

### Security

- Only a superuser can create claim records directly; members claim through
  `lll issue claim` (LLL-515).
- A bot's `owner` cannot be changed after creation. Before, any read-write
  member could make itself a bot's owner and rotate the bot's token (LLL-616).

## [0.6.1] - 2026-09-19

Local boards can now be disposable or shared with a small team without
inheriting a hosted connection or assembling credentials by hand.

### Added

- `lll up --scratch` (`--local`) creates an isolated throwaway board with fresh
  ports, data, and config. It ignores inherited `LLL_*` values, home config,
  and the caller's `.lll.toml`, and prints the temporary CLI connection
  (LLL-487).
- `lll up --bind LAN_OR_TAILSCALE_IP` starts a shareable board on that address,
  advertises a reachable board/login URL, and keeps random administrator and
  browser-gate secrets private across restarts. An inherited hosted URL or
  token cannot redirect this explicit local boot (LLL-497).
- `lll member passes --count 10` creates distinct human members and one-year
  API tokens, then writes a private `0600` handoff file with each person's
  credential and the shared board login link. Browser edits still use the
  board process identity (LLL-497).

## [0.6.0] - 2026-09-19

The CLI now uses one authenticated member identity, and retries of issue
creation can be made safe with a caller-supplied key.

### Removed

- The separate `me` / `LLL_ME` identity setting, its setter, and mismatch
  warnings. Old config keys are ignored; `whoami` reports the member in the
  token and its source (LLL-445). Scripts that set `me` should drop it.

### Added

- `lll issue create --idempotency-key KEY` reuses an issue when the same team,
  key and creation body are retried, and refuses a changed body with 409. A
  keyed create checks server support before writing; unkeyed creates keep their
  existing behavior (LLL-438).
- `lll issue list --since` catches up on recently changed issues, document
  lists can filter with `--kind`, and search accepts a one-command `--team`
  override (LLL-439, LLL-440, LLL-483).
- Label creation accepts `--color`; GitHub issue import can set a default
  emoji for imported issues (LLL-470, LLL-469).
- `lll up --admin-ui` explicitly exposes the local administration UI. The
  default board no longer serves that UI or prints administrator credentials
  in its startup banner (LLL-372).

### Changed

- A locally started board authenticates as a member and renews that member's
  identity after token revocation, including its realtime subscription.
  Supplied member tokens remain authoritative (LLL-445).
- Saved member-token config files are private to their owner, including
  existing files rewritten by the CLI (LLL-475).
- `issue view` fetches independent records concurrently while preserving
  output and errors. Member, team, project and label lists read every page
  instead of silently stopping after 200 records (LLL-436, LLL-476).
- `issue next` stays within its selected team; project and label moves check
  all referencing issues before proceeding (LLL-477, LLL-479).
- HTTP reads reject incomplete response bodies. A failed saved-view refresh
  retains the previous rail content instead of clearing it (LLL-478, LLL-480).
- The landing page downloads the latest published release, and its demo board
  screenshot shows the current interface (LLL-459, LLL-425).

## [0.5.0] - 2026-09-17

A Markdown mirror of the board, and quicker ways to reach what is on it.

### Added

- `lll export [DIR]` exports a team's issues, documents and attachment bytes
  as Markdown. `lll import dir DIR` imports that mirror into an empty team;
  `--replace` explicitly deletes the team's existing issues first. Comments
  export but do not import, preserving their original authorship (LLL-454).
- Cmd+K opens a command palette from any board page to jump to an issue,
  document, section or team (LLL-447).
- `software-factory` and `codebase-skills` ship as built-in skills: the map
  of the development workflow and the interview for adapting it to a repo.

### Changed

- Settings are grouped into six sections by the scope of the change (LLL-446).
- Claim expiry leaves a comment on the issue explaining the automatic release
  (LLL-452). Raw issue output uses absolute comment timestamps (LLL-453).
- Filter menus scroll, and dimensions with many options offer search
  (LLL-451, LLL-455).
- Issue view fetches eight requests instead of eleven (LLL-436).
- `lll up` can use its local superuser credentials when the configured member
  token belongs to another server. It opens the board's login URL, including
  on loopback (LLL-443, LLL-444).
- A configured `me` is advisory when a member token supplies the authenticated
  identity (LLL-445).

## [0.4.0] - 2026-09-17

Optimistic edits that hold at the server, and a first run that has something
on it.

### Added

- `If-Unmodified-Since` on `PATCH /api/collections/issues/records/{id}`: pass
  the `updated` stamp your read returned and the server answers 412 — without
  applying the write — when the record has changed since, naming the stamp to
  retry with. `lll issue update --if-unchanged-since` sends it, so an edit
  can no longer land on a record someone changed between the CLI's read and
  its write; the check used to run on the client, and the round trip was the
  race. The header applies to the `issues` collection; without it a PATCH
  behaves exactly as before (LLL-399).
- `lll up --demo`: a first run with something on it — a seeded board that
  teaches the tool and doubles as a rubric (LLL-433).
- The board's /search reaches docs: findings and decisions get result rows
  linking to their doc page, so the board answers "have we hit this before"
  the way the CLI does (LLL-398).
- A team can carry an emoji beside its key: `lll team set-emoji GLYPH` (or
  the settings field), shown in the rail next to the accent, so a multi-team
  board says which team you are reading at a glance (LLL-427).
- The gate verifies `lll api --schema` against the migrations: a reference
  that no longer matches what the server enforces fails CI naming the drifted
  lines — it had described a schema nobody has through two releases, with
  every gate green (LLL-435).
- `lll skill get merge-gate`: a skill for the half after the pull request —
  what to verify once CI is green, and how to land without eating anyone's
  state (#100).

### Changed

- `issue update --if-unchanged-since` cannot be combined with `--assignee`:
  assignment writes go through the claim route, which arbitrates with its own
  claim stamp, and a precondition that silently stopped guarding would be
  worse than none. Run them as two updates (LLL-399).

## [0.3.2] - 2026-09-16

What a team is on a server that has more than one, and what happens to a
hold when the agent that took it is gone.

### Breaking

- **Team keys are uppercase.** They were stored as typed, so `eng` and `ENG`
  were two teams the unique index was happy with and prose could not tell
  apart, while the derived issue key, the rail and the docs all assumed
  uppercase. Normalised on write in the server, so the raw API obeys it too,
  and on lookup, so `LLL_TEAM=eng` and `/t/eng/` resolve rather than fail. A
  migration uppercases existing rows; a key whose uppercase form is already
  taken is left alone rather than merged, because the two teams own separate
  issues (LLL-235).
- **A claim older than 24 hours releases itself.** The server sweeps hourly
  and frees holds that outlived the agent that took them, clearing the
  assignee exactly when a deliberate `issue release` would - only when it is
  still the holder. Nothing announces it; if you mean to hold an issue for
  longer than a day, say so on the issue (LLL-183).

### Added

- Documents have an address: `/t/KEY/doc/SLUG` renders a decision, finding,
  PRD or wiki page with its markdown, kind, slug, retrieval coordinates and
  linked issues, and answers `?raw` with the source. Decisions and findings
  were the one record kind reachable only from a terminal, which is where
  "why is this like this" is usually asked. An issue's related findings now
  link to it (LLL-405).
- `lll label move NAME --to KEY` and `lll project move NAME --to KEY`, with
  a team select on each settings row. The scope was write-once, so a label
  created in the wrong team could only be deleted and remade - losing every
  issue that referenced it. The move is refused while issues outside the
  destination still reference the record, and names them (LLL-100).
- Findings carry a confidence: a suspected or refuted finding says so
  wherever it renders (LLL-396).

### Changed

- `issue list --sort priority` leads with the most urgent work, and
  unprioritised issues sort last in either direction - absent is not a
  priority below low. It also fetched the wrong page before: the first
  `--limit` rows of PocketBase's numeric order, so on a board with more
  unprioritised issues than the limit the urgent ones were never read at
  all (LLL-382).
- The issues table, the projects list and settings answer for the team in
  the URL rather than the one the server booted with. On a multi-team server
  every other team's name, accent, labels and projects were uneditable on the
  web, and the rail moved the current-team marker under the reader (LLL-426).
- Moving one card reads one column instead of the whole team (LLL-428).

### Fixed

- Related findings and comments no longer draw on top of each other on the
  issue page (LLL-424).
- `mise run seed` and `mise run api-schema` isolate their config root, not
  just `HOME`: `XDG_CONFIG_HOME` outranks it, so on a machine exporting one
  they read the developer's own config and died against a throwaway database
  (LLL-423, LLL-430).
- `lll api --schema` describes the schema the server actually has: bot
  member fields and the webhooks collection had been missing since they
  landed (LLL-430).

## [0.3.1] - 2026-09-16

### Fixed

- `lll --version` reports lll's version. It ran `git describe` at startup
  and answered with whatever repository the caller stood in, so the 0.3.0
  binary said `lll 0.2.0` outside a checkout, and `lll 9.9.9` inside a
  project tagged `v9.9.9`. The version is a literal now. The gate asserts
  it matches `[project] version` in lisette.toml, and that the answer is
  the same inside the checkout and outside it.

## [0.3.0] - 2026-09-15

The release shaped by several agents working one board at once: a command
that says what to work on next, identities that are not people, events that
leave the process, and the operating instructions carried in the binary.

### Breaking

- **Repeated `--state` and `--label` mean the union.** `--state todo
  --state in-progress` returns both. It used to keep the last one silently
  and drop the rest. A flag repeated where repetition means nothing is now
  refused instead of ignored.
- **`me` no longer mints members.** A `me` naming nobody used to create
  that member on the spot, which is how a board fills with identities
  nobody chose. It is now an error that names the fix.
- **Deleting a member requires admin authority.** Migration
  `1789200000_member_delete_admin.js` sets `members.deleteRule = null`.
  Deletion is refused for ordinary tokens, and checked against assignments
  and comment authorship first.
- **Claims, releases and assignment edits are one server transaction.**
  Deploy the server before you distribute the client. An older server
  refuses these writes and names the upgrade. It does not fall back to an
  unsafe two-request write. The endpoints commit the claim and every
  accompanying issue field together, against an observed claim id.
- **`lll up` serves one address.** The separate `:8091` API service is
  retired. The board proxies `/api/` and `/_/` on its own port.

### Added

- `lll issue next` prints the one issue to work now: ready and unclaimed,
  then priority, then oldest, then most-unblocking. `--claim` takes it, so
  an agent starts work in one command. `lll watch --ready` streams the same
  agenda as it changes.
- `lll webhook add|list|remove`: the server POSTs issue events to your
  URLs, with bounded retries and backoff for deliveries that fail.
- `lll api METHOD PATH`: authenticated passthrough to the board's
  PocketBase API. `--schema` prints the collection and field reference. It
  reaches what the CLI does not wrap, without the admin UI.
- `lll bot NAME`: an agent identity in one command, member and token,
  printed once. A bot member cannot log in, is owned by a person, is badged
  on the board, and is rotatable.
- `lll import github OWNER/REPO` brings a GitHub backlog in through `gh`:
  title, body, labels and state, each issue carrying its `gh#N` ref.
  Re-importing skips what it already brought.
- `lll skill list` and `lll skill get NAME`. The agent operating
  instructions ship inside the binary. An agent working from another repo
  reads them without this checkout.
- Attachments: `issue attach KEY FILE`, `issue unattach`, `issue cat`, and
  upload from the board. Files are protected, appended rather than
  replaced, and refused to anonymous readers.
- Surgical description edits: `issue update --description-replace-old/-new`
  and `--description-append`. `--if-unchanged-since STAMP` refuses a write
  when someone edited the issue first.
- Homebrew distribution: `brew install escherize/lll/lll`. The release
  workflow renders the tap formula and pushes it.
- Provenance: an issue records its creator, and the host, path, branch and
  commit it was created from. Both show on the board and in exports.
- `lll issue pr` records `gh#N` on the issue once `gh` confirms the pull
  request, and adopts the existing one when the branch already has it.
- Smaller additions:
  - `doc list --search`
  - `doc link` and `doc unlink`
  - `finding list --limit`, and a positional finding slug
  - `-l` for `--label`
  - `issue list --page N`, and sorting by title
- `lll login --url` discovers and persists the board's advertised endpoint
  through `/.well-known/lll`. An older server falls back to manual
  configuration.
- `LLL_CONFIG_HOME` chooses the config root, for harnesses that cannot set
  `HOME`.
- The board shows live claims, and can claim and release.
- Docs have an address. `/t/TEAM/doc/SLUG` renders a decision, finding, PRD
  or wiki page through the renderer that issue descriptions use, with the
  properties `doc view` prints beside it. A decision can now be linked to
  from an issue or a review. Read-only for now.

### Changed

- The board renders every issue in the team. Past roughly 200 it used to
  truncate silently. Pagination, ordering and live updates now hold across
  a full board.
- The saved column view rides a cookie the server reads on first paint, so
  the board no longer shows the wrong columns before correcting itself. The
  webfont is cached rather than refetched, for the same reason.
- The 401 board gate takes the token in a field, instead of only explaining
  where the token lives.
- Issue table columns are measured in grapheme display cells, so emoji and
  wide characters line up.
- Errors say what to do. Rejected edits restore the authoritative values,
  board write failures name themselves instead of vanishing, and creation
  errors appear inside the dialog that raised them.
- `cmd+enter` sends a comment, and a successful send clears the box.
- The e2e suites run from outside the checkout. A gate no longer writes to
  the tree another agent is reading, including the tracked `.lll.toml`.

### Fixed

- **An issue description could kill the board.** The hover preview capped
  on byte length and sliced on rune indices. A description of about 100
  accented characters, or 60 emoji, panicked a goroutine outside any HTTP
  handler, and the server process died.
- **`watch --json` panicked on any multi-byte record.** One emoji in the
  payload ended the stream, for the same reason: byte length fed to a rune
  index.
- Related findings and comments no longer draw on top of each other on the
  issue page. Both claimed one named grid area, so a single cell held two
  sections. The markup was correct; only the geometry was wrong.
- The last hidden column can be shown again. Unhiding it no longer restores
  the hide from the saved view.
- An expired boot token is re-minted, as a rejected one already was.
- `mise run scratch` and `mise run seed` read their own isolated config.
  Moving `HOME` stopped being enough once `LLL_CONFIG_HOME` and
  `XDG_CONFIG_HOME` outranked it. On a machine that exports the XDG one,
  both read the developer's real token.
- `issue list --sort priority` leads with urgent and leaves the
  unprioritised last. PocketBase sorts on the stored number, where `none`
  is 0, so the ascending fetch led with untriaged issues and buried the
  urgent ones. The order also decided which page you got: urgent work past
  `--limit` left the list entirely.
- `issue update --project ""` clears the project, `--` ends options in
  every verb, and search results supersede stale in-flight queries.

### Removed

- The `:8091` API service, the retired generated-typedef patch script, and
  the `private-sync` skill.

## [0.2.0] - 2026-09-08

The release shaped by running lll against thirty agents at a time, ten
tasks over, and fixing what they tripped on; then by moving the project's
own tracker onto lll.

### Breaking

- **Identity comes from the token.** The author of every write is the
  member the token names; a `me` that names someone else is refused with
  both names. A superuser token names nobody, so `me` attributes there as
  before. Fleets mint one token per member (`lll token create NAME`).
- **Anonymous record requests get a 401.** PocketBase applied rules as
  filters, so a request with no token read as an empty board. Rules are
  unchanged; the refusal comes before the lookup and leaks nothing.
- **`issue start` sets the state and nothing else.** The git branch switch
  and the work-site stamp are behind `--branch`. It used to switch whatever
  checkout it was run from.
- **A claim owns the assignee.** `issue update --assignee NAME` on an issue
  someone else holds is refused naming the holder; `--assignee none`
  releases the claim as well. Claiming what you already hold succeeds.
- **The silent re-mint is the board's alone.** A CLI holding the admin pair
  no longer upgrades a dead member token to the superuser under the covers;
  it gets the honest refusal.

### Added

- `lll search TEXT`: full-text search over issues, comments and docs, ranked
  (BM25 with a title weight, phrase and all-terms bonuses, a key pins its
  record), grouped by what you would open, each hit with the matching line
  and its neighbours under the source it came from. A local corpus cache
  under `~/.cache/lll/` with delta sync keeps warm queries under a second;
  `--refresh` refills. The board's `/search` runs the same engine.
- Dependencies: `issue block KEY BLOCKER`, `issue unblock`, "Blocked by" and
  "Blocks" in `issue view`, `issue list --ready` (open, every blocker done)
  and `--blocked`. Self-blocks and cycles are refused.
- `issue watch KEY --until TEXT` blocks until a comment containing TEXT
  arrives, at once if it is already there; `--timeout N` gives up.
- Comments are numbered; `issue comment edit KEY N -b` and `issue comment
  delete KEY N` change your own, `--force` anyone's.
- `issue update --assignee none` clears an assignee.
- `finding view SLUG`, `finding read`, `finding new`, `finding list --search`
  and `-p PATH`; `doc read`, `doc show`, `doc create`; `issue new`.
- `--help` on every verb, and it never runs the verb.
- Every verb dispatches through one command table per noun; help,
  completions and parsing come from the same declaration.
- A flag takes any number of aliases. Added across the fleet runs: `read`
  and `show` for `view`, `--assign`, `-t`/`--title` and `-d` both ways,
  `--body`/`-m`/`--message`, `--query`, `--path`.
- Bare arguments: `issue create "title"`, `member add name`,
  `issue comment KEY "body"`.
- `lll token create --duration`; an expired token is named as expired from
  its own payload, with the re-mint.
- `whoami` works for agent tokens and names a `me` mismatch.
- The board proxies `/api/` and `/_/` on its own port: one address.
- A landing page at `docs/`; a DX review harness; `scripts/import_sidecar.py`.

### Changed

- Error messages name the fix: an unknown flag prints the verb's flag
  table; a plural noun (`lll issues list`) names the singular with the verb
  kept; a flat verb (`lll comment`) names its noun; a sub-verb where the ID
  goes (`comment add KEY`) is told the ID comes first; `--project TEAM` is
  told the team scopes the command; guessed verbs (`assign`, `move`,
  `edit`, `find`) are pointed at the verb.
- Writes say what they did: `Commented on KEY as NAME`, `Updated KEY:
  state=todo, priority=3`, `Claimed KEY for NAME (already yours since …)`.
- The unknown-team error names the file or env var the key came from.
- `issue view` caps the area-matched related findings at five, linked ones
  first and always shown; `--raw` keeps the whole list.
- The board heals its own stale token instead of announcing its team is
  missing.
- The gate never deletes the tracked `.lll.toml`.

### Removed

- The `.private` sidecar tracker. The project's tasks, findings and
  decisions live on its own lll board; the sidecar is archived read-only.

## [0.1.0] - 2026-09-03

First release: issues, teams, members, projects, labels, docs, findings,
claims, the web board over embedded PocketBase, `lll up`, realtime
`watch`, Fly deployment.

[0.6.0]: https://github.com/escherize/lll/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/escherize/lll/compare/v0.4.0...v0.5.0
[0.2.0]: https://github.com/escherize/lll/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/escherize/lll/releases/tag/v0.1.0
