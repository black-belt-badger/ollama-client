#!/usr/bin/env bash
set -euo pipefail
stack --system-ghc --lock-file error-on-write test --ghc-options="-Wall -Wcompat -Werror"
cabal check
stack --system-ghc --lock-file error-on-write sdist
git diff --exit-code -- stack.yaml.lock
