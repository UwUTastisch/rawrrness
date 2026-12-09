// Package plan turns a decided session into an ordered list of steps.
// Pure: it describes files, folders and commands; internal/apply executes them.
package plan

import (
	"fmt"
	"io/fs"
	"path/filepath"
	"strconv"
	"strings"

	"rawrrness/internal/attr"
	"rawrrness/internal/policy"
	"rawrrness/internal/render"
)

// Op is what a step does.
type Op int

const (
	MkDir    Op = iota // create the folder (and missing parents) if missing
	MkDirNew           // create the folder; fail if anything exists at that path
	Write              // write the file atomically
	Delete             // delete the file if it exists
	Rename             // move Path to Target
	Symlink            // make Path a symlink to Target, replacing an older symlink
	Run                // run Args; fail unless AllowFail
)

// Step is one action.
type Step struct {
	Op        Op
	Path      string
	Target    string
	Mode      fs.FileMode
	Data      string
	Args      []string
	AllowFail bool
}

func (s Step) String() string {
	switch s.Op {
	case MkDir:
		return "mkdir   " + s.Path
	case MkDirNew:
		return "mkdir!  " + s.Path
	case Write:
		return fmt.Sprintf("write   %s (%d bytes, %o)", s.Path, len(s.Data), s.Mode)
	case Delete:
		return "delete  " + s.Path
	case Rename:
		return "move    " + s.Path + " -> " + s.Target
	case Symlink:
		return "symlink " + s.Path + " -> " + s.Target
	}
	if s.AllowFail {
		return "run?    " + strings.Join(s.Args, " ")
	}
	return "run     " + strings.Join(s.Args, " ")
}

// Paths are the absolute locations rawrr works with.
type Paths struct {
	Data      string // <repo>/data
	Skills    string // <repo>/skills
	Bin       string // the rawrr binary
	UserUnits string // ~/.config/systemd/user
	Quadlet   string // ~/.config/containers/systemd
}

// SessionDir is data/sessions/<id>.
func (p Paths) SessionDir(id string) string { return filepath.Join(p.Data, "sessions", id) }

// ProjectDir is data/projects/<name>.
func (p Paths) ProjectDir(name string) string { return filepath.Join(p.Data, "projects", name) }

// SharedDir is the session's /shared: a folder inside its parent's, down to the project's shared/.
// The chain of ancestors comes from the slice name: rawrr-head-kid.slice -> shared/head/kid.
func (p Paths) SharedDir(s attr.Session) string {
	chain := strings.Split(strings.TrimSuffix(strings.TrimPrefix(s.Slice, "rawrr-"), ".slice"), "-")
	return filepath.Join(append([]string{p.ProjectDir(s.Project), "shared"}, chain...)...)
}

// UnitFiles are the files rawrr writes for a session.
func (p Paths) UnitFiles(s attr.Session) []string {
	return []string{
		filepath.Join(p.Data, "quadlet", "rawrr-"+s.ID+".container"),
		filepath.Join(p.Data, "quadlet", "rawrr-"+s.ID+"-fwd.container"),
		filepath.Join(p.UserUnits, s.Slice),
	}
}

// Volume is one bind mount of a session.
type Volume struct{ Src, Dst, Opts string }

func (v Volume) String() string { return v.Src + ":" + v.Dst + ":" + v.Opts }

// Volumes lists the session's bind mounts. internal/apply checks every Src before start.
func Volumes(p Paths, s attr.Session) []Volume {
	dir := p.SessionDir(s.ID)
	v := []Volume{
		{filepath.Join(dir, "home"), "/root", "Z"},
		{filepath.Join(dir, "config"), "/root/.config/opencode", "Z"},
		{filepath.Join(dir, "runtime"), "/root/.local/share/opencode", "Z"},
		{filepath.Join(dir, "work"), "/workspace", "Z"},
		{filepath.Join(dir, "relay"), "/run/rawrr/relay", "z"},
		{filepath.Join(dir, "etc-opencode"), "/etc/opencode", "ro,Z"},
		{p.SharedDir(s), "/shared", "z"},
		{p.Skills, "/root/.config/opencode/skills/rawrr", "ro,z"},
	}
	if s.IsHead() {
		v = append(v, Volume{filepath.Join(dir, "spawn"), "/run/rawrr/spawn", "Z"})
	}
	switch s.Attrs["repo"] {
	case "ro":
		v = append(v, Volume{filepath.Join(p.ProjectDir(s.Project), "repo.git"), "/srv/repo.git", "ro,z"})
	case "rw":
		v = append(v, Volume{filepath.Join(p.ProjectDir(s.Project), "repo.git"), "/srv/repo.git", "z"})
	}
	return v
}

// NewInput is everything needed to create a session. Side effects happen before (port and
// password choice) or after (apply); here only decisions.
type NewInput struct {
	Paths         Paths
	Config        policy.Config
	Session       attr.Session // complete: attributes decided, ports allocated
	Parent        *attr.Session
	Password      string
	AgentsMD      string // seeded as ~/.config/opencode/AGENTS.md
	Task          string // optional, written to the child's /shared/TASK.md
	Import        string // optional, local repo path to clone into the new project's repo.git; honored only when ProjectExists is false
	ProjectExists bool
	Start         bool
}

// New plans the creation of a session.
func New(in NewInput) []Step {
	s, p := in.Session, in.Paths
	dir := p.SessionDir(s.ID)
	project := p.ProjectDir(s.Project)
	var steps []Step

	if !in.ProjectExists {
		steps = append(steps,
			Step{Op: MkDir, Path: project, Mode: 0o700},
			Step{Op: MkDir, Path: filepath.Join(project, "shared"), Mode: 0o700},
		)
		if in.Import != "" {
			repo := filepath.Join(project, "repo.git")
			steps = append(steps,
				git("clone", "--quiet", "--bare", "--", in.Import, repo),
				// Forget the source: repo.git/config is readable by every session of
				// this project at /srv/repo.git, and the stored path would leak where
				// the repo came from on the host. A normally created repo.git has no
				// remote at all; this matches that.
				git("-C", repo, "remote", "remove", "origin"),
			)
		} else {
			steps = append(steps, git("init", "--quiet", "--bare", "--initial-branch=main",
				filepath.Join(project, "repo.git")))
		}
	}

	steps = append(steps, Step{Op: MkDirNew, Path: dir, Mode: 0o700})
	for _, sub := range []string{"config", "config/skills", "config/skills/rawrr", "runtime", "home", "work",
		"relay", "etc-opencode"} {
		steps = append(steps, Step{Op: MkDir, Path: filepath.Join(dir, sub), Mode: 0o700})
	}
	if s.IsHead() {
		for _, sub := range []string{"spawn", "spawn/drafts", "spawn/requests", "spawn/responses"} {
			steps = append(steps, Step{Op: MkDir, Path: filepath.Join(dir, sub), Mode: 0o700})
		}
	}
	shared := p.SharedDir(s)
	steps = append(steps,
		Step{Op: MkDirNew, Path: shared, Mode: 0o700},
		Step{Op: Write, Path: filepath.Join(dir, "session.env"), Mode: 0o600, Data: s.Format()},
		Step{Op: Write, Path: filepath.Join(dir, "secret.env"), Mode: 0o600, Data: render.SecretEnv(in.Password)},
		Step{Op: Write, Path: filepath.Join(dir, "etc-opencode", "opencode.json"), Mode: 0o644,
			Data: render.EnforcedOpencode()},
		Step{Op: Write, Path: filepath.Join(dir, "config", "AGENTS.md"), Mode: 0o644, Data: in.AgentsMD},
		git("init", "--quiet", "--bare", filepath.Join(dir, "audit.git")),
	)
	if in.Task != "" {
		steps = append(steps, Step{Op: Write, Path: filepath.Join(shared, "TASK.md"), Mode: 0o644, Data: in.Task})
	}
	if s.Attrs["repo"] == "ro" {
		steps = append(steps, git("init", "--quiet", "--bare", filepath.Join(shared, "outbox.git")))
	}

	view := sessionView(in)
	units := p.UnitFiles(s)
	steps = append(steps,
		Step{Op: Write, Path: units[2], Mode: 0o644, Data: render.SessionSlice(render.Slice{
			ID: s.ID, Memory: s.Attrs["memory"], Pids: s.Attrs.Int("pids"), CPU: s.Attrs.Int("cpu")})},
		Step{Op: Write, Path: units[0], Mode: 0o644, Data: render.SessionContainer(view)},
	)
	if s.NeedsForwarder() {
		steps = append(steps, Step{Op: Write, Path: units[1], Mode: 0o644, Data: render.ForwarderContainer(view)})
	}
	steps = append(steps, systemctl("daemon-reload"))
	if s.IsHead() {
		steps = append(steps, systemctl("enable", "--now", s.BrokerPath()))
	}
	if in.Start {
		steps = append(steps, systemctl("start", s.Unit()))
	}
	return steps
}

func sessionView(in NewInput) render.Session {
	s, p := in.Session, in.Paths
	dir := p.SessionDir(s.ID)
	v := render.Session{
		ID: s.ID, Parent: s.Parent, Project: s.Project, OS: s.Attrs["os"], Network: s.Attrs["network"],
		Container:   s.Container(),
		Image:       "localhost/rawrr/" + s.Attrs["os"] + ":latest",
		Slice:       s.Slice,
		Survive:     s.Attrs.Bool("survive"),
		SecretFile:  filepath.Join(dir, "secret.env"),
		Devices:     s.Attrs.List("device"),
		Bin:         p.Bin,
		PublishAddr: s.Addr,
		Published:   s.Published,
		RelayDir:    filepath.Join(dir, "relay"),
		TLSDir:      filepath.Join(p.Data, "tls"),
	}
	if s.Parent != "" {
		v.ParentUnit = "rawrr-" + s.Parent + ".service"
	}
	for _, vol := range Volumes(p, s) {
		v.Volumes = append(v.Volumes, vol.String())
	}

	llm := portList(in.Config.LLMPorts)
	var relays string
	switch s.Attrs["network"] {
	case "none":
		v.PodmanNetwork = "none"
		llm = ""
	case "llm":
		v.PodmanNetwork = "none"
		relays = llm
		v.ForwardLLM = llm
		v.ForwarderNetwork = pasta(in.Config.LLMPorts)
	case "open":
		v.PodmanNetwork = pasta(in.Config.LLMPorts)
		v.ForwarderNetwork = "pasta"
	}
	if s.NeedsForwarder() {
		v.ForwarderUnit = s.ForwarderUnit()
	}
	var inner, pub []string
	for _, x := range s.Published {
		inner = append(inner, strconv.Itoa(x.Inner))
		pub = append(pub, fmt.Sprintf("%d:%d", x.Outer, x.Inner))
	}
	v.PublishMap = strings.Join(pub, " ")
	v.Env = []string{
		"RAWRR_ID=" + s.ID,
		"RAWRR_PROJECT=" + s.Project,
		"RAWRR_REPO=" + s.Attrs["repo"],
		"RAWRR_HEAD=" + yesNo(s.IsHead()),
		"RAWRR_LLM_PORTS=" + llm,
		"RAWRR_RELAYS=" + relays,
		"RAWRR_PORTS=" + strings.Join(inner, " "),
		"RAWRR_MODEL=" + s.Attrs["model"],
		"OPENCODE_DISABLE_MODELS_FETCH=1",
		"OPENCODE_DISABLE_AUTOUPDATE=1",
		"OPENCODE_DISABLE_FREE_MODELS=1",
	}
	return v
}

// RemoveInput describes the removal of one session.
type RemoveInput struct {
	Paths   Paths
	Session attr.Session
	Stamp   string // appended to the folder name in data/removed/
}

// Remove stops a session, removes its units and moves its folder to data/removed/.
// A child's shared folder and outbox stay where they are: the parent may still need them.
// A top-level session's shared folder (with its children's inside) moves along.
func Remove(in RemoveInput) []Step {
	s, p := in.Session, in.Paths
	steps := []Step{
		{Op: Run, Args: []string{"systemctl", "--user", "stop", s.Unit(), s.ForwarderUnit()}, AllowFail: true},
	}
	if s.IsHead() {
		steps = append(steps, Step{Op: Run, Args: []string{"systemctl", "--user", "disable", "--now", s.BrokerPath()},
			AllowFail: true})
	}
	for _, f := range p.UnitFiles(s) {
		steps = append(steps, Step{Op: Delete, Path: f})
	}
	removed := filepath.Join(p.Data, "removed", s.ID+"-"+in.Stamp)
	steps = append(steps,
		systemctl("daemon-reload"),
		Step{Op: MkDir, Path: filepath.Join(p.Data, "removed"), Mode: 0o700},
		Step{Op: Rename, Path: p.SessionDir(s.ID), Target: removed},
	)
	if s.Parent == "" {
		steps = append(steps, Step{Op: Rename, Path: p.SharedDir(s), Target: filepath.Join(removed, "shared")})
	}
	return steps
}

// SetupInput describes the one-time host setup.
type SetupInput struct {
	Paths   Paths
	Config  policy.Config
	TLSCert string // empty: keep the existing certificate
	TLSKey  string
}

// Setup plans folders, the top slice, the broker template units and the Quadlet link.
func Setup(in SetupInput) []Step {
	p := in.Paths
	var steps []Step
	for _, d := range []string{"", "sessions", "projects", "quadlet", "removed", "tls"} {
		steps = append(steps, Step{Op: MkDir, Path: filepath.Join(p.Data, d), Mode: 0o700})
	}
	if in.TLSCert != "" {
		steps = append(steps,
			Step{Op: Write, Path: filepath.Join(p.Data, "tls", "key.pem"), Mode: 0o600, Data: in.TLSKey},
			Step{Op: Write, Path: filepath.Join(p.Data, "tls", "cert.pem"), Mode: 0o644, Data: in.TLSCert},
		)
	}
	return append(steps,
		Step{Op: MkDir, Path: p.Quadlet, Mode: 0o755},
		Step{Op: Symlink, Path: filepath.Join(p.Quadlet, "rawrrness"), Target: filepath.Join(p.Data, "quadlet")},
		Step{Op: MkDir, Path: p.UserUnits, Mode: 0o755},
		Step{Op: Write, Path: filepath.Join(p.UserUnits, "rawrr.slice"), Mode: 0o644,
			Data: render.TopSlice(in.Config.TopMemory, in.Config.TopPids)},
		Step{Op: Write, Path: filepath.Join(p.UserUnits, "rawrr-broker@.path"), Mode: 0o644,
			Data: render.BrokerPath(p.Data)},
		Step{Op: Write, Path: filepath.Join(p.UserUnits, "rawrr-broker@.service"), Mode: 0o644,
			Data: render.BrokerService(p.Bin)},
		systemctl("daemon-reload"),
	)
}

func git(args ...string) Step {
	return Step{Op: Run, Args: append([]string{"git"}, args...)}
}

func systemctl(args ...string) Step {
	return Step{Op: Run, Args: append([]string{"systemctl", "--user"}, args...)}
}

func pasta(ports []int) string {
	if len(ports) == 0 {
		return "pasta"
	}
	var b strings.Builder
	b.WriteString("pasta:")
	for i, p := range ports {
		if i > 0 {
			b.WriteString(",")
		}
		fmt.Fprintf(&b, "-T,%d", p)
	}
	return b.String()
}

func portList(ports []int) string {
	var s []string
	for _, p := range ports {
		s = append(s, strconv.Itoa(p))
	}
	return strings.Join(s, " ")
}

func yesNo(b bool) string {
	if b {
		return "yes"
	}
	return "no"
}
