# Contributing to ollama-client

Use a focused pull request and discuss substantial public API changes first.
Preserve the prepared request and response rules from `ollama-api`. Cover
observable behavior through `Ollama.Native.Client` and share runnable
examples with the offline test suite. Keep model selection, tool execution
and application policy in the caller.

Use the tool versions in the [build guide](README.md#build-and-test).
Edit `package.yaml`, regenerate `ollama-client.cabal` with `hpack --force`
and run `runghc ci/Verify.hs` from the repository root. Add offline
regression fixtures for failure paths and report which compiler and archive
checks passed. The test server listens on loopback. Keep tokens and live
Ollama calls out of tests and logs.

Use the [security policy](SECURITY.md) for private reporting.
