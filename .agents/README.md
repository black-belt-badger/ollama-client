# Shared agent setup

[Agent setup index](../docs/agents.md) · [Codex](../.codex/README.md) · [Claude Code](../.claude/README.md) · [Gemini CLI](../.gemini/README.md) · [GitHub Copilot](../.github/copilot/README.md)

[AGENTS.md](../AGENTS.md) is the repository's instruction entry point.

[CLAUDE.md](../CLAUDE.md) is the entry point for Claude Code. [GEMINI.md](../GEMINI.md) serves the same role for Gemini CLI. Both import the shared instructions with `@AGENTS.md`.

| File | Purpose |
| --- | --- |
| [HARNESS.md](HARNESS.md) | Ticket delivery, verification evidence and documentation hierarchy. |
| [ai-collaborators.md](ai-collaborators.md) | Collaborator roles and usage accounting. |
| [Project memory](HARNESS.md) | How to maintain the [event history](past.md) and [current state](present.md). |
| [rules/disk-layout.md](rules/disk-layout.md) | Checkout, worktree, and workspace layout. |
| [rules/python-usage.md](rules/python-usage.md) | Repository guidance on Python usage. |
| [rules/code-style/README.md](rules/code-style/README.md) | Index of the [Haskell](rules/code-style/Haskell.md) and [Bash](rules/code-style/bash.md) conventions. |
| [commands/check-patch.sh](commands/check-patch.sh) | Checks staged and unstaged diffs for whitespace errors. Run `bash .agents/commands/check-patch.sh` from the repository root. |
| [hooks/check-patch.sh](hooks/check-patch.sh) | Runs the patch check and sends diagnostics to stderr. Register it in native hook settings and adapt exit and output handling to the selected event. |
| [agents/haskell-reviewer.md](agents/haskell-reviewer.md) | Portable Haskell review brief. Use it when delegating or adapt it into a native subagent definition. |
| [skills/clean-stale-work/SKILL.md](skills/clean-stale-work/SKILL.md) | Audits completed branches, worktrees, and workspaces. |
| [skills/decision-council/SKILL.md](skills/decision-council/SKILL.md) | Weighs a decision through independent advisors and a chair's recommendation. |
| [skills/codex-haskell-api-review/SKILL.md](skills/codex-haskell-api-review/SKILL.md) | Reviews Haskell public API compatibility. |
| [skills/optimize-stack-ci/SKILL.md](skills/optimize-stack-ci/SKILL.md) | Assesses Stack CI timings, build plans, and cache changes. |
| [skills/sync-project-state/SKILL.md](skills/sync-project-state/SKILL.md) | Previews and applies evidence-based updates to project documentation, issues, and board status. [Client verification](skills/sync-project-state/verification.md) |

Codex, Gemini CLI, and GitHub Copilot CLI discover shared skills here. Use the provider's native paths for hook registration, tool permissions, and subagent definitions.
