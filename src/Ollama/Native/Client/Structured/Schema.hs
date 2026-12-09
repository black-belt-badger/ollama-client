{-# LANGUAGE GADTs #-}
{-# LANGUAGE OverloadedStrings #-}

module Ollama.Native.Client.Structured.Schema (deriveSchema) where

import Autodocodec (Bounds (..), Codec (..), JSONCodec, ValueCodec, parseJSONVia, toJSONVia)
import Autodocodec.Schema
  ( JSONSchema (..), KeyRequirement (Required), ObjectSchema (..), jsonSchemaVia, validateAccordingTo )
import Control.Monad (forM, guard)
import Control.Monad.Writer.Strict (Writer, runWriter, tell)
import Data.Aeson (Key, Value (Array, Number, Object, String), object, toJSON, (.=))
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Aeson.Types (Pair, parseMaybe)
import Data.Char (isAlphaNum, isAscii)
import Data.Coerce (Coercible, coerce)
import Data.Containers.ListUtils (nubOrd)
import Data.Foldable (toList)
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as NonEmpty
import qualified Data.Map.Strict as Map
import Data.Maybe (listToMaybe)
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text

type DefinitionIds = Map.Map Text Text

deriveSchema :: JSONCodec a -> Maybe Value
deriveSchema resultCodec = do
  guard (supportsObjectMaps [] resultCodec)
  let (schema, (definitions, references)) = runWriter (collectDefinitions (jsonSchemaVia resultCodec))
  guard (all (`Map.member` definitions) references)
  let occupied = propertyRuleNames schema
      ids = definitionIds occupied definitions
  body <- renderSchema ids schema
  named <- forM (Map.toList definitions) $ \(name, definition) -> do
    alias <- Map.lookup name ids
    (Key.fromText alias .=) <$> renderSchema ids definition
  -- The converter names an empty property path "root". Give the enclosing
  -- object a reference rule so the field cannot claim the document's root.
  -- This alias is outside the namespace used for named codecs.
  let (root, entries) = if Set.member "" occupied
        then (toJSON (RefSchema "rootx"), ("rootx" .= body) : named)
        else (body, named)
  if null entries then pure root else addKeyword "$defs" (object entries) root

definitionIds :: Set.Set Text -> Map.Map Text JSONSchema -> DefinitionIds
definitionIds occupied definitions = Map.fromAscList (zip (Map.keys definitions) available)
  where
    -- Reference rules use the prefix "ref-defs-". End IDs with a letter so
    -- the converter's numeric suffixes for conflicting rules cannot make one.
    available = [alias | n <- [1 :: Integer ..], let alias = "def" <> Text.pack (show n) <> "x"
                      , Set.notMember ("ref-defs-" <> alias) occupied]

-- Reserve names generated from ordinary property paths. Rules inside a named
-- definition extend its own reference name with a hyphen, so those descendants
-- cannot shadow another alias in the plain alphanumeric ID namespace.
propertyRuleNames :: JSONSchema -> Set.Set Text
propertyRuleNames = valueRules ""
  where
    valueRules path schema = case schema of
      ArraySchema item -> valueRules (childPath path "item") item
      MapSchema item -> valueRules (childPath path "additional-value") item
      ObjectSchema fields -> objectRules path fields
      AnyOfSchema options -> unionRules valueRules path options
      OneOfSchema options -> unionRules valueRules path options
      CommentSchema _ inner -> valueRules path inner
      _ -> Set.empty
    objectRules path schema = case schema of
      ObjectKeySchema key _ field _ ->
        let name = childPath path key
        in Set.insert (grammarName name) (valueRules name field)
      ObjectAnyOfSchema options -> unionRules objectRules path options
      ObjectOneOfSchema options -> unionRules objectRules path options
      ObjectAllOfSchema options -> foldMap (objectRules path) options
      ObjectAnySchema -> Set.empty
    unionRules rules path options = foldMap visit (zip [0 :: Int ..] (toList options))
      where
        visit (index, option) = rules (prefix <> Text.pack (show index)) option
        prefix = if Text.null path then "alternative-" else path <> "-"
    childPath path key = if Text.null path then key else path <> "-" <> key
    grammarName = Text.concat . map sanitize . Text.groupBy (\a b -> valid a == valid b)
    sanitize segment = if Text.all valid segment then segment else "-"
    valid char = isAscii char && (isAlphaNum char || char == '-')

-- Render composite schemas recursively so object properties are combined
-- before the upstream renderer can overwrite checks for the same key.
renderSchema :: DefinitionIds -> JSONSchema -> Maybe Value
renderSchema ids schema = case schema of
  ArraySchema item -> do
    items <- renderSchema ids item
    pure (object ["type" .= String "array", "items" .= items])
  MapSchema item -> do
    values <- renderSchema ids item
    pure (object ["type" .= String "object", "additionalProperties" .= values])
  ObjectSchema fields -> renderObjectSchema ids fields
  AnyOfSchema options -> object . pure . ("anyOf" .=) <$> traverse (renderSchema ids) options
  OneOfSchema options -> object . pure . ("oneOf" .=) <$> traverse (renderSchema ids) options
  CommentSchema outer (CommentSchema inner body) -> renderSchema ids (CommentSchema (outer <> "\n" <> inner) body)
  CommentSchema comment inner -> renderSchema ids inner >>= addKeyword "$comment" (String comment)
  IntegerSchema bounds -> renderInteger bounds
  RefSchema name -> toJSON . RefSchema <$> Map.lookup name ids
  WithDefSchema _ _ -> Nothing
  _ -> pure (toJSON schema)

renderInteger :: Bounds Integer -> Maybe Value
renderInteger bounds@(Bounds lower upper) =
  case (lower, upper) of
    (Nothing, Nothing) -> pure (interval bounds)
    (Just lo, Just hi) -> do
      guard (smallest <= lo && lo <= hi && hi <= largest)
      let innerLo = max lo (smallest + 2)
          innerHi = min hi (largest - 1)
          interior = [interval (Bounds (Just innerLo) (Just innerHi)) | innerLo <= innerHi]
          edges = [toJSON (ValueSchema (toJSON edge)) | edge <- [smallest, smallest + 1, largest], lo <= edge, edge <= hi]
      case interior <> edges of
        [single] -> pure single
        alternatives -> pure (object ["anyOf" .= alternatives])
    -- The converter can drop zeros when splitting one-sided bounds into
    -- digit ranges, admitting values outside the codec's range.
    _ -> Nothing
  where
    -- The converter uses the signed extremes for missing bounds. It also
    -- negates negative bounds, so -(maxBound :: Int64) reaches that sentinel.
    smallest = toInteger (minBound :: Int64)
    largest = toInteger (maxBound :: Int64)
    interval = toJSON . IntegerSchema

addKeyword :: Key -> Value -> Value -> Maybe Value
addKeyword key value (Object fields) = pure (Object (KeyMap.insert key value fields))
addKeyword _ _ _ = Nothing

renderObjectSchema :: DefinitionIds -> ObjectSchema -> Maybe Value
renderObjectSchema ids schema = case schema of
  ObjectAnyOfSchema options -> renderUnion "anyOf" options
  ObjectOneOfSchema options -> renderUnion "oneOf" options
  _ -> case splitObjectConjunction schema of
    (fields, []) -> object . (objectType :) <$> renderFields ids fields
    ([], [conjunct]) -> renderObjectSchema ids conjunct
    _ -> Nothing
  where
    objectType = "type" .= String "object"
    renderUnion keyword options = do
      variants <- traverse (renderObjectSchema ids) options
      pure (object [objectType, keyword .= variants])

type ObjectField = (Text, KeyRequirement, JSONSchema, Maybe Text)

-- Gather only the fields that apply unconditionally at this object level.
-- Other conjuncts, such as a union, retain their own schema boundaries.
splitObjectConjunction :: ObjectSchema -> ([ObjectField], [ObjectSchema])
splitObjectConjunction schema = case schema of
  ObjectKeySchema key presence field comment -> ([(key, presence, field, comment)], [])
  ObjectAllOfSchema conjuncts -> foldMap splitObjectConjunction conjuncts
  ObjectAnySchema -> ([], [])
  _ -> ([], [schema])

renderFields :: DefinitionIds -> [ObjectField] -> Maybe [Pair]
renderFields _ [] = pure []
renderFields ids fields = do
  rendered <- traverse (\checks -> normalizeProperty checks >>= renderSchema ids) properties
  pure (("properties" .= rendered) : ["required" .= required | not (null required)])
  where
    properties = foldr addProperty Map.empty fields
    required = nubOrd [key | (key, Required, _, _) <- reverse fields]
    addProperty (key, _, field, comment) =
      Map.insertWith (<>) key (maybe field (`CommentSchema` field) comment :| [])

-- The grammar converter cannot reliably intersect property schemas. A literal
-- can represent the intersection exactly if every other check accepts it.
normalizeProperty :: NonEmpty JSONSchema -> Maybe JSONSchema
normalizeProperty checks = do
  let (comments, fields) = unzip (map stripComments (NonEmpty.toList checks))
  normalized <- case nubOrd (filter (/= AnySchema) fields) of
    [] -> pure AnySchema
    [single] -> pure single
    multiple -> do
      literal <- listToMaybe [value | ValueSchema value <- multiple]
      guard (all ((== Just True) . literalMatches literal) multiple)
      pure (ValueSchema literal)
  pure (foldr CommentSchema normalized (concat comments))
  where
    stripComments (CommentSchema comment inner) =
      let (comments, field) = stripComments inner in (comment : comments, field)
    stripComments field = ([], field)

-- Check the finite literal against the codec schema. Treat references as
-- unknown here so a recursive definition cannot make this check diverge.
literalMatches :: Value -> JSONSchema -> Maybe Bool
literalMatches value schema = case schema of
  IntegerSchema _ -> case value of
    Number number -> pure (number == fromInteger (truncate number) && validateAccordingTo value schema)
    _ -> pure False
  ArraySchema item -> case value of
    Array items -> and <$> traverse (`literalMatches` item) items
    _ -> pure False
  MapSchema item -> case value of
    Object fields -> and <$> traverse (`literalMatches` item) fields
    _ -> pure False
  ObjectSchema fields -> case value of
    Object values -> objectLiteralMatches values fields
    _ -> pure False
  AnyOfSchema options -> or <$> traverse (literalMatches value) options
  OneOfSchema options -> exactlyOne <$> traverse (literalMatches value) options
  CommentSchema _ inner -> literalMatches value inner
  RefSchema _ -> Nothing
  WithDefSchema _ _ -> Nothing
  _ -> pure (validateAccordingTo value schema)

objectLiteralMatches :: KeyMap.KeyMap Value -> ObjectSchema -> Maybe Bool
objectLiteralMatches fields schema = case schema of
  ObjectKeySchema key presence field _ -> case KeyMap.lookup (Key.fromText key) fields of
    Just value -> literalMatches value field
    Nothing -> pure (presence /= Required)
  ObjectAnySchema -> pure True
  ObjectAnyOfSchema options -> or <$> traverse (objectLiteralMatches fields) options
  ObjectOneOfSchema options -> exactlyOne <$> traverse (objectLiteralMatches fields) options
  ObjectAllOfSchema options -> and <$> traverse (objectLiteralMatches fields) options

exactlyOne :: NonEmpty Bool -> Bool
exactlyOne = (== 1) . length . filter id . NonEmpty.toList

-- The schema interpreter always renders maps as objects. For either map
-- constructor, an empty object probes Aeson's key representation without
-- requiring an example key or value. Check both directions of the codec.
supportsObjectMaps :: [Text] -> Codec context input output -> Bool
supportsObjectMaps seen codec = case codec of
  mapValue@(MapCodec inner) -> mapUsesObjectEncoding mapValue && supportsObjectMaps seen inner
  mapValue@(HashMapCodec inner) -> mapUsesObjectEncoding mapValue && supportsObjectMaps seen inner
  ArrayOfCodec _ inner -> supportsObjectMaps seen inner
  ObjectOfCodec _ inner -> supportsObjectMaps seen inner
  EqCodec _ inner -> supportsObjectMaps seen inner
  BimapCodec _ _ inner -> supportsObjectMaps seen inner
  EitherCodec _ left right -> supportsObjectMaps seen left && supportsObjectMaps seen right
  DiscriminatedUnionCodec _ _ alternatives -> all (supportsObjectMaps seen . snd) alternatives
  CommentCodec _ inner -> supportsObjectMaps seen inner
  ReferenceCodec name inner -> name `elem` seen || supportsObjectMaps (name : seen) inner
  RequiredKeyCodec _ inner _ -> supportsObjectMaps seen inner
  OptionalKeyCodec _ inner _ -> supportsObjectMaps seen inner
  OptionalKeyWithDefaultCodec _ inner _ _ -> supportsObjectMaps seen inner
  OptionalKeyWithOmittedDefaultCodec _ inner _ _ -> supportsObjectMaps seen inner
  ApCodec fields field -> supportsObjectMaps seen fields && supportsObjectMaps seen field
  NullCodec -> True
  BoolCodec _ -> True
  StringCodec _ -> True
  IntegerCodec _ _ -> True
  NumberCodec _ _ -> True
  ValueCodec -> True
  PureCodec _ -> True

mapUsesObjectEncoding :: Coercible input output => ValueCodec input output -> Bool
mapUsesObjectEncoding codec = case parseMaybe (parseJSONVia codec) (Object mempty) of
  Just emptyMap -> case toJSONVia codec (coerce emptyMap) of
    Object _ -> True
    _ -> False
  Nothing -> False

-- Autodocodec emits root-relative references even when it emits their
-- definitions inside properties or other subschemas.
type SchemaReferences = (Map.Map Text JSONSchema, [Text])

collectDefinitions :: JSONSchema -> Writer SchemaReferences JSONSchema
collectDefinitions schema = case schema of
  ArraySchema item -> ArraySchema <$> collectDefinitions item
  MapSchema item -> MapSchema <$> collectDefinitions item
  ObjectSchema fields -> ObjectSchema <$> collectObjectDefinitions fields
  AnyOfSchema options -> AnyOfSchema <$> traverse collectDefinitions options
  -- The renderer can omit constraints that make the codec's parsers disjoint.
  -- Keep the exactly-one check in the decoder and allow overlap on the wire.
  OneOfSchema options -> AnyOfSchema <$> traverse collectDefinitions options
  CommentSchema comment inner -> CommentSchema comment <$> collectDefinitions inner
  RefSchema name -> do
    tell (Map.empty, [name])
    pure schema
  WithDefSchema definitions inner -> do
    lifted <- traverse collectDefinitions definitions
    tell (lifted, [])
    collectDefinitions inner
  _ -> pure schema

collectObjectDefinitions :: ObjectSchema -> Writer SchemaReferences ObjectSchema
collectObjectDefinitions schema = case schema of
  ObjectKeySchema key presence field comment ->
    (\lifted -> ObjectKeySchema key presence lifted comment) <$> collectDefinitions field
  ObjectAnySchema -> pure ObjectAnySchema
  ObjectAnyOfSchema options -> ObjectAnyOfSchema <$> traverse collectObjectDefinitions options
  ObjectOneOfSchema options -> ObjectAnyOfSchema <$> traverse collectObjectDefinitions options
  ObjectAllOfSchema options -> ObjectAllOfSchema <$> traverse collectObjectDefinitions options
