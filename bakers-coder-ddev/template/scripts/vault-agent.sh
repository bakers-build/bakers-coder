#!/usr/bin/env bash
# The box's Vault Agent (README › Secrets), first step of install.sh. On a Vault box the agent
# environment holds VAULT_ADDR, VAULT_ROLE, VAULT_ROLE_ID, VAULT_WRAPPED_SECRET_ID (a single-use
# secret-id response-wrapped for 10 minutes) and VAULT_AGENT_TEMPLATE, the template the workspace
# was given. The box knows no Vault path itself: every path is in that template.
# This writes the agent's config and starts it detached:
#   - it unwraps the secret-id (only one wrapped for auth/approle/role/<role>/secret-id), logs in
#     and keeps its token, renewed, in ~/.vault-token (0600);
#   - it renders the template into ~/.config/bakers-coder/secrets/box.env (0600), re-reads Vault
#     every 2 minutes and runs `vault-apply.sh --hook all` when the file changes.
# It waits up to VAULT_RENDER_WAIT seconds (60) for the first render, then install.sh applies every
# consumer itself; hooks wait until its last step, `vault-apply.sh --ready`. One line in the startup log:
#   vault: signed in as <role>
#   vault: secret-id unusable, restart the workspace
#   vault: no render in <n>s            (each step keeps what the box has; a later render applies)
#   vault: off (not a Vault box)
# It never fails the workspace start.
set -uo pipefail

S="$(cd "$(dirname "$0")" && pwd)"
SECRETS="$HOME/.config/bakers-coder/secrets"
STATE="${BAKERS_VAULT_STATE:-${TMPDIR:-/tmp}/bakers-vault}"
WAIT="${VAULT_RENDER_WAIT:-60}"

if [ -z "${VAULT_ROLE_ID:-}" ]; then
  # Files an earlier start as a Vault box rendered; vault-apply.sh ignores them, but they hold tokens.
  # The Claude token from Vault goes too: the parameter's applies (conductors.sh).
  rm -rf "$SECRETS" "$HOME/.config/bakers-coder/claude-token"
  echo "vault: off (not a Vault box)"
  exit 0
fi
mkdir -p "$STATE" && chmod 700 "$STATE"
if [ -z "${VAULT_WRAPPED_SECRET_ID:-}" ]; then
  echo "vault: secret-id unusable, restart the workspace"
  exit 0
fi

rm -rf "$SECRETS"
mkdir -p "$SECRETS" && chmod 700 "$SECRETS"
# Hooks wait until install.sh has applied the first render (vault-apply.sh).
touch "$STATE/initial"
(umask 077 && printf '%s' "$VAULT_ROLE_ID" >"$STATE/role-id" && printf '%s' "$VAULT_WRAPPED_SECRET_ID" >"$STATE/secret-id")
# The template holds paths, no secrets; a file keeps it out of the config's quoting.
printf '%s\n' "${VAULT_AGENT_TEMPLATE:-}" >"$STATE/box.ctmpl"

cat >"$STATE/agent.hcl" <<EOF2
pid_file = "$STATE/agent.pid"

vault {
  address = "$VAULT_ADDR"
}

auto_auth {
  method "approle" {
    config = {
      role_id_file_path                   = "$STATE/role-id"
      secret_id_file_path                 = "$STATE/secret-id"
      secret_id_response_wrapping_path    = "auth/approle/role/$VAULT_ROLE/secret-id"
      remove_secret_id_file_after_reading = true
    }
  }
  sink "file" {
    config = { path = "$HOME/.vault-token", mode = 384 }
  }
}

template_config {
  static_secret_render_interval = "${VAULT_RENDER_INTERVAL:-2m}"
  exit_on_retry_failure         = false
}

template {
  source      = "$STATE/box.ctmpl"
  destination = "$SECRETS/box.env"
  perms       = "0600"
  exec {
    command = ["bash", "$S/vault-apply.sh", "--hook", "all"]
    timeout = "300s"
  }
}
EOF2

setsid nohup vault agent -config="$STATE/agent.hcl" >"$STATE/agent.log" 2>&1 </dev/null &

result="no render in ${WAIT}s"
for _ in $(seq "$WAIT"); do
  if [ -e "$SECRETS/box.env" ]; then
    result="signed in as $VAULT_ROLE"
    break
  fi
  if grep -q 'error authenticating' "$STATE/agent.log" 2>/dev/null; then
    result="secret-id unusable, restart the workspace"
    break
  fi
  sleep 1
done
# The marker stays until install.sh has applied every consumer: `vault-apply.sh --ready` lifts it.
echo "vault: $result"
exit 0
