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

## Ask a local model

Choose a model already available on your local Ollama server. The library uses numeric IPv4 loopback on port 11434 by default.

```haskell
{-# LANGUAGE OverloadedStrings #-}
import qualified Ollama.Native.Client as Client
import Ollama.Native.Contracts
import Ollama.Native.Operations

main :: IO ()
main = case mkModel "your-local-model" of
  Nothing -> fail "Invalid model name"
  Just model -> do
    let input = chatInput model [userMessage "Say hello"] defaultChatOptions
    answer <- Client.withClient Client.localConfig $ \client ->
      Client.runSingle client (prepareChat ConfiguredServer input)
    print (fmap (chatContent . finalMessage) answer)
```

The [guide examples](examples/OllamaExamples.hs) include this request, typed failure handling, both streaming modes, early Stop, public catalog, explicit bearer sources, adjusted limits and both upload sources. The offline suite and the installed archive consumers compile the same module. `Ollama.Native.Client` is the package's public module. If you imported the empty `Ollama.Client` module from a bootstrap checkout, update the import.

The [package boundary](docs/design.md#package-boundary) describes which components can use the offline transport fixtures.

## Choose a destination and executor

| Prepared type | Client executor | Result |
| --- | --- | --- |
| `PreparedSingle a` | `runSingle` | The typed value selected by the actual response status |
| `PreparedStream part final` | `runStream` | Progress callbacks followed by a returned terminal value or `Stopped` |
| `PreparedStream part final` | `runStreamWithTerminal` | Progress callbacks followed by one terminal handler or `Stopped` |
| `PreparedUpload a` | `runUpload` | A typed result after verifying and sending `Bytes` or `Snapshot` |

A stream's terminal value can carry a final delta. With `runStream`, consume it from `Completed final`. With `runStreamWithTerminal`, consume it in the handler and return any receipt you want. Progress runs serially. Returning `Stop` releases the response without another callback or read. The server may continue processing.

`mkServerOrigin` validates HTTPS origins and credential-free HTTP on `127.0.0.1` and `[::1]`. `setServer` installs the configured origin, its optional bearer source and the server-account policy together. The server-account opt-in lets that server use its own signed-in account. `setCloudBearer` configures authorization for direct authenticated operations at `https://ollama.com`. Public cloud catalog operations skip credential lookup. The library uses system certificate trust and verifies hostnames.

`withClient` admits concurrent invocations up to a configurable limit. At capacity, a new call fails promptly. On scope exit it closes admission and waits for admitted calls to release their resources. Escaped handles return `ClientClosed`. Each request releases its connection and runs at most once. Cancellation from the caller propagates after cleanup.

Match on `failure`, `failurePhase` and `remoteOutcome` for redacted errors. `Unknown` means transport may have submitted the request before a conclusive response. `ReceivedStatus` carries a known status independently of decoding. Application effects can also outlive an interrupted stream callback.

`setLimits` validates a record based on `defaultLimits`. Defaults are 32 concurrent calls, 30 minutes per invocation, 120 seconds through headers, and 120 seconds per idle body read. Accepted single bodies are limited to 32 MiB and individual stream records to 8 MiB. Uploads and aggregate staging are limited independently to 1 GiB and 2 GiB. Uploads verify SHA-256 before dispatch. File uploads stage through one private open object on POSIX and unlink it before copying.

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

Edit `package.yaml` for package changes, then run `hpack --force` and include `ollama-client.cabal` with the change. The Stack plans and lockfiles pin the same Ollama API revision for all six compilers. If API integration changes its SHA, update all six plans, regenerate their lockfiles, and rerun verification. The test matrix covers Linux with GHC 9.2.8, 9.4.8, 9.6.7, 9.8.4, 9.10.3 and 9.12.4. Other platforms have no release evidence in this repository.

[Client design and operation inventory](docs/design.md) ·
[Development changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) ·
[Security reporting](SECURITY.md) · [MIT licence](LICENSE)
