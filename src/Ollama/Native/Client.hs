-- | Scoped HTTP execution for the public pure Ollama API. Prepare an operation
-- with @Ollama.Native.Operations@, then choose the corresponding executor.
--
-- Start from the <https://github.com/black-belt-badger/ollama-client/blob/6295e0158412dd5be41262f198ff0d621772e0cd/docs/user/README.md user manual> or follow the
-- <https://github.com/black-belt-badger/ollama-client/blob/6295e0158412dd5be41262f198ff0d621772e0cd/docs/user/public-client-guide.md#run-chat-offline offline Chat walkthrough>. The recipe
-- prepares a request with @prepareChat@ and executes it with 'runSingle'.
-- The source archive includes a <docs/user/public-client-guide.md copy of the walkthrough>.
-- To execute the same request against Ollama,
-- <https://github.com/black-belt-badger/ollama-client/blob/6295e0158412dd5be41262f198ff0d621772e0cd/docs/user/public-client-guide.md#configure-a-live-server configure a live server>
-- with 'setServer' and open a 'withClient' scope. See the shipped
-- <examples/local-chat/Main.hs local executable> and
-- <examples/OllamaExamples.hs shared recipes>.
--
-- Learn to <https://github.com/black-belt-badger/ollama-client/blob/6295e0158412dd5be41262f198ff0d621772e0cd/docs/user/cookbook.md#stream-an-answer stream an answer> with
-- 'runStream' or 'runStreamWithTerminal' and
-- <https://github.com/black-belt-badger/ollama-client/blob/6295e0158412dd5be41262f198ff0d621772e0cd/docs/user/cookbook.md#handle-typed-failures handle typed failures>. Use
-- t'ClientError' to tell an unsent operation from an uncertain or confirmed
-- outcome.
-- For <https://github.com/black-belt-badger/ollama-client/blob/6295e0158412dd5be41262f198ff0d621772e0cd/docs/user/cookbook.md#decode-structured-output structured output>,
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
