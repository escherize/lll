package gopb

import (
	"testing"

	"github.com/pocketbase/pocketbase/core"
)

// evidenceFixture is auditFixture with the evidence collection, shaped as
// 1795200437_evidence.js makes it (without the file field, which needs no
// storage here).
func evidenceFixture(t *testing.T) (core.App, string, string, string) {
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
	evidence := core.NewBaseCollection("evidence")
	evidence.Fields.Add(
		&core.RelationField{Name: "issue", CollectionId: issues.Id, MaxSelect: 1, Required: true, CascadeDelete: true},
		&core.TextField{Name: "command", Required: true},
		&core.NumberField{Name: "exit_code", OnlyInt: true},
		&core.RelationField{Name: "member", CollectionId: members.Id, MaxSelect: 1},
		&core.TextField{Name: "member_name"},
		&core.TextField{Name: "agent"},
		&core.AutodateField{Name: "created", OnCreate: true},
	)
	if err := app.Save(evidence); err != nil {
		t.Fatal(err)
	}
	return app, issueID, alpha, beta
}

// A record keeps the command, the exit code as sent (zero and nonzero
// alike), who recorded it and under which label.
func TestEvidenceRecordsCommandExitCodeAndWho(t *testing.T) {
	app, issueID, alpha, _ := evidenceFixture(t)
	passed, err := recordEvidence(app, issueID, evidenceInput{command: "mise run test", exitCode: 0}, releaser{memberID: alpha, agent: "wt-a"})
	if err != nil {
		t.Fatal(err)
	}
	if passed.GetString("issue") != issueID || passed.GetString("command") != "mise run test" || passed.GetInt("exit_code") != 0 ||
		passed.GetString("member") != alpha || passed.GetString("member_name") != "Alpha" || passed.GetString("agent") != "wt-a" ||
		passed.GetString("created") == "" {
		t.Fatalf("recorded evidence: %v", passed)
	}
	failed, err := recordEvidence(app, issueID, evidenceInput{command: "mise run gate", exitCode: 2}, releaser{memberID: alpha})
	if err != nil || failed.GetInt("exit_code") != 2 {
		t.Fatalf("a failing command is evidence too: %v %v", failed, err)
	}
	// A finished issue still takes evidence: a check after the merge.
	setState(t, app, issueID, "done")
	if _, err := recordEvidence(app, issueID, evidenceInput{command: "curl -f https://example.test/health", exitCode: 0}, releaser{memberID: alpha}); err != nil {
		t.Fatalf("evidence on a done issue: %v", err)
	}
	if _, err := recordEvidence(app, "missing00000000", evidenceInput{command: "true"}, releaser{memberID: alpha}); err == nil {
		t.Fatal("evidence was recorded on an issue that does not exist")
	}
	stored, err := app.FindRecordsByFilter("evidence", "issue={:issue}", "created,@rowid", 0, 0, map[string]any{"issue": issueID})
	if err != nil || len(stored) != 3 {
		t.Fatalf("stored evidence: %d %v", len(stored), err)
	}
}

// The member is the proven actor, whatever member the request names; the
// label is the request's own.
func TestEvidenceIsAttributedToTheProvenActor(t *testing.T) {
	f, issue, re := authorityFixture(t)
	evidence := core.NewBaseCollection("evidence")
	evidence.Fields.Add(&core.TextField{Name: "issue"}, &core.TextField{Name: "command"}, &core.NumberField{Name: "exit_code"},
		&core.TextField{Name: "member"}, &core.TextField{Name: "member_name"}, &core.TextField{Name: "agent"})
	if err := f.app.Save(evidence); err != nil {
		t.Fatal(err)
	}
	forged := releaser{memberID: f.other.Id, agent: "worker"}
	record, err := withWritableIssue(re, func(proof writableIssue) (*core.Record, error) {
		return proof.evidence(evidenceInput{command: "go test ./...", exitCode: 0}, forged)
	})
	if err != nil {
		t.Fatal(err)
	}
	if record.GetString("member") != f.human.Id || record.GetString("agent") != "worker" || record.GetString("issue") != issue.Id {
		t.Fatalf("evidence attribution: %v", record)
	}
	// A member who cannot see the issue's team gets no authority to record.
	f.human.Set("scope", "teams")
	f.human.Set("teams", []string{f.beta})
	if err := f.app.Save(f.human); err != nil {
		t.Fatal(err)
	}
	if _, err := withWritableIssue(re, func(proof writableIssue) (*core.Record, error) {
		return proof.evidence(evidenceInput{command: "true"}, releaser{})
	}); err == nil {
		t.Fatal("a member outside the team recorded evidence")
	}
}

func TestEvidenceWritesAreAudited(t *testing.T) {
	app, issueID, alpha, _ := evidenceFixture(t)
	before := len(auditRows(t, app))
	record, err := recordEvidence(app, issueID, evidenceInput{command: "mise run gate", exitCode: 1}, releaser{memberID: alpha, agent: "wt-a", origin: "host-a"})
	if err != nil {
		t.Fatal(err)
	}
	rows := auditRows(t, app)[before:]
	if len(rows) != 1 {
		t.Fatalf("audit rows: %+v", rows)
	}
	row := rows[0]
	if row.collection != "evidence" || row.action != "create" || row.actor != alpha || row.kind != "person" ||
		row.agent != "wt-a" || row.origin != "host-a" ||
		row.changes["command"].To != "mise run gate" || row.changes["exit_code"].To != float64(1) {
		t.Fatalf("evidence row: %+v", row)
	}
	records, err := app.FindRecordsByFilter("audit_events", "collection='evidence'", "seq", 0, 0)
	if err != nil || len(records) != 1 || records[0].GetString("issue") != issueID || records[0].GetString("record") != record.Id {
		t.Fatalf("the evidence row names its issue and record: %v %v", records, err)
	}
}

// Deleted members' evidence keeps the name it was recorded under: the
// relation is cleared with the member, and an empty member alone would read
// as a superuser's record.
func TestEvidenceKeepsItsMembersNameAfterTheMemberIsDeleted(t *testing.T) {
	app, issueID, alpha, _ := evidenceFixture(t)
	record, err := recordEvidence(app, issueID, evidenceInput{command: "true"}, releaser{memberID: alpha})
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
	stored, err := app.FindRecordById("evidence", record.Id)
	if err != nil {
		t.Fatal(err)
	}
	if stored.GetString("member") != "" || stored.GetString("member_name") != "Alpha" || stored.GetString("command") != "true" {
		t.Fatalf("member %q, stored name %q", stored.GetString("member"), stored.GetString("member_name"))
	}
	// A superuser's record stores no name: it names no member.
	admin, err := recordEvidence(app, issueID, evidenceInput{command: "true"}, releaser{})
	if err != nil || admin.GetString("member_name") != "" {
		t.Fatalf("superuser evidence: %v %v", admin, err)
	}
}
