#!/usr/bin/env bash
# queue.sh: list open bot work orders (usage: queue.sh scan).
# A work order is an open issue with the trigger label AND a trusted command
# comment hard-matching the command prefix; the label is the single source
# of truth (no answered index). Trusted authors: repo owner, the bot,
# $RAWRR_BOT_DIR/trusted-users; everyone else's comments never reach output.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CFG="${RAWRR_BOT_DIR:-$HOME/.config/rawrrness-bot}"
LABEL="bot-request"          # the trigger label is fixed (bot-setup naming table)
CMD_PREFIX="rawrrness-bot:"  # the command prefix is fixed (same)

if [ ! -d "$CFG" ] || [ ! -r "$CFG/private-key.pem" ] || [ ! -r "$CFG/app_id" ]; then
  echo "queue.sh: no bot config in $CFG; see $HERE/bot-setup.md sections 2 to 4." >&2
  exit 1
fi

# The repo is the checkout this script lives in, via its origin remote.
REPO=$(git -C "$HERE/../../.." remote get-url origin 2>/dev/null |
       sed -E 's#^(https?://[^/]+/|git@[^:]+:|ssh://git@[^/]+/)##; s#\.git$##') || REPO=""
case "$REPO" in
  */*) ;;
  *) echo "queue.sh: cannot determine the repository from origin; run inside a checkout." >&2; exit 1 ;;
esac

TOKEN=$("$HERE/bot-token.sh" token) || { echo "queue.sh: cannot mint a token; see bot-setup.md." >&2; exit 1; }
SLUG=$("$HERE/bot-token.sh" whoami) || { echo "queue.sh: cannot read the app slug; see bot-setup.md." >&2; exit 1; }

RAWRR_BOT_TOKEN="$TOKEN" RAWRR_BOT_SLUG="$SLUG" \
RAWRR_BOT_DIR="$CFG" RAWRR_BOT_REPO="$REPO" \
RAWRR_BOT_LABEL="$LABEL" RAWRR_BOT_CMD="$CMD_PREFIX" \
python3 - <<'PY'
import json
import os
import sys
import urllib.error
import urllib.request

API = "https://api.github.com/"

def api(path):
    req = urllib.request.Request(
        API + path,
        headers={
            "Authorization": "Bearer " + os.environ["RAWRR_BOT_TOKEN"],
            "Accept": "application/vnd.github+json",
        },
    )
    try:
        with urllib.request.urlopen(req) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as err:
        detail = err.read().decode("utf-8", "replace")[:200]
        raise SystemExit(f"queue.sh: GitHub API error {err.code} for /{path}: {detail}")
    except urllib.error.URLError as err:
        raise SystemExit(f"queue.sh: GitHub API unreachable ({err.reason})")

bot_login = os.environ["RAWRR_BOT_SLUG"] + "[bot]"
repo = os.environ["RAWRR_BOT_REPO"]
owner = api(f"repos/{repo}")["owner"]["login"]
trusted = {bot_login, owner}
extra = os.path.join(os.environ["RAWRR_BOT_DIR"], "trusted-users")
if os.path.exists(extra):
    with open(extra) as fh:
        trusted |= {line.strip() for line in fh if line.strip()}

label = os.environ["RAWRR_BOT_LABEL"]
prefix = os.environ["RAWRR_BOT_CMD"]

query = f"repos/{repo}/issues?labels={label}&state=open&per_page=100"
issues = api(query)  # first page only (100): the scale this queue expects
if len(issues) == 100:
    print("queue.sh: warning: queue exceeds one page (100); "
          "later items were not scanned", file=sys.stderr)
for issue in issues:
    if "pull_request" in issue:
        continue  # pull requests are not work orders
    number = str(issue["number"])
    comments = api(f"repos/{repo}/issues/{number}/comments?per_page=100")
    thread = [(c["user"]["login"], c["body"]) for c in comments
              if c["user"]["login"] in trusted]
    command = None
    for _, body in thread:
        if body.startswith(prefix):
            command = body[len(prefix):].strip()
    if command is None:
        continue  # the label alone is not a work order; the command is
    print(f"issue #{number}")
    print(f"    command: {command}")
    print("    trusted discussion:")
    for login, body in thread:
        print(f"    [{login}] {body}")
PY
