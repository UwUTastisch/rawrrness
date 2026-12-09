// Command rawrr creates and manages isolated opencode sessions. See README.md.
//
// This package only parses arguments, calls internal/ and prints results.
package main

import (
	"errors"
	"flag"
	"fmt"
	"os"
	"strings"

	"rawrrness/internal/state"
)

const usage = `rawrr - opencode sessions in boxes

  rawrr setup                      one-time host setup (run again after changing config)
  rawrr new                        create a session; asks questions
  rawrr new --name x [--attr v]    create a session from flags (rawrr new --help)
  rawrr ls                         list sessions
  rawrr models                     the models your servers offer (names for --model)
  rawrr show <id>                  details, web address and password
  rawrr start|stop <id>            start or stop a session (stopping a head stops its children)
  rawrr rm <id> [--yes]            remove a session (data moves to data/removed/)
  rawrr prune [--yes]              remove records of stopped children (shared folders stay)
  rawrr shell <id> [cmd...]        open a shell (or run cmd) inside the session
  rawrr logs <id> [journalctl args] show the session's log, e.g. rawrr logs web1 -f
  rawrr diff <id>                  what the agent changed in its opencode config

Internal, called by systemd:
  rawrr prestart <id>  rawrr snapshot <id>  rawrr serve-broker <id>
`

func main() {
	if len(os.Args) < 2 || os.Args[1] == "-h" || os.Args[1] == "--help" || os.Args[1] == "help" {
		fmt.Print(usage)
		return
	}
	cmd, args := os.Args[1], os.Args[2:]
	commands := map[string]func(state.Store, []string) error{
		"setup": cmdSetup, "new": cmdNew, "ls": cmdList, "show": cmdShow, "models": cmdModels,
		"start": cmdStart, "stop": cmdStop, "rm": cmdRemove, "prune": cmdPrune, "shell": cmdShell, "logs": cmdLogs,
		"diff": cmdDiff, "prestart": cmdPrestart, "snapshot": cmdSnapshot, "serve-broker": cmdServeBroker,
	}
	run, ok := commands[cmd]
	if !ok {
		fmt.Fprintf(os.Stderr, "rawrr: unknown command %q\n\n%s", cmd, usage)
		os.Exit(2)
	}
	store, err := state.Open()
	if err == nil {
		err = run(store, args)
	}
	if errors.Is(err, flag.ErrHelp) {
		return
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "rawrr "+cmd+": "+strings.TrimSpace(err.Error()))
		os.Exit(1)
	}
}

// oneID returns the single session id in args.
func oneID(args []string) (string, error) {
	if len(args) < 1 {
		return "", fmt.Errorf("which session? (rawrr ls lists them)")
	}
	return args[0], nil
}
