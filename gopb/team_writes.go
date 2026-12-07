package gopb

import (
	"fmt"

	validation "github.com/pocketbase/ozzo-validation/v4"
	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/router"
)

// LLL-660: an archived team is read-only, for every writer.
//
// Archiving used to be checked only where lll's own code remembered to (the
// CLI's create, the board's actions, /refs). A raw PATCH, a new comment, the
// /claim and /assignment routes and a superuser all wrote to an archived
// team. The rule now lives here, on the server:
//
//   - the records API: OnRecord{Create,Update,Delete}Request on every
//     collection that holds a team's records (archivedGuarded). An update is
//     checked against the record's stored team and its new one, so a record
//     can neither leave nor enter an archived team.
//   - the custom /api/lll routes: issueWritable calls archivedRefusal, so
//     claim, renew, release, assignment and refs refuse the same way.
//
// Request hooks rather than model hooks, on purpose: PocketBase's own
// bookkeeping saves through the model layer too. Deleting a member clears
// its id from every issue it was assigned (SaveNoValidate on each), and the
// claim sweep releases a dead hold; a model hook would make both fail on an
// archived team. Neither is a person writing to the team.
//
// The teams collection is not guarded: unarchiving is a team update.

// archivedGuarded is every collection whose records belong to one team:
// directly (team) or through their issue (issue). The collections that
// relate to teams or issues and are left out, each on purpose, are listed
// with the reason in scripts/test_archived_guard.py, which fails when a
// new one appears in the schema unclassified.
var archivedGuarded = []string{"issues", "comments", "claims", "asks", "evidence", "docs", "labels", "projects", "webhooks"}

// recordTeam is the id of the team record belongs to, "" when it has none
// or its issue no longer exists.
func recordTeam(app core.App, record *core.Record) string {
	switch record.Collection().Name {
	case "comments", "claims", "asks", "evidence":
		issue, err := app.FindRecordById("issues", record.GetString("issue"))
		if err != nil {
			return ""
		}
		return issue.GetString("team")
	default:
		return record.GetString("team")
	}
}

// recordProject is the project an issue, or the issue a comment, claim, ask
// or evidence entry hangs off, belongs to: what a project grant (LLL-547)
// reaches. "" for every other collection, so only a team grant admits those.
func recordProject(app core.App, record *core.Record) string {
	switch record.Collection().Name {
	case "issues":
		return record.GetString("project")
	case "comments", "claims", "asks", "evidence", "favorites":
		issue, err := app.FindRecordById("issues", record.GetString("issue"))
		if err != nil {
			return ""
		}
		return issue.GetString("project")
	}
	return ""
}

// archivedRefusal is the one answer to a write into an archived team: 403,
// naming the team and the way back. A team auth cannot see is left to the
// collection rules, so the refusal never confirms that a hidden team exists.
func archivedRefusal(app core.App, auth *core.Record, teamID string) error {
	if teamID == "" {
		return nil
	}
	team, err := app.FindRecordById("teams", teamID)
	if err != nil || !team.GetBool("archived") {
		return nil
	}
	if auth != nil && !effectiveAccess(app, auth).readsTeam(teamID) {
		return nil
	}
	key := team.GetString("key")
	return router.NewForbiddenError(fmt.Sprintf(
		"team %s is archived, so its records are read-only; 'lll team unarchive %s' brings it back", key, key), nil)
}

func registerArchivedTeamGuard(app core.App) {
	check := func(e *core.RecordRequestEvent) error {
		return withWritableRecordRequest(e, func(proof writableRecordRequest) error {
			return proof.commit()
		})
	}
	collections := append([]string{"teams"}, archivedGuarded...)
	app.OnRecordCreateRequest(collections...).BindFunc(check)
	app.OnRecordUpdateRequest(collections...).BindFunc(check)
	app.OnRecordDeleteRequest(collections...).BindFunc(check)
}

// LLL-670: an issue's assignee can see the issue's team.
//
// Assigning a member who cannot read the team gave them work they could not
// open, and showed the team's members "a hidden member". Checked when the
// assignee or the team changes, on every save (records API, /claim,
// /assignment, the app's own saves), so a narrowed member keeps the issues
// already assigned to them but cannot be handed new ones. Clearing the
// assignee is always allowed, which is how deleting a member clears it.
func checkAssigneeSeesTeam(app core.App, record *core.Record) error {
	assignee := record.GetString("assignee")
	team, project := record.GetString("team"), record.GetString("project")
	if assignee == "" {
		return nil
	}
	if !record.IsNew() {
		before := record.Original()
		if before.GetString("assignee") == assignee && before.GetString("team") == team && before.GetString("project") == project {
			return nil
		}
	}
	member, err := app.FindRecordById("members", assignee)
	// A missing id must not reach a different relation-validation error:
	// that would reveal whether an inaccessible member exists (LLL-754).
	// A project grant (LLL-547) admits that project's issues.
	if err == nil && effectiveAccess(app, member).seesIssue(team, project) {
		return nil
	}
	// The member is not named: a team-scoped caller may not see them.
	key := teamKey(app, team)
	return validation.Errors{"assignee": validation.NewError("validation_assignee_team", fmt.Sprintf(
		"the assignee cannot see team %s, so they cannot be assigned its issues. Assign a member with access to %s, or widen theirs: lll member access NAME --add-team %s",
		key, key, key))}
}

func registerAssigneeTeamGuard(app core.App) {
	check := func(e *core.RecordEvent) error {
		if err := checkAssigneeSeesTeam(e.App, e.Record); err != nil {
			return err
		}
		return e.Next()
	}
	app.OnRecordCreate("issues").BindFunc(check)
	app.OnRecordUpdate("issues").BindFunc(check)
}
