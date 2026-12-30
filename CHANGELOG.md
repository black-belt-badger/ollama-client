# Changelog

## 0.1.1.0

- Structured Chat and Generate now support Autodocodec 0.7 with
  autodocodec-schema 0.2.0.2 or later in the 0.2 series. Cabal selects
  the matching pair automatically. Autodocodec 0.5 remains supported
  with autodocodec-schema 0.2.0.1.
- Client rejects derived string length bounds before sending a request
  because the pinned grammar converter can miscount JSON escapes.
  An exact string literal is supported when its full codec accepts it.
- LTS 24.67 with GHC 9.10.3 remains the default. The opt-in LTS 25.3
  plan exercises Autodocodec 0.7 with GHC 9.12.5.

## 0.1.0.0

The first Hackage release establishes the public compatibility baseline for
`ollama-client`.

- Paired Client with Ollama API 0.1.3.0's single-reply checks for Chat and
  Generate.
- Require validity-containers and validity-text versions compatible with the
  structured-output dependencies and the UTF-8 representation in text 2.
- Repaired instance attribution links in the Hackage documentation archive.
- Rejected bounds on derived JSON Schema `number` types before dispatching
  structured Chat or Generate.
- Recorded maintainer contact, shipped release documentation and bounded
  the paired API dependency and test tools.
- Require the X.509 fixes for HSEC-2026-0008, HSEC-2026-0016 and
  HSEC-2026-0019 in Cabal and all six Stack plans.
- Organized the user manual, architecture and contributor guidance, and
  verified that both source archives include the relocated documents.
- Linked README and Haddock readers to the offline Chat quickstart and to
  live configuration, streaming and typed failure examples.
- Shipped a downstream Cabal Chat app with runtime model selection. Its
  offline fixture checks successful replies, HTTP 503, intentional stop and
  premature stream EOF against the installed library. The fixture also
  distinguishes a selected decoder's malformed body from a rejected status.
- Refresh the six Stack plans to the integrated API guide revision. The
  API pin keeps the same prepared contracts and runtime dependencies.
- Added type-derived schemas and typed content decoding for single Chat and
  Generate, with separate request and generated-content failures.

- Added scoped HTTP/TLS execution for prepared single, streaming and blob
  upload operations. `Ollama.Native.Client` replaces the empty bootstrap module.
- Added explicit local and cloud credential routing, redacted failure results,
  bounded reads, deadlines and callback stop and cancellation behavior.
- Added digest verification for byte and file uploads, with bounded staging.
- Shipped public examples and tested them against independent Stack and Cabal
  source archive installs. Added offline coverage and six Linux compiler plans.
