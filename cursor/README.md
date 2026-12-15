# ERH Agent Monitor in Cursor cloud agents

> The ERH Agent Monitor agent is proprietary and is downloaded from your
> server at run time; it isn't in this repository. The scripts here are
> examples under this repository's [LICENSE](../LICENSE).

This example runs the ERH Agent Monitor eBPF agent inside every Cursor cloud
agent that works on a repository. One committed file,
`.cursor/environment.json`, makes each agent session enroll with your server
and report what the AI agent did on its VM: processes, files, network, DNS
and tamper attempts, with BPF LSM enforcement available.

Cursor reads `.cursor/environment.json` only at a repository's root, so this
folder is a template: copy its `.cursor/` directory to the root of your own
repository.

## How it works

| Step | When | What happens |
| --- | --- | --- |
| `install` → [`install.sh`](.cursor/erh-agent-monitor/install.sh) | Once, when Cursor builds the environment snapshot | Copies the scripts to `~/.heimdall` and downloads the agent, checked against the release's signed `SHA256SUMS` |
| `start` → [`start.sh`](.cursor/erh-agent-monitor/start.sh) | Every time an agent session boots | Becomes root with `sudo`, writes the enroll token to a 0600 file, sets a per-session hostname, and starts the agent in the background for the life of the VM |
| [`fetch-agent.sh`](.cursor/erh-agent-monitor/fetch-agent.sh) | Run by `start.sh` | Downloads the agent and checks it against the release's signed `SHA256SUMS` with [`release-key.pem`](.cursor/erh-agent-monitor/release-key.pem); refuses anything else |
| [`status.sh`](.cursor/erh-agent-monitor/status.sh) | Whenever you ask | Shows whether the agent is enrolled and which sensors attached |

Cursor builds the environment from the **default branch**, so the file must
be there. Its VMs have no systemd, so the agent runs as a plain background
process rather than a service. Without the token secret or a server URL,
`start.sh` does nothing and the session runs as usual.

## Set it up

1. Get an enroll token (see the [top-level README](../README.md#getting-an-enroll-token)).
   Give it a short expiry and only as many uses as you expect sessions, and
   tag it, for example `source=cursor`.
2. In Cursor's dashboard, under **Cloud Agents → Secrets**, add:
   - `HEIMDALL_ENROLL_TOKEN`: the token, as a **Runtime Secret**.
   - `ERH_SERVER_URL`: your server, `https://<your-server>`. You can set it
     in [`agent.conf`](.cursor/erh-agent-monitor/agent.conf) instead.
3. Copy `.cursor/` to the root of the repository your agents work on and
   commit it to the default branch.
4. Start a cloud agent. Within a few seconds a host named `cursor-<session>`
   appears in the dashboard, tagged `vendor=cursor`, `repo` and `session`.

To check from inside a session, ask the agent to run
`bash ~/.heimdall/status.sh`. [`scripts/cursor-cloud`](scripts/cursor-cloud)
does that from your terminal: run from a checkout of your repository, it
starts a cloud agent on that repository through Cursor's API (key in
`$CURSOR_API_KEY` or `~/.config/cursor-api-key`) and prints what the agent
reports:

```
scripts/cursor-cloud "Run bash ~/.heimdall/status.sh and show its output"
```

## Demo extras (off by default)

`ERH_DEMO=1` (in `agent.conf` or as a Cursor variable) adds two things meant
for demonstrations, not everyday use:

- **Decoy credentials.** The agent plants canary credential files in the
  session user's home. Any read of them is a critical finding.
- **A local enforcement policy.** [`enforce.yaml`](.cursor/erh-agent-monitor/enforce.yaml)
  blocks `nc`, `ncat` and `netcat` in the kernel.

## Things to know

- **The AI agent can read the token.** Cursor hands secrets to the session as
  environment variables, and the AI agent has a shell in the same VM. Use a
  short-lived token with a use limit, and revoke it when the trial ends.
- **The AI agent is root too.** `start` runs with passwordless sudo, so a
  determined agent could stop the sensor. The tamper audit records the
  attempt, but can't prevent it.
- **Expect some noise from Cursor itself.** Its `node` processes set up
  io_uring and map executable memory, and its sandbox creates user
  namespaces. These show up as informational tamper and privilege events.
  The VM also runs systemd's own cgroup firewall BPF programs
  (`sd_fw_egress`, `sd_fw_ingress`), so the host's sensor coverage shows as
  "degraded" with two foreign hooks even though all of the agent's hooks
  attach.
- **Hosts go offline when sessions end.** Each session enrolls as a new host
  and stays in the dashboard as offline afterwards.
- **No pin to update.** The agent is checked against the release's signed
  `SHA256SUMS` (`fetch-agent.sh`, with `release-key.pem`), so a new release
  on the server needs no change here. `HEIMDALL_AGENT_SHA256` in
  `agent.conf` is an optional strict pin (see the top-level README).
- **Self-hosted machines don't read `.cursor/environment.json`.** There,
  install the agent on the machine itself.
