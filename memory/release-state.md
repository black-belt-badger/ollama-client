# Release state

[Ollama API #25](https://github.com/black-belt-badger/ollama-api/issues/25)
owns the coordinated first Hackage release. The observations below are
from 8 December 2026 UTC.

| State | Evidence |
| --- | --- |
| Client development package | The [integrated Client manifest](https://github.com/black-belt-badger/ollama-client/blob/7f4f686b4735eea1e7e68391926b1a594a564d5d/package.yaml) declares `0.1.0.0` and `ollama-api ^>= 0.1.2.0`. Use the manifest in the checkout under review for current constraints. |
| API input for Client verification | The six Client plans and lockfiles select the [API source at `c1cb4a9c6287ba3976c48261fe85cd6bf2853857`](https://github.com/black-belt-badger/ollama-api/tree/c1cb4a9c6287ba3976c48261fe85cd6bf2853857), whose package version is `0.1.2.0`. This is the development pin and the input to the local archive consumers. |
| Integrated Client | [Client PR #35](https://github.com/black-belt-badger/ollama-client/pull/35) merged at `7f4f686b4735eea1e7e68391926b1a594a564d5d`. The [push build](https://github.com/black-belt-badger/ollama-client/actions/runs/47735237118) passed all six compiler plans, including both archive consumers against that pin. |
| Contributor workflow | [Client PR #38](https://github.com/black-belt-badger/ollama-client/pull/38) implemented [Client #36](https://github.com/black-belt-badger/ollama-client/issues/36) and merged at `ea8bbef551ed84eeaebe034690a71079910cf6ed`. See [Contributing](../CONTRIBUTING.md) for the adopted Areion revision and verification commands. |
| Integrated API | Observed API `main` was [`1d6a9f04dabb4215f039084d942262ea2ec650b4`](https://github.com/black-belt-badger/ollama-api/commit/1d6a9f04dabb4215f039084d942262ea2ec650b4). The [assistant entry-point PR](https://github.com/black-belt-badger/ollama-api/pull/62) is a workflow reference. |
| Published GitHub release | The API's [historical `v0.1.2.0` release](https://github.com/black-belt-badger/ollama-api/releases/tag/v0.1.2.0) points to `7ae3f6960228edb0bfdff87c26614ed2937964bf`. Its source differs from the Client's development pin at the same package version. |
| Planned Hackage release | #25 proposes API `0.1.3.0` provisionally. The final API and Client versions, paired candidate inputs and approval for upload and publication are pending there. On the observation date, the public Hackage package endpoints for `ollama-api` and `ollama-client` each returned HTTP 404. |

Use the [packaged library review](../CONTRIBUTING.md#review-the-packaged-library)
to record the exact Client revision, resolved API revision, compiler and
archive digests. Repeat those checks against the selected API candidate
once #25 records the release input.

## Reconciliation preview

| Current record | Proposed update |
| --- | --- |
| #25 links Client PR #32 and its reviewed-head run for implementation and installed-example evidence. | Preserve that evidence and add the integrated Client PR #35 revision, push run and API pin from the table. |
| API package version `0.1.2.0` identifies both a GitHub release and the Client's current dependency version. | Record the GitHub tag, the locked development input and the eventual Hackage candidate as distinct sources with their revisions. |
| #25 records the paired Hackage release as planned. | Record version selection and the paired archive results once available. Update publication status after the corresponding approvals and artifact checks. |

This preview supports review for [Client #36](https://github.com/black-belt-badger/ollama-client/issues/36).
The tracker and release decisions belong to the maintainers.
