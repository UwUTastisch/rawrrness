#!/usr/bin/env bash
# Installs opencode v2 to /usr/local/bin. /root is a mount at runtime, so nothing may stay there.
# Set OPENCODE_VERSION as a build argument to pin a version (passed on by `make images`).
set -euo pipefail
if [[ -n "${OPENCODE_VERSION:-}" ]]; then
  curl -fsSL https://opencode.ai/v2/install | bash -s -- --version "${OPENCODE_VERSION}"
else
  curl -fsSL https://opencode.ai/v2/install | bash
fi
bin="$(find /root/.opencode /root/.local/bin -type f -name opencode -perm -u+x 2>/dev/null | head -n 1)"
[[ -n "${bin}" ]] || { echo "opencode binary not found after install" >&2; exit 1; }
install -m 755 "${bin}" /usr/local/bin/opencode
rm -rf /root/.opencode /root/.cache
opencode --version
