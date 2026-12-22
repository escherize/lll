# Operate an lll server

Use this reference when you run the server. To start a first board or accept
an invitation, use [setup](setup.md). For a public deployment, follow
[deployment](ci-deployment.md).

## Start the server

### Named boards

`lll new "Payments rewrite"` chooses key `PAY`; `--key` chooses another.
Its data lives in `~/.config/lll/boards/pay`. Run the same command to reopen
a local or shared board. A key used by a different title, or a directory
attached to another board, is refused rather than silently replaced.
Ctrl-C stops the server.

#### Recovery when the saved login is missing

A shared attachment is recognized by verifying its privately saved member
login against the cached database, without contacting the network address.
If that proof is missing or retired, the command keeps the attachment unchanged.
Remove its URL as the refusal explains, or use an unattached directory to
reopen the saved data, then attach deliberately.

### Explicit server settings

Use `lll up` when you want to choose the server settings yourself:

```sh
LLL_TEAM=APP lll up
```

On a fresh setup it creates the team, writes `.lll.toml` here, and creates a
member named after `$USER`. A taken port moves to the next free one. If an lll
server already answers at the API URL, `lll up` uses it, unless only a repo
`.lll.toml` chose that URL: then it stops with exit 4. A named board started by
`lll new` keeps its own data directory and does not adopt an existing server.

`lll up` prints one line per fact:

| Line | Says |
|---|---|
| `lll` | the installed version |
| `api` | the server's API url, with `(already running)` when it reused one |
| `team` | the team the board shows |
| `member` | the member the board and the CLI act as |
| `admin` | where the database superuser credentials are kept, never the password |
| `cli` | whether it logged your CLI in, or why not |
| `board` | the board's url |
| `board  login` | a link that signs your browser in; `lll board` prints it again |
| `agent` | a prompt to paste into a coding agent on this machine (only when it logged your CLI in), then how to give an agent its own member with `lll bot create` |

With `LLL_ADMIN_EMAIL` and `LLL_ADMIN_PASSWORD` unset, the first boot
generates a password for `admin@local.dev`. Read it with
`jq -r .password pb/pb_data/.lll-admin.json` (for `lll new`, in
`~/.config/lll/boards/<key>/`). `lll up` logs the CLI in only
when your home config holds no token and names no other server; it never
replaces a login. `lll new` also logs in the directory it ran in, even when
you are logged in to another server: `.lll.toml` names the board's url, and
its token goes to `~/.config/lll/logins.toml` (0600), never to `.lll.toml`.
Commands in that directory reach the new board; everywhere else keeps your
other login, and `lll logout` there removes only the board's. A `.lll.toml`
that already attaches the directory to another team or server is refused
(exit 4) rather than rewritten.

### Two local boards on one address

Every local board defaults to the same address, so the address does not say
which board answers. Each server keeps a board id in `<pb-dir>/board_id`
and sends it as the `Lll-Board` header on every response. Before the CLI
sends a token to a local url, it reads the id from `/api/health` (with no
credential) and checks it against the id it recorded:

- `.lll.toml` (or the home config) records `board = "b-..."` beside `url`.
- A saved login records the board that issued it: `board` in the home
  config, and a `"url#board"` key in `logins.toml`.

A different id, or no id from a server where one is recorded (including a
server that does not answer `/api/health` within 2 seconds), is refused
with exit 4 before any token is sent. The message names both boards and the
file to fix. A file or login with no id recorded learns the id the first
time it is used, after the login is accepted; until then lll cannot tell
another board at that address apart. `lll login`, `lll new` and `lll up`
record the id with the login they save, and `lll up` also refuses (exit 4)
to adopt a running server whose id differs from its data directory's
`board_id`. If `lll up` or `lll new` finds
the port taken, it starts on another port and prints a `WARNING` with the
`.lll.toml` line to change.

An lll released before board ids does not read `"url#board"` keys. In a
directory whose login is marked, it reports "not logged in" and sends no
token.

To choose a network address directly, run `LLL_TEAM=APP lll up --bind YOUR_IP`,
replacing `YOUR_IP` with this machine’s LAN or Tailscale address. For automatic
address discovery on a named board, use [network sharing](setup.md#share-a-board-on-a-lan-or-tailscale).

## Give people access

Prefer a [single-use invitation](inviting.md) for someone joining through a
browser. They keep their existing identity when already signed in, and the
setup page gives the exact token-based CLI login.

For an email-and-password account, an operator with database superuser
credentials can use:

<!-- example-check: skip: needs a hosted server and administrator access -->
```sh
lll member invite NAME --email their@email --url https://your-host
```

It prints a temporary password once and the login line to send privately.
`--team KEY` (repeatable) limits access; `--read-only` forbids writes. A member’s
bots cannot exceed their owner’s grants. `lll member access NAME` shows access.
An email-and-password member later runs `lll login --url https://your-host
--email you@example.com`; it prompts privately for the password. Use
`lll login --help` for account creation and non-interactive password input.

### Private member passes

<!-- example-check: skip: requires a shared board and creates private member handoffs -->
```sh
lll member passes --count 10 --prefix hack
```

This writes a mode-0600 handoff file containing member tokens, the API address
and a board login link. Send each person only their own block. The shared
browser link uses the board process’s identity; each CLI token names its own
member. Do not publish the file or data directory. Use normal invitations
when people should have their own browser identity.

### Sign in with Tailscale

A person on your tailnet can open the board without a link or token. Give each
person the email they use for Tailscale, then start the board with the
machine's full Tailscale name and point Tailscale Serve at it:

<!-- example-check: skip: needs a tailnet and administrator access -->
```sh
lll member set-password NAME --email their@email
lll up --trust-tailscale box.tail1234.ts.net
tailscale serve --bg 8100
```

Use the port in the banner. The first page a person loads at
`https://box.tail1234.ts.net/` signs that browser in as their member for a
week; the first page load after that signs in again. They get their member's
teams and role, and what they write is recorded as theirs. A login that
matches no person gets the usual sign-in page, which says so. Bots never
match, and neither does a login that is not an email address, such as
`name@github`.

`set-password` also asks for a password and ends the member's existing logins,
so their browsers, their CLI and any agent using their token must sign in
again. Bots they own keep their own tokens. If it answers `email: Value must be unique`, another account has that email; find it
with `lll member list`. A person with read-write access to every team can
create accounts, so check one you do not recognize: a Tailscale login opens
whichever account has its email. When two emails differ only by case, that
login opens neither.

**Any program on the board's machine can sign in as any person on the board.**
Serve removes a forged login from requests that pass through it, but a program
that connects to the board's port directly can write its own. Leave the option
off, the default, on a machine you share with people or software you do not
trust.

**Reach the port only through Serve's HTTPS proxy, as above.** Do not point
another proxy or tunnel at it, and never use `tailscale serve --tcp` or
`--tls-terminated-tcp`: they forward raw traffic, a forged login included, so
anyone on the tailnet could sign in as anyone. The board cannot detect this.

With the option on:

- `lll up` refuses to start unless it listens on loopback only. `--bind` or
  `LLL_BIND` with a LAN or tailnet address is refused.
- Tailscale Funnel requests, which come from the public internet, are refused.
- Only a page load over HTTPS, Serve's default, signs in.

The server's log names the login and member for each sign-in. To end a
person's access, remove the member.

## Database administration

The lll web board is the interface for everyday work. The separate database
administration console can change records, collection rules and the schema,
so lll does not expose it through the board unless you enable it deliberately.
Start with `lll up --admin-ui` to make it available at the board's `/_/` path.
It requires database superuser credentials. A regular board login or workspace
Admin role does not authenticate to this console.
The option controls the board's proxy; the separate API listener retains its
own administration routes.

## Upgrade and recover

Run `lll upgrade`. On Homebrew it runs `brew upgrade lll`; other installs
print the appropriate command. If you run a server, stop it and back up its
data before upgrading. See [the upgrade guide](upgrading.md) for server-first
rollout, migration checks and restoring a backup.

Homebrew clients can update automatically. Once a day per server, lll checks the
server's version. When the server is newer, lll starts `brew upgrade lll` in
the background, prints one line on stderr and finishes your command
unchanged:

    lll: updating 1.2.0 -> 1.3.0 in the background (log: ~/.config/lll/auto-update.log). Disable: LLL_AUTO_UPDATE=0

To switch this off, set `LLL_AUTO_UPDATE=0` or put `auto_update = false` in
`~/.config/lll/lll.toml`. It is off when `CI` is set. It is also off on a
machine that runs the server: where `lll up` has run (it leaves
`board-login-url` beside the config) or where a Homebrew `lll up` is running.
There, and on every install that is not Homebrew, lll prints the warning
`... Upgrade: lll upgrade` instead. A machine that starts `lll up` with
another config directory should set `auto_update = false`.
