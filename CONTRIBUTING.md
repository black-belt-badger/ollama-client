# Contributing to ollama-client

Use a focused pull request and discuss substantial public API changes first.
Preserve the prepared request and response rules from `ollama-api`. Cover
observable behavior through `Ollama.Native.Client` and share runnable
examples with the offline test suite. Start with the
[offline Chat example](README.md#run-chat-offline). Keep model selection,
tool execution and application policy in the caller.

## Verify and reproduce CI

Use the tool versions in the [build guide](README.md#build-and-test).
Edit `package.yaml`, regenerate `ollama-client.cabal` with `hpack --force`
and run `runghc ci/Verify.hs` from the repository root. Add offline
regression fixtures for failure paths and report which compiler and archive
checks passed. The test server listens on loopback. Keep tokens and live
Ollama calls out of tests and logs.

Use the [security policy](SECURITY.md) for private reporting.

## Review the packaged library

Run the verifier at the release candidate commit. Its evidence directory
under `.stack-work/verification/` contains the Stack and Cabal archives,
member lists, independent package databases and compiled consumers.
Inspect the contents of both archives and their package metadata. For an
artifact submitted for release, compare its SHA-256 with the corresponding
verified file before using the consumer results as evidence.

In each archive's `consumer` directory, `./consume` should print
`Installed Client archive examples passed`. From the candidate checkout,
build the review Haddock in a separate work directory with source
listings disabled. This keeps local build paths out of the library
HTML. With the default compiler plan, run:

```sh
(
  set -eu
  mkdir -p .stack-work
  review_work="$(mktemp -d .stack-work/review-docs.XXXXXX)"
  stack --stack-yaml stack.yaml --system-ghc --no-install-ghc --lock-file error-on-write \
    --work-dir "$review_work" haddock --no-haddock-deps \
    --no-haddock-hyperlink-source ollama-client:lib
  docs="$(stack --stack-yaml stack.yaml --system-ghc --no-install-ghc --lock-file error-on-write \
    --work-dir "$review_work" --haddock --no-haddock-deps --no-haddock-hyperlink-source \
    path --local-doc-root)/ollama-client-0.1.0.0"
  test -f "$docs/index.html"
  printf '%s\n' "$docs/index.html"
)
```

For another supported compiler, use the same `ci/stack/` plan for both
commands. Open the printed `index.html` for the library reference.

Record the tested revision, compiler plan and result in the PR. Review the head and proposed merge on all six compilers. Tags and package uploads require separate maintainer approval.
