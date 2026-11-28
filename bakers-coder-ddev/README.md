# bakers-coder-ddev

A Coder workspace for bakers.build with DDEV: a template (`template/`) and its image (`image/`).
The box runs bakers conductors, DDEV with its own Docker daemon (Sysbox), and signs `glab`, `gh`
and `bakers` in.

## Secrets

The template knows no Vault path. A workspace gets its secrets one of two ways:

- **Vault Agent template** (parameter `vault_agent_template`). The box logs in to Vault and
  renders the template into `~/.bakers/.bakers.env`, the secrets file bakers reads itself. It
  re-reads Vault every 2 minutes; a changed token is applied without a restart. No secret is in the
  workspace's environment.
- **Parameters** (`gitlab_token`, `github_token`, …), when no template is given.

The template you pass renders one `KEY=value` line per secret, in
[bakers' format](https://bakers.build/configuration/machine#secrets-file):

```text
{{ with secret "secret/data/some/path" }}
BOX_GITLAB_TOKEN={{ .Data.data.gitlab_token }}
CLAUDE_CODE_OAUTH_TOKEN={{ .Data.data.claude_token }}
{{ end }}
```

| Key | Who uses it |
| --- | --- |
| `BOX_GITLAB_TOKEN`, `BOX_GITHUB_TOKEN` | the box: `glab`, `gh` and git credentials |
| `BAKERS_CLIENT_SECRET` | the box: the bakers.build sign-in |
| `BOX_FRP_ENROLLMENT`, `FRP_*` | the box: preview links |
| `DDEV_WEB_<NAME>` | the box: `NAME` in every project's web container |
| anything else, e.g. `CLAUDE_CODE_OAUTH_TOKEN` | bakers: its conductors read the file and restart themselves when it changes |

The template holds paths, never secrets. On a Vault box the render replaces a hand-written
`~/.bakers/.bakers.env`. A box that leaves Vault mode keeps the last rendered file; delete it by
hand.

### What limits a box

The box logs in with the AppRole `<vault_role_prefix><owner>`, the Coder username of the
workspace's owner. The Coder server picks that role, a parameter cannot. So the policy of that
role in Vault decides what a box may read; a template that points elsewhere is refused by Vault.
Give each role a policy for its owner's secrets only.

The Coder server's token (`vault_token`) needs: read `auth/approle/role/<role>/role-id` and
update `auth/approle/role/<role>/secret-id`.

## Tools

From the image, under `/usr/local`: `bakers`, `herdr`, `claude`, `codex`, `cursor-agent`, `gh`, `glab`, `cloudflared`, `frpc`, `vault`, `ss`, Playwright with Chromium (`PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright`), Docker and DDEV. `/usr/local/bin` comes first on `PATH`, so copies an older home volume still holds in `~/.local/bin` or `~/.npm-global/bin` never win. Nothing updates on start (`DISABLE_AUTOUPDATER=1`); a version bump is a new image ([Image](#image)).

Claude Code reads `/etc/claude-code/managed-settings.json` from the image: `DISABLE_AUTOUPDATER` and the `superpowers` plugin, and no marketplaces, since a managed marketplace blocks a project's marketplace of the same name from another source. A project brings its marketplaces in its own `.claude/settings.json`, by `https://` URL: the box has no SSH key.

## Prerequisites

- A Coder deployment with a Docker host on amd64 that has the [Sysbox](https://github.com/nestybox/sysbox) runtime (`sysbox-runc`).
- The image is public and the template pins it by digest ([Image](#image)).


## Variables

| Variable | Meaning |
| --- | --- |
| `image` | the workspace image, pinned by digest |
| `vault_addr`, `vault_token` | Vault and the Coder server's token; empty: no Vault mode |
| `vault_role_prefix` | prefix of the owner's AppRole, default `member-` |
| `gitlab_host` | GitLab host `glab` signs in to, default `gitlab.com` |
| `bakers_url` | default bakers.build server |
| `registry_address`, `registry_username`, `registry_password` | only for a private copy of the image |
| `cpu`, `memory`, `disk_size`, `docker_host` | resources and the Docker host |

## Image

`image/base` is Ubuntu 24.04 with Docker, Node and DDEV; `image/` adds the pinned tools (bakers,
Claude Code, `gh`, `glab`, Vault, …). The workflow `image` builds both, runs the smoke test and
pushes them to `ghcr.io/bakers-build/bakers-coder-ddev`: `next` as `:next`, `main` as `:main` and
`:latest`, a tag `v<version>` as `:v<version>`. Its summary prints the line for the `image`
variable.

## Git

| Parameter | Value |
|---|---|
| `github_token` | The GitHub service account's access token (`repo`), masked. Empty: no GitHub sign-in |
| `gitlab_token` | The GitLab service account's access token (host: variable `gitlab_host`) (`api`, `write_repository`), masked. Empty: no GitLab sign-in |
| `git_user_name`, `git_user_email` | The commit identity |

On every start [`scripts/git-setup.sh`](scripts/git-setup.sh) hands each token on stdin to `gh auth login` and `glab auth login`, then makes them git's credential helpers for `github.com` (`gh auth setup-git`) and the GitLab host (`glab auth git-credential`). The tokens live only in the CLIs' own stores in the home volume (`~/.config/gh`, `~/.config/glab-cli`); they reach no argument list or log. An empty token signs its host out, so clearing the parameter revokes the box's earlier login. Log lines: `git: <host> signed in`, `skipped (no token; signed out)` or `sign-in failed`.

On a box without [Vault mode](#secrets), the git tokens, `bakers_client_secret` and `frp_enrollment` reach the start script through the Coder agent's environment, so every session on the box can read them. That is accepted: the box's agents act with these accounts anyway. A registered box takes them from Vault instead.

## bakers.build sign-in

| Parameter | Value |
|---|---|
| `bakers_url` | The bakers.build server, `https://app.bakers.build` by default |
| `bakers_client_id` | Client ID of the box's bakers.build consumer (client credentials) |
| `bakers_client_secret` | Its secret, masked |

When `~/.bakers/connections/default.js` is missing, [`scripts/bakers-setup.sh`](scripts/bakers-setup.sh) runs `bakers init --scope all --auth-type client_credentials --secret-env …` against `bakers_url` with the workspace name as label, then `bakers auth login`. `bakers init` stores the secret in `~/.bakers/connections/default.js` (mode 0600) and writes the machine identity. A box that already has a connection only runs `bakers auth login` on each start, so a failed login is retried by the next start. To switch clients, delete that file and restart. Log lines: `bakers: signed in to <url>`, `signed in (existing connection)`, `skipped (no OAuth client)` or `sign-in failed; retried on the next start`.

## Projects

`projects` takes HTTPS repository URLs, separated by spaces, commas or new lines. They must be `https://`: the box has no SSH key, so an `ssh://` or `git@` URL is skipped, and the bakers project's repository URL must be `https://` as well ([NEW-BOX.md](NEW-BOX.md) stops at a project whose URL is not). Each start clones a missing one into `~/projects/<repo-name>` with the service accounts' credentials, before the conductors start, so they read the current `.bakers/project.config.js`.

An existing checkout is fast-forwarded to its project's default branch on `origin`. The default branch is `repository.default_branch` of the checkout's bakers project, which `bakers info` finds from the checkout's own `.bakers/project.config.js`. The start fetches `origin` and runs `git merge --ff-only --no-autostash origin/<default>` in the checkout. Git's own fast-forward refusal is the only guard, even with `merge.autoStash` set in the git config: nothing is reset, stashed, merged or checked out, local changes the fast-forward does not touch are carried over, untracked files (`.bakers/*.local.js`, `conductor.config.bootstrapped.json`) stay as they are, and run worktrees under `.bakers-worktrees/` and their branches are never moved. A checkout left on another branch is fast-forwarded onto `origin/<default>` when git can. The fetch and the bakers lookup are each bounded by `PROJECTS_FETCH_TIMEOUT` seconds (60) and never prompt; a failure keeps the checkout and the start goes on.

Log lines, one per URL: `projects: cloned <path>`, `failed <url>`, `skipped <url> (not an https:// URL)`, `updated <path> <old>..<new>`, or `kept <path>` with the reason:

| Reason | The checkout is kept because |
|---|---|
| `(up to date)` | it already contains `origin/<default>` |
| `(not fast-forwarded)` | git refused: its history diverged, or a local change or untracked file is in the way |
| `(no default branch)` | it has no `.bakers/project.config.js`, the bakers lookup failed or gave no default branch, or `origin` has no such branch |
| `(fetch failed)` | `origin` could not be fetched in time |

A URL with credentials (`https://user:token@…`) is skipped without being logged; the `github_token` and `gitlab_token` parameters sign git in.

## Previews

`frp_enrollment` takes the box's FRP enrollment string, `bkfrp1.<base64url JSON {server, port, zone, user, token}>` (masked). Without it, the FRP keys of the Vault Agent template ([Secrets](#secrets)) configure the box: `FRP_SERVER`, `FRP_PORT`, `FRP_ZONE`, `FRP_TOKEN`, optionally `FRP_TRUSTED_CA_PEM` (a private CA, written to `~/.config/frp/ca.pem`, 0600) and `FRP_TLS_SERVER_NAME` (the name in the frps certificate), with the box name `coder-<workspace>` as the frp user, so a preview host carries no person's name. The enrollment carries no TLS data, so these two keys apply to an enrollment as well: without them frpc checks the server's own name against the system CA, and an frps whose certificate names another host closes the session (`login to the server failed: session shutdown`). With either, each start:

- writes `~/.config/frp/frpc.json` (0600) in the shape [`@bakers-build/addon-ports-frp`](https://github.com/bakers-build/bakers-build/blob/next/bakers-cli/addons/ports-frp/README.md) accepts: the server and token from the enrollment, the loopback admin API on port 7400 with a password generated once into `~/.config/frp/admin-password` (0600), server TLS verified against the system CA bundle or the Vault CA, and `~/.bakers/frp/routes.json` as its only include;
- starts `frpc` (`/tmp/frpc.log`);
- has the [machine config](#machine-config) add the ports entry and `tunnel: true`, so runs get `BB_TUNNEL=1` and `bakers ports up web` returns an FRP URL.

A malformed string writes nothing and logs `frp: enrollment malformed`, a malformed `FRP_TLS_SERVER_NAME` `frp: FRP_TLS_SERVER_NAME malformed`; incomplete Vault variables log `frp: Vault variables incomplete`. Neither: no previews. Without `FRP_TRUSTED_CA_PEM`, the frps certificate must verify against the system CA bundle.

## Machine config

[`scripts/machine-config.mjs`](scripts/machine-config.mjs) owns these entries of `~/.bakers/machine.config.js` and marks each line with `// bakers-coder`: with the Claude token, the `@bakers-build/addon-runtime-docker` entry, `permissions: { mode: 'yolo' }` and plain Claude and Codex entries ([isolated runs](#claude-permissions)); otherwise the `@bakers-build/addon-claude` entry in [custom permissions](#claude-permissions) and the `@bakers-build/addon-codex` addon; and with FRP the `@bakers-build/addon-ports` entry over frp, and `tunnel: true`. The ports entry writes the frp transport with [`addon-ports-frp`](https://github.com/bakers-build/bakers-build/blob/next/bakers-cli/addons/ports-frp/README.md)'s option names (`zone`, `client_config_path`, `admin_port`, `admin_user`, `admin_password`); with any other key ports turns sharing off. It names `@bakers-build/addon-ddev` in `claimers`, so a worktree's running DDEV services (`web`, `mailpit`, …) are shared, and it also shares a VitePress docs preview as `docs` (Storybook stays the addon's default). An older box's marked ports line is replaced by the current one on its next start. Without the token it also writes `permissions: { mode: 'sandbox' }`, so Codex runs on the box are [sandboxed](https://github.com/bakers-build/bakers-build/blob/next/docs/provision/security/execution.md) and a CLI upgrade that changes the default mode does not change the box; the Claude entry's own `permissions` replaces this mode and a project's for Claude. Every other line stays; an entry, `tunnel` or `permissions` key you wrote yourself wins. A missing file is created with a new `machine_id` and the workspace name as label (mode 0600). A file that does not load, or whose `addons` list is not written as `addons: [` on its own line, stays untouched and the log names what to add by hand. Cursor is installed but not registered as an agent.

### Claude permissions

**Isolated runs (the default once set up):** every agent run starts in its own container (`@bakers-build/addon-runtime-docker`) in the box's own Docker, and runs with `permissions: { mode: 'yolo' }`: no permission prompt, no allowlist, no denials. The container is the boundary, not Claude's rules. The image is bakers' own run image: the template sets no `image`, so runtime-docker builds it on the box at the first run of each agent (that first run takes longer) and reuses it afterwards. A bakers upgrade brings its new image. The box needs a bakers release whose run image carries Claude Code, Codex and Playwright with Chromium. It takes two things:

1. The Claude token: on a Vault box the key `CLAUDE_CODE_OAUTH_TOKEN` of its template ([Secrets](#secrets)), which the conductors read from `~/.bakers/.bakers.env` themselves; otherwise the workspace parameter **Agents: Claude OAuth token** (`claude_oauth_token`, masked; from `claude setup-token`). runtime-docker hands a run its agent's credential from the conductor's environment, so the token goes to `bakers oven start` only, as `CLAUDE_CODE_OAUTH_TOKEN` ([`scripts/conductors.sh`](scripts/conductors.sh)). Sessions see it only as `BOX_CLAUDE_OAUTH_TOKEN` (on a Vault box only in that file), never under Claude's own variable. Without it the runs are not isolated. `bakers-conductors` passes it only while `~/.bakers/machine.config.js` holds the runtime-docker entry, so a box whose runs are not isolated (no token, or a hand-written config without that entry) never hands it to a conductor. Codex keeps its `codex login` (`~/.codex/auth.json`, shared into the run by addon-codex).
2. With the token, [`scripts/install.sh`](scripts/install.sh) runs `machine-config.mjs --isolated`, which writes the runtime entry `{ use: '@bakers-build/addon-runtime-docker', with: { network: 'host' } }`, `permissions: { mode: 'yolo' }` and plain Claude and Codex entries, replacing the fallback lines, or the image-pinned runtime line, of an older start.

A conductor you start by hand (`bakers oven start` in a shell) has no `CLAUDE_CODE_OAUTH_TOKEN`, and its Claude runs fail with runtime-docker's credential hint. Restart conductors with `bash /usr/local/bin/bakers-conductors`: it passes the token only while the runs are isolated. It first cancels every active run of this box, as on a [box start](#box-start-cancels-runs), so run it only when no run should survive. Do not prefix `CLAUDE_CODE_OAUTH_TOKEN=$BOX_CLAUDE_OAUTH_TOKEN` yourself, because on a box without the runtime-docker entry that hands the token to runs that are not isolated.

**What a run sees:** its worktree, its own `.git` (the run clone, not the parent repository), the bakers CLI build read-only, its private run home (`~/.cache/bakers/runtime/<run>`, `HOME` inside), and what the agent addons share into it: Claude's plugins and transcripts, Codex's `auth.json`. Its environment is the run's own (core variables, ticket `env_vars`, the agent's credential). The network is the box's (`network: 'host'`), so DDEV sites, previews, the model API and the conductor's tool server are reachable. Everything beyond the worktree (DDEV, provisioning, ports, push and merge request) goes through the conductor's `bakers` tools; a run has no Docker socket and none of the box's sign-ins, so a project's deliver step must use the conductor's forge tools, not `glab` or `gh`.

**What a run cannot see:** `~/.bakers` (connection secret, machine config), `~/.config/gh`, `~/.config/glab-cli`, `~/.ddev`, `~/.ssh`, `~/.docker`, other worktrees and checkouts, the Docker socket, and the Coder agent's environment (`CODER_AGENT_TOKEN`, `BOX_*` tokens, `BAKERS_CLIENT_SECRET`, Vault keys). Host networking still reaches every service that listens on the box's localhost: other worktrees' DDEV sites and their published database ports, and the frpc admin API (password-protected). The sign-in files above are not network services.

**How to check it** on a box, while a run is active (`docker ps --filter label=build.bakers.run`):

```sh
grep -E '^machine-config:' /tmp/coder-startup-script.log                  # machine-config: runs isolated in bakers' run image
grep -E "runtime-docker|mode" ~/.bakers/machine.config.js                 # the runtime entry and yolo
docker inspect bb-run-<uuid> --format '{{json .Mounts}}'                   # only the paths above
docker exec bb-run-<uuid> sh -c 'for p in /home/coder/.bakers /home/coder/.config/gh /home/coder/.config/glab-cli /home/coder/.ddev /home/coder/.ssh /var/run/docker.sock; do test -e $p && echo PRESENT $p || echo absent $p; done; env | cut -d= -f1; command -v glab || echo no glab'
```

Every path must be `absent`, and the variable names must hold no `CODER_AGENT_TOKEN`, `BOX_`, `GITLAB`, `GITHUB` or `BAKERS_CLIENT` key.

**Fallback, not isolated:** without the Claude token, the start log says `runs not isolated` and machine-config keeps the setup below. It never writes `yolo` without the runtime entry.

- **Why not `sandbox`:** Claude Code's Linux sandbox is bubblewrap with a new PID namespace and its own `/proc` (`--unshare-pid --proc /proc`). Under `sysbox-runc` that mount fails (`bwrap: Can't mount proc on /newroot/proc: Invalid argument`, a known Sysbox limitation), so every sandboxed Bash call fails and `enableWeakerNestedSandbox` does not help.
- **What the rules allow:** the entry is `{ use: '@bakers-build/addon-claude', with: { permissions: 'custom', config } }`, and addon-claude passes `config` as `--settings`. Its `permissions.defaultMode` is `dontAsk`, so anything not allowed is denied at once and an unattended run never waits at a prompt. Allowed: edits in the worktree (`Edit(./**)`), the conductor's `bakers` tools (`mcp__bakers`), `AskUserQuestion`, `Skill`, reading agent homes (`Read(~/.cache/bakers/agent-homes/**)`), and Bash as prefix rules for `git status`, `diff`, `log`, `add`, `commit`, `rebase`, `merge`. Reading `~/.ssh` and `~/.bakers` is denied. Codex follows the machine's `sandbox` mode.
- **What is lost:** there is no OS sandbox. A prefix rule does not check git's own flags (`git rebase --exec`, `git log --output`, `git commit -F`), the `Read` denials do not apply to files git opens, and git hooks run unconfined. Compound shell commands are denied, which is what isolated runs fix.

A hand-written `addon-claude`, `addon-runtime-docker` or `permissions` entry in `~/.bakers/machine.config.js` wins over both setups and is logged.

## Health

The workspace page in the Coder dashboard shows three items besides `coder stat`, from [`scripts/health.sh`](scripts/health.sh):

| Item | Shows | Refresh |
|---|---|---|
| Conductor | `<checkout> <status>` per conductor checkout, from a snapshot a background loop takes every 30 s with `bakers oven status` (at most 20 s each); `unknown` when the snapshot is older than 90 s; `(refused: <server detail>)` while the newest claim in the checkout's `.bakers/log.txt` was refused (`claims refused by the server`, e.g. HTTP 426 when the image's bakers is below the server's minimum), until `claims accepted again` | 30 s |
| Vault | `signed in (restart within Nd)`; `vault: token expires in Nh, restart the workspace` 3 days before the token's 32-day maximum; `vault: secret-id unusable, restart the workspace` when the agent cannot log in; `down (agent stopped)`; `off (not a Vault box)` ([Secrets](#secrets)) | 60 s |
| Claude | the agents' subscription usage, as `/usage` shows it: `5h 37 % (resets 14:00), 7d 53 % (resets Fri 09:00)`, whole percentages, reset times in Berlin time, `–` for a window the answer lacks. From a snapshot a background loop takes every 5 min; `off (no token)` when the box has no Claude token (no request is made); `n/a (token cannot read usage)` for a token without the `user:profile` scope, which a `claude setup-token` token lacks (`403 permission_error`; the loop then asks hourly); `unknown (rate limited)` after a `429` (the loop waits the answer's `Retry-After` when that is longer than 5 min); `unknown (<HTTP status>)` for another refused call, for example `401` for a dead token; `unknown (no answer)` when the call fails or takes over 5 s; `unknown (bad answer)` when the answer cannot be read; `unknown (no status yet)` before the loop's first snapshot; `unknown (no status for Ns)` once the snapshot is 5 min older than the loop's wait (10 min normally, 65 min after `n/a`, `Retry-After` plus 5 min after a `429`; the wait is in `/tmp/bakers-health/claude.wait`). An `unknown` never keeps the last percentages | 60 s |

The Claude item uses the conductors' token ([Secrets](#secrets)): `CLAUDE_CODE_OAUTH_TOKEN` of `~/.bakers/.bakers.env` when it is set (a Vault box), else the parameter `claude_oauth_token`. The token goes to `curl` in the `Authorization` header through stdin, so it is never in a process's arguments, the snapshot or a log. The endpoint (`api.anthropic.com/api/oauth/usage` with `anthropic-beta: oauth-2025-04-20`) is the undocumented one Claude Code's `/usage` reads; it is pinned at the top of `scripts/health.sh`.


## Logs

`/tmp/coder-startup-script.log` holds the start's lines. `/tmp/bakers-conductors.log` holds the conductor autostart's retries, `/tmp/herdr-server.log` and `/tmp/frpc.log` the services' output, `/tmp/bakers-health/conductor` and `/tmp/bakers-health/claude` the conductor and Claude snapshots, `/tmp/bakers-vault/agent.log` the [Vault Agent](#secrets). `/tmp` lives for one start.

## Conductor autostart

**Start conductors on workspace start** (`conductor_autostart`) is on by default: every start runs `bakers oven start` in each `~/projects/*` checkout that has `.bakers/project.config.js` ([`scripts/conductors.sh`](scripts/conductors.sh)). The startup log has one line per checkout: `conductors: started <path>`, `failed <path>: <reason>`, or `waiting <path>: <reason>` when the conductor of the previous start still counts as live; that one is retried every 30 seconds for up to 12 minutes (`/tmp/bakers-conductors.log`).

### Assignment

A PM agent sets the box's conductor on its tickets with its group's own service account, and bakers.build refuses that while the conductor's machine forbids assignment by others. A newly registered machine starts on `forbid`, and only its owner, the box's service account, may change it; nobody signs in as that account. bakers.build creates the `bb_machine` only on the conductor's first heartbeat, so on a new box the machine exists only once its conductor has come online. So every start, as its last step, [`scripts/conductors.sh`](scripts/conductors.sh) reads the box's `bb_machine` over JSON:API (`/jsonapi/bb_machine/bb_machine?filter[host_key]=<machine_id>`) with a token from `bakers auth token`, and PATCHes `assignment` to `allow` when it is not. With autostart on, that is after the conductors have started; a checkout whose conductor is retried in the background takes the step with it, after its retry, and the line goes to `/tmp/bakers-conductors.log` instead. With autostart off, the step needs a machine registered on an earlier start. The bearer reaches curl on its stdin, never argv; each call is bounded by `BAKERS_ASSIGNMENT_TIMEOUT` seconds (20). The startup log (or the retry log) has one line:

- `conductors: assignment allow set`
- `conductors: assignment already allow`
- `conductors: assignment failed: <reason>`: no `machine_id`, no bakers token, no such machine, or an HTTP status other than 200. The start goes on; Paperclip's tickets then stay unassigned until the setting is `allow`.

`bakers_conductor_list` shows the result per conductor as `assignment` (with `assignment_setting: machine`).

## Box start cancels runs

A workspace start or rebuild replaces the container, so every agent of the previous start is gone. On bakers.build their runs would stay `running` (or `claimed`) and block their tickets. So every start, with [conductor autostart](#conductor-autostart) on or off and before any `bakers oven start`, cancels this box's active runs with one call ([`scripts/conductors.sh`](scripts/conductors.sh)):

```sh
bakers tools bakers_run_cancel --data '{"machine_id":"<machine_id>","reason":"box restart"}'
```

`machine_id` comes from `~/.bakers/machine.config.js` ([machine config](#machine-config)). bakers.build cancels every `claimed` or `running` run of this machine's conductors, across projects, and posts one comment per affected ticket (`Run <uuid> cancelled by <account>: box restart`). The tickets keep their state, labels and freeze, and a cancelled run is not a failed run, so once the conductor is online it claims a fresh run for each. Runs on other boxes are untouched: a ticket moved to another box keeps its run there.

Only a box start cancels. Restarting a conductor (`bakers oven stop`/`start`) or herdr on a running box cancels nothing.

A parameter of an existing workspace is changed with `coder restart <workspace> --parameter name=value --yes`: the restart applies it, and like every start it cancels the box's runs. `coder update` only moves a workspace to a new template version; on a current one it answers `Workspace is up-to-date` and changes no parameter.

The startup log has one line:

- `conductors: box restart cancelled <n> runs: <ticket> …`
- `conductors: box restart cancelled no run`
- `conductors: box restart cancel failed: <reason>`: no `machine_id`, a refused call, unreadable output, or no answer within `BAKERS_CANCEL_TIMEOUT` seconds (20). The start goes on, and the runs stay active until cancelled by hand.

It depends on two things:

- The server needs `bakers_run_cancel` with `machine_id`, which is only on bakers.build `next` (dev.develop.bakers.build) for now. Elsewhere every start logs `cancel failed`.
- The box's signed-in account must own the machine, which holds when this box's own conductors registered it. Runs the account may not cancel are left alone.

## Tests

```sh
bash bakers-coder-ddev/template/tests/run.sh
```

Needs bash, git, node, jq, python3 and terraform (or Docker).
