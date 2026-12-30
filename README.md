# ollama-client

Execute native Ollama operations from Haskell. The [ollama-api](https://github.com/black-belt-badger/ollama-api)
package prepares requests and decodes replies. This library supplies scoped
HTTP and TLS, credential routing, streamed callbacks and verified blob uploads.

To read the manual offline, open `docs/user/README.md` in the unpacked source archive.

- [User manual](https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/docs/user/README.md)
- [Run Chat offline](https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/docs/user/public-client-guide.md#run-chat-offline) with the [complete Cabal app](https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/examples/local-chat/README.md).
- [Configure a live server](https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/docs/user/public-client-guide.md#configure-a-live-server), [stream an answer](https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/docs/user/cookbook.md#stream-an-answer) and [handle typed failures](https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/docs/user/cookbook.md#handle-typed-failures).
- [Documentation index](https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/docs/README.md) and [contributor workflow](https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/CONTRIBUTING.md).

## Verified compiler compatibility

Client CI covers Linux with locked Stack plans for GHC 9.2.8, 9.4.8, 9.6.7,
9.8.4, 9.10.3, 9.12.4 and 9.12.5. GHC 9.12.5 uses the
[opt-in LTS 25.3 plan](https://github.com/black-belt-badger/ollama-client/blob/main/CONTRIBUTING.md#lts-253-compatibility)
for the current checkout. The default development plan uses LTS 24.67
and GHC 9.10.3.
Client 0.1.1.0 supports Autodocodec 0.5 on the default plan and 0.7 on
the opt-in plan. See [published Client versions](https://hackage.haskell.org/package/ollama-client)
and check the [current development plans and release status](https://github.com/black-belt-badger/ollama-client/blob/main/.agents/present.md).

[Development changelog](https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/CHANGELOG.md) · [Security reporting](https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/SECURITY.md) · [MIT licence](https://github.com/black-belt-badger/ollama-client/blob/29bafd160ebee02b8ef1e19b397b83e898f95d49/LICENSE)
