---
name: software-factory
description: Start here. The map of how work moves through a repo tracked on lll, end to end - pick an issue, isolate, build, verify, merge, record - and which skill owns each stage. Use when you are starting work and do not know which skill applies, when you have finished one stage and need the next, when onboarding to a repo, or when asked "how do I work on this" / "what skill do I use". Triggers on "where do I start", "what next", "which skill", "how do we work here", "software factory", "the loop", "onboard".
---

# How work moves through a repo tracked on lll

Six stages. This page is the map: it says what each stage is for, when you are
in it, and what you hand to the next one. Stages 1, 4, 5 and 6 have a skill
that ships with lll, and stage 3 has one for repos that have no skills of their
own; read one with `lll skill get NAME`. Stages 2 and 3 depend on your
repo, so this page carries the general guidance and your repo may add its own
skills for them. Where your repo's instructions (AGENTS.md, CLAUDE.md, a repo
skill) are more specific than this page, they win.

**Open the stage skill when you get there.** This page deliberately does not
repeat their contents. A map that reproduces the territory gets followed
instead of the territory, and then it rots while the territory moves.

```
  1 intake      backlog-loop        which issue may I take?
  2 isolate     (this page)         where do I work without colliding?
  3 build       your repo's skills  listed by your repo; codebase-skills if none
  4 verify      verify-gate         your project's gate, and the path the issue describes
  5 merge       merge-gate          land it, confirm it reached the artifact
  6 record      lll                 the claim, the evidence, the decision
```

Stage 6 is not last. It runs through all of them.

## 1. Intake - what may I take?

`lll skill get backlog-loop`

Most issues on a mature board are NOT safely automatable, and the failure that
costs a night is not getting stuck. It is confidently finishing the wrong thing
and closing the issue.

That skill is a filter of five questions. Spend your judgement there, then be
mechanical about the rest.

**Before handing a question back, ask whether it is empirical.** If the answer
is something you could observe by running the code - what it does, how long it
takes, what it prints - it is not the human's to answer, and asking stalls the
run for a fact. Reserve the handback for a genuine product or preference call
no experiment can settle.

You are in this stage when you have no issue yet, or when the one you picked
turns out to contain a decision that is not yours.

Hands to stage 2: one issue, claimed.

## 2. Isolate - where do I work?

Two agents in one checkout is not a merge problem, it is a corruption problem.
Take a worktree before the first edit.

The part people miss is what a worktree does NOT isolate: the stash stack, the
refs, and the remote are shared. Never `git stash` here.

Hands to stage 3: a worktree, a branch cut from the commit you meant, and a
claim on the board that is the actual lock - between members. Agents sharing
one token are one member; `lll skill get lll` says what to do instead (an
`--agent` label per session, or a member per worker).

## 3. Build - the codebase itself

Skills loaded only when the work touches their area. Do not read them
speculatively; they are reference, not process.

**The repo-specific knowledge in this stage does not ship with lll.** The
generic `codebase-skills` fallback helps discover and write that knowledge;
it does not supply your repo's implementation rules.

**Find this repo's stage-3 skills where the repo lists them**: its AGENTS.md
or CLAUDE.md, or a repo-local index skill that one of those names. That list
is the only authority; do not assume a skill exists because another repo had
it.

**If the repo lists none, stage 3 is empty here.** Say so rather than guess,
and run `lll skill get codebase-skills`: the interview that writes them. Each
such skill owns one boundary (a language crossing, a framework, a database)
and catalogues the traps there.

One issue per change. Found a second problem? File it and carry on.

**Sequence the work so it proves itself.** Break a change into units that each
end in a check, and do not start the next one until the current is green.
Order the delivery the same way - the failing test first, the fix on top - so
the stack reads as an argument instead of asking a reviewer to trust you.

## 4. Verify - is it actually true?

`lll skill get verify-gate`

Your project's gate is the one command that must pass before a change lands:
build, tests, whatever CI enforces. Your repo's AGENTS.md, CONTRIBUTING or CI
workflow names it.

**The gate is necessary and not sufficient.** It says you broke nothing.
It does not say you fixed anything. That skill is the other half: reproduce
the failure the issue describes, fix it, then reproduce the fix under the
issue's conditions rather than the gate's, and record the evidence.

Hands to stage 5: a pushed branch, an open PR linked to its issue, a green
gate and evidence from the user path. `verify-gate` owns that handoff.

## 5. Merge - land it

`lll skill get merge-gate`

The stage that decides whether this is a factory or a pull request generator,
and the one nobody writes down. Published numbers put fully autonomous PRs at a
**55.1% merge rate** against **86.2%** for PRs that took a human commit.

That skill carries the merge mechanics that bite, the exit codes that lie,
release ordering, and why a green check is evidence about CI's vantage point
rather than about your change.

Hands to stage 6: the change on main, confirmed in the artifact people install.

## 6. Record - the part that survives

`lll skill get lll`

Runs through every stage, not after them. Claim before code. Comment with the
evidence you ran. Write the decision when you make it, not when you ship it,
because a decision recorded afterwards remembers what you did and forgets what
you rejected.

**File friction the moment you hit it.** Every agent hits the same walls, and
the ones that go unrecorded get hit again at full cost by the next one.

## The one number worth keeping

Of the issues you took, what share landed without a human having to intervene?
That ratio is the field's one durable measure of a setup like this.

Label the outcome before closing: `outcome:clean` (no human intervention),
`outcome:changed` (a human had to touch it), or `outcome:blocked` (handed back
with the reason). Whoever closes the issue labels it, unless your
repository gives that to a reviewer. `lll skill get lll` owns the label
mechanics.

Then the ratio is a query rather than an archaeology project:

```sh
lll issue list --label outcome:clean   --state done --json | jq .totalItems
lll issue list --label outcome:changed --state done --json | jq .totalItems
lll issue list --label outcome:blocked --json              | jq .totalItems
```

`--json` returns a paginated envelope, so `.totalItems` is the server's own
count of the whole result set. `jq length` would count one page and quietly
under-report once the board outgrows it.

`blocked` is not a failure. An issue correctly handed back is the filter in
stage 1 working. The number that matters is `clean` against `clean + changed`,
because `changed` is where a human's time actually went.

## When the map is wrong

If a stage skill contradicts this page, the stage skill wins and this page is
stale - say so on the board rather than guessing. If two stage skills
contradict each other, that is a bug in the factory and worth an issue of its
own; it happened once already, between closing "when verified" and closing
"when it is on main". The second rule won, because a board that says done while
main does not have the change is worse than a board that says nothing.
