module Main (main) where

import Control.Exception (onException)
import SourceArchive (againstSource, stageArchive)
import SourceArchiveFixtures (archiveFixtures)
import System.Directory (createDirectory, removePathForcibly)
import System.Environment (getArgs)
import System.Exit (die)

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--self-test"] -> archiveFixtures
    [root, package, inventory, candidate, destination] -> do
      expected <- lines <$> readFile inventory
      verified <- againstSource root package expected candidate
      createDirectory destination
      _ <- stageArchive destination verified `onException` removePathForcibly destination
      pure ()
    _ -> die "Usage: CheckArchive ROOT PACKAGE INVENTORY ARCHIVE NEW_STAGING_DIRECTORY"
