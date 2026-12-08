# Client cookbook

Start with the [Chat walkthrough](public-client-guide.md#run-chat-offline). The [shared examples](../../examples/OllamaExamples.hs) use the same public request preparation and scoped execution.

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
