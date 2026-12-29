# Client project guidance

Follow the [working agreement](workflow-v1.md) and the
[Client contributor workflow](../CONTRIBUTING.md) from issue to closeout.

## Human decisions and agent reviews

Marek is the sole human maintainer participating in the Ollama Client
workflow. He holds all human approval authority. Record his decision, scope
and stopping point on the owning issue. Agents can investigate, implement,
test and prepare the requested handoff within that authority. Return to Marek
if the requirement, risk, scope or decision owner changes. Resuming parked
work, merging, running hosted checks and publishing each need his
authorization. If he requests a draft PR, stop at the draft even when CI
and the reviews pass.

Independent agent reviews provide technical evidence. Follow the
[Client reviewer brief](agents/haskell-reviewer.md). Where both contract
and failure reviews are required, use distinct reviewers on the same
candidate and dependency pins. Link the owning decision from the PR and
record the base, head, resolved API revision, each reviewer’s identity,
role, verdict, evidence and open findings. Recheck affected evidence when
inputs change. Record integration, landed push CI, downstream acceptance
and publication as each is verified.

There are currently no other human contributors or delegated approvals.
When a contributor joins, record their name and role here. Marek retains
approval authority until he expressly delegates it. Date that decision on
the owning issue and specify the person, projects, permitted decisions,
limits and decisions reserved to Marek. Link the decision here and update
both records when the delegation changes or ends.

The [Ollama API ownership guidance](https://github.com/black-belt-badger/ollama-api/blob/2f0b36eae2b10ce34b4785b3d77e5d274ec71062/.agents/HARNESS.md#human-decisions-and-agent-reviews)
records the same policy for the API package.

## Requirements and project history

Read [present](present.md) before changing behavior. It holds the effective product,
compatibility, tooling and release requirements, known limitations and accepted
work awaiting delivery. Update it when any of those change.

Consult relevant [future requirements](../docs/developer/requirements/future.md)
when choosing a design. They describe the general direction and are outside the
current task scope. Flag conflicts and follow the accepted scope. Implementation
of future work requires separate authorization. The [scrapbook](../docs/developer/requirements/scrapbook.md)
is optional and agents may ignore it.

Move an idea into future when its beneficiary, intended change and observable
result are clear. Move a requirement into present when the maintainer accepts it.
Mark pending delivery explicitly.

Use [past](past.md) to understand and record consequential decisions, reasons,
outcomes and corrections in terms a contributor can understand offline. Preserve
earlier observations when recording a reversal. Include technical evidence where
it explains the result.

Use owner decisions for scope, Git for integration, verification output for
tested behavior, and the publication channel for availability. Resolve
disagreements against the relevant source. At handoff, record the outcome
and update the affected present claims and [user guidance](../docs/user/README.md).
Keep detailed acceptance checks in the ticket and hand off open decisions.
