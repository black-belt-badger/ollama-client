{-# LANGUAGE OverloadedStrings #-}

-- Compiled in a clean directory against a single installed Client archive.
module Main (main) where

import Control.Monad (unless)
import qualified Data.Aeson as JSON
import Data.Aeson ((.=))
import Data.IORef (modifyIORef', newIORef, readIORef)
import qualified Data.ByteString as BS
import Fixture
import qualified Ollama.Native.Client as Client
import Ollama.Native.Contracts (BlobUpload (BlobCreated), chatContent, finalMessage)
import qualified OllamaExamples as Examples
import qualified StructuredOutput as Structured
import System.IO (hClose)
import System.IO.Temp (withSystemTempFile)

main :: IO ()
main = do
  model <- fixtureModel
  let preview status response = withHttp (servePreview status response) $ \port -> do
        cfg <- localAt port
        Client.withClient cfg $ \client -> do
          seen <- newIORef []
          result <- Examples.live client (helloInput model) $ \part -> do
            modifyIORef' seen (chatContent part :)
            pure Client.Stop
          chunks <- readIORef seen
          pure (result, chunks)
  (stopped, chunks) <- preview 200 (BS.concat chatChunks)
  case stopped of
    Right Client.Stopped -> assert (chunks == ["Hel"]) "expected only the first Chat delta"
    _ -> fail "expected caller-requested stop"
  (completed, finalChunks) <- preview 200 (chatTerminalFixture <> "\n")
  case completed of
    Right (Client.Completed final) ->
      assert (null finalChunks && chatContent (finalMessage final) == "lo!") "wrong terminal-only preview"
    _ -> fail "expected terminal-only completion"
  (refusedPreview, failedChunks) <- preview 503 ""
  case refusedPreview of
    Left err -> assert (null failedChunks && Client.failure err == Client.UnexpectedStatus 503)
      "wrong preview failure"
    Right _ -> fail "preview accepted HTTP 503"
  _ <- checked "documented limits" Examples.longerStartup
  withHttp serveStructured $ \port -> localAt port >>= \cfg -> Client.withClient cfg $ \client -> do
    chat <- Structured.chatObservation client model >>= checked "structured Chat example"
    assert (chat == Structured.Observation "cloud" Nothing) "wrong structured Chat answer"
    generated <- Structured.generateObservation client model >>= checked "structured Generate example"
    assert (generated == Structured.Observation "cloud" (Just "low")) "wrong structured Generate answer"
  withHttp serve $ \port -> localAt port >>= \cfg -> Client.withClient cfg $ \client -> do
    answer <- Examples.ask client model >>= checked "single example"
    assert (answer == "Hello!") "wrong Chat answer"
    let input = helloInput model
        progress _ = pure Client.Continue
    direct <- Examples.live client input progress >>= checked "direct terminal example"
    case direct of
      Client.Completed final -> assert (chatContent (finalMessage final) == "lo!") "wrong terminal delta"
      Client.Stopped -> fail "direct stream stopped"
    receipt <- Examples.settle client input progress
      (pure . chatContent . finalMessage) >>= checked "terminal handler example"
    assert (receipt == Client.Completed "lo!") "wrong terminal receipt"
    early <- Examples.stopEarly client input >>= checked "early stop example"
    case early of
      Client.Stopped -> pure ()
      Client.Completed _ -> fail "early Stop returned a terminal"
    digest <- digestFor "abc"
    uploaded <- Examples.sendBytes client digest "abc" >>= checked "byte upload example"
    assert (uploaded == BlobCreated) "wrong byte upload disposition"
    withSystemTempFile "ollama-consumer-upload" $ \path handle -> do
      BS.hPut handle "abc"
      hClose handle
      snapshot <- Examples.sendFile client digest path >>= checked "file upload example"
      assert (snapshot == BlobCreated) "wrong file upload disposition"
    refused <- Examples.sendBytes client digest "wrong"
    case refused of
      Left problem -> assert (Examples.explainFailure problem == "DigestMismatch") "wrong typed failure"
      Right _ -> fail "wrong digest was accepted"
  putStrLn "Installed Client archive examples passed"
  where
    assert valid label = unless valid (fail label)
    servePreview status response peer = do
      request <- readRequest peer
      let message = JSON.object ["role" .= ("user" :: String), "content" .= ("Say hello" :: String)]
          expected = JSON.object ["model" .= ("fixture" :: String), "messages" .= [message], "stream" .= True]
      assert (wireMethod request == "POST" && wireTarget request == "/api/chat"
              && JSON.decodeStrict' (wireBody request) == Just expected) "wrong preview request"
      sendResponse peer status response
    serveStructured peer = do
      request <- readRequest peer
      case wireTarget request of
        "/api/chat" -> sendResponse peer 200
          "{\"done\":true,\"message\":{\"role\":\"assistant\",\"content\":\"{\\\"subject\\\":\\\"cloud\\\"}\"}}"
        "/api/generate" -> sendResponse peer 200
          "{\"done\":true,\"response\":\"{\\\"subject\\\":\\\"cloud\\\",\\\"note\\\":\\\"low\\\"}\"}"
        _ -> fail "archive consumer received an unexpected structured request"
    serve peer = do
      request <- readRequest peer
      let body = wireBody request
      if wireTarget request == "/api/chat"
        then sendResponse peer 200 $ if "\"stream\":true" `BS.isInfixOf` body
          then BS.concat chatChunks else helloFixture
        else do
          assert ("/api/blobs/sha256:" `BS.isPrefixOf` wireTarget request && body == "abc")
            "archive consumer received an unexpected upload"
          sendResponse peer 201 ""
