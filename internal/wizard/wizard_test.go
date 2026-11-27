package wizard

import (
	"bufio"
	"io"
	"strings"
	"testing"

	"rawrrness/internal/attr"
)

func defaults() attr.Set {
	s := attr.Set{}
	for _, r := range attr.Table {
		s[r.Key] = r.Default
	}
	return s
}

func TestRunTakesDefaults(t *testing.T) {
	// name, project, then Enter for every question
	in := "web1\n\n" + strings.Repeat("\n", len(attr.Table))
	a, err := Run(rd(in), io.Discard, defaults(), "demo")
	if err != nil {
		t.Fatal(err)
	}
	if a.Name != "web1" || a.Project != "demo" || a.Attrs["os"] != "fedora" || a.Attrs["memory"] != "2G" {
		t.Errorf("got %+v", a)
	}
	if _, asked := a.Attrs["children"]; asked {
		t.Error("children was asked although spawn is 0")
	}
}

func TestRunRetriesAndSkips(t *testing.T) {
	// bad name, good name, project, os=debian then arch, network none (so no ports question), rest default
	in := "Bad-Name\nhead\nproj\n\ndebian\narch\nnone\n" + strings.Repeat("\n", len(attr.Table))
	var out strings.Builder
	a, err := Run(rd(in), &out, defaults(), "demo")
	if err != nil {
		t.Fatal(err)
	}
	if a.Name != "head" || a.Attrs["os"] != "arch" || a.Attrs["network"] != "none" {
		t.Errorf("got %+v", a)
	}
	if _, asked := a.Attrs["ports"]; asked {
		t.Error("ports was asked although network is none")
	}
	if !strings.Contains(out.String(), "not one of") {
		t.Errorf("no error shown for debian:\n%s", out.String())
	}
}

func TestRunStopsAtEndOfInput(t *testing.T) {
	if _, err := Run(rd("name\n"), io.Discard, defaults(), "demo"); err == nil {
		t.Error("expected an error when input ends")
	}
}

func TestConfirm(t *testing.T) {
	for in, want := range map[string]bool{"\n": true, "y\n": true, "n\n": false, "no\n": false, "": false} {
		if got := Confirm(rd(in), io.Discard, "ok?"); got != want {
			t.Errorf("Confirm(%q) = %v", in, got)
		}
	}
}

func rd(s string) *bufio.Reader { return bufio.NewReader(strings.NewReader(s)) }

