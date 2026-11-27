package apply

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"rawrrness/internal/plan"
)

func TestApplyFolderAndFileSteps(t *testing.T) {
	root := t.TempDir()
	r := Runner{Roots: []string{root}}
	steps := []plan.Step{
		{Op: plan.MkDir, Path: filepath.Join(root, "a"), Mode: 0o700},
		{Op: plan.MkDir, Path: filepath.Join(root, "a"), Mode: 0o700}, // exists: fine
		{Op: plan.MkDirNew, Path: filepath.Join(root, "a", "b"), Mode: 0o700},
		{Op: plan.Write, Path: filepath.Join(root, "a", "f"), Mode: 0o600, Data: "one"},
		{Op: plan.Write, Path: filepath.Join(root, "a", "f"), Mode: 0o600, Data: "two"},
		{Op: plan.Symlink, Path: filepath.Join(root, "l"), Target: filepath.Join(root, "a")},
		{Op: plan.Symlink, Path: filepath.Join(root, "l"), Target: filepath.Join(root, "a")}, // same: fine
		{Op: plan.Rename, Path: filepath.Join(root, "a", "b"), Target: filepath.Join(root, "c")},
		{Op: plan.Delete, Path: filepath.Join(root, "missing")},
	}
	if err := r.Apply(steps); err != nil {
		t.Fatal(err)
	}
	got, _ := os.ReadFile(filepath.Join(root, "a", "f"))
	fi, _ := os.Stat(filepath.Join(root, "a", "f"))
	if string(got) != "two" || fi.Mode().Perm() != 0o600 {
		t.Errorf("file = %q, mode %o", got, fi.Mode().Perm())
	}
	if _, err := os.Stat(filepath.Join(root, "c")); err != nil {
		t.Errorf("rename: %v", err)
	}
}

func TestApplyRefuses(t *testing.T) {
	root := t.TempDir()
	outside := t.TempDir()
	if err := os.Symlink(outside, filepath.Join(root, "planted")); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(root, "exists"), 0o700); err != nil {
		t.Fatal(err)
	}
	r := Runner{Roots: []string{root}}
	tests := []struct {
		name string
		step plan.Step
		want string
	}{
		{"outside the roots", plan.Step{Op: plan.Write, Path: filepath.Join(outside, "f")}, "outside"},
		{"not clean", plan.Step{Op: plan.Write, Path: root + "/x/../f"}, "clean"},
		{"through a symlink", plan.Step{Op: plan.Write, Path: filepath.Join(root, "planted", "f")}, "symlink"},
		{"mkdir through a symlink", plan.Step{Op: plan.MkDirNew, Path: filepath.Join(root, "planted", "d")}, "symlink"},
		{"new folder that exists", plan.Step{Op: plan.MkDirNew, Path: filepath.Join(root, "exists")}, "already exists"},
		{"new folder that is a symlink", plan.Step{Op: plan.MkDirNew, Path: filepath.Join(root, "planted")}, "already exists"},
		{"failing command", plan.Step{Op: plan.Run, Args: []string{"false"}}, "exit status"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			err := r.Apply([]plan.Step{tt.step})
			if err == nil || !strings.Contains(err.Error(), tt.want) {
				t.Errorf("error = %v; want one containing %q", err, tt.want)
			}
		})
	}
	if entries, _ := os.ReadDir(outside); len(entries) != 0 {
		t.Errorf("something was written outside the root: %v", entries)
	}
}

func TestCheckVolumes(t *testing.T) {
	data := t.TempDir()
	outside := t.TempDir()
	good := filepath.Join(data, "shared", "head", "kid")
	if err := os.MkdirAll(good, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(data, "shared", "head", "evil")); err != nil {
		t.Fatal(err)
	}
	if err := CheckVolumes(data, []plan.Volume{{Src: good, Dst: "/shared"}}); err != nil {
		t.Errorf("good volume refused: %v", err)
	}
	evil := []plan.Volume{{Src: filepath.Join(data, "shared", "head", "evil"), Dst: "/shared"}}
	if err := CheckVolumes(data, evil); err == nil {
		t.Error("a symlinked volume source was accepted")
	}
}
