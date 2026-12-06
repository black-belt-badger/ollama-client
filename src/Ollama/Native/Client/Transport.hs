{-# LANGUAGE ScopedTypeVariables #-}

module Ollama.Native.Client.Transport
  ( TransportSettings, transportSettings, transportSettingsWithNotification
  ) where

import Control.Exception (IOException, bracketOnError, catch, finally, throwIO)
import Control.Monad (void)
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy as LBS
import Data.X509.CertificateStore (CertificateStore)
import qualified Network.HTTP.Client as HTTP
import qualified Network.HTTP.Client.Internal as HTTPInternal
import qualified Network.Socket as Socket
import qualified Network.Socket.ByteString as SocketBytes
import qualified Network.TLS as TLS
import Network.TLS.Extra.Cipher (ciphersuite_default)
import System.Timeout (timeout)

-- The runtime supplies the release recorder for the current invocation.
type TransportSettings = (IO () -> IO ()) -> HTTP.ManagerSettings

-- Supply the close primitive before either transport can discard its error.
-- The trust store is loaded at manager creation and shared by its TLS calls.
transportSettings :: IO CertificateStore -> (Socket.Socket -> IO ()) -> TransportSettings
transportSettings = transportSettingsWithNotification id

transportSettingsWithNotification :: (IO () -> IO ()) -> IO CertificateStore
  -> (Socket.Socket -> IO ()) -> TransportSettings
transportSettingsWithNotification aroundNotify loadStore closeSocket recordClose = HTTP.defaultManagerSettings
  { HTTP.managerRawConnection = pure rawConnection
  , HTTP.managerTlsConnection = tlsConnection <$> loadStore
  }
  where
    releaseSocket = recordClose . closeSocket
    rawConnection address host port =
      withConnectedSocket releaseSocket address host port $ \socket ->
        HTTP.makeConnection (SocketBytes.recv socket 8192) (SocketBytes.sendAll socket)
          (releaseSocket socket)
    tlsConnection store address host port =
      withConnectedSocket releaseSocket address host port $ \socket -> do
        let defaults = TLS.defaultParamsClient (HTTPInternal.strippedHostName host) (BS8.pack (show port))
            params = defaults
              { TLS.clientSupported = (TLS.clientSupported defaults) { TLS.supportedCiphers = ciphersuite_default }
              , TLS.clientShared = (TLS.clientShared defaults) { TLS.sharedCAStore = store }
              }
            backend = (TLS.getBackend socket) { TLS.backendClose = closeSocket socket }
        context <- TLS.contextNew backend params
        TLS.handshake context
        HTTP.makeConnection (TLS.recvData context) (TLS.sendData context . LBS.fromStrict)
          (closeTLS (aroundNotify (TLS.bye context)) (recordClose (TLS.contextClose context)))

withConnectedSocket :: (Socket.Socket -> IO ()) -> Maybe Socket.HostAddress -> String -> Int
  -> (Socket.Socket -> IO a) -> IO a
withConnectedSocket releaseSocket address host port use = do
  let hints = Socket.defaultHints { Socket.addrSocketType = Socket.Stream }
  addresses <- case address of
    Nothing -> Socket.getAddrInfo (Just hints) (Just (HTTPInternal.strippedHostName host)) (Just (show port))
    Just ipv4 -> pure [hints { Socket.addrFamily = Socket.AF_INET
                             , Socket.addrAddress = Socket.SockAddrInet (fromIntegral port) ipv4 }]
  bracketOnError (connectFirst addresses) releaseSocket use
  where
    connectFirst [] = ioError (userError "No socket addresses")
    connectFirst (candidate : others) = connectOne candidate `catch` \(err :: IOException) ->
      case others of
        [] -> throwIO err
        _ -> connectFirst others
    connectOne candidate = bracketOnError
      (Socket.socket (Socket.addrFamily candidate) (Socket.addrSocketType candidate) (Socket.addrProtocol candidate))
      releaseSocket $ \socket -> do
        Socket.setSocketOption socket Socket.NoDelay 1
        Socket.connect socket (Socket.addrAddress candidate)
        pure socket

closeTLS :: IO () -> IO () -> IO ()
closeTLS notify close = do
  -- Shutdown can block on the peer even when the invocation timer has fired.
  -- Give notification its own bound and always run the recorded socket close.
  let bestEffortNotify = notify `catch` \(_ :: IOException) -> pure ()
  void (timeout 1000000 bestEffortNotify) `finally` close
