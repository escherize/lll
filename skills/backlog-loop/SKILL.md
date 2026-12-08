---
name: backlog-loop
description: Work the lll backlog unattended - pick issues that are genuinely safe to finish without a human, implement and verify them, and close them honestly or hand them back. Covers the selection filter that decides what an agent may take, what counts as verification, when to stop, and the traps that have actually cost runs. Use when running a long autonomous session against the board, when asked to "work the backlog", "find something to do", "do whatever is obvious", or when scheduling a recurring agent to burn down issues. Triggers on "backlog loop", "work the backlog", "autonomous", "unattended", "overnight", "burn down issues", "what can you pick up".
---

# Working the backlog unattended

> One stage of the loop in `lll skill get software-factory`, which maps all
> six and says what hands to what.

The loop is easy. Picking what to put in it is the whole job.

Most issues on a mature board are NOT safely automatable, and the failure mode
is not "the agent gets stuck" - it is the agent confidently finishing the wrong
thing and closing the issue. A night spent on a task that needed one human
sentence is worse than a night spent idle, because now the board says done.

So: spend your judgement on selection, then be mechanical about the rest.

## The filter: may an agent take this?

Take an issue only if you can answer YES to all five.

**1. Does it name an end state you can measure?**
"The font flashes" became `transferSize: 0` on reload. "205 done issues load
eagerly" is a count you can assert. "Make the board cleaner" is not - it has no
failing state, so it has no passing one either.

**2. Is every acceptance criterion checkable without a person?**
Read them literally. "The old public address is released" is not checkable by
you - releasing it is irreversible and outward-facing. An issue can be 80% automatable
and still have one criterion that ends the run.

**3. Is the work reversible?**
Code and config in a branch: yes. Production data, a released address, a deploy,
anything a person will see before you can undo it: no. Reversibility is what
makes an unattended mistake cheap.

**4. Does it contain an unmade decision?**
This is the one that catches people. An issue saying "either A or B is fine"
contains a decision, and a decision is not yours unless the issue names a
default and says why. Typical examples: who the issues assigned to departed
members should be reassigned to; whether a repo link belongs to the team or the
project; whether a repeated filter flag should union or refuse. All
well-specified. None automatable.

The exception, and it is worth looking for: **the codebase may have already
decided the same question somewhere else.** An issue offering "clear the
environment in the task, or stub it in the tests" looked like a decision until
the end-to-end suite's setup function turned out to unset every variable of
that family it does not set itself, with a comment explaining why. That is the house answer to "how does a suite get a
known environment", so following it is not choosing - it is consistency, and it
is the better change because the next reader finds one rule instead of two.

Search for the precedent before concluding a decision is unmade. Cite it in the
commit. If there is no precedent, it is a decision and it is not yours.

**5. Is the blast radius bounded and known?**
"Change the filter parser" touches every noun that filters. "Add a header to
one route" does not. Prefer the second when working alone.

If a criterion contradicts the repo's documented contract, correct it on the
issue before coding and cite the contract. Do not silently implement either
version; follow `lll skill get lll` for recording the correction.

If any answer is NO: leave it, and say on the issue exactly which question
failed and what a human needs to supply. That comment is the deliverable.

### The trap inside the filter

An issue can pass all five and still be wrong, because **the issue text may be
false**. Issues are written by people and agents who did not verify.

Before implementing, reproduce the problem yourself. Measured cases from real
runs: an audit reported 10 duplicate sites and there were 14, split across two
different concerns that must not be merged. A usability report's top two
complaints were both false - the help text it said was missing was present on
eleven lines. A "regression I caused" turned out to predate the change by five
days.

Claim the issue first, then reproduce it: reproducing is work, and the claim
is what stops a second agent doing the same work. If you cannot reproduce it,
the issue is not ready. Say so on the issue, release your claim, and move on.
Do not implement a fix for a problem you never saw.

## The loop

```sh
lll issue list --state todo --limit 50      # candidates
lll issue next                              # or: the one ready, unclaimed issue the board would pick
lll issue view KEY --raw                    # read it FULLY, including comments
```

`lll issue next` offers todo issues only. Backlog means "not yet": a person
parks work there so agents leave it alone, and `issue next`, `issue list
--ready` and `watch --ready` never offer it. When only backlog is left,
`issue next` exits 5 and its stderr counts the backlog issues it skipped. Do
not move a backlog issue to todo yourself to make work for the loop; that
choice belongs to whoever parked it.

`lll issue next --claim` picks and claims in one step. Use it only when you
will apply the filter above to whatever it hands you, and release the issue
with a comment if it fails. When nothing unclaimed is left it hands back a
ready issue you already hold under the same `--agent` label (or an
unlabelled hold), saying `Resuming KEY` on stderr, so a loop that crashed
after claiming picks its own work up again instead of exiting 5.

Comments carry the reasons an issue is harder than its title. A title may suggest a two-line
normalisation while a comment explains that it became a cross-surface policy
change. The title lied; the comment did not.

Then, per issue:

1. **Claim it.** `lll issue claim KEY --agent YOUR-SESSION` then
   `lll issue start KEY --agent YOUR-SESSION`.
   Claim is atomic and fails if another member got there first - that refusal is
   the point, let it stop you. (Same token = same member: see the claim trap below.)
   If the orchestrator already claimed it for your identity and label, verify
   that hold instead of re-claiming. Use the same label for comments, and renew
   before the 24-hour limit when the run continues that long.
2. **Reproduce.** Prove the problem exists, with output you can paste. If it
   does not, comment what you tried and release the claim.
3. **Implement.** Smallest change that satisfies the criteria. Nothing else.
   Found a second problem? File it, do not fix it.
4. **Verify.** See below. Not "tests pass".
5. **Record.** Record each check you actually ran with `lll issue evidence`
   (the command and its exit code), and comment with what you did NOT do.
6. **Hand it on** - a pushed branch and an open PR, or back to todo with
   what is missing. Close it only once it is on main (below).

Work one issue per commit. A commit that fixes three issues cannot be reverted
when one of them was wrong.

This loop ends at a pushed branch and an open PR.
`lll skill get merge-gate` is the stage after it: landing the change,
confirming it reached the artifact people install, and closing the issue
honestly. Neither half is the whole job.

## Verification

Your project's gate (the command that must pass) is necessary and not
sufficient. It says you broke nothing. It does not say you fixed anything.

**Reproduce the failure, fix, then reproduce the fix under the same conditions.**
Not the gate's conditions - the issue's. A test-environment bug is verified by
running the tests WITH the hostile variable exported, not by a clean run:
a clean green run proves nothing if the bug requires the hostile environment.
Keep the actual before and after results.

**Verify the issue's claim through the path a user takes.** A green gate can
miss a broken demo-seeding task because the gate never runs it. Coverage is
part of the evidence, not an assumption.

- A header change: read the header off a running server.
- A UI change: drive it in a browser and look at the screenshot.
- A performance change: measure the thing, before and after.
- A deletion: prove the symbol had no callers, with the search you ran.

**Read the exit code you actually care about.** `GATE > log; echo done`
reports the exit status of `echo`. Append `echo "GATE_EXIT=$?"` immediately
after the gate and grep the log for it. A run once reported "exit 0" while the
task runner had refused to start at all.

**Re-run a suspicious failure two or three times before concluding you caused
it.** Flaky assertions have parked finished work as broken.

## Closing honestly

Close only what is done. This is the rule the whole loop depends on, because a
board that lies is worse than no board.

- Criteria met and verified → comment with the evidence. CLOSE IT WHEN THE
  WORK IS ON MAIN, not when the PR opens: see
  `lll skill get merge-gate`, which owns that stage. A board saying
  done while main lacks the change is worse than a board saying nothing.
- Partly done → back to todo, with a comment naming precisely what remains.
  Do not close "most of it".
- Blocked on a human → back to todo, with the question stated in one sentence
  as an ask: `lll issue ask KEY -b -`. The ask puts the issue in
  `lll issue list --needs-human` until a person answers it.
- When handing work back to todo, `lll issue release KEY --agent YOUR-SESSION`
  frees the hold for the next agent. Closing releases the claim automatically
  and preserves the assignee; do not release after closing.
- Cannot reproduce → say so with what you tried, and close only if the issue was
  about a symptom that demonstrably no longer occurs. Name it as
  "not reproducible", never as "fixed".

Leaving four issues in todo with honest comments is a better night's work than
closing four issues you half-did.

## When to stop

Stop and hand back when:

- The next step is irreversible or outward-facing and is not already
  authorized (deploy, release, delete, anything a user sees).
- You have hit the same failure twice and your second theory was also wrong.
  Two wrong theories means you do not understand the problem.
- The change is growing past the issue. Scope growth unattended is how a small
  fix becomes an unreviewable diff.
- You would have to decide something the issue did not decide.

Stopping is a result. Report it as one.

## Traps that have actually cost runs

- **The gate does not cover everything.** Demo seeding, deploy config, and
  anything behind production credentials are often outside it. Ask what your change touches and
  whether the gate can see it.
- **Suites encode old behaviour twice.** Changing one asserted behaviour broke a
  second assertion further down that depended on the first as a side effect.
  Grep for the old behaviour, not just the old string.
- **Isolate before editing.** Work in a worktree; a second agent in one checkout
  overwrites your edits rather than conflicting with them. Branch from the
  commit you mean, not whatever the worktree defaulted to. Never stash: that
  stack is shared with every other session and worktree.
- **The claim is the lock**, not the branch. `lll issue claim` is atomic and
  server-side, and its refusal is how two agents avoid doing the same work
  twice. Claim before writing code, not before pushing. It refuses other
  MEMBERS only: a re-claim by the holder succeeds, so agents sharing one token
  get no exclusion from it unless each sets its own `--agent NAME` label. Give
  each agent a label or its own member.
- **Do not point test agents at your real board.** Give them a throwaway one:
  `lll up --scratch` starts a board that ignores your configuration and prints
  the exact command for its CLI. Ephemeral identities that name themselves
  leave permanent auth records behind.
