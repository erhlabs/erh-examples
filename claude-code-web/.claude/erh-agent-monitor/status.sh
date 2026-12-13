#!/usr/bin/env bash
# Shows whether this session's ERH Agent Monitor agent is enrolled and running.
WORK=/var/tmp/heimdall
LOG="$WORK/agent.log"
run() { if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo -n "$@"; fi; }

echo "hostname: $(hostname)"
echo "tags:     $(run cat "$WORK/tags" 2>/dev/null | tr '\n' ' ')"
PID="$(run cat "$WORK/agent.pid" 2>/dev/null)"
# pids are reused: check it's the agent's executable
RUNNING=""
if [ -n "$PID" ] && [ "$(run readlink "/proc/$PID/exe" 2>/dev/null)" = "$WORK/heimdall-agent" ]; then
  RUNNING=1
  echo "agent:    running (pid $PID)"
else
  echo "agent:    not running"
fi
ID="$(run grep -m1 -oE 'Agent ID: [0-9a-f-]+' "$LOG" 2>/dev/null | cut -d' ' -f3)"
if run grep -q "Enrolled;" "$LOG" 2>/dev/null || [ -n "$ID" ]; then
  if [ -n "$RUNNING" ]; then
    echo "enrolled: yes${ID:+ (agent $ID)}"
  else
    echo "enrolled: earlier${ID:+ (agent $ID)}, but no agent is running for this session"
  fi
else
  echo "enrolled: no"
fi
echo
echo "sensors:"
run grep -E "LSM program attached|attached to [0-9]+ hooks|monitor loaded successfully|monitor attached|Real eBPF programs loaded|Agent is running" "$LOG" 2>/dev/null \
  | sed -E 's/^.*(INFO|WARN) [^ ]+ [^ ]+: /  /'
