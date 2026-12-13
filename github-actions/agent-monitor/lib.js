// Shared helpers for main.js and post.js. No dependencies: the runner's
// own Node is all there is.
'use strict';

const fs = require('fs');
const { spawnSync } = require('child_process');

const WORK = '/var/lib/heimdall-job';

function input(name) {
  return (process.env[`INPUT_${name.replace(/ /g, '_').toUpperCase()}`] || '').trim();
}

function appendFileVar(variable, name, value) {
  const file = process.env[variable];
  if (!file) return;
  const delim = `erh_${Math.random().toString(36).slice(2)}`;
  fs.appendFileSync(file, `${name}<<${delim}\n${value}\n${delim}\n`);
}

const setOutput = (name, value) => appendFileVar('GITHUB_OUTPUT', name, value);
const saveState = (name, value) => appendFileVar('GITHUB_STATE', name, value);
const getState = (name) => process.env[`STATE_${name}`] || '';

// Run as root: directly when we are, else with passwordless sudo
function asRoot(argv, options = {}) {
  const isRoot = process.getuid && process.getuid() === 0;
  const [cmd, args] = isRoot ? [argv[0], argv.slice(1)] : ['sudo', ['-n', ...argv]];
  return spawnSync(cmd, args, { encoding: 'utf8', maxBuffer: 64 << 20, ...options });
}

function readRoot(path) {
  const r = asRoot(['cat', path]);
  return r.status === 0 ? r.stdout : '';
}

// The dashboard is the enroll URL without its /api
function dashboardUrl(enrollUrl, agentId) {
  if (!agentId || !enrollUrl) return '';
  return `${enrollUrl.replace(/\/+$/, '').replace(/\/api$/, '')}/agents/${agentId}`;
}

module.exports = { WORK, input, setOutput, saveState, getState, asRoot, readRoot, dashboardUrl };
