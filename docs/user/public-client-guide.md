# Prepare and execute a native request

[User manual](README.md) · [Cookbook](cookbook.md)

## Run Chat offline

Run the Chat recipe against a loopback HTTP fixture. You need a build
toolchain and its dependencies. The example uses its own loopback port and
needs no Ollama process, downloaded model or credentials.

From the root of a Git checkout, use the locked default plan with
GHC 9.10.3, Stack 3.11.1 and Hpack 0.39.6 on your path. The first run may
download build dependencies. These commands use Bash and clear inherited
Hspec settings for the recipe.

```bash
(
  set -e
  for option in ${!HSPEC_@}; do unset "$option"; done
  plan=(--stack-yaml stack.yaml --system-ghc --no-install-ghc --lock-file error-on-write)
  stack "${plan[@]}" build ollama-client:test:client-spec --test --no-run-tests --no-copy-bins
  dist=$(stack "${plan[@]}" path --dist-dir)
  "$dist/build/client-spec/client-spec" --ignore-dot-hspec --fail-on=empty \
    --match 'Chat recipe from the guide'
)
```

From the root of an unpacked Client source archive, use Cabal. The
archive quickstart was tested on Linux with GHC 9.10.3 and cabal-install
3.16.1.0. Build the matching API archive from the revision under
[Select packages](#select-packages) and put it in the parent directory.
Create the `cabal.project` shown there in the unpacked Client directory.
Change its `packages:` line to
`packages: . ../ollama-api-0.1.3.0.tar.gz`. Then run:

```bash
(
  for option in ${!HSPEC_@}; do unset "$option"; done
  cabal test ollama-client:test:client-spec --enable-tests --test-show-details=direct \
    --test-options='--ignore-dot-hspec --fail-on=empty --match "Chat recipe from the guide"'
)
```

Both commands report `1 example, 0 failures`. The test calls `ask` from the
[shared examples](../../examples/OllamaExamples.hs) and checks
`Right "Hello!"`. It also checks the typed failure when the fixture sends an
unexpected status. The same `ask` recipe runs against the installed library
in the archive checks.

In `ask`, `chatInput` builds the model, prompt and options.
`prepareChat ConfiguredServer` then pairs the request and its response
rules in the pure `ollama-api` library. Inside a `withClient` scope,
`runSingle` sends that prepared request and decodes the status-selected
reply. The recipe returns the text from the reply's final message.

Next, [configure a live server](#configure-a-live-server),
[stream an answer](cookbook.md#stream-an-answer) or
[handle typed failures](cookbook.md#handle-typed-failures).

## Select packages

Declare both `ollama-api` and `ollama-client` in your application's
`build-depends` when you import the prepared contracts and their executor.
Client `0.1.0.0` requires `ollama-api >= 0.1.3.0 && < 0.2`. For a local rehearsal before the
[coordinated first release](https://github.com/black-belt-badger/ollama-api/issues/25),
place both matching archives beside your application's Cabal file and add
this `cabal.project`:

```cabal
packages: . ollama-api-0.1.3.0.tar.gz ollama-client-0.1.0.0.tar.gz
constraints:
  text-iso8601 >= 0.1.1.2
```

For the locked development input, build the API archive with `cabal sdist`
from [the API revision selected by the Client plans](https://github.com/black-belt-badger/ollama-api/tree/9b4e5e97fd412a509f220952497641b76fb0780c).
Match release candidates to their recorded revisions. A GitHub release
with the same version can contain different source.
The coordinated Client and Demo repin and archive rebuild are pending
publication of the [API dependency update](https://github.com/black-belt-badger/ollama-api/issues/139)
to GitHub.

Client's Cabal metadata requires `crypton-x509 >= 1.11.1` and
`crypton-x509-validation >= 1.11.0` for the certificate fixes.
[HSEC-2026-0008](https://haskell.github.io/security-advisories/advisory/HSEC-2026-0008.html) ·
[HSEC-2026-0016](https://github.com/haskell/security-advisories/blob/main/advisories/published/2026/HSEC-2026-0016.md) ·
[HSEC-2026-0019](https://github.com/haskell/security-advisories/blob/main/advisories/published/2026/HSEC-2026-0019.md)

## Configure a live server

Choose a model already available on your server. To reuse `askLocal`,
copy [`OllamaExamples.hs`](../../examples/OllamaExamples.hs) into your
application's source directory and list `OllamaExamples` in its
`other-modules`. The whole module also imports `bytestring` and `text`.
Copy the example [`Main.hs`](../../examples/local-chat/Main.hs) to the same
source directory and set the executable's `main-is: Main.hs`. Its
`build-depends` includes `base`, `bytestring`, `text`, `ollama-api` and
`ollama-client`. Replace `your-local-model` with the name you chose and
run the executable from your application project with `cabal run`.

`askLocal` opens a client with `localConfig` and calls `ask` inside the
scope. The default origin is `http://127.0.0.1:11434`. For another origin,
validate it with `mkServerOrigin` and pass it to `setServer` before
`withClient`. The origin must use HTTPS or numeric loopback HTTP
(`127.0.0.1` or `[::1]`). Bearer credentials require HTTPS. The Client
uses system certificate trust and verifies hostnames.

`setServer` takes the origin, an optional configured-server bearer source
and the server-account policy. Keep `DenyServerAccount` unless the
application explicitly permits using that server's signed-in account.
The policy gates operations declared by the API to require
`SignedInServerAccount`. `ConfiguredServer` selects the HTTP origin.
That origin can forward explicit Cloud model references and execute
remote-backed Chat and Generate models. The configured-server account
policy has no control over such forwarding. The `customServer` example
demonstrates the account opt-in. For direct
authenticated requests prepared for `OllamaCloud`, use `setCloudBearer`
with a caller-supplied `BearerSource` as in `authorizedCloud`. This
credential is for `https://ollama.com`; the public catalog example
`publicCatalog` skips credential lookup.

`withClient` admits calls up to its configured concurrency limit and waits
for admitted calls on exit. Escaped handles return `ClientClosed` from
admission. The Client sends at most one HTTP request per invocation. A
configured server controls its own downstream requests. To change limits, update
`defaultLimits` and validate the record with `setLimits` as in
`longerStartup`. Defaults are 32 concurrent calls, 30 minutes per
admitted call, 120 seconds through headers and 120 seconds per idle body
read. The [structured-output helpers](cookbook.md#decode-structured-output)
derive their schema before admission and decode generated text after release.
Accepted single bodies are limited to 32 MiB and stream records to
8 MiB. Uploads and aggregate staging are limited independently to 1 GiB
and 2 GiB.
