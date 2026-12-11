# Changelog

## 0.1.0.0

The first Hackage release establishes the public compatibility baseline for
`ollama-client`.

- Paired Client with Ollama API 0.1.3.0's single-reply checks for Chat and
  Generate.
- Repaired instance attribution links in the Hackage documentation archive.
- Rejected bounds on derived JSON Schema `number` types before dispatching
  structured Chat or Generate.
- Recorded maintainer contact, shipped release documentation and bounded
  the paired API dependency and test tools.
- Extended the TLS and certificate-store bounds to admit the X.509 name
  constraints fixes. Documented the minimum fixed versions for Cabal
  consumers.
- Organized the user manual, architecture and contributor guidance, and
  verified that both source archives include the relocated documents.
- Linked README and Haddock readers to the offline Chat quickstart and to
  live configuration, streaming and typed failure examples.
- Added type-derived schemas and typed content decoding for single Chat and
  Generate, with separate request and generated-content failures.

- Added scoped HTTP/TLS execution for prepared single, streaming and blob
  upload operations. `Ollama.Native.Client` replaces the empty bootstrap module.
- Added explicit local and cloud credential routing, redacted failure results,
  bounded reads, deadlines and callback stop and cancellation behavior.
- Added digest verification for byte and file uploads, with bounded staging.
- Shipped public examples and tested them against independent Stack and Cabal
  source archive installs. Added offline coverage and six Linux compiler plans.
