#!/bin/bash
set -e

# coder-entrypoint.sh
# Acts as PID 1 Supervisor.
# 1. Traps SIGTERM.
# 2. Starts Coder Agent (via init script).
# 3. On SIGTERM: Runs ddev-cleanup.sh, then kills Agent.

# Arguments:
# $1: Base64 encoded Coder Agent init script

INIT_SCRIPT_B64="$1"

if [ -z "$INIT_SCRIPT_B64" ]; then
  echo "Error: No init script provided."
  exit 1
fi

# Sysbox simplifies everything:
# We don't need to trap signals or run cleanup scripts.
# All nested containers (DDEV) are children of this container.
# When this container stops, they all die automatically.

# Start Docker Daemon (Sysbox requirement)
# We start it here to ensure it's always running, regardless of the Agent script.
echo "=> [Entrypoint] Starting Docker Daemon..."
sudo dockerd > /tmp/dockerd.log 2>&1 &

# Wait for Docker Socket
echo "=> [Entrypoint] Waiting for Docker Socket..."
for i in $(seq 1 30); do
  if [ -S /var/run/docker.sock ]; then
    echo "=> [Entrypoint] Docker Socket found!"
    break
  fi
  sleep 1
done

# Fix permissions so 'coder' user can access it (if we are running as root or able to sudo)
if [ -S /var/run/docker.sock ]; then
  sudo chmod 666 /var/run/docker.sock
  echo "=> [Entrypoint] Docker Socket permissions fixed."
else
  echo "=> [Entrypoint] Warning: Docker Socket not found after 30s!"
fi

# Fix home directory ownership and create dirs needed by claude-code module
# Must happen BEFORE agent starts, as coder_scripts run in parallel
echo "=> [Entrypoint] Fixing home directory permissions..."
sudo chown $(id -u):$(id -g) /home/coder 2>/dev/null || true
mkdir -p /home/coder/.claude-module /home/coder/.claude 2>/dev/null || true

echo "=> [Entrypoint] Starting Coder Agent..."

# Decode and run the init script in the background.
# We run it in the background so we can wait() and handle signals.
echo "$INIT_SCRIPT_B64" | base64 -d | sh &
AGENT_PID=$!

echo "=> [Entrypoint] Agent started (PID $AGENT_PID). Waiting for signals..."

# Blocking wait commands such as `wait` will return immediately if a signal is caught.
# We need a loop to keep waiting if the agent is still alive.
wait "$AGENT_PID"
