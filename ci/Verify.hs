module Main (main) where

import Control.Exception (bracket)
import Control.Monad (forM_, unless, when)
import Data.Char (isSpace)
import Data.List (isInfixOf, isPrefixOf, sort)
import qualified Data.Set as Set
import System.Directory
import System.Environment (getArgs, getEnv, lookupEnv, setEnv, unsetEnv)
import System.Exit (ExitCode(..))
import System.FilePath ((</>), normalise, takeDirectory, takeExtension)
import System.Posix.Temp (mkdtemp)
import System.Process (callProcess, readProcess, readProcessWithExitCode)

main :: IO ()
main = do
  setEnv "GHC_ENVIRONMENT" "-"
  mapM_ unsetEnv ["GHC_PACKAGE_PATH", "STACK_YAML"]
  args <- getArgs
  case args of
    ["--archive-fixtures"] -> do
      temporary <- getTemporaryDirectory
      bracket (mkdtemp (temporary </> "client-archive-fixtures.XXXXXX")) removePathForcibly verifyManifest
      checkArchive "stack.yaml" ["--self-test"]
    _ -> verifyRelease args

verifyRelease :: [String] -> IO ()
verifyRelease args = do
  version <- case args of
    [] -> pure "9.10.3"
    [selected] | selected `elem` supported -> pure selected
    _ -> fail ("usage: runghc ci/Verify.hs [GHC version " ++ unwords supported ++ "]")
  forM_ [("ghc", version), ("stack", "3.11.1"), ("cabal", "3.16.1.0")] $ \(tool, wanted) -> do
    actual <- trim <$> readProcess tool ["--numeric-version"] ""
    unless (actual == wanted) (fail ("expected " ++ tool ++ " " ++ wanted ++ ", found " ++ actual))
  revision <- trim <$> readProcess "git" ["rev-parse", "HEAD"] ""
  expected <- lookupEnv "EXPECTED_SHA"
  forM_ expected $ \sha -> do
    unless (sha == revision) (fail ("expected Git revision " ++ sha ++ ", found " ++ revision))
    dirty <- readProcess "git" ["status", "--porcelain", "--untracked-files=normal"] ""
    unless (null dirty) (fail "exact-head verification requires a clean checkout")
  putStrLn ("Verifying Client " ++ revision ++ " with GHC " ++ version)
  let stackPlan = if version == "9.10.3" then "stack.yaml" else "ci/stack/" ++ version ++ ".yaml"
      stackArgs = ["--stack-yaml", stackPlan, "--system-ghc", "--no-install-ghc", "--lock-file", "error-on-write"]
      stack = callProcess "stack" . (stackArgs ++)
      askStack options = trim <$> readProcess "stack" (stackArgs ++ options) ""
      warnings = ["-Wall", "-Wcompat", "-Werror"]
  root <- getCurrentDirectory
  let work = root </> ".stack-work" </> "verification"
  createDirectoryIfMissing True work
  candidate <- mkdtemp (work </> version ++ "-")
  putStrLn ("Build and archive evidence at " ++ candidate)
  writeFile (candidate </> "client-revision.txt") (revision ++ "\n")

  docs <- concat <$> mapM (\dir -> map (dir </>) <$> treeFiles dir) docDirs
  let checkDocs directory = verifyDocs directory (releaseFiles ++ docs)
  callProcess "runghc" ["ci/CheckContributorDocs.hs", "--self-test"]
  checkDocs root
  callProcess "python3" ["ci/RenderManual.py", "--check"]
  -- Stack can regenerate the Cabal file before the drift check sees it.
  verifyManifest candidate
  checkArchive stackPlan ["--self-test"]
  callProcess "cabal" ["check"]
  stack ["test", "--run-tests", "--rerun-tests", "--haddock", "--no-haddock-deps", "--no-haddock-hyperlink-source", "--ghc-options=" ++ unwords warnings, "--ta", "--seed=9124"]
  docRoot <- askStack ["--haddock", "--no-haddock-deps", "--no-haddock-hyperlink-source", "path", "--local-doc-root"]
  checkHaddock root (docRoot </> "ollama-client-0.1.0.0")
  verifyInventory stackArgs
  readProcess "stack" (stackArgs ++ ["ls", "dependencies", "json"]) ""
    >>= writeFile (candidate </> "stack-dependencies.json")
  snapshotDB <- askStack ["path", "--snapshot-pkg-db"]
  apiUnit <- packageUnit [snapshotDB] "ollama-api"
  readProcess "ghc-pkg" (packageDBs [snapshotDB] ++ ["--ipid", "describe", "--expand-pkgroot", apiUnit]) ""
    >>= writeFile (candidate </> "ollama-api.conf")
  putStrLn ("Archive consumer API unit: " ++ apiUnit)
  let stackDir = candidate </> "stack"
      cabalDir = candidate </> "cabal"
  mapM_ (createDirectoryIfMissing True) [stackDir, cabalDir]
  stack ["sdist", "--tar-dir", stackDir]
  callProcess "cabal" ["sdist", "--output-directory=" ++ cabalDir]
  snapshotBin <- (</> "bin") <$> askStack ["path", "--snapshot-install-root"]
  files <- map normalise . lines <$> readProcess "cabal" ["sdist", "--list-only"] ""
  let inventory = candidate </> "expected-files.txt"
  writeFile inventory (unlines files)
  examples <- map ("examples" </>) <$> treeFiles "examples"
  let required = releaseFiles ++ docs ++ examples ++ ["ollama-client.cabal", "ci/consumer/Main.hs", "test/Fixture.hs"]
  forM_ required $ \file -> unless (file `elem` files) (fail ("Source inventory lacks " ++ file))
  forM_ [stackDir, cabalDir] $ \archiveDir ->
    verifyArchive (checkArchive stackPlan) checkDocs root archiveDir inventory snapshotDB snapshotBin apiUnit warnings
  callProcess "git" ["diff", "--exit-code", "--", "stack.yaml.lock", "ci/stack"]
  putStrLn ("Verified source and both archive consumers at Git revision " ++ revision)

supported :: [String]
supported = ["9.2.8", "9.4.8", "9.6.7", "9.8.4", "9.10.3", "9.12.4"]

releaseFiles :: [FilePath]
releaseFiles =
  [ "package.yaml", "LICENSE", "README.md", "CHANGELOG.md", "AGENTS.md", "CONTRIBUTING.md"
  , "SECURITY.md", "CLAUDE.md", "GEMINI.md", ".github/copilot-instructions.md"
  ]

docDirs :: [FilePath]
docDirs = ["manual", "design", "memory"]

verifyDocs :: FilePath -> [FilePath] -> IO ()
verifyDocs root files = callProcess "runghc"
  ("ci/CheckContributorDocs.hs" : root : filter ((== ".md") . takeExtension) files)

checkHaddock :: FilePath -> FilePath -> IO ()
checkHaddock root docs = callProcess "python3" [root </> "ci/RenderManual.py", "--check-haddock", docs]

verifyManifest :: FilePath -> IO ()
verifyManifest candidate = do
  existing <- findExecutable "hpack"
  hpack <- case existing of
    Just executable -> makeAbsolute executable
    Nothing -> do
      tools <- lookupEnv "ZEROSHOT_TOOLS"
      home <- getEnv "HOME"
      pure (maybe (home </> ".local") id tools </> "bin" </> "hpack")
  hpackVersion <- trim <$> readProcess hpack ["--version"] ""
  unless (hpackVersion == "hpack version 0.39.6") (fail ("expected Hpack 0.39.6, found " ++ hpackVersion))
  let scratch = candidate </> "manifest"
  createDirectory scratch
  forM_ releaseFiles $ \file -> do
    createDirectoryIfMissing True (takeDirectory (scratch </> file))
    copyFile file (scratch </> file)
  forM_ (["src", "test", "examples", "ci/consumer"] ++ docDirs) (\dir -> copyTree dir (scratch </> dir))
  withCurrentDirectory scratch $ callProcess hpack ["--force"]
  callProcess "diff" ["-u", "ollama-client.cabal", scratch </> "ollama-client.cabal"]

verifyInventory :: [String] -> IO ()
verifyInventory stackArgs = do
  exports <- readProcess "stack" (stackArgs ++ ["exec", "--", "ghci", "-v0", "-ignore-dot-ghci", "-package", "ollama-api"])
    ":browse Ollama.Native.Operations\n:quit\n"
  recipeSource <- readFile "test/InventoryCases.hs"
  let exported = Set.fromList
        [name | line <- lines exports, identifier <- take 1 (words line)
        , let name = reverse (takeWhile (/= '.') (reverse identifier)), "prepare" `isPrefixOf` name]
      witnessed = Set.fromList
        [takeWhile (\c -> c /= '/' && c /= '"') name
        | line <- lines recipeSource, let name = drop 2 (dropWhile (/= '(') line)
        , "prepare" `isPrefixOf` name]
  unless (exported == witnessed && Set.size exported == 46) $
    fail ("operation inventory differs from pinned API exports\nMissing: " ++ show (exported Set.\\ witnessed)
      ++ "\nExtra: " ++ show (witnessed Set.\\ exported))
  putStrLn "Reconciled the 46 inventory builders with the pinned API exports"

packageDBs :: [FilePath] -> [String]
packageDBs dbs = "--no-user-package-db" : map ("--package-db=" ++) dbs

packageUnit :: [FilePath] -> String -> IO String
packageUnit dbs name = do
  units <- words <$> readProcess "ghc-pkg" (packageDBs dbs ++ ["field", name, "id", "--simple-output"]) ""
  case units of
    [unit] -> pure unit
    _ -> fail ("Expected one registered unit of " ++ name ++ ", found " ++ show units)

checkArchive :: FilePath -> [String] -> IO ()
checkArchive stackPlan args = callProcess "stack"
  (["--stack-yaml", stackPlan, "--system-ghc", "--no-install-ghc", "--lock-file", "error-on-write",
    "exec", "--package", "zlib", "--", "runghc", "-package=zlib", "-ici", "ci/CheckArchive.hs"] ++ args)

verifyArchive :: ([String] -> IO ()) -> (FilePath -> IO ()) -> FilePath -> FilePath -> FilePath -> FilePath -> FilePath -> String -> [String] -> IO ()
verifyArchive check checkDocs root archiveDir inventory snapshotDB snapshotBin apiUnit warnings = do
  let package = "ollama-client-0.1.0.0"
      staging = archiveDir </> "staged"
      source = staging </> package
      archive = archiveDir </> package ++ ".tar.gz"
      installed = archiveDir </> "pkgdb"
      prefix = archiveDir </> "install"
      html = prefix </> "haddock"
      consumer = archiveDir </> "consumer"
      conf = archiveDir </> "ollama-client.conf"
      -- The pinned API is registered in the locked snapshot. The checkout
      -- Client lives in a separate package DB that is invisible here.
      databases = [snapshotDB, installed]
  check [root, package, inventory, archive, staging]
  checkDocs source
  copyFile inventory (archiveDir </> "contents.txt")
  callProcess "ghc-pkg" ["init", installed]
  withCurrentDirectory source $ do
    manifest <- readFile "ollama-client.cabal"
    unless (all (not . ("executable " `isPrefixOf`)) (lines manifest)) (fail "archive defines an executable")
    writeFile "Setup.hs" "import Distribution.Simple (defaultMain)\nmain :: IO ()\nmain = defaultMain\n"
    let setup buildDir command options = callProcess "runghc"
          (["-package-env=-", "Setup.hs", command, "--builddir=" ++ buildDir] ++ options)
        testSetup = setup "dist-test"
        installSetup = setup "dist-install"
        configure = ["--ghc-options=" ++ unwords warnings,
                     "--extra-prog-path=" ++ snapshotBin, "--prefix=" ++ prefix,
                     "--dependency=ollama-api=" ++ apiUnit,
                     "--package-db=clear", "--package-db=global"]
          ++ map ("--package-db=" ++) databases
    testSetup "configure" ("--enable-tests" : configure)
    testSetup "build" []
    testSetup "test" ["--show-details=always", "--test-option=--seed=9124"]
    installSetup "configure" (["--disable-tests", "--htmldir=" ++ html] ++ configure)
    installSetup "build" []
    installSetup "haddock" []
    installSetup "copy" []
    installSetup "register" ["--gen-pkg-config=" ++ conf]
  checkHaddock root html
  callProcess "ghc-pkg" (packageDBs databases ++ ["register", conf])
  clientUnit <- packageUnit databases package
  let registeredField field = words <$> readProcess "ghc-pkg"
        (packageDBs databases ++ ["--ipid", "field", clientUnit, field, "--simple-output"]) ""
  dependencies <- registeredField "depends"
  unless (apiUnit `elem` dependencies) (fail ("Archive Client did not link the locked API unit " ++ apiUnit))
  modules <- registeredField "exposed-modules"
  unless (modules == ["Ollama.Native.Client"]) (fail ("unexpected archive exports " ++ show modules))
  hidden <- registeredField "hidden-modules"

  createDirectory consumer
  copyTree (source </> "examples") (consumer </> "examples")
  copyFile (source </> "ci/consumer/Main.hs") (consumer </> "Main.hs")
  copyFile (source </> "test/Fixture.hs") (consumer </> "Fixture.hs")
  let ghcPackages packages =
        ["-package-env", "-", "-clear-package-db", "-global-package-db", "-hide-all-packages", "-i"]
        ++ concatMap (\db -> ["-package-db", db]) databases
        ++ concatMap (\pkg -> ["-package", pkg]) packages
      ghcUnits = ["-package-id", clientUnit, "-package-id", apiUnit]
  withCurrentDirectory consumer $ do
    callProcess "ghc" (warnings ++ ["-threaded"] ++ ghcPackages
      ["base", "bytestring", "text", "async", "cryptohash-sha256", "network", "temporary"]
      ++ ghcUnits ++ ["-i.", "-iexamples", "--make", "Main.hs", "-outputdir", "objects", "-o", "consume"])
    callProcess "./consume" []
    forM_ hidden $ \modName -> do
      let probe = modName ++ ".hs"
      writeFile probe ("module Probe where\nimport " ++ modName ++ " ()\n")
      (code, out, err) <- readProcessWithExitCode "ghc"
        (ghcPackages ["base"] ++ ["-package-id", clientUnit, "-fno-code", probe]) ""
      writeFile (modName ++ ".log") (out ++ err)
      unless (code /= ExitSuccess && all (`isInfixOf` err) ["hidden module", modName]) $
        fail ("Expected an installed hidden-module diagnostic for " ++ modName ++ "\n" ++ out ++ err)
    putStrLn ("Verified " ++ show (length hidden) ++ " hidden imports for " ++ package)
  putStrLn ("Verified and installed " ++ archive)

copyTree :: FilePath -> FilePath -> IO ()
copyTree source target = do
  createDirectoryIfMissing True target
  files <- treeFiles source
  forM_ files $ \file -> do
    createDirectoryIfMissing True (takeDirectory (target </> file))
    copyFile (source </> file) (target </> file)

treeFiles :: FilePath -> IO [FilePath]
treeFiles root = do
  rejectLink root
  walk root
  where
    walk path = do
      entries <- sort <$> listDirectory path
      fmap concat $ mapM (visit path) entries
    visit path entry = do
      let file = path </> entry
      rejectLink file
      directory <- doesDirectoryExist file
      if directory then map (entry </>) <$> walk file else pure [entry]
    rejectLink file = do
      linked <- pathIsSymbolicLink file
      when linked (fail ("Symlink in package sources: " ++ file))

trim :: String -> String
trim = reverse . dropWhile isSpace . reverse . dropWhile isSpace
