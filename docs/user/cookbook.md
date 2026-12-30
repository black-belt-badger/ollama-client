# Client cookbook

Start with the [Chat walkthrough](public-client-guide.md#run-chat-offline). The [shared examples](../../examples/OllamaExamples.hs) use the same public request preparation and scoped execution.

## Decode structured output

Use `runStructuredChat` or `runStructuredGenerate` for a single reply.
The result type selects a `HasCodec` instance. Client derives a JSON Schema
from that codec, sets the request's `SchemaFormat` in place of any existing
format, and decodes the final message or output text with the same codec.
The [structured output recipe](../../examples/StructuredOutput.hs) calls both
functions through the public module. An application importing the recipe also
declares `aeson` and `autodocodec` alongside the usual Client dependencies.

`Observation` names its fields `observationSubject` and `observationNote` in
Haskell. The codec names their JSON keys `subject` and `note`. Derive the
Aeson `FromJSON` and `ToJSON` instances `via (Autodocodec Observation)` to
reuse the codec. The schema requires `subject` and allows `note` to be
omitted. `Nothing` encodes as an omitted key and an omitted key decodes as
`Nothing`. An explicit `null` for `note` fails with this codec. For a field
that also accepts `null`, use `optionalFieldOrNull'`. When keeping separate
Aeson instances, check that their field names, required keys, and `null`
handling match the codec. The typed Client helpers always use the codec.

Client collects named codec definitions under the schema's root `$defs` and
uses plain aliases in the schema so Ollama can resolve references. It reserves
the grammar rule names that the converter derives from property paths.
An object with an empty root property name uses a root reference so the
converter keeps the object as the entry point.
Repeated references to the same named definition share an alias. Conflicting
definitions with the same name fail schema preparation. Schema derivation
supports object maps with total text key decoders, including keys of type
`Text`, lazy `Text` and `String`. Generated keys must round-trip through the
key decoder and encoder. The decoded map must retain every key. These checks
reject noncanonical spellings and collisions under custom key equality. Maps
whose keys are JSON values, such as `Map (Int, Int) Text`,
use arrays of key/value pairs in Aeson. For such maps, supply an explicit
array schema with the [explicit schema recipe](#supply-an-explicit-schema).
Constrained object keys also require an explicit schema. Ollama's pinned
b12734 grammar converter ignores `propertyNames`, so a rule for canonical
integer spellings still allows keys such as `"one"` and `"01"` in generated
JSON. For an integer-keyed map, validate the original JSON member names
before constructing the map. Reject duplicate names, noncanonical
spellings such as `"01"` for `"1"`, and values outside the target key type's
range. Decoding directly to `Map Int` can merge distinct names before these
checks run.

Client uses `anyOf` for derived unions because the schema branches can
overlap even when the parsers accept different values. For example, a date
and a time of day both have string schemas. The codec chooses the branch
before Client checks its map keys. A disjoint codec still requires exactly
one branch to decode the generated content.

For repeated property checks, Client can emit a single literal when it
satisfies every check. Intersections that Client cannot reduce to a schema
Ollama's grammar converter can express require a caller-supplied format.

Integer schema derivation supports unbounded codecs and two-sided bounds
within the signed 64-bit range of −2^63 through 2^63−1. Client uses literal
alternatives for values at the edges that the converter would otherwise lose.
The schema and codec accept the same interval. One-sided bounds fail schema
preparation because Ollama's converter can admit values outside the codec's
range. The standard `Word64` codec's maximum exceeds the signed range. Use
a codec with two supported bounds or supply a compatible format through
the [explicit schema recipe](#supply-an-explicit-schema).

For both helpers, a derived JSON Schema `number` with a minimum or maximum
fails preparation. The pinned Ollama grammar converter ignores these bounds.
Unbounded `number` schemas remain available. To enforce a fractional range
at decode time, use an unbounded numeric codec with a validating decoder.
With Autodocodec 0.7, string length bounds in the derived schema fail
preparation because the pinned converter can count JSON escapes as multiple
characters. An exact literal is supported if its codec accepts that literal.
Use an unbounded string codec with a validating decoder to check the decoded
length for other strings.

`InvalidStructuredSchema` means schema preparation failed before admission,
including for unsupported bounds, intersections, conflicting names
or a map codec that needs an explicit schema. It takes precedence over
`ClientClosed` when the schema is invalid and the Client is closed.
`StructuredRequestFailed` carries the original `ClientError`, including for
a malformed Ollama response envelope.
`StructuredContentDecodeFailed` means the request and its envelope succeeded,
but the generated text failed JSON or codec decoding. Duplicate JSON object
members are rejected at every depth, including spellings that differ only in
JSON escaping. Scalar and array results use the same decoder.

The Client's concurrency and overall timeout apply to the admitted
`runSingle` call, including interpreting the HTTP envelope and releasing
the response. Schema preparation and generated-content decoding run outside
that budget. The body byte limit still applies to the whole HTTP response.

The following contributor checks execute the structured recipe against a
loopback fixture. From a Client Git checkout with its locked Stack toolchain:

```bash
(
  set -e
  for option in ${!HSPEC_@}; do unset "$option"; done
  plan=(--stack-yaml stack.yaml --system-ghc --no-install-ghc --lock-file error-on-write)
  stack "${plan[@]}" build ollama-client:test:client-spec --test --no-run-tests --no-copy-bins
  dist=$(stack "${plan[@]}" path --dist-dir)
  "$dist/build/client-spec/client-spec" --ignore-dot-hspec --fail-on=empty \
    --match 'structured output recipe'
)
```

For a Cabal source archive check, run from the unpacked Client archive.
Use the API archive and constraint from
[package selection](public-client-guide.md#select-packages), with
`packages: . ollama-api-0.1.3.0.tar.gz` in the Client source directory.

```bash
(
  for option in ${!HSPEC_@}; do unset "$option"; done
  cabal test ollama-client:test:client-spec --enable-tests --test-show-details=direct \
    --test-options='--ignore-dot-hspec --fail-on=empty --match "structured output recipe"'
)
```

### Supply an explicit schema

For runtime-selected fields, `chatSelectedFields` builds an Aeson object
using the selected keys, checks it with `validateObject`, puts it in
`inferenceFormat` via `SchemaFormat`, and calls `prepareChat` and `runSingle`.
The example decodes the generated object so callers can inspect its fields.
Supply a caller-owned decoder if you also want to enforce their types and
presence locally. For Generate, set `inferenceFormat` in
`generateInferenceOptions` and use `prepareGenerate` and `runSingle`.
For an array of key/value pairs, pass your array schema to `validateObject`
and decode the generated text with the Aeson decoder for the map type.

## Stream an answer

Use `prepareChatStream` with the same `ChatInput` and destination used
for single Chat. The [streaming recipes](../../examples/OllamaExamples.hs)
show both ways to consume the terminal record.

| Recipe | Executor | What to consume |
| --- | --- | --- |
| `live` | `runStream` | Process each `ChatPart` in the progress callback and read the terminal value from `Completed final`. |
| `settle` | `runStreamWithTerminal` | Process each `ChatPart` in the progress callback and consume the terminal value in the terminal handler. `Completed receipt` carries the handler's result. |
| `stopEarly` | `runStream` | Return `Stop` from a progress callback to release the response and get `Stopped`. |

For text, append `chatContent part` for each progress record
and `chatContent (finalMessage final)` for the terminal record. The
terminal record can carry a final delta. Progress callbacks run
sequentially in the calling thread, one record at a time. Client owns the
response through the callbacks and releases it before returning.
`Stop` discards buffered data and skips further reads and callbacks.
Keep text delivered before an early stop or failure marked as partial.
The server may continue processing after Client releases the response.

Next, [handle typed failures](#handle-typed-failures).

## Test a downstream streaming caller offline

Run the fixture from the [offline Chat walkthrough](public-client-guide.md#run-chat-offline).
The [fixture source](../../examples/local-chat/fixture/Main.hs) checks
the wire request and the executable's output and exit status.

| Server reply and callback decision | Output and outcome |
| --- | --- |
| Single HTTP 200 success | `Hello!` |
| Single HTTP 503 | `UnexpectedStatus 503 (ReceivedStatus 503)` with a failing exit status. |
| Single HTTP 200 with invalid JSON | `ProtocolFailed MalformedResponse (ReceivedStatus 200)` with a failing exit status. |
| Stream delivers `Hel`, then a terminal record carrying `lo!`. Callback returns `Continue`. | `Hello!` from the progress and terminal text. |
| The same stream with a callback that returns `Stop`. | `Hel` then `Stopped`. |
| Stream delivers `Hel` then EOF. Callback returns `Continue`. | `Hel` then `IncompleteStream (ReceivedStatus 200)` with a failing exit status. |

## Handle typed failures

Match the executor's `Either ClientError a`. The
[`explainFailure` example](../../examples/OllamaExamples.hs) matches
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

`UnexpectedStatus` reports a status outside the prepared response rules.
Client leaves that response body unread. For the fixture's Chat 503,
surface the status and decide at the application boundary whether to retry.
A malformed body after HTTP 200 instead reaches the API decoder. The Client
returns the redacted `ProtocolFailed MalformedResponse` classification.
For `IncompleteStream` after 200, preserve any already displayed text as
partial and report the failure. Status 200 records what arrived in the
headers. Completion requires the terminal record.
`additionalCleanupFailure` reports the first secondary release
failure if the invocation already has a primary failure.

`ClientError` contains redacted classifications. The application owns any
output or effects already produced by callbacks. Configuration validation
returns `ConfigError`. A failure to open the client scope can raise
`ClientSetupException`. Caller cancellation propagates as an exception
after cleanup.

## Upload a blob

Use `runUpload` with a prepared blob digest and `Bytes` or `Snapshot`.
The [upload recipes](../../examples/OllamaExamples.hs) show both sources.
Use `Bytes` for data in memory and `Snapshot` for a regular file. Client
opens the source once, copies and hashes it into a private, unlinked POSIX
staging file, then sends the verified snapshot. Keep the source stable while
it is being copied. Byte and staging caps apply before dispatch. A digest
mismatch yields `DigestMismatch` with `Unsent`.

The invocation owns the snapshot and the response through cleanup.
A `KnownUpload BlobCreated` outcome still identifies a created blob
if response release later fails. Check the disposition before deciding
whether to repeat an upload.
