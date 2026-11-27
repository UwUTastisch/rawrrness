# 0004. One Go binary, standard library only, plan then apply

- Status: Accepted
- Date: 2026-11-27

## Context
The broker is a security boundary facing possibly hostile agents, so memory safety matters, and
the repo must stay readable for its owner. Rust gives the strongest guarantees but its ownership
model is a learning cost this small program doesn't need; Python has no checks before runtime;
bash beyond 100 lines is discouraged by Google's shell style guide.

## Decision
`rawrr` is one Go binary with no dependencies outside the standard library. The broker handles
one request per process, so Go's only memory-safety gap (data races) does not apply. The wizard
is Go too. Rules live in pure packages (`attr`, `policy`, `plan`, `render`); `apply` executes the
resulting plan and contains no rules. Programs are run with fixed argument lists, never a shell.

## Consequences
`--dry-run` is free (print the plan). Policy is tested with table tests and golden files, without
Podman. A new dependency needs a new record. Bash remains only for entrypoints and host checks.
