package gopb

import (
	"fmt"
	"strings"

	"github.com/pocketbase/pocketbase/core"
)

// notifyClaimedIssueEdit runs in the issue update's audit transaction, after
// the edit succeeds. It covers native PATCH and the custom assignment route.
// The claim itself is neither updated nor renewed. Model cascades without
// an authenticated editor carry no actor stamp and skip notification.
func notifyClaimedIssueEdit(tx core.App, issue *core.Record, changes map[string]fieldChange) error {
	by, stamped := issue.Get(auditActorKey).(releaser)
	if !stamped {
		return nil
	}
	var fields []string
	for _, name := range []string{"title", "description", "state", "priority", "parent"} {
		if _, changed := changes[name]; changed {
			fields = append(fields, name)
		}
	}
	if len(fields) == 0 {
		return nil
	}
	held, err := currentClaim(tx, issue.Id)
	if err != nil {
		return err
	}
	if held == nil || holdOf(held, by) == HoldCaller {
		return nil
	}
	actor := "An administrator"
	if by.memberID != "" {
		actor = storedName(tx, issue, by.memberID, "An unknown member")
		if actor == outsideTeam {
			actor = "A member outside this team"
		} else {
			actor = byline(actor, by.agent)
		}
	}
	comments, err := tx.FindCollectionByNameOrId("comments")
	if err != nil {
		return err
	}
	comment := core.NewRecord(comments)
	comment.Set("issue", issue.Id)
	comment.Set("author_kind", systemAuthorKind)
	comment.Set("server_record", true)
	// Name changed fields without copying member-supplied prose into a system comment.
	comment.Set("body", fmt.Sprintf("%s edited this claimed issue (%s). Re-read the issue before continuing.", actor, strings.Join(fields, ", ")))
	return tx.Save(comment)
}
