{-# LANGUAGE OverloadedStrings #-}

module Fixture
  ( Peer (..), WireRequest (..), withListener, withHttp, readRequest, readHead, readBody
  , sendResponse, sendHeaders, waitForClose, localAt, fixtureModel, helloInput
  , helloFixture, chatProgressFixture, chatTerminalFixture, chatChunks, digestFor
  , checked, require
  ) where

import Control.Concurrent.Async (link, replicateConcurrently_, withAsync)
import Control.Exception (bracket)
import Control.Monad (forever, unless)
import qualified Crypto.Hash.SHA256 as SHA256
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import Data.Char (toLower)
import qualified Data.Text as Text
import Network.Socket
import qualified Network.Socket.ByteString as Socket
import Numeric (showHex)
import qualified Ollama.Native.Client as Client
import Ollama.Native.Contracts
import System.Timeout (timeout)

data Peer = Peer
  { receive :: IO ByteString
  , transmit :: ByteString -> IO ()
  }

data WireRequest = WireRequest
  { wireMethod :: ByteString
  , wireTarget :: ByteString
  , wireHeaders :: [(ByteString, ByteString)]
  , wireBody :: ByteString
  } deriving (Eq, Show)

withListener :: (Socket -> IO ()) -> (PortNumber -> IO a) -> IO a
withListener server action = withSocketsDo $
  bracket (socket AF_INET Stream defaultProtocol) close $ \listener -> do
    bind listener (SockAddrInet 0 loopback)
    listen listener 16
    port <- socketPort listener
    let worker = forever $ bracket (fst <$> accept listener) close server
    withAsync (replicateConcurrently_ 4 worker) $ \workers -> do
      link workers
      result <- timeout 10000000 (action port)
      maybe (fail "loopback fixture timed out") pure result
  where
    loopback = tupleToHostAddress (127, 0, 0, 1)

withHttp :: (Peer -> IO ()) -> (PortNumber -> IO a) -> IO a
withHttp server = withListener $ \socket' ->
  server (Peer (Socket.recv socket' 32768) (Socket.sendAll socket'))

readHead :: Peer -> IO (ByteString, ByteString)
readHead peer = receiveHead ""
  where
    receiveHead buffered
      | (header, suffix) <- BS.breakSubstring "\r\n\r\n" buffered
      , not (BS.null suffix), BS.length header <= 16384 = pure (header, BS.drop 4 suffix)
      | BS.length buffered > 16384 = fail "fixture request headers too large"
      | otherwise = do
          chunk <- receive peer
          if BS.null chunk then fail "unexpected request EOF" else receiveHead (buffered <> chunk)

readBody :: Peer -> Int -> ByteString -> IO ByteString
readBody peer size prefix = go size prefix []
  where
    go remaining chunk chunks
      | BS.length chunk >= remaining = pure (BS.concat (reverse (BS.take remaining chunk : chunks)))
      | otherwise = do
          next <- receive peer
          if BS.null next
            then fail "unexpected body EOF"
            else go (remaining - BS.length chunk) next (chunk : chunks)

readRequest :: Peer -> IO WireRequest
readRequest peer = do
  (header, buffered) <- readHead peer
  case map (BS8.dropWhileEnd (== '\r')) (BS8.lines header) of
    requestLine:headers | [method, target, "HTTP/1.1"] <- BS8.words requestLine -> do
      let fields = map parseHeader headers
          size = maybe 0 (read . BS8.unpack) (lookup "content-length" fields)
      WireRequest method target fields <$> readBody peer size buffered
    _ -> fail "unrecognized fixture HTTP request"
  where
    parseHeader raw =
      let (name, value) = BS8.break (== ':') raw
      in (BS8.map toLower name, BS8.dropWhile (== ' ') (BS.drop 1 value))

sendHeaders :: Peer -> Int -> [(ByteString, ByteString)] -> IO ()
sendHeaders peer status headers = transmit peer $
  "HTTP/1.1 " <> BS8.pack (show status) <> " Fixture\r\n"
    <> BS.concat [name <> ": " <> value <> "\r\n" | (name, value) <- headers] <> "\r\n"

sendResponse :: Peer -> Int -> ByteString -> IO ()
sendResponse peer status bytes =
  transmit peer ("HTTP/1.1 " <> BS8.pack (show status) <> " Fixture\r\nContent-Length: "
    <> BS8.pack (show (BS.length bytes)) <> "\r\n\r\n" <> bytes)

waitForClose :: Peer -> IO ()
waitForClose peer = do
  bytes <- receive peer
  unless (BS.null bytes) (fail "unexpected data while waiting for the client to close")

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
