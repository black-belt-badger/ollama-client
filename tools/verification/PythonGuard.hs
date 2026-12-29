module PythonGuard (verifyPython) where

import Control.Exception (bracket)
import Control.Monad (unless, void, when)
import Data.List (isInfixOf, isPrefixOf)
import System.Directory (createDirectoryIfMissing, doesFileExist, removeFile, removePathForcibly)
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode(..))
import System.FilePath ((</>))
import System.Posix.Temp (mkdtemp)
import System.Process (callProcess, env, proc, readCreateProcess, readCreateProcessWithExitCode, readProcess)

-- The executable-only extra dependency installs in this plan's snapshot.
-- Never select a guard from the user's PATH or the Client's package plan.
verifyPython :: FilePath -> FilePath -> FilePath -> IO ()
verifyPython evidence cabal stack = do
  let plan = ["--stack-yaml", "tools/python-guard/stack.yaml", "--system-ghc",
              "--no-install-ghc", "--lock-file", "error-on-write"]
  snapshot <- oneLine "stack" (plan ++ ["path", "--snapshot-install-root"])
  let guard = snapshot </> "bin" </> "python-guard"
  -- Stack keys the snapshot by the locked package tree. Re-targeting an
  -- installed executable-only extra-dep can fetch the whole Hackage index.
  installed <- doesFileExist guard
  unless installed $
    callProcess "stack" (plan ++ ["build", "--no-copy-bins", "python-guard"])
  target <- lookupEnv "PYTHON_GUARD_BASE"
  ci <- lookupEnv "GITHUB_ACTIONS"
  base <- case target of
    Just sha -> pure sha
    Nothing | ci == Just "true" -> fail "CI must supply PYTHON_GUARD_BASE"
    Nothing -> oneLine "git" ["rev-parse", "HEAD"]
  -- Only the pre-adoption commit lacks a policy. Bind that one bootstrap
  -- to the empty inventory, even if a PR stages its own expanded baseline.
  mode <- if base == "da28b67f75e7de270ee1fcad6330a734d1d875bf"
    then do
      callProcess "git" ["cat-file", "-e", base ++ "^{commit}"]
      pure ["validate", "."]
    else pure ["check", ".", base]
  putStrLn ("Checking Python inventory against " ++ base)
  observed <- readProcess guard (mode ++ archives cabal stack) ""
  unless (observed == emptyInventory) (fail "Client requires zero Python findings in Git, Cabal and Stack")
  writeFile (evidence </> "python-guard.jsonl") observed
  bracket (mkdtemp (evidence </> "guard-fixtures-")) removePathForcibly (fixtures guard)

emptyInventory :: String
emptyInventory = "{\"archives\":[\"cabal\",\"stack\"],\"version\":1}\n"

archives :: FilePath -> FilePath -> [String]
archives cabal stack = ["--archive", "cabal", cabal, "--archive", "stack", stack]

oneLine :: FilePath -> [String] -> IO String
oneLine command args = do
  output <- readProcess command args ""
  singleLine command output

singleLine :: String -> String -> IO String
singleLine command output = case lines output of
  [value] | not (null value) -> pure value
  _ -> fail ("Unexpected output from " ++ command)

-- Each mutation runs against a disposable Git index and actual tar files.
-- Check the diagnostic as well as the exit status to exclude setup failures.
fixtures :: FilePath -> FilePath -> IO ()
fixtures guard scratch = do
  -- Git hooks can export an absolute index or work tree. Keep every
  -- fixture child, including the guard's own Git calls, in the sandbox.
  inherited <- getEnvironment
  let isolated = [("GIT_CONFIG_GLOBAL", "/dev/null"), ("GIT_CONFIG_NOSYSTEM", "1")]
                 ++ filter (not . isPrefixOf "GIT_" . fst) inherited
      child tool args = (proc tool args) {env = Just isolated}
      root = scratch </> "client"
      dist = scratch </> "package"
      cabal = scratch </> "cabal.tar.gz"
      stack = scratch </> "stack.tar.gz"
      gitOutput args = readCreateProcess (child "git" (["-C", root] ++ args)) ""
      git = void . gitOutput
      stage file contents = writeFile (root </> file) contents >> git ["add", "--", file]
      commit = do
        git ["-c", "user.name=Guard fixture", "-c", "user.email=guard@example.invalid",
             "-c", "commit.gpgsign=false", "commit", "-qm", "Reviewed inventory"]
        gitOutput ["rev-parse", "HEAD"] >>= singleLine "git"
      pack archive = callProcess "tar" ["-czf", archive, "-C", dist, "."]
      invoke args = readCreateProcessWithExitCode (child guard (args ++ archives cabal stack)) ""
      check base = invoke ["check", root, base]
      accept base = do
        (code, _, err) <- check base
        unless (code == ExitSuccess) (fail ("Expected clean guard fixture: " ++ err))
      reject base needles = do
        (code, _, err) <- check base
        when (code == ExitSuccess || not (all (`isInfixOf` err) needles)) $
          fail ("Expected guard refusal " ++ show needles ++ ", got " ++ show code ++ " " ++ err)
      workflow = ".github/workflows/ci.yml"
      steps = "jobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok\n"
      launch = "      - run: python3 -c 'print(1)'\n"
      policy = ".python-guard.jsonl"
  createDirectoryIfMissing True (root </> ".github/workflows")
  createDirectoryIfMissing True dist
  git ["init", "-q"]
  stage policy emptyInventory
  stage "README.md" "The upstream Python SDK supports streaming.\n"
  stage workflow steps
  pack cabal
  pack stack
  clean <- commit
  accept clean
  stage ".github/helper.py" "pass\n"
  reject clean ["added", ".github/helper.py"]
  git ["rm", "-q", "--cached", ".github/helper.py"]
  removeFile (root </> ".github/helper.py")
  stage workflow (steps ++ launch)
  reject clean ["added", workflow, "python3 -c"]
  stage workflow steps
  writeFile (dist </> "extra.py") "pass\n"
  pack cabal
  reject clean ["added", "cabal", "extra.py"]
  removeFile (dist </> "extra.py")
  pack cabal
  writeFile (dist </> "launch") "#!/usr/bin/env python3\n"
  pack stack
  reject clean ["added", "stack", "launch", "shebang"]
  removeFile (dist </> "launch")
  pack stack
  accept clean

  -- A synthetic nonzero target exercises occurrence counts without ever
  -- allowing an interpreter in the real Client policy.
  stage workflow (steps ++ launch)
  proposed <- readCreateProcess (child guard (["inventory", root] ++ archives cabal stack)) ""
  stage policy proposed
  reject clean ["not approved by target", workflow]
  single <- commit
  accept single
  stage workflow (steps ++ launch ++ launch)
  reject single ["expected 1, found 2", workflow]
  stage workflow steps
  reject single ["stale", workflow]
  stage policy emptyInventory
  accept single
  accept clean
  putStrLn "Python guard fixtures passed (script, inline, archive, baseline, duplicate, retirement)"
