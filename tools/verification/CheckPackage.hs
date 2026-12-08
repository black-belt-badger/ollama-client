module Main (main) where

import CheckDocs (checkDocs, checkGuides, checkHaddock, checkLinks, docFixtures, renderGuides)
import Control.Exception (onException)
import SourceArchive (againstSource, stageArchive)
import SourceArchiveFixtures (archiveFixtures)
import System.Directory (createDirectory, removePathForcibly)
import System.Environment (getArgs, getExecutablePath)
import System.Exit (die)

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["archive-fixtures"] -> archiveFixtures
    ["doc-fixtures"] -> getExecutablePath >>= docFixtures
    ["doc-fixture", root, file] -> checkLinks root file
    ["docs", root, inventory] -> readFile inventory >>= checkDocs root . lines
    ["check-guides", root] -> checkGuides root
    ["render-guides", root] -> renderGuides root
    ["haddock", root] -> checkHaddock root
    ["archive", root, package, inventory, candidate, destination] -> do
      expected <- lines <$> readFile inventory
      verified <- againstSource root package expected candidate
      createDirectory destination
      _ <- stageArchive destination verified `onException` removePathForcibly destination
      pure ()
    _ -> die "Usage: check-package archive ROOT PACKAGE INVENTORY ARCHIVE STAGING | docs ROOT INVENTORY | check-guides ROOT | render-guides ROOT | haddock ROOT | archive-fixtures | doc-fixtures"
