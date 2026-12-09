// Package attr defines every session attribute in one table, and the KEY=value
// format sessions and config are stored in.
//
// Adding an attribute means adding a row to Table, a test case, and using it in
// internal/render. Nothing else should need to know the attribute exists.
package attr

import (
	"fmt"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

// Class says who may set an attribute and how a child relates to its parent.
type Class int

const (
	// Fixed: only the owner (you, through rawrr new) sets it. Children get the default.
	Fixed Class = iota
	// Narrow: a child gets the same as its parent or something stricter.
	Narrow
	// Pool: a child gets at most what its parent has; the kernel enforces the sum.
	Pool
	// Free: no security effect.
	Free
)

func (c Class) String() string {
	return [...]string{"fixed", "narrow", "pool", "free"}[c]
}

// Kind says how a value is written and compared.
type Kind int

const (
	Enum  Kind = iota // one of Row.Values; for Narrow, earlier values are stricter
	Size              // bytes, written as 512M, 2G
	Int               // non-negative integer
	Ports             // space-separated TCP ports, compared by count
	Paths             // space-separated absolute paths
	Bool              // yes or no
	Text              // free text without newlines
)

// Row describes one attribute.
type Row struct {
	Key     string   // as used in flags and requests: "memory"
	Class   Class    //
	Kind    Kind     //
	Values  []string // for Enum, strictest first
	Default string   // used when neither the request nor config sets it
	// BrokerMax caps what a child may get, whatever its parent has. Empty: no cap.
	BrokerMax string
	// Strict: a child must get strictly less than its parent (Int only).
	Strict bool
	// Min is the smallest allowed value (Int only).
	Min int
	// ChildDefault is what a child gets when its request leaves this attribute out,
	// whatever the class rules would say. Empty: the class rules apply. Only for
	// Free attributes: on Narrow or Pool it would silently bypass the "a child
	// never gets more than its parent" checks.
	ChildDefault string
	Help         string
}

// Table is the single list of attributes. Order is the order of the wizard and of session.env.
var Table = []Row{
	{Key: "repo", Class: Narrow, Kind: Enum, Values: []string{"none", "ro", "rw"}, Default: "rw", BrokerMax: "ro",
		Help: "access to the project's main git repo; children get at most ro"},
	{Key: "os", Class: Free, Kind: Enum, Values: []string{"arch", "ubuntu", "fedora"}, Default: "fedora",
		Help: "container image"},
	{Key: "network", Class: Narrow, Kind: Enum, Values: []string{"none", "llm", "open"}, Default: "llm",
		Help: "none: nothing; llm: model servers only; open: internet"},
	{Key: "memory", Class: Pool, Kind: Size, Default: "2G",
		Help: "memory for this session and everything it starts"},
	{Key: "cpu", Class: Pool, Kind: Int, Default: "200", Min: 10,
		Help: "CPU in percent of one core, for this session and everything it starts"},
	{Key: "pids", Class: Pool, Kind: Int, Default: "1024", Min: 64,
		Help: "processes for this session and everything it starts"},
	{Key: "ports", Class: Pool, Kind: Ports, Default: "",
		Help: "extra ports inside the session to publish with TLS (the web UI is always published)"},
	{Key: "spawn", Class: Narrow, Kind: Int, Default: "0", Strict: true,
		Help: "levels of child sessions this session may start (0 = none)"},
	{Key: "children", Class: Narrow, Kind: Int, Default: "4",
		Help: "how many direct children this session may have"},
	{Key: "device", Class: Fixed, Kind: Paths, Default: "",
		Help: "host devices passed into the session"},
	{Key: "device-inherit", Class: Fixed, Kind: Bool, Default: "no",
		Help: "children get the same devices"},
	{Key: "survive", Class: Free, Kind: Bool, Default: "no",
		Help: "keep running when the parent stops"},
	{Key: "exit-after-task", Class: Free, Kind: Bool, Default: "no", ChildDefault: "yes",
		Help: "exit once the task's answer is on disk; a child is a one-shot worker (0015), so it defaults to yes"},
	{Key: "model", Class: Free, Kind: Text, Default: "",
		Help: "default model, e.g. llm-8080/qwen3 (empty: first discovered)"},
}

// Lookup returns the row for key.
func Lookup(key string) (Row, bool) {
	for _, r := range Table {
		if r.Key == key {
			return r, true
		}
	}
	return Row{}, false
}

// Set holds attribute values by key, already normalized.
type Set map[string]string

// Clone returns a copy.
func (s Set) Clone() Set {
	c := make(Set, len(s))
	for k, v := range s {
		c[k] = v
	}
	return c
}

// Int returns an Int attribute. Values in a Set are validated, so errors can't happen.
func (s Set) Int(key string) int {
	n, _ := strconv.Atoi(s[key])
	return n
}

// Bytes returns a Size attribute in bytes.
func (s Set) Bytes(key string) int64 {
	n, _ := parseSize(s[key])
	return n
}

// Bool returns a Bool attribute.
func (s Set) Bool(key string) bool { return s[key] == "yes" }

// List returns a Ports or Paths attribute as a list.
func (s Set) List(key string) []string { return strings.Fields(s[key]) }

var (
	devicePath = regexp.MustCompile(`^/dev/[A-Za-z0-9._/-]+$`)
	// No control characters, and nothing systemd or a shell would interpret.
	textValue = regexp.MustCompile("^[^\\x00-\\x1f\"\\\\$%`]*$")
)

// Normalize validates value for row and returns its canonical form.
func Normalize(r Row, value string) (string, error) {
	value = strings.TrimSpace(value)
	switch r.Kind {
	case Enum:
		for _, v := range r.Values {
			if value == v {
				return v, nil
			}
		}
		return "", fmt.Errorf("%s: %q is not one of %s", r.Key, value, strings.Join(r.Values, ", "))
	case Size:
		n, err := parseSize(value)
		if err != nil || n < 64<<20 {
			return "", fmt.Errorf("%s: %q is not a size of at least 64M (e.g. 512M, 2G)", r.Key, value)
		}
		return formatSize(n), nil
	case Int:
		n, err := strconv.Atoi(strings.TrimSuffix(value, "%"))
		if err != nil || n < r.Min || n > 1_000_000 {
			return "", fmt.Errorf("%s: %q is not a number of at least %d", r.Key, value, r.Min)
		}
		return strconv.Itoa(n), nil
	case Ports:
		var out []string
		seen := map[int]bool{}
		for _, f := range strings.FieldsFunc(value, func(c rune) bool { return c == ',' || c == ' ' }) {
			p, err := strconv.Atoi(f)
			if err != nil || p < 1 || p > 65535 {
				return "", fmt.Errorf("%s: %q is not a port", r.Key, f)
			}
			if !seen[p] {
				seen[p] = true
				out = append(out, strconv.Itoa(p))
			}
		}
		return strings.Join(out, " "), nil
	case Paths:
		var out []string
		for _, f := range strings.FieldsFunc(value, func(c rune) bool { return c == ',' || c == ' ' }) {
			if !devicePath.MatchString(f) || strings.Contains(f, "..") {
				return "", fmt.Errorf("%s: %q is not a device path under /dev", r.Key, f)
			}
			out = append(out, f)
		}
		return strings.Join(out, " "), nil
	case Bool:
		switch strings.ToLower(value) {
		case "yes", "y", "true", "1":
			return "yes", nil
		case "no", "n", "false", "0", "":
			return "no", nil
		}
		return "", fmt.Errorf("%s: %q is not yes or no", r.Key, value)
	case Text:
		if len(value) > 200 || !textValue.MatchString(value) {
			return "", fmt.Errorf("%s: one line of at most 200 characters, without \" \\ $ %% `", r.Key)
		}
		return value, nil
	}
	return "", fmt.Errorf("%s: unknown kind", r.Key)
}

// Compare orders two normalized values of row: negative if a is stricter or smaller than b.
func Compare(r Row, a, b string) int {
	switch r.Kind {
	case Enum:
		return index(r.Values, a) - index(r.Values, b)
	case Size:
		x, _ := parseSize(a)
		y, _ := parseSize(b)
		return cmp64(x, y)
	case Int:
		x, _ := strconv.Atoi(a)
		y, _ := strconv.Atoi(b)
		return x - y
	case Ports, Paths:
		return len(strings.Fields(a)) - len(strings.Fields(b))
	}
	return strings.Compare(a, b)
}

func index(list []string, v string) int {
	for i, x := range list {
		if x == v {
			return i
		}
	}
	return -1
}

func cmp64(a, b int64) int {
	switch {
	case a < b:
		return -1
	case a > b:
		return 1
	}
	return 0
}

func parseSize(s string) (int64, error) {
	s = strings.ToUpper(strings.TrimSpace(s))
	mult := int64(1)
	switch {
	case strings.HasSuffix(s, "G"):
		mult, s = 1<<30, strings.TrimSuffix(s, "G")
	case strings.HasSuffix(s, "M"):
		mult, s = 1<<20, strings.TrimSuffix(s, "M")
	case strings.HasSuffix(s, "K"):
		mult, s = 1<<10, strings.TrimSuffix(s, "K")
	}
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n < 0 || n > 1<<20 && mult > 1 {
		return 0, fmt.Errorf("bad size")
	}
	return n * mult, nil
}

func formatSize(n int64) string {
	switch {
	case n%(1<<30) == 0:
		return fmt.Sprintf("%dG", n>>30)
	case n%(1<<20) == 0:
		return fmt.Sprintf("%dM", n>>20)
	}
	return fmt.Sprintf("%dK", n>>10)
}

// ParseEnv reads KEY=value lines. Blank lines and lines starting with # are skipped.
// Values may be wrapped in double quotes. There is no expansion of any kind.
func ParseEnv(text string) (map[string]string, error) {
	out := map[string]string{}
	for i, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if !ok || !envKey.MatchString(k) {
			return nil, fmt.Errorf("line %d: expected KEY=value", i+1)
		}
		if len(v) >= 2 && v[0] == '"' && v[len(v)-1] == '"' {
			u, err := strconv.Unquote(v)
			if err != nil {
				return nil, fmt.Errorf("line %d: bad quoting", i+1)
			}
			v = u
		}
		out[k] = v
	}
	return out, nil
}

var envKey = regexp.MustCompile(`^[A-Z][A-Z0-9_]*$`)

// FormatEnv writes values as sorted KEY="value" lines.
func FormatEnv(values map[string]string) string {
	keys := make([]string, 0, len(values))
	for k := range values {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	for _, k := range keys {
		fmt.Fprintf(&b, "%s=%q\n", k, values[k])
	}
	return b.String()
}

// EnvKey is the session.env key of an attribute: "device-inherit" -> "DEVICE_INHERIT".
func EnvKey(key string) string {
	return strings.ToUpper(strings.ReplaceAll(key, "-", "_"))
}
