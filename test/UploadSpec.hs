{-# LANGUAGE CPP #-}
{-# LANGUAGE OverloadedStrings #-}

module UploadSpec (spec) where

import Assertions (shouldFail)
import Control.Concurrent (MVar, newEmptyMVar, putMVar, takeMVar)
import Control.Concurrent.Async (Async, cancelWith, wait, waitCatch, withAsync)
import Control.Exception (AsyncException (ThreadKilled), bracket, fromException)
import Control.Monad (forM_, unless, when)
import qualified Data.ByteString as BS
import Data.IORef
import Fixture
import qualified Network.HTTP.Client as HTTP
import qualified Network.HTTP.Client.Internal as HTTP
import Ollama.Native.Client.Runtime (runInvocation, withClientSettings, withClientTransport)
import Ollama.Native.Client.Upload (chunkSize, copySnapshot, rewindSnapshot, withInput, withSnapshot, withSnapshotUsing)
import qualified Crypto.Hash.SHA256 as SHA256
import qualified Ollama.Native.Client as Client
import Ollama.Native.Contracts (BlobUpload (..))
import Ollama.Native.Operations (prepareVersionHead)
import qualified OllamaExamples as Examples
import System.Directory (getFileSize, listDirectory, removeFile, renameFile)
import System.Environment (lookupEnv, setEnv, unsetEnv)
import System.FilePath ((</>))
import System.IO (hClose)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (createNamedPipe, ownerModes)
import qualified System.Posix.IO as Posix
import System.Posix.Types (Fd)
import Test.Hspec
import Test.Hspec.QuickCheck (modifyMaxSuccess)
import Test.QuickCheck
import TransportFixture (withCloseTransports)

spec :: Spec
spec = describe "digest-verified uploads" $ do
  it "sends exact binary and empty content and distinguishes HTTP 200 from 201" $
    withSystemTempDirectory "ollama-upload" $ \directory -> do
      let file = directory </> "original"
      forM_ [(BS.pack [0, 10, 255, 13], 201, BlobCreated), ("", 200, BlobExisting)] $ \(bytes, code, disposition) -> do
        digest <- digestFor bytes
        captured <- newIORef []
        BS.writeFile file bytes
        withUploadReceiver captured code "" $ \client -> do
          Examples.sendBytes client digest bytes `shouldReturn` Right disposition
          Examples.sendFile client digest file `shouldReturn` Right disposition
        requests <- readIORef captured
        map wireBody requests `shouldBe` replicate 2 bytes
        map (lookup "content-length" . wireHeaders) requests `shouldBe`
          replicate 2 (Just (BS.pack (map (fromIntegral . fromEnum) (show (BS.length bytes)))))
        BS.readFile file `shouldReturn` bytes

  it "awaits final upload confirmation or rejection after 102 without replay" $ do
    digest <- digestFor "abc"
    forM_ [201, 429] $ \status -> do
      captured <- newIORef []
      withHttp (\peer -> observe captured peer >> sendHeaders peer 102 [] >> sendResponse peer status "") $ \port ->
        localAt port >>= \cfg -> Client.withClient cfg $ \client -> do
          result <- Examples.sendBytes client digest "abc"
          if status == 201 then result `shouldBe` Right BlobCreated
            else shouldFail (Client.UnexpectedStatus 429) Client.OpenThroughHeaders (Client.ReceivedStatus 429) result
      map wireBody <$> readIORef captured `shouldReturn` ["abc"]

  it "rejects bad digests, missing and nonregular sources, and one byte over before dispatch" $
    withSystemTempDirectory "ollama-upload" $ \directory -> do
      let file = directory </> "private-source-sentinel"
          fifo = directory </> "fifo"
      BS.writeFile file "abcd"
      createNamedPipe fifo ownerModes
      digest <- digestFor "abcd"
      wrong <- digestFor "different"
      captured <- newIORef []
      withHttp (\peer -> observe captured peer >> sendResponse peer 201 "") $ \port -> do
        cfg <- localAt port >>= checked "four byte cap" . Client.setLimits
          Client.defaultLimits { Client.maxUploadBytes = 4 }
        Client.withClient cfg $ \client -> do
          Examples.sendBytes client wrong "abcd" >>= shouldFail Client.DigestMismatch Client.UploadPreflight Client.Unsent
          Examples.sendFile client wrong file >>= shouldFail Client.DigestMismatch Client.UploadPreflight Client.Unsent
          Examples.sendBytes client digest "abcde"
            >>= shouldFail (Client.LimitExceeded Client.UploadBytes 4) Client.UploadPreflight Client.Unsent
          missing <- Examples.sendFile client digest (file ++ "-missing")
          shouldFail Client.SourceUnavailable Client.UploadPreflight Client.Unsent missing
          show missing `shouldNotContain` "private-source-sentinel"
          Examples.sendFile client digest fifo >>= shouldFail Client.SourceNotRegular Client.UploadPreflight Client.Unsent
          Examples.sendFile client digest directory >>= shouldFail Client.SourceNotRegular Client.UploadPreflight Client.Unsent
          BS.writeFile file "abcde"
          Examples.sendFile client digest file
            >>= shouldFail (Client.LimitExceeded Client.UploadBytes 4) Client.UploadPreflight Client.Unsent
          readIORef captured `shouldReturn` []
          BS.writeFile file "abcd"
          Examples.sendFile client digest file `shouldReturn` Right BlobCreated
          Examples.sendBytes client digest "abcd" `shouldReturn` Right BlobCreated

  it "accepts only the prepared upload statuses and their empty-body rules" $ do
    digest <- digestFor ""
    captured <- newIORef []
    forM_ [200, 201] $ \status -> withUploadReceiver captured status " " $ \client ->
      Examples.sendBytes client digest "" >>= shouldFail (Client.ProtocolFailed Client.UnexpectedBody)
        Client.DecodeBody (Client.ReceivedStatus status)
    forM_ [307, 404] $ \status -> withUploadReceiver captured status "" $ \client ->
      Examples.sendBytes client digest "" >>= shouldFail (Client.UnexpectedStatus status)
        Client.OpenThroughHeaders (Client.ReceivedStatus status)
    length <$> readIORef captured `shouldReturn` 4

  it "reclaims its empty snapshot after an injected unlink failure" $
    withSystemTempDirectory "ollama-unlink" $ \directory -> withTemporaryDirectory directory $
      Client.withClient Client.localConfig $ \client -> do
        let unlink path = do
              getFileSize path `shouldReturn` 0
              ioError (userError "private unlink sentinel")
        result <- runInvocation client $ \resources invocation ->
          withSnapshotUsing unlink resources invocation (\_ _ -> expectationFailure "unlink failure allowed staging")
        shouldFail Client.StagingFailed Client.UploadPreflight Client.Unsent result
        show result `shouldNotContain` "private unlink sentinel"
        listDirectory directory `shouldReturn` []

  it "preserves a replacement at a failed snapshot unlink path" $
    withSystemTempDirectory "ollama-unlink-replacement" $ \directory -> withTemporaryDirectory directory $
      Client.withClient Client.localConfig $ \client -> do
        replaced <- newEmptyMVar
        let unlink path = do
              removeFile path
              BS.writeFile path "replacement"
              putMVar replaced path
              ioError (userError "private unlink sentinel")
        result <- runInvocation client $ \resources invocation ->
          withSnapshotUsing unlink resources invocation (\_ _ -> expectationFailure "unlink failure allowed staging")
        result `shouldBe` Left (Client.ClientError Client.StagingFailed Client.UploadPreflight Client.Unsent
          (Just Client.SnapshotRelease))
        takeMVar replaced >>= \path -> BS.readFile path `shouldReturn` "replacement"

  it "uses identical verified private bytes after overwrite, replacement and unlink" $
    withSystemTempDirectory "ollama-snapshot" $ \directory -> withTemporaryDirectory directory $ do
      let expected = BS.replicate 150000 0x9a
          edited = "new source contents"
          path = directory </> "source"
          replacement = directory </> "replacement"
          edits =
            [ BS.writeFile path edited
            , BS.writeFile replacement edited >> renameFile replacement path
            , removeFile path
            ]
      digest <- digestFor expected
      forM_ edits $ \edit -> do
        BS.writeFile path expected
        withVerifiedGate Client.defaultLimits $ \client gate release capture ->
          withAsync (Examples.sendFile client digest path) $ \upload -> do
            takeMVar gate
            listDirectory directory `shouldReturn` ["source"]
            edit
            putMVar release ()
            wait upload `shouldReturn` Right BlobCreated
            map wireBody <$> readIORef capture `shouldReturn` [expected]
            names <- listDirectory directory
            all (== "source") names `shouldBe` True

  it "shares snapshot quota atomically with an in-flight call and recovers after cancellation" $
    withSystemTempDirectory "ollama-snapshot" $ \directory -> withTemporaryDirectory directory $ do
      let bytes = "quota"
          path = directory </> "source"
          limits = Client.defaultLimits { Client.maxStagingBytes = 5 }
      BS.writeFile path bytes
      digest <- digestFor bytes
      withVerifiedGate limits $ \client gate release capture -> do
        withAsync (Examples.sendFile client digest path) $ \upload -> do
          takeMVar gate
          Examples.sendFile client digest path
            >>= shouldFail (Client.LimitExceeded Client.StagingBytes 5) Client.UploadPreflight Client.Unsent
          checkCancelled upload
        readIORef capture `shouldReturn` []
        listDirectory directory `shouldReturn` ["source"]
        putMVar release ()
        Examples.sendFile client digest path `shouldReturn` Right BlobCreated
        map wireBody <$> readIORef capture `shouldReturn` [bytes]

  it "reclaims quota after a write fault and after cancellation in private staging" $
    withSystemTempDirectory "ollama-snapshot" $ \directory -> withTemporaryDirectory directory $ do
      let bytes = "quota"
          path = directory </> "source"
          limits = Client.defaultLimits { Client.maxStagingBytes = 5 }
      BS.writeFile path bytes
      digest <- digestFor bytes
      captured <- newIORef []
      staging <- newEmptyMVar
      hold <- newEmptyMVar
      withHttp (\peer -> observe captured peer >> sendResponse peer 201 "") $ \port -> do
        cfg <- localAt port >>= checked "staging quota" . Client.setLimits limits
        Client.withClient cfg $ \client -> do
          let stage readChunk writeChunk = runInvocation client $ \resources invocation ->
                withSnapshot resources invocation $ \snapshot reserved ->
                  copySnapshot resources invocation readChunk (writeChunk snapshot) reserved
          stage (ioError (userError "private source fault")) BS.hPut
            >>= shouldFail Client.SourceUnavailable Client.UploadPreflight Client.Unsent
          stage (pure bytes) (const (const (ioError (userError "private staging fault"))))
            >>= shouldFail Client.StagingFailed Client.UploadPreflight Client.Unsent
          withAsync (stage (pure bytes) (\snapshot content -> do
              BS.hPut snapshot content
              putMVar staging ()
              takeMVar hold)) $ \call -> do
            takeMVar staging
            readIORef captured `shouldReturn` []
            Examples.sendFile client digest path
              >>= shouldFail (Client.LimitExceeded Client.StagingBytes 5) Client.UploadPreflight Client.Unsent
            checkCancelled call
          listDirectory directory `shouldReturn` ["source"]
          Examples.sendFile client digest path `shouldReturn` Right BlobCreated

  it "counts and hashes the actual source stream if the regular file grows during staging" $
    withSystemTempDirectory "ollama-snapshot" $ \directory -> withTemporaryDirectory directory $ do
      let initial = BS.replicate chunkSize 42
          appended = "appended"
          path = directory </> "source"
          observed = initial <> appended
      BS.writeFile path initial
      writtenFirst <- newEmptyMVar
      proceed <- newEmptyMVar
      first <- newIORef True
      let writer snapshot bytes = do
            BS.hPut snapshot bytes
            isFirst <- atomicModifyIORef' first (\seen -> (False, seen))
            when isFirst (putMVar writtenFirst () >> takeMVar proceed)
          stage resources invocation =
            withSnapshot resources invocation $ \snapshot reserved ->
              withInput invocation path $ \original -> do
                (size, hash) <- copySnapshot resources invocation (BS.hGetSome original chunkSize)
                  (writer snapshot) reserved
                rewindSnapshot invocation snapshot
                payload <- BS.hGet snapshot (fromIntegral size)
                pure (size, hash, payload)
      Client.withClient Client.localConfig $ \client ->
        withAsync (runInvocation client stage) $ \call -> do
          takeMVar writtenFirst
          -- POSIX append can proceed independently of GHC's per-process
          -- Handle locking, while the reader retains its original handle.
          appendExternally path "appended"
          putMVar proceed ()
          wait call `shouldReturn` Right (fromIntegral (BS.length observed), SHA256.hash observed, observed)

  it "redacts a private handle rewind failure before a dispatch is possible" $
    Client.withClient Client.localConfig $ \client ->
      runInvocation client (\resources invocation ->
        withSnapshot resources invocation $ \snapshot _ -> do
          hClose snapshot
          rewindSnapshot invocation snapshot)
        >>= shouldFail Client.StagingFailed Client.UploadPreflight Client.Unsent

  it "does not retry after the receiver observed the upload and dropped its connection" $ do
    digest <- digestFor "known"
    captured <- newIORef []
    withHttp (\peer -> observe captured peer) $ \port ->
      localAt port >>= \cfg -> Client.withClient cfg $ \client ->
        Examples.sendBytes client digest "known"
          >>= shouldFail Client.TransportFailed Client.OpenThroughHeaders Client.Unknown
    map wireBody <$> readIORef captured `shouldReturn` ["known"]

  it "cancels a large snapshot transfer after the receiver sees bytes and reclaims quota" $
    withSystemTempDirectory "ollama-snapshot" $ \directory -> withTemporaryDirectory directory $ do
      let bytes = BS.replicate (16 * 1024 * 1024) 255
          path = directory </> "source"
      BS.writeFile path bytes
      digest <- digestFor bytes
      sawBody <- newEmptyMVar
      readRest <- newEmptyMVar
      closed <- newEmptyMVar
      requests <- newIORef (0 :: Int)
      withHttp (\peer -> do
          (head', prefix) <- readHead peer
          if "HEAD " `BS.isPrefixOf` head'
            then sendResponse peer 200 ""
            else do
              modifyIORef' requests (+ 1)
              when (BS.null prefix) $ do
                chunk <- receive peer
                BS.null chunk `shouldBe` False
              putMVar sawBody ()
              takeMVar readRest
              let drain = receive peer >>= \chunk -> unless (BS.null chunk) drain
              drain
              putMVar closed ()) $ \port -> do
        cfg <- localAt port
        Client.withClient cfg $ \client -> do
          withAsync (Examples.sendFile client digest path) $ \upload -> do
            takeMVar sawBody
            checkCancelled upload
            putMVar readRest ()
            takeMVar closed
          Client.runSingle client prepareVersionHead `shouldReturn` Right ()
          readIORef requests `shouldReturn` 1
          listDirectory directory `shouldReturn` ["source"]

  it "preserves a verified HTTP 201 disposition when HTTP or TLS physical close alone fails" $ do
    digest <- digestFor ""
    forM_ [[], [("Connection", "close")]] $ \headers -> do
      closes <- newIORef (0 :: Int)
      let closeSocket close = do
            _ <- close
            modifyIORef' closes (+ 1)
            ioError (userError "private socket close sentinel")
          server peer = do
            request <- readRequest peer
            wireMethod request `shouldBe` "POST"
            wireBody request `shouldBe` ""
            sendHeaders peer 201 (("Content-Length", "0") : headers)
            waitForClose peer
      withCloseTransports closeSocket server $ \settings cfg -> do
        writeIORef closes 0
        withClientTransport settings cfg $ \client -> do
          result <- Examples.sendBytes client digest ""
          result `shouldBe` Left
            (Client.ClientError (Client.CleanupFailed Client.ResponseRelease) Client.Release
              (Client.KnownUpload BlobCreated) Nothing)
          fmap Examples.explainFailure (either Just (const Nothing) result) `shouldBe`
            Just "Ollama created the blob before the connection failed to close"
        readIORef closes `shouldReturn` 1

  it "preserves an earlier failure and attaches only the release classification" $ do
    digest <- digestFor ""
    withHttp (\peer -> readRequest peer >> sendResponse peer 201 " ") $ \port -> do
      cfg <- localAt port
      withClientSettings failingRelease cfg $ \client ->
        Examples.sendBytes client digest "" `shouldReturn`
          Left (Client.ClientError (Client.ProtocolFailed Client.UnexpectedBody) Client.DecodeBody
            (Client.ReceivedStatus 201) (Just Client.ResponseRelease))

  it "preserves a primary status failure if the invocation deadline interrupts release" $ do
    digest <- digestFor ""
    waiting <- newEmptyMVar
    hold <- newEmptyMVar
    let blockRelease = HTTP.defaultManagerSettings { HTTP.managerModifyResponse = \response ->
          pure response { HTTP.responseClose' = HTTP.ResponseClose
            (HTTP.responseClose response >> putMVar waiting () >> takeMVar hold) } }
    withHttp (\peer -> readRequest peer >> sendResponse peer 404 "") $ \port -> do
      cfg <- localAt port >>= checked "release deadline" . Client.setLimits
        Client.defaultLimits { Client.overallTimeoutMicros = 300000 }
      withClientSettings blockRelease cfg $ \client -> do
        result <- Examples.sendBytes client digest ""
        takeMVar waiting
        shouldFail (Client.UnexpectedStatus 404) Client.OpenThroughHeaders (Client.ReceivedStatus 404) result

  modifyMaxSuccess (const 36) $
    it "sends the generated matching bytes and no request with a mismatched digest" $
      forAllShrink (resize 128 (listOf arbitrary)) shrink $ \octets -> ioProperty $ do
        let bytes = BS.pack octets
        expected <- digestFor bytes
        wrong <- digestFor (bytes <> "different")
        captured <- newIORef []
        results <- withUploadReceiver captured 201 "" $ \client -> do
          unsent <- Examples.sendBytes client wrong bytes
          count <- length <$> readIORef captured
          sent <- Examples.sendBytes client expected bytes
          pure (unsent, count, sent)
        requests <- readIORef captured
        pure $ conjoin
          [ results === (Left (Client.ClientError Client.DigestMismatch Client.UploadPreflight Client.Unsent Nothing), 0, Right BlobCreated)
          , map wireBody requests === [bytes]
          ]

observe :: IORef [WireRequest] -> Peer -> IO ()
observe captured peer = do
  request <- readRequest peer
  atomicModifyIORef' captured (\requests -> (requests ++ [request], ()))

withUploadReceiver :: IORef [WireRequest] -> Int -> BS.ByteString -> (Client.Client -> IO a) -> IO a
withUploadReceiver captured status body action =
  withHttp (\peer -> observe captured peer >> sendResponse peer status body) $ \port ->
    localAt port >>= flip Client.withClient action

withVerifiedGate :: Client.Limits
  -> (Client.Client -> MVar () -> MVar () -> IORef [WireRequest] -> IO a)
  -> IO a
withVerifiedGate limits action = do
  captured <- newIORef []
  gate <- newEmptyMVar
  release <- newEmptyMVar
  let settings = HTTP.defaultManagerSettings { HTTP.managerRawConnection = do
        connect <- HTTP.managerRawConnection HTTP.defaultManagerSettings
        pure $ \hostAddress host port -> putMVar gate () >> takeMVar release >> connect hostAddress host port }
  withHttp (\peer -> observe captured peer >> sendResponse peer 201 "") $ \port -> do
    cfg <- localAt port >>= checked "upload limits" . Client.setLimits limits
    withClientSettings settings cfg (\client -> action client gate release captured)

withTemporaryDirectory :: FilePath -> IO a -> IO a
withTemporaryDirectory path action =
  bracket (lookupEnv "TMPDIR") (maybe (unsetEnv "TMPDIR") (setEnv "TMPDIR")) $ \_ ->
    setEnv "TMPDIR" path >> action

checkCancelled :: Async a -> Expectation
checkCancelled call = do
  cancelWith call ThreadKilled
  result <- waitCatch call
  either (\err -> fromException err `shouldBe` Just ThreadKilled)
    (const (expectationFailure "cancellation returned a value")) result

failingRelease :: HTTP.ManagerSettings
failingRelease = HTTP.defaultManagerSettings { HTTP.managerModifyResponse = \response ->
  pure response { HTTP.responseClose' = HTTP.ResponseClose
    (HTTP.responseClose response >> ioError (userError "private cleanup sentinel")) } }

appendExternally :: FilePath -> String -> IO ()
appendExternally path bytes = bracket (openAppend path) Posix.closeFd $ \fd -> do
  written <- Posix.fdWrite fd bytes
  written `shouldBe` fromIntegral (length bytes)

openAppend :: FilePath -> IO Fd
openAppend path = Posix.openFd path Posix.WriteOnly
#if !MIN_VERSION_unix(2,8,0)
  Nothing
#endif
  Posix.defaultFileFlags { Posix.append = True }
