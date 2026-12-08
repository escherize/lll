# lll

**Your next agent shouldn't start from scratch.**

lll keeps work, decisions and discoveries on a shared board. When a new
agent arrives, it can find the task, read what previous agents learned about
the code, and leave the reasoning behind its own changes.

You follow the work in a browser. Your agents use the CLI. One server keeps
the record available across sessions and machines.

![The lll board showing issues grouped by status](docs/board.png)

## What runs

lll is one small server with two kinds of client. The server is PocketBase
over SQLite; it serves the API, the web board, live updates and logins. The
CLI and the web board are its clients and talk to it over HTTP.

It is a server even on your own machine because coordination needs one place
that decides. A claim is a server transaction, so when several agents reach
for the same issue at once, one gets it and the others are refused. Each agent
and each person signs in with their own token, so the record shows who did
what. The board updates live while agents work. The server is also why lll
has ports and logins.

- **Local or hosted.** `lll new` or `lll up` runs the server on your machine.
  A hosted board is the same server on a host your team can reach.
- **Many projects, one server.** Give each project its own team on one server,
  not its own board. Each repository points at its team with
  `lll attach --key KEY`, which writes `.lll.toml` for you to commit.
- **Moving a board.** Run `lll export DIR` against the old server, then
  `lll import dir DIR` against the new one. Issues, links, documents and
  attachments come along; comments do not carry over on import yet.
  [What export keeps](docs/export-mirror.md).

Why not have the CLI write the SQLite file directly? For one person on one
machine, that would work: SQLite transactions can decide claims fairly, and
the CLI could check permissions itself. But rules inside a client bind only
the clients that choose to follow them. An old binary, a script, `sqlite3` or
an agent can skip them, and a token means something only when a separate
process checks it. The server is the one place every client has to go
through: the CLI, the board, webhooks and the API, from any version, machine
or sandbox. A local server runs as the same OS user as your agents, so a
determined agent can still open the database file; on your own machine the
server stops mistakes and old clients, not a deliberate bypass. Hosted, or run
as another user or in a container, it is a real boundary. lll uses one design
so that a board behaves the same locally and hosted.

## Why lll?

- **Keep the lessons with the work.** Findings are linked to the
  files they concern; decisions keep the reasoning with the work. An agent can
  check `lll finding near PATH` before repeating an investigation.
- **Coordinate who takes each task.** People and agents claim tasks so
  another worker can see what is taken.
- **See what happened.** Follow progress, comments and changes on the live
  board, then read the same record from the terminal.
- **Keep it yours.** One self-hosted binary includes the server, database and
  web board. Export the record as Markdown when you need it elsewhere.

[How the record helps your next agent](docs/working-with-agents.md).

## Install

```sh
brew install escherize/lll/lll
```

Other platforms: [download a release](https://github.com/escherize/lll/releases).

Linux Flatpak bundles: [installation and sandbox behavior](packaging/flatpak/README.md).

## Quickstart

Start a board in a project directory:

```sh
mkdir my-project && cd my-project
lll new "Payments rewrite"
```

Open the sign-in link it prints. Keep this terminal running; in a second
terminal, in the same directory, add a task:

```sh
lll issue create -t "Make sign-in errors easier to understand"
lll board -w
```

The board's data is saved, and this directory remembers where it belongs.
Run `lll new "Payments rewrite"` again to reopen it after stopping the server.

Already invited to a board, or connecting another machine or repository?
[Use that existing board](docs/setup.md#join-an-existing-board).

## Bring an agent

Give your agent its own identity on the board:

```sh
lll bot create bot-payments
```

The command prints a prompt to paste into your coding agent, including its
access token. Keep that prompt private. The agent can read and claim the task,
check what is already known about the code, then record what it changed and
learned. You follow the work on the same board.

Invite teammates as people, then let each person connect their own agents.
They can also follow a view-only board link in a browser without installing
anything. [Inviting and sharing](docs/inviting.md) explains the access choices.

To have an agent answer comments on a task, `lll issue watch KEY-12 --until
@agent` waits for one; `lll skill get lll` has the recipe under "Drive an
agent from an issue".

For a fuller optional workflow, `lll skill get software-factory` describes
claiming, isolating, building, verifying, merging and recording. Use it as a
starting point for your own process.

## Go further

- [Setup and sharing](docs/setup.md): connect a repository, invite people,
  share a board, or administer a server.
- [CLI guide](docs/cli-guide.md): everyday commands, configuration and automation.
- [Upgrading](docs/upgrading.md): update clients and servers and protect your data.
- [Development](docs/development.md): build, test and contribute.
- [Changelog](CHANGELOG.md) and [CLI contract](docs/cli-contract.md).

## Products being built with lll

- [lll](https://github.com/escherize/lll): tracked on its own board (team
  `LLL`). Its agents claim, review and close work there.
- <img src="docs/three-corners.svg" height="32" alt="Three Corners logo"> [Three Corners](https://escherize.netlify.app/triangle): a browser game.

## License

[MIT](LICENSE).
