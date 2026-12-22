package gopb

import (
	"net/http"
	"time"

	"github.com/pocketbase/dbx"
	"github.com/pocketbase/pocketbase/apis"
	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/router"
	"github.com/pocketbase/pocketbase/tools/types"
)

type inviteSummary struct {
	ID      string         `json:"id"`
	Creator string         `json:"creator"`
	Teams   []string       `json:"teams"`
	Mode    string         `json:"mode"`
	Expires types.DateTime `json:"expires"`
}

func outstandingInvites(app core.App, now time.Time) ([]*core.Record, error) {
	return app.FindRecordsByFilter("invites", "redeemed = '' && cancelled = '' && expires > {:now}", "expires,id", 0, 0, dbx.Params{"now": now.UTC().Format("2006-01-02 15:04:05.000Z")})
}

func registerInviteManagementRoutes(routes *router.Router[*core.RequestEvent]) {
	routes.GET("/api/lll/invites/support", func(re *core.RequestEvent) error {
		return re.JSON(http.StatusOK, map[string]bool{"supported": true})
	})
	routes.GET("/api/lll/invites", func(re *core.RequestEvent) error {
		result := []inviteSummary{}
		err := re.App.RunInTransaction(func(tx core.App) error {
			if err := authorizeInviteManagement(tx, re.Auth); err != nil {
				return err
			}
			records, err := outstandingInvites(tx, time.Now())
			if err != nil {
				return err
			}
			for _, record := range records {
				row := inviteSummary{ID: record.Id, Creator: "Deleted member", Teams: []string{}, Mode: record.GetString("mode"), Expires: record.GetDateTime("expires")}
				if record.GetBool("superuser") {
					row.Creator = "Superuser"
				} else if creator, err := tx.FindRecordById("members", record.GetString("creator")); err == nil {
					row.Creator = creator.GetString("name")
				}
				for _, id := range record.GetStringSlice("teams") {
					if team, err := tx.FindRecordById("teams", id); err == nil {
						row.Teams = append(row.Teams, team.GetString("key"))
					}
				}
				result = append(result, row)
			}
			return nil
		})
		if err != nil {
			return err
		}
		return re.JSON(http.StatusOK, result)
	}).Bind(apis.RequireAuth("members", core.CollectionNameSuperusers))
	routes.POST("/api/lll/invites/{id}/cancel", func(re *core.RequestEvent) error {
		err := re.App.RunInTransaction(func(tx core.App) error {
			if err := authorizeInviteManagement(tx, re.Auth); err != nil {
				return err
			}
			record, err := tx.FindRecordById("invites", re.Request.PathValue("id"))
			if err != nil {
				return re.NotFoundError("no such invite", nil)
			}
			if !record.GetDateTime("cancelled").IsZero() {
				return nil
			}
			if !record.GetDateTime("redeemed").IsZero() || !time.Now().Before(record.GetDateTime("expires").Time()) {
				return re.Error(http.StatusGone, "this invite is no longer outstanding", nil)
			}
			record.Set("cancelled", types.NowDateTime())
			return tx.Save(record)
		})
		if err != nil {
			return err
		}
		return re.JSON(http.StatusOK, map[string]bool{"cancelled": true})
	}).Bind(apis.RequireAuth("members", core.CollectionNameSuperusers))
}

func authorizeInviteManagement(app core.App, auth *core.Record) error {
	actor, err := lifecycleCaller(app, auth)
	if err != nil {
		return err
	}
	if actor.IsSuperuser() || mayInvite(actor) {
		return nil
	}
	return router.NewForbiddenError(mayNotInvite(actor.GetString("name")), nil)
}
