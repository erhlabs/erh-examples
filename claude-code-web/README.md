# ERH Agent Monitor in Claude Code on the web

> The ERH Agent Monitor agent is proprietary and is downloaded from your
> server at run time; it isn't in this repository. The scripts here are
> examples under this repository's [LICENSE](../LICENSE).

This example runs the ERH Agent Monitor eBPF agent in every Claude Code on
the web session that works on a repository. A `SessionStart` hook in
`.claude/settings.json` enrolls each session with your server, which then
records what the session did on its VM: processes, files, network, DNS and
tamper attempts.

Claude Code reads `.claude/settings.json` from the project root, so this
folder is a template: copy its `.claude/` directory to the root of your own
repository (merge the hook into your settings if you already have some).

## How it works

| Piece | When | What happens |
| --- | --- | --- |
| [`settings.json`](.claude/settings.json) | Session start and resume | Runs `start.sh`, only in cloud sessions (`CLAUDE_CODE_REMOTE=true`), with a 90-second limit; never fails the session |
| [`start.sh`](.claude/erh-agent-monitor/start.sh) | From the hook | Becomes root, downloads the agent (checked against the release's signed `SHA256SUMS`), writes the enroll token to a 0600 file, sets a per-session hostname, and starts the agent in the background |
| [`fetch-agent.sh`](.claude/erh-agent-monitor/fetch-agent.sh) | Run by `start.sh` | Downloads the agent and checks it against the release's signed `SHA256SUMS` with [`release-key.pem`](.claude/erh-agent-monitor/release-key.pem); refuses anything else |
| [`status.sh`](.claude/erh-agent-monitor/status.sh) | Whenever you ask | Shows whether the agent is enrolled and which sensors attached |
| [`agent.conf`](.claude/erh-agent-monitor/agent.conf) | Read by `start.sh` | Server URL, optional agent pin, demo switch |

### Snapshots and resumes

Claude Code on the web builds the environment once, snapshots the VM and
restores the snapshot for each session. An agent started during that build
comes back in every session enrolled as the build VM, with its stale proxy
settings, and never reconnects. `start.sh` notices the restore (the wall
clock jumps against the time since boot) and replaces that agent with the
session's own, from the hook or, when the hook doesn't fire again, from a
small watcher it leaves running. The build VM still shows up as one
short-lived offline host per environment build.

Resuming a session boots a fresh VM that keeps `/var/tmp`: the hook (which
also fires on `resume`) restarts that session's agent under the same host,
matched by the hook input's `session_id`. A different session that finds
agent files on disk (the environment build's) enrolls a host of its own.

Only starts take the start lock, never the agent, so a lock held in a
snapshot can't keep later sessions out.

## Set it up

1. Get an enroll token (see the [top-level README](../README.md#getting-an-enroll-token)).
   Give it a short expiry and only as many uses as you expect sessions, and
   tag it, for example `source=claude-code`.
2. In your Claude Code on the web environment's settings, add the
   environment variables:
   - `HEIMDALL_ENROLL_TOKEN`: the token.
   - `ERH_SERVER_URL`: your server, `https://<your-server>`. You can set it
     in [`agent.conf`](.claude/erh-agent-monitor/agent.conf) instead.
3. Copy `.claude/` to the root of your repository and commit it.
4. Start a session. Within a few seconds a host named `claude-<session>`
   appears in the dashboard, tagged `vendor=claude-code`, `repo` and
   `session`.

To check from inside a session, ask Claude to run
`bash ~/.heimdall/status.sh`. The hook's own log is `~/.heimdall/start.log`.

## Demo extras (off by default)

`ERH_DEMO=1` (in `agent.conf` or as an environment variable) adds two things
meant for demonstrations, not everyday use:

- **Decoy credentials.** The agent plants canary credential files in the
  session user's home. Any read of them is a critical finding.
- **A local enforcement policy.** [`enforce.yaml`](.claude/erh-agent-monitor/enforce.yaml)
  blocks `nc`, `ncat` and `netcat` in the kernel.

## Things to know

- **Claude can read the token.** Environment variables are visible to the
  session's shell. Use a short-lived token with a use limit, and revoke it
  when the trial ends.
- **HTTPS goes through the sandbox's proxy.** Claude Code on the web
  re-signs HTTPS with its own CA; `start.sh` hands that CA bundle
  (`/root/.ccr/ca-bundle.crt`, or `$SSL_CERT_FILE`) and the proxy variables
  to the agent.
- **Missing kernel filesystems are mounted.** The sandbox runs as root
  without tracefs, securityfs or bpffs mounted; `start.sh` mounts them.
- **Hosts go offline when sessions end.** Each new session enrolls as a new
  host and stays in the dashboard as offline afterwards.
- **No pin to update.** The agent is checked against the release's signed
  `SHA256SUMS` (`fetch-agent.sh`, with `release-key.pem`), so a new release
  on the server needs no change here. `HEIMDALL_AGENT_SHA256` in
  `agent.conf` is an optional strict pin (see the top-level README).
