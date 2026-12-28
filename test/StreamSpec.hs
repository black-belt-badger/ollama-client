{-# LANGUAGE OverloadedStrings #-}

module StreamSpec (spec) where

import Assertions (shouldFail)
import Control.Concurrent (newEmptyMVar, putMVar, takeMVar, threadDelay)
import Control.Concurrent.Async (cancelWith, waitCatch, withAsync)
import Control.Exception (AsyncException (ThreadKilled), fromException)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import Data.IORef
import qualified Data.Text.Encoding as Text
import Fixture
import qualified Network.Socket
import qualified Ollama.Native.Client as Client
import Ollama.Native.Client.Runtime (runInvocation)
import Ollama.Native.Client.Stream (readRecords)
import Ollama.Native.Contracts
import Ollama.Native.Framing (positiveByteCount)
import Ollama.Native.Operations
import qualified OllamaExamples as Examples
import Test.Hspec
import Test.Hspec.QuickCheck (modifyMaxSuccess)
import Test.QuickCheck

spec :: Spec
spec = do
  describe "controlled stream reader" $ do
    it "stops before inspecting buffered terminal, malformed and oversized records" $ do
      let pair = chatProgressFixture <> "\n" <> chatTerminalFixture <> "\n"
          stop = const (pure Client.Stop)
          unexpected = const (fail "terminal handler entered after Stop" :: IO ())
      controlledReads 1 128 [pair, "invalid\n"] stop unexpected `shouldReturn` Right Client.Stopped
      controlled 128 [pair <> "invalid\n" <> BS.replicate 513 32 <> "\n"] stop unexpected
        `shouldReturn` Right Client.Stopped
    it "rejects malformed input before a terminal but ignores it after completion" $ do
      let malformed = "{invalid}\n"
          terminal = chatTerminalFixture <> "\n"
          progress = const (fail "unexpected progress")
      controlledReads 1 128 [malformed <> terminal, terminal] progress
        (const (fail "unexpected terminal" :: IO ()))
        >>= shouldFail (Client.ProtocolFailed Client.MalformedResponse) Client.DecodeBody Client.Unsent
      controlledReads 1 128 [terminal <> malformed, terminal] progress (pure . chatContent . finalMessage)
        `shouldReturn` Right (Client.Completed "lo!")
    it "delivers a terminal-only stream once and ignores a duplicate and invalid tail" $ do
      terminals <- newIORef (0 :: Int)
      controlled 128 [chatTerminalFixture <> "\n" <> chatTerminalFixture <> "\n" <> "{invalid}\n"]
        (const (fail "unexpected progress")) (\final -> do
          modifyIORef' terminals (+ 1)
          pure (chatContent (finalMessage final), evalCount (chatMetrics final)))
        `shouldReturn` Right (Client.Completed ("lo!", Just 2))
      readIORef terminals `shouldReturn` 1
    it "enforces frame limits before skipping blanks and counts CR but excludes LF" $ do
      let width = BS.length chatTerminalFixture + 1
          progress _ = pure Client.Continue
          final = pure . chatContent . finalMessage
      controlled width [chatTerminalFixture <> "\r\n"] progress final
        `shouldReturn` Right (Client.Completed "lo!")
      controlled (width - 1) [chatTerminalFixture <> "\r\n"] progress final
        >>= shouldFail (Client.LimitExceeded Client.RecordBytes (fromIntegral (width - 1))) Client.DecodeBody Client.Unsent
      controlled 8 ["         \n"] progress final
        >>= shouldFail (Client.LimitExceeded Client.RecordBytes 8) Client.DecodeBody Client.Unsent
    it "considers unterminated progress and malformed residuals exactly once at EOF" $ do
      controlled 128 [chatProgressFixture, ""] (const (pure Client.Stop)) (const (pure ()))
        `shouldReturn` Right Client.Stopped
      controlled 128 [chatProgressFixture, ""] (const (pure Client.Continue)) pure
        >>= shouldFail Client.IncompleteStream Client.DecodeBody Client.Unsent
      controlled 128 ["\r \t\n", ""] (const (pure Client.Continue)) pure
        >>= shouldFail Client.IncompleteStream Client.DecodeBody Client.Unsent
      controlled 128 ["{bad residual", ""] (const (pure Client.Continue)) pure
        >>= shouldFail (Client.ProtocolFailed Client.MalformedResponse) Client.DecodeBody Client.Unsent
    modifyMaxSuccess (const 50) $
      it "preserves results and incomplete EOF across bounded UTF-8/CRLF partitions" $
        forAllShrink partition shrink $ \cuts -> ioProperty $ do
          let first = Text.encodeUtf8 "{\"message\":{\"role\":\"assistant\",\"content\":\"é世\"},\"done\":false}\r\n \t\r\n"
              final = chatTerminalFixture
          parts <- newIORef []
          terminals <- newIORef (0 :: Int)
          let progress part = modifyIORef' parts (chatContent part:) >> pure Client.Continue
              terminal value = modifyIORef' terminals (+ 1) >> pure (chatContent (finalMessage value))
          result <- controlled 256 (repartition cuts (first <> final) ++ [""]) progress terminal
          delivered <- readIORef parts
          finalized <- readIORef terminals
          writeIORef parts []
          writeIORef terminals 0
          incomplete <- controlled 256 (repartition cuts first ++ [""]) progress terminal
          partial <- readIORef parts
          unfinished <- readIORef terminals
          pure $ conjoin
            [ result === Right (Client.Completed "lo!"), delivered === ["é世"], finalized === 1
            , fmap Client.failure (either Just (const Nothing) incomplete) === Just Client.IncompleteStream
            , partial === ["é世"], unfinished === 0
            ]
  describe "streaming over HTTP" $ do
    it "runs the guide's final return, terminal handler and early Stop recipes" $
      withStream (const (pure ())) $ \client _ -> do
        input <- helloInput <$> fixtureModel
        parts <- newIORef []
        let progress part = modifyIORef' parts (chatContent part:) >> pure Client.Continue
        direct <- Examples.live client input progress >>= checked "direct terminal"
        case direct of
          Client.Completed final -> chatContent (finalMessage final) `shouldBe` "lo!"
          Client.Stopped -> expectationFailure "stream stopped"
        readIORef parts `shouldReturn` ["Hel"]
        Examples.settle client input (const (pure Client.Continue))
          (pure . evalCount . chatMetrics) `shouldReturn` Right (Client.Completed (Just 2))
        fmap (fmap isStopped) (Examples.stopEarly client input) `shouldReturn` Right True
    it "delivers progress and terminal once in both stream interfaces after informational headers" $
      withHttp (\peer -> do
          _ <- readRequest peer
          sendHeaders peer 103 []
          sendHeaders peer 102 []
          sendResponse peer 200 (chatProgressFixture <> "\n" <> chatTerminalFixture <> "\n")) $ \port ->
        localAt port >>= \cfg -> Client.withClient cfg $ \client -> do
          input <- helloInput <$> fixtureModel
          events <- newIORef []
          let progress part = modifyIORef' events (++ [chatContent part]) >> pure Client.Continue
          direct <- Examples.live client input progress >>= checked "final stream status"
          case direct of
            Client.Completed reply -> chatContent (finalMessage reply) `shouldBe` "lo!"
            Client.Stopped -> expectationFailure "stream stopped"
          Examples.settle client input progress (\reply -> modifyIORef' events (++ [chatContent (finalMessage reply)]))
            `shouldReturn` Right (Client.Completed ())
          readIORef events `shouldReturn` ["Hel", "Hel", "lo!"]
    it "skips callbacks for an unexpected status and leaves its payload unread" $
      withHttp (\peer -> do
          _ <- readRequest peer
          sendHeaders peer 102 []
          sendHeaders peer 401 [("Content-Length", "100")]
          waitForClose peer) $ \port -> localAt port >>= \cfg -> Client.withClient cfg $ \client -> do
        input <- helloInput <$> fixtureModel
        let absent = const (fail "unexpected callback")
        Examples.settle client input absent (absent :: ChatFinal -> IO ())
          >>= shouldFail (Client.UnexpectedStatus 401) Client.OpenThroughHeaders (Client.ReceivedStatus 401)
    it "reports synchronous errors in each callback, including a lazy progress decision" $
      withStream (const (pure ())) $ \client _ -> do
        input <- helloInput <$> fixtureModel
        let absent = const (fail "terminal must be skipped")
        result <- Examples.settle client input (const (pure (error "secret progress decision")))
          (absent :: ChatFinal -> IO ())
        shouldFail Client.CallbackFailed Client.ProgressCallback (Client.ReceivedStatus 200) result
        show result `shouldNotContain` "secret"
        failed <- Examples.settle client input (const (pure Client.Continue))
          (const (ioError (userError "secret terminal") :: IO ()))
        shouldFail Client.CallbackFailed Client.TerminalCallback (Client.KnownSuccess 200) failed
        show failed `shouldNotContain` "secret"
        Client.runSingle client prepareVersionHead `shouldReturn` Right ()
    it "does not evaluate a lazy terminal result inside the callback boundary" $
      withStream (const (pure ())) $ \client _ -> do
        input <- helloInput <$> fixtureModel
        result <- Examples.settle client input (const (pure Client.Continue))
          (const (pure (error "lazy terminal value" :: ())))
        case result of
          Right (Client.Completed _) -> pure ()
          _ -> expectationFailure "expected completion before forcing the terminal value"
    it "honors Stop while the peer waits for close without sending the rest" $ do
      closed <- newEmptyMVar
      withStream (\peer -> waitForClose peer >> putMVar closed ()) $ \client _ -> do
        input <- helloInput <$> fixtureModel
        fmap (fmap isStopped) (Examples.stopEarly client input) `shouldReturn` Right True
        takeMVar closed
        Client.runSingle client prepareVersionHead `shouldReturn` Right ()
    it "applies idle time only to transport input and keeps user callbacks serial" $
      withStream (const (pure ())) $ \_ port -> do
        cfg <- localAt port >>= checked "short idle" . Client.setLimits
          Client.defaultLimits { Client.readIdleTimeoutMicros = 200000 }
        input <- helloInput <$> fixtureModel
        deliver <- newIORef False
        Client.withClient cfg $ \client -> do
          Examples.settle client input
            (\_ -> threadDelay 300000 >> writeIORef deliver True >> pure Client.Continue)
            (\_ -> readIORef deliver) `shouldReturn` Right (Client.Completed True)
    it "applies the overall deadline inside the terminal handler and releases the response" $ do
      entered <- newEmptyMVar
      closed <- newEmptyMVar
      blocked <- newEmptyMVar
      withStream (\peer -> waitForClose peer >> putMVar closed ()) $ \_ port -> do
        cfg <- localAt port >>= checked "overall stream deadline" . Client.setLimits
          Client.defaultLimits { Client.overallTimeoutMicros = 400000 }
        input <- helloInput <$> fixtureModel
        Client.withClient cfg $ \client -> do
          Examples.settle client input (const (pure Client.Continue))
            (const (putMVar entered () >> takeMVar blocked :: IO ()))
            >>= shouldFail (Client.TimedOut Client.OverallDeadline) Client.TerminalCallback (Client.KnownSuccess 200)
          takeMVar entered
          takeMVar closed
          Client.runSingle client prepareVersionHead `shouldReturn` Right ()
    it "cancels before terminal entry, during its handler, and after one visible effect" $ do
      cancellationCase False False
      cancellationCase True False
      cancellationCase True True
    it "fails nested calls promptly when the outer stream owns the only slot" $
      withStream (const (pure ())) $ \_ port -> do
        cfg <- localAt port >>= checked "single slot" . Client.setLimits
          Client.defaultLimits { Client.maxConcurrentCalls = 1 }
        input <- helloInput <$> fixtureModel
        Client.withClient cfg $ \client ->
          fmap (fmap isStopped) (Examples.live client input (\_ -> do
            Client.runSingle client prepareVersionHead >>= shouldFail Client.AtCapacity Client.Admission Client.Unsent
            pure Client.Stop)) `shouldReturn` Right True

partition :: Gen [Int]
partition = resize 70 (listOf (chooseInt (1, 16)))

repartition :: [Int] -> ByteString -> [ByteString]
repartition cuts bytes = case cuts of
  _ | BS.null bytes -> []
  [] -> [bytes]
  n:rest -> let (prefix, suffix) = BS.splitAt (max 1 n) bytes
            in prefix : repartition rest suffix

controlled :: Int -> [ByteString] -> (ChatPart -> IO Client.StreamControl)
  -> (ChatFinal -> IO a) -> IO (Either Client.ClientError (Client.StreamResult a))
controlled bytes chunks = controlledReads (length chunks) bytes chunks

controlledReads :: Int -> Int -> [ByteString] -> (ChatPart -> IO Client.StreamControl)
  -> (ChatFinal -> IO a) -> IO (Either Client.ClientError (Client.StreamResult a))
controlledReads expectedReads bytes chunks onPart onFinal = do
  limit <- require "positive frame size" (positiveByteCount bytes)
  source <- newIORef (0, chunks)
  model <- fixtureModel
  decode <- checked "stream response" $ streamResponse (prepareChatStream ConfiguredServer (helloInput model)) 200
  let next = atomicModifyIORef' source (\(count, remaining) -> case remaining of
        [] -> ((count + 1, []), Nothing)
        chunk:tail' -> ((count + 1, tail'), Just chunk)) >>= require "extra reader call"
  result <- Client.withClient Client.localConfig $ \client ->
    runInvocation client (\_ invocation -> readRecords invocation limit decode next onPart onFinal)
  fst <$> readIORef source `shouldReturn` expectedReads
  pure result

withStream :: (Peer -> IO ()) -> (Client.Client -> Network.Socket.PortNumber -> IO a) -> IO a
withStream peerAction action = withHttp (\peer -> do
    request <- readRequest peer
    if wireTarget request == "/api/version"
      then sendResponse peer 200 ""
      else do
        sendHeaders peer 200 [("Content-Length", "100000")]
        transmit peer (chatProgressFixture <> "\n" <> chatTerminalFixture <> "\ninvalid tail\n")
        peerAction peer) $ \port ->
  localAt port >>= \cfg -> Client.withClient cfg (\client -> action client port)

cancellationCase :: Bool -> Bool -> IO ()
cancellationCase enterTerminal visibleEffect = do
  barrier <- newEmptyMVar
  blocked <- newEmptyMVar
  released <- newEmptyMVar
  terminals <- newIORef (0 :: Int)
  effects <- newIORef (0 :: Int)
  withStream (\peer -> waitForClose peer >> putMVar released ()) $ \client _ -> do
    input <- helloInput <$> fixtureModel
    let progress _ = if enterTerminal then pure Client.Continue else putMVar barrier () >> takeMVar blocked
        terminal _ = do
          modifyIORef' terminals (+ 1)
          if visibleEffect then modifyIORef' effects (+ 1) else pure ()
          putMVar barrier ()
          takeMVar blocked >> pure ()
    withAsync (Examples.settle client input progress terminal) $ \call -> do
      takeMVar barrier
      cancelWith call ThreadKilled
      result <- waitCatch call
      either (\err -> fromException err `shouldBe` Just ThreadKilled)
        (const (expectationFailure "cancellation returned a value")) result
      takeMVar released
    readIORef terminals `shouldReturn` if enterTerminal then 1 else 0
    readIORef effects `shouldReturn` if visibleEffect then 1 else 0
    Client.runSingle client prepareVersionHead `shouldReturn` Right ()

isStopped :: Client.StreamResult a -> Bool
isStopped Client.Stopped = True
isStopped (Client.Completed _) = False
