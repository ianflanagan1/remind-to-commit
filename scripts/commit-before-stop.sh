#!/bin/bash
# Stop hook: sends Claude back to commit what it changed this turn in each project with a `pre-commit` task, which runs
# its checks from a git hook when Claude commits, so work left uncommitted is unchecked.
#
# It covers every such project the main agent changed this turn, not only the one the session is in, since it may be
# working in an agent worktree or another repository. A project counts only when this session changed files in it,
# through Edit, Write, MultiEdit or NotebookEdit (marked by mark-edited-file.sh) or through a Bash command that changed
# the working tree (marked by mark-bash-changes.sh), and only when its working tree, untracked files included, differs
# both from HEAD and from the tree as the turn started (recorded by record-turn-start.sh). So another session's
# half-finished work in a shared checkout, and uncommitted work from before the turn, never send Claude back.
#
# It happens once a turn: Claude may have a reason not to commit, such as a question for the user, and no hook can
# judge that.

# shellcheck source=SCRIPTDIR/common.sh
. "$(dirname "$0")/common.sh"
require_tools "the reminder to commit"

input=$(cat)
session=$(printf '%s' "$input" | jq --raw-output '.session_id // "none"')
continuing=$(printf '%s' "$input" | jq --raw-output '.stop_hook_active // false')

[ "$continuing" != true ] || exit 0

uncommitted=$(uncommitted_projects "$session")
[ -n "$uncommitted" ] || exit 0

reason=$(printf 'This turn left uncommitted changes in:\n%s\nCommit what you changed, as one or more coherent commits. If it is unfinished, blocked or waiting on the user, or the user or a skill said not to commit it, leave it and say so. Never commit changes you did not make.' "$uncommitted")
jq --null-input --arg r "$reason" '{decision: "block", reason: $r}'
