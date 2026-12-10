---
name: lll-repo
description: This checkout's specifics, layered over the generic skills that ship in the lll binary (software-factory, lll, backlog-loop, verify-gate, merge-gate, codebase-skills). Names the team (LLL on the hosted board), the gate (mise run gate), scratch and dev boards, the archived .private sidecar, and indexes this repo's own skills for stages 2-4. Use whenever working in the lll repository itself, alongside any of the shipped skills. Triggers on "this repo", "the gate", "mise run", "scratch board", "team LLL", "archive", ".private".
---

# lll's own repo: the overlay on the shipped skills

The skills in `software-factory`, `lll`, `backlog-loop`, `verify-gate`,
`merge-gate` and `codebase-skills` ship inside the binary (`lll skill get NAME`), so they say
"your team" and "your project's gate". This page fills those blanks for THIS
repository. It does not ship: `scripts/sync_skills.py` mirrors only the
portable skills into `skills/`, and `skills/skills_test.go` fails if a
shipped body mentions this repo's team, gate or tickets.

Where this page and a shipped skill disagree about this repo, this page wins.

## The team and the board

This repo's work is tracked in team `LLL` on the hosted instance named in
`.lll.toml`. `lll issue list` from the checkout is the real work list. A seeded
demo board (`mise run seed`) is the fixture for exercising the tool; it is a
different url and team. Keep scratch and demo records off the hosted board.

`lll` in the checkout is the installed release; the dev build is not on PATH.
Run the dev build with `mise run lll -- ARGS` (after `mise run build`) and
aim it at a scratch board, never at the hosted one (LLL-940).

The sidecar notes repo that used to hold the backlog, findings and decisions
was imported into the board and archived; its url is in `.private-remote`,
read-only. If a local `.private` is retained, run `mise run archive-protect`
once to remove write permissions; the gate verifies protection. This changes
permissions, not historical contents. See `docs/archive-history.md`. Fresh
checkouts need not clone an archive. Do not write new tasks there.

Projects name outcomes, not parallel waves. The policy and the historical
backfill are `lll doc view projects-name-outcomes-not-waves` and
`lll doc view historical-wave-project-audit`. Agents sharing one member token
share its claims: finding `shared-member-claims-do-not-isolate-sessions`.

## Roles: worker and orchestrator

The shipped skills describe one agent that does everything from claim to
close. In this repo the work is split between two roles, and the rules below
replace the shipped ones where they differ. The orchestrator's authority is in
the board doc `orchestrator` (`lll doc view orchestrator --team LLL`), set by
the owner on 2026-12-06.

| Step | Worker (one issue, its own bot) | Orchestrator (hq) |
| --- | --- | --- |
| Isolate | Takes a worktree before the first edit, always. | Writes no code. |
| Claim | Claims before any work on the issue, reproduction included. If the orchestrator already claimed it for this bot and label, verifies that hold instead. | May claim for a worker. |
| Merge | Never. Stops at a pushed branch and an open PR. | Merges when CI is green, the PR is mergeable, and a separate reviewer approved the current head. |
| Close | Never. Comments the PR link and evidence on the issue. | Closes the issue once the change is on main. |
| Outcome label | Never. | Set at close from the reviewer's verdict: `outcome:clean`, `outcome:changed` or `outcome:blocked`. |

An agent working in this repo without an orchestrator holds both roles, and
the shipped skills apply as written.

## The gate and verification: two commands

```sh
mise run gate                                         # build + unit tests + full e2e
mise run verify -- target/verify/LLL-123/verify.py   # your check against a scratch board
```

The gate records its own result (LLL-943). It writes its output to
`target/gate.log` and prints `GATE_EXIT=<n>` as the last line, on stdout and
in the log, then exits n. Read the result with `tail -1 target/gate.log`; do
not wrap the gate to capture its exit. When the gate fails, mise prints one
more line on stderr after it, `[gate] ERROR task failed`.

Run both as they are, from your own shell. Do not prefix them with
`env -u LLL_*`, a PATH edit or PLAYWRIGHT_* variables; the tasks handle each
(LLL-909):

- **Your identity does not leak in.** Every task that boots lll starts with
  `. scripts/task_env.sh`, which clears every inherited `LLL_*` (an agent's
  LLL_TOKEN, LLL_AGENT, LLL_CONFIG_HOME) and XDG_CONFIG_HOME.
- **The toolchain is mise's.** `mise install` provisions lis, go, jq, node and
  playwright-cli from `mise.toml`. `~/.cargo/bin` is not needed. The tasks
  source `scripts/tool_pins.sh` (LLL-918), which puts the pinned lis, go, node
  and playwright-cli ahead of any global copy on PATH and prints one line,
  `tools: playwright-cli 0.1.22, lis 0.13.2, ...`. A task that cannot get a
  pinned version stops with an error naming the pin and the version it found;
  run `mise install` or remove the shadowing copy. Plain `mise exec` does not
  do this: node's global npm bin can still shadow the playwright-cli pin there.
- **No Google Chrome is fine.** When Chrome is absent and PLAYWRIGHT_MCP_CONFIG
  is unset, `task_env.sh` selects `scripts/browser-ci.json` (bundled Chromium)
  and prints one line saying so. If playwright-cli reports a missing browser,
  run the install command it names (`playwright-cli install-browser chromium`).
  CI sets both variables itself in `.github/actions/setup-browser`.

- **A full disk stops the gate at the start.** `build` and `test` depend on
  `disk-check` (`scripts/disk_preflight.py`, LLL-920). It checks the volume
  holding the Go build cache (`go env GOCACHE`) and the checkout, and below
  10 GB free it stops before anything compiles, printing the free space, the
  threshold and what to do. Parallel worktree gates share one Go cache: on
  2026-12-07 seven of them grew it to 22 GB and a gate died halfway with "no
  space left on device". `GATE_MIN_FREE_GB` sets the threshold (`0` turns it
  off); `GATE_FREE_GB` simulates the free space for tests. The check deletes
  nothing. To free space, run `mise run go-cache-trim`: it deletes only cache
  entries unused for 2 hours or more, so it is safe while other gates run.
  Never run `go clean -cache` while another worktree is building. On macOS,
  space freed under a Time Machine local snapshot stays in use until the
  snapshot goes: `tmutil listlocalsnapshots /`.

`mise run verify` is described in `lll-verify`: it boots a scratch board,
runs your script against it, stops it, deletes its own temp directory and
prints the evidence paths.

`mise run test` is the unit half. The gate does not run `mise run seed`,
`mise run scratch` or the release workflow; that is how seed was broken for
five days under a green gate.

## Stages 2 to 4 here: this repo's skill index

The shipped `software-factory` map leaves stages 2 and 3 to the repo and sends
agents to the repo's own list. This is that list; nothing outside it exists
here, and none of it ships. In this repo:

- **2 isolate**: `parallel-work` - worktrees, the shared git state a worktree
  does not isolate, ports and servers in parallel, getting the branch out.
- **3 build**: load only when the work touches the area.
  - `lisette-interop` - Lisette and Go crossing: text offsets, partial I/O,
    package-level state (there is none; the compiler rejects it), embedded
    resources.
  - `datastar-fragments` - the live board: SSE routing, fragment ownership,
    drafts a broadcast must not clear.
  - `pocketbase` - anything under `pb/` or `gopb/`: migrations, collection
    rules (empty string means PUBLIC), realtime, auth.
- **4 verify**: `verify-gate` (shipped) is the method; `lll-verify` is this
  repo's tooling for it - an isolated board, `mise run doctor` before you
  trust it, the browser drivers and feature map, where evidence lives.

## Running a board by hand

For verification use `mise run verify`; it does everything below and cleans
up. To look at a board interactively, `mise run scratch` boots one on free
ports with a fresh database, home and config, and prints the board login URL
and administrator credentials once (`admin@local.invalid` / a generated
password). A hosted login token does not authenticate against it. It keeps its
temp directory after shutdown and prints the `rm -rf` for it.

`mise run dev` is the OTHER thing: it builds, then hardcodes port 8100 and
`pb/pb_data`, so it is the shared local board and two of them collide. Board at
:8100; the administration UI on the board's `/_/` path is disabled by default
and requires `lll up --admin-ui`. The separate API listener at :8090 keeps its
own administration routes.

Never `pkill -f "bin/lll up"` - the pattern matches every worktree's identical
binary path and kills every sibling agent's server. Kill only PIDs you started.

## Editing the shipped skills

`.claude/skills/<name>/SKILL.md` is the editable source for the shipped
skills, the list `PORTABLE` in `scripts/sync_skills.py`; `skills/` is a
committed mirror. After editing one, run `python3 scripts/sync_skills.py`.
The two `recipe-*` skills are also docs pages: the same run writes each one,
without its frontmatter, to `docs/<name>.md`. Edit the skill, never the page.
Keep shipped skills generic: no team key, no `mise run`, no ticket keys, no
relative links, and no names of skills that do not ship. Anything specific to this repo goes on this page. The gate holds
this: `sync_skills.py` refuses a relative link or any repo-only skill name,
bare or backticked, and `--check` fails when a mirrored copy or a recipe page
differs from its source.

## Changelog entries go in changelog.d/

A change people would notice adds `changelog.d/<KEY>.md`: front matter
`section: Added|Changed|Deprecated|Removed|Fixed|Security`, then `- ` list
items ending in the issue key. The format is in `changelog.d/README.md`. Never
add lines under `[Unreleased]` in `CHANGELOG.md`; that section stays empty and
`python3 scripts/changelog.py check`, run by `mise run test` and so by the
gate, fails when it is not. Two PRs that each add an entry file merge in either
order without conflict (LLL-919). At release, `scripts/changelog.py assemble`
writes the files into `CHANGELOG.md` and deletes them.

## Publishing this repo's CLI

Use [the release checklist](../../../docs/release-checklist.md) for releases,
not the merge gate alone. `mise run release-check CUT=<sha>` checks a precise
main commit, hosted reads, scoped access and both version-skew directions.
The server deploys on main; CLI assets and Homebrew publish on a version tag.

Rehearse the published baseline and candidate with
`scripts/rehearse_upgrade.py`; retain the JSON receipt with exact hashes on
the release issue. The isolated rehearsal covers protocol/migration/restore,
not the real-agent DX requirement. Run five fresh workers across touched cases
for a release using [the fleet procedure](../../../docs/agent-dx-fleet/how-to-run.md).
Read every report against controller audits and REST ground truth.

Update `lisette.toml` and `src/buildinfo/version.lis` together. Finalize the
changelog after the requested work with
`python3 scripts/changelog.py assemble <version>`, regenerate shipped skills with
`python3 scripts/sync_skills.py`, and verify the final main commit before
pushing its tag. Verify downloaded assets outside any checkout and the actual
Homebrew executable after publication. Installation verification is part of
finishing the release, not a follow-up suggestion.
