{-# LANGUAGE OverloadedStrings #-}

module ClientSpec (spec) where

import Assertions (shouldFail)
import Control.Concurrent (newEmptyMVar, putMVar, takeMVar, tryTakeMVar, yield)
import Control.Concurrent.Async (async, cancel, cancelWith, wait, waitCatch, withAsync)
import Control.Exception (AsyncException (ThreadKilled), bracket, finally, fromException, toException, try)
import Control.Monad (forM_, unless)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import Data.Either (isLeft)
import Data.IORef
import qualified Data.Text as Text
import Fixture
import qualified Ollama.Native.Client as Client
import Ollama.Native.Client.Runtime (oneAttempt, withClientSettings, withClientTransport)
import Ollama.Native.Client.Transport (transportSettings)
import Ollama.Native.Contracts (BlobPresence (..), CopyRequest (..), readinessText)
import Ollama.Native.Operations
import Ollama.Reply (replyValue)
import qualified OllamaExamples as Examples
import qualified Network.HTTP.Client as HTTP
import qualified Network.HTTP.Client.Internal as HTTP
import qualified Network.Socket as Socket
import System.Environment (lookupEnv, setEnv, unsetEnv)
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec
import TLSFixture
import TransportFixture (withCloseTransports, withTLSShutdown)

spec :: Spec
spec = do
  describe "configuration" $ do
    it "normalizes HTTPS host case, default port and root slash" $
      (Client.mkServerOrigin "HTTPS://OLLAMA.COM:443/" == Client.mkServerOrigin "https://ollama.com")
        `shouldBe` True
    it "accepts numeric HTTP loopback and rejects other plaintext authorities" $ do
      isLeft (Client.mkServerOrigin "http://127.0.0.1:11434") `shouldBe` False
      isLeft (Client.mkServerOrigin "http://[::1]:11434/") `shouldBe` False
      map (isLeft . Client.mkServerOrigin)
        ["http://localhost", "http://127.0.0.2", "http://127.1", "http://ollama.com"] `shouldBe` replicate 4 True
    it "rejects ambiguous or invalid origins, invalid limits and plaintext bearer sources" $ do
      let bad = ["https://user@server.test", "https://server.test/path", "https://server.test?"
                ,"https://server.test#", "https://server.test:0", "https://server.test:65536"
                ,"https://%61.test", "https://bad..test", "https://server.test:", "https://"]
      all (isLeft . Client.mkServerOrigin) bad `shouldBe` True
      origin <- checked "loopback origin" (Client.mkServerOrigin "http://127.0.0.1")
      either Just (const Nothing) (Client.setServer origin (Just (Client.BearerSource (pure Nothing)))
        Client.AllowServerAccount Client.localConfig) `shouldBe` Just Client.PlaintextBearer
      either Just (const Nothing) (Client.setLimits Client.defaultLimits { Client.maxRecordBytes = 0 } Client.localConfig)
        `shouldBe` Just (Client.InvalidLimit Client.RecordBytes)

  describe "scoped client" $ do
    it "rejects escaped clients before lookup or snapshot access" $ do
      lookups <- newIORef (0 :: Int)
      let cfg = Examples.authorizedCloud (Client.BearerSource (modifyIORef' lookups (+ 1) >> pure Nothing))
      escaped <- Client.withClient cfg pure
      model <- helloInput <$> fixtureModel
      digest <- digestFor ""
      Client.runSingle escaped (prepareChat OllamaCloud model)
        >>= shouldFail Client.ClientClosed Client.Admission Client.Unsent
      Examples.sendFile escaped digest "nonexistent-fixture-path"
        >>= shouldFail Client.ClientClosed Client.Admission Client.Unsent
      readIORef lookups `shouldReturn` 0

    it "preserves caller exceptions and redacts manager setup failures" $ do
      (try (Client.withClient Client.localConfig (const (ioError (userError "caller exception")))) :: IO (Either IOError ()))
        >>= either (\err -> show err `shouldContain` "caller exception") (const (expectationFailure "caller exception swallowed"))
      let broken = HTTP.defaultManagerSettings { HTTP.managerRawConnection = ioError (userError "fixture setup secret") }
      withClientSettings broken Client.localConfig (const (expectationFailure "entered failed scope"))
        `shouldThrow` (== Client.ClientSetupFailed)

    it "keeps concurrent calls independent when a caller is cancelled" $ do
      accepted <- newEmptyMVar
      closed <- newEmptyMVar
      withHttp (\peer -> do
          request <- readRequest peer
          if wireTarget request == "/"
            then putMVar accepted () >> waitForClose peer >> putMVar closed ()
            else sendResponse peer 200 "") $ \port -> do
        cfg <- localAt port
        Client.withClient cfg $ \client -> withAsync (Client.runSingle client prepareRoot) $ \first -> do
          takeMVar accepted
          Client.runSingle client prepareVersionHead `shouldReturn` Right ()
          cancel first
          takeMVar closed
          cancelled <- waitCatch first
          either (const (pure ())) (const (expectationFailure "cancel was returned as a value")) cancelled
          Client.runSingle client prepareVersionHead `shouldReturn` Right ()

    it "stops admission at scope exit and drains a previously admitted call" $ do
      exposed <- newEmptyMVar
      finishScope <- newEmptyMVar
      accepted <- newEmptyMVar
      finishRequest <- newEmptyMVar
      withHttp (\peer -> do
          _ <- readRequest peer
          putMVar accepted ()
          takeMVar finishRequest
          sendResponse peer 200 "Ollama is running") $ \port -> do
        cfg <- localAt port >>= checked "single slot" . Client.setLimits Client.defaultLimits
          { Client.maxConcurrentCalls = 1 }
        withAsync (Client.withClient cfg (\client -> putMVar exposed client >> takeMVar finishScope)) $ \scope -> do
          client <- takeMVar exposed
          withAsync (Client.runSingle client prepareRoot) $ \call -> do
            takeMVar accepted
            Client.runSingle client prepareRootHead >>= shouldFail Client.AtCapacity Client.Admission Client.Unsent
            putMVar finishScope ()
            waitUntilClosed client
            putMVar finishRequest ()
            fmap (fmap readinessText) (wait call) `shouldReturn` Right "Ollama is running"
            wait scope
          Client.runSingle client prepareRootHead >>= shouldFail Client.ClientClosed Client.Admission Client.Unsent

    it "releases the last call even when the scope closer is interrupted" $ do
      exposed <- newEmptyMVar
      finishScope <- newEmptyMVar
      accepted <- newEmptyMVar
      finishRequest <- newEmptyMVar
      closed <- newEmptyMVar
      withHttp (\peer -> do
          request <- readRequest peer
          unless (wireTarget request == "/api/version") $ do
            putMVar accepted ()
            takeMVar finishRequest
            waitForClose peer
            putMVar closed ()) $ \port -> do
        cfg <- localAt port >>= checked "single slot" . Client.setLimits Client.defaultLimits
          { Client.maxConcurrentCalls = 1 }
        withAsync (Client.withClient cfg (\client -> putMVar exposed client >> takeMVar finishScope)) $ \scope -> do
          client <- takeMVar exposed
          withAsync (Client.runSingle client prepareRoot) $ \call -> do
            takeMVar accepted
            putMVar finishScope ()
            waitUntilClosed client
            cancel scope
            putMVar finishRequest ()
            cancel call
            takeMVar closed

  describe "destination and credential policy" $ do
    it "denies account operations, missing cloud keys and malformed keys without sending" $ do
      received <- newIORef (0 :: Int)
      withHttp (\peer -> modifyIORef' received (+ 1) >> readRequest peer >>= const (sendResponse peer 200 "{}")) $ \port -> do
        origin <- checked "loopback" (Client.mkServerOrigin ("http://127.0.0.1:" <> Text.pack (show port)))
        cfg <- checked "account denial" $ Client.setServer origin Nothing Client.DenyServerAccount Client.localConfig
        input <- helloInput <$> fixtureModel
        Client.withClient cfg $ \client -> do
          Client.runSingle client prepareMe >>= shouldFail Client.ServerAccountDenied Client.Routing Client.Unsent
          Client.runSingle client (prepareChat OllamaCloud input) >>= shouldFail Client.MissingBearer Client.Routing Client.Unsent
        let checkKey source category = Client.withClient (Client.setCloudBearer (Client.BearerSource source) cfg) $ \client ->
              Client.runSingle client (prepareChat OllamaCloud input)
                >>= shouldFail category Client.CredentialLookup Client.Unsent
        checkKey (pure Nothing) Client.MissingBearer
        checkKey (pure (Just "")) Client.InvalidBearer
        checkKey (pure (Just "secret\r\nAuthorization: other")) Client.InvalidBearer
        checkKey (ioError (userError "private token")) Client.BearerLookupFailed
      readIORef received `shouldReturn` 0

    it "keeps direct-cloud and configured credentials separate at the same authority" $
      withSystemTempDirectory "ollama-tls" $ \directory -> do
        certificate <- makeCertificate directory
        received <- newIORef []
        lookups <- newIORef ([] :: [String])
        let source key label = Client.BearerSource (modifyIORef' lookups (++ [label]) >> pure (Just key))
        withTLS certificate (\_ peer -> do
            request <- readRequest peer
            modifyIORef' received (++ [request])
            sendResponse peer 200 $ case wireTarget request of
              "/api/tags" -> "{\"models\":[]}"
              "/api/me" -> "{\"id\":\"12345678-1234-1234-1234-123456789abc\",\"email\":\"fixture@example.com\",\"name\":\"Fixture\",\"plan\":\"free\"}"
              _ -> helloFixture) $ \port -> do
          cfg <- checked "custom server" (Examples.customServer "https://ollama.com" (source "private-server" "server"))
          let cloud = Client.setCloudBearer (source "private-cloud" "cloud") cfg
          withClientTransport (localTLSSettings certificate True (const (pure port))) cloud $ \client -> do
            model <- fixtureModel
            Examples.ask client model `shouldReturn` Right "Hello!"
            _ <- Client.runSingle client prepareMe >>= checked "account response"
            _ <- Client.runSingle client (prepareChat OllamaCloud (helloInput model)) >>= checked "cloud response"
            catalog <- Examples.publicCatalog client >>= checked "public catalog"
            length (replyValue catalog) `shouldBe` 0
        readIORef lookups `shouldReturn` ["server", "server", "cloud"]
        map (lookup "authorization" . wireHeaders) <$> readIORef received
          `shouldReturn` [Just "Bearer private-server", Just "Bearer private-server", Just "Bearer private-cloud", Nothing]

    it "delivers each bearer to its separately selected TLS peer" $
      withSystemTempDirectory "ollama-tls" $ \directory -> do
        certificate <- makeCertificate directory
        configured <- newEmptyMVar
        cloud <- newEmptyMVar
        let serve destination sni peer = do
              request <- readRequest peer
              putMVar destination (sni, lookup "authorization" (wireHeaders request))
              sendResponse peer 200 helloFixture
        withTLS certificate (serve configured) $ \configuredPort ->
          withTLS certificate (serve cloud) $ \cloudPort -> do
            let bearer token = Client.BearerSource (pure (Just token))
                portFor host
                  | host == "server.test" = pure configuredPort
                  | host == "ollama.com" = pure cloudPort
                  | otherwise = fail "fixture received an unexpected TLS authority"
            custom <- checked "custom server" (Examples.customServer "https://server.test" (bearer "only-custom"))
            withClientTransport (localTLSSettings certificate True portFor)
              (Client.setCloudBearer (bearer "only-cloud") custom) $ \client -> do
                model <- fixtureModel
                Examples.ask client model `shouldReturn` Right "Hello!"
                _ <- Client.runSingle client (prepareChat OllamaCloud (helloInput model)) >>= checked "cloud chat"
                takeMVar configured `shouldReturn` (Just "server.test", Just "Bearer only-custom")
                takeMVar cloud `shouldReturn` (Just "ollama.com", Just "Bearer only-cloud")

    it "preserves TLS verification failures and records socket release failure before HTTP" $
      withSystemTempDirectory "ollama-tls" $ \directory -> do
        certificate <- makeCertificate directory
        requests <- newIORef (0 :: Int)
        closes <- newIORef (0 :: Int)
        let closeSocket socket = do
              Socket.close' socket
              modifyIORef' closes (+ 1)
              ioError (userError "private socket close sentinel")
            failure = Client.ClientError Client.TransportFailed Client.OpenThroughHeaders
              Client.Unknown (Just Client.ResponseRelease)
        withTLS certificate (\_ _ -> modifyIORef' requests (+ 1)) $ \port -> do
          let attempt trusted url = do
                origin <- checked "TLS origin" (Client.mkServerOrigin url)
                cfg <- checked "TLS config" (Client.setServer origin Nothing Client.AllowServerAccount Client.localConfig)
                withClientTransport (localTLSCloseSettings certificate trusted closeSocket (const (pure port))) cfg $ \client ->
                  Client.runSingle client prepareRootHead `shouldReturn` Left failure
          attempt False "https://server.test"
          readIORef closes `shouldReturn` 1
          attempt True "https://wrong.test"
          readIORef closes `shouldReturn` 2
          readIORef requests `shouldReturn` 0

    it "records physical release failure when TCP connect fails before TLS or HTTP" $
      bracket (Socket.socket Socket.AF_INET Socket.Stream Socket.defaultProtocol) Socket.close' $ \socket -> do
        Socket.bind socket (Socket.SockAddrInet 0 (Socket.tupleToHostAddress (127, 0, 0, 1)))
        cfg <- Socket.socketPort socket >>= localAt
        closes <- newIORef (0 :: Int)
        let closeSocket connecting = do
              Socket.close' connecting
              modifyIORef' closes (+ 1)
              ioError (userError "private socket close sentinel")
            settings = transportSettings (pure mempty) closeSocket
        withClientTransport settings cfg $ \client ->
          Client.runSingle client prepareRootHead `shouldReturn`
            Left (Client.ClientError Client.TransportFailed Client.OpenThroughHeaders
              Client.Unknown (Just Client.ResponseRelease))
        readIORef closes `shouldReturn` 1

    it "propagates cancellation of TLS setup even when physical release fails" $ do
      handshaking <- newEmptyMVar
      hold <- newEmptyMVar
      closes <- newIORef (0 :: Int)
      let server peer = do
            _ <- receive peer
            putMVar handshaking ()
            takeMVar hold
          closeSocket socket = do
            Socket.close' socket
            modifyIORef' closes (+ 1)
            ioError (userError "private socket close sentinel")
      withHttp server $ \port -> do
        origin <- checked "loopback TLS origin"
          (Client.mkServerOrigin ("https://127.0.0.1:" <> Text.pack (show port)))
        cfg <- checked "loopback TLS config"
          (Client.setServer origin Nothing Client.DenyServerAccount Client.localConfig)
        withClientTransport (transportSettings (pure mempty) closeSocket) cfg $ \client ->
          withAsync (Client.runSingle client prepareRootHead) $ \call -> do
            takeMVar handshaking
            cancelWith call ThreadKilled
            result <- waitCatch call
            either (\err -> fromException err `shouldBe` Just ThreadKilled)
              (const (expectationFailure "cancellation returned a value")) result
        readIORef closes `shouldReturn` 1

    it "ignores ambient proxies and leaves no transport retry enabled" $ do
      proxyCalls <- newIORef (0 :: Int)
      withHttp (\_ -> modifyIORef' proxyCalls (+ 1)) $ \proxyPort ->
        withProxy proxyPort $ withReply 200 "Ollama is running" $ \client -> do
          result <- Client.runSingle client prepareRoot
          fmap readinessText result `shouldBe` Right "Ollama is running"
      readIORef proxyCalls `shouldReturn` 0
      HTTP.managerRetryableException (oneAttempt HTTP.defaultManagerSettings)
        (toException (userError "synthetic reusable-connection failure")) `shouldBe` False

  describe "TLS shutdown" $ do
    it "records close failure when the overall deadline interrupts notification after HEAD" $ do
      let accepted = Client.ClientError (Client.TimedOut Client.OverallDeadline) Client.Release
            (Client.KnownSuccess 200) (Just Client.ResponseRelease)
          rejected = Client.ClientError (Client.UnexpectedStatus 503) Client.OpenThroughHeaders
            (Client.ReceivedStatus 503) (Just Client.ResponseRelease)
      forM_ [(200, accepted), (503, rejected)] $ \(code, expected) -> do
        notifying <- newEmptyMVar
        hold <- newEmptyMVar
        closes <- newIORef (0 :: Int)
        let blockNotification _ = putMVar notifying () >> takeMVar hold
            closeSocket close = do
              _ <- close
              modifyIORef' closes (+ 1)
              ioError (userError "private socket close sentinel")
            server peer = readRequest peer >> sendResponse peer code "" >> waitForClose peer
        withTLSShutdown blockNotification closeSocket server $ \settings cfg -> do
          limited <- checked "shutdown deadline" $
            Client.setLimits Client.defaultLimits { Client.overallTimeoutMicros = 500000 } cfg
          withClientTransport settings limited $ \client ->
            Client.runSingle client prepareRootHead `shouldReturn` Left expected
          tryTakeMVar notifying `shouldReturn` Just ()
          readIORef closes `shouldReturn` 1

    it "propagates caller cancellation during notification even when socket close fails" $ do
      notifying <- newEmptyMVar
      hold <- newEmptyMVar
      closes <- newIORef (0 :: Int)
      let blockNotification _ = putMVar notifying () >> takeMVar hold
          closeSocket close = do
            _ <- close
            modifyIORef' closes (+ 1)
            ioError (userError "private socket close sentinel")
          server peer = readRequest peer >> sendResponse peer 200 "" >> waitForClose peer
      withTLSShutdown blockNotification closeSocket server $ \settings cfg -> do
        withClientTransport settings cfg $ \client ->
          withAsync (Client.runSingle client prepareRootHead) $ \call -> do
            takeMVar notifying
            cancelWith call ThreadKilled
            result <- waitCatch call
            either (\err -> fromException err `shouldBe` Just ThreadKilled)
              (const (expectationFailure "cancellation returned a value")) result
        readIORef closes `shouldReturn` 1

    it "bounds a blocked notification while unwinding caller cancellation" $ do
      requested <- newEmptyMVar
      notifying <- newEmptyMVar
      hold <- newEmptyMVar
      closes <- newIORef (0 :: Int)
      let blockNotification _ = putMVar notifying () >> takeMVar hold
          closeSocket close = close >> modifyIORef' closes (+ 1)
          server peer = readRequest peer >> putMVar requested () >> waitForClose peer
      withTLSShutdown blockNotification closeSocket server $ \settings cfg -> do
        withClientTransport settings cfg $ \client ->
          withAsync (Client.runSingle client prepareRootHead) $ \call -> do
            takeMVar requested
            cancelWith call ThreadKilled
            result <- waitCatch call
            either (\err -> fromException err `shouldBe` Just ThreadKilled)
              (const (expectationFailure "cancellation returned a value")) result
        tryTakeMVar notifying `shouldReturn` Just ()
        readIORef closes `shouldReturn` 1

  describe "single status and read rules" $ do
    it "runs the Chat recipe from the guide and preserves typed results" $ do
      model <- fixtureModel
      withReply 200 helloFixture $ \client ->
        Examples.ask client model `shouldReturn` Right "Hello!"
      withReply 418 "" $ \client -> do
        result <- Examples.ask client model
        shouldFail (Client.UnexpectedStatus 418) Client.OpenThroughHeaders
          (Client.ReceivedStatus 418) result
        either Examples.explainFailure (const "") result `shouldBe` "Ollama returned HTTP 418"
    it "uses discovery's actual 201, handles HEAD 404 and requires a discovery body at 204" $ do
      withReply 201 "{\"models\":[]}" $ \client -> do
        result <- Client.runSingle client (prepareTagsDiscovery ConfiguredServer)
        fmap (length . replyValue) result `shouldBe` Right 0
      withReply 404 "" $ \client -> do
        digest <- digestFor ""
        Client.runSingle client (prepareBlobHead digest) `shouldReturn` Right BlobAbsent
      withReply 204 "" $ \client ->
        Client.runSingle client (prepareTagsDiscovery ConfiguredServer) >>=
          shouldFail (Client.ProtocolFailed Client.MissingBody) Client.DecodeBody (Client.ReceivedStatus 204)
    it "propagates caller cancellation from HTTP and TLS physical close after HEAD" $
      forM_ [[], [("Connection", "close")]] $ \headers -> do
        closing <- newEmptyMVar
        hold <- newEmptyMVar
        closed <- newEmptyMVar
        closeCount <- newIORef (0 :: Int)
        let closeSocket close = (putMVar closing () >> takeMVar hold)
              `finally` (close >> modifyIORef' closeCount (+ 1))
            server peer = do
              request <- readRequest peer
              wireMethod request `shouldBe` "HEAD"
              sendHeaders peer 200 (("Content-Length", "0") : headers)
              waitForClose peer
              putMVar closed ()
        withCloseTransports closeSocket server $ \settings cfg -> do
          writeIORef closeCount 0
          withClientTransport settings cfg $ \client ->
            withAsync (Client.runSingle client prepareRootHead) $ \call -> do
              takeMVar closing
              cancelWith call ThreadKilled
              result <- waitCatch call
              either (\err -> fromException err `shouldBe` Just ThreadKilled)
                (const (expectationFailure "cancellation returned a value")) result
              readIORef closeCount `shouldReturn` 1
              takeMVar closed
    it "retains HEAD success or primary status failure if HTTP or TLS physical close fails" $ do
      let accepted = Client.ClientError (Client.CleanupFailed Client.ResponseRelease) Client.Release
            (Client.KnownSuccess 200) Nothing
          rejected = Client.ClientError (Client.UnexpectedStatus 503) Client.OpenThroughHeaders
            (Client.ReceivedStatus 503) (Just Client.ResponseRelease)
      forM_ [(200, accepted), (503, rejected)] $ \(code, expected) -> do
        let closeSocket close = close >> ioError (userError "private socket close sentinel")
            server peer = do
              _ <- readRequest peer
              sendHeaders peer code [("Connection", "close"), ("Content-Length", "0")]
              waitForClose peer
        withCloseTransports closeSocket server $ \settings cfg ->
          withClientTransport settings cfg $ \client ->
            Client.runSingle client prepareRootHead `shouldReturn` Left expected
    it "attempts both response release steps and reports one classification with the original outcome" $
      forM_ [(True, False), (False, True), (True, True)] $ \(failLogical, failPhysical) ->
        forM_ [200, 503] $ \code -> do
          releases <- newIORef ([] :: [String])
          let record name fails = do
                modifyIORef' releases (++ [name])
                if fails then ioError (userError ("private " ++ name ++ " sentinel")) else pure ()
              closeSocket socket = Socket.close' socket >> record "physical" failPhysical
              transport recorder = (transportSettings (pure mempty) closeSocket recorder)
                { HTTP.managerModifyResponse = \response -> pure response
                    { HTTP.responseClose' = HTTP.ResponseClose
                        (HTTP.responseClose response >> record "logical" failLogical) } }
              server peer = do
                _ <- readRequest peer
                sendHeaders peer code [("Connection", "close"), ("Content-Length", "0")]
                waitForClose peer
              expected
                | code == 200 = Client.ClientError (Client.CleanupFailed Client.ResponseRelease) Client.Release
                    (Client.KnownSuccess code) Nothing
                | otherwise = Client.ClientError (Client.UnexpectedStatus code) Client.OpenThroughHeaders
                    (Client.ReceivedStatus code) (Just Client.ResponseRelease)
          withHttp server $ \port -> do
            cfg <- localAt port
            withClientTransport transport cfg $ \client ->
              Client.runSingle client prepareRootHead `shouldReturn` Left expected
          readIORef releases `shouldReturn` ["logical", "physical"]
    it "uses the optional-body rule while rejecting whitespace as an empty body" $ do
      model <- fixtureModel
      let operation = prepareCopy (CopyRequest model model)
      withReply 200 "" $ \client ->
        fmap (fmap (const ())) (Client.runSingle client operation) `shouldReturn` Right ()
      withReply 200 " " $ \client ->
        Client.runSingle client operation >>= shouldFail
          (Client.ProtocolFailed Client.MalformedResponse) Client.DecodeBody (Client.ReceivedStatus 200)
    it "uses the session 401 provider rule and omits the provider payload" $
      withReply 401 "{\"error\":\"provider-secret\",\"signinUrl\":\"https://secret.test\"}" $ \client -> do
        result <- Client.runSingle client prepareSignout
        shouldFail Client.ProviderFailed Client.DecodeBody (Client.ReceivedStatus 401) result
        show result `shouldNotContain` "secret"
    it "rejects unexpected status without waiting for any body and explains the typed failure" $
      withHttp (\peer -> do
          _ <- readRequest peer
          sendHeaders peer 418 [("Content-Length", "100"), ("Content-Encoding", "gzip")]
          waitForClose peer) $ \port -> do
        cfg <- localAt port
        Client.withClient cfg $ \client -> do
          result <- Client.runSingle client prepareRoot
          shouldFail (Client.UnexpectedStatus 418) Client.OpenThroughHeaders (Client.ReceivedStatus 418) result
          fmap Examples.explainFailure (either Just (const Nothing) result) `shouldBe` Just "Ollama returned HTTP 418"
    it "rejects non-identity encodings only where HTTP permits a body" $ do
      let server peer = do
            _ <- readRequest peer
            sendHeaders peer 200 [("Content-Length", "2"), ("Content-Encoding", "GZIP")]
      withHttp server $ \port -> localAt port >>= \cfg -> Client.withClient cfg $ \client -> do
        Client.runSingle client prepareRoot >>= shouldFail (Client.ProtocolFailed Client.UnsupportedContentEncoding)
          Client.DecodeBody (Client.ReceivedStatus 200)
        Client.runSingle client prepareRootHead `shouldReturn` Right ()
    it "enforces delivered body limits at the boundary without a content length" $ do
      let raw = "Ollama is running"
          check cap = withHttp (\peer -> do
              _ <- readRequest peer
              transmit peer ("HTTP/1.1 200 Fixture\r\n\r\n" <> raw)) $ \port -> do
            cfg <- localAt port >>= checked "body budget" . Client.setLimits Client.defaultLimits
              { Client.maxResponseBytes = cap }
            Client.withClient cfg (\client -> Client.runSingle client prepareRoot)
      fmap (fmap readinessText) (check (BS.length raw)) `shouldReturn` Right "Ollama is running"
      let cap = BS.length raw - 1
      check cap >>= shouldFail (Client.LimitExceeded Client.ResponseBytes (fromIntegral cap)) Client.ReadBody (Client.ReceivedStatus 200)
    it "treats a truncated declared body as a transport failure with a known status" $
      withHttp (\peer -> do
          _ <- readRequest peer
          transmit peer "HTTP/1.1 200 Fixture\r\nContent-Length: 100\r\n\r\nOllama is running") $ \port ->
        localAt port >>= \cfg -> Client.withClient cfg $ \client -> Client.runSingle client prepareRoot
          >>= shouldFail Client.TransportFailed Client.ReadBody (Client.ReceivedStatus 200)

  describe "one attempt and timeout phases" $ do
    it "does not follow same-origin or cross-origin redirects" $ do
      count <- newIORef (0 :: Int)
      target <- newIORef (0 :: Int)
      withHttp (\peer -> modifyIORef' target (+ 1) >> readRequest peer >>= const (sendResponse peer 200 helloFixture)) $ \targetPort ->
        withHttp (\peer -> do
            req <- readRequest peer
            modifyIORef' count (+ 1)
            let location = if wireTarget req == "/" then "/redirected"
                  else "http://127.0.0.1:" <> BS8.pack (show targetPort) <> "/redirected"
            sendHeaders peer 307 [("Location", location), ("Content-Length", "0")]) $ \port ->
          localAt port >>= \cfg -> Client.withClient cfg $ \client -> do
            Client.runSingle client prepareRoot
              >>= shouldFail (Client.UnexpectedStatus 307) Client.OpenThroughHeaders (Client.ReceivedStatus 307)
            model <- fixtureModel
            Examples.ask client model
              >>= shouldFail (Client.UnexpectedStatus 307) Client.OpenThroughHeaders (Client.ReceivedStatus 307)
      readIORef count `shouldReturn` 2
      readIORef target `shouldReturn` 0
    it "reports unknown outcome after a fully received Chat request drops before headers" $ do
      count <- newIORef (0 :: Int)
      withHttp (\peer -> readRequest peer >> modifyIORef' count (+ 1)) $ \port ->
        localAt port >>= \cfg -> Client.withClient cfg $ \client -> fixtureModel >>= \model ->
          Examples.ask client model >>= shouldFail Client.TransportFailed Client.OpenThroughHeaders Client.Unknown
      readIORef count `shouldReturn` 1
    it "uses the final status after consecutive interim headers and rejects upgrades" $ do
      forM_ [200, 429, 101] $ \status -> do
        count <- newIORef (0 :: Int)
        withHttp (\peer -> do
            _ <- readRequest peer
            modifyIORef' count (+ 1)
            transmit peer "HTTP/1.1 102 Processing\r\nX-Progress: first\r\n\r\nHTTP/1.1 199 Other\r\n\r\n"
            sendResponse peer status helloFixture) $ \port -> localAt port >>= \cfg ->
          Client.withClient cfg $ \client -> do
            model <- fixtureModel
            result <- Examples.ask client model
            if status == 200 then result `shouldBe` Right "Hello!"
              else shouldFail (Client.UnexpectedStatus status) Client.OpenThroughHeaders (Client.ReceivedStatus status) result
        readIORef count `shouldReturn` 1
    it "reports unknown dispatch outcome if EOF follows interim headers" $
      withHttp (\peer -> readRequest peer >> sendHeaders peer 102 []) $ \port ->
        localAt port >>= \cfg -> Client.withClient cfg $ \client ->
          Client.runSingle client prepareRoot >>= shouldFail Client.TransportFailed Client.OpenThroughHeaders Client.Unknown
    it "distinctly reports open, read-idle and earlier overall deadlines" $ do
      let headerBlock peer = readRequest peer >> waitForClose peer
          bodyBlock peer = do
            _ <- readRequest peer
            sendHeaders peer 200 [("Content-Length", "100")]
            waitForClose peer
          check server limits category phase remote = withHttp server $ \port -> do
            cfg <- localAt port >>= checked "timeouts" . Client.setLimits limits
            Client.withClient cfg $ \client ->
              Client.runSingle client prepareRoot >>= shouldFail (Client.TimedOut category) phase remote
      check headerBlock Client.defaultLimits { Client.headersTimeoutMicros = 200000 }
        Client.HeadersDeadline Client.OpenThroughHeaders Client.Unknown
      check (\peer -> readRequest peer >> sendHeaders peer 102 [] >> waitForClose peer)
        Client.defaultLimits { Client.headersTimeoutMicros = 200000 }
        Client.HeadersDeadline Client.OpenThroughHeaders Client.Unknown
      check bodyBlock Client.defaultLimits { Client.readIdleTimeoutMicros = 200000 }
        Client.ReadIdleDeadline Client.ReadBody (Client.ReceivedStatus 200)
      check headerBlock Client.defaultLimits
        { Client.overallTimeoutMicros = 200000, Client.headersTimeoutMicros = 200000 }
        Client.OverallDeadline Client.OpenThroughHeaders Client.Unknown
    it "propagates caller cancellation during credential lookup" $ do
      entered <- newEmptyMVar
      hold <- newEmptyMVar
      let cfg = Examples.authorizedCloud (Client.BearerSource (putMVar entered () >> takeMVar hold))
      input <- helloInput <$> fixtureModel
      Client.withClient cfg $ \client -> do
        call <- async (Client.runSingle client (prepareChat OllamaCloud input))
        takeMVar entered
        cancelWith call ThreadKilled
        result <- waitCatch call
        either (\err -> fromException err `shouldBe` Just ThreadKilled)
          (const (expectationFailure "expected cancellation")) result

waitUntilClosed :: Client.Client -> IO ()
waitUntilClosed client = do
  state <- Client.runSingle client prepareRootHead
  case fmap Client.failure (either Just (const Nothing) state) of
    Just Client.AtCapacity -> yield >> waitUntilClosed client
    Just Client.ClientClosed -> pure ()
    _ -> expectationFailure "expected closing client"

withReply :: Int -> BS.ByteString -> (Client.Client -> IO a) -> IO a
withReply code body action =
  withHttp (\peer -> readRequest peer >> sendResponse peer code body) $ \port ->
    localAt port >>= flip Client.withClient action

withProxy :: Show port => port -> IO a -> IO a
withProxy port action = bracket (mapM capture names) (mapM_ restore) $ \_ -> do
  mapM_ (\name -> setEnv name ("http://127.0.0.1:" <> show port)) names
  action
  where
    names = ["http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY"]
    capture name = (,) name <$> lookupEnv name
    restore (name, value) = maybe (unsetEnv name) (setEnv name) value
