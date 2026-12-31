module SourceArchiveFixtures (archiveFixtures) where

import qualified Codec.Compression.Zlib as Zlib
import Control.Exception (IOException, bracket, try)
import Control.Monad (forM_, unless, void, when)
import qualified Data.ByteString as Bytes
import qualified Data.ByteString.Char8 as Char8
import qualified Data.ByteString.Lazy as Lazy
import Data.Bits ((.&.), (.|.), xor)
import Data.List (isInfixOf)
import qualified DocumentationArchive as Docs
import System.Directory
  ( createDirectory, createDirectoryIfMissing, doesPathExist, getTemporaryDirectory, listDirectory
  , removeFile, removePathForcibly )
import System.Exit (ExitCode (ExitSuccess))
import System.FilePath ((</>), takeDirectory)
import System.IO (IOMode (ReadMode, ReadWriteMode, WriteMode), hFlush, withBinaryFile)
import System.Posix.Files (createNamedPipe, fileMode, getFileStatus, setFileCreationMask)
import System.Posix.Temp (mkdtemp)
import System.Process (CreateProcess (std_out), StdStream (UseHandle), callProcess, proc, withCreateProcess, waitForProcess)
import System.Timeout (timeout)
import Text.Printf (printf)
import qualified Verification.Archive.Source as Source

archiveFixtures :: IO ()
archiveFixtures = do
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
          [ stageSource (Source.againstReference Source.Ollama ref)
          , stageSource (Source.againstSource Source.Ollama work "package" ["README.md"])
          ]
        gzipCheckers = stageDocs "package" : checkers
    Bytes.writeFile (work </> "README.md") contents
    writeTar ref (members <> end)
    original <- Bytes.readFile ref
    writeTar candidate Bytes.empty
    emptyMember <- Bytes.readFile candidate
    writeTar candidate (Bytes.singleton 0)
    paddingMember <- Bytes.readFile candidate

    writeTar candidate (end <> block)
    lastMember <- Bytes.readFile candidate
    writeTar candidate members
    firstMember <- Bytes.readFile candidate
    let -- The next gzip magic spans two 32 KiB reads.
        splitMember = withGzipComment (32 * 1024 - Bytes.length firstMember - 2) firstMember
        emptyMembers = Bytes.concat (replicate 2048 emptyMember)
        prefix = original <> emptyMembers
        inputLimit = 8 * 1024 * 1024
        finalComment = inputLimit - Bytes.length prefix - Bytes.length emptyMember - 1
        exact = prefix <> withGzipComment finalComment emptyMember
        over = prefix <> withGzipComment (finalComment + 1) emptyMember
    forM_
      [ ("single", original)
      , ("concatenated", firstMember <> lastMember)
      , ("split gzip magic", splitMember <> lastMember)
      , ("empty gzip members", emptyMembers <> original <> emptyMember)
      , ("one-byte gzip members", original <> Bytes.concat (replicate 4096 paddingMember))
      , ("exact compressed limit", exact)
      ] $ \(label, valid) -> do
      Bytes.writeFile candidate valid
      forM_ (zip [(1 :: Int)..] gzipCheckers) $ \(index, verify) -> do
        let destination = work </> (label ++ "-" ++ show index)
        _ <- verify candidate destination
        actual <- Bytes.readFile (destination </> "package/README.md")
        unless (actual == contents) (fail "Valid archive did not stage the expected bytes")

    let reject using label diagnostic = forM_ using $ \verify ->
          rejectArchive (verify candidate (work </> "rejected")) (work </> "rejected") label diagnostic
    unless (Bytes.length exact == inputLimit && Bytes.length over == inputLimit + 1)
      (fail "Incorrect compressed boundary fixture size")
    let snapshotDir = work </> "snapshots"
        snapshot = snapshotDir </> "candidate.tar.gz"
    createDirectory snapshotDir
    Bytes.writeFile candidate exact
    Source.copyArchive Source.Ollama candidate snapshot
    actual <- Bytes.readFile snapshot
    unless (actual == exact) (fail "Candidate snapshot differs at the compressed input limit")
    removeFile snapshot
    Bytes.writeFile candidate over
    rejectArchive (Source.copyArchive Source.Ollama candidate snapshot) snapshot
      "candidate snapshot over limit" "Archive resource limit: compressed input exceeds 8 MiB"
    leftovers <- listDirectory snapshotDir
    unless (null leftovers) (fail "Archive snapshot refusal left a partial copy")
    reject gzipCheckers "compressed input over limit" "Archive resource limit: compressed input exceeds 8 MiB"
    let excessBytes = 4096
        readAheadInput = prefix <> withGzipComment (finalComment + excessBytes) emptyMember
        unread = Bytes.drop (inputLimit + 1) readAheadInput
        fifo = work </> "archive-stream"
        streamLimitError = "Archive resource limit: compressed input exceeds 8 MiB"
    Bytes.writeFile candidate readAheadInput
    createNamedPipe fifo 0o600
    -- Exercise both the initial wait and a read after a short gzip prefix.
    -- The driver separately bounds this process if the runtime cannot cancel.
    forM_ [("snapshot", Source.copyArchive Source.Ollama fifo snapshot), ("Haddock parser", void (Docs.documentationTree "package" fifo))
          , ("source parser", void (Source.againstSource Source.Ollama work "package" ["README.md"] fifo))] $
      \(label, readInput) -> do
        let expectCancellation phase = do
              result <- timeout 150000 readInput
              unless (result == Nothing) (fail (label ++ " returned during " ++ phase))
              pending <- listDirectory snapshotDir
              unless (null pending) (fail (label ++ " cancellation left a partial copy"))
        expectCancellation "wait for first writer"
        withBinaryFile fifo ReadWriteMode $ \writer -> do
          Bytes.hPut writer (Bytes.take 2 original)
          hFlush writer
          expectCancellation "idle writer"
    checkInputConsumption candidate fifo unread $
      rejectArchive (Source.copyArchive Source.Ollama fifo snapshot) snapshot "snapshot input consumption" streamLimitError
    remainingSnapshots <- listDirectory snapshotDir
    unless (null remainingSnapshots) (fail "Oversized archive stream left a partial copy")
    let destination = work </> "rejected-stream"
    forM_ gzipCheckers $ \verify -> checkInputConsumption candidate fifo unread $
      rejectArchive (verify fifo destination) destination "parser input consumption" streamLimitError
    -- The same ordinary tar in another compression format must fail before staging.
    Lazy.writeFile candidate (Zlib.compress (Lazy.fromStrict (members <> end)))
    reject gzipCheckers "zlib format" "Invalid gzip stream"
    Bytes.writeFile candidate (original <> Char8.pack "\n")
    reject gzipCheckers "data after gzip" "Invalid gzip stream"
    forM_
      [ ("gzip checksum", flipByte (Bytes.length original - 8) original)
      , ("gzip size", flipByte (Bytes.length original - 1) original)
      , ("gzip trailer", Bytes.take (Bytes.length original - 8) original)
      , ("later gzip trailer", original <> Bytes.take (Bytes.length emptyMember - 8) emptyMember)
      , ("split gzip magic truncated", splitMember <> Bytes.take 1 lastMember)
      ] $ \(label, damaged) -> do
        Bytes.writeFile candidate damaged
        reject gzipCheckers label "Invalid gzip stream"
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
      reject checkers label diagnostic
    budgetFixtures work (writeTar candidate) candidate
    modeFixtures work writeTar candidate
    putStrLn "Archive fixtures passed"

-- A second reader keeps the pipe open and collects every byte the verifier
-- left unread. This checks consumption rather than just the refusal message.
checkInputConsumption :: FilePath -> FilePath -> Bytes.ByteString -> IO () -> IO ()
checkInputConsumption input fifo expected reject =
  withCreateProcess (proc "sh" ["-c", "cat -- \"$1\" > \"$2\"", "archive-fixture", input, fifo]) $ \_ _ _ writer ->
    withBinaryFile fifo ReadMode $ \reader -> do
      reject
      actual <- Bytes.hGetContents reader
      exit <- waitForProcess writer
      unless (exit == ExitSuccess && actual == expected) $
        fail ("Archive read past the one-byte probe: expected " ++ show (Bytes.length expected)
          ++ " unread bytes, found " ++ show (Bytes.length actual))

modeFixtures :: FilePath -> (FilePath -> Bytes.ByteString -> IO ()) -> FilePath -> IO ()
modeFixtures work writeTar candidate = do
  let destination = work </> "mode-stage"
      reference = work </> "mode-reference.tar.gz"
      script = Char8.pack "#!/bin/sh\nexit 0\n"
      directory = tarHeader "package/" '5' 0
      file = regular "package/script.sh" script
      end = Bytes.replicate 1024 0
      verify =
        [ stageSource (Source.againstReference Source.Ollama reference)
        , stageSource (Source.againstSource Source.Ollama work "package" ["script.sh"])
        , stageDocs "package"
        ]
      permissions path = (.&. 0o7777) . fileMode <$> getFileStatus path
      withFieldMode mode bytes =
        let (header, payload) = Bytes.splitAt 512 bytes
        in withChecksum (Bytes.take 100 header <> mode <> Bytes.drop 108 header) <> payload
      modeField mode = Char8.pack (printf "%07o\0" (mode :: Int))
      invalid =
        [ ("unreadable file", directory <> withFieldMode (modeField 0) file, "file needs owner read")
        , ("other-readable file", directory <> withFieldMode (modeField 0o044) file, "file needs owner read")
        , ("unsearchable directory", withFieldMode (modeField 0o644) directory <> file, "directory needs owner read and search")
        , ("unreadable directory", withFieldMode (modeField 0o111) directory <> file, "directory needs owner read and search")
        , ("setuid file", directory <> withFieldMode (modeField 0o4755) file, "nonportable mode bits")
        , ("setgid file", directory <> withFieldMode (modeField 0o2755) file, "nonportable mode bits")
        , ("sticky directory", withFieldMode (modeField 0o1755) directory <> file, "nonportable mode bits")
        , ("type bits in mode", directory <> withFieldMode (modeField 0o100644) file, "nonportable mode bits")
        , ("blank mode", directory <> withFieldMode (Bytes.replicate 8 0) file, "Invalid TAR octal mode")
        , ("base-256 mode", directory <> withFieldMode (Bytes.pack [128,0,0,0,0,0,1,164]) file, "Invalid TAR octal mode")
        , ("non-octal mode", directory <> withFieldMode (Char8.pack "0000684\0") file, "Invalid TAR octal mode")
        ]
  Bytes.writeFile (work </> "script.sh") script
  writeTar reference (directory <> file <> end)
  bracket (setFileCreationMask 0o077) setFileCreationMask $ \_ ->
    forM_ [(0o644, 0o644), (0o400, 0o644), (0o445, 0o644), (0o700, 0o755), (0o755, 0o755)] $ \(mode, stagedMode) -> do
      writeTar candidate (withFieldMode (modeField 0o500) directory <> withFieldMode (modeField mode) file <> end)
      forM_ verify $ \check -> do
        _ <- check candidate destination
        let parent = destination </> "package"
            path = parent </> "script.sh"
        actualMode <- permissions path
        parentMode <- permissions parent
        unless (actualMode == stagedMode && parentMode == 0o700) (fail "Unexpected staged permissions")
        when (stagedMode == 0o755) (callProcess path [])
        removePathForcibly destination
  forM_ invalid $ \(label, members, diagnostic) -> do
    writeTar candidate (members <> end)
    forM_ verify $ \check ->
      rejectArchive (check candidate destination) destination label diagnostic
    rejectArchive (stageSource (Source.againstReference Source.Ollama candidate) reference destination) destination label diagnostic

budgetFixtures :: FilePath -> (Bytes.ByteString -> IO ()) -> FilePath -> IO ()
budgetFixtures work writeTar candidate = do
  let destination = work </> "budget-stage"
      end = Bytes.replicate 1024 0
      root = tarHeader "package/" '5' 0
      paths = ["d" ++ show n </> "file" | n <- [1 :: Int .. 257]]
      emptyFiles = map (\path -> regular ("package" </> path) Bytes.empty) paths
      directories = map (\path -> tarHeader ("package" </> takeDirectory path ++ "/") '5' 0) paths
      docs = stageDocs "package"
      accept verify count = do
        pathsStaged <- verify candidate destination
        unless (length pathsStaged == count) (fail "Unexpected boundary file count")
        removePathForcibly destination
      reject verify = rejectArchive (verify candidate destination) destination
      source = stageSource (Source.againstSource Source.Ollama work "package" (take 128 paths))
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
      largeSource = stageSource (Source.againstSource Source.Ollama work "package" ["large"])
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

rejectArchive :: IO a -> FilePath -> String -> String -> IO ()
rejectArchive verify destination label diagnostic = do
  result <- try verify
  case result of
    Left exception
      | diagnostic `isInfixOf` show (exception :: IOException) -> pure ()
      | otherwise -> fail (label ++ ": unexpected error: " ++ show exception)
    Right _ -> fail (label ++ ": accepted invalid archive")
  exists <- doesPathExist destination
  when exists (fail (label ++ ": staged a rejected archive"))

stageSource :: (FilePath -> IO Source.Archive) -> FilePath -> FilePath -> IO [FilePath]
stageSource verify candidate destination = do
  archive <- verify candidate
  _ <- Source.stageArchive destination archive
  pure (Source.fileNames archive)

stageDocs :: FilePath -> FilePath -> FilePath -> IO [FilePath]
stageDocs top candidate destination = do
  archive <- Docs.documentationTree top candidate
  createDirectory destination
  _ <- Docs.stageArchive destination archive
  pure (Docs.fileNames archive)

flipByte :: Int -> Bytes.ByteString -> Bytes.ByteString
flipByte offset bytes =
  Bytes.take offset bytes <> Bytes.singleton (Bytes.index bytes offset `xor` 1) <> Bytes.drop (offset + 1) bytes

-- The fixture compressor uses gzip -n, so the ten-byte header has no
-- optional fields. A comment adds input bytes without changing the trailer.
withGzipComment :: Int -> Bytes.ByteString -> Bytes.ByteString
withGzipComment size member =
  Bytes.take 3 member <> Bytes.singleton (Bytes.index member 3 .|. 16)
    <> Bytes.take 6 (Bytes.drop 4 member) <> Bytes.replicate size 65
    <> Bytes.singleton 0 <> Bytes.drop 10 member

regular :: String -> Bytes.ByteString -> Bytes.ByteString
regular name contents =
  tarHeader name '0' size <> contents <> Bytes.replicate ((-size) `mod` 512) 0
  where size = Bytes.length contents

tarHeader :: String -> Char -> Int -> Bytes.ByteString
tarHeader name kind size =
  withChecksum (Char8.pack (prefix ++ replicate 8 ' ' ++ suffix))
  where
    prefix = name ++ replicate (100 - length name) '\0'
      ++ (if kind == '5' then "0000755\0" else "0000644\0")
      ++ "0000000\0\&0000000\0" ++ printf "%011o\0" size ++ "00000000000\0"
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
