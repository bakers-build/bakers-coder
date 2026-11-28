#!/usr/bin/env bash
# vault-apply.sh: each consumer reads its keys of the file the Vault Agent rendered and runs its step (INFRA-7 AC1, AC7).
source "$(dirname "$0")/lib.sh"

ENV_FILE() { echo "$HOME/.bakers/.bakers.env"; }
# secret CONSUMER KEY=VALUE…: sets that consumer's lines of the rendered ~/.bakers/.bakers.env;
# other consumers' lines stay.
secret() {
  local part kv
  mkdir -p "$HOME/.bakers" "$ROOT/parts"
  part="$ROOT/parts/$1"
  shift
  : >"$part"
  for kv in "$@"; do printf '%s\n' "$kv" >>"$part"; done
  cat "$ROOT"/parts/* >"$(ENV_FILE)"
}
A() { bash "$SCRIPTS/vault-apply.sh" "$@"; }
vault_box() { export VAULT_ROLE_ID=role-1 VAULT_ROLE=member-rk; }

# git: the Vault token signs glab in, on stdin; it wins over the parameter.
setup
vault_box
fake gh
fake glab
secret git BOX_GITLAB_TOKEN=gl-vault-token-111 BOX_GITHUB_TOKEN=
BOX_GITLAB_TOKEN=gl-param-token-222 BOX_GITHUB_TOKEN=gh-param-token-333 GITLAB_HOST=gitlab.example A git >"$ROOT/out"
check "git: glab signs in with the Vault token" has "$STDIN_LOG" "glab: gl-vault-token-111"
check "git: the parameter token is not used where Vault has one" lacks "$STDIN_LOG" gl-param-token
check "git: an empty Vault key keeps the parameter" has "$STDIN_LOG" "gh: gh-param-token-333"
check "git: no token in argv" lacks "$CALLS" token-
check "git: no token in the log" lacks "$ROOT/out" token-
check "git: step logged" has "$ROOT/out" "git: gitlab.example signed in"

# Without Vault mode a rendered file left in the home is ignored.
setup
unset VAULT_ROLE_ID VAULT_ROLE
fake gh
fake glab
secret git BOX_GITLAB_TOKEN=gl-stale-token-444
BOX_GITLAB_TOKEN=gl-param-token-222 A git >"$ROOT/out"
check "no Vault mode: rendered file ignored" lacks "$STDIN_LOG" gl-stale-token
check "no Vault mode: parameter used" has "$STDIN_LOG" "glab: gl-param-token-222"

# On a Vault box without a render (Vault slow or unreachable, secret-id unusable) every step keeps
# what the box has: the environment holds no parameters, so running it would sign git out (INFRA-7 F1).
setup
vault_box
fake gh
fake glab
fake ddev
fake pkill
for c in git bakers frp ddev; do
  A "$c" >"$ROOT/out"
  check "no render: $c kept" has "$ROOT/out" "$c: kept (no Vault render)"
done
check "no render: nothing signed out or called" test ! -s "$CALLS"

# A value with characters a shell would read is taken literally.
setup
vault_box
fake gh
fake glab
secret git 'BOX_GITLAB_TOKEN=a$(touch pwned) b"c'
A git >/dev/null
check "value taken literally" has "$STDIN_LOG" 'glab: a$(touch pwned) b"c'
check "value never evaluated" test ! -e pwned -a ! -e "$HOME/pwned"

# bakers: the client secret reaches bakers-setup.sh.
setup
vault_box
fake bakers
secret bakers BAKERS_CLIENT_SECRET=bk-vault-secret-555
BAKERS_CLIENT_ID=cid BAKERS_URL=https://bakers.example A bakers >"$ROOT/out"
check "bakers: init with the client id" has "$CALLS" "bakers init --scope all --base-url https://bakers.example --auth-type client_credentials --client-id cid"
check "bakers: secret only through the environment" lacks "$CALLS" bk-vault-secret
check "bakers: step logged" has "$ROOT/out" "bakers: signed in to https://bakers.example"

# ddev: the registry token is added to DDEV's global web environment; output discarded.
setup
vault_box
fake ddev 'echo "ddev says $*"'
secret ddev DDEV_WEB_REGISTRY_TOKEN=reg-vault-token-666
A ddev >"$ROOT/out" 2>&1
check "ddev: global web environment gets the token" has "$CALLS" "ddev config global --web-environment-add=REGISTRY_TOKEN=reg-vault-token-666"
check "ddev: no token in the log" lacks "$ROOT/out" reg-vault-token
check "ddev: logged" has "$ROOT/out" "ddev: REGISTRY_TOKEN set"
setup
vault_box
fake ddev
secret ddev DDEV_WEB_REGISTRY_TOKEN=
A ddev >"$ROOT/out"
check "ddev: no token, no ddev call" test ! -s "$CALLS"
check "ddev: no token logged as skipped" has "$ROOT/out" "ddev: skipped"

# frp: a hook stops the running frpc before frp-setup.sh starts it with the new values.
setup
vault_box
fake pkill
fake frpc
secret frp FRP_SERVER=frps.example FRP_PORT=7000 FRP_ZONE=preview.example FRP_TOKEN=frp-vault-token-777
BOX_FRP_USER=rk-box A --hook frp >"$ROOT/out"
check "frp: hook stops frpc" has "$CALLS" "pkill -x frpc"
check "frp: configured from Vault" has "$ROOT/out" "frp: configured for preview.example"
check "frp: token in frpc.json" has "$HOME/.config/frp/frpc.json" frp-vault-token-777
check "frp: no token in the log" lacks "$ROOT/out" frp-vault-token
setup
vault_box
fake pkill
fake frpc
secret frp FRP_SERVER=frps.example FRP_PORT=7000 FRP_ZONE=preview.example FRP_TOKEN=t
BOX_FRP_USER=rk-box A frp >/dev/null
check "frp: the start stops no frpc" lacks "$CALLS" pkill

# The agent's first render runs every hook; while install.sh still applies them, hooks do nothing.
setup
vault_box
fake glab
export BAKERS_VAULT_STATE="$ROOT/state"
mkdir -p "$BAKERS_VAULT_STATE" && touch "$BAKERS_VAULT_STATE/initial"
secret git BOX_GITLAB_TOKEN=gl-first-render
A --hook git >/dev/null
check "first render: hook skipped" test ! -s "$CALLS"
rm "$BAKERS_VAULT_STATE/initial"
A --hook git >/dev/null
check "after the first render: hook applies" has "$STDIN_LOG" "glab: gl-first-render"
unset BAKERS_VAULT_STATE

# install.sh ends with --ready: it lifts the marker and applies each render that changed after its
# step ran; a late hook of the first render, with content already applied, does nothing (INFRA-7 F2).
setup
vault_box
fake gh
fake glab
fake ddev
export BAKERS_VAULT_STATE="$ROOT/state"
mkdir -p "$BAKERS_VAULT_STATE" && touch "$BAKERS_VAULT_STATE/initial"
secret git BOX_GITLAB_TOKEN=gl-at-start
secret ddev DDEV_WEB_REGISTRY_TOKEN=reg-at-start
A git >/dev/null
A ddev >/dev/null
secret ddev DDEV_WEB_REGISTRY_TOKEN=reg-changed-during-start
: >"$CALLS"
: >"$STDIN_LOG"
A --ready >"$ROOT/out"
check "ready: marker lifted" test ! -e "$BAKERS_VAULT_STATE/initial"
check "ready: a render changed during the start is applied" has "$CALLS" "=REGISTRY_TOKEN=reg-changed-during-start"
check "ready: an unchanged render is not applied again" lacks "$CALLS" glab
: >"$CALLS"
A --hook git >/dev/null
check "late hook, content already applied: nothing" test ! -s "$CALLS"
secret git BOX_GITLAB_TOKEN=gl-rotated
A --hook git >/dev/null
check "hook with new content: applies" has "$STDIN_LOG" "glab: gl-rotated"
unset BAKERS_VAULT_STATE

# A step that failed is not marked applied: --ready and a later hook run it again (INFRA-7 N1).
setup
vault_box
fake gh
fake glab 'exit 1'
export BAKERS_VAULT_STATE="$ROOT/state"
mkdir -p "$BAKERS_VAULT_STATE" && touch "$BAKERS_VAULT_STATE/initial"
secret git BOX_GITLAB_TOKEN=gl-retry
A git >"$ROOT/out"
check "failed step: logged" has "$ROOT/out" "sign-in failed"
fake glab
: >"$STDIN_LOG"
A --ready >/dev/null
check "failed step: --ready runs it again" has "$STDIN_LOG" "glab: gl-retry"
: >"$STDIN_LOG"
A --hook git >/dev/null
check "failed step, then applied: a late hook does nothing" test ! -s "$STDIN_LOG"
fake ddev 'exit 1'
secret ddev DDEV_WEB_REGISTRY_TOKEN=reg-retry
A --hook ddev >"$ROOT/out"
check "failed ddev hook: logged" has "$ROOT/out" "ddev: REGISTRY_TOKEN failed"
fake ddev
: >"$CALLS"
A --hook ddev >/dev/null
check "failed ddev hook: the next hook runs it again" has "$CALLS" "=REGISTRY_TOKEN=reg-retry"
: >"$CALLS"
A --hook ddev >/dev/null
check "ddev applied: the same content does nothing" test ! -s "$CALLS"
unset BAKERS_VAULT_STATE
setup
unset VAULT_ROLE_ID VAULT_ROLE
A --ready >"$ROOT/out"
check "ready off a Vault box: nothing" test ! -s "$ROOT/out" -a ! -s "$CALLS"

# The agent's hook: one rendered file, every consumer whose keys changed runs.
setup
vault_box
fake gh
fake glab
fake ddev
export BAKERS_VAULT_STATE="$ROOT/state"
secret git BOX_GITLAB_TOKEN=gl-all-1
secret ddev DDEV_WEB_REGISTRY_TOKEN=reg-all-1
A --hook all >/dev/null
check "hook all: git applied" has "$STDIN_LOG" "glab: gl-all-1"
check "hook all: ddev applied" has "$CALLS" "=REGISTRY_TOKEN=reg-all-1"
: >"$CALLS"
: >"$STDIN_LOG"
secret ddev DDEV_WEB_REGISTRY_TOKEN=reg-all-2
A --hook all >/dev/null
check "hook all: only the consumer whose keys changed runs again" test ! -s "$STDIN_LOG"
check "hook all: the changed one runs" has "$CALLS" "=REGISTRY_TOKEN=reg-all-2"
unset BAKERS_VAULT_STATE

# The file is bakers' format: `export`, matching quotes and a trailing `=` are read as bakers does.
setup
vault_box
fake gh
fake glab
secret git "export BOX_GITLAB_TOKEN='gl-quoted=='" 'BOX_GITHUB_TOKEN="gh-double"'
A git >/dev/null
check "format: export and single quotes" has "$STDIN_LOG" "glab: gl-quoted=="
check "format: double quotes" has "$STDIN_LOG" "gh: gh-double"

# bakers' own keys are no consumer's: the conductors read the file themselves.
setup
check "claude is no consumer" bash -c "! bash '$SCRIPTS/vault-apply.sh' claude 2>/dev/null"

# An unknown consumer fails.
setup
check "unknown consumer fails" bash -c "! bash '$SCRIPTS/vault-apply.sh' nope 2>/dev/null"

finish
