# Contributing to ollama-client

Start with the [working agreement](.agents/workflow-v1.md) and the owning
issue. Agree on the caller, expected result, counterexample and stopping
point. Discuss substantial public API changes before implementation. Check
for earlier work and verify the numbered branch in GitHub Development before
editing. Keep the checkout path local. For private reporting, use the
[security policy](SECURITY.md).

## Find the relevant material

- Read the [documentation index](docs/README.md), [present requirements](.agents/present.md)
  and [scope and operation inventory](docs/developer/architecture/README.md).
- Use the [Client reviewer brief](.agents/agents/haskell-reviewer.md) with
  the [focused checks](#focused-checks) and [downstream example](#check-a-downstream-candidate).
  Follow [closeout](#closeout) for the PR and any authorized integration.
- For downstream use, follow the [user manual](docs/user/README.md) and
  [runnable examples](examples/OllamaExamples.hs).

## Assistant setup

Start the assistant in the checkout root. [AGENTS.md](AGENTS.md) is the common
entry point. [Claude Code](CLAUDE.md) and [Gemini CLI](GEMINI.md) import it,
and [GitHub Copilot](.github/copilot-instructions.md) points to it. Follow the
[shared harness](.agents/HARNESS.md#human-decisions-and-agent-reviews) for
approval authority, review evidence and project state. In
a Git checkout, open `.agents/README.md` for tool-specific configuration and
discovery walkthroughs.

The setup uses the Areion provider layout also used by
[Ollama API at `1e2755f4`](https://github.com/black-belt-badger/ollama-api/tree/1e2755f43fa4423fbbb06dc7eb7b3ae939d257b3).
The source archive includes the
shared rules entry point and contributor guidance. Native provider settings,
profiles, hooks, and verification tooling are available from the Git checkout.

## Local verification

From the root of a Git checkout on Linux, put GHC and Haddock 9.10.3, Stack
3.11.1, cabal-install 3.16.1.0 and Hpack 0.39.6 on `PATH`. Install Git, Bash,
GNU coreutils, diff, GNU tar, GNU gzip, OpenSSL, zlib development headers and ICU's
`uconv` (`icu-devtools` on Debian or Ubuntu). The first run may download
dependencies from the checked-in Stack locks. Allow space for both source
archives and the Cabal archive build in the checkout.

```sh
./tools/verify-release
```

The verifier checks both Hpack manifests before Stack loads the respective
projects. It runs seeded offline tests with `HSPEC_*` settings and
`.hspec` files disabled. It invokes the checkout suite directly so Stack's
local test arguments cannot skip execution, and records the QuickCheck
results in `checkout-tests.log`. Run `./tools/check-test-isolation` to replay
release verification under local Stack and Hspec settings that request a
dry run or filter the suite. The verifier checks the API builder inventory
against the locked API unit, and checks checkout links and rendered Haddock.
The maintainer plan pins `source-archive` at
`b1518eeb1f51e141ad119fe646b0c6c77e325efa`. Its Ollama policy verifies
gzip and TAR integrity, the Client's Cabal inventory and checkout file
bytes, then stages both `sdist` archives in fresh directories. The Cabal
inventory and archive commands ignore parent Cabal projects. The verifier checks links
in both extracted archives and configures the Cabal extraction once to test,
generate Haddock, copy and register the library. It compiles and runs the
independent example consumer with the locked API and exercises negative
probes for installed hidden modules. It also builds the downstream Cabal Chat
app and checks its loopback transcript against the installed package.

The default GHC run checks the [Python inventory](#check-the-python-inventory)
against the Git index and both admitted archives before installing the consumer.
Before generating and packaging Hackage-format Haddock, it checks that the
admitted Cabal archive's public library exposes `Ollama.Native.Client`
as declared in `tools/haddock-coverage.json`. This check reuses the
`haddock-bundles` pin at `f81c1c489d1acadd9639faedfbecd6458b52d49e`
from `tools/published-docs/stack.yaml`. The coverage check uses the archive
digest, target, GHC version and the same `modern-autodocodec=false` flag as
the primary Haddock build. A mismatch stops the verifier before packaging.

In a validated staging tree the verifier repairs generated instance links and
omits the private Cabal Paths source page, which embeds local installation
directories. It checks every repacked member for machine-local paths and
verifies the file and fragment links in a fresh extraction.
Use the same Setup-based verifier for repeat builds. A standalone Cabal
Haddock run can change the synopsis, interface unit and local identifiers.
The verifier keeps type source links at the declaration and gives the
constructor its own fragment before normalizing archive metadata.
The checked tarball is under `cabal/hackage-docs/` in the evidence directory.

Edit the user guides in Markdown and regenerate their bundled HTML with
`./tools/verify-release --render-guides`. Haddock links to the HTML guides
and shipped examples. The verifier checks the rendered anchors and compares
the API revision in the archived package selection page with all checked-in Stack
locks.

Use `./tools/verify-release --archive-fixtures` to run the archive regression
cases alone. The fixtures exercise the shared source policy and the local
Haddock reviewer with its separate limits. A 90-second process watchdog covers
the archive fixtures, including cancellation before a FIFO writer connects
and after it supplies a partial gzip header. Both parsing and snapshotting
must stop without waiting for more input or leaving a partial snapshot.

Edit the appropriate `package.yaml` and regenerate its descriptor with
Hpack 0.39.6 as needed.

```sh
hpack --force
hpack --force tools
hpack --force examples/local-chat
```

When changing the API revision, update all checked-in library plans and their locks.
Exercise observable behavior through `Ollama.Native.Client` and share runnable
examples with the offline suite. Use bounded QuickCheck properties, loopback
and short-lived fixture certificates. Keep secrets and live Ollama calls out
of tests and logs. Model selection, tool execution and application policy
belong to callers.

To exercise the structured-output regressions against Ollama's offline
grammar converter, set `OLLAMA_SCHEMA_TO_GRAMMAR` to the path of a probe
that reads one JSON Schema from standard input and writes GBNF to standard
output. Also set `OLLAMA_GBNF_ACCEPTS` to a recognizer that takes a GBNF file
path and a JSON sample as arguments, exits 0 on acceptance and 1 on rejection,
and uses a different status for other errors. Run the structured-output
recipe from the [cookbook](docs/user/cookbook.md#decode-structured-output).

On Linux, `./tools/build-grammar-probe` builds both roles into one binary
using C++17 and the llama.cpp GBNF implementation selected by
[the pinned Ollama server](https://github.com/ollama/ollama/blob/8ae8acb81afba9c3c67adf08190964eb7d1207ef/LLAMA_CPP_VERSION).
Set both variables to the printed path before running the verifier. CI
enables these checks on the default GHC job for proposed merges and main
pushes. Other jobs and offline runs report the optional probes as pending.

### LTS 25.3 compatibility

With GHC 9.12.5 and Haddock on `PATH`, run the same verifier against
`packaging/stack/9.12.5.yaml`.
Set `OLLAMA_VERIFY_TOOLS_GHC_BIN` to the GHC 9.10.3 bin directory for the maintainer tools.

```sh
./tools/verify-release 9.12.5
```

This is an opt-in plan. The default `./tools/verify-release` continues to use
LTS 24.67 and GHC 9.10.3.

The plan keeps the reviewed API Git revision and enables the
`modern-autodocodec` flag. LTS 25.3 supplies autodocodec 0.7.0.0,
autodocodec-schema 0.2.0.2 and QuickCheck 2.17.1. The default profile and
the other locked plans use the older codec pair. The automatic Cabal flag
keeps the codec and schema dependencies paired for downstream consumers.

### Archive admission limits

Source archives may contain up to 128 regular files and 256 total TAR
member headers. Documentation archives may contain up to 256 regular files
and 512 total member headers. Every explicit directory uses a header slot.
The separate file and header budgets leave room for parent entries produced
by packaging tools while bounding the work on directory-heavy inputs.
A source archive with 128 files can pass with or without explicit parents.
The same inventory with more than 256 total headers is refused even when
every directory is an expected parent. Source inventory checks still compare
the expected regular paths and bytes and reject unexpected directories.
Reference comparisons require matching explicit entries.

Both formats accept up to 16 MiB per member and 32 MiB for the expanded TAR
stream, including headers, member padding, end markers and final zero
padding. A MiB is 1,048,576 bytes. The byte caps bound memory even for
compressible inputs. TAR end markers and zero padding use no member header
slots. Each limit is inclusive. Resource refusals start with
`Archive resource limit`. Inventory, type, content and malformed input
checks have their own diagnostics.

The gzip input cap is 8 MiB (8,388,608 bytes) for source and documentation
archives. Fresh Cabal, Stack and Haddock inputs were all below 0.6 MiB, so
the cap leaves more than thirteen times the largest measured compressed
size. The input and expanded caps apply independently. Compressed bytes
are counted as they are read, across the entire stream, including gzip
headers, trailers and empty or concatenated members. Reads are at most
32 KiB and at most one byte past the remaining allowance. That byte
distinguishes an archive ending exactly at the limit from excess input.
The verifier refuses the excess before passing the read to the inflater.
Valid concatenated members still form one TAR stream, and gzip and TAR
framing checks still apply. The verifier retains only the expanded bytes
produced by each output chunk, so small concatenated members do not pin
whole inflater buffers.

### Archive permissions and staging

Cabal and Stack source distributions and the Hackage-format Haddock inputs
use ordinary octal modes. The verifier accepts permission bits within octal
`0777`. Regular files must include owner read (`0400`). Explicit directories
must include owner read and search (`0500`). Setuid, setgid, sticky and any
other bits outside `0777` are refused. The TAR mode field must contain octal
digits followed by space or NUL padding. Blank fields, GNU base-256 modes
and malformed octal are refused. Ignored uid, gid and modification-time
fields still accept blank, GNU base-256 or valid octal encodings.

Archive admission validates mode on each input, including a reference
archive, before any candidate files are staged. Staging writes fresh files
with mode `0644` or `0755` when the header includes owner execute (`0100`).
Group and other execute bits alone do not request an executable staged
file. New directories use the local creation mask. The staging process
uses local ownership and timestamps. Source comparisons check inventory,
type and bytes after permission validation.

## Focused checks

From the checkout root, use Bash, `jq` and the [local toolchain](#local-verification).
Choose the expected API version and Git revision from the change under
review **before** reading Stack's plan. These defaults exercise the current
pin. A different commit at the same version must fail the check.

```bash
set -euo pipefail
api_commit=fb718dbacd25f9a1ae3507c7bc15da5aafd61962
plan=(stack --stack-yaml stack.yaml --system-ghc --no-install-ghc --lock-file error-on-write)
"${plan[@]}" ls dependencies json | ./tools/check-api-plan stack 0.1.3.0 "$api_commit"
"${plan[@]}" build --test --no-run-tests --no-copy-bins --ghc-options='-Wall -Wcompat -Werror'
suite=$("${plan[@]}" path --dist-dir)/build/client-spec/client-spec
env -i HOME="$HOME" PATH="$PATH" "$suite" --ignore-dot-hspec --fail-on=empty \
  --seed=9124 --match='uses the final status after consecutive interim headers'
```

In [the #95 regression](https://github.com/black-belt-badger/ollama-client/issues/95),
`test/ClientSpec.hs` runs [`ask`](examples/OllamaExamples.hs) against loopback.
Each case counts one request. After 102 and 199, 200 returns `Hello!` and
429 yields `UnexpectedStatus 429` with `ReceivedStatus 429`. The 101 control
rejects an upgrade. For related changes repeat the last command with
`--match='streaming over HTTP'`, `--match=cancel` or
`--match='preserves an earlier failure'`. Run the full verifier before handoff.
Its `stack-dependencies.json` can also be piped into the Stack check.

### Check the Python inventory

From the checkout root with the default toolchain, stage the files you intend
to check. Run the focused check to build fresh Cabal and Stack distributions,
scan them alongside tracked files (including hidden paths), and exercise the
refusal cases in a disposable repository.

```sh
./tools/verify-release --python-guard
```

The separate `tools/python-guard/stack.yaml` project pins
[the shared guard](https://github.com/black-belt-badger/haskell-verification-tools/tree/c1c7c9ee3c836aaab9975f8d2d08b8297e173105/python-guard)
by commit and locked package tree. It needs no interpreter bootstrap. The
stream project keeps its own pin. Neither tool is a Client library dependency.

The reviewed `.python-guard.jsonl` contains only the version and the two
archive labels. Keep zero Python files, commands and exceptions. The driver
writes the observed JSON Lines to `python-guard.jsonl` in the evidence directory.
The guard compares the index, including its staged baseline, with the supplied
archives. Unstaged edits can affect packaging but are outside the Git scan.
Use a clean checkout for revision-specific results.

Local runs compare against HEAD. To replay CI, set `PYTHON_GUARD_BASE` to the
full PR base commit or the previous main tip for a push and fetch that commit
first. CI checks the PR head and proposed merge on GHC 9.10.3. Only
`da28b67f75e7de270ee1fcad6330a734d1d875bf`, the last revision before adoption,
can bootstrap with local validation and an independently required empty result.
A missing target or missing policy on any later base fails the check. Never
regenerate the baseline to accept a new call.

A clean static result cannot establish what computed commands run. When
changing launchers, dependencies or packaging, repeat the release and stream
checks without Python and review executable names for the installed examples
and offline Chat fixture. Keep arguments, credentials and machine paths out
of shared evidence.

### Check the stream reader model

From a Git checkout on Linux x86-64 with Stack 3.11.1, GHC 9.10.3, Java 21, curl and
tar, run `./tools/check-stream`. The separate CI job runs this
command on each checked revision. See `design/stream/README.md` in the
checkout for tool pins, offline setup, bounds, traces and the test map.
Run the focused suite above with `--match='controlled stream reader'` for
the corresponding Haskell examples.

### Check the published Chat link

From the checkout root, run the offline replay with Bash, `jq` and the
maintainer toolchain.

```sh
./tools/check-published-docs
```

The separate `tools/published-docs/stack.yaml` plan pins `haddock-bundles`
at `f81c1c489d1acadd9639faedfbecd6458b52d49e`. The replay checks the published
0.1.1.0 README's **Run Chat offline** link against the expected rendered
anchor at the pinned guide revision. It refuses an allowed redirect to a
stale revision even when that page returns HTTP 200, and separately
refuses the expected page when its rendered anchor is missing.

To check the actual published page, opt in to anonymous HTTPS:

```sh
./tools/check-published-docs --live
```

First use can download and build the locked tool. The replay uses local
responses once the tool is installed. When changing the published README
or guide revision, review `tools/published-docs/policy.json` and update its
versioned destinations and response fixture together.

## Check a downstream candidate

The verifier's `--candidate` selects a **Client** archive and retains the
Stack API. To test a different API, use a fresh Cabal project. Start in the
checkout with the two archive paths in `API_ARCHIVE` and `CLIENT_ARCHIVE`,
the intended `API_VERSION`, and the independently recorded lowercase digests
in `API_SHA256` and `CLIENT_SHA256`. Record the source revision for each
archive. Use a checkout with the `v0.1.0.0` tag so the
[Chat app](examples/local-chat/README.md) stays unchanged. Prime Cabal's
cache first if dependencies need downloading.

```bash
set -euo pipefail
check="$PWD/tools/check-api-plan"
app=$(mktemp -d)
git archive v0.1.0.0:examples/local-chat | tar -xf - -C "$app"
cp -- "$API_ARCHIVE" "$app/ollama-api-$API_VERSION.tar.gz"
cp -- "$CLIENT_ARCHIVE" "$app/ollama-client-0.1.1.0.tar.gz"
(
  cd "$app"
  printf 'packages: . ollama-api-%s.tar.gz ollama-client-0.1.1.0.tar.gz\n' "$API_VERSION" > cabal.project
  cabal build --offline exe:ollama-chat exe:ollama-chat-fixture
  chat=$(cabal list-bin --offline exe:ollama-chat)
  fixture=$(cabal list-bin --offline exe:ollama-chat-fixture)
  "$check" cabal "$API_VERSION" "$API_SHA256" "$CLIENT_SHA256" < dist-newstyle/cache/plan.json
  "$fixture" "$chat"
)
```

The check requires both versions and local archive hashes to match. It
traces Chat's two library dependencies and Client's API dependency by unit
ID. A successful [loopback transcript](examples/local-chat/README.md) with
the old source proves only that older combination. Keep this result separate
from the checkout regression and any live run.

## Reproduce a CI job

CI on Ubuntu 24.04 runs seven locked plans on the exact PR head and GitHub's
proposed merge commit. Push jobs verify the triggering commit. From a clean
checkout of the job's SHA, put the matrix GHC and its Haddock on `PATH`. If
it differs from 9.10.3, set `OLLAMA_VERIFY_TOOLS_GHC_BIN` to the directory
containing the maintainer GHC 9.10.3 executables. For example, with GHC 9.4.8
on `PATH`:

```sh
OLLAMA_VERIFY_TOOLS_GHC_BIN=/path/to/ghc-9.10.3/bin \
  EXPECTED_SHA="$(git rev-parse HEAD)" ./tools/verify-release 9.4.8
```

The default plan uses GHC 9.10.3. The other plans under `packaging/stack/`
cover GHC 9.2.8, 9.4.8, 9.6.7, 9.8.4, 9.12.4 and 9.12.5. All plans keep the same API
source revision. CI covers Linux.

## Review a source archive

Hackage accepts one source archive per package version. Use the Cabal
archive as the candidate and keep the Stack archive as a second
distribution check. To check a specific Cabal candidate against its clean
source checkout:

```sh
EXPECTED_SHA="$(git rev-parse HEAD)" ./tools/verify-release --candidate /path/to/ollama-client-0.1.1.0.tar.gz
```

The evidence directory under `.stack-work/verification/` contains the checked
revision, dependency sources, selected API registration, both archives,
both staged trees, and the installed package database and compiled consumer
under `cabal/`. In that directory, open `install/haddock/index.html` and follow the Client
module to the shipped guides and examples. Run `consumer/consume` there to
exercise the installed examples. Use the [archive Chat quickstart](docs/user/public-client-guide.md#run-chat-offline)
with the matching API archive to replay the reader command.
The installed quickstart build and fixture executable are under
`cabal/consumer/examples/local-chat/dist-archive/build/`. Its checked
offline transcript is in `cabal/quickstart.log`. Use the
[live command](docs/user/public-client-guide.md#configure-a-live-server)
with an installed Chat model to collect separate live evidence.

## Closeout

Review the diff with the [Client reviewer brief](.agents/agents/haskell-reviewer.md).
Run `bash .agents/commands/check-patch.sh` and check closing references in
commits and the PR. Link the issue without closing it if acceptance continues.
Keep dated evidence on the issue or PR. Include the base and head SHAs,
resolved inputs, archive SHA-256 digests, commands, results and gaps. Name
the inputs that exercised each caller. Omit local paths and raw plan files.

Stop at the agreed point. For an authorized merge, follow the
[working agreement](.agents/workflow-v1.md) to review the combined tree,
recheck refs and approvals, and verify the landed revision and its
[main push jobs](#reproduce-a-ci-job). Report outstanding downstream
acceptance and its owner separately. [Release status](.agents/present.md)
depends on the publication channel. Candidate upload, publication and
tagging each require owner authorization.
