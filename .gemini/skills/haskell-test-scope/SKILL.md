---
name: haskell-test-scope
description: Map a Haskell change to affected test suites and suggest verification commands. Use when asked what tests to run for a change.
---

# Haskell test scope

1. Identify the change scope from the user's input or the visible diff. Find the affected library, executable, or test component in the maintained manifest.
2. Locate existing tests that exercise the changed behavior and check CI for the project's normal Stack or Cabal invocation.
3. Give the smallest useful test command, then the broader CI-equivalent check. Cite existing test files, call out any uncovered behavior, and leave files unchanged.
