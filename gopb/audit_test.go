package gopb

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
	"unicode/utf8"

	"github.com/pocketbase/pocketbase/core"
)

// auditFixture is claimFixture with the audit log bound, as Serve binds it,
// and audit_events shaped as 1792900000_audit_events.js makes it.
func auditFixture(t *testing.T) (core.App, string, string, string) {
	t.Helper()
	app, issueID, alpha, beta := claimFixture(t)
	events := core.NewBaseCollection("audit_events")
	events.Fields.Add(
		&core.NumberField{Name: "seq", Required: true, OnlyInt: true},
		&core.TextField{Name: "collection"}, &core.TextField{Name: "record"}, &core.TextField{Name: "action"},
		&core.TextField{Name: "team"}, &core.TextField{Name: "issue"}, &core.NumberField{Name: "number"}, &core.TextField{Name: "project"},
		&core.TextField{Name: "actor"}, &core.TextField{Name: "actor_kind"},
		&core.TextField{Name: "agent"}, &core.TextField{Name: "origin_host"},
		&core.TextField{Name: "reason", Max: 2000},
		&core.JSONField{Name: "changes", MaxSize: 4 << 20},
	)
	events.Indexes = []string{"CREATE UNIQUE INDEX idx_audit_test_seq ON audit_events (seq)"}
	if err := app.Save(events); err != nil {
		t.Fatal(err)
	}
	registerAuditLog(app)
	return app, issueID, alpha, beta
}

type auditRow struct {
	seq                                    int
	collection, action, actor, kind, agent string
	origin, reason                         string
	changes                                map[string]fieldChange
}

func auditRows(t *testing.T, app core.App) []auditRow {
	t.Helper()
	records, err := app.FindRecordsByFilter("audit_events", "", "seq", 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	var rows []auditRow
	for _, r := range records {
		row := auditRow{seq: r.GetInt("seq"), collection: r.GetString("collection"), action: r.GetString("action"),
			actor: r.GetString("actor"), kind: r.GetString("actor_kind"), agent: r.GetString("agent"), origin: r.GetString("origin_host"),
			reason: r.GetString("reason")}
		if err := json.Unmarshal([]byte(r.GetString("changes")), &row.changes); err != nil {
			t.Fatal(err)
		}
		rows = append(rows, row)
	}
	return rows
}

// LLL-609: every claim write leaves one row, in order, naming who asked.
func TestAuditRecordsClaimLifecycleWithActor(t *testing.T) {
	app, issueID, alpha, beta := auditFixture(t)
	by := releaser{memberID: alpha, agent: "wt-a", origin: "host-a"}
	held, err := acquireClaim(app, issueID, alpha, "wt-a", by)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := renewClaim(app, issueID, held.ClaimID, by); err != nil {
		t.Fatal(err)
	}
	if _, err := releaseClaim(app, issueID, held.ClaimID, releaser{memberID: beta, force: true, reason: "dead", origin: "host-b"}); err != nil {
		t.Fatal(err)
	}
	rows := auditRows(t, app)
	want := []struct{ collection, action, actor, agent, origin string }{
		{"claims", "create", alpha, "wt-a", "host-a"},
		{"issues", "update", alpha, "wt-a", "host-a"}, // assignee set
		{"claims", "update", alpha, "wt-a", "host-a"}, // renewal
		{"claims", "delete", beta, "", "host-b"},
		{"issues", "update", beta, "", "host-b"},   // assignee cleared
		{"comments", "create", beta, "", "host-b"}, // the forced-release note
	}
	if len(rows) != len(want) {
		t.Fatalf("rows: %+v", rows)
	}
	for i, w := range want {
		r := rows[i]
		if r.seq != i+1 || r.collection != w.collection || r.action != w.action || r.actor != w.actor ||
			r.kind != "person" || r.agent != w.agent || r.origin != w.origin {
			t.Fatalf("row %d: %+v, want %+v", i, r, w)
		}
	}
	if c := rows[1].changes["assignee"]; c.From != "" || c.To != alpha {
		t.Fatalf("assignee change: %+v", rows[1].changes)
	}
	if c := rows[3].changes["member"]; c.From != alpha || c.To != nil {
		t.Fatalf("deleted claim keeps its holder: %+v", rows[3].changes)
	}
	// The forced release's reason is on each row it wrote (LLL-856); the
	// holder's own writes gave none.
	for i, r := range rows {
		want := ""
		if i >= 3 {
			want = "dead"
		}
		if r.reason != want {
			t.Fatalf("row %d reason %q, want %q", i, r.reason, want)
		}
	}
}

// A reason longer than the field is cut to it, not refused: a route takes
// more in its body, and the row must never fail the write it describes.
func TestAuditReasonIsCutToTheField(t *testing.T) {
	app, issueID, alpha, beta := auditFixture(t)
	held, err := acquireClaim(app, issueID, alpha, "")
	if err != nil {
		t.Fatal(err)
	}
	long := strings.Repeat("é", 2500)
	if _, err := releaseClaim(app, issueID, held.ClaimID, releaser{memberID: beta, force: true, reason: long}); err != nil {
		t.Fatalf("a long reason failed the release: %v", err)
	}
	rows := auditRows(t, app)
	last := rows[len(rows)-1]
	if utf8.RuneCountInString(last.reason) != 2000 {
		t.Fatalf("reason kept %d characters", utf8.RuneCountInString(last.reason))
	}
}

// The sweep is the server's own write: unstamped, so actor kind system.
func TestAuditRecordsExpiryAsSystem(t *testing.T) {
	app, issueID, alpha, _ := auditFixture(t)
	if _, err := acquireClaim(app, issueID, alpha, ""); err != nil {
		t.Fatal(err)
	}
	if n, err := expireClaims(app, time.Now().Add(48*time.Hour), claimMaxAge); err != nil || n != 1 {
		t.Fatalf("expired %d: %v", n, err)
	}
	rows := auditRows(t, app)
	if len(rows) < 3 {
		t.Fatalf("rows: %+v", rows)
	}
	for _, r := range rows[2:] {
		if r.kind != "system" || r.actor != "" {
			t.Fatalf("sweep row not system: %+v", rows)
		}
	}
	if rows[2].collection != "issues" && rows[2].collection != "claims" {
		t.Fatalf("rows: %+v", rows)
	}
}

// A save that changes nothing is not an event; a failed write leaves no row.
func TestAuditSkipsNoOpsAndFailedWrites(t *testing.T) {
	app, issueID, _, _ := auditFixture(t)
	issue, err := app.FindRecordById("issues", issueID)
	if err != nil {
		t.Fatal(err)
	}
	if err := app.Save(issue); err != nil {
		t.Fatal(err)
	}
	if rows := auditRows(t, app); len(rows) != 0 {
		t.Fatalf("no-op save logged: %+v", rows)
	}
	comments, _ := app.FindCollectionByNameOrId("comments")
	bad := core.NewRecord(comments)
	bad.Set("issue", issueID) // no body: fails validation
	if err := app.Save(bad); err == nil {
		t.Fatal("comment without a body saved")
	}
	if rows := auditRows(t, app); len(rows) != 0 {
		t.Fatalf("failed write logged: %+v", rows)
	}
}

// Append-only: not even a model save may rewrite a row.
func TestAuditRowsAreAppendOnly(t *testing.T) {
	app, issueID, alpha, _ := auditFixture(t)
	if _, err := acquireClaim(app, issueID, alpha, ""); err != nil {
		t.Fatal(err)
	}
	row, err := app.FindFirstRecordByFilter("audit_events", "seq = 1")
	if err != nil {
		t.Fatal(err)
	}
	row.Set("actor", "forged")
	if err := app.Save(row); err == nil {
		t.Fatal("audit row updated")
	}
}

// LLL-816: the bounds a watch cursor is checked against. An empty log reports
// 0 and 0; the log id is stable across reads and writes.
func TestActivityLogReportsIdentityAndBounds(t *testing.T) {
	app, issueID, alpha, _ := auditFixture(t)
	empty, err := readActivityLog(app)
	if err != nil {
		t.Fatal(err)
	}
	if !empty.Supported || empty.Log == "" || empty.Floor != 0 || empty.Head != 0 {
		t.Fatalf("empty log = %+v", empty)
	}
	if _, err := acquireClaim(app, issueID, alpha, "wt-a", releaser{memberID: alpha, agent: "wt-a"}); err != nil {
		t.Fatal(err)
	}
	rows := auditRows(t, app)
	if len(rows) == 0 {
		t.Fatal("the claims wrote no audit rows")
	}
	got, err := readActivityLog(app)
	if err != nil {
		t.Fatal(err)
	}
	if got.Log != empty.Log || got.Floor != 1 || got.Head != rows[len(rows)-1].seq {
		t.Fatalf("log = %+v, want id %s, floor 1, head %d", got, empty.Log, rows[len(rows)-1].seq)
	}
}

// LLL-857: a record deleted with its issue is deleted after the issue row is
// gone, so its audit row cannot look the issue up. It still carries the
// issue's team, number and project, or a team-scoped reader never sees it.
func TestCascadeDeleteRowsCarryTheIssuesTeam(t *testing.T) {
	app, issueID, alpha, _ := askFixture(t)
	issues, err := app.FindCollectionByNameOrId("issues")
	if err != nil {
		t.Fatal(err)
	}
	issues.Fields.Add(&core.NumberField{Name: "number", OnlyInt: true}, &core.TextField{Name: "project"})
	if err := app.Save(issues); err != nil {
		t.Fatal(err)
	}
	comments, err := app.FindCollectionByNameOrId("comments")
	if err != nil {
		t.Fatal(err)
	}
	comments.Fields.GetByName("issue").(*core.RelationField).CascadeDelete = true
	if err := app.Save(comments); err != nil {
		t.Fatal(err)
	}
	issue, err := app.FindRecordById("issues", issueID)
	if err != nil {
		t.Fatal(err)
	}
	issue.Set("team", "team1")
	issue.Set("number", 7)
	issue.Set("project", "proj1")
	if err := app.Save(issue); err != nil {
		t.Fatal(err)
	}
	ask, err := openAsk(app, issueID, "Ship behind a flag?", "", releaser{memberID: alpha})
	if err != nil {
		t.Fatal(err)
	}
	if err := closeUnanswered(app, []*core.Record{ask}, releaser{memberID: alpha}); err != nil {
		t.Fatal(err)
	}
	note := core.NewRecord(comments)
	note.Set("issue", issueID)
	note.Set("body", "a note")
	if err := app.Save(note); err != nil {
		t.Fatal(err)
	}
	before := len(auditRows(t, app))
	if err := app.Delete(issue); err != nil {
		t.Fatal(err)
	}
	rows, err := app.FindRecordsByFilter("audit_events", "", "seq", 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	deleted := map[string]bool{}
	for _, row := range rows[before:] {
		if row.GetString("action") != "delete" {
			continue
		}
		deleted[row.GetString("collection")] = true
		if row.GetString("team") != "team1" || row.GetInt("number") != 7 || row.GetString("project") != "proj1" || row.GetString("issue") != issueID {
			t.Fatalf("%s delete row: team %q number %d project %q issue %q", row.GetString("collection"),
				row.GetString("team"), row.GetInt("number"), row.GetString("project"), row.GetString("issue"))
		}
	}
	for _, name := range []string{"issues", "asks", "comments"} {
		if !deleted[name] {
			t.Fatalf("no %s delete row: %v", name, deleted)
		}
	}
}
