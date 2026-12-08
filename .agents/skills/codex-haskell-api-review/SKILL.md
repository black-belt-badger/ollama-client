---
name: codex-haskell-api-review
description: Review a Haskell change for public API compatibility. Use when reviewing changes to exports, exposed modules, types, or dependency bounds.
---

# Haskell api review

1. Read the maintained manifest and identify exposed modules and supported compiler versions.
2. Compare the requested revisions or working-tree diff. Trace changes to exports, signatures, constructors, instances, and dependency bounds.
3. Report concrete downstream effects with file and symbol references. Give the shortest CI-equivalent check that could validate each finding. Report any checks you ran and leave files unchanged.
