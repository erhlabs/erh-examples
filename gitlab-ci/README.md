# ERH Agent Monitor in GitLab CI

> The ERH Agent Monitor agent is proprietary and is downloaded from your
> server at run time; it isn't in this repository. The scripts here are
> examples under this repository's [LICENSE](../LICENSE).

GitLab CI and GitLab Duo agent flows run as jobs on your runners, so the agent
goes where the job's processes run: the runner's machine.

| Your runners | Do this |
| --- | --- |
| A VM per job (custom executor, docker-autoscaler or instance executors, shell executor on throwaway VMs) | Extend `.erh-agent-monitor` in [`.gitlab-ci.yml`](.gitlab-ci.yml): each job enrolls as its own host, tagged with the project, pipeline, job, ref and user, and the agent stops when the job does |
| A long-lived machine (shell or docker executor) | Install the agent once on the machine (**Hosts → Add agent** in the dashboard). It watches every job, and Docker jobs show by container |
| The Kubernetes executor | Install the agent's node DaemonSet (see the Kubernetes example). Each job pod is attributed by pod and namespace |
| GitLab.com hosted runners | Not possible: jobs run in containers on shared VMs, where eBPF can't load |

## Set it up (per-job)

1. Copy [`erh-agent-monitor/`](erh-agent-monitor/) to the root of your
   repository.
2. Add the `.erh-agent-monitor` job from [`.gitlab-ci.yml`](.gitlab-ci.yml) to
   yours, and `extends: .erh-agent-monitor` in the jobs to watch. If a job has
   its own `before_script`, add the agent line at the top of it.
3. In **Settings → CI/CD → Variables** add `HEIMDALL_ENROLL_TOKEN` (masked,
   protected; a **CI runner** token from **Hosts → Add agent**) and
   `ERH_SERVER_URL` (`https://<your-server>`).
4. Run a pipeline. The job log shows `erh-agent-monitor: agent running as
   glci-<job id> (...)`, and the host appears in the dashboard.

The runner's user needs root or passwordless sudo. Without the token, sudo or
the kernel capabilities, the script prints why and the job runs as usual.

## Settings

| Variable | Default | |
| --- | --- | --- |
| `HEIMDALL_ENROLL_TOKEN` | | Enrollment token (required) |
| `ERH_SERVER_URL` | | Your server (required) |
| `ERH_SET_HOSTNAME` | `1` in the template | Rename the machine `glci-<job id>`: only on runners thrown away after the job |
| `ERH_TAGS` | | Extra `key=value` tags, one per line |
| `ERH_POLICY` | | A local blocking policy (YAML) |
| `HEIMDALL_AGENT_SHA256` | | Strict pin on top of the signature check |
