// Starts the ERH Agent Monitor agent for the rest of the job (start.sh does
// the work, as root). Never fails the job unless fail-on-error is set.
'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { input, setOutput, saveState, asRoot, dashboardUrl } = require('./lib');

function main() {
  const failOnError = input('fail-on-error') === 'true';
  const fail = (msg) => {
    console.log(`::${failOnError ? 'error' : 'warning'} title=ERH Agent Monitor::${msg}`);
    if (failOnError) process.exitCode = 1;
  };

  const token = input('enroll-token');
  if (!token) {
    console.log('ERH Agent Monitor: no enroll-token: not starting the agent');
    saveState('started', 'skipped');
    return;
  }
  const serverUrl = input('server-url').replace(/\/+$/, '');
  const enrollUrl = input('enroll-url') || (serverUrl ? `${serverUrl}/api` : '');
  if (!enrollUrl) {
    saveState('started', 'skipped');
    return fail('no server-url: set it to your ERH Agent Monitor server');
  }
  if (os.platform() !== 'linux') {
    return fail(`the agent runs on Linux runners only, not ${os.platform()}`);
  }
  if (fs.existsSync('/.dockerenv') || fs.existsSync('/run/.containerenv')) {
    saveState('started', 'skipped');
    return fail('this is a container: job, where the agent can\'t load eBPF; run it in a job without container:');
  }

  const results = path.join(process.env.RUNNER_TEMP || os.tmpdir(), `erh-agent-monitor-${process.pid}.results`);
  fs.writeFileSync(results, '');

  // Inputs go to start.sh as variables, the token on stdin
  const env = {
    HEIMDALL_RESULTS: results,
    HEIMDALL_ENROLL_URL: enrollUrl,
    HEIMDALL_AGENT_URL: input('agent-url'),
    HEIMDALL_AGENT_SHA256: input('agent-sha256'),
    HEIMDALL_RELEASE_KEY: input('release-key'),
    HEIMDALL_EXTRA_TAGS: input('tags'),
    HEIMDALL_RESPONSE_POLICY: input('response-policy') || 'read_only',
    HEIMDALL_SET_HOSTNAME: input('set-hostname') || 'true',
    HEIMDALL_STARTUP_TIMEOUT: input('startup-timeout') || '90',
  };
  for (const k of ['GITHUB_REPOSITORY', 'GITHUB_WORKFLOW', 'GITHUB_JOB', 'GITHUB_RUN_ID', 'GITHUB_RUN_ATTEMPT',
    'GITHUB_EVENT_NAME', 'GITHUB_REF_NAME', 'GITHUB_SHA', 'GITHUB_ACTOR', 'RUNNER_ENVIRONMENT']) {
    env[k] = process.env[k] || '';
  }
  const vars = Object.entries(env).map(([k, v]) => `${k}=${v}`);
  const r = asRoot(['env', ...vars, 'bash', path.join(__dirname, 'start.sh')], {
    input: token,
    stdio: ['pipe', 'inherit', 'inherit'],
  });

  const out = Object.fromEntries(fs.readFileSync(results, 'utf8').split('\n')
    .filter((l) => l.includes('=')).map((l) => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1)]));
  fs.rmSync(results, { force: true });

  // The dashboard URL is an output only: it names your server, so it isn't
  // printed into the job log
  setOutput('agent-id', out['agent-id'] || '');
  setOutput('hostname', out.hostname || '');
  setOutput('dashboard-url', dashboardUrl(enrollUrl, out['agent-id']));
  saveState('hostname', out.hostname || '');
  saveState('scoped', out.scoped || 'false');

  if (r.error || r.status !== 0) {
    saveState('started', 'failed');
    return fail(r.error ? `couldn't run start.sh: ${r.error.message}` : 'the agent did not start (see this step\'s log)');
  }
  saveState('started', 'true');
  saveState('agent-id', out['agent-id'] || '');
}

try {
  main();
} catch (e) {
  console.log(`::warning title=ERH Agent Monitor::${e.message}`);
  if (input('fail-on-error') === 'true') process.exitCode = 1;
}
