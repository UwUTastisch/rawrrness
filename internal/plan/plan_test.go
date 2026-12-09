package plan

import (
	"flag"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"rawrrness/internal/attr"
	"rawrrness/internal/policy"
)

var update = flag.Bool("update", false, "rewrite the golden files in testdata/")

var paths = Paths{
	Data:      "/data/rawrrness/data",
	Skills:    "/data/rawrrness/skills",
	Bin:       "/data/rawrrness/bin/rawrr",
	UserUnits: "/home/rawrr/.config/systemd/user",
	Quadlet:   "/home/rawrr/.config/containers/systemd",
}

func testConfig(t *testing.T) policy.Config {
	t.Helper()
	cfg, err := policy.ConfigFromEnv(map[string]string{
		"LLM_PORTS": "8080 9000", "PORT_RANGE": "18000-18099", "TOP_MEMORY": "6G", "TOP_PIDS": "8192",
	})
	if err != nil {
		t.Fatal(err)
	}
	return cfg
}

func session(t *testing.T, cfg policy.Config, id string, parent *attr.Session, req map[string]string) attr.Session {
	t.Helper()
	var set attr.Set
	var err error
	if parent == nil {
		set, err = policy.ForOwner(req, cfg)
	} else {
		set, err = policy.ForChild(req, *parent, 0, cfg)
	}
	if err != nil {
		t.Fatal(err)
	}
	s := attr.Session{ID: id, Project: "demo", Slice: policy.ChildSlice(id, parent), Created: "2026-01-01T00:00:00Z",
		Attrs: set}
	if parent != nil {
		s.Parent = parent.ID
	}
	s.Published, err = policy.AllocatePorts(policy.PublishedPorts(set), map[int]bool{}, cfg)
	if len(s.Published) > 0 {
		s.Addr = "192.0.2.10"
	}
	if err != nil {
		t.Fatal(err)
	}
	return s
}

// golden compares got with testdata/<name>.golden, or rewrites it with -update.
func golden(t *testing.T, name, got string) {
	t.Helper()
	path := filepath.Join("testdata", name+".golden")
	if *update {
		if err := os.MkdirAll("testdata", 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(got), 0o644); err != nil {
			t.Fatal(err)
		}
		return
	}
	want, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("%v (run go test ./internal/plan -update to create it)", err)
	}
	if string(want) != got {
		t.Errorf("%s differs from the golden file; review with -update and git diff\n--- got ---\n%s", name, got)
	}
}

func dump(steps []Step) string {
	var b strings.Builder
	for _, s := range steps {
		b.WriteString(s.String() + "\n")
	}
	for _, s := range steps {
		if s.Op == Write && strings.HasSuffix(s.Path, "secret.env") {
			continue
		}
		if s.Op == Write {
			b.WriteString("\n===== " + s.Path + "\n" + s.Data)
		}
	}
	return b.String()
}

func TestNewGolden(t *testing.T) {
	cfg := testConfig(t)
	head := session(t, cfg, "head", nil, map[string]string{"spawn": "1", "memory": "4G", "os": "arch",
		"device": "/dev/ttyACM0", "device-inherit": "yes"})
	child := session(t, cfg, "tests", &head, map[string]string{"memory": "1G"})
	open := session(t, cfg, "web", nil, map[string]string{"network": "open", "ports": "4096 3000", "repo": "none"})
	offline := session(t, cfg, "quiet", nil, map[string]string{"network": "none"})
	imp := session(t, cfg, "imp", nil, map[string]string{})

	tests := []struct {
		name string
		in   NewInput
	}{
		{"new-head", NewInput{Paths: paths, Config: cfg, Session: head,
			Password: "pw", AgentsMD: "# agents\n", Start: true}},
		{"new-child", NewInput{Paths: paths, Config: cfg, Session: child, Parent: &head,
			Password: "pw", AgentsMD: "# agents\n", Task: "Write the tests.\n", ProjectExists: true, Start: true}},
		{"new-open", NewInput{Paths: paths, Config: cfg, Session: open,
			Password: "pw", ProjectExists: true}},
		{"new-offline", NewInput{Paths: paths, Config: cfg, Session: offline,
			Password: "pw", ProjectExists: true}},
		{"new-import", NewInput{Paths: paths, Config: cfg, Session: imp,
			Password: "pw", AgentsMD: "# agents\n", Import: "/src/repo.git"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) { golden(t, tt.name, dump(New(tt.in))) })
	}
}

func TestRemoveAndSetupGolden(t *testing.T) {
	cfg := testConfig(t)
	head := session(t, cfg, "head", nil, map[string]string{"spawn": "1"})
	golden(t, "remove-head", dump(Remove(RemoveInput{Paths: paths, Session: head, Stamp: "20260101-000000"})))
	golden(t, "setup", dump(Setup(SetupInput{Paths: paths, Config: cfg, TLSCert: "CERT\n", TLSKey: "KEY\n"})))
}

func TestSharedDirIsInsideTheParents(t *testing.T) {
	cfg := testConfig(t)
	head := session(t, cfg, "head", nil, map[string]string{"spawn": "2"})
	kid := session(t, cfg, "kid", &head, map[string]string{"spawn": "1"})
	grandkid := session(t, cfg, "gk", &kid, map[string]string{})
	parent := paths.SharedDir(kid)
	got := paths.SharedDir(grandkid)
	if filepath.Dir(got) != parent {
		t.Errorf("SharedDir(grandkid) = %s; want a direct subfolder of %s", got, parent)
	}
}

func TestEveryVolumeIsUnderDataOrSkills(t *testing.T) {
	cfg := testConfig(t)
	s := session(t, cfg, "head", nil, map[string]string{"repo": "rw"})
	for _, v := range Volumes(paths, s) {
		if !strings.HasPrefix(v.Src, paths.Data+"/") && v.Src != paths.Skills {
			t.Errorf("volume %s is outside data/ and skills/", v)
		}
	}
}
