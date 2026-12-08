Review the supplied Haskell dependency diff. If no diff is attached or described, ask which change to review.

Use the [package guidance](../instructions/package-manifest.instructions.md), [package manifest](../../package.yaml), [generated Cabal file](../../ollama-client.cabal), [Stack lockfile](../../stack.yaml.lock), and [CI](../workflows/ci.yml) to check the proposal.

- The dependency is declared for each library or test component that uses it.
- The version bounds fit the relevant pinned plan and the generated Cabal file reflects the source manifest.
- CI exercises the affected plan or the review identifies the missing check.

Return findings with file locations, explain the impact, and list verification still needed. Review the change without editing files.
