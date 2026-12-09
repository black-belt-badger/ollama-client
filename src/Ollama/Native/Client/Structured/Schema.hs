{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE FlexibleContexts #-}
{-# LANGUAGE GADTs #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

module Ollama.Native.Client.Structured.Schema (deriveSchema, decodeWithMapChecks) where

import Autodocodec
  ( Bounds (..), Codec (..), JSONCodec, ObjectCodec, Union (..), ValueCodec, literalTextCodec
  , requiredFieldWith', toJSONVia )
import qualified Autodocodec as Codec
import Autodocodec.Aeson.Decode (parseJSONContextVia)
import Autodocodec.Schema
  ( JSONSchema (..), KeyRequirement (..), ObjectSchema (..), jsonSchemaVia, validateAccordingTo )
import Control.Monad (foldM, forM, guard)
import Control.Monad.State.Strict (StateT (..), evalStateT, gets, modify')
import Control.Monad.Writer.Strict (Writer, WriterT (..), lift, runWriter, tell)
import Data.Aeson
  ( FromJSON1 (liftParseJSON), FromJSONKey (fromJSONKey)
  , FromJSONKeyFunction (FromJSONKeyCoerce, FromJSONKeyText), Key
  , ToJSONKey (toJSONKey), ToJSONKeyFunction (ToJSONKeyText)
  , Value (Array, Number, Object, String), object, toJSON, withArray, withObject, (.:), (.=)
  )
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Aeson.Types (Pair, Parser, parseMaybe)
import Data.Char (isAlphaNum, isAscii)
import Data.Coerce (Coercible, coerce)
import Data.Containers.ListUtils (nubOrd)
import Data.Foldable (toList)
import qualified Data.HashMap.Strict as HashMap
import Data.Int (Int64)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as NonEmpty
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust, listToMaybe)
import Data.Monoid (All (..))
import Data.Proxy (Proxy (..))
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text

type DefinitionIds = Map.Map Text Text

deriveSchema :: JSONCodec a -> Maybe Value
deriveSchema resultCodec = do
  evalStateT (checkCodec Set.empty resultCodec) Map.empty
  projected <- groupedSchemaVia resultCodec
  let (schema, (declared, references)) = runWriter (collectDefinitions projected)
  definitions <- foldM insertDefinition Map.empty declared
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
  let rootIds = "rootx" : ["root" <> Text.pack (show n) <> "x" | n <- [1 :: Integer ..]]
  (root, entries) <- if Set.member "" occupied
    then do
      alias <- listToMaybe (availableIds occupied rootIds)
      pure (toJSON (RefSchema alias), (Key.fromText alias .= body) : named)
    else pure (body, named)
  if null entries then pure root else addKeyword "$defs" (object entries) root

-- Autodocodec flattens adjacent schema unions. A nested disjoint codec can
-- fail as a whole even when several of its leaves match a literal. Retain
-- each choice's grouping until the literal intersections have been checked.
groupedSchemaVia :: ValueCodec input output -> Maybe JSONSchema
groupedSchemaVia resultCodec = evalStateT (valueSchema resultCodec) Set.empty

type SchemaProjection = StateT (Set.Set Text) Maybe

valueSchema :: ValueCodec input output -> SchemaProjection JSONSchema
valueSchema codec = case codec of
  ArrayOfCodec name item -> maybe id CommentSchema name . ArraySchema <$> valueSchema item
  ObjectOfCodec name fields -> maybe id CommentSchema name . ObjectSchema <$> objectSchema fields
  MapCodec item -> MapSchema <$> valueSchema item
  HashMapCodec item -> MapSchema <$> valueSchema item
  EitherCodec union left right -> valueUnion union <$> valueSchema left <*> valueSchema right
  BimapCodec _ _ inner -> valueSchema inner
  CommentCodec comment inner -> CommentSchema comment <$> valueSchema inner
  ReferenceCodec name inner -> do
    seen <- gets (Set.member name)
    if seen
      then pure (RefSchema name)
      else do
        modify' (Set.insert name)
        definition <- valueSchema inner
        pure (WithDefSchema (Map.singleton name definition) (RefSchema name))
  _ -> pure (jsonSchemaVia codec)
  where
    valueUnion DisjointUnion left right = OneOfSchema (left :| [right])
    valueUnion PossiblyJointUnion left right = AnyOfSchema (flattenAnyOf (left :| [right]))
    flattenAnyOf = (>>= \schema -> case schema of
      AnyOfSchema options -> options
      _ -> schema :| [])

-- Unconditional field checks belong to the same object scope. Check branches
-- separately so a field in one alternative cannot restrict another.
objectSchema :: ObjectCodec input output -> SchemaProjection ObjectSchema
objectSchema codec = do
  (schema, checks) <- projectObject codec
  pure (replaceFieldChecks (Map.mapMaybe exactIntersection checks) schema)

data FieldCheck = FieldCheck JSONSchema (Maybe (Value -> Bool))

data LiteralIntersection = MatchingLiteral Value | EmptyIntersection Value

type FieldChecks = Map.Map Text (NonEmpty FieldCheck)

projectObject :: ObjectCodec input output -> SchemaProjection (ObjectSchema, FieldChecks)
projectObject codec = case codec of
  RequiredKeyCodec key field doc -> projectField key Required field doc
  OptionalKeyCodec key field doc -> projectField key (Optional Nothing) field doc
  OptionalKeyWithDefaultCodec key field fallback doc ->
    projectField key (Optional (Just (toJSONVia field fallback))) field doc
  OptionalKeyWithOmittedDefaultCodec key field fallback doc ->
    projectField key (Optional (Just (toJSONVia field fallback))) field doc
  BimapCodec _ _ inner -> projectObject inner
  EitherCodec union left right -> withoutFields <$> (objectUnion union <$> objectSchema left <*> objectSchema right)
  DiscriminatedUnionCodec key _ alternatives -> do
    branches <- HashMap.traverseWithKey (\tag (_, branch) ->
      objectSchema (branch <* (requiredFieldWith' key (literalTextCodec tag) Codec..= const tag))) alternatives
    pure (withoutFields (maybe ObjectAnySchema ObjectOneOfSchema (NonEmpty.nonEmpty (toList branches))))
  PureCodec _ -> pure (withoutFields ObjectAnySchema)
  ApCodec fields field -> mergeFields <$> projectObject fields <*> projectObject field
  where
    withoutFields schema = (schema, Map.empty)
    objectUnion DisjointUnion left right = ObjectOneOfSchema (left :| [right])
    objectUnion PossiblyJointUnion left right = ObjectAnyOfSchema ((left :| [right]) >>= \schema -> case schema of
      ObjectAnyOfSchema options -> options
      _ -> schema :| [])
    mergeFields (left, leftChecks) (right, rightChecks) =
      (ObjectAllOfSchema (flatten left <> flatten right), Map.unionWith (<>) leftChecks rightChecks)
    flatten (ObjectAllOfSchema fields) = fields
    flatten schema = schema :| []

projectField :: Text -> KeyRequirement -> ValueCodec input output -> Maybe Text
  -> SchemaProjection (ObjectSchema, FieldChecks)
projectField key presence field doc = do
  schema <- valueSchema field
  let matcher = (isJust . parseMaybe (parseJSONContextVia field)) <$ guard (not (hasReference field))
  pure (ObjectKeySchema key presence schema doc, Map.singleton key (FieldCheck schema matcher :| []))

-- A codec's schema may omit a parser constraint. When the property codecs
-- can be checked directly, use their actual union semantics to prove a
-- repeated-property literal. Leave references to the conservative matcher.
exactIntersection :: NonEmpty FieldCheck -> Maybe LiteralIntersection
exactIntersection checks = case nubOrd [stripComments schema | FieldCheck schema _ <- toList checks] of
  _ : _ : _ -> do
    literal <- listToMaybe [value | FieldCheck schema _ <- toList checks
                                  , ValueSchema value <- [stripComments schema]]
    matchers <- traverse (\(FieldCheck _ matcher) -> matcher) checks
    pure (if all ($ literal) matchers then MatchingLiteral literal else EmptyIntersection literal)
  _ -> Nothing

stripComments :: JSONSchema -> JSONSchema
stripComments = snd . schemaComments

schemaComments :: JSONSchema -> ([Text], JSONSchema)
schemaComments (CommentSchema comment inner) =
  let (comments, field) = schemaComments inner in (comment : comments, field)
schemaComments field = ([], field)

replaceFieldChecks :: Map.Map Text LiteralIntersection -> ObjectSchema -> ObjectSchema
replaceFieldChecks literals schema = case schema of
  ObjectKeySchema key presence field doc ->
    ObjectKeySchema key presence (maybe field (replace field) (Map.lookup key literals)) doc
  ObjectAllOfSchema fields -> ObjectAllOfSchema (replaceFieldChecks literals <$> fields)
  _ -> schema
  where
    replace field (MatchingLiteral value) = keepComments field (ValueSchema value)
    replace field (EmptyIntersection value)
      | stripComments field == literal = field
      -- Keep the literal alongside an impossible check. Normalization fails
      -- if this property reaches rendering, but an enclosing literal can
      -- still select another branch and discard the unsatisfiable one.
      | otherwise = keepComments field (OneOfSchema (literal :| [literal]))
      where
        literal = ValueSchema value
    keepComments (CommentSchema comment field) = CommentSchema comment . keepComments field
    keepComments _ = id

hasReference :: Codec context input output -> Bool
hasReference codec = case codec of
  ReferenceCodec _ _ -> True
  ArrayOfCodec _ inner -> hasReference inner
  ObjectOfCodec _ inner -> hasReference inner
  MapCodec inner -> hasReference inner
  HashMapCodec inner -> hasReference inner
  EqCodec _ inner -> hasReference inner
  BimapCodec _ _ inner -> hasReference inner
  CommentCodec _ inner -> hasReference inner
  EitherCodec _ left right -> hasReference left || hasReference right
  DiscriminatedUnionCodec _ _ choices -> any (hasReference . snd) choices
  RequiredKeyCodec _ inner _ -> hasReference inner
  OptionalKeyCodec _ inner _ -> hasReference inner
  OptionalKeyWithDefaultCodec _ inner _ _ -> hasReference inner
  OptionalKeyWithOmittedDefaultCodec _ inner _ _ -> hasReference inner
  ApCodec fields field -> hasReference fields || hasReference field
  _ -> False

definitionIds :: Set.Set Text -> Map.Map Text JSONSchema -> DefinitionIds
definitionIds occupied definitions = Map.fromAscList (zip (Map.keys definitions) available)
  where
    available = availableIds occupied ["def" <> Text.pack (show n) <> "x" | n <- [1 :: Integer ..]]

-- End generated IDs with a letter so numeric suffixes for conflicting rules
-- cannot shadow them.
availableIds :: Set.Set Text -> [Text] -> [Text]
availableIds occupied = filter (\alias -> Set.notMember ("ref-defs-" <> alias) occupied)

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
      OneOfSchema options -> unionRules valueRules path (flattenValueChoices options)
      CommentSchema _ inner -> valueRules path inner
      _ -> Set.empty
    objectRules path schema = case schema of
      ObjectKeySchema key _ field _ ->
        let name = childPath path key
        in Set.insert (grammarName name) (valueRules name field)
      ObjectAnyOfSchema options -> unionRules objectRules path options
      ObjectOneOfSchema options -> unionRules objectRules path (flattenObjectChoices options)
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
  -- The renderer can omit the constraints that made the parsers disjoint.
  OneOfSchema options -> object . pure . ("anyOf" .=) <$> traverse (renderSchema ids) (flattenValueChoices options)
  CommentSchema outer (CommentSchema inner body) -> renderSchema ids (CommentSchema (outer <> "\n" <> inner) body)
  CommentSchema comment inner -> renderSchema ids inner >>= addKeyword "$comment" (String comment)
  IntegerSchema bounds -> renderInteger bounds
  RefSchema name -> toJSON . RefSchema <$> Map.lookup name ids
  WithDefSchema _ _ -> Nothing
  _ -> pure (toJSON schema)

-- Once emitted as anyOf, the alternatives are associative. Keep the existing
-- flat wire layout and reserve the rule names for that same layout.
flattenValueChoices :: NonEmpty JSONSchema -> NonEmpty JSONSchema
flattenValueChoices options = options >>= \schema -> case schema of
  OneOfSchema inner -> flattenValueChoices inner
  _ -> schema :| []

flattenObjectChoices :: NonEmpty ObjectSchema -> NonEmpty ObjectSchema
flattenObjectChoices options = options >>= \schema -> case schema of
  ObjectOneOfSchema inner -> flattenObjectChoices inner
  _ -> schema :| []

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
  ObjectOneOfSchema options -> renderUnion "anyOf" (flattenObjectChoices options)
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
  let (comments, fields) = unzip (map schemaComments (NonEmpty.toList checks))
  normalized <- case nubOrd (filter (/= AnySchema) fields) of
    [] -> pure AnySchema
    [single] -> pure single
    multiple -> do
      literal <- listToMaybe [value | ValueSchema value <- multiple]
      guard (all ((== Just True) . literalMatches literal) multiple)
      pure (ValueSchema literal)
  pure (foldr CommentSchema normalized (concat comments))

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
  AnyOfSchema options -> anyMatch (literalMatches value) options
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
  ObjectAnyOfSchema options -> anyMatch (objectLiteralMatches fields) options
  ObjectOneOfSchema options -> exactlyOne <$> traverse (objectLiteralMatches fields) options
  ObjectAllOfSchema options -> and <$> traverse (objectLiteralMatches fields) options

exactlyOne :: NonEmpty Bool -> Bool
exactlyOne = (== 1) . length . filter id . NonEmpty.toList

anyMatch :: (a -> Maybe Bool) -> NonEmpty a -> Maybe Bool
anyMatch matches = foldr step (Just False)
  where
    step branch rest = case matches branch of
      Just True -> Just True
      Just False -> rest
      Nothing -> if rest == Just True then Just True else Nothing

insertDefinition :: Map.Map Text JSONSchema -> (Text, JSONSchema) -> Maybe (Map.Map Text JSONSchema)
insertDefinition definitions (name, body) = case Map.lookup name definitions of
  Nothing -> Just (Map.insert name body definitions)
  Just previous -> definitions <$ guard (previous == body)

checkCodec :: forall context input output. Set.Set Text -> Codec context input output
  -> StateT (Map.Map Text JSONSchema) Maybe ()
checkCodec ancestors codec = case codec of
  MapCodec (inner :: JSONCodec value) ->
    guard (hasTextKeys @Map.Map (Proxy @output) (Proxy @value)) >> checkCodec ancestors inner
  HashMapCodec (inner :: JSONCodec value) ->
    guard (hasTextKeys @HashMap.HashMap (Proxy @output) (Proxy @value)) >> checkCodec ancestors inner
  ArrayOfCodec _ inner -> checkCodec ancestors inner
  ObjectOfCodec _ inner -> checkCodec ancestors inner
  EqCodec _ inner -> checkCodec ancestors inner
  BimapCodec _ _ inner -> checkCodec ancestors inner
  EitherCodec _ left right -> checkCodec ancestors left >> checkCodec ancestors right
  DiscriminatedUnionCodec _ _ alternatives -> mapM_ (checkCodec ancestors . snd) alternatives
  CommentCodec _ inner -> checkCodec ancestors inner
  ReferenceCodec name inner -> do
    -- Schema projection stops at names it has already seen in the whole codec.
    -- Project each occurrence independently, then stop descent at recursion.
    projected <- lift (groupedSchemaVia inner)
    let (body, (nested, _)) = runWriter (collectDefinitions projected)
    StateT $ \definitions -> do
      checked <- foldM insertDefinition definitions ((name, body) : nested)
      pure ((), checked)
    if Set.member name ancestors then pure () else checkCodec (Set.insert name ancestors) inner
  RequiredKeyCodec _ inner _ -> checkCodec ancestors inner
  OptionalKeyCodec _ inner _ -> checkCodec ancestors inner
  OptionalKeyWithDefaultCodec _ inner _ _ -> checkCodec ancestors inner
  OptionalKeyWithOmittedDefaultCodec _ inner _ _ -> checkCodec ancestors inner
  ApCodec fields field -> checkCodec ancestors fields >> checkCodec ancestors field
  NullCodec -> pure ()
  BoolCodec _ -> pure ()
  StringCodec _ -> pure ()
  IntegerCodec _ _ -> pure ()
  NumberCodec _ _ -> pure ()
  ValueCodec -> pure ()
  PureCodec _ -> pure ()

-- Total text decoders include strict Text, lazy Text and String. Partial
-- decoders (such as Int) and pair-array encodings need a caller schema.
hasTextKeys :: forall map key value output. (Coercible (map key value) output, FromJSONKey key, ToJSONKey key)
  => Proxy output -> Proxy value -> Bool
hasTextKeys _ _ = case (fromJSONKey @key, toJSONKey @key) of
  (FromJSONKeyCoerce, ToJSONKeyText _ _) -> True
  (FromJSONKeyText _, ToJSONKeyText _ _) -> True
  _ -> False

decodeWithMapChecks :: JSONCodec a -> Value -> Maybe a
decodeWithMapChecks codec value = do
  (decoded, All validKeys) <- parseMaybe (runWriterT . decodeChecked codec) value
  decoded <$ guard validKeys

-- Carry key validity alongside each decoded value. Union branch selection,
-- equality and user transformations use the ordinary decoded values.
decodeChecked :: forall context input output. Codec context input output -> context -> WriterT All Parser output
decodeChecked original input = case original of
  MapCodec inner -> decodeMap @Map.Map Map.size inner input
  HashMapCodec inner -> decodeMap @HashMap.HashMap HashMap.size inner input
  ArrayOfCodec name inner -> WriterT $ withArray (maybe "Array" Text.unpack name)
    (runWriterT . fmap coerce . traverse (decodeChecked inner)) input
  ObjectOfCodec name inner -> WriterT $ withObject (maybe "Object" Text.unpack name)
    (runWriterT . decodeChecked inner) input
  EqCodec expected inner -> do
    actual <- decodeChecked inner input
    if expected == actual then pure (coerce actual) else fail "Unexpected literal value"
  BimapCodec decode _ inner -> decodeChecked inner input >>= either fail pure . decode
  EitherCodec union (left :: Codec context leftInput leftOutput)
      (right :: Codec context rightInput rightOutput) -> WriterT $
    let leftBranch = parseMaybe (runWriterT . decodeChecked left) input
        rightBranch = parseMaybe (runWriterT . decodeChecked right) input
        selectLeft (value, checks) = pure (coerce (Left value :: Either leftOutput rightOutput), checks)
        selectRight (value, checks) = pure (coerce (Right value :: Either leftOutput rightOutput), checks)
        selectFallback = maybe (fail "Neither union branch decoded") selectRight rightBranch
    in case (union, leftBranch) of
      (PossiblyJointUnion, Just result) -> selectLeft result
      (_, Nothing) -> selectFallback
      (DisjointUnion, Just result) -> case rightBranch of
        Nothing -> selectLeft result
        Just _ -> fail "Both disjoint union branches decoded"
  DiscriminatedUnionCodec key _ alternatives -> do
    discriminator <- lift (input .: Key.fromText key)
    case HashMap.lookup discriminator alternatives of
      Nothing -> fail "Unexpected discriminator"
      Just (_, inner) -> decodeChecked inner input
  CommentCodec _ inner -> decodeChecked inner input
  ReferenceCodec _ inner -> decodeChecked inner input
  RequiredKeyCodec key inner _ -> do
    value <- lift (input .: Key.fromText key)
    coerce <$> decodeChecked inner value
  OptionalKeyCodec key inner _ ->
    coerce <$> traverse (decodeChecked inner) (KeyMap.lookup (Key.fromText key) input)
  OptionalKeyWithDefaultCodec key inner fallback _ ->
    coerce <$> maybe (pure fallback) (decodeChecked inner) (KeyMap.lookup (Key.fromText key) input)
  OptionalKeyWithOmittedDefaultCodec key inner fallback _ ->
    coerce <$> maybe (pure fallback) (decodeChecked inner) (KeyMap.lookup (Key.fromText key) input)
  ApCodec fields field -> decodeChecked fields input <*> decodeChecked field input
  _ -> lift (parseJSONContextVia original input)

decodeMap :: forall map key value output.
  ( Coercible (map key value) output, FromJSONKey key, ToJSONKey key
  , FromJSON1 (map key), Functor (map key), Foldable (map key)
  ) => (map key (value, All) -> Int) -> JSONCodec value -> Value -> WriterT All Parser output
decodeMap size inner = WriterT . withObject "Map" (\fields -> do
  entries <- liftParseJSON Nothing (runWriterT . decodeChecked inner)
    (const (fail "Expected object map keys")) (Object fields)
  let preservesKeys encode = all (\key -> encode (Key.toText key) == key) (KeyMap.keys fields)
      roundTrips = case (fromJSONKey @key, toJSONKey @key) of
        (FromJSONKeyCoerce, ToJSONKeyText encode _) -> preservesKeys (encode . coerce)
        (FromJSONKeyText decode, ToJSONKeyText encode _) -> preservesKeys (encode . decode)
        _ -> False
  pure (coerce (fmap fst entries), All (roundTrips && size entries == KeyMap.size fields) <> foldMap snd entries))

-- Autodocodec emits root-relative references even when it emits their
-- definitions inside properties or other subschemas.
type SchemaReferences = ([(Text, JSONSchema)], [Text])

collectDefinitions :: JSONSchema -> Writer SchemaReferences JSONSchema
collectDefinitions schema = case schema of
  ArraySchema item -> ArraySchema <$> collectDefinitions item
  MapSchema item -> MapSchema <$> collectDefinitions item
  ObjectSchema fields -> ObjectSchema <$> collectObjectDefinitions fields
  AnyOfSchema options -> AnyOfSchema <$> traverse collectDefinitions options
  OneOfSchema options -> OneOfSchema <$> traverse collectDefinitions options
  CommentSchema comment inner -> CommentSchema comment <$> collectDefinitions inner
  RefSchema name -> do
    tell ([], [name])
    pure schema
  WithDefSchema definitions inner -> do
    lifted <- traverse collectDefinitions definitions
    tell (Map.toList lifted, [])
    collectDefinitions inner
  _ -> pure schema

collectObjectDefinitions :: ObjectSchema -> Writer SchemaReferences ObjectSchema
collectObjectDefinitions schema = case schema of
  ObjectKeySchema key presence field comment ->
    (\lifted -> ObjectKeySchema key presence lifted comment) <$> collectDefinitions field
  ObjectAnySchema -> pure ObjectAnySchema
  ObjectAnyOfSchema options -> ObjectAnyOfSchema <$> traverse collectObjectDefinitions options
  ObjectOneOfSchema options -> ObjectOneOfSchema <$> traverse collectObjectDefinitions options
  ObjectAllOfSchema options -> ObjectAllOfSchema <$> traverse collectObjectDefinitions options
