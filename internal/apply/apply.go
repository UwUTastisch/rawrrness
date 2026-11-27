// Package apply executes plans. It holds no rules: every decision was made in internal/plan.
package apply

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"rawrrness/internal/plan"
)

// Runner executes steps. Every path a step touches must lie under one of Roots, and no
// folder between the root and the path may be a symlink.
type Runner struct {
	Roots  []string
	DryRun bool
	Log    io.Writer // each step is printed here; nil: quiet
}

// Apply runs the steps in order and stops at the first failure.
func (r Runner) Apply(steps []plan.Step) error {
	for _, s := range steps {
		if r.Log != nil {
			fmt.Fprintln(r.Log, "  "+s.String())
		}
		if r.DryRun {
			continue
		}
		if err := r.step(s); err != nil {
			return fmt.Errorf("%s: %w", s, err)
		}
	}
	return nil
}

func (r Runner) step(s plan.Step) error {
	if s.Op == plan.Run {
		return Run(s.Args, s.AllowFail)
	}
	if err := r.checkPath(s.Path); err != nil {
		return err
	}
	switch s.Op {
	case plan.MkDir:
		if err := os.MkdirAll(s.Path, s.Mode); err != nil {
			return err
		}
		return mustBeDir(s.Path)
	case plan.MkDirNew:
		if err := os.Mkdir(s.Path, s.Mode); errors.Is(err, fs.ErrExist) {
			return fmt.Errorf("something already exists there; rawrr only uses folders it created")
		} else if err != nil {
			return err
		}
		return nil
	case plan.Write:
		return writeAtomic(s.Path, s.Data, s.Mode)
	case plan.Delete:
		if err := os.Remove(s.Path); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return err
		}
		return nil
	case plan.Rename:
		if err := r.checkPath(s.Target); err != nil {
			return err
		}
		return os.Rename(s.Path, s.Target)
	case plan.Symlink:
		return symlink(s.Path, s.Target)
	}
	return fmt.Errorf("unknown step")
}

// checkPath refuses paths outside the roots and symlinks below a root.
func (r Runner) checkPath(path string) error {
	if !filepath.IsAbs(path) || filepath.Clean(path) != path {
		return fmt.Errorf("not a clean absolute path")
	}
	for _, root := range r.Roots {
		if path == root {
			return nil
		}
		if strings.HasPrefix(path, root+"/") {
			return NoSymlinksBelow(root, filepath.Dir(path))
		}
	}
	return fmt.Errorf("outside the folders rawrr manages")
}

// NoSymlinksBelow checks that no existing folder from root (exclusive) down to dir
// (inclusive) is a symlink. Missing folders are fine: they are created afterwards.
func NoSymlinksBelow(root, dir string) error {
	rel, err := filepath.Rel(root, dir)
	if err != nil || rel == ".." || strings.HasPrefix(rel, "../") {
		return fmt.Errorf("%s is not inside %s", dir, root)
	}
	cur := root
	for _, part := range strings.Split(rel, "/") {
		if part == "." {
			continue
		}
		cur = filepath.Join(cur, part)
		fi, err := os.Lstat(cur)
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		if err != nil {
			return err
		}
		if fi.Mode()&fs.ModeSymlink != 0 {
			return fmt.Errorf("%s is a symlink; refusing to follow it", cur)
		}
	}
	return nil
}

func mustBeDir(path string) error {
	fi, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if !fi.IsDir() {
		return fmt.Errorf("exists but is not a folder")
	}
	return nil
}

func writeAtomic(path, data string, mode fs.FileMode) error {
	tmp, err := os.CreateTemp(filepath.Dir(path), ".rawrr-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err := tmp.WriteString(data); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Chmod(mode); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

func symlink(path, target string) error {
	fi, err := os.Lstat(path)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return os.Symlink(target, path)
	case err != nil:
		return err
	case fi.Mode()&fs.ModeSymlink == 0:
		return fmt.Errorf("exists and is not a symlink; move it away first")
	}
	if cur, _ := os.Readlink(path); cur == target {
		return nil
	}
	if err := os.Remove(path); err != nil {
		return err
	}
	return os.Symlink(target, path)
}

// Run runs a program with a fixed argument list, never through a shell.
func Run(args []string, allowFail bool) error {
	_, err := Output(args)
	if allowFail {
		return nil
	}
	return err
}

// Output runs a program and returns its standard output.
func Output(args []string) (string, error) {
	var stdout, stderr bytes.Buffer
	cmd := exec.Command(args[0], args[1:]...)
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		msg := strings.TrimSpace(stderr.String())
		if msg == "" {
			msg = strings.TrimSpace(stdout.String())
		}
		return stdout.String(), fmt.Errorf("%s: %w: %s", args[0], err, msg)
	}
	return stdout.String(), nil
}

// Interactive runs a program attached to the terminal (shell, logs).
func Interactive(args []string) error {
	cmd := exec.Command(args[0], args[1:]...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	return cmd.Run()
}

// CheckVolumes verifies the session's mount sources right before Podman starts it: each must
// be a real folder, reached without symlinks from data/. Agents can rename and create entries
// in shared folders; this stops a planted symlink from being mounted.
func CheckVolumes(data string, vols []plan.Volume) error {
	for _, v := range vols {
		if strings.HasPrefix(v.Src, data+"/") {
			if err := NoSymlinksBelow(data, v.Src); err != nil {
				return fmt.Errorf("volume %s: %w", v.Dst, err)
			}
		}
		if err := mustBeDir(v.Src); err != nil {
			return fmt.Errorf("volume %s (%s): %w", v.Dst, v.Src, err)
		}
	}
	return nil
}
