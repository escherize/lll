package gopb

import (
	"slices"
	"testing"
)

// LLL-547: a project grant admits that project's issues and the team record
// and labels, never the team's other issues, and bounds owned bots the same
// way a team grant does.
func TestProjectGrantAccess(t *testing.T) {
	p := projectGrant{id: "P", team: "A"}
	q := projectGrant{id: "Q", team: "A"}
	guest := access{rw: true, projects: []projectGrant{p}}

	if !guest.seesIssue("A", "P") || !guest.writesIssue("A", "P") {
		t.Fatal("a project grant must read and write its project's issues")
	}
	for _, project := range []string{"Q", ""} {
		if guest.seesIssue("A", project) || guest.writesIssue("A", project) {
			t.Fatalf("a project grant reached team A's issue in project %q", project)
		}
	}
	if guest.sees("A") || guest.writes("A") {
		t.Fatal("a project grant is not a team grant: docs, webhooks and the team's writes stay team-only")
	}
	if !guest.readsTeam("A") || guest.readsTeam("B") || guest.readsTeam("") {
		t.Fatal("a project grant reads its own project's team record and labels, nothing else")
	}
	if !guest.seesProject("P", "A") || guest.seesProject("Q", "A") {
		t.Fatal("a project grant reads its own project record only")
	}
	if (access{projects: []projectGrant{p}}).writesIssue("A", "P") {
		t.Fatal("a read-only project grant wrote")
	}

	// A bot of the grantee: same grant fits, a sibling project does not.
	if !guest.covers(access{rw: true, projects: []projectGrant{p}}) {
		t.Fatal("an owner must cover a bot with its own project")
	}
	if guest.covers(access{rw: true, projects: []projectGrant{q}}) || guest.covers(access{rw: true, teams: []string{"A"}}) {
		t.Fatal("a project owner covered a sibling project or the whole team")
	}
	// A team owner covers a project grant in its team.
	if !(access{rw: true, teams: []string{"A"}}).covers(access{rw: true, projects: []projectGrant{p}}) {
		t.Fatal("a team grant must cover a project grant in that team")
	}

	// within: the intersection keeps only projects both sides read.
	bot := access{rw: true, projects: []projectGrant{p, q}}
	if got := bot.within(guest); !slices.Equal(got.projectIDs(), []string{"P"}) || got.sees("A") {
		t.Fatalf("within kept %v", got.projectIDs())
	}
	teamOwner := access{rw: true, teams: []string{"A"}}
	if got := bot.within(teamOwner); !slices.Equal(got.projectIDs(), []string{"P", "Q"}) {
		t.Fatalf("a team owner must keep its bot's project grants in that team, kept %v", got.projectIDs())
	}
	if got := (access{rw: true, teams: []string{"A"}}).within(guest); got.sees("A") || !slices.Equal(got.projectIDs(), []string{"P"}) {
		t.Fatalf("a team bot under a project owner must narrow to the project, got teams %v projects %v", got.teams, got.projectIDs())
	}
	// An unresolved grant (team unknown) is never taken to cover a team.
	unresolved := access{rw: true, projects: []projectGrant{{id: "P"}}}
	if unresolved.readsTeam("A") || !unresolved.seesIssue("A", "P") {
		t.Fatal("an unresolved project grant must admit its issues and nothing of the team")
	}
}
