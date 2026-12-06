# Evidence

## Sub-features

Recording an evidence entry on an issue (a command, its exit code, optionally
one artifact file), recording one on the way to done with `issue close
--evidence`, listing an issue's entries, downloading an artifact, and the
entries in `issue view`, `issue view --raw` and `issue view --json`.

There is no board UI for evidence. The proof is the CLI and the API.

## How to get to it (user POV)

`lll issue evidence KEY --command "CMD" --exit-code N [--artifact FILE]`
records an entry. `lll issue evidence KEY` lists them, oldest first.
`lll issue view KEY` grows an `Evidence:` section, and `--json` an `evidence`
array. `lll issue close KEY --evidence "CMD" --exit-code N` records one entry
and then closes. `lll activity` shows a `recorded evidence: exit N: CMD` row
for each.

## Driving it

`scripts/test_evidence.py`, run by `scripts/e2e.sh` in team EVID. It records
an entry with a binary artifact and reads the bytes back, records a failing
run, checks the list and the view in every form, filters issues through
`evidence_via_issue`, posts a forged `member` and requires the token's member
to be stored, tries to rewrite an entry as a member and as the superuser,
reads the audit rows, closes with evidence, and closes over an open ask to
check the entry stays when the close is refused.

The server rules are in `gopb/evidence_test.go`: attribution to the proven
actor, the audit row, the stored name after the member is deleted.

By hand on a scratch board:

```sh
lll issue create "Proof" --json
lll issue evidence SCRAT-1 --command "false" --exit-code 1
lll issue evidence SCRAT-1 --command "true" --exit-code 0 --artifact out.log
lll issue view SCRAT-1 --json | jq .evidence
```

## Gotchas

**Exit code 0 is missing from the audit row.** A create's `changes` leave out
any field left at its zero value, so the row for a passing run has no
`exit_code` key. `lll activity` prints `exit 0` for that. The record itself
always carries `exit_code`.

**`exit_code` is not a required field in the schema.** PocketBase reads a
required number as nonzero, which would refuse exit code 0. The route
requires that the request sent one, and it is the only way in: a create
through the records API is refused for a superuser too.

**`issue view` does not promise an order.** It reads the entries through a
back-relation expand, which PocketBase does not sort and caps at 1000.
`lll issue evidence KEY` sorts on the server, oldest first.

**Close with evidence is two requests.** The entry is written, then the
close. A refused close leaves the entry on the issue, and the refusal names
it. Do not assert "no evidence" after a refused close.

**The view reads evidence through an expand.** `issue view` gets
`expand.evidence_via_issue` on the issue record. A read that drops it shows
no evidence and no error; `lll issue evidence KEY` reads the collection
directly and is the one to trust when the two disagree.
