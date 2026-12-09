{-# LANGUAGE DerivingVia #-}
{-# LANGUAGE OverloadedStrings #-}

module StructuredOutput
  ( Observation (..), chatObservation, generateObservation, chatSelectedFields
  ) where

import Autodocodec
  ( Autodocodec (..), HasCodec (..), object, optionalField', requiredField', (.=) )
import qualified Data.Aeson as JSON
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Lazy as Lazy
import Data.Text (Text)
import Data.Text.Encoding (encodeUtf8)
import qualified Ollama.Native.Client as Client
import Ollama.Native.Contracts
import Ollama.Native.Operations (prepareChat)

data Observation = Observation
  { observationSubject :: Text
  , observationNote :: Maybe Text
  } deriving (Eq, Show)
    deriving (JSON.FromJSON, JSON.ToJSON) via (Autodocodec Observation)

instance HasCodec Observation where
  codec = object "Observation" $
    Observation <$> requiredField' "subject" .= observationSubject
                <*> optionalField' "note" .= observationNote

chatObservation :: Client.Client -> Model -> IO (Either Client.StructuredOutputError Observation)
chatObservation client model = Client.runStructuredChat client ConfiguredServer $
  chatInput model [userMessage instruction] defaultChatOptions

generateObservation :: Client.Client -> Model -> IO (Either Client.StructuredOutputError Observation)
generateObservation client model = Client.runStructuredGenerate client ConfiguredServer $
  generateInput model instruction "" defaultGenerateOptions

instruction :: Text
instruction = "Describe what is in the sky. Return a subject and, if useful, a note."

-- Select required string fields at runtime using the existing explicit format.
chatSelectedFields :: Client.Client -> Model -> [JSON.Key]
  -> IO (Either Client.StructuredOutputError JSON.Object)
chatSelectedFields client model fields =
  case validateObject (Lazy.toStrict (JSON.encode schema)) of
    Left _ -> pure (Left Client.InvalidStructuredSchema)
    Right checked -> do
      let inference = defaultInferenceOptions { inferenceFormat = Just (SchemaFormat checked) }
          options = defaultChatOptions { chatInferenceOptions = inference }
          input = chatInput model [userMessage "Describe the sky using the requested fields."] options
      result <- Client.runSingle client (prepareChat ConfiguredServer input)
      pure $ case result of
        Left problem -> Left (Client.StructuredRequestFailed problem)
        Right reply -> case JSON.eitherDecodeStrict' (encodeUtf8 (chatContent (finalMessage reply))) of
          Left _ -> Left Client.StructuredContentDecodeFailed
          Right value -> Right value
  where
    properties = KeyMap.fromList [(key, JSON.object ["type" JSON..= JSON.String "string"]) | key <- fields]
    schema = JSON.object
      [ "type" JSON..= JSON.String "object"
      , "properties" JSON..= properties
      , "required" JSON..= KeyMap.keys properties
      ]
