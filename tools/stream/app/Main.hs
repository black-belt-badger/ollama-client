{-# LANGUAGE OverloadedStrings #-}

module Main (main) where

import Control.Monad (unless)
import Data.Aeson (Value, eitherDecodeStrict', encode, withObject, (.:))
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString.Char8 as BS
import qualified Data.ByteString.Lazy.Char8 as LBS
import System.Exit (ExitCode(..), die)
import Verification.Quint

data Observation = Observation String [String] deriving (Eq, Show)

observation :: Value -> Parser Observation
observation = withObject "stream state" $ \state ->
  Observation <$> state .: "result" <*> state .: "events"

faultTransition :: Value -> Value -> Parser Bool
faultTransition before after = withObject "state before fault" parseBefore before
  where
    parseBefore old = withObject "state after fault" (compareStates old) after
    compareStates old new = do
      previous <- observation before
      buffered <- old .: "buffer" :: Parser [String]
      remaining <- new .: "buffer"
      unread <- old .: "unread" :: Parser Value
      stillUnread <- new .: "unread"
      pure (previous == Observation "Stopped" ["Read", "Decode", "Stop"] &&
        buffered == "Terminal" : remaining && unread == stillUnread)

traceStates :: Value -> Parser [Value]
traceStates = withObject "trace" $ \trace -> do
  counterexample <- trace .: "counterexample"
  entries <- counterexample .: "state" :: Parser [(Int, Value)]
  traverse (withObject "TLC state" (.: "s") . snd) entries

check :: Model -> String -> [String] -> IO Result
check model step properties = do
  putStrLn ("Checking " ++ step ++ " against " ++ unwords properties)
  result <- runCheck model (Check "init" step properties ["-workers","1","-fp","0","-seed","1"])
  case coverage result of
    Just c | distinct c > 0 && queued c >= 0 &&
      "Finished computing initial states: 1728 distinct states generated" `BS.isInfixOf` diagnostics result ->
        putStrLn ("1728 inputs, " ++ show (generated c) ++ " states generated, " ++
          show (distinct c) ++ " distinct states found, " ++ show (queued c) ++ " states left on queue.")
    _ -> reject result
  pure result

reject :: Result -> IO a
reject result = die ("Unexpected TLC result (" ++ show (exitCode result) ++ ")\n" ++ BS.unpack (diagnostics result))

errors :: Result -> [BS.ByteString]
errors = filter ("Error:" `BS.isPrefixOf`) . BS.lines . diagnostics

witness :: Model -> String -> String -> Observation -> IO ()
witness model step invariant expected = do
  result <- check model step [invariant]
  unless (exitCode result == ExitFailure 12 && errors result ==
    [BS.pack ("Error: Invariant " ++ invariant ++ " is violated."), "Error: The behavior up to this point is:"]) $
    reject result
  let invalid message = die (invariant ++ ": " ++ message)
  bytes <- maybe (invalid "missing TLC trace") pure (traceJSON result)
  states <- either invalid pure (eitherDecodeStrict' bytes >>= parseEither traceStates)
  putStrLn ("Expected violation of " ++ invariant ++ " (TLC exit 12)")
  mapM_ (LBS.putStrLn . ("  " <>) . encode) states
  case reverse states of
    [] -> invalid "empty TLC trace"
    end : earlier -> do
      actual <- either invalid pure (parseEither observation end)
      unless (actual == expected) $
        invalid ("Unexpected result or event history: " ++ show actual)
      case (step, earlier) of
        ("faultyStep", before : _) -> do
          valid <- either invalid pure (parseEither (faultTransition before) end)
          unless valid $ invalid "The fault must consume a buffered terminal after Stop"
        ("faultyStep", []) -> invalid "The fault trace must include a state before terminal consumption"
        _ -> pure ()

main :: IO ()
main = withCompiledModel "design/stream/Stream.qnt" $ \model -> do
  result <- check model "step" ["noLaterWork", "exclusive", "outcome"]
  unless (exitCode result == ExitSuccess && null (errors result) &&
      maybe False (\c -> distinct c == 6471 && queued c == 0) (coverage result) &&
      "Model checking completed. No error has been found." `BS.isInfixOf` diagnostics result) $
    reject result
  mapM_ (\(name, outcome, events) -> witness model "step" name (Observation outcome events))
    [ ("noBufferedStop", "Stopped", ["Read", "Decode", "Stop"])
    , ("noCompletion", "Completed", ["Read", "Decode", "Final"])
    , ("noMalformed", "MalformedResponse", ["Read", "Decode"])
    , ("noIncomplete", "IncompleteStream", ["Read", "Decode", "Continue", "EOF"])
    , ("noResidual", "Completed", ["Read", "Decode", "Continue", "EOF", "Decode", "Final"])
    ]
  witness model "faultyStep" "noLaterWork" (Observation "Completed" ["Read", "Decode", "Stop", "Decode", "Final"])
  putStrLn "All stream checks passed"
