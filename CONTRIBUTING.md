# Contributing to ollama-client

Use a focused pull request. Link the owning issue, state the observable
change and discuss substantial public API changes before implementation.
For private reporting, use the [security policy](SECURITY.md).

## Find the relevant material

- Start with the issue's acceptance criteria and the
  [scope and operation inventory](design/architecture.md).
- Use the [user manual](manual/README.md), [offline Chat example](manual/README.md#run-chat-offline)
  and [shared example source](examples/OllamaExamples.hs) for downstream usage.
- Run [local verification](#local-verification) or
  [reproduce a CI job](#reproduce-a-ci-job) to check a change.
- Use the [release state](memory/release-state.md) to trace integrated
  revisions and release decisions. Reader-facing documentation work is
  tracked in [Client #37](https://github.com/black-belt-badger/ollama-client/issues/37).

## Assistant setup

Start the assistant from the checkout root and check that it loads the
repository guidance. Codex reads [AGENTS.md](AGENTS.md) directly. Claude
Code and Gemini CLI import it through [CLAUDE.md](CLAUDE.md) and
[GEMINI.md](GEMINI.md). GitHub Copilot's
[repository instructions](.github/copilot-instructions.md) direct it to
the same file. If your client needs an explicit entry point, ask it to
read `AGENTS.md`.

The shared file and native entry points follow Areion revision
`5c47b55ba1b08d2917bcfafefbb29d4fe68cacda` as adopted in
[Ollama API PR #62](https://github.com/black-belt-badger/ollama-api/pull/62),
merged at `a6d604dc2dba265c744d594067fdaa90f98cb623`. Keep shared
guidance in `AGENTS.md` and this workflow. Configure tools and permissions
with your assistant's native settings. All build and verification
commands run directly in a shell.

## Reconcile project state

1. Select the owning issue and pin the integration revision. Read the
   issue, merged PRs and their verification records.
2. Record planned work from the issue, integrated work from revisions on
   `main` and published behavior from the artifact on its stated channel.
   Date live observations and record pending decisions and evidence gaps.
3. Preview each discrepancy with its sources and proposed correction
   before proposing tracker changes to the maintainers. See the
   [release reconciliation preview](memory/release-state.md#reconciliation-preview).

## Local verification

From the root of a Git checkout on Linux, put GHC 9.10.3 and its Haddock,
Stack 3.11.1, cabal-install 3.16.1.0 and Hpack 0.39.6 on `PATH`.
Install Git, diff, GNU gzip, OpenSSL, Python 3.9 or newer with venv and pip,
zlib development headers and the native tools required by your GHC
bindist. The first run may download
dependencies from the checked-in Stack lock. Use a writable checkout
with enough space for two independent archive builds.

```sh
python3 -m venv .stack-work/docs-tools
.stack-work/docs-tools/bin/python3 -m pip install --require-hashes -r ci/manual-requirements.txt
export PATH="$PWD/.stack-work/docs-tools/bin:$PATH"
runghc ci/Verify.hs
```

The verifier checks contributor links in the checkout, checks Hpack
regeneration before Stack loads the project, and runs the seeded offline
suite. Both source archives must pass gzip and TAR validation and match
the Cabal source inventory and checkout file bytes. The verifier then
checks the links and assistant entry points in each extracted tree,
builds the tests and Haddock, and runs the shipped examples against a
separately installed Client and the locked API unit. It checks the rendered
manual and links from Haddock in the checkout and both archive builds.
After editing the [user manual](manual/README.md), regenerate its HTML
with `python3 ci/RenderManual.py` using the pinned environment above.

Run `runghc ci/Verify.hs --archive-fixtures` for the archive regression
cases or `runghc ci/CheckContributorDocs.hs --self-test` for the contributor
link fixtures. The library carries its own archive checker and fixtures.
Replay the archive fixtures in the Ollama and SEC EDGAR API and Client
repositories when changing the shared archive code.

Change `package.yaml` before regenerating `ollama-client.cabal` with
`hpack --force`. Include both files in the patch. When changing the API
revision, update all six Stack plans and their lockfiles and rerun verification.
Preserve the prepared request and response rules from `ollama-api`.
Exercise changes to observable behavior through `Ollama.Native.Client`
and share runnable examples with the offline suite. Use bounded
QuickCheck properties and synthetic fixtures. Tests use loopback and
short-lived certificates. Keep secrets and live Ollama calls out of tests
and logs, and keep model selection, tool execution and application policy
in the caller.

## Reproduce a CI job

CI on Ubuntu 24.04 runs six locked plans on the exact PR head and GitHub's
proposed merge commit. Push jobs verify the triggering commit. From a
clean checkout of the job's SHA, put the matching GHC and Haddock on
`PATH` and pass their version to the verifier.

```sh
EXPECTED_SHA="$(git rev-parse HEAD)" runghc ci/Verify.hs 9.4.8
```

The default plan uses GHC 9.10.3. The other plans under `ci/stack/` cover
GHC 9.2.8, 9.4.8, 9.6.7, 9.8.4 and 9.12.4. Release evidence here covers Linux.

## Review the packaged library

From a clean checkout, run the verifier with `EXPECTED_SHA` set as above.
Its evidence directory under `.stack-work/verification/` contains both
archives, member lists, staged sources, installed databases and compiled
consumers. It records the Client revision, Stack's resolved dependency
sources and the API's GHC registration. Compare the SHA-256 of any
submitted archive with the corresponding verified file before citing
the results. Inspect the archive metadata and follow the contributor
links starting at the extracted `README.md`. A source distribution
includes the examples and instructions. Follow the
[offline Chat quickstart](manual/README.md#run-chat-offline) from each
extraction with the matching API archive. Run the full verifier from the
Git checkout.

In each archive's `consumer` directory, `./consume` should print
`Installed Client archive examples passed`. Its source and example modules
come from that archive alone. Find the API Git commit in the
`ollama-api` entry in `stack-dependencies.json` and the selected unit
in `ollama-api.conf`. Compare that input with the release decision when
reviewing release candidates. From the candidate checkout,
build the review Haddock in a separate work directory with source
listings disabled. This keeps local build paths out of the library
HTML. With the default compiler plan, run:

```sh
(
  set -eu
  mkdir -p .stack-work
  review_work="$(mktemp -d .stack-work/review-docs.XXXXXX)"
  stack --stack-yaml stack.yaml --system-ghc --no-install-ghc --lock-file error-on-write \
    --work-dir "$review_work" haddock --no-haddock-deps \
    --no-haddock-hyperlink-source ollama-client:lib
  docs="$(stack --stack-yaml stack.yaml --system-ghc --no-install-ghc --lock-file error-on-write \
    --work-dir "$review_work" --haddock --no-haddock-deps --no-haddock-hyperlink-source \
    path --local-doc-root)/ollama-client-0.1.0.0"
  test -f "$docs/index.html"
  printf '%s\n' "$docs/index.html"
)
```

For another supported compiler, use the same `ci/stack/` plan for both
commands. Open the printed `index.html` for the library reference.

Record both tested revisions, the compiler plan, archive producers and
SHA-256 digests, results and remaining gaps in the PR. Review the head
and proposed merge on all six compilers. See
[Ollama API #25](https://github.com/black-belt-badger/ollama-api/issues/25)
for release inputs and approvals for tags and uploads.
