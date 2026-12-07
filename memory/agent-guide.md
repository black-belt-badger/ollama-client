# Contributor and agent workflow

Start with the [README](../README.md), [client design](../design/architecture.md) and linked issue. Put a short executive summary first in planning issues. Describe the observable result and use a diagram when it clarifies a choice. Preserve links to superseded decisions.

Work on a focused branch. Edit package.yaml and regenerate ollama-client.cabal with Hpack 0.39.6. Run `runghc ci/Verify.hs` from the root before opening a PR. Record the command and result. Review CI for the exact proposed commit before merging. Changes to exported behavior need an example through public imports and a test for its guarantee.

Keep the package library-only. Share user examples with Hspec. Use bounded QuickCheck properties for invariants and synthetic fixtures for provider behavior. Keep credentials and live model calls out of CI. Reuse prepared operations from the pinned pure API.

ZeroShot implementation requires a scoped issue, agreed acceptance criteria and an explicit launch decision.

Keep user instructions in `manual/`, architecture in `design/` and runnable examples in `examples/`.
