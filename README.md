# ERH Agent Monitor examples

ERH Agent Monitor is a kernel-level sensor for Linux. Add it to an AI
agent's cloud computer, a CI runner or a server with one command. Every
session becomes a record of the commands it ran, the hosts it reached and
the secrets it read, so you can catch an agent that leaks a key or calls
somewhere it shouldn't. See [erhlabs.com](https://erhlabs.com/).

This repository holds small, copyable examples that start the agent in
places where you can't install a service the usual way:

| Example | Where it runs | What starts the agent |
| --- | --- | --- |
| [`cursor/`](cursor/) | Cursor cloud agents | `.cursor/environment.json` (`install` + `start`) |
| [`claude-code-web/`](claude-code-web/) | Claude Code on the web | a `SessionStart` hook in `.claude/settings.json` |
| [`github-actions/`](github-actions/) | GitHub Actions jobs | a local action, one step after `actions/checkout` |

Each example downloads the agent from your ERH Agent Monitor server, checks
it against a pinned sha256 before running it, and enrolls with a token that
comes only from the platform's secret store. Without the token nothing
starts and the session or job runs as usual.

## Getting an enroll token

There's no public sign-up yet. [Join the waitlist](https://erhlabs.com/#contact)
and we'll set up your account. Then, in the dashboard, create an enrollment
token for each place you use: give it a short expiry, only as many uses as
you expect sessions or jobs, and a tag such as `source=cursor`. Your account
also gives you your server's address, which every example reads from
`ERH_SERVER_URL`.

## Names you'll see

The product is ERH Agent Monitor. The agent binary, its paths and its
variables still carry their earlier technical names (`heimdall-agent`,
`~/.heimdall`, `/var/tmp/heimdall`, `HEIMDALL_ENROLL_TOKEN` and other
`HEIMDALL_*` variables). They'll be renamed in a later release, with the
old names kept as aliases, and these examples will follow.

## Updating the agent pin

Every example pins the agent release by sha256 (currently release
`91e0aa37`, `92ac30c6…aa61`). When your server ships a new agent, the old pin
stops matching and the example refuses to run it. Copy the new `sha256`
from `<server>/api/v1/agent` into `agent.conf` (Cursor, Claude Code) or the
workflow's `agent-sha256` (GitHub Actions).

The server hands out the agent only to callers with credentials, so the
examples send the enrollment token as an `Authorization: Bearer` header
(never in the URL). To read the manifest yourself, do the same with the
token in a file:

```bash
printf 'header = "Authorization: Bearer %s"\n' "$(cat enroll-token)" | curl -fsS -K - <server>/api/v1/agent
```

## License

The example scripts and sample code in this repository are licensed under
the [Apache License 2.0](LICENSE). The ERH Agent Monitor agent they download
is proprietary software of ERH Labs. It isn't part of this repository, isn't
covered by that licence, and is governed by its own terms. See
[NOTICE](NOTICE).

Security issues: see [SECURITY.md](SECURITY.md).

## TODO before announcing

Recordings for each example, made fresh from this repository (or a scratch
copy of it) under its final name and the ERH Agent Monitor branding, on a
clean demo org with a neutral terminal prompt:

- [ ] `cursor/`: a Cursor cloud agent starting, its `cursor-<session>` host
  appearing in the dashboard, `status.sh` output. Record from a private
  scratch repository with `cursor/` at its root.
- [ ] `claude-code-web/`: a Claude Code on the web session starting, its
  host appearing, events arriving; ideally also a resume keeping its host.
- [ ] `github-actions/`: this repository's own workflow run via
  `github-actions/scripts/gha-run`, the job summary, and the job's host in
  the dashboard.
