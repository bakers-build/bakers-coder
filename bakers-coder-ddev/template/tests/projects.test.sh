#!/usr/bin/env bash
# projects.sh: clones the configured repositories into ~/projects, and fast-forwards an existing
# checkout to its bakers project's default branch.
source "$(dirname "$0")/lib.sh"

# A fake git whose clone creates the checkout and fails for URLs containing "bad".
GIT_FAKE='if [ "$1" = clone ]; then case "$3" in *bad*) exit 128 ;; esac; mkdir -p "$4/.git"; fi'

setup
fake git "$GIT_FAKE"
fake bakers 'exit 1'
mkdir -p "$HOME/projects/kept/.git" && echo mine >"$HOME/projects/kept/file"
BOX_PROJECTS="https://github.com/acme/site.git, https://gitlab.example/acme/bad-repo.git
https://gitlab.example/acme/kept.git https://gitlab.example/acme/other" bash "$SCRIPTS/projects.sh" >"$ROOT/out"
check "missing repo cloned into ~/projects/<name>" test -d "$HOME/projects/site/.git"
check "repo URL without .git" test -d "$HOME/projects/other/.git"
check "clone command" has "$CALLS" "git clone --quiet https://github.com/acme/site.git $HOME/projects/site"
check "existing checkout not cloned again" lacks "$CALLS" "acme/kept"
check "existing checkout content kept" test "$(cat "$HOME/projects/kept/file")" = mine
check "bad URL logged" has "$ROOT/out" "projects: failed https://gitlab.example/acme/bad-repo.git"
check "next URL after a bad one still cloned" has "$ROOT/out" "projects: cloned $HOME/projects/other"
check "existing without project config kept" has "$ROOT/out" "projects: kept $HOME/projects/kept (no default branch)"

# A non-HTTPS URL is refused before git runs.
setup
fake git "$GIT_FAKE"
BOX_PROJECTS="git@github.com:acme/site.git" bash "$SCRIPTS/projects.sh" >"$ROOT/out"
check "non-HTTPS: no git call" test ! -s "$CALLS"
check "non-HTTPS: logged" has "$ROOT/out" "projects: skipped git@github.com:acme/site.git (not an https:// URL)"

# A URL with credentials is refused before git runs, and the URL (its token) is not logged.
setup
fake git "$GIT_FAKE"
BOX_PROJECTS="https://bot:fake-token-555@gitlab.example/acme/site.git" bash "$SCRIPTS/projects.sh" >"$ROOT/out"
check "credentials: no git call" test ! -s "$CALLS"
check "credentials: nothing cloned" test ! -e "$HOME/projects/site"
check "credentials: token not logged" lacks "$ROOT/out" "fake-token-555"
check "credentials: refusal logged" has "$ROOT/out" "projects: skipped a URL with credentials"

# None configured: nothing.
setup
fake git "$GIT_FAKE"
bash "$SCRIPTS/projects.sh" >"$ROOT/out"
check "none: exit 0 and no git call" test ! -s "$CALLS"

# --- Existing checkouts: fast-forward to the bakers project's default branch (real git). ---

URL="https://gitlab.example/acme/site.git"

# repo: a local bare remote with main, the checkout ~/projects/site cloned from it (origin = the
# bare path), and $ROOT/pusher, a second clone that pushes new commits. A fake bakers answers
# `info` with project_id p-1 and `tools bakers_project_read` with default_branch $FAKE/default
# ("main"); $FAKE/info.fail or $FAKE/read.fail make that call fail. timeout passes through.
repo() {
  setup
  export FAKE="$ROOT" CHECKOUT="$HOME/projects/site"
  printf '[user]\n\tname = t\n\temail = t@t\n[init]\n\tdefaultBranch = main\n' >"$HOME/.gitconfig"
  git init -q --bare "$ROOT/remote/site.git"
  git clone -q "$ROOT/remote/site.git" "$ROOT/pusher" 2>/dev/null
  mkdir -p "$ROOT/pusher/.bakers"
  echo "export default { v: 1 };" >"$ROOT/pusher/.bakers/project.config.js"
  push a.txt one
  git clone -q "$ROOT/remote/site.git" "$CHECKOUT"
  echo main >"$FAKE/default"
  fake bakers '
env | grep -E "^BAKERS_(PROJECT|WORKSPACE)" >>"$FAKE/bakers.env"
case "$1" in
  info)
    [ -f "$FAKE/info.fail" ] && exit 1
    pwd >>"$FAKE/info.pwd"
    echo "{\"project\":\"site\",\"project_id\":\"p-1\"}" ;;
  tools)
    [ -f "$FAKE/read.fail" ] && exit 1
    node -e "console.log(JSON.stringify([\"Project read.\", JSON.stringify({uuid: \"p-1\", repository: {default_branch: process.argv[1]}}, null, 4)], null, 2))" "$(cat "$FAKE/default")" ;;
esac'
  fake timeout 'shift; exec "$@"'
}
# push FILE CONTENT: commit FILE in the pusher clone and push it to the remote's main.
push() {
  echo "$2" >"$ROOT/pusher/$1"
  git -C "$ROOT/pusher" add -A && git -C "$ROOT/pusher" commit -qm "$1 $2" && git -C "$ROOT/pusher" push -q origin main 2>/dev/null
}
remote_head() { git -C "$ROOT/remote/site.git" rev-parse main; }
head_of() { git -C "${1:-$CHECKOUT}" rev-parse HEAD; }
short() { git -C "$CHECKOUT" rev-parse --short "$1"; }
run() { BOX_PROJECTS="$URL" bash "$SCRIPTS/projects.sh" >"$ROOT/out" 2>&1 </dev/null; }

# Behind origin/main: fast-forwarded; untracked and ignored files stay as they are.
repo
old=$(head_of)
mkdir -p "$CHECKOUT/.bakers-worktrees/w"
echo local >"$CHECKOUT/.bakers/x.local.js"
echo boot >"$CHECKOUT/conductor.config.bootstrapped.json"
echo wip >"$CHECKOUT/.bakers-worktrees/w/file"
echo "export default { v: 2 };" >"$ROOT/pusher/.bakers/project.config.js"
push b.txt two
run
check "updated: exit 0" test $? -eq 0
check "updated: HEAD at origin/main" test "$(head_of)" = "$(remote_head)"
check "updated: new project config" has "$CHECKOUT/.bakers/project.config.js" "v: 2"
check "updated: logged" has "$ROOT/out" "projects: updated $CHECKOUT $(short "$old")..$(short "$(remote_head)")"
check "updated: one line" test "$(grep -c "$CHECKOUT" "$ROOT/out")" -eq 1
check "updated: untracked .local.js kept" test "$(cat "$CHECKOUT/.bakers/x.local.js")" = local
check "updated: bootstrapped config kept" test "$(cat "$CHECKOUT/conductor.config.bootstrapped.json")" = boot
check "updated: .bakers-worktrees kept" test "$(cat "$CHECKOUT/.bakers-worktrees/w/file")" = wip
check "updated: default branch looked up in the checkout" has "$FAKE/info.pwd" "$CHECKOUT"
check "updated: project read by project_id" has "$CALLS" 'bakers tools bakers_project_read --data {"project":"p-1"}'
check "updated: fetch bounded by 60s" has "$CALLS" "timeout 60 git -C $CHECKOUT fetch --quiet origin"
check "updated: bakers calls bounded by 60s" has "$CALLS" "timeout 60 bakers info"
check "updated: project read bounded by 60s" has "$CALLS" "timeout 60 bakers tools bakers_project_read"

# Already at origin/main: left alone.
repo
old=$(head_of)
run
check "up to date: HEAD unchanged" test "$(head_of)" = "$old"
check "up to date: logged" has "$ROOT/out" "projects: kept $CHECKOUT (up to date)"
check "up to date: one line" test "$(wc -l <"$ROOT/out")" -eq 1

# Diverged: a local commit and a remote commit; git refuses, nothing changes, no merge commit.
repo
echo mine >"$CHECKOUT/local.txt"
git -C "$CHECKOUT" add local.txt && git -C "$CHECKOUT" commit -qm local
old=$(head_of)
push b.txt two
run
check "diverged: exit 0" test $? -eq 0
check "diverged: HEAD unchanged" test "$(head_of)" = "$old"
check "diverged: clean, no merge in progress" test -z "$(git -C "$CHECKOUT" status --porcelain)" -a ! -e "$CHECKOUT/.git/MERGE_HEAD"
check "diverged: stash list empty" test -z "$(git -C "$CHECKOUT" stash list)"
check "diverged: logged" has "$ROOT/out" "projects: kept $CHECKOUT (not fast-forwarded)"

# An untracked file where the remote adds one: git refuses, the file keeps its content.
repo
old=$(head_of)
echo mine >"$CHECKOUT/b.txt"
push b.txt theirs
run
check "untracked in the way: HEAD unchanged" test "$(head_of)" = "$old"
check "untracked in the way: file kept" test "$(cat "$CHECKOUT/b.txt")" = mine
check "untracked in the way: logged" has "$ROOT/out" "projects: kept $CHECKOUT (not fast-forwarded)"

# A modified tracked file the remote also changes: git refuses, the edit is kept.
repo
old=$(head_of)
echo edited >"$CHECKOUT/a.txt"
push a.txt theirs
run
check "local change in the way: HEAD unchanged" test "$(head_of)" = "$old"
check "local change in the way: edit kept" test "$(cat "$CHECKOUT/a.txt")" = edited
check "local change in the way: logged" has "$ROOT/out" "projects: kept $CHECKOUT (not fast-forwarded)"

# The same with merge.autoStash in the box owner's git config: still refused, nothing stashed.
repo
git config --global merge.autoStash true
old=$(head_of)
echo edited >"$CHECKOUT/a.txt"
push a.txt theirs
run
check "autoStash: HEAD unchanged" test "$(head_of)" = "$old"
check "autoStash: edit kept, no conflict" test "$(cat "$CHECKOUT/a.txt")" = edited -a "$(git -C "$CHECKOUT" status --porcelain)" = " M a.txt"
check "autoStash: stash list empty" test -z "$(git -C "$CHECKOUT" stash list)"
check "autoStash: logged" has "$ROOT/out" "projects: kept $CHECKOUT (not fast-forwarded)"

# A modified tracked file the fast-forward does not touch: carried over, nothing stashed.
repo
echo edited >"$CHECKOUT/a.txt"
push b.txt two
run
check "local change carried: HEAD at origin/main" test "$(head_of)" = "$(remote_head)"
check "local change carried: edit kept" test "$(cat "$CHECKOUT/a.txt")" = edited
check "local change carried: stash list empty" test -z "$(git -C "$CHECKOUT" stash list)"
check "local change carried: logged" has "$ROOT/out" "projects: updated $CHECKOUT"

# A run worktree behind origin/main: the checkout moves, the worktree and its branch do not.
repo
old=$(head_of)
git -C "$CHECKOUT" worktree add -q -b feat/w "$CHECKOUT/.bakers-worktrees/w" 2>/dev/null
echo wip >"$CHECKOUT/.bakers-worktrees/w/wip.txt"
push b.txt two
run
check "worktree: checkout updated" test "$(head_of)" = "$(remote_head)"
check "worktree: its HEAD unchanged" test "$(head_of "$CHECKOUT/.bakers-worktrees/w")" = "$old"
check "worktree: its branch unchanged" test "$(git -C "$CHECKOUT" rev-parse feat/w)" = "$old"
check "worktree: its files unchanged" test "$(cat "$CHECKOUT/.bakers-worktrees/w/wip.txt")" = wip -a ! -e "$CHECKOUT/.bakers-worktrees/w/b.txt"

# The remote is gone: kept, and the next checkout is still brought up to date.
repo
cp -R "$ROOT/remote/site.git" "$ROOT/remote/two.git"
git clone -q "$ROOT/remote/two.git" "$HOME/projects/two"
rm -rf "$ROOT/remote/site.git"
old=$(head_of)
BOX_PROJECTS="$URL https://gitlab.example/acme/two.git" bash "$SCRIPTS/projects.sh" >"$ROOT/out" 2>&1 </dev/null
check "fetch failed: exit 0" test $? -eq 0
check "fetch failed: HEAD unchanged" test "$(head_of)" = "$old"
check "fetch failed: logged" has "$ROOT/out" "projects: kept $CHECKOUT (fetch failed)"
check "fetch failed: next checkout still handled" has "$ROOT/out" "projects: kept $HOME/projects/two (up to date)"
check "fetch failed: no git error in the log" test "$(wc -l <"$ROOT/out")" -eq 2

# A fetch that runs out of time (timeout exits 124): kept, start continues.
repo
fake timeout '[ "$2" = git ] && exit 124; shift; exec "$@"'
old=$(head_of)
push b.txt two
PROJECTS_FETCH_TIMEOUT=1 run
check "hanging fetch: exit 0" test $? -eq 0
check "hanging fetch: bounded by PROJECTS_FETCH_TIMEOUT" has "$CALLS" "timeout 1 git -C $CHECKOUT fetch --quiet origin"
check "hanging fetch: HEAD unchanged" test "$(head_of)" = "$old"
check "hanging fetch: logged" has "$ROOT/out" "projects: kept $CHECKOUT (fetch failed)"

# No default branch: the lookup fails or gives none; no fetch, nothing changes.
for why in info.fail read.fail empty; do
  repo
  case $why in empty) : >"$FAKE/default" ;; *) touch "$FAKE/$why" ;; esac
  old=$(head_of)
  push b.txt two
  run
  check "no default branch ($why): exit 0" test $? -eq 0
  check "no default branch ($why): no fetch" lacks "$CALLS" "fetch"
  check "no default branch ($why): HEAD unchanged" test "$(head_of)" = "$old"
  check "no default branch ($why): logged" has "$ROOT/out" "projects: kept $CHECKOUT (no default branch)"
done

# A default branch the remote does not have: kept.
repo
echo develop >"$FAKE/default"
run
check "default branch missing on origin: logged" has "$ROOT/out" "projects: kept $CHECKOUT (no default branch)"

# The lookup ignores the box's bakers project/workspace environment: only the checkout decides.
repo
BAKERS_PROJECT_ID=other BAKERS_PROJECT=other BAKERS_WORKSPACE=w BAKERS_WORKSPACE_ID=w run
check "isolated lookup: bakers sees no BAKERS_PROJECT*/WORKSPACE*" test ! -s "$FAKE/bakers.env"
check "isolated lookup: still looked up" has "$ROOT/out" "projects: kept $CHECKOUT (up to date)"

# install.sh still brings the checkouts up to date before it starts the conductors.
check "install: projects.sh before bakers-conductors" test "$(grep -n 'projects.sh' "$SCRIPTS/install.sh" | head -1 | cut -d: -f1)" -lt "$(grep -n 'bakers-conductors' "$SCRIPTS/install.sh" | head -1 | cut -d: -f1)"

finish
