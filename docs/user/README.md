# Ollama Client user manual

Ollama Client executes prepared native Ollama operations over HTTP and
TLS. Ollama API builds requests and supplies response decoders. Your
application chooses models, manages credentials and decides how to use
results or retry an operation.

1. [Run Chat offline](public-client-guide.md#run-chat-offline) with the
   [complete Cabal application](../../examples/local-chat/README.md) and a loopback fixture.
2. [Run the same application with Ollama](public-client-guide.md#configure-a-live-server).
3. [Choose an executor](public-client-guide.md#choose-an-executor) and configure
   [origins and credentials](public-client-guide.md#choose-origins-and-credentials),
   [scope](public-client-guide.md#manage-client-scope), and
   [deadlines and cancellation](public-client-guide.md#set-deadlines-and-cancel).
4. [Stream an answer](cookbook.md#stream-an-answer),
   [handle typed failures](cookbook.md#handle-typed-failures), or
   [upload a blob](cookbook.md#upload-a-blob).
5. [Decode generated JSON](cookbook.md#decode-structured-output) into your own result type.

[Select packages](public-client-guide.md#select-packages) for checkout,
archive and index setup. The [runnable recipes](../../examples/OllamaExamples.hs)
use public imports and are exercised against the installed library.
