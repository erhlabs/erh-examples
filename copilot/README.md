# ERH Agent Monitor for the GitHub Copilot coding agent

> The ERH Agent Monitor agent is proprietary and is downloaded from your
> server at run time; it isn't in this repository. The workflow here is an
> example under this repository's [LICENSE](../LICENSE).

The Copilot coding agent works on a GitHub Actions runner. Before it starts, it
runs the steps in `.github/workflows/copilot-setup-steps.yml`. One step there
starts the ERH Agent Monitor agent, so every command Copilot then runs, every
package it installs, every host it reaches and every credential it reads is
recorded on a host of its own in your dashboard, tagged with the repository,
the run and `agent=copilot`.

## Set it up

1. Copy [`../github-actions/agent-monitor/`](../github-actions/agent-monitor/)
   into your repository as `.github/actions/agent-monitor/`.
2. Copy [`.github/workflows/copilot-setup-steps.yml`](.github/workflows/copilot-setup-steps.yml)
   into your repository's `.github/workflows/`. Merge it to the **default
   branch**: Copilot reads it only from there.
3. In the repository's **Settings → Secrets and variables → Agents**, add:
   - the secret `HEIMDALL_ENROLL_TOKEN`: an enrollment token from the dashboard
     (**Hosts → Add agent → CI runner**). Copilot gets only *Agents* secrets,
     not Actions secrets.
   - the variable `ERH_SERVER_URL`: `https://<your-server>`.
4. Run the workflow once from the Actions tab (it has `workflow_dispatch`). The
   job summary shows the host and whether blocking is available. Then assign
   an issue to Copilot.

## Things to know

- **The Copilot firewall** applies to the commands Copilot runs, not to
  processes started in setup steps, so the agent's connection to your server
  isn't blocked by it.
- **Self-hosted and ARC runners** work too (`runs-on: <your scale set>`).
  GitHub requires the Copilot firewall to be off there. On ARC, prefer the
  node DaemonSet (see the Kubernetes example), which also covers every other
  job on those nodes.
- **Windows runners**: the agent is Linux only. The step warns and does nothing.
- If the step fails, Copilot still starts: setup steps never block it.
