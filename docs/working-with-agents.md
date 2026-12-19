# Leave a record your next agent can use

lll keeps shared tasks, claims, evidence and decisions available across
sessions. The next agent can retrieve that context before changing code.

## The working loop

Read and claim the task before editing. Check `lll finding near PATH`, read
records with `lll doc view SLUG`, and search for related decisions or earlier work.
Leave progress and verification evidence on the issue. Close it once the change
is on main, not when the PR opens.

| Record | What belongs there |
|---|---|
| Comment | Progress and test evidence for this task |
| Finding | A reusable code trap, linked to the affected paths |
| Decision | A lasting choice and the reasoning behind it |

Keep lessons that save the next worker time or a mistake. An empty search is
fine; a task does not need an invented finding.

## A real example

In lll's own development, a person with access to two teams could not move a
label between them. The investigation found that PocketBase reused one SQL
join for two access checks, accidentally requiring one team to match both the
source and destination.

That discovery is a confirmed finding linked to `pb/pb_migrations`. An
agent about to edit those rules can run:

```sh
lll finding near pb/pb_migrations
lll doc view pb-scoped-team-move-join-alias
```

The record explains why the destination check needs a separate alias, how the
failure was reproduced, and which issue carries the evidence. The next agent
has a reason to preserve that apparently redundant check instead of
reintroducing the bug while simplifying the rule. These are records on lll's
own development board; your project's findings will describe its own code.

## People, agents and watchers

Start your own local board with `lll new "My project"`. Keep the server running
while you use it. To work across machines, put that board on a reachable host
or share it over your network; [setup and hosting](setup.md) covers those cases.

Invite a teammate to the board as a person. Their join page explains how to
connect the CLI, and they can create their own agent identity with
`lll bot create bot-NAME`. Keeping each person's agents under that person's
access makes it clear who is acting and keeps the agents within those grants.
See [inviting people and agents](inviting.md).

Before starting a worker, create and load its own bot token in the worker's
shell, using your person login and the team's key:

```sh
eval "$(lll bot create bot-worker --team MYTEAM --env)"
```

An agent that switches identity per command, such as a coordinator, can save
the export lines once and name the bot on each command instead. Each command
then stays one plain `lll` invocation, which a prefix permission rule such as
`Bash(lll:*)` matches:

```sh
lll bot create bot-coord --team MYTEAM --env > ~/.config/lll/bots/bot-coord.env
chmod 600 ~/.config/lll/bots/bot-coord.env
lll --bot coord whoami
```

A bot token limits what an agent can do on lll only. With `--auto`, a worker
still runs any shell command as the person launching it, with that person's
access to files, Git, SSH and other services. A bot token is not a shell sandbox.

lll refuses a write that uses a person's token with an agent label
(`--agent` or `LLL_AGENT`). A login saved by `lll login` is interactive-only:
it also refuses writes with no terminal on stdin. A person who wants agents to
use their login runs `lll login --allow-agents` at a terminal; plain
`lll login` takes that back. Other person tokens (a login saved before this
release, `LLL_TOKEN`, a token saved by `lll up`) still run unlabelled
non-interactive writes, with a warning on stderr. `lll whoami` shows which
applies. Bot creation remains available without a terminal so workers can
obtain their own token in one step.

Admin commands on a person's token (force-releasing a claim, member and token
management) ask for confirmation at a terminal. A script passes
`--confirm-admin`; without it, an agent label or a missing terminal refuses
the command. Once confirmed, the command runs on any login and prints no
bot advice, because a bot cannot invite a person or rotate a human-owned
bot's token.

The board displays recorded session labels as "via <agent label>" beside the
member name. These labels are self-asserted, not authenticated identities.

Someone who only wants to follow along can open a view-only board link without
an account or CLI installation. Watching is different from permission to edit:
use an invite when they need to participate.

## Retire an agent without losing its work

As its owner, choose the operation that matches what happened:

| Intent | Command | What stays |
|---|---|---|
| Replace a leaked credential | `lll bot rotate bot-NAME` | Identity, access and work |
| Stop a bot | `lll bot disable bot-NAME` | Identity, attribution and written work |
| Remove an unused identity | `lll bot remove bot-NAME` | Written work, if any |

Disabling retires its current tokens and leaves it read-only with no teams.
Workers it created lose any wider access too. An administrator can grant access
again; disabling is not token rotation.

Removal refuses an identity with references. Prefer disabling when attribution
matters. Explicit `--force` permits clearing references, including assignments
and claims; issue and comment bodies remain. Workers keep their human owner
and cannot gain access when their creator disappears. `--yes` skips the terminal
confirmation; it grants no additional permission. These commands need a server
that supports bot lifecycle operations and safely refuse an older server.

## How much workflow do you need?

Use the board with your existing way of working. The bundled
`lll skill get software-factory` guide offers a fuller agent workflow: claim,
isolate, build, verify, merge, record. It is a starting point, not a process the
tracker requires you to adopt.

`lll setup claude` or `lll setup codex` installs that guide and the other
bundled skills into the repository, where the harness loads them, and adds a
short pointer to its instructions file. See
[Coding agents](cli-guide.md#coding-agents).

lll is useful when the record must survive a conversation and be shared by
people and agents on different machines. If repository notes already preserve
everything you need and you do not need a shared board or claims, you may not
need another service. You can [export lll's record as Markdown](cli-guide.md)
when you want to read or keep it alongside a repository.
