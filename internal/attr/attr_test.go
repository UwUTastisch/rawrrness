package attr

import (
	"reflect"
	"testing"
)

func TestNormalize(t *testing.T) {
	tests := []struct {
		key, in, want string
		wantErr       bool
	}{
		{"os", "arch", "arch", false},
		{"os", "debian", "", true},
		{"memory", "2g", "2G", false},
		{"memory", "1536M", "1536M", false},
		{"memory", "1024M", "1G", false},
		{"memory", "10M", "", true},
		{"memory", "lots", "", true},
		{"cpu", "150%", "150", false},
		{"cpu", "-1", "", true},
		{"ports", "4096, 3000 4096", "4096 3000", false},
		{"ports", "", "", false},
		{"ports", "70000", "", true},
		{"device", "/dev/ttyACM0", "/dev/ttyACM0", false},
		{"device", "/etc/passwd", "", true},
		{"device", "/dev/../etc/passwd", "", true},
		{"survive", "Y", "yes", false},
		{"survive", "maybe", "", true},
		{"exit-after-task", "1", "yes", false},
		{"exit-after-task", "sometimes", "", true},
		{"model", "llm-8080/qwen3", "llm-8080/qwen3", false},
		{"model", "a\nb", "", true},
		{"model", "x%i", "", true},
		{"model", `say "hi"`, "", true},
	}
	for _, tt := range tests {
		row, ok := Lookup(tt.key)
		if !ok {
			t.Fatalf("no row %q", tt.key)
		}
		got, err := Normalize(row, tt.in)
		if (err != nil) != tt.wantErr || got != tt.want {
			t.Errorf("Normalize(%s, %q) = %q, %v; want %q, error %v", tt.key, tt.in, got, err, tt.want, tt.wantErr)
		}
	}
}

func TestCompare(t *testing.T) {
	tests := []struct {
		key, a, b string
		want      int // sign only
	}{
		{"network", "none", "llm", -1},
		{"network", "open", "llm", 1},
		{"memory", "1G", "1024M", 0},
		{"memory", "512M", "1G", -1},
		{"cpu", "300", "200", 1},
		{"ports", "1 2", "3", 1},
		{"repo", "ro", "rw", -1},
	}
	for _, tt := range tests {
		row, _ := Lookup(tt.key)
		got := Compare(row, tt.a, tt.b)
		if sign(got) != tt.want {
			t.Errorf("Compare(%s, %q, %q) = %d; want sign %d", tt.key, tt.a, tt.b, got, tt.want)
		}
	}
}

func sign(n int) int {
	switch {
	case n < 0:
		return -1
	case n > 0:
		return 1
	}
	return 0
}

func TestDefaultsAreValid(t *testing.T) {
	for _, r := range Table {
		got, err := Normalize(r, r.Default)
		if err != nil || got != r.Default {
			t.Errorf("default of %s: %q normalizes to %q, %v", r.Key, r.Default, got, err)
		}
		if r.BrokerMax != "" {
			if _, err := Normalize(r, r.BrokerMax); err != nil {
				t.Errorf("BrokerMax of %s: %v", r.Key, err)
			}
		}
		if r.ChildDefault != "" {
			if _, err := Normalize(r, r.ChildDefault); err != nil {
				t.Errorf("ChildDefault of %s: %v", r.Key, err)
			}
		}
	}
}

func TestEnvRoundTrip(t *testing.T) {
	in := map[string]string{"ID": "a1", "NOTE": `say "hi" \ there`, "PORTS": "4096 3000", "EMPTY": ""}
	got, err := ParseEnv("# comment\n\n" + FormatEnv(in))
	if err != nil {
		t.Fatal(err)
	}
	if !reflect.DeepEqual(got, in) {
		t.Errorf("round trip: got %v, want %v", got, in)
	}
}

func TestParseEnvRejects(t *testing.T) {
	for _, in := range []string{"lower=1", "NOEQUALS", `A="unterminated\"`} {
		if _, err := ParseEnv(in); err == nil {
			t.Errorf("ParseEnv(%q): expected an error", in)
		}
	}
}

func TestParseEnvPlainValues(t *testing.T) {
	got, err := ParseEnv("LLM_PORTS=8080 9000\nPUBLISH_ADDR=auto\n")
	if err != nil {
		t.Fatal(err)
	}
	if got["LLM_PORTS"] != "8080 9000" || got["PUBLISH_ADDR"] != "auto" {
		t.Errorf("got %v", got)
	}
}

func TestModelKey(t *testing.T) {
	// Same results as the jq expression in images/common/discover-models.sh.
	tests := map[string]string{
		"Qwen3 Coder 30B":                 "qwen3-coder-30b",
		"unsloth/GLM-4.5-Air-GGUF:Q4_K_M": "unsloth-glm-4.5-air-gguf-q4_k_m",
		"--weird--":                       "weird",
		"model.gguf":                      "model.gguf",
		"K":                               "", // Kelvin sign: not ASCII, so not lowercased
	}
	for in, want := range tests {
		if got := ModelKey(in); got != want {
			t.Errorf("ModelKey(%q) = %q; want %q", in, got, want)
		}
	}
	if got := ModelRef(7000, "Qwen3 Coder"); got != "llm-7000/qwen3-coder" {
		t.Errorf("ModelRef = %q", got)
	}
}
