#!/usr/bin/env bash
# vault-agent.sh: the Vault Agent's config, its start and the wait for the first render (INFRA-7 AC1, AC3).
source "$(dirname "$0")/lib.sh"

# fake vault: `vault agent -config=<file>` copies its config to $ROOT/agent.hcl, then as $FAKE_VAULT says
# renders every template destination (render), logs a failed login (fail) or does nothing (silent).
VAULT_FAKE='[ "$1" = agent ] || exit 0
cfg="${2#-config=}"
cp "$cfg" "$(dirname "$CALLS")/agent.hcl"
case "${FAKE_VAULT:-render}" in
  render)
    echo "auth.handler: authentication successful, sending token to sinks"
    echo token >"$HOME/.vault-token"
    sed -n "s/^ *destination *= *\"\(.*\)\"$/\1/p" "$cfg" | while read -r d; do mkdir -p "$(dirname "$d")"; : >"$d"; done ;;
  fail) echo "auth.handler: error authenticating: error=\"error unwrapping secret ID\"" ;;
esac'
start() {
  setup
  fake setsid 'exec "$@"' # util-linux on the box
  fake vault "$VAULT_FAKE"
  export BAKERS_VAULT_STATE="$ROOT/state"
  export VAULT_ADDR=https://vault.example VAULT_ROLE=member-anna VAULT_ROLE_ID=role-id-1 VAULT_WRAPPED_SECRET_ID=wrap-token-123
  export VAULT_AGENT_TEMPLATE='{{ with secret "secret/data/x/anna" }}BOX_GITLAB_TOKEN={{ .Data.data.t }}{{ end }}'
}
CFG() { echo "$ROOT/agent.hcl"; }
ENV_FILE="/.bakers/.bakers.env"

# A Vault box: the agent logs in with the wrapped secret-id and renders the given template into one private file.
start
mkdir -p "$HOME/.bakers" && echo OLD=1 >"$HOME$ENV_FILE" && echo old >"$HOME/.vault-token"
bash "$SCRIPTS/vault-agent.sh" >"$ROOT/out"
check "starts the agent with its config" has "$CALLS" "vault agent -config=$ROOT/state/agent.hcl"
check "detached in its own session" has "$CALLS" "setsid nohup vault agent"
check "role-id file" test "$(cat "$ROOT/state/role-id")" = role-id-1
check "wrapped secret-id file" test "$(cat "$ROOT/state/secret-id")" = wrap-token-123
check "secret-id file private" test "$(mode "$ROOT/state/secret-id")" = "-rw-------"
check "state directory private" test "$(mode "$ROOT/state")" = "drwx------"
check "approle auth" has "$(CFG)" 'method "approle"'
check "the secret-id is unwrapped, only from the owner's role" \
  has "$(CFG)" 'secret_id_response_wrapping_path    = "auth/approle/role/member-anna/secret-id"'
check "the secret-id file is removed after reading" has "$(CFG)" "remove_secret_id_file_after_reading = true"
check "token sink ~/.vault-token, 0600" has "$(CFG)" "path = \"$HOME/.vault-token\", mode = 384"
check "Vault address" has "$(CFG)" 'address = "https://vault.example"'
check "static secrets re-read every 2 minutes" has "$(CFG)" 'static_secret_render_interval = "2m"'
check "one template" test "$(grep -c '^template {' "$(CFG)")" -eq 1
check "rendered file private" has "$(CFG)" 'perms       = "0600"'
check "renders bakers' secrets file" has "$(CFG)" "destination = \"$HOME$ENV_FILE\""
check "runs the hook for every consumer" has "$(CFG)" '"--hook", "all"'
check "the template is the one the workspace was given" test "$(cat "$ROOT/state/box.ctmpl")" = "$VAULT_AGENT_TEMPLATE"
check "the config names no Vault path of its own" lacks "$(CFG)" 'secret/'
check "logged" has "$ROOT/out" "vault: signed in as member-anna"
check "hooks wait for install.sh (vault-apply.sh --ready)" test -e "$ROOT/state/initial"
check "no wrapping token in argv" lacks "$CALLS" wrap-token
check "no wrapping token in the log" lacks "$ROOT/out" wrap-token
check "no wrapping token in the config" lacks "$(CFG)" wrap-token

# A secret-id that cannot be unwrapped: the start says so at once and goes on.
start
FAKE_VAULT=fail VAULT_RENDER_WAIT=30 bash "$SCRIPTS/vault-agent.sh" >"$ROOT/out"
check "unusable secret-id logged" has "$ROOT/out" "vault: secret-id unusable, restart the workspace"
check "unusable secret-id: hooks still wait for install.sh" test -e "$ROOT/state/initial"

# No login in time: logged, and the file an earlier start rendered stays, so nothing is signed out.
start
mkdir -p "$HOME/.bakers" && echo OLD=1 >"$HOME$ENV_FILE" && echo old >"$HOME/.vault-token"
FAKE_VAULT=silent VAULT_RENDER_WAIT=1 bash "$SCRIPTS/vault-agent.sh" >"$ROOT/out"
check "no render logged" has "$ROOT/out" "vault: no render in 1s"
check "no render: the earlier file stays" test "$(cat "$HOME$ENV_FILE")" = OLD=1

# install.sh lifts the marker after its last apply, so no first-render hook overlaps a step (INFRA-7 F2).
line() { grep -n "$1" "$SCRIPTS/install.sh" | tail -1 | cut -d: -f1; }
check "install: --ready after the last apply" test "$(line 'vault-apply.sh" --ready')" -gt "$(line 'vault-apply.sh" frp')"

# A Vault box without a wrapping token (the build created none).
start
VAULT_WRAPPED_SECRET_ID='' bash "$SCRIPTS/vault-agent.sh" >"$ROOT/out"
check "no secret-id: logged" has "$ROOT/out" "vault: secret-id unusable, restart the workspace"
check "no secret-id: no agent" lacks "$CALLS" "vault agent"

# Not a Vault box: no agent; bakers' secrets file is the operator's and stays.
start
unset VAULT_ROLE_ID VAULT_WRAPPED_SECRET_ID
mkdir -p "$HOME/.bakers" && echo MINE=1 >"$HOME$ENV_FILE"
bash "$SCRIPTS/vault-agent.sh" >"$ROOT/out"
check "no Vault box: off" has "$ROOT/out" "vault: off"
check "no Vault box: no agent" lacks "$CALLS" vault
check "no Vault box: secrets file untouched" test "$(cat "$HOME$ENV_FILE")" = MINE=1

finish
