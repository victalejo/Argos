// Package projects reads Argos's server-side project list
// (~/.config/argos/projects.json). It is read-only: argosd never writes this
// file, so the shared format (also written by the Mac, iPhone/iPad and Android
// apps) cannot be damaged from here.
package projects

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// Project is the subset of a projects.json entry argosd needs.
type Project struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Group string `json:"group,omitempty"`
	Path  string `json:"path"`
}

// Parse decodes projects.json leniently, like the Swift and Kotlin readers:
// unknown keys are ignored and entries that are not valid projects (wrong
// type, missing id/name, relative path) are skipped instead of failing.
func Parse(data []byte) ([]Project, error) {
	if strings.TrimSpace(string(data)) == "" {
		return nil, nil
	}
	var doc struct {
		Projects []json.RawMessage `json:"projects"`
	}
	if err := json.Unmarshal(data, &doc); err != nil {
		return nil, fmt.Errorf("projects.json: %w", err)
	}
	out := make([]Project, 0, len(doc.Projects))
	for _, raw := range doc.Projects {
		var p Project
		if json.Unmarshal(raw, &p) != nil {
			continue
		}
		p.Name = strings.TrimSpace(p.Name)
		if p.ID == "" || p.Name == "" || !filepath.IsAbs(p.Path) || !validID(p.ID) {
			continue
		}
		p.Path = filepath.Clean(p.Path)
		out = append(out, p)
	}
	sort.SliceStable(out, func(i, j int) bool {
		return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name)
	})
	return out, nil
}

// validID accepts the UUID-shaped ids the apps write. It also keeps ids safe to
// use as a systemd unit instance name.
func validID(id string) bool {
	if len(id) < 8 || len(id) > 64 {
		return false
	}
	for _, r := range id {
		if !(r >= '0' && r <= '9' || r >= 'a' && r <= 'f' || r >= 'A' && r <= 'F' || r == '-') {
			return false
		}
	}
	return true
}

// Load reads and parses the file at path. A missing file is an empty list.
func Load(path string) ([]Project, error) {
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return Parse(data)
}

// ErrNotFound and ErrAmbiguous are returned by Find.
var (
	ErrNotFound  = errors.New("no Argos project matches")
	ErrAmbiguous = errors.New("several Argos projects match")
)

// Find resolves a reference (exact id, or name case-insensitively) to one project.
func Find(list []Project, ref string) (Project, error) {
	ref = strings.TrimSpace(ref)
	for _, p := range list {
		if strings.EqualFold(p.ID, ref) {
			return p, nil
		}
	}
	var hits []Project
	for _, p := range list {
		if strings.EqualFold(p.Name, ref) {
			hits = append(hits, p)
		}
	}
	switch len(hits) {
	case 0:
		return Project{}, fmt.Errorf("%w %q", ErrNotFound, ref)
	case 1:
		return hits[0], nil
	default:
		ids := make([]string, len(hits))
		for i, h := range hits {
			ids[i] = h.ID
		}
		return Project{}, fmt.Errorf("%w %q; use one of these ids: %s", ErrAmbiguous, ref, strings.Join(ids, ", "))
	}
}
