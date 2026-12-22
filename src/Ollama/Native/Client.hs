-- | Scoped HTTP execution for the public pure Ollama API. Prepare an operation
-- with @Ollama.Native.Operations@, then choose the corresponding executor.
--
-- Start with the <docs/user/README.html user manual> or
-- <docs/user/public-client-guide.html#run-chat-offline run Chat offline>.
-- The <examples/local-chat/README.md downstream Cabal application> includes
-- <examples/local-chat/Main.hs application source> and a loopback replay.
-- See <docs/user/public-client-guide.html#select-packages package selection>
-- and <docs/user/public-client-guide.html#configure-a-live-server local Ollama setup>
-- to run the same request with your chosen model.
--
-- Open a 'withClient' scope and use 'runSingle' to execute a prepared single
-- operation. The <examples/OllamaExamples.hs shared recipes> show how to use
-- 'setServer' and supply <docs/user/public-client-guide.html#choose-origins-and-credentials origins and credentials>.
-- See <docs/user/public-client-guide.html#set-deadlines-and-cancel deadlines and cancellation>
-- for the limits that apply inside the scope.
--
-- Learn to <docs/user/cookbook.html#stream-an-answer stream an answer> with
-- 'runStream' or 'runStreamWithTerminal' and
-- <docs/user/cookbook.html#handle-typed-failures handle typed failures>. Use
-- t'ClientError' to tell an unsent operation from an uncertain or confirmed
-- outcome.
-- To <docs/user/cookbook.html#upload-a-blob upload a blob>, use 'runUpload'
-- with a prepared digest and an 'UploadSource'.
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
