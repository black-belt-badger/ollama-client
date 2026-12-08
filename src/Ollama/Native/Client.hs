-- | Scoped HTTP execution for the public pure Ollama API. Prepare an operation
-- with @Ollama.Native.Operations@, then choose the corresponding executor.
--
-- Start with the <manual/README.html#run-chat-offline offline Chat quickstart>.
-- To send the same request to Ollama, see
-- <manual/README.html#configure-a-live-server live configuration> and 'withClient'.
-- For incremental replies, see <manual/README.html#stream-an-answer streaming>
-- and 'runStream' or 'runStreamWithTerminal'. Use
-- <manual/README.html#handle-typed-failures the typed failure guide> to interpret
-- t'ClientError', including what the client knows about the remote outcome.
module Ollama.Native.Client
  ( Client
  , ClientConfig
  , ServerOrigin
  , BearerSource (..)
  , AccountPolicy (..)
  , Limits (..)
  , Limit (..)
  , ConfigError (..)
  , ClientSetupException (..)
  , ClientError (..)
  , Failure (..)
  , Phase (..)
  , Deadline (..)
  , ProtocolFailure (..)
  , CleanupFailure (..)
  , RemoteOutcome (..)
  , StreamControl (..)
  , StreamResult (..)
  , UploadSource (..)
  , localConfig
  , mkServerOrigin
  , setServer
  , setCloudBearer
  , defaultLimits
  , setLimits
  , withClient
  , runSingle
  , runStream
  , runStreamWithTerminal
  , runUpload
  ) where

import Ollama.Native.Client.Config
import Ollama.Native.Client.Runtime
import Ollama.Native.Client.Stream
import Ollama.Native.Client.Upload
