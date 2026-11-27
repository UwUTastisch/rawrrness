# 0015. Child tasks as files in the shared folder

- Status: Accepted
- Date: 2026-11-27

## Context
A head starts a child to do part of its work. The child's opencode server waits for a prompt,
but there is no network between sessions, so the head can't send one, and a new channel from
head to child would be a new boundary to secure.

## Decision
A request may carry a `task`. The broker writes it to the child's `/shared/TASK.md` before the
child starts. The child's entrypoint runs it once with `opencode run` and writes the answer to
`/shared/RESULT.md` (or `RESULT.failed.md` and `run.log`). The head reads these files in its own
`/shared/<child>/`, and the child's code arrives through its outbox repo.

## Consequences
No new channel: the shared folder already exists and the head already sees it. Follow-up
instructions go the same way (a new child), which keeps children short-lived and focused.
`opencode run` and `opencode serve` share one database in the child; not tested with opencode
v2 yet (`docs/first-run.md`).
