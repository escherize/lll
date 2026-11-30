package gopb

import (
	"errors"
	"strings"
	"testing"

	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/router"
)

// askFixture is auditFixture with the asks collection, shaped as
// 1795100000_asks.js makes it, and the open-ask guard bound as Serve binds it.
func askFixture(t *testing.T) (core.App, string, string, string) {
	t.Helper()
	app, issueID, alpha, beta := auditFixture(t)
	issues, err := app.FindCollectionByNameOrId("issues")
	if err != nil {
		t.Fatal(err)
	}
	members, err := app.FindCollectionByNameOrId("members")
	if err != nil {
		t.Fatal(err)
	}
	asks := core.NewBaseCollection("asks")
	asks.Fields.Add(
		&core.RelationField{Name: "issue", CollectionId: issues.Id, MaxSelect: 1, Required: true, CascadeDelete: true},
		&core.TextField{Name: "question", Required: true},
		&core.RelationField{Name: "asker", CollectionId: members.Id, MaxSelect: 1},
		&core.TextField{Name: "agent"},
		&core.RelationField{Name: "for_member", CollectionId: members.Id, MaxSelect: 1},
		&core.SelectField{Name: "status", Required: true, MaxSelect: 1, Values: []string{askOpen, askAnswered, askUnanswered}},
		&core.TextField{Name: "answer"},
		&core.RelationField{Name: "answered_by", CollectionId: members.Id, MaxSelect: 1},
		&core.TextField{Name: "answered_agent"},
		&core.DateField{Name: "closed"},
		&core.AutodateField{Name: "created", OnCreate: true},
	)
	if err := app.Save(asks); err != nil {
		t.Fatal(err)
	}
	registerOpenAskGuard(app)
	return app, issueID, alpha, beta
}

func refusalCode(err error) string {
	var rejected *claimRejection
	if errors.As(err, &rejected) {
		return rejected.code
	}
	var api *router.ApiError
	if errors.As(err, &api) {
		if data, ok := api.Data["code"].(string); ok {
			return data
		}
	}
	return ""
}

// An ask records who asked and under which label; answering closes it with
// the answer and who gave it, once.
func TestAskOpensAndAnswerClosesItOnce(t *testing.T) {
	app, issueID, alpha, beta := askFixture(t)
	ask, err := openAsk(app, issueID, "Ship behind a flag?", beta, releaser{memberID: alpha, agent: "wt-a"})
	if err != nil {
		t.Fatal(err)
	}
	if ask.GetString("status") != askOpen || ask.GetString("asker") != alpha || ask.GetString("agent") != "wt-a" ||
		ask.GetString("for_member") != beta || ask.GetString("created") == "" {
		t.Fatalf("opened ask: %v", ask)
	}
	open, err := openAsks(app, issueID)
	if err != nil || len(open) != 1 {
		t.Fatalf("open asks: %d %v", len(open), err)
	}

	if _, err := answerAsk(app, "another-issue", ask.Id, "yes", releaser{memberID: beta}); err == nil {
		t.Fatal("answered an ask through an issue it is not on")
	}
	answered, err := answerAsk(app, issueID, ask.Id, "Yes, flag it.", releaser{memberID: beta, agent: "desk"})
	if err != nil {
		t.Fatal(err)
	}
	if answered.GetString("status") != askAnswered || answered.GetString("answer") != "Yes, flag it." ||
		answered.GetString("answered_by") != beta || answered.GetString("answered_agent") != "desk" || answered.GetString("closed") == "" {
		t.Fatalf("answered ask: %v", answered)
	}
	if _, err := answerAsk(app, issueID, ask.Id, "No.", releaser{memberID: alpha}); refusalCode(err) != "ask_closed" {
		t.Fatalf("second answer: %v", err)
	}
	stored, err := app.FindRecordById("asks", ask.Id)
	if err != nil || stored.GetString("answer") != "Yes, flag it." {
		t.Fatalf("a refused answer changed the ask: %v %v", stored, err)
	}
	if open, _ := openAsks(app, issueID); len(open) != 0 {
		t.Fatal("an answered ask is still open")
	}
}

func TestAskIsForAMemberThatExists(t *testing.T) {
	app, issueID, alpha, _ := askFixture(t)
	if _, err := openAsk(app, issueID, "Who decides?", "nobody000000000", releaser{memberID: alpha}); err == nil {
		t.Fatal("an ask for a missing member was accepted")
	}
	if open, _ := openAsks(app, issueID); len(open) != 0 {
		t.Fatal("a refused ask was stored")
	}
}

// Done and cancelled issues hold no open ask: one cannot be opened there.
func TestAskIsRefusedOnAFinishedIssue(t *testing.T) {
	app, issueID, alpha, _ := askFixture(t)
	setState(t, app, issueID, "done")
	if _, err := openAsk(app, issueID, "Too late?", "", releaser{memberID: alpha}); refusalCode(err) != "issue_finished" {
		t.Fatalf("ask on a done issue: %v", err)
	}
}

// A move into done or cancelled is refused while an ask is open, naming the
// question; an answered ask does not block.
func TestFinishingIsRefusedWithAnOpenAsk(t *testing.T) {
	app, issueID, alpha, beta := askFixture(t)
	ask, err := openAsk(app, issueID, "Ship behind\n a flag?", "", releaser{memberID: alpha})
	if err != nil {
		t.Fatal(err)
	}
	for _, state := range []string{"done", "cancelled"} {
		issue, err := app.FindRecordById("issues", issueID)
		if err != nil {
			t.Fatal(err)
		}
		issue.Set("state", state)
		err = app.Save(issue)
		if refusalCode(err) != "open_asks" || !strings.Contains(err.Error(), `"Ship behind a flag?"`) {
			t.Fatalf("%s with an open ask: %v", state, err)
		}
	}
	if _, err := closeIssue(app, issueID, "", releaser{memberID: alpha}, false); refusalCode(err) != "open_asks" {
		t.Fatalf("unforced close: %v", err)
	}
	if issueState(t, app, issueID) != "in-progress" {
		t.Fatal("a refused finish changed the state")
	}
	// Any other move is free: needing a human is orthogonal to progress.
	setState(t, app, issueID, "in-review")

	if _, err := answerAsk(app, issueID, ask.Id, "Yes.", releaser{memberID: beta}); err != nil {
		t.Fatal(err)
	}
	if _, err := closeIssue(app, issueID, "", releaser{memberID: alpha}, false); err != nil {
		t.Fatalf("close after the answer: %v", err)
	}
	assertComments(t, app, issueID)
}

// Force finishes over the ask: it closes unanswered, and the comment and the
// state change are both in the audit log under the forcer.
func TestForcedFinishClosesAsksUnansweredAndIsAudited(t *testing.T) {
	app, issueID, alpha, beta := askFixture(t)
	first, err := openAsk(app, issueID, "Ship behind a flag?", "", releaser{memberID: alpha, agent: "wt-a"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := openAsk(app, issueID, "Which region?", "", releaser{memberID: alpha, agent: "wt-a"}); err != nil {
		t.Fatal(err)
	}
	before := len(auditRows(t, app))
	by := releaser{memberID: beta, agent: "desk", force: true, reason: "superseded", origin: "host-b"}
	if _, err := closeIssue(app, issueID, "", by, false); err != nil {
		t.Fatal(err)
	}
	if issueState(t, app, issueID) != "done" {
		t.Fatal("forced close left the issue open")
	}
	stored, err := app.FindRecordById("asks", first.Id)
	if err != nil || stored.GetString("status") != askUnanswered || stored.GetString("closed") == "" || stored.GetString("answer") != "" {
		t.Fatalf("forced-over ask: %v %v", stored, err)
	}
	if open, _ := openAsks(app, issueID); len(open) != 0 {
		t.Fatal("a forced finish left an ask open")
	}
	want := "Beta (agent desk) moved this issue to done with 2 open asks unanswered:\n\n- \"Ship behind a flag?\"\n- \"Which region?\"\n\nReason: superseded"
	assertComments(t, app, issueID, beta+": "+want)

	rows := auditRows(t, app)[before:]
	if len(rows) != 2 {
		t.Fatalf("audit rows of the forced close: %+v", rows)
	}
	comment, issue := rows[0], rows[1]
	if comment.collection != "comments" || comment.action != "create" || comment.actor != beta || comment.agent != "desk" ||
		comment.changes["body"].To != want {
		t.Fatalf("comment row: %+v", comment)
	}
	if issue.collection != "issues" || issue.action != "update" || issue.actor != beta || issue.origin != "host-b" ||
		issue.changes["state"].From != "in-progress" || issue.changes["state"].To != "done" {
		t.Fatalf("issue row: %+v", issue)
	}
}

// The asker and the answerer are whoever the route proved, never a member
// id the request named: the write authority stamps it (issueWriteScope.stamp).
func TestAskAndAnswerAreAttributedToTheProvenActor(t *testing.T) {
	f, issue, re := authorityFixture(t)
	asks := core.NewBaseCollection("asks")
	asks.Fields.Add(&core.TextField{Name: "issue"}, &core.TextField{Name: "question"}, &core.TextField{Name: "asker"},
		&core.TextField{Name: "agent"}, &core.TextField{Name: "for_member"}, &core.TextField{Name: "status"},
		&core.TextField{Name: "answer"}, &core.TextField{Name: "answered_by"}, &core.TextField{Name: "answered_agent"},
		&core.DateField{Name: "closed"})
	if err := f.app.Save(asks); err != nil {
		t.Fatal(err)
	}
	forged := releaser{memberID: f.other.Id, agent: "worker"}
	ask, err := withWritableIssue(re, func(proof writableIssue) (*core.Record, error) {
		return proof.ask("Who decides?", "", forged)
	})
	if err != nil {
		t.Fatal(err)
	}
	if ask.GetString("asker") != f.human.Id || ask.GetString("agent") != "worker" || ask.GetString("issue") != issue.Id {
		t.Fatalf("ask attribution: %v", ask)
	}
	answered, err := withWritableIssue(re, func(proof writableIssue) (*core.Record, error) {
		return proof.answer(ask.Id, "You do.", forged)
	})
	if err != nil || answered.GetString("answered_by") != f.human.Id {
		t.Fatalf("answer attribution: %v %v", answered, err)
	}
	// A member who cannot see the issue's team gets no authority to ask.
	f.human.Set("scope", "teams")
	f.human.Set("teams", []string{f.beta})
	if err := f.app.Save(f.human); err != nil {
		t.Fatal(err)
	}
	if _, err := withWritableIssue(re, func(proof writableIssue) (*core.Record, error) {
		return proof.ask("Hidden?", "", releaser{})
	}); err == nil {
		t.Fatal("a member outside the team asked")
	}
}
