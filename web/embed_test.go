package web

import (
	"bytes"
	"html"
	"html/template"
	"io/fs"
	"strings"
	"sync"
	"testing"
)

func TestRenderConcurrentRequestsMatchFreshTemplates(t *testing.T) {
	fresh, err := template.ParseFS(Assets(), "templates/*.html")
	if err != nil {
		t.Fatal(err)
	}
	inputs := []string{"todo", "in-progress", "done"}
	want := make(map[string]string)
	for _, input := range inputs {
		var buf bytes.Buffer
		if err := fresh.ExecuteTemplate(&buf, "state-icon", input); err != nil {
			t.Fatal(err)
		}
		want[input] = buf.String()
	}
	var workers sync.WaitGroup
	for i := range 64 {
		workers.Add(1)
		go func() {
			defer workers.Done()
			input := inputs[i%len(inputs)]
			got, err := Render("state-icon", input)
			if err != nil || got != want[input] {
				t.Errorf("Render(%q) = %q, %v; want %q", input, got, err, want[input])
			}
		}()
	}
	workers.Wait()
	first, err := templates()
	if err != nil {
		t.Fatal(err)
	}
	second, err := templates()
	if err != nil || first != second {
		t.Fatal("template set was not reused", err)
	}
}

func TestRenderFailureDoesNotReturnPartialHTML(t *testing.T) {
	for _, name := range []string{"missing-template", "settings-page"} {
		got, err := Render(name, "invalid page model")
		if err == nil || got != "" || !strings.Contains(err.Error(), "rendering "+name) {
			t.Fatalf("Render(%q) = %q, %v; want named error and empty HTML", name, got, err)
		}
	}
}

func TestTeamTitlePrefix(t *testing.T) {
	for _, tc := range []struct{ key, want string }{
		{"ENG", "lll - ENG "},
		{"", "lll - "},
		{"<team>", "lll - &lt;team&gt; "},
	} {
		got, err := Render("team-title-prefix", struct{ TeamKey string }{tc.key})
		if err != nil || got != tc.want {
			t.Errorf("team %q: got %q, %v; want %q", tc.key, got, err, tc.want)
		}
	}
}

func TestSavedViewsHaveSeparateDeleteForms(t *testing.T) {
	got, err := Render("rail-views", []struct{ Id, Name, Href string }{
		{"view123", `Bob's <view>`, "/?state=todo"},
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{`action="/views/delete"`, `method="post"`, `name="id" value="view123"`, `aria-label="Delete saved view Bob&#39;s &lt;view&gt;"`, `href="/?state=todo"`} {
		if !strings.Contains(got, want) {
			t.Errorf("saved-view navigation is missing %s", want)
		}
	}
	if strings.Contains(got, `<view>`) {
		t.Fatal("view name was rendered as markup")
	}
}

func TestProjectLayoutNavigation(t *testing.T) {
	for _, active := range []string{"list", "board"} {
		got, err := Render("project-layout", struct{ Project, ListHref, BoardHref, Active string }{
			"Release & QA", "/t/ENG/issues?project=Release+%26+QA", "/t/ENG/?project=Release+%26+QA", active,
		})
		if err != nil {
			t.Fatal(err)
		}
		got = html.UnescapeString(got)
		for _, want := range []string{`aria-label="Issue layout"`, `href="/t/ENG/issues?project=Release+%26+QA"`, `href="/t/ENG/?project=Release+%26+QA"`, `title="List view"`, `title="Board view"`, `href="#ic-issues"`, `href="#ic-board"`, `title="` + map[string]string{"list": "List", "board": "Board"}[active] + ` view" aria-current="page"`} {
			if !strings.Contains(got, want) {
				t.Errorf("%s navigation is missing %s", active, want)
			}
		}
	}
}

func TestBotResultUsesSharedCopyFallbackAndTemplatesAvoidDirectClipboard(t *testing.T) {
	got, err := Render("bot-result", struct{ Name, Team, Prompt string }{
		"bot-myrepo", "ENG", "export LLL_TOKEN=tok",
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{`id="bot-prompt"`, `data-copy-from="bot-prompt"`} {
		if !strings.Contains(got, want) {
			t.Errorf("bot-result missing %s: %s", want, got)
		}
	}
	files, err := fs.Glob(Assets(), "templates/*.html")
	if err != nil || len(files) == 0 {
		t.Fatalf("templates glob: %v (%d files)", err, len(files))
	}
	for _, name := range files {
		raw, err := fs.ReadFile(Assets(), name)
		if err != nil {
			t.Fatal(err)
		}
		if strings.Contains(string(raw), "navigator.clipboard") {
			t.Errorf("%s calls navigator.clipboard directly; use data-copy-from", name)
		}
	}
}

func TestRailAriaCurrentMarksActivePageAndCurrentTeam(t *testing.T) {
	type teamVM struct {
		Key, Name, Emoji, Href string
		Active                 bool
	}
	type favVM struct{ Key, Title, State string }
	type viewVM struct{ Id, Name, Href string }
	type railVM struct {
		TeamKey, Active, BoardBase, Me, Version string
		Teams                                   []teamVM
		Favorites                               []favVM
		Views                                   []viewVM
		Scoped, PermissionManagement            bool
		BotOwner, AgentHint, AgentText          string
	}
	cases := []struct {
		active string
		want   string
	}{
		{"board", `href="/t/ENG/" class="active" aria-current="page"`},
		{"mine", `href="/t/ENG/?assignee=ann" title="Issues assigned to ann" class="active" aria-current="page"`},
		{"issues", `href="/t/ENG/issues" class="active" aria-current="page"`},
		{"projects", `href="/t/ENG/projects" class="active" aria-current="page"`},
		{"docs", `href="/t/ENG/docs" class="active" aria-current="page"`},
		{"search", `href="/t/ENG/search" class="active" aria-current="page"`},
		{"settings", `href="/t/ENG/settings" class="active" aria-current="page"`},
		{"permissions", `href="/permissions" class="active" aria-current="page"`},
		{"", ""},
	}
	for _, tc := range cases {
		got, err := Render("rail", railVM{
			TeamKey:              "ENG",
			Active:               tc.active,
			BoardBase:            "/t/ENG/",
			Me:                   "ann",
			Version:              "1.0.0",
			PermissionManagement: true,
			Teams: []teamVM{
				{Key: "ENG", Name: "Engineering", Href: "/t/ENG/", Active: true},
				{Key: "OPS", Name: "Operations", Href: "/t/OPS/", Active: false},
			},
		})
		if err != nil {
			t.Fatalf("active=%q: %v", tc.active, err)
		}
		wantPages := 1
		if tc.want == "" {
			wantPages = 0
		}
		if n := strings.Count(got, `aria-current="page"`); n != wantPages {
			t.Errorf("active=%q: got %d aria-current=page, want %d\n%s", tc.active, n, wantPages, got)
		}
		if tc.want != "" && !strings.Contains(got, tc.want) {
			t.Errorf("active=%q: missing %s\n%s", tc.active, tc.want, got)
		}
		if n := strings.Count(got, `aria-current="true"`); n != 1 {
			t.Errorf("active=%q: got %d aria-current=true, want 1", tc.active, n)
		}
		if !strings.Contains(got, `href="/t/ENG/" title="ENG · Engineering" class="active" aria-current="true"`) {
			t.Errorf("active=%q: active team missing aria-current=true\n%s", tc.active, got)
		}
	}
}

func checkPageTemplateMainContent(src string) string {
	for _, line := range strings.Split(src, "\n") {
		if strings.Contains(line, `id="main-content"`) && strings.Contains(line, `class="main`) {
			if strings.Contains(line, "tabindex=") {
				return "static tabindex on #main-content breaks keyboard scrolling after content clicks"
			}
			return ""
		}
	}
	return `missing .main element with id="main-content"`
}

func TestShellSkipLinkAndEveryPageTemplateHasMainContent(t *testing.T) {
	if msg := checkPageTemplateMainContent(`<div class="main">`); msg == "" {
		t.Fatal("checkPageTemplateMainContent accepted a page template without #main-content")
	}
	if msg := checkPageTemplateMainContent(`<div id="main-content" class="main" tabindex="-1">`); msg == "" {
		t.Fatal("checkPageTemplateMainContent accepted static tabindex on #main-content")
	}
	type teamVM struct {
		Key, Name, Emoji, Href string
		Active                 bool
	}
	type favVM struct{ Key, Title, State string }
	type viewVM struct{ Id, Name, Href string }
	rail, err := Render("rail", struct {
		TeamKey, Active, BoardBase, Me, Version string
		Teams                                   []teamVM
		Favorites                               []favVM
		Views                                   []viewVM
		Scoped, PermissionManagement            bool
		BotOwner, AgentHint, AgentText          string
	}{TeamKey: "ENG", BoardBase: "/t/ENG/", Version: "1.0.0"})
	if err != nil {
		t.Fatal(err)
	}
	const wantSkip = `<a class="skip-link" href="#main-content">Skip to content</a>`
	if !strings.HasPrefix(rail, wantSkip) {
		t.Errorf("rail does not begin with skip link:\n%s", rail)
	}

	files, err := fs.Glob(Assets(), "templates/*.html")
	if err != nil {
		t.Fatal(err)
	}
	pages := 0
	for _, name := range files {
		raw, err := fs.ReadFile(Assets(), name)
		if err != nil {
			t.Fatal(err)
		}
		src := string(raw)
		if !strings.Contains(src, `{{template "rail"`) && !strings.Contains(src, `-page"}}`) {
			continue
		}
		pages++
		if msg := checkPageTemplateMainContent(src); msg != "" {
			t.Errorf("%s: %s", name, msg)
		}
	}
	if pages < 10 {
		t.Fatalf("checked %d page templates, want at least 10", pages)
	}
}

func BenchmarkRender(b *testing.B) {
	b.Run("cached", func(b *testing.B) {
		for b.Loop() {
			if _, err := Render("state-icon", "todo"); err != nil {
				b.Fatal(err)
			}
		}
	})
	b.Run("parse-per-render", func(b *testing.B) {
		for b.Loop() {
			tmpl, err := template.ParseFS(Assets(), "templates/*.html")
			if err != nil {
				b.Fatal(err)
			}
			var buf bytes.Buffer
			if err := tmpl.ExecuteTemplate(&buf, "state-icon", "todo"); err != nil {
				b.Fatal(err)
			}
		}
	})
}
