#!/bin/bash
# Shared by the hooks: finding the project and the tasks it defines.

# project_root dir: the nearest directory at or above dir holding a devbox.json, or nothing.
project_root() {
    dir=$1
    while [ -n "$dir" ] && [ "$dir" != / ]; do
        if [ -f "$dir/devbox.json" ]; then
            printf '%s\n' "$dir"
            return
        fi
        dir=$(dirname "$dir")
    done
}

# taskfile root: root's own Taskfile, or nothing. Left to itself, Task would also take one from a parent directory,
# which belongs to some other project.
taskfile() {
    for name in Taskfile.yml taskfile.yml Taskfile.yaml taskfile.yaml Taskfile.dist.yml taskfile.dist.yml \
        Taskfile.dist.yaml taskfile.dist.yaml; do
        if [ -f "$1/$name" ]; then
            printf '%s\n' "$1/$name"
            return
        fi
    done
}

# task_kind root name: how root defines the task: "task" in its Taskfile, "script" as a devbox script, or nothing.
# Devbox scripts are read only until every project has moved to a Taskfile. devbox.json may hold comments, which jq
# can't read, so a file jq rejects counts as having no scripts.
task_kind() {
    file=$(taskfile "$1")
    if [ -n "$file" ]; then
        if (cd "$1" && devbox run -- task --taskfile "$file" --list-all --json 2>/dev/null) |
            jq --exit-status --arg t "$2" 'any(.tasks[]; .name == $t)' >/dev/null 2>&1; then
            echo task
        fi
    elif jq --exit-status --arg s "$2" '.shell.scripts[$s] != null' "$1/devbox.json" >/dev/null 2>&1; then
        echo script
    fi
}

# runs_checks_on_commit root: whether root's Taskfile has a `pre-commit` task. Such a project runs its checks from a
# git pre-commit hook instead, so no hook here runs any; the Stop hook asks Claude to commit what it changed.
runs_checks_on_commit() {
    [ "$(task_kind "$1" pre-commit)" = task ]
}

# run_task root kind name args...: runs a task, of the kind task_kind found, from the project root through devbox,
# dropping devbox's own "Info:" lines and the error line it adds when the task fails.
run_task() {
    root=$1
    kind=$2
    name=$3
    shift 3
    case $kind in
        task) (cd "$root" && devbox run -- task --taskfile "$(taskfile "$root")" --silent "$name" -- "$@" 2>&1) ;;
        script) (cd "$root" && devbox run "$name" "$@" 2>&1) ;;
    esac | grep --invert-match --regexp '^Info: ' --regexp '^Error: error running script .* in Devbox: '
    return "${PIPESTATUS[0]}"
}

require_tools() {
    for tool in jq devbox git; do
        if ! command -v "$tool" >/dev/null; then
            echo "static-checks: $tool not found, so $1 is not running" >&2
            exit 1
        fi
    done
}

# state_file root session suffix: where the hooks keep what they know about root between runs. A suffix that belongs
# to one turn takes the session too, so two sessions in one checkout don't read each other's.
state_file() {
    dir=$(state_dir)
    key=$(printf '%s' "$1" | cksum | cut -d' ' -f1)
    if [ -n "$2" ]; then
        printf '%s/%s.%s.%s\n' "$dir" "$key" "$2" "$3"
    else
        printf '%s/%s.%s\n' "$dir" "$key" "$3"
    fi
}

# state_dir: the directory the hooks keep their state in, made if missing.
state_dir() {
    dir=${STATIC_CHECKS_STATE_DIR:-${TMPDIR:-/tmp}/static-checks}
    mkdir -p "$dir"
    printf '%s\n' "$dir"
}

# mark_changed root session agent: records that this session changed files in root during the current turn, so the Stop
# hook looks at it. Another session's changes in a shared checkout never set it. agent is the subagent's id, or empty
# for the main agent: the two are marked apart, because a subagent may still be at work when the main agent stops, and
# its unfinished changes aren't the main agent's to commit.
mark_changed() {
    suffix=changed
    [ -z "$3" ] || suffix=changed-by-subagent
    printf '%s\n' "$1" >"$(state_file "$1" "$2" "$suffix")"
}

# was_changed root session: whether the session, its subagents included, changed files in root during this turn.
was_changed() {
    [ -e "$(state_file "$1" "$2" changed)" ] || [ -e "$(state_file "$1" "$2" changed-by-subagent)" ]
}

# clear_changed session: forgets what the session changed, in every project, as a new turn starts.
clear_changed() {
    rm -f "$(state_dir)"/*."$1".changed "$(state_dir)"/*."$1".changed-by-subagent
}

# is_paused root: whether the Stop hook is paused in this checkout. Kept in the git dir, so it is never committed.
is_paused() {
    [ -e "$(git -C "$1" rev-parse --absolute-git-dir)/static-checks-stop-paused" ]
}

# head_tree root: the tree of root's HEAD, or nothing before the first commit.
head_tree() {
    git -C "$1" rev-parse --quiet --verify 'HEAD^{tree}' 2>/dev/null
}

# uncommitted_projects session: the projects with a `pre-commit` task that the session's main agent changed during this
# turn and that hold uncommitted changes, one per line. A tree back as it was when the turn started doesn't count.
uncommitted_projects() {
    for mark in "$(state_dir)"/*."$1".changed; do
        [ -f "$mark" ] || continue
        changed_root=$(cat "$mark")
        git -C "$changed_root" rev-parse --git-dir >/dev/null 2>&1 || continue
        is_paused "$changed_root" && continue
        changed_tree=$(working_tree "$changed_root")
        [ "$changed_tree" = "$(head_tree "$changed_root")" ] && continue
        [ "$changed_tree" = "$(cat "$(state_file "$changed_root" "$1" start)" 2>/dev/null)" ] && continue
        runs_checks_on_commit "$changed_root" && printf '%s\n' "$changed_root"
    done
}

# working_tree root: root's working tree, untracked files included, as a tree object, staged through a scratch index
# so the real one is untouched.
working_tree() {
    index=$(mktemp)
    cp "$(git -C "$1" rev-parse --absolute-git-dir)/index" "$index" 2>/dev/null
    GIT_INDEX_FILE=$index git -C "$1" add --all >/dev/null 2>&1
    GIT_INDEX_FILE=$index git -C "$1" write-tree
    rm -f "$index"
}
