# Past

## A scoped executor for the native API

Client authors needed to make the same prepared native requests they could
already exercise offline with Ollama API. The project provided a reusable
HTTP executor with explicit account selection, time limits and streaming
callbacks. Application authors retained model selection, credential storage
and the decision to replay a request. Typed failures tell them when the Client
knows the remote outcome, including an upload that succeeded before cleanup
failed. [Design review](https://github.com/black-belt-badger/ollama-client/issues/8) · [Implementation PR](https://github.com/black-belt-badger/ollama-client/pull/32)

## Readers test what they receive

A successful checkout build could conceal a missing guide or an example that
needed access to private modules. The project checks source distributions and
builds an independent downstream example against their installed libraries.
The first shared Chat walkthrough made it possible to see a reply and a typed
failure without an Ollama process, downloaded model or credentials.
[Archive verification PR](https://github.com/black-belt-badger/ollama-client/pull/35) · [Offline walkthrough PR](https://github.com/black-belt-badger/ollama-client/pull/39)

## Pairing with the finished API

The pinned API changed to the completed development revision while keeping the
API package version. Client reconciled the request inventory and checked
checkout tests, both archive consumers and their documentation on six
compilers. That established a baseline for the Demo work. Comprehensive live
coverage and the choice of release candidates remained part of the coordinated
release. [Compatibility issue](https://github.com/black-belt-badger/ollama-client/issues/41) · [Verification run](https://github.com/black-belt-badger/ollama-client/actions/runs/48141717058) · [Release decisions](https://github.com/black-belt-badger/ollama-api/issues/25)

## Contributor and documentation parity

Earlier work added shared instructions and provider entry points using the
Areion layout. Client #36 then called for the full Ollama API contributor
setup, Markdown documentation hierarchy and release tooling. The reader
journey from Client #37 belongs to that same change. The task ends at review
and retains the offline and installed-consumer checks.
[Earlier contributor workflow](https://github.com/black-belt-badger/ollama-client/pull/38) · [Parity issue](https://github.com/black-belt-badger/ollama-client/issues/36)

## Codecs for structured output

Client #23 uses `autodocodec` for the caller's result codec and
`autodocodec-schema` to render that codec as JSON Schema. Both are in the
locked LTS snapshot. This lets the schema and the Aeson decoder share key
names and omission rules. The pure API already accepts a checked schema
object and retains its existing dependency and request contract. Client
composes that contract with `runSingle` and decodes the caller's result
after the Ollama envelope has been accepted.
[Client #23](https://github.com/black-belt-badger/ollama-client/issues/23) · [Autodocodec](https://hackage-content.haskell.org/package/autodocodec-0.5.0.0) · [Snapshot](https://www.stackage.org/lts-24.67/package/autodocodec-schema-0.2.0.1)

`openapi3` has generic derivation and `fromAesonOptions` for field renames.
Its schema model targets OpenAPI 3.0, so using it here would also require
handling OpenAPI's `nullable` and reference conventions. `jsonschema`
emits JSON Schema directly, but version 0.3.0.1 requires `base >= 4.18`
and its documented generic record strategy marks every field required.
[OpenAPI schema API](https://hackage-content.haskell.org/package/openapi3-3.2.4/docs/Data-OpenApi-Schema.html) · [jsonschema](https://hackage-content.haskell.org/package/jsonschema-0.3.0.1)

For runtime-selected fields, the `ollama-haskell` builder accumulates
properties and a required-key list. The Client recipe can construct those
two entries from the selected keys with Aeson and pass the result to the
existing `SchemaFormat`. This keeps arbitrary schema keywords available to
callers and avoids maintaining a second schema data model for this use case.
[Client #30](https://github.com/black-belt-badger/ollama-client/issues/30) · [Reference builder](https://hackage-content.haskell.org/package/ollama-haskell-0.4.3.0/docs/Ollama-Types-Format-SchemaBuilder.html)

Review found that the schema interpreter rendered value-key maps as objects
and emitted root-relative references to definitions inside subschemas.
Client now rejects value-key map codecs before dispatch and collects named
definitions at the schema root. The explicit schema path can describe the
array of pairs used by Aeson for value-key maps.
[JSON Schema type validation](https://json-schema.org/draft/2020-12/json-schema-validation#name-type) · [Reference resolution](https://json-schema.org/draft/2020-12/json-schema-core#name-direct-references-with-ref)

Installed-package review also found that the date and time-of-day codecs
both render as strings. Their disjoint union produced a `oneOf` that
rejected every string. Client renders derived unions with `anyOf` and the
codec retains its exactly-one rule during decoding.
[JSON Schema applicators](https://json-schema.org/draft/2020-12/json-schema-core#name-keywords-for-applying-subsc)

A discriminator that the branch codec also checks can appear twice in the
renderer's `required` array. Client began deduplicating required names in
rendered schemas while preserving the discriminator and literal values.
[JSON Schema required keys](https://json-schema.org/draft/2020-12/json-schema-validation#name-required)

A later wire probe showed that the renderer also kept only the last check
on a property. Client initially combined those checks at the property with
`allOf` and emitted each required name once when building the schema.
[JSON Schema conjunctions](https://json-schema.org/draft/2020-12/json-schema-core#name-allof)

Ollama's bundled grammar converter produced an empty object for the
intersection of a string and a string literal. Client now emits the literal
when it satisfies every check and rejects unsupported intersections before
dispatch. The offline converter probe checks both field orders.

The converter also looks up definition keys by the literal reference token.
Client gives named codecs stable plain aliases for both the root definitions
and references, including recursive references. The converter probe covers
Chat and Generate schemas for a codec name containing pointer escapes.

Later converter probes showed that a plain definition ID can still collide
with a grammar rule derived from a property path. Client now reserves those
names before allocating IDs. Ollama's converter also reads integer bounds
as signed 64-bit values. Client rejects derived bounds outside that range
before dispatch, and the offline tests cover a narrower `Word64` codec.
[Bundled converter source](https://github.com/ggml-org/llama.cpp/blob/b12257/common/json-schema-to-grammar.cpp)

The converter also uses its `root` rule for an empty property path. Client
wraps affected root objects in a reference so the entry point retains the
object grammar. The converter reserves the signed integer extremes as missing
bounds and can reach the same sentinel by negating a lower bound. Client
renders those edge values as literals alongside the remaining finite interval.
Client initially rejected one-sided bounds with magnitudes of 10^15 or
greater because the converter uses a fixed digit budget. Later probes showed
that the converter also drops zeros for small one-sided bounds. For example,
it admitted 110 for a minimum of 1010 and excluded 1010. Client now rejects
all one-sided integer bounds before dispatch.

## First Hackage release

[Client #45](https://github.com/black-belt-badger/ollama-client/issues/45#issuecomment-8000079908)
superseded the pre-release availability check. The annotated tag
[`v0.1.0.0`](https://github.com/black-belt-badger/ollama-client/tree/v0.1.0.0)
identifies commit [`5ae4cdf13c9db6b8bcf633b700b58c2f6c2d4728`](https://github.com/black-belt-badger/ollama-client/commit/5ae4cdf13c9db6b8bcf633b700b58c2f6c2d4728).
The [published source](https://hackage.haskell.org/package/ollama-client-0.1.0.0/ollama-client-0.1.0.0.tar.gz)
has SHA-256 `edac0535f44b612b598120916f911c9de9d4bbbf6c1ad810a0856437e94272dd`.
The [documentation follow-up](https://github.com/black-belt-badger/ollama-client/issues/45#issuecomment-8000295887)
confirmed the permanent Haddock. Later checkouts can retain this version
while producing different archives.
