package gopb

import (
	"errors"
	"slices"
	"strings"
	"testing"

	"github.com/pocketbase/pocketbase/core"
)

func TestClaimedIssueEditNotification(t *testing.T) {
	app, issueID, holder, other := auditFixture(t)
	issues, err := app.FindCollectionByNameOrId("issues")
	if err != nil {
		t.Fatal(err)
	}
	issues.Fields.Add(&core.TextField{Name: "description"}, &core.NumberField{Name: "priority"}, &core.TextField{Name: "parent"})
	if err := app.Save(issues); err != nil {
		t.Fatal(err)
	}
	owner := releaser{memberID: holder, agent: "holder"}
	claim, err := acquireClaim(app, issueID, holder, owner.agent, owner)
	if err != nil {
		t.Fatal(err)
	}
	before, err := currentClaim(app, issueID)
	if err != nil {
		t.Fatal(err)
	}
	edit := func(by releaser, fields map[string]any) {
		t.Helper()
		issue, err := app.FindRecordById("issues", issueID)
		if err != nil {
			t.Fatal(err)
		}
		stampActor(issue, by)
		for key, value := range fields {
			issue.Set(key, value)
		}
		if err := app.Save(issue); err != nil {
			t.Fatal(err)
		}
	}
	comments := func() []*core.Record {
		t.Helper()
		rows, err := app.FindRecordsByFilter("comments", "", "created,id", 0, 0)
		if err != nil {
			t.Fatal(err)
		}
		return rows
	}
	edit(owner, map[string]any{"title": "holder edit"})
	if len(comments()) != 0 {
		t.Fatal("holder edit was announced")
	}
	edit(releaser{memberID: other}, map[string]any{
		"title": "other edit", "description": "private prose", "state": "todo", "priority": 2, "parent": "parent-key",
	})
	rows := comments()
	if len(rows) != 1 {
		t.Fatalf("wanted one comment, got %d", len(rows))
	}
	row := rows[0]
	body := row.GetString("body")
	if row.GetString("author_kind") != systemAuthorKind || !row.GetBool("server_record") || row.GetString("author") != "" ||
		!strings.Contains(body, "Beta edited this claimed issue (title, description, state, priority, parent)") || strings.Contains(body, "private prose") {
		t.Fatalf("unexpected notification: %q", body)
	}
	edit(releaser{memberID: other}, map[string]any{"title": "other edit"})
	edit(releaser{memberID: other}, map[string]any{"team": "other-team"})
	if len(comments()) != 1 {
		t.Fatal("no-op or unrelated edit was announced")
	}
	// The custom assignment route also edits the issue in the same transaction.
	newTitle := "assignment route edit"
	if _, err := updateAssignment(app, issueID, claim.ClaimID, assignmentFields{Assignee: &holder, Title: &newTitle}, releaser{memberID: other}, false); err != nil {
		t.Fatal(err)
	}
	if len(comments()) != 2 {
		t.Fatal("assignment edit was not announced exactly once")
	}
	edit(releaser{memberID: holder, agent: "different-session"}, map[string]any{"title": "sibling edit"})
	rows = comments()
	if len(rows) != 3 || !slices.ContainsFunc(rows, func(row *core.Record) bool {
		return strings.Contains(row.GetString("body"), "different-session")
	}) {
		t.Fatal("edit by a different session was not announced")
	}
	app.OnRecordCreate("comments").BindFunc(func(e *core.RecordEvent) error {
		return errors.New("injected notification failure")
	})
	failed, err := app.FindRecordById("issues", issueID)
	if err != nil {
		t.Fatal(err)
	}
	stampActor(failed, releaser{memberID: other})
	failed.Set("title", "must roll back")
	if err := app.Save(failed); err == nil {
		t.Fatal("edit succeeded without notification")
	}
	persisted, err := app.FindRecordById("issues", issueID)
	if err != nil || persisted.GetString("title") != "sibling edit" || len(comments()) != 3 {
		t.Fatal("failed notification did not roll back edit", err)
	}
	after, err := currentClaim(app, issueID)
	if err != nil || after == nil || after.Id != before.Id || after.GetString("member") != holder || after.GetString("updated") != before.GetString("updated") {
		t.Fatal("edit changed the claim", err)
	}
}
