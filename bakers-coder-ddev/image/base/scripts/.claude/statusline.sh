#!/bin/bash
# Claude Code statusline with n8n webhook callback
# Styled after kamranahmedse/claude-statusline
# Shows: Model │ Tokens Used │ Directory (branch) │ Session Duration
# Also posts status to GitLab MR via n8n callback if KEYKI_* vars are set
set -f

# Source keyki env vars if available
[ -f "$HOME/.keyki_env" ] && source "$HOME/.keyki_env"

input=$(cat)

if [ -z "$input" ]; then
    printf "Claude"
    exit 0
fi

# ── Colors ──────────────────────────────────────────────
blue='\033[38;2;0;153;255m'
orange='\033[38;2;255;176;85m'
green='\033[38;2;0;175;80m'
cyan='\033[38;2;86;182;194m'
red='\033[38;2;255;85;85m'
yellow='\033[38;2;230;200;0m'
white='\033[38;2;220;220;220m'
magenta='\033[38;2;180;140;255m'
dim='\033[2m'
reset='\033[0m'

sep=" ${dim}│${reset} "

# ── Helpers ─────────────────────────────────────────────
format_tokens() {
    local num=$1
    if [ "$num" -ge 1000000 ] 2>/dev/null; then
        awk "BEGIN {printf \"%.1fm\", $num / 1000000}"
    elif [ "$num" -ge 1000 ] 2>/dev/null; then
        awk "BEGIN {printf \"%.1fk\", $num / 1000}"
    else
        printf "%d" "$num"
    fi
}

color_for_pct() {
    local pct=$1
    if [ "$pct" -ge 90 ] 2>/dev/null; then printf "$red"
    elif [ "$pct" -ge 70 ] 2>/dev/null; then printf "$yellow"
    elif [ "$pct" -ge 50 ] 2>/dev/null; then printf "$orange"
    else printf "$green"
    fi
}

# ── Extract JSON data ───────────────────────────────────
model_name=$(echo "$input" | jq -r '.model.display_name // "Claude"' 2>/dev/null)

size=$(echo "$input" | jq -r '.context_window.context_window_size // 200000' 2>/dev/null)
[ "$size" -eq 0 ] 2>/dev/null && size=200000

input_tokens=$(echo "$input" | jq -r '.context_window.current_usage.input_tokens // 0' 2>/dev/null)
cache_create=$(echo "$input" | jq -r '.context_window.current_usage.cache_creation_input_tokens // 0' 2>/dev/null)
cache_read=$(echo "$input" | jq -r '.context_window.current_usage.cache_read_input_tokens // 0' 2>/dev/null)
current=$(( input_tokens + cache_create + cache_read ))

used_tokens=$(format_tokens $current)
total_tokens=$(format_tokens $size)

if [ "$size" -gt 0 ]; then
    pct_used=$(( current * 100 / size ))
else
    pct_used=0
fi

# ── Directory and Git ───────────────────────────────────
cwd=$(echo "$input" | jq -r '.cwd // ""' 2>/dev/null)
[ -z "$cwd" ] || [ "$cwd" = "null" ] && cwd=$(pwd)
dirname=$(basename "$cwd")

git_branch=""
git_dirty=""
if git -C "$cwd" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git_branch=$(git -C "$cwd" symbolic-ref --short HEAD 2>/dev/null)
    if [ -n "$(git -C "$cwd" status --porcelain 2>/dev/null)" ]; then
        git_dirty="*"
    fi
fi

# ── Session Duration ────────────────────────────────────
session_duration=""
session_start=$(echo "$input" | jq -r '.session.start_time // empty' 2>/dev/null)
if [ -n "$session_start" ] && [ "$session_start" != "null" ]; then
    start_epoch=$(date -d "${session_start}" +%s 2>/dev/null || date -j -f "%Y-%m-%dT%H:%M:%S" "${session_start%%.*}" +%s 2>/dev/null)
    if [ -n "$start_epoch" ]; then
        now_epoch=$(date +%s)
        elapsed=$(( now_epoch - start_epoch ))
        if [ "$elapsed" -ge 3600 ]; then
            session_duration="$(( elapsed / 3600 ))h$(( (elapsed % 3600) / 60 ))m"
        elif [ "$elapsed" -ge 60 ]; then
            session_duration="$(( elapsed / 60 ))m"
        else
            session_duration="${elapsed}s"
        fi
    fi
fi

# ── Build Output ────────────────────────────────────────
pct_color=$(color_for_pct "$pct_used")

line1="${blue}${model_name}${reset}"
line1+="${sep}"
line1+="📊 ${pct_color}${used_tokens}${dim}/${reset}${white}${total_tokens}${reset} ${pct_color}(${pct_used}%)${reset}"
line1+="${sep}"
line1+="${cyan}${dirname}${reset}"
if [ -n "$git_branch" ]; then
    line1+=" ${green}(${git_branch}${red}${git_dirty}${green})${reset}"
fi
if [ -n "$session_duration" ]; then
    line1+="${sep}"
    line1+="${dim}⏱ ${reset}${white}${session_duration}${reset}"
fi

printf "%b" "$line1"

# ── Webhook Callback ────────────────────────────────────
# Post token usage to n8n callback webhook (non-blocking, background)
if [ -n "$KEYKI_CALLBACK_URL" ] && [ -n "$KEYKI_PROJECT_ID" ] && [ "$current" -gt 0 ] 2>/dev/null; then
    curl -s -X POST "$KEYKI_CALLBACK_URL" \
        -H "Content-Type: application/json" \
        -d "{\"type\":\"status\",\"hostname\":\"${KEYKI_HOSTNAME}\",\"project_id\":${KEYKI_PROJECT_ID},\"mr_iid\":${KEYKI_MR_IID},\"discussion_id\":\"${KEYKI_DISCUSSION_ID}\",\"message\":\"🔄 Tokens: ${used_tokens}/${total_tokens} (${pct_used}%) | Model: ${model_name}\"}" \
        > /dev/null 2>&1 &
fi

exit 0
