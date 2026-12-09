#!/usr/bin/env bash
# Session entrypoint: relays sockets back to 127.0.0.1 ports, discovers the models,
# prepares the repo, runs TASK.md if there is one, then serves opencode on 127.0.0.1:4096.
# Environment comes from the Quadlet unit (see internal/plan): RAWRR_*.
set -euo pipefail

log() { echo "[rawrr-entrypoint] $*" >&2; }

# Model servers: 127.0.0.1:<port> -> /run/rawrr/relay/llm-<port>.sock -> forwarder -> host.
for port in ${RAWRR_RELAYS:-}; do
  socat "TCP-LISTEN:${port},bind=127.0.0.1,fork,reuseaddr" "UNIX-CONNECT:/run/rawrr/relay/llm-${port}.sock" &
done
# Published ports: forwarder -> /run/rawrr/relay/port-<port>.sock -> 127.0.0.1:<port>.
for port in ${RAWRR_PORTS:-}; do
  socat "UNIX-LISTEN:/run/rawrr/relay/port-${port}.sock,fork,mode=660,unlink-early" "TCP:127.0.0.1:${port}" &
done

servers=()
for port in ${RAWRR_LLM_PORTS:-}; do
  servers+=("llm-${port}=http://127.0.0.1:${port}/v1")
done
if (( ${#servers[@]} > 0 )); then
  LLM_SERVERS="$(IFS=,; echo "${servers[*]}")" /usr/local/lib/rawrr/discover-models.sh \
    || log "WARN: no model found; opencode starts without one"
else
  log "network=${RAWRR_NETWORK:-none}: no model servers configured"
fi

git config --global user.name "${RAWRR_ID}"
git config --global user.email "${RAWRR_ID}@rawrr.local"
git config --global init.defaultBranch main
checkout="/workspace/${RAWRR_PROJECT}"
if [[ "${RAWRR_REPO}" != none && ! -d "${checkout}/.git" ]]; then
  git clone --quiet /srv/repo.git "${checkout}" || log "WARN: clone of /srv/repo.git failed"
  if [[ "${RAWRR_REPO}" == ro && -d "${checkout}/.git" ]]; then
    git -C "${checkout}" remote add outbox /shared/outbox.git
  fi
fi

cd "/workspace"
[[ -d "${checkout}" ]] && cd "${checkout}"

# 4096 is attr.WebPort in the Go code; rawrr always publishes it.
opencode serve --hostname 127.0.0.1 --port 4096 &
server=$!

# A head can hand a child its first task: /shared/TASK.md. The answer goes to /shared/RESULT.md.
if [[ -f /shared/TASK.md && ! -e /shared/RESULT.md ]]; then
  # Wait until the server answers before running the task (issue #9): under boot-time
  # contention opencode run exits at once when 4096 is not up yet, and the task dies
  # before it started. Bounded at about two minutes; then run anyway — a task that
  # cannot run should fail into RESULT.failed.md, not hang. If the server process
  # itself died (crash at startup), stop waiting at once instead of burning the bound.
  log "waiting for the server on 127.0.0.1:4096 (up to ~2m)"
  ready=no
  died=no
  for ((i = 0; i < 40; i++)); do
    kill -0 "${server}" 2>/dev/null || { log "server died; not waiting"; died=yes; break; }
    if curl -s -o /dev/null --max-time 2 "http://127.0.0.1:4096/"; then
      ready=yes
      break
    fi
    sleep 1
  done
  if [[ "${ready}" != "yes" && "${died}" != "yes" ]]; then
    log "WARN: server not ready within ~2m; running the task anyway"
  fi
  log "running /shared/TASK.md"
  if opencode run "$(cat /shared/TASK.md)" > /shared/RESULT.md.part 2> /shared/run.log; then
    mv /shared/RESULT.md.part /shared/RESULT.md
  else
    mv /shared/RESULT.md.part /shared/RESULT.failed.md
    log "task failed, see /shared/run.log"
  fi
fi

wait "${server}"
