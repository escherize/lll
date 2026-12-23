// Package gopb embeds PocketBase behind a single function so that Lisette's
// bindgen only has to bind this tiny surface. Binding PocketBase directly
// fails on lis 0.7.0: transitive typedefs for golang.org/x/crypto/acme
// (references the GOEXPERIMENT-only encoding/json/jsontext package) and
// github.com/dop251/goja/parser (Go-style \uXXXX escapes in const strings)
// do not parse, and fixes would live in the gitignored target/ cache.
package gopb

import (
	"fmt"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/dop251/goja"
	"github.com/escherize/lll/pb"
	validation "github.com/pocketbase/ozzo-validation/v4"
	"github.com/pocketbase/pocketbase"
	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/plugins/jsvm"
	"github.com/pocketbase/pocketbase/plugins/migratecmd"
)

// Serve runs PocketBase in-process and blocks until shutdown (an interrupt
// signal triggers PB's own graceful shutdown, after which Serve returns).
// It mirrors the prebuilt binary's `serve` command: jsvm hooks + JS
// migrations are registered, and migrations auto-apply before the server
// starts listening. The superuser is upserted right before listening, same
// semantics as `pocketbase superuser upsert` followed by `serve`.
//
// The migrations come from the binary (pb.Migrations), not the working
// directory, so a copied `lll` boots anywhere -- TASK-80. The caller no longer
// passes a migrations path.
// recordsPath is every record CRUD route: list, view, create, update, delete.
var recordsPath = regexp.MustCompile(`^/api/collections/[^/]+/records(/|$)`)

// teamKeyShape is the one team key rule (LLL-628): an uppercase letter, then
// up to 15 uppercase letters, digits, '_' or '-'. The CLI checks the same
// pattern before it writes (records.team_key_problem).
var teamKeyShape = regexp.MustCompile(`^[A-Z][A-Z0-9_-]{0,15}$`)

const teamKeyRule = "a team key is a letter followed by up to 15 letters, digits, '_' or '-' (^[A-Z][A-Z0-9_-]{0,15}$ after uppercasing), e.g. ENG or WEB-2"

const anonMessage = "authentication required: send a member token as 'Authorization: Bearer ...' - 'lll login' for a person, 'lll token create' for an agent"

// allowedOriginsSpec and webURL are LLL_ALLOWED_ORIGINS and LLL_WEB_URL as the
// caller's settings carry them (LLL-486): the server reads no environment, so
// a scratch boot that ignores its inherited LLL_* values really does.
func Serve(dataDir, addr, adminEmail, adminPassword, version, allowedOriginsSpec, webURL string) error {
	origins, err := allowedOrigins(allowedOriginsSpec)
	if err != nil {
		return err
	}
	bindHost := hostName(addr)

	migrationsDir, err := materializeMigrations(dataDir)
	if err != nil {
		return err
	}
	board, err := boardID(dataDir)
	if err != nil {
		return fmt.Errorf("reading the board id in %s: %w", dataDir, err)
	}

	app := pocketbase.NewWithConfig(pocketbase.Config{
		DefaultDataDir: dataDir,
		// lll prints its own admin/board summary; PocketBase's three-line
		// "Server started at" banner would duplicate it. Only the banner is
		// suppressed -- startup errors still reach stdout.
		HideStartBanner: true,
	})

	// jsvm is what applies pb_migrations/*.js -- without it the database boots
	// with no collections. It also loads JS hooks, but there are none: the two
	// issue-create hooks are Go, below. MigrationsDir is the unpacked copy of
	// the embedded tree, since jsvm reads the directory with os.ReadDir and
	// takes no fs.FS.
	jsvm.MustRegister(app, jsvm.Config{
		MigrationsDir: migrationsDir,
		OnInit:        bindMigrationsDir(migrationsDir),
	})

	registerIssueProvenance(app)
	registerDocAuthor(app)
	registerIdempotency(app)
	registerAuditLog(app)
	registerWebhookDelivery(app)
	registerWebhookRecords(app)
	registerMemberGuards(app)
	registerMemberNameGuard(app)
	registerMemberUpdateTx(app) // after the name guard: name lock, then transaction
	registerMemberScopeDefault(app)
	registerPermissionEvents(app)
	registerRosterScope(app)
	registerScopedRefGuard(app)
	registerFilterNameGuards(app)
	registerIssuePrecondition(app)
	registerClaimedAssigneeGuard(app)
	registerFinishRelease(app)
	registerArchivedTeamGuard(app)
	registerAssigneeTeamGuard(app)
	registerClaimedIssueDeleteGuard(app)
	registerOpenAskDeleteGuard(app)
	registerSystemCommentGuard(app)
	registerIssueNumbering(app)
	registerClaimEventActors(app)
	registerClaimExpiry(app)
	registerRealtimeKeepalive(app, realtimeKeepalive)
	// LLL-235: a team key is uppercase, whoever writes it. Keys were stored
	// as typed, so 'eng' and 'ENG' were two teams the unique index was happy
	// with and prose could not tell apart, and every other surface - the
	// derived issue key, the rail, the docs - assumes uppercase. Normalising
	// here rather than in the CLI makes it true for the raw API and any
	// future writer too, which is what "one rule" has to mean.
	//
	// LLL-628: and it has a shape. Keys reach URLs, filenames, shell-pasted
	// bot prompts and HTML, and a full member could create Q"<B>$(ID). A new
	// key, or a changed one, must match teamKeyShape; an unchanged legacy key
	// still takes unrelated edits (archiving, renaming the display name), and
	// 1792100000_report_bad_team_keys.js logs any that exist.
	normalizeTeamKey := func(e *core.RecordEvent) error {
		key := strings.ToUpper(e.Record.GetString("key"))
		e.Record.Set("key", key)
		if e.Record.IsNew() || key != strings.ToUpper(e.Record.Original().GetString("key")) {
			if !teamKeyShape.MatchString(key) {
				return validation.Errors{"key": validation.NewError("validation_team_key", teamKeyRule)}
			}
		}
		return e.Next()
	}
	app.OnRecordCreate("teams").BindFunc(normalizeTeamKey)
	app.OnRecordUpdate("teams").BindFunc(normalizeTeamKey)
	app.OnRecordCreate("issues").BindFunc(func(e *core.RecordEvent) error {
		// Keep the max-number read and record insertion on PocketBase's
		// serialized writer connection. Reading before that transaction lets
		// concurrent requests choose the same otherwise-valid number.
		originalApp := e.App
		defer func() { e.App = originalApp }()
		return originalApp.RunInTransaction(func(txApp core.App) error {
			e.App = txApp
			if err := issueDefaults(txApp, e.Record); err != nil {
				return err
			}
			return e.Next()
		})
	})
	// Last, so the check and the write share one transaction with nothing
	// bound after it.
	registerOpenAskGuard(app)
	registerEvidenceGuard(app)
	registerIssueTreeGuard(app)
	registerTeamRefGuard(app)

	migratecmd.MustRegister(app, app.RootCmd, migratecmd.Config{
		Dir:          migrationsDir,
		TemplateLang: migratecmd.TemplateLangJS,
	})

	var issueUpdates issueWriteLocks
	app.OnServe().BindFunc(func(e *core.ServeEvent) error {
		registerIdempotencyRoutes(e.Router)
		registerActivityRoutes(e.Router)
		registerClaimRoutes(e.Router, &issueUpdates)
		registerAskRoutes(e.Router, &issueUpdates)
		registerEvidenceRoutes(e.Router, &issueUpdates)
		registerBotRoutes(e.Router)
		registerProjectCascadeRoutes(e.Router)
		registerAccessRoute(e.Router)
		registerPermissionRoutes(e.Router)
		registerLinkTokenRoute(e.Router)
		registerInviteRoutes(e.Router)
		registerReferenceRoutes(e.Router, &issueUpdates)
		registerIssueCounterRoutes(e.Router)
		e.Router.GET("/api/lll/issues/parents", func(re *core.RequestEvent) error {
			return re.JSON(http.StatusOK, map[string]bool{"supported": true})
		})
		e.Router.GET("/.well-known/lll", func(re *core.RequestEvent) error {
			return re.JSON(http.StatusOK, apiDiscovery(version, webURL))
		})
		// LLL-676: no "*" CORS, no rebinding Host on loopback, no
		// well-known administrator password (browser_guard.go).
		guardBrowsers(e.Router, origins, bindHost)
		if err := retireFallbackAdmin(e.App, adminEmail, adminPassword, os.Stdout); err != nil {
			return err
		}
		if err := upsertSuperuser(e.App, adminEmail, adminPassword); err != nil {
			return err
		}
		if err := ensureNameIndex(e.App, os.Stderr); err != nil {
			return err
		}
		// TASK-319: a record request that carries no auth at all is told so.
		// PocketBase applies a list rule as a FILTER, so an anonymous list
		// answered 200 and nothing, which every client except lll's own read
		// as "no issues"; view/update/delete answered 404 and create 400.
		// This is router middleware rather than the record hooks because the
		// view/update/delete hooks fire AFTER the rule-filtered lookup, by
		// which point the answer is already a 404. Rules still decide what an
		// authenticated caller sees; this only turns silence into a 401 for
		// callers who sent no token. Existence leaks nothing: the refusal is
		// the same for every collection and record and precedes the lookup.
		// Only /api/collections/<name>/records... is matched, so password
		// login, impersonation and /api/health are untouched.
		// LLL-925: every response names this board, /api/health included.
		e.Router.BindFunc(func(re *core.RequestEvent) error {
			re.Response.Header().Set(BoardHeader, board)
			return re.Next()
		})
		e.Router.BindFunc(func(re *core.RequestEvent) error {
			if re.Auth == nil && recordsPath.MatchString(re.Request.URL.Path) {
				return re.UnauthorizedError(anonMessage, nil)
			}
			return re.Next()
		})
		e.Router.BindFunc(serializeRecordUpdates(&issueUpdates))
		e.Router.BindFunc(refuseReadOnlyWrites)
		e.Router.BindFunc(refuseTeamManagement)
		e.Router.BindFunc(refuseRosterProbes)
		return e.Next()
	})

	// Bootstrap explicitly: Execute()'s skipBootstrap() sniffs os.Args, which
	// hold lll's arguments ("up" is not a PB command), so it would wrongly
	// skip bootstrapping.
	if err := app.Bootstrap(); err != nil {
		return err
	}

	// Route through the real serve command (not apis.Serve directly) so we
	// inherit its exact behavior, including RunAllMigrations before listening.
	app.RootCmd.SetArgs([]string{"serve", "--http", addr})
	return app.Start()
}

// materializeMigrations writes the embedded migrations to a directory beside
// the data dir and returns its path.
//
// Unpacking rather than handing PocketBase an fs.FS is forced by the plugin:
// jsvm.Config takes MigrationsDir as a string and loads it with os.ReadDir
// (plugins/jsvm/jsvm.go, filesContent), so there is no fs.FS seam. Worse,
// filesContent treats a MISSING directory as an empty one and returns no
// error, which is how a wrong path used to produce a collection-less database
// that only failed later with 404 "Missing collection context" -- the failure
// mode up.lis's check_pb_dir guard existed to pre-empt. Unpacking makes the
// directory always exist, so the guard is gone (TASK-80).
//
// It lives INSIDE the data dir, not beside it and not in os.TempDir. Beside it
// is what PocketBase defaults to, but with the default --pb-dir of pb/pb_data
// that resolves to the checkout's own pb/pb_migrations, and rewriting the
// tracked source of the embed from the embed is a loop nobody wants to debug.
// Inside means the copy shares the database's lifetime, so a throwaway
// --pb-dir throws the copy away with it.
//
// The directory is REPLACED, not written over, every boot. Overwriting alone
// leaves any file the embed no longer contains -- a migration deleted or
// renamed in a later release stays behind and keeps being applied. That matters
// most exactly where it is hardest to see: the Fly deployment runs with
// --pb-dir /data/pb_data, a durable mounted volume (fly.toml [mounts]), so a
// stale file there survives every deploy until someone notices. Removing first
// makes the directory an exact mirror of the binary that booted it. The files
// are small and there are 15 of them; the write cost is not worth reasoning
// about, the drift is.
func materializeMigrations(dataDir string) (string, error) {
	// Absolute, because bindMigrationsDir hands it to require.
	dir, err := filepath.Abs(filepath.Join(dataDir, "pb_migrations"))
	if err != nil {
		return "", fmt.Errorf("resolving the migrations directory: %w", err)
	}
	if err := os.RemoveAll(dir); err != nil {
		return "", fmt.Errorf("clearing the migrations directory %s: %w", dir, err)
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", fmt.Errorf("creating the migrations directory %s: %w", dir, err)
	}

	// The whole tree, so lib/rules.js comes along. jsvm loads only the
	// top-level files as migrations; a subdirectory is for require.
	if err := os.CopyFS(dir, pb.Migrations()); err != nil {
		return "", fmt.Errorf("writing the embedded migrations to %s: %w", dir, err)
	}

	return dir, nil
}

// bindMigrationsDir gives every migration `__migrations`, the absolute path
// of the unpacked migrations directory, so a migration can
// require(`${__migrations}/lib/rules.js`) (LLL-657). jsvm runs each migration
// as a script at <cwd>/pb.js, so a relative require resolves against the
// process working directory, which `lll up` does not fix.
func bindMigrationsDir(dir string) func(*goja.Runtime) {
	return func(vm *goja.Runtime) {
		vm.Set("__migrations", dir)
	}
}

// issueDefaults assigns the per-team issue number (issue_numbers.go) and the
// default board position on create. Both were JavaScript in pb_hooks/main.pb.js until the
// gopb commit-pin loop went away and Go became the cheaper place to put them.
//
// Each only fires when the client sent nothing, which is load-bearing in both
// cases: it lets the unique (team, number) index reject a forged duplicate
// rather than silently renumbering it, and it lets a drag-to-reorder PATCH keep
// the explicit fractional sort it computed.
func issueDefaults(app core.App, record *core.Record) error {
	if err := nextIssueNumber(app, record); err != nil {
		return err
	}

	if record.GetFloat("sort") == 0 {
		top, err := app.FindRecordsByFilter("issues", "id != ''", "-sort", 1, 0)
		if err != nil {
			return err
		}
		next := 1.0
		if len(top) > 0 {
			next = math.Floor(top[0].GetFloat("sort")) + 1
		}
		record.Set("sort", next)
	}

	return nil
}

// upsertSuperuser mirrors `pocketbase superuser upsert <email> <password>`.
func upsertSuperuser(app core.App, email, password string) error {
	superusers, err := app.FindCachedCollectionByNameOrId(core.CollectionNameSuperusers)
	if err != nil {
		return err
	}

	record, err := app.FindAuthRecordByEmail(superusers, email)
	if err != nil {
		record = core.NewRecord(superusers)
	}

	record.SetEmail(email)
	record.SetPassword(password)

	return app.Save(record)
}

// apiDiscovery is the API listener's public /.well-known/lll document. It
// always names the service and version, so a CLI pointed at this port still
// notices version skew (LLL-652). A direct API listener cannot infer the
// public board origin, so web_url appears only when the operator advertises
// it; the combined board listener advertises its own origin independently,
// without trusting forwarded headers. Both list Capabilities (LLL-710).
func apiDiscovery(version, boardURL string) map[string]any {
	doc := map[string]any{"service": "lll", "version": version, "capabilities": Capabilities()}
	if boardURL != "" {
		doc["web_url"] = boardURL
	}
	return doc
}

// Capabilities names what this server supports that an older 1.x server may
// not (LLL-710). The CLI reads the list from /.well-known/lll and refuses a
// command whose capability is missing, before writing. Add a name when a
// feature ships; never remove or rename one. A server without the list
// predates it, so the CLI asks that feature's own support route instead.
func Capabilities() []string {
	return []string{"issues.idempotency", "comments.idempotency", "webhooks.activity", "issues.parents", "bots.lifecycle", "projects.cascade", "permissions.teams", "permissions.workspace", "invites.manage", "permissions.bot_disable"}
}
