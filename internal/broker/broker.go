// Package broker reads the request files a head session drops into its own folder and
// writes the answers back. The caller's identity is the folder, never the file's content
// (decision 0005). Everything inside the folder is written by a possibly hostile agent.
package broker

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"syscall"
)

// MaxRequest is the largest request file the broker reads.
const MaxRequest = 64 << 10

// Request is one parsed request file.
type Request struct {
	File  string            // file name in requests/, used to name the response
	Name  string            // the child session's name
	Task  string            // optional first prompt, written to the child's /shared/TASK.md
	Attrs map[string]string // everything else, checked by internal/policy
	Reap  bool              // "reap": true — a verb: remove the named child instead of creating one
	Err   error             // set when the file could not be read or parsed
}

// Response is written to responses/<file>.json.
type Response struct {
	OK     bool   `json:"ok"`
	ID     string `json:"id,omitempty"`
	Shared string `json:"shared,omitempty"` // the child's folder, as the head sees it
	Web    string `json:"web,omitempty"`
	Error  string `json:"error,omitempty"`
}

var fileName = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$`)

// Serve handles every entry in dir/requests (a head's spawn mailbox): reads it, deletes it, calls handle and
// writes the response. It returns once the folder is empty, so the .path unit stops firing.
func Serve(dir string, handle func(Request) Response) error {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	for {
		names, err := list(root)
		if err != nil {
			return err
		}
		if len(names) == 0 {
			return nil
		}
		for _, name := range names {
			req := take(root, name)
			if !fileName.MatchString(name) {
				continue // can't name a response after it; deleted, ignored
			}
			resp := Response{Error: errString(req.Err)}
			if req.Err == nil {
				resp = handle(req)
			}
			if err := respond(root, dir, name, resp); err != nil {
				return fmt.Errorf("respond to %s: %w", name, err)
			}
		}
	}
}

func list(root *os.Root) ([]string, error) {
	dir, err := root.Open("requests")
	if err != nil {
		return nil, err
	}
	defer dir.Close()
	entries, err := dir.ReadDir(-1)
	if err != nil {
		return nil, err
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	sort.Strings(names)
	return names, nil
}

// take reads and deletes one entry. Whatever it is, it is gone afterwards.
func take(root *os.Root, name string) Request {
	path := "requests/" + name
	req := Request{File: name}
	defer func() {
		if err := root.Remove(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
			removeAll(root, path)
		}
	}()
	f, err := root.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		req.Err = fmt.Errorf("can't open the request (write a regular file, not a link)")
		return req
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		req.Err = fmt.Errorf("the request must be a regular file")
		return req
	}
	data, err := io.ReadAll(io.LimitReader(f, MaxRequest+1))
	if err != nil || len(data) > MaxRequest {
		req.Err = fmt.Errorf("the request is larger than %d bytes", MaxRequest)
		return req
	}
	parsed, perr := Parse(data)
	if perr != nil {
		req.Err = perr
		return req
	}
	req.Name, req.Task, req.Attrs, req.Reap = parsed.Name, parsed.Task, parsed.Attrs, parsed.Reap
	return req
}

// removeAll deletes a folder an agent put into requests/, without following links.
func removeAll(root *os.Root, path string) {
	dir, err := root.Open(path)
	if err != nil {
		return
	}
	entries, _ := dir.ReadDir(-1)
	dir.Close()
	for _, e := range entries {
		p := path + "/" + e.Name()
		if root.Remove(p) != nil {
			removeAll(root, p)
		}
	}
	root.Remove(path)
}

// Parse reads a request: {"name": "tests", "task": "...", "memory": "1G", "ports": [4096], ...}.
// Attribute values may be strings, numbers, booleans or lists of those.
// "reap": true is a verb (issue #6): the request removes its named child instead of
// creating one. Anything else for "reap" is a parse error, so a reap never runs by
// accident or by a value the handler cannot tell apart from true.
func Parse(data []byte) (Request, error) {
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(data, &raw); err != nil {
		return Request{}, fmt.Errorf("not a JSON object: %v", err)
	}
	req := Request{Attrs: map[string]string{}}
	for k, v := range raw {
		s, err := scalar(v)
		if err != nil {
			return Request{}, fmt.Errorf("%s: %v", k, err)
		}
		switch k {
		case "name":
			req.Name = s
		case "task":
			req.Task = s
		case "reap":
			if s != "yes" && s != "no" {
				return Request{}, fmt.Errorf("reap: want true or false")
			}
			req.Reap = s == "yes"
		default:
			req.Attrs[k] = s
		}
	}
	if req.Name == "" {
		return Request{}, fmt.Errorf(`"name" is missing`)
	}
	return req, nil
}

func scalar(v json.RawMessage) (string, error) {
	var s string
	if json.Unmarshal(v, &s) == nil {
		return s, nil
	}
	var n json.Number
	if json.Unmarshal(v, &n) == nil {
		return n.String(), nil
	}
	var b bool
	if json.Unmarshal(v, &b) == nil {
		return map[bool]string{true: "yes", false: "no"}[b], nil
	}
	var list []json.RawMessage
	if json.Unmarshal(v, &list) == nil {
		var parts []string
		for _, item := range list {
			if t := strings.TrimSpace(string(item)); strings.HasPrefix(t, "[") || strings.HasPrefix(t, "{") {
				return "", fmt.Errorf("lists may only hold simple values")
			}
			s, err := scalar(item)
			if err != nil || strings.Contains(s, " ") {
				return "", fmt.Errorf("lists may only hold simple values")
			}
			parts = append(parts, s)
		}
		return strings.Join(parts, " "), nil
	}
	return "", fmt.Errorf("unsupported value")
}

// respond writes responses/<stem>.json: first to a hidden temp file, then renamed into place,
// so a head never reads half a response.
func respond(root *os.Root, dir, name string, resp Response) error {
	stem := strings.TrimSuffix(name, ".json")
	tmp := "responses/." + stem + "." + strconv.Itoa(os.Getpid()) + ".tmp"
	root.Remove(tmp)
	f, err := root.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL|syscall.O_NOFOLLOW, 0o644)
	if err != nil {
		return err
	}
	enc := json.NewEncoder(f)
	enc.SetIndent("", "  ")
	err = enc.Encode(resp)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return err
	}
	// rename(2) resolves both names at once: if an agent swapped responses/ for a link,
	// the temp file isn't found there and nothing is written outside.
	return os.Rename(filepath.Join(dir, tmp), filepath.Join(dir, "responses", stem+".json"))
}

func errString(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}
