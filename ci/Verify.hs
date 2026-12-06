module Main (main) where

import System.Process (callProcess)

main :: IO ()
main = do
  let stack = callProcess "stack" . (["--system-ghc", "--lock-file", "error-on-write"] ++)
  stack ["test", "--ghc-options=-Wall -Wcompat -Werror"]
  callProcess "cabal" ["check"]
  stack ["sdist"]
  callProcess "git" ["diff", "--exit-code", "--", "stack.yaml.lock"]
