# ollama-client

Execute native Ollama operations from Haskell. The [ollama-api](https://github.com/black-belt-badger/ollama-api) package prepares requests and decodes replies. This library supplies scoped HTTP and TLS, credential routing, streamed callbacks and verified blob uploads.

## Select packages

Declare both `ollama-api` and `ollama-client` in your application's
`build-depends` when you import the prepared contracts and their executor.
This development version requires `ollama-api >= 0.1.2.0 && < 0.2`.
For a local rehearsal before the
[coordinated first release](https://github.com/black-belt-badger/ollama-api/issues/25),
place both candidate archives beside your application's Cabal file and
use a `cabal.project` such as:

```cabal
packages: . ollama-api-0.1.2.0.tar.gz ollama-client-0.1.0.0.tar.gz
constraints:
  text-iso8601 >= 0.1.1.2,
  crypton-x509 >= 1.9.1,
  crypton-x509-validation >= 1.9.1
```

Use the two X.509 constraints in Cabal projects that use the client over
HTTPS, including projects that resolve the packages from Hackage. They
require the certificate libraries that enforce X.509 Name Constraints.
[HSEC-2026-0008](https://haskell.github.io/security-advisories/advisory/HSEC-2026-0008.html)

See the [user manual](manual/README.md) for Chat, streaming, uploads and client configuration.

## Run Chat offline

With the default tools below, run the manual's Chat recipe against a loopback
fixture. The first run may download locked build dependencies.

```sh
stack --system-ghc --no-install-ghc --lock-file error-on-write test \
  ollama-client:test:client-spec --run-tests --rerun-tests \
  --ta='--match "Chat recipe from the guide"'
```

The example checks the typed result `Right "Hello!"`.

## Build and test

Contributors use AI-assisted software engineering (AI4SE) to help implement
and review scoped changes. Humans and assistants use the same commands and
report their verification results in the pull request. The
[contributor workflow](CONTRIBUTING.md) covers assistant setup, tool versions,
[local verification](CONTRIBUTING.md#local-verification) and archive review.

[Client design and operation inventory](design/architecture.md) ·
[Development changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) ·
[Security reporting](SECURITY.md) · [MIT licence](LICENSE)
