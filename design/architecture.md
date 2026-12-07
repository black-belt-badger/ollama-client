# Client design

One scoped `Client` executes the pinned native API through three typed executors. The pure package supplies the request head, encoded payload and status-selected interpreter. The Client manages HTTP and TLS, permissions, deadlines and cleanup.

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

Reusable examples under `examples/` import the public façade. Executable
entry points belong to example or verification tooling. This package ships a
library, and the verifier builds the example driver against each installed
archive. It also checks that a downstream module cannot import the hidden
implementation.

## Resource ownership

Admission and aggregate staging reservations are atomic. Scope exit removes the manager and credential sources from admission immediately. Admitted calls retain their own reference until they finish release. A cancelled closer leaves those calls responsible for their resources. The manager disables idle connections and reused-connection retries, and both proxy policies are direct. Requests disable redirections and cookie handling.

The monotonic overall deadline starts at admission. An earlier transport deadline can interrupt before headers or during an idle body read. Callbacks run between reads. Timer expiry can be delayed by code that masks or suppresses interruption. External asynchronous exceptions propagate.

Body semantics come from the selected prepared rule. Unexpected statuses return immediately and leave the body unread. Body-bearing responses use identity encoding, checked before parsing. HEAD and 204 inherit the HTTP transport's empty-body behavior. Framing bounds include CR and exclude the LF delimiter. The reader processes one record before deciding whether to inspect any buffered remainder.

The invocation owns physical connection close during failed setup and after HTTP, including when the HTTP manager retires the connection while opening an empty response or reading the last body chunk. Both transports use the socket close that reports system errors. TLS uses the system trust store and validates the certificate against the requested hostname. The best-effort TLS shutdown notification has a one-second limit independent of the invocation deadline. Physical close still runs if that notification is interrupted. Cleanup preserves the strongest observed outcome and attaches a redacted release classification to an earlier failure. Caller cancellation during close propagates as an exception.

An upload's source and configured quotas are checked before dispatch. A snapshot copies bounded chunks from one opened regular file, hashing and reserving space as it writes. On POSIX a 0600 temporary file is unlinked before copying. The private handle is rewound and used for the entire transfer. If a process terminates between exclusive creation and unlink, an empty owner-only file may remain in the system temporary directory. If staging release fails, its reserved bytes stay charged to the client.

## Design and delivery record

- [Public signatures and inventory](https://github.com/black-belt-badger/ollama-client/issues/5)
- [Streaming decisions](https://github.com/black-belt-badger/ollama-client/issues/6) and [upload decisions](https://github.com/black-belt-badger/ollama-client/issues/7)
- [Reconciled design](https://github.com/black-belt-badger/ollama-client/issues/8) and [compiler matrix](https://github.com/black-belt-badger/ollama-client/issues/21)
- The earlier [signature](https://github.com/black-belt-badger/ollama-client/issues/1), [transport](https://github.com/black-belt-badger/ollama-client/issues/2), [upload ownership](https://github.com/black-belt-badger/ollama-client/issues/3) and [package acceptance](https://github.com/black-belt-badger/ollama-client/issues/4) discussions moved here from the API repository.
- [Pinned API source](https://github.com/black-belt-badger/ollama-api/tree/a5ed1fa4aa6db88f7b867a18e38bfe266236d035) and [paired release decision](https://github.com/black-belt-badger/ollama-api/issues/25)
