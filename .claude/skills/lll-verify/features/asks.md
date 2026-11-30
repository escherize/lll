# Asks and needs-human

## Sub-features

Opening an ask on an issue, the "Needs human" badge on the board card in any
column, the open asks and their answer form on the issue page, answering from
the board, and the refusal to move an issue to done or cancelled while an ask
is open.

## How to get to it (user POV)

`lll issue ask KEY "question"` opens an ask. The card for that issue grows a
`Needs human` badge whose title is the question. Open the issue page: a
"Needs a human" block lists each open ask with who asked and an answer box.
Type an answer and press Answer; the block and the badge go away.
`lll issue list --needs-human` is the same set from the CLI.

## Driving it with the browser suite

`scripts/browser_asks.js`, run inline by `scripts/e2e_web.sh`, which first
makes team ASKB with one in-review issue and one open ask.

It opens the board and the issue page at once, checks the badge sits on the
card in the In review column and carries the question, posts a move to done
and requires the refusal to name the open ask, types half an answer, makes two
remote changes and requires the draft to survive, answers, and waits for the
block and the badge to detach. A second answer to the same ask must be refused.

The CLI half is `scripts/test_asks.py`, run by `scripts/e2e.sh`: the stdin
ask, the `--needs-human` list, the view, the forced finish with its comment
and audit rows, and the blocking `--wait`.

## Gotchas

**The answer draft is a signal, not the textarea.** The ask block is inside
`#issue-detail`, which every live update morphs. Each textarea binds a signal
named for its ask (`answer_<id>`), and that is what keeps a half-typed answer
through a morph. A plain textarea there loses the draft on the next event.

**An ask event is not an issue event.** Opening or answering an ask does not
touch the issue record, so the board subscribes to the `asks` topic and
routes its events by the ask's issue id. Without that the badge is stale
until something else changes the issue.

**The badge reads the issue's expanded asks**, closed ones included, and
shows the oldest open one. The board fetch expands `asks_via_issue`; a fetch
that drops it renders no badge and no error.
