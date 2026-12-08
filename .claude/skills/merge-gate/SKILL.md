---
name: merge-gate
description: Land work that is already in a pull request - merge it, confirm it reached the artifact people actually install, close the issue honestly, and know when to stop merging. Covers the merge mechanics that bite, the exit codes that lie, release ordering, and why a green check is evidence about CI's vantage point rather than about your change. Use after a PR is open and green, when asked to "merge it", "merge when CI passes", "ship it", "cut a release", or "close it out". Triggers on "merge", "land it", "ship", "release", "tag", "deploy", "close the issue", "green".
---

# The half after the pull request

> One stage of the loop in `lll skill get software-factory`, which maps all
> six and says what hands to what.

Every other stage ends at "open the PR". That is the wrong place to stop.

The stage that decides whether a pile of agents is a software factory or a pull
request generator is the merge gate, and it is the stage nobody writes down.
Published numbers from teams running this at scale put fully autonomous PRs at
a **55.1% merge rate** against **86.2%** for PRs that took a human commit
(dotnet/runtime, via Firecrawl's factory writeup, 2026). Opening PRs is not the
achievement. Landing them is.

This skill is the procedure. It is short on theory because every line of it was
paid for.

## Before you merge

**Read the check rollup, not the vibe.** A PR is mergeable when CI is green AND
`mergeable` says so:

```sh
gh pr view N --json statusCheckRollup,mergeable,mergeStateStatus
```

`mergeable` comes back `UNKNOWN` on the first read while GitHub computes the
merge commit. That is not a conflict. Read it again before concluding anything.

**A red check is not automatically your fault, and not automatically a flake.**
Classify it: use a CI-triage skill if your harness has one, or the short
version - find which STEP failed. A failure asserting something your diff
could not have caused is a strong infrastructure signal. A failure naming your
own change is not. Never rerun a real failure hoping it passes.

Two failures from one session, to calibrate:

- A PR changing one expression in a JSON printer failed with `label 'docs' was
  not created`. The diff could not touch labels. It was a transient read whose
  assertion piped a command into grep without checking the command succeeded.
- A PR failed on a claim-refusal assertion that checked for the literal string
  of the author's own username. CI runs as `runner`. The feature worked; the
  test was machine-specific.

The first is infrastructure. The second is yours. They look identical in the
summary line.

## Updating PR metadata

Use a body file or a structured API argument for exact Markdown. Re-read the
saved title and body before treating the update as complete. Diagnose an API
or CLI error before choosing a fallback; a metadata workaround does not waive
permissions, merge checks or the repository's workflow.

## Merging

Merge only if your project gives you that authority. Many give it to one
orchestrator or a person; a worker without it stops at the open PR and says
so on the issue. Your repository's instructions name who merges.

```sh
gh pr merge N --merge
```

**Do not pass `--delete-branch` from a worktree.** `gh` tries to check out the
default branch locally to clean up, and fails when another worktree holds it:

```
failed to run git: fatal: 'main' is already used by worktree at '/path/to/repo'
```

The merge **already happened server-side**. Reading that error as a merge
failure and retrying is how a PR gets merged twice or abandoned half-landed.
Confirm, then delete the branch separately:

```sh
gh pr view N --json state,mergeCommit     # confirm first
git push origin --delete <branch>
```

**Merge oldest first** when several are open, and re-read `mergeable` between
merges. Each merge moves the target, and a PR that was CLEAN five minutes ago
may now conflict.

## The exit code you are reading is probably not the one you want

This is the most repeated mistake in agent-driven development, and it produces
confidently wrong "it passed" claims.

**A pipeline's status is its LAST command.**

With `GATE` standing for your project's gate (the command that must pass):

```sh
GATE | tail -5 ; echo "exit=$?"     # WRONG: that is tail's status
```

Append the marker inside the same command and grep for it:

```sh
GATE > gate.log 2>&1; echo "GATE_EXIT=$?" >> gate.log
grep GATE_EXIT gate.log
```

**`gh run watch --exit-status` exits non-zero when it attaches to a run that has
already finished.** That is not a failed run. Always confirm the conclusion
directly:

```sh
gh run view <id> --json status,conclusion
```

**A task runner refusing to start also exits non-zero.** A runner that does
not trust the config file, or cannot find the task, looks like a test failure
from a distance. Read the log, not the number.

## After it lands, before you believe it

**A green check is evidence about CI's vantage point. It is not evidence about
the thing people install.**

The canonical failure: a release workflow asserts `tool --version` equals the
tag, and runs it **inside the tag checkout**. If the binary reads its version
from `git describe` at run time, that is the one directory where it gives the
right answer. Every check is green; downloaded, the binary reports the previous
version, or the version of whatever repository it runs in.

So: **download the artifact and run it.**

```sh
curl -sL -o /tmp/tool https://github.com/OWNER/REPO/releases/download/vX/asset
chmod +x /tmp/tool && (cd / && /tmp/tool --version)
```

Run it from a directory that is NOT the checkout. Half the class of bugs this
catches only appear outside it.

The same rule scales down. After merging to main, watch main's own gate, because
that is usually what gates the deploy, and it is the first run that sees your
change combined with everyone else's.

## Changelog entries that do not conflict

A shared "Unreleased" section in one changelog file is the merge conflict that
recurs most: every PR appends to the same few lines, so the second of any two
green PRs conflicts there and goes back for a mechanical merge and a new
review. A `merge=union` attribute does not fix it, because the hosting
service's merge button ignores custom merge drivers, and union can file an
entry under the wrong heading.

Keep one file per entry instead, named after the issue, in the folder the
repository's contributing notes or release checklist name, and let the release
step assemble them. Two PRs that each add their own file never touch the same
lines. When a PR edits the shared section directly, move the entry into a file
before merging rather than resolving the conflict by hand.

## Release ordering, when there is a release

A merge, a deployment and a release are different milestones. Main may deploy
a server while the published CLI still lacks its flags. Report which artifact
actually contains the change; a successful main run does not publish a CLI.

When publication is authorized, complete the release through installation
verification. Use the repository's release checklist: declare the feature cut,
finish its compatibility and real-agent checks, merge version and changelog
changes, then name the exact final tag commit. Later unrelated merges belong
to the next release; do not keep moving the cut to clear the backlog.

Use explicit baseline and candidate binaries for upgrade checks, retaining
versions, hashes and actual tested pairs. Test old/new clients and servers,
safe refusal of unsupported features before writes, and a stopped pre-upgrade
backup restored with its matching old binary. A version warning is not a
compatibility test, and migration success does not prove downgrade safety.

After publishing, download outside the checkout, verify version and behavior,
then exercise the package manager users install through. Check the actual
installed executable and path: another binary earlier on PATH can mask a
successful package upgrade. Keep release and installation evidence on the
release issue; close only when the requested distribution checks pass.


Order is load-bearing and each constraint below was discovered by violating it:

1. **The version bump lands before the tag.** If the release workflow asserts
   that the tag matches a manifest (`package.json`, `Cargo.toml`, `pyproject.toml`),
   a tag pushed against the old version fails immediately.
2. **The changelog is written last.** PRs keep landing while you write it. Four
   landed between the entry and the tag in one session; the entry had to be
   amended before the tag to stay true. If the repository keeps unreleased
   entries as one file per change, the release step assembles those files into
   the version's section and deletes them; an entry file that merges after the
   assemble belongs to the next release.
3. **Declare a cut line and say so out loud.** Without one the loop does not
   terminate, because agents keep opening PRs. Anything merging after the line
   belongs to the next version.
4. **Anything advertising the release lands after the tag.** A landing page
   whose download links point at a release that does not exist yet is worse than
   a stale one: every install link 404s.
5. **Never rewrite a published tag to fix a bad release.** Ship the next patch.
   The tag, the assets, and any package formula are already out; re-pointing
   them breaks whoever fetched first.

## Closing honestly

**Close an issue when the work is on main, not when the PR opens.** A board that
says done while main does not have the change is worse than a board that says
nothing.

While the PR is open the issue is genuinely in progress. When it lands:

```sh
lll issue close KEY-123        # also releases your claim, or the board reads as busy
```

Record the evidence you actually ran before closing - the before and after, each
as `lll issue evidence KEY-123 --command "CMD" --exit-code N` - and comment with
the number that matters. "Fixed" with no evidence is the thing this whole
workflow exists to prevent.

**Generated artifacts move with their source.** A migration that adds a field
and a generated schema reference that does not document it will be caught by
whatever check exists, one hour or one release later. Regenerate in the same PR.

## When to stop merging

- **The cut line you declared.** Honour it or it was not a line.
- **A real failure, twice.** Two reruns of the same step is not a flake wearing
  a disguise; it is a standing problem. Stop and say which step.
- **Main is red.** Never merge onto a broken main to "fix it forward" unless the
  merge IS the fix and you can say why.
- **The next step is irreversible and nobody asked for it.** Tagging publishes
  binaries and writes to public package indexes. Deleting, force-pushing and
  merging to main directly are never yours to improvise.

Stopping is a result. Report which PRs landed, which did not, and why.

## The number worth keeping

Of the PRs an agent opened, what share landed **without a human commit**? That
single ratio is the field's one durable measure of a factory. Label each
issue's outcome before you close it (`lll skill get lll` says how) so the
board answers it instead of a transcript. If you find yourself merging a stack,
count it and write it on the issue.

## What this skill is not

It is not an orchestration layer. Anthropic's 2026 agentic coding trends report
puts it plainly: multi-agent "doesn't make sense for 95% of agent-assisted
development tasks". The gap this fills is a checklist, not another tier of
agents. If you are tempted to add one, re-read the 55.1% number first: the
constraint is the gate, not the throughput.
