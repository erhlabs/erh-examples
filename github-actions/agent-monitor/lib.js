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

// A zip archive of `files` ({name: Buffer}), deflated: what a GitHub
// artifact is. No zip64: for small files only.
function zip(files) {
  const zlib = require('zlib');
  const locals = [];
  const central = [];
  let offset = 0;
  // 1980-01-01 00:00: no timestamps worth keeping
  const [time, date] = [0, (0 << 9) | (1 << 5) | 1];
  for (const [name, data] of Object.entries(files)) {
    const nameBuf = Buffer.from(name, 'utf8');
    const deflated = zlib.deflateRawSync(data);
    const crc = zlib.crc32(data);
    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0x0800, 6); // UTF-8 names
    local.writeUInt16LE(8, 8); // deflate
    local.writeUInt16LE(time, 10);
    local.writeUInt16LE(date, 12);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(deflated.length, 18);
    local.writeUInt32LE(data.length, 22);
    local.writeUInt16LE(nameBuf.length, 26);
    local.writeUInt16LE(0, 28);
    const entry = Buffer.alloc(46);
    entry.writeUInt32LE(0x02014b50, 0);
    entry.writeUInt16LE(20, 4);
    entry.writeUInt16LE(20, 6);
    entry.writeUInt16LE(0x0800, 8);
    entry.writeUInt16LE(8, 10);
    entry.writeUInt16LE(time, 12);
    entry.writeUInt16LE(date, 14);
    entry.writeUInt32LE(crc, 16);
    entry.writeUInt32LE(deflated.length, 20);
    entry.writeUInt32LE(data.length, 24);
    entry.writeUInt16LE(nameBuf.length, 28);
    entry.writeUInt32LE((0o100644 << 16) >>> 0, 38); // a regular file, rw-r--r--
    entry.writeUInt32LE(offset, 42);
    locals.push(local, nameBuf, deflated);
    central.push(entry, nameBuf);
    offset += local.length + nameBuf.length + deflated.length;
  }
  const dir = Buffer.concat(central);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(Object.keys(files).length, 8);
  end.writeUInt16LE(Object.keys(files).length, 10);
  end.writeUInt32LE(dir.length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...locals, dir, end]);
}

// The run's and job's backend IDs, from the runtime token's scope
// ("Actions.Results:<run>:<job>")
function backendIds(token) {
  const payload = JSON.parse(Buffer.from(token.split('.')[1] || '', 'base64url').toString('utf8'));
  for (const scope of String(payload.scp || '').split(' ')) {
    const parts = scope.split(':');
    if (parts[0] === 'Actions.Results' && parts.length === 3) {
      return { workflow_run_backend_id: parts[1], workflow_job_run_backend_id: parts[2] };
    }
  }
  throw new Error('the runtime token has no Actions.Results scope');
}

// Upload `files` ({name: Buffer}) as the artifact `name`, the way
// actions/upload-artifact does (the results service: the request fields
// and version 7 match @actions/artifact's upload-artifact.ts).
// JavaScript actions get ACTIONS_RUNTIME_TOKEN and ACTIONS_RESULTS_URL;
// run: steps don't. Returns the artifact ID.
async function uploadArtifact(name, files) {
  const token = process.env.ACTIONS_RUNTIME_TOKEN;
  const base = process.env.ACTIONS_RESULTS_URL;
  if (!token || !base) throw new Error('no ACTIONS_RUNTIME_TOKEN / ACTIONS_RESULTS_URL (not in a GitHub Actions job?)');
  const ids = backendIds(token);
  const twirp = async (method, body) => {
    const url = new URL(`twirp/github.actions.results.api.v1.ArtifactService/${method}`, base.endsWith('/') ? base : `${base}/`);
    const res = await fetch(url, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json', accept: 'application/json' },
      body: JSON.stringify({ ...ids, ...body }),
    });
    const text = await res.text();
    if (!res.ok) throw new Error(`${method}: HTTP ${res.status} ${text.slice(0, 300)}`);
    const out = JSON.parse(text);
    if (out.ok === false) throw new Error(`${method}: refused`);
    return out;
  };
  const archive = zip(files);
  const created = await twirp('CreateArtifact', { name, mime_type: 'application/zip', version: 7 });
  const put = await fetch(created.signed_upload_url, {
    method: 'PUT',
    headers: { 'x-ms-blob-type': 'BlockBlob', 'content-type': 'application/zip' },
    body: archive,
  });
  if (!put.ok) throw new Error(`upload: HTTP ${put.status} ${(await put.text()).slice(0, 300)}`);
  const hash = require('crypto').createHash('sha256').update(archive).digest('hex');
  const done = await twirp('FinalizeArtifact', { name, size: String(archive.length), hash: `sha256:${hash}` });
  // Done only once the job can list it, as actions/download-artifact and
  // the run's page do: listing lags finalizing by a moment
  for (let wait = 500; ; wait *= 2) {
    const { artifacts = [] } = await twirp('ListArtifacts', { name_filter: name });
    if (artifacts.some((a) => String(a.database_id) === String(done.artifact_id))) return done.artifact_id;
    if (wait > LIST_WAIT_MS) throw new Error(`artifact ${done.artifact_id} was finalized but is not listed`);
    await new Promise((r) => setTimeout(r, wait));
  }
}
// How long (about, in total) to wait for a finalized artifact to be listed
const LIST_WAIT_MS = 16000;

module.exports = { WORK, input, setOutput, saveState, getState, asRoot, readRoot, dashboardUrl, zip, uploadArtifact };
