#!/usr/bin/env bash
# Installs opencode v2 to /usr/local/bin. /root is a mount at runtime, so nothing may stay there.
# Set OPENCODE_VERSION as a build argument to pin a version (passed on by `make images`).
set -euo pipefail
if [[ -n "${OPENCODE_VERSION:-}" ]]; then
  curl -fsSL https://opencode.ai/v2/install | bash -s -- --version "${OPENCODE_VERSION}"
else
  curl -fsSL https://opencode.ai/v2/install | bash
fi

# The installer puts the binary into the home folder; it may be a symlink to the real file.
bin=""
for candidate in /root/.opencode/bin/opencode /root/.local/bin/opencode; do
  if [[ -x "${candidate}" ]]; then
    bin="${candidate}"
    break
  fi
done
if [[ -z "${bin}" ]]; then
  echo "install-opencode: binary not found; the installer wrote:" >&2
  find /root -maxdepth 4 -name 'opencode*' >&2 || true
  exit 1
fi
install -m 755 "$(readlink -f "${bin}")" /usr/local/bin/opencode
rm -rf /root/.opencode /root/.cache
opencode --version
