package gopb

import (
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/pocketbase/dbx"
	"github.com/pocketbase/pocketbase/core"
)

// An unlabelled person hold older than 24 hours frees itself, and leaves the issue in
// the state a deliberate `lll issue release` would have left it in.
func TestExpireClaimsReleasesOnlyTheStaleOnes(t *testing.T) {
	app, issueID, alpha, _ := claimFixture(t)
	if _, err := acquireClaim(app, issueID, alpha, ""); err != nil {
		t.Fatal(err)
	}
	assertClaimState(t, app, issueID, alpha, alpha)

	// A claim made a minute ago is not stale, however often the sweep runs.
	expired, err := expireClaims(app, time.Now(), claimMaxAge)
	if err != nil {
		t.Fatal(err)
	}
	if expired != 0 {
		t.Fatalf("a fresh claim was expired: %d", expired)
	}
	assertClaimState(t, app, issueID, alpha, alpha)

	// The same claim, judged from a day and a minute later. Time is a
	// parameter precisely so this does not have to wait.
	expired, err = expireClaims(app, time.Now().Add(claimMaxAge+time.Minute), claimMaxAge)
	if err != nil {
		t.Fatal(err)
	}
	if expired != 1 {
		t.Fatalf("expected one expiry, got %d", expired)
	}
	// No claim, no assignee - and the rest of the issue untouched.
	assertClaimState(t, app, issueID, "", "")
}

// The assignee is cleared only when it is still the holder, exactly as
// releaseClaim decides it. Someone else's assignment is not the claim's to
// undo, and an expiry that cleared it would quietly unassign real work.
func TestExpireClaimsLeavesAnotherMembersAssignment(t *testing.T) {
	app, issueID, alpha, beta := claimFixture(t)
	if _, err := acquireClaim(app, issueID, alpha, ""); err != nil {
		t.Fatal(err)
	}
	issue, err := app.FindRecordById("issues", issueID)
	if err != nil {
		t.Fatal(err)
	}
	issue.Set("assignee", beta)
	if err := app.Save(issue); err != nil {
		t.Fatal(err)
	}

	expired, err := expireClaims(app, time.Now().Add(claimMaxAge+time.Minute), claimMaxAge)
	if err != nil {
		t.Fatal(err)
	}
	if expired != 1 {
		t.Fatalf("expected one expiry, got %d", expired)
	}
	assertClaimState(t, app, issueID, "", beta)
}

// The sweep is registered on PocketBase's own scheduler, so it runs whether or
// not anyone is running lll. Asserted by id, because a typo in the schedule
// would otherwise be invisible until a claim failed to expire a day later.
func TestClaimExpiryIsScheduled(t *testing.T) {
	app, _, _, _ := claimFixture(t)
	registerClaimExpiry(app)
	var found *struct{}
	for _, job := range app.Cron().Jobs() {
		if job.Id() == "lllExpireClaims" {
			found = &struct{}{}
			if job.Expression() != claimSweepSchedule {
				t.Fatalf("wrong schedule: %s", job.Expression())
			}
		}
	}
	if found == nil {
		t.Fatal("the claim sweep is not on the scheduler")
	}
}

// LLL-452: the release leaves a record on the issue. The first sweep on the
// hosted board freed 123 claims and nothing anywhere said so.
func TestExpiredClaimIsAnnouncedOnAnOpenIssue(t *testing.T) {
	app, issueID, alpha, _ := claimFixture(t)
	if _, err := acquireClaim(app, issueID, alpha, ""); err != nil {
		t.Fatal(err)
	}
	if _, err := expireClaims(app, time.Now().Add(claimMaxAge+time.Minute), claimMaxAge); err != nil {
		t.Fatal(err)
	}
	comments, err := app.FindAllRecords("comments")
	if err != nil {
		t.Fatal(err)
	}
	if len(comments) != 1 {
		t.Fatalf("expected one comment, got %d", len(comments))
	}
	body := comments[0].GetString("body")
	// It names the holder, because the comment itself has no author: the
	// sweep is not a member and must not mint one.
	if !strings.Contains(body, "Alpha") {
		t.Fatalf("the comment does not name the holder: %s", body)
	}
	if !strings.Contains(body, "24 hours") {
		t.Fatalf("the comment does not say how long it stood: %s", body)
	}
	if comments[0].GetString("author") != "" {
		t.Fatal("the sweep attributed its comment to a member")
	}
	// LLL-654: authorless is not "the human's"; the kind says who wrote it.
	if comments[0].GetString("author_kind") != "system" || !comments[0].GetBool("server_record") {
		t.Fatal("the sweep's comment is not marked as the server's")
	}
	if comments[0].GetString("issue") != issueID {
		t.Fatal("the comment landed on the wrong issue")
	}
}

// LLL-633: a holder not every reader of the issue may see is not named.
func TestExpiredClaimOfAHiddenHolderIsAnnouncedWithoutTheName(t *testing.T) {
	app, issueID, _, beta := claimFixture(t)
	hidden, err := app.FindRecordById("members", beta)
	if err != nil {
		t.Fatal(err)
	}
	hidden.Set("scope", "")
	if err := app.Save(hidden); err != nil {
		t.Fatal(err)
	}
	if _, err := acquireClaim(app, issueID, beta, ""); err != nil {
		t.Fatal(err)
	}
	if _, err := expireClaims(app, time.Now().Add(claimMaxAge+time.Minute), claimMaxAge); err != nil {
		t.Fatal(err)
	}
	comments, err := app.FindAllRecords("comments")
	if err != nil || len(comments) != 1 {
		t.Fatalf("comments: %d %v", len(comments), err)
	}
	body := comments[0].GetString("body")
	if strings.Contains(body, "Beta") || !strings.Contains(body, "a member outside this team had held it") {
		t.Fatalf("the comment names a hidden holder: %s", body)
	}
}

// Finished work gets none: 119 of the first sweep's 123 releases were holds on
// done issues, and a note there is noise on something nobody is reading.
func TestExpiredClaimOnFinishedWorkIsNotAnnounced(t *testing.T) {
	for _, state := range []string{"done", "cancelled"} {
		app, issueID, alpha, _ := claimFixture(t)
		issue, err := app.FindRecordById("issues", issueID)
		if err != nil {
			t.Fatal(err)
		}
		issue.Set("state", state)
		if err := app.Save(issue); err != nil {
			t.Fatal(err)
		}
		if _, err := acquireClaim(app, issueID, alpha, ""); err != nil {
			t.Fatal(err)
		}
		expired, err := expireClaims(app, time.Now().Add(claimMaxAge+time.Minute), claimMaxAge)
		if err != nil {
			t.Fatal(err)
		}
		if expired != 1 {
			t.Fatalf("%s: the claim was not released: %d", state, expired)
		}
		comments, err := app.FindAllRecords("comments")
		if err != nil {
			t.Fatal(err)
		}
		if len(comments) != 0 {
			t.Fatalf("%s: expected no comment, got %d", state, len(comments))
		}
	}
}

// The release is the half that must not be undone by the half that records it.
func TestAnnouncementFailureDoesNotUndoTheRelease(t *testing.T) {
	app, issueID, alpha, _ := claimFixture(t)
	if _, err := acquireClaim(app, issueID, alpha, ""); err != nil {
		t.Fatal(err)
	}
	// A comment collection that refuses every write, which is the shape of any
	// announcement failure: a validation rule, a hook, a full disk.
	app.OnRecordCreate("comments").BindFunc(func(e *core.RecordEvent) error {
		return errors.New("injected comment failure")
	})
	expired, err := expireClaims(app, time.Now().Add(claimMaxAge+time.Minute), claimMaxAge)
	if err != nil {
		t.Fatal(err)
	}
	if expired != 1 {
		t.Fatalf("a failed announcement changed the expiry count: %d", expired)
	}
	// Gone for good: a release that rolled back here would hand the same claim
	// to the next sweep, every hour, forever.
	assertClaimState(t, app, issueID, "", "")
}

// backdateClaim ages a hold by writing its timestamps directly, because the
// autodates cannot be set through a record save.
func backdateClaim(t *testing.T, app core.App, claimID string, age time.Duration) {
	t.Helper()
	stamp := time.Now().Add(-age).UTC().Format("2006-01-02 15:04:05.000Z")
	if _, err := app.DB().NewQuery("UPDATE claims SET created = {:s}, updated = {:s} WHERE id = {:id}").
		Bind(dbx.Params{"s": stamp, "id": claimID}).Execute(); err != nil {
		t.Fatal(err)
	}
}

// LLL-535: a renewed hold survives the sweep that would have expired it, and
// keeps its id and `created` - release names the observed id, so a renewal
// that replaced the claim would break every open page's next release.
func TestRenewedClaimSurvivesTheSweep(t *testing.T) {
	app, issueID, alpha, _ := claimFixture(t)
	held, err := acquireClaim(app, issueID, alpha, "")
	if err != nil {
		t.Fatal(err)
	}
	backdateClaim(t, app, held.ClaimID, claimMaxAge-time.Hour)
	before, _ := currentClaim(app, issueID)

	renewed, err := renewClaim(app, issueID, held.ClaimID, releaser{memberID: alpha, agent: ""})
	if err != nil {
		t.Fatal(err)
	}
	if renewed.ClaimID != held.ClaimID || renewed.Created != before.GetString("created") {
		t.Fatalf("renewal replaced the claim: %#v", renewed)
	}

	// Two hours on, the claim is 25 hours old but was vouched for 2 hours ago.
	expired, err := expireClaims(app, time.Now().Add(2*time.Hour), claimMaxAge)
	if err != nil {
		t.Fatal(err)
	}
	if expired != 0 {
		t.Fatalf("a renewed claim was expired: %d", expired)
	}
	assertClaimState(t, app, issueID, alpha, alpha)

	// Renewal restarts the clock; it does not stop it.
	expired, err = expireClaims(app, time.Now().Add(claimMaxAge+time.Minute), claimMaxAge)
	if err != nil || expired != 1 {
		t.Fatalf("expected the renewed claim to expire a day later: %d %v", expired, err)
	}
}

// The control for the test above: the same backdated hold, not renewed, goes.
func TestUnrenewedClaimExpiresOnSchedule(t *testing.T) {
	app, issueID, alpha, _ := claimFixture(t)
	held, err := acquireClaim(app, issueID, alpha, "")
	if err != nil {
		t.Fatal(err)
	}
	backdateClaim(t, app, held.ClaimID, claimMaxAge-time.Hour)
	expired, err := expireClaims(app, time.Now().Add(2*time.Hour), claimMaxAge)
	if err != nil || expired != 1 {
		t.Fatalf("expected the unrenewed claim to expire: %d %v", expired, err)
	}
}

// LLL-663: the sweep lists stale claims, then expires each in its own
// transaction. A renewal that lands between the two must win: the claim is
// kept, still assigned, and no expiry comment is written.
func TestRenewBetweenSweepListAndDeleteKeepsTheClaim(t *testing.T) {
	app, issueID, alpha, _ := claimFixture(t)
	held, err := acquireClaim(app, issueID, alpha, "")
	if err != nil {
		t.Fatal(err)
	}
	backdateClaim(t, app, held.ClaimID, claimMaxAge+time.Hour)
	now := time.Now()
	cutoff := now.Add(-claimMaxAge)

	stale, err := staleClaims(app, cutoff)
	if err != nil || len(stale) != 1 || stale[0].Id != held.ClaimID {
		t.Fatalf("expected the backdated claim in the stale list: %v %v", stale, err)
	}
	if _, err := renewClaim(app, issueID, held.ClaimID, releaser{memberID: alpha, agent: ""}); err != nil {
		t.Fatal(err)
	}
	if expireClaim(app, stale[0], cutoff, now) {
		t.Fatal("the sweep expired a claim renewed after it listed it")
	}
	assertClaimState(t, app, issueID, alpha, alpha)
	comments, err := app.FindRecordsByFilter("comments", "issue = {:issue}", "", 0, 0, dbx.Params{"issue": issueID})
	if err != nil || len(comments) != 0 {
		t.Fatalf("a kept claim must not be announced as released: %d %v", len(comments), err)
	}

	// The control: the same snapshot without a renewal still expires.
	backdateClaim(t, app, held.ClaimID, claimMaxAge+time.Hour)
	if !expireClaim(app, stale[0], cutoff, now) {
		t.Fatal("an unrenewed stale claim was kept")
	}
	assertClaimState(t, app, issueID, "", "")
}

// Only the holder renews, only the hold it observed, and only a hold that
// exists. Each refusal changes nothing.
func TestRenewRefusesAllButTheHolder(t *testing.T) {
	app, issueID, alpha, beta := claimFixture(t)
	if _, err := renewClaim(app, issueID, "anything", releaser{memberID: alpha, agent: ""}); err == nil || !strings.Contains(err.Error(), "is not claimed") {
		t.Fatalf("renewing an unclaimed issue: %v", err)
	}
	held, err := acquireClaim(app, issueID, alpha, "")
	if err != nil {
		t.Fatal(err)
	}
	backdateClaim(t, app, held.ClaimID, time.Hour)
	before, _ := currentClaim(app, issueID)

	var rejected *claimRejection
	if _, err := renewClaim(app, issueID, held.ClaimID, releaser{memberID: beta, agent: ""}); !errors.As(err, &rejected) || !strings.Contains(err.Error(), "held by Alpha") {
		t.Fatalf("a non-holder renewed: %v", err)
	}
	if _, err := renewClaim(app, issueID, held.ClaimID, releaser{memberID: "", agent: ""}); !errors.As(err, &rejected) {
		t.Fatalf("a superuser (no member) renewed: %v", err)
	}
	if _, err := renewClaim(app, issueID, "stale-id", releaser{memberID: alpha, agent: ""}); err == nil || !strings.Contains(err.Error(), "claim changed") {
		t.Fatalf("a stale claim id renewed: %v", err)
	}
	after, _ := currentClaim(app, issueID)
	if after.GetString("updated") != before.GetString("updated") {
		t.Fatal("a refused renewal moved the clock")
	}
	assertClaimState(t, app, issueID, alpha, alpha)
}

// LLL-521: renewing vouches for the hold, so a sibling agent on the holder's
// token cannot renew another label's claim. The same label or no label on
// either side renews, matching acquireClaim's idempotency.
func TestRenewRefusesADifferentAgentLabel(t *testing.T) {
	app, issueID, alpha, _ := claimFixture(t)
	held, err := acquireClaim(app, issueID, alpha, "wt-a")
	if err != nil {
		t.Fatal(err)
	}
	backdateClaim(t, app, held.ClaimID, time.Hour)
	before, _ := currentClaim(app, issueID)

	var rejected *claimRejection
	if _, err := renewClaim(app, issueID, held.ClaimID, releaser{memberID: alpha, agent: "wt-b"}); !errors.As(err, &rejected) ||
		err.Error() != "the claim is held by Alpha (agent wt-a); only the holder renews it" {
		t.Fatalf("a different agent label renewed: %v", err)
	}
	after, _ := currentClaim(app, issueID)
	if after.GetString("updated") != before.GetString("updated") {
		t.Fatal("a refused renewal moved the clock")
	}
	for _, agent := range []string{"wt-a", ""} {
		renewed, err := renewClaim(app, issueID, held.ClaimID, releaser{memberID: alpha, agent: agent})
		if err != nil || renewed.Agent != "wt-a" {
			t.Fatalf("renew with %q: %#v %v", agent, renewed, err)
		}
	}
}

func TestAgentClaimExpiryWindow(t *testing.T) {
	for _, tc := range []struct {
		name, kind, label string
		expires           bool
	}{
		{"bot", botKind, "", true},
		{"labelled-person", "person", "session", true},
		{"unlabelled-person", "person", "", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			app, issueID, holder, _ := claimFixture(t)
			member, err := app.FindRecordById("members", holder)
			if err != nil {
				t.Fatal(err)
			}
			member.Set("kind", tc.kind)
			if err := app.Save(member); err != nil {
				t.Fatal(err)
			}
			if _, err := acquireClaim(app, issueID, holder, tc.label); err != nil {
				t.Fatal(err)
			}
			now := time.Now()
			if n, err := expireClaims(app, now.Add(119*time.Minute), claimMaxAge); n != 0 || err != nil {
				t.Fatalf("expired early: %d %v", n, err)
			}
			n, err := expireClaims(app, now.Add(121*time.Minute), claimMaxAge)
			if err != nil || (n == 1) != tc.expires {
				t.Fatalf("wrong expiry at 2h: %d %v", n, err)
			}
			if tc.expires {
				assertClaimState(t, app, issueID, "", "")
			} else {
				assertClaimState(t, app, issueID, holder, holder)
				if n, err := expireClaims(app, now.Add(25*time.Hour), claimMaxAge); n != 1 || err != nil {
					t.Fatalf("person claim did not expire: %d %v", n, err)
				}
			}
		})
	}
}

func TestAgentRenewalRestartsShortWindow(t *testing.T) {
	app, issueID, holder, _ := claimFixture(t)
	by := releaser{memberID: holder, agent: "worker"}
	held, err := acquireClaim(app, issueID, holder, by.agent, by)
	if err != nil {
		t.Fatal(err)
	}
	backdateClaim(t, app, held.ClaimID, agentClaimMaxAge-time.Minute)
	if _, err := renewClaim(app, issueID, held.ClaimID, by); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	if n, err := expireClaims(app, now.Add(time.Minute), claimMaxAge); n != 0 || err != nil {
		t.Fatalf("renewal did not restart the short window: %d %v", n, err)
	}
	if n, err := expireClaims(app, now.Add(agentClaimMaxAge+time.Minute), claimMaxAge); n != 1 || err != nil {
		t.Fatalf("renewed agent hold did not expire: %d %v", n, err)
	}
}
