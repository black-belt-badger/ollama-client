{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Monad (unless)
import qualified Data.Aeson as JSON
import Data.Aeson ((.=))
import Data.ByteString (ByteString)
import Loopback (WireRequest (..), readRequest, sendResponse, withHttp)
import System.Environment (getArgs)
import System.Exit (ExitCode (..), die)
import System.Process (readProcessWithExitCode)

main :: IO ()
main = do
  args <- getArgs
  case args of
    [app] -> do
      replay app "chat" 200 completed (ExitSuccess, "Hello!\n", "")
      replay app "chat" 503 "" (ExitFailure 1, "", "UnexpectedStatus 503 (ReceivedStatus 503)\n")
      replay app "chat" 200 "not JSON"
        (ExitFailure 1, "", "ProtocolFailed MalformedResponse (ReceivedStatus 200)\n")
      replay app "stream" 200 (progress <> terminal) (ExitSuccess, "Hello!\n", "")
      replay app "stop" 200 (progress <> terminal) (ExitSuccess, "Hel\nStopped\n", "")
      replay app "stream" 200 progress (ExitFailure 1, "Hel\n", "IncompleteStream (ReceivedStatus 200)\n")
    _ -> die "Usage: ollama-chat-fixture PATH-TO-OLLAMA-CHAT"

replay :: FilePath -> String -> Int -> ByteString -> (ExitCode, String, String) -> IO ()
replay app mode status body expected = withHttp serve $ \port -> do
  let origin = "http://127.0.0.1:" ++ show port
  actual@(_, output, diagnostic) <- readProcessWithExitCode app [mode, "fixture", origin] ""
  unless (actual == expected) $
    fail ("Unexpected " ++ mode ++ " transcript: " ++ show actual)
  putStr output
  putStr diagnostic
  where
    serve peer = do
      request <- readRequest peer
      let message = JSON.object ["role" .= ("user" :: String), "content" .= ("Say hello" :: String)]
          payload = JSON.object
            ["model" .= ("fixture" :: String), "messages" .= [message], "stream" .= (mode /= "chat")]
      unless (wireMethod request == "POST" && wireTarget request == "/api/chat"
              && JSON.decodeStrict' (wireBody request) == Just payload) $
        fail ("Unexpected Chat request: " ++ show request)
      sendResponse peer status body

completed, progress, terminal :: ByteString
completed = "{\"message\":{\"role\":\"assistant\",\"content\":\"Hello!\"},\"done\":true}"
progress = "{\"message\":{\"role\":\"assistant\",\"content\":\"Hel\"},\"done\":false}\n"
terminal = "{\"message\":{\"role\":\"assistant\",\"content\":\"lo!\"},\"done\":true}\n"
