-- | Scoped HTTP execution for the public pure Ollama API. Prepare an operation
-- with "Ollama.Native.Operations", then choose the corresponding executor.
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
