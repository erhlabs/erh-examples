# ERH Agent Monitor in a dev container

> The ERH Agent Monitor agent is proprietary and is downloaded from your
> server at run time; it isn't in this repository. The files here are
> examples under this repository's [LICENSE](../LICENSE).

Run your AI coding agent and your terminal in a dev container (VS Code Dev
Containers, the `devcontainer` CLI, GitHub Codespaces), and the agent watches
what happens inside it. [`.devcontainer/devcontainer.json`](.devcontainer/devcontainer.json)
starts it after each container start.

## Set it up

1. Copy [`.devcontainer/`](.devcontainer/) into your repository, or merge
   its `privileged`, `remoteEnv` and `postStartCommand` lines into your own
   `devcontainer.json` and copy `.devcontainer/erh-agent-monitor/`.
2. Give it the token and server:
   - **Locally:** export `HEIMDALL_ENROLL_TOKEN` (an enrollment token from
     **Hosts → Add agent**) and `ERH_SERVER_URL` (`https://<your-server>`)
     before opening the container.
   - **Codespaces:** delete the `remoteEnv` block and add them as Codespaces
     secrets.
3. Open the container. `/var/tmp/heimdall/agent.log` has the agent's log, and
   `sudo /var/tmp/heimdall/heimdall-agent coverage --socket /var/tmp/heimdall/agent.sock`
   says what it can see and block.

## Things to know

- **The container must be privileged** for eBPF. Without it the start script
  says so and does nothing.
- It watches this container. For a team, an agent on the Docker host (or one
  per Codespace) is the same agent with a wider view: see the
  **Hosts → Add agent** options.
- Docker Desktop on macOS and Windows runs containers in a Linux VM, so the
  agent loads into that VM's kernel. We have tested it on Linux hosts
  only so far.
