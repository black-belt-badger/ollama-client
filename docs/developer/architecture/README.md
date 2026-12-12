# Client design

One scoped `Client` executes the pinned native API through four public
executor functions for single, streaming and upload operations. The pure
package supplies the request head, encoded payload and status-selected
interpreter. The Client manages HTTP and TLS, permissions, deadlines and
cleanup.

## Execution boundary

![C4 component view of the caller process, API and Client libraries, and Ollama endpoints](client-components.svg)

[Open the component diagram](client-components.svg) · [PlantUML source](client-components.puml)

The caller prepares an operation with `Ollama.Native.Operations` and runs it
through `Ollama.Native.Client` inside `withClient`. Both libraries run in the
caller's process. The dashed Client-to-API arrow shows the compile-time
dependency on the API's prepared types and contracts.

For `ConfiguredServer` Chat, the API specifies `ConfiguredByExecutor`.
The Client uses the configured origin and its credential policy.
`localConfig` defaults to `http://127.0.0.1:11434`. For `OllamaCloud` Chat,
the API specifies `DirectCloudBearer`. The Client uses `https://ollama.com`
and requires a credential configured with `setCloudBearer`.
See the pinned [API request metadata and identity contract](https://github.com/black-belt-badger/ollama-api/blob/9b4e5e97fd412a509f220952497641b76fb0780c/docs/user/public-api-guide.md#read-request-metadata).

`ConfiguredServer` controls the Client's HTTP destination. The server
can proxy an explicit Cloud reference and forward inference for a
remote-backed model. `DenyServerAccount` rejects prepared requests
classified as `SignedInServerAccount`. Downstream forwarding belongs to
the server and lies outside that policy and the Client's one-request
guarantee. [Pinned Generate handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L308-L490) · [Pinned Chat handler](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/server/routes.go#L3045-L3220)

## Streaming Chat

![Sequence diagram for preparing, dispatching, decoding, and handling streamed Chat](chat-stream.svg)

[Open the sequence diagram](chat-stream.svg) · [PlantUML source](chat-stream.puml)

`prepareChatStream` pairs the `POST /api/chat` request with its response
contract. The Client sends the body from `streamRequest`, passes the actual
status to `streamResponse`, and checks the response encoding before reading
the body. `Ollama.Native.Client.Stream` uses `Ollama.Native.Framing` to split
bounded NDJSON records and applies the selected decoder to each nonblank
record. See the pinned [API streaming Chat contract](https://github.com/black-belt-badger/ollama-api/blob/9b4e5e97fd412a509f220952497641b76fb0780c/docs/user/public-api-guide.md#display-the-same-answer-a-piece-at-a-time).

- **Completion.** A terminal record supplies `ChatFinal`, which can carry a
  final delta. `runStreamWithTerminal` invokes the terminal handler once and
  returns its result in `Right (Completed result)` after successful
  release. `runStream` returns the `ChatFinal` in `Completed`.
- **Caller-requested stop.** Each progress callback handles one `ChatPart`
  before the Client processes more bytes. `Continue` resumes the loop.
  `Stop` discards buffered data, skips further reads and callbacks, and
  returns `Right Stopped` after successful release. Ollama may continue
  processing the request after the Client closes the response.
- **Failure.** An unexpected status leaves the body unread. EOF without a
  terminal record yields `IncompleteStream`. Classified routing, transport,
  protocol, synchronous callback and cleanup failures return
  `Left ClientError`. The Client preserves an earlier failure if release
  also fails. External asynchronous exceptions propagate after cleanup.

See the [streaming recipes](../../user/cookbook.md#stream-an-answer) and
[typed failure handling](../../user/cookbook.md#handle-typed-failures) for
caller examples.

### Regenerate the diagrams

Use [PlantUML 1.2026.8](https://github.com/plantuml/plantuml/releases/tag/v1.2026.8),
Java, Graphviz (`dot`), and DejaVu Sans fonts.
The C4 macros come from PlantUML's bundled standard library. Set
`PLANTUML_JAR` to the JAR's path and run from the repository root.

```sh
java -Djava.awt.headless=true -jar "$PLANTUML_JAR" -failfast2 -nometadata -tsvg \
  docs/developer/architecture/client-components.puml \
  docs/developer/architecture/chat-stream.puml
```

Open the two SVGs from this page and include the updated SVGs with their
sources. The [local verifier](../../../CONTRIBUTING.md#local-verification)
checks the links in the checkout and both source archives.

## Release verification

The release verifier runs the checkout tests, checks the source archive,
then builds and tests the extracted package. It checks installed Haddock,
runs examples and compiles an independent consumer against the registered
library. The default compiler CI job also exercises the pinned grammar
converter and recognizer used by structured output.

## Prepared operation inventory

| Prepared operation | Configured-server identity | Cloud identity | Builders (prefix each with `prepare`) |
| --- | --- | --- | --- |
| Single | ConfiguredByExecutor | | BlobHead, Copy, Create, Delete, EmbedWithRunner, LegacyEmbeddings, ModelRecommendations, NativeChat, NativeGenerate, NativePS, NativeSystemOne, PS, Pull, Push, Root, RootHead, Show, ShowDiscovery, Status, TagsHead, Version, VersionHead |
| Single | ConfiguredByExecutor | DirectCloudBearer | Chat, Embed, Generate, SystemOne |
| Single | ConfiguredByExecutor | PublicCloudCatalog | Tags, NativeTags, TagsDiscovery |
| Single | SignedInServerAccount | DirectCloudBearer | Balance, Usage |
| Single | SignedInServerAccount | | Disconnect, Me, Signout, WebFetchExperimental, WebSearchExperimental |
| Single | | DirectCloudBearer | WebFetch, WebSearch |
| Stream | ConfiguredByExecutor | DirectCloudBearer | ChatStream, GenerateStream |
| Stream | ConfiguredByExecutor | | CreateStream, NativeChatStream, NativeGenerateStream, PullStream, PushStream |
| Upload | ConfiguredByExecutor | | BlobUpload |

The inventory suite checks each of the 46 builders at its permitted destinations, a total of 57 builder/destination pairs, plus the local extensions branch of Embed. Its loopback receiver checks the exact method, encoded path and query, media type, payload and credential. Each stream executes in both terminal modes, and the blob upload executes from both sources. HTTPS test connections use a fixture CA and route physical sockets to loopback while preserving the original Host and SNI. The verifier compares the inventory against the exports of the installed API pin.

## Package boundary

The main Cabal library lists its public façade, `Ollama.Native.Client`, in
`exposed-modules`. Configuration, runtime, streaming, transport and upload
implementation are hidden library modules. Hspec compiles the library sources
in its own component so its loopback fixtures can inject a trust store,
connection routing and cleanup behavior at the existing private seams.

The [user manual](../../user/README.md) leads readers through examples that
import the public façade. Executable entry points belong to example or
verification tooling. This package ships a library, and the verifier
builds the example driver against the installed Cabal archive. It also checks
that a downstream module cannot import the hidden implementation.

## Resource ownership

Admission and aggregate staging reservations are atomic. Scope exit removes the manager and credential sources from admission immediately. Admitted calls retain their own reference until they finish release. A cancelled closer leaves those calls responsible for their resources. The manager disables idle connections and reused-connection retries, and both proxy policies are direct. Requests disable redirections and cookie handling.

The monotonic overall deadline starts at admission. An earlier transport deadline can interrupt before headers or during an idle body read. Callbacks run between reads. Timer expiry can be delayed by code that masks or suppresses interruption. External asynchronous exceptions propagate.

Body semantics come from the selected prepared rule. Unexpected statuses return immediately and leave the body unread. Body-bearing responses use identity encoding, checked before parsing. HEAD and 204 inherit the HTTP transport's empty-body behavior. Framing bounds include CR and exclude the LF delimiter. The reader processes one record before deciding whether to inspect any buffered remainder.

The invocation owns physical connection close during failed setup and after HTTP, including when the HTTP manager retires the connection while opening an empty response or reading the last body chunk. Both transports use the socket close that reports system errors. TLS uses the system trust store and validates the certificate against the requested hostname. The best-effort TLS shutdown notification has a one-second limit independent of the invocation deadline. Physical close still runs if that notification is interrupted. After response acquisition, logical response close runs first and physical close is attempted even if it fails. Both stages report `ResponseRelease`. Cleanup records the first release failure, preserves the strongest observed outcome and attaches the redacted classification to an earlier primary failure. Caller cancellation during close propagates as an exception.

An upload's source and configured quotas are checked before dispatch. A snapshot copies bounded chunks from one opened regular file, hashing and reserving space as it writes. On POSIX it creates an owner-only file inside a private staging directory and unlinks it before copying. If unlink fails, cleanup retries only for the original inode while the handle remains open, then tries to remove the empty directory. The private handle is rewound and used for the entire transfer. Process termination before unlink can leave an empty owner-only file. Reserved bytes stay charged if closing the snapshot fails.

## Design and delivery record

- [Public signatures and inventory](https://github.com/black-belt-badger/ollama-client/issues/5)
- [Streaming decisions](https://github.com/black-belt-badger/ollama-client/issues/6) and [upload decisions](https://github.com/black-belt-badger/ollama-client/issues/7)
- [Reconciled design](https://github.com/black-belt-badger/ollama-client/issues/8) and [compiler matrix](https://github.com/black-belt-badger/ollama-client/issues/21)
- The earlier [signature](https://github.com/black-belt-badger/ollama-client/issues/1), [transport](https://github.com/black-belt-badger/ollama-client/issues/2), [upload ownership](https://github.com/black-belt-badger/ollama-client/issues/3) and [package acceptance](https://github.com/black-belt-badger/ollama-client/issues/4) discussions moved here from the API repository.
- [Release state and verification inputs](../../../.agents/present.md)
