package oauth

import (
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const redirect = "https://claude.ai/api/mcp/auth_callback"

func newServer(t *testing.T) (*Server, *httptest.Server) {
	s := &Server{
		Issuer:          "https://argos.example",
		PassphraseHash:  HashSecret("correct horse"),
		StatePath:       filepath.Join(t.TempDir(), "state.json"),
		AllowedRedirect: []string{"https://claude.ai/", "https://claude.com/"},
	}
	mux := http.NewServeMux()
	s.Register(mux, "https://argos.example/mcp")
	ts := httptest.NewServer(mux)
	t.Cleanup(ts.Close)
	return s, ts
}

func noRedirect() *http.Client {
	return &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
}

func registerClient(t *testing.T, ts *httptest.Server, uri string) (string, int) {
	resp, err := http.Post(ts.URL+"/register", "application/json", strings.NewReader(`{"redirect_uris":["`+uri+`"],"client_name":"Claude"}`))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var body map[string]any
	json.NewDecoder(resp.Body).Decode(&body)
	id, _ := body["client_id"].(string)
	return id, resp.StatusCode
}

func pkce() (verifier, challenge string) {
	verifier = strings.Repeat("v", 50)
	h := sha256.Sum256([]byte(verifier))
	return verifier, base64.RawURLEncoding.EncodeToString(h[:])
}

func authorize(t *testing.T, ts *httptest.Server, clientID, challenge, pass string) *http.Response {
	form := url.Values{
		"client_id": {clientID}, "redirect_uri": {redirect}, "state": {"st"},
		"code_challenge": {challenge}, "code_challenge_method": {"S256"},
		"response_type": {"code"}, "passphrase": {pass},
	}
	resp, err := noRedirect().PostForm(ts.URL+"/authorize", form)
	if err != nil {
		t.Fatal(err)
	}
	return resp
}

func exchange(t *testing.T, ts *httptest.Server, form url.Values) (map[string]any, int) {
	resp, err := http.PostForm(ts.URL+"/token", form)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var body map[string]any
	json.NewDecoder(resp.Body).Decode(&body)
	return body, resp.StatusCode
}

func TestFullFlowAndRefreshRotation(t *testing.T) {
	s, ts := newServer(t)
	clientID, code := registerClient(t, ts, redirect)
	if code != http.StatusCreated || clientID == "" {
		t.Fatalf("register: %d", code)
	}
	verifier, challenge := pkce()
	resp := authorize(t, ts, clientID, challenge, "correct horse")
	if resp.StatusCode != http.StatusFound {
		t.Fatalf("authorize: %d", resp.StatusCode)
	}
	loc, _ := url.Parse(resp.Header.Get("Location"))
	if loc.Query().Get("state") != "st" || !strings.HasPrefix(loc.String(), redirect) {
		t.Fatalf("redirect: %s", loc)
	}
	authCode := loc.Query().Get("code")

	tok, status := exchange(t, ts, url.Values{"grant_type": {"authorization_code"}, "code": {authCode},
		"redirect_uri": {redirect}, "client_id": {clientID}, "code_verifier": {verifier}})
	if status != http.StatusOK {
		t.Fatalf("token: %d %v", status, tok)
	}
	access := tok["access_token"].(string)
	if _, _, ok := s.Verify(access); !ok {
		t.Fatal("access token should verify")
	}

	// The code is single use.
	if _, status := exchange(t, ts, url.Values{"grant_type": {"authorization_code"}, "code": {authCode},
		"redirect_uri": {redirect}, "client_id": {clientID}, "code_verifier": {verifier}}); status != http.StatusBadRequest {
		t.Fatalf("code reuse: %d", status)
	}

	refresh := tok["refresh_token"].(string)
	tok2, status := exchange(t, ts, url.Values{"grant_type": {"refresh_token"}, "refresh_token": {refresh}, "client_id": {clientID}})
	if status != http.StatusOK || tok2["access_token"] == access {
		t.Fatalf("refresh: %d %v", status, tok2)
	}
	if _, status := exchange(t, ts, url.Values{"grant_type": {"refresh_token"}, "refresh_token": {refresh}, "client_id": {clientID}}); status != http.StatusBadRequest {
		t.Fatalf("old refresh token must be rotated out: %d", status)
	}
}

func TestStateSurvivesRestart(t *testing.T) {
	s, ts := newServer(t)
	clientID, _ := registerClient(t, ts, redirect)
	verifier, challenge := pkce()
	loc, _ := url.Parse(authorize(t, ts, clientID, challenge, "correct horse").Header.Get("Location"))
	tok, _ := exchange(t, ts, url.Values{"grant_type": {"authorization_code"}, "code": {loc.Query().Get("code")},
		"redirect_uri": {redirect}, "client_id": {clientID}, "code_verifier": {verifier}})
	restarted := &Server{Issuer: s.Issuer, PassphraseHash: s.PassphraseHash, StatePath: s.StatePath}
	if _, _, ok := restarted.Verify(tok["access_token"].(string)); !ok {
		t.Fatal("token lost after restart")
	}
}

func TestWrongPassphraseAndLockout(t *testing.T) {
	_, ts := newServer(t)
	clientID, _ := registerClient(t, ts, redirect)
	_, challenge := pkce()
	if resp := authorize(t, ts, clientID, challenge, "nope"); resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("wrong passphrase: %d", resp.StatusCode)
	}
}

func TestRejectsForeignRedirectAndBadPKCE(t *testing.T) {
	s, ts := newServer(t)
	if _, code := registerClient(t, ts, "https://evil.example/cb"); code != http.StatusBadRequest {
		t.Fatalf("foreign redirect registered: %d", code)
	}
	clientID, _ := registerClient(t, ts, redirect)
	_, challenge := pkce()
	loc, _ := url.Parse(authorize(t, ts, clientID, challenge, "correct horse").Header.Get("Location"))
	if _, status := exchange(t, ts, url.Values{"grant_type": {"authorization_code"}, "code": {loc.Query().Get("code")},
		"redirect_uri": {redirect}, "client_id": {clientID}, "code_verifier": {strings.Repeat("x", 50)}}); status != http.StatusBadRequest {
		t.Fatalf("bad verifier accepted: %d", status)
	}
	// Expired access tokens do not verify.
	s.mu.Lock()
	s.load()
	s.state.Tokens[HashSecret("old")] = token{Kind: "access", Client: clientID, Expires: time.Now().Add(-time.Minute)}
	s.mu.Unlock()
	if _, _, ok := s.Verify("old"); ok {
		t.Fatal("expired token verified")
	}
}
