#!/usr/bin/env bash
# Writes the models your servers report into ~/.config/opencode/opencode.json (providers
# "llm-<port>"). Other settings in that file are kept, so an agent's own changes survive.
# Runs on every session start: restart the session to pick up new or changed models.
set -euo pipefail

# id=baseURL pairs, comma-separated. The id becomes the provider ID in opencode.
LLM_SERVERS="${LLM_SERVERS:?set by entrypoint.sh}"
OUT_CONFIG="${OUT_CONFIG:-/root/.config/opencode/opencode.json}"
# How long to wait per server. opencode starts only after discovery, so a server that is down
# delays the web UI by this much; one that is still loading its model gets this long to finish.
WAIT_SECS="${LLM_WAIT_SECS:-10}"
DEFAULT_OUTPUT_LIMIT="${DEFAULT_OUTPUT_LIMIT:-32768}"
DEFAULT_CONTEXT="${DEFAULT_CONTEXT:-131072}"

log() { echo "[discover-models] $*" >&2; }

fetch() { curl -fsS --max-time 5 "$1" 2>/dev/null; }

providers='{}'
IFS=',' read -ra entries <<< "$LLM_SERVERS"
for entry in "${entries[@]}"; do
  id="${entry%%=*}"
  url="${entry#*=}"; url="${url%/}"
  root="${url%/v1}"

  models_json=""
  for ((i = 0; i < WAIT_SECS; i += 2)); do
    if models_json="$(fetch "$url/models")" && jq -e '.data | length > 0' <<< "$models_json" >/dev/null 2>&1; then
      break
    fi
    models_json=""
    sleep 2
  done
  if [[ -z "$models_json" ]]; then
    log "WARN: $id ($url) not reachable or no models after ${WAIT_SECS}s - skipping"
    continue
  fi

  # llama.cpp exposes the real runtime context and vision support on /props (optional).
  props_json="$(fetch "$root/props" || echo '{}')"
  jq -e . <<< "$props_json" >/dev/null 2>&1 || props_json='{}'

  provider="$(jq -n \
    --arg id "$id" --arg url "$url" \
    --argjson models "$models_json" --argjson props "$props_json" \
    --argjson out "$DEFAULT_OUTPUT_LIMIT" --argjson ctx "$DEFAULT_CONTEXT" '
    ($props.default_generation_settings.n_ctx // $props.n_ctx // null) as $runtime_ctx
    | (if ($props.modalities.vision // false) then ["text", "image"] else ["text"] end) as $input
    | {
        name: "\($id) (\($url))",
        package: "@opencode/ai/providers/openai-compatible",
        settings: { baseURL: $url },
        models: ($models.data | map({
          # opencode model key: safe slug; the real server-side ID goes in modelID
          key: (.id | ascii_downcase | gsub("[^a-z0-9._-]+"; "-") | gsub("^-+|-+$"; "")),
          value: {
            modelID: .id,
            name: .id,
            capabilities: { tools: true, input: $input, output: ["text"] },
            limit: {
              context: ($runtime_ctx // .meta.n_ctx_train // .context_length // .max_model_len // $ctx),
              output: $out
            },
            cost: { input: 0, output: 0, cache: { read: 0, write: 0 } }
          }
        }) | from_entries)
      }')"

  providers="$(jq --arg id "$id" --argjson p "$provider" '. + {($id): $p}' <<< "$providers")"
  log "$id: $(jq -r '.models | keys | join(", ")' <<< "$provider")"
done

if [[ "$providers" == '{}' ]]; then
  log "no model server reachable"
  exit 1
fi

current='{}'
[[ -s "$OUT_CONFIG" ]] && jq -e 'type == "object"' "$OUT_CONFIG" >/dev/null 2>&1 && current="$(cat "$OUT_CONFIG")"

# Default model: $RAWRR_MODEL if set, else the configured one while it still exists,
# else the first discovered.
first_model="$(jq -r 'to_entries[0] | "\(.key)/\(.value.models | keys[0])"' <<< "$providers")"

mkdir -p "$(dirname "$OUT_CONFIG")"
jq -n --argjson cur "$current" --argjson providers "$providers" \
      --arg first "$first_model" --arg wanted "${RAWRR_MODEL:-}" '
  ($cur.providers // {} | with_entries(select(.key | startswith("llm-") | not))) as $others
  | $cur
  + { "$schema": "https://opencode.ai/config.json" }
  + { providers: ($others + $providers) }
  + { model: (($cur.model // "") as $m | ($m | split("/")) as $p
      | if $wanted != "" then $wanted
        elif $m != "" and (($p[0] | startswith("llm-") | not) or $providers[$p[0]].models[$p[1]] != null) then $m
        else $first end) }
  ' > "$OUT_CONFIG.tmp"
mv "$OUT_CONFIG.tmp" "$OUT_CONFIG"
log "wrote $OUT_CONFIG (default model: $(jq -r .model "$OUT_CONFIG"))"
