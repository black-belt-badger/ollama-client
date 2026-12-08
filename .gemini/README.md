# Gemini CLI setup

[Agent setup index](../docs/agents.md) · [Shared agent setup](../.agents/README.md)

Root [GEMINI.md](../GEMINI.md) imports [AGENTS.md](../AGENTS.md). Gemini also discovers [shared skills](../.agents/README.md).

| File | Purpose |
| --- | --- |
| [settings.json](settings.json) | Workspace settings with empty hook and MCP maps. |
| [settings.json.example](settings.json.example) | Optional session-start hook that emits an empty JSON object. |
| [agents/haskell-reviewer.md](agents/haskell-reviewer.md) | Local Haskell reviewer. |
| [commands/haskell-check.toml](commands/haskell-check.toml) | Provides `/haskell-check` to identify appropriate verification commands. |
| [policies/haskell-publish.toml.example](policies/haskell-publish.toml.example) | Reference policy for `cabal upload`. Gemini CLI currently disables workspace policy loading. |
| [skills/haskell-test-scope/SKILL.md](skills/haskell-test-scope/SKILL.md) | Maps a change to affected Haskell test suites and verification commands. |

See the Gemini CLI docs for [configuration](https://geminicli.com/docs/reference/configuration/), [subagents](https://geminicli.com/docs/core/subagents/), [custom commands](https://geminicli.com/docs/cli/custom-commands/), and the [policy engine](https://geminicli.com/docs/reference/policy-engine/).
