#!/usr/bin/env bash
# Applies one consumer's secrets (README › Secrets): vault-apply.sh [--hook] <consumer>|all | --ready
#   git      git-setup.sh             BOX_GITLAB_TOKEN, BOX_GITHUB_TOKEN
#   bakers   bakers-setup.sh          BAKERS_CLIENT_SECRET
#   frp      frp-setup.sh             BOX_FRP_ENROLLMENT, FRP_*; a hook restarts frpc
#   ddev     ddev config global       DDEV_WEB_<NAME>: NAME reaches every project's web container
# Any other key, CLAUDE_CODE_OAUTH_TOKEN for instance, is bakers' own: its conductors read the
# file and restart themselves when it changes.
# install.sh runs each consumer on start; the Vault Agent (vault-agent.sh) runs `--hook all` when
# its rendered file changes, once install.sh has ended with --ready; a hook skips a consumer whose
# keys are already applied. On a Vault box (VAULT_ROLE_ID set) the file ~/.bakers/.bakers.env,
# KEY=value per line as bakers reads it, is what the workspace's Vault Agent template rendered;
# each consumer takes its keys from it and lays them over the environment: a non-empty Vault
# value wins over a parameter. Without that file the step does not
# run (`<consumer>: kept (no Vault render)`), so a slow Vault never signs the box out. Anywhere
# else the step runs on the parameters alone. Values are taken literally, never evaluated, and
# never reach a log.
set -uo pipefail

S="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="$HOME/.bakers/.bakers.env"
STATE="${BAKERS_VAULT_STATE:-${TMPDIR:-/tmp}/bakers-vault}"

hook=false
if [ "${1:-}" = --hook ]; then
  hook=true
  shift
fi
consumer="${1:-}"

# The agent's first render runs every hook; install.sh applies them itself right after.
if $hook && [ -e "$STATE/initial" ]; then exit 0; fi

# --ready, the last step of install.sh: hooks run from now on, and a render that changed after a
# step ran at start is applied now, so no change during the start is lost. `all` is the agent's hook.
if [ "$consumer" = --ready ] || [ "$consumer" = all ]; then
  [ -n "${VAULT_ROLE_ID:-}" ] || exit 0
  [ "$consumer" = all ] || rm -f "$STATE/initial"
  for c in git bakers frp ddev; do bash "$S/vault-apply.sh" --hook "$c"; done
  exit 0
fi

# The keys of the rendered file a consumer takes, as a grep -E pattern.
keys() {
  case "$1" in
    git) echo 'BOX_GITLAB_TOKEN|BOX_GITHUB_TOKEN' ;;
    bakers) echo 'BAKERS_CLIENT_SECRET' ;;
    frp) echo 'BOX_FRP_ENROLLMENT|FRP_[A-Z0-9_]+' ;;
    ddev) echo 'DDEV_WEB_[A-Z0-9_]+' ;;
  esac
}

load() {
  local file="$ENV_FILE" line key value mine
  [ -n "${VAULT_ROLE_ID:-}" ] || return 0
  # A Vault box has no parameters to fall back to: running the step would sign git out or drop a
  # token. It keeps what the box has; the agent's first render runs the hook.
  if [ ! -f "$file" ]; then
    echo "$1: kept (no Vault render)"
    exit 0
  fi
  # A hook applies only content the step has not applied yet: the first render's hooks can arrive
  # after install.sh applied the same file. run() records the content once the step succeeded.
  mine=$(sed 's/^export  *//' "$file" | grep -E "^($(keys "$1"))=")
  sum=$(cksum <<<"$mine")
  if $hook && [ "$sum" = "$(cat "$STATE/applied/$1" 2>/dev/null)" ]; then exit 0; fi
  # Split at the first `=` by hand: `IFS== read` would drop trailing `=` of a value.
  while IFS= read -r line; do
    key="${line%%=*}" value="${line#*=}"
    [[ "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]] || continue
    # Matching quotes go, as bakers reads the file; nothing is expanded.
    case "$value" in \'*\' | \"*\") [ "${#value}" -lt 2 ] || value="${value:1:${#value}-2}" ;; esac
    [ -z "$value" ] || export "$key=$value"
  done <<<"$mine"
}

# run COMMAND…: runs the consumer's step; only a step that succeeded marks its content applied, so a
# failed one runs again at --ready or on the next hook. Exits 0: the agent must not stop on a step.
sum=
run() {
  if "$@" && [ -n "$sum" ]; then
    mkdir -p "$STATE/applied" && printf '%s\n' "$sum" >"$STATE/applied/$consumer"
  fi
  exit 0
}

# Every DDEV_WEB_<NAME> becomes NAME in each project's web container. ddev takes the value only on
# argv; it is visible there to the box user, who can read it in ~/.ddev/global_config.yaml where
# ddev stores it anyway.
ddev_step() {
  local name status=0 any=
  for name in $(compgen -v DDEV_WEB_); do
    any=1
    if ddev config global --web-environment-add="${name#DDEV_WEB_}=${!name}" >/dev/null 2>&1; then
      echo "ddev: ${name#DDEV_WEB_} set"
    else
      echo "ddev: ${name#DDEV_WEB_} failed"
      status=1
    fi
  done
  [ -n "$any" ] || echo "ddev: skipped (no DDEV_WEB_ value)"
  return "$status"
}

case "$consumer" in
  git)
    load git
    run bash "$S/git-setup.sh"
    ;;
  bakers)
    load bakers
    run bash "$S/bakers-setup.sh"
    ;;
  frp)
    load frp
    # On start no frpc runs yet; a hook replaces the running one.
    if $hook; then pkill -x frpc >/dev/null 2>&1; fi
    run bash "$S/frp-setup.sh"
    ;;
  ddev)
    load ddev
    run ddev_step
    ;;
  *)
    echo "usage: vault-apply.sh [--hook] git|bakers|frp|ddev|all | --ready" >&2
    exit 2
    ;;
esac
