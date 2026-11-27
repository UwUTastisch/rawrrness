// Package wizard asks for a new session's name, project and attributes, one question per
// row of the attribute table. Answers are validated as they come; policy still decides.
package wizard

import (
	"bufio"
	"fmt"
	"io"
	"strings"

	"rawrrness/internal/attr"
)

// Answers is what the wizard collected.
type Answers struct {
	Name    string
	Project string
	Attrs   map[string]string
}

// skip says which questions make no sense given the earlier answers.
func skip(key string, a map[string]string) bool {
	switch key {
	case "survive":
		return true // only children have a parent to survive
	case "children":
		return a["spawn"] == "0"
	case "device-inherit":
		return a["device"] == "" || a["spawn"] == "0"
	case "ports":
		return a["network"] == "none"
	}
	return false
}

// Run asks the questions on out and reads answers from r. defaults are the config's; models
// are the model refs the servers offer right now, listed for the model question.
// Pass the same reader to Confirm afterwards: a reader may buffer more than one line.
func Run(r *bufio.Reader, out io.Writer, defaults attr.Set, defaultProject string, models []string) (Answers, error) {
	ask := func(prompt, def string, check func(string) (string, error)) (string, error) {
		for tries := 0; tries < 3; tries++ {
			fmt.Fprintf(out, "%s [%s]: ", prompt, def)
			line, err := r.ReadString('\n')
			if err != nil && line == "" {
				return "", fmt.Errorf("input ended")
			}
			line = strings.TrimSpace(line)
			if line == "" {
				line = def
			}
			v, cerr := check(line)
			if cerr == nil {
				return v, nil
			}
			fmt.Fprintln(out, "  "+cerr.Error())
		}
		return "", fmt.Errorf("no valid answer after 3 tries")
	}

	fmt.Fprintln(out, "New session. Press Enter to take the value in brackets.")
	var a Answers
	var err error
	a.Name, err = ask("Name (a-z, 0-9)", "", func(s string) (string, error) { return s, attr.CheckID(s) })
	if err != nil {
		return a, err
	}
	fmt.Fprintln(out, "Sessions in one project share its main git repo (a new name starts an empty one).")
	a.Project, err = ask("Project", defaultProject, func(s string) (string, error) { return s, attr.CheckProject(s) })
	if err != nil {
		return a, err
	}
	a.Attrs = map[string]string{}
	for _, row := range attr.Table {
		if skip(row.Key, a.Attrs) {
			continue
		}
		prompt := row.Key + " - " + row.Help
		if row.Kind == attr.Enum {
			prompt += " (" + strings.Join(row.Values, "/") + ")"
		}
		def := defaults[row.Key]
		if def == "" {
			def = "-"
		}
		if row.Key == "model" {
			listModels(out, models)
		}
		row := row
		v, err := ask(prompt, def, func(s string) (string, error) {
			if s == "-" {
				s = ""
			}
			if row.Key == "model" {
				s = pickModel(s, models)
			}
			return attr.Normalize(row, s)
		})
		if err != nil {
			return a, fmt.Errorf("%s: %w", row.Key, err)
		}
		a.Attrs[row.Key] = v
	}
	return a, nil
}

func listModels(out io.Writer, models []string) {
	if len(models) == 0 {
		fmt.Fprintln(out, "  (no model server answered; type a model name or leave it empty)")
		return
	}
	fmt.Fprintln(out, "  Models on your servers (type the number or the name):")
	for i, m := range models {
		fmt.Fprintf(out, "  %3d  %s\n", i+1, m)
	}
}

// pickModel turns a number from the list into the model's name.
func pickModel(answer string, models []string) string {
	var n int
	if _, err := fmt.Sscanf(answer, "%d", &n); err == nil && fmt.Sprint(n) == answer && n >= 1 && n <= len(models) {
		return models[n-1]
	}
	return answer
}

// Confirm asks a yes/no question; Enter means yes, end of input means no.
func Confirm(r *bufio.Reader, out io.Writer, question string) bool {
	fmt.Fprintf(out, "%s [Y/n]: ", question)
	line, err := r.ReadString('\n')
	if err != nil && line == "" {
		fmt.Fprintln(out)
		return false
	}
	line = strings.ToLower(strings.TrimSpace(line))
	return line == "" || line == "y" || line == "yes"
}
