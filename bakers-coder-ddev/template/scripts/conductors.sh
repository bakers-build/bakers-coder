#!/usr/bin/env bash
# Start this workspace's conductors (README › Conductor autostart). install.sh runs it as coder on
# every start, after its services.
# First, autostart on or off, it cancels this machine's active runs: the container is new, so no
# agent of the previous start still runs them (README › Box start cancels runs). One call,
# `bakers tools bakers_run_cancel` with the machine_id of ~/.bakers/machine.config.js and reason
# "box restart", bounded by BAKERS_CANCEL_TIMEOUT seconds (20); one line in the startup log:
#   conductors: box restart cancelled <n> runs: <ticket> …
#   conductors: box restart cancelled no run
#   conductors: box restart cancel failed: <reason>
# Then, with the workspace parameter conductor_autostart on
# (BAKERS_CONDUCTOR_AUTOSTART=true), it runs `bakers oven start` (detached, no herdr needed) in
# every ~/projects/* checkout that has .bakers/project.config.js, then checks with `bakers oven status`
# that the conductor is online. Each checkout gets one line in the startup log:
#   conductors: started <path>
#   conductors: failed <path>: <reason>
#   conductors: waiting <path>: <reason>   (retried in the background, see below)
# A stopped workspace kills its conductors without their offline write, so for some minutes after
# a restart `bakers oven start` still takes the dead conductor for a live one and starts nothing.
# Such a checkout is retried in the background until its conductor is online or the retry window
# ends; those lines go to /tmp/bakers-conductors.log. It never fails the workspace start.
# Last, autostart on or off, it lets this box's machine take ticket assignments by others, so the PM
# bot can assign the box's conductor (README › Conductor autostart › Assignment); one line:
#   conductors: assignment allow set | already allow | failed: <reason>
# bakers creates the machine on its conductor's first heartbeat, so on a new box this step follows
# the conductor's start; a checkout retried in the background takes it with it, after its retry
# (that line goes to the retry log).
# The Claude token (on a Vault box ~/.config/bakers-coder/claude-token, which vault-apply.sh writes;
# otherwise the parameter claude_oauth_token, BOX_CLAUDE_OAUTH_TOKEN) reaches `bakers oven start`
# only, as CLAUDE_CODE_OAUTH_TOKEN: runtime-docker hands it to each run's environment (README ›
# Claude permissions). No other call sees it. Without the runtime-docker entry in the machine config
# (runs not isolated) no conductor gets it.
# `bakers-conductors --restart <checkout>` (health.sh, after a token change) only restarts that
# checkout's conductor with `bakers oven start --force`, by the same token rule; exit 1 on failure.
set -uo pipefail

claude_token="${BOX_CLAUDE_OAUTH_TOKEN:-}"
unset BOX_CLAUDE_OAUTH_TOKEN
# Vault wins over the parameter (README › Secrets).
vault_token="$HOME/.config/bakers-coder/claude-token"
[ ! -f "$vault_token" ] || claude_token=$(cat "$vault_token")

# isolated: the machine config holds the runtime-docker entry. Without it runs are not isolated
# (fallback permissions), so no conductor gets the token, also on a restart by hand from a session.
isolated() {
  node --input-type=module -e '
    const { pathToFileURL } = await import("node:url");
    const m = await import(pathToFileURL(process.argv[1]).href);
    const addons = m.default?.addons ?? [];
    process.exit(addons.some((a) => (a?.use ?? a) === "@bakers-build/addon-runtime-docker") ? 0 : 1);' \
    "$HOME/.bakers/machine.config.js" >/dev/null 2>&1
}
[ -z "$claude_token" ] || isolated || claude_token=""

if [ "${1:-}" = --restart ]; then
  cd "${2:?usage: bakers-conductors --restart <checkout>}" || exit 1
  if [ -n "$claude_token" ]; then
    CLAUDE_CODE_OAUTH_TOKEN=$claude_token bakers oven start --force --no-update-check </dev/null >/dev/null 2>&1 || exit 1
  else
    bakers oven start --force --no-update-check </dev/null >/dev/null 2>&1 || exit 1
  fi
  exit 0
fi

RETRY_SECONDS="${BAKERS_CONDUCTOR_RETRY_SECONDS:-30}"
RETRY_FOR="${BAKERS_CONDUCTOR_RETRY_FOR:-720}"
RETRY_LOG="${BAKERS_CONDUCTOR_RETRY_LOG:-${TMPDIR:-/tmp}/bakers-conductors.log}"

# cancel_box_runs: one bakers_run_cancel call with this machine's machine_id and reason
# "box restart"; prints one log line.
cancel_box_runs() {
  local config="$HOME/.bakers/machine.config.js" data out err status
  # The request is the last line: the file itself may log first (as in machine-config.mjs).
  data=$(node --input-type=module -e '
    const { pathToFileURL } = await import("node:url");
    const m = await import(pathToFileURL(process.argv[1]).href);
    const id = m.default?.machine_id;
    console.log("\n" + (id ? JSON.stringify({ machine_id: id, reason: "box restart" }) : ""));' \
    "$config" 2>/dev/null | tail -n 1)
  if [ -z "$data" ]; then
    echo "conductors: box restart cancel failed: no machine_id in $config"
    return 0
  fi
  local wait="${BAKERS_CANCEL_TIMEOUT:-20}"
  err=$(mktemp)
  out=$(timeout "$wait" bakers tools bakers_run_cancel --data "$data" </dev/null 2>"$err")
  status=$?
  node -e '
    const [out, err, status, wait] = process.argv.slice(1);
    if (status === "124") {
      console.log(`conductors: box restart cancel failed: no answer within ${wait}s`);
      process.exit(0);
    }
    if (status !== "0") {
      let reason;
      try { reason = JSON.parse(err).error.message; } catch {}
      reason ||= err.trim().split("\n").pop() || `exit ${status}`;
      console.log(`conductors: box restart cancel failed: ${reason}`);
      process.exit(0);
    }
    let r;
    try {
      r = JSON.parse(out);
      if (Array.isArray(r)) r = JSON.parse(r[1]);
    } catch {}
    if (!Array.isArray(r?.cancelled)) {
      console.log("conductors: box restart cancel failed: unreadable output");
      process.exit(0);
    }
    const tickets = [...new Set(r.cancelled.map((c) => c.ticket))];
    console.log(r.cancelled.length
      ? `conductors: box restart cancelled ${r.cancelled.length} runs: ${tickets.join(" ")}`
      : "conductors: box restart cancelled no run");' "$out" "$(cat "$err")" "$status" "$wait"
  rm -f "$err"
}

# ensure_assignment: this box's machine takes ticket assignments by others, so Paperclip's PM agent (its
# group's own service account) can hand its tickets to the box's conductor (README › Conductor autostart ›
# Assignment). A new machine starts on forbid and only its owner, the box's service account, may
# change it: the box reads its bb_machine over JSON:API with its own `bakers auth token` and PATCHes
# assignment=allow when it is not. The bearer reaches curl on stdin, never argv. Each call is bounded
# by BAKERS_ASSIGNMENT_TIMEOUT seconds (20); prints one line, never fails the start.
ensure_assignment() {
  local config="$HOME/.bakers/machine.config.js" wait="${BAKERS_ASSIGNMENT_TIMEOUT:-20}"
  local machine auth base token reply code body id assignment
  machine=$(node --input-type=module -e '
    const { pathToFileURL } = await import("node:url");
    const m = await import(pathToFileURL(process.argv[1]).href);
    console.log("\n" + (m.default?.machine_id ?? ""));' "$config" 2>/dev/null | tail -n 1)
  if [ -z "$machine" ]; then
    echo "conductors: assignment failed: no machine_id in $config"
    return 0
  fi
  auth=$(timeout "$wait" bakers auth token </dev/null 2>/dev/null)
  # printf into a pipe, not a here-string: older bash writes those to a temp file.
  base=$(printf '%s' "$auth" | jq -r '.base_url // empty' 2>/dev/null)
  token=$(printf '%s' "$auth" | jq -r '.token // empty' 2>/dev/null)
  if [ -z "$base" ] || [ -z "$token" ]; then
    echo "conductors: assignment failed: no bakers token"
    return 0
  fi
  # api METHOD URL [JSON]: prints the body, a newline and the HTTP status.
  api() {
    local args=(-sS --max-time "$wait" -K - -X "$1" -H 'X-Bakers-Client: bakers-coder'
      -H 'Accept: application/vnd.api+json')
    [ -z "${3:-}" ] || args+=(-H 'Content-Type: application/vnd.api+json' --data "$3")
    printf 'header = "Authorization: Bearer %s"\n' "$token" | curl "${args[@]}" -w '\n%{http_code}' "$2" 2>/dev/null
  }
  reply=$(api GET "$base/jsonapi/bb_machine/bb_machine?filter%5Bhost_key%5D=$machine")
  code=$(tail -n 1 <<<"$reply")
  body=$(sed '$d' <<<"$reply")
  if [ "$code" != 200 ]; then
    echo "conductors: assignment failed: reading the machine answered HTTP ${code:-none}"
    return 0
  fi
  id=$(jq -r 'if (.data | length) == 1 then .data[0].id else empty end' <<<"$body" 2>/dev/null)
  assignment=$(jq -r '.data[0].attributes.assignment // empty' <<<"$body" 2>/dev/null)
  if [ -z "$id" ]; then
    echo "conductors: assignment failed: no machine $machine"
    return 0
  fi
  if [ "$assignment" = allow ]; then
    echo "conductors: assignment already allow"
    return 0
  fi
  code=$(api PATCH "$base/jsonapi/bb_machine/bb_machine/$id" \
    "{\"data\":{\"type\":\"bb_machine--bb_machine\",\"id\":\"$id\",\"attributes\":{\"assignment\":\"allow\"}}}" | tail -n 1)
  if [ "$code" = 200 ]; then
    echo "conductors: assignment allow set"
  else
    echo "conductors: assignment failed: setting allow answered HTTP ${code:-none}"
  fi
}

cancel_box_runs

if [ "${BAKERS_CONDUCTOR_AUTOSTART:-false}" != true ]; then
  # No start here: a machine registered on an earlier start (or by hand) is enough.
  ensure_assignment
  echo "conductors: autostart off"
  exit 0
fi

# start CHECKOUT: one start; prints "started", or the reason it is not online. Returns 0 when the
# conductor is online, 1 when the start failed, 2 when it started nothing (not online).
start() {
  local output
  if [ -n "$claude_token" ]; then
    output=$(cd "$1" && CLAUDE_CODE_OAUTH_TOKEN=$claude_token bakers oven start --no-update-check 2>&1)
  else
    output=$(cd "$1" && bakers oven start --no-update-check 2>&1)
  fi
  if [ $? -ne 0 ]; then
    printf '%s' "$output" | tail -n 1
    return 1
  fi
  if (cd "$1" && bakers oven status 2>/dev/null) | cut -f2 | grep -qx online; then
    echo started
    return 0
  fi
  printf '%s' "$output" | tail -n 1
  return 2
}

# retry CHECKOUT: in the background, until online or RETRY_FOR seconds have passed; then the
# machine's assignment, which on a new box exists only once the conductor has come online.
retry() {
  local waited=0 reason="" online=""
  while [ "$waited" -lt "$RETRY_FOR" ]; do
    sleep "$RETRY_SECONDS"
    waited=$((waited + RETRY_SECONDS))
    if reason=$(start "$1"); then
      echo "conductors: started $1"
      online=1
      break
    fi
  done
  [ -n "$online" ] || echo "conductors: failed $1: not online after ${RETRY_FOR}s: $reason"
  ensure_assignment
}

deferred=""
for config in "$HOME"/projects/*/.bakers/project.config.js; do
  [ -f "$config" ] || continue
  checkout="${config%/.bakers/project.config.js}"
  reason=$(start "$checkout")
  case $? in
    0) echo "conductors: started $checkout" ;;
    1) echo "conductors: failed $checkout: $reason" ;;
    *)
      echo "conductors: waiting $checkout: $reason; retrying in the background ($RETRY_LOG)"
      deferred=1
      # The token through the environment of this one process, never its argv.
      BAKERS_CLAUDE_TOKEN=$claude_token setsid nohup bash -c "$(declare -f start retry ensure_assignment); claude_token=\$BAKERS_CLAUDE_TOKEN; unset BAKERS_CLAUDE_TOKEN; RETRY_SECONDS=$RETRY_SECONDS RETRY_FOR=$RETRY_FOR retry \"\$1\"" \
        _ "$checkout" >>"$RETRY_LOG" 2>&1 </dev/null &
      ;;
  esac
done
# The machine exists once a conductor has come online; a background retry sets it after its own.
[ -n "$deferred" ] || ensure_assignment
exit 0
