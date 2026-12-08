# Haskell conventions

- Clarity over cleverness; two-space indentation; no tabs or trailing whitespace.
- Explicit top-level signatures and library export lists; coherent module roles.
- Small APIs, validated domain constructors and typed failures using Either or Maybe.
- Avoid partial functions on untrusted inputs; preserve contracts unless explicitly changing them.
- Separate pure algorithms and domain logic from model calls, effects, storage and credentials.
- Specify units, shapes, numerical domains and assumptions where applicable.
- Do not assert floating-point algebraic laws without addressing rounding and nonfinite values.
- Add deterministic regression and negative cases; use property tests for meaningful laws.
- Introduce dependencies and abstractions only for a concrete research or engineering need.
- Hpack package.yaml is authoritative; do not hand-edit generated Cabal metadata.
- Preserve formatting and avoid unrelated refactoring. All compiler warnings are errors under the configured strict flags.