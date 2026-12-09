package main

import (
	"fmt"
	"io"
	"os"
	"strings"

	"rawrrness/internal/apply"
	"rawrrness/internal/attr"
	"rawrrness/internal/plan"
	"rawrrness/internal/policy"
	"rawrrness/internal/state"
)

// createRequest is what both rawrr new and the broker ask for.
type createRequest struct {
	Name    string
	Project string // ignored for children: they share the parent's project
	Attrs   map[string]string
	Task    string
	Import  string // bare-clone this local path into the new project's repo.git
	Parent  *attr.Session
	Start   bool
	DryRun  bool
	Log     io.Writer
}

// created is what the caller reports back.
type created struct {
	Session  attr.Session
	Password string
}

// create decides, plans and applies a new session. The caller holds the lock.
func create(st state.Store, cfg policy.Config, req createRequest) (created, error) {
	if err := attr.CheckID(req.Name); err != nil {
		return created{}, err
	}
	if st.Exists(req.Name) {
		return created{}, fmt.Errorf("a session named %q exists already", req.Name)
	}
	sessions, err := st.Sessions()
	if err != nil {
		return created{}, err
	}

	var set attr.Set
	project := req.Project
	if req.Parent == nil {
		set, err = policy.ForOwner(req.Attrs, cfg)
	} else {
		project = req.Parent.Project
		set, err = policy.ForChild(req.Attrs, *req.Parent, len(state.Children(sessions, req.Parent.ID)), cfg)
	}
	if err != nil {
		return created{}, err
	}
	if err := attr.CheckProject(project); err != nil {
		return created{}, err
	}
	if req.Import != "" {
		if err := checkImport(st, project, req.Parent, req.Import); err != nil {
			return created{}, err
		}
	}
	s := attr.Session{ID: req.Name, Project: project, Slice: policy.ChildSlice(req.Name, req.Parent),
		Created: state.Now(), Attrs: set}
	if req.Parent != nil {
		s.Parent = req.Parent.ID
	}
	if s.Published, err = policy.AllocatePorts(policy.PublishedPorts(set), state.UsedPorts(sessions), cfg); err != nil {
		return created{}, err
	}

	if len(s.Published) > 0 {
		if s.Addr, err = state.PublishAddr(cfg); err != nil {
			return created{}, err
		}
	}
	out := created{Session: s}
	if out.Password, err = state.Password(); err != nil {
		return created{}, err
	}
	agents, err := st.AgentsMD()
	if err != nil {
		return created{}, fmt.Errorf("read the session AGENTS.md: %w", err)
	}
	if req.Start && !req.DryRun {
		if err := imagesExist(s); err != nil {
			return created{}, err
		}
	}
	steps := plan.New(plan.NewInput{
		Paths: st.Paths, Config: cfg, Session: s, Parent: req.Parent,
		Password: out.Password, AgentsMD: agents, Task: req.Task, Import: req.Import,
		ProjectExists: st.ProjectExists(project), Start: req.Start,
	})
	runner := apply.Runner{Roots: []string{st.Paths.Data, st.Paths.UserUnits}, DryRun: req.DryRun, Log: req.Log}
	if err := runner.Apply(steps); err != nil {
		return created{}, fmt.Errorf("create session %s: %w", s.ID, err)
	}
	return out, nil
}

// checkImport validates a --import source before anything is created: only a new
// project can be imported into, and the source must be an existing local
// directory, so a bad path fails before the project folder exists. URLs and
// scp-style remotes are refused: import stays host-local and never triggers a
// network fetch.
func checkImport(st state.Store, project string, parent *attr.Session, source string) error {
	if parent != nil {
		return fmt.Errorf("--import is for new projects; children share their parent's project")
	}
	if st.ProjectExists(project) {
		return fmt.Errorf("project %q exists already; --import creates a new project, pick another --project", project)
	}
	if isRemote(source) {
		return fmt.Errorf("--import %s: not a local path; import refuses URLs and remote specs, fetch the repo yourself and pass a path", source)
	}
	if fi, err := os.Stat(source); err != nil || !fi.IsDir() {
		return fmt.Errorf("--import %s: not an existing local directory", source)
	}
	if _, err := apply.Output([]string{"git", "ls-remote", "--", source}); err != nil {
		return fmt.Errorf("--import %s: %w", source, err)
	}
	return nil
}

// isRemote reports whether source looks like something that needs the network
// rather than a local path: a URL ("://"), a git@ transport, or an scp-style
// "host:/path" / "user@host:/path" (a colon in the first path component is
// never part of a plain local path we accept).
func isRemote(source string) bool {
	if strings.Contains(source, "://") || strings.HasPrefix(source, "git@") {
		return true
	}
	first, _, _ := strings.Cut(source, "/")
	return strings.Contains(first, ":")
}

func imagesExist(s attr.Session) error {
	images := []string{"localhost/rawrr/" + s.Attrs["os"] + ":latest"}
	if s.NeedsForwarder() {
		images = append(images, "localhost/rawrr/forwarder:latest")
	}
	for _, img := range images {
		if apply.Run([]string{"podman", "image", "exists", img}, false) != nil {
			return fmt.Errorf("image %s is missing: run make images", img)
		}
	}
	return nil
}

// webURL is the address of the session's first published port.
func webURL(s attr.Session) string {
	if len(s.Published) == 0 || s.Addr == "" {
		return ""
	}
	return fmt.Sprintf("https://%s:%d", s.Addr, s.Published[0].Outer)
}

func portLabel(p attr.Published) string {
	if p.Inner == attr.WebPort {
		return "web UI"
	}
	return fmt.Sprintf("port %d", p.Inner)
}

func printCreated(c created) {
	s := c.Session
	fmt.Printf("\nSession %s created (project %s, %s, network %s).\n", s.ID, s.Project, s.Attrs["os"], s.Attrs["network"])
	for _, p := range s.Published {
		fmt.Printf("  %-10s  https://%s:%d\n", portLabel(p), s.Addr, p.Outer)
	}
	if len(s.Published) > 0 {
		fmt.Printf("  web login   user opencode, password %s\n", c.Password)
	}
	fmt.Printf("  shell       rawrr shell %s\n  logs        rawrr logs %s -f\n", s.ID, s.ID)
	if s.IsHead() {
		fmt.Printf("  head        may start children: %s levels, %s at a time\n", s.Attrs["spawn"], s.Attrs["children"])
	}
	fmt.Fprintln(os.Stdout)
}
