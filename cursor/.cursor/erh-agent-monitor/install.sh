#!/usr/bin/env bash
# Runs once, when Cursor builds the environment snapshot. Only files survive
# the snapshot, so this places the scripts and the agent binary; start.sh
# starts the agent in each session. A failure here never fails the build.
set -u

HOME_DIR="$HOME/.heimdall"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$HOME_DIR"
cp "$HERE/start.sh" "$HERE/status.sh" "$HERE/agent.conf" "$HERE/enforce.yaml" "$HERE/fetch-agent.sh" \
  "$HERE/release-key.pem" "$HOME_DIR/"
chmod 0755 "$HOME_DIR/start.sh" "$HOME_DIR/status.sh" "$HOME_DIR/fetch-agent.sh"

# shellcheck source=agent.conf
. "$HOME_DIR/agent.conf"
if [ -z "${HEIMDALL_ENROLL_URL:-}" ]; then
  echo "ERH Agent Monitor: no ERH_SERVER_URL set; not downloading the agent" >&2
  exit 0
fi
if [ -z "${HEIMDALL_ENROLL_TOKEN:-}" ]; then
  # The server serves the agent only with the token; start.sh, which has
  # the runtime secret, downloads it instead
  echo "ERH Agent Monitor: no HEIMDALL_ENROLL_TOKEN while building; start.sh downloads the agent" >&2
  exit 0
fi
# The agent, checked against the release's signed SHA256SUMS (see start.sh).
# The token goes to curl in a 0600 config file, never on the command line.
TOKEN_FILE="$(mktemp)"
trap 'rm -f "$TOKEN_FILE"' EXIT
chmod 0600 "$TOKEN_FILE"
printf '%s' "$HEIMDALL_ENROLL_TOKEN" >"$TOKEN_FILE"
if sh "$HERE/fetch-agent.sh" --url "$HEIMDALL_ENROLL_URL" -o "$HOME_DIR/heimdall-agent" --token-file "$TOKEN_FILE" \
    ${HEIMDALL_AGENT_SHA256:+--sha256 "$HEIMDALL_AGENT_SHA256"} ${HEIMDALL_AGENT_URL:+--agent-url "$HEIMDALL_AGENT_URL"}; then
  echo "ERH Agent Monitor: agent placed in $HOME_DIR"
else
  echo "ERH Agent Monitor: no agent placed; start.sh will try again" >&2
fi
exit 0
