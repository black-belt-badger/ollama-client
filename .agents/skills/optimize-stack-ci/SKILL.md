---
name: optimize-stack-ci
description: Assess slow Haskell Stack CI, diagnose setup, build, and test costs, and prioritize cache or job changes. Implement and measure a scoped change when explicitly requested.
---

# Optimize Stack CI

Start with a read-only assessment. Follow the repository's instructions and use
its existing build plans. Inspect configuration, existing logs, and version
output. Stack commands that resolve a plan or build it can write lockfiles,
regenerate Cabal files, or update caches. If local measurement is in scope, use
a disposable source copy with a private Stack root and private user and system
Stack configuration files. Reproduce relevant CI settings in that environment.
Keep existing worktrees and shared caches intact. Use the repository's
instructions to select permitted build inputs before copying files.

## Inventory the effective build

- Record the revision and the packages and maintained manifests for each Stack
  project. Identify Hpack-generated Cabal files and the regeneration workflow.
  Trace the snapshot or resolver, lockfile, extra dependencies, and overrides
  from CI arguments, includes, scripts, and environment settings.
- Record the required Stack and GHC versions and where they come from. Check
  the runner OS, architecture, toolchain or image, native prerequisites, and
  job parallelism. Label local versions separately from the CI pins.
- Expand the CI definitions into the effective matrix. List each job's
  targets, flags, compiler options, and test or benchmark settings. Identify
  required checks and distinguish separate packaging or development workflows
  from the required matrix.
- List what is already cached, including runner-provisioned toolchains,
  compiler installation, Stack downloads and compiled dependencies, any
  compiler cache, and project work directories. Trace actual paths, key
  inputs, restore fallbacks, and which runs save and read the caches. Mark
  anything you cannot verify.

## Attribute time to the work

Use representative runs with comparable jobs. Record run IDs, revisions,
attempts, runner types, and cache outcomes. Measure queue or provisioning
separately where timestamps permit it. Use step and log timestamps to separate
checkout, toolchain setup, cache restore and save, dependency fetch and
compilation, project compilation, and test execution. Mark phases that are
combined or overlap. Use elapsed wall time and the job's critical path for
parallel work. A slow or retried run alone is insufficient evidence of a
provider incident. Look for an incident record or corroborating run evidence.
Label local timings with their environment and cache state even when hosted
timings are available.

Without hosted timings, report the configuration evidence and any isolated
local timings as local estimates. State what is unknown, which proposed
improvements depend on the missing data, and the next measurement that would
confirm or change the ordering. An actionable report can recommend a
measurement before any pipeline change.

## Rank improvements

For each candidate, give the supporting evidence, expected impact on queue,
wall time or runner minutes, effort, correctness risk, and the next validation.
Prefer the change that addresses the measured bottleneck. Consider setup
reuse, distinct cache layers, duplicate work across jobs, and job concurrency.
Check whether similar jobs differ in targets, flags, platforms, compiler
versions, or required coverage before treating their work as duplicate. Account
for cache transfer time, runner contention, and critical-path versus total
runner time. Keep all required build configurations and checks.

For a cache change, derive the key from the inputs that affect the cached
layer. A toolchain key needs the exact tools and compatible runner image or
ABI. Compiled Stack dependencies also need the effective snapshot and lock,
dependency plan and flags, compiler options and build ways, and relevant
native libraries or toolchain inputs. Include maintained manifests and any
local, generated, or external inputs that change that plan. Confirm the
restored paths and package databases work at the destination. Use broad
restore fallbacks only for layers that safely validate and rebuild against
the current plan, such as verified download caches. For compiler or project
object caches, verify that the cache accounts for source and generated
inputs as well as compiler identity, flags, and paths. Keep cache writes
within the intended trust boundary and separate cached build artifacts from
test success.

## Apply a scoped change

With explicit implementation scope, make the smallest justified change.
Run equivalent checks before and after with the same effective matrix,
toolchain, runner class, parallelism, and test execution. Observe a miss with
fresh state and a hit restored into a fresh checkout. A second run in the
same workspace measures incremental behavior. Label which layers are cold
or warm, include restore and save time, and record cache hits and misses.
Exercise an invalidating input and confirm correct rebuild and test execution.
Revert the scoped change and bypass its cache namespace if verification
fails. Leave existing shared caches available to their other users.

Return the inventory, timing evidence and gaps, ranked recommendations, and
the next check to run. For an implementation, also give the measured
before-and-after results, invalidation check, and rollback.

See the [worked Stack example](references/worked-example.md) for an invocation,
an isolated timing procedure, and a sample cache experiment.
