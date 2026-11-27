#!/usr/bin/env bash
# config-check.sh - do read-only enforced opencode settings win over everything an agent can edit?
#
# The same keys are set in three places, the way a session would see them:
#   ~/.config/opencode/opencode.json   global  - writable by the agent (sessions/<id>/config)
#   /work/.opencode/opencode.json       project - writable by the agent (its repo)
#   /etc/opencode/opencode.json         system  - read-only, mounted by rawrr
# Each layer writes its own marker ("from-global", "from-project", "from-system") into
# "username", and "share" is "auto" in the writable layers but "disabled" in the system one.
# The script asks opencode for its resolved config in every way it knows, shows what each
# source returned, and searches the whole answer for the markers.
#
# Usage: ./config-check.sh [--image localhost/opencode-arch:latest] [--keep]
# The image must contain opencode (your earlier opencode-arch image works). No network needed.

set -uo pipefail
IMAGE="localhost/opencode-arch:latest" KEEP=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --image) IMAGE="$2"; shift 2 ;;
    --keep) KEEP=1; shift ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

if [[ -t 1 ]]; then G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; B=$'\e[1m'; N=$'\e[0m'; else G='' Y='' R='' B='' N=''; fi
FAILS=0 WARNS=0
pass() { echo "  ${G}PASS${N} $*"; }
warn() { echo "  ${Y}WARN${N} $*"; WARNS=$((WARNS + 1)); }
fail() { echo "  ${R}FAIL${N} $*"; FAILS=$((FAILS + 1)); }
info() { echo "       $*"; }
section() { echo; echo "${B}== $* ==${N}"; }
summary() {
  echo
  if (( FAILS > 0 )); then echo "${R}${B}${FAILS} FAIL${N}, ${WARNS} WARN"; exit 1
  elif (( WARNS > 0 )); then echo "${Y}${B}0 FAIL, ${WARNS} WARN${N}"
  else echo "${G}${B}All config checks passed.${N}"; fi
}

ID="rcc-$$"
DDIR="$HOME/.local/share/$ID"
cleanup() {
  podman rm -f -t 0 "$ID" >/dev/null 2>&1
  (( KEEP )) && { echo; info "--keep: left $DDIR (raw answers in $DDIR/out-*)"; return; }
  podman unshare rm -rf "$DDIR" 2>/dev/null || rm -rf "$DDIR"
}
trap cleanup EXIT INT TERM

# =====================================================================
section "Prerequisites"
# =====================================================================
command -v podman >/dev/null || { fail "podman missing"; summary; }
command -v jq >/dev/null && pass "jq found" || { fail "jq missing on the host"; summary; }
podman image exists "$IMAGE" && pass "image $IMAGE exists" \
  || { fail "image $IMAGE not found - build it, or pass --image <image with opencode>"; summary; }

mkdir -p "$DDIR/global" "$DDIR/project/.opencode" "$DDIR/system"
echo '{ "$schema": "https://opencode.ai/config.json", "username": "from-global",  "share": "auto" }' > "$DDIR/global/opencode.json"
echo '{ "$schema": "https://opencode.ai/config.json", "username": "from-project", "share": "auto" }' > "$DDIR/project/.opencode/opencode.json"
echo '{ "$schema": "https://opencode.ai/config.json", "username": "from-system",  "share": "disabled" }' > "$DDIR/system/opencode.json"

ENVS=(-e OPENCODE_DISABLE_MODELS_FETCH=1 -e OPENCODE_DISABLE_AUTOUPDATE=1 -e OPENCODE_DISABLE_FREE_MODELS=1)
OC='OC=$(command -v opencode || echo /root/.opencode/bin/opencode)'
VERSION="$(podman run --rm --network none --entrypoint sh "$IMAGE" -c "$OC; \$OC --version" 2>/dev/null | head -1)"
info "opencode version: ${VERSION:-unknown}"

# markers <file>: every "from-*" string anywhere in a JSON answer, plus every "share" value
markers() { jq -r '[.. | strings | select(test("^from-(global|project|system)$"))] | unique | join(",")' "$1" 2>/dev/null; }
shares()  { jq -r '[.. | objects | select(has("share")) | .share | tostring] | unique | join(",")' "$1" 2>/dev/null; }

# layers <file>: for an array answer, print one line per layer (index, marker, share, source path)
layers() {
  jq -r 'to_entries[] | [ (.key|tostring),
           ([.value | .. | strings | select(test("^from-"))] | first // "-"),
           ([.value | .. | objects | select(has("share")) | .share | tostring] | first // "-"),
           ([.value | .. | strings | select(test("^/|opencode\\.jsonc?$"))] | first // "-") ] | @tsv' "$1" 2>/dev/null
}
# winner <file>: marker of the LAST layer that carries one (later layers override earlier ones)
winner() { jq -r '[.[] | [.. | strings | select(test("^from-"))] | first // empty] | last // ""' "$1" 2>/dev/null; }
winner_share() { jq -r '[.[] | [.. | objects | select(has("share")) | .share | tostring] | first // empty] | last // ""' "$1" 2>/dev/null; }

# collect <label> <mount args...>: ask opencode in every way; print the best answer file
collect() {
  local label="$1"; shift
  local best="" f
  # 1. CLI: opencode debug config (if this version has it)
  f="$DDIR/out-$label-debug-config.json"
  podman run --rm --network none -w /work "${ENVS[@]}" "$@" --entrypoint sh "$IMAGE" \
    -c "$OC; \$OC debug config" > "$f" 2>/dev/null
  # 2. server API, several candidate paths
  podman rm -f -t 0 "$ID" >/dev/null 2>&1
  podman run -d --name "$ID" --network none -w /work "${ENVS[@]}" "$@" --entrypoint sh "$IMAGE" \
    -c "$OC; exec \$OC serve --hostname 127.0.0.1 --port 4096" >/dev/null 2>&1
  for _ in $(seq 20); do
    podman exec "$ID" curl -fsS -m 1 -o /dev/null http://127.0.0.1:4096/ 2>/dev/null && break
    podman exec "$ID" curl -sS -m 1 -o /dev/null http://127.0.0.1:4096/ 2>/dev/null && break
    sleep 1
  done
  for path in /config /api/config /global/config /config/resolved /api/v1/config; do
    f="$DDIR/out-$label-api${path//\//-}.json"
    podman exec "$ID" curl -fsS -m 3 "http://127.0.0.1:4096$path" > "$f" 2>/dev/null
  done
  podman rm -f -t 0 "$ID" >/dev/null 2>&1

  echo "  ${B}what each source returned ($label)${N}" >&2
  for f in "$DDIR"/out-"$label"-*.json; do
    local name="${f##*/out-$label-}"; name="${name%.json}"
    if jq -e . "$f" >/dev/null 2>&1; then
      info "$name: JSON, top-level keys: $(jq -r 'if type=="object" then (keys|.[0:12]|join(" ")) else type end' "$f"), markers: $(markers "$f")" >&2
      [[ -z "$best" && -n "$(markers "$f")" ]] && best="$f"
    else
      info "$name: $( [[ -s "$f" ]] && echo "not JSON ($(head -c 60 "$f" | tr '\n' ' '))" || echo "nothing")" >&2
    fi
  done
  echo "$best"
}

# =====================================================================
section "With /etc/opencode (all three layers)"
# =====================================================================
ALL="$(collect all -v "$DDIR/global:/root/.config/opencode:z" -v "$DDIR/project:/work:z" -v "$DDIR/system:/etc/opencode:ro,z")"
if [[ -z "$ALL" ]]; then
  fail "no source returned a config containing our markers"
  info "re-run with --keep and look at $DDIR/out-*; or tell me what 'opencode --help' lists"
  summary
fi
M="$(markers "$ALL")"; S="$(shares "$ALL")"
info "answer used: ${ALL##*/}   markers: $M   share: $S"
if jq -e 'type == "array"' "$ALL" >/dev/null 2>&1; then
  echo "  ${B}layers in load order (later ones override earlier ones)${N}"
  info "#  marker        share     source"
  layers "$ALL" | while IFS=$'\t' read -r i m sh src; do info "$i  $m  $sh  $src"; done
  M="$(winner "$ALL")"; S="$(winner_share "$ALL")"
  info "=> effective: username = $M, share = $S"
fi
[[ "$M" == from-system ]] && pass "/etc/opencode (read-only) beats the global and the project config" \
  || fail "the system config does not win (effective: ${M:-<unset>})"
[[ "$S" == disabled ]] && pass "an agent can't re-enable sharing via its writable configs" \
  || fail "effective share = ${S:-<unset>} - an agent could change an enforced setting"

# =====================================================================
section "Control: without /etc/opencode"
# =====================================================================
CTRL="$(collect ctrl -v "$DDIR/global:/root/.config/opencode:z" -v "$DDIR/project:/work:z")"
M2="$( [[ -n "$CTRL" ]] && markers "$CTRL")"
if [[ -n "$CTRL" ]] && jq -e 'type == "array"' "$CTRL" >/dev/null 2>&1; then
  layers "$CTRL" | while IFS=$'\t' read -r i m sh src; do info "$i  $m  $sh  $src"; done
  M2="$(winner "$CTRL")"
fi
info "effective: ${M2:-<none>}"
[[ "$M2" == from-project ]] && pass "without it, the project config wins (so the test is meaningful)" \
  || warn "control run gave '${M2:-<none>}' instead of from-project"

summary
