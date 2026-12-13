#!/usr/bin/env bash
# Runs every time a Claude Code on the web session starts or resumes (the
# SessionStart hook in .claude/settings.json). Enrolls this session with your
# ERH Agent Monitor server and runs the agent in the background for the life
# of the VM. The sandbox has no systemd, so the agent runs in its own
# session instead of as a service. Never blocks or fails the session.
set -u

HOME_DIR="${HEIMDALL_HOME:-$HOME/.heimdall}"
HERE="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$HOME_DIR"
LOG="$HOME_DIR/start.log"
# The SessionStart hook's input names the Claude Code session: a resumed
# session keeps its host, a new one gets its own. Read it once, before sudo.
if [ -z "${HEIMDALL_CLAUDE_SESSION+x}" ]; then
  HEIMDALL_CLAUDE_SESSION=""
  if [ ! -t 0 ]; then
    HEIMDALL_CLAUDE_SESSION="$(timeout 2 cat 2>/dev/null | sed -n 's/.*"session_id"[[:space:]]*:[[:space:]]*"\([A-Za-z0-9_.-]*\)".*/\1/p' | head -1)"
  fi
  export HEIMDALL_CLAUDE_SESSION
fi
exec >>"$LOG" 2>&1

# The agent loads eBPF programs, so it needs root. When the hook runs as an
# ordinary user, become root with passwordless sudo.
if [ "$(id -u)" -ne 0 ]; then
  # This checkout's scripts, not the snapshot's copies, which date from the
  # last environment build
  cp "$HERE/status.sh" "$HERE/agent.conf" "$HERE/fetch-agent.sh" "$HERE/release-key.pem" "$HOME_DIR/" 2>/dev/null || true
  exec sudo -n -E HEIMDALL_HOME="$HOME_DIR" HEIMDALL_CLAUDE_SESSION="$HEIMDALL_CLAUDE_SESSION" bash "$0" "$@"
fi
echo "== $(date -u +%FT%TZ) ERH Agent Monitor start"

# The hook can fire twice at once: one start at a time, or both would enroll
# and the session would show up as two hosts. Only starts hold the lock,
# never the agent: Claude Code snapshots the environment after its build and
# restores it for each session, and an agent holding the lock in the
# snapshot would keep every session's start out. A second start waits for
# the first, then finds its agent running.
exec 9>/var/tmp/heimdall-start.lock
if ! flock -w 120 9; then
  echo "another start still holds the lock after 120s: not starting"
  exit 0
fi

# Seconds between the wall clock and the time since boot. A VM restored from
# a snapshot keeps its boot and its processes, but its wall clock jumps to
# now: the offset grows by however long the snapshot sat.
clock_offset() { awk -v now="$(date +%s)" '{ printf "%d\n", now - $1 }' /proc/uptime; }
restored_since() { # restored_since <offset recorded at start>
  local d=$(( $(clock_offset) - $1 ))
  [ "${d#-}" -gt 60 ]
}

# shellcheck source=agent.conf
. "$HERE/agent.conf"
if [ -z "${HEIMDALL_ENROLL_TOKEN:-}" ]; then
  echo "no HEIMDALL_ENROLL_TOKEN secret: not starting the agent"
  exit 0
fi
if [ -z "${HEIMDALL_ENROLL_URL:-}" ]; then
  echo "no ERH_SERVER_URL set: not starting the agent"
  exit 0
fi

WORK=/var/tmp/heimdall
OLD_PID="$(cat "$WORK/agent.pid" 2>/dev/null)"
if [ -n "$OLD_PID" ] && [ "$(readlink "/proc/$OLD_PID/exe" 2>/dev/null)" = "$WORK/heimdall-agent" ]; then
  if restored_since "$(cat "$WORK/clock-offset" 2>/dev/null || clock_offset)"; then
    # The agent was started while the environment was built and came back
    # with the snapshot: enrolled as the build VM, with that VM's proxy
    # settings, so it never reconnects. Start this session's own.
    echo "environment restored from a snapshot: replacing the build's agent (pid $OLD_PID)"
    WATCHER="$(cat "$WORK/watcher.pid" 2>/dev/null)"
    [ -n "$WATCHER" ] && [ "$WATCHER" != "$$" ] && kill "$WATCHER" 2>/dev/null
    kill "$OLD_PID" 2>/dev/null
    for _ in $(seq 1 20); do kill -0 "$OLD_PID" 2>/dev/null || break; sleep 0.5; done
    kill -9 "$OLD_PID" 2>/dev/null
    rm -rf "$WORK/state" "$WORK/agent.sock" "$WORK/agent.pid"
  else
    echo "agent already running (pid $OLD_PID)"
    exit 0
  fi
fi
# Nothing of ours is running. A resumed session boots a fresh VM that keeps
# /var/tmp, so the files of its last agent are here: start that host again.
# Anything else (a session started from the environment's snapshot, where
# they are the build VM's) enrolls a host of its own.
PREV_SESSION="$(cat "$WORK/claude-session" 2>/dev/null)"
RESUME_LABEL=""
if [ -n "$HEIMDALL_CLAUDE_SESSION" ] && [ "$HEIMDALL_CLAUDE_SESSION" = "$PREV_SESSION" ] && [ -d "$WORK/state" ]; then
  RESUME_LABEL="$(sed -n 's/^session=//p' "$WORK/tags" 2>/dev/null)"
  echo "resuming Claude Code session $HEIMDALL_CLAUDE_SESSION: restarting its agent${RESUME_LABEL:+ (host claude-$RESUME_LABEL)}"
elif [ -d "$WORK/state" ]; then
  echo "agent files from another session or the environment build: enrolling a new host"
  rm -rf "$WORK/state" "$WORK/agent.sock" "$WORK/agent.pid"
fi
install -d -m 0700 "$WORK" "$WORK/state"
printf '%s' "$HEIMDALL_CLAUDE_SESSION" >"$WORK/claude-session"

AGENT="$WORK/heimdall-agent"
# The agent, checked against the release's signed SHA256SUMS by
# fetch-agent.sh (with the release key in release-key.pem): whatever signed
# release the server serves now, so a server deploy needs no change here.
# HEIMDALL_AGENT_SHA256 in agent.conf pins it further. A copy from an
# earlier start (a resumed session) is used if it is that release.
# The token goes to curl in a 0600 config file, never on the command line.
(umask 077; printf '%s' "$HEIMDALL_ENROLL_TOKEN" >"$WORK/fetch-token")
if ! sh "$HERE/fetch-agent.sh" --url "$HEIMDALL_ENROLL_URL" -o "$AGENT" --cached "$AGENT" --token-file "$WORK/fetch-token" \
    ${HEIMDALL_AGENT_SHA256:+--sha256 "$HEIMDALL_AGENT_SHA256"} ${HEIMDALL_AGENT_URL:+--agent-url "$HEIMDALL_AGENT_URL"}; then
  rm -f "$WORK/fetch-token"
  echo "no agent: not starting it"
  exit 0
fi
rm -f "$WORK/fetch-token"

# Labels for the dashboard. Each session gets its own hostname (it lives in
# the session's own UTS namespace).
REPO="$(git -C "${CLAUDE_PROJECT_DIR:-$PWD}" config --get remote.origin.url 2>/dev/null | sed -E 's#^.*[:/]([^/:]+/[^/]+)$#\1#; s#\.git$##')"
SESSION="${RESUME_LABEL:-$(date -u +%Y%m%dT%H%M%S)-$(head -c3 /dev/urandom | od -An -tx1 | tr -d ' \n')}"
if hostname "claude-$SESSION" 2>/dev/null; then
  # So sudo and others can still resolve the host's own name
  grep -q "claude-$SESSION" /etc/hosts || echo "127.0.1.1 claude-$SESSION" >>/etc/hosts
fi
tag() { printf '%s' "$1" | tr -c 'A-Za-z0-9_.:/@-' '-' | cut -c1-64; }
cat >"$WORK/tags" <<EOF
vendor=claude-code
repo=$(tag "${REPO:-unknown}")
session=$(tag "$SESSION")
EOF

# Sandboxes can run root with every capability but without the kernel's
# pseudo filesystems (Claude Code on the web: no tracefs, securityfs or
# bpffs), and the sensor needs them: tracepoints, the LSM list, pinned maps.
# Mount the missing ones; on a normal host they're all there already.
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
# Demo extras (ERH_DEMO=1 in agent.conf or the environment): decoy
# credentials for the session's user (any read is a critical finding) and
# the local enforcement policy in enforce.yaml.
if [ "${ERH_DEMO:-0}" = 1 ]; then
  U_HOME="$(getent passwd "${SUDO_USER:-$(id -un)}" | cut -d: -f6)"
  "$AGENT" --state-dir "$WORK/state" canary install --home "${U_HOME:-$HOME}" || true
  [ -f "$HERE/enforce.yaml" ] && EXTRA+=(-e "$HERE/enforce.yaml")
fi
# Claude Code on the web sends HTTPS through a TLS-inspecting proxy that
# re-signs it with its own CA. /root/.ccr/ca-bundle.crt is that sandbox
# proxy's CA bundle: trust it (or $SSL_CERT_FILE) for HTTPS to the server.
for bundle in "${SSL_CERT_FILE:-}" /root/.ccr/ca-bundle.crt; do
  if [ -n "$bundle" ] && [ -f "$bundle" ]; then EXTRA+=(--https-ca-file "$bundle"); break; fi
done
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
clock_offset >"$WORK/clock-offset"
echo "agent started (pid $!, session $SESSION)"

# If this VM is snapshotted now (the environment build) and restored for a
# session that doesn't fire the hook again, start again from here.
WATCHER="$(cat "$WORK/watcher.pid" 2>/dev/null)"
[ -n "$WATCHER" ] && [ "$WATCHER" != "$$" ] && kill "$WATCHER" 2>/dev/null
SCRIPT="$HERE/$(basename "$0")"
setsid bash -c '
  set -u
  start=$(cat "$1/clock-offset")
  while sleep 5; do
    off=$(awk -v now="$(date +%s)" "{ printf \"%d\\n\", now - \$1 }" /proc/uptime)
    d=$(( off - start )); [ "${d#-}" -gt 60 ] || continue
    HEIMDALL_CLAUDE_SESSION= exec bash "$2" >>"$3" 2>&1 </dev/null 9>&-
  done' erh-agent-monitor-watch "$WORK" "$SCRIPT" "$LOG" </dev/null >/dev/null 2>&1 9>&- &
echo $! >"$WORK/watcher.pid"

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
