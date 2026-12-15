// At the end of the job: a short summary of what the agent covered, then
// the job's session receipt: what the job ran, installed, reached and read,
// as the server stored it (redacted), signed with the server's key and
// uploaded as an artifact. The agent's own log stays on the runner: it
// names your server and internal details, which don't belong in a
// (possibly public) job log. The agent
// stops on its own once the job's Runner.Worker exits, just after this step
// (--exit-with-pid), and tells the server so.
'use strict';

const fs = require('fs');
const { WORK, input, getState, readRoot, asRoot, uploadArtifact } = require('./lib');

// The receipt's artifact: one per job's host (matrix jobs share a job name)
function artifactName(agentId) {
  const job = (process.env.GITHUB_JOB || 'job').toLowerCase().replace(/[^a-z0-9-]+/g, '-');
  return input('receipt-artifact') || `erh-receipt-${job}-${String(agentId).slice(0, 8)}`;
}

// Markdown-safe text for the summary
const plain = (s) => String(s).replace(/[<>|`*_[\]]/g, ' ').slice(0, 200);

// Ask the agent for the signed receipt. It asks the server, after the
// events it has sent, and checks the answer against the key it pinned.
function askReceipt() {
  const r = asRoot([`${WORK}/heimdall-agent`, 'receipt', '--socket', `${WORK}/agent.sock`,
    '--output', `${WORK}/receipt.json`, '--markdown', `${WORK}/receipt.md`], { timeout: 90000 });
  if (r.error) return { error: `couldn't ask the agent: ${r.error.message}` };
  if (r.status !== 0) {
    if (/unrecognized subcommand/.test(r.stderr || '')) return { error: 'this agent release has no receipts' };
    const said = `${r.stderr || ''}`.trim().split('\n').filter(Boolean).pop() || '';
    return { error: said.replace(/^heimdall-agent receipt:\s*/, '') || `exit ${r.status}` };
  }
  return { json: readRoot(`${WORK}/receipt.json`), markdown: readRoot(`${WORK}/receipt.md`) };
}

async function receipt(agentId) {
  if (input('receipt') === 'false') return [];
  const got = askReceipt();
  if (got.error || !got.json) {
    const why = got.error || 'the agent wrote no receipt';
    console.log(`::warning title=ERH Agent Monitor::no session receipt: ${plain(why)}`);
    return ['', `_No session receipt: ${plain(why)}._`];
  }
  const lines = ['', got.markdown.trimEnd()];
  const name = artifactName(agentId);
  const verify = [
    'erh-receipt.json is this job\'s session receipt: what the job ran, read and',
    'reached, as the ERH Agent Monitor server stored it, signed with the server\'s key.',
    '',
    'Check it (exits 1 if anything in it was changed):',
    '',
    '  curl -fsS <your server>/api/v1/receipt-key > receipt-key.json',
    '  heimdall-sign verify-receipt --key receipt-key.json erh-receipt.json',
    '',
  ].join('\n');
  try {
    await uploadArtifact(name, { 'erh-receipt.json': Buffer.from(got.json), 'VERIFY.txt': Buffer.from(verify) });
    console.log(`ERH Agent Monitor: signed receipt uploaded as the artifact ${name}`);
    lines.push('', `Signed receipt: the artifact \`${name}\`. Check it with \`heimdall-sign verify-receipt\` (see VERIFY.txt in it).`);
  } catch (e) {
    // The receipt is still in the summary; the signed copy isn't printed
    // to the (possibly public) log
    console.log(`::warning title=ERH Agent Monitor::couldn't upload the receipt artifact: ${plain(e.message)}`);
    lines.push('', `_The signed receipt could not be uploaded as an artifact (${plain(e.message)})._`);
  }
  return lines;
}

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

async function main() {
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
  if (started === 'true' && running && agentId) lines.push(...await receipt(agentId));
  if (process.env.GITHUB_STEP_SUMMARY) fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, lines.join('\n') + '\n');
  if (started === 'true' && !running) console.log('::warning title=ERH Agent Monitor::the agent exited before the end of the job');
}

main().catch((e) => {
  console.log(`::warning title=ERH Agent Monitor::post step: ${plain(e.message)}`);
});
