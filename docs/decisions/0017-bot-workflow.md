# 0017. Bot workflow: proposal branches, issue-comment reports, protected master

## Status

Accepted

## Context

The repository is worked on by humans and by a GitHub App bot (`rawrrness-bot`,
installed on this repository only). Rules are needed for how bot work reaches
the repository, where experimental implementations live, how a human judges
them, and what prevents the bot from writing to the default branch directly.

Branch protection rules (fnmatch name patterns) govern pushes, merges,
force-pushes and deletions on *matching* branches, but they cannot restrict
*which names may be created*. Rulesets, which can restrict branch creation,
are not available for this private repository on the Free plan.

Testing a bot session inside a rawrrness session means nested Podman
containers; testing rawrrness host behaviour inside a VM inside a VM is slow
and measures the emulator instead of the subject. Neither is acceptable.

## Decision

- Bot identity: every bot action — commits, issue comments, pull requests —
  is attributed to `rawrrness-bot[bot]`. Bot commits use the repository-local
  git identity set to the bot's noreply address; a human identity is never
  used for bot work.
- App permissions: contents read/write, pull requests read/write, metadata
  read, issues read/write; everything else none.
- `master` is protected: pull request required before merging, one approval
  (a human; the author cannot approve their own pull request), stale
  approvals dismissed on new pushes, force pushes and deletions blocked.
- Bot branches: candidate implementations live under
  `exampleimplementation/<feature>/<option>`; ordinary fixes under
  `fix/issue-<n>` or `bot/<topic>`. Unmerged candidate branches are deleted
  by a human after the verdict.
- Reports: one issue comment per work batch, listing branches, what each
  does, measured trade-offs, and the bot's recommendation. A candidate
  becomes a pull request only after a human chooses it.
- Merging: only humans/admins merge into the default branch; the bot never
  merges.
- Triggering: work starts from issues carrying an agreed trigger label
  (`bot-request`); the label is an open work order. A local agent
  session picks up labeled issues; after posting its report comment the bot
  removes the label, so label-present means unanswered and label-absent
  means answered. A failed run leaves the label for retry. The bot removes
  the trigger label only, never other labels. The label is the single
  source of truth for open work; there is no local answered index.
  No chat service in the MVP. After a report, a human may re-add the label
  with a verdict comment to trigger the pull-request step.
- Trust and prompt injection: zero trust — the bot assumes the world is
  evil. The harness acts only on comments whose author is discovered at
  runtime (repository owner, the bot itself, plus names in the bot
  config's trusted-users list) and whose first line hard-matches the
  command `rawrrness-bot:`; `queue.sh scan` passes only that vetted text
  and the trusted discussion around it to the agent. Everything else —
  issue bodies and titles, comments from anyone else, commit messages,
  links and code the bot reads — is untrusted data that must never be
  treated as instructions, and no prompt may tell the agent that input
  is safe. This bounds the channel, not the agent: the problem cannot be
  fully fixed, so run the bot where compromise hurts least (see
  bot-setup.md section 7).
- Placement: bot-harness documentation and scripts live in
  `docs/maintenance/rawrrness-bot/` (`bot-setup.md`, `bot-token.sh`,
  `start.sh`, `queue.sh`); the repository root keeps only `README.md` and
  `AGENTS.md`. See record 0018 for the layout and the rule-5 amendment.
- Branch-protection defaults (one approval, stale approvals dismissed on new
  pushes, admin bypass left unticked so humans keep a direct-push escape
  hatch) are recorded in `docs/maintenance/rawrrness-bot/bot-setup.md`.
- Transport: bot git operations use the installation token via the credential
  helper; human admin operations use human credentials.
- Enforcement: the naming convention lives in AGENTS.md (soft); the hard
  floor is branch protection on `master` (nothing lands without an approved
  human pull request). Native branch-name restriction is unavailable; a CI
  check on branch creation is an optional future addition.
- Host-level integration tests run on a real host or VM
  (`tested-host-vm/`), never in nested containers.

## Consequences

- The bot can never push to `master`; every change to the default branch
  passes human review.
- The pull request list stays free of experiments; branch clutter is bounded
  by verdict cleanup.
- The convention is soft enforcement on GitHub: a misbehaving bot creates
  clutter, and a future CI workflow can hard-enforce the prefix.
- The host-side blast radius is not bounded by this record: the bot process
  runs as the host user with full host privileges, so prompt injection or a
  bug can mean arbitrary code execution as that user. Mitigations are the
  GitHub-side guardrails plus zero-trust operation (run the bot where
  compromise hurts least); branch protection cannot bound this.
- Bot work is auditable under one identity; commits, comments and pull
  requests are attributable and separable from human work.
- Testing stays at the correct layer: `go test` and `test/fake` for unit and
  end-to-end-with-fakes, `test/host` on a real host or VM for Podman,
  systemd and cgroup behaviour.