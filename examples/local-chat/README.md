# Run the Ollama Chat application

Copy this directory into a fresh downstream workspace. It contains the
[application](Main.hs), the [Cabal package](ollama-client-quickstart.cabal)
and the [loopback fixture](fixture/Main.hs).

For a source archive rehearsal, place the matching
`ollama-api-0.1.3.0.tar.gz` and `ollama-client-0.1.0.0.tar.gz` beside the
Cabal file. Create `cabal.project` in the same directory.

```cabal
packages: . ollama-api-0.1.3.0.tar.gz ollama-client-0.1.0.0.tar.gz
```

With GHC and cabal-install on your path, build and run the two executables.
Dependency resolution may need a package index and downloads. The fixture
itself only uses ephemeral loopback ports.

```sh
cabal build exe:ollama-chat exe:ollama-chat-fixture
"$(cabal list-bin exe:ollama-chat-fixture)" "$(cabal list-bin exe:ollama-chat)"
```

The fixture checks the method, path, model, prompt, streaming flag, exit
status and both output streams. It replays single success, HTTP 503,
malformed JSON after HTTP 200, normal stream completion, intentional
`Stop`, and `Continue` followed by
EOF before the terminal record. Its transcript is:

```text
Hello!
UnexpectedStatus 503 (ReceivedStatus 503)
ProtocolFailed MalformedResponse (ReceivedStatus 200)
Hello!
Hel
Stopped
Hel
IncompleteStream (ReceivedStatus 200)
```

The deliberate failures exit nonzero and report to standard error. The
fixture exits successfully when every case matches.

For live Chat, start a local Ollama server on `127.0.0.1:11434`, then use
`ollama list` to choose an installed Chat model. Pass its exact name at
runtime. This runs the same `ask` function as the single-response fixture.

```sh
cabal run exe:ollama-chat -- chat qwen3:0.6b
```

The prompt is `Say hello`. Expect one line of model-dependent text, for
example `Hello! How can I help you today?`. The default origin needs no
credentials. Pass an explicit origin after the model to use an alternate
server, or use `stream` for incremental text and `stop` to stop after the
first progress record.
