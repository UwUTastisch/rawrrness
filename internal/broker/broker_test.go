package broker

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestParse(t *testing.T) {
	tests := []struct {
		in        string
		wantName  string
		wantAttrs map[string]string
		wantErr   string
	}{
		{`{"name":"tests","memory":"1G","pids":512,"survive":true,"ports":[4096,3000],"task":"Do it."}`,
			"tests", map[string]string{"memory": "1G", "pids": "512", "survive": "yes", "ports": "4096 3000"}, ""},
		{`{"memory":"1G"}`, "", nil, "name"},
		{`[1,2]`, "", nil, "JSON object"},
		{`{"name":"x","ports":[[1]]}`, "", nil, "simple values"},
		{`{"name":"x","env":{"A":"b"}}`, "", nil, "unsupported"},
	}
	for _, tt := range tests {
		name, _, attrs, err := Parse([]byte(tt.in))
		if tt.wantErr != "" {
			if err == nil || !strings.Contains(err.Error(), tt.wantErr) {
				t.Errorf("Parse(%s) error = %v; want %q", tt.in, err, tt.wantErr)
			}
			continue
		}
		if err != nil || name != tt.wantName || len(attrs) != len(tt.wantAttrs) {
			t.Errorf("Parse(%s) = %q, %v, %v", tt.in, name, attrs, err)
		}
		for k, v := range tt.wantAttrs {
			if attrs[k] != v {
				t.Errorf("Parse(%s): %s = %q; want %q", tt.in, k, attrs[k], v)
			}
		}
	}
}

func setup(t *testing.T) string {
	t.Helper()
	sock := t.TempDir()
	for _, d := range []string{"requests", "responses"} {
		if err := os.Mkdir(filepath.Join(sock, d), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	return sock
}

func readResponse(t *testing.T, sock, name string) Response {
	t.Helper()
	b, err := os.ReadFile(filepath.Join(sock, "responses", name))
	if err != nil {
		t.Fatal(err)
	}
	var r Response
	if err := json.Unmarshal(b, &r); err != nil {
		t.Fatal(err)
	}
	return r
}

func TestServe(t *testing.T) {
	sock := setup(t)
	outside := t.TempDir()
	secret := filepath.Join(outside, "secret")
	os.WriteFile(secret, []byte(`{"name":"stolen"}`), 0o600)
	write := func(name, data string) {
		if err := os.WriteFile(filepath.Join(sock, "requests", name), []byte(data), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	write("ok.json", `{"name":"kid","memory":"1G"}`)
	write("bad.json", `not json`)
	write("big.json", `{"name":"x","task":"`+strings.Repeat("a", MaxRequest)+`"}`)
	write("reap-kid", "") // a reap request: the file name is the request, content ignored
	os.Symlink(secret, filepath.Join(sock, "requests", "link.json"))
	os.Mkdir(filepath.Join(sock, "requests", "dir"), 0o700)
	write("dir/inner", "x")

	var handled []string
	err := Serve(sock, func(r Request) Response {
		handled = append(handled, r.Name)
		return Response{OK: true, ID: r.Name}
	})
	if err != nil {
		t.Fatal(err)
	}
	if len(handled) != 2 || handled[0] != "kid" || handled[1] != "kid" {
		t.Errorf("handled %v; want kid (create) and kid (reap)", handled)
	}
	if r := readResponse(t, sock, "ok.json"); !r.OK || r.ID != "kid" {
		t.Errorf("ok.json: %+v", r)
	}
	if r := readResponse(t, sock, "reap-kid.json"); !r.OK || r.ID != "kid" {
		t.Errorf("reap-kid: %+v", r)
	}
	for name, want := range map[string]string{"bad.json": "JSON", "big.json": "larger", "link.json": "link"} {
		if r := readResponse(t, sock, name); r.OK || !strings.Contains(r.Error, want) {
			t.Errorf("%s: %+v; want an error containing %q", name, r, want)
		}
	}
	if entries, _ := os.ReadDir(filepath.Join(sock, "requests")); len(entries) != 0 {
		t.Errorf("requests/ not empty: %v", entries)
	}
	if b, _ := os.ReadFile(secret); string(b) != `{"name":"stolen"}` {
		t.Error("the link target was changed")
	}
}

func TestResponsesDirSwappedForALink(t *testing.T) {
	sock := setup(t)
	outside := t.TempDir()
	os.Remove(filepath.Join(sock, "responses"))
	os.Symlink(outside, filepath.Join(sock, "responses"))
	os.WriteFile(filepath.Join(sock, "requests", "r.json"), []byte(`{"name":"kid"}`), 0o600)
	Serve(sock, func(r Request) Response { return Response{OK: true} })
	if entries, _ := os.ReadDir(outside); len(entries) != 0 {
		t.Errorf("a response was written outside the session folder: %v", entries)
	}
}
