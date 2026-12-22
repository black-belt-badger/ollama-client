{-# LANGUAGE OverloadedStrings #-}

module Fixture
  ( Peer (..), WireRequest (..), withListener, withHttp, readRequest, readHead, readBody
  , sendResponse, sendHeaders, waitForClose, localAt, fixtureModel, helloInput
  , helloFixture, chatProgressFixture, chatTerminalFixture, chatChunks, digestFor
  , checked, require
  ) where

import qualified Crypto.Hash.SHA256 as SHA256
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.Text as Text
import Loopback
import Network.Socket (PortNumber)
import Numeric (showHex)
import qualified Ollama.Native.Client as Client
import Ollama.Native.Contracts

localAt :: PortNumber -> IO Client.ClientConfig
localAt port = do
  origin <- checked "fixture origin" $ Client.mkServerOrigin ("http://127.0.0.1:" <> Text.pack (show port))
  checked "fixture config" $ Client.setServer origin Nothing Client.AllowServerAccount Client.localConfig

fixtureModel :: IO Model
fixtureModel = require "fixture model" (mkModel "fixture")

helloInput :: Model -> ChatInput
helloInput model = chatInput model [userMessage "Say hello"] defaultChatOptions

helloFixture, chatProgressFixture, chatTerminalFixture :: ByteString
helloFixture = "{\"message\":{\"role\":\"assistant\",\"content\":\"Hello!\"},\"done\":true}"
chatProgressFixture = "{\"message\":{\"role\":\"assistant\",\"content\":\"Hel\"},\"done\":false}"
chatTerminalFixture = "{\"message\":{\"role\":\"assistant\",\"content\":\"lo!\"},\"done\":true,\"eval_count\":2}"

chatChunks :: [ByteString]
chatChunks =
  [ BS.take 24 chatProgressFixture
  , BS.drop 24 chatProgressFixture <> "\n\r\n" <> chatTerminalFixture <> "\n"
  ]

digestFor :: ByteString -> IO BlobDigest
digestFor bytes = checked "fixture digest" $ parseBlobDigest $
  "sha256:" <> Text.pack (concatMap byteHex (BS.unpack (SHA256.hash bytes)))
  where
    byteHex octet = (if octet < 16 then ('0':) else id) (showHex octet "")

checked :: (Show e, MonadFail m) => String -> Either e a -> m a
checked label = either (fail . ((label ++ " failed: ") ++) . show) pure

require :: MonadFail m => String -> Maybe a -> m a
require label = maybe (fail ("missing " ++ label)) pure
