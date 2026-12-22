# Present

Integration baseline: Client
[`a42f442e8ab5d15edf90c28dab2a04b889da3c19`](https://github.com/black-belt-badger/ollama-client/commit/a42f442e8ab5d15edf90c28dab2a04b889da3c19).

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

Development Client `0.1.0.0` requires `ollama-api ^>= 0.1.3.0`. All six
Stack plans lock [API `9b4e5e97fd412a509f220952497641b76fb0780c`](https://github.com/black-belt-badger/ollama-api/tree/9b4e5e97fd412a509f220952497641b76fb0780c)
for development and local archive verification. The API's historical
[GitHub release `v0.1.2.0`](https://github.com/black-belt-badger/ollama-api/releases/tag/v0.1.2.0)
points to earlier source at `7ae3f6960228edb0bfdff87c26614ed2937964bf`.

## What contributors must verify

Support six locked Linux GHC plans from 9.2.8 through 9.12.4, with 9.10.3 as
the default. Keep shipped examples runnable offline from each source archive.
Run the seeded checkout and extracted tests and the independent installed
consumer. Check package contents, installed visibility, and Haddock and guide
navigation. [Local verification](../CONTRIBUTING.md#local-verification)

The [downstream Cabal quickstart](../examples/local-chat/README.md) and
execution guides from Client #89 and #90 are pending delivery. The release
verifier builds the quickstart against the registered packages and checks its
offline transcript. Live local-model evidence is collected separately.

[Client PR #42](https://github.com/black-belt-badger/ollama-client/pull/42)
integrated the earlier API development pin. Its [PR CI](https://github.com/black-belt-badger/ollama-client/actions/runs/48141717058)
passed all six compiler plans separately on the PR head
`d62147d544af478d0ea2f601f0e752767c59f4f4` and GitHub's proposed merge
`4d8043541ab4261d17261472d03cf8ce13eed7ff` (both tree
`3fe20f65032de5d764de0ddfd5536d0b89fbfaf2`).
The offline inventory covers 46 prepared builders and 57 permitted
builder/destination pairs, plus the local Embed extensions branch.
[Background](past.md#pairing-with-the-finished-api)

## Release decisions still open

[API #25](https://github.com/black-belt-badger/ollama-api/issues/25) owns the
first coordinated Hackage release. The final versions, exact paired candidates,
compatibility and solver review, and approvals for upload and publication
remain release gates. API `0.1.3.0` is confirmed for first Hackage publication. The archived observation
on 8 December 2026 UTC recorded HTTP 404 for both public Hackage package
endpoints. Consult the channel before reporting availability. Live endpoint
coverage belongs to Demo #3, as recorded in API #25.
