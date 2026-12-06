{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

module TLSFixture
  ( Certificate, makeCertificate, withTLS, localTLSSettings, localTLSCloseSettings
  , localTLSShutdownSettings
  ) where

import Control.Exception (catch, try)
import Control.Monad (unless)
import qualified Data.ByteString.Lazy as LBS
import qualified Data.X509.CertificateStore as Store
import qualified Network.HTTP.Client as HTTP
import Network.Socket
import qualified Network.Socket as Socket
import qualified Network.TLS as TLS
import Network.TLS.Extra.Cipher (ciphersuite_default)
import Ollama.Native.Client.Transport (TransportSettings, transportSettingsWithNotification)
import System.Exit (ExitCode (ExitSuccess))
import System.Process (readProcessWithExitCode)
import Fixture

data Certificate = Certificate TLS.Credential Store.CertificateStore

makeCertificate :: FilePath -> IO Certificate
makeCertificate directory = do
  let cert = directory ++ "/fixture-cert.pem"
      key = directory ++ "/fixture-key.pem"
  (status, _, diagnostic) <- readProcessWithExitCode "openssl"
    [ "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1"
    , "-subj", "/CN=ollama.com", "-addext", "subjectAltName=DNS:ollama.com,DNS:server.test"
    , "-keyout", key, "-out", cert
    ] ""
  unless (status == ExitSuccess) (fail ("openssl fixture generation failed: " ++ diagnostic))
  credential <- TLS.credentialLoadX509 cert key >>= checked "fixture TLS credential"
  store <- Store.readCertificateStore cert >>= require "fixture CA"
  pure (Certificate credential store)

withTLS :: Certificate -> (Maybe String -> Peer -> IO ()) -> (PortNumber -> IO a) -> IO a
withTLS (Certificate credential _) server = withListener $ \socket' -> do
  let credentials = TLS.Credentials [credential]
      settings = TLS.defaultParamsServer
        { TLS.serverSupported = (TLS.serverSupported TLS.defaultParamsServer)
            { TLS.supportedCiphers = ciphersuite_default }
        , TLS.serverShared = (TLS.serverShared TLS.defaultParamsServer)
            { TLS.sharedCredentials = credentials }
        , TLS.serverHooks = (TLS.serverHooks TLS.defaultParamsServer)
            { TLS.onServerNameIndication = const (pure credentials) }
        }
  context <- TLS.contextNew socket' settings
  handshake <- try (TLS.handshake context)
  case handshake of
    Left (_ :: TLS.TLSException) -> pure ()
    Right () -> do
      sni <- TLS.getClientSNI context
      server sni (Peer (TLS.recvData context) (TLS.sendData context . LBS.fromStrict))
      TLS.bye context `catch` \(_ :: TLS.TLSException) -> pure ()

-- Change only the physical socket and CA store. Hostname checks and SNI keep
-- using the exact logical host requested by the client.
localTLSSettings :: Certificate -> Bool -> (String -> IO PortNumber) -> TransportSettings
localTLSSettings certificate trusted = localTLSCloseSettings certificate trusted Socket.close'

localTLSCloseSettings :: Certificate -> Bool -> (Socket -> IO ())
  -> (String -> IO PortNumber) -> TransportSettings
localTLSCloseSettings = localTLSShutdownSettings id

localTLSShutdownSettings :: (IO () -> IO ()) -> Certificate -> Bool -> (Socket -> IO ())
  -> (String -> IO PortNumber) -> TransportSettings
localTLSShutdownSettings aroundNotify (Certificate _ store) trusted closeSocket portFor recordClose =
  settings { HTTP.managerTlsConnection = connectLocal <$> HTTP.managerTlsConnection settings }
  where
    settings = transportSettingsWithNotification aroundNotify
      (pure (if trusted then store else mempty)) closeSocket recordClose
    connectLocal connect' _ host _ = do
      destination <- portFor host
      connect' (Just (tupleToHostAddress (127, 0, 0, 1))) host (fromIntegral destination)
