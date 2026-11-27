package attr

import (
	"fmt"
	"net/netip"
	"regexp"
	"strconv"
	"strings"
)

// Session is one session's record: identity plus attributes. Stored as data/sessions/<id>/session.env.
type Session struct {
	ID      string
	Parent  string // empty: created by the owner
	Project string
	Slice   string // systemd slice, e.g. rawrr-head-child.slice
	Created string // RFC 3339, informational
	Attrs   Set
	// Published maps ports inside the session to host ports, reachable on Addr.
	Published []Published
	Addr      string
}

// ModelKey turns a server's model id into opencode's model key, the part after "llm-<port>/".
// It must match the jq expression in images/common/discover-models.sh:
// ascii_downcase | gsub("[^a-z0-9._-]+"; "-") | gsub("^-+|-+$"; "").
func ModelKey(id string) string {
	b := []byte(id)
	for i, c := range b {
		if 'A' <= c && c <= 'Z' {
			b[i] = c + 'a' - 'A'
		}
	}
	key := notKeyChars.ReplaceAllString(string(b), "-")
	return strings.Trim(key, "-")
}

var notKeyChars = regexp.MustCompile(`[^a-z0-9._-]+`)

// ModelRef is how opencode names a model of the server on port: "llm-7000/qwen3-coder".
func ModelRef(port int, id string) string { return fmt.Sprintf("llm-%d/%s", port, ModelKey(id)) }

// WebPort is where opencode serves its web UI inside every session (images/common/entrypoint.sh).
const WebPort = 4096

// Published is one published port.
type Published struct {
	Inner, Outer int
}

var (
	idPattern      = regexp.MustCompile(`^[a-z][a-z0-9]{0,15}$`)
	projectPattern = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,31}$`)
)

// CheckID reports whether id can name a session. No dashes: systemd nests slices by dashes.
func CheckID(id string) error {
	if !idPattern.MatchString(id) {
		return fmt.Errorf("session name %q: use 1-16 lowercase letters and digits, starting with a letter", id)
	}
	return nil
}

// CheckProject reports whether name can name a project.
func CheckProject(name string) error {
	if !projectPattern.MatchString(name) {
		return fmt.Errorf("project name %q: use 1-32 lowercase letters, digits, - and _", name)
	}
	return nil
}

// Format returns the session.env text.
func (s Session) Format() string {
	m := map[string]string{
		"ID": s.ID, "PARENT": s.Parent, "PROJECT": s.Project, "SLICE": s.Slice, "CREATED": s.Created,
		"ADDR": s.Addr,
	}
	var pub []string
	for _, p := range s.Published {
		pub = append(pub, fmt.Sprintf("%d:%d", p.Inner, p.Outer))
	}
	m["PUBLISHED"] = strings.Join(pub, " ")
	for _, r := range Table {
		m[EnvKey(r.Key)] = s.Attrs[r.Key]
	}
	return "# Written by rawrr. Edit with care: the units are not regenerated.\n" + FormatEnv(m)
}

// ParseSession reads a session.env text and validates every value.
func ParseSession(text string) (Session, error) {
	m, err := ParseEnv(text)
	if err != nil {
		return Session{}, err
	}
	s := Session{
		ID: m["ID"], Parent: m["PARENT"], Project: m["PROJECT"], Slice: m["SLICE"], Created: m["CREATED"],
		Addr: m["ADDR"], Attrs: Set{},
	}
	if s.Addr != "" {
		if _, err := netip.ParseAddr(s.Addr); err != nil {
			return Session{}, fmt.Errorf("ADDR: %q is not an IP address", s.Addr)
		}
	}
	if err := CheckID(s.ID); err != nil {
		return Session{}, err
	}
	if s.Parent != "" {
		if err := CheckID(s.Parent); err != nil {
			return Session{}, fmt.Errorf("parent: %w", err)
		}
	}
	if err := CheckProject(s.Project); err != nil {
		return Session{}, err
	}
	for _, r := range Table {
		v, err := Normalize(r, m[EnvKey(r.Key)])
		if err != nil {
			return Session{}, err
		}
		s.Attrs[r.Key] = v
	}
	for _, f := range strings.Fields(m["PUBLISHED"]) {
		in, out, ok := strings.Cut(f, ":")
		i, err1 := strconv.Atoi(in)
		o, err2 := strconv.Atoi(out)
		if !ok || err1 != nil || err2 != nil {
			return Session{}, fmt.Errorf("PUBLISHED: bad entry %q", f)
		}
		s.Published = append(s.Published, Published{Inner: i, Outer: o})
	}
	return s, nil
}

// IsHead reports whether the session may start children.
func (s Session) IsHead() bool { return s.Attrs.Int("spawn") > 0 }

// Unit names. Everything rawrr creates in systemd starts with "rawrr".
func (s Session) Unit() string          { return "rawrr-" + s.ID + ".service" }
func (s Session) ForwarderUnit() string { return "rawrr-" + s.ID + "-fwd.service" }
func (s Session) BrokerPath() string    { return "rawrr-broker@" + s.ID + ".path" }
func (s Session) Container() string     { return "rawrr-" + s.ID }

// NeedsForwarder reports whether the session gets a forwarder container.
func (s Session) NeedsForwarder() bool {
	return s.Attrs["network"] == "llm" || len(s.Published) > 0
}
