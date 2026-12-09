{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

module Ollama.Native.Client.Structured
  ( StructuredOutputError (..)
  , runStructuredChat
  , runStructuredGenerate
  ) where

import Autodocodec (Autodocodec (..), HasCodec (codec))
import Data.Aeson (eitherDecodeStrict', encode)
import qualified Data.ByteString.Lazy as Lazy
import Data.Text (Text)
import Data.Text.Encoding (encodeUtf8)
import Ollama.Native.Client.Runtime (Client, ClientError, runSingle)
import Ollama.Native.Client.Structured.Schema (deriveSchema)
import Ollama.Native.Contracts
import Ollama.Native.Operations (PreparedSingle, prepareChat, prepareGenerate)

-- | Failures before sending, during execution, or when interpreting the
-- generated content. Codec errors may contain sensitive text and are redacted.
data StructuredOutputError
  = InvalidStructuredSchema  -- ^ Schema preparation failed before dispatch, including unsupported schema intersections.
  | StructuredRequestFailed ClientError  -- ^ Execution failed, including decoding the Ollama envelope.
  | StructuredContentDecodeFailed  -- ^ Execution succeeded and the generated text failed to decode.
  deriving (Eq, Show)

-- | Run single Chat with the schema derived from the result's @HasCodec@
-- instance, replacing any format in the input. Decode the final message's
-- content with the same codec.
runStructuredChat :: HasCodec a => Client -> Destination -> ChatInput
  -> IO (Either StructuredOutputError a)
runStructuredChat client destination input =
  runStructured client (chatContent . finalMessage) $ \format ->
    let (model, messages, options) = chatInputFields input
        inference = (chatInferenceOptions options) { inferenceFormat = Just format }
        updated = options { chatInferenceOptions = inference }
    in prepareChat destination (chatInput model messages updated)

-- | Run single Generate with the schema derived from the result's @HasCodec@
-- instance, replacing any format in the input. Decode the final output's
-- content with the same codec.
runStructuredGenerate :: HasCodec a => Client -> Destination -> GenerateInput
  -> IO (Either StructuredOutputError a)
runStructuredGenerate client destination input =
  runStructured client (generateContent . finalOutput) $ \format ->
    let (model, prompt, system, options) = generateInputFields input
        inference = (generateInferenceOptions options) { inferenceFormat = Just format }
        updated = options { generateInferenceOptions = inference }
    in prepareGenerate destination (generateInput model prompt system updated)

runStructured :: forall a reply. HasCodec a => Client -> (reply -> Text)
  -> (RequestFormat -> PreparedSingle reply) -> IO (Either StructuredOutputError a)
runStructured client content prepare =
  case checkedSchema of
    Nothing -> pure (Left InvalidStructuredSchema)
    Just schema -> do
      result <- runSingle client (prepare (SchemaFormat schema))
      pure $ case result of
        Left problem -> Left (StructuredRequestFailed problem)
        Right reply -> case eitherDecodeStrict' (encodeUtf8 (content reply)) of
          Left _ -> Left StructuredContentDecodeFailed
          Right (Autodocodec value) -> Right value
  where
    checkedSchema = do
      schema <- deriveSchema (codec @a)
      either (const Nothing) Just (validateObject (Lazy.toStrict (encode schema)))
