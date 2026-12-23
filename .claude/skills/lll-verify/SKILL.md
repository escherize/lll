---
name: lll-verify
description: Stage 4 in the lll repo - the commands that prove a change works against a running board here - mise run verify (scratch board, doctor, run, cleanup in one command), the browser drivers and feature map, target/verify/<issue-key>/ for evidence. The method is the shipped verify-gate skill; this page fills in lll's tools. Use in this checkout after the code compiles and before you open a PR, whenever an issue describes user-visible behavior on the board. Triggers on "drive the board", "mise run verify", "scratch board", "doctor", "browser driver", "e2e_web", "target/verify".
---

# Verify in the lll repo

The method (the gate is not proof, reproduce under the issue's conditions,
evidence a reviewer can re-run) is `verify-gate`, which ships: `lll skill get
verify-gate`. This page is lll's own tooling for each step. `mise run gate`
says you broke nothing. It does not say you fixed anything.

Two commands, run as they are from your own shell (no `env -u`, PATH or
PLAYWRIGHT_* prefix; `lll-repo` says why none is needed):

```sh
mise run gate        # ends target/gate.log with GATE_EXIT=<n>; see lll-repo
mise run verify -- target/verify/LLL-123/verify.py
```

`mise run verify -- SCRIPT [ARGS...]` does every step of a verification run:

```
  Launch    lll up --scratch on free ports, temp dir   scratch.log
  Doctor    is it worth driving? red stops the run     doctor.log
  Drive     SCRIPT, against that board only            run.log, ends VERIFY_EXIT=N
  Cleanup   stops the board it started, deletes only its own lll-scratch-* dir
  Evidence  prints every file under the evidence dir; exits with SCRIPT's status
```

The evidence directory is the script's own directory when it is under
`target/verify/`, so put the script at `target/verify/<issue-key>/`.
`.py` runs with python3, `.sh` with bash, `.js` with node.

**The drive** is your script. The driver already did the isolation:

- It runs in the scratch directory, outside any checkout, so no repo
  `.lll.toml` applies.
- Every inherited `LLL_*` and XDG_CONFIG_HOME is gone, and LLL_CONFIG_HOME
  names the scratch config. Plain `lll issue create ...` runs this checkout's
  build (the driver puts it first on PATH) and writes to the scratch board as
  its member, never to the hosted one. Outside the driver, plain `lll` is the
  installed release (LLL-940).
- `SCRATCH_API`, `SCRATCH_WEB`, `SCRATCH_LOGIN_URL` (with the board token),
  `SCRATCH_BOARD_TOKEN`, `SCRATCH_TEAM`, `SCRATCH_ADMIN_EMAIL`,
  `SCRATCH_ADMIN_PASSWORD` and `SCRATCH_DIR` describe the board.
- `VERIFY_EVIDENCE` is the evidence directory (absolute); write screenshots and
  captured output there. `REPO_ROOT` is the checkout, for
  `$REPO_ROOT/scripts/browser_*.js`.
- playwright-cli is on PATH and pointed at a browser that exists.

Exit non-zero when the issue's path fails. Never kill a server or delete a temp
directory from the script; the driver owns both.

```sh
#!/usr/bin/env bash
# target/verify/LLL-123/verify.sh
set -euo pipefail
lll issue create "repro" -b - <<'EOF' | tee "$VERIFY_EVIDENCE/create.txt"
the issue's own steps
EOF
lll issue list | grep -q repro
```

## Doctor

The driver runs it before your script. It is read-only and answers one
question: is this instance worth driving? Green means the binary is the one
you just built, the port is answering and owned by us, the board token
authenticates and playwright-cli is present. Red stops the run before your
script, because a run driven against a wedged or stale instance produces
evidence about the wrong thing, and that is worse than no evidence.

**The failure doctor cannot see is a wedged UI on a healthy process.** The
process is up, the port answers, the token works, and the page is stuck in a
state no assertion expects. When a drive fails and doctor is green, run
`mise run verify` again rather than retrying inside the same script.

## Which driver proves what

Prefer a driver that already exists. [features/](features/README.md) maps each
user-facing feature to the script that proves it.

The whole web suite is part of the gate (`mise run e2e-web` runs it alone).
The browser sections fail when `playwright-cli` is missing (LLL-945).
`LLL_SKIP_BROWSER=1` skips them deliberately and prints `SKIPPED:` for each
one; `mise run gate` refuses to run with it set, so a skipped run is never a
green gate. `--require-browser` checks for `playwright-cli` before the suite
starts.

Individual drivers are Playwright page functions under `scripts/browser_*.js`,
run through `scripts/browser_session.py`, which owns the session and redacts
tokens out of failures. Drive stable handles - the `#claim-form`, `.card-claim`
and `[name=title]` selectors the drivers already use - never coordinates or
tab order.

**Check a visual change on `/_design`.** A scratch board serves this page at
`$SCRATCH_WEB/_design` (signed in; a normal board answers 404). It renders the
real board, issue page, row, message, empty and error templates with stress
data: long names, unbroken strings and twelve labels. Take a screenshot of it
before and after a change to `theme.css` or a template, at 1280 and 390 px
wide, and compare. It loads no Datastar, so it shows layout, not behaviour;
drive the real page for that. The data is in `src/serve/design.lis`: when you
add a component or a state, add its specimen there.

**When no driver covers your path:** write the steps into your verify script
(playwright-cli calls against `$SCRATCH_LOGIN_URL`, or CLI calls) and say so in
the evidence, or add a driver if the path is one this repo will
verify again. A new driver is stage 3 work with its own issue; do not smuggle
one into an unrelated change.

## Evidence

Write it to `target/verify/<issue-key>/`. That path is inside the build output,
so it is already ignored by git, and it is per-issue, so two agents verifying
different issues do not overwrite each other. It is the only place under
`target/` you write by hand; AGENTS.md names it as the exception to its
`target/` rule.

What a proof needs:

- **The real user path, not an internal setter.** A CLI write that produces the
  right row does not prove the board renders it.
- **The action and the resulting state**, not just the final screen.
- **The side effect alongside what is visible** - the row in PB, the SSE frame,
  the file written.
- **The command and its exit code.** `run.log` ends with `VERIFY_EXIT=N` and
  the driver prints it last, so a reviewer re-runs the same
  `mise run verify -- target/verify/<issue-key>/...` rather than trusting your
  word.

**Read the exit code you actually care about.** A pipeline's status is its LAST
command, so `mise run verify -- ... | tail` reports `tail`. Read
`VERIFY_EXIT=` from `run.log` or the driver's last line.

## Cleanup

The driver stops the board it started, by its own process group, and deletes
only the `lll-scratch-*` directory that board's banner named. It does this on
success, failure and interrupt. You run no `kill` and no `rm -rf`. **Never
`pkill -f "bin/lll up"`** - the pattern matches every worktree's identical
binary path and kills every sibling agent's server.

**Cleanup never eats the evidence.** `target/verify/<issue-key>/` is outside the
scratch directory and survives teardown; the driver lists it after cleanup.
Confirm the files you cite are in that list before you claim the proof exists.

## What this skill is not

It does not decide whether the change is worth making, and it does not merge.
A green drive plus captured evidence hands to [merge-gate](../merge-gate/SKILL.md).

If a drive proves the issue's path still fails, the change is not done - say so
on the issue with the evidence, and do not close it. Closing "when verified"
lost to closing "when it is on main" once already; a proof that was never run
loses to both.
