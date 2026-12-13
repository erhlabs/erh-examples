#!/usr/bin/env bash
# Starts the ERH Agent Monitor agent for the rest of this GitHub Actions job.
# Run as root by main.js, with the inputs in HEIMDALL_* variables and the
# enroll token on standard input. Writes key=value results to
# $HEIMDALL_RESULTS.
#
# The agent runs as a transient systemd unit, so it is the agent the
# installer would make: systemd's stop guard, a clean shutdown notice. It is
# given the job's Runner.Worker with --exit-with-pid: when the job ends, the
# agent stops cleanly and tells the server why.
#
# Nothing here prints the server's address or the agent's own log: in a
# public repository the job log is public.
set -euo pipefail

WORK=/var/lib/heimdall-job
UNIT=heimdall-agent-job
log() { echo "ERH Agent Monitor: $*"; }
result() { echo "$1=$2" >>"${HEIMDALL_RESULTS:-/dev/null}"; }

# The job's Runner.Worker: the agent's life is tied to it
worker_pid() {
    local pid=$$ comm
    while [ "$pid" -gt 1 ]; do
        comm=$(cat "/proc/$pid/comm" 2>/dev/null) || return 1
        if [ "$comm" = Runner.Worker ]; then
            echo "$pid"
            return 0
        fi
        # ppid is the field after the parenthesised command name
        pid=$(sed -E 's/^.*\) [A-Za-z] ([0-9]+) .*$/\1/' "/proc/$pid/stat")
    done
    return 1
}

if [ -f "$WORK/agent.pid" ] && kill -0 "$(cat "$WORK/agent.pid")" 2>/dev/null ||
   systemctl is-active --quiet "$UNIT" 2>/dev/null; then
    log "the agent is already running in this job"
    exit 0
fi

ENROLL_URL=${HEIMDALL_ENROLL_URL%/}
HERE=$(cd "$(dirname "$0")" && pwd)
install -d -m 0700 "$WORK" "$WORK/state"
umask 077
# The token first, so it is off stdin whatever happens next
cat >"$WORK/enroll-token"
[ -s "$WORK/enroll-token" ] || { log "empty enroll token"; exit 1; }
# The agent, checked against the release's signed SHA256SUMS with the
# release key in release-key.pem (or the release-key input): whatever signed
# release the server serves now, so a server deploy needs no change here.
# agent-sha256 pins it further. The token goes to fetch-agent.sh as a file,
# and from there to curl as a config file: never on a command line. Its
# messages name paths on the server, never the server's address.
FETCH=(--url "$ENROLL_URL" -o "$WORK/heimdall-agent" --token-file "$WORK/enroll-token")
[ -z "${HEIMDALL_AGENT_URL:-}" ] || FETCH+=(--agent-url "$HEIMDALL_AGENT_URL")
[ -z "${HEIMDALL_AGENT_SHA256:-}" ] || FETCH+=(--sha256 "$HEIMDALL_AGENT_SHA256")
if [ -n "${HEIMDALL_RELEASE_KEY:-}" ]; then
    printf '%s\n' "$HEIMDALL_RELEASE_KEY" >"$WORK/release-key.pem"
    FETCH+=(--release-key "$WORK/release-key.pem")
fi
set +e
sh "$HERE/fetch-agent.sh" "${FETCH[@]}" 2>&1 | sed 's/^fetch-agent: /ERH Agent Monitor: /'
FETCHED=${PIPESTATUS[0]}
set -e
if [ "$FETCHED" -ne 0 ]; then
    rm -f "$WORK/enroll-token"
    log "no agent: see the line above"
    exit 1
fi
chmod 0700 "$WORK/heimdall-agent"

# Per-job host name: hosted runners reuse theirs
NAME=$(hostname)
if [ "${HEIMDALL_SET_HOSTNAME:-true}" = true ]; then
    JOB=$(printf '%s' "${GITHUB_JOB:-job}" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-')
    NAME=$(printf 'gha-%s-%s-%s' "${GITHUB_RUN_ID:-0}" "${GITHUB_RUN_ATTEMPT:-1}" "$JOB" | cut -c1-63 | sed 's/-*$//')
    if hostname "$NAME" 2>/dev/null; then
        if command -v hostnamectl >/dev/null; then
            hostnamectl set-hostname "$NAME" 2>/dev/null || true
        fi
        # So sudo and others still resolve the host's own name
        grep -q " $NAME\$" /etc/hosts || echo "127.0.1.1 $NAME" >>/etc/hosts
    else
        NAME=$(hostname)
    fi
fi
result hostname "$NAME"

tag() { printf '%s=%s\n' "$1" "$(printf '%s' "$2" | tr -c 'A-Za-z0-9_.:/@+-' '-' | cut -c1-64)"; }
{
    tag vendor github-actions
    tag lifetime job
    tag repo "${GITHUB_REPOSITORY:-unknown}"
    tag workflow "${GITHUB_WORKFLOW:-unknown}"
    tag job "${GITHUB_JOB:-unknown}"
    tag run "${GITHUB_RUN_ID:-0}"
    tag attempt "${GITHUB_RUN_ATTEMPT:-1}"
    tag event "${GITHUB_EVENT_NAME:-unknown}"
    tag ref "${GITHUB_REF_NAME:-unknown}"
    tag sha "${GITHUB_SHA:0:12}"
    tag actor "${GITHUB_ACTOR:-unknown}"
    tag runner "${RUNNER_ENVIRONMENT:-unknown}"
    printf '%s\n' "${HEIMDALL_EXTRA_TAGS:-}" | while IFS= read -r line; do
        line=${line%%#*}
        case "$line" in *=*) tag "$(echo "${line%%=*}" | xargs)" "$(echo "${line#*=}" | xargs)" ;; esac
    done
} >"$WORK/tags"

case "${HEIMDALL_RESPONSE_POLICY:-read_only}" in
    off|read_only|full) printf 'level = "%s"\n' "${HEIMDALL_RESPONSE_POLICY:-read_only}" >"$WORK/response.toml" ;;
    *) log "response-policy must be off, read_only or full"; exit 1 ;;
esac

ARGS=(
    --state-dir "$WORK/state"
    --control-socket "$WORK/agent.sock"
    --tags-file "$WORK/tags"
    --env-file "$WORK/agent.env"
    --response-policy "$WORK/response.toml"
    --enroll-url "$ENROLL_URL"
    --enroll-token-file "$WORK/enroll-token"
)
if WORKER=$(worker_pid); then
    # Not `| grep -q`: with pipefail, grep leaving early fails the pipe
    HELP=$("$WORK/heimdall-agent" --help 2>/dev/null || true)
    if [[ $HELP == *--exit-with-pid* ]]; then
        ARGS+=(--exit-with-pid "$WORKER")
        result scoped true
    else
        log "this agent release has no --exit-with-pid: it runs until the runner goes away (an agent_silent finding when it does)"
        result scoped false
    fi
else
    log "no Runner.Worker above this step: the agent runs until the runner goes away"
    result scoped false
fi

if [ -d /run/systemd/system ]; then
    systemctl reset-failed "$UNIT" 2>/dev/null || true
    systemd-run --unit "$UNIT" --description "ERH Agent Monitor agent for this GitHub Actions job" \
        --property Restart=no --property KillMode=mixed \
        --setenv PATH=/usr/sbin:/usr/bin:/sbin:/bin --setenv NO_COLOR=1 \
        --property StandardOutput="file:$WORK/agent.log" --property StandardError="file:$WORK/agent.log" \
        "$WORK/heimdall-agent" "${ARGS[@]}" >/dev/null
    alive() { systemctl is-active --quiet "$UNIT"; }
else
    # Containers and other runners without systemd: a background process
    (cd "$WORK" && setsid env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME="$WORK" NO_COLOR=1 \
        "$WORK/heimdall-agent" "${ARGS[@]}" >"$WORK/agent.log" 2>&1 </dev/null &
        echo $! >"$WORK/agent.pid")
    alive() { kill -0 "$(cat "$WORK/agent.pid")" 2>/dev/null; }
fi

TIMEOUT=${HEIMDALL_STARTUP_TIMEOUT:-90}
for _ in $(seq 1 "$TIMEOUT"); do
    if grep -q "Agent is running" "$WORK/agent.log" 2>/dev/null; then
        ID=$(grep -m1 -oE 'Agent ID: [0-9a-f-]{36}' "$WORK/agent.log" | cut -d' ' -f3 || true)
        [ -n "$ID" ] || ID=$(grep -m1 -oE '"agent_id" *: *"[0-9a-f-]{36}"' "$WORK/state/identity.json" 2>/dev/null | grep -oE '[0-9a-f-]{36}' || true)
        result agent-id "$ID"
        log "agent running as $NAME${ID:+ (agent $ID)}"
        exit 0
    fi
    if ! alive; then
        rm -f "$WORK/enroll-token"
        # Its log stays on the runner (see the top of this file)
        ERRORS=$(grep -c ' ERROR ' "$WORK/agent.log" 2>/dev/null || true)
        log "the agent exited before it was running (${ERRORS:-0} error lines in its log)"
        exit 1
    fi
    sleep 1
done
log "the agent was still starting after ${TIMEOUT}s"
exit 1
