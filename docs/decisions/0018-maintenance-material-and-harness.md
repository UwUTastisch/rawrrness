# 0018. Maintenance material lives under docs/maintenance/

## Status

Accepted

## Context

The repository root accumulated documentation of mixed audiences: product
docs for people running rawrrness, and maintenance material for people
operating its tooling and the `rawrrness-bot` GitHub App that works inside
it. A reader who only wants to run the project should not wade through
harness documentation, and harness documentation should not pretend to be
product documentation.

Rule 5 of AGENTS.md restricted bash to container entrypoints and host
checks. The bot harness needs small bash scripts (token minting, host
entrypoint, issue-queue scanning); under the old rule they had no compliant
home, and a dotfile outside git is invisible to forks.

## Decision

- The repository root keeps exactly two markdown files: `README.md` (product)
  and `AGENTS.md` (agent and maintainer instructions).
- `docs/architecture.md` holds the architecture overview; it moved out of
  the root for the same reason.
- `docs/maintenance/` holds material needed only when maintaining tooling or
  the bot app; its README is the signpost separating it from product docs.
- Rule 5 of AGENTS.md is amended: bash is permitted for container
  entrypoints, host checks, and maintenance harness scripts under
  `docs/maintenance/`; each under 100 lines (Google Shell Style Guide),
  shellcheck-clean. Anything that grows becomes Go.
- The bot harness scripts and docs live in `docs/maintenance/rawrrness-bot/`:
  `bot-token.sh` (installation tokens, per-URL git credential helper),
  `start.sh` (host entrypoint), `queue.sh` (work-order queue; the trigger
  label is the source of truth). Each checks its prerequisites and, on
  failure, says what is missing and where the fix lives (bot-setup.md);
  nothing guesses and nothing half-runs.

## Consequences

- Forks receive the whole harness from git; there is no dotfile to copy by
  hand.
- Users of rawrrness meet only product docs; maintainers meet harness docs
  in one place.
- Rule 5's scope is explicit, so future bash in maintenance is compliant
  while product bash stays minimal.
- Harness scripts stay small and testable; growth pushes logic into Go
  inside the one binary.