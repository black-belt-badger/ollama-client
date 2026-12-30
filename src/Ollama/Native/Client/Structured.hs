{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

module Ollama.Native.Client.Structured
  ( StructuredOutputError (..)
  , runStructuredChat
  , runStructuredGenerate
  ) where

import Autodocodec (HasCodec (codec))
import Data.Aeson (Key, Value, encode)
import Data.Aeson.Decoding (toEitherValue)
import Data.Aeson.Decoding.ByteString (bsToTokens)
import Data.Aeson.Decoding.Tokens (TkArray (..), TkRecord (..), Tokens (..))
import qualified Data.ByteString.Char8 as Char8
import qualified Data.ByteString.Lazy as Lazy
import qualified Data.Set as Set
import Data.Text (Text)
import Data.Text.Encoding (encodeUtf8)
import Ollama.Native.Client.Runtime (Client, ClientError, runSingle)
import Ollama.Native.Client.Structured.Schema (decodeWithMapChecks, deriveSchema)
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
-- content with the same codec. Generated JSON must have unique object keys.
-- Schema derivation precedes Client admission, and generated content is
-- decoded after the Client releases its slot.
-- Bounded @number@ and @string@ schemas fail preparation before dispatch.
-- With Autodocodec 0.7, an exact literal schema requires its codec to accept
-- that literal.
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
-- content with the same codec. Generated JSON must have unique object keys.
-- Schema derivation precedes Client admission, and generated content is
-- decoded after the Client releases its slot.
-- Bounded @number@ and @string@ schemas fail preparation before dispatch.
-- With Autodocodec 0.7, an exact literal schema requires its codec to accept
-- that literal.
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
        Right reply -> case uniqueJSON (content reply) >>= decodeContent of
          Nothing -> Left StructuredContentDecodeFailed
          Just value -> Right value
  where
    decodeContent = decodeWithMapChecks (codec @a)
    checkedSchema = do
      schema <- deriveSchema (codec @a)
      either (const Nothing) Just (validateObject (Lazy.toStrict (encode schema)))

-- Aeson's Value conversion keeps one of the duplicates. Check the decoded
-- token keys first, including objects nested inside arrays or ignored fields.
uniqueJSON :: Text -> Maybe Value
uniqueJSON input = do
  let tokens = bsToTokens (encodeUtf8 input)
  rest <- uniqueKeys tokens
  if Char8.all (`elem` (" \t\r\n" :: String)) rest
    then either (const Nothing) (Just . fst) (toEitherValue tokens)
    else Nothing

uniqueKeys :: Tokens k e -> Maybe k
uniqueKeys tokens = case tokens of
  TkLit _ rest -> Just rest
  TkText _ rest -> Just rest
  TkNumber _ rest -> Just rest
  TkRecordOpen fields -> uniqueRecord Set.empty fields
  TkArrayOpen items -> uniqueArray items
  TkErr _ -> Nothing

uniqueRecord :: Set.Set Key -> TkRecord k e -> Maybe k
uniqueRecord seen fields = case fields of
  TkPair key value
    | Set.member key seen -> Nothing
    | otherwise -> uniqueKeys value >>= uniqueRecord (Set.insert key seen)
  TkRecordEnd rest -> Just rest
  TkRecordErr _ -> Nothing

uniqueArray :: TkArray k e -> Maybe k
uniqueArray items = case items of
  TkItem value -> uniqueKeys value >>= uniqueArray
  TkArrayEnd rest -> Just rest
  TkArrayErr _ -> Nothing
