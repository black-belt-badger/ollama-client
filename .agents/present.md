# Present

## Published Client and API selection

- **Published package.** [Client 0.1.0.0](https://hackage.haskell.org/package/ollama-client-0.1.0.0)
  is available on Hackage with [Haddock](https://hackage.haskell.org/package/ollama-client-0.1.0.0/docs/Ollama-Native-Client.html).
  [Client #45](https://github.com/black-belt-badger/ollama-client/issues/45)
  records the [release source](past.md#first-hackage-release) and a downstream
  build with [API 0.1.3.0](https://hackage.haskell.org/package/ollama-api-0.1.3.0).
  The declared API range is `>= 0.1.3.0 && < 0.2`.
- **Release candidate.** Client 0.1.1.0 is under review in
  [#122](https://github.com/black-belt-badger/ollama-client/issues/122). All seven Stack plans
  select `ollama-api` 0.1.3.0 from
  [Git revision `fb718dbacd25f9a1ae3507c7bc15da5aafd61962`](https://github.com/black-belt-badger/ollama-api/tree/fb718dbacd25f9a1ae3507c7bc15da5aafd61962).
  The [release verifier](../CONTRIBUTING.md#local-verification) builds its
  installed Client and Chat consumer against that snapshot's API unit.
- **Downstream candidate.** A separate Cabal build can select different
  sources at the same versions. [Check the resolved plan](../CONTRIBUTING.md#check-a-downstream-candidate)
  against the intended pair of archives before attributing results to them.
  Publication requires separate owner approval. See the
  [coordinated release decisions](https://github.com/black-belt-badger/ollama-api/issues/25).

## What callers can rely on

The public module `Ollama.Native.Client` executes the prepared native API
through a scoped client. Keep destination and credential routing explicit,
requests bounded and free of automatic retries, and failure classifications
redacted. Preserve ordered progress callbacks, one delivery of terminal
content and digest verification before uploads. Application code owns replay,
model choice, credential storage and effects already produced by callbacks.
[Architecture and operation inventory](../docs/developer/architecture/README.md) · [User manual](../docs/user/README.md)

[Client #23](https://github.com/black-belt-badger/ollama-client/issues/23)
adds single Chat and Generate helpers that derive the request schema and
decode the generated content with the caller's `HasCodec` instance. Request
failures retain the original `ClientError`. Named codec definitions use plain
aliases at the schema root that avoid property-derived grammar rules.
A root object with an empty property name uses a collision-aware reference
to preserve its grammar entry point. Conflicting named definitions fail
schema preparation. Only definitions reachable from the emitted schema are
rendered. Generated JSON must use unique member names, including
in nested or ignored content. Two-sided integer bounds fit the signed 64-bit range,
with literal alternatives at its edges. Unbounded integer codecs remain
available. One-sided integer bounds fail schema preparation before dispatch.
Bounds on a derived JSON Schema `number` fail preparation before dispatch
because the pinned grammar converter ignores them. Both helpers still
support unbounded `number` schemas and validate generated content with the codec.
With Autodocodec 0.7, derived string length bounds also fail preparation
before dispatch. The pinned grammar converter can miscount JSON escapes.
An exact literal can replace the bounds when its codec accepts that literal.
Repeated property checks can use a literal that satisfies all their
constraints, with each required key emitted once. Literal checks preserve
nested disjoint choices and evaluate named branches against the literal.
A branch whose input shape cannot match fails without following its
references. If the codec would revisit a named branch on the same input,
the literal proof fails before dispatch. Fields and unions are checked in
decoder order. Recursion into a smaller value can continue.
Unsupported intersections fail before dispatch. Derived unions use `anyOf`.
Disjoint codecs still require exactly one successful decode. The codec
selects the branch before Client applies map key checks to a repeated
literal or to generated content. Object maps with
total text key decoders require a lossless round trip for each generated
key and reject collisions under the map's key equality. Maps with value
keys or partial object key decoders require explicit `SchemaFormat`,
which also handles runtime-selected fields. Schema derivation and generated
content decoding sit outside Client admission and the invocation timeout.
The [structured-output follow-up](https://github.com/black-belt-badger/ollama-client/issues/60)
shipped in [PR #70](https://github.com/black-belt-badger/ollama-client/pull/70).
[Structured output recipe](../docs/user/cookbook.md#decode-structured-output)

## What contributors must verify

Support seven locked Linux GHC plans from 9.2.8 through 9.12.5, with 9.10.3 as
the default. Keep shipped examples runnable offline from each source archive.
Run the seeded checkout and extracted tests and the independent installed
consumer. Check package contents, installed visibility, and Haddock and guide
navigation. [Local verification](../CONTRIBUTING.md#local-verification)

Keep the [Python inventory](../CONTRIBUTING.md#check-the-python-inventory)
empty for tracked files and both source distributions. The default release
check uses an independent, locked Stack project to enforce this policy.

The [stream reader check](../CONTRIBUTING.md#check-the-stream-reader-model)
explores bounded record histories in Quint and TLC. Keep the buffered
terminal fault detectable and replay the controlled Haskell reader examples.

The [downstream Cabal quickstart](../examples/local-chat/README.md) and
execution guides from Client #89 and #90 landed in PR #92. The release
verifier builds the quickstart against the registered packages and checks its
offline transcript. Live local-model evidence is collected separately.

The offline inventory covers 46 prepared builders and 57 permitted
builder/destination pairs, plus the local Embed extensions branch.
[Background](past.md#pairing-with-the-finished-api)
