module SourceArchiveFixtures (archiveFixtures, archiveFixturesWith) where

import qualified Codec.Compression.Zlib as Zlib
import Control.Exception (IOException, bracket, try)
import Control.Monad (forM_, unless, void, when)
import qualified Data.ByteString as Bytes
import qualified Data.ByteString.Char8 as Char8
import qualified Data.ByteString.Lazy as Lazy
import Data.Bits (xor)
import Data.List (isInfixOf)
import SourceArchive (Archive, againstReference, againstSource, documentationTree, fileNames, stageArchive)
import System.Directory
  ( createDirectory, createDirectoryIfMissing, doesPathExist, getTemporaryDirectory, removePathForcibly )
import System.Exit (ExitCode (ExitSuccess))
import System.FilePath ((</>), takeDirectory)
import System.IO (IOMode (WriteMode), withBinaryFile)
import System.Posix.Temp (mkdtemp)
import System.Process (CreateProcess (std_out), StdStream (UseHandle), proc, withCreateProcess, waitForProcess)
import Text.Printf (printf)

archiveFixtures :: IO ()
archiveFixtures = archiveFixturesWith []

archiveFixturesWith :: [FilePath -> FilePath -> FilePath -> IO ()] -> IO ()
archiveFixturesWith entryPoints = do
  temporary <- getTemporaryDirectory
  bracket (mkdtemp (temporary </> "archive-fixtures.")) removePathForcibly $ \work -> do
    let ref = work </> "reference.tar.gz"
        candidate = work </> "candidate.tar.gz"
        raw = work </> "fixture.tar"
        contents = Char8.pack "checked\n"
        entry = regular "package/README.md" contents
        directory = tarHeader "package/" '5' 0
        members = directory <> entry
        end = Bytes.replicate 1024 0
        block = Bytes.replicate 512 0
        writeTar destination bytes = Bytes.writeFile raw bytes >> compress raw destination
        checkers =
          [ stageVerified (againstReference ref)
          , stageVerified (againstSource work "package" ["README.md"])
          ] ++ map ($ ref) entryPoints
    Bytes.writeFile (work </> "README.md") contents
    writeTar ref (members <> end)
    original <- Bytes.readFile ref
    writeTar candidate Bytes.empty
    emptyMember <- Bytes.readFile candidate

    writeTar candidate (end <> block)
    lastMember <- Bytes.readFile candidate
    writeTar candidate members
    firstMember <- Bytes.readFile candidate
    forM_ [("single", original), ("concatenated", firstMember <> lastMember)] $ \(label, valid) -> do
      Bytes.writeFile candidate valid
      forM_ (zip [(1 :: Int)..] checkers) $ \(index, verify) -> do
        let destination = work </> (label ++ "-" ++ show index)
        verify candidate destination
        actual <- Bytes.readFile (destination </> "package/README.md")
        unless (actual == contents) (fail "Valid archive did not stage the expected bytes")

    let reject label diagnostic = forM_ checkers $ \verify ->
          rejectArchive (verify candidate (work </> "rejected")) (work </> "rejected") label diagnostic
    -- The same ordinary tar in another compression format must fail before staging.
    Lazy.writeFile candidate (Zlib.compress (Lazy.fromStrict (members <> end)))
    reject "zlib format" "Invalid gzip stream"
    Bytes.writeFile candidate (original <> Char8.pack "\n")
    reject "data after gzip" "Invalid gzip stream"
    forM_
      [ ("gzip checksum", flipByte (Bytes.length original - 8) original)
      , ("gzip size", flipByte (Bytes.length original - 1) original)
      , ("gzip trailer", Bytes.take (Bytes.length original - 8) original)
      , ("later gzip trailer", original <> Bytes.take (Bytes.length emptyMember - 8) emptyMember)
      ] $ \(label, damaged) -> do
        Bytes.writeFile candidate damaged
        reject label "Invalid gzip stream"
    let rawCases =
          [ ("missing TAR end", members, "TAR end marker")
          , ("one TAR end block", members <> block, "TAR end marker")
          , ("damaged second TAR end block", members <> flipByte 512 end, "TAR end marker")
          , ("trailing TAR member", members <> end <> entry, "data after TAR end marker")
          , ("partial TAR padding block", members <> end <> Bytes.singleton 0, "padding block")
          , ("TAR header checksum", flipByte 0 members <> end, "header checksum")
          , ("TAR mode", withChecksum (Bytes.take 100 directory <> Char8.pack "x" <> Bytes.drop 101 directory)
              <> entry <> end, "Invalid TAR octal mode")
          , ("truncated TAR payload", directory <> Bytes.take 516 entry, "Truncated TAR member payload")
          , ("nonzero TAR payload padding", directory <> flipByte 520 entry <> end, "TAR member padding")
          , ("duplicate path", members <> entry <> end, "Duplicate archive path")
          , ("unsafe parent", members <> regular "package/../escape" contents <> end, "Unsafe archive path")
          , ("absolute path", members <> regular "/package/extra" contents <> end, "Unsafe archive path")
          , ("file parent", members <> regular "package/README.md/child" contents <> end, "is a parent path")
          , ("link member", members <> tarHeader "package/link" '2' 0 <> end, "member typeflag")
          , ("extra member", members <> regular "package/extra" contents <> end, "Unexpected archive paths")
          , ("missing member", directory <> end, "Missing archive paths")
          , ("changed bytes", directory <> regular "package/README.md" (Char8.pack "changed\n") <> end, "Archive contents differ")
          ]
    forM_ rawCases $ \(label, bytes, diagnostic) -> do
      writeTar candidate bytes
      reject label diagnostic
    budgetFixtures work (writeTar candidate) candidate
    putStrLn "Archive fixtures passed"

budgetFixtures :: FilePath -> (Bytes.ByteString -> IO ()) -> FilePath -> IO ()
budgetFixtures work writeTar candidate = do
  let destination = work </> "budget-stage"
      end = Bytes.replicate 1024 0
      root = tarHeader "package/" '5' 0
      paths = ["d" ++ show n </> "file" | n <- [1 :: Int .. 257]]
      emptyFiles = map (\path -> regular ("package" </> path) Bytes.empty) paths
      directories = map (\path -> tarHeader ("package" </> takeDirectory path ++ "/") '5' 0) paths
      docs = documentationTree "package"
      accept verify count = do
        archive <- verify candidate
        unless (length (fileNames archive) == count) (fail "Unexpected boundary file count")
        createDirectory destination
        void (stageArchive destination archive)
        removePathForcibly destination
      reject verify = rejectArchive (stageVerified verify candidate destination) destination
      source = againstSource work "package" (take 128 paths)
  forM_ (take 128 paths) $ \path -> do
    createDirectoryIfMissing True (takeDirectory (work </> path))
    Bytes.writeFile (work </> path) Bytes.empty
  let files = Bytes.concat (take 128 emptyFiles)
      parentsAtLimit = root <> Bytes.concat (take 127 directories)
  writeTar (files <> end)
  accept source 128
  writeTar (parentsAtLimit <> files <> end)
  accept source 128
  writeTar (parentsAtLimit <> directories !! 127 <> files <> end)
  reject source "source headers over limit with identical files" "Archive resource limit: more than 256 TAR member headers"
  writeTar (Bytes.concat (take 129 emptyFiles) <> end)
  reject source "source files over limit" "Archive resource limit: more than 128 regular TAR files"

  let docFiles = Bytes.concat (take 256 emptyFiles)
      docParents = root <> Bytes.concat (take 255 directories)
  writeTar (docParents <> docFiles <> end)
  accept docs 256
  writeTar (docParents <> directories !! 255 <> docFiles <> end)
  reject docs "documentation headers over limit" "Archive resource limit: more than 512 TAR member headers"
  writeTar (root <> Bytes.concat emptyFiles <> end)
  reject docs "documentation files over limit" "Archive resource limit: more than 256 regular TAR files"

  let large = Bytes.replicate (16 * 1024 * 1024) 0
      largeArchive = root <> regular "package/large" large <> end
      expanded = largeArchive <> Bytes.replicate (32 * 1024 * 1024 - Bytes.length largeArchive) 0
      largeSource = againstSource work "package" ["large"]
      both = [largeSource, docs]
  Bytes.writeFile (work </> "large") large
  writeTar largeArchive
  forM_ both (`accept` 1)
  writeTar (root <> regular "package/large" (Bytes.snoc large 0) <> end)
  forM_ both $ \verify -> reject verify "member bytes over limit" "Archive resource limit: TAR member exceeds 16 MiB"
  writeTar expanded
  forM_ both (`accept` 1)
  writeTar (Bytes.snoc expanded 0)
  forM_ both $ \verify -> reject verify "expanded TAR over limit" "Archive resource limit: expanded TAR exceeds 32 MiB"

rejectArchive :: IO () -> FilePath -> String -> String -> IO ()
rejectArchive verify destination label diagnostic = do
  result <- try verify
  case result of
    Left exception
      | diagnostic `isInfixOf` show (exception :: IOException) -> pure ()
      | otherwise -> fail (label ++ ": unexpected error: " ++ show exception)
    Right _ -> fail (label ++ ": accepted invalid archive")
  exists <- doesPathExist destination
  when exists (fail (label ++ ": staged a rejected archive"))

stageVerified :: (FilePath -> IO Archive) -> FilePath -> FilePath -> IO ()
stageVerified verify candidate destination = do
  archive <- verify candidate
  createDirectory destination
  void (stageArchive destination archive)

flipByte :: Int -> Bytes.ByteString -> Bytes.ByteString
flipByte offset bytes =
  Bytes.take offset bytes <> Bytes.singleton (Bytes.index bytes offset `xor` 1) <> Bytes.drop (offset + 1) bytes

regular :: String -> Bytes.ByteString -> Bytes.ByteString
regular name contents =
  tarHeader name '0' size <> contents <> Bytes.replicate ((-size) `mod` 512) 0
  where size = Bytes.length contents

tarHeader :: String -> Char -> Int -> Bytes.ByteString
tarHeader name kind size =
  withChecksum (Char8.pack (prefix ++ replicate 8 ' ' ++ suffix))
  where
    prefix = name ++ replicate (100 - length name) '\0'
      ++ "0000644\0\&0000000\0\&0000000\0" ++ printf "%011o\0" size ++ "00000000000\0"
    suffix = [kind] ++ replicate 100 '\0' ++ "ustar\0\&00" ++ replicate 247 '\0'

withChecksum :: Bytes.ByteString -> Bytes.ByteString
withChecksum header = prefix <> Char8.pack (printf "%06o\0 " checksum) <> suffix
  where
    prefix = Bytes.take 148 header
    suffix = Bytes.drop 156 header
    checksum = Bytes.foldl' (\n byte -> n + fromIntegral byte) (8 * 32 :: Int) (prefix <> suffix)

compress :: FilePath -> FilePath -> IO ()
compress input output = withBinaryFile output WriteMode $ \handle ->
  withCreateProcess (proc "gzip" ["-nc", "--", input]) {std_out = UseHandle handle} $ \_ _ _ child -> do
    exit <- waitForProcess child
    unless (exit == ExitSuccess) (fail "Could not compress archive fixture")
