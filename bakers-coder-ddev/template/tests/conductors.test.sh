#!/usr/bin/env bash
# conductors.sh: a box start cancels this machine's active runs before any conductor starts
# (README › Box start cancels runs), then autostarts the conductors.
source "$(dirname "$0")/lib.sh"

CANCEL_DATA='--data {"machine_id":"box-1","reason":"box restart"}'

# box [AUTOSTART]: a temp HOME with the machine config and one checkout, and a fake bakers whose
# `tools bakers_run_cancel` answers with $ROOT/cancel.out, .err and .exit (see answer) and whose
# conductor comes online. timeout passes through, as GNU timeout does on the box.
box() {
  setup
  export FAKE="$ROOT"
  mkdir -p "$HOME/.bakers" "$HOME/projects/site/.bakers"
  cat >"$HOME/.bakers/machine.config.js" <<'EOF'
// @bakers-schema-version 1
export default {
  schema_version: 1,
  machine_id: 'box-1',
  label: 'box',
};
EOF
  echo 'export default {};' >"$HOME/projects/site/.bakers/project.config.js"
  fake bakers '
if [ "$1" = tools ]; then
  cat "$FAKE/cancel.out" 2>/dev/null
  cat "$FAKE/cancel.err" >&2 2>/dev/null
  exit "$(cat "$FAKE/cancel.exit" 2>/dev/null || echo 0)"
fi
if [ "$1 $2" = "auth token" ]; then
  [ -f "$FAKE/token.fail" ] && { echo "not signed in" >&2; exit 1; }
  echo "{\"base_url\":\"https://bakers.test\",\"token\":\"tok-secret-777\",\"token_type\":\"Bearer\"}"
  exit 0
fi
[ "$1 $2" = "oven start" ] && touch "$FAKE/registered"
[ "$1 $2" = "oven status" ] && printf "c1\tonline\n"
exit 0'
  fake timeout 'shift; exec "$@"'
  # The machine API: a GET answers $FAKE/machine.json, a PATCH $FAKE/patch.json with
  # $FAKE/patch.code; each prints the body, a newline and the HTTP status, as -w does.
  # With $FAKE/new (a new box) the machine exists only after an oven start ($FAKE/registered):
  # bakers creates the bb_machine on the conductor's first heartbeat.
  fake curl '
if printf "%s\n" "$@" | grep -qx PATCH; then
  cat "$FAKE/patch.json" 2>/dev/null; printf "\n%s" "$(cat "$FAKE/patch.code" 2>/dev/null || echo 200)"
elif [ -f "$FAKE/new" ] && [ ! -f "$FAKE/registered" ]; then
  printf "{\"data\":[]}\n200"
else
  cat "$FAKE/machine.json"; printf "\n200"
fi'
  machine allow
  answer '{"runs":[],"cancelled":[]}'
}

# machine ASSIGNMENT: the box's bb_machine as the JSON:API lists it to its owner.
machine() {
  printf '{"data":[{"type":"bb_machine--bb_machine","id":"m-uuid-1","attributes":{"host_key":"box-1","assignment":"%s"}}]}' "$1" >"$FAKE/machine.json"
}

# answer RESULT_JSON: a successful tool call, printed as bakers tools does: [message, "<json>"].
answer() {
  node -e 'console.log(JSON.stringify(["Runs cancelled.", process.argv[1]], null, 2))' "$1" >"$FAKE/cancel.out"
  rm -f "$FAKE/cancel.err" "$FAKE/cancel.exit"
}
# refuse MESSAGE EXIT: a failed tool call, its error JSON on stderr.
refuse() {
  : >"$FAKE/cancel.out"
  node -e 'console.log(JSON.stringify({error: {code: "E_TOOL", message: process.argv[1]}}))' "$1" >"$FAKE/cancel.err"
  echo "$2" >"$FAKE/cancel.exit"
}

run() { BAKERS_CONDUCTOR_AUTOSTART="$1" bash "$SCRIPTS/conductors.sh" >"$ROOT/out" 2>&1 </dev/null; }

TWO='{"runs":["r-1","r-2"],"cancelled":[{"run":"r-1","ticket":"INFRA-1"},{"run":"r-2","ticket":"INFRA-2"}]}'

# Autostart off: the machine's runs are still cancelled, once, and no conductor starts.
box
answer "$TWO"
run false
check "off: exit 0" test $? -eq 0
check "off: cancel bounded by 20s" has "$CALLS" "timeout 20 bakers tools bakers_run_cancel"
check "off: one cancel call by machine" test "$(grep -c '^bakers tools bakers_run_cancel' "$CALLS")" -eq 1
check "off: cancel call with machine_id and reason" has "$CALLS" "bakers tools bakers_run_cancel $CANCEL_DATA"
check "off: cancelled runs logged" has "$ROOT/out" "conductors: box restart cancelled 2 runs: INFRA-1 INFRA-2"
check "off: no conductor started" lacks "$CALLS" "oven start"
check "off: autostart off logged" has "$ROOT/out" "conductors: autostart off"

# Autostart on: the cancel comes before the first `oven start`; nothing but the cancel and the oven
# is asked (no executor, harness, ticket search or comment).
box
answer "$TWO"
run true
check "on: exit 0" test $? -eq 0
check "on: conductor started" has "$ROOT/out" "conductors: started $HOME/projects/site"
check "on: cancel before the first oven start" test "$(grep -n -m1 'bakers_run_cancel' "$CALLS" | cut -d: -f1)" -lt "$(grep -n -m1 'oven start' "$CALLS" | cut -d: -f1)"
check "on: cancel logged before started" test "$(grep -n -m1 'box restart cancelled' "$ROOT/out" | cut -d: -f1)" -lt "$(grep -n -m1 'conductors: started' "$ROOT/out" | cut -d: -f1)"
check "on: only the cancel, the assignment and the oven are called" test -z "$(grep -v -e '^timeout [0-9]* bakers tools bakers_run_cancel ' -e '^bakers tools bakers_run_cancel ' -e '^timeout [0-9]* bakers auth token' -e '^bakers auth token' -e '^curl ' -e '^bakers oven ' "$CALLS")"
check "on: no comment or search from the script" lacks "$CALLS" "bakers_comment_publish"

# No active run on the machine: nothing cancelled, no failure.
box
answer '{"runs":[],"cancelled":[]}'
run false
check "none: logged" has "$ROOT/out" "conductors: box restart cancelled no run"
check "none: no failure line" lacks "$ROOT/out" "cancel failed"

# Two runs of one ticket: the ticket is named once.
box
answer '{"runs":["r-1","r-2"],"cancelled":[{"run":"r-1","ticket":"INFRA-1"},{"run":"r-2","ticket":"INFRA-1"}]}'
run false
check "one ticket twice: named once" has "$ROOT/out" "conductors: box restart cancelled 2 runs: INFRA-1"
check "one ticket twice: not repeated" lacks "$ROOT/out" "INFRA-1 INFRA-1"

# failed CASE REASON: the start logged the failure, still started the conductor and exited 0.
failed() {
  check "$1: exit 0" test "$status" -eq 0
  check "$1: failure logged" has "$ROOT/out" "conductors: box restart cancel failed: $2"
  check "$1: conductor still started" has "$ROOT/out" "conductors: started $HOME/projects/site"
}

# No machine config: no call, logged, the start goes on.
box
rm "$HOME/.bakers/machine.config.js"
run true; status=$?
failed "no machine config" "no machine_id in $HOME/.bakers/machine.config.js"
check "no machine config: no cancel call" lacks "$CALLS" "bakers_run_cancel"

# A config without machine_id: the same.
box
echo 'export default { label: "box" };' >"$HOME/.bakers/machine.config.js"
run true; status=$?
failed "empty machine_id" "no machine_id in $HOME/.bakers/machine.config.js"

# A config that logs while it loads: only its machine_id is sent (machine-config.mjs reads it so).
box
answer "$TWO"
{ echo 'console.log("loading box");'; cat "$HOME/.bakers/machine.config.js"; } >"$ROOT/m.js"
mv "$ROOT/m.js" "$HOME/.bakers/machine.config.js"
run false
check "config logs: cancel call with machine_id and reason" has "$CALLS" "bakers tools bakers_run_cancel $CANCEL_DATA"
check "config logs: cancelled runs logged" has "$ROOT/out" "conductors: box restart cancelled 2 runs: INFRA-1 INFRA-2"

# A server without the machine_id mode refuses the call: its message is the reason.
box
refuse "payload does not match schema for tool bakers_run_cancel" 4
run true; status=$?
failed "refused" "payload does not match schema for tool bakers_run_cancel"
check "refused: raw error JSON not logged" lacks "$ROOT/out" '{"error"'

# An error that is not JSON: its last stderr line is the reason.
box
refuse x 1
printf 'starting\nconnect ECONNREFUSED 127.0.0.1:443\n' >"$FAKE/cancel.err"
run true; status=$?
failed "plain error" "connect ECONNREFUSED 127.0.0.1:443"

# Output that is not the tool's result: logged as unreadable, no stack trace.
box
echo 'Update available: 0.9.0' >"$FAKE/cancel.out"
run true; status=$?
failed "not JSON" "unreadable output"
check "not JSON: no stack trace" lacks "$ROOT/out" "SyntaxError"
box
answer '{"ok":true}'
run true; status=$?
failed "no cancelled list" "unreadable output"

# A plain JSON result (no [message, json] wrapper) is read too.
box
echo "$TWO" >"$FAKE/cancel.out"
run false
check "plain JSON: logged" has "$ROOT/out" "conductors: box restart cancelled 2 runs: INFRA-1 INFRA-2"

# A hanging server: timeout cuts the call off after BAKERS_CANCEL_TIMEOUT seconds (exit 124) and
# the start goes on.
box
fake timeout 'exit 124'
BAKERS_CANCEL_TIMEOUT=1 run true; status=$?
check "timeout: bounded by BAKERS_CANCEL_TIMEOUT" has "$CALLS" "timeout 1 bakers tools bakers_run_cancel"
failed "timeout" "no answer within 1s"

# log_env: the fake bakers first runs $FAKE_BIN/bakers.env, which logs the variables it sees.
log_env() {
  { head -n 2 "$FAKE_BIN/bakers"; echo '. "$FAKE_BIN/bakers.env"'; tail -n +3 "$FAKE_BIN/bakers"; } >"$FAKE_BIN/bakers.new"
  mv "$FAKE_BIN/bakers.new" "$FAKE_BIN/bakers" && chmod +x "$FAKE_BIN/bakers"
}

# isolated: the machine config holds the runtime-docker entry, as machine-config.mjs --isolated
# writes it.
isolated() {
  sed -i.bak "s|^  label: 'box',|&\n  addons: [\n    { use: '@bakers-build/addon-runtime-docker', with: { network: 'host' } }, // bakers-coder\n  ],|" \
    "$HOME/.bakers/machine.config.js" && rm -f "$HOME/.bakers/machine.config.js.bak"
}

# The Claude token (claude_oauth_token as BOX_CLAUDE_OAUTH_TOKEN) reaches `bakers oven start` as
# CLAUDE_CODE_OAUTH_TOKEN, which runtime-docker hands each run; no other call sees it (AC3).
box
isolated
# Each bakers call logs which of the token variables it sees.
cat >"$FAKE_BIN/bakers.env" <<'EOS'
echo "$1 $2 claude=${CLAUDE_CODE_OAUTH_TOKEN:-} box=${BOX_CLAUDE_OAUTH_TOKEN:-}" >>"$FAKE/env"
EOS
log_env
BOX_CLAUDE_OAUTH_TOKEN=sk-ant-oat-test-999 run true
check "token: oven start sees CLAUDE_CODE_OAUTH_TOKEN" has "$FAKE/env" "oven start claude=sk-ant-oat-test-999"
check "token: the cancel call does not" test -z "$(grep '^tools ' "$FAKE/env" | grep -e 'claude=sk' -e 'box=sk')"
check "token: oven status does not" test -z "$(grep '^oven status' "$FAKE/env" | grep -e 'claude=sk' -e 'box=sk')"
check "token: oven start gets it under one name only" test -z "$(grep '^oven start' "$FAKE/env" | grep 'box=sk')"
check "token: not in argv" lacks "$CALLS" sk-ant-oat-test
check "token: not in the log" lacks "$ROOT/out" sk-ant-oat-test

# A conductor that is not online yet is retried in the background; that start gets the token too.
box
fake bakers '
[ "$1" = tools ] && { cat "$FAKE/cancel.out"; exit 0; }
echo "$1 $2 claude=${CLAUDE_CODE_OAUTH_TOKEN:-} box=${BOX_CLAUDE_OAUTH_TOKEN:-}" >>"$FAKE/env"
if [ "$1 $2" = "oven status" ]; then
  n=$(cat "$FAKE/status.n" 2>/dev/null || echo 0); echo $((n + 1)) >"$FAKE/status.n"
  [ "$n" -ge 1 ] && printf "c1\tonline\n" || printf "c1\toffline\n"
fi
exit 0'
answer '{"runs":[],"cancelled":[]}'
isolated
fake setsid 'exec "$@"' # util-linux on the box, absent on macOS
BOX_CLAUDE_OAUTH_TOKEN=sk-ant-oat-test-999 BAKERS_CONDUCTOR_RETRY_SECONDS=1 BAKERS_CONDUCTOR_RETRY_FOR=5 \
  BAKERS_CONDUCTOR_RETRY_LOG="$ROOT/retry.log" run true
for _ in $(seq 50); do grep -q 'conductors: started' "$ROOT/retry.log" 2>/dev/null && break; sleep 0.1; done
check "retry: waiting logged" has "$ROOT/out" "conductors: waiting $HOME/projects/site"
check "retry: started in the background" has "$ROOT/retry.log" "conductors: started $HOME/projects/site"
check "retry: both starts see the token" test "$(grep -c '^oven start claude=sk-ant-oat-test-999 box=$' "$FAKE/env")" = 2
check "retry: token not in argv" lacks "$CALLS" sk-ant-oat-test

# No token: oven start gets no empty CLAUDE_CODE_OAUTH_TOKEN.
box
cat >"$FAKE_BIN/bakers.env" <<'EOS'
echo "$1 $2 set=${CLAUDE_CODE_OAUTH_TOKEN+yes}" >>"$FAKE/env"
EOS
log_env
run true
check "no token: oven start without CLAUDE_CODE_OAUTH_TOKEN" has "$FAKE/env" "oven start set="
check "no token: never set" lacks "$FAKE/env" "set=yes"

# Runs not isolated (no runtime-docker entry, the fallback): a token in the environment, as in a
# session that restarts the conductors by hand, never reaches oven start.
box
cat >"$FAKE_BIN/bakers.env" <<'EOS'
echo "$1 $2 claude=${CLAUDE_CODE_OAUTH_TOKEN:-} box=${BOX_CLAUDE_OAUTH_TOKEN:-}" >>"$FAKE/env"
EOS
log_env
BOX_CLAUDE_OAUTH_TOKEN=sk-ant-oat-test-999 run true
check "not isolated: oven start runs" has "$FAKE/env" "oven start"
check "not isolated: no call sees the token" lacks "$FAKE/env" sk-ant-oat-test

# On a Vault box the Claude token comes from ~/.config/bakers-coder/claude-token (vault-apply.sh). It
# wins over the parameter and, like it, reaches oven start only while the runs are isolated (INFRA-7).
vault_token() { mkdir -p "$HOME/.config/bakers-coder" && printf 'sk-ant-oat-vault-111' >"$HOME/.config/bakers-coder/claude-token"; }
box
isolated
cat >"$FAKE_BIN/bakers.env" <<'EOS'
echo "$1 $2 claude=${CLAUDE_CODE_OAUTH_TOKEN:-} box=${BOX_CLAUDE_OAUTH_TOKEN:-}" >>"$FAKE/env"
EOS
log_env
vault_token
BOX_CLAUDE_OAUTH_TOKEN=sk-ant-oat-param-222 run true
check "Vault token: oven start sees it" has "$FAKE/env" "oven start claude=sk-ant-oat-vault-111 box="
check "Vault token: wins over the parameter" lacks "$FAKE/env" sk-ant-oat-param
check "Vault token: not in the log" lacks "$ROOT/out" sk-ant-oat-vault
box
cat >"$FAKE_BIN/bakers.env" <<'EOS'
echo "$1 $2 claude=${CLAUDE_CODE_OAUTH_TOKEN:-}" >>"$FAKE/env"
EOS
log_env
vault_token
run true
check "Vault token, not isolated: no call sees it" lacks "$FAKE/env" sk-ant-oat-vault

# --restart CHECKOUT (health.sh conductor-loop after a token change): one forced start that gets
# the token by the same rule, and no cancel of the box's runs.
box
isolated
cat >"$FAKE_BIN/bakers.env" <<'EOS'
echo "$1 $2 claude=${CLAUDE_CODE_OAUTH_TOKEN:-}" >>"$FAKE/env"
EOS
log_env
vault_token
bash "$SCRIPTS/conductors.sh" --restart "$HOME/projects/site" >"$ROOT/out" 2>&1 </dev/null
check "restart: exits 0" test $? -eq 0
check "restart: forced start" has "$CALLS" "bakers oven start --force --no-update-check"
check "restart: the start sees the token" has "$FAKE/env" "oven start claude=sk-ant-oat-vault-111"
check "restart: no cancel" lacks "$CALLS" bakers_run_cancel
check "restart: token not in argv" lacks "$CALLS" sk-ant-oat-vault
fake bakers 'exit 1'
bash "$SCRIPTS/conductors.sh" --restart "$HOME/projects/site" >/dev/null 2>&1 </dev/null
check "restart: a failed start exits 1" test $? -eq 1

# AC-6: the box's machine takes ticket assignments (README › Conductor autostart › Assignment). A
# machine on forbid gets one PATCH to allow, as its owner, with the bearer on curl's stdin only.
box
machine forbid
run false
check "forbid: exit 0" test $? -eq 0
check "forbid: the machine is looked up by machine_id" has "$CALLS" "bb_machine/bb_machine?filter%5Bhost_key%5D=box-1"
check "forbid: one PATCH" test "$(grep '^curl ' "$CALLS" | grep -c PATCH)" -eq 1
check "forbid: the PATCH addresses the machine" has "$CALLS" "bb_machine/bb_machine/m-uuid-1"
check "forbid: the PATCH sets allow" has "$CALLS" '"assignment":"allow"'
check "forbid: the bakers client header" has "$CALLS" "X-Bakers-Client"
check "forbid: the token on stdin" has "$STDIN_LOG" "Authorization: Bearer tok-secret-777"
check "forbid: token not in argv" lacks "$CALLS" tok-secret-777
check "forbid: token not in the log" lacks "$ROOT/out" tok-secret-777
check "forbid: logged" has "$ROOT/out" "conductors: assignment allow set"
check "forbid: the start goes on" has "$ROOT/out" "conductors: autostart off"

# A machine on allow is left as it is.
box
machine allow
run false
check "allow: no PATCH" test "$(grep '^curl ' "$CALLS" | grep -c PATCH)" -eq 0
check "allow: logged" has "$ROOT/out" "conductors: assignment already allow"

# assignment_failed CASE REASON: one failure line, no PATCH unless refused, and the start goes on.
assignment_failed() {
  check "$1: exit 0" test "$status" -eq 0
  check "$1: one assignment line" test "$(grep -c '^conductors: assignment' "$ROOT/out")" -eq 1
  check "$1: logged" has "$ROOT/out" "conductors: assignment failed: $2"
  check "$1: the start goes on" has "$ROOT/out" "conductors: autostart off"
}
box
touch "$FAKE/token.fail"
run false; status=$?
assignment_failed "no token" "no bakers token"
check "no token: no API call" lacks "$CALLS" "curl "

box
machine forbid
echo '{"errors":[{"status":"403","detail":"forbidden"}]}' >"$FAKE/patch.json"
echo 403 >"$FAKE/patch.code"
run false; status=$?
assignment_failed "refused" "setting allow answered HTTP 403"

box
echo '{"data":[]}' >"$FAKE/machine.json"
run false; status=$?
assignment_failed "unknown machine" "no machine box-1"
check "unknown machine: no PATCH" test "$(grep '^curl ' "$CALLS" | grep -c PATCH)" -eq 0

box
rm "$HOME/.bakers/machine.config.js"
run false; status=$?
assignment_failed "no machine config" "no machine_id in $HOME/.bakers/machine.config.js"

# A new box, autostart on: bakers creates the bb_machine on the conductor's first heartbeat, so
# the assignment follows the start that brings the conductor online.
box
machine forbid
touch "$FAKE/new"
run true; status=$?
check "new box: exit 0" test "$status" -eq 0
check "new box: allow set" has "$ROOT/out" "conductors: assignment allow set"
check "new box: one assignment line" test "$(grep -c '^conductors: assignment' "$ROOT/out")" -eq 1
check "new box: the PATCH after the first oven start" test "$(grep -n -m1 PATCH "$CALLS" | cut -d: -f1)" -gt "$(grep -n -m1 'oven start' "$CALLS" | cut -d: -f1)"
check "new box: assignment logged after started" test "$(grep -n -m1 'conductors: assignment' "$ROOT/out" | cut -d: -f1)" -gt "$(grep -n -m1 'conductors: started' "$ROOT/out" | cut -d: -f1)"

# A new box whose conductor comes online only in the background retry: the retry sets the
# assignment after its start, in the retry log; the startup log has no assignment line.
box
machine forbid
touch "$FAKE/new"
fake bakers '
[ "$1" = tools ] && { cat "$FAKE/cancel.out"; exit 0; }
if [ "$1 $2" = "auth token" ]; then
  echo "{\"base_url\":\"https://bakers.test\",\"token\":\"tok-secret-777\"}"; exit 0
fi
if [ "$1 $2" = "oven status" ]; then
  n=$(cat "$FAKE/status.n" 2>/dev/null || echo 0); echo $((n + 1)) >"$FAKE/status.n"
  [ "$n" -ge 1 ] && { touch "$FAKE/registered"; printf "c1\tonline\n"; } || printf "c1\toffline\n"
fi
exit 0'
answer '{"runs":[],"cancelled":[]}'
fake setsid 'exec "$@"'
BAKERS_CONDUCTOR_RETRY_SECONDS=1 BAKERS_CONDUCTOR_RETRY_FOR=5 BAKERS_CONDUCTOR_RETRY_LOG="$ROOT/retry.log" run true
for _ in $(seq 50); do grep -q 'conductors: assignment' "$ROOT/retry.log" 2>/dev/null && break; sleep 0.1; done
check "new box, retry: no assignment line at start" lacks "$ROOT/out" "conductors: assignment"
check "new box, retry: allow set in the retry log" has "$ROOT/retry.log" "conductors: assignment allow set"
check "new box, retry: after started" test "$(grep -n -m1 'conductors: assignment' "$ROOT/retry.log" | cut -d: -f1)" -gt "$(grep -n -m1 'conductors: started' "$ROOT/retry.log" | cut -d: -f1)"
check "new box, retry: token not in argv" lacks "$CALLS" tok-secret-777

finish
