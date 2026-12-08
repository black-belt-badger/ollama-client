# Repository disk layout

If the repository uses the sibling-directory layout below, choose a project parent directory for the primary checkout and its task directories. Consult the actual Git worktree registrations before cleanup.

| Location | Purpose |
| --- | --- |
| `<project-parent>/<repository>/` | Git checkout containing the source and Git metadata. |
| `<project-parent>/worktrees/<name>/` | Linked Git checkouts for parallel or isolated work. |
| `<project-parent>/workspaces/<name>/` | Local task files, generated output, and other working data. |

Use the primary checkout to inspect branches and worktree registrations.

## Cleanup goal

The [cleanup skill](../skills/clean-stale-work/SKILL.md) uses this layout to find the repository's branches, worktrees, workspaces, and generated data. Use Git to check which branches and worktrees are still in use and whether they contain work worth keeping. Check workspace contents before removal. A known location helps find cleanup candidates. Age alone is insufficient grounds for deleting them.
