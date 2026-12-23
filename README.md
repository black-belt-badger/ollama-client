# ollama-client

Execute native Ollama operations from Haskell. The [ollama-api](https://github.com/black-belt-badger/ollama-api)
package prepares requests and decodes replies. This library supplies scoped
HTTP and TLS, credential routing, streamed callbacks and verified blob uploads.

To read the manual offline, open `docs/user/README.md` in the unpacked source archive.

- [User manual](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/docs/user/README.md)
- [Run Chat offline](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/docs/user/public-client-guide.md#run-chat-offline) with the [complete Cabal app](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/examples/local-chat/README.md).
- [Configure a live server](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/docs/user/public-client-guide.md#configure-a-live-server), [stream an answer](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/docs/user/cookbook.md#stream-an-answer) and [handle typed failures](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/docs/user/cookbook.md#handle-typed-failures).
- [Documentation index](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/docs/README.md) and [contributor workflow](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/CONTRIBUTING.md).

## Verified compiler compatibility

Client CI covers Linux with locked Stack plans for GHC 9.2.8, 9.4.8, 9.6.7,
9.8.4, 9.10.3 and 9.12.4. The default development plan uses GHC 9.10.3.
See [present](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/.agents/present.md) for the tested baseline and release status.

[Development changelog](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/CHANGELOG.md) · [Security reporting](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/SECURITY.md) · [MIT licence](https://github.com/black-belt-badger/ollama-client/blob/5edb86d8d272cdf19d2508658ba8fc916d0193ba/LICENSE)
