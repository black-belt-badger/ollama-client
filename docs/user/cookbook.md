# Client cookbook

Start with the [Chat walkthrough](public-client-guide.md#run-chat-offline). The [shared examples](../../examples/OllamaExamples.hs) use the same public request preparation and scoped execution.

## Test a downstream streaming caller offline

The installed-package consumer in `packaging/consumer/Main.hs` runs the
same streaming Chat recipe against three scripted HTTP responses. Configure
a Client with the fixture's loopback origin and call `Examples.live` just
as you would with a running Ollama server. The server checks the method,
path and decoded JSON body before replying, so changing the prompt, model
or streaming flag breaks the test even if the canned reply still fits.

| Server reply | What the caller observes |
| --- | --- |
| A terminal Chat record immediately | Completion with the final message and zero progress callbacks |
| HTTP 503 | A typed status failure and zero progress callbacks |
| A progress record followed by a terminal record | The callback sees the first text fragment, returns Stop, and the caller receives Stopped |

Run `./tools/verify-release` from the checkout to exercise the consumer
against both installed source archives. The loopback fixture in `test/Fixture.hs`
handles socket setup and HTTP framing. That setup is the cost of checking
the actual wire request. For application-only tests of a verdict parser or
a UI action, passing the Chat operation as an argument can be enough.
These three transport-facing cases use the public Client directly.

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
Use the same name for repeated references to a codec and distinct names for
distinct codecs. Map codecs whose keys encode as JSON object keys work with
schema derivation. Maps whose keys are JSON values, such as `Map (Int, Int) Text`,
use arrays of key/value pairs in Aeson. For such maps, supply an explicit
array schema with the [explicit schema recipe](#supply-an-explicit-schema).
If the codec's object keys must match a format, such as integer strings for
`Map Int Text`, an explicit schema can express that rule with `propertyNames`.

Client uses `anyOf` for derived unions because the schema branches can
overlap even when the parsers accept different values. For example, a date
and a time of day both have string schemas. A disjoint codec still requires
exactly one branch to decode the generated content.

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

`InvalidStructuredSchema` means schema preparation failed before dispatch,
including for unsupported integer bounds, intersections or a map codec with value keys.
`StructuredRequestFailed` carries the original `ClientError`, including for
a malformed Ollama response envelope.
`StructuredContentDecodeFailed` means the request and its envelope succeeded,
but the generated text could not be decoded as your type. The codec parses
the output using its decoding rules. The schema guides generation in Ollama.

Run the recipe with the same setup as the
[offline Chat walkthrough](public-client-guide.md#run-chat-offline).

```sh
stack --stack-yaml stack.yaml --system-ghc --no-install-ghc --lock-file error-on-write test \
  ollama-client:test:client-spec --run-tests --rerun-tests \
  --ta='--match "structured output recipe"'
```

With the paired archives and the Cabal setup from that walkthrough, run:

```sh
cabal test ollama-client:test:client-spec --enable-tests \
  --test-show-details=direct --test-options='--match "structured output recipe"'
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
sequentially. `Stop` skips further reads and callbacks. The server may
continue processing after the client releases the response.

Next, [handle typed failures](#handle-typed-failures).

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

`ClientError` contains redacted classifications. The application owns any
output or effects already produced by callbacks. Configuration validation
returns `ConfigError`. A failure to open the client scope can raise
`ClientSetupException`. Caller cancellation propagates as an exception
after cleanup.

## Upload a blob

Use `runUpload` with a prepared blob digest and `Bytes` or `Snapshot`.
The [upload recipes](../../examples/OllamaExamples.hs) show both sources.
The Client verifies SHA-256 before dispatch. It stages a file through one
private open object on POSIX and unlinks it before copying.
