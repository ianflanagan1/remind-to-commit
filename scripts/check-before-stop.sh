#!/bin/bash
# Stop hook: runs the project's `check` task before Claude finishes a turn that changed files, and sends
# Claude back to fix what fails. A project without a `check` task is left alone.
#
# A project with a `pre-commit` task runs its checks from a git hook when Claude commits, so here Claude is only sent
# back to commit what it changed. That covers every such project the main agent changed this turn, not only the one the
# session is in, since it may be working in an agent worktree or another repository. It happens once a turn: Claude
# may have a reason not to commit, such as a question for the user, and no hook can judge that.
#
# It checks only a turn in which this session changed files in the project: through Edit, Write, MultiEdit or
# NotebookEdit (marked by lint-edited-file.sh) or through a Bash command that changed the working tree (marked by
# mark-bash-changes.sh). So in a checkout shared by several sessions, a turn that only reads isn't checked, nor sent
# back over another session's half-finished work. It also skips the check when the working tree, untracked files included, matches HEAD, the last tree that passed, or the
# tree as the turn started (recorded by record-turn-start.sh), so a turn that changed nothing costs nothing, even
# with uncommitted work from before it. It never runs the check twice on one tree: a tree that just failed ends the
# turn with a warning to the user. It blocks at most $max_attempts times in a row, so a failure Claude can't fix (a
# stopped database, say) ends with a warning to the user instead of a loop.

# shellcheck source=SCRIPTDIR/common.sh
. "$(dirname "$0")/common.sh"
require_tools "the check before stopping"

max_attempts=3

input=$(cat)
cwd=$(printf '%s' "$input" | jq --raw-output '.cwd // empty')
session=$(printf '%s' "$input" | jq --raw-output '.session_id // "none"')
continuing=$(printf '%s' "$input" | jq --raw-output '.stop_hook_active // false')

root=$(project_root "${cwd:-$PWD}")

if [ "$continuing" != true ]; then
    uncommitted=$(uncommitted_projects "$session")
    if [ -n "$uncommitted" ]; then
        # The check below then runs with stop_hook_active set, so its attempts are reset here.
        [ -z "$root" ] || echo 0 >"$(state_file "$root" "" attempts)"
        reason=$(printf 'This turn left uncommitted changes in:\n%s\nCommit what you changed, as one or more coherent commits. If it is unfinished, blocked or waiting on the user, or the user or a skill said not to commit it, leave it and say so. Never commit changes you did not make.' "$uncommitted")
        jq --null-input --arg r "$reason" '{decision: "block", reason: $r}'
        exit 0
    fi
fi

[ -n "$root" ] || exit 0
git -C "$root" rev-parse --git-dir >/dev/null 2>&1 || exit 0
is_paused "$root" && exit 0
was_changed "$root" "$session" || exit 0
runs_checks_on_commit "$root" && exit 0

passed_file=$(state_file "$root" "" passed)
failed_file=$(state_file "$root" "" failed)
attempts_file=$(state_file "$root" "" attempts)
start_file=$(state_file "$root" "$session" start)

tree=$(working_tree "$root")
if [ "$tree" = "$(head_tree "$root")" ] || [ "$tree" = "$(cat "$passed_file" 2>/dev/null)" ] ||
    [ "$tree" = "$(cat "$start_file" 2>/dev/null)" ]; then
    exit 0
fi
if [ "$tree" = "$(cat "$failed_file" 2>/dev/null)" ]; then
    jq --null-input --arg m 'static-checks: check still fails; nothing has changed since it last ran.' \
        '{systemMessage: $m}'
    exit 0
fi

kind=$(task_kind "$root" check)
[ -n "$kind" ] || exit 0

[ "$continuing" = true ] || echo 0 >"$attempts_file"
attempts=$(cat "$attempts_file" 2>/dev/null || echo 0)

if output=$(run_task "$root" "$kind" check); then
    # Taken again, since a check may itself write files, such as a lockfile or generated code.
    working_tree "$root" >"$passed_file"
    echo 0 >"$attempts_file"
    exit 0
fi
working_tree "$root" >"$failed_file"

if [ "$attempts" -ge "$max_attempts" ]; then
    jq --null-input --arg m "static-checks: check still fails after $max_attempts attempts to fix it." '{systemMessage: $m}'
    exit 0
fi
echo $((attempts + 1)) >"$attempts_file"

reason=$(printf 'check failed. Fix what it reports, then finish:\n%s' "$(printf '%s\n' "$output" | tail --lines 80)")
jq --null-input --arg r "$reason" '{decision: "block", reason: $r}'
