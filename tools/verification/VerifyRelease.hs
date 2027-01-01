module Main (main) where

import Control.Exception (bracket)
import Control.Monad (forM_, unless, when)
import Data.Char (isSpace)
import Data.List (isInfixOf, isPrefixOf, sort)
import qualified Data.Set as Set
import PythonGuard (verifyPython)
import System.Directory
import System.Environment (getArgs, getEnv, getEnvironment, lookupEnv, setEnv, unsetEnv)
import System.Exit (ExitCode(..))
import System.FilePath ((</>), normalise, takeDirectory, takeExtension)
import System.Info (arch, os)
import System.IO (hPutStr, stderr)
import System.Posix.Temp (mkdtemp)
import System.Process (callProcess, readProcess, readProcessWithExitCode)

main :: IO ()
main = do
  setEnv "GHC_ENVIRONMENT" "-"
  mapM_ unsetEnv ["GHC_PACKAGE_PATH", "STACK_YAML"]
  mapM_ unsetEnv . filter ("HSPEC_" `isPrefixOf`) . map fst =<< getEnvironment
  args <- getArgs
  case args of
    ["--python-guard"] -> do
      let work = ".stack-work" </> "verification"
      createDirectoryIfMissing True work
      candidate <- makeAbsolute =<< mkdtemp (work </> "python-guard-")
      verifyManifest candidate
      cabalArchive (candidate </> "cabal")
      callProcess "stack" ["--stack-yaml", "stack.yaml", "--system-ghc", "--no-install-ghc",
                           "--lock-file", "error-on-write", "sdist", "--tar-dir", candidate </> "stack"]
      checkPythonArchives candidate
      putStrLn ("Python inventory at " ++ candidate </> "python-guard.jsonl")
    ["--archive-fixtures"] -> do
      temporary <- getTemporaryDirectory
      bracket (mkdtemp (temporary </> "client-archive-fixtures.XXXXXX")) removePathForcibly $ \scratch -> do
        verifyManifest scratch
        checkCabalProjectIsolation scratch
      checkPackage ["archive-fixtures"]
    ["--render-guides"] -> checkPackage ["render-guides", "."]
    _ -> verifyRelease args

verifyRelease :: [String] -> IO ()
verifyRelease args = do
  (candidateInput, planArgs) <- case args of
    "--candidate" : archive : rest -> do
      path <- makeAbsolute archive
      pure (Just path, rest)
    _ -> pure (Nothing, args)
  version <- case planArgs of
    [] -> pure "9.10.3"
    [selected] | selected `elem` supported -> pure selected
    _ -> fail ("usage: ./tools/verify-release [--candidate CABAL_ARCHIVE] [GHC version " ++ unwords supported ++ "]")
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
  let stackArgs = ["--stack-yaml", stackPlan version, "--system-ghc", "--no-install-ghc", "--lock-file", "error-on-write"]
      stack = callProcess "stack" . (stackArgs ++)
      askStack options = trim <$> readProcess "stack" (stackArgs ++ options) ""
      warnings = ["-Wall", "-Wcompat", "-Werror"]
  root <- getCurrentDirectory
  let work = root </> ".stack-work" </> "verification"
  createDirectoryIfMissing True work
  candidate <- mkdtemp (work </> version ++ "-")
  putStrLn ("Build and archive evidence at " ++ candidate)
  writeFile (candidate </> "client-revision.txt") (revision ++ "\n")
  let stackDir = candidate </> "stack"
      cabalDir = candidate </> "cabal"
  createDirectory cabalDir
  forM_ candidateInput $ \input ->
    checkPackage ["snapshot-archive", input, cabalDir </> package ++ ".tar.gz"]

  -- Stack can regenerate the Cabal file before the drift check sees it.
  verifyManifest candidate
  files <- cabalInventory
  let inventory = candidate </> "expected-files.txt"
      archiveDocs = candidate </> "archive-docs.txt"
      checkoutDocs = candidate </> "checkout-docs.txt"
      markdown = filter ((== ".md") . takeExtension)
  writeFile inventory (unlines files)
  writeFile archiveDocs (unlines (markdown files))
  tracked <- gitFiles
  writeFile checkoutDocs (unlines (markdown tracked))
  checkPackage ["doc-fixtures"]
  checkPackage ["check-guides", root]
  checkPackage ["docs", root, checkoutDocs]
  checkPackage ["archive-fixtures"]
  checkCabalProjectIsolation candidate
  callProcess "cabal" ["check"]
  stack ["build", "--test", "--no-run-tests", "--no-copy-bins", "--haddock",
    "--no-haddock-deps", "--no-haddock-hyperlink-source", "--ghc-options=" ++ unwords warnings]
  dist <- askStack ["path", "--dist-dir"]
  runCheckoutTests (candidate </> "checkout-tests.log") (root </> dist </> "build/client-spec/client-spec")
  docRoot <- askStack ["--haddock", "--no-haddock-deps", "--no-haddock-hyperlink-source", "path", "--local-doc-root"]
  checkPackage ["haddock", docRoot </> package]
  readProcess "stack" (stackArgs ++ ["ls", "dependencies", "json"]) ""
    >>= writeFile (candidate </> "stack-dependencies.json")
  stackRoot <- askStack ["path", "--stack-root"]
  snapshotDB <- askStack ["path", "--snapshot-pkg-db"]
  writeFile (candidate </> "stack-root.txt") (stackRoot ++ "\n")
  writeFile (candidate </> "snapshot-package-db.txt") (snapshotDB ++ "\n")
  apiUnit <- packageUnit [snapshotDB] "ollama-api"
  verifyInventory stackArgs apiUnit
  readProcess "ghc-pkg" (packageDBs [snapshotDB] ++ ["--ipid", "describe", "--expand-pkgroot", apiUnit]) ""
    >>= writeFile (candidate </> "ollama-api.conf")
  putStrLn ("Archive consumer API unit: " ++ apiUnit)
  createDirectory stackDir
  stack ["sdist", "--tar-dir", stackDir]
  case candidateInput of
    Nothing -> cabalArchive cabalDir
    Just _ -> pure ()
  snapshotBin <- (</> "bin") <$> askStack ["path", "--snapshot-install-root"]
  let required = releaseFiles ++ ["ollama-client.cabal", "packaging/consumer/Main.hs", "test/Fixture.hs",
                                  "examples/OllamaExamples.hs", "examples/StructuredOutput.hs",
                                  "examples/local-chat/Main.hs", "examples/local-chat/README.md",
                                  "examples/local-chat/package.yaml", "examples/local-chat/ollama-client-quickstart.cabal",
                                  "examples/local-chat/fixture/Main.hs", "examples/local-chat/fixture/support/Loopback.hs"]
  forM_ required $ \file -> unless (file `elem` files) (fail ("Source inventory lacks " ++ file))
  let staged archiveDir = archiveDir </> "staged"
  forM_ [stackDir, cabalDir] $ \archiveDir -> do
    let archive = archiveDir </> package ++ ".tar.gz"
    checkPackage ["archive", root, package, inventory, archive, staged archiveDir]
    checkPackage ["docs", staged archiveDir </> package, archiveDocs]
    copyFile inventory (archiveDir </> "contents.txt")
  when (version == "9.10.3") (checkPythonArchives candidate)
  verifyConsumer cabalDir snapshotDB snapshotBin apiUnit warnings version
  callProcess "git" ["diff", "--exit-code", "--", "stack.yaml.lock", "packaging/stack"]
  putStrLn ("Verified both archives and the Cabal archive consumer at Git revision " ++ revision)

package :: String
package = "ollama-client-0.1.1.0"

checkPythonArchives :: FilePath -> IO ()
checkPythonArchives candidate = verifyPython candidate (archive "cabal") (archive "stack")
  where archive label = candidate </> label </> package ++ ".tar.gz"

supported :: [String]
supported = ["9.2.8", "9.4.8", "9.6.7", "9.8.4", "9.10.3", "9.12.4", "9.12.5"]

stackPlan :: String -> FilePath
stackPlan "9.10.3" = "stack.yaml"
stackPlan version = "packaging/stack/" ++ version ++ ".yaml"

hspecOptions :: [String]
hspecOptions = ["--ignore-dot-hspec", "--fail-on=empty", "--seed=9124"]

-- Stack appends test arguments from its local configuration. Invoke the
-- executable ourselves so Hspec receives only the release verifier's options.
runCheckoutTests :: FilePath -> FilePath -> IO ()
runCheckoutTests logPath suite = do
  (status, out, err) <- readProcessWithExitCode suite ("--format=specdoc" : hspecOptions) ""
  writeFile logPath (out ++ err)
  putStr (out ++ err)
  unless (status == ExitSuccess) (fail ("Checkout Client suite failed: " ++ logPath))
  -- Dry-run mode can report the expected example count with success.
  unless ("+++ OK, passed" `isInfixOf` out) (fail ("Checkout suite produced no QuickCheck results: " ++ logPath))

cabalInventory :: IO [FilePath]
cabalInventory = map normalise . lines <$> readProcess "cabal" ["sdist", "--ignore-project", "--list-only"] ""

cabalArchive :: FilePath -> IO ()
cabalArchive destination = callProcess "cabal" ["sdist", "--ignore-project", "--output-directory=" ++ destination]

checkCabalProjectIsolation :: FilePath -> IO ()
checkCabalProjectIsolation scratch = do
  let parent = scratch </> "cabal-project-fixture"
      source = parent </> "nested"
      archives = parent </> "archives"
  createDirectoryIfMissing True source
  writeFile (parent </> "cabal.project") "packages: ./missing-package\n"
  writeFile (source </> "nested.cabal") (unlines
    [ "cabal-version: 2.4", "name: nested", "version: 0.1.0.0", "build-type: Simple"
    , "library", "  exposed-modules: Nested", "  default-language: Haskell2010"
    ])
  writeFile (source </> "Nested.hs") "module Nested where\n"
  withCurrentDirectory source $ do
    inventory <- cabalInventory
    unless (sort inventory == ["Nested.hs", "nested.cabal"]) (fail ("Unexpected nested Cabal inventory: " ++ show inventory))
    cabalArchive archives
    produced <- doesFileExist (archives </> "nested-0.1.0.0.tar.gz")
    unless produced (fail "Expected nested source archive despite the unrelated parent project")

releaseFiles :: [FilePath]
releaseFiles =
  [ "package.yaml", "LICENSE", "README.md", "CHANGELOG.md", "AGENTS.md", "CONTRIBUTING.md"
  , "SECURITY.md", "CLAUDE.md", "GEMINI.md", ".github/copilot-instructions.md"
  , ".agents/HARNESS.md", ".agents/past.md", ".agents/present.md"
  , ".agents/workflow-v1.md", ".agents/agents/haskell-reviewer.md"
  , "docs/README.md", "docs/agents.md", "docs/user/README.md"
  , "docs/user/public-client-guide.md", "docs/user/cookbook.md"
  , "docs/user/README.html", "docs/user/public-client-guide.html", "docs/user/cookbook.html"
  , "docs/developer/architecture/README.md"
  , "docs/developer/architecture/client-components.puml", "docs/developer/architecture/client-components.svg"
  , "docs/developer/architecture/chat-stream.puml", "docs/developer/architecture/chat-stream.svg"
  , "docs/developer/requirements/future.md", "docs/developer/requirements/scrapbook.md"
  ]

gitFiles :: IO [FilePath]
gitFiles = do
  files <- readProcess "git" ["ls-files", "-z"] ""
  pure (splitFiles files)
  where
    splitFiles [] = []
    splitFiles paths = let (file, rest) = break (== '\0') paths in file : splitFiles (drop 1 rest)

checkPackage :: [String] -> IO ()
checkPackage args = do
  checker <- getEnv "OLLAMA_VERIFY_CHECK_PACKAGE"
  case args of
    ["archive-fixtures"] -> callProcess "timeout" ["--kill-after=5s", "90s", checker, "archive-fixtures"]
    _ -> callProcess checker args

verifyManifest :: FilePath -> IO ()
verifyManifest candidate = do
  existing <- findExecutable "hpack"
  hpack <- case existing of
    Just path -> makeAbsolute path
    Nothing -> do
      tools <- lookupEnv "ZEROSHOT_TOOLS"
      home <- getEnv "HOME"
      pure (maybe (home </> ".local") id tools </> "bin" </> "hpack")
  hpackVersion <- trim <$> readProcess hpack ["--version"] ""
  unless (hpackVersion == "hpack version 0.39.6") (fail ("expected Hpack 0.39.6, found " ++ hpackVersion))
  let scratch = candidate </> "manifest"
  createDirectory scratch
  forM_ (filter (not . ("docs/" `isPrefixOf`)) releaseFiles) $ \file -> do
    createDirectoryIfMissing True (takeDirectory (scratch </> file))
    copyFile file (scratch </> file)
  forM_ ["src", "test", "docs", "examples", "packaging/consumer"] (\dir -> copyTree dir (scratch </> dir))
  withCurrentDirectory scratch $ callProcess hpack ["--force"]
  callProcess "diff" ["-u", "ollama-client.cabal", scratch </> "ollama-client.cabal"]
  let quickstart = "examples/local-chat"
  withCurrentDirectory (scratch </> quickstart) $ callProcess hpack ["--force"]
  let appManifest = quickstart </> "ollama-client-quickstart.cabal"
  callProcess "diff" ["-u", appManifest, scratch </> appManifest]

verifyInventory :: [String] -> String -> IO ()
verifyInventory stackArgs apiUnit = do
  exports <- readProcess "stack" (stackArgs ++ ["exec", "--", "ghci", "-v0", "-ignore-dot-ghci", "-package-id", apiUnit])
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

verifyConsumer :: FilePath -> FilePath -> FilePath -> String -> [String] -> String -> IO ()
verifyConsumer archiveDir snapshotDB snapshotBin apiUnit warnings compiler = do
  checkout <- getCurrentDirectory
  let source = archiveDir </> "staged" </> package
      installed = archiveDir </> "pkgdb"
      prefix = archiveDir </> "install"
      html = prefix </> "haddock"
      consumer = archiveDir </> "consumer"
      conf = archiveDir </> "ollama-client.conf"
      descriptor = source </> "ollama-client.cabal"
      buildHackageDocs = compiler == "9.10.3"
      codecFlag = "modern-autodocodec"
      -- The pinned API is registered in the locked snapshot. The checkout
      -- Client lives in a separate package DB that is invisible here.
      databases = [snapshotDB, installed]
      setup command options = callProcess "runghc"
        (["-package-env=-", "Setup.hs", command, "--builddir=dist-archive"] ++ options)
      configure = ["--ghc-options=" ++ unwords warnings,
                   "--extra-prog-path=" ++ snapshotBin, "--prefix=" ++ prefix,
                   "--dependency=ollama-api=" ++ apiUnit,
                   "--package-db=clear", "--package-db=global"]
        ++ map ("--package-db=" ++) databases
  when buildHackageDocs $ do
    let archive = archiveDir </> package ++ ".tar.gz"
    revision <- takeWhile (not . isSpace) <$> readProcess "sha256sum" ["--", archive] ""
    callProcess (checkout </> "tools/haddock-bundles")
      [ "--policy", checkout </> "tools/haddock-coverage.json"
      , "check-coverage", descriptor, "lib", revision, arch ++ "-" ++ os, "ghc-" ++ compiler
      , "--flag", codecFlag ++ "=false"
      ]
  callProcess "ghc-pkg" ["init", installed]
  withCurrentDirectory source $ do
    manifest <- readFile "ollama-client.cabal"
    unless (all (not . ("executable " `isPrefixOf`)) (lines manifest)) (fail "archive defines an executable")
    writeFile "Setup.hs" "import Distribution.Simple (defaultMain)\nmain :: IO ()\nmain = defaultMain\n"
    setup "configure" (["--enable-tests", "--htmldir=" ++ html]
      ++ ["--flags=-" ++ codecFlag | buildHackageDocs] ++ configure)
    setup "build" []
    setup "test" ("--show-details=always" : map ("--test-option=" ++) hspecOptions)
    setup "haddock" []
    setup "copy" []
    setup "register" ["--gen-pkg-config=" ++ conf]
    when buildHackageDocs $ do
      let output = archiveDir </> "hackage-docs"
          raw = output </> "raw.tar.gz"
      createDirectory output
      setup "haddock" ["--for-hackage"]
      callProcess "tar" ["--format=ustar", "-czf", raw, "-C", "dist-archive/doc/html", package ++ "-docs"]
      let locks = map (\version -> checkout </> stackPlan version ++ ".lock") supported
      checkPackage (["prepare-hackage-docs", raw, output] ++ locks)
  checkPackage ["haddock", html]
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
  copyFile (source </> "packaging/consumer/Main.hs") (consumer </> "Main.hs")
  copyFile (source </> "test/Fixture.hs") (consumer </> "Fixture.hs")
  let ghcPackages packages =
        ["-package-env", "-", "-clear-package-db", "-global-package-db", "-hide-all-packages", "-i"]
        ++ concatMap (\db -> ["-package-db", db]) databases
        ++ concatMap (\pkg -> ["-package", pkg]) packages
      ghcUnits = ["-package-id", clientUnit, "-package-id", apiUnit]
  withCurrentDirectory consumer $ do
    callProcess "ghc" (warnings ++ ["-threaded"] ++ ghcPackages
      ["base", "aeson", "autodocodec", "bytestring", "text", "async", "cryptohash-sha256", "network", "temporary"]
      ++ ghcUnits ++ ["-i.", "-iexamples", "-iexamples/local-chat/fixture/support",
                      "--make", "Main.hs", "-outputdir", "objects", "-o", "consume"])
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
  let quickstart = consumer </> "examples/local-chat"
  copyFile (source </> "Setup.hs") (quickstart </> "Setup.hs")
  withCurrentDirectory quickstart $ do
    setup "configure" (configure ++ ["--dependency=ollama-client=" ++ clientUnit])
    setup "build" []
    let appBinary name = "dist-archive/build" </> name </> name
    (status, out, err) <- readProcessWithExitCode
      (appBinary "ollama-chat-fixture") [appBinary "ollama-chat"] ""
    writeFile (archiveDir </> "quickstart.log") (out ++ err)
    putStr out
    hPutStr stderr err
    unless (status == ExitSuccess) (fail "Installed Cabal quickstart fixture failed")
  putStrLn ("Verified and installed " ++ source)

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
