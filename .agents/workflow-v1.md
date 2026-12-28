# Haskell working agreement v1

1. **Agree on the outcome.** For exploration, start with a question and an
   example. For a change, put the caller, expected behavior, counterexample,
   scope, affected packages and stopping point in the owning issue. Record the
   owner's decisions there. Follow through to that point, pausing for a decision
   if scope, risk or authority changes.
2. **Find existing work before editing.** Check open and merged PRs, active
   worktrees, jobs and CI attempts. Resume matching work. Create or reuse the
   numbered branch through the issue's GitHub Development section and verify
   the link. Record repository, issue, target branch, base SHA, working branch
   and exact checkout path locally. Check the remote, branch and working tree.
3. **Prove the change.** Follow the package's contributor commands and reviewer
   brief. Exercise the caller and counterexample. Record the proposed head SHA,
   diff, commands, results and gaps with the review. Check closing references
   on commits and the PR, especially if acceptance continues after merge.
4. **Respect the agreed limit.** Stop at review if requested. Before an
   authorized merge, verify that policy permits it, approvals still apply and
   required checks pass. Review the combined tree for the exact base and head
   and record its Git tree ID.
   Recheck both SHAs immediately before merging. If either moved, recompute
   the tree, renew review and rerun affected checks.
5. **Reconcile uncertain outcomes.** After a lost reply, read the remote refs,
   PR, run IDs and attempts before retrying. Follow an existing operation. If
   its outcome is unknown, report the gap and hold the retry. Never resubmit
   a job or merge just because its result is missing.
6. **Verify the result.** Match the merged PR to the landed SHA and tree.
   Expect ordered parents `base, head` for a merge or just `base` for a squash.
   Confirm reachability from the target and inspect later changes for reversals.
   Confirm each applicable push check passed on that target by workflow,
   event, SHA and attempt. Keep acceptance pending on the issue or open parent
   when evidence is missing,
   even if GitHub closed the child. Preview corrections and recheck before
   applying authorized updates. Read them back.
7. **Hand off.** State the agreed result, exact revision, covered checks,
   remaining evidence and next owner. Distinguish owner approval, integration,
   verified main, downstream acceptance and publication. Publication requires
   separate authorization and evidence of the available artifact.

Keep accepted decisions and their reasons in durable history. Update current
guidance when the supported behavior changes. Leave proposals on issues and
date GitHub observations alongside the revision they describe. Keep private
paths, credentials and session logs out of public evidence.
