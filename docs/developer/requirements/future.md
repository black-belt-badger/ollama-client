# Future requirements

These proposals guide design within the accepted scope. Implementation requires
a separate maintainer decision.

- Application authors who need configuration from the environment should be
  able to validate it and diagnose invalid inputs without exposing bearer
  values. [Client #29](https://github.com/black-belt-badger/ollama-client/issues/29)
- Application authors using structured outputs should be able to supply a
  schema and interpret the typed result in an offline example. The API shape
  and how schemas are constructed remain open. [Client #23](https://github.com/black-belt-badger/ollama-client/issues/23) · [Client #30](https://github.com/black-belt-badger/ollama-client/issues/30)
- Pilot Easy Approach to Requirements Syntax (EARS) on one existing lifecycle
  requirement. Compare a stimulus-response statement and its link to an offline
  test with the existing prose. Use the result to decide whether the format
  improves traceability. One candidate statement is “When a caller invokes
  an operation on a closed Client, the executor shall report `ClientClosed`
  with phase `Admission` and outcome `Unsent`.” The existing scoped-client
  tests in `test/ClientSpec.hs` provide the comparison.
  The documentation standard defers the pilot to separately scoped work. [API #84](https://github.com/black-belt-badger/ollama-api/issues/84)
