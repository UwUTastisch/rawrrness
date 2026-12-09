package policy

import (
	"strings"
	"testing"

	"rawrrness/internal/attr"
)

func testConfig(t *testing.T) Config {
	t.Helper()
	cfg, err := ConfigFromEnv(map[string]string{
		"LLM_PORTS": "8080 9000", "PUBLISH_ADDR": "auto", "PORT_RANGE": "18000-18002",
		"TOP_MEMORY": "6G", "TOP_PIDS": "8192", "DEFAULT_MEMORY": "1G",
	})
	if err != nil {
		t.Fatal(err)
	}
	return cfg
}

func TestConfigFromEnvLLMPorts(t *testing.T) {
	for _, in := range []string{"7000 9000", "7000,9000", "7000, 9000"} {
		cfg, err := ConfigFromEnv(map[string]string{"LLM_PORTS": in, "PORT_RANGE": "18000-18099",
			"TOP_MEMORY": "6G", "TOP_PIDS": "1"})
		if err != nil || len(cfg.LLMPorts) != 2 || cfg.LLMPorts[0] != 7000 || cfg.LLMPorts[1] != 9000 {
			t.Errorf("LLM_PORTS=%q: got %v, %v", in, cfg.LLMPorts, err)
		}
	}
}

func TestConfigFromEnvRejects(t *testing.T) {
	tests := []map[string]string{
		{"LLM_PORTS": "80x", "PORT_RANGE": "18000-18099", "TOP_MEMORY": "6G", "TOP_PIDS": "1"},
		{"PUBLISH_ADDR": "my-host", "PORT_RANGE": "18000-18099", "TOP_MEMORY": "6G", "TOP_PIDS": "1"},
		{"PORT_RANGE": "18099-18000", "TOP_MEMORY": "6G", "TOP_PIDS": "1"},
		{"PORT_RANGE": "18000-18099", "TOP_MEMORY": "lots", "TOP_PIDS": "1"},
		{"PORT_RANGE": "18000-18099", "TOP_MEMORY": "6G", "TOP_PIDS": "1", "DEFAULT_OS": "debian"},
	}
	for _, env := range tests {
		if _, err := ConfigFromEnv(env); err == nil {
			t.Errorf("ConfigFromEnv(%v): expected an error", env)
		}
	}
}

func TestForOwner(t *testing.T) {
	cfg := testConfig(t)
	tests := []struct {
		name    string
		req     map[string]string
		check   func(attr.Set) bool
		wantErr string
	}{
		{"defaults", map[string]string{},
			func(s attr.Set) bool { return s["memory"] == "1G" && s["network"] == "llm" && s["ports"] == "" }, ""},
		{"head", map[string]string{"spawn": "2", "memory": "4G"},
			func(s attr.Set) bool { return s.Int("spawn") == 2 && s["memory"] == "4G" }, ""},
		{"device is fine for the owner", map[string]string{"device": "/dev/ttyACM0"},
			func(s attr.Set) bool { return s["device"] == "/dev/ttyACM0" }, ""},
		{"network none drops the default ports", map[string]string{"network": "none", "ports": ""},
			func(s attr.Set) bool { return s["ports"] == "" }, ""},
		{"network none with ports", map[string]string{"network": "none", "ports": "4096"}, nil, "can't publish"},
		{"above the top cap", map[string]string{"memory": "8G"}, nil, "TOP_MEMORY"},
		{"bad value", map[string]string{"os": "debian"}, nil, "not one of"},
		{"unknown key", map[string]string{"colour": "red"}, nil, "unknown attribute"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := ForOwner(tt.req, cfg)
			checkResult(t, got, err, tt.check, tt.wantErr)
		})
	}
}

func TestForChild(t *testing.T) {
	cfg := testConfig(t)
	parent := attr.Session{ID: "head", Project: "p", Slice: "rawrr-head.slice", Attrs: attr.Set{}}
	parent.Attrs, _ = ForOwner(map[string]string{
		"spawn": "2", "children": "2", "memory": "4G", "os": "arch", "network": "llm",
		"device": "/dev/ttyACM0", "model": "llm-8080/qwen",
	}, cfg)
	inherit := parent
	inherit.Attrs = parent.Attrs.Clone()
	inherit.Attrs["device-inherit"] = "yes"
	notHead := parent
	notHead.Attrs = parent.Attrs.Clone()
	notHead.Attrs["spawn"] = "0"

	tests := []struct {
		name     string
		req      map[string]string
		parent   attr.Session
		children []attr.Session
		live     map[string]bool
		check    func(attr.Set) bool
		wantErr  string
	}{
		{"defaults come from the parent", map[string]string{}, parent, nil, nil,
			func(s attr.Set) bool {
				return s["os"] == "arch" && s["model"] == "llm-8080/qwen" && s["memory"] == "1G" &&
					s["repo"] == "ro" && s["spawn"] == "0" && s["device"] == "" && s["survive"] == "no"
			}, ""},
		{"same memory as the pool is fine (overcommit)", map[string]string{"memory": "4G"}, parent, nil, nil,
			func(s attr.Set) bool { return s["memory"] == "4G" }, ""},
		{"more memory than the pool", map[string]string{"memory": "5G"}, parent, nil, nil, nil, "more than the parent"},
		{"wider network", map[string]string{"network": "open"}, parent, nil, nil, nil, "more than the parent"},
		{"narrower network", map[string]string{"network": "none"}, parent, nil, nil,
			func(s attr.Set) bool { return s["network"] == "none" && s["ports"] == "" }, ""},
		{"repo rw is owner-only", map[string]string{"repo": "rw"}, parent, nil, nil, nil, "at most ro"},
		{"spawn one level less", map[string]string{"spawn": "1"}, parent, nil, nil,
			func(s attr.Set) bool { return s["spawn"] == "1" }, ""},
		{"spawn the same depth", map[string]string{"spawn": "2"}, parent, nil, nil, nil, "more than the parent"},
		{"device is fixed", map[string]string{"device": "/dev/ttyACM0"}, parent, nil, nil, nil, "only the owner"},
		{"device inherited on opt-in", map[string]string{}, inherit, nil, nil,
			func(s attr.Set) bool { return s["device"] == "/dev/ttyACM0" }, ""},
		{"survive is free", map[string]string{"survive": "yes"}, parent, nil, nil,
			func(s attr.Set) bool { return s.Bool("survive") }, ""},
		{"too many live children", map[string]string{}, parent,
			[]attr.Session{{ID: "a"}, {ID: "b"}}, map[string]bool{"a": true, "b": true}, nil, "limit"},
		{"a dead child does not hold a slot", map[string]string{}, parent,
			[]attr.Session{{ID: "a"}, {ID: "b"}}, map[string]bool{"a": true},
			func(s attr.Set) bool { return true }, ""},
		{"children that never ran do not hold slots", map[string]string{}, parent,
			[]attr.Session{{ID: "a"}, {ID: "b"}}, map[string]bool{},
			func(s attr.Set) bool { return true }, ""},
		{"parent may not spawn", map[string]string{}, notHead, nil, nil, nil, "may not start"},
		{"unknown key", map[string]string{"privileged": "yes"}, parent, nil, nil, nil, "unknown attribute"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := ForChild(tt.req, tt.parent, tt.children, tt.live, cfg)
			checkResult(t, got, err, tt.check, tt.wantErr)
		})
	}
}

func checkResult(t *testing.T, got attr.Set, err error, check func(attr.Set) bool, wantErr string) {
	t.Helper()
	if wantErr != "" {
		if err == nil || !strings.Contains(err.Error(), wantErr) {
			t.Fatalf("error = %v; want one containing %q", err, wantErr)
		}
		return
	}
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if !check(got) {
		t.Errorf("unexpected result: %v", got)
	}
}

func TestAllocatePorts(t *testing.T) {
	cfg := testConfig(t) // range 18000-18002
	got, err := AllocatePorts([]string{"4096", "3000"}, map[int]bool{18000: true}, cfg)
	if err != nil {
		t.Fatal(err)
	}
	want := []attr.Published{{Inner: 4096, Outer: 18001}, {Inner: 3000, Outer: 18002}}
	if len(got) != 2 || got[0] != want[0] || got[1] != want[1] {
		t.Errorf("got %v, want %v", got, want)
	}
	if _, err := AllocatePorts([]string{"1", "2"}, map[int]bool{18000: true, 18001: true}, cfg); err == nil {
		t.Error("expected an error when the range is full")
	}
}

func TestPublishedPorts(t *testing.T) {
	tests := []struct {
		network, ports string
		want           string
	}{
		{"llm", "", "4096"},
		{"open", "3000 4096", "4096 3000"},
		{"none", "", ""},
	}
	for _, tt := range tests {
		got := strings.Join(PublishedPorts(attr.Set{"network": tt.network, "ports": tt.ports}), " ")
		if got != tt.want {
			t.Errorf("PublishedPorts(%s, %q) = %q; want %q", tt.network, tt.ports, got, tt.want)
		}
	}
}

func TestChildSlice(t *testing.T) {
	head := attr.Session{Slice: "rawrr-head.slice"}
	if got := ChildSlice("head", nil); got != "rawrr-head.slice" {
		t.Errorf("top-level: %s", got)
	}
	if got := ChildSlice("kid", &head); got != "rawrr-head-kid.slice" {
		t.Errorf("child: %s", got)
	}
}
