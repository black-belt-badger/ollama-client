{-# LANGUAGE CPP #-}
{-# LANGUAGE BangPatterns #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Native.Client.Upload where

import Control.Concurrent.STM
import Control.Exception
import Control.Monad (unless, void, when)
import qualified Crypto.Hash.SHA256 as SHA256
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import Data.IORef
import qualified Data.Text.Encoding as Text
import Data.Word (Word64, Word8)
import qualified Network.HTTP.Client as HTTP
import Ollama.BlobDigest (BlobDigest, blobDigestText)
import Ollama.Native.Client.Config
import Ollama.Native.Client.Runtime
import qualified Ollama.Native.Operations as API
import System.Directory (getTemporaryDirectory, removeDirectory, removeFile)
import System.IO
import System.IO.Error (isDoesNotExistError)
import System.Posix.Files (deviceID, fileID, getFdStatus, getSymbolicLinkStatus, isRegularFile)
import System.Posix.IO (OpenFileFlags (nonBlock), OpenMode (ReadOnly), closeFd, defaultFileFlags, fdToHandle, openFd)
import System.Posix.Temp (mkdtemp)
import System.Posix.Types (Fd)

-- | Supply immutable bytes or a file to copy and verify before dispatch.
data UploadSource
  = Bytes ByteString   -- ^ Hash and send these bytes.
  | Snapshot FilePath  -- ^ Copy from one opened regular file into private staging.

-- | Verify the prepared digest and send the verified content in one attempt.
-- Staging and digest failures occur before dispatch. A response release
-- failure can retain the observed disposition in 'KnownUpload'.
runUpload :: Client -> API.PreparedUpload a -> UploadSource -> IO (Either ClientError a)
runUpload client operation source = runInvocation client $ \resources invocation -> do
  let (head', digest) = API.uploadRequest operation
  routed <- routeRequest resources invocation head'
  withVerifiedSource resources invocation digest source $ \body -> do
    let request = routed { HTTP.requestBody = body }
    withResponse resources invocation request $ \response -> do
      rule <- selectStatus (API.uploadResponse operation (responseCode response))
      finishBody True resources invocation request response rule

withVerifiedSource :: Resources -> Invocation -> BlobDigest -> UploadSource
  -> (HTTP.RequestBody -> IO a) -> IO a
withVerifiedSource resources invocation digest source dispatch = do
  setPhase invocation UploadPreflight
  case source of
    Bytes bytes -> do
      checkSize (maxUploadBytes limits) (fromIntegral (BS.length bytes))
      verify digest (hashBytes bytes)
      dispatch (HTTP.RequestBodyBS bytes)
    Snapshot path ->
      withSnapshot resources invocation $ \snapshot reserved -> do
        -- The source closes before dispatch. A failure to release it is an
        -- unsent cleanup error even if the hash matched.
        (size, hash) <- withInput invocation path $ \original ->
          copySnapshot resources invocation (BS.hGetSome original chunkSize) (BS.hPut snapshot) reserved
        verify digest hash
        rewindSnapshot invocation snapshot
        dispatch (HTTP.RequestBodyStream (fromIntegral size) (\send -> send (BS.hGetSome snapshot chunkSize)))
  where
    limits = clientLimits (config resources)

rewindSnapshot :: Invocation -> Handle -> IO ()
rewindSnapshot invocation snapshot = atPhase invocation UploadPreflight StagingFailed
  (hFlush snapshot >> hSeek snapshot AbsoluteSeek 0)

chunkSize :: Int
chunkSize = 64 * 1024

hashBytes :: ByteString -> ByteString
hashBytes = go SHA256.init
  where
    go !hash bytes
      | BS.null bytes = SHA256.finalize hash
      | otherwise =
          let (chunk, rest) = BS.splitAt chunkSize bytes
          in go (SHA256.update hash chunk) rest

checkSize :: Word64 -> Word64 -> IO ()
checkSize limit size = when (size > limit) $
  throwIO (Fault UploadPreflight (LimitExceeded UploadBytes limit))

verify :: BlobDigest -> ByteString -> IO ()
verify expected hash =
  unless (Text.encodeUtf8 (blobDigestText expected) == "sha256:" <> BS.concatMap hex hash) $
    throwIO (Fault UploadPreflight DigestMismatch)
  where
    hex byte = BS.pack [digit (byte `div` 16), digit (byte `mod` 16)]
    digit :: Word8 -> Word8
    digit n | n < 10 = 48 + n
            | otherwise = 87 + n

-- Use the descriptor we checked, and open non-blocking so a FIFO cannot
-- hold the caller before fstat. fdToHandle takes ownership on success.
openSource :: FilePath -> IO Fd
openSource path = openFd path ReadOnly
#if !MIN_VERSION_unix(2,8,0)
  Nothing
#endif
  defaultFileFlags { nonBlock = True }

withInput :: Invocation -> FilePath -> (Handle -> IO a) -> IO a
withInput invocation path use = mask $ \restore -> do
  let sourceIO = atPhase invocation UploadPreflight SourceUnavailable
      release close = recordCleanup invocation SourceRelease close
      discard close = do
        _ <- release close
        pure ()
  fd <- sourceIO (openSource path)
  handle' <- preserveFault invocation (do
      status <- sourceIO (getFdStatus fd)
      unless (isRegularFile status) (throwIO (Fault UploadPreflight SourceNotRegular))
      sourceIO (fdToHandle fd)) `onException` discard (closeFd fd)
  result <- preserveFault invocation (restore (sourceIO (hSetBinaryMode handle' True) >> use handle'))
    `onException` discard (hClose handle')
  closed <- release (hClose handle')
  unless closed (throwIO (Fault Release (CleanupFailed SourceRelease)))
  pure result

withSnapshot :: Resources -> Invocation -> (Handle -> IORef Word64 -> IO a) -> IO a
withSnapshot = withSnapshotUsing removeFile

-- The unlink seam permits testing failure after exclusive file creation.
withSnapshotUsing :: (FilePath -> IO ()) -> Resources -> Invocation
  -> (Handle -> IORef Word64 -> IO a) -> IO a
withSnapshotUsing unlink resources invocation use = mask $ \restore -> do
  reserved <- newIORef 0
  let staging = atPhase invocation UploadPreflight StagingFailed
      release = recordCleanup invocation SnapshotRelease
  base <- staging getTemporaryDirectory
  -- The private directory prevents other users with access to the shared
  -- temporary directory from swapping entries during the identity check.
  dir <- staging (mkdtemp (base ++ "/ollama-client-blob.XXXXXX"))
  let removeDir = void (release (removeDirectory dir))
  (name, snapshot) <- preserveFault invocation (staging (openBinaryTempFile dir "snapshot"))
    `onException` removeDir
  let reclaim = do
        closed <- release (hClose snapshot)
        when closed $ do
          used <- readIORef reserved
          atomically $ modifyTVar' (stagedBytes resources) (subtract used)
      removeOwned identity = do
        current <- tryJust (\err -> if isDoesNotExistError err then Just () else Nothing)
          (getSymbolicLinkStatus name)
        case current of
          Right status | identity == (deviceID status, fileID status) -> removeFile name
          _ -> pure ()
      unlinkSnapshot = do
        status <- staging (getSymbolicLinkStatus name)
        let identity = (deviceID status, fileID status)
        -- Keep the original open until after any retry, so its inode
        -- cannot be reused by an entry that replaces it.
        preserveFault invocation (staging (unlink name))
          `onException` void (release (removeOwned identity))
  (preserveFault invocation unlinkSnapshot `finally` removeDir) `onException` reclaim
  -- POSIX unlink leaves only our open handle. No file data is copied until
  -- the directory entry has been removed.
  preserveFault invocation (restore (use snapshot reserved)) `finally` reclaim

copySnapshot :: Resources -> Invocation -> IO ByteString -> (ByteString -> IO ()) -> IORef Word64
  -> IO (Word64, ByteString)
copySnapshot resources invocation readChunk writeChunk reserved = go 0 SHA256.init
  where
    limits = clientLimits (config resources)
    uploadLimit = maxUploadBytes limits
    stageLimit = maxStagingBytes limits
    go !size !hash = do
      bytes <- atPhase invocation UploadPreflight SourceUnavailable readChunk
      if BS.null bytes
        then pure (size, SHA256.finalize hash)
        else do
          let count = fromIntegral (BS.length bytes)
          when (count > uploadLimit - size) $
            throwIO (Fault UploadPreflight (LimitExceeded UploadBytes uploadLimit))
          mask_ $ do
            atomically $ do
              used <- readTVar (stagedBytes resources)
              if count > stageLimit - used
                then throwSTM (Fault UploadPreflight (LimitExceeded StagingBytes stageLimit))
                else writeTVar (stagedBytes resources) (used + count)
            modifyIORef' reserved (+ count)
          atPhase invocation UploadPreflight StagingFailed (writeChunk bytes)
          go (size + count) (SHA256.update hash bytes)
