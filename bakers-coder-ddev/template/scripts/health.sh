#!/usr/bin/env bash
# The Coder dashboard's health items (README › Health), one line each:
#   health conductor       the snapshot conductor-loop writes: unknown when older than 90s
#   health conductor-loop  every 30s, `bakers oven status` of each ~/projects/* conductor checkout
#   health conductor-once  one snapshot; first restarts each conductor a changed Claude token marked
#                          (vault-apply.sh claude) once none of its run worktrees has a process in it
#   health vault           the Vault Agent of a Vault box: signed in, the 32-day token limit, a dead secret-id
#   health claude          the snapshot claude-loop writes: the agents' 5h/7d Claude usage, unknown after the loop's wait + 300s
#   health claude-loop     every 300s, claude-once; Retry-After when longer, hourly for a token that cannot read usage
#   health claude-once     one snapshot from the usage endpoint, with the agents' Claude token
# The conductor and claude items read a snapshot because a metadata script must answer within its timeout.
set -uo pipefail

# Claude Code's /usage reads this endpoint. It is undocumented: the URL, the beta header and the
# answer's shape (five_hour/seven_day with utilization and resets_at) are what Claude Code 2.1 sends
# and reads, so a change on Anthropic's side is fixed here.
CLAUDE_USAGE_URL="https://api.anthropic.com/api/oauth/usage"
CLAUDE_USAGE_BETA="oauth-2025-04-20"

dir="${BAKERS_HEALTH_DIR:-${TMPDIR:-/tmp}/bakers-health}"
vault_state="${BAKERS_VAULT_STATE:-${TMPDIR:-/tmp}/bakers-vault}"
age_of() { echo $(($(date +%s) - $(date -r "$1" +%s))); }
conductor() {
  local f="$dir/conductor" age
  [ -f "$f" ] || { echo "unknown (no status yet)"; return; }
  age=$(age_of "$f")
  if [ "$age" -gt 90 ]; then echo "unknown (no status for ${age}s)"; else cat "$f"; fi
}

# busy CHECKOUT: a process works in one of the checkout's run worktrees.
busy() {
  local cwd target
  for cwd in "${PROC_ROOT:-/proc}"/[0-9]*/cwd; do
    target=$(readlink "$cwd" 2>/dev/null) || continue
    [[ "$target" == "$1/.bakers-worktrees/"* ]] && return 0
  done
  return 1
}

# restart_pending: a conductor takes the Claude token when it starts; bakers-conductors --restart
# hands it over by conductors.sh's rule (isolated runs only). An offline one needs nothing.
# Through bash by path, as install.sh: the upload makes it 0744 root and this loop runs as coder.
restart_pending() {
  local marker checkout status
  for marker in "$dir"/restart-pending/*; do
    [ -f "$marker" ] || continue
    checkout=$(cat "$marker")
    status=$(cd "$checkout" 2>/dev/null && timeout 20 bakers oven status 2>/dev/null | head -n 1 | cut -f2)
    if [ "$status" != online ]; then
      rm -f "$marker"
    elif ! busy "$checkout" &&
      timeout 120 bash "${BAKERS_CODER_BIN:-/usr/local/bin}/bakers-conductors" --restart "$checkout" </dev/null >/dev/null 2>&1; then
      rm -f "$marker"
    fi
  done
}

conductor_once() {
  local config checkout status last parts=()
  restart_pending
  for config in "$HOME"/projects/*/.bakers/project.config.js; do
    [ -f "$config" ] || continue
    checkout="${config%/.bakers/project.config.js}"
    status=$(cd "$checkout" && timeout 20 bakers oven status 2>/dev/null | head -n 1 | cut -f2)
    status="${status:-unknown}"
    [ ! -f "$dir/restart-pending/$(basename "$checkout")" ] || status="$status (restart pending)"
    # The server refuses claims (e.g. HTTP 426, bakers too old) while oven status still says online.
    last=$(grep -E '"msg":"claims (refused by the server|accepted again)' "$checkout/.bakers/log.txt" 2>/dev/null | tail -n 1 |
      sed -n 's/.*"msg":"claims refused by the server: \(.*\)"}$/\1/p')
    [ -z "$last" ] || status="$status (refused: $last)"
    parts+=("$(basename "$checkout") $status")
  done
  mkdir -p "$dir"
  # Join with ", " without touching commas inside a refusal's detail.
  local line=none
  [ ${#parts[@]} -eq 0 ] || { line=$(printf '%s, ' "${parts[@]}"); line="${line%, }"; }
  printf '%s\n' "$line" >"$dir/conductor.tmp" && mv "$dir/conductor.tmp" "$dir/conductor"
}

vault_item() {
  local last login left max="${VAULT_TOKEN_MAX_TTL:-2764800}" pid
  [ -n "${VAULT_ROLE_ID:-}" ] || { echo "off (not a Vault box)"; return; }
  last=$(grep -E 'authentication successful|error authenticating' "$vault_state/agent.log" 2>/dev/null | tail -n 1)
  if [ -z "${VAULT_WRAPPED_SECRET_ID:-}" ] || [[ "$last" == *"error authenticating"* ]]; then
    echo "vault: secret-id unusable, restart the workspace"
    return
  fi
  [ -n "$last" ] || { echo "unknown (agent not signed in yet)"; return; }
  pid=$(cat "$vault_state/agent.pid" 2>/dev/null)
  if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then
    echo "down (agent stopped), restart the workspace"
    return
  fi
  # The agent writes the sink at each login, not when it renews: its mtime is the login time.
  login=$(date -r "$HOME/.vault-token" +%s 2>/dev/null) || { echo "signed in"; return; }
  left=$((login + max - $(date +%s)))
  # The role's token_max_ttl (768h): a token is renewed up to it, then the box needs a new secret-id.
  if [ "$left" -le $((3 * 86400)) ]; then
    echo "vault: token expires in $(((left + 3599) / 3600))h, restart the workspace"
  else
    echo "signed in (restart within $(((left + 86399) / 86400))d)"
  fi
}

# claude_token: the agents' token by conductors.sh's rule: the file vault-apply.sh writes on a
# Vault box, else the parameter claude_oauth_token.
claude_token() {
  local file="$HOME/.config/bakers-coder/claude-token"
  if [ -s "$file" ]; then cat "$file"; else printf '%s' "${BOX_CLAUDE_OAUTH_TOKEN:-}"; fi
}

# claude_line BODY_FILE: the display line of a usage answer: whole percentages, reset times in Berlin.
claude_line() {
  node -e '
    const usage = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    if (!usage || typeof usage !== "object" || Array.isArray(usage)) process.exit(1);
    const at = (iso, opts) => new Intl.DateTimeFormat("en-GB", {timeZone: "Europe/Berlin", hour: "2-digit", minute: "2-digit", hourCycle: "h23", ...opts}).format(new Date(iso)).replace(",", "");
    const item = (label, w, opts) => w && typeof w.utilization === "number"
      ? `${label} ${Math.round(w.utilization)} %` + (w.resets_at ? ` (resets ${at(w.resets_at, opts)})` : "")
      : `${label} –`;
    console.log(`${item("5h", usage.five_hour, {})}, ${item("7d", usage.seven_day, {weekday: "short"})}`);
  ' "$1"
}

# claude_once: one snapshot; sets claude_wait, the seconds claude-loop waits before the next one.
claude_once() {
  local token line body headers status retry
  token=$(claude_token)
  mkdir -p "$dir"
  claude_wait=300
  if [ -z "$token" ]; then
    line="off (no token)"
  else
    body="$dir/claude.body" headers="$dir/claude.headers"
    # The token reaches curl as a config on stdin, never as an argument (ps) or in a file.
    if ! status=$(printf 'header = "Authorization: Bearer %s"\n' "$token" |
      (umask 077 && curl -sS --max-time 5 --config - -H "anthropic-beta: $CLAUDE_USAGE_BETA" \
        -D "$headers" -o "$body" -w '%{http_code}' "$CLAUDE_USAGE_URL" 2>/dev/null)); then
      line="unknown (no answer)"
    elif [ "$status" = 403 ] && node -e 'process.exit(JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))?.error?.type === "permission_error" ? 0 : 1)' "$body" 2>/dev/null; then
      # A `claude setup-token` token lacks the user:profile scope the endpoint needs (README › Health).
      line="n/a (token cannot read usage)"
      claude_wait=3600
    elif [ "$status" = 429 ]; then
      line="unknown (rate limited)"
      retry=$(tr -d '\r' <"$headers" 2>/dev/null | sed -n 's/^[Rr]etry-[Aa]fter: *\([0-9][0-9]*\)$/\1/p' | tail -1)
      [ -z "$retry" ] || [ "$retry" -le 300 ] || claude_wait=$retry
    elif [[ "$status" != 2?? ]]; then
      line="unknown ($status)"
    else
      line=$(claude_line "$body" 2>/dev/null) || line="unknown (bad answer)"
    fi
    rm -f "$body" "$headers"
  fi
  # claude_item reads the wait to decide when this snapshot is stale.
  printf '%s\n' "$claude_wait" >"$dir/claude.wait.tmp" && mv "$dir/claude.wait.tmp" "$dir/claude.wait"
  printf '%s\n' "$line" >"$dir/claude.tmp" && mv "$dir/claude.tmp" "$dir/claude"
}

# claude_item: the snapshot while it is at most the loop's wait plus 300s old (600s without a wait).
claude_item() {
  local f="$dir/claude" age wait
  [ -f "$f" ] || { echo "unknown (no status yet)"; return; }
  age=$(age_of "$f")
  wait=$(cat "$dir/claude.wait" 2>/dev/null)
  [[ "$wait" =~ ^[0-9]{1,6}$ ]] || wait=300
  if [ "$age" -gt $((wait + 300)) ]; then echo "unknown (no status for ${age}s)"; else cat "$f"; fi
}

case "${1:-}" in
  conductor) conductor ;;
  conductor-once) conductor_once ;;
  vault) vault_item ;;
  claude) claude_item ;;
  claude-once) claude_once ;;
  conductor-loop) while true; do conductor_once; sleep 30; done ;;
  claude-loop) while true; do claude_once; sleep "$claude_wait" || exit 1; done ;;
  *) echo "usage: health conductor|conductor-loop|conductor-once|vault|claude|claude-loop|claude-once" >&2; exit 2 ;;
esac
