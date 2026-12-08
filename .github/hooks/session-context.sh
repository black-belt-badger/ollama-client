#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

if revision=$(git rev-parse --verify HEAD 2>/dev/null); then
  printf '{"additionalContext":"Git revision at session start is %s."}\n' "$revision"
else
  printf '{}\n'
fi
