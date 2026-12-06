{-# LANGUAGE OverloadedStrings #-}

-- | Recipes shared by the guide, the offline tests and the archive consumers.
module OllamaExamples
  ( ask, askLocal, explainFailure, live, settle, stopEarly, publicCatalog
  , authorizedCloud, customServer, longerStartup, sendBytes, sendFile
  ) where

import Data.ByteString (ByteString)
import Data.Text (Text)
import qualified Ollama.Native.Client as Client
import Ollama.Native.Contracts
import Ollama.Native.Operations

ask :: Client.Client -> Model -> IO (Either Client.ClientError Text)
ask client model =
  fmap (chatContent . finalMessage) <$> Client.runSingle client
    (prepareChat ConfiguredServer (chatInput model [userMessage "Say hello"] defaultChatOptions))

askLocal :: Model -> IO (Either Client.ClientError Text)
askLocal model = Client.withClient Client.localConfig (\client -> ask client model)

explainFailure :: Client.ClientError -> String
explainFailure problem = case Client.failure problem of
  Client.UnexpectedStatus code -> "Ollama returned HTTP " ++ show code
  Client.TimedOut _ -> "The Ollama request timed out"
  Client.IncompleteStream -> "Ollama disconnected before the terminal record"
  Client.CleanupFailed Client.ResponseRelease
    | Client.KnownUpload BlobCreated <- Client.remoteOutcome problem ->
        "Ollama created the blob before the connection failed to close"
  reason -> show reason

live :: Client.Client -> ChatInput -> (ChatPart -> IO Client.StreamControl)
  -> IO (Either Client.ClientError (Client.StreamResult ChatFinal))
live client input = Client.runStream client (prepareChatStream ConfiguredServer input)

settle :: Client.Client -> ChatInput -> (ChatPart -> IO Client.StreamControl) -> (ChatFinal -> IO r)
  -> IO (Either Client.ClientError (Client.StreamResult r))
settle client input = Client.runStreamWithTerminal client (prepareChatStream ConfiguredServer input)

stopEarly :: Client.Client -> ChatInput -> IO (Either Client.ClientError (Client.StreamResult ChatFinal))
stopEarly client input = live client input (const (pure Client.Stop))

publicCatalog :: Client.Client -> IO (Either Client.ClientError (Reply [AvailableModel]))
publicCatalog client = Client.runSingle client (prepareTags OllamaCloud)

authorizedCloud :: Client.BearerSource -> Client.ClientConfig
authorizedCloud source = Client.setCloudBearer source Client.localConfig

customServer :: Text -> Client.BearerSource -> Either Client.ConfigError Client.ClientConfig
customServer url key = do
  origin <- Client.mkServerOrigin url
  Client.setServer origin (Just key) Client.AllowServerAccount Client.localConfig

longerStartup :: Either Client.ConfigError Client.ClientConfig
longerStartup = Client.setLimits
  Client.defaultLimits { Client.headersTimeoutMicros = 5 * 60 * 1000000 }
  Client.localConfig

sendBytes :: Client.Client -> BlobDigest -> ByteString -> IO (Either Client.ClientError BlobUpload)
sendBytes client digest = Client.runUpload client (prepareBlobUpload digest) . Client.Bytes

sendFile :: Client.Client -> BlobDigest -> FilePath -> IO (Either Client.ClientError BlobUpload)
sendFile client digest = Client.runUpload client (prepareBlobUpload digest) . Client.Snapshot
