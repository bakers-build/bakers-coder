#!/usr/bin/env bash
# machine-config.mjs: the entries of ~/.bakers/machine.config.js the template owns (AC-1, AC-4, AC-5).
source "$(dirname "$0")/lib.sh"

# load FILE: the config's default export as JSON
load() { node --input-type=module -e 'const m = await import(process.argv[1]); console.log(JSON.stringify(m.default));' "$1"; }
q() { node -e 'const c=JSON.parse(process.argv[1]); console.log(String(eval("c"+process.argv[2])))' "$(load "$M")" "$1"; }
# keys PATH: the sorted keys of the object at PATH, comma-joined
keys() { q "$1" >/dev/null && node -e 'const c=JSON.parse(process.argv[1]); console.log(Object.keys(eval("c"+process.argv[2])).sort().join(","))' "$(load "$M")" "$1"; }

frpc_json() {
  mkdir -p "$HOME/.config/frp"
  printf '{"webServer":{"addr":"127.0.0.1","port":7400,"user":"admin","password":"pw-local"}}' >"$HOME/.config/frp/frpc.json"
}

# Missing file: created with an ID, the label and both agent addons; no tunnel without FRP.
setup
M="$HOME/.bakers/machine.config.js"
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" >"$ROOT/out"
check "created" test -f "$M"
check "machine_id is a UUID" bash -c "[[ \$(node -e 'console.log(JSON.parse(process.argv[1]).machine_id)' '$(load "$M")') =~ ^[0-9a-f-]{36}$ ]]"
check "label is the workspace name" test "$(q .label)" = box-1
check "claude and codex addons" test "$(q '.addons.map((a) => typeof a === "string" ? a : a.use).join(",")')" = "@bakers-build/addon-claude,@bakers-build/addon-codex"
check "claude runs in custom permissions" test "$(q '.addons[0].with.permissions')" = custom
check "claude entry is marked" has "$M" '"use":"@bakers-build/addon-claude"'
check "claude entry line ends with the mark" bash -c "grep -F 'addon-claude' '$M' | grep -qE '// bakers-coder\$'"
P='.addons[0].with.config.permissions'
check "claude: unallowed calls are denied, never asked" test "$(q "$P.defaultMode")" = dontAsk
for rule in 'Edit(./**)' mcp__bakers AskUserQuestion Skill 'Read(~/.cache/bakers/agent-homes/**)'; do
  check "claude allows $rule" test "$(q "$P.allow.includes('$rule')")" = true
done
check "claude allows git commit" test "$(q "$P.allow.includes('Bash(git commit *)')")" = true
check "claude Bash rules are local git only" test "$(q "$P.allow.filter((r) => r.startsWith('Bash')).every((r) => /^Bash\\(git (status|diff|log|add|commit|rebase|merge)( \\*)?\\)\$/.test(r))")" = true
check "claude does not allow git push" test "$(q "$P.allow.some((r) => r.includes('push'))")" = false
for rule in 'Read(~/.ssh/**)' 'Read(~/.bakers/**)'; do
  check "claude denies $rule" test "$(q "$P.deny.includes('$rule')")" = true
done
check "claude config enables no sandbox" test "$(q '.addons[0].with.config.sandbox')" = undefined
check "codex entry unchanged" test "$(q '.addons[1]')" = "@bakers-build/addon-codex"
before=$(cat "$M")
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" >"$ROOT/out"
check "rerun without FRP changes nothing" test "$(cat "$M")" = "$before"
check "rerun: one claude entry" test "$(grep -cF 'addon-claude' "$M")" = 1
check "no tunnel without FRP" test "$(q .tunnel)" = undefined
check "agents run sandboxed" test "$(q .permissions.mode)" = sandbox
check "file is private" test "$(mode "$M")" = "-rw-------"

# FRP on: the ports entry with the frpc admin credentials, and tunnel on.
frpc_json
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --frp frps.preview.example >"$ROOT/out"
check "tunnel on" test "$(q .tunnel)" = true
check "ports entry uses frp" test "$(q '.addons[2].with.transport.use')" = "@bakers-build/addon-ports-frp"
check "ports entry zone" test "$(q '.addons[2].with.transport.with.zone')" = frps.preview.example
# The frp transport takes addon-ports-frp's option names (options.schema.json), snake_case only.
T='.addons[2].with.transport.with'
check "ports entry client config path" test "$(q "$T.client_config_path")" = "$HOME/.config/frp/frpc.json"
check "ports entry admin port from frpc.json" test "$(q "$T.admin_port")" = 7400
check "ports entry admin user from frpc.json" test "$(q "$T.admin_user")" = admin
check "ports entry admin password from frpc.json" test "$(q "$T.admin_password")" = pw-local
check "ports entry: only the frp option names" test "$(keys "$T")" = "admin_password,admin_port,admin_user,client_config_path,zone"
check "ports entry claims DDEV services" test "$(q '.addons[2].with.claimers.join(",")')" = "@bakers-build/addon-ddev"
check "ports entry shares vitepress as docs" test "$(q '.addons[2].with.services.map((s) => s.key + "=" + s.match).join(",")')" = "docs=vitepress"
check "three addons" test "$(q .addons.length)" = 3

# Idempotent, and keeps machine_id and foreign entries.
id=$(q .machine_id)
before=$(cat "$M")
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --frp frps.preview.example >"$ROOT/out"
check "second run changes nothing" test "$(cat "$M")" = "$before"
node -e 'const fs=require("fs");const p=process.argv[1];fs.writeFileSync(p,fs.readFileSync(p,"utf8").replace("export default {\n","export default {\n  agents: { default_agent: \"opus\" },\n"))' "$M"
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" >"$ROOT/out"
check "FRP off again: tunnel gone" test "$(q .tunnel)" = undefined
check "FRP off again: ports entry gone" test "$(q .addons.length)" = 2
check "machine_id kept" test "$(q .machine_id)" = "$id"
check "foreign entry kept" test "$(q .agents.default_agent)" = opus
check "rerun with FRP: one claude entry" test "$(grep -cF 'addon-claude' "$M")" = 1

# Upgrade: the bare claude line an older template wrote becomes the custom entry.
setup
M="$HOME/.bakers/machine.config.js"
mkdir -p "$HOME/.bakers"
cat >"$M" <<'EOF'
// @bakers-schema-version 1
export default {
 permissions: { mode: 'sandbox' }, // bakers-coder
 // bakers-coder: begin
 addons: [
  "@bakers-build/addon-claude", // bakers-coder
  "@bakers-build/addon-codex", // bakers-coder
 ],
 // bakers-coder: end
 schema_version: 1,
 machine_id: '0b6f3c1e-9a2d-4e57-8c41-2f7d9e5a1b30',
 label: 'box-1',
};
EOF
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" >"$ROOT/out"
check "upgrade: claude in custom" test "$(q '.addons[0].with.permissions')" = custom
check "upgrade: one claude entry" test "$(grep -cF 'addon-claude' "$M")" = 1
check "upgrade: codex kept" test "$(q '.addons[1]')" = "@bakers-build/addon-codex"
check "upgrade: machine mode still sandbox" test "$(q .permissions.mode)" = sandbox

# Upgrade: the camelCase ports line an older template wrote becomes the current entry.
setup
M="$HOME/.bakers/machine.config.js"
mkdir -p "$HOME/.bakers"
frpc_json
cat >"$M" <<EOF
// @bakers-schema-version 1
export default {
 permissions: { mode: 'sandbox' }, // bakers-coder
 tunnel: true, // bakers-coder
 // bakers-coder: begin
 addons: [
  {"use":"@bakers-build/addon-ports","with":{"services":[{"key":"docs","match":"vitepress"}],"transport":{"use":"@bakers-build/addon-ports-frp","with":{"zone":"frps.preview.example","clientConfigPath":"$HOME/.config/frp/frpc.json","adminPort":7400,"adminUser":"admin","adminPassword":"pw-local"}}}}, // bakers-coder
 ],
 // bakers-coder: end
 schema_version: 1,
 machine_id: '0b6f3c1e-9a2d-4e57-8c41-2f7d9e5a1b30',
 label: 'box-1',
};
EOF
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --frp frps.preview.example >"$ROOT/out"
PE='.addons.find((a) => a.use === "@bakers-build/addon-ports")'
check "upgrade ports: one ports entry" test "$(grep -cF '"@bakers-build/addon-ports"' "$M")" = 1
check "upgrade ports: frp option names" test "$(keys "$PE.with.transport.with")" = "admin_password,admin_port,admin_user,client_config_path,zone"
check "upgrade ports: ddev claimer" test "$(q "$PE.with.claimers.join(',')")" = "@bakers-build/addon-ddev"
check "upgrade ports: tunnel on" test "$(q .tunnel)" = true

# A hand-written ports entry wins: kept as written, not duplicated, logged.
setup
M="$HOME/.bakers/machine.config.js"
mkdir -p "$HOME/.bakers"
frpc_json
cat >"$M" <<'EOF'
// @bakers-schema-version 1
export default {
  schema_version: 1,
  machine_id: '0b6f3c1e-9a2d-4e57-8c41-2f7d9e5a1b30',
  label: 'mine',
  addons: [
    { use: '@bakers-build/addon-ports', with: { transport: { use: '@bakers-build/addon-ports-frp', with: { zone: 'mine.example', clientConfigPath: '/x/frpc.json' } } } },
  ],
};
EOF
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --frp frps.preview.example >"$ROOT/out"
check "own ports entry: kept" test "$(q "$PE.with.transport.with.zone")" = mine.example
check "own ports entry: once" test "$(grep -cF 'addon-ports' "$M")" = 1
check "own ports entry: no claimer added" test "$(q "$PE.with.claimers")" = undefined
check "own ports entry: logged" has "$ROOT/out" "own addon-ports entry; it wins"

# A hand-written claude entry with its own mode wins: kept as written, not duplicated, logged.
setup
M="$HOME/.bakers/machine.config.js"
mkdir -p "$HOME/.bakers"
cat >"$M" <<'EOF'
// @bakers-schema-version 1
export default {
  schema_version: 1,
  machine_id: '0b6f3c1e-9a2d-4e57-8c41-2f7d9e5a1b30',
  label: 'mine',
  addons: [
    { use: '@bakers-build/addon-claude', with: { permissions: 'system' } },
  ],
};
EOF
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" >"$ROOT/out"
check "own claude object: kept" test "$(q '.addons.find((a) => a.use === "@bakers-build/addon-claude").with.permissions')" = system
check "own claude object: once" test "$(grep -cF 'addon-claude' "$M")" = 1
check "own claude object: logged" has "$ROOT/out" "own addon-claude entry; it wins"

# A hand-written addons line that already enables claude: not added twice.
setup
M="$HOME/.bakers/machine.config.js"
mkdir -p "$HOME/.bakers"
cat >"$M" <<'EOF'
// @bakers-schema-version 1
export default {
  schema_version: 1,
  machine_id: '0b6f3c1e-9a2d-4e57-8c41-2f7d9e5a1b30',
  label: 'mine',
  addons: [
    '@bakers-build/addon-claude',
  ],
};
EOF
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" >"$ROOT/out"
check "own label kept" test "$(q .label)" = mine
check "claude once, codex added" test "$(q .addons.join\(\",\"\))" = "@bakers-build/addon-codex,@bakers-build/addon-claude"
check "own claude string: logged" has "$ROOT/out" "own addon-claude entry; it wins"

# A hand-written permissions key wins and is not duplicated.
node -e 'const fs=require("fs");const p=process.argv[1];fs.writeFileSync(p,fs.readFileSync(p,"utf8").replace(/^ permissions:.*\n/m,"").replace("export default {\n","export default {\n  permissions: { mode: \"system\" },\n"))' "$M"
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" >"$ROOT/out"
check "own permissions kept" test "$(q .permissions.mode)" = system
check "own permissions: logged" has "$ROOT/out" "sets permissions itself"

# Isolated runs (--isolated): the runtime-docker entry on the host network with no image of its own
# (runtime-docker builds bakers' run image on the box), yolo for the machine, and plain Claude and
# Codex entries (README › Claude permissions).
RT='.addons.find((a) => a.use === "@bakers-build/addon-runtime-docker")'
setup
M="$HOME/.bakers/machine.config.js"
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --isolated >"$ROOT/out"
check "isolated: runtime-docker entry" test "$(q "$RT.use")" = "@bakers-build/addon-runtime-docker"
check "isolated: runtime on the host network" test "$(q "$RT.with.network")" = host
check "isolated: runtime sets no image (bakers builds its own)" test "$(keys "$RT.with")" = "network"
check "isolated: agents run yolo" test "$(q .permissions.mode)" = yolo
check "isolated: plain claude entry" test "$(q '.addons.includes("@bakers-build/addon-claude")')" = true
check "isolated: plain codex entry" test "$(q '.addons.includes("@bakers-build/addon-codex")')" = true
check "isolated: no dontAsk left" lacks "$M" dontAsk
check "isolated: logged" has "$ROOT/out" "runs isolated in bakers' run image"
before=$(cat "$M")
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --isolated >"$ROOT/out"
check "isolated: rerun changes nothing" test "$(cat "$M")" = "$before"
check "isolated: one runtime entry" test "$(grep -cF 'addon-runtime-docker' "$M")" = 1

# Isolated with FRP: both flags, in either order.
setup
M="$HOME/.bakers/machine.config.js"
frpc_json
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --isolated --frp frps.preview.example >"$ROOT/out"
check "isolated+frp: runtime entry" test "$(q "$RT.with.network")" = host
check "isolated+frp: ports entry" test "$(q "$PE.with.transport.with.zone")" = frps.preview.example
check "isolated+frp: tunnel on" test "$(q .tunnel)" = true
before=$(cat "$M")
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --frp frps.preview.example --isolated >"$ROOT/out"
check "isolated+frp: flag order does not matter" test "$(cat "$M")" = "$before"
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --agent-image x:1 >"$ROOT/out"
check "the old --agent-image flag: unchanged" test "$(cat "$M")" = "$before"
check "the old --agent-image flag: logged" has "$ROOT/out" "unknown argument --agent-image"

# Upgrade from the image-pinned isolated line an earlier start wrote: replaced by the image-free one.
setup
M="$HOME/.bakers/machine.config.js"
mkdir -p "$HOME/.bakers"
cat >"$M" <<'EOM'
// @bakers-schema-version 1
export default {
 permissions: {"mode":"yolo"}, // bakers-coder
 // bakers-coder: begin
 addons: [
  {"use":"@bakers-build/addon-runtime-docker","with":{"image":"registry.example/acme/agent:1.0.0@sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","network":"host"}}, // bakers-coder
  "@bakers-build/addon-claude", // bakers-coder
  "@bakers-build/addon-codex", // bakers-coder
 ],
 // bakers-coder: end
 schema_version: 1,
 machine_id: '0b6f3c1e-9a2d-4e57-8c41-2f7d9e5a1b30',
 label: 'box-1',
};
EOM
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --isolated >"$ROOT/out"
check "upgrade image line: no image left" lacks "$M" acme/agent
check "upgrade image line: runtime sets no image" test "$(keys "$RT.with")" = "network"
check "upgrade image line: one runtime entry" test "$(grep -cF 'addon-runtime-docker' "$M")" = 1

# Upgrade to isolated: the INFRA-4 custom/dontAsk lines an older start wrote are replaced.
setup
M="$HOME/.bakers/machine.config.js"
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" >"$ROOT/out"
check "fallback first: dontAsk written" has "$M" dontAsk
check "fallback: logged as not isolated" has "$ROOT/out" "runs not isolated"
check "fallback: no runtime entry" test "$(q "$RT")" = undefined
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --isolated >"$ROOT/out"
check "upgrade isolated: no dontAsk left" lacks "$M" dontAsk
check "upgrade isolated: one claude entry" test "$(grep -cF 'addon-claude' "$M")" = 1
check "upgrade isolated: one permissions key" test "$(grep -c 'permissions:' "$M")" = 1
check "upgrade isolated: yolo" test "$(q .permissions.mode)" = yolo
check "upgrade isolated: runtime entry" test "$(q "$RT.with.network")" = host
# And back: the token gone, the fallback returns and nothing runs yolo.
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" >"$ROOT/out"
check "back to fallback: no runtime entry" test "$(q "$RT")" = undefined
check "back to fallback: sandbox mode" test "$(q .permissions.mode)" = sandbox
check "back to fallback: claude in custom" test "$(q '.addons[0].with.permissions')" = custom

# Hand-written runtime and permissions win over the isolated setup, logged.
setup
M="$HOME/.bakers/machine.config.js"
mkdir -p "$HOME/.bakers"
cat >"$M" <<'EOM'
// @bakers-schema-version 1
export default {
  schema_version: 1,
  machine_id: '0b6f3c1e-9a2d-4e57-8c41-2f7d9e5a1b30',
  label: 'mine',
  permissions: { mode: 'sandbox' },
  addons: [
    { use: '@bakers-build/addon-runtime-docker', with: { image: 'mine:1', network: 'allowlist' } },
  ],
};
EOM
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" --isolated >"$ROOT/out"
check "own runtime: kept" test "$(q "$RT.with.image")" = mine:1
check "own runtime: once" test "$(grep -cF 'addon-runtime-docker' "$M")" = 1
check "own runtime: logged" has "$ROOT/out" "own addon-runtime-docker entry; it wins"
check "own permissions over isolated: kept" test "$(q .permissions.mode)" = sandbox
check "own permissions over isolated: logged" has "$ROOT/out" "sets permissions itself"
check "own runtime: claude added plain" test "$(q '.addons.includes("@bakers-build/addon-claude")')" = true

# A file that does not load is left alone and the run exits 0.
setup
M="$HOME/.bakers/machine.config.js"
mkdir -p "$HOME/.bakers"
echo 'export default {' >"$M"
WORKSPACE_NAME=box-1 node "$SCRIPTS/machine-config.mjs" >"$ROOT/out"
check "broken file: exit 0" test $? -eq 0
check "broken file: unchanged" test "$(cat "$M")" = 'export default {'
check "broken file: logged" has "$ROOT/out" "machine-config:"

finish
