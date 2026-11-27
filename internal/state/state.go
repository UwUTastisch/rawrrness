// Package state reads what exists: the repo location, config, sessions in data/, and the
// host facts rawrr needs (publish address, free ports). It also holds the lock that keeps
// parallel rawrr runs (you and a broker) from deciding on the same ports or names.
package state

import (
	"crypto/rand"
	"errors"
	"fmt"
	"io/fs"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"syscall"
	"time"

	"rawrrness/internal/attr"
	"rawrrness/internal/plan"
	"rawrrness/internal/policy"
)

// Store is the repo and its data/ folder.
type Store struct {
	Root  string
	Paths plan.Paths
}

var safePath = regexp.MustCompile(`^/[A-Za-z0-9/._-]+$`)

// Open finds the repo: $RAWRR_ROOT, else the folder above the binary (bin/rawrr),
// else the current folder or one of its parents.
func Open() (Store, error) {
	root, err := findRoot()
	if err != nil {
		return Store{}, err
	}
	if !safePath.MatchString(root) {
		return Store{}, fmt.Errorf("repo path %q: use only letters, digits, / . _ - (it ends up in unit files)", root)
	}
	exe, err := os.Executable()
	if err == nil {
		exe, err = filepath.EvalSymlinks(exe)
	}
	if err != nil {
		return Store{}, fmt.Errorf("find the rawrr binary: %w", err)
	}
	cfgHome, err := os.UserConfigDir()
	if err != nil {
		return Store{}, err
	}
	return Store{Root: root, Paths: plan.Paths{
		Data:      filepath.Join(root, "data"),
		Skills:    filepath.Join(root, "skills"),
		Bin:       exe,
		UserUnits: filepath.Join(cfgHome, "systemd", "user"),
		Quadlet:   filepath.Join(cfgHome, "containers", "systemd"),
	}}, nil
}

func isRoot(dir string) bool {
	_, err := os.Stat(filepath.Join(dir, "config", "defaults.env.example"))
	return err == nil
}

func findRoot() (string, error) {
	if r := os.Getenv("RAWRR_ROOT"); r != "" {
		if !isRoot(r) {
			return "", fmt.Errorf("RAWRR_ROOT=%s is not a rawrrness repo", r)
		}
		return filepath.Abs(r)
	}
	if exe, err := os.Executable(); err == nil {
		if exe, err = filepath.EvalSymlinks(exe); err == nil {
			if dir := filepath.Dir(filepath.Dir(exe)); isRoot(dir) {
				return dir, nil
			}
		}
	}
	dir, err := os.Getwd()
	if err != nil {
		return "", err
	}
	for {
		if isRoot(dir) {
			return dir, nil
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return "", fmt.Errorf("not inside a rawrrness repo (set RAWRR_ROOT)")
		}
		dir = parent
	}
}

// ConfigFile is config/defaults.env.
func (s Store) ConfigFile() string { return filepath.Join(s.Root, "config", "defaults.env") }

// Config reads config/defaults.env.
func (s Store) Config() (policy.Config, error) {
	text, err := os.ReadFile(s.ConfigFile())
	if errors.Is(err, fs.ErrNotExist) {
		return policy.Config{}, fmt.Errorf("%s is missing: run rawrr setup", s.ConfigFile())
	}
	if err != nil {
		return policy.Config{}, err
	}
	env, err := attr.ParseEnv(string(text))
	if err != nil {
		return policy.Config{}, fmt.Errorf("%s: %w", s.ConfigFile(), err)
	}
	cfg, err := policy.ConfigFromEnv(env)
	if err != nil {
		return policy.Config{}, fmt.Errorf("%s: %w", s.ConfigFile(), err)
	}
	return cfg, nil
}

// IsSetUp reports whether rawrr setup has run.
func (s Store) IsSetUp() bool {
	_, err := os.Stat(filepath.Join(s.Paths.UserUnits, "rawrr-broker@.service"))
	return err == nil
}

// Session reads one session.
func (s Store) Session(id string) (attr.Session, error) {
	if err := attr.CheckID(id); err != nil {
		return attr.Session{}, err
	}
	text, err := os.ReadFile(filepath.Join(s.Paths.SessionDir(id), "session.env"))
	if errors.Is(err, fs.ErrNotExist) {
		return attr.Session{}, fmt.Errorf("no session %q", id)
	}
	if err != nil {
		return attr.Session{}, err
	}
	sess, err := attr.ParseSession(string(text))
	if err != nil {
		return attr.Session{}, fmt.Errorf("session %s: %w", id, err)
	}
	if sess.ID != id {
		return attr.Session{}, fmt.Errorf("session %s: session.env says ID=%s", id, sess.ID)
	}
	return sess, nil
}

// Sessions reads all sessions, sorted by id. Unreadable ones are reported, not skipped.
func (s Store) Sessions() ([]attr.Session, error) {
	entries, err := os.ReadDir(filepath.Join(s.Paths.Data, "sessions"))
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var out []attr.Session
	var errs []error
	for _, e := range entries {
		sess, err := s.Session(e.Name())
		if err != nil {
			errs = append(errs, err)
			continue
		}
		out = append(out, sess)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out, errors.Join(errs...)
}

// Exists reports whether a session folder with this id exists.
func (s Store) Exists(id string) bool {
	_, err := os.Lstat(s.Paths.SessionDir(id))
	return err == nil
}

// ProjectExists reports whether the project has been created.
func (s Store) ProjectExists(name string) bool {
	_, err := os.Stat(filepath.Join(s.Paths.ProjectDir(name), "repo.git"))
	return err == nil
}

// AgentsMD is the session-side AGENTS.md seeded into every new session.
func (s Store) AgentsMD() (string, error) {
	b, err := os.ReadFile(filepath.Join(s.Root, "images", "common", "AGENTS.md"))
	return string(b), err
}

// UsedPorts are the host ports already given to sessions.
func UsedPorts(sessions []attr.Session) map[int]bool {
	used := map[int]bool{}
	for _, s := range sessions {
		for _, p := range s.Published {
			used[p.Outer] = true
		}
	}
	return used
}

// Children lists the sessions whose parent is id.
func Children(sessions []attr.Session, id string) []attr.Session {
	var out []attr.Session
	for _, s := range sessions {
		if s.Parent == id {
			out = append(out, s)
		}
	}
	return out
}

// Lock takes the exclusive lock on data/. Call the returned function to release it.
func (s Store) Lock() (func(), error) {
	if err := os.MkdirAll(s.Paths.Data, 0o700); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(filepath.Join(s.Paths.Data, ".lock"), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX); err != nil {
		f.Close()
		return nil, fmt.Errorf("lock data/: %w", err)
	}
	return func() { f.Close() }, nil
}

// PublishAddr resolves PUBLISH_ADDR=auto to the address of the default route.
// Nothing is sent: connecting a UDP socket only picks the route.
func PublishAddr(cfg policy.Config) (string, error) {
	if cfg.PublishAddr != "auto" {
		return cfg.PublishAddr, nil
	}
	conn, err := net.Dial("udp4", "192.0.2.1:9")
	if err != nil {
		return "", fmt.Errorf("PUBLISH_ADDR=auto: no default route; set an address in config/defaults.env")
	}
	defer conn.Close()
	return conn.LocalAddr().(*net.UDPAddr).IP.String(), nil
}

// Password returns a random password for a session's web UI.
func Password() (string, error) {
	const letters = "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
	b := make([]byte, 24)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	for i := range b {
		b[i] = letters[int(b[i])%len(letters)]
	}
	return string(b), nil
}

// Stamp is a timestamp for folder names.
func Stamp() string { return time.Now().UTC().Format("20060102-150405") }

// Now is the creation time stored in session.env.
func Now() string { return time.Now().UTC().Format(time.RFC3339) }
