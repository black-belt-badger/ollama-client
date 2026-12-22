{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.IO as Text
import qualified Ollama.Native.Client as Client
import Ollama.Native.Contracts
  ( ChatInput, chatContent, chatInput, defaultChatOptions, finalMessage, mkModel, userMessage )
import Ollama.Native.Operations (Destination (ConfiguredServer), prepareChat, prepareChatStream)
import System.Environment (getArgs)
import System.Exit (die)
import System.IO (hFlush, stdout)

data Mode = Chat | Stream Client.StreamControl

main :: IO ()
main = do
  args <- getArgs
  case args of
    [mode, model] -> run mode model Client.localConfig
    [mode, model, url] -> do
      config <- either (die . show) pure $ do
        origin <- Client.mkServerOrigin (Text.pack url)
        Client.setServer origin Nothing Client.DenyServerAccount Client.localConfig
      run mode model config
    _ -> die usage

usage :: String
usage = "Usage: ollama-chat (chat|stream|stop) MODEL [ORIGIN]"

run :: String -> String -> Client.ClientConfig -> IO ()
run modeName modelName config = do
  mode <- case modeName of
    "chat" -> pure Chat
    "stream" -> pure (Stream Client.Continue)
    "stop" -> pure (Stream Client.Stop)
    _ -> die usage
  model <- maybe (die "Invalid model name") pure (mkModel (Text.pack modelName))
  let input = chatInput model [userMessage "Say hello"] defaultChatOptions
  result <- Client.withClient config $ \client -> case mode of
    Chat -> ask client input
    Stream control -> streamAnswer client input control
  either (die . describeFailure) Text.putStrLn result

-- The fixture and local commands both execute this function.
ask :: Client.Client -> ChatInput -> IO (Either Client.ClientError Text)
ask client input =
  fmap (chatContent . finalMessage) <$> Client.runSingle client (prepareChat ConfiguredServer input)

streamAnswer :: Client.Client -> ChatInput -> Client.StreamControl -> IO (Either Client.ClientError Text)
streamAnswer client input control = do
  result <- Client.runStream client (prepareChatStream ConfiguredServer input) $ \part -> do
    Text.putStr (chatContent part)
    hFlush stdout
    pure control
  case result of
    Right (Client.Completed final) -> pure (Right (chatContent (finalMessage final)))
    Right Client.Stopped -> putStrLn "" >> pure (Right "Stopped")
    Left problem -> putStrLn "" >> pure (Left problem)

describeFailure :: Client.ClientError -> String
describeFailure problem =
  show (Client.failure problem) ++ " (" ++ show (Client.remoteOutcome problem) ++ ")"
