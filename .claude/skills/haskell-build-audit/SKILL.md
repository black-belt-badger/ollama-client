---
name: haskell-build-audit
description: Audit a Haskell repository's build and package configuration when explicitly requested.
disable-model-invocation: true
---

# Haskell build audit

1. Inspect CI and the relevant Stack, Cabal, or Hpack files. Identify the source manifest and the pinned compiler or resolver.
2. Compare CI's build and test commands with contributor instructions. Flag differences in components, flags, generated manifests, or compiler versions.
3. Return a short table of findings with file references and the commands a contributor can run to confirm them. Leave files unchanged.
