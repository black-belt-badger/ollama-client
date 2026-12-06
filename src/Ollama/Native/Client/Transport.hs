{-# LANGUAGE ScopedTypeVariables #-}

module Ollama.Native.Client.Transport (transportSettings) where

import Control.Exception (IOException, bracketOnError, catch, mask_, onException, throwIO)
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy as LBS
import Data.X509.CertificateStore (CertificateStore)
import qualified Network.HTTP.Client as HTTP
import qualified Network.HTTP.Client.Internal as HTTPInternal
import qualified Network.Socket as Socket
import qualified Network.Socket.ByteString as SocketBytes
import qualified Network.TLS as TLS
import Network.TLS.Extra.Cipher (ciphersuite_default)

-- Supply the close primitive before either transport can discard its error.
-- The trust store is loaded at manager creation and shared by its TLS calls.
transportSettings :: IO CertificateStore -> (Socket.Socket -> IO ()) -> HTTP.ManagerSettings
transportSettings loadStore closeSocket = HTTP.defaultManagerSettings
  { HTTP.managerRawConnection = pure rawConnection
  , HTTP.managerTlsConnection = tlsConnection <$> loadStore
  }
  where
    rawConnection address host port =
      withConnectedSocket address host port $ \socket ->
        HTTP.makeConnection (SocketBytes.recv socket 8192) (SocketBytes.sendAll socket)
          (closeSocket socket)
    tlsConnection store address host port =
      withConnectedSocket address host port $ \socket -> do
        let defaults = TLS.defaultParamsClient (HTTPInternal.strippedHostName host) (BS8.pack (show port))
            params = defaults
              { TLS.clientSupported = (TLS.clientSupported defaults) { TLS.supportedCiphers = ciphersuite_default }
              , TLS.clientShared = (TLS.clientShared defaults) { TLS.sharedCAStore = store }
              }
            backend = (TLS.getBackend socket) { TLS.backendClose = closeSocket socket }
        context <- TLS.contextNew backend params
        TLS.handshake context
        HTTP.makeConnection (TLS.recvData context) (TLS.sendData context . LBS.fromStrict)
          (closeTLS context)

withConnectedSocket :: Maybe Socket.HostAddress -> String -> Int
  -> (Socket.Socket -> IO a) -> IO a
withConnectedSocket address host port use = do
  let hints = Socket.defaultHints { Socket.addrSocketType = Socket.Stream }
  addresses <- case address of
    Nothing -> Socket.getAddrInfo (Just hints) (Just (HTTPInternal.strippedHostName host)) (Just (show port))
    Just ipv4 -> pure [hints { Socket.addrFamily = Socket.AF_INET
                             , Socket.addrAddress = Socket.SockAddrInet (fromIntegral port) ipv4 }]
  bracketOnError (connectFirst addresses) Socket.close use
  where
    connectFirst [] = ioError (userError "No socket addresses")
    connectFirst (candidate : others) = connectOne candidate `catch` \(err :: IOException) ->
      case others of
        [] -> throwIO err
        _ -> connectFirst others
    connectOne candidate = bracketOnError
      (Socket.socket (Socket.addrFamily candidate) (Socket.addrSocketType candidate) (Socket.addrProtocol candidate))
      Socket.close $ \socket -> do
        Socket.setSocketOption socket Socket.NoDelay 1
        Socket.connect socket (Socket.addrAddress candidate)
        pure socket

closeTLS :: TLS.Context -> IO ()
closeTLS context = mask_ $ do
  let close = TLS.contextClose context
      ignoreIO action = action `catch` \(_ :: IOException) -> pure ()
  -- The peer can already be gone when we send close_notify. If notification
  -- is interrupted, still close the socket without replacing that exception.
  ignoreIO (TLS.bye context) `onException` ignoreIO close
  close
