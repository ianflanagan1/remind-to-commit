#!/bin/bash
# PostToolUse hook for Edit, Write, MultiEdit and NotebookEdit: records that the session changed the project holding the
# file, so the Stop hook sends Claude back to commit it.

# shellcheck source=SCRIPTDIR/common.sh
. "$(dirname "$0")/common.sh"
command -v jq >/dev/null || exit 0

input=$(cat)
file=$(printf '%s' "$input" | jq --raw-output '.tool_input.file_path // .tool_input.notebook_path // empty')
session=$(printf '%s' "$input" | jq --raw-output '.session_id // "none"')
agent=$(printf '%s' "$input" | jq --raw-output '.agent_id // empty')
[ -n "$file" ] || exit 0

root=$(project_root "$(dirname "$file")")
[ -n "$root" ] || exit 0
mark_changed "$root" "$session" "$agent"
