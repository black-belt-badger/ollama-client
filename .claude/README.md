# Claude Code setup

[Agent setup index](../docs/agents.md) · [Shared agent setup](../.agents/README.md)

Root [CLAUDE.md](../CLAUDE.md) imports [AGENTS.md](../AGENTS.md).

| File | Purpose |
| --- | --- |
| [settings.json](settings.json) | Project settings with an empty hook registry. |
| [settings.json.example](settings.json.example) | Optional session-start hook and command permission prompt. |
| [Root .mcp.json](../.mcp.json) | Empty map for shared MCP servers. |
| [agents/haskell-reviewer.md](agents/haskell-reviewer.md) | Haskell reviewer with file-reading tools. |
| [rules/haskell-build.md](rules/haskell-build.md) | Instructions scoped to matching Haskell build files. |
| [skills/haskell-build-audit/SKILL.md](skills/haskell-build-audit/SKILL.md) | Use `/haskell-build-audit` to check manifests, the toolchain, and CI. The skill requires explicit invocation. |

Merge settings from the example when adopting them. See the [Claude Code directory reference](https://code.claude.com/docs/en/claude-directory).
