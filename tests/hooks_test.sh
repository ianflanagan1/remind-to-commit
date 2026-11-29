#!/bin/sh
# Behaviour of the hooks, against throwaway projects using real devbox, Task and git. Run with `devbox run -- task test`.

root=$(cd "$(dirname "$0")/.." && pwd)
lint_hook=$root/scripts/lint-edited-file.sh
stop_hook=$root/scripts/check-before-stop.sh
start_hook=$root/scripts/baseline-reminder.sh
prompt_hook=$root/scripts/record-turn-start.sh
before_bash_hook=$root/scripts/snapshot-before-bash.sh
after_bash_hook=$root/scripts/mark-bash-changes.sh

setUp() {
    work=$(mktemp --directory)
    export STATIC_CHECKS_STATE_DIR="$work/state"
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

# devbox_scripts json: a devbox.json in the project with these scripts, as projects had before Taskfiles.
devbox_scripts() {
    printf '{"packages":[],"shell":{"scripts":%s}}\n' "$1" >"$project/devbox.json"
}

# The files lint-file is given, one per line.
lint_file_logging_its_files='printf '"'"'%s\n'"'"' {{range .CLI_ARGS_LIST}}{{shellQuote .}} {{end}} >> '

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
        '{hook_event_name:"PostToolUse",session_id:$s,tool_name:"Edit",tool_input:{file_path:$f}}' | bash "$lint_hook"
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

start() {
    jq --null-input --arg d "$project" '{hook_event_name:"SessionStart",cwd:$d}' | bash "$start_hook"
}

# --- lint on edit

test_an_edited_file_is_passed_to_the_projects_lint_file_task() {
    tasks lint-file "$lint_file_logging_its_files$log"
    echo x >"$project/src/a.ts"
    edit "$project/src/a.ts" 2>/dev/null
    assertEquals 0 $?
    assertEquals "$project/src/a.ts" "$(cat "$log")"
}

test_an_edited_file_whose_path_has_spaces_is_passed_as_one_argument() {
    tasks lint-file "$lint_file_logging_its_files$log"
    mkdir "$project/src/my dir"
    echo x >"$project/src/my dir/a b.ts"
    edit "$project/src/my dir/a b.ts" 2>/dev/null
    assertEquals "$project/src/my dir/a b.ts" "$(cat "$log")"
}

test_an_edited_file_is_passed_to_a_projects_lint_file_devbox_script() {
    devbox_scripts "{\"lint-file\":\"echo \\\"\$@\\\" >> $log\"}"
    echo x >"$project/src/a.ts"
    edit "$project/src/a.ts" 2>/dev/null
    assertEquals 0 $?
    assertEquals "$project/src/a.ts" "$(cat "$log")"
}

test_lint_problems_are_shown_to_claude_with_the_file_named() {
    tasks lint-file 'echo "1:1 error Use a union"; exit 1'
    echo x >"$project/src/a.ts"
    reason=$(edit "$project/src/a.ts" 2>&1 >/dev/null)
    assertEquals 2 "$(edit "$project/src/a.ts" >/dev/null 2>&1; echo $?)"
    assertContains "$reason" "problems in $project/src/a.ts"
    assertContains "$reason" '1:1 error Use a union'
    assertNotContains "$reason" 'Info: '
    assertNotContains "$reason" 'in Devbox'
}

test_a_project_without_a_lint_file_task_is_left_alone() {
    tasks check 'exit 1'
    echo x >"$project/src/a.ts"
    edit "$project/src/a.ts" 2>/dev/null
    assertEquals 0 $?
}

test_a_project_without_a_taskfile_does_not_run_a_parent_directorys() {
    printf "version: '3'\ntasks:\n  lint-file:\n    cmds:\n      - exit 1\n" >"$work/Taskfile.yml"
    devbox_scripts '{}'
    echo x >"$project/src/a.ts"
    edit "$project/src/a.ts" 2>/dev/null
    assertEquals 0 $?
}

test_a_file_outside_any_devbox_project_is_left_alone() {
    echo x >"$work/loose.ts"
    edit "$work/loose.ts" 2>/dev/null
    assertEquals 0 $?
}

# --- check before stopping

test_a_failing_check_sends_claude_back_with_its_output() {
    tasks check 'echo "3 tests failed"; exit 1'
    committed
    bash_call 'echo change >src/new.ts'
    out=$(stop)
    assertEquals block "$(printf '%s' "$out" | jq --raw-output .decision)"
    assertContains "$(printf '%s' "$out" | jq --raw-output .reason)" '3 tests failed'
}

test_a_passing_check_lets_claude_finish() {
    tasks check true
    committed
    bash_call 'echo change >src/new.ts'
    assertEquals '' "$(stop)"
}

test_a_failing_check_devbox_script_sends_claude_back_with_its_output() {
    devbox_scripts '{"check":"echo \"3 tests failed\"; exit 1"}'
    committed
    bash_call 'echo change >src/new.ts'
    assertContains "$(stop | jq --raw-output .reason)" '3 tests failed'
}

test_an_unchanged_working_tree_is_not_checked() {
    tasks check "echo ran >> $log"
    committed
    stop >/dev/null
    assertFalse 'check ran on a clean tree' "[ -f '$log' ]"
}

test_a_tree_that_already_passed_is_not_checked_again() {
    tasks check "echo ran >> $log"
    committed
    bash_call 'echo change >src/new.ts'
    stop >/dev/null
    stop >/dev/null
    assertEquals 1 "$(wc -l <"$log" | tr -d ' ')"
    echo more >>"$project/src/new.ts"
    stop >/dev/null
    assertEquals 2 "$(wc -l <"$log" | tr -d ' ')"
}

test_checking_leaves_the_real_index_untouched() {
    tasks check true
    committed
    bash_call 'echo change >src/new.ts'
    stop >/dev/null
    assertEquals '?? src/new.ts' "$(git -C "$project" status --porcelain --untracked-files=all)"
}

test_a_check_claude_cannot_fix_stops_blocking_and_warns_the_user() {
    tasks check 'exit 1'
    committed
    bash_call 'echo change >src/new.ts'
    stop >/dev/null
    echo fix1 >>"$project/src/new.ts"
    stop true >/dev/null
    echo fix2 >>"$project/src/new.ts"
    stop true >/dev/null
    echo fix3 >>"$project/src/new.ts"
    out=$(stop true)
    assertEquals null "$(printf '%s' "$out" | jq --raw-output .decision)"
    assertContains "$(printf '%s' "$out" | jq --raw-output .systemMessage)" 'still fails after 3 attempts'
}

test_a_new_turn_resets_the_attempts() {
    tasks check 'exit 1'
    committed
    bash_call 'echo change >src/new.ts'
    stop >/dev/null
    echo fix1 >>"$project/src/new.ts"
    stop true >/dev/null
    echo fix2 >>"$project/src/new.ts"
    stop true >/dev/null
    echo fix3 >>"$project/src/new.ts"
    stop true >/dev/null
    echo fix4 >>"$project/src/new.ts"
    assertEquals block "$(stop | jq --raw-output .decision)"
}

test_a_turn_that_changed_nothing_is_not_checked_despite_uncommitted_work_from_before_it() {
    tasks check "echo ran >> $log; exit 1"
    committed
    echo work in progress >"$project/src/new.ts"
    prompt
    assertEquals '' "$(stop)"
    assertFalse 'check ran on a turn that changed nothing' "[ -f '$log' ]"
}

test_a_turn_that_changed_files_is_checked_with_the_uncommitted_work_from_before_it() {
    tasks check "echo ran >> $log; exit 1"
    committed
    echo work in progress >"$project/src/new.ts"
    prompt
    bash_call 'echo change >src/other.ts'
    assertEquals block "$(stop | jq --raw-output .decision)"
}

test_a_turn_started_in_another_session_does_not_hide_this_ones_changes() {
    tasks check "echo ran >> $log"
    committed
    bash_call 'echo change >src/new.ts'
    jq --null-input --arg d "$project" '{session_id:"s2",cwd:$d}' | bash "$prompt_hook"
    stop >/dev/null
    assertTrue 'check skipped by a turn started in another session' "[ -f '$log' ]"
}

test_a_tree_that_failed_is_not_checked_again_and_the_user_is_warned() {
    tasks check "echo ran >> $log; exit 1"
    committed
    bash_call 'echo change >src/new.ts'
    stop >/dev/null
    out=$(stop true)
    assertEquals 1 "$(wc -l <"$log" | tr -d ' ')"
    assertEquals null "$(printf '%s' "$out" | jq --raw-output .decision)"
    assertContains "$(printf '%s' "$out" | jq --raw-output .systemMessage)" 'nothing has changed since it last ran'
}

test_a_turn_whose_only_changes_came_from_another_session_is_not_checked() {
    tasks check "echo ran >> $log; exit 1"
    committed
    prompt
    echo change >"$project/src/new.ts"
    edit "$project/src/new.ts" s2
    assertEquals '' "$(stop)"
    assertFalse 'check ran on changes this session did not make' "[ -f '$log' ]"
}

test_an_edit_gets_the_turn_checked() {
    tasks check "echo ran >> $log; exit 1"
    committed
    prompt
    echo change >"$project/src/new.ts"
    edit "$project/src/new.ts"
    assertEquals block "$(stop | jq --raw-output .decision)"
}

test_a_bash_command_that_changes_nothing_does_not_get_the_turn_checked() {
    tasks check "echo ran >> $log; exit 1"
    committed
    prompt
    bash_call 'cat src/../Taskfile.yml >/dev/null'
    echo change >"$project/src/new.ts"
    assertEquals '' "$(stop)"
    assertFalse 'check ran after a command that changed nothing' "[ -f '$log' ]"
}

test_a_bash_command_that_failed_after_changing_files_gets_the_turn_checked() {
    tasks check "echo ran >> $log; exit 1"
    committed
    prompt
    bash_call 'echo change >src/new.ts; exit 1' PostToolUseFailure
    assertEquals block "$(stop | jq --raw-output .decision)"
}

test_a_bash_command_run_in_the_background_gets_the_turn_checked() {
    tasks check "echo ran >> $log; exit 1"
    committed
    prompt
    jq --null-input --arg d "$project" \
        '{session_id:"s1",tool_use_id:"t1",cwd:$d,tool_name:"Bash",tool_input:{command:"x",run_in_background:true}}' |
        bash "$before_bash_hook"
    echo change >"$project/src/new.ts"
    assertEquals block "$(stop | jq --raw-output .decision)"
}

test_changes_from_an_earlier_turn_do_not_get_a_later_one_checked() {
    tasks check "echo ran >> $log"
    committed
    prompt
    bash_call 'echo change >src/new.ts'
    stop >/dev/null
    prompt
    echo more >>"$project/src/new.ts"
    stop >/dev/null
    assertEquals 1 "$(wc -l <"$log" | tr -d ' ')"
}

test_a_project_paused_by_its_git_dir_marker_is_not_checked() {
    tasks check "echo ran >> $log; exit 1"
    committed
    touch "$project/.git/static-checks-stop-paused"
    bash_call 'echo change >src/new.ts'
    assertEquals '' "$(stop)"
    assertFalse 'check ran on a paused project' "[ -f '$log' ]"
}

test_a_project_without_a_check_task_is_left_alone() {
    tasks lint-file true
    committed
    bash_call 'echo change >src/new.ts'
    assertEquals '' "$(stop)"
}

# --- reminder at session start

test_a_typescript_project_without_the_baseline_is_pointed_at_it() {
    echo '{"name":"x","devDependencies":{"eslint":"^10"}}' >"$project/package.json"
    echo '{}' >"$project/tsconfig.json"
    out=$(start)
    assertContains "$out" '@ianflanagan1/ts-ianf-strict-baseline'
    # shellcheck disable=SC2016 # the backticks are literal
    assertContains "$out" 'no `lint-file` task'
    assertContains "$out" 'do not add them unasked'
}

test_a_typescript_project_on_the_baseline_gets_no_reminder() {
    echo '{"name":"x","devDependencies":{"@ianflanagan1/ts-ianf-strict-baseline":"^0.1.0"}}' >"$project/package.json"
    echo '{}' >"$project/tsconfig.json"
    assertEquals '' "$(start)"
}

test_the_baseline_package_itself_gets_no_reminder() {
    echo '{"name":"@ianflanagan1/ts-ianf-strict-baseline"}' >"$project/package.json"
    echo '{}' >"$project/tsconfig.json"
    assertEquals '' "$(start)"
}

test_a_project_in_another_language_gets_no_reminder() {
    echo '{}' >"$project/composer.json"
    assertEquals '' "$(start)"
}

# shellcheck disable=SC1090
. "${SHUNIT2:-$(command -v shunit2)}"
