# Python usage

Use Haskell and Bash for repository tooling. The Client maintainer owns the
[zero baseline](../../.python-guard.jsonl) for [Client #115](https://github.com/black-belt-badger/ollama-client/issues/115)
under [Arkalos #112](https://github.com/black-belt-badger/arkalos/issues/112).
There are no approved peers, historical entries or other exceptions.

| Phase | Caller and evidence | Required Python launches |
| --- | --- | ---: |
| Bootstrap and checkout | Hpack, Stack and the seeded Client tests through `tools/verify-release` | 0 |
| Stream | `tools/check-stream` uses the pinned Quint binary, Apalache and TLC on Java | 0 |
| Packaging | Stack and Cabal generate separate source archives. Both must contain zero Python files and calls. | 0 |
| Installed examples | The installed consumer and the offline Chat fixture exercise the registered Client and API units | 0 |

A runner image may supply an interpreter. References to upstream SDKs and
the guard's inert negative fixtures do not make it a project dependency.
The optional grammar probe builds with C++ and the default merge and main
jobs enable it. Review this inventory when changing CI, a launcher, a tool
pin, package membership or an installed example. Follow the
[focused check and tracing guidance](../../CONTRIBUTING.md#check-the-python-inventory).
