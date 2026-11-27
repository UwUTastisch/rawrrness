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
	a, err := Run(rd(in), io.Discard, defaults(), "demo", nil)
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
	a, err := Run(rd(in), &out, defaults(), "demo", nil)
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
	if _, err := Run(rd("name\n"), io.Discard, defaults(), "demo", nil); err == nil {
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

func TestModelByNumber(t *testing.T) {
	models := []string{"llm-7000/gemma", "llm-9000/qwen3"}
	// Enter for everything except the model, answered with "2".
	var in strings.Builder
	in.WriteString("m1\n\n")
	for _, r := range attr.Table {
		if r.Key == "model" {
			in.WriteString("2\n")
		} else if !skip(r.Key, map[string]string{"spawn": "0", "network": "llm"}) {
			in.WriteString("\n")
		}
	}
	var out strings.Builder
	a, err := Run(rd(in.String()), &out, defaults(), "demo", models)
	if err != nil {
		t.Fatal(err)
	}
	if a.Attrs["model"] != "llm-9000/qwen3" {
		t.Errorf("model = %q", a.Attrs["model"])
	}
	if !strings.Contains(out.String(), "2  llm-9000/qwen3") {
		t.Errorf("list not shown:\n%s", out.String())
	}
}
