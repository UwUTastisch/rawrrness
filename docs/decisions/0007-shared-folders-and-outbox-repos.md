# 0007. Shared folders as a subtree; read-only main repo with outboxes

- Status: Accepted
- Date: 2026-11-27

## Context
Sessions need to exchange files and code. A parent may only share what is inside its own shared
folder. Git's own protections (hooks, `receive.denyNonFastForwards`) live inside the repository,
so an agent with write access could simply change them.

## Decision
A child's `/shared` is a new subfolder of its parent's, created by rawrr (never an existing entry
or symlink). Parents see their children's folders, never the reverse; siblings see nothing of
each other. The project's main repo is mounted read-only for agents; each agent pushes to
`outbox.git` in its own shared folder; the head fetches, reviews and merges. Agents that must be
isolated from each other are separate sessions.

## Consequences
Force-pushes or deleted branches only hurt the agent's own outbox. Protection comes from what is
mounted, not from git configuration.
