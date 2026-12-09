# docs/maintenance/

Material needed only when maintaining this project's tooling or the
`rawrrness-bot` GitHub App that works inside it. Running rawrrness itself
never needs anything in this folder.

- `rawrrness-bot/` — everything about the bot app and its harness:
  - `bot-setup.md` — creating the GitHub App, installing it on the repository,
    local configuration, protecting the default branch, the verification loop,
    reset and fork checklists.
  - `bot-token.sh` — mints short-lived installation tokens; doubles as a
    per-URL git credential helper (github.com only).
  - `start.sh` — host entrypoint: verifies config and app permissions,
    then launches opencode.
  - `queue.sh` — `scan` prints open work orders: labeled issues with a
    trusted `rawrrness-bot:` command, passing only trusted-author text to
    the agent; the trigger label is the single source of truth.
  - `README.md` — what each script does, how they self-explain on failure,
    and where setup lives.

Not here: product documentation. That lives in the root `README.md`,
`docs/architecture.md` and `docs/first-run.md`. Workflow rules live in
`AGENTS.md` ("Bot workflow") and decision record
`docs/decisions/0017-bot-workflow.md`.