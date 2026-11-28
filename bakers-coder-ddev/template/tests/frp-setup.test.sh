#!/usr/bin/env bash
# frp-setup.sh: the FRP enrollment string becomes frpc.json, a routes file and a running frpc (AC-4, AC-11).
source "$(dirname "$0")/lib.sh"

# addon-ports-frp's validator (src/frp.ts, imported with Node's type stripping).
PORTS_FRP="${PORTS_FRP_JS:-$(cd "$(dirname "$0")/../../../../.." && pwd)/bakers-cli/addons/ports-frp/src/frp.ts}"
enroll() { printf 'bkfrp1.%s' "$(printf '%s' "$1" | base64 | tr -d '=\n' | tr '+/' '-_')"; }
GOOD=$(enroll '{"server":"frps.preview.example","port":7000,"zone":"frps.preview.example","user":"box-1","token":"frp-test-token-444"}')
CFG() { echo "$HOME/.config/frp/frpc.json"; }

# A valid enrollment: frpc.json in the shape addon-ports-frp accepts, private files, frpc started.
setup
fake frpc
BOX_FRP_ENROLLMENT=$GOOD bash "$SCRIPTS/frp-setup.sh" >"$ROOT/out"
check "frpc.json written" test -f "$(CFG)"
check "frpc.json private" test "$(mode "$(CFG)")" = "-rw-------"
check "admin password private" test "$(mode "$HOME/.config/frp/admin-password")" = "-rw-------"
check "routes file seeded empty" test "$(cat "$HOME/.bakers/frp/routes.json")" = '{"proxies":[]}'
check "prints the zone" has "$ROOT/out" "frp: configured for frps.preview.example"
if [ -f "$PORTS_FRP" ]; then
  check "addon-ports-frp accepts the client config" node --input-type=module -e "
    import { validateClientConfig } from '$PORTS_FRP';
    import { readFileSync } from 'node:fs';
    validateClientConfig(JSON.parse(readFileSync('$(CFG)', 'utf8')), '$HOME/.bakers/frp/routes.json');"
else
  echo "skip addon-ports-frp accepts the client config ($PORTS_FRP missing; set PORTS_FRP_JS)"
fi
check "server, user and token from the enrollment" node -e "
  const c = JSON.parse(require('fs').readFileSync('$(CFG)', 'utf8'));
  process.exit(c.serverAddr === 'frps.preview.example' && c.serverPort === 7000 && c.user === 'box-1'
    && c.auth.method === 'token' && c.auth.token === 'frp-test-token-444' ? 0 : 1)"
for _ in $(seq 20); do grep -q '^frpc' "$CALLS" && break; sleep 0.1; done # frpc runs detached
check "frpc started with the config" has "$CALLS" "frpc -c $(CFG)"
check "token not in argv" lacks "$CALLS" frp-test-token
check "token not in the log" lacks "$ROOT/out" frp-test-token

# A second run keeps the admin password.
pw=$(cat "$HOME/.config/frp/admin-password")
BOX_FRP_ENROLLMENT=$GOOD bash "$SCRIPTS/frp-setup.sh" >"$ROOT/out"
check "admin password created once" test "$(cat "$HOME/.config/frp/admin-password")" = "$pw"

# A warning Node prints on stderr does not end up in the zone.
setup
fake frpc
echo 'process.stderr.write("some warning\n")' >"$ROOT/warn.cjs"
NODE_OPTIONS="--require $ROOT/warn.cjs" BOX_FRP_ENROLLMENT=$GOOD bash "$SCRIPTS/frp-setup.sh" >"$ROOT/out" 2>/dev/null
check "stderr warning: zone intact" has "$ROOT/out" "frp: configured for frps.preview.example"
check "stderr warning: not in the zone line" lacks "$ROOT/out" "some warning"

# A malformed enrollment writes nothing and starts nothing.
for bad in 'bkfrp1.not-base64!' "$(enroll '{"server":"x"}')" 'other.abc'; do
  setup
  fake frpc
  BOX_FRP_ENROLLMENT=$bad bash "$SCRIPTS/frp-setup.sh" >"$ROOT/out" 2>&1
  check "malformed '$bad': exit 0" test $? -eq 0
  check "malformed '$bad': nothing written" test ! -e "$HOME/.config/frp" -a ! -e "$HOME/.bakers"
  check "malformed '$bad': frpc not started" test ! -s "$CALLS"
  check "malformed '$bad': logged" has "$ROOT/out" "frp: enrollment malformed"
done

# No enrollment: off.
setup
fake frpc
bash "$SCRIPTS/frp-setup.sh" >"$ROOT/out"
check "no enrollment: frp off" has "$ROOT/out" "frp: off"
check "no enrollment: nothing written" test ! -e "$HOME/.config/frp"

# Without an enrollment, the FRP_* variables from Vault configure frpc, with a private CA and server name.
setup
fake frpc
PEM=$'-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----'
FRP_SERVER=frps.preview.example FRP_PORT=7000 FRP_ZONE=preview.example FRP_TOKEN=frp-vault-token-555 \
  FRP_TRUSTED_CA_PEM=$PEM FRP_TLS_SERVER_NAME=frps.tls.example BOX_FRP_USER=coder-rk \
  bash "$SCRIPTS/frp-setup.sh" >"$ROOT/out"
check "vault: prints the zone" has "$ROOT/out" "frp: configured for preview.example"
check "vault: CA file private" test "$(mode "$HOME/.config/frp/ca.pem")" = "-rw-------"
check "vault: server, port, user, token, CA and server name" node -e "
  const c = JSON.parse(require('fs').readFileSync('$(CFG)', 'utf8'));
  process.exit(c.serverAddr === 'frps.preview.example' && c.serverPort === 7000 && c.user === 'coder-rk'
    && c.auth.token === 'frp-vault-token-555' && c.transport.tls.enable === true
    && c.transport.tls.trustedCaFile === '$HOME/.config/frp/ca.pem'
    && c.transport.tls.serverName === 'frps.tls.example' ? 0 : 1)"
if [ -f "$PORTS_FRP" ]; then
  check "vault: addon-ports-frp accepts the client config" node --input-type=module -e "
    import { validateClientConfig } from '$PORTS_FRP';
    import { readFileSync } from 'node:fs';
    validateClientConfig(JSON.parse(readFileSync('$(CFG)', 'utf8')), '$HOME/.bakers/frp/routes.json');"
fi
check "vault: token not in the log" lacks "$ROOT/out" frp-vault-token

# Incomplete Vault variables write nothing.
setup
fake frpc
FRP_SERVER=frps.preview.example FRP_PORT=7000 BOX_FRP_USER=coder-rk bash "$SCRIPTS/frp-setup.sh" >"$ROOT/out" 2>&1
check "vault incomplete: nothing written" test ! -e "$HOME/.config/frp/frpc.json"
check "vault incomplete: frpc not started" test ! -s "$CALLS"
check "vault incomplete: logged" has "$ROOT/out" "frp: Vault variables incomplete"

# An enrollment carries no TLS data (bkfrp1, as box/frp-enrollment.sh writes it): the server name and CA
# come from the FRP_* variables from Vault, everything else from the enrollment. Without them frpc checks
# the server's own name against the system CA and frps closes the session.
setup
fake frpc
PEM=$'-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----'
BOX_FRP_ENROLLMENT=$GOOD FRP_SERVER=frps.other.example FRP_PORT=7001 FRP_ZONE=other.example FRP_TOKEN=frp-vault-token-555 \
  FRP_TRUSTED_CA_PEM=$PEM FRP_TLS_SERVER_NAME=frps.tls.example BOX_FRP_USER=coder-rk \
  bash "$SCRIPTS/frp-setup.sh" >"$ROOT/out"
check "enrollment + Vault TLS: prints the enrollment's zone" has "$ROOT/out" "frp: configured for frps.preview.example"
check "enrollment + Vault TLS: server name and CA from Vault" node -e "
  const c = JSON.parse(require('fs').readFileSync('$(CFG)', 'utf8'));
  process.exit(c.transport.tls.serverName === 'frps.tls.example'
    && c.transport.tls.trustedCaFile === '$HOME/.config/frp/ca.pem' ? 0 : 1)"
check "enrollment + Vault TLS: the CA written" grep -qF 'TEST' "$HOME/.config/frp/ca.pem"
check "enrollment + Vault TLS: server, user and token from the enrollment" node -e "
  const c = JSON.parse(require('fs').readFileSync('$(CFG)', 'utf8'));
  process.exit(c.serverAddr === 'frps.preview.example' && c.serverPort === 7000 && c.user === 'box-1'
    && c.auth.token === 'frp-test-token-444' ? 0 : 1)"
check "enrollment + Vault TLS: no token in the log" lacks "$ROOT/out" frp-

# A malformed server name from Vault writes nothing, with an enrollment too.
setup
fake frpc
BOX_FRP_ENROLLMENT=$GOOD FRP_TLS_SERVER_NAME='bad name' bash "$SCRIPTS/frp-setup.sh" >"$ROOT/out" 2>&1
check "bad FRP_TLS_SERVER_NAME: nothing written" test ! -e "$(CFG)"
check "bad FRP_TLS_SERVER_NAME: logged" has "$ROOT/out" "frp: FRP_TLS_SERVER_NAME malformed"

finish
