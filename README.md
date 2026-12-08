# ollama-client

Execute native Ollama operations from Haskell. The [ollama-api](https://github.com/black-belt-badger/ollama-api)
package prepares requests and decodes replies. This library supplies scoped
HTTP and TLS, credential routing, streamed callbacks and verified blob uploads.

## Run Chat offline

Start with the [offline Chat quickstart](manual/README.md#run-chat-offline)
in a Git checkout or an unpacked source archive. Continue in the same guide
to [configure a live server](manual/README.md#configure-a-live-server),
[stream an answer](manual/README.md#stream-an-answer), and
[handle typed failures](manual/README.md#handle-typed-failures).
See [Select packages](manual/README.md#select-packages) when adding the
Client to an application.

Contributors use AI-assisted software engineering (AI4SE) to help implement
and review scoped changes. Humans and assistants use the same commands and
report their verification results in the pull request. The
[contributor workflow](CONTRIBUTING.md) covers assistant setup, tool versions,
[local verification](CONTRIBUTING.md#local-verification) and archive review.

[Client design and operation inventory](design/architecture.md) ·
[Release state](memory/release-state.md) · [Development changelog](CHANGELOG.md) ·
[Security reporting](SECURITY.md) · [MIT licence](LICENSE)
