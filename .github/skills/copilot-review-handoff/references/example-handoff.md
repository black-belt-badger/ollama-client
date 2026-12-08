# Example PR handoff

An illustrative dependency review for Haskell library maintainers.

- **Change** Update a library dependency bound in `package.yaml` and regenerate the Cabal file.
- **Tested revision** `0123456789abcdef0123456789abcdef01234567`
- **Passed** `stack test --ghc-options=-Werror` with Stack 3.11.1 and GHC 9.10.3. This exercises the default plan.
- **Pending** Run [source archive and consumer verification](../../../../CONTRIBUTING.md#review-a-source-archive) at the same revision.
