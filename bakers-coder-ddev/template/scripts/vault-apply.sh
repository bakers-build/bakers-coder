#!/usr/bin/env bash
# Applies one consumer's secrets (README › Secrets): vault-apply.sh [--hook] <consumer>|all | --ready
#   git      git-setup.sh             BOX_GITLAB_TOKEN, BOX_GITHUB_TOKEN
#   bakers   bakers-setup.sh          BAKERS_CLIENT_SECRET
#   frp      frp-setup.sh             BOX_FRP_ENROLLMENT, FRP_*; a hook restarts frpc
#   ddev     ddev config global       DDEV_WEB_<NAME>: NAME reaches every project's web container
#   claude   ~/.config/bakers-coder/claude-token  CLAUDE_CODE_OAUTH_TOKEN for isolated runs; a hook
#            marks the conductors for a restart
# install.sh runs each consumer on start; the Vault Agent (vault-agent.sh) runs `--hook all` when
# its rendered file changes, once install.sh has ended with --ready; a hook skips a consumer whose
# keys are already applied. On a Vault box (VAULT_ROLE_ID set) the file
# ~/.config/bakers-coder/secrets/box.env, KEY=<base64 value> per line, is what the workspace's
# Vault Agent template rendered; each consumer takes its keys from it and lays them over the
# environment: a non-empty Vault value wins over a parameter. Without that file the step does not
# run (`<consumer>: kept (no Vault render)`), so a slow Vault never signs the box out. Anywhere
# else the step runs on the parameters alone. Values are decoded, never evaluated, and never reach
# a log.
set -uo pipefail

S="$(cd "$(dirname "$0")" && pwd)"
SECRETS="$HOME/.config/bakers-coder/secrets"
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
  for c in git bakers frp ddev claude; do bash "$S/vault-apply.sh" --hook "$c"; done
  exit 0
fi

# The keys of the rendered file a consumer takes, as a grep -E pattern.
keys() {
  case "$1" in
    git) echo 'BOX_GITLAB_TOKEN|BOX_GITHUB_TOKEN' ;;
    bakers) echo 'BAKERS_CLIENT_SECRET' ;;
    frp) echo 'BOX_FRP_ENROLLMENT|FRP_[A-Z0-9_]+' ;;
    ddev) echo 'DDEV_WEB_[A-Z0-9_]+' ;;
    claude) echo 'CLAUDE_CODE_OAUTH_TOKEN' ;;
  esac
}

load() {
  local file="$SECRETS/box.env" line key value mine
  [ -n "${VAULT_ROLE_ID:-}" ] || return 0
  # A Vault box has no parameters to fall back to: running the step would sign git out or drop a
  # token. It keeps what the box has; the agent's first render runs the hook.
  if [ ! -f "$file" ]; then
    echo "$1: kept (no Vault render)"
    exit 0
  fi
  # A hook applies only content the step has not applied yet: the first render's hooks can arrive
  # after install.sh applied the same file. run() records the content once the step succeeded.
  mine=$(grep -E "^($(keys "$1"))=" "$file")
  sum=$(cksum <<<"$mine")
  if $hook && [ "$sum" = "$(cat "$STATE/applied/$1" 2>/dev/null)" ]; then exit 0; fi
  # Split at the first `=` by hand: `IFS== read` would drop the base64 padding at the end.
  while IFS= read -r line; do
    key="${line%%=*}" value="${line#*=}"
    [[ "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]] || continue
    value="$(printf '%s' "$value" | base64 -d 2>/dev/null)" || continue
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

# The Claude token for isolated runs: conductors.sh hands it to `bakers oven start` (README › Claude
# permissions), and install.sh isolates the runs when there is one. Outside ~/.bakers, which a run
# never sees, and outside the renders, which every start replaces.
claude_step() {
  local file="$HOME/.config/bakers-coder/claude-token" tmp pending config checkout
  [ -n "${VAULT_ROLE_ID:-}" ] || { echo "claude: skipped (no token in Vault)"; return 0; }
  if [ -z "${CLAUDE_CODE_OAUTH_TOKEN:-}" ]; then
    [ -e "$file" ] || { echo "claude: skipped (no token in Vault)"; return 0; }
    rm -f "$file" || return 1
    echo "claude: token removed (none in Vault)"
  else
    mkdir -p "$(dirname "$file")"
    tmp="$(umask 077 && mktemp "$file.XXXXXX")" || { echo "claude: writing $file failed"; return 1; }
    printf '%s' "$CLAUDE_CODE_OAUTH_TOKEN" >"$tmp"
    if [ -f "$file" ] && cmp -s "$tmp" "$file"; then
      rm -f "$tmp"
      echo "claude: token unchanged"
      return 0
    fi
    mv -f "$tmp" "$file" || { rm -f "$tmp"; echo "claude: writing $file failed"; return 1; }
    echo "claude: token written"
  fi
  $hook || return 0
  # A conductor takes the token when it starts: health.sh conductor-loop restarts each marked one
  # once it runs nothing (README › Secrets).
  pending="${BAKERS_HEALTH_DIR:-${TMPDIR:-/tmp}/bakers-health}/restart-pending"
  mkdir -p "$pending"
  for config in "$HOME"/projects/*/.bakers/project.config.js; do
    [ -f "$config" ] || continue
    checkout="${config%/.bakers/project.config.js}"
    printf '%s\n' "$checkout" >"$pending/$(basename "$checkout")"
  done
  echo "claude: conductors restart once idle"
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
  claude)
    load claude
    run claude_step
    ;;
  *)
    echo "usage: vault-apply.sh [--hook] git|bakers|frp|ddev|claude|all | --ready" >&2
    exit 2
    ;;
esac
