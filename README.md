# ollama-client

Execute native Ollama operations from Haskell. The [ollama-api](https://github.com/black-belt-badger/ollama-api)
package prepares requests and decodes replies. This library supplies scoped
HTTP and TLS, credential routing, streamed callbacks and verified blob uploads.

- [User manual](docs/user/README.md)
- [Run Chat offline](docs/user/public-client-guide.md#run-chat-offline) with the [complete Cabal app](examples/local-chat/README.md).
- [Configure a live server](docs/user/public-client-guide.md#configure-a-live-server), [stream an answer](docs/user/cookbook.md#stream-an-answer) and [handle typed failures](docs/user/cookbook.md#handle-typed-failures).
- [Documentation index](docs/README.md) and [contributor workflow](CONTRIBUTING.md).

## Verified compiler compatibility

Client CI covers Linux with locked Stack plans for GHC 9.2.8, 9.4.8, 9.6.7,
9.8.4, 9.10.3 and 9.12.4. The default development plan uses GHC 9.10.3.
See [present](.agents/present.md) for the tested baseline and release status.

[Development changelog](CHANGELOG.md) · [Security reporting](SECURITY.md) · [MIT licence](LICENSE)
