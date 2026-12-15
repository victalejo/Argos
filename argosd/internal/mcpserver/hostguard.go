package mcpserver

import (
	"net"
	"net/http"
	"strings"
)

// HostGuard replaces the SDK's localhost DNS-rebinding check, which rejects
// every request that reaches a loopback listener with a non-loopback Host and
// so also rejects the Cloudflare Tunnel. Only the listed hosts (the public
// hostname and loopback names) are accepted; anything else gets 403.
func HostGuard(allowed []string, next http.Handler) http.Handler {
	ok := map[string]bool{}
	for _, h := range allowed {
		ok[strings.ToLower(h)] = true
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		host := strings.ToLower(r.Host)
		if h, _, err := net.SplitHostPort(host); err == nil {
			host = h
		}
		if !ok[host] {
			http.Error(w, "forbidden host", http.StatusForbidden)
			return
		}
		next.ServeHTTP(w, r)
	})
}
