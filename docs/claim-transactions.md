# Claim operations

Claim acquisition and release use authenticated server operations:

| Request | JSON body | Effect |
| --- | --- | --- |
| `POST /api/lll/issues/{issue-id}/claim` | `{"member":"member-id","agent":"optional-label"}` | Acquire the exclusive claim and assign its holder in one transaction. |
| `POST /api/lll/issues/{issue-id}/release` | `{"claim_id":"observed-claim-id","agent":"","force":false,"reason":""}` | Remove that exact claim and clear assignment only if it still names the holder, in one transaction. `agent`, `force` and `reason` are optional. |
| `POST /api/lll/issues/{issue-id}/close` | `{"claim_id":"observed-claim-id or empty","agent":"","force":false,"reason":"","keep_claim":false}` | Set the issue done and release its claim under the release rule, in one transaction; the assignee is kept. `keep_claim` keeps the holder's own claim. `claim_id` is required (`""` for none); the rest are optional. |
| `POST /api/lll/issues/{issue-id}/renew` | `{"claim_id":"observed-claim-id","agent":"optional-label"}` | Restart that exact claim's expiry clock. Only the holder may renew, and a differing agent label is refused. The claim keeps its id and `created`. |
| `POST /api/lll/issues/{issue-id}/assignment` | `{"claim_id":"observed-claim-id","fields":{"assignee":"member-id"},"agent":"","force":false,"reason":"","keep_claim":false}` | Update assignment and accompanying issue fields, releasing the observed claim if assignment is cleared, or if the holder moves the issue to done or cancelled (unless `keep_claim`). `agent`, `force`, `reason` and `keep_claim` are optional. |

Members can claim only for themselves; an omitted member ID uses the
authenticated member. Superusers must name the intended member. Naming the
observed claim prevents a delayed release from deleting a replacement hold.

## Repeated acquisition and agent labels

Claiming an issue already held by the same member succeeds, retains the claim
ID and creation time, and restores assignment to that member. Another member's
claim is refused. Releasing an unclaimed issue is an error. A transaction
failure rolls back the claim, assignment and comment writes.

A claim may carry an agent label (LLL-521: `--agent NAME` or `LLL_AGENT`),
stored on the hold. The same member claiming with a different non-empty label
is refused, naming the holder's label. An empty label on either side keeps the
same-member retry above. Renewal applies the same test: a session whose label
differs from the holder's cannot renew the hold. Release treats such a session
like another member: without force it is refused, naming the holder's label;
with force it goes through, and the comment names both sessions, for example
"Alpha (agent wt-b) force-released Alpha (agent wt-a)'s claim." The label is self-asserted: it separates agents
sharing one member token, not members, and proves nothing about identity.
A label is at most 64 characters from A-Z, a-z, 0-9, `.`, `_` and `-`; empty
means no label. The claim, renew and release routes, the `agent` fields and the
CLI all refuse anything else, because the label is rendered into comments.
Comments carry the same label, and every view shows it after the author.

## Release and close

Only the holder can release a claim without force (LLL-512). Any other caller
is refused with a message that names the holder, and the claim stays. With
`"force": true`, the release goes through and writes a comment on the issue in
the same transaction: "RELEASER force-released HOLDER's claim.", followed by
the trimmed `reason` if one was given. The releaser is the comment's author. A
superuser token names no member, so it is never the holder: it needs force like
anyone else, and its comment has no author and names "An administrator". The
response's `forced` field is true when a comment was written. The CLI spelling
is `lll issue release KEY --force [--reason -]`, with the reason on stdin
when supplied.

Expiry announcements and claimed-issue edit notifications carry
`author_kind: "system"` (LLL-654), with no member author. Other comments
have `""`. Requests cannot set the field or edit a system comment. A member's
comment is always authored by that member. Comments written before this are not relabelled. Only a comment's
author may edit or delete it (a superuser still moderates), and every comment
the server writes, the forced-release record included, carries
`server_record`: no request may edit it and no member may delete it. The forced-release
comment is not system: it embeds the releaser's reason, so it stays the
releaser's, attributed and labelled like any comment. Server-written notices name a
member only when everyone who sees the issue's team may see that member;
otherwise they say "a member outside this team" (LLL-633).

Close releases the claim (D3, LLL-640). `lll issue close KEY` posts the hold
it observed to `/close`: the holder's close releases it and leaves no
comment, `--keep-claim` keeps it, and anyone else needs `--force` (CLI
spelling `lll issue close KEY --force [--reason -]`) and leaves the
forced-release comment. Only the holder may keep a claim while closing. The
assignee is kept, so a done issue still names who did it.

The same rule holds for every move into done or cancelled (the finish rule,
fleet case 07). When the holder's own write moves the issue there, the claim
is released in the transaction that saves the state and the assignee is
kept: `/close`, `/assignment` with a `fields.state`, and a native PATCH of
the issue record. Opt out with `keep_claim: true` on the claim routes, or
`?keep_claim=true` on the PATCH; a PATCH names its session label as
`?agent=LABEL`. A move by anyone else, or by another agent label on the same
token, leaves the claim alone and writes a system edit notice. The PATCH
carries no force or forced-release comment. The CLI spells it
`lll issue update KEY --state done [--keep-claim]`.

### Transition implementation

Both rules are one table (LLL-685): the from-state, the caller's hold (none,
its own, another session's, another member's) and the ask (a close, or a
move to a state, with `keep_claim` and, for a close, `force`) give the
claim's fate: untouched, released, kept, force-released or left with its
holder, or a refusal (`needs_force`, `claim_held`). The server enforces it:
`TransitionClaim` in `gopb/transition.go`, which `/close` and the finish
rule read. The client statement of the same table is `move_effect` and
`close_effect` in `src/models/transition.lis`; `src/models/transition.test.lis`
runs every row through both and fails when they disagree. The client does
not refuse or predict from it: the server checks the agent label, a
read-only member and an archived team first, so the CLI sends what was asked
and reports what the server did. Every client state write goes through
`models.transition`, and the write layer puts a state on the wire only as
the `StateWrite` it makes (`scripts/test_transition_ratchet.py`).

## Deleting a claimed issue

A claimed issue cannot be deleted (LLL-662). The issues DELETE request is
refused while a claim exists, for every caller, because the claim relation
cascades and the hold would vanish with no record. `lll issue delete KEY
--force` releases the claim first, under the release rule, then deletes. A
team deletion still cascades through its issues and claims.

## Editing a claimed issue

An edit by someone other than the holder adds a system comment if it changes
`title`, `description`, `state`, `priority` or `parent`. The comment names the
editor and every changed field. It asks the holder to re-read the issue.
The holder's own edits are silent. A different non-empty agent label on the
same member counts as another session.

The claim ID, holder and renewal clock stay intact. The comment and edit
commit together, so a failure to write the comment also fails the edit.
Expiry announcements commit after the release. Internal cascades without
an editor skip the edit notification.

## Expiry and renewal

A bot or labelled session claim expires after 2 hours without renewal.
An unlabelled person claim expires after 24 hours. The sweep runs every
five minutes and ages a claim by its `updated` time. Only a renewal moves `updated`
(LLL-535). Renewing is holder-only, like a plain release: a non-holder or
superuser is refused with a message that names the holder, and the clock does
not move. Claiming your own issue again does not renew it. The CLI spelling is
`lll issue claim KEY --renew`.

`lll take --run -- COMMAND` takes a new ready issue and runs COMMAND with
`LLL_ISSUE` naming it and `LLL_AGENT` naming the session. It renews the
observed hold immediately and every 30 minutes while the child runs. On child
exit, including failure or termination, it releases that hold without closing
the issue. Transient renewal failures retry every 15 seconds until a renewal
succeeds or the two-hour window lapses. A definitive loss or expired window
terminates the child, with a ten-second grace period before a kill, then
attempts release. A hard
kill of the wrapper itself leaves the claim for the server expiry sweep.

The forced-release comment commits with the release, unlike the expiry announcement, which is
written after its commit. A failed expiry comment must not roll back the sweep,
or the next sweep would retry the same claim forever. A forced release has a
caller that can retry, and the comment is its only record.

Direct `DELETE /api/collections/claims/records/{id}` is superuser-only
(`claims.deleteRule` is `null`), so the holder check cannot be skipped. The
expiry sweep deletes through the Go app, where collection rules do not
apply.

## Board behavior

The board displays holders on cards and issue pages. Personal member logins
claim as the authenticated member; shared board logins act as the configured
board member. A shared credential does not identify the individual person who
used it. **Release NAME's claim** submits
the claim ID rendered on that page, so an old form cannot release a replacement.
The button sends force only when the form's reason field is filled in
(LLL-662): the viewer's own claim releases without one, and anyone else's is
refused, with the refusal asking for a reason. A member login acts as that
member; the board login acts as the board's member, which the comment names,
not the person who clicked.
Archived teams show claim state without writable controls.

## Events and reconciliation

Claim events refresh the affected issue and team board independently of issue
events. This includes releases that preserve an unrelated assignee and therefore
do not update the issue record. New streams receive current snapshots on
connection; metadata refreshes preserve title/comment drafts and the separate
description boundary.

`lll watch --activity` streams issues, comments and claims for matching issues.
The default watch and existing webhook registrations stay issue-only. Register
with `lll webhook add URL --activity` for activity deliveries. Claim
acquisition, renewal and release produce their own create/update/delete events,
even without an issue update. A plain re-claim of your hold makes no write.
A claim's holder stays in `record.member`; activity `author` names the actual
actor, which can differ on forced release. Expiry is system activity. An old
server without actor metadata leaves claim attribution unknown rather than
assuming the holder released it. `scripts/test_watch_activity.py` checks live
watch and webhook delivery, attribution and project scope.

Watch remains live-only. Comments and claims do not bump `issue.updated`, so
`issue list --since` does not reconcile their missed events. Re-read comments
and claims after reconnect when current state is required; paginated
[bulk reads](cli-contract.md#bulk-current-reads) are not atomic snapshots.
For ordered retained history, use `lll activity --since CURSOR` and advance
to the last returned `seq`. [Audit-log](api.md#the-audit-log) visibility and
retention limit which history is available.

## Assignment edits

Assignment edits must include the observed claim ID; an empty string means
the caller observed no claim. A changed observation rejects the entire edit.
While a claim exists, assigning a different member is refused. Assigning the
holder preserves the claim; assigning `""` releases it, under the same rule
as `/release` (LLL-516): the holder clears it freely; another member, a
superuser, or another agent label on the holder's token is refused naming the
holder unless the request sends `"force": true`, and a forced clear writes the
same comment a forced release writes, in the same transaction. The CLI
spelling is `lll issue update KEY --assignee none --force [--reason -]`.
The board's assignee editor never sends force (LLL-662): it clears only the
viewer's own hold. The optional accompanying
fields are `title`, `description`, `state`, `priority`, `emoji`, `project`, and
`labels`. Omitted fields stay unchanged; explicit empty values and zero priority
are applied. Field validation and claim release belong to the same transaction,
so a bad title or failed deletion does not leave a partially applied edit.

The response describes the committed transition: `claim_id`, `member_id`,
`member_name`, `created`, `already_owned`, and `cleared_assignee`. Consumers
share the Lisette `claims` module rather than assembling separate record
writes. Issue request locking also coordinates these operations with native
issue PATCH and DELETE requests.

## Compatibility and retries

Deploy the updated server before distributing a client using these routes.
An older server returns 404; the CLI explains that a server upgrade is needed
and makes no fallback claim-record writes. If a connection drops after commit,
the client cannot know the result: inspect the issue or retry acquisition,
which is idempotent for the holder. A repeated release reports that the hold
is gone or has changed.

## Direct record edits

Native PocketBase record CRUD is a lower-level interface and does not compose
claim and assignment changes automatically. CLI `issue update --assignee ...`
and the board's assignee editor use the assignment operation. Edits without
assignment continue to use native PATCH. This transaction contract does not
imply that arbitrary direct record edits preserve the assignment policy, with
one exception (LLL-516): a native PATCH that moves a claimed issue's assignee
to anyone but the holder is refused unless the holder's own member sends it.
PATCH carries no force or forced-release comment. Everyone else, including
a superuser, clears through the assignment operation with force.

## Verification and decisions

Verification lives in `gopb/claims_test.go` (real database rollback and
concurrency) and `scripts/test_claims_live.py` (authenticated HTTP, competing
CLI processes, stale releases, and older-server refusal), both run by the gate.
The decision records are `transactional-claim-operations` and
`assignment-updates-check-observed-claims` on the LLL board.
