package gopb

import (
	"crypto/sha256"
	"database/sql"
	"encoding/base32"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime"
	"net/http"
	"regexp"
	"strings"

	"github.com/pocketbase/dbx"
	"github.com/pocketbase/pocketbase/apis"
	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/router"
)

// Older PocketBase servers ignore unknown headers. A flagged CLI create or
// comment checks its collection's authenticated endpoint before writing
// rather than assuming that sending Idempotency-Key established a guarantee.
// Each collection has its own endpoint because support arrived separately: a
// server with keyed issues (LLL-438) may predate keyed comments (LLL-700).
func registerIdempotencyRoutes(routes *router.Router[*core.RequestEvent]) {
	for _, collection := range []string{"issues", "comments"} {
		routes.GET("/api/lll/"+collection+"/idempotency", func(e *core.RequestEvent) error {
			return e.JSON(http.StatusOK, map[string]bool{"supported": true})
		}).Bind(apis.RequireAuth())
	}
}

// registerIdempotency binds keyed creation for issues, scoped per team
// (LLL-438), and for comments, scoped per issue (LLL-700). A comment cannot
// move to another issue (LLL-678), so its reservation stays where it was made.
func registerIdempotency(app core.App) {
	registerKeyedCreate(app, "issues", "team", "creator")
	registerKeyedCreate(app, "comments", "issue", "author")
	registerKeyedUpload(app)
}

// registerKeyedCreate makes a create on collection idempotent under an
// Idempotency-Key header. scope is the field the key is unique within, and
// owner the member field forced to the authenticated member before the
// payload is fingerprinted, so one member's retry never matches another's.
func registerKeyedCreate(app core.App, collection, scope, owner string) {
	// Metadata is server-owned, including when an API client supplies fields
	// directly. Updates preserve the original creation fingerprint.
	app.OnRecordUpdateRequest(collection).BindFunc(func(e *core.RecordRequestEvent) error {
		for _, name := range []string{"idempotency_key", "idempotency_fingerprint"} {
			e.Record.Set(name, e.Record.Original().GetString(name))
		}
		return e.Next()
	})
	app.OnRecordCreateRequest(collection).BindFunc(func(e *core.RecordRequestEvent) error {
		e.Record.Set("idempotency_key", "")
		e.Record.Set("idempotency_fingerprint", "")
		key := strings.TrimSpace(e.Request.Header.Get("Idempotency-Key"))
		if key == "" {
			if _, present := e.Request.Header["Idempotency-Key"]; present {
				return e.BadRequestError("Idempotency-Key must not be empty", nil)
			}
			return e.Next()
		}
		media, _, err := mime.ParseMediaType(e.Request.Header.Get("Content-Type"))
		if err != nil || media != "application/json" {
			return e.BadRequestError("Idempotency-Key requires an application/json creation request", nil)
		}
		info, err := e.RequestInfo()
		if err != nil {
			return err
		}
		payload := make(map[string]any, len(info.Body))
		for name, value := range info.Body {
			if name != "idempotency_key" && name != "idempotency_fingerprint" {
				payload[name] = value
			}
		}
		if e.Auth != nil && e.Auth.Collection().Name == "members" {
			payload[owner] = e.Auth.Id
		}
		canonical, err := json.Marshal(payload)
		if err != nil {
			return e.BadRequestError("cannot fingerprint the creation payload", err)
		}
		digest := sha256.Sum256(canonical)
		fingerprint := hex.EncodeToString(digest[:])

		originalApp := e.App
		defer func() { e.App = originalApp }()
		var reused *core.Record
		err = originalApp.RunInTransaction(func(tx core.App) error {
			e.App = tx
			existing, err := tx.FindFirstRecordByFilter(collection,
				scope+"={:scope} && idempotency_key={:key}",
				dbx.Params{"scope": e.Record.GetString(scope), "key": key})
			if err == nil {
				// A replay hands back only what the caller still reads: a
				// teammate may have moved the issue out of the caller's
				// project grant (LLL-547). Same answer as a changed payload.
				hidden := e.Auth != nil && !e.Auth.IsSuperuser() && collection == "issues" &&
					!effectiveAccess(tx, e.Auth).seesIssue(existing.GetString("team"), existing.GetString("project"))
				if hidden || existing.GetString("idempotency_fingerprint") != fingerprint {
					return router.NewApiError(http.StatusConflict,
						"Idempotency-Key '"+key+"' was already used for a different creation payload", nil)
				}
				reused = existing
				return nil
			}
			if !errors.Is(err, sql.ErrNoRows) {
				return err
			}
			e.Record.Set("idempotency_key", key)
			e.Record.Set("idempotency_fingerprint", fingerprint)
			return e.Next()
		})
		e.App = originalApp
		if err != nil || reused == nil {
			return err
		}
		e.Record = reused
		if err := apis.EnrichRecord(e.RequestEvent, reused); err != nil {
			return err
		}
		result := reused.PublicExport()
		result["reused"] = true
		return e.JSON(http.StatusOK, result)
	})
}

// storedFileToken matches the ten random characters PocketBase puts before a
// stored file name's extension. Only the extension can contain a dot.
var storedFileToken = regexp.MustCompile(`_([a-z0-9]{10})(\..*)?$`)

// registerKeyedUpload makes attaching a file to an issue idempotent under an
// Idempotency-Key header (LLL-1035). An upload adds to the issue's file list
// and creates no record that could hold the key, so the stored file name
// does: its ten random characters are derived from the member, the key, the
// file's name and its bytes. A repeat derives characters the issue already
// has and is answered with the issue as it is, nothing else it carried
// applied. serializeRecordUpdates holds the issue's lock, so two copies
// cannot both miss. Removing the attachment frees the key.
func registerKeyedUpload(app core.App) {
	app.OnRecordUpdateRequest("issues").BindFunc(func(e *core.RecordRequestEvent) error {
		key := strings.TrimSpace(e.Request.Header.Get("Idempotency-Key"))
		files := e.Record.GetUnsavedFiles("attachments")
		if key == "" || len(files) == 0 {
			return e.Next()
		}
		if len(files) > 1 {
			return e.BadRequestError("Idempotency-Key takes one attachment per request", nil)
		}
		file := files[0]
		at := storedFileToken.FindStringSubmatchIndex(file.Name)
		if at == nil {
			return e.InternalServerError("cannot key the attachment's stored name", nil)
		}
		member := ""
		if e.Auth != nil {
			member = e.Auth.Id
		}
		content, err := file.Reader.Open()
		if err != nil {
			return err
		}
		defer content.Close()
		digest := sha256.New()
		fmt.Fprintf(digest, "%q %q %q ", member, key, file.OriginalName)
		if _, err := io.Copy(digest, content); err != nil {
			return err
		}
		token := strings.ToLower(base32.StdEncoding.EncodeToString(digest.Sum(nil))[:10])
		for _, name := range e.Record.Original().GetStringSlice("attachments") {
			if stored := storedFileToken.FindStringSubmatch(name); stored == nil || stored[1] != token {
				continue
			}
			current, err := e.App.FindRecordById("issues", e.Record.Id)
			if err != nil {
				return err
			}
			if err := apis.EnrichRecord(e.RequestEvent, current); err != nil {
				return err
			}
			result := current.PublicExport()
			result["reused"] = true
			return e.JSON(http.StatusOK, result)
		}
		file.Name = file.Name[:at[2]] + token + file.Name[at[3]:]
		return e.Next()
	})
}
