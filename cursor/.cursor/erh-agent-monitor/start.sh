#!/usr/bin/env bash
# Runs every time a Cursor cloud agent boots. Enrolls this session with your
# ERH Agent Monitor server and runs the agent in the background for the life
# of the VM. Cursor's VMs have no systemd, so the agent runs in the
# foreground of its own session instead of as a service. Never blocks or
# fails the boot.
set -u

HOME_DIR="${HEIMDALL_HOME:-$HOME/.heimdall}"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$HOME_DIR"
LOG="$HOME_DIR/start.log"
exec >>"$LOG" 2>&1

# The agent loads eBPF programs, so it needs root. Cursor runs start as the
# ubuntu user with passwordless sudo.
if [ "$(id -u)" -ne 0 ]; then
  # This checkout's scripts, not the snapshot's copies, which date from the
  # last environment build
  cp "$HERE/status.sh" "$HERE/agent.conf" "$HERE/enforce.yaml" "$HOME_DIR/" 2>/dev/null || true
  exec sudo -n -E HEIMDALL_HOME="$HOME_DIR" bash "$0" "$@"
fi
echo "== $(date -u +%FT%TZ) ERH Agent Monitor start"

# The hook can fire twice at once: one start at a time, or both would enroll
# and the session would show up as two hosts. Only starts hold the lock,
# never the agent: an agent holding it (for example in a VM snapshot) would
# keep every later start out. A second start waits for the first, then finds
# its agent running.
exec 9>/var/tmp/heimdall-start.lock
if ! flock -w 120 9; then
  echo "another start still holds the lock after 120s: not starting"
  exit 0
fi

# shellcheck source=agent.conf
. "$HERE/agent.conf"
if [ -z "${HEIMDALL_ENROLL_TOKEN:-}" ]; then
  echo "no HEIMDALL_ENROLL_TOKEN secret: not starting the agent"
  exit 0
fi
if [ -z "${HEIMDALL_ENROLL_URL:-}" ] || [ -z "${HEIMDALL_AGENT_URL:-}" ]; then
  echo "no ERH_SERVER_URL set: not starting the agent"
  exit 0
fi

WORK=/var/tmp/heimdall
OLD_PID="$(cat "$WORK/agent.pid" 2>/dev/null)"
# pids are reused: only our agent's executable counts as running
if [ -n "$OLD_PID" ] && [ "$(readlink "/proc/$OLD_PID/exe" 2>/dev/null)" = "$WORK/heimdall-agent" ]; then
  echo "agent already running (pid $OLD_PID)"
  exit 0
fi
install -d -m 0700 "$WORK" "$WORK/state"

AGENT="$HOME_DIR/heimdall-agent"
# A cached copy is used only if it matches the pin (no output either way)
if [ ! -f "$AGENT" ] || ! echo "$HEIMDALL_AGENT_SHA256  $AGENT" | sha256sum -c --status 2>/dev/null; then
  # The server serves the agent only with the enrollment token: a header in
  # a curl config file, never on the command line or in the URL
  (umask 077; printf 'header = "Authorization: Bearer %s"\n' "$(printf '%s' "$HEIMDALL_ENROLL_TOKEN" | tr -cd 'A-Za-z0-9_-')" >"$WORK/curl-auth")
  curl -fsSL --retry 3 -K "$WORK/curl-auth" -o "$WORK/heimdall-agent" "$HEIMDALL_AGENT_URL" || { rm -f "$WORK/curl-auth"; echo "agent download failed"; exit 0; }
  rm -f "$WORK/curl-auth"
  AGENT="$WORK/heimdall-agent"
  echo "$HEIMDALL_AGENT_SHA256  $AGENT" | sha256sum -c --quiet || { echo "agent sha256 mismatch: not running it"; exit 0; }
  chmod 0755 "$AGENT"
else
  # Run it from $WORK, so status.sh and the check above recognise it
  install -m 0755 "$AGENT" "$WORK/heimdall-agent" && AGENT="$WORK/heimdall-agent"
fi

# Labels for the dashboard. Every Cursor VM is called "cursor", so give this
# one a per-session hostname (it lives in the session's own UTS namespace).
REPO="$(git -C "${CURSOR_WORKSPACE:-$PWD}" config --get remote.origin.url 2>/dev/null | sed -E 's#^.*[:/]([^/:]+/[^/]+)$#\1#; s#\.git$##')"
SESSION="$(date -u +%Y%m%dT%H%M%S)-$(head -c3 /dev/urandom | od -An -tx1 | tr -d ' \n')"
if hostname "cursor-$SESSION" 2>/dev/null; then
  # So sudo and others can still resolve the host's own name
  grep -q "cursor-$SESSION" /etc/hosts || echo "127.0.1.1 cursor-$SESSION" >>/etc/hosts
fi
tag() { printf '%s' "$1" | tr -c 'A-Za-z0-9_.:/@-' '-' | cut -c1-64; }
cat >"$WORK/tags" <<EOF
vendor=cursor
repo=$(tag "${REPO:-unknown}")
session=$(tag "$SESSION")
EOF

# Sandboxes can run root with every capability but without the kernel's
# pseudo filesystems (tracefs, securityfs, bpffs), and the sensor needs them:
# tracepoints, the LSM list, pinned maps. Mount the missing ones; on a normal
# host they're all there already.
for spec in "tracefs /sys/kernel/tracing" "securityfs /sys/kernel/security" "bpf /sys/fs/bpf" "debugfs /sys/kernel/debug"; do
  set -- $spec
  if [ -d "$2" ] && ! grep -qs " $2 $1 " /proc/self/mounts; then
    if mount -t "$1" -o nosuid,nodev,noexec none "$2" 2>/dev/null; then echo "mounted $1 at $2"; else echo "could not mount $1 at $2"; fi
  fi
done

# The token is handed over in a 0600 file, never as an argument; the agent
# deletes the file once it has enrolled.
umask 077
printf '%s' "$HEIMDALL_ENROLL_TOKEN" >"$WORK/enroll-token"

EXTRA=()
# Demo extras (ERH_DEMO=1 in agent.conf or Cursor's dashboard): decoy
# credentials for the session's user (any read is a critical finding) and
# the local enforcement policy in enforce.yaml.
if [ "${ERH_DEMO:-0}" = 1 ]; then
  U_HOME="$(getent passwd "${SUDO_USER:-$(id -un)}" | cut -d: -f6)"
  "$AGENT" --state-dir "$WORK/state" canary install --home "${U_HOME:-$HOME}" || true
  [ -f "$HERE/enforce.yaml" ] && EXTRA+=(-e "$HERE/enforce.yaml")
fi
# Behind a TLS-inspecting proxy: trust its CA bundle for HTTPS to the server
if [ -n "${SSL_CERT_FILE:-}" ] && [ -f "$SSL_CERT_FILE" ]; then
  EXTRA+=(--https-ca-file "$SSL_CERT_FILE")
fi
PROXY_ENV=()
for v in HTTPS_PROXY https_proxy HTTP_PROXY http_proxy NO_PROXY no_proxy; do
  [ -n "${!v:-}" ] && PROXY_ENV+=("$v=${!v}")
done

cd "$WORK"
# 9>&-: the agent doesn't inherit the start lock
setsid env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME="$WORK" NO_COLOR=1 "${PROXY_ENV[@]}" \
  "$AGENT" \
  --state-dir "$WORK/state" \
  --control-socket "$WORK/agent.sock" \
  --tags-file "$WORK/tags" \
  --env-file "$WORK/agent.env" \
  --enroll-url "$HEIMDALL_ENROLL_URL" \
  --enroll-token-file "$WORK/enroll-token" \
  "${EXTRA[@]}" \
  >"$WORK/agent.log" 2>&1 </dev/null 9>&- &
echo $! >"$WORK/agent.pid"
echo "agent started (pid $!, session $SESSION)"

for _ in $(seq 1 60); do
  if grep -q "Agent is running" "$WORK/agent.log" 2>/dev/null; then
    echo "agent is running"
    exit 0
  fi
  if ! kill -0 "$(cat "$WORK/agent.pid")" 2>/dev/null; then
    rm -f "$WORK/enroll-token"
    echo "agent exited:"
    tail -20 "$WORK/agent.log"
    exit 0
  fi
  sleep 1
done
echo "agent still starting after 60s; see $WORK/agent.log"
exit 0
