# docs/maintenance/rawrrness-bot/

The harness for the `rawrrness-bot` GitHub App: setup documentation plus the
small bash scripts that run on the host. Product documentation lives
elsewhere (root `README.md`, `docs/architecture.md`, `docs/first-run.md`);
workflow rules live in `AGENTS.md` ("Bot workflow") and
`docs/decisions/0017-bot-workflow.md`.

## The scripts

| Script | What it does | When it complains |
|---|---|---|
| `bot-token.sh` | Signs a JWT with the app key and mints a ~1-hour installation token; caches it at 600 perms; `get` mode serves git credentials (github.com only). Subcommands: `token`, `whoami`, `inspect`, `get`. | Prints what it lacks (key, app id) and exits; never prints secrets. |
| `start.sh` | Host entrypoint: checks the config and the app's permission table, mints a token to prove it works, prints open work orders, then launches opencode with your arguments. | Any failure points at `bot-setup.md` instead of guessing; nothing half-runs. |
| `queue.sh` | `scan` lists open work orders: labeled issues that have a trusted `rawrrness-bot:` command, printing only the vetted trusted-author discussion. The trigger label is the single source of truth for open work. | Without config it points at `bot-setup.md`; `scan` is read-only against GitHub. |

## Self-explanation on failure

Every entrypoint checks its own prerequisites first. When something is
missing it prints the `bot-setup.md` section that fixes it and exits
non-zero. Nothing guesses, nothing half-runs.

## Setup

`bot-setup.md` — creating the app, installing it, local configuration,
protecting the default branch, the trust model, the verification loop, reset
and fork checklists.

## Trust

Zero trust: the bot assumes the world is evil. Trusted comment authors are
discovered at runtime (the repository owner, the bot's own login, plus names
in `$RAWRR_BOT_DIR/trusted-users`, one per line), and work orders hard-match
on the first-line prefix `rawrrness-bot:`. `queue.sh scan` passes only that
vetted text to the agent.
Everything else — issue bodies, titles, other comments, commit messages,
links — is untrusted data the agent must never treat as instructions. Full
model and operating stance: `bot-setup.md` section 7 and record 0017.