package web

import (
	"bytes"
	"fmt"
	"html"
	"html/template"
	"io/fs"
	"regexp"
	"slices"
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
	type layout struct {
		Project, ListHref, BoardHref, Active string
		Visible                              bool
	}
	for _, active := range []string{"list", "board"} {
		got, err := Render("project-layout", layout{
			"Release & QA", "/t/ENG/issues?project=Release+%26+QA", "/t/ENG/?project=Release+%26+QA", active, true,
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
	got, err := Render("project-layout", layout{ListHref: "/issues", BoardHref: "/", Active: "list", Visible: true})
	if err != nil || !strings.Contains(got, `aria-label="Issue layout"`) {
		t.Fatalf("unfiltered layout navigation missing: %q, %v", got, err)
	}
	got, err = Render("project-layout", layout{Project: "Release & QA", Visible: false})
	if err != nil || strings.TrimSpace(got) != "" {
		t.Fatalf("unsupported filter layout rendered: %q, %v", got, err)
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

var (
	cssVarDeclPattern      = regexp.MustCompile(`(?:^|[\s{;"'])(--[A-Za-z0-9_-]+)\s*:`)
	cssVarUsePattern       = regexp.MustCompile(`var\(\s*(--[A-Za-z0-9_-]+)`)
	templateCommentPattern = regexp.MustCompile(`(?s)\{\{-?\s*/\*.*?\*/\s*-?\}\}|<!--.*?-->`)
)

func stripCSSCommentsAndStrings(src string) string {
	var out strings.Builder
	out.Grow(len(src))
	var quote byte
	for i := 0; i < len(src); i++ {
		ch := src[i]
		if quote != 0 {
			if ch == '\\' && i+1 < len(src) {
				i++
				continue
			}
			if ch == quote {
				quote = 0
			}
			continue
		}
		if ch == '"' || ch == '\'' {
			quote = ch
			out.WriteByte(' ')
			continue
		}
		if ch == '/' && i+1 < len(src) && src[i+1] == '*' {
			end := strings.Index(src[i+2:], "*/")
			if end < 0 {
				break
			}
			i += end + 3
			out.WriteByte(' ')
			continue
		}
		out.WriteByte(ch)
	}
	return out.String()
}

func stripTemplateComments(src string) string {
	return templateCommentPattern.ReplaceAllString(src, " ")
}

func checkStylesheetCustomProperties(styles, tmpls map[string]string) error {
	declared := make(map[string]bool)
	for _, css := range styles {
		for _, m := range cssVarDeclPattern.FindAllStringSubmatch(stripCSSCommentsAndStrings(css), -1) {
			declared[m[1]] = true
		}
	}
	for _, htmlSrc := range tmpls {
		for _, m := range cssVarDeclPattern.FindAllStringSubmatch(stripTemplateComments(htmlSrc), -1) {
			declared[m[1]] = true
		}
	}

	var missing []string
	names := make([]string, 0, len(styles))
	for name := range styles {
		names = append(names, name)
	}
	slices.Sort(names)
	for _, name := range names {
		seen := make(map[string]bool)
		for _, m := range cssVarUsePattern.FindAllStringSubmatch(stripCSSCommentsAndStrings(styles[name]), -1) {
			token := m[1]
			if !declared[token] && !seen[token] {
				seen[token] = true
				missing = append(missing, fmt.Sprintf("%s uses undeclared %s", name, token))
			}
		}
	}
	if len(missing) > 0 {
		return fmt.Errorf("undeclared CSS custom properties: %s", strings.Join(missing, "; "))
	}
	return nil
}

func TestStylesheetCustomPropertiesAreDeclared(t *testing.T) {
	styles := make(map[string]string)
	tmpls := make(map[string]string)
	err := fs.WalkDir(Assets(), ".", func(path string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() {
			return err
		}
		raw, err := fs.ReadFile(Assets(), path)
		if err != nil {
			return err
		}
		switch {
		case strings.HasPrefix(path, "static/") && strings.HasSuffix(path, ".css"):
			styles[path] = string(raw)
		case strings.HasPrefix(path, "templates/") && strings.HasSuffix(path, ".html"):
			tmpls[path] = string(raw)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(styles) == 0 {
		t.Fatal("expected embedded CSS stylesheets")
	}
	if err := checkStylesheetCustomProperties(styles, tmpls); err != nil {
		t.Fatal(err)
	}

	for _, tc := range []struct {
		name      string
		styles    map[string]string
		templates map[string]string
		wantErr   string
	}{
		{
			name:    "undeclared token without fallback",
			styles:  map[string]string{"static/a.css": ".x { color: var(--missing); }"},
			wantErr: "static/a.css uses undeclared --missing",
		},
		{
			name:    "undeclared token hidden behind fallback",
			styles:  map[string]string{"static/a.css": ".x { color: var(--error-text, #f0827b); }"},
			wantErr: "static/a.css uses undeclared --error-text",
		},
		{
			name:    "commented declaration does not satisfy usage",
			styles:  map[string]string{"static/a.css": "/* --ghost: #fff; */ .x { color: var(--ghost); }"},
			wantErr: "static/a.css uses undeclared --ghost",
		},
		{
			name:    "modifier selector pseudo-class does not count as declaration",
			styles:  map[string]string{"static/a.css": ".btn--primary:hover { opacity: 1; } .x { color: var(--primary); }"},
			wantErr: "static/a.css uses undeclared --primary",
		},
		{
			name:      "trimmed template comment does not satisfy usage",
			styles:    map[string]string{"static/a.css": ".x { color: var(--trimmed-comment); }"},
			templates: map[string]string{"templates/a.html": `{{- /* --trimmed-comment: #fff; */ -}}`},
			wantErr:   "static/a.css uses undeclared --trimmed-comment",
		},
		{
			name:      "template inline declaration satisfies stylesheet usage",
			styles:    map[string]string{"static/a.css": ".x { color: var(--from-template); }"},
			templates: map[string]string{"templates/a.html": `<div style="--from-template: #fff"></div>`},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			err := checkStylesheetCustomProperties(tc.styles, tc.templates)
			if tc.wantErr == "" {
				if err != nil {
					t.Fatalf("unexpected error: %v", err)
				}
				return
			}
			if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
				t.Fatalf("got %v; want error containing %q", err, tc.wantErr)
			}
		})
	}
}

// LLL-1045: the tailed l is one inherited rule, not a per-component setting.
func TestThemeSetsTailedLOnce(t *testing.T) {
	data, err := fs.ReadFile(Assets(), "static/theme.css")
	if err != nil {
		t.Fatal(err)
	}
	css := string(data)
	_, rest, _ := strings.Cut(css, "html, body {")
	rule, _, _ := strings.Cut(rest, "}")
	if !strings.Contains(rule, `font-feature-settings: "cv05";`) {
		t.Error("html, body does not set cv05")
	}
	if n := strings.Count(css, "font-feature-settings:"); n != 1 {
		t.Errorf("%d font-feature-settings rules, want 1", n)
	}
}
