package gopb

import (
	"github.com/pocketbase/pocketbase/core"
	"testing"
)

func TestMixedRolesSurviveDelegationAndStaleProfileSaves(t *testing.T) {
	f := newCreatorFixture(t)
	teams, err := f.app.FindCollectionByNameOrId("teams")
	if err != nil {
		t.Fatal(err)
	}
	f.members.Fields.Add(&core.RelationField{Name: "editor_teams", CollectionId: teams.Id, MaxSelect: 999})
	if err = f.app.Save(f.members); err != nil {
		t.Fatal(err)
	}
	human := f.reload(t, f.human)
	setAccess(human, access{teams: []string{f.alpha, f.beta}, editors: []string{f.alpha}})
	if err = f.app.Save(human); err != nil {
		t.Fatal(err)
	}
	worker := f.save(t, "bot-mixed-worker", botKind, human.Id, f.coord.Id, nil)
	acc := effectiveAccess(f.app, worker)
	if !acc.writes(f.alpha) || acc.writes(f.beta) || acc.rw {
		t.Fatalf("worker inherited incorrect authority: %#v", acc)
	}
	stale := f.reload(t, human)
	human = f.reload(t, human)
	human.Set("editor_teams", []string{})
	if err = f.app.Save(human); err != nil {
		t.Fatal(err)
	}
	stale.Set("name", "renamed-human")
	if err = f.app.Save(stale); err != nil {
		t.Fatal(err)
	}
	fresh := f.reload(t, human)
	if effectiveAccess(f.app, fresh).hasWrite() || effectiveAccess(f.app, f.reload(t, worker)).hasWrite() {
		t.Fatal("stale save restored a revoked per-team grant")
	}
}

func TestAnEditorGrantDoesNotCreateReadableMembership(t *testing.T) {
	f := newCreatorFixture(t)
	teams, err := f.app.FindCollectionByNameOrId("teams")
	if err != nil {
		t.Fatal(err)
	}
	f.members.Fields.Add(&core.RelationField{Name: "editor_teams", CollectionId: teams.Id, MaxSelect: 999})
	if err = f.app.Save(f.members); err != nil {
		t.Fatal(err)
	}
	_, err = f.create("outside-team", "person", "", "", &access{teams: []string{f.alpha}, editors: []string{f.beta}})
	if err == nil {
		t.Fatal("an Editor-only relation granted hidden team access")
	}
}

func TestBotDefaultsPreserveAllTeamReadWithFiniteEditors(t *testing.T) {
	f := newCreatorFixture(t)
	teams, err := f.app.FindCollectionByNameOrId("teams")
	if err != nil {
		t.Fatal(err)
	}
	f.members.Fields.Add(&core.RelationField{Name: "editor_teams", CollectionId: teams.Id, MaxSelect: 999})
	if err = f.app.Save(f.members); err != nil {
		t.Fatal(err)
	}
	human := f.reload(t, f.human)
	setAccess(human, access{all: true, editors: []string{f.alpha}})
	if err = f.app.Save(human); err != nil {
		t.Fatal(err)
	}
	bot := f.save(t, "bot-default-mixed", botKind, human.Id, "", nil)
	got := effectiveAccess(f.app, bot)
	if !got.all || !got.writes(f.alpha) || got.writes(f.beta) {
		t.Fatalf("mixed wildcard default lost authority: %#v", got)
	}
}

// LLL-875: a bot whose teams are named at creation, with no mode, keeps its
// creator's role in each kept team; an explicit "ro" keeps none; a team
// outside the creator's access is refused and nothing is saved.
func TestBotNarrowedAtCreationKeepsItsCreatorsRolePerTeam(t *testing.T) {
	f := newCreatorFixture(t)
	teams, err := f.app.FindCollectionByNameOrId("teams")
	if err != nil {
		t.Fatal(err)
	}
	f.members.Fields.Add(&core.RelationField{Name: "editor_teams", CollectionId: teams.Id, MaxSelect: 999})
	if err = f.app.Save(f.members); err != nil {
		t.Fatal(err)
	}
	gamma := core.NewRecord(teams)
	gamma.Set("key", "GAMMA")
	if err = f.app.Save(gamma); err != nil {
		t.Fatal(err)
	}
	human := f.reload(t, f.human)
	setAccess(human, access{teams: []string{f.alpha, f.beta}, editors: []string{f.alpha}})
	if err = f.app.Save(human); err != nil {
		t.Fatal(err)
	}
	narrowed := func(name, mode string, teams ...string) (*core.Record, error) {
		m := core.NewRecord(f.members)
		m.Set("name", name)
		m.Set("kind", botKind)
		m.Set("owner", human.Id)
		m.SetEmail(name + "@members.invalid")
		m.SetRandomPassword()
		m.Set("scope", "teams")
		m.Set("teams", teams)
		m.Set("mode", mode)
		return m, f.app.Save(m)
	}

	editor, err := narrowed("bot-alpha-editor", "", f.alpha)
	if err != nil {
		t.Fatal(err)
	}
	got := effectiveAccess(f.app, f.reload(t, editor))
	if got.all || !got.sees(f.alpha) || got.sees(f.beta) || !got.writes(f.alpha) {
		t.Fatalf("ALPHA-only bot lost its creator's Editor role or kept BETA: %#v", got)
	}

	viewer, err := narrowed("bot-beta-viewer", "", f.beta)
	if err != nil {
		t.Fatal(err)
	}
	got = effectiveAccess(f.app, f.reload(t, viewer))
	if !got.sees(f.beta) || got.hasWrite() {
		t.Fatalf("BETA-only bot gained write where its creator is a Viewer: %#v", got)
	}

	ro, err := narrowed("bot-alpha-ro", "ro", f.alpha)
	if err != nil {
		t.Fatal(err)
	}
	got = effectiveAccess(f.app, f.reload(t, ro))
	if !got.sees(f.alpha) || got.hasWrite() {
		t.Fatalf("explicit read-only bot can write: %#v", got)
	}

	if _, err = narrowed("bot-gamma", "", gamma.Id); err == nil {
		t.Fatal("a bot was created in a team its owner cannot see")
	}
	if _, err := f.app.FindFirstRecordByData("members", "name", "bot-gamma"); err == nil {
		t.Fatal("a refused bot was left behind")
	}
}
