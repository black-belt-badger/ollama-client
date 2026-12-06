module Assertions (shouldFail) where

import qualified Ollama.Native.Client as Client
import Test.Hspec

shouldFail :: Client.Failure -> Client.Phase -> Client.RemoteOutcome -> Either Client.ClientError a -> Expectation
shouldFail expected phase remote result =
  either Just (const Nothing) result `shouldBe` Just (Client.ClientError expected phase remote Nothing)
