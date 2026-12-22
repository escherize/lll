package gopb

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"slices"

	"github.com/pocketbase/dbx"
	"github.com/pocketbase/pocketbase/apis"
	"github.com/pocketbase/pocketbase/core"
	"github.com/pocketbase/pocketbase/tools/router"
)

type botDisablePlan struct {
	ID       string   `json:"id"`
	Name     string   `json:"name"`
	Claims   []string `json:"claims"`
	Revision string   `json:"revision"`
}

// Admins may inspect the claim keys required to review a bot disable. This
// exposes only claim identity, never the issue's title or description.
func (m permissionManager) disableBot(id, revision string, preview bool) (botDisablePlan, error) {
	return usePermissionManager(m, func(s *permissionScope) (botDisablePlan, error) {
		bot, err := s.app.FindRecordById("members", id)
		if err != nil || bot.GetString("kind") != botKind {
			return botDisablePlan{}, missingLifecycleBot()
		}
		claims, err := s.app.FindRecordsByFilter("claims", "member = {:id}", "id", 0, 0, dbx.Params{"id": id})
		if err != nil {
			return botDisablePlan{}, err
		}
		plan := botDisablePlan{ID: bot.Id, Name: bot.GetString("name"), Claims: []string{}}
		for _, claim := range claims {
			issue, err := s.app.FindRecordById("issues", claim.GetString("issue"))
			if err != nil {
				return botDisablePlan{}, err
			}
			team, err := s.app.FindRecordById("teams", issue.GetString("team"))
			if err != nil {
				return botDisablePlan{}, err
			}
			plan.Claims = append(plan.Claims, fmt.Sprintf("%s-%d", team.GetString("key"), issue.GetInt("number")))
		}
		slices.Sort(plan.Claims)
		encoded, err := json.Marshal(plan)
		if err != nil {
			return botDisablePlan{}, err
		}
		sum := sha256.Sum256(append(encoded, []byte(bot.TokenKey())...))
		plan.Revision = hex.EncodeToString(sum[:])
		if preview {
			return plan, nil
		}
		if revision != plan.Revision {
			return botDisablePlan{}, router.NewApiError(http.StatusConflict, "the bot or its claims changed; review the disable again", nil)
		}
		stampPermissionActor(bot, s.actor)
		if err := disableBot(s.app, bot); err != nil {
			return botDisablePlan{}, err
		}
		return plan, nil
	})
}

func registerPermissionBotDisable(routes *router.Router[*core.RequestEvent]) {
	routes.GET("/api/lll/permissions/bot-disable/support", func(re *core.RequestEvent) error {
		return re.JSON(http.StatusOK, map[string]bool{"supported": true})
	})
	routes.POST("/api/lll/permissions/{member}/disable-bot", func(re *core.RequestEvent) error {
		var body struct {
			Preview  bool   `json:"preview"`
			Revision string `json:"revision"`
		}
		re.Request.Body = http.MaxBytesReader(re.Response, re.Request.Body, 2048)
		if err := re.BindBody(&body); err != nil {
			return re.BadRequestError("send a preview or the reviewed revision", nil)
		}
		plan, err := withPermissionManager(re, func(manager permissionManager) (botDisablePlan, error) {
			return manager.disableBot(re.Request.PathValue("member"), body.Revision, body.Preview)
		})
		if err != nil {
			return err
		}
		return re.JSON(http.StatusOK, plan)
	}).Bind(apis.RequireAuth("members", core.CollectionNameSuperusers))
}
