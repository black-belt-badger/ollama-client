# Client project guidance

Follow the [working agreement](workflow-v1.md) and the
[Client contributor workflow](../CONTRIBUTING.md) from issue to closeout.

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
