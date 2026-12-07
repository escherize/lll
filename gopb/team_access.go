package gopb

import (
	"github.com/pocketbase/pocketbase/core"
	"slices"
)

// access preserves legacy all/future-team grants while expressing a finite
// Editor subset. rw is a uniform write grant, never "can write somewhere".
// Authorize content with writes(team). editors grants no visibility by itself.
//
// projects (LLL-547) are single projects read without their team: their
// issues and what hangs off them, written under the same rw/Editor terms as
// a team grant. sees(team) stays a whole-team answer; an issue, a project
// record or the team record/labels ask seesIssue, seesProject or readsTeam.
type access struct {
	all      bool
	teams    []string
	rw       bool
	editors  []string
	projects []projectGrant
}

// projectGrant is one granted project and the team it belongs to. team is
// "" until resolve reads it; an unresolved grant still admits its own
// project's issues, and is never taken to cover a team.
type projectGrant struct{ id, team string }

func ownAccess(m *core.Record) access {
	a := access{all: m.GetString("scope") == "all", teams: m.GetStringSlice("teams"), rw: m.GetString("mode") == "rw", editors: m.GetStringSlice("editor_teams")}
	for _, id := range m.GetStringSlice("projects") {
		a.projects = append(a.projects, projectGrant{id: id})
	}
	return a
}

// resolve fills in each project grant's team and drops a grant whose project
// no longer exists.
func (a access) resolve(app core.App) access {
	if len(a.projects) == 0 {
		return a
	}
	out := a
	out.projects = nil
	for _, p := range a.projects {
		project, err := app.FindRecordById("projects", p.id)
		if err != nil {
			continue
		}
		out.projects = append(out.projects, projectGrant{id: p.id, team: project.GetString("team")})
	}
	return out
}

func (a access) sees(team string) bool { return a.all || slices.Contains(a.teams, team) }
func (a access) writes(team string) bool {
	return a.sees(team) && (a.rw || slices.Contains(a.editors, team))
}

func (a access) projectIDs() []string {
	ids := make([]string, 0, len(a.projects))
	for _, p := range a.projects {
		ids = append(ids, p.id)
	}
	return ids
}
func (a access) grantsProject(id string) bool {
	return id != "" && slices.ContainsFunc(a.projects, func(p projectGrant) bool { return p.id == id })
}

// seesIssue: an issue (or a comment, claim, ask or evidence on it) in team
// and project.
func (a access) seesIssue(team, project string) bool { return a.sees(team) || a.grantsProject(project) }
func (a access) writesIssue(team, project string) bool {
	return a.seesIssue(team, project) && (a.rw || slices.Contains(a.editors, team))
}

// seesProject: the project record itself.
func (a access) seesProject(id, team string) bool { return a.sees(team) || a.grantsProject(id) }

// readsTeam: the team record and its labels, which a project grant reads
// too. Not its docs, webhooks or other projects.
func (a access) readsTeam(team string) bool {
	return a.sees(team) || (team != "" && slices.ContainsFunc(a.projects, func(p projectGrant) bool { return p.team == team }))
}

// within intersects authority per team and preserves future-team semantics.
func (a access) within(b access) access {
	out := access{all: a.all && b.all, rw: a.rw && b.rw}
	switch {
	case a.all:
		out.teams = slices.Clone(b.teams)
	case b.all:
		out.teams = slices.Clone(a.teams)
	default:
		for _, team := range a.teams {
			if slices.Contains(b.teams, team) {
				out.teams = append(out.teams, team)
			}
		}
	}
	for _, p := range append(slices.Clone(a.projects), b.projects...) {
		if a.seesProject(p.id, p.team) && b.seesProject(p.id, p.team) && !out.sees(p.team) && !out.grantsProject(p.id) {
			out.projects = append(out.projects, p)
		}
	}
	if !out.rw {
		for _, candidates := range [][]string{a.editors, b.editors} {
			for _, team := range candidates {
				if a.writes(team) && b.writes(team) && !slices.Contains(out.editors, team) {
					out.editors = append(out.editors, team)
				}
			}
		}
	}
	return out
}

// covers compares data authority, never workspace administration. A finite
// Editor list cannot cover an all-team Editor grant, including future teams.
func (a access) covers(b access) bool {
	if b.all && !a.all {
		return false
	}
	// Keep legacy mode constraints for an empty scope as well.
	if b.rw && !a.rw && (b.all || len(b.teams) == 0) {
		return false
	}
	for _, team := range b.teams {
		if !a.sees(team) || (b.writes(team) && !a.writes(team)) {
			return false
		}
	}
	for _, team := range b.editors {
		if b.writes(team) && !a.writes(team) {
			return false
		}
	}
	for _, p := range b.projects {
		if !a.seesProject(p.id, p.team) || (b.writesIssue(p.team, p.id) && !a.writesIssue(p.team, p.id)) {
			return false
		}
	}
	return true
}

// hasWrite is for provisioning and diagnostic middleware, never a content
// authorization decision; content needs writes(theActualTeam).
func (a access) hasWrite() bool {
	if a.rw {
		return true
	}
	return slices.ContainsFunc(a.editors, a.sees)
}
