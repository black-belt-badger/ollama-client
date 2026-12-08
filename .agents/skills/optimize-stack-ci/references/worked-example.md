# Worked Stack CI assessment

## Invoke the skill

> Use optimize-stack-ci in this checkout. Assess the required Stack jobs and
> rank changes with the evidence available. Use a disposable copy for local
> measurements. Leave the pipeline and shared caches untouched.

Suppose `package.yaml` maintains a library and an Hspec suite, with Stack
regenerating the Cabal file. The locked `lts-24.67` plan selects GHC 9.10.3,
and CI pins Stack 3.11.1. The required Linux job runs
`stack test --ghc-options=-Werror`. A separate scheduled job enables an
optional package flag and is a distinct build configuration. Neither
restores compiled dependencies. Hosted timings and cache statistics are
unavailable for this assessment.

## Measure locally

From the repository root, point `STACK_CI_SCRATCH_PARENT` at a writable
directory where compiled executables can run. Put the pinned Stack and GHC
on `PATH`. This Bash example assumes the Stack project is at the repository
root, its build inputs are committed, and it uses the GHC on `PATH`. For
projects with external local packages or submodules, stage the permitted
inputs in the copy as CI does. If CI installs GHC through Stack, time that
setup separately and record its reuse. The script starts with empty user and
system Stack configuration files in scratch. Reproduce any settings the job
needs in that environment and use the real job arguments for each configuration
under review.

Save the script outside the checkout. Read the repository's instructions and
build configuration, then pass the permitted build inputs as repository-relative
paths. Include the Stack configuration and lock, package manifests, source,
tests, and any build scripts or data the job needs. If a directory contains
restricted files, list its permitted children individually. For example, a
library with sources in `src` and tests in `test` might use:

```bash
STACK_CI_SCRATCH_PARENT=/path/to/build-scratch bash /path/to/measure-stack.sh \
  stack.yaml stack.yaml.lock package.yaml ollama-client.cabal \
  README.md CHANGELOG.md CONTRIBUTING.md SECURITY.md LICENSE AGENTS.md CLAUDE.md GEMINI.md \
  .github/copilot-instructions.md .agents/HARNESS.md .agents/past.md .agents/present.md \
  docs examples packaging/consumer src test
```

```bash
set -euo pipefail
: "${STACK_CI_SCRATCH_PARENT:?Set a writable build scratch directory}"
if (( $# == 0 )); then
  printf 'Pass the permitted build inputs as repository-relative paths.\n' >&2
  exit 2
fi
scratch=$(mktemp -d "$STACK_CI_SCRATCH_PARENT/stack-ci.XXXXXX")
scratch=$(cd "$scratch" && pwd)
printf 'Build logs and outputs at %s\n' "$scratch"
revision=$(git rev-parse HEAD)
mkdir "$scratch/source"
git --literal-pathspecs archive "$revision" -- "$@" | tar -xf - -C "$scratch/source"
export STACK_ROOT="$scratch/stack-root"
export STACK_CONFIG="$scratch/user-stack-config.yaml"
export STACK_GLOBAL_CONFIG="$scratch/system-stack-config.yaml"
printf '{}\n' >"$STACK_CONFIG"
printf '{}\n' >"$STACK_GLOBAL_CONFIG"
(
  cd "$scratch/source"
  printf '%s\n' "$revision"
  stack --version
  ghc --numeric-version
  for run in cold incremental; do
    {
      time -p stack --stack-yaml "$scratch/source/stack.yaml" \
        --work-dir .stack-work --local-bin-path "$scratch/bin" \
        --system-ghc --no-install-ghc --verbose --time-in-log \
        test --ghc-options=-Werror --run-tests --rerun-tests --no-copy-bins
    } >"$scratch/$run.log" 2>&1
  done
)
```

Check both logs for successful execution of the expected suites before
comparing their elapsed times.

In this example, say the local cold test command takes 130 s, with logs
showing roughly 110 s between the first dependency build and the last
dependency registration. The second test command takes 8 s and the suite
executes in both. The compiler was already installed for both. The second
run reused the dependency and project artifacts in the same workspace.
Queue, runner startup, fresh toolchain setup, and remote restore and save
costs remain unknown.

| Rank | Candidate | Expected impact, effort and correctness risk |
| --- | --- | --- |
| 1 | Measure and trial an exact-key compiled dependency cache for the required job. | High potential on repeated plans given the local compile span. Medium effort to measure transfer and ensure the restored package database works. Medium risk if toolchain, plan, or native inputs are omitted. |
| 2 | Inspect toolchain setup on the runner. | Unknown impact until measured. Low effort and low risk to time setup and record reuse. |
| 3 | Leave job consolidation and project-object caching for later. | The scheduled flag changes the plan, and the known local cost is in dependencies. Sharing one test result would lose coverage. |

## Run a scoped cache experiment

If asked to implement rank 1, change only how the required job restores
and saves its compatible compiled dependencies. Keep the Stack command
and all existing jobs. In the actual Stack environment, identify the
snapshot install directory and its package database with
`stack path --snapshot-install-root` and `stack path --snapshot-pkg-db`.
Use an exact key for the tested artifacts. Include runner ABI, GHC and Stack
versions, the effective dependency plan (configuration, lock and manifests),
flags, build ways, and relevant native inputs. Restore into the validated
location. Exclude project build state. Save the dependency cache only after
a successful job with a trusted writer.

Use the same revision of the code, runner class, toolchain setup and suite
for all measurements. For the cold case, start each configuration in a
fresh checkout with an empty dependency cache. For the warm case, repeat
from fresh checkouts after each configuration has completed a successful
job. Verify actual warm reuse in the candidate logs. The baseline has
no persisted dependency cache to restore. Include cache transfer and
record queue separately. An illustrative job-wall comparison in seconds
would be:

| Starting condition | Original job | Job with dependency cache |
| --- | ---: | ---: |
| Empty dependency cache | 158 | 165 (miss, includes save) |
| After successful cache seeding run | 159 (no cache configured) | 43 (hit, includes restore) |

Confirm that the tests run and agree on a miss and a hit. Change an input
that affects the dependency plan and verify the old key misses and Stack
builds the new plan. Check that a source-only edit still compiles and
tests the project when restoring the same dependency cache. If restore
fails or costs more than recompilation across representative jobs,
revert the restore and save steps and stop reading the trial cache
namespace.
