{-# LANGUAGE OverloadedStrings #-}

module TransportFixture (withCloseTransports, withTLSShutdown) where

import Fixture
import qualified Network.Socket as Socket
import qualified Ollama.Native.Client as Client
import Ollama.Native.Client.Transport (TransportSettings, transportSettings)
import System.IO.Temp (withSystemTempDirectory)
import TLSFixture

-- Inject at the socket close of each production adapter. The peer and trust
-- store are fixtures; HTTP response handling and invocation release are real.
withCloseTransports :: (IO () -> IO ()) -> (Peer -> IO ())
  -> (TransportSettings -> Client.ClientConfig -> IO ()) -> IO ()
withCloseTransports aroundClose server use = do
  let closeSocket = aroundClose . Socket.close'
  withHttp server $ \port ->
    localAt port >>= use (transportSettings (pure mempty) closeSocket)
  withTLSShutdown id aroundClose server use

withTLSShutdown :: (IO () -> IO ()) -> (IO () -> IO ()) -> (Peer -> IO ())
  -> (TransportSettings -> Client.ClientConfig -> IO ()) -> IO ()
withTLSShutdown aroundNotify aroundClose server use =
  withSystemTempDirectory "ollama-close" $ \directory -> do
    certificate <- makeCertificate directory
    origin <- checked "fixture HTTPS origin" (Client.mkServerOrigin "https://server.test")
    cfg <- checked "fixture HTTPS config"
      (Client.setServer origin Nothing Client.DenyServerAccount Client.localConfig)
    withTLS certificate (const server) $ \port ->
      use (localTLSShutdownSettings aroundNotify certificate True
        (aroundClose . Socket.close') (const (pure port))) cfg
