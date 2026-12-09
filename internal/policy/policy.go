// Package policy decides what a new session gets: the owner's request is validated
// and completed with defaults, a child's request is also checked against its parent.
// Pure: no I/O, no clock, no environment.
package policy

import (
	"errors"
	"fmt"
	"net/netip"
	"strconv"
	"strings"

	"rawrrness/internal/attr"
)

// Config is config/defaults.env, parsed.
type Config struct {
	LLMPorts    []int
	PublishAddr string // "auto" or an IP address
	PortMin     int
	PortMax     int
	TopMemory   string
	TopPids     int
	Defaults    attr.Set // DEFAULT_<ATTRIBUTE> lines, falling back to the table's defaults
}

// ConfigFromEnv builds a Config from the KEY=value lines of config/defaults.env.
func ConfigFromEnv(env map[string]string) (Config, error) {
	var errs []error
	c := Config{PublishAddr: env["PUBLISH_ADDR"], Defaults: attr.Set{}}
	for _, f := range strings.FieldsFunc(env["LLM_PORTS"], func(c rune) bool { return c == ',' || c == ' ' }) {
		p, err := strconv.Atoi(f)
		if err != nil || p < 1 || p > 65535 {
			errs = append(errs, fmt.Errorf("LLM_PORTS: %q is not a port", f))
			continue
		}
		c.LLMPorts = append(c.LLMPorts, p)
	}
	if c.PublishAddr == "" {
		c.PublishAddr = "auto"
	}
	if c.PublishAddr != "auto" {
		if _, err := netip.ParseAddr(c.PublishAddr); err != nil {
			errs = append(errs, fmt.Errorf("PUBLISH_ADDR: %q is not an IP address or auto", c.PublishAddr))
		}
	}
	lo, hi, ok := strings.Cut(env["PORT_RANGE"], "-")
	c.PortMin, _ = strconv.Atoi(lo)
	c.PortMax, _ = strconv.Atoi(hi)
	if !ok || c.PortMin < 1024 || c.PortMax > 65535 || c.PortMin > c.PortMax {
		errs = append(errs, fmt.Errorf("PORT_RANGE: %q is not a range like 18000-18099", env["PORT_RANGE"]))
	}
	mem, _ := attr.Lookup("memory")
	var err error
	if c.TopMemory, err = attr.Normalize(mem, env["TOP_MEMORY"]); err != nil {
		errs = append(errs, fmt.Errorf("TOP_MEMORY: %w", err))
	}
	if c.TopPids, err = strconv.Atoi(env["TOP_PIDS"]); err != nil || c.TopPids < 1 {
		errs = append(errs, fmt.Errorf("TOP_PIDS: %q is not a number", env["TOP_PIDS"]))
	}
	for _, r := range attr.Table {
		v, set := env["DEFAULT_"+attr.EnvKey(r.Key)]
		if !set {
			v = r.Default
		}
		n, err := attr.Normalize(r, v)
		if err != nil {
			errs = append(errs, fmt.Errorf("DEFAULT_%s: %w", attr.EnvKey(r.Key), err))
		}
		c.Defaults[r.Key] = n
	}
	return c, errors.Join(errs...)
}

// ForOwner validates the owner's request (flags or wizard) and fills in defaults.
// The owner may set every attribute; values are only capped by the host's top limits.
func ForOwner(req map[string]string, cfg Config) (attr.Set, error) {
	var errs []error
	out := attr.Set{}
	for _, r := range attr.Table {
		v, set := req[r.Key]
		if !set {
			out[r.Key] = cfg.Defaults[r.Key]
			continue
		}
		n, err := attr.Normalize(r, v)
		if err != nil {
			errs = append(errs, err)
			continue
		}
		out[r.Key] = n
	}
	errs = append(errs, unknownKeys(req)...)
	if len(errs) == 0 {
		mem, _ := attr.Lookup("memory")
		if attr.Compare(mem, out["memory"], cfg.TopMemory) > 0 {
			errs = append(errs, fmt.Errorf("memory: %s is more than all sessions together may use (TOP_MEMORY=%s)",
				out["memory"], cfg.TopMemory))
		}
		if out.Int("pids") > cfg.TopPids {
			errs = append(errs, fmt.Errorf("pids: %s is more than TOP_PIDS=%d", out["pids"], cfg.TopPids))
		}
		errs = append(errs, crossChecks(req, out)...)
	}
	return out, errors.Join(errs...)
}

// ForChild validates a request from a head session for a new child.
// children are the parent's existing child records; live says which of them hold a
// slot: their unit is running or starting. A child that died or never started must
// not lock the head out (issue #8), so only live children count against the limit.
func ForChild(req map[string]string, parent attr.Session, children []attr.Session, live map[string]bool, cfg Config) (attr.Set, error) {
	if !parent.IsHead() {
		return nil, fmt.Errorf("session %s may not start sessions (spawn=0)", parent.ID)
	}
	var slots int
	for _, c := range children {
		if live[c.ID] {
			slots++
		}
	}
	if slots >= parent.Attrs.Int("children") {
		return nil, fmt.Errorf("session %s already has %d live children, its limit (children=%s)",
			parent.ID, slots, parent.Attrs["children"])
	}
	var errs []error
	out := attr.Set{}
	for _, r := range attr.Table {
		pv := parent.Attrs[r.Key]
		v, set := req[r.Key]
		if !set {
			out[r.Key] = childDefault(r, pv, parent, cfg)
			continue
		}
		if r.Class == attr.Fixed {
			errs = append(errs, fmt.Errorf("%s: only the owner can set this", r.Key))
			continue
		}
		n, err := attr.Normalize(r, v)
		if err != nil {
			errs = append(errs, err)
			continue
		}
		switch r.Class {
		case attr.Narrow, attr.Pool:
			c := attr.Compare(r, n, pv)
			if c > 0 || (r.Strict && c >= 0 && n != "0") {
				errs = append(errs, fmt.Errorf("%s: %s is more than the parent's %s", r.Key, n, pv))
				continue
			}
			if r.BrokerMax != "" && attr.Compare(r, n, r.BrokerMax) > 0 {
				errs = append(errs, fmt.Errorf("%s: children get at most %s", r.Key, r.BrokerMax))
				continue
			}
		}
		out[r.Key] = n
	}
	errs = append(errs, unknownKeys(req)...)
	if len(errs) == 0 {
		errs = append(errs, crossChecks(req, out)...)
	}
	return out, errors.Join(errs...)
}

// childDefault is what a child gets for an attribute its request leaves out.
func childDefault(r attr.Row, parentValue string, parent attr.Session, cfg Config) string {
	switch r.Key {
	case "device":
		if parent.Attrs.Bool("device-inherit") {
			return parentValue
		}
		return ""
	case "spawn":
		return "0"
	}
	switch r.Class {
	case attr.Fixed:
		return r.Default
	case attr.Narrow:
		if r.BrokerMax != "" && attr.Compare(r, parentValue, r.BrokerMax) > 0 {
			return r.BrokerMax
		}
		return parentValue
	case attr.Pool:
		if attr.Compare(r, cfg.Defaults[r.Key], parentValue) < 0 {
			return cfg.Defaults[r.Key]
		}
		return parentValue
	}
	// Free: same as the parent (same OS, same model), except survive.
	if r.Key == "survive" {
		return cfg.Defaults[r.Key]
	}
	return parentValue
}

// crossChecks covers rules that involve more than one attribute.
func crossChecks(req map[string]string, out attr.Set) []error {
	var errs []error
	if out["network"] == "none" && out["ports"] != "" {
		if _, asked := req["ports"]; asked {
			errs = append(errs, fmt.Errorf("ports: a session with network=none can't publish ports, not even its web UI"))
		}
		out["ports"] = ""
	}
	return errs
}

func unknownKeys(req map[string]string) []error {
	var errs []error
	for k := range req {
		if _, ok := attr.Lookup(k); !ok {
			errs = append(errs, fmt.Errorf("unknown attribute %q", k))
		}
	}
	return errs
}

// PublishedPorts are the ports inside a session that get a host port: the web UI first, then
// the extra ports. A session without network publishes nothing.
func PublishedPorts(s attr.Set) []string {
	if s["network"] == "none" {
		return nil
	}
	web := strconv.Itoa(attr.WebPort)
	out := []string{web}
	for _, p := range s.List("ports") {
		if p != web {
			out = append(out, p)
		}
	}
	return out
}

// AllocatePorts gives each inner port a free host port from the range.
func AllocatePorts(inner []string, used map[int]bool, cfg Config) ([]attr.Published, error) {
	var out []attr.Published
	next := cfg.PortMin
	for _, s := range inner {
		p, _ := strconv.Atoi(s)
		for next <= cfg.PortMax && used[next] {
			next++
		}
		if next > cfg.PortMax {
			return nil, fmt.Errorf("no free port left in PORT_RANGE %d-%d", cfg.PortMin, cfg.PortMax)
		}
		out = append(out, attr.Published{Inner: p, Outer: next})
		next++
	}
	return out, nil
}

// ChildSlice is the slice of a new session: nested in the parent's, or directly below rawrr.slice.
func ChildSlice(id string, parent *attr.Session) string {
	if parent == nil {
		return "rawrr-" + id + ".slice"
	}
	return strings.TrimSuffix(parent.Slice, ".slice") + "-" + id + ".slice"
}
