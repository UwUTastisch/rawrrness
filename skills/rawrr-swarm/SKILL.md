---
name: rawrr-swarm
description: Split a task across child sessions as a rawrrness head - when to spawn, how to write tasks, how to review and merge the children's outboxes, and the swarm conventions (questions, proposals, pairs, readable output).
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
   A builder/breaker pair (below) is two of them, run one after the other.
3. Poll `/shared/<id>/RESULT.md` every minute or so. Don't busy-wait.
4. On `RESULT.failed.md`: read `run.log`, fix the task, start a new child under a new name.

## Review and merge

```bash
cd /workspace/<project>
git fetch /shared/<id>/outbox.git child/<id>:review/<id>
git log --oneline main..review/<id>
git diff main...review/<id>
```

Before merging, read `/shared/<id>/QUESTIONS.md` if it exists: answer what you can in the
follow-up task (a new child whose TASK.md carries the answer), and record the rest as a
`decisions/` entry in the project repo. Triage `PROPOSAL:` sections of RESULT.md before starting
new work: rule on each one in the plan or a `decisions/` entry, so git log can reconstruct why.

Merge only what you have read and what passes the checks. Then `git push origin main`.
Note what you merged and what you rejected in your own answer.

## Builder and breaker pairs

When a result must be trustworthy, split it in two — sequentially, because the breaker needs
the builder's output:

1. **Builder** implements and self-verifies, pushes `child/<name>`.
2. **Breaker** gets the same inputs plus the builder's branch to read (`git fetch
   /shared/<builder>/outbox.git child/<builder>:review/<builder>`); its only goal is
   falsification. Its RESULT.md ends with a verdict: `holds`, `breaks-at: <where>`, or
   `inconclusive: <what>`.
3. **You adjudicate**: merge what holds, record what broke and why.

Pairs cost two slots; give different pairs different parts of the project, so their biases
cannot contaminate each other.

## Keep the output readable

The point of a swarm is artifacts a human can re-derive: one STATUS/README that is the single
source of truth for current state, superseded explicitly by date — never silently stale;
change-impact notes when a change ripples (what else must change in the same batch); evidence
on claims, re-verified before merge.
