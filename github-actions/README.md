# ERH Agent Monitor in GitHub Actions

> The ERH Agent Monitor agent is proprietary and is downloaded from your
> server at run time; it isn't in this repository. The action and sample
> code here are examples under this repository's [LICENSE](../LICENSE).

This example runs the ERH Agent Monitor eBPF agent in every GitHub Actions
job of a repository. One step at the top of the job runs the local action
in [`agent-monitor/`](agent-monitor/) and enrolls the job's runner with your
server. The runner then reports what the build did: processes, files,
network, DNS and tamper attempts. That covers `pip install` running a
dependency's setup code, a third-party action and the build calling out.
When the job ends, the agent stops cleanly.

The build itself is a small Python package (`src/greeter`), installed,
tested and built by
[`.github/workflows/github-actions-example.yml`](../.github/workflows/github-actions-example.yml)
at the root of this repository (GitHub only runs workflows from there).

## How it works

| Step | When | What happens |
| --- | --- | --- |
| `ERH Agent Monitor` (main) | Right after `actions/checkout` | Downloads the agent from your server (checked against the release's signed `SHA256SUMS`), renames the runner `gha-<run>-<attempt>-<job>`, tags it, enrolls with the `HEIMDALL_ENROLL_TOKEN` secret, and starts the agent as a systemd unit |
| The build | Every later step | The agent watches them. `systemctl stop` of the agent is refused |
| `ERH Agent Monitor` (post) | End of the job | Writes a short job summary (host, agent ID, state, blocking, sensors loaded), then the job's **session receipt**: what it ran, installed, reached and read. The receipt is signed by your server and uploaded as an artifact (`erh-receipt-<job>-<agent>`), so you can check later that nobody changed it |
| Job end | `Runner.Worker` exits | The agent (`--exit-with-pid`) sends a shutdown notice, "job ended", and stops. The host shows as stopped, not silent |

Without the secret the step does nothing, so pull requests from forks build
as usual.

The action never prints the agent's own log or your server's address into
the job log, which is public in a public repository. The `dashboard-url`
output has the link to the job's host if you want it in a private
repository.

## Set it up

1. Get an enroll token for CI (see the
   [top-level README](../README.md#getting-an-enroll-token)). Tag it
   `source=github-actions` and give it as many uses as the jobs you expect
   before it expires. Each job enrolls once.
2. Add it as the repository secret `HEIMDALL_ENROLL_TOKEN`
   (`gh secret set HEIMDALL_ENROLL_TOKEN`) and set the repository variable
   `ERH_SERVER_URL` to `https://<your-server>`
   (`gh variable set ERH_SERVER_URL`).
3. Copy `agent-monitor/` into your repository (for example to
   `.github/actions/agent-monitor/`) and add the step after
   `actions/checkout`, as in the example workflow:

   ```yaml
   - uses: actions/checkout@<sha>
   - name: ERH Agent Monitor
     uses: ./.github/actions/agent-monitor
     with:
       enroll-token: ${{ secrets.HEIMDALL_ENROLL_TOKEN }}
       server-url: ${{ vars.ERH_SERVER_URL }}
   ```

4. Push, or run [`scripts/gha-run`](scripts/gha-run). It starts the example
   workflow and prints what the agent step said. In the dashboard the job's
   host appears as `gha-<run>-1-build`, tagged `vendor=github-actions`,
   `repo`, `workflow`, `run`, `sha` and more.

## Inputs

| Input | Default | Meaning |
| --- | --- | --- |
| `enroll-token` | | Enrollment token (a secret). Without it the step does nothing |
| `server-url` | | Your server, `https://<your-server>` |
| `enroll-url` | `<server-url>/api` | Enrollment URL, if it differs |
| `agent-url` | `<enroll-url>/v1/agent/<arch>` | Where to download the agent binary (a mirror); checked the same way |
| `agent-sha256` | | Optional strict pin, on top of the signature check |
| `release-key` | `release-key.pem` here | The release public key the signed `SHA256SUMS` must verify with |
| `tags` | | Extra host tags, one `key=value` per line |
| `response-policy` | `read_only` | `off`, `read_only` or `full` |
| `set-hostname` | `true` | Rename the runner so each job is its own host |
| `startup-timeout` | `90` | Seconds to wait for the agent to load its sensors |
| `fail-on-error` | `false` | Fail the job when the agent can't start |

Outputs: `agent-id`, `hostname`, `dashboard-url`.

## Things to know

- **The checkout isn't watched.** A local action needs the repository
  checked out first, so the agent starts just after `actions/checkout`.
- **The build is root too.** Hosted runners give the `runner` user
  passwordless sudo. A step can't stop the agent quietly: the only way is to
  kill the job, and the shutdown notice says so. But a step could read
  what earlier steps left on disk. Use a CI-only token with an expiry and a
  use limit.
- **Blocking works.** GitHub's `ubuntu-24.04` runners have BPF LSM active,
  so the agent can block execs and connections and protect itself from
  signals. The job summary's "Blocking" row confirms it for each job.
- **One host per job.** Each job enrolls as a new host and stays in the
  dashboard as stopped afterwards.
- **Not for `container:` jobs.** The action would run inside the container.
  Use `docker run` in a plain job instead.
- **Pin third-party actions to commit SHAs**, as the example workflow does.

## Self-hosted runners

| Your runners | Do this |
| --- | --- |
| Ephemeral VMs (one job each) | The same step as above. The runner user needs passwordless sudo and systemd. Each job enrolls as its own host |
| Long-lived machines | Install the agent once on the machine (**Hosts → Add agent** in the dashboard) instead. It watches every job; skip the step |
| Actions Runner Controller (ARC) on Kubernetes | Install the agent's node DaemonSet (see the Kubernetes example). Each runner pod is attributed by pod and namespace. The step in a runner pod can't load eBPF |

In a workflow for self-hosted runners only the `runs-on` changes:

```yaml
jobs:
  build:
    runs-on: [self-hosted, linux, x64]
    steps:
      - uses: actions/checkout@<sha>
      - uses: ./.github/actions/agent-monitor
        with:
          enroll-token: ${{ secrets.HEIMDALL_ENROLL_TOKEN }}
          server-url: ${{ vars.ERH_SERVER_URL }}
```
