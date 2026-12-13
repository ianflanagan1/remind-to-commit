#!/bin/sh
# Behaviour of the hooks, against throwaway projects using real devbox, Task and git. Run with `devbox run -- task test:all`.

root=$(cd "$(dirname "$0")/.." && pwd)
edit_hook=$root/scripts/mark-edited-file.sh
stop_hook=$root/scripts/commit-before-stop.sh
prompt_hook=$root/scripts/record-turn-start.sh
before_bash_hook=$root/scripts/snapshot-before-bash.sh
after_bash_hook=$root/scripts/mark-bash-changes.sh

setUp() {
    work=$(mktemp --directory)
    export REMIND_TO_COMMIT_STATE_DIR="$work/state"
    project=$work/project
    mkdir -p "$project/src"
    log=$work/log
}

tearDown() {
    rm -rf "$work"
}

# tasks name command...: a Taskfile in the project with these tasks, and a devbox that pins go-task.
tasks() {
    cp "$root/tests/fixtures/taskfile-project/devbox.json" "$root/tests/fixtures/taskfile-project/devbox.lock" "$project"
    {
        printf "version: '3'\ntasks:\n"
        while [ $# -gt 0 ]; do
            printf '  %s:\n    cmds:\n      - |\n        %s\n' "$1" "$2"
            shift 2
        done
    } >"$project/Taskfile.yml"
}

# committed: makes the project a git repo with everything committed, devbox's lockfile included, as in a real project.
committed() {
    echo .devbox/ >"$project/.gitignore"
    (cd "$project" && devbox install >/dev/null 2>&1)
    git -C "$project" init --quiet
    git -C "$project" add --all
    git -C "$project" -c user.name=t -c user.email=t@t commit --quiet --message init
}

# edit file [session]: Claude has edited file, in session s1 unless another is given.
edit() {
    jq --null-input --arg f "$1" --arg s "${2:-s1}" \
        '{hook_event_name:"PostToolUse",session_id:$s,tool_name:"Edit",tool_input:{file_path:$f}}' | bash "$edit_hook"
}

# bash_call command [event]: session s1 runs command in the project through its Bash tool, with the hooks around it.
# event is the hook that follows it: PostToolUse, or PostToolUseFailure for a command that failed.
bash_call() {
    jq --null-input --arg d "$project" --arg c "$1" \
        '{hook_event_name:"PreToolUse",session_id:"s1",tool_use_id:"t1",cwd:$d,tool_name:"Bash",tool_input:{command:$c}}' |
        bash "$before_bash_hook"
    (cd "$project" && sh -c "$1")
    jq --null-input --arg d "$project" --arg e "${2:-PostToolUse}" \
        '{hook_event_name:$e,session_id:"s1",tool_use_id:"t1",cwd:$d,tool_name:"Bash"}' | bash "$after_bash_hook"
}

stop() {
    jq --null-input --arg d "$project" --argjson a "${1:-false}" \
        '{hook_event_name:"Stop",session_id:"s1",cwd:$d,stop_hook_active:$a}' | bash "$stop_hook"
}

# prompt: the user sends a prompt, starting a turn.
prompt() {
    jq --null-input --arg d "$project" '{hook_event_name:"UserPromptSubmit",session_id:"s1",cwd:$d}' | bash "$prompt_hook"
}

# commit_all: commits everything in the repository given, the project by default, as Claude does once its work passes.
commit_all() {
    git -C "${1:-$project}" add --all
    git -C "${1:-$project}" -c user.name=t -c user.email=t@t commit --quiet --message work
}

# other_project: makes a second project with a `pre-commit` task, beside the one the session is in, and prints its path.
other_project() {
    first=$project
    project=$work/other
    mkdir -p "$project/src"
    tasks pre-commit true
    committed
    printf '%s\n' "$project"
    project=$first
}

# sent_back: whether the Stop hook, run now, sends Claude back to commit.
sent_back() {
    [ "$(stop | jq --raw-output .decision)" = block ]
}

test_claude_is_sent_back_to_commit_what_it_changed() {
    tasks pre-commit true
    committed
    prompt
    bash_call 'echo change >src/new.ts'
    out=$(stop)
    assertEquals block "$(printf '%s' "$out" | jq --raw-output .decision)"
    assertContains "$(printf '%s' "$out" | jq --raw-output .reason)" "$project"
}

test_an_edit_sends_claude_back_to_commit() {
    tasks pre-commit true
    committed
    prompt
    echo change >"$project/src/new.ts"
    edit "$project/src/new.ts"
    assertTrue 'not sent back after an edit' sent_back
}

test_claude_may_finish_once_its_changes_are_committed() {
    tasks pre-commit true
    committed
    prompt
    bash_call 'echo change >src/new.ts'
    commit_all
    assertEquals '' "$(stop)"
}

test_claude_is_sent_back_to_commit_only_once_a_turn() {
    tasks pre-commit true
    committed
    prompt
    bash_call 'echo change >src/new.ts'
    stop >/dev/null
    assertEquals '' "$(stop true)"
}

test_uncommitted_work_from_before_the_turn_does_not_send_claude_back() {
    tasks pre-commit true
    committed
    echo work in progress >"$project/src/new.ts"
    prompt
    bash_call true
    assertEquals '' "$(stop)"
}

test_a_turn_that_changed_files_beside_uncommitted_work_from_before_it_sends_claude_back() {
    tasks pre-commit true
    committed
    echo work in progress >"$project/src/new.ts"
    prompt
    bash_call 'echo change >src/other.ts'
    assertTrue 'not sent back over its own change' sent_back
}

test_uncommitted_work_claude_left_in_an_earlier_turn_does_not_send_it_back_again() {
    tasks pre-commit true
    committed
    prompt
    bash_call 'echo change >src/new.ts'
    stop >/dev/null
    stop true >/dev/null
    prompt
    assertEquals '' "$(stop)"
}

test_a_turn_started_in_another_session_does_not_hide_this_ones_changes() {
    tasks pre-commit true
    committed
    bash_call 'echo change >src/new.ts'
    jq --null-input --arg d "$project" '{session_id:"s2",cwd:$d}' | bash "$prompt_hook"
    assertTrue 'a turn in another session hid this one' sent_back
}

test_changes_made_by_another_session_do_not_send_claude_back() {
    tasks pre-commit true
    committed
    prompt
    echo change >"$project/src/new.ts"
    edit "$project/src/new.ts" s2
    assertEquals '' "$(stop)"
}

test_a_bash_command_that_changes_nothing_does_not_send_claude_back() {
    tasks pre-commit true
    committed
    prompt
    bash_call 'cat Taskfile.yml >/dev/null'
    echo change >"$project/src/new.ts"
    assertEquals '' "$(stop)"
}

test_a_bash_command_that_failed_after_changing_files_sends_claude_back() {
    tasks pre-commit true
    committed
    prompt
    bash_call 'echo change >src/new.ts; exit 1' PostToolUseFailure
    assertTrue 'not sent back after a failed command' sent_back
}

test_a_bash_command_run_in_the_background_sends_claude_back() {
    tasks pre-commit true
    committed
    prompt
    jq --null-input --arg d "$project" \
        '{session_id:"s1",tool_use_id:"t1",cwd:$d,tool_name:"Bash",tool_input:{command:"x",run_in_background:true}}' |
        bash "$before_bash_hook"
    echo change >"$project/src/new.ts"
    assertTrue 'not sent back after a background command' sent_back
}

test_marking_changes_leaves_the_real_index_untouched() {
    tasks pre-commit true
    committed
    prompt
    bash_call 'echo change >src/new.ts'
    stop >/dev/null
    assertEquals '?? src/new.ts' "$(git -C "$project" status --porcelain --untracked-files=all)"
}

test_uncommitted_edits_in_another_project_send_claude_back_with_that_project_named() {
    tasks pre-commit true
    committed
    other=$(other_project)
    prompt
    echo change >"$other/src/new.ts"
    edit "$other/src/new.ts"
    out=$(stop)
    assertEquals block "$(printf '%s' "$out" | jq --raw-output .decision)"
    assertContains "$(printf '%s' "$out" | jq --raw-output .reason)" "$other"
}

test_uncommitted_edits_by_a_subagent_do_not_send_the_main_agent_back() {
    tasks pre-commit true
    committed
    prompt
    echo change >"$project/src/new.ts"
    jq --null-input --arg f "$project/src/new.ts" \
        '{session_id:"s1",agent_id:"a1",tool_name:"Edit",tool_input:{file_path:$f}}' | bash "$edit_hook"
    assertEquals '' "$(stop)"
}

test_a_paused_project_does_not_send_claude_back_to_commit() {
    tasks pre-commit true
    committed
    touch "$project/.git/remind-to-commit-paused"
    prompt
    bash_call 'echo change >src/new.ts'
    assertEquals '' "$(stop)"
}

test_a_project_without_a_pre_commit_task_does_not_send_claude_back_to_commit() {
    tasks check "echo ran >> $log; exit 1"
    committed
    prompt
    bash_call 'echo change >src/new.ts'
    assertEquals '' "$(stop)"
    assertFalse 'a task ran in a project without a pre-commit task' "[ -f '$log' ]"
}

test_a_project_without_a_taskfile_does_not_use_a_parent_directorys() {
    printf "version: '3'\ntasks:\n  pre-commit:\n    cmds:\n      - 'true'\n" >"$work/Taskfile.yml"
    cp "$root/tests/fixtures/taskfile-project/devbox.json" "$root/tests/fixtures/taskfile-project/devbox.lock" "$project"
    committed
    prompt
    bash_call 'echo change >src/new.ts'
    assertEquals '' "$(stop)"
}

test_an_edit_outside_any_devbox_project_is_left_alone() {
    echo x >"$work/loose.ts"
    edit "$work/loose.ts"
    assertEquals 0 $?
}

# shellcheck disable=SC1090
. "${SHUNIT2:-$(command -v shunit2)}"
