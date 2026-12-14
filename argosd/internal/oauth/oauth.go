// Package oauth is a minimal single-user OAuth 2.1 authorization server for
// argosd, enough for claude.ai custom connectors: dynamic client registration,
// authorization code with PKCE (S256) and refresh-token rotation. The person
// proves it is them with a passphrase only they know; nothing else can obtain
// a token, so nobody with just the URL can start Claude Code on the server.
package oauth

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"html/template"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const (
	Scope           = "argos"
	accessTTL       = time.Hour
	refreshTTL      = 30 * 24 * time.Hour
	codeTTL         = 5 * time.Minute
	maxFailsPerHour = 10
)

// Server holds the authorization state. Tokens are stored only as hashes.
type Server struct {
	Issuer          string   // public base URL, e.g. https://argos-mcp.example.dev
	PassphraseHash  string   // hex sha256 of the passphrase
	StatePath       string   // JSON file with clients and token hashes (0600)
	AllowedRedirect []string // allowed redirect_uri prefixes
	Now             func() time.Time

	mu    sync.Mutex
	state persisted
	codes map[string]authCode
	fails []time.Time
	ready bool
}

type persisted struct {
	Clients map[string]client `json:"clients"`
	Tokens  map[string]token  `json:"tokens"` // key: hex sha256(token)
}

type client struct {
	RedirectURIs []string  `json:"redirect_uris"`
	Name         string    `json:"name,omitempty"`
	Created      time.Time `json:"created"`
}

type token struct {
	Kind    string    `json:"kind"` // "access" | "refresh"
	Client  string    `json:"client"`
	Expires time.Time `json:"expires"`
}

type authCode struct {
	client, redirect, challenge string
	expires                     time.Time
}

func (s *Server) now() time.Time {
	if s.Now != nil {
		return s.Now()
	}
	return time.Now()
}

// HashSecret is the storage form of a passphrase or token.
func HashSecret(v string) string {
	h := sha256.Sum256([]byte(v))
	return hex.EncodeToString(h[:])
}

func randomToken() string {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return base64.RawURLEncoding.EncodeToString(b)
}

func (s *Server) load() {
	if s.ready {
		return
	}
	s.ready = true
	s.codes = map[string]authCode{}
	s.state = persisted{Clients: map[string]client{}, Tokens: map[string]token{}}
	if s.StatePath == "" {
		return
	}
	if data, err := os.ReadFile(s.StatePath); err == nil {
		_ = json.Unmarshal(data, &s.state)
		if s.state.Clients == nil {
			s.state.Clients = map[string]client{}
		}
		if s.state.Tokens == nil {
			s.state.Tokens = map[string]token{}
		}
	}
}

func (s *Server) save() error {
	if s.StatePath == "" {
		return nil
	}
	now := s.now()
	for k, t := range s.state.Tokens {
		if now.After(t.Expires) {
			delete(s.state.Tokens, k)
		}
	}
	data, err := json.MarshalIndent(s.state, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(s.StatePath), 0o700); err != nil {
		return err
	}
	tmp := s.StatePath + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, s.StatePath)
}

// Verify checks an access token. It returns the client id and expiry.
func (s *Server) Verify(tok string) (clientID string, expires time.Time, ok bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.load()
	t, found := s.state.Tokens[HashSecret(tok)]
	if !found || t.Kind != "access" || s.now().After(t.Expires) {
		return "", time.Time{}, false
	}
	return t.Client, t.Expires, true
}

// Register mounts the OAuth endpoints on mux.
func (s *Server) Register(mux *http.ServeMux, resource string) {
	mux.HandleFunc("GET /.well-known/oauth-protected-resource", s.resourceMetadata(resource))
	mux.HandleFunc("GET /.well-known/oauth-protected-resource/mcp", s.resourceMetadata(resource))
	mux.HandleFunc("GET /.well-known/oauth-authorization-server", s.serverMetadata)
	mux.HandleFunc("POST /register", s.register)
	mux.HandleFunc("GET /authorize", s.authorizeForm)
	mux.HandleFunc("POST /authorize", s.authorizeSubmit)
	mux.HandleFunc("POST /token", s.token)
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func oauthError(w http.ResponseWriter, code int, kind, desc string) {
	writeJSON(w, code, map[string]string{"error": kind, "error_description": desc})
}

func (s *Server) resourceMetadata(resource string) http.HandlerFunc {
	return func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		writeJSON(w, http.StatusOK, map[string]any{
			"resource":                 resource,
			"authorization_servers":    []string{s.Issuer},
			"scopes_supported":         []string{Scope},
			"bearer_methods_supported": []string{"header"},
		})
	}
}

func (s *Server) serverMetadata(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Access-Control-Allow-Origin", "*")
	writeJSON(w, http.StatusOK, map[string]any{
		"issuer":                                s.Issuer,
		"authorization_endpoint":                s.Issuer + "/authorize",
		"token_endpoint":                        s.Issuer + "/token",
		"registration_endpoint":                 s.Issuer + "/register",
		"response_types_supported":              []string{"code"},
		"grant_types_supported":                 []string{"authorization_code", "refresh_token"},
		"code_challenge_methods_supported":      []string{"S256"},
		"token_endpoint_auth_methods_supported": []string{"none"},
		"scopes_supported":                      []string{Scope},
	})
}

func (s *Server) redirectAllowed(u string) bool {
	parsed, err := url.Parse(u)
	if err != nil || parsed.Fragment != "" {
		return false
	}
	for _, p := range s.AllowedRedirect {
		if strings.HasPrefix(u, p) {
			return true
		}
	}
	return false
}

func (s *Server) register(w http.ResponseWriter, r *http.Request) {
	var req struct {
		RedirectURIs []string `json:"redirect_uris"`
		ClientName   string   `json:"client_name"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 16<<10)).Decode(&req); err != nil {
		oauthError(w, http.StatusBadRequest, "invalid_client_metadata", "body must be JSON")
		return
	}
	if len(req.RedirectURIs) == 0 || len(req.RedirectURIs) > 5 {
		oauthError(w, http.StatusBadRequest, "invalid_redirect_uri", "one to five redirect_uris are required")
		return
	}
	for _, u := range req.RedirectURIs {
		if !s.redirectAllowed(u) {
			oauthError(w, http.StatusBadRequest, "invalid_redirect_uri", "redirect_uri not allowed: "+u)
			return
		}
	}
	id := randomToken()
	s.mu.Lock()
	s.load()
	s.state.Clients[id] = client{RedirectURIs: req.RedirectURIs, Name: req.ClientName, Created: s.now()}
	err := s.save()
	s.mu.Unlock()
	if err != nil {
		oauthError(w, http.StatusInternalServerError, "server_error", "could not save client")
		return
	}
	writeJSON(w, http.StatusCreated, map[string]any{
		"client_id":                  id,
		"client_id_issued_at":        s.now().Unix(),
		"redirect_uris":              req.RedirectURIs,
		"client_name":                req.ClientName,
		"token_endpoint_auth_method": "none",
		"grant_types":                []string{"authorization_code", "refresh_token"},
		"response_types":             []string{"code"},
	})
}

// authParams are the fields carried from the GET form to the POST.
type authParams struct {
	ClientID, RedirectURI, State, Challenge, Scope, Error string
}

func (s *Server) checkAuthRequest(q url.Values) (authParams, error) {
	p := authParams{
		ClientID:    q.Get("client_id"),
		RedirectURI: q.Get("redirect_uri"),
		State:       q.Get("state"),
		Challenge:   q.Get("code_challenge"),
		Scope:       q.Get("scope"),
	}
	if q.Get("response_type") != "code" {
		return p, errors.New("response_type must be code")
	}
	if q.Get("code_challenge_method") != "S256" || len(p.Challenge) < 43 {
		return p, errors.New("PKCE with S256 is required")
	}
	s.mu.Lock()
	s.load()
	c, ok := s.state.Clients[p.ClientID]
	s.mu.Unlock()
	if !ok {
		return p, errors.New("unknown client")
	}
	for _, u := range c.RedirectURIs {
		if u == p.RedirectURI {
			return p, nil
		}
	}
	return p, errors.New("redirect_uri was not registered by this client")
}

var formTmpl = template.Must(template.New("f").Parse(`<!doctype html>
<html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Argos</title><style>
body{font-family:-apple-system,system-ui,sans-serif;max-width:420px;margin:12vh auto;padding:0 20px;color:#222}
input{width:100%;padding:10px;font-size:16px;box-sizing:border-box;margin:12px 0}
button{padding:10px 18px;font-size:16px}.err{color:#b00}</style></head><body>
<h2>Conectar Argos</h2>
<p>Una app quiere usar Argos en tu servidor: podrá encender y apagar Claude Code en tus proyectos. Escribe tu frase de acceso para permitirlo.</p>
{{if .Error}}<p class="err">{{.Error}}</p>{{end}}
<form method="post" action="/authorize">
<input type="hidden" name="client_id" value="{{.ClientID}}">
<input type="hidden" name="redirect_uri" value="{{.RedirectURI}}">
<input type="hidden" name="state" value="{{.State}}">
<input type="hidden" name="code_challenge" value="{{.Challenge}}">
<input type="hidden" name="code_challenge_method" value="S256">
<input type="hidden" name="response_type" value="code">
<input type="hidden" name="scope" value="{{.Scope}}">
<input type="password" name="passphrase" placeholder="Frase de acceso" autofocus autocomplete="current-password">
<button type="submit">Permitir</button>
</form></body></html>`))

func renderForm(w http.ResponseWriter, p authParams, code int) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Frame-Options", "DENY")
	w.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'")
	w.WriteHeader(code)
	_ = formTmpl.Execute(w, p)
}

func (s *Server) authorizeForm(w http.ResponseWriter, r *http.Request) {
	p, err := s.checkAuthRequest(r.URL.Query())
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	renderForm(w, p, http.StatusOK)
}

func (s *Server) tooManyFailures() bool {
	cut := s.now().Add(-time.Hour)
	kept := s.fails[:0]
	for _, t := range s.fails {
		if t.After(cut) {
			kept = append(kept, t)
		}
	}
	s.fails = kept
	return len(s.fails) >= maxFailsPerHour
}

func (s *Server) authorizeSubmit(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 16<<10)
	if err := r.ParseForm(); err != nil {
		http.Error(w, "bad form", http.StatusBadRequest)
		return
	}
	p, err := s.checkAuthRequest(r.PostForm)
	if err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	s.mu.Lock()
	s.load()
	if s.tooManyFailures() {
		s.mu.Unlock()
		http.Error(w, "too many failed attempts, try again later", http.StatusTooManyRequests)
		return
	}
	given := HashSecret(r.PostForm.Get("passphrase"))
	if s.PassphraseHash == "" || subtle.ConstantTimeCompare([]byte(given), []byte(s.PassphraseHash)) != 1 {
		s.fails = append(s.fails, s.now())
		s.mu.Unlock()
		time.Sleep(time.Second)
		p.Error = "Frase incorrecta."
		renderForm(w, p, http.StatusUnauthorized)
		return
	}
	code := randomToken()
	s.codes[code] = authCode{client: p.ClientID, redirect: p.RedirectURI, challenge: p.Challenge, expires: s.now().Add(codeTTL)}
	s.mu.Unlock()

	u, _ := url.Parse(p.RedirectURI)
	q := u.Query()
	q.Set("code", code)
	if p.State != "" {
		q.Set("state", p.State)
	}
	q.Set("iss", s.Issuer)
	u.RawQuery = q.Encode()
	http.Redirect(w, r, u.String(), http.StatusFound)
}

func pkceMatches(verifier, challenge string) bool {
	h := sha256.Sum256([]byte(verifier))
	return subtle.ConstantTimeCompare([]byte(base64.RawURLEncoding.EncodeToString(h[:])), []byte(challenge)) == 1
}

func (s *Server) issue(clientID string) map[string]any {
	access, refresh := randomToken(), randomToken()
	now := s.now()
	s.state.Tokens[HashSecret(access)] = token{Kind: "access", Client: clientID, Expires: now.Add(accessTTL)}
	s.state.Tokens[HashSecret(refresh)] = token{Kind: "refresh", Client: clientID, Expires: now.Add(refreshTTL)}
	return map[string]any{
		"access_token":  access,
		"token_type":    "Bearer",
		"expires_in":    int(accessTTL.Seconds()),
		"refresh_token": refresh,
		"scope":         Scope,
	}
}

func (s *Server) token(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 16<<10)
	if err := r.ParseForm(); err != nil {
		oauthError(w, http.StatusBadRequest, "invalid_request", "bad form")
		return
	}
	f := r.PostForm
	s.mu.Lock()
	defer s.mu.Unlock()
	s.load()
	clientID := f.Get("client_id")
	if _, ok := s.state.Clients[clientID]; !ok {
		oauthError(w, http.StatusUnauthorized, "invalid_client", "unknown client")
		return
	}
	switch f.Get("grant_type") {
	case "authorization_code":
		code := f.Get("code")
		c, ok := s.codes[code]
		delete(s.codes, code) // single use, even on failure
		if !ok || c.client != clientID || c.redirect != f.Get("redirect_uri") || s.now().After(c.expires) {
			oauthError(w, http.StatusBadRequest, "invalid_grant", "invalid or expired code")
			return
		}
		if !pkceMatches(f.Get("code_verifier"), c.challenge) {
			oauthError(w, http.StatusBadRequest, "invalid_grant", "PKCE verification failed")
			return
		}
	case "refresh_token":
		key := HashSecret(f.Get("refresh_token"))
		t, ok := s.state.Tokens[key]
		if !ok || t.Kind != "refresh" || t.Client != clientID || s.now().After(t.Expires) {
			oauthError(w, http.StatusBadRequest, "invalid_grant", "invalid refresh token")
			return
		}
		delete(s.state.Tokens, key) // rotation
	default:
		oauthError(w, http.StatusBadRequest, "unsupported_grant_type", "unsupported grant_type")
		return
	}
	resp := s.issue(clientID)
	if err := s.save(); err != nil {
		oauthError(w, http.StatusInternalServerError, "server_error", "could not save token")
		return
	}
	writeJSON(w, http.StatusOK, resp)
}
