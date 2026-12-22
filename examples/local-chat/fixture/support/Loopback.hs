{-# LANGUAGE OverloadedStrings #-}

module Loopback
  ( Peer (..), WireRequest (..), withListener, withHttp, readRequest, readHead, readBody
  , sendResponse, sendHeaders, waitForClose
  ) where

import Control.Concurrent.Async (link, replicateConcurrently_, withAsync)
import Control.Exception (bracket)
import Control.Monad (forever, unless)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import Data.Char (toLower)
import Network.Socket
import qualified Network.Socket.ByteString as Socket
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
