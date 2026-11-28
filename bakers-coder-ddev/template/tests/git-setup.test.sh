#!/usr/bin/env bash
# git-setup.sh: service-account sign-in for gh and glab, credential helpers and identity (AC-3, AC-11).
source "$(dirname "$0")/lib.sh"

GH_TOKEN_VALUE=gh-testtoken-111
GL_TOKEN_VALUE=gl-testtoken-222

# Both tokens: each CLI signs in with the token on stdin, git uses them as credential helpers.
setup
fake gh
fake glab
BOX_GITHUB_TOKEN=$GH_TOKEN_VALUE BOX_GITLAB_TOKEN=$GL_TOKEN_VALUE GITLAB_HOST=gitlab.example \
  GIT_USER_NAME="bakers bot" GIT_USER_EMAIL=bot@example.com bash "$SCRIPTS/git-setup.sh" >"$ROOT/out"
check "gh signs in with the token on stdin" has "$STDIN_LOG" "gh: $GH_TOKEN_VALUE"
check "gh login targets github.com" has "$CALLS" "gh auth login --hostname github.com --with-token"
check "gh sets itself up as git credential helper" has "$CALLS" "gh auth setup-git --hostname github.com"
check "glab signs in with the token on stdin" has "$STDIN_LOG" "glab: $GL_TOKEN_VALUE"
check "glab login targets the GitLab host" has "$CALLS" "glab auth login --hostname gitlab.example --stdin"
check "git asks glab for gitlab.example credentials" \
  test "$(git config --global credential.https://gitlab.example.helper)" = '!glab auth git-credential'
check "commit name set" test "$(git config --global user.name)" = "bakers bot"
check "commit email set" test "$(git config --global user.email)" = bot@example.com
check "no token in any argv" lacks "$CALLS" testtoken
check "no token in the home outside the CLIs' stores" lacks "$HOME" testtoken
check "one line per host in the log" test "$(grep -c '^git: ' "$ROOT/out")" -ge 2

# No tokens: both hosts signed out (a cleared token revokes an earlier login), nothing signed in,
# identity still set.
setup
fake gh
fake glab
GIT_USER_NAME="bakers bot" GIT_USER_EMAIL=bot@example.com bash "$SCRIPTS/git-setup.sh" >"$ROOT/out"
check "empty tokens: no login" lacks "$CALLS" "auth login"
check "empty GitHub token: gh signs out of github.com" has "$CALLS" "gh auth logout --hostname github.com"
check "empty GitLab token: glab signs out of the GitLab host" has "$CALLS" "glab auth logout --hostname gitlab.com"
check "empty tokens: github.com skipped" has "$ROOT/out" "git: github.com skipped"
check "empty tokens: GitLab skipped" has "$ROOT/out" "git: gitlab.com skipped"
check "empty tokens: identity still set" test "$(git config --global user.email)" = bot@example.com

# No earlier login: a failing logout is ignored.
setup
fake gh 'exit 1'
fake glab 'exit 1'
bash "$SCRIPTS/git-setup.sh" >"$ROOT/out"
check "failing logout exits 0" test $? -eq 0
check "failing logout: still logged as skipped" has "$ROOT/out" "git: github.com skipped"

# A failing login is logged and exits 1, so vault-apply.sh runs it again; install.sh ignores the
# status, so it never fails the start.
setup
fake gh 'exit 1'
fake glab
BOX_GITHUB_TOKEN=$GH_TOKEN_VALUE bash "$SCRIPTS/git-setup.sh" >"$ROOT/out"
check "failing gh login exits 1" test $? -eq 1
check "failing gh login is logged" has "$ROOT/out" "git: github.com sign-in failed"

finish
