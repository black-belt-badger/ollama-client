# When the stream reader stops

Run the [stream check](../../tools/check-stream) from a Git checkout
on Linux x86-64 with Stack 3.11.1, GHC 9.10.3, Java 21, curl and tar.

```sh
./tools/check-stream
```

The first run downloads [Quint 0.35.1](https://github.com/quint-co/quint/releases/tag/v0.35.1)
and [Apalache 0.62.4](https://github.com/apalache-mc/apalache/releases/tag/v0.62.4)
into the XDG cache (normally `~/.cache/quint-tlc`). For offline use, point `QUINT_TOOLS_DIR`
at a directory containing both release assets, `quint-linux-amd64` and
`apalache.tgz`. The runner checks both SHA-256 digests on every run.
Quint compiles [Stream.qnt](Stream.qnt) to temporary TLA+ through
Apalache over loopback. Apalache's pinned archive supplies the TLC
explicit-state checker. Only the separate [CI job](../../.github/workflows/ci.yml)
needs these tools. They stay outside the Haskell package and its build.

The [tools-only Stack project](../../tools/stream/stack.yaml) pins
[`quint-tlc` at `1123271`](https://github.com/black-belt-badger/haskell-verification-tools/tree/11232715bd78db23b829c31a31bfcd56319689dd/quint-tlc).
The Stream model and its witness assertions live in this repository.

## Bounds and assumptions

The model starts at [readRecords](../../src/Ollama/Native/Client/Stream.hs)
with a successful response and a selected decoder. It enumerates zero
through three records. Each record is blank, progress returning Continue
or Stop, terminal, malformed, or oversized. For each history it tries
every partition into nonempty chunks at record boundaries. The last
record can lack LF. An oversized record already fails while framing
the chunk, so its LF makes no difference and gets one case.

There are 1,728 inputs. The empty stream contributes one. For each length
`n` from 1 to 3 there are `6^(n-1)` prefixes, 11 final record choices
including LF variants, and `2^(n-1)` partitions. The third record allows
a buffered tail and an unread chunk to coexist.

- `requestChunk` moves one unread chunk into the buffer. With no chunks
  left, a read observes EOF. An unterminated last record waits in the
  buffer until that read, as in `finishFraming`.
- `consume` takes one record. Oversized input fails before decoding,
  blanks are skipped and malformed input fails during decoding.
  A progress decision and a terminal callback each run synchronously
  with their decode. The event log keeps their order.
- Only a finished reader can repeat the same state. The buffer and
  unread chunks remain visible there so the traces show what was skipped.
  Callbacks return normally and response release succeeds.

This model abstracts away the byte limit, UTF-8, JSON, arbitrary splits
inside records, terminal payloads, transport failures, cancellation,
deadlines, callback exceptions and cleanup failures. The offline Haskell
suite exercises concrete examples. Neither check proves equivalence between
the implementation and the model.

## Properties and corresponding tests

Use `--match='controlled stream reader'` with the
[focused checks](../../CONTRIBUTING.md#focused-checks) to run the
[Hspec examples](../../test/StreamSpec.hs). The reader counts calls,
including the empty chunk that signals EOF. A handler fails on terminal
entry after Stop. The tests observe bad decodes through their failures,
without instrumenting the pure decoder.

| Model check | What must happen | Controlled reader example |
| --- | --- | --- |
| `noLaterWork`, `exclusive`, `noBufferedStop` | Stop yields only Stopped. No read, decode or callback follows it, even with a terminal buffered and another chunk unread. | “stops before inspecting buffered terminal, malformed and oversized records” |
| `noLaterWork`, `exclusive`, `noCompletion` | A terminal invokes Final once and yields Completed. A buffered malformed record and an unread chunk stay untouched. | “delivers a terminal-only stream once…” and “rejects malformed input before a terminal…” |
| `outcome`, `noMalformed` | The first decisive record fixes the result. Moving the malformed record before the terminal causes MalformedResponse. Oversized blanks fail before decoding. | “rejects malformed input before a terminal…” and “enforces frame limits before skipping blanks…” |
| `outcome`, `noIncomplete`, `noResidual` | Continue followed by EOF yields IncompleteStream. A final residual gets one chance to stop, complete or fail before that decision. | “considers unterminated progress and malformed residuals…” and “preserves results and incomplete EOF across bounded UTF-8/CRLF partitions” |

The checker derives the expected result and decode and progress counts
from the immutable history, independently of the remaining chunks.
The full search must exhaust 6,471 distinct states with an empty queue.
Review changes in coverage before updating those counts.

The five denied observations from `noBufferedStop` through `noResidual`
must each produce a trace of the ordinary reader. For the negative
control, `faultyStep` permits processing a buffered terminal after Stop.
Checking `noLaterWork` alone must yield `Read, Decode, Stop, Decode, Final`.
The last transition must remove that terminal from the buffer without
reading a chunk. Every required trace needs TLC exit 12, the named
invariant violation and the expected events and result. Missing coverage,
timeouts, compilation failures and unrelated errors fail the run.

The command prints the revision, coverage and JSON states. TLC uses one worker, seed 1 and fingerprint index 0 for replay.
