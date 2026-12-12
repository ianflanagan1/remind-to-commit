#!/bin/bash
# UserPromptSubmit hook: records the project's working tree as the turn starts, and clears the session's mark that it
# changed files, so the Stop hook checks only a turn that changed files itself. A project with a `pre-commit` task, which runs
# its checks from a git hook, is left alone.

# shellcheck source=SCRIPTDIR/common.sh
. "$(dirname "$0")/common.sh"
command -v jq >/dev/null && command -v git >/dev/null || exit 0

input=$(cat)
cwd=$(printf '%s' "$input" | jq --raw-output '.cwd // empty')
session=$(printf '%s' "$input" | jq --raw-output '.session_id // "none"')

# Snapshots left by Bash calls whose PostToolUse hook never ran, such as an interrupted command.
rm -f "$(state_dir)/bash.$session."*

root=$(project_root "${cwd:-$PWD}")
[ -n "$root" ] || exit 0
runs_checks_on_commit "$root" && exit 0
git -C "$root" rev-parse --git-dir >/dev/null 2>&1 || exit 0

rm -f "$(state_file "$root" "$session" changed)"
working_tree "$root" >"$(state_file "$root" "$session" start)"
