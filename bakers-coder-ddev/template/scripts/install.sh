#!/usr/bin/env bash
# Coder agent startup script of the bakers-coder template: configures, installs nothing. Every
# tool comes from the image at a pinned version (../image); a version bump is
# a new image. Each step logs its own lines and never fails the start.
set -uo pipefail

# The directories are overridable for tests/install.test.sh only.
S="${BAKERS_CODER_SHARE:-/usr/local/share/bakers-coder}"
BIN="${BAKERS_CODER_BIN:-/usr/local/bin}"

# On a Vault box the agent renders the box's tokens first; vault-apply.sh lays each consumer's file
# over the parameters and runs its step (README › Secrets). Elsewhere it runs the step as before.
bash "$S/vault-agent.sh"
bash "$S/vault-apply.sh" git
bash "$S/vault-apply.sh" bakers
bash "$S/vault-apply.sh" ddev
bash "$S/projects.sh"

# FRP first, so the machine config gets the zone it was enrolled for.
frp=$(bash "$S/vault-apply.sh" frp)
echo "$frp"
zone=$(sed -n 's/^frp: configured for //p' <<<"$frp")
# Runs are isolated (runtime-docker builds bakers' run image on the box at the first run) exactly
# when the conductors get a Claude token: on a Vault box CLAUDE_CODE_OAUTH_TOKEN in
# ~/.bakers/.bakers.env, which they read themselves, otherwise claude_oauth_token. Without one machine-config keeps the fallback permissions (README › Claude permissions).
isolated=""
if grep -qE '^(export +)?CLAUDE_CODE_OAUTH_TOKEN=.' "$HOME/.bakers/.bakers.env" 2>/dev/null || [ -n "${BOX_CLAUDE_OAUTH_TOKEN:-}" ]; then
  isolated=1
else
  echo "machine-config: no claude_oauth_token; runs not isolated"
  unset BOX_CLAUDE_OAUTH_TOKEN
fi
node "$S/machine-config.mjs" ${isolated:+--isolated} ${zone:+--frp "$zone"}

# Codex settings from the image, only when the home has none.
if [ ! -f "$HOME/.codex/config.toml" ]; then
  mkdir -p "$HOME/.codex" && cp "$S/codex-config.toml" "$HOME/.codex/config.toml" &&
    echo "codex: config.toml written"
fi

# Own session (setsid): herdr treats a server outside one as not surviving SSH loss and refuses saved machines.
setsid nohup herdr server >"${TMPDIR:-/tmp}/herdr-server.log" 2>&1 </dev/null &
echo "herdr: started"

# Cancel this box's runs, start the conductors, then let the box's machine take ticket assignments
# when conductor_autostart is on (README › Box start cancels runs, › Conductor autostart).
bash "$BIN/bakers-conductors" || true

# shortcut: removes the retired PM bot of an older template version;
# delete this block once every box runs this version. Silent on a box without it.
if [ -n "$(docker ps -aq --filter label=com.docker.compose.project=pm-bot 2>/dev/null)" ] || [ -e "$HOME/.pm-bot" ]; then
  docker compose -p pm-bot down --remove-orphans >/dev/null 2>&1
  rm -rf "$HOME/.pm-bot"
  echo "cleanup: retired PM bot removed"
fi
# Every consumer is applied: the agent's hooks run from now on, and a render that changed during the
# start is applied now (vault-apply.sh --ready).
bash "$S/vault-apply.sh" --ready

# The dashboard's conductor and Claude items read these loops' snapshots (README › Health).
setsid nohup bash "$S/health.sh" conductor-loop >/dev/null 2>&1 </dev/null &
setsid nohup bash "$S/health.sh" claude-loop >/dev/null 2>&1 </dev/null &
echo "health: loops started"
exit 0
