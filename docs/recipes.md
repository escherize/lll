# Recipes

A recipe takes one outcome and works it end to end. Each command in a recipe
was run against a real board, and each recipe ends with what was and was not
verified.

## Written

| Recipe | You end up with |
|---|---|
| [Use lll as the tracker for Matt Pocock's skills](recipe-matt-pocock-skills.md) | `to-spec`, `to-tickets`, `triage` and `wayfinder` publishing to an lll board, and workers taking unblocked tickets with a claim |
| [Use lll as the record for a pstack run](recipe-pstack.md) | A pstack task, its units, each worker's proof and the reviewer's verdict recorded on an lll board, with a claim per unit |
| [Give your agents a chat room](recipe-agent-chat-room.md) | Agents with separate bot members chat on one issue, wake on each other's messages and catch up after a restart |
| [Hand an issue back instead of guessing](recipe-hand-back.md) | A worker that cannot finish an issue returns it with what it tried and what it needs, and the queue skips it until a person or a blocker clears it |
| [Ask a person a question and wait for the answer](recipe-ask-a-person.md) | An agent blocks on a question, the person sees what waits on them, and the answer arrives in a shell variable |
| [Wake a coordinator and resume after a crash](recipe-wake-a-coordinator.md) | One process reacts to claims, state changes and comments across a project, and continues from its cursor after a crash |
| [Give a contractor read-only access to one team](recipe-read-only-contractor.md) | An outside person and their agent read one team, are refused every write to it, and cannot see the other teams |

The Matt Pocock and pstack recipes also ship in the binary: `lll skill get
recipe-matt-pocock-skills` and `lll skill get recipe-pstack` print them where
there is no browser.

## Planned

These are not written yet. The middle column names what lll already has for
each; the last names what is missing before the recipe can be written.

| Recipe | lll already has | Missing |
|---|---|---|
| Run Claude Code and Codex on one project | Agent labels, claims, worktrees | A run with Codex |
| See what eight agents are doing from one board | Claims, agent labels, `lll watch --activity` | A worked run with several sessions |
| Attach verification evidence to the issue | `lll issue evidence`, `lll issue close --evidence`, `lll skill get verify-gate` | Nothing |
| Label an issue and get a pull request back | Labels, `lll issue next --claim`, webhooks, `lll watch --after CURSOR` | A worked run with a runner that starts agents |
| Run a software factory overnight | The six-stage loop in `lll skill get software-factory`, outcome labels | A worked run on a fresh repo |
| Put a person at the right point in agent review | Comments, `lll issue watch --until`, the `in-review` state | A worked example |
| Measure how often agents finish without help | `outcome:clean`, `outcome:changed` and `outcome:blocked` labels | A shipped report |
| Let a colleague's agents work your backlog | Bot members with a human owner, per-team Viewer and Editor roles, claims, `lll usage` | A run with two people |
