#!/usr/bin/env zsh
# Show GitHub issue or PR <n> of <owner/repo> in a tmux popup, rendered by glow.
# Fetches first (so a gh failure is shown in the popup), then opens the popup
# detached: tmux display-popup blocks its caller until the popup closes.
set -euo pipefail
repo=$1 n=$2
[[ -n ${TMUX:-} ]] || { print -u2 "issue-peek: not inside tmux"; exit 2; }
for tool in gh glow; do command -v $tool >/dev/null || { print -u2 "issue-peek: $tool not on PATH"; exit 2; }; done

md=$(mktemp -t issue-peek).md
header='"# #\(.number) \(.title)\n\n**\(if .pull_request then "PR · " + (if .pull_request.merged_at then "merged" else .state end) else "issue · " + .state end)** · \(.user.login)\(if (.labels | length) > 0 then " · " + ([.labels[].name] | join(", ")) else "" end)  \n\(.html_url)\n\n---\n\n\(.body // "_No description._")"'
if ! gh api "repos/$repo/issues/$n" --jq "$header" >"$md" 2>"$md.err"; then
  { print "# Could not load #$n"; print; print '```'; cat "$md.err"; print '```'; } >"$md"
fi
rm -f "$md.err"

tmux display-popup -E -w 85% -h 85% -T " #$n " "glow -p '$md'; rm -f '$md'" </dev/null >/dev/null 2>&1 &!
