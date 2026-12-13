// At the end of the job: a short summary of what the agent covered. The
// agent's own log stays on the runner: it names your server and internal
// details, which don't belong in a (possibly public) job log. The agent
// stops on its own once the job's Runner.Worker exits, just after this step
// (--exit-with-pid), and tells the server so.
'use strict';

const fs = require('fs');
const { WORK, getState, readRoot, asRoot } = require('./lib');

// Only the agent's one-line sensor summary is read from the log
function parseLog(log) {
  const out = { features: [], canEnforce: null };
  for (const line of log.split('\n')) {
    const i = line.indexOf('HEIMDALL_SENSOR_SUMMARY');
    if (i < 0) continue;
    try {
      const s = JSON.parse(line.slice(i + 'HEIMDALL_SENSOR_SUMMARY'.length).trim());
      out.features = s.features || [];
      out.canEnforce = s.can_enforce;
    } catch (_) { /* an older agent's line: no table */ }
  }
  return out;
}

// Sensor names only: no free text from the agent
const safeName = (s) => String(s || '').replace(/[^A-Za-z0-9_.-]/g, '').slice(0, 40);

function main() {
  const started = getState('started');
  if (!started || started === 'skipped') return;

  const parsed = parseLog(readRoot(`${WORK}/agent.log`));
  const agentId = getState('agent-id');
  const running = asRoot(['bash', '-c', 'systemctl is-active --quiet heimdall-agent-job 2>/dev/null || kill -0 "$(cat /var/lib/heimdall-job/agent.pid 2>/dev/null)" 2>/dev/null']).status === 0;

  const loaded = parsed.features.filter((f) => f.state === 'loaded').map((f) => safeName(f.name));
  const failed = parsed.features.filter((f) => f.state === 'failed').map((f) => safeName(f.name));
  const state = started !== 'true' ? 'did not start' : running ? 'running' : 'exited early';
  const blocking = parsed.canEnforce === true ? 'available' : parsed.canEnforce === false ? 'unavailable on this kernel' : 'unknown';
  const endsWithJob = getState('scoped') === 'true' ? 'yes, with a clean shutdown notice' : 'no: goes silent when the runner is destroyed';

  console.log(`ERH Agent Monitor: agent ${agentId || 'not enrolled'}, ${state}; ` +
    `${loaded.length} sensors loaded, ${failed.length} failed; blocking ${blocking}`);

  const lines = [
    '### ERH Agent Monitor',
    '',
    '| | |',
    '|---|---|',
    `| Host | \`${getState('hostname') || 'unknown'}\` |`,
    `| Agent | ${agentId ? `\`${agentId}\`` : 'not enrolled'} |`,
    `| State | ${state} |`,
    `| Ends with the job | ${endsWithJob} |`,
    `| Blocking (BPF LSM) | ${blocking} |`,
  ];
  if (loaded.length) lines.push(`| Sensors loaded | ${loaded.join(', ')} |`);
  if (failed.length) lines.push(`| Sensors failed | ${failed.join(', ')} |`);
  if (process.env.GITHUB_STEP_SUMMARY) fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, lines.join('\n') + '\n');
  if (started === 'true' && !running) console.log('::warning title=ERH Agent Monitor::the agent exited before the end of the job');
}

try {
  main();
} catch (e) {
  console.log(`::warning title=ERH Agent Monitor::post step: ${e.message}`);
}
