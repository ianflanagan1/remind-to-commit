#!/bin/bash
# PostToolUse hook for Edit, Write, MultiEdit and NotebookEdit: records that the session changed its project, so the
# Stop hook checks it, then runs the project's `lint-file` task on the file just changed, so Claude sees a problem one
# edit after making it rather than at the end. Exit 2 shows stderr to Claude. A project without a `lint-file` task is
# left unlinted, and so is one with a `pre-commit` task, which runs its checks from a git hook.

# shellcheck source=SCRIPTDIR/common.sh
. "$(dirname "$0")/common.sh"
require_tools "lint on edit"

input=$(cat)
file=$(printf '%s' "$input" | jq --raw-output '.tool_input.file_path // .tool_input.notebook_path // empty')
session=$(printf '%s' "$input" | jq --raw-output '.session_id // "none"')
agent=$(printf '%s' "$input" | jq --raw-output '.agent_id // empty')
[ -n "$file" ] || exit 0

root=$(project_root "$(dirname "$file")")
[ -n "$root" ] || exit 0
mark_changed "$root" "$session" "$agent"
runs_checks_on_commit "$root" && exit 0

[ -f "$file" ] || exit 0
kind=$(task_kind "$root" lint-file)
[ -n "$kind" ] || exit 0

if ! output=$(run_task "$root" "$kind" lint-file "$file"); then
    printf 'lint-file found problems in %s. Fix them before going on:\n%s\n' "$file" "$output" >&2
    exit 2
fi
