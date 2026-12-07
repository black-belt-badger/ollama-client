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

Use Stack 3.11.1, Cabal 3.16.1.0, Hpack 0.39.6 on your executable path, and GHC 9.10.3 for the default plan. You also need Git, GNU gzip, system zlib development headers and the native tools required by your GHC bindist. The fixture suite uses `openssl` to generate a short-lived test certificate and listens only on loopback. Run this from the repository root.

```sh
runghc ci/Verify.hs
```

The verifier checks Hpack regeneration before invoking Stack. It runs the seeded offline suite in the checkout, then builds, tests, and generates Haddock from independent Stack and Cabal source archives. It installs each archive with tests disabled in a separate build directory and package database, then compiles and runs the packaged examples against that installed Client and the pinned API. Before staging, both archives must pass gzip-only decoding through end of input and match the exact Cabal source inventory and checkout file bytes. It prints the directory holding the archives, Haddocks, installed databases and consumer binaries.

CI uses Ubuntu 24.04 and checks both the exact PR head and GitHub's proposed merge commit on all six plans. Push jobs check the triggering commit. To reproduce a job, check out its SHA, put the matching GHC and Haddock first on `PATH` and run the same verifier with that version. For example:

```sh
EXPECTED_SHA="$(git rev-parse HEAD)" runghc ci/Verify.hs 9.4.8
```
Run `runghc ci/Verify.hs --archive-fixtures` for the archive regression cases alone. The client maintains a local copy of `ci/SourceArchive.hs` and its fixtures so its verifier runs independently of the API checkout. Keep those files in sync with the Ollama API and SEC EDGAR copies.

Edit `package.yaml` for package changes, then run `hpack --force` and include `ollama-client.cabal` with the change. The six Stack plans and lockfiles pin [Ollama API at a5ed1fa](https://github.com/black-belt-badger/ollama-api/tree/a5ed1fa4aa6db88f7b867a18e38bfe266236d035). When changing the API revision, update all six plans, regenerate their lockfiles, and rerun verification. The test matrix covers Linux with GHC 9.2.8, 9.4.8, 9.6.7, 9.8.4, 9.10.3 and 9.12.4. Other platforms have no release evidence in this repository.

[Client design and operation inventory](design/architecture.md) ·
[Development changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) ·
[Security reporting](SECURITY.md) · [MIT licence](LICENSE)
