#!/usr/bin/env bash
# Clones the workspace's projects and brings existing checkouts up to date (README › Projects).
# BOX_PROJECTS holds HTTPS URLs, separated by spaces, commas or newlines. A URL with no
# ~/projects/<repo-name> yet is cloned. An existing checkout is fast-forwarded to its project's
# default branch on origin, which comes from the checkout's bakers project
# (`bakers info` → project_id, `bakers tools bakers_project_read` → repository.default_branch):
# fetch origin, then `git merge --ff-only --no-autostash origin/<default>`. Git's own fast-forward
# refusal is the only guard (merge.autoStash in the git config is overridden), so nothing is reset,
# stashed, merged or checked out, untracked files stay as they are, and run worktrees
# (.bakers-worktrees/) are never touched. Each URL gets one line in the log:
#   projects: cloned <path> · projects: failed <url> · projects: skipped …
#   projects: updated <path> <old>..<new>
#   projects: kept <path> (up to date)
#   projects: kept <path> (not fast-forwarded)   diverged, or local changes git would overwrite
#   projects: kept <path> (no default branch)    no .bakers/project.config.js, the lookup failed, or origin lacks it
#   projects: kept <path> (fetch failed)         includes a fetch that ran out of time
# The fetch and the bakers lookups are bounded by PROJECTS_FETCH_TIMEOUT seconds (60); git never prompts.
# Runs after git-setup.sh and bakers-setup.sh, so the service accounts' credential helpers and the
# bakers sign-in apply. It never fails the workspace start.
set -uo pipefail
set -f # the URL list is split unquoted; no globbing
BOX_PROJECTS="${BOX_PROJECTS:-}"
WAIT="${PROJECTS_FETCH_TIMEOUT:-60}"
export GIT_TERMINAL_PROMPT=0
# git never takes a repository above ~/projects for a checkout that is not one itself.
export GIT_CEILING_DIRECTORIES="$HOME/projects"

# default_branch CHECKOUT: prints the default branch of the checkout's bakers project, or nothing.
# Only the checkout's own config decides: the BAKERS_PROJECT*/BAKERS_WORKSPACE* environment is unset.
default_branch() (
  [ -f "$1/.bakers/project.config.js" ] || exit 0
  cd "$1" || exit 0
  unset "${!BAKERS_PROJECT@}" "${!BAKERS_WORKSPACE@}"
  local id data
  id=$(timeout "$WAIT" bakers info </dev/null 2>/dev/null |
    node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{console.log(JSON.parse(s).project_id||"")}catch{}})')
  [ -n "$id" ] || exit 0
  data=$(node -e 'console.log(JSON.stringify({project: process.argv[1]}))' "$id")
  timeout "$WAIT" bakers tools bakers_project_read --data "$data" </dev/null 2>/dev/null |
    node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{let r=JSON.parse(s);if(Array.isArray(r))r=JSON.parse(r[1]);console.log(r?.repository?.default_branch||"")}catch{}})'
)

# update_checkout CHECKOUT: fast-forwards it to origin/<default>; prints one log line.
update_checkout() {
  local dest=$1 branch old new
  branch=$(default_branch "$dest")
  if [ -z "$branch" ]; then
    echo "projects: kept $dest (no default branch)"
    return
  fi
  if ! timeout "$WAIT" git -C "$dest" fetch --quiet origin </dev/null 2>/dev/null; then
    echo "projects: kept $dest (fetch failed)"
    return
  fi
  if ! git -C "$dest" rev-parse --verify --quiet "refs/remotes/origin/$branch^{commit}" >/dev/null; then
    echo "projects: kept $dest (no default branch)"
    return
  fi
  old=$(git -C "$dest" rev-parse --verify --quiet HEAD)
  if [ "$old" = "$(git -C "$dest" rev-parse "refs/remotes/origin/$branch")" ]; then
    echo "projects: kept $dest (up to date)"
  elif ! git -C "$dest" merge --ff-only --no-autostash --quiet "refs/remotes/origin/$branch" </dev/null >/dev/null 2>&1; then
    echo "projects: kept $dest (not fast-forwarded)"
  elif new=$(git -C "$dest" rev-parse HEAD) && [ "$new" != "$old" ]; then
    echo "projects: updated $dest $(git -C "$dest" rev-parse --short "$old")..$(git -C "$dest" rev-parse --short "$new")"
  else
    # HEAD already contains origin/<default> (local commits on top): nothing to fast-forward.
    echo "projects: kept $dest (up to date)"
  fi
}

for url in ${BOX_PROJECTS//,/ }; do
  # A token in the URL would land in .git/config and the log; the URL itself is not printed.
  if [[ $url == *://*@* ]]; then
    echo "projects: skipped a URL with credentials; the github_token and gitlab_token parameters sign git in"
    continue
  fi
  if [[ $url != https://* ]]; then
    echo "projects: skipped $url (not an https:// URL)"
    continue
  fi
  name=$(basename "${url%/}" .git)
  dest="$HOME/projects/$name"
  if [ -e "$dest" ]; then
    update_checkout "$dest"
  elif mkdir -p "$HOME/projects" && git clone --quiet "$url" "$dest" </dev/null; then
    echo "projects: cloned $dest"
  else
    echo "projects: failed $url"
  fi
done
exit 0
