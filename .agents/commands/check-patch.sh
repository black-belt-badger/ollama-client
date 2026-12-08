#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

git diff --check
git diff --cached --check
