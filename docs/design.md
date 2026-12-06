# Client design

## Executive summary

A Haskell application should be able to ask Ollama a question, consume a streamed answer or send verified bytes. The package ships a library. The guide and its tests will use the same examples.

## Caller choices

| Task | Proposed behavior |
| --- | --- |
| Single response | Execute a prepared operation. Select its response rule using the actual HTTP status. |
| Streaming | Offer direct return of the final result or a per-call terminal handler. Deliver progress in order, honor early Stop and consume the final delta once. |
| Upload | Accept immutable bytes or make a bounded private snapshot of a caller-supplied file. Verify the digest before sending the same bytes. |

The client owns HTTP/TLS, credential routing, timeouts and cleanup. The pure package owns wire formats, framing and status-specific interpreters. A model-catalog caller can select any supported projection and use the same single-response executor. The API dependency baseline is [5e151d2](https://github.com/black-belt-badger/ollama-api/tree/5e151d271fd0251f53ce497c2bef23dd9cc4680e).

## Design and delivery record

Existing planning issues retain their discussion and sub-issue history. Link new Client decisions back to the relevant issue.

- [Public signatures and decisions](https://github.com/black-belt-badger/ollama-api/issues/30)
- [Single calls, streaming and cancellation](https://github.com/black-belt-badger/ollama-api/issues/31)
- [Upload source ownership](https://github.com/black-belt-badger/ollama-api/issues/32)
- [Examples, package acceptance and review](https://github.com/black-belt-badger/ollama-api/issues/33)

Before implementation, review lifetime, identity and error precedence. Deliver user examples alongside features. Run those examples with Hspec, exercise invariants with QuickCheck and verify them against an installation from the source archive. Publication has its own [release decision](https://github.com/black-belt-badger/ollama-api/issues/25).
