---
name: copilot-review-handoff
description: Draft a pull request review handoff for a Haskell change with its tested revision, build plans, checks, and follow-up.
---

# Copilot review handoff

Read the [shared harness](../../../.agents/HARNESS.md) for the repository's delivery and verification guidance.

1. Identify the issue or PR and summarize the change and affected package components.
2. Record the tested Git revision, tool versions, build flags, and commands when available. Ask for missing evidence or mark it pending.
3. Use the [example handoff](references/example-handoff.md) to draft the comment. Include the observed result of each completed check and who can run any remaining check.
4. Return the draft in chat.
