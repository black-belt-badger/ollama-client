{-# LANGUAGE OverloadedStrings #-}

module InventoryFixture
  ( ExpectedRequest, Recipe, Scenario (..), checkWire, json, local, noBody, single, streamed, upload
  ) where

import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as LBS
import Data.IORef
import qualified Ollama.Native.Client as Client
import Ollama.Native.Contracts
import Ollama.Native.Operations
import Test.Hspec
import Fixture (WireRequest (..), checked)
import qualified OllamaExamples as Examples
import System.IO (hClose)
import System.IO.Temp (withSystemTempFile)

type Recipe = (String, IO Scenario)
type ExpectedHead =
  (ByteString, ByteString, ByteString, Destination, RequestIdentity, Maybe ByteString)
type ExpectedRequest = (ExpectedHead, BodyBytes)

data Scenario = Scenario
  { scenarioDestination :: Destination
  , scenarioIdentity :: RequestIdentity
  , scenarioRequests :: Int
  , scenarioStatus :: Int
  , scenarioReply :: ByteString
  , checkRequest :: WireRequest -> Expectation
  , exercise :: Client.Client -> Expectation
  }

json :: ByteString -> Destination -> RequestIdentity -> LBS.ByteString -> ExpectedRequest
json path destination identity bytes =
  (("POST", path, "", destination, identity, Just "application/json"), JSONBytes bytes)

local :: ByteString -> LBS.ByteString -> ExpectedRequest
local path = json path ConfiguredServer ConfiguredByExecutor

noBody :: ByteString -> ByteString -> Destination -> RequestIdentity -> ByteString -> ExpectedRequest
noBody method path destination identity query =
  ((method, path, query, destination, identity, Nothing), NoBody)

headFields :: RequestHead -> ExpectedHead
headFields head' = (requestMethod head', requestPath head', requestQuery head',
  requestDestination head', requestIdentity head', requestContentType head')

bodyBytes :: BodyBytes -> ByteString
bodyBytes NoBody = ""
bodyBytes (JSONBytes body) = LBS.toStrict body

checkWire :: ExpectedHead -> ByteString -> WireRequest -> Expectation
checkWire (method, path, query, _, identity, media) bytes request = do
  wireMethod request `shouldBe` method
  wireTarget request `shouldBe` if BS.null query then path else path <> "?" <> query
  wireBody request `shouldBe` bytes
  header "content-type" `shouldBe` media
  header "accept-encoding" `shouldBe` Just "identity"
  header "cookie" `shouldBe` Nothing
  header "authorization" `shouldBe` authorization identity
  where
    header name = lookup name (wireHeaders request)
    authorization PublicCloudCatalog = Nothing
    authorization DirectCloudBearer = Just "Bearer fixture-cloud"
    authorization _ = Just "Bearer fixture-server"

single :: (Eq b, Show b) => ExpectedRequest -> PreparedSingle a -> Int -> ByteString
  -> (a -> b) -> b -> IO Scenario
single (expected@(_, _, _, destination, identity, _), body) prepared status raw project result = do
  let (actual, actualBody) = singleRequest prepared
  (headFields actual, actualBody) `shouldBe` (expected, body)
  pure $ Scenario destination identity 1 status raw (checkWire expected (bodyBytes body)) $ \client -> do
    value <- Client.runSingle client prepared >>= checked "single response"
    project value `shouldBe` result

streamed :: (Eq b, Show b) => ExpectedRequest -> PreparedStream p f -> Int -> [ByteString]
  -> ([p] -> f -> b) -> b -> IO Scenario
streamed (expected@(_, _, _, destination, identity, _), body) prepared status chunks project result = do
  let (actual, actualBody) = streamRequest prepared
  (headFields actual, actualBody) `shouldBe` (expected, body)
  pure $ Scenario destination identity 2 status (BS.concat chunks) (checkWire expected (bodyBytes body)) $ \client -> do
    parts <- newIORef []
    let onPart part = modifyIORef' parts (part:) >> pure Client.Continue
    direct <- Client.runStream client prepared onPart >>= checked "stream response"
    case direct of
      Client.Stopped -> expectationFailure "stream stopped before its terminal"
      Client.Completed final -> do
        seen <- reverse <$> readIORef parts
        project seen final `shouldBe` result
    writeIORef parts []
    terminal <- Client.runStreamWithTerminal client prepared onPart $ \final ->
      project . reverse <$> readIORef parts <*> pure final
    terminal `shouldBe` Right (Client.Completed result)

upload :: ByteString -> BlobDigest -> PreparedUpload BlobUpload -> IO Scenario
upload path digest prepared = do
  let (actual, actualDigest) = uploadRequest prepared
      expected = ("POST", path, "", ConfiguredServer, ConfiguredByExecutor, Just "application/octet-stream")
  (headFields actual, actualDigest) `shouldBe` (expected, digest)
  pure $ Scenario ConfiguredServer ConfiguredByExecutor 2 201 "" (checkWire expected "abc") $ \client -> do
    Examples.sendBytes client digest "abc" `shouldReturn` Right BlobCreated
    withSystemTempFile "ollama-fixture" $ \path' handle -> do
      BS.hPut handle "abc"
      hClose handle
      Examples.sendFile client digest path' `shouldReturn` Right BlobCreated
