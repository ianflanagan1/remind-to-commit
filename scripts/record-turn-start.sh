#!/bin/bash
# UserPromptSubmit hook: records the project's working tree as the turn starts, so the Stop hook can tell what the
# turn itself changed from what was already uncommitted before it.

# shellcheck source=SCRIPTDIR/common.sh
. "$(dirname "$0")/common.sh"
command -v jq >/dev/null && command -v git >/dev/null || exit 0

input=$(cat)
cwd=$(printf '%s' "$input" | jq --raw-output '.cwd // empty')
session=$(printf '%s' "$input" | jq --raw-output '.session_id // "none"')

root=$(project_root "${cwd:-$PWD}")
[ -n "$root" ] || exit 0
git -C "$root" rev-parse --git-dir >/dev/null 2>&1 || exit 0

working_tree "$root" >"$(state_file "$root" "$session" start)"
