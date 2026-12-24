package gopb

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

const serveName = "box.tail1234.ts.net"

// servedRequest is a page load as Tailscale Serve hands it to the board.
func servedRequest(change func(*http.Request)) *http.Request {
	r := httptest.NewRequest(http.MethodGet, "http://"+serveName+"/t/ENG/", nil)
	r.RemoteAddr = "127.0.0.1:50000"
	r.Header.Set("Sec-Fetch-Mode", "navigate")
	r.Header.Set("Sec-Fetch-Dest", "document")
	r.Header.Set("Tailscale-User-Login", "ann@example.com")
	if change != nil {
		change(r)
	}
	return r
}

func TestTailscaleLogin(t *testing.T) {
	set := func(k, v string) func(*http.Request) { return func(r *http.Request) { r.Header.Set(k, v) } }
	for name, c := range map[string]struct {
		change func(*http.Request)
		want   string
	}{
		"served page load":     {nil, "ann@example.com"},
		"host with a port":     {func(r *http.Request) { r.Host = "BOX.tail1234.ts.net:8443" }, "ann@example.com"},
		"IPv6 loopback peer":   {func(r *http.Request) { r.RemoteAddr = "[::1]:50000" }, "ann@example.com"},
		"two logins":           {func(r *http.Request) { r.Header.Add("Tailscale-User-Login", "eve@example.com") }, ""},
		"empty login":          {set("Tailscale-User-Login", ""), ""},
		"non-ASCII login":      {set("Tailscale-User-Login", "\u212Aim@example.com"), ""},
		"loopback host":        {func(r *http.Request) { r.Host = "127.0.0.1:8100" }, ""},
		"another tailnet name": {func(r *http.Request) { r.Host = "evil.tail9999.ts.net" }, ""},
		"peer off loopback":    {func(r *http.Request) { r.RemoteAddr = "100.64.0.9:50000" }, ""},
		"Funnel":               {set("Tailscale-Funnel-Request", "?1"), ""},
		"POST":                 {func(r *http.Request) { r.Method = http.MethodPost }, ""},
		"HEAD":                 {func(r *http.Request) { r.Method = http.MethodHead }, ""},
		"cross-site iframe":    {set("Sec-Fetch-Dest", "iframe"), ""},
		"no fetch metadata":    {func(r *http.Request) { r.Header.Del("Sec-Fetch-Dest") }, ""},
	} {
		if got := TailscaleLogin(serveName, servedRequest(c.change)); got != c.want {
			t.Errorf("%s: login %q, want %q", name, got, c.want)
		}
	}
	if got := TailscaleLogin("", servedRequest(nil)); got != "" {
		t.Errorf("with the flag off a forged header signed in %q", got)
	}
}

func TestHostGuardAnswersOnlyTheServedName(t *testing.T) {
	code := func(name string, r *http.Request) int {
		rec := httptest.NewRecorder()
		LoopbackHostGuard("127.0.0.1", name, http.HandlerFunc(func(http.ResponseWriter, *http.Request) {})).ServeHTTP(rec, r)
		return rec.Code
	}
	host := func(h string) *http.Request { return servedRequest(func(r *http.Request) { r.Host = h }) }
	funnel := func(h string) *http.Request {
		r := host(h)
		r.Header.Set("Tailscale-Funnel-Request", "?1")
		return r
	}
	for name, c := range map[string]struct {
		serve string
		r     *http.Request
		want  int
	}{
		"served name":              {serveName, host(serveName), 200},
		"loopback":                 {serveName, host("127.0.0.1:8100"), 200},
		"rebinding":                {serveName, host("rebind.attacker.example"), 403},
		"suffix trick":             {serveName, host(serveName + ".attacker.example"), 403},
		"Funnel":                   {serveName, funnel(serveName), 403},
		"Funnel naming loopback":   {serveName, funnel("127.0.0.1"), 403},
		"flag off, served name":    {"", host(serveName), 403},
		"flag off, empty Host":     {"", host(""), 403},
		"flag off, loopback works": {"", host("localhost:8100"), 200},
	} {
		if got := code(c.serve, c.r); got != c.want {
			t.Errorf("%s: %d, want %d", name, got, c.want)
		}
	}
}
