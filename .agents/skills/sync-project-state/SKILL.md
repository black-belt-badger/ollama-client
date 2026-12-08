---
name: sync-project-state
description: Reconcile repository documentation, issues, and project board state for a ticket, milestone, or revision range. Preview evidence and proposed changes, then apply verified corrections when requested.
---

# Sync project state

Default to a read-only preview. An explicit request to apply authorizes scoped changes to destinations the caller may edit. Use the repository's existing conventions and the caller's available tools.

## Identify the scope and destinations

1. Use caller inputs and repository guidance, contribution docs, links, and version control configuration to identify the repository, integration branch, tracker, and applicable board. Confirm the board's actual status options and the rules for moving between them. Select documentation by purpose, such as a decision or event log, current summary, requirements, user guide, or release notes. Record which destinations are missing, ambiguous, or inaccessible.
2. Resolve a ticket by its stable identity and follow linked reviews, commits, and board items. For a milestone, resolve the exact milestone in context and enumerate its tickets across all pages or records. For a revision range, pin both endpoints to immutable revisions, state the range semantics, and find the integrated changes and their linked records. Use the integration history through the requested endpoint for a historical preview. Label current external observations with their observation time if historical state is unavailable. Leave ambiguous associations open and report incomplete enumeration.
3. Keep changes within the resolved scope. Read enough surrounding history and current state to recognize corrections, reversals, duplicate evidence, and later maintainer decisions. For a historical range, check newer records before proposing any write to a current destination.

## Compare evidence and preview

Track these facts independently for each item:

| Fact | Evidence to verify |
| --- | --- |
| Decision or acceptance | A recorded decision, approval, or reversal from the designated authority. A tracker closure establishes the tracker disposition. |
| Integration | A durable link between the change and a revision that reached the designated integration branch by the relevant endpoint. For a squash or rebase, match the merged review to its resulting integrated revision and confirm reachability and the relevant change there. A candidate head can differ from the integrated revision. Distinguish an original integration from a later revert. |
| Release | An authoritative release record, published artifact, or release tag recognized by the project's convention. Verify that it contains the relevant change and that it is available through the stated channel. |

Treat closed tickets, board statuses, and green candidate builds as evidence of their own states. Verify integration and release separately. An empty or inaccessible source leaves the corresponding fact unknown unless authoritative evidence establishes it.

For each discrepancy, show the stable item identity, both records with links or revision and path, the facts they establish, and the proposed destination and specific edit. For a missing or inaccessible record, name where you looked and which conclusion or edit is blocked. A proposal can flow from tracker to documentation or from repository evidence to tracker. Show dependent changes and any conflicting or undocumented status meaning for the maintainer to resolve. If the records agree, report that with any coverage limits.

## Apply and verify

- Append significant outcomes or corrections to the established history with the evidence and its revision or release. Preserve earlier entries and mark superseded claims through a new entry. Refresh only affected current summaries and audience-specific claims using the evidence appropriate to each view.
- Add missing tracker evidence to the established field or discussion. Use an existing allowed board transition only when the verified facts meet its documented criteria. Preserve maintainer decisions and unrelated fields. If a proposed edit conflicts with an explicit decision, leave that edit pending with both sources for the maintainer.
- Before each write, re-read the relevant source and destination, including comments or history and the current board value where applicable. Compare the item identity, fact or correction, and evidence revision, release, or decision reference with existing records. Treat equivalent evidence or an already satisfied status as complete. Use stable references in new entries so a rerun can find the same outcome. Use a conditional update when available and limit the write to the verified change. Where the destination cannot be updated safely, leave it pending. Preserve concurrent edits and recompute or defer any proposal invalidated by a new fact or decision.
- Verify each write by re-reading the destination. After a failure or uncertain result, check the actual state before retrying. If readback is unavailable, report the outcome as unconfirmed and defer a retry until it can be checked. Continue independent safe edits and hold any edit whose prerequisite remains incomplete. On rerun, rebuild the plan from observed state and apply only outstanding changes.

Report which changes were verified, already present, blocked, or unconfirmed, with the remaining actions and evidence links. Report partial completion when any requested destination remains unresolved.
