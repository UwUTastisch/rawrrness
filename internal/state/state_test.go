package state

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"rawrrness/internal/attr"
)

func TestCertificate(t *testing.T) {
	cert, key, err := NewCertificate("192.0.2.10")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(cert, "BEGIN CERTIFICATE") || !strings.Contains(key, "PRIVATE KEY") {
		t.Fatal("PEM blocks missing")
	}
	fp, err := Fingerprint(cert)
	if err != nil || len(fp) != 95 {
		t.Errorf("fingerprint %q, %v", fp, err)
	}
}

func TestPassword(t *testing.T) {
	a, _ := Password()
	b, _ := Password()
	if len(a) != 24 || a == b {
		t.Errorf("passwords %q %q", a, b)
	}
}

func TestSessionsRoundTrip(t *testing.T) {
	root := t.TempDir()
	st := Store{Root: root}
	st.Paths.Data = filepath.Join(root, "data")
	s := attr.Session{ID: "head", Project: "demo", Slice: "rawrr-head.slice", Attrs: attr.Set{},
		Published: []attr.Published{{Inner: 4096, Outer: 18000}}}
	for _, r := range attr.Table {
		s.Attrs[r.Key] = r.Default
	}
	dir := st.Paths.SessionDir("head")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "session.env"), []byte(s.Format()), 0o600); err != nil {
		t.Fatal(err)
	}
	all, err := st.Sessions()
	if err != nil || len(all) != 1 || all[0].ID != "head" || all[0].Published[0].Outer != 18000 {
		t.Fatalf("Sessions() = %v, %v", all, err)
	}
	if used := UsedPorts(all); !used[18000] {
		t.Error("port 18000 not marked as used")
	}
	if _, err := st.Session("../etc"); err == nil {
		t.Error("an invalid id was accepted")
	}
}

func TestLock(t *testing.T) {
	st := Store{}
	st.Paths.Data = t.TempDir()
	unlock, err := st.Lock()
	if err != nil {
		t.Fatal(err)
	}
	unlock()
}

func TestModels(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/models" {
			http.NotFound(w, r)
			return
		}
		w.Write([]byte(`{"data":[{"id":"Qwen3 Coder"},{"id":"gemma"}]}`))
	}))
	defer srv.Close()
	port, _ := strconv.Atoi(srv.URL[strings.LastIndex(srv.URL, ":")+1:])
	got, errs := Models([]int{port, 1}) // port 1: nothing listens
	if len(got) != 2 || got[0].Ref != fmt.Sprintf("llm-%d/gemma", port) || got[1].ID != "Qwen3 Coder" {
		t.Errorf("models = %+v", got)
	}
	if len(errs) != 1 || !strings.Contains(errs[0].Error(), "port 1") {
		t.Errorf("errors = %v", errs)
	}
}
