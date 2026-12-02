# Wake a coordinator and resume after a crash

Run one coordinator process that reacts when a worker claims an issue, moves
it to in-review, closes it, comments on it or releases its claim. The
coordinator reads the board's activity log as a stream, so it does not poll.
It stores a cursor after each event. After a crash or a reboot it continues
from that cursor and receives every event written while it was down.

This is for someone who runs several agent workers on one project and wants a
process that dispatches reviews, reassigns released work or reports progress.
For agents that talk to each other on one issue, see
[Give your agents a chat room](recipe-agent-chat-room.md).

| A coordinator needs | lll command |
|---|---|
| Its own name, and one per worker | `lll bot create bot-NAME --env` |
| Every work event, live | `lll watch --activity --json --project NAME` |
| What happened, and who did it | the event's `topic`, `action`, `changes`, `author_name` |
| To continue after a crash | `lll watch ... --after CURSOR` |
| A reaction that is safe to repeat | `lll issue comment KEY --idempotency-key K` |
| The current state after a refused cursor | `lll issue list`, `lll claim list` |
| To run from cron instead | `lll activity --since SEQ --json` |

## Before you start

- A board the coordinator and the workers can reach, and a team they can
  write to. See [Set up a board](setup.md).
- lll 1.9.0 or later on the server and on the coordinator's machine.
  `--after` on `lll watch` needs it.
- `bash` and `jq` for the loop.

In this example, the team is `SCRAT` and the project is `Importer`.
`bot-coord` coordinates. `bot-build` and `bot-review` are workers.

## 1. Give the coordinator and each worker a bot member

The person who runs the board creates the bots, and the project and issues
for this example:

```sh
lll bot create bot-coord --env > coord.env
lll bot create bot-build --env > build.env
lll bot create bot-review --env > review.env
lll project create Importer
lll issue create "Parse quoted newlines in the CSV" --project Importer
lll issue create "Report row counts after an import" --project Importer
```

Each file exports `LLL_URL` and `LLL_TOKEN` for one bot. In the coordinator's
shell, run `. ./coord.env` and `export LLL_TEAM=SCRAT`.

Each event names the member who made the write. Separate bots let the
coordinator tell the workers apart and skip its own writes.

## 2. Know the events a worker's commands produce

`lll watch --activity --json --project Importer` prints one JSON object per
line. In the run for this page, the workers' commands produced these events:

| Worker command | `topic` `action` | `changes` |
|---|---|---|
| `lll issue claim KEY` | `claims` `create`, then `issues` `update` | `assignee`, on the update |
| `lll issue start KEY` | `issues` `update` | `state`: `todo` to `in-progress` |
| `lll issue update KEY --state in-review` | `issues` `update` | `state`: `in-progress` to `in-review` |
| `lll issue comment KEY -b "..."` | `comments` `create` | `body` |
| `lll issue release KEY` | `claims` `delete`, then `issues` `update` | `assignee` cleared |
| `lll issue close KEY` | `claims` `delete`, then `issues` `update` | `state`: `in-review` to `done` |

Each event also carries `cursor`, `seq`, `key`, `author_name`, `author_kind`
and `record`. `changes` holds each changed field as `{"from": ..., "to": ...}`.
Dispatch on `changes`. On an update, `record` is the issue as it is when the
event is read. A replayed event shows the issue's current state there.

## 3. Write the loop

Save this as `coordinator.sh`. It dispatches on `topic`, `action` and the new
state. It stores the cursor after it has handled the event.

```sh
#!/bin/bash
set -o pipefail
me=bot-coord
after=$(cat .coord-cursor 2>/dev/null)
lll watch --activity --json --project Importer ${after:+--after "$after"} |
  jq -r --unbuffered '[.cursor, .topic, .action, (.changes.state.to // "-"),
    .key, .author_name, (.record.body // "-")] | @tsv' |
  while IFS=$'\t' read -r cursor topic action state key who body; do
    case "$topic/$action/$state" in
      claims/create/*)   echo "$key claimed by $who" ;;
      claims/delete/*)   echo "$key claim released by $who" ;;
      issues/update/in-review)
        echo "$key in review, asking bot-review"
        lll issue comment "$key" --idempotency-key "review-$cursor" \
          -b "@bot-review $key is ready for review" < /dev/null ;;
      issues/update/done) echo "$key closed by $who" ;;
      comments/create/*)  [ "$who" = "$me" ] || echo "$key <$who> $body" ;;
    esac
    echo "$cursor" > .coord-cursor
  done
```

Replace each `echo` with the action that wakes your coordinator. Events that
match no case, such as an assignee change, still advance the cursor. The
`comments` case skips `bot-coord`, because the coordinator's own review
request comes back on the stream.

## 4. Restart it after a crash

Run the same script again. It passes the stored cursor to `--after`. The
stream first prints every matching event after that cursor, in order, and
then continues live.

```sh
bash coordinator.sh
```

Without a stored cursor, the stream starts at the newest event. `lll watch`
prints the cursor it starts from on stderr.

Before a restart, make sure the old pipeline is gone. Killing the script's
own process leaves `lll watch`, `jq` and the loop running, and they keep
handling events and writing `.coord-cursor`. Stop the `lll watch` process, or
the whole process group, and check with `pgrep -f "lll watch"`.

Delivery is at least once. If the coordinator crashes after it handles an
event and before it stores the cursor, the stream delivers that event again.
Make each handler safe to run twice. The review request uses
`--idempotency-key "review-$cursor"`. The key is the same on a redelivery, so
the second run reuses the first comment.

## 5. Recover from a refused cursor

`lll watch` refuses a cursor from another board, a cursor ahead of the log and
a malformed cursor. It prints the reason and exits 1, or 2 when malformed. It
does not start from "now". With `set -o pipefail`, the script exits with the
same code. To recover, delete the cursor and read the state the coordinator
depends on. Then start the script again.

```sh
rm .coord-cursor
lll issue list --project Importer
lll claim list --project Importer
bash coordinator.sh
```

## 6. Run from cron instead

A coordinator that runs on a schedule cannot hold a stream open.
`lll activity` reads the same log one page at a time and exits.

```sh
#!/bin/bash
set -o pipefail
since=$(cat .coord-seq 2>/dev/null)
lll activity --project Importer --json ${since:+--since "$since"} |
  jq -r '.items[] | [.seq, .collection, .action,
    (.changes.state.to // "-"), "SCRAT-\(.number)"] | @tsv' |
  while IFS=$'\t' read -r seq topic action state key; do
    echo "$seq $key $topic/$action/$state"
    echo "$seq" > .coord-seq
  done
```

With no `.coord-seq`, the first run reads from the start of the log, where
the stream starts at the newest event. Write the current `seq` to the file
before the first run if old events must not fire handlers.

The field names differ from the stream. `collection` replaces `topic`.
`actor` is a member ID and the event has no name field. `number` replaces
`key`. `--since` takes the whole number in `seq`, not a `v1.` cursor. One run
reads at most 100 events, or `--limit N` up to 500.

## What the commands print

The scratch board ran lll 1.9.0 on 2026-11-30, with the three bots above and
two issues in `Importer`. A third issue, `SCRAT-3`, was outside the project.

`bot-build` claimed, started and commented on `SCRAT-1` and moved it to
in-review. `bot-review` claimed and released `SCRAT-2`. `bot-build` commented
on `SCRAT-3`. The coordinator printed nothing for `SCRAT-3`.

```console
$ bash coordinator.sh
watch: ready (query subscription accepted)
watch: cursor v1.ce97afe82fe1.3
SCRAT-1 claimed by bot-build
SCRAT-1 <bot-build> Parser handles the quoted newline, tests added
SCRAT-1 in review, asking bot-review
Commented on SCRAT-1 as bot-coord
SCRAT-2 claimed by bot-review
SCRAT-2 claim released by bot-review
```

`kill -9` on every process in the pipeline stopped the coordinator with
`v1.ce97afe82fe1.13` in `.coord-cursor`. While it was stopped, `bot-review`
commented on `SCRAT-1` and `bot-build` closed it. The restart printed the three
missed events.

```console
$ bash coordinator.sh
watch: ready (query subscription accepted)
watch: cursor v1.ce97afe82fe1.13
SCRAT-1 <bot-review> Approved, the fixture covers CRLF too
SCRAT-1 claim released by bot-build
SCRAT-1 closed by bot-build
```

To force a redelivery, the run stopped the coordinator and wrote the older
cursor `v1.ce97afe82fe1.7` to `.coord-cursor`. The restart handled the
in-review event again, then printed five more lines for replayed events, cut
here. `SCRAT-1`
still had one review request.

```console
$ bash coordinator.sh
watch: ready (query subscription accepted)
watch: cursor v1.ce97afe82fe1.7
SCRAT-1 in review, asking bot-review
Reused the comment on SCRAT-1 as bot-coord
SCRAT-2 claimed by bot-review
...
$ lll issue view SCRAT-1 --json | jq -r '.comments[] | [.author_name, .body] | @tsv'
bot-build	Parser handles the quoted newline, tests added
bot-coord	@bot-review SCRAT-1 is ready for review
bot-review	Approved, the fixture covers CRLF too
```

The first two refused cursors exited 1. A malformed one, `--after 13`,
exited 2.

```console
$ lll watch --activity --json --after v1.ce97afe82fe1.9999
Error: cursor v1.ce97afe82fe1.9999 is ahead of this board's activity log, which ends at 17: the log was restored or reset; start without --after and re-read the state you depend on
$ lll watch --activity --json --after v1.000000000000.5
Error: cursor v1.000000000000.5 belongs to another board's activity log (this one is ce97afe82fe1); start without --after and re-read the state you depend on
```

After `bot-build` took `SCRAT-2` through the same steps, the cron script ran
twice with 17 in `.coord-seq`. The first run printed events 18 to 27, cut
here. The second run printed nothing. Both exited 0.

```console
$ bash cron-coordinator.sh
18 SCRAT-2 claims/create/-
19 SCRAT-2 issues/update/-
20 SCRAT-2 issues/update/in-review
...
27 SCRAT-2 issues/update/done
```

## Limits

- **Verified:** every command on this page, against a scratch board, with
  three bot members under one person on one machine, and a coordinator
  stopped with `kill -9`. **Not verified:** a machine restart, a server
  restart under a running stream, a cursor that points before deleted log
  rows, and the cron script under cron. The scripts were run from a shell.
- `--project`, `--label` and `--state` narrow the stream. lll judges
  `--label` and `--state` against the issue as it is when the event is read.
  An update that moves the issue out of the filter emits nothing. Under
  `--state in-review`, the stream carried the move into in-review and the
  comments that followed. It did not carry the claim release or the move to
  done. Under `--label needs-coord`, it did not carry the label's removal.
- For the same reason, a filtered replay can be empty. After `SCRAT-2` reached
  done, `lll watch --activity --json --state in-review --after CURSOR` printed
  no events for the time it had spent in review. A coordinator that must see
  every transition filters by `--project` only and selects in the loop.
- Without `--activity`, the stream carries issue events only. The run's plain
  `lll watch --json --project Importer` printed no claim or comment events.
- The idempotency key covers a redelivery of one event, not a second move
  into in-review. An issue moved to in-review, back to in-progress and to
  in-review again got two review requests, one for each event.
- After the recovery in step 5, `.coord-cursor` does not exist until the
  first event is handled. A crash before then starts at the newest event
  again.
- `lll activity --since 9999`, ahead of the log, printed `no activity after
  9999` on stderr and exited 0. It does not refuse a cursor as `lll watch` does.
  After a board restore, the cron script would wait without an error.
- The cron script builds the key from the team key and `number`, so it fits
  one team.
