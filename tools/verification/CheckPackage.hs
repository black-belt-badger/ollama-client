module Main (main) where

import CheckDocs (checkDocs, checkGuides, checkHaddock, checkHackageDocs, checkLinks, docFixtures,
                  prepareHackageDocs, renderGuides)
import Control.Exception (onException)
import SourceArchive (againstSource, snapshotArchive, stageArchive)
import SourceArchiveFixtures (archiveFixtures)
import System.Directory (createDirectory, removePathForcibly)
import System.Environment (getArgs, getExecutablePath)
import System.Exit (die)

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["archive-fixtures"] -> archiveFixtures
    ["snapshot-archive", input, destination] -> snapshotArchive input destination
    ["doc-fixtures"] -> getExecutablePath >>= docFixtures
    ["render-guides", root] -> renderGuides root
    ["check-guides", root] -> checkGuides root
    ["doc-fixture", root, file] -> checkLinks root file
    ["docs", root, inventory] -> readFile inventory >>= checkDocs root . lines
    ["haddock", root] -> checkHaddock root
    "prepare-hackage-docs" : archive : output : locks@(_ : _) -> prepareHackageDocs archive output locks
    "check-hackage-docs" : archive : locks@(_ : _) -> checkHackageDocs archive locks
    ["archive", root, package, inventory, candidate, destination] -> do
      expected <- lines <$> readFile inventory
      verified <- againstSource root package expected candidate
      createDirectory destination
      _ <- stageArchive destination verified `onException` removePathForcibly destination
      pure ()
    _ -> die ("Usage: check-package archive ROOT PACKAGE INVENTORY ARCHIVE STAGING | docs ROOT INVENTORY"
      ++ " | haddock ROOT | prepare-hackage-docs ARCHIVE OUTPUT LOCK... | check-hackage-docs ARCHIVE LOCK..."
      ++ " | snapshot-archive INPUT DESTINATION | archive-fixtures | doc-fixtures | render-guides ROOT | check-guides ROOT")
