-- | Scoped HTTP execution for the public pure Ollama API. Prepare an operation
-- with @Ollama.Native.Operations@, then choose the corresponding executor.
--
-- Follow the bundled <docs/user/public-client-guide.html#run-chat-offline offline Chat walkthrough>
-- and <docs/user/public-client-guide.html#select-packages package selection instructions>
-- to use the API revision locked for this Client. The recipe prepares a request
-- with @prepareChat@ and executes it with 'runSingle'. See the
-- <docs/user/README.html user manual> for other recipes.
-- To execute the same request against Ollama,
-- <docs/user/public-client-guide.html#configure-a-live-server configure a live server>
-- with 'setServer' and open a 'withClient' scope. See the shipped
-- <examples/local-chat/Main.hs local executable> and
-- <examples/OllamaExamples.hs shared recipes>.
--
-- Learn to <docs/user/cookbook.html#stream-an-answer stream an answer> with
-- 'runStream' or 'runStreamWithTerminal' and
-- <docs/user/cookbook.html#handle-typed-failures handle typed failures>. Use
-- t'ClientError' to tell an unsent operation from an uncertain or confirmed
-- outcome.
-- For <docs/user/cookbook.html#decode-structured-output structured output>,
-- use 'runStructuredChat' or 'runStructuredGenerate' with a result codec.
-- Match t'StructuredOutputError' to distinguish execution and content failures.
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
  , StructuredOutputError (..)
  , localConfig
  , mkServerOrigin
  , setServer
  , setCloudBearer
  , defaultLimits
  , setLimits
  , withClient
  , runSingle
  , runStructuredChat
  , runStructuredGenerate
  , runStream
  , runStreamWithTerminal
  , runUpload
  ) where

import Ollama.Native.Client.Config
import Ollama.Native.Client.Runtime
import Ollama.Native.Client.Stream
import Ollama.Native.Client.Structured
import Ollama.Native.Client.Upload
