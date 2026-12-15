#!/usr/bin/env bash
# Starts the ERH Agent Monitor agent for the rest of a CI job or dev
# session. Run as root (or as a user with passwordless sudo). Never fails the
# job: without a token or server it says so and returns.
#
# Settings (environment):
#   HEIMDALL_ENROLL_TOKEN   enrollment token, from your CI's secret store (required)
#   ERH_SERVER_URL          https://<your-server> (required)
#   ERH_VENDOR              tag for the dashboard: gitlab-ci, devcontainer, ...
#   ERH_TAGS                extra key=value tags, one per line
#   ERH_EXIT_WITH_PID       stop the agent when this process exits (the job's
#                           shell): it sends a "job ended" notice first
#   ERH_SET_HOSTNAME=1      rename the host glci-<job id> (throwaway runners only)
#   ERH_POLICY              a local enforcement policy (YAML) to apply
#   HEIMDALL_AGENT_SHA256   optional strict pin on top of the signature check
#   HEIMDALL_CA_FILE        a private CA for a self-hosted server (passed to the agent)
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
log() { echo "erh-agent-monitor: $*"; }

if [ "$(id -u)" -ne 0 ]; then
  if ! sudo -n true 2>/dev/null; then
    log "needs root or passwordless sudo to load eBPF: not starting (on a runner without sudo, install the agent on the runner host instead)"
    exit 0
  fi
  exec sudo -n -E bash "$0" "$@"
fi

if [ -z "${HEIMDALL_ENROLL_TOKEN:-}" ]; then
  log "no HEIMDALL_ENROLL_TOKEN: not starting the agent, so this job is not watched"
  exit 0
fi
if [ -z "${ERH_SERVER_URL:-}" ]; then
  log "no ERH_SERVER_URL: not starting the agent"
  exit 0
fi
# Loading eBPF needs CAP_SYS_ADMIN (bit 21) or CAP_BPF (bit 39): a plain
# container job doesn't have them
CAPS=$(awk '/^CapEff/ {print $2}' /proc/self/status)
if [ $(( (0x$CAPS >> 21 & 1) | (0x$CAPS >> 39 & 1) )) -eq 0 ]; then
  log "this is a container without CAP_BPF or CAP_SYS_ADMIN, where eBPF can't load: install the agent on the runner host instead (or make the container privileged)"
  exit 0
fi
ENROLL_URL="${HEIMDALL_ENROLL_URL:-${ERH_SERVER_URL%/}/api}"
WORK=/var/tmp/heimdall
AGENT="$WORK/heimdall-agent"

OLD_PID="$(cat "$WORK/agent.pid" 2>/dev/null)"
if [ -n "$OLD_PID" ] && [ "$(readlink "/proc/$OLD_PID/exe" 2>/dev/null)" = "$AGENT" ]; then
  log "agent already running (pid $OLD_PID)"
  exit 0
fi
install -d -m 0700 "$WORK" "$WORK/state"
umask 077

# The agent, checked against the release's signed SHA256SUMS with the key in
# release-key.pem. The token goes to curl in a 0600 file, never on a command line.
printf '%s' "$HEIMDALL_ENROLL_TOKEN" >"$WORK/enroll-token"
if ! sh "$HERE/fetch-agent.sh" --url "$ENROLL_URL" -o "$AGENT" --token-file "$WORK/enroll-token" \
    ${HEIMDALL_AGENT_SHA256:+--sha256 "$HEIMDALL_AGENT_SHA256"} ${HEIMDALL_ALLOW_HTTP:+--allow-http}; then
  rm -f "$WORK/enroll-token"
  log "no agent: see the line above"
  exit 0
fi
chmod 0700 "$AGENT"

# Tags from the CI's own variables, so the dashboard names the job
tag() { printf '%s=%s\n' "$1" "$(printf '%s' "$2" | tr -c 'A-Za-z0-9_.:/@+-' '-' | cut -c1-64)"; }
{
  tag vendor "${ERH_VENDOR:-ci}"
  if [ -n "${GITLAB_CI:-}" ]; then
    tag lifetime job
    tag repo "${CI_PROJECT_PATH:-unknown}"
    tag pipeline "${CI_PIPELINE_ID:-0}"
    tag job "${CI_JOB_NAME:-unknown}"
    tag run "${CI_JOB_ID:-0}"
    tag ref "${CI_COMMIT_REF_NAME:-unknown}"
    tag sha "${CI_COMMIT_SHORT_SHA:-unknown}"
    tag actor "${GITLAB_USER_LOGIN:-unknown}"
    tag runner "${CI_RUNNER_DESCRIPTION:-unknown}"
  fi
  printf '%s\n' "${ERH_TAGS:-}" | while IFS= read -r line; do
    case "$line" in *=*) tag "$(echo "${line%%=*}" | xargs)" "$(echo "${line#*=}" | xargs)" ;; esac
  done
} >"$WORK/tags"

# Per-job host name (ERH_SET_HOSTNAME=1), so each job is its own host in
# the dashboard. Only on runners that are thrown away after the job.
if [ "${ERH_SET_HOSTNAME:-0}" = 1 ] && [ -n "${CI_JOB_ID:-}" ] && hostname "glci-${CI_JOB_ID}" 2>/dev/null; then
  grep -q " glci-${CI_JOB_ID}\$" /etc/hosts || echo "127.0.1.1 glci-${CI_JOB_ID}" >>/etc/hosts
fi

# Sandboxes and privileged containers may lack the kernel's pseudo
# filesystems the sensor needs; mount the missing ones
for spec in "tracefs /sys/kernel/tracing" "securityfs /sys/kernel/security" "bpf /sys/fs/bpf" "debugfs /sys/kernel/debug"; do
  set -- $spec
  if [ -d "$2" ] && ! grep -qs " $2 $1 " /proc/self/mounts; then
    mount -t "$1" -o nosuid,nodev,noexec none "$2" 2>/dev/null || log "could not mount $1 at $2"
  fi
done

ARGS=(--state-dir "$WORK/state" --control-socket "$WORK/agent.sock" --tags-file "$WORK/tags"
      --env-file "$WORK/agent.env" --enroll-url "$ENROLL_URL" --enroll-token-file "$WORK/enroll-token")
if [ -n "${ERH_POLICY:-}" ] && [ -f "$ERH_POLICY" ]; then
  install -m 0600 "$ERH_POLICY" "$WORK/policy.yaml"
  ARGS+=(--enforcement-policy "$WORK/policy.yaml")
fi
[ -z "${ERH_EXIT_WITH_PID:-}" ] || ARGS+=(--exit-with-pid "$ERH_EXIT_WITH_PID")

# Passed through: proxies, and a private CA or policy keys for a
# self-hosted server
PASS_ENV=()
for v in HTTPS_PROXY https_proxy HTTP_PROXY http_proxy NO_PROXY no_proxy \
         HEIMDALL_CA_FILE HEIMDALL_POLICY_KEYS_FILE HEIMDALL_ALLOW_HTTP_KEY_PIN; do
  [ -n "${!v:-}" ] && PASS_ENV+=("$v=${!v}")
done

cd "$WORK"
setsid env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME="$WORK" NO_COLOR=1 "${PASS_ENV[@]}" \
  "$AGENT" "${ARGS[@]}" >"$WORK/agent.log" 2>&1 </dev/null &
echo $! >"$WORK/agent.pid"

for _ in $(seq 1 90); do
  if grep -q "Agent is running" "$WORK/agent.log" 2>/dev/null; then
    log "agent running as $(hostname) ($("$AGENT" coverage --socket "$WORK/agent.sock" 2>/dev/null | head -1 || echo 'coverage unknown'))"
    exit 0
  fi
  if ! kill -0 "$(cat "$WORK/agent.pid")" 2>/dev/null; then
    rm -f "$WORK/enroll-token"
    log "the agent exited:"
    tail -20 "$WORK/agent.log" | sed 's/^/  /'
    exit 0
  fi
  sleep 1
done
log "the agent was still starting after 90s; see $WORK/agent.log"
exit 0
