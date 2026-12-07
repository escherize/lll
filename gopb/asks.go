package gopb

import (
	"fmt"
	"net/http"
	"strings"

	"github.com/pocketbase/dbx"
	validation "github.com/pocketbase/ozzo-validation/v4"
	"github.com/pocketbase/pocketbase/apis"
	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/router"
	"github.com/pocketbase/pocketbase/tools/types"
)

// Asks (LLL-837). An ask is a question on an issue that a person has to
// answer (pb_migrations/1795100000_asks.js has the schema). An issue needs a
// human exactly when it has an open ask; nothing stores that flag.
//
// Every ask write is here. The collection's create, update and delete rules
// are null, so the asker is the authenticated member and an answer lands
// only on an ask that is still open, both checked in the write's
// transaction.

const (
	askOpen       = "open"
	askAnswered   = "answered"
	askUnanswered = "unanswered"
)

// openAsks is the issue's open asks, oldest first.
func openAsks(app core.App, issueID string) ([]*core.Record, error) {
	return app.FindRecordsByFilter("asks", "issue={:issue} && status='open'", "created,@rowid", 0, 0, dbx.Params{"issue": issueID})
}

func finished(state string) bool { return state == "done" || state == "cancelled" }

// askRefusal is a well-formed request the ask rules say no to: 409 with a
// stable code at data.code (issue_finished, ask_closed, open_asks).
func askRefusal(code, message string) error {
	return withCode(router.NewApiError(http.StatusConflict, message, nil), code)
}

// openAsk records a question on an open issue. A finished issue takes none:
// done and cancelled issues have no open ask (registerOpenAskGuard), and an
// ask opened on one would break that.
//
// forMember, when given, is who the ask is for. It must be a member the
// asker may see who can see the issue's team; a missing member, a hidden one
// and one outside the team are refused alike, so the refusal confirms
// nothing about a member the asker cannot see.
func openAsk(app core.App, issueID, question, forMember string, by releaser) (*core.Record, error) {
	var ask *core.Record
	err := app.RunInTransaction(func(tx core.App) error {
		issue, err := tx.FindRecordById("issues", issueID)
		if err != nil {
			return err
		}
		if finished(issue.GetString("state")) {
			return askRefusal("issue_finished", fmt.Sprintf("the issue is %s; reopen it before asking", issue.GetString("state")))
		}
		if forMember != "" {
			target, err := tx.FindRecordById("members", forMember)
			visible := err == nil && effectiveAccess(tx, target).seesIssue(issue.GetString("team"), issue.GetString("project"))
			if visible && by.memberID != "" {
				asker, err := tx.FindRecordById("members", by.memberID)
				visible = err == nil && rosterSees(tx, asker, target)
			}
			if !visible {
				return validation.Errors{"for_member": validation.NewError("validation_ask_for",
					"the ask must be for a member who can see this issue's team")}
			}
		}
		collection, err := tx.FindCollectionByNameOrId("asks")
		if err != nil {
			return err
		}
		ask = core.NewRecord(collection)
		stampActor(ask, by)
		ask.Set("issue", issueID)
		ask.Set("question", question)
		ask.Set("asker", by.memberID)
		ask.Set("asker_name", askMemberName(tx, issue, by.memberID))
		ask.Set("agent", by.agent)
		ask.Set("for_member", forMember)
		ask.Set("status", askOpen)
		return tx.Save(ask)
	})
	return ask, err
}

// ownAsk is true when by is the actor that opened the ask: the same member
// under the same session label, both unlabelled included. An agent that
// could answer its own ask could clear its own needs-human flag. The same
// member under a different label is another session and may answer; who
// else may is not decided here. A superuser names no member and is never
// the asker.
func ownAsk(ask *core.Record, by releaser) bool {
	return by.memberID != "" && ask.GetString("asker") == by.memberID && ask.GetString("agent") == by.agent
}

// askMemberName is the name an ask keeps beside a member relation, so the
// ask still says who asked or answered after that member is deleted and the
// relation is cleared. It follows the rule for names in server-written
// comments (storedName): a member not on the team's roster is stored as
// outsideTeam. "" for a superuser, who names no member.
func askMemberName(app core.App, issue *core.Record, memberID string) string {
	if memberID == "" {
		return ""
	}
	return storedName(app, issue, memberID, "")
}

// answerAsk closes an open ask with its answer. The ask is read inside the
// transaction, so of two answers to one ask the second is refused
// (ask_closed) instead of overwriting the first. The asker's own answer is
// refused (own_ask).
func answerAsk(app core.App, issueID, askID, answer string, by releaser) (*core.Record, error) {
	var ask *core.Record
	err := app.RunInTransaction(func(tx core.App) error {
		found, err := tx.FindRecordById("asks", askID)
		if err != nil || found.GetString("issue") != issueID {
			return router.NewNotFoundError("", nil)
		}
		if found.GetString("status") != askOpen {
			return askRefusal("ask_closed", fmt.Sprintf("the ask is already %s", found.GetString("status")))
		}
		if ownAsk(found, by) {
			return askRefusal("own_ask", "you opened this ask, so you cannot answer it: someone else has to, "+
				"another member or another session of this member under its own agent label")
		}
		issue, err := tx.FindRecordById("issues", issueID)
		if err != nil {
			return err
		}
		stampActor(found, by)
		found.Set("status", askAnswered)
		found.Set("answer", answer)
		found.Set("answered_by", by.memberID)
		found.Set("answered_by_name", askMemberName(tx, issue, by.memberID))
		found.Set("answered_agent", by.agent)
		found.Set("closed", types.NowDateTime())
		ask = found
		return tx.Save(found)
	})
	return ask, err
}

func (proof writableIssue) ask(question, forMember string, by releaser) (*core.Record, error) {
	return useIssueWrite(proof, func(s *issueWriteScope) (*core.Record, error) {
		return openAsk(s.app, s.issueID, question, forMember, s.stamp(by))
	})
}

func (proof writableIssue) answer(askID, answer string, by releaser) (*core.Record, error) {
	return useIssueWrite(proof, func(s *issueWriteScope) (*core.Record, error) {
		return answerAsk(s.app, s.issueID, askID, answer, s.stamp(by))
	})
}

func registerAskRoutes(routes *router.Router[*core.RequestEvent], writes *issueWriteLocks) {
	respond := func(re *core.RequestEvent, ask *core.Record, err error) error {
		if err != nil {
			return respondClaim(re, ClaimOutcome{}, err)
		}
		return re.JSON(http.StatusOK, ask)
	}

	// Open an ask. Anyone who may write the issue's team may ask.
	routes.POST("/api/lll/issues/{issue}/asks", func(re *core.RequestEvent) error {
		var body struct {
			Question string `json:"question"`
			For      string `json:"for_member"`
			Agent    string `json:"agent"`
		}
		re.Request.Body = http.MaxBytesReader(re.Response, re.Request.Body, 64<<10)
		if err := re.BindBody(&body); err != nil || strings.TrimSpace(body.Question) == "" {
			return re.BadRequestError("an ask requires a question", nil)
		}
		if !agentLabelShape.MatchString(body.Agent) {
			return re.BadRequestError(agentLabelRule, nil)
		}
		if err := issueWritable(re, re.Request.PathValue("issue")); err != nil {
			return err
		}
		by := releaser{agent: body.Agent, origin: originHost(re.Request)}
		unlock := writes.acquire(re.Request.PathValue("issue"))
		defer unlock()
		ask, err := withWritableIssue(re, func(issue writableIssue) (*core.Record, error) {
			return issue.ask(strings.TrimSpace(body.Question), body.For, by)
		})
		return respond(re, ask, err)
	}).Bind(apis.RequireAuth("members", core.CollectionNameSuperusers))

	// Answer an open ask. Anyone who may write the issue's team may answer;
	// answered_by records who did.
	routes.POST("/api/lll/issues/{issue}/asks/{ask}/answer", func(re *core.RequestEvent) error {
		var body struct {
			Answer string `json:"answer"`
			Agent  string `json:"agent"`
		}
		re.Request.Body = http.MaxBytesReader(re.Response, re.Request.Body, 64<<10)
		if err := re.BindBody(&body); err != nil || strings.TrimSpace(body.Answer) == "" {
			return re.BadRequestError("answering an ask requires the answer", nil)
		}
		if !agentLabelShape.MatchString(body.Agent) {
			return re.BadRequestError(agentLabelRule, nil)
		}
		if err := issueWritable(re, re.Request.PathValue("issue")); err != nil {
			return err
		}
		by := releaser{agent: body.Agent, origin: originHost(re.Request)}
		unlock := writes.acquire(re.Request.PathValue("issue"))
		defer unlock()
		ask, err := withWritableIssue(re, func(issue writableIssue) (*core.Record, error) {
			return issue.answer(re.Request.PathValue("ask"), strings.TrimSpace(body.Answer), by)
		})
		return respond(re, ask, err)
	}).Bind(apis.RequireAuth("members", core.CollectionNameSuperusers))
}

// registerOpenAskGuard refuses a move into done or cancelled while the issue
// has an open ask (owner decision 2026-11-29): the question would be lost
// under a finished card. A model hook, so it holds for every writer: the
// records API, /close, /assignment and the board.
//
// Force with a reason overrides it. Force is the marker that overrides open
// descendants (treeForceCloseKey: ?force=true on a PATCH, force on /close
// and /assignment); over an open ask it is refused without a reason
// (?reason= on a PATCH, reason on the routes). A forced finish closes each
// open ask as unanswered and leaves a comment naming who forced it, the
// questions, any open descendants the same force overrode, and the reason,
// in the transaction that saves the issue. Each ask's change, the comment
// and the state change are audited (audit.go).
func registerOpenAskGuard(app core.App) {
	app.OnRecordUpdate("issues").BindFunc(func(e *core.RecordEvent) error {
		// Earlier migrations save issues before the asks collection exists.
		if _, err := e.App.FindCachedCollectionByNameOrId("asks"); err != nil {
			return e.Next()
		}
		original := e.App
		defer func() { e.App = original }()
		return original.RunInTransaction(func(tx core.App) error {
			e.App = tx
			if err := settleOpenAsks(tx, e.Record); err != nil {
				return err
			}
			return e.Next()
		})
	})
}

func settleOpenAsks(tx core.App, issue *core.Record) error {
	state := issue.GetString("state")
	if !finished(state) {
		return nil
	}
	stored, err := tx.FindRecordById("issues", issue.Id)
	if err != nil {
		return err
	}
	if stored.GetString("state") == state {
		return nil
	}
	asks, err := openAsks(tx, issue.Id)
	if err != nil || len(asks) == 0 {
		return err
	}
	questions := make([]string, len(asks))
	for i, ask := range asks {
		questions[i] = fmt.Sprintf("%q", askExcerpt(ask.GetString("question")))
	}
	if !issue.GetBool(treeForceCloseKey) {
		what := "an open ask"
		if len(asks) > 1 {
			what = fmt.Sprintf("%d open asks", len(asks))
		}
		return askRefusal("open_asks", fmt.Sprintf(
			"this issue has %s: %s; answer first, or explicitly force the move to %s", what, strings.Join(questions, ", "), state))
	}
	by, _ := issue.Get(auditActorKey).(releaser)
	// Force alone overrides open descendants. Over an open ask it also owes
	// the asker a reason, on every path: a bare force that used to mean
	// "despite the descendants" must not close a question silently.
	if by.reason == "" {
		what := "an open ask"
		if len(asks) > 1 {
			what = fmt.Sprintf("%d open asks", len(asks))
		}
		return askRefusal("open_asks", fmt.Sprintf(
			"this issue has %s: %s; forcing the move to %s over an open ask needs a reason", what, strings.Join(questions, ", "), state))
	}
	// Count only descendants the closer reads (LLL-915): the comment is
	// readable by everyone who reads the issue, project grantees included.
	descendants, hiddenDescendants := 0, false
	if issue.Collection().Fields.GetByName("parent") != nil {
		if descendants, hiddenDescendants, err = openDescendantsSeen(tx, issue); err != nil {
			return err
		}
	}
	if err := closeUnanswered(tx, asks, by); err != nil {
		return err
	}
	return recordUnansweredAsks(tx, issue, questions, descendants, hiddenDescendants, by)
}

// closeUnanswered closes each open ask a force overrode, as by.
func closeUnanswered(tx core.App, asks []*core.Record, by releaser) error {
	for _, ask := range asks {
		stampActor(ask, by)
		ask.Set("status", askUnanswered)
		ask.Set("closed", types.NowDateTime())
		if err := tx.Save(ask); err != nil {
			return err
		}
	}
	return nil
}

// askForceDeleteKey marks, in the record's custom data, an issue delete
// that a request forced over its open asks. It is never persisted.
const askForceDeleteKey = "@lll_ask_force_delete"

// registerOpenAskDeleteGuard refuses an API delete of an issue that has an
// open ask (LLL-856, owner decision 2026-11-30). asks.issue cascades, so
// the delete used to take the question with it, unanswered and unrecorded.
//
// ?force=true with ?reason= overrides it, as on a forced finish
// (registerOpenAskGuard): each open ask is closed as unanswered in the
// transaction that deletes the issue, so the audit log keeps a row for the
// ask closing under whoever forced it, then the rows of the delete. No
// comment is written: it would be deleted with the issue.
//
// Like registerClaimedIssueDeleteGuard this is a request hook, so a cascade
// from deleting a team is unaffected, and serializeRecordUpdates holds the
// issue's lock, the one the ask routes take, across the check and the
// delete. A project cascade refuses an open ask itself
// (prepareProjectCascade).
func registerOpenAskDeleteGuard(app core.App) {
	app.OnRecordDeleteRequest("issues").BindFunc(func(e *core.RecordRequestEvent) error {
		forced, err := deleteOverOpenAsks(e.App, e.Record.Id, e.Request.URL.Query().Get("force") == "true", forcedReason(e.Request))
		if err != nil {
			return err
		}
		e.Record.Set(askForceDeleteKey, forced)
		return e.Next()
	})
	app.OnRecordDelete("issues").BindFunc(func(e *core.RecordEvent) error {
		if !e.Record.GetBool(askForceDeleteKey) {
			return e.Next()
		}
		original := e.App
		defer func() { e.App = original }()
		return original.RunInTransaction(func(tx core.App) error {
			e.App = tx
			asks, err := openAsks(tx, e.Record.Id)
			if err != nil {
				return err
			}
			by, _ := e.Record.Get(auditActorKey).(releaser)
			if err := closeUnanswered(tx, asks, by); err != nil {
				return err
			}
			return e.Next()
		})
	})
}

// deleteOverOpenAsks decides a requested delete of the issue: free with no
// open ask, refused (open_asks, naming the questions) with one unless the
// request forces it and gives a reason. True means the delete is a forced
// one that owes its open asks a close.
func deleteOverOpenAsks(app core.App, issueID string, force bool, reason string) (bool, error) {
	asks, err := openAsks(app, issueID)
	if err != nil || len(asks) == 0 {
		return false, err
	}
	questions := make([]string, len(asks))
	for i, ask := range asks {
		questions[i] = fmt.Sprintf("%q", askExcerpt(ask.GetString("question")))
	}
	what := "an open ask"
	if len(asks) > 1 {
		what = fmt.Sprintf("%d open asks", len(asks))
	}
	next := "answer first, or explicitly force the delete"
	if force {
		if reason != "" {
			return true, nil
		}
		next = "forcing the delete over an open ask needs a reason"
	}
	return false, askRefusal("open_asks", fmt.Sprintf("this issue has %s: %s; %s", what, strings.Join(questions, ", "), next))
}

// askExcerpt is a question as one line of at most 200 characters, for a
// refusal or a comment that quotes it.
func askExcerpt(question string) string {
	line := []rune(strings.Join(strings.Fields(question), " "))
	if len(line) > 200 {
		return string(line[:199]) + "…"
	}
	return string(line)
}

// recordUnansweredAsks writes the comment a forced finish owes the asker,
// as recordForcedRelease does for a forced release and under the same
// rules: the forcer is the author, the reason is the forcer's own words so
// the comment is not marked system, and server_record keeps anyone from
// editing or deleting it.
func recordUnansweredAsks(tx core.App, issue *core.Record, questions []string, descendants int, hiddenDescendants bool, by releaser) error {
	actor := "An administrator"
	if by.memberID != "" {
		name := storedName(tx, issue, by.memberID, "A former member")
		if name == outsideTeam {
			name = "A member outside this team"
		}
		actor = byline(name, by.agent)
	}
	what := "an open ask"
	if len(questions) > 1 {
		what = fmt.Sprintf("%d open asks", len(questions))
	}
	body := fmt.Sprintf("%s forced this issue to %s with %s unanswered:\n\n- %s", actor, issue.GetString("state"), what, strings.Join(questions, "\n- "))
	// The same force overrides open descendants; say so, so the comment
	// names everything it overrode.
	switch {
	case descendants > 0 && hiddenDescendants:
		body += fmt.Sprintf("\n\nThe same force also overrode %d open descendant(s), and others the closer cannot see, left unchanged.", descendants)
	case hiddenDescendants:
		body += "\n\nThe same force also overrode open descendants the closer cannot see, left unchanged."
	case descendants > 0:
		body += fmt.Sprintf("\n\nThe same force also overrode %d open descendant(s), left unchanged.", descendants)
	}
	body += "\n\nReason: " + by.reason
	comments, err := tx.FindCollectionByNameOrId("comments")
	if err != nil {
		return err
	}
	comment := core.NewRecord(comments)
	comment.Set("issue", issue.Id)
	comment.Set("author", by.memberID)
	comment.Set("server_record", true)
	comment.Set("body", body)
	stampActor(comment, by)
	return tx.Save(comment)
}
