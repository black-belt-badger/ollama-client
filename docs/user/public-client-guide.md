# Execute a native Ollama request

[User manual](README.md) · [Cookbook](cookbook.md)

## Run Chat offline

Build and run the [complete Cabal application](../../examples/local-chat/README.md)
with the matching [packages](#select-packages). Use GHC and cabal-install.
The default Linux plan uses GHC 9.10.3 and the archive walkthrough uses
cabal-install 3.16.1.0. Cabal may need a package index and downloads on the
first build. The fixture itself needs only loopback sockets.

From the copied application directory, after selecting the packages:

```sh
cabal build exe:ollama-chat exe:ollama-chat-fixture
"$(cabal list-bin exe:ollama-chat-fixture)" "$(cabal list-bin exe:ollama-chat)"
```

The first line of the transcript is `Hello!`. The fixture then exercises
HTTP 503, a malformed HTTP 200 response, normal stream completion,
intentional stop, and a stream that ends after `Hel` with
`IncompleteStream (ReceivedStatus 200)`.
[See the complete transcript](cookbook.md#test-a-downstream-streaming-caller-offline).

In [Main.hs](../../examples/local-chat/Main.hs), `chatInput` builds the
model, prompt and options. `prepareChat ConfiguredServer` pairs the
request and its response rules in the pure `ollama-api` library.
`runSingle` sends the prepared request inside `withClient`. The app takes
the reply text from the final message and writes it with `Data.Text.IO.putStrLn`.

Next, [configure a live server](#configure-a-live-server),
[stream an answer](cookbook.md#stream-an-answer) or
[handle typed failures](cookbook.md#handle-typed-failures).

## Select packages

The [application manifest](../../examples/local-chat/ollama-client-quickstart.cabal)
declares `base`, `text`, `ollama-api` and `ollama-client` for the Chat
executable. The fixture executable declares its own dependencies.
Use both libraries as direct dependencies when importing the request
contracts and their executor. This Client requires `ollama-api >= 0.1.3.0 && < 0.2`.

Client 0.1.1.0 supports Autodocodec 0.5 and 0.7. If your application uses
0.7, require `ollama-client >= 0.1.1.0 && < 0.2` and let Cabal select the
matching schema library. The default LTS 24.67 plan uses 0.5. The opt-in
LTS 25.3 plan uses 0.7. See the [structured output recipe](cookbook.md#decode-structured-output)
for the limits on string length constraints.

**From candidate archives.** Unpack the Client source archive and copy
its entire `examples/local-chat` directory into a fresh downstream workspace.
Put the two matching source archives beside the application Cabal file.
Create `cabal.project` in the same directory.

```cabal
packages: . ollama-api-0.1.3.0.tar.gz ollama-client-0.1.1.0.tar.gz
```

**From Git checkouts.** Run `cabal sdist --ignore-project` separately
from the Client checkout and from
[the API revision selected by the Client plans](https://github.com/black-belt-badger/ollama-api/tree/fb718dbacd25f9a1ae3507c7bc15da5aafd61962).
Use those archives in the preceding setup. Record the source revision of
each archive you test because the same package version can appear in
different development snapshots.

**From Hackage.** Check the available [Client versions](https://hackage.haskell.org/package/ollama-client)
and [API 0.1.3.0](https://hackage.haskell.org/package/ollama-api-0.1.3.0).
Use `packages: .` in the downstream project to let Cabal
resolve the manifest against your index. After building, check the selected
versions and sources in `dist-newstyle/cache/plan.json`. For an archive
rehearsal, compare both `pkg-src-sha256` values with your input digests.

## Choose an executor

| API preparation | Client execution | Caller receives |
| --- | --- | --- |
| `PreparedSingle` | `runSingle` | The decoded result for the selected HTTP status. |
| `PreparedStream` | `runStream` or `runStreamWithTerminal` | Sequential progress callbacks and completion, stop, or a typed failure. |
| `PreparedUpload` | `runUpload` | The decoded upload disposition after digest verification and dispatch. |

Use the [cookbook](cookbook.md) for generated structured content and the
lifetime of streams and uploads.

## Configure a live server

Run Ollama locally and use `ollama list` to choose an installed Chat model.
Use the exact model name as the argument. For example, with `qwen3:0.6b`
installed:

```sh
cabal run exe:ollama-chat -- chat qwen3:0.6b
```

The same `ask` function sends `Say hello` to the live server and to
the single-response fixture. Expect plain model-dependent text, for
example `Hello! How can I help you today?`. The default origin
`http://127.0.0.1:11434` needs no credentials. For another server,
pass its origin after the model. The quickstart uses an unauthenticated
configured server. See [origins and credentials](#choose-origins-and-credentials)
to configure authentication in your own application.

## Choose origins and credentials

`mkServerOrigin` validates an HTTPS origin or numeric loopback HTTP
(`127.0.0.1` or `[::1]`). Supply a scheme and authority, with an optional
port and trailing slash. Paths, user info, queries and fragments are
invalid. With HTTPS, Client uses the system trust store and checks the
server hostname.

| Prepared destination and identity | Origin | Credentials |
| --- | --- | --- |
| `ConfiguredServer` / `ConfiguredByExecutor` | Origin from `setServer` | Optional configured-server bearer. |
| `ConfiguredServer` / `SignedInServerAccount` | Origin from `setServer` | Requires `AllowServerAccount`. The optional server bearer controls access to the configured endpoint. |
| `OllamaCloud` / `PublicCloudCatalog` | `https://ollama.com` | No bearer lookup. |
| `OllamaCloud` / `DirectCloudBearer` | `https://ollama.com` | Requires a bearer source from `setCloudBearer`. |

`localConfig` has no configured bearer and uses `DenyServerAccount`.
Use `setServer` to set the origin, optional bearer and account permission
together. A configured-server bearer requires HTTPS. `BearerSource` lets
the application supply a token when a request selects that source. Return
`Nothing` for a missing token, which yields `MissingBearer`. Store and
rotate credentials in the application. The
[configuration recipes](../../examples/OllamaExamples.hs) show
`customServer`, `authorizedCloud` and `publicCatalog`.

A configured server can forward remote-backed inference or explicit
Cloud model references. Account permission gates prepared requests marked
`SignedInServerAccount`. The server determines forwarding.
Client makes at most one HTTP request per invocation, with redirects,
proxies, cookies and automatic retry disabled. The caller decides when
to replay.

## Manage client scope

Use the handle inside `withClient config`. Calls beyond the concurrency
limit return `AtCapacity` at admission. Scope exit closes admission and
waits for calls already admitted to finish release. Subsequent calls on
an escaped handle return `ClientClosed` with `Unsent`. Keep your worker
threads inside the scope so they finish or are cancelled before your
application proceeds.

## Set deadlines and cancel

Adjust `defaultLimits` and validate the new record with `setLimits`.
The [longerStartup recipe](../../examples/OllamaExamples.hs) extends the
headers timeout. A longer stage timeout is still bounded by the overall
deadline.

| Limit | Default | Scope |
| --- | --- | --- |
| `maxConcurrentCalls` | 32 | Admitted invocations per Client. |
| `overallTimeoutMicros` | 30 minutes | One invocation from admission, including credential lookup, upload preparation, reads and callbacks. |
| `headersTimeoutMicros` | 120 seconds | Opening the connection and sending the request through receipt of response headers. |
| `readIdleTimeoutMicros` | 120 seconds | Each idle body read. |
| `maxResponseBytes` / `maxRecordBytes` | 32 MiB / 8 MiB | Accepted single response bodies / individual streamed records. |
| `maxUploadBytes` / `maxStagingBytes` | 1 GiB / 2 GiB | One upload source / aggregate staged bytes per Client. |

Timeout fields use microseconds. A timeout produces `TimedOut` with
the responsible deadline. Masked or uninterruptible work can delay timer
delivery and cleanup. External asynchronous cancellation propagates as an
exception after cleanup. Use a progress callback's `Stop` when you want
an ordinary early-stop result from a stream. Closing a response does
not guarantee that Ollama stops its own work or rolls back effects.
