#!/usr/bin/env bash
# install.sh: runs are isolated exactly when the box has a Claude token (claude_oauth_token as
# BOX_CLAUDE_OAUTH_TOKEN); only then does the token reach the conductors (README › Claude permissions).
source "$(dirname "$0")/lib.sh"

# box: install.sh against stub steps. Each stub logs its argv to $CALLS; bakers-conductors also
# logs whether it sees the token.
box() {
  setup
  export FAKE="$ROOT" BAKERS_CODER_SHARE="$ROOT/share" BAKERS_CODER_BIN="$ROOT/usrbin"
  mkdir -p "$BAKERS_CODER_SHARE" "$BAKERS_CODER_BIN"
  for step in vault-agent projects health; do
    : >"$BAKERS_CODER_SHARE/$step.sh"
  done
  echo 'echo "vault-apply $*" >>"$CALLS"' >"$BAKERS_CODER_SHARE/vault-apply.sh"
  echo 'import fs from "node:fs"; fs.appendFileSync(process.env.CALLS, `machine-config ${process.argv.slice(2).join(" ")}\n`);' \
    >"$BAKERS_CODER_SHARE/machine-config.mjs"
  : >"$BAKERS_CODER_SHARE/codex-config.toml"
  echo 'echo "bakers-conductors box=${BOX_CLAUDE_OAUTH_TOKEN:-}" >>"$CALLS"' >"$BAKERS_CODER_BIN/bakers-conductors"
  fake setsid 'exec "$@"'
  fake herdr
}

run() { bash "$SCRIPTS/install.sh" >"$ROOT/out" 2>&1 </dev/null; }
# soon FILE TEXT: has, for a line a detached (setsid … &) start writes after install.sh exits; up to 5s.
soon() {
  local _
  for _ in $(seq 50); do has "$@" && return 0; sleep 0.1; done
  return 1
}

# A token: isolated runs, the conductors get the token.
box
BOX_CLAUDE_OAUTH_TOKEN=sk-ant-oat-test-999 run
check "token: machine-config isolates the runs" has "$CALLS" "machine-config --isolated"
check "token: the conductors get the token" has "$CALLS" "bakers-conductors box=sk-ant-oat-test-999"
check "token: no image is pulled" lacks "$ROOT/out" "agent-image"
check "starts the conductor health loop" soon "$CALLS" "setsid nohup bash $BAKERS_CODER_SHARE/health.sh conductor-loop"
check "starts the Claude usage loop" soon "$CALLS" "setsid nohup bash $BAKERS_CODER_SHARE/health.sh claude-loop"

# No token: not isolated, logged, and the conductors start without one.
box
run
check "no token: machine-config runs" has "$CALLS" "machine-config"
check "no token: machine-config does not isolate" lacks "$CALLS" "--isolated"
check "no token: the conductors start" has "$CALLS" "bakers-conductors box="
check "no token: logged" has "$ROOT/out" "machine-config: no claude_oauth_token; runs not isolated"

# A Vault box: no parameter in the environment; the token vault-apply.sh wrote isolates the runs
# (conductors.sh reads the same file).
box
mkdir -p "$HOME/.config/bakers-coder" && printf 'sk-ant-oat-vault-111' >"$HOME/.config/bakers-coder/claude-token"
run
check "Vault token: machine-config isolates the runs" has "$CALLS" "machine-config --isolated"
check "Vault token: not logged as missing" lacks "$ROOT/out" "no claude_oauth_token"
check "Vault token: not in the log" lacks "$ROOT/out" sk-ant-oat-vault

# A box that ran the PM bot loses it on its first start with this version (README › Retiring the PM
# bot): the compose project goes, then ~/.pm-bot and its env file, with one line. A second start is silent.
box
fake docker '[ "$1" = ps ] && [ -e "$FAKE/bot-up" ] && echo c0ffee; [ "$1" = compose ] && rm -f "$FAKE/bot-up"; true'
touch "$FAKE/bot-up"
mkdir -p "$HOME/.pm-bot/data" "$HOME/.config/bakers-coder/secrets"
echo SLACK_BOT_TOKEN=xoxb-1 >"$HOME/.pm-bot/data/.env"
echo x >"$HOME/.config/bakers-coder/secrets/pm-bot.env"
run
check "old bot: its compose project goes down" has "$CALLS" "docker compose -p pm-bot down --remove-orphans"
check "old bot: ~/.pm-bot is deleted" test ! -e "$HOME/.pm-bot"
check "old bot: its env file is deleted" test ! -e "$HOME/.config/bakers-coder/secrets/pm-bot.env"
check "old bot: one line" test "$(grep -c '^cleanup: ' "$ROOT/out")" -eq 1
: >"$CALLS"
run
check "second start: no compose call" lacks "$CALLS" "docker compose"
check "second start: no line" lacks "$ROOT/out" "cleanup:"

finish
