---
applyTo: "**/package.yaml,**/*.cabal"
---

# Haskell package manifests

Edit the manifest for the affected package. The library uses the root [package.yaml](../../package.yaml) and the maintainer executables use [tools/package.yaml](../../tools/package.yaml). Regenerate the corresponding Cabal descriptor with Hpack 0.39.6. See the commands in [local verification](../../CONTRIBUTING.md#local-verification).

Check which component needs each dependency. Compare the version bounds with the [default library plan](../../stack.yaml) or the [maintainer plan](../../tools/stack.yaml) and its lock. Check the [CI workflow](../workflows/ci.yml) and the [pinned compiler plans](../../CONTRIBUTING.md#reproduce-a-ci-job) for coverage of the affected library or test suite.
