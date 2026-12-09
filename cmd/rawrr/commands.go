package main

import (
	"bufio"
	"errors"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"text/tabwriter"

	"rawrrness/internal/apply"
	"rawrrness/internal/attr"
	"rawrrness/internal/broker"
	"rawrrness/internal/plan"
	"rawrrness/internal/state"
	"rawrrness/internal/wizard"
)

func cmdSetup(st state.Store, args []string) error {
	if _, err := os.Stat(st.ConfigFile()); os.IsNotExist(err) {
		example, err := os.ReadFile(st.ConfigFile() + ".example")
		if err != nil {
			return err
		}
		if err := os.WriteFile(st.ConfigFile(), example, 0o600); err != nil {
			return err
		}
		return fmt.Errorf("created %s from the example. Check LLM_PORTS and the limits, then run rawrr setup again",
			st.ConfigFile())
	}
	cfg, err := st.Config()
	if err != nil {
		return err
	}
	if !strings.HasPrefix(st.Paths.Bin, st.Root+"/") {
		return fmt.Errorf("run the built binary, not go run: make build && bin/rawrr setup")
	}
	in := plan.SetupInput{Paths: st.Paths, Config: cfg}
	certFile := filepath.Join(st.Paths.Data, "tls", "cert.pem")
	newCert := false
	if _, err := os.Stat(certFile); os.IsNotExist(err) {
		addr, err := state.PublishAddr(cfg)
		if err != nil {
			return err
		}
		if in.TLSCert, in.TLSKey, err = state.NewCertificate(addr); err != nil {
			return err
		}
		newCert = true
	}
	fmt.Println("Setting up rawrrness in " + st.Root)
	runner := apply.Runner{Roots: []string{st.Paths.Data, st.Paths.UserUnits, st.Paths.Quadlet}, Log: os.Stdout}
	if err := runner.Apply(plan.Setup(in)); err != nil {
		return err
	}
	if newCert {
		fp, _ := state.Fingerprint(in.TLSCert)
		fmt.Printf("\nNew self-signed certificate for published ports. Compare once in your browser, then accept:\n  SHA-256 %s\n", fp)
	}
	if out, _ := apply.Output([]string{"loginctl", "show-user", os.Getenv("USER"), "-p", "Linger", "--value"}); strings.TrimSpace(out) != "yes" {
		fmt.Println("\nNote: lingering is off, so sessions stop when you log out. Enable it with: sudo loginctl enable-linger " + os.Getenv("USER"))
	}
	fmt.Println("\nDone. Next: make images, then rawrr new.")
	return nil
}

func cmdNew(st state.Store, args []string) error {
	fs := flag.NewFlagSet("new", flag.ContinueOnError)
	name := fs.String("name", "", "session name: 1-16 lowercase letters and digits")
	project := fs.String("project", "default", "project: shares a main repo between sessions")
	dryRun := fs.Bool("dry-run", false, "print the plan, change nothing")
	noStart := fs.Bool("no-start", false, "create but don't start")
	yes := fs.Bool("yes", false, "don't ask for confirmation")
	values := map[string]*string{}
	for _, r := range attr.Table {
		help := fmt.Sprintf("%s (%s)", r.Help, r.Class)
		if r.Kind == attr.Enum {
			help += ": " + strings.Join(r.Values, ", ")
		}
		values[r.Key] = fs.String(r.Key, "", help)
	}
	if err := fs.Parse(args); err != nil {
		return err
	}
	if !st.IsSetUp() {
		return fmt.Errorf("run rawrr setup first")
	}
	cfg, err := st.Config()
	if err != nil {
		return err
	}
	req := createRequest{Name: *name, Project: *project, Attrs: map[string]string{}, Start: !*noStart,
		DryRun: *dryRun}
	fs.Visit(func(f *flag.Flag) {
		if _, ok := values[f.Name]; ok {
			req.Attrs[f.Name] = f.Value.String()
		}
	})
	in := bufio.NewReader(os.Stdin)
	models, errs := state.Models(cfg.LLMPorts)
	for _, err := range errs {
		fmt.Printf("Warning: %v. Sessions skip it, and their web UI starts about 10 s later.\n", err)
	}
	var refs []string
	for _, m := range models {
		refs = append(refs, m.Ref)
	}
	if len(args) == 0 {
		a, err := wizard.Run(in, os.Stdout, cfg.Defaults, *project, refs)
		if err != nil {
			return err
		}
		req.Name, req.Project, req.Attrs = a.Name, a.Project, a.Attrs
	} else if req.Name == "" {
		return fmt.Errorf("--name is required (or run rawrr new without arguments for questions)")
	}
	if m := req.Attrs["model"]; m != "" && len(refs) > 0 && !contains(refs, m) {
		fmt.Printf("Warning: no model server offers %s right now (rawrr models lists them).\n", m)
	}

	unlock, err := st.Lock()
	if err != nil {
		return err
	}
	defer unlock()
	if !*dryRun && !*yes {
		// Show the plan first; nothing is changed by a dry run.
		preview := req
		preview.DryRun, preview.Log = true, os.Stdout
		fmt.Println("\nPlan:")
		if _, err := create(st, cfg, preview); err != nil {
			return err
		}
		if !wizard.Confirm(in, os.Stdout, "\nCreate this session?") {
			return fmt.Errorf("cancelled")
		}
	}
	if *dryRun {
		req.Log = os.Stdout
	}
	c, err := create(st, cfg, req)
	if err != nil {
		return err
	}
	if !*dryRun {
		printCreated(c)
	}
	return nil
}

func cmdModels(st state.Store, args []string) error {
	cfg, err := st.Config()
	if err != nil {
		return err
	}
	models, errs := state.Models(cfg.LLMPorts)
	for _, err := range errs {
		fmt.Fprintln(os.Stderr, "warning:", err)
	}
	w := tabwriter.NewWriter(os.Stdout, 0, 2, 2, ' ', 0)
	fmt.Fprintln(w, "MODEL (for --model)\tSERVER'S NAME")
	for _, m := range models {
		fmt.Fprintf(w, "%s\t%s\n", m.Ref, m.ID)
	}
	return w.Flush()
}

func contains(list []string, s string) bool {
	for _, x := range list {
		if x == s {
			return true
		}
	}
	return false
}

func cmdList(st state.Store, args []string) error {
	sessions, err := st.Sessions()
	if err != nil {
		fmt.Fprintln(os.Stderr, "warning:", err)
	}
	if len(sessions) == 0 {
		fmt.Println("No sessions. Create one with: rawrr new")
		return nil
	}
	states := unitStates(sessions)
	byID := map[string]attr.Session{}
	for _, s := range sessions {
		byID[s.ID] = s
	}
	w := tabwriter.NewWriter(os.Stdout, 0, 2, 2, ' ', 0)
	fmt.Fprintln(w, "ID\tPARENT\tPROJECT\tOS\tNET\tMEMORY\tSTATE\tWEB\tNOTE")
	for _, s := range sessions {
		note := ""
		if s.IsHead() {
			note = fmt.Sprintf("head (%d children)", len(state.Children(sessions, s.ID)))
		}
		if s.Parent != "" {
			if _, ok := byID[s.Parent]; !ok {
				note = "orphan: parent removed"
			} else if states[s.ID] == "active" && states[s.Parent] != "active" {
				note = "orphan: parent not running"
			}
		}
		parent := s.Parent
		if parent == "" {
			parent = "-"
		}
		fmt.Fprintf(w, "%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n", s.ID, parent, s.Project, s.Attrs["os"],
			s.Attrs["network"], s.Attrs["memory"], states[s.ID], webURL(s), note)
	}
	return w.Flush()
}

// unitStates asks systemd for the state of every session's unit in one call.
func unitStates(sessions []attr.Session) map[string]string {
	args := []string{"systemctl", "--user", "is-active"}
	for _, s := range sessions {
		args = append(args, s.Unit())
	}
	out, _ := apply.Output(args) // exits non-zero when any unit is inactive
	lines := strings.Split(strings.TrimSpace(out), "\n")
	states := map[string]string{}
	for i, s := range sessions {
		states[s.ID] = "?"
		if i < len(lines) {
			states[s.ID] = lines[i]
		}
	}
	return states
}

func cmdShow(st state.Store, args []string) error {
	id, err := oneID(args)
	if err != nil {
		return err
	}
	s, err := st.Session(id)
	if err != nil {
		return err
	}
	dir := st.Paths.SessionDir(id)
	fmt.Printf("Session %s (project %s, created %s)\n", s.ID, s.Project, s.Created)
	if s.Parent != "" {
		fmt.Printf("  parent          %s (survive: %s)\n", s.Parent, s.Attrs["survive"])
	}
	for _, r := range attr.Table {
		fmt.Printf("  %-16s%s\n", r.Key, s.Attrs[r.Key])
	}
	fmt.Printf("  %-16s%s\n", "folder", dir)
	fmt.Printf("  %-16s%s\n", "shared", st.Paths.SharedDir(s))
	for _, p := range s.Published {
		fmt.Printf("  %-16shttps://%s:%d\n", portLabel(p), s.Addr, p.Outer)
	}
	if len(s.Published) > 0 {
		secret, _ := os.ReadFile(filepath.Join(dir, "secret.env"))
		env, _ := attr.ParseEnv(string(secret))
		fmt.Printf("  %-16suser opencode, password %s\n", "web login", env["OPENCODE_PASSWORD"])
		if cert, err := os.ReadFile(filepath.Join(st.Paths.Data, "tls", "cert.pem")); err == nil {
			fp, _ := state.Fingerprint(string(cert))
			fmt.Printf("  %-16sSHA-256 %s\n", "certificate", fp)
		}
	}
	return nil
}

func cmdStart(st state.Store, args []string) error { return systemctlOn(st, args, "start") }
func cmdStop(st state.Store, args []string) error  { return systemctlOn(st, args, "stop") }

func systemctlOn(st state.Store, args []string, verb string) error {
	id, err := oneID(args)
	if err != nil {
		return err
	}
	s, err := st.Session(id)
	if err != nil {
		return err
	}
	return apply.Run([]string{"systemctl", "--user", verb, s.Unit()}, false)
}

func cmdRemove(st state.Store, args []string) error {
	fs := flag.NewFlagSet("rm", flag.ContinueOnError)
	yes := fs.Bool("yes", false, "don't ask; also removes all children")
	if err := fs.Parse(flagsFirst(args)); err != nil {
		return err
	}
	id, err := oneID(fs.Args())
	if err != nil {
		return err
	}
	unlock, err := st.Lock()
	if err != nil {
		return err
	}
	defer unlock()
	s, err := st.Session(id)
	if err != nil {
		return err
	}
	all, _ := st.Sessions()
	targets := []attr.Session{s}
	descendants := descendantsOf(all, id)
	in := bufio.NewReader(os.Stdin)
	if len(descendants) > 0 {
		var names []string
		for _, d := range descendants {
			names = append(names, d.ID)
		}
		if *yes || wizard.Confirm(in, os.Stdout, fmt.Sprintf("%s has children (%s). Remove them too?",
			id, strings.Join(names, ", "))) {
			targets = append(descendants, s) // deepest first
		} else {
			fmt.Println("Children stay and show up as orphans in rawrr ls.")
		}
	}
	if !*yes && !wizard.Confirm(in, os.Stdout, fmt.Sprintf("Remove %d session(s)? Data moves to data/removed/", len(targets))) {
		return fmt.Errorf("cancelled")
	}
	runner := apply.Runner{Roots: []string{st.Paths.Data, st.Paths.UserUnits}, Log: os.Stdout}
	for _, t := range targets {
		if err := runner.Apply(plan.Remove(plan.RemoveInput{Paths: st.Paths, Session: t, Stamp: state.Stamp()})); err != nil {
			return fmt.Errorf("remove %s: %w", t.ID, err)
		}
	}
	return nil
}

// cmdPrune removes the records of stopped children (issue #8, the owner-side option):
// the children limit counts child records, so children that died at startup or were
// stopped keep their head's slots until somebody cleans up. Prune deletes exactly the
// records whose unit is inactive, failed or unknown — deepest first, so a grandchild
// never outlives its parent's record. Top-level sessions are never pruned: their
// record is what rawrr start needs. plan.Remove leaves each child's shared folder and
// outbox on the host, so pruning loses no work. If systemd cannot be reached, every
// unit reads "?" and nothing is pruned.
func cmdPrune(st state.Store, args []string) error {
	fs := flag.NewFlagSet("prune", flag.ContinueOnError)
	yes := fs.Bool("yes", false, "don't ask")
	if err := fs.Parse(flagsFirst(args)); err != nil {
		return err
	}
	unlock, err := st.Lock()
	if err != nil {
		return err
	}
	defer unlock()
	sessions, err := st.Sessions()
	if err != nil {
		return err
	}
	states := unitStates(sessions)
	var dead []attr.Session
	for _, s := range sessions {
		if s.Parent == "" {
			continue
		}
		if u := states[s.ID]; u == "inactive" || u == "failed" || u == "unknown" {
			dead = append(dead, s)
		}
	}
	if len(dead) == 0 {
		fmt.Println("Nothing to prune: every session runs, or is top-level.")
		return nil
	}
	byID := map[string]attr.Session{}
	for _, s := range sessions {
		byID[s.ID] = s
	}
	depth := func(s attr.Session) int {
		d := 0
		for s.Parent != "" && d < 64 {
			p, ok := byID[s.Parent]
			if !ok {
				break
			}
			s, d = p, d+1
		}
		return d
	}
	sort.SliceStable(dead, func(i, j int) bool { return depth(dead[i]) > depth(dead[j]) })
	var names []string
	for _, s := range dead {
		names = append(names, s.ID)
	}
	in := bufio.NewReader(os.Stdin)
	if !*yes && !wizard.Confirm(in, os.Stdout, fmt.Sprintf("Prune %d stopped child session(s) (%s)? Records move to data/removed/; their shared folders stay.",
		len(dead), strings.Join(names, ", "))) {
		return fmt.Errorf("cancelled")
	}
	runner := apply.Runner{Roots: []string{st.Paths.Data, st.Paths.UserUnits}, Log: os.Stdout}
	for _, s := range dead {
		if err := runner.Apply(plan.Remove(plan.RemoveInput{Paths: st.Paths, Session: s, Stamp: state.Stamp()})); err != nil {
			return fmt.Errorf("prune %s: %w", s.ID, err)
		}
		fmt.Printf("pruned %s\n", s.ID)
	}
	return nil
}

// flagsFirst moves flags before other arguments, so "rawrr rm x --yes" works too.
func flagsFirst(args []string) []string {
	var flags, rest []string
	for _, a := range args {
		if strings.HasPrefix(a, "-") {
			flags = append(flags, a)
		} else {
			rest = append(rest, a)
		}
	}
	return append(flags, rest...)
}

// descendantsOf returns all sessions below id, deepest first.
func descendantsOf(all []attr.Session, id string) []attr.Session {
	var out []attr.Session
	for _, c := range state.Children(all, id) {
		out = append(out, descendantsOf(all, c.ID)...)
		out = append(out, c)
	}
	return out
}

func cmdShell(st state.Store, args []string) error {
	id, err := oneID(args)
	if err != nil {
		return err
	}
	s, err := st.Session(id)
	if err != nil {
		return err
	}
	command := args[1:]
	if len(command) == 0 {
		command = []string{"bash", "-l"}
	}
	return apply.Interactive(append([]string{"podman", "exec", "-it", "-w", "/workspace", s.Container()}, command...))
}

func cmdLogs(st state.Store, args []string) error {
	id, err := oneID(args)
	if err != nil {
		return err
	}
	s, err := st.Session(id)
	if err != nil {
		return err
	}
	cmd := []string{"journalctl", "--user", "-u", s.Unit(), "-u", s.ForwarderUnit(), "-n", "200"}
	return apply.Interactive(append(cmd, args[1:]...))
}

// git runs git on a session's audit repo, with its opencode config as the work tree.
func auditGit(st state.Store, id string, args ...string) []string {
	dir := st.Paths.SessionDir(id)
	return append([]string{"git", "--git-dir=" + filepath.Join(dir, "audit.git"),
		"--work-tree=" + filepath.Join(dir, "config"), "-c", "core.hooksPath=/dev/null",
		"-c", "user.name=rawrr", "-c", "user.email=rawrr@localhost"}, args...)
}

func cmdDiff(st state.Store, args []string) error {
	id, err := oneID(args)
	if err != nil {
		return err
	}
	if _, err := st.Session(id); err != nil {
		return err
	}
	first, err := apply.Output(auditGit(st, id, "rev-list", "--max-parents=0", "HEAD"))
	if err != nil || strings.TrimSpace(first) == "" {
		return fmt.Errorf("no snapshot yet: the session has not started")
	}
	first = strings.Fields(first)[0]
	fmt.Printf("Changes in %s's opencode config since its first start:\n", id)
	apply.Run(auditGit(st, id, "add", "-A"), true)
	return apply.Interactive(auditGit(st, id, "--no-pager", "diff", "--cached", "--stat", "--patch", first))
}

func cmdSnapshot(st state.Store, args []string) error {
	id, err := oneID(args)
	if err != nil {
		return err
	}
	return snapshot(st, id, "stop")
}

func snapshot(st state.Store, id, event string) error {
	if err := apply.Run(auditGit(st, id, "add", "-A"), false); err != nil {
		return err
	}
	if out, _ := apply.Output(auditGit(st, id, "status", "--porcelain")); strings.TrimSpace(out) == "" {
		if _, err := apply.Output(auditGit(st, id, "rev-parse", "HEAD")); err == nil {
			return nil // nothing changed since the last snapshot
		}
	}
	return apply.Run(auditGit(st, id, "commit", "--quiet", "--allow-empty", "-m", event+" "+state.Now()), false)
}

func cmdPrestart(st state.Store, args []string) error {
	id, err := oneID(args)
	if err != nil {
		return err
	}
	s, err := st.Session(id)
	if err != nil {
		return err
	}
	if err := apply.CheckVolumes(st.Paths.Data, plan.Volumes(st.Paths, s)); err != nil {
		return fmt.Errorf("refusing to start %s: %w", id, err)
	}
	if err := snapshot(st, id, "start"); err != nil {
		fmt.Fprintln(os.Stderr, "warning: config snapshot failed:", err)
	}
	return nil
}

func cmdServeBroker(st state.Store, args []string) error {
	id, err := oneID(args)
	if err != nil {
		return err
	}
	unlock, err := st.Lock()
	if err != nil {
		return err
	}
	defer unlock()
	// Errors here are answered per request instead of returned: the requests must be consumed,
	// or the .path unit fires again and again.
	parent, perr := st.Session(id)
	cfg, cerr := st.Config()
	mailbox := filepath.Join(st.Paths.SessionDir(id), "spawn")
	return broker.Serve(mailbox, func(r broker.Request) broker.Response {
		if perr != nil || cerr != nil {
			fmt.Println("broker can't run:", errors.Join(perr, cerr))
			return broker.Response{Error: "the host can't create sessions right now; tell the owner"}
		}
		c, err := create(st, cfg, createRequest{Name: r.Name, Attrs: r.Attrs, Task: r.Task, Parent: &parent,
			Start: true, Log: os.Stdout})
		if err != nil {
			fmt.Printf("refused %s from %s: %v\n", r.Name, id, err)
			return broker.Response{Error: err.Error()}
		}
		fmt.Printf("created %s for %s\n", c.Session.ID, id)
		return broker.Response{OK: true, ID: c.Session.ID, Shared: "/shared/" + c.Session.ID, Web: webURL(c.Session)}
	})
}
