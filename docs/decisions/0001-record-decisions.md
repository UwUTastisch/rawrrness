# 0001. Record decisions

- Status: Accepted
- Date: 2026-11-27

## Context
The project has to stay understandable for one person over years, and many choices here look
odd without their test results (files instead of sockets, no network for sessions).

## Decision
Every significant decision gets a short record in `docs/decisions/`: Title, Status, Context,
Decision, Consequences. Records are numbered and never rewritten once accepted; a new record
supersedes an old one and says so.

## Consequences
Six months from now, "why is it like this?" has an answer in the repo. Adding a dependency,
widening a security boundary or touching a non-goal starts with a record.
