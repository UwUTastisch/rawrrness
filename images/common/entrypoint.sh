#!/usr/bin/env bash
# Session entrypoint: relays sockets back to 127.0.0.1 ports, discovers the models,
# prepares the repo, runs TASK.md if there is one, then serves opencode on 127.0.0.1:4096.
# With RAWRR_EXIT_AFTER_TASK=yes (the default for children) a task's answer on disk ends
# the session. Environment comes from the Quadlet unit (see internal/plan): RAWRR_*.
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
  log "running /shared/TASK.md"
  if opencode run "$(cat /shared/TASK.md)" > /shared/RESULT.md.part 2> /shared/run.log; then
    mv /shared/RESULT.md.part /shared/RESULT.md
  else
    mv /shared/RESULT.md.part /shared/RESULT.failed.md
    log "task failed, see /shared/run.log"
  fi
  # A child is a one-shot worker (decision 0015): once the answer is on disk — success
  # or failure — exit, so the container stops and memory is released (issues #7, #8).
  # The attribute comes from the plan; a child can ask to keep serving with
  # "exit-after-task": false. A session without a task keeps serving either way.
  if [[ "${RAWRR_EXIT_AFTER_TASK:-no}" == "yes" ]]; then
    log "task delivered; exiting (exit-after-task)"
    kill "${server}" 2>/dev/null || true
    exit 0
  fi
fi

wait "${server}"
