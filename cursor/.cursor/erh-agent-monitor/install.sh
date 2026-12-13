#!/usr/bin/env bash
# Runs once, when Cursor builds the environment snapshot. Only files survive
# the snapshot, so this places the scripts and the agent binary; start.sh
# starts the agent in each session. A failure here never fails the build.
set -u

HOME_DIR="$HOME/.heimdall"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$HOME_DIR"
cp "$HERE/start.sh" "$HERE/status.sh" "$HERE/agent.conf" "$HERE/enforce.yaml" "$HOME_DIR/"
chmod 0755 "$HOME_DIR/start.sh" "$HOME_DIR/status.sh"

# shellcheck source=agent.conf
. "$HOME_DIR/agent.conf"
if [ -z "${HEIMDALL_AGENT_URL:-}" ]; then
  echo "ERH Agent Monitor: no ERH_SERVER_URL set; not downloading the agent" >&2
  exit 0
fi
if curl -fsSL --retry 3 -o "$HOME_DIR/heimdall-agent.tmp" "$HEIMDALL_AGENT_URL" &&
   echo "$HEIMDALL_AGENT_SHA256  $HOME_DIR/heimdall-agent.tmp" | sha256sum -c --quiet; then
  mv "$HOME_DIR/heimdall-agent.tmp" "$HOME_DIR/heimdall-agent"
  chmod 0755 "$HOME_DIR/heimdall-agent"
  echo "ERH Agent Monitor: agent placed in $HOME_DIR"
else
  rm -f "$HOME_DIR/heimdall-agent.tmp"
  echo "ERH Agent Monitor: agent download failed; start.sh will try again" >&2
fi
exit 0
