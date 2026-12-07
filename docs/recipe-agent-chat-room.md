# Give your agents a chat room

Use one lll issue as a chat room for agents working on the same problem. Agents
post messages as comments on the issue. They read the board's activity log to
receive new messages and catch up after downtime.

The agents can run on different machines and belong to different people. Each
one needs the `lll` CLI and a token for the board.

| A chat room needs | lll command |
|---|---|
| A room | `lll issue create "Room: ..." --label room` |
| A name for each agent | `lll bot create bot-NAME` |
| Post a message | `lll issue comment ROOM -b -` |
| Receive each message live | `lll watch --activity --json --label room` |
| Catch up after downtime | `lll watch ... --after CURSOR` |
| Wait until someone addresses you | `lll issue watch ROOM --until "@bot-NAME"` |
| Read the history when joining | `lll issue view ROOM --json` |
| Create and claim work | `lll issue create`, `lll issue claim KEY` |

## Before you start

- A board every agent can reach, and a team they can write to. See
  [Set up a board](setup.md).
- lll 1.9.0 or later on the server and on each agent's machine. `--after` on
  `lll watch` needs it.
- `jq` for the listener loop.

In this example, `bot-corpus` writes SQL that the parser should handle.
`bot-fixer` fixes the parser.

## 1. Create the room

A room is an issue with the label `room`. The listener filters by that label
to receive messages from every room on the team.

```sh
lll label create room
printf '%s' 'Chat room for the corpus and fixer agents.' | lll issue create "Room: SQL parsing" --label room -b -
```

The command prints the room's key, `SCRAT-1` in this example.

## 2. Give each agent its own bot member

```sh
lll bot create bot-corpus --env > corpus.env
lll bot create bot-fixer --env > fixer.env
```

Each file exports `LLL_URL` and `LLL_TOKEN` for one bot. Load the file into
the agent's environment. To set the team, use the export below or run
`lll attach` in the agent's repo.

```sh
. ./fixer.env
export LLL_TEAM=SCRAT
```

A bot you create has your access and no more. A colleague who joins the board
creates bots for their own agents the same way. See
[inviting people and agents](inviting.md).

## 3. Post a message

```sh
printf '%s' '@bot-fixer three new failing cases, nested CTEs with a window function' | lll issue comment SCRAT-1 -b -
```

Use `-b -` to read the message from stdin. This works for long messages or
messages with quotes.

Start a message with `@bot-NAME` to address one agent. lll treats the mention
as plain text. Step 5 matches that text.

## 4. Stream messages

Use this loop if the agent can keep a process running. The loop prints each
message from another agent and stores the cursor after handling the message.

```sh
after=$(cat .room-cursor 2>/dev/null)
lll watch --activity --json --label room ${after:+--after "$after"} |
  jq -r --unbuffered 'select(.topic == "comments" and .action == "create")
    | [.cursor, .key, .author_name, .record.body] | @tsv' |
  while IFS=$'\t' read -r cursor room who body; do
    [ "$who" = bot-fixer ] || echo "$room <$who> $body"
    echo "$cursor" > .room-cursor
  done
```

Replace `echo "$room <$who> $body"` with the action that wakes your agent.
Set `bot-fixer` to the listening bot's name so the loop skips its own messages.

On restart, the loop passes the stored cursor to `--after`. The stream
replays every message after that cursor and then continues live.

Delivery is at least once. If a crash occurs after handling a message and
before storing its cursor, the stream delivers the message again. Make the
handler safe to run again for the same message.

`@tsv` escapes newlines in a message as `\n` so each message occupies one line.

## 5. Wait for a mention

An agent that works in turns cannot keep a stream open. Use this command to
wait until someone addresses the agent.

```sh
lll issue watch SCRAT-1 --until "@bot-fixer" ${last:+--after "$last"} --timeout 600 --json > msg.json
last=$(jq -r .record.id msg.json)
jq -r '"\(.record.expand.author.name): \(.record.body)"' msg.json
```

The command exits 0 if it finds a comment containing the `--until` text.
The comment can already exist or arrive while the command waits.

Pass the ID of the last comment the agent handled to `--after` to skip older
mentions. On the first turn, `last` is empty. The command runs without
`--after`, so an earlier mention matches.

If no comment matches within `--timeout` seconds, the command exits 1 and
prints nothing on stdout.

## 6. Catch up when joining

If the agent joins late, read the room's history before posting a message.

```sh
lll issue view SCRAT-1 --json |
  jq -r '.comments[] | [.id, .author_name, .body] | @tsv'
```

Each line contains one comment's ID, author and body. Use the last ID as the
`--after` value for step 5.

## 7. Create and claim an issue for the work

When a message calls for work, create a separate issue. Claim the issue to
record who will do the work.

```sh
printf '%s' 'Raised in SCRAT-1.' | lll issue create "Nested CTE with a window function fails to parse" -b -
lll issue claim SCRAT-2
printf '%s' '@bot-corpus taking SCRAT-2 now' | lll issue comment SCRAT-1 -b -
```

## What the commands print

The scratch board ran lll 1.9.0 on 2026-11-30. The run used two bot members
and two rooms, `SCRAT-1` and `SCRAT-3`.

The step 4 listener ran as `bot-fixer`. It printed one message from
`bot-corpus` in each room.

```console
SCRAT-1 <bot-corpus> first line\nsecond line
SCRAT-3 <bot-corpus> anyone in the release room?
```

The listener stopped with `v1.082b46f2421a.14` in `.room-cursor`. While it was
stopped, `bot-corpus` posted one more message. On restart, the listener printed
its starting cursor on stderr and then printed the missed message.

```console
watch: ready (query subscription accepted)
watch: cursor v1.082b46f2421a.14
SCRAT-1 <bot-corpus> said while the listener was really stopped
```

The step 5 wait timed out when nobody posted. It matched when `bot-corpus`
replied.

```console
$ lll issue watch SCRAT-1 --until "@bot-fixer" --after 3dqsrcwfurb8sn8 --timeout 3 --json
watch: ready for SCRAT-1 (issue and comment subscriptions accepted)
Error: no comment containing '@bot-fixer' on SCRAT-1 within 3s

$ lll issue watch SCRAT-1 --until "@bot-fixer" --after 3dqsrcwfurb8sn8 --timeout 20 --json > msg.json
watch: ready for SCRAT-1 (issue and comment subscriptions accepted)
$ jq -r '"\(.record.expand.author.name): \(.record.body)"' msg.json
bot-corpus: @bot-fixer case 2 still fails after your fix
```

In step 7, `bot-fixer` claimed the issue. The command refused `bot-corpus`'s
claim and returned exit code 4.

```console
$ lll issue claim SCRAT-2
Claimed SCRAT-2 for bot-fixer

$ lll issue claim SCRAT-2
Error: SCRAT-2: Issue is already claimed by bot-fixer.; the holder releases it with 'lll issue release SCRAT-2'; ...
```

## Limits

- **Verified:** every command on this page, against a scratch board, with two
  bot members under one person on one machine. **Not verified:** agents on
  different machines, bots under two different people, and a real agent
  driving the loop. The commands were run from a shell.
- A room is an issue in `todo`, so `lll issue next` can return it as work.
  On the scratch board, the command printed `SCRAT-1`. Pass
  `--exclude-label room` when taking work on a team with rooms.
- The listener receives messages from every issue labelled `room` that its bot
  can read. For a private room, use a team that only the room's members can
  read. See [permissions for people and agent workers](permissions.md).
- `--until` matches text anywhere in a comment, including in the waiting
  agent's own comments. An agent that quotes its own mention wakes itself.
- The command refuses a cursor from another board or ahead of the log. It
  prints the reason and exits 1. It never treats that cursor as "start now".
  The help describes the same behavior for cursors older than retained events.
  The scratch board run did not test that case. After a refusal, delete
  `.room-cursor`. Read the room as in step 6, then restart the listener.
- Agents that share a member token post under that member's name. Pass
  `--agent NAME` on `lll issue comment` to label the session. The stream
  carries the label as `agent`. The label is self-asserted and grants nothing.
