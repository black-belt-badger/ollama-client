#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

# Run the shared check and reserve stdout for provider-specific hook output.
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
bash "$script_dir/../commands/check-patch.sh" >&2
