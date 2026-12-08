# Ollama Client user manual

## Run Chat offline

Run the Chat recipe against a loopback HTTP fixture. You need a build
toolchain and its dependencies. The example uses its own loopback port and
needs no Ollama process, downloaded model or credentials.

From the root of a Git checkout, use the locked default plan with
GHC 9.10.3, Stack 3.11.1 and Hpack 0.39.6 on your path. The first run may
download build dependencies.

```sh
stack --stack-yaml stack.yaml --system-ghc --no-install-ghc --lock-file error-on-write test \
  ollama-client:test:client-spec --run-tests --rerun-tests \
  --ta='--match "Chat recipe from the guide"'
```

From the root of an unpacked Client source archive, use Cabal. The
archive quickstart was tested on Linux with GHC 9.10.3 and cabal-install
3.16.1.0. Put the matching API archive in the parent directory and create the
[`cabal.project` shown below](#select-packages) in the unpacked Client
directory. Change its `packages:` line to
`packages: . ../ollama-api-0.1.2.0.tar.gz`. Then run:

```sh
cabal test ollama-client:test:client-spec --enable-tests \
  --test-show-details=direct --test-options='--match "Chat recipe from the guide"'
```

Both commands report `1 example, 0 failures`. The test calls `ask` from the
[shared examples](../examples/OllamaExamples.hs) and checks
`Right "Hello!"`. It also checks the typed failure when the fixture sends an
unexpected status. The same `ask` recipe runs against the installed library
in the archive checks.

Next, [configure a live server](#configure-a-live-server),
[stream an answer](#stream-an-answer) or
[handle typed failures](#handle-typed-failures).

## Select packages

Declare both `ollama-api` and `ollama-client` in your application's
`build-depends` when you import the prepared contracts and their executor.
Client `0.1.0.0` requires `ollama-api ^>= 0.1.2.0` (at least `0.1.2.0`
and below `0.2`). For a local rehearsal before the
[coordinated first release](https://github.com/black-belt-badger/ollama-api/issues/25),
place both matching archives beside your application's Cabal file and add
this `cabal.project`:

```cabal
packages: . ollama-api-0.1.2.0.tar.gz ollama-client-0.1.0.0.tar.gz
constraints:
  text-iso8601 >= 0.1.1.2,
  crypton-x509 >= 1.9.1,
  crypton-x509-validation >= 1.9.1
```

For the locked development input, build the API archive with `cabal sdist`
from [the API revision selected by the Client plans](https://github.com/black-belt-badger/ollama-api/tree/a5ed1fa4aa6db88f7b867a18e38bfe266236d035).
Match release candidates to their recorded revisions. A GitHub release
with the same version can contain different source.

Carry the two X.509 constraints into Cabal projects that use the Client
over HTTPS. They select certificate libraries that enforce X.509 Name
Constraints. [HSEC-2026-0008](https://haskell.github.io/security-advisories/advisory/HSEC-2026-0008.html)

## Configure a live server

Choose a model already available on your server. To reuse `askLocal`,
copy [`OllamaExamples.hs`](../examples/OllamaExamples.hs) into your
application's source directory and list `OllamaExamples` in its
`other-modules`. The whole module also imports `bytestring` and `text`.
An executable using that recipe can start with this `Main.hs`:

```haskell
{-# LANGUAGE OverloadedStrings #-}
import Ollama.Native.Contracts (mkModel)
import OllamaExamples (askLocal, explainFailure)

main :: IO ()
main = case mkModel "your-local-model" of
  Nothing -> fail "Invalid model name"
  Just model -> askLocal model >>= either (fail . explainFailure) print
```

`askLocal` opens a client with `localConfig` and calls `ask` inside the
scope. The default origin is `http://127.0.0.1:11434`. For another origin,
validate it with `mkServerOrigin` and pass it to `setServer` before
`withClient`. The origin must use HTTPS or numeric loopback HTTP
(`127.0.0.1` or `[::1]`). Bearer credentials require HTTPS. The Client
uses system certificate trust and verifies hostnames.

`setServer` takes the origin, an optional configured-server bearer source
and the server-account policy. Keep `DenyServerAccount` unless the
application explicitly permits using that server's signed-in account.
The `customServer` example demonstrates that opt-in. For direct
authenticated requests prepared for `OllamaCloud`, use `setCloudBearer`
with a caller-supplied `BearerSource` as in `authorizedCloud`. This
credential is for `https://ollama.com`; the public catalog example
`publicCatalog` skips credential lookup.

`withClient` admits calls up to its configured concurrency limit and waits
for admitted calls on exit. Escaped handles return `ClientClosed`. Each
invocation makes at most one request. To change limits, update
`defaultLimits` and validate the record with `setLimits` as in
`longerStartup`. Defaults are 32 concurrent calls, 30 minutes per
invocation, 120 seconds through headers and 120 seconds per idle body
read. Accepted single bodies are limited to 32 MiB and stream records to
8 MiB. Uploads and aggregate staging are limited independently to 1 GiB
and 2 GiB.

## Stream an answer

Use `prepareChatStream` with the same `ChatInput` and destination used
for single Chat. The [streaming recipes](../examples/OllamaExamples.hs)
show both ways to consume the terminal record.

| Recipe | Executor | What to consume |
| --- | --- | --- |
| `live` | `runStream` | Process each `ChatPart` in the progress callback and read the terminal value from `Completed final`. |
| `settle` | `runStreamWithTerminal` | Process each `ChatPart` in the progress callback and consume the terminal value in the terminal handler. `Completed receipt` carries the handler's result. |
| `stopEarly` | `runStream` | Return `Stop` from a progress callback to release the response and get `Stopped`. |

For text, append `chatContent part` for each progress record
and `chatContent (finalMessage final)` for the terminal record. The
terminal record can carry a final delta. Progress callbacks run
sequentially. `Stop` skips further reads and callbacks. The server may
continue processing after the client releases the response.

## Handle typed failures

Match the executor's `Either ClientError a`. The
[`explainFailure` example](../examples/OllamaExamples.hs) matches
`failure` for unexpected status, timeout, incomplete stream and an upload
that succeeded remotely before connection release failed. Use
`failurePhase` to locate the failure and `remoteOutcome` to decide what
the application can safely do next.

- `Unsent` indicates the Client has evidence the operation did not dispatch.
- `Unknown` means transport may have submitted the request before a
  conclusive response. Check whether replay is safe before retrying.
- `ReceivedStatus code` records a known HTTP status independently of
  decoding. `KnownSuccess` and `KnownUpload` can preserve a confirmed
  result when a callback or cleanup later fails.

`ClientError` contains redacted classifications. The application owns any
output or effects already produced by callbacks. Configuration validation
returns `ConfigError`. A failure to open the client scope can raise
`ClientSetupException`. Caller cancellation propagates as an exception
after cleanup.

## Upload a blob

Use `runUpload` with a prepared blob digest and `Bytes` or `Snapshot`.
The [upload recipes](../examples/OllamaExamples.hs) show both sources.
The Client verifies SHA-256 before dispatch. It stages a file through one
private open object on POSIX and unlinks it before copying.
