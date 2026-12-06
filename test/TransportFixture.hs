{-# LANGUAGE OverloadedStrings #-}

module TransportFixture (withCloseTransports) where

import Fixture
import qualified Network.HTTP.Client as HTTP
import qualified Network.Socket as Socket
import qualified Ollama.Native.Client as Client
import Ollama.Native.Client.Transport (transportSettings)
import System.IO.Temp (withSystemTempDirectory)
import TLSFixture

-- Inject at the socket close of each production adapter. The peer and trust
-- store are fixtures; HTTP response handling and invocation release are real.
withCloseTransports :: (IO () -> IO ()) -> (Peer -> IO ())
  -> (HTTP.ManagerSettings -> Client.ClientConfig -> IO ()) -> IO ()
withCloseTransports aroundClose server use = do
  let closeSocket = aroundClose . Socket.close'
  withHttp server $ \port ->
    localAt port >>= use (transportSettings (pure mempty) closeSocket)
  withSystemTempDirectory "ollama-close" $ \directory -> do
    certificate <- makeCertificate directory
    origin <- checked "fixture HTTPS origin" (Client.mkServerOrigin "https://server.test")
    cfg <- checked "fixture HTTPS config"
      (Client.setServer origin Nothing Client.DenyServerAccount Client.localConfig)
    withTLS certificate (const server) $ \port ->
      use (localTLSCloseSettings certificate True closeSocket (const (pure port))) cfg
