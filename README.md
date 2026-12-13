# static-checks

A Claude Code plugin that runs a project's own static checks while Claude works, so a problem comes back to Claude one edit after it's made rather than in review, and a rule enforced by a tool doesn't also need spelling out in Claude's instructions.

It runs only what the project defines, as [Task](https://taskfile.dev) tasks in the `Taskfile.yml` beside its `devbox.json`, run through [devbox](https://www.jetify.com/devbox), so it works for any language:

| Hook | When | What |
|---|---|---|
| `PostToolUse` | after each Edit, Write, MultiEdit or NotebookEdit | Marks the project as changed by this session, then runs `devbox run -- task lint-file -- <file>` in the project holding the file. On failure, Claude is shown the output (exit 2) and fixes it before going on. |
| `PreToolUse` | before each Bash command | Records the working tree, or for a command run in the background, marks the project as changed at once. |
| `PostToolUse`, `PostToolUseFailure` | after each Bash command, whether it succeeded or failed | Marks the project as changed by this session when the working tree differs from before the command. |
| `Stop` | when Claude is about to finish a turn | Runs `devbox run -- task check` if this session changed the project during the turn. On failure, Claude is sent back with the last 80 lines of output. In a project with a `pre-commit` task, it sends Claude back to commit instead: see [Committing](#committing). |
| `UserPromptSubmit` | when a turn starts | Clears the session's changed marks and records the working tree, so the `Stop` hook can tell what the turn changed from what was uncommitted before it. |

A project without a `lint-file` or `check` task is left alone by that hook. A project whose Taskfile has a `pre-commit` task has neither run: it runs its checks from a git pre-commit hook instead, so checking it here too would run them twice. This lets projects move to a pre-commit hook one at a time. Until every project has moved to a Taskfile, a project without one still has its `lint-file` and `check` devbox scripts run instead.

## The tasks a project defines

- `lint-file`: formats, fixes and lints the files given after `--`, exiting non-zero on what it couldn't fix. Task passes them as `CLI_ARGS_LIST`; quote each one, since a path can hold spaces. Keep it fast, since it runs on every edit. For TypeScript:

  ```yaml
  lint-file:
    vars:
      FILES: '{{range .CLI_ARGS_LIST}}{{shellQuote .}} {{end}}'
    cmds:
      - pnpm exec prettier --write --ignore-unknown --log-level warn {{.FILES}}
      - pnpm exec eslint --fix --max-warnings 0 --no-warn-ignored {{.FILES}}
  ```

- `check`: everything: formatting, type checks, linters, tests. The same task CI runs.

## Committing

In a project with a `pre-commit` task, checks run only when Claude commits, so work left uncommitted is unchecked. When Claude is about to finish a turn in which it changed such a project and left changes uncommitted, the `Stop` hook sends it back to commit them, naming each project.

- It covers every such project Claude changed during the turn, not only the one the session is in, so work in an agent worktree or another repository counts. Outside the session's own project it sees only changes made with an edit tool, not those a Bash command made.
- It sends Claude back once a turn. Claude may have a reason not to commit, such as a question for you or work that is blocked, and then says so and finishes.
- It ignores uncommitted work from before the turn, if the turn changed nothing in that project, and changes made by a subagent, which may still be running.
- It can't tell whether a commit is a coherent piece of work. Claude's instructions ask for that.

## Not checking twice

The `Stop` hook checks only a turn in which this session changed files in the project, through an edit tool or a Bash command. In a checkout that several sessions share, a turn that only reads isn't checked, and isn't sent back over another session's half-finished work. Another session's edit made while one of this session's Bash commands runs counts as this session's, so it errs towards checking. A change made by a background command after the turn ends is never checked. Neither is one made by a tool other than Edit, Write, MultiEdit, NotebookEdit or Bash.

Even then, it skips the check when the working tree, untracked files included, matches `HEAD`, the last tree that passed, or the tree as the turn started, so a turn that changed nothing costs nothing, even with your own uncommitted work in the checkout. It works this out with a scratch git index, leaving the real one alone; outside a git repo it doesn't run.

It never runs the check twice on one tree: when Claude is sent back and changes nothing, the turn ends with a warning to you rather than another run. It blocks at most three times in a row. A failure Claude can't fix, such as a stopped database, then ends the turn with a warning to you instead of a loop.

To pause the `Stop` hook in one checkout, for checks and commits alike, such as while a known failure waits on other work, create `static-checks-stop-paused` in its git dir: `touch "$(git rev-parse --absolute-git-dir)/static-checks-stop-paused"`. Delete the file to resume. It is never committed, and the `PostToolUse` hook keeps running.

## Install

Point hooks in `~/.claude/settings.json` at the scripts in a clone, as the hooks table above lists them: `bash "$HOME/projects/claude/static-checks/scripts/lint-edited-file.sh"` for `PostToolUse` (matcher `Edit|Write|MultiEdit|NotebookEdit`, timeout 120), `snapshot-before-bash.sh` for `PreToolUse` (matcher `Bash`), `mark-bash-changes.sh` for both `PostToolUse` and `PostToolUseFailure` (matcher `Bash`), `check-before-stop.sh` for `Stop` (timeout 900) and `record-turn-start.sh` for `UserPromptSubmit`. Changes to the scripts then apply at once.

Or install it as a plugin:

```
/plugin marketplace add ~/projects/claude/static-checks
/plugin install static-checks@static-checks
```

Claude Code runs a cached copy, so after changing a hook bump `version` in `.claude-plugin/plugin.json`, then run `/plugin marketplace update static-checks` and `/plugin update static-checks@static-checks`.

It needs `jq`, `git` and `devbox` on `PATH`. Without them the hooks report an error rather than silently not checking.

## Development

```sh
devbox run -- task setup   # once after cloning: turn on the git pre-commit hook
devbox run -- task check   # ShellCheck, then the shunit2 tests against throwaway projects, failing on any problem
```

Before each commit the git hook runs `task pre-commit`, which runs only ShellCheck: the tests build throwaway projects with devbox, Task and git and take about a minute, so only `task check` (and `task test`) runs them. Stage everything first (`git add -A`): the git hook refuses a commit that leaves changes unstaged or files untracked. The hooks run from this checkout in every Claude Code session, so run `task check` before committing any change to `hooks/` or `scripts/`.

To run parallel Claude Code sessions, each in its own worktree, start each with `task agent:start` from the repository root. That needs the agent-worktrees repository checked out at `~/projects/agent-worktrees`; the other tasks work without it.
