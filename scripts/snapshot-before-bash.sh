#!/bin/bash
# PreToolUse hook for Bash: records the project's working tree before the command runs, so mark-bash-changes.sh can
# tell whether the command changed it. A command run in the background may change files after the PostToolUse hook
# has fired, so it marks the project changed at once instead.

# shellcheck source=SCRIPTDIR/common.sh
. "$(dirname "$0")/common.sh"
command -v jq >/dev/null && command -v git >/dev/null || exit 0

input=$(cat)
cwd=$(printf '%s' "$input" | jq --raw-output '.cwd // empty')
session=$(printf '%s' "$input" | jq --raw-output '.session_id // "none"')
agent=$(printf '%s' "$input" | jq --raw-output '.agent_id // empty')
call=$(printf '%s' "$input" | jq --raw-output '.tool_use_id // "none"')
background=$(printf '%s' "$input" | jq --raw-output '.tool_input.run_in_background // false')

root=$(project_root "${cwd:-$PWD}")
[ -n "$root" ] || exit 0
git -C "$root" rev-parse --git-dir >/dev/null 2>&1 || exit 0

if [ "$background" = true ]; then
    mark_changed "$root" "$session" "$agent"
    exit 0
fi
# Keyed by the call, so parallel calls don't overwrite each other, and holding the root, so a command that changes
# directory is compared in the project it started in.
printf '%s\n%s\n' "$root" "$(working_tree "$root")" >"$(state_dir)/bash.$session.$call"
