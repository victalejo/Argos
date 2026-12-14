package mcpserver

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestHostGuard(t *testing.T) {
	h := HostGuard([]string{"argos.example", "127.0.0.1"}, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {}))
	for host, want := range map[string]int{
		"argos.example": 200, "ARGOS.example:443": 200, "127.0.0.1:8787": 200,
		"evil.example": 403, "argos.example.evil.com": 403,
	} {
		r := httptest.NewRequest("POST", "/mcp", nil)
		r.Host = host
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != want {
			t.Errorf("host %q: got %d, want %d", host, w.Code, want)
		}
	}
}
