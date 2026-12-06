# ollama-client

A Haskell library in development for applications that talk to Ollama. The companion [ollama-api](https://github.com/black-belt-badger/ollama-api) package prepares requests and interprets responses. This library will own HTTP execution and resource lifetime.

The bootstrap provides a library component and offline tests. Client operations are still in design.

## Build and test

Use Stack 3.11.1 and GHC 9.10.3. Run `runghc ci/Verify.hs` from the repository root. Stack needs network access to acquire dependencies on a fresh machine. Tests use synthetic inputs.

[Client design](docs/design.md) · [Contributor and agent workflow](AGENTS.md) · [Delivery milestone](https://github.com/black-belt-badger/ollama-api/milestone/1)
