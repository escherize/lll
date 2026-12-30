# Using the lll CLI

The CLI and [web board](#web-board) work on the same issues. Start with
[the README quickstart](https://github.com/escherize/lll#quickstart) or [join an existing board](setup.md).
Every command has `--help`; `lll --help` lists the available commands.

## A day-to-day workflow

The examples below continue from the local `APP` board in the README.
The branch helpers need a Git repository; run `git init` in `my-project`
first if it is a new directory.

```sh
lll label create bug
lll issue create -t "Fix login" --priority 1 --assignee "$USER" --label bug   # APP-2
lll issue list --state todo --sort -updated
lll issue branch-name APP-2  # print app-2-fix-login; changes nothing
lll issue claim APP-2        # take it exclusively; non-zero if someone holds it
lll issue start APP-2        # state -> in-progress; leaves Git untouched
lll issue start APP-2 --branch  # also create or switch to that branch, and record the work site
lll issue view                # APP-2, inferred from the git branch
printf '%s' 'done in abc123' | lll issue comment -b -   # markdown; renders on the web board
lll issue ref APP-2 gh#42    # append once; also retries a failed PR-reference save
lll issue close               # finish APP-2; release your claim and keep the assignee
```

For an unfinished handoff, use `lll issue release APP-2` instead of closing.
It releases your claim and clears the assignee when it still names you.

Print a starting brief for a worker after preparing its bot and checkout.
Supply the project's verification command. The brief contains the bot name,
team, issue, path, branch and gate command.

```sh
lll issue brief APP-2 --worker-bot bot-app-2 --worktree /tmp/app-2 --branch app-2-fix-login --gate 'mise run gate'
```

For a worker launched with a private config directory, supply `--config-home`
with that directory's path.

### GitHub integration

The PR helper needs a GitHub remote:

<!-- example-check: skip: needs a GitHub remote -->
```sh
lll issue pr                  # gh pr create titled "APP-2: Fix login"; records gh#N
```

### Live events

These commands stream until Ctrl-C:

<!-- example-check: skip: streams until Ctrl-C -->
```sh
lll watch --state in-review   # live NDJSON-able event stream for a query
lll issue watch APP-2        # one issue + its comments, until Ctrl-C
```

## Ask a person a question

An agent that needs a decision opens an ask on the issue instead of guessing.
The issue needs a human until someone answers:

```sh
printf '%s' 'Ship behind a flag, or wait for the migration?' | lll issue ask APP-1 -b -
lll issue list --needs-human          # every issue with an open ask
printf '%s' 'Ship behind the flag' | lll issue answer APP-1 -b -   # closes the ask and stores the answer
lll issue ask APP-1                   # the issue's asks, with their answers
```

`lll issue ask APP-1 -b - --wait 1h` blocks until the ask is answered
and prints the answer alone on stdout; it exits 5 if the hour passes first.
The board shows a "Needs human" badge on the card and an answer form on both
the issue page and the team's Attention page (`/t/KEY/attention`). The session
that asked cannot answer its own ask: another member answers, or the same
member under a different agent label.

An issue with an open ask cannot move to done or cancelled: answer it, or
pass `--force --reason -` with the reason on stdin to `lll issue close` or
`lll issue update --state`, which closes the ask unanswered and comments.
`--force` without `--reason` is refused there. The command prints what it
forced past: open asks, open descendants, or both.

Deleting an issue with an open ask is refused the same way.
`lll issue delete APP-1 --force --reason 'no longer needed'` deletes it anyway and closes
the ask unanswered first, so the audit log (`lll activity`) keeps the ask
closing and the delete. The reason is required, and the audit log keeps it
on those rows, since a comment would be deleted with the issue:
`lll activity` ends their lines with `(reason: ...)`. Use a single-quoted
literal so stdin stays available for the delete confirmation; reserve
`--reason -` for `--yes`.

## Record what you ran

An evidence entry is one command that was run for an issue: the command, the
exit code it returned and, optionally, one file it produced.

```sh
lll issue evidence APP-1 --command "make test" --exit-code 0 --artifact test.log
lll issue evidence APP-1                      # the issue's entries, oldest first
lll issue evidence APP-1 --download ID > test.log
lll issue close APP-1 --evidence "make test" --exit-code 0   # record one, then close
```

`--exit-code` is required with `--command`: lll does not run the command, and
does not assume it passed. A failing run is recorded like a passing one. The
server stores who recorded the entry (the member of the token, and the agent
label) and when. An entry cannot be edited or deleted by a member; a second
run is a second entry. `lll issue view APP-1` lists the entries, and
`lll issue view APP-1 --json` carries them as `evidence`.

`lll issue close` without `--evidence` closes as before. If the close is
refused after the entry was written, the entry stays and the refusal says so.

## Break work into subtasks

An issue can have one parent and children of its own. For example:

```text
APP-1 (parent: 1/2 done)
├─ APP-2 (done)
└─ APP-3 (todo)
```

```sh
lll issue update APP-2 --parent APP-1
lll issue create -t "Check migration" --parent APP-1
lll issue list --parent APP-1   # direct children
lll issue list --under APP-1    # parent plus every descendant
lll issue view APP-1           # child states and direct progress
lll issue update APP-2 --parent none
```

Trees stay within one team and cannot contain cycles. Moving a child moves
its subtree; deleting a parent detaches its children. Closing with open
descendants exits 4 unless you explicitly use `--force`, which leaves those
descendants unchanged. Projects remain a separate way to group work.

## Teams and configuration

```sh
lll team list
lll team create SIDE -n "Side project"
lll team delete SIDE          # delete a team holding no issues (archive keeps ids working)
lll config list               # every value and the file it came from
lll config get team           # one effective value, for scripts
lll config check              # does the configured url answer as a PocketBase API?
lll whoami                    # which member, server and team you are acting as
lll board -w                  # open the web board
lll completions zsh           # bash, zsh, fish
```

## Identity and access

Create a bot under your own member identity:

```sh
lll bot create bot-myrepo     # a bot member you own, and an agent prompt with its token; refuses an existing bot
lll bot rotate bot-myrepo --env > agent.env  # a new token (the old one stops working), printing only the LLL_URL/LLL_TOKEN exports
```

The following account operations require database superuser credentials.
A workspace Admin role alone does not supply those credentials:

<!-- example-check: skip: requires database superuser credentials -->
```sh
lll member invite lee --email lee@example.com  # add a colleague + temp password, in one
lll member set-password NAME --password <pw>  # superuser gives a member credentials
lll member delete NAME        # delete a member with nothing assigned (superuser only)
lll token create NAME         # a one-year agent token (superuser only), printed once
```

Use `lll logout` to clear the stored token.

## Attachments and script output

`lll issue attach APP-1 ./shot.png` attaches a file (at most 20 per issue,
20 MiB each); `issue download` and `issue detach` take the filename.

Scripts rely on [the CLI contract](cli-contract.md)
(`lll help contract`): exit codes, `--json` fields and permanent spellings.
Data goes to stdout and notices to stderr. Exit codes: 1 error, 2 usage, 3
not found, 4 refused, 5 nothing to do, 6 not authenticated. For `lll watch`
output, start from `lll watch --help`.

## Configuration

Settings resolve per key: environment variables, then the repo's
`.lll.toml`, then `~/.config/lll/lll.toml`. `.lll.toml` is found by walking
up from the working directory, stopping at the repo root, a directory holding
`.git`, or your home directory. A `.lll.toml` directly in `$HOME` is never
read. `lll config list` shows each value and its origin.

The home config's token is sent only to the url saved beside it. When a repo
`.lll.toml`, `LLL_URL` or `--url` names another server, commands that need
the token exit 6. `LLL_URL` and `LLL_TOKEN` set together work as a pair.

Scoped commands (`issue`, `project`, `label`, `doc`, `finding`, `watch`)
take `--team KEY` for one invocation. An explicit issue key targets its own
team.

Client settings:

| Env | TOML key | Meaning |
|---|---|---|
| `LLL_URL` | `url` | API base URL; default `http://127.0.0.1:8090`, hosted: the board's address |
| `LLL_TEAM` | `team` | default team key |
| `LLL_SORT` | `sort` | default sort: `created`, `updated`, `priority`, `number`, `title`; `-` descends |
| `LLL_WEB_URL` | `web_url` | board base URL for browser links |
| `LLL_TOKEN` | `token` | auth token; a secret, never in a repo's `.lll.toml` |
| `LLL_AUTO_UPDATE` | `auto_update` | `0` / `false` stops a Homebrew install updating itself; see [Upgrades](setup.md#upgrades) |

`lll board` never puts the board token into a link to a repo file's
`web_url`.

Server settings, environment only, read by `lll up`:

| Env | Meaning |
|---|---|
| `LLL_ADMIN_EMAIL` / `LLL_ADMIN_PASSWORD` | database superuser; set both or neither |
| `LLL_ALLOWED_ORIGINS` | extra browser origins that may read API responses; default none |
| `LLL_BIND` | bind address for both ports; default `127.0.0.1` |
| `LLL_BOARD_TOKEN` | pins the board's access token; default a new one each boot |

## Web board

The board is server-rendered: all teams at `/`, one team at `/t/KEY/`,
attention at `/t/KEY/attention` (waiting on me, unaddressed asks with inline
answer forms, mine, and bots at work), issues at `/issue/KEY-123`, docs at
`/t/KEY/docs`, search at `/search?q=TEXT`, and your login and profile picture
at `/me`. Changes appear in every open page without a reload; a new picture
shows the next time a page draws.
Cards drag between state columns. `/search` queries the database, so a search
is a shareable URL; `lll search TEXT` runs the same engine.

## Coding agents

Run `lll bot create bot-my-project` as a logged-in member to create a bot you
own. The command prints a prompt containing the server, identity and token
for your agent. Treat that prompt as a credential. Creating a bot with an
existing name is refused; `lll bot rotate NAME` replaces a token.

`lll bot create` and `lll bot rotate` use your configured token. An
`LLL_ADMIN_EMAIL`/`LLL_ADMIN_PASSWORD` pair in the environment is read only
when no token is configured. Beside a token the pair is ignored, and the
command prints a notice on stderr that says so; `--env` and `--json` print
no notices. To act as the administrator
while a token is configured, pass `--admin-email` and `--admin-password`.

An agent can read the working conventions with `lll skill get lll`. They
cover claiming an issue before work, leaving findings and decisions, and
recording evidence before closing.

To install the conventions where an agent harness loads them, run one of these
in the repository:

```sh
lll setup claude   # .claude/skills/ and a block in CLAUDE.md
lll setup codex    # .agents/skills/ and a block in AGENTS.md
```

Each writes every skill from `lll skill list`, and a short block in the
instructions file that names the skill to read first. It prints one line per
file, and a second run changes nothing. It changes only the block between its
own markers in the instructions file, and it keeps a skill file that already
exists with other content. Commit the files so every clone has them.

The [CLI contract](cli-contract.md) describes the stable command names, exit
codes and JSON fields for automation.

## Delete a disposable project

`lll project delete NAME --force` keeps its issues and removes their project.
To delete the issues too, preview the cascade first:

```sh
lll project delete NAME --cascade --dry-run --json
lll project delete NAME --cascade --if-preview REVISION --yes --json
```

Use the preview's `revision` in the second command. A changed issue, comment or
reference invalidates it. Execution is atomic and refuses claims, open asks
or external references (including children, blockers, linked docs and webhook
filters); release, answer or detach those first. Preview performs no writes and works for
read-only members who can see the project. Without `--if-preview`, execution
still checks its fresh preview again inside the delete transaction. Terminal
confirmation goes to stderr; scripts do not prompt. Older servers refuse the
operation before writes.
