#!/bin/bash
# PostToolUse and PostToolUseFailure hook for Bash: marks the project changed when the command changed its working tree
# since snapshot-before-bash.sh recorded it, so the Stop hook looks at it. A failed command counts too, since it may have
# written files before failing. Another session's edit made while the command runs is counted as this one's, which
# errs towards sending Claude back to commit.

# shellcheck source=SCRIPTDIR/common.sh
. "$(dirname "$0")/common.sh"
command -v jq >/dev/null && command -v git >/dev/null || exit 0

input=$(cat)
session=$(printf '%s' "$input" | jq --raw-output '.session_id // "none"')
agent=$(printf '%s' "$input" | jq --raw-output '.agent_id // empty')
call=$(printf '%s' "$input" | jq --raw-output '.tool_use_id // "none"')

before_file=$(state_dir)/bash.$session.$call
[ -f "$before_file" ] || exit 0
root=$(sed -n 1p "$before_file")
before=$(sed -n 2p "$before_file")
rm -f "$before_file"

[ "$(working_tree "$root")" = "$before" ] || mark_changed "$root" "$session" "$agent"
