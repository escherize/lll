package gopb

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/pocketbase/pocketbase/apis"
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
		&core.TextField{Name: "asker_name"}, &core.TextField{Name: "answered_by_name"},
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
		ask.GetString("asker_name") != "Alpha" ||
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
		answered.GetString("answered_by") != beta || answered.GetString("answered_by_name") != "Beta" ||
		answered.GetString("answered_agent") != "desk" || answered.GetString("closed") == "" {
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
	// Force alone is not enough over an open ask: it owes a reason, and the
	// refusal names the asks, so a bare force never closes one silently.
	bare := releaser{memberID: beta, agent: "desk", force: true, origin: "host-b"}
	_, err = closeIssue(app, issueID, "", bare, false)
	if refusalCode(err) != "open_asks" || !strings.Contains(err.Error(), "needs a reason") ||
		!strings.Contains(err.Error(), `"Ship behind a flag?"`) || !strings.Contains(err.Error(), `"Which region?"`) {
		t.Fatalf("forced close without a reason: %v", err)
	}
	if open, _ := openAsks(app, issueID); len(open) != 2 || issueState(t, app, issueID) != "in-progress" {
		t.Fatal("a refused force changed the issue or its asks")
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
	want := "Beta (agent desk) forced this issue to done with 2 open asks unanswered:\n\n- \"Ship behind a flag?\"\n- \"Which region?\"\n\nReason: superseded"
	assertComments(t, app, issueID, beta+": "+want)

	// Each ask's change to unanswered, then the comment, then the close.
	rows := auditRows(t, app)[before:]
	if len(rows) != 4 {
		t.Fatalf("audit rows of the forced close: %+v", rows)
	}
	for _, row := range rows[:2] {
		if row.collection != "asks" || row.action != "update" || row.actor != beta || row.agent != "desk" || row.origin != "host-b" ||
			row.changes["status"].From != askOpen || row.changes["status"].To != askUnanswered {
			t.Fatalf("forced ask row: %+v", row)
		}
	}
	comment, issue := rows[2], rows[3]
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
		&core.TextField{Name: "asker_name"}, &core.TextField{Name: "answered_by_name"},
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
	// The asker's own answer is refused, whatever member the request names.
	if _, err := withWritableIssue(re, func(proof writableIssue) (*core.Record, error) {
		return proof.answer(ask.Id, "I do.", forged)
	}); refusalCode(err) != "own_ask" {
		t.Fatalf("the asker answered its own ask: %v", err)
	}
	// Another member answers, and is the one recorded.
	second := &core.RequestEvent{App: f.app, Auth: f.other}
	second.Request = re.Request
	answered, err := withWritableIssue(second, func(proof writableIssue) (*core.Record, error) {
		return proof.answer(ask.Id, "You do.", releaser{memberID: f.human.Id})
	})
	if err != nil || answered.GetString("answered_by") != f.other.Id {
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

// The actor that opened an ask cannot answer it: an agent that could would
// clear its own needs-human flag. The actor is the member and its session
// label together.
func TestTheAskerCannotAnswerItsOwnAsk(t *testing.T) {
	app, issueID, alpha, beta := askFixture(t)
	for _, c := range []struct {
		name          string
		asker, answer releaser
		refused       bool
	}{
		{"same member, same label", releaser{memberID: alpha, agent: "wt-a"}, releaser{memberID: alpha, agent: "wt-a"}, true},
		{"same member, both unlabelled", releaser{memberID: alpha}, releaser{memberID: alpha}, true},
		{"same member, another label", releaser{memberID: alpha, agent: "wt-a"}, releaser{memberID: alpha, agent: "wt-b"}, false},
		{"same member, labelled answers unlabelled", releaser{memberID: alpha}, releaser{memberID: alpha, agent: "desk"}, false},
		{"same member, unlabelled answers labelled", releaser{memberID: alpha, agent: "wt-a"}, releaser{memberID: alpha}, false},
		{"another member, same label", releaser{memberID: alpha, agent: "wt-a"}, releaser{memberID: beta, agent: "wt-a"}, false},
		{"a superuser", releaser{}, releaser{}, false},
	} {
		ask, err := openAsk(app, issueID, "Who decides?", "", c.asker)
		if err != nil {
			t.Fatal(c.name, err)
		}
		_, err = answerAsk(app, issueID, ask.Id, "I do.", c.answer)
		if c.refused {
			if refusalCode(err) != "own_ask" || !strings.Contains(err.Error(), "someone else has to") {
				t.Fatalf("%s: %v", c.name, err)
			}
			stored, _ := app.FindRecordById("asks", ask.Id)
			if stored.GetString("status") != askOpen || stored.GetString("answer") != "" {
				t.Fatalf("%s: a refused answer changed the ask", c.name)
			}
			// Someone else can still answer it.
			if _, err := answerAsk(app, issueID, ask.Id, "They do.", releaser{memberID: beta}); err != nil {
				t.Fatalf("%s: another member's answer: %v", c.name, err)
			}
		} else if err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
	}
}

// Opening and answering an ask each leave an audit row naming the actor,
// its label and origin, with the fields before and after.
func TestAskWritesAreAudited(t *testing.T) {
	app, issueID, alpha, beta := askFixture(t)
	before := len(auditRows(t, app))
	ask, err := openAsk(app, issueID, "Ship behind a flag?", "", releaser{memberID: alpha, agent: "wt-a", origin: "host-a"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := answerAsk(app, issueID, ask.Id, "Yes.", releaser{memberID: beta, agent: "desk", origin: "host-b"}); err != nil {
		t.Fatal(err)
	}
	// A refused answer writes nothing.
	if _, err := answerAsk(app, issueID, ask.Id, "No.", releaser{memberID: alpha}); err == nil {
		t.Fatal("second answer accepted")
	}
	rows := auditRows(t, app)[before:]
	if len(rows) != 2 {
		t.Fatalf("audit rows: %+v", rows)
	}
	opened, answered := rows[0], rows[1]
	if opened.collection != "asks" || opened.action != "create" || opened.actor != alpha || opened.kind != "person" ||
		opened.agent != "wt-a" || opened.origin != "host-a" ||
		opened.changes["question"].To != "Ship behind a flag?" || opened.changes["status"].To != askOpen {
		t.Fatalf("open row: %+v", opened)
	}
	if answered.collection != "asks" || answered.action != "update" || answered.actor != beta ||
		answered.agent != "desk" || answered.origin != "host-b" ||
		answered.changes["status"].From != askOpen || answered.changes["status"].To != askAnswered ||
		answered.changes["answer"].To != "Yes." || answered.changes["answered_by"].To != beta {
		t.Fatalf("answer row: %+v", answered)
	}
	records, err := app.FindRecordsByFilter("audit_events", "collection='asks'", "seq", 0, 0)
	if err != nil || len(records) != 2 || records[0].GetString("issue") != issueID || records[0].GetString("record") != ask.Id {
		t.Fatalf("ask rows name their issue and record: %v %v", records, err)
	}
}

// A deleted member's ask keeps the name it was asked under: the relation is
// cleared with the member, and an empty asker alone would read as a
// superuser's ask.
func TestAnAskKeepsItsAskersNameAfterTheMemberIsDeleted(t *testing.T) {
	app, issueID, alpha, _ := askFixture(t)
	ask, err := openAsk(app, issueID, "Who decides?", "", releaser{memberID: alpha})
	if err != nil {
		t.Fatal(err)
	}
	member, err := app.FindRecordById("members", alpha)
	if err != nil {
		t.Fatal(err)
	}
	if err := app.Delete(member); err != nil {
		t.Fatal(err)
	}
	stored, err := app.FindRecordById("asks", ask.Id)
	if err != nil {
		t.Fatal(err)
	}
	if stored.GetString("asker") != "" || stored.GetString("asker_name") != "Alpha" {
		t.Fatalf("asker %q, stored name %q", stored.GetString("asker"), stored.GetString("asker_name"))
	}
	// A superuser's ask stores no name: it names no member.
	admin, err := openAsk(app, issueID, "And now?", "", releaser{})
	if err != nil || admin.GetString("asker_name") != "" {
		t.Fatalf("superuser ask: %v %v", admin, err)
	}
}

// The comment a forced finish leaves names everything the one force
// overrode: the asks, and any open descendants.
func TestForcedFinishCommentNamesOverriddenDescendants(t *testing.T) {
	app, issueID, alpha, beta := askFixture(t)
	issues, err := app.FindCollectionByNameOrId("issues")
	if err != nil {
		t.Fatal(err)
	}
	issues.Fields.Add(&core.RelationField{Name: "parent", CollectionId: issues.Id, MaxSelect: 1})
	if err := app.Save(issues); err != nil {
		t.Fatal(err)
	}
	registerIssueTreeGuard(app)
	child := core.NewRecord(issues)
	child.Set("title", "open child")
	child.Set("state", "todo")
	child.Set("parent", issueID)
	if err := app.Save(child); err != nil {
		t.Fatal(err)
	}
	if _, err := openAsk(app, issueID, "Ship behind a flag?", "", releaser{memberID: alpha}); err != nil {
		t.Fatal(err)
	}
	if _, err := closeIssue(app, issueID, "", releaser{memberID: beta, force: true, reason: "superseded"}, false); err != nil {
		t.Fatal(err)
	}
	assertComments(t, app, issueID, beta+": Beta forced this issue to done with an open ask unanswered:\n\n- \"Ship behind a flag?\"\n\n"+
		"The same force also overrode 1 open descendant(s), left unchanged.\n\nReason: superseded")
}

// askDeleteHTTP is askFixture with the delete guard bound as Serve binds it,
// and the records API in front of it: DELETE the issue as a superuser under
// the agent label "desk", and get the status and the decoded body.
func askDeleteHTTP(t *testing.T) (core.App, string, string, string, func(query string) (int, map[string]any)) {
	t.Helper()
	app, issueID, alpha, beta := askFixture(t)
	registerOpenAskDeleteGuard(app)
	supers, err := app.FindCachedCollectionByNameOrId(core.CollectionNameSuperusers)
	if err != nil {
		t.Fatal(err)
	}
	su := core.NewRecord(supers)
	su.SetEmail("su@example.test")
	su.SetPassword("password123")
	if err := app.Save(su); err != nil {
		t.Fatal(err)
	}
	token, err := su.NewAuthToken()
	if err != nil {
		t.Fatal(err)
	}
	routes, err := apis.NewRouter(app)
	if err != nil {
		t.Fatal(err)
	}
	mux, err := routes.BuildMux()
	if err != nil {
		t.Fatal(err)
	}
	return app, issueID, alpha, beta, func(query string) (int, map[string]any) {
		req := httptest.NewRequest(http.MethodDelete, "/api/collections/issues/records/"+issueID+query, nil)
		req.Header.Set("Authorization", token)
		req.Header.Set(agentHeader, "desk")
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, req)
		var body map[string]any
		if rec.Body.Len() > 0 {
			if err := json.Unmarshal(rec.Body.Bytes(), &body); err != nil {
				t.Fatal(err)
			}
		}
		return rec.Code, body
	}
}

// LLL-856: deleting an issue over an open ask is refused, naming the
// question, and deletes nothing; force alone is refused too, as on a finish.
func TestDeletingIsRefusedWithAnOpenAsk(t *testing.T) {
	app, issueID, alpha, _, del := askDeleteHTTP(t)
	ask, err := openAsk(app, issueID, "Ship behind\n a flag?", "", releaser{memberID: alpha})
	if err != nil {
		t.Fatal(err)
	}
	before := len(auditRows(t, app))
	for query, want := range map[string]string{"": "answer first", "?force=true": "needs a reason", "?force=true&reason=%20": "needs a reason"} {
		code, body := del(query)
		data, _ := body["data"].(map[string]any)
		message, _ := body["message"].(string)
		if code != http.StatusConflict || data["code"] != "open_asks" || !strings.Contains(message, `"Ship behind a flag?"`) || !strings.Contains(message, want) {
			t.Fatalf("delete%s with an open ask: %d %v", query, code, body)
		}
	}
	if _, err := app.FindRecordById("issues", issueID); err != nil {
		t.Fatal("a refused delete removed the issue")
	}
	stored, err := app.FindRecordById("asks", ask.Id)
	if err != nil || stored.GetString("status") != askOpen {
		t.Fatalf("a refused delete changed the ask: %v %v", stored, err)
	}
	if rows := auditRows(t, app)[before:]; len(rows) != 0 {
		t.Fatalf("a refused delete wrote audit rows: %+v", rows)
	}
}

// A forced delete with a reason closes each open ask unanswered and deletes
// the issue in one transaction. The audit log keeps the ask closing under
// whoever forced it, the question in the ask's own delete row, and the
// issue's delete, so the question outlives the issue.
func TestForcedDeleteClosesAsksUnansweredAndIsAudited(t *testing.T) {
	app, issueID, alpha, _, del := askDeleteHTTP(t)
	ask, err := openAsk(app, issueID, "Ship behind a flag?", "", releaser{memberID: alpha, agent: "wt-a"})
	if err != nil {
		t.Fatal(err)
	}
	before := len(auditRows(t, app))
	if code, body := del("?force=true&reason=obsolete"); code != http.StatusNoContent {
		t.Fatalf("forced delete: %d %v", code, body)
	}
	if _, err := app.FindRecordById("issues", issueID); err == nil {
		t.Fatal("the forced delete left the issue")
	}
	if _, err := app.FindRecordById("asks", ask.Id); err == nil {
		t.Fatal("the ask outlived its issue")
	}
	var closed, gone, issue *auditRow
	rows := auditRows(t, app)[before:]
	for i, row := range rows {
		switch {
		case row.collection == "asks" && row.action == "update":
			closed = &rows[i]
		case row.collection == "asks" && row.action == "delete":
			gone = &rows[i]
		case row.collection == "issues" && row.action == "delete":
			issue = &rows[i]
		}
	}
	if closed == nil || gone == nil || issue == nil {
		t.Fatalf("audit rows of the forced delete: %+v", rows)
	}
	if closed.kind != "superuser" || closed.agent != "desk" || closed.changes["status"].From != askOpen || closed.changes["status"].To != askUnanswered {
		t.Fatalf("ask closing row: %+v", closed)
	}
	if closed.seq > gone.seq || gone.changes["question"].From != "Ship behind a flag?" || gone.changes["status"].From != askUnanswered {
		t.Fatalf("ask delete row: %+v after %+v", gone, closed)
	}
	if issue.kind != "superuser" || issue.agent != "desk" {
		t.Fatalf("issue delete row: %+v", issue)
	}
	// The reason outlives the issue on the rows the forced delete wrote
	// (LLL-856, owner decision 2026-12-06).
	if closed.reason != "obsolete" || issue.reason != "obsolete" {
		t.Fatalf("reason not kept: ask %q, issue %q", closed.reason, issue.reason)
	}
}

// An issue whose asks are all closed, answered or unanswered, deletes
// without force.
func TestDeletingIsFreeOnceEveryAskIsClosed(t *testing.T) {
	app, issueID, alpha, beta, del := askDeleteHTTP(t)
	answered, err := openAsk(app, issueID, "Ship behind a flag?", "", releaser{memberID: alpha})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := answerAsk(app, issueID, answered.Id, "Yes.", releaser{memberID: beta}); err != nil {
		t.Fatal(err)
	}
	// Closed as a forced finish closes it. The finish itself would leave a
	// comment, which this fixture's comments collection does not cascade.
	unanswered, err := openAsk(app, issueID, "Which region?", "", releaser{memberID: alpha})
	if err != nil {
		t.Fatal(err)
	}
	if err := closeUnanswered(app, []*core.Record{unanswered}, releaser{memberID: beta}); err != nil {
		t.Fatal(err)
	}
	if code, body := del(""); code != http.StatusNoContent {
		t.Fatalf("delete with only closed asks: %d %v", code, body)
	}
	if _, err := app.FindRecordById("issues", issueID); err == nil {
		t.Fatal("the delete left the issue")
	}
}
