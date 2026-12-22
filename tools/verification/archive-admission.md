# Archive admission verification

This record covers [Arkalos #18](https://github.com/black-belt-badger/Arkalos/issues/18),
[#19](https://github.com/black-belt-badger/Arkalos/issues/19) and
[#20](https://github.com/black-belt-badger/Arkalos/issues/20). See
[the contributor workflow](../../CONTRIBUTING.md#archive-admission-limits)
for the admission contract.

## Baseline measurements

Ollama API `afd089123b859d18ada3c22a51ff3021124eb52f` and Ollama Client
`b15d9cd60dbd42afc56619e0c212a71c0a0906a7` were used to generate fresh
inputs before the combined replay. Cabal 3.16.1.0, Stack 3.11.1, and GHC
and Haddock 9.10.3 ran on Linux with umask `0002`. Counts exclude TAR end
markers and zero padding. Sizes are bytes. The docs rows measure input
before repair and repacking.

| Archive | Regular files | Explicit dirs | TAR headers | Compressed | Expanded | Largest member | File modes | Dir modes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |
| API Cabal | 81 | 13 | 94 | 201038 | 915968 | 64787 | 0644 | 0755 |
| API Stack | 81 | 15 | 96 | 202338 | 916992 | 64787 | 0644 | 0755 |
| API Haddock | 125 | 13 | 138 | 611886 | 6467584 | 837765 | 0644 | 0755 |
| Client Cabal | 59 | 16 | 75 | 110108 | 509440 | 66456 | 0644 | 0755 |
| Client Stack | 59 | 19 | 78 | 110838 | 510976 | 66456 | 0644 | 0755 |
| Client Haddock | 57 | 13 | 70 | 214210 | 1966080 | 629072 | 0644 (42), 0664 (15) | 0775 |

Stack records extra parent directories. The two source formats use the same
portable modes. Client's raw Haddock tar preserves local group-write mode
on some generated files and its explicit directories. Staging normalizes
the file modes and creates new directories using the local creation mask.
The ordinary examples and quickstarts are compiled or run with the
documented Haskell tooling. The fixture suite also runs an owner-executable
staged script and checks file and directory modes with a `0077` creation mask.

## Local patch sequence

Both repositories use the Development-linked branches below. Each successive
branch includes the previous commit.

| Issue branch | Ollama API | Ollama Client |
| --- | --- | --- |
| `issue-18-archive-budgets` | `70263c5bea3df221318b6b196eeb30038b43fd5e` | `0c65bede3f1258e7f80927f9220492c6a9240d78` |
| `issue-19-archive-permissions` | `40717f13f6be9963d98f6a2dca23bb34d3f64173` | `76110b78f56d97a404584bc350911481d6ba744e` |
| `issue-20-archive-input` | `87f5eed696dbe46e3c55a80aee5b6277e58cfe64` | `f79858fc28d960e5b33b21e455dc5818d7c34d74` |

Both repositories passed `./tools/verify-release --archive-fixtures` with
the #18 and #19 changes. The first #19 replay caught a fixture checksum
that included payload bytes. The corrected fixture recomputes only the
512-byte header checksum, leaving the payload and path untouched.

## Synchronization handoff

The reference EDGAR sources were read from `ci/` at SEC EDGAR API
`5bfa0dcfb7d632060b50ccdeece24f6764910cf2` and SEC EDGAR Client
`fd3f5da0de6fd3bfcd80a43026cad2a4e0f9469f`. At these revisions the EDGAR
fixtures match the original Ollama fixtures. The EDGAR parser applies a
single 128-header limit and has no documentation admission entry point.
After the independent EDGAR API #21 and Demo #1 work is integrated,
reconcile the resulting immutable parser revisions, retaining any
entry-point and policy differences. Replay the appropriate fixtures and
real verifier entry points before synchronizing.
[EDGAR API #21](https://github.com/black-belt-badger/sec-edgar-api/issues/21) ·
[EDGAR Demo #1](https://github.com/black-belt-badger/sec-edgar-demo/issues/1)

Rebuild the coordinated release artifacts under
[Arkalos #17](https://github.com/black-belt-badger/Arkalos/issues/17).
The local verification archives are rehearsal inputs for this tooling change.

## Client replay at the combined implementation revision

From a clean snapshot of `f79858fc28d960e5b33b21e455dc5818d7c34d74`:

```sh
export PATH="/home/marek/.ghcup/ghc/9.10.3/bin:/home/marek/.ghcup/bin:/home/marek/.local/bin:$PATH"
export STACK_ROOT=/home/marek/.stack
export TMPDIR=/var/tmp/9rove-marek/ollama-archive-18-20
export EXPECTED_SHA=f79858fc28d960e5b33b21e455dc5818d7c34d74
export OLLAMA_SCHEMA_TO_GRAMMAR=/home/marek/.local/bin/ollama-client-grammar-b12734
export OLLAMA_GBNF_ACCEPTS="$OLLAMA_SCHEMA_TO_GRAMMAR"
./tools/verify-release --archive-fixtures
./tools/verify-release
```

Both commands passed. The compiler resolved to
`/home/marek/.ghcup/ghc/9.10.3/bin/ghc-9.10.3`. Both seeded suites passed
259 examples and ran the configured grammar probes. The full verifier
validated and staged both source formats, verified Hackage-format file
and fragment links across 14 Haddock pages, built and ran the registered
Cabal archive consumer, rejected all eight hidden imports, and ran the
installed loopback Chat quickstart. The consumer linked the locked API
revision `0e9f2cc1b613c1b806aa20c5392ccca761a56210` as unit
`ollama-api-0.1.3.0-86hO1qsJcU4GOD0tvzjYQw`.

| Replay archive | Regular files | Explicit dirs | TAR headers | Compressed bytes | Expanded bytes | Largest member (bytes) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Cabal | 59 | 16 | 75 | 111352 | 512512 | 66456 |
| Stack | 59 | 19 | 78 | 112126 | 514048 | 66456 |
| Raw Haddock | 57 | 13 | 70 | 215404 | 1966080 | 629072 |
| Checked Haddock | 57 | 13 | 70 | 213772 | 1976320 | 629072 |

| Replay archive | SHA-256 |
| --- | --- |
| Cabal | `97b41a6086b580c90b2cad386a666ebc562647d03172781952df84ad9efede85` |
| Stack | `f50d5cd105b74187a956a7fff064cd768aa143d8a6288d7f9de65bb392747de4` |
| Raw Haddock | `bfc8cd7a87f9ea79321a2924841670a539544997d8c6b20caa647bac03af9905` |
| Checked Haddock | `6db2ba28c8e69473a4687d66f9a50467e0912f1d6e11573f86ab6329100beff5` |

The package checker accepted exact 8,388,608-byte inputs built from each
of these source formats and the raw Haddock input. At 8,388,609 bytes it
returned the compressed resource diagnostic. Changing only README mode
in each source archive or the public module page mode in the Haddock
archive to `0000`, with valid TAR and gzip checksums, returned the
permissions diagnostic. All refusals left the staging destinations
empty or absent. With umask `0002`, staged source directories and README
were `0775` and `0644`. The doc repack contains `0755` directories and
`0644` files.

Local receipts are under `/var/tmp/9rove-marek/ollama-archive-18-20`.
See `client-final.log`, `client-source-{cabal,stack}-probes.log`,
`client-docs-probes.log`, and the archives, installed package database and
consumer under `client-baseline/.stack-work/verification/9.10.3-F1Ff8r/`.

## Supplied candidate snapshot

Both full release drivers read a supplied source candidate through the
same 8 MiB compressed-input budget as the archive parser. The checker
copies bounded chunks into a private temporary directory. It reads at most
one byte beyond the budget and refuses that byte before writing it. A
complete copy is renamed into place only after EOF. Refusal removes the
temporary copy, and later checks read the retained snapshot. This also
keeps verification independent of changes to the caller's archive path
after the snapshot is complete.

Run the shared snapshot fixture with `./tools/verify-release --archive-fixtures`.
The full-driver boundary replay uses the ordinary supplied-candidate
commands with valid concatenated gzip files of 8,388,608 and 8,388,609
bytes. On success it compares the retained snapshot with the input. On
refusal it checks the compressed resource diagnostic and the absence of
a candidate file, partial copy, and staged source tree.

## Local issue evidence pointers

The per-issue handoff files list the final local revisions in both
checkouts and the receipts for the relevant acceptance checks. They are
under `/var/tmp/9rove-marek/ollama-archive-18-20/repair/`.

| Arkalos issue | Local handoff | Evidence |
| --- | --- | --- |
| [#18](https://github.com/black-belt-badger/Arkalos/issues/18) | `arkalos-18.md` | File and header limits, member and expanded-byte boundaries, and measured release archives |
| [#19](https://github.com/black-belt-badger/Arkalos/issues/19) | `arkalos-19.md` | Mode-only mutations, staging permissions, and installed commands |
| [#20](https://github.com/black-belt-badger/Arkalos/issues/20) | `arkalos-20.md` | Parser and full-driver compressed limits, cleanup, and retained release artifacts |

### Client snapshot replay receipt

The full-driver snapshot repair was checked at
`ed58e6762f1b28964fc46ccdaf0a5b0a9011fd59`. With the compiler, Stack
root, and grammar probes above, the replay ran:

```sh
./tools/verify-release --archive-fixtures
./tools/verify-release --candidate "$repair/client-inputs/compressed-over.tar.gz"
./tools/verify-release --candidate "$repair/client-inputs/compressed-exact.tar.gz"
```

The fixture run passed. The full command refused the larger, valid gzip
stream with exit status 1 and the compressed resource diagnostic.
Inspection found no retained candidate, partial copy, or staged tree.
The exact-limit run retained a byte-identical candidate with SHA-256
`8f7644346636dee09e478748b6ca939e640e824e7dabcc7b9375dc1819fbec09`.
Both 259-example runs passed with the grammar probes, and the full driver
verified both source formats and ran the installed Cabal consumer and
loopback quickstart. A separate `check-package check-hackage-docs` replay
passed file and fragment checks over 14 pages.

See `client-fixtures.log`, `client-over.log`, `client-exact.log`,
`client-replay.log`, and `client-docs.log` in the repair evidence directory.
`bash "$repair/replay-candidate-snapshot.sh" client` reruns the boundary
checks and compares the retained snapshot. `REPLAY_RECEIPTS` can select
a fresh output directory for another run.

## Compressed input read boundary

The snapshot copier and parser share a POSIX descriptor reader. Each
read requests at most the smaller of 32 KiB and the remaining compressed
budget plus one byte. Exact-limit EOF succeeds. If the probe returns one
byte beyond the limit, the reader refuses it before forwarding the chunk to
the snapshot or inflater. The output handle for the private snapshot can
buffer writes because the input budget has already been checked.

The fixture supplies a valid gzip stream with 4,096 bytes beyond the
compressed limit through a named pipe. It measures the unread tail after
each of the snapshot and parser calls. Both must leave 4,095 bytes in the
stream and the rejected input must leave no snapshot or staged files. This
covers actual input consumption in addition to the one-byte-over
diagnostic.

### Descriptor read verification receipt

The descriptor implementation was checked at `f2fd174ad3120b3ae579ef62a21a44c85a22f6d6`
with GHC 9.10.3 and `STACK_ROOT=/home/marek/.stack`. The fixture suite
passed. For the input with 4,096 excess bytes, the traced parser and
snapshot reads consumed exactly 8,388,609 bytes in 257 reads. The
last request and its return were both one byte. A FIFO comparison left
4,095 unread bytes with the descriptor reader and zero with the prior
buffered reader. The refusals retained neither a snapshot nor a staged
tree.

The local evidence root is
`/var/tmp/9rove-marek/ollama-archive-18-20/repair`. See
`descriptor-head/client-reads.log` and
`descriptor-head/fifo-comparison.log`. The first build caught a
shadowed fixture binding under `-Werror`. The corrected run and final
revision receipts are retained separately from `descriptor-first-build/`.

From the evidence root, the checked commands are:

```sh
bash trace-descriptor-reads.sh client
REPLAY_RECEIPTS="$PWD/descriptor-head" bash replay-candidate-snapshot.sh client
REPLAY_RECEIPTS="$PWD/descriptor-final-head" bash replay-candidate-snapshot.sh client
```

The replay runs the shared fixtures, the 8,388,609-byte refusal, the
8,388,608-byte full supplied-candidate verifier with byte comparison, and
the Hackage-format documentation audit. Each replay log records the
revision, compiler, Stack root and artifact paths.
