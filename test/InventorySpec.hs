{-# LANGUAGE OverloadedStrings #-}

module InventorySpec (spec) where

import Control.Concurrent.STM
import Control.Monad (forM_, replicateM_)
import qualified Data.ByteString.Char8 as BS8
import Data.IORef
import Data.List (nub)
import qualified Ollama.Native.Client as Client
import Ollama.Native.Client.Runtime (withClientTransport)
import Ollama.Native.Contracts (Destination (..), RequestIdentity (..))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec
import Fixture
import InventoryCases
import InventoryFixture
import TLSFixture

spec :: Spec
spec = describe "prepared operation wire inventory" $ do
  it "covers 46 builders and 57 distinct builder/destination pairs" $ do
    scenarios <- traverse (\(name, build) -> (,) (takeWhile (/= '/') name) <$> build) endpointRecipes
    length (nub (map fst scenarios)) `shouldBe` 46
    let pairs = nub [(name, scenarioDestination scenario) | (name, scenario) <- scenarios]
    length pairs `shouldBe` 57
  aroundAll (withSystemTempDirectory "ollama-inventory" . withCertificate) $
    forM_ endpointRecipes $ \(name, build) -> it name $ \certificate -> do
      scenario <- build
      requests <- newTQueueIO
      cloudKeys <- newIORef (0 :: Int)
      serverKeys <- newIORef (0 :: Int)
      let serve sni peer = do
            request <- readRequest peer
            atomically (writeTQueue requests (sni, request))
            sendResponse peer (scenarioStatus scenario) (scenarioReply scenario)
          source ref key = Client.BearerSource (modifyIORef' ref (+ 1) >> pure (Just key))
      withTLS certificate serve $ \port -> do
        origin <- checked "inventory origin" (Client.mkServerOrigin "https://server.test")
        cfg <- checked "inventory server" $ Client.setServer origin
          (Just (source serverKeys "fixture-server")) Client.AllowServerAccount Client.localConfig
        withClientTransport (localTLSSettings certificate True (const (pure port)))
          (Client.setCloudBearer (source cloudKeys "fixture-cloud") cfg) (exercise scenario)
      let (host, configured) = case scenarioDestination scenario of
            ConfiguredServer -> ("server.test", True)
            OllamaCloud -> ("ollama.com", False)
          count = scenarioRequests scenario
      replicateM_ count $ do
        (sni, request) <- atomically (tryReadTQueue requests) >>= require "recorded request"
        sni `shouldBe` Just host
        lookup "host" (wireHeaders request) `shouldBe` Just (BS8.pack host)
        checkRequest scenario request
      atomically (isEmptyTQueue requests) `shouldReturn` True
      readIORef serverKeys `shouldReturn` if configured then count else 0
      readIORef cloudKeys `shouldReturn` if scenarioIdentity scenario == DirectCloudBearer then count else 0
  where
    withCertificate action directory = makeCertificate directory >>= action
