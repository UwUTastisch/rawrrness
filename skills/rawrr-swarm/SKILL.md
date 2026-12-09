---
name: rawrr-swarm
description: Split a task across child sessions as a rawrrness head - when to spawn, how to write tasks, how to review and merge the children's outboxes.
---

# Running a swarm as a head

Use this only if `/run/rawrr/spawn/requests` exists (you are a head). The request format is in
`~/.config/opencode/AGENTS.md`, section "Starting child sessions".

## Decide whether to spawn

Spawn when the work splits into parts that don't touch the same files and each part can be
checked on its own (tests for module A, docs, a separate tool). Don't spawn for small tasks:
every child costs memory from your pool and a full model context.

## Write the tasks

A child knows nothing about your conversation. Each `task` needs:

1. The goal in one sentence.
2. Where to look: files, folders, the branch to start from.
3. What "done" means: tests passing, a file existing, a question answered.
4. The branch name to push to its outbox, e.g. `child/<name>`.
5. What not to do: files to leave alone, no refactoring outside the scope.

## Run the swarm

1. Make sure the starting point is on `main` in `/srv/repo.git` (push it first).
2. Start two or three children, not more, with `memory` of at most a third of your pool each.
3. Poll `/shared/<id>/RESULT.md` every minute or so. Don't busy-wait.
4. On `RESULT.failed.md`: read `run.log`, fix the task, start a new child under a new name.

For a result that must be trustworthy, run a builder/breaker pair instead of a single child —
the task templates are in the `swarm-templates` skill.

## Review and merge

```bash
cd /workspace/<project>
git fetch /shared/<id>/outbox.git child/<id>:review/<id>
git log --oneline main..review/<id>
git diff main...review/<id>
```

Children follow the `swarm-templates` skill: read `/shared/<id>/QUESTIONS.md` if it exists and
answer what you can in the follow-up task; triage `PROPOSAL:` sections of RESULT.md before
starting new work, so git log can reconstruct why.

Merge only what you have read and what passes the checks. Then `git push origin main`.
Note what you merged and what you rejected in your own answer.
