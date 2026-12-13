# static-checks

Claude Code hooks that run a project's own static checks while Claude works: `lint-file` on each edited file and `check` before Claude finishes, or, in a project with a `pre-commit` task, a reminder to commit. They are live in every session, installed as a plugin from this checkout, so a broken commit here reaches every session once the plugin is updated.

## Checks

The git pre-commit hook, `.githooks/pre-commit`, which `task setup` turns on, runs `task pre-commit`. That task refuses to run while the working tree has unstaged changes or untracked files, so commit with `git add -A && git commit -m "…"`. The hooks here leave alone a project with a `pre-commit` task, this one included.

The pre-commit hook runs only ShellCheck: the tests build throwaway projects with devbox, Task and git and take about a minute, so only `test:all` runs them. Because the hooks are live in every session, run `devbox run -- task check`, which runs the tests, before committing any change to `hooks/` or `scripts/`.

Run each as `devbox run -- task <name>`:

| Task | Runs |
|---|---|
| `fix`, `fix:check` | Nothing: the scripts are formatted by hand |
| `lint` | Nothing: the project has no rules of its own yet |
| `analyze` | ShellCheck on `scripts/*.sh` and `tests/*_test.sh` |
| `test:unit` | Nothing: every test is slow, so they all run in `test:all` |
| `test:all` (alias `test`) | The shunit2 tests against throwaway projects (about 60 seconds), or just the test files given after `--` |
| `pre-commit` | Refuses unless everything is staged, then `fix`, `lint`, `analyze`, `test:unit`, then `git add -A`; the hook and `task agent:land` run it |
| `check` | `fix:check`, `lint`, `analyze`, `test:all`; for CI, and before any change to `hooks/` or `scripts/` |

Parallel agent sessions each work in a slot of the agent worktree pool (`task agent:start`; see `~/projects/agent-worktrees/README.md`), configured by `.agent-worktrees.toml`. A slot is at `~/agent-worktrees/claude/static-checks/slot-NN`, so a path to anything outside the repository must not be relative.

@~/projects/agent-worktrees/AGENT.md
