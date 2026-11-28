#!/usr/bin/env bash
# health.sh: the Coder dashboard's conductor, Vault and Claude items (AC-10).
source "$(dirname "$0")/lib.sh"

H() { bash "$SCRIPTS/health.sh" "$@"; }
# The dashboard has these items only; anything else is a usage error.
check "usage names the items" test "$(H nope 2>&1)" = "usage: health conductor|conductor-loop|conductor-once|vault|claude|claude-loop|claude-once"
check "unknown item: exit 2" bash -c "bash '$SCRIPTS/health.sh' nope 2>/dev/null; test \$? -eq 2"

# Conductor: the loop's snapshot, unknown after 90s.
setup
export BAKERS_HEALTH_DIR="$ROOT/health"
fake bakers 'printf "x\t%s\tmore\n" "$(cat .status)"'
fake timeout 'shift; exec "$@"' # GNU timeout on the box; passes through here
mkdir -p "$HOME/projects/site/.bakers" "$HOME/projects/docs/.bakers" "$HOME/projects/plain"
touch "$HOME/projects/site/.bakers/project.config.js" "$HOME/projects/docs/.bakers/project.config.js"
echo online >"$HOME/projects/site/.status"
echo offline >"$HOME/projects/docs/.status"
check "no snapshot yet: unknown" test "$(H conductor)" = "unknown (no status yet)"
H conductor-once
check "snapshot lists each conductor checkout" test "$(H conductor)" = "docs offline, site online"
check "runs oven status in the checkout" has "$CALLS" "bakers oven status"
check "oven status is bounded by a timeout" has "$CALLS" "timeout 20 bakers oven status"
age "$BAKERS_HEALTH_DIR/conductor" 91
check "snapshot 91s old: unknown" test "$(H conductor)" = "unknown (no status for 91s)"
rm -rf "$HOME/projects"/*
H conductor-once
check "no conductor checkouts: none" test "$(H conductor)" = "none"

# A conductor the server refuses (HTTP 426, too old) stays online; its log says why (INFRA-36 AC8).
mkdir -p "$HOME/projects/site/.bakers"
touch "$HOME/projects/site/.bakers/project.config.js"
echo online >"$HOME/projects/site/.status"
log="$HOME/projects/site/.bakers/log.txt"
H conductor-once
check "no log: item unchanged" test "$(H conductor)" = "site online"
refused='{"level":50,"time":1,"conductorId":"c","status":426,"msg":"claims refused by the server: bakers 0.11.1-next.6 is too old, requires >= 0.14.0"}'
printf '%s\n%s\n' "$refused" '{"level":30,"time":2,"msg":"conductor tick"}' >"$log"
H conductor-once
check "refused: reason shown" test "$(H conductor)" = "site online (refused: bakers 0.11.1-next.6 is too old, requires >= 0.14.0)"
echo '{"level":30,"time":3,"conductorId":"c","msg":"claims accepted again"}' >>"$log"
H conductor-once
check "accepted again: item unchanged" test "$(H conductor)" = "site online"
rm -rf "$HOME/projects"/*

# A changed Claude token (vault-apply.sh claude) marks a checkout; the loop restarts its conductor once
# no process works in one of its run worktrees (INFRA-7 AC1).
setup
export BAKERS_HEALTH_DIR="$ROOT/health" PROC_ROOT="$ROOT/proc"
fake bakers 'case "$*" in "oven status") printf "x\t%s\tmore\n" "$(cat .status)" ;; esac'
fake timeout 'shift; exec "$@"'
site="$HOME/projects/site"
mkdir -p "$site/.bakers" "$site/.bakers-worktrees/feat-x" "$PROC_ROOT/100" "$PROC_ROOT/200"
touch "$site/.bakers/project.config.js"
echo online >"$site/.status"
mkdir -p "$BAKERS_HEALTH_DIR/restart-pending" && echo "$site" >"$BAKERS_HEALTH_DIR/restart-pending/site"
ln -s / "$PROC_ROOT/100/cwd"
ln -s "$site/.bakers-worktrees/feat-x" "$PROC_ROOT/200/cwd" # an agent working in a run worktree
H conductor-once
check "run active: no restart" lacks "$CALLS" "oven start"
check "run active: restart pending shown" test "$(H conductor)" = "site online (restart pending)"
rm "$PROC_ROOT/200/cwd" && ln -s "$HOME" "$PROC_ROOT/200/cwd"
# The restart goes through bakers-conductors, which hands the Claude token to an isolated conductor.
# On the box it is 0744 root (template.tf, executable = true) and the loop runs as coder: no execute
# bit for the caller, so the test's fake has none either (INFRA-22).
export BAKERS_CODER_BIN="$FAKE_BIN"
fake bakers-conductors
chmod 0644 "$FAKE_BIN/bakers-conductors"
H conductor-once
check "idle: conductor restarted through bakers-conductors" grep -qxF "bakers-conductors --restart $site" "$CALLS"
check "idle: marker cleared" test ! -e "$BAKERS_HEALTH_DIR/restart-pending/site"
check "idle: no longer pending" test "$(H conductor)" = "site online"
: >"$CALLS"
echo offline >"$site/.status"
echo "$site" >"$BAKERS_HEALTH_DIR/restart-pending/site"
H conductor-once
check "offline conductor: not started (it takes the token when started)" lacks "$CALLS" "bakers-conductors"
check "offline conductor: marker cleared" test ! -e "$BAKERS_HEALTH_DIR/restart-pending/site"
unset PROC_ROOT

# Vault: the agent's login and the token's 32-day limit (INFRA-7 AC3).
setup
export BAKERS_VAULT_STATE="$ROOT/state" VAULT_ROLE_ID=role-1 VAULT_WRAPPED_SECRET_ID=wrap-1
mkdir -p "$BAKERS_VAULT_STATE"
L="$BAKERS_VAULT_STATE/agent.log"
sleep 300 &
agent=$!
echo "$agent" >"$BAKERS_VAULT_STATE/agent.pid"
check "no login yet: unknown" test "$(H vault)" = "unknown (agent not signed in yet)"
echo "[ERROR] agent.auth.handler: error authenticating: error=\"error unwrapping secret ID\"" >"$L"
check "failed login: unusable" test "$(H vault)" = "vault: secret-id unusable, restart the workspace"
echo "[INFO]  agent.auth.handler: authentication successful, sending token to sinks" >>"$L"
# The login time is the sink's: the agent writes ~/.vault-token at each login, not when it renews.
# It holds however late the first render came (INFRA-7 F3).
sink_written() { touch -t "$(date -d "@$1" +%Y%m%d%H%M.%S 2>/dev/null || date -r "$1" +%Y%m%d%H%M.%S)" "$HOME/.vault-token"; }
sink_written $(($(date +%s) - 86400))
check "signed in a day ago: days left" test "$(H vault)" = "signed in (restart within 31d)"
sink_written $(($(date +%s) - 30 * 86400))
check "2 days before the max TTL: warning" test "$(H vault)" = "vault: token expires in 48h, restart the workspace"
rm "$HOME/.vault-token"
check "signed in, no sink yet: signed in" test "$(H vault)" = "signed in"
echo "[ERROR] agent.auth.handler: error authenticating: error=\"no known secret ID\"" >>"$L"
check "re-login failed later: unusable" test "$(H vault)" = "vault: secret-id unusable, restart the workspace"
echo "[INFO]  agent.auth.handler: authentication successful, sending token to sinks" >>"$L"
kill "$agent"
wait "$agent" 2>/dev/null
check "agent gone: down" test "$(H vault)" = "down (agent stopped), restart the workspace"
check "no wrapping token: unusable" test "$(VAULT_WRAPPED_SECRET_ID='' H vault)" = "vault: secret-id unusable, restart the workspace"
check "not a Vault box: off" test "$(VAULT_ROLE_ID='' H vault)" = "off (not a Vault box)"

# Claude: the agents' subscription usage, from the snapshot claude-loop writes every 5 minutes.
setup
export BAKERS_HEALTH_DIR="$ROOT/health" BOX_CLAUDE_OAUTH_TOKEN=''
# fake curl: writes $BODY to its -o file, prints $STATUS for -w, exits $CURL_EXIT.
# fake curl: writes $BODY to its -o file and $HEADERS to its -D file, prints $STATUS for -w, exits $CURL_EXIT.
fake curl 'out="" hdr=""; while [ $# -gt 0 ]; do case "$1" in -o) out=$2 ;; -D) hdr=$2 ;; esac; shift; done
[ "${CURL_EXIT:-0}" -eq 0 ] || exit "$CURL_EXIT"
[ -z "$hdr" ] || printf "%s" "${HEADERS:-}" >"$hdr"
printf "%s" "${BODY:-}" >"$out"; printf "%s" "${STATUS:-200}"'
check "no snapshot yet: unknown" test "$(H claude)" = "unknown (no status yet)"
H claude-once
check "no token: off" test "$(H claude)" = "off (no token)"
check "no token: no request" lacks "$CALLS" "curl"
age "$BAKERS_HEALTH_DIR/claude" 601
# A second may pass between aging the file and reading it.
check "snapshot 601s old: unknown" grep -qxE 'unknown \(no status for 60[1-3]s\)' <<<"$(H claude)"
export BOX_CLAUDE_OAUTH_TOKEN=sk-ant-oat-param-222
export BODY='{"five_hour":{"utilization":37.4,"resets_at":"2026-11-18T13:00:00Z"},"seven_day":{"utilization":52.6,"resets_at":"2026-11-20T08:00:00Z"}}'
H claude-once
check "200: both windows, Berlin reset times" test "$(H claude)" = "5h 37 % (resets 14:00), 7d 53 % (resets Fri 09:00)"
check "asks Claude Code's usage endpoint" has "$CALLS" "https://api.anthropic.com/api/oauth/usage"
check "sends Claude Code's beta header" has "$CALLS" "anthropic-beta: oauth-2025-04-20"
check "the header comes as a curl config on stdin" has "$CALLS" "--config -"
check "parameter token in the Authorization header" has "$STDIN_LOG" "Authorization: Bearer sk-ant-oat-param-222"
mkdir -p "$HOME/.config/bakers-coder" && printf 'sk-ant-oat-vault-333' >"$HOME/.config/bakers-coder/claude-token"
: >"$STDIN_LOG"
H claude-once
check "Vault token file wins over the parameter" has "$STDIN_LOG" "Authorization: Bearer sk-ant-oat-vault-333"
check "not the parameter's token" lacks "$STDIN_LOG" "sk-ant-oat-param-222"
check "token not on a command line" lacks "$CALLS" "sk-ant-oat"
check "token not in the health directory" lacks "$BAKERS_HEALTH_DIR" "sk-ant-oat"
check "no answer body left behind" test "$(ls "$BAKERS_HEALTH_DIR" | tr "\n" " ")" = "claude claude.wait "
STATUS=401 BODY='{"error":{"type":"authentication_error"}}' H claude-once
check "401 after a value: unknown (401)" test "$(H claude)" = "unknown (401)"
STATUS=429 BODY='{}' H claude-once
check "429: unknown (rate limited)" test "$(H claude)" = "unknown (rate limited)"
CURL_EXIT=28 H claude-once
check "no answer (timeout): unknown (no answer)" test "$(H claude)" = "unknown (no answer)"
BODY='not json' H claude-once
check "200 not JSON: unknown (bad answer)" test "$(H claude)" = "unknown (bad answer)"
BODY='[]' H claude-once
check "200 not an object: unknown (bad answer)" test "$(H claude)" = "unknown (bad answer)"
BODY='{"five_hour":{"utilization":5,"resets_at":"2026-11-18T13:00:00Z"},"seven_day":null}' H claude-once
check "200 without seven_day: shows the rest" test "$(H claude)" = "5h 5 % (resets 14:00), 7d –"
check "no answer body left behind after failures" test "$(ls "$BAKERS_HEALTH_DIR" | tr "\n" " ")" = "claude claude.wait "


# A `claude setup-token` token lacks the user:profile scope the usage endpoint needs: 403 permission_error.
SCOPE403='{"type":"error","error":{"type":"permission_error","message":"OAuth token does not meet scope requirement any_of(user:profile, user:office)"}}'
STATUS=403 BODY=$SCOPE403 H claude-once
check "403 permission_error: n/a (token cannot read usage)" test "$(H claude)" = "n/a (token cannot read usage)"
STATUS=403 BODY='{}' H claude-once
check "403 without permission_error: unknown (403)" test "$(H claude)" = "unknown (403)"

# A snapshot stays current for the loop's wait plus 300s: 600s normally, an hour and 5 min after a
# token that cannot read usage, Retry-After plus 5 min after a 429.
STATUS=403 BODY=$SCOPE403 H claude-once
age "$BAKERS_HEALTH_DIR/claude" 1000
check "n/a snapshot 1000s old: still n/a" test "$(H claude)" = "n/a (token cannot read usage)"
stale() { [[ "$(H claude)" == "unknown (no status for "* ]]; }
age "$BAKERS_HEALTH_DIR/claude" 3960
check "n/a snapshot 3960s old: unknown" stale
STATUS=429 BODY='{}' HEADERS=$'HTTP/2 429\r\nretry-after: 873\r\n\r\n' H claude-once
age "$BAKERS_HEALTH_DIR/claude" 1000
check "429 snapshot within Retry-After + 300s: still rate limited" test "$(H claude)" = "unknown (rate limited)"
age "$BAKERS_HEALTH_DIR/claude" 1230
check "429 snapshot past Retry-After + 300s: unknown" stale
STATUS=401 BODY='{}' H claude-once
age "$BAKERS_HEALTH_DIR/claude" 660
check "after a 300s wait, 660s old: unknown again" stale

# claude-loop waits 300s, Retry-After when longer after a 429, and an hour after a token that cannot read
# usage. The fake sleep logs its seconds and ends the loop.
fake sleep 'exit 1'
loop_wait() { : >"$CALLS"; H claude-loop </dev/null >/dev/null 2>&1; sed -n 's/^sleep //p' "$CALLS"; }
check "loop: 300s after a value" test "$(loop_wait)" = 300
check "loop: Retry-After after a 429" test "$(STATUS=429 BODY='{}' HEADERS=$'HTTP/2 429\r\nretry-after: 873\r\n\r\n' loop_wait)" = 873
check "loop: 429 with a short Retry-After: 300s" test "$(STATUS=429 BODY='{}' HEADERS=$'HTTP/2 429\r\nRetry-After: 10\r\n\r\n' loop_wait)" = 300
check "loop: 429 without Retry-After: 300s" test "$(STATUS=429 BODY='{}' loop_wait)" = 300
check "loop: an hour after a token that cannot read usage" test "$(STATUS=403 BODY=$SCOPE403 loop_wait)" = 3600
check "no header file left behind" test "$(ls "$BAKERS_HEALTH_DIR" | tr "\n" " ")" = "claude claude.wait "

finish
