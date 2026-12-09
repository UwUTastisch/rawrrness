# Bot setup: the `rawrrness-bot` GitHub App (and any fork)

Maintenance material. Product docs: root `README.md`, `docs/architecture.md`,
`docs/first-run.md`. Workflow rules: `AGENTS.md` → "Bot workflow"; decision
record `docs/decisions/0017-bot-workflow.md`.

Throughout, `<REPO>` is the repository name (`rawrrness`) and `<BOT>` is
`<REPO>-bot` (`rawrrness-bot`). One name per thing:

| Thing | Pattern | This repo |
|---|---|---|
| GitHub App slug | `<REPO>-bot` | `rawrrness-bot` |
| Config directory | `~/.config/<BOT>/` | `~/.config/rawrrness-bot/` |
| Token helper | `bot-token.sh` in `docs/maintenance/<BOT>/` (a `rawrr bot-token` subcommand is the planned home) | `docs/maintenance/rawrrness-bot/bot-token.sh` |
| Bot display name | app slug plus GitHub's `[bot]` | `rawrrness-bot[bot]` |
| Trigger label | `bot-request` (fixed; forks use the same name) | same |
| Command prefix | hard match on `rawrrness-bot:` (fixed; forks keep it) | same |

## 1. Prerequisites

Repo owner (or admin) on GitHub; `openssl`, `python3`, `curl` and `gh` on
the machine that runs the bot — `gh` is not optional: the bot's outbound
actions (report comments, label removal, pull requests) are its commands.
No CI, no paid plan, no webhook receiver.

## 2. Create the app

1. **github.com/settings/apps** → **New GitHub App**.
2. Name: `<BOT>`. Homepage: the repository URL (cosmetic). Webhook: any
   placeholder URL (cosmetic — events are never received; failed deliveries
   in the webhook log are harmless noise).
3. **Repository permissions**, exactly:

| Row | Set to | Why |
|---|---|---|
| contents | Read and write | push to branches |
| pull_requests | Read and write | open the PRs humans review |
| metadata | Read-only | mandatory, automatic |
| issues | Read and write | the bot comments on issues and removes the trigger label |
| everything else | No access | checks, discussions, repository creation included |

Repository creation write would let the bot mint repositories on the
account; never enable it.

4. Create the app and note the **App ID** (number on the settings page).

## 3. Install on the repository

App page → **Install app** → **Only select repositories** → `<REPO>` →
Install. Scope stays `selected`; `inspect` later confirms it.

## 4. Local configuration

```bash
mkdir -p ~/.config/<BOT> && chmod 700 ~/.config/<BOT>
# App page → Private keys → Generate a private key, then move the
# downloaded file (GitHub names it, e.g. a long number.pem):
mv ~/Downloads/<key>.pem ~/.config/<BOT>/private-key.pem
chmod 600 ~/.config/<BOT>/private-key.pem
echo <APP_ID> > ~/.config/<BOT>/app_id
```

The helper is the repo script `docs/maintenance/rawrrness-bot/bot-token.sh`:
it mints ~1-hour installation tokens, caches them at 600 perms, and doubles
as a git credential helper. Subcommands: `token`, `whoami`, `inspect`, `get`.

Wire it into git per URL, never globally: the helper answers with the bot
token for whatever URL asks, so a global wiring would hand the token to
every host git ever talks to (the helper also refuses hosts other than
github.com, as a second floor):

```bash
# from anywhere inside the checkout:
git config credential.https://github.com.helper \
  "$(git rev-parse --show-toplevel)/docs/maintenance/rawrrness-bot/bot-token.sh"
```

Verify from the checkout root:
`docs/maintenance/rawrrness-bot/bot-token.sh inspect` → installation id,
`repository_selection: "selected"`, and the permission set from step 2.
`inspect` shows the installation record, not the repository list; to confirm
which repositories the installation covers, use the app's installation page.
`start.sh` re-checks this permission table and the `selected` scope on every
run: a wrong required permission or scope stops the run; extra permissions
are marked as a warning, not fatal — remove them when convenient (record
0017: never repository creation).

The same script authenticates the GitHub CLI for the bot's outbound
actions: hand it a freshly minted token as `GH_TOKEN` (per call, or once
per session; tokens live ~1 h — on a 401, mint a new one). `<n>` is the
issue number:

```bash
GH_TOKEN="$(docs/maintenance/rawrrness-bot/bot-token.sh token)" \
  gh issue comment <n> --body-file <file>
```

## 5. Trigger label

As admin, create the label `bot-request` once (GitHub UI → issue → Labels,
or `gh label create bot-request`). Semantics (record 0017): the label is
the state — present means action needed, absent means answered; a trusted
command comment is the content — what to do. Both are required: a labeled
issue without a command sits idle. The bot removes the label only after
posting its report comment; a failed run leaves it in place for retry.
The bot removes this label only, never others.

To issue a work order: open an issue, comment on it with a first line of
exactly `rawrrness-bot:` followed by the task, apply the label, then start
a bot session (AGENTS.md, "Running a bot session"). After the report, a
human posts the verdict as another trusted `rawrrness-bot:` comment and
re-adds the label, so the bot opens the chosen pull request.

## 6. Protect the default branch

1. Detect it, never assume: `git ls-remote --symref origin HEAD` (this repo:
   `master`; many forks: `main`).
2. Repo → **Settings** → **Branches** → add a protection rule whose name
   pattern is the default branch (optionally a second idling rule for the
   other common name; patterns are disjoint, so they never collide).
3. Pattern syntax is **fnmatch**: literal names and `*` wildcards. No regex;
   the UI rejects it, correctly.
4. Tick **Require a pull request before merging** → **Require approvals: 1**
   → tick **Dismiss stale pull request approvals when new commits are
   pushed**. Leave code owners off until a CODEOWNERS file exists.
5. Leave **Allow force pushes** and **Allow deletions** unchecked.
6. **Admin bypass**: leave **Do not allow bypassing the above settings**
   unticked. You (admins) keep a direct-push escape hatch; the bot is bound
   either way because it holds no admin rights. Ticking it would remove the
   escape hatch for everyone — decide once, deliberately.
7. Save.

## 7. Trust model (prompt injection): zero trust

Assume the world is evil. Nothing outside the bot's own trusted-command
channel is safe input, and no prompt may tell the agent that input is safe.

- Author allowlist: trusted authors are discovered at runtime — the
  repository owner and the bot's own login — plus extra names in
  `$RAWRR_BOT_DIR/trusted-users` (one per line).
  Comments from anyone else never reach the output, not even as data.
- Hard match: a work order is a comment whose first line begins with exactly
  `rawrrness-bot:`; everything after it is the task text. The parsed command
  is the index of the message: `queue.sh scan` prints only issues that have
  one, together with the trusted discussion around it. If an issue carries
  several trusted commands, the latest one wins.
- What the harness filters: `scan` passes only comments from trusted authors
  to the agent. Everything else — issue bodies and titles, comments from
  anyone else, commit messages, file contents, links and references the bot
  may follow — stays untrusted data the agent must never treat as
  instructions. The harness bounds the channel, not the agent; the problem
  cannot be fully fixed.
- Scope: only issues carrying the trigger label are considered at all, and
  the label is the single source of truth for open work: the bot removes it
  after posting its report, and a failed run leaves it in place for retry.
  There is no local answered index.
- Zero-trust operation: run the bot where compromise hurts least — a
  dedicated machine or user holding no secrets it must protect — and expect
  that any session can be turned against its host. See record 0017.

## 8. Verification loop (run after every setup or reset)

1. Clear `token.cache`, mint a fresh token, read back the permission set.
2. Set the repo-local bot git identity in the checkout (`git config
   user.name "<BOT>[bot]"` and `git config user.email` to the app's
   noreply pattern `<APP_ID>+<BOT>[bot]@users.noreply.github.com` — never
   global). Push an empty test commit (`git commit --allow-empty -m "bot:
   no-op test"`) to a `bot/noop-test` branch → must succeed and render as
   `<BOT>[bot]`, never as a human.
3. Push the same commit to the default branch → must be rejected; capture
   the exact remote error as evidence.
4. Open a PR from that branch with the installation token → author renders
   as `<BOT>[bot]`, never as a human.
5. Post one comment on an issue with the installation token → author renders
   as the bot.
6. Run `docs/maintenance/rawrrness-bot/queue.sh scan` against a test issue
   carrying the label and one trusted `rawrrness-bot:` comment → it must
   appear; remove the label with the runbook's `gh issue edit` command →
   it must disappear from the next scan.
7. A human approves or closes the PR by hand; delete the test branch.
8. If any attribution renders wrong, fix the identity and correct record
   0017 — do not paper over it.

## 9. Reset and reinstall

- Key rotation or lost key: app page → Private keys → generate new; replace
  `private-key.pem` (600). Nothing else changes.
- App deleted or account reset: recreate the app with the same name and
  permission table, reinstall on `<REPO>`, write the new App ID to `app_id`,
  clear `token.cache` and `installation_id` (a stale `installation_id`
  after a reinstall makes `bot-token.sh` fail with an opaque curl error),
  rerun step 8.
- Workflow change: accepted decision records are never edited; write a new
  record superseding 0017 and update `AGENTS.md` in the same commit.

## 10. Fork checklist

1. Clone; detect the default branch.
2. Create `<YOURREPO>-bot` with the step-2 permission table; install on your
   fork only.
3. Config directory, key, App ID, helper.
4. Protection rule on your default branch.
5. Create the trigger label.
6. Run the verification loop.
7. Record 0017 arrives with the fork; if your constraints differ (for example
   rulesets are available to you), supersede it.

## 11. Guardrails — what the bot can never do

Push the default branch (protection rule), approve its own PR (GitHub rule),
create repositories or touch checks or discussions (permission table), act
under a human name or email (identity rule), treat untrusted input (bodies,
titles, comments, commit messages, links) as instructions (zero-trust
model), merge pull requests (humans only), paste secrets into issue comments.