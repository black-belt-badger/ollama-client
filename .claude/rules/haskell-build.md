---
paths:
  - "**/package.yaml"
  - "**/*.cabal"
  - "**/stack.yaml"
  - "**/cabal.project"
---

# Haskell build files

Check CI and the package manifest before changing build settings. If Hpack generates the Cabal file, edit its source manifest and follow the repository's regeneration workflow. Preserve support for the compiler versions the project tests.
