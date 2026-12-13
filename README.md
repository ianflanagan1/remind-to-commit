# remind-to-commit

A Claude Code plugin for projects that run their checks from a git pre-commit hook. Their checks run only when Claude commits, so work Claude leaves uncommitted is unchecked: when Claude is about to finish a turn in which it changed such a project and left changes uncommitted, the `Stop` hook sends it back to commit them, naming each project.

A project counts when the `Taskfile.yml` beside its `devbox.json` has a `pre-commit` task, run through [devbox](https://www.jetify.com/devbox) and [Task](https://taskfile.dev). A project without one is left alone.

| Hook | When | What |
|---|---|---|
| `PostToolUse` | after each Edit, Write, MultiEdit or NotebookEdit | Marks the project holding the file as changed by this session. |
| `PreToolUse` | before each Bash command | Records the working tree, or for a command run in the background, marks the project as changed at once. |
| `PostToolUse`, `PostToolUseFailure` | after each Bash command, whether it succeeded or failed | Marks the project as changed by this session when the working tree differs from before the command. |
| `Stop` | when Claude is about to finish a turn | Sends Claude back to commit, naming each project with a `pre-commit` task that this session changed during the turn and that holds uncommitted changes. |
| `UserPromptSubmit` | when a turn starts | Clears the session's changed marks and records the working tree, so the `Stop` hook can tell what the turn changed from what was uncommitted before it. |

## What sends Claude back

- It covers every such project Claude changed during the turn, not only the one the session is in, so work in an agent worktree or another repository counts. Outside the session's own project it sees only changes made with an edit tool, not those a Bash command made.
- It counts only a turn in which this session changed files in the project, through an edit tool or a Bash command. In a checkout that several sessions share, another session's half-finished work never sends Claude back. Another session's edit made while one of this session's Bash commands runs counts as this session's. A change made by a background command after the turn ends, or by a tool other than Edit, Write, MultiEdit, NotebookEdit or Bash, isn't seen.
- It ignores a project whose working tree, untracked files included, matches `HEAD` or the tree as the turn started, so uncommitted work from before the turn doesn't count if the turn changed nothing there. It works this out with a scratch git index, leaving the real one alone; outside a git repo it doesn't run.
- It ignores changes made by a subagent, which may still be running.
- It sends Claude back once a turn. Claude may have a reason not to commit, such as a question for you or work that is blocked, and then says so and finishes.
- It can't tell whether a commit is a coherent piece of work. Claude's instructions ask for that.

To pause the `Stop` hook in one checkout, such as while a known failure waits on other work, create `remind-to-commit-paused` in its git dir: `touch "$(git rev-parse --absolute-git-dir)/remind-to-commit-paused"`. Delete the file to resume. It is never committed.

## Install

Point hooks in `~/.claude/settings.json` at the scripts in a clone, as the hooks table above lists them: `bash "$HOME/projects/claude/remind-to-commit/scripts/mark-edited-file.sh"` for `PostToolUse` (matcher `Edit|Write|MultiEdit|NotebookEdit`), `snapshot-before-bash.sh` for `PreToolUse` (matcher `Bash`), `mark-bash-changes.sh` for both `PostToolUse` and `PostToolUseFailure` (matcher `Bash`), `commit-before-stop.sh` for `Stop` (timeout 120) and `record-turn-start.sh` for `UserPromptSubmit`. Changes to the scripts then apply at once.

Or install it as a plugin:

```
/plugin marketplace add ~/projects/claude/remind-to-commit
/plugin install remind-to-commit@remind-to-commit
```

Claude Code runs a cached copy, so after changing a hook bump `version` in `.claude-plugin/plugin.json`, then run `/plugin marketplace update remind-to-commit` and `/plugin update remind-to-commit@remind-to-commit`.

It needs `jq`, `git` and `devbox` on `PATH`. Without them the `Stop` hook reports an error rather than silently not reminding.

## Development

```sh
devbox run -- task setup   # once after cloning: turn on the git pre-commit hook
devbox run -- task check   # ShellCheck, then the shunit2 tests against throwaway projects, failing on any problem
```

Before each commit the git hook runs `task pre-commit`, which runs only ShellCheck: the tests build throwaway projects with devbox, Task and git and take about a minute, so only `task check` (and `task test`) runs them. Stage everything first (`git add -A`): the git hook refuses a commit that leaves changes unstaged or files untracked. The hooks run from this checkout in every Claude Code session, so run `task check` before committing any change to `hooks/` or `scripts/`.

To run parallel Claude Code sessions, each in its own worktree, start each with `task agent:start` from the repository root. That needs the agent-worktrees repository checked out at `~/projects/go/agent-worktrees`; the other tasks work without it.
