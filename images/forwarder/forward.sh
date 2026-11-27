#!/usr/bin/env bash
# Forwarder: /relay/llm-<port>.sock -> host 127.0.0.1:<port> (pasta -T maps it), and
# TLS on <outer> (published by Podman) -> /relay/port-<inner>.sock -> the session.
# LLM_PORTS="8080 9000"  PUBLISH="18001:4096 18002:3000"  (set by the Quadlet unit)
set -euo pipefail

for port in ${LLM_PORTS:-}; do
  socat "UNIX-LISTEN:/relay/llm-${port}.sock,fork,mode=660,unlink-early" "TCP:127.0.0.1:${port}" &
done
for pair in ${PUBLISH:-}; do
  outer="${pair%%:*}" inner="${pair#*:}"
  socat "OPENSSL-LISTEN:${outer},cert=/tls/cert.pem,key=/tls/key.pem,verify=0,fork,reuseaddr" \
    "UNIX-CONNECT:/relay/port-${inner}.sock" &
done

if [[ -z "$(jobs -p)" ]]; then
  exec sleep infinity # nothing to forward; stay up so the session can start
fi
# If any relay dies, exit so systemd restarts the forwarder (and with it, the session).
wait -n
echo "[forward] a relay stopped; exiting" >&2
exit 1
