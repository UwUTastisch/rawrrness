// Package render turns resolved values into the text of Quadlet units, slices and
// config files. Pure: every input is already decided by internal/plan.
package render

import (
	"bytes"
	"embed"
	"encoding/json"
	"fmt"
	"strings"
	"text/template"

	"rawrrness/internal/attr"
)

//go:embed templates/*.tmpl
var files embed.FS

var templates = template.Must(template.New("").Funcs(template.FuncMap{
	// esc protects text from systemd's specifier expansion (%h, %i, ...).
	"esc": func(s string) string { return strings.ReplaceAll(s, "%", "%%") },
}).ParseFS(files, "templates/*.tmpl"))

// Session holds everything the session and forwarder units need.
type Session struct {
	ID, Parent, Project, OS, Network string
	Container                        string
	Image                            string
	Slice                            string
	ParentUnit                       string // empty for top-level sessions
	Survive                          bool
	ForwarderUnit                    string // empty: no forwarder
	PodmanNetwork                    string // "none" or "pasta:-T,8080,..."
	Volumes                          []string
	Env                              []string
	SecretFile                       string
	Devices                          []string
	Bin                              string

	// Forwarder only.
	ForwarderNetwork string
	PublishAddr      string
	Published        []attr.Published
	SockDir          string
	TLSDir           string
	ForwardLLM       string // "8080 9000"
	PublishMap       string // "18001:4096 18002:3000"
}

// SessionContainer renders the session's .container unit.
func SessionContainer(s Session) string { return execute("session.container.tmpl", s) }

// ForwarderContainer renders the forwarder's .container unit.
func ForwarderContainer(s Session) string { return execute("forwarder.container.tmpl", s) }

// Slice holds the values of a .slice unit.
type Slice struct {
	ID     string
	Memory string
	Pids   int
	CPU    int
}

// SessionSlice renders a session's slice: its pool.
func SessionSlice(s Slice) string { return execute("session.slice.tmpl", s) }

// TopSlice renders rawrr.slice, which caps all sessions together.
func TopSlice(memory string, pids int) string {
	return execute("top.slice.tmpl", Slice{Memory: memory, Pids: pids})
}

// BrokerPath renders the rawrr-broker@.path template unit.
func BrokerPath(dataDir string) string {
	return execute("broker.path.tmpl", struct{ Data string }{dataDir})
}

// BrokerService renders the rawrr-broker@.service template unit.
func BrokerService(bin string) string {
	return execute("broker.service.tmpl", struct{ Bin string }{bin})
}

// EnforcedOpencode is /etc/opencode/opencode.json: the config layer opencode loads last,
// mounted read-only. Only keys verified with test/host/config-check.sh belong here.
func EnforcedOpencode() string {
	b, _ := json.MarshalIndent(map[string]any{
		"$schema": "https://opencode.ai/config.json",
		"share":   "disabled",
	}, "", "  ")
	return string(b) + "\n"
}

// SecretEnv is the EnvironmentFile with the web UI password (user name: opencode).
func SecretEnv(password string) string {
	return fmt.Sprintf("OPENCODE_PASSWORD=%s\nOPENCODE_SERVER_PASSWORD=%s\n", password, password)
}

func execute(name string, data any) string {
	var b bytes.Buffer
	if err := templates.ExecuteTemplate(&b, name, data); err != nil {
		// Templates are embedded and covered by golden tests; failing here is a bug.
		panic(fmt.Sprintf("render %s: %v", name, err))
	}
	return b.String()
}
