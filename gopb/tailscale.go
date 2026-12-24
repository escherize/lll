package gopb

import (
	"net"
	"net/http"
	"strings"
)

// Tailscale sign-in (LLL-1066), only with `lll up --trust-tailscale NAME`.
//
// `tailscale serve` proxies tailnet requests to the board's loopback port and
// names the person in Tailscale-User-Login. It deletes any copy the client
// sent, so the header is true of a request that came through Serve and of
// nothing else. A program that reaches the port directly can write whatever
// it likes there, which is why the flag refuses a board that listens beyond
// loopback, and why every program on this machine is trusted with it on. So
// can a client behind `tailscale serve --tcp`, which forwards raw bytes from a
// loopback peer; nothing here can tell, so the help and docs forbid it.

const (
	tailscaleLoginHeader  = "Tailscale-User-Login"
	tailscaleFunnelHeader = "Tailscale-Funnel-Request"
)

const funnelMessage = "this board trusts Tailscale identities, so it does not answer Tailscale Funnel (public internet) requests"

// TailscaleLogin is the login Tailscale Serve vouches for on r, or "" when r
// carries none this board may believe. serveName is the machine's *.ts.net
// name from the flag; "" (the default) means no header is ever read.
//
// Only a browser's own page load counts (Sec-Fetch-Dest: document). Serve
// adds the header to every request, cross-site ones included, so without that
// check a page on another site could frame the board or load it as a
// subresource and be answered as the viewer, which the SameSite=Lax cookie
// prevents. Scripts and the CLI authenticate with tokens instead.
func TailscaleLogin(serveName string, r *http.Request) string {
	if serveName == "" || r.Method != http.MethodGet || !servedName(serveName, r) || viaFunnel(r) {
		return ""
	}
	peer, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil || !isLoopbackName(peer) {
		return ""
	}
	if r.Header.Get("Sec-Fetch-Mode") != "navigate" || r.Header.Get("Sec-Fetch-Dest") != "document" {
		return ""
	}
	logins := r.Header.Values(tailscaleLoginHeader)
	if len(logins) != 1 {
		return ""
	}
	// Printable ASCII only. A login is compared with emails without regard to
	// case, and Unicode case folding makes different letters equal.
	for _, c := range []byte(logins[0]) {
		if c <= ' ' || c > '~' {
			return ""
		}
	}
	return logins[0]
}

// servedName reports whether r names the one non-loopback host the flag gave.
func servedName(serveName string, r *http.Request) bool {
	return serveName != "" && strings.EqualFold(hostName(r.Host), serveName)
}

func viaFunnel(r *http.Request) bool {
	return len(r.Header.Values(tailscaleFunnelHeader)) > 0
}
