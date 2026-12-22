package gopb

import (
	"fmt"
	"time"

	"github.com/pocketbase/dbx"
	"github.com/pocketbase/pocketbase/core"
)

// LLL-183: a claim is a hold, and a dead agent's hold outlived it. Until now
// the only way back was for a person to notice and run `lll issue release`,
// which is exactly the noticing an unattended fleet cannot do - so an agent
// that crashed at 2am parked its issue until someone read the board.
//
// Bot claims and labelled sessions use the shorter agent window. An
// unlabelled person claim can stand overnight.
const claimMaxAge = 24 * time.Hour
const agentClaimMaxAge = 2 * time.Hour

// Check every five minutes so the shorter window is not delayed by an hour.
const claimSweepSchedule = "*/5 * * * *"

// registerClaimExpiry runs the sweep on PocketBase's own scheduler, which is
// the reason this is server-side and not a CLI verb: it must happen whether or
// not anyone is running lll.
func registerClaimExpiry(app core.App) {
	app.Cron().MustAdd("lllExpireClaims", claimSweepSchedule, func() {
		if _, err := expireClaims(app, time.Now(), claimMaxAge); err != nil {
			app.Logger().Error("expiring stale claims", "error", err)
		}
	})
}

// expireClaims deletes stale claims using their person or agent window and returns how
// many went.
//
// It clears the issue's assignee exactly when `lll issue release` would - only
// when the assignee is still the holder - so an expired claim leaves the issue
// in the state a deliberate release would have left it in, rather than a third
// state nobody has seen before.
//
// `now` is a parameter so the test does not have to wait a day.
func expireClaims(app core.App, now time.Time, maxAge time.Duration) (int, error) {
	cutoff := now.Add(-maxAge)
	stale, err := staleClaims(app, now.Add(-min(maxAge, agentClaimMaxAge)))
	if err != nil {
		return 0, err
	}
	expired := 0
	for _, claim := range stale {
		if expireClaim(app, claim, cutoff, now) {
			expired++
		}
	}
	return expired, nil
}

// staleClaims lists the claims last vouched for before cutoff. The list is a
// snapshot read outside any transaction; expireClaim re-reads each claim.
func staleClaims(app core.App, cutoff time.Time) ([]*core.Record, error) {
	return app.FindRecordsByFilter(
		// `updated`, not `created`: renewal (LLL-535) moves it, and nothing
		// else writes a claim, so it is when the holder last vouched for it.
		"claims", "updated < {:cutoff}", "updated", 0, 0,
		dbx.Params{"cutoff": cutoff.UTC().Format("2006-01-02 15:04:05.000Z")},
	)
}

// expireClaim releases one claim from the stale snapshot and reports whether
// it went.
//
// The snapshot may be out of date (LLL-663): a renewal or a release that
// commits between the list and this transaction must win. So the claim is
// read again inside the transaction, and kept when it is gone or was renewed
// at or after cutoff. Writes serialize on PocketBase's single write
// connection, so a renewal commits either before that read, which then sees
// it, or after the delete, and then finds no claim to renew.
func expireClaim(app core.App, snapshot *core.Record, cutoff, now time.Time) bool {
	var claim, announce *core.Record
	// One transaction per claim, not one for the sweep: an issue that has
	// been deleted under its claim must not strand every later claim in a
	// rolled-back batch.
	err := app.RunInTransaction(func(tx core.App) error {
		current, err := tx.FindRecordById("claims", snapshot.Id)
		if err != nil {
			return nil // released since the snapshot
		}
		agent := current.GetString("agent") != ""
		if !agent {
			member, err := tx.FindRecordById("members", current.GetString("member"))
			if err != nil {
				return err
			}
			agent = member.GetString("kind") == botKind
		}
		effectiveCutoff := cutoff
		if agent && now.Add(-agentClaimMaxAge).After(cutoff) {
			effectiveCutoff = now.Add(-agentClaimMaxAge)
		}
		if !current.GetDateTime("updated").Time().Before(effectiveCutoff) {
			return nil // fresh or renewed since the snapshot
		}
		claim = current
		memberID := claim.GetString("member")
		// claims.issue cascades: deleting an issue deletes its claim with
		// it, so this lookup should not miss. An API delete of a claimed
		// issue is refused (registerClaimedIssueDeleteGuard, LLL-662); a
		// team delete still cascades through. A miss is tolerated anyway:
		// a sweep that errored on one orphan would keep erroring on it
		// every hour.
		if issue, err := tx.FindRecordById("issues", claim.GetString("issue")); err == nil {
			if issue.GetString("assignee") == memberID {
				issue.Set("assignee", "")
				if err := tx.Save(issue); err != nil {
					return err
				}
			}
			announce = issue
		}
		claimEventActor(claim, "", "", "system")
		return tx.Delete(claim)
	})
	if err != nil {
		app.Logger().Error("expiring a stale claim", "claim", snapshot.Id, "error", err)
		return false
	}
	if claim == nil {
		return false
	}
	// After the release commits, never inside it (LLL-452): the claim is
	// already gone, so a comment that cannot be written must not roll the
	// release back and hand the same claim to the next sweep forever.
	announceExpiry(app, announce, claim, now)
	return true
}

// announceExpiry leaves the record of a release on the issue itself (LLL-452).
//
// The first sweep on the hosted board released 123 claims and nothing said so;
// the board simply stopped reporting those issues as held. A comment is the
// cheapest honest record, and it goes only on issues somebody might still come
// back to: 119 of those 123 were holds on FINISHED work, where a note would be
// noise on an issue nobody is reading.
//
// The comment has no author. The sweep is not a member and must not mint one -
// LLL-374 is the board with 68 synthetic identities on it - so its author
// kind is system (LLL-654), and the body names the holder as storedName
// allows (LLL-633).
func announceExpiry(app core.App, issue *core.Record, claim *core.Record, now time.Time) {
	if issue == nil {
		return
	}
	switch issue.GetString("state") {
	case "done", "cancelled":
		return
	}

	holder := storedName(app, issue, claim.GetString("member"), "an unknown member")
	if holder == "" {
		holder = "an unknown member"
	}

	comments, err := app.FindCollectionByNameOrId("comments")
	if err != nil {
		app.Logger().Error("announcing a claim expiry", "claim", claim.Id, "error", err)
		return
	}
	comment := core.NewRecord(comments)
	comment.Set("issue", issue.Id)
	comment.Set("author_kind", systemAuthorKind)
	comment.Set("server_record", true)
	comment.Set("body", fmt.Sprintf(
		"Claim released automatically: %s had held it for %s with no activity on the board. "+
			"`lll issue claim` takes it again.",
		holder, roundedAge(claim.GetDateTime("created").Time(), now),
	))
	if err := app.Save(comment); err != nil {
		// Logged, not returned: the release already happened, and the caller
		// counting expiries must not learn about it from a comment failure.
		app.Logger().Error("announcing a claim expiry", "claim", claim.Id, "error", err)
	}
}

// roundedAge is how long a claim stood, in the coarsest unit that is still
// true: "25 hours", "3 days". A reader deciding whether to take the issue back
// does not need the minutes, and a precise duration in a comment invites
// arithmetic nobody asked for.
func roundedAge(created, now time.Time) string {
	hours := int(now.Sub(created).Hours())
	if hours < 48 {
		if hours == 1 {
			return "1 hour"
		}
		return fmt.Sprintf("%d hours", hours)
	}
	return fmt.Sprintf("%d days", hours/24)
}
