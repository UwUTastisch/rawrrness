#!/usr/bin/env bash
# start.sh: bot entrypoint on the host machine. Verifies the rawrrness-bot
# harness config and the app's permission table, mints a token to prove it
# works, prints open work orders, then launches opencode. Any failure stops
# the run: nothing half-runs.
#
# Run it from the repository checkout the bot should work in: queue.sh
# derives the repository from that checkout's origin remote, and the bot
# pushes its branches from there. Without config, points at bot-setup.md
# instead of guessing.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CFG="${RAWRR_BOT_DIR:-$HOME/.config/rawrrness-bot}"

fail() { echo "start.sh: $*" >&2; exit 1; }

for cmd in openssl python3 curl git gh; do
  command -v "$cmd" > /dev/null 2>&1 || fail "required program not found: $cmd (bot-setup.md section 1)"
done
command -v opencode > /dev/null 2>&1 || fail "opencode not found on this host"

if [ ! -d "$CFG" ] || [ ! -r "$CFG/private-key.pem" ] || [ ! -r "$CFG/app_id" ]; then
  echo "start.sh: no bot config in $CFG (key or app_id missing)." >&2
  echo "start.sh: follow $HERE/bot-setup.md, sections 2 to 4, first." >&2
  exit 1
fi

# The required permission table (bot-setup.md section 2) and the selected
# scope must match before anything runs: a wrong set only surfaces mid-work,
# when a comment or label step fails. Extra permissions are marked as a
# warning, not fatal. start.sh is the gate; the verification loop proves it
# by hand.
"$HERE/bot-token.sh" inspect | tail -n +2 | python3 -c '
import json, sys
rec = json.load(sys.stdin)
perms = rec.get("permissions", {})
want = {"contents": "write", "pull_requests": "write", "metadata": "read", "issues": "write"}
bad = sorted(k for k, v in want.items() if perms.get(k) != v)
extra = sorted(set(perms) - set(want))
scope = rec.get("repository_selection")
if bad or scope != "selected":
    print("permissions wrong or missing: " + str(bad) + "; scope: " + str(scope),
          file=sys.stderr)
    sys.exit(1)
if extra:
    print("WARNING: extra permissions enabled: " + ", ".join(extra) +
          " — remove them when convenient (0017: never repository creation)",
          file=sys.stderr)
' || fail "app setup does not match bot-setup.md section 2; fix the app permissions (or reinstall) and rerun the verification loop"

"$HERE/bot-token.sh" token > /dev/null || fail "cannot mint an installation token"
echo "start.sh: harness ok, token minted."

echo "start.sh: open work orders:"
"$HERE/queue.sh" scan || fail "queue scan failed; see the error above"
echo
exec opencode "$@"
