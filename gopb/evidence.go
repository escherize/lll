package gopb

import (
	"errors"
	"net/http"
	"strconv"
	"strings"

	"github.com/pocketbase/pocketbase/apis"
	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/filesystem"
	"github.com/pocketbase/pocketbase/tools/router"
)

// Evidence (LLL-437). One record is one command that was run for an issue:
// the command, its exit code and optionally one file it produced
// (pb_migrations/1795200437_evidence.js has the schema). It states what ran;
// a nonzero exit code is recorded like any other.
//
// The one evidence write is here. The collection's create, update and delete
// rules are null, so the member is the authenticated one, and nothing
// updates a record: there is no route for it, and registerEvidenceGuard
// refuses a superuser's create and update through the records API.

// evidenceInput is one evidence write as a request names it. exitCode is a
// value the caller sent: the route refuses a request without one, because 0
// is a claim of success and must not be a default.
type evidenceInput struct {
	command  string
	exitCode int
	artifact *filesystem.File
}

// recordEvidence stores one evidence record on the issue for `by`. Finished
// issues take evidence too: a check after the merge is still evidence.
func recordEvidence(app core.App, issueID string, in evidenceInput, by releaser) (*core.Record, error) {
	issue, err := app.FindRecordById("issues", issueID)
	if err != nil {
		return nil, err
	}
	collection, err := app.FindCollectionByNameOrId("evidence")
	if err != nil {
		return nil, err
	}
	record := core.NewRecord(collection)
	stampActor(record, by)
	record.Set("issue", issueID)
	record.Set("command", in.command)
	record.Set("exit_code", in.exitCode)
	if in.artifact != nil {
		record.Set("artifact", in.artifact)
	}
	record.Set("member", by.memberID)
	record.Set("member_name", askMemberName(app, issue, by.memberID))
	record.Set("agent", by.agent)
	return record, app.Save(record)
}

func (proof writableIssue) evidence(in evidenceInput, by releaser) (*core.Record, error) {
	return useIssueWrite(proof, func(s *issueWriteScope) (*core.Record, error) {
		return recordEvidence(s.app, s.issueID, in, s.stamp(by))
	})
}

// evidenceRequest reads the write from a JSON body, or from a multipart form
// when an artifact is uploaded with it. The form's values are read as text:
// a command of "true" or "0" is a command, not a boolean or a number.
func evidenceRequest(re *core.RequestEvent) (evidenceInput, string, error) {
	invalid := func(message string) (evidenceInput, string, error) {
		return evidenceInput{}, "", re.BadRequestError(message, nil)
	}
	var in evidenceInput
	var agent string
	var exitCode *int
	if strings.HasPrefix(strings.ToLower(re.Request.Header.Get("Content-Type")), "multipart/form-data") {
		// The file field's own limit is 20 MiB; this bounds what is read at all.
		re.Request.Body = http.MaxBytesReader(re.Response, re.Request.Body, 21<<20)
		files, err := re.FindUploadedFiles("artifact")
		if err != nil && !errors.Is(err, http.ErrMissingFile) {
			return invalid("the artifact could not be read, or is larger than 20 MiB")
		}
		if len(files) > 1 {
			return invalid("evidence takes one artifact")
		}
		if len(files) == 1 {
			in.artifact = files[0]
		}
		// PostFormValue: the body's fields only, never the URL's query.
		in.command = re.Request.PostFormValue("command")
		agent = re.Request.PostFormValue("agent")
		if code, err := strconv.Atoi(strings.TrimSpace(re.Request.PostFormValue("exit_code"))); err == nil {
			exitCode = &code
		}
	} else {
		var body struct {
			Command  string `json:"command"`
			ExitCode *int   `json:"exit_code"`
			Agent    string `json:"agent"`
		}
		re.Request.Body = http.MaxBytesReader(re.Response, re.Request.Body, 64<<10)
		if err := re.BindBody(&body); err != nil {
			return invalid("evidence requires a command and an integer exit_code")
		}
		in.command, exitCode, agent = body.Command, body.ExitCode, body.Agent
	}
	in.command = strings.TrimSpace(in.command)
	if in.command == "" {
		return invalid("evidence requires the command that was run")
	}
	if exitCode == nil {
		return invalid("evidence requires the command's exit_code as an integer (0 is not assumed)")
	}
	in.exitCode = *exitCode
	if !agentLabelShape.MatchString(agent) {
		return invalid(agentLabelRule)
	}
	return in, agent, nil
}

func registerEvidenceRoutes(routes *router.Router[*core.RequestEvent], writes *issueWriteLocks) {
	// Record evidence. Anyone who may write the issue's team may; `member`
	// records who did, from the credential.
	routes.POST("/api/lll/issues/{issue}/evidence", func(re *core.RequestEvent) error {
		// Before the body is read: a caller who may not write this issue's
		// team does not get an upload parsed.
		if err := issueWritable(re, re.Request.PathValue("issue")); err != nil {
			return err
		}
		in, agent, err := evidenceRequest(re)
		if err != nil {
			return err
		}
		by := releaser{agent: agent, origin: originHost(re.Request)}
		unlock := writes.acquire(re.Request.PathValue("issue"))
		defer unlock()
		record, err := withWritableIssue(re, func(issue writableIssue) (*core.Record, error) {
			return issue.evidence(in, by)
		})
		if err != nil {
			// A field the schema refused (a command or artifact over its
			// limit) answers 400 with the field named.
			return writeFailure(re, err, "issue or member no longer exists", "invalid evidence", "evidence transaction failed")
		}
		return re.JSON(http.StatusOK, record)
	}).Bind(apis.RequireAuth("members", core.CollectionNameSuperusers))
}

// registerEvidenceGuard keeps a record as it was written. The null update
// rule already refuses members; this refuses a superuser too, so evidence is
// never rewritten through the API. gopb's own saves (a deleted member's
// relation being cleared) are model saves, which no request hook sees.
//
// A create through the records API is refused for a superuser as well: it
// could name any member and leave the exit code out. The route is the one
// way in. A superuser may still delete a record, as it may an audit row.
func registerEvidenceGuard(app core.App) {
	app.OnRecordCreateRequest("evidence").BindFunc(func(e *core.RecordRequestEvent) error {
		return e.ForbiddenError("evidence is recorded through /api/lll/issues/{issue}/evidence", nil)
	})
	app.OnRecordUpdateRequest("evidence").BindFunc(func(e *core.RecordRequestEvent) error {
		return e.ForbiddenError("evidence is immutable once recorded; record a new one instead", nil)
	})
}
