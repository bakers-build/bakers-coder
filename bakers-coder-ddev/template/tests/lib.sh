# Test helpers, sourced by tests/*.test.sh. Each test gets a fresh HOME and a bin directory of
# fake commands that log their argv to $CALLS and their stdin to $STDIN_LOG.
set -uo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/../scripts" && pwd)"
FAILED=0

setup() {
  ROOT=$(mktemp -d)
  export HOME="$ROOT/home" CALLS="$ROOT/calls" STDIN_LOG="$ROOT/stdin" FAKE_BIN="$ROOT/bin"
  mkdir -p "$HOME" "$FAKE_BIN"
  : >"$CALLS"
  : >"$STDIN_LOG"
  export PATH="$FAKE_BIN:$ORIGINAL_PATH"
  export TMPDIR="$ROOT/tmp"
  mkdir -p "$TMPDIR"
}
ORIGINAL_PATH="$PATH"

# fake NAME [BODY]: a command that logs "NAME argv" and its stdin (when not a terminal), then runs BODY.
fake() {
  cat >"$FAKE_BIN/$1" <<EOF
#!/usr/bin/env bash
echo "$1 \$*" >>"\$CALLS"
if [ ! -t 0 ]; then in=\$(cat); [ -z "\$in" ] || echo "$1: \$in" >>"\$STDIN_LOG"; fi
${2:-}
EOF
  chmod +x "$FAKE_BIN/$1"
}

pass() { echo "ok   $1"; }
fail() {
  echo "FAIL $1"
  FAILED=1
}
check() { # check NAME COMMAND...: passes when the command succeeds
  local name=$1
  shift
  if "$@"; then pass "$name"; else fail "$name"; fi
}
has() { grep -qF -- "$2" "$1"; }
lacks() { ! grep -qrF -- "$2" "$1"; }
mode() { ls -ld "$1" | cut -c1-10; }
# age FILE SECONDS: set FILE's mtime SECONDS in the past
age() { node -e 'const fs=require("fs");const t=Date.now()/1000-Number(process.argv[2]);fs.utimesSync(process.argv[1],t,t)' "$1" "$2"; }

finish() { exit "$FAILED"; }

BOX="$(cd "$(dirname "${BASH_SOURCE[0]}")/../box" 2>/dev/null && pwd)"
# on_tty INPUT COMMAND...: runs COMMAND on a new terminal, types INPUT and a newline once the
# command's first output (its prompt) appears, and prints what the terminal showed. A secret typed
# here shows up in the output only if the command echoes it. ON_TTY_DELAY (seconds) waits before
# typing, so a test can make the command end first.
on_tty() {
  python3 - "$@" <<'PY'
import os, pty, sys, select, time
inp, cmd = sys.argv[1], sys.argv[2:]
delay = float(os.environ.get("ON_TTY_DELAY", "0"))
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
out, typed = b"", False
while True:
    r, _, _ = select.select([fd], [], [], 5)
    if not r:
        break
    try:
        d = os.read(fd, 1024)
    except OSError:
        break
    if not d:
        break
    out += d
    if not typed:
        typed = True
        time.sleep(delay)
        try:
            os.write(fd, (inp + "\n").encode())
        except OSError:  # the command ended before reading: nothing to type into
            pass
sys.stdout.write(out.decode(errors="replace"))
_, st = os.waitpid(pid, 0)
sys.exit(os.waitstatus_to_exitcode(st))
PY
}
