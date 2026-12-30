{-# LANGUAGE CPP #-}
{-# LANGUAGE GeneralizedNewtypeDeriving #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}

module StructuredOutputSpec (spec) where

import Autodocodec
  ( Bounds (..), Codec (BimapCodec, EqCodec), HasCodec (..), JSONCodec, ObjectCodec, dimapCodec, discriminatedUnionCodec, disjointEitherCodec
  , eitherCodec, integerWithBoundsCodec
  , listCodec, literalTextCodec, mapCodec, mapToDecoder, mapToEncoder, named, object, optionalField', optionalFieldWith', parseJSONVia
  , requiredField', requiredFieldWith', scientificCodec, scientificWithBoundsCodec, toJSONViaCodec, (.=)
  )
#if MIN_VERSION_autodocodec(0,7,0)
import Autodocodec (StringBounds (..), textWithBoundsCodec)
#endif
import Autodocodec.Schema (jsonSchemaVia, validateAccordingTo)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Monad (foldM, forM_, guard, unless)
import Data.Aeson (FromJSONKey (..), FromJSONKeyFunction (FromJSONKeyText), ToJSONKey (..))
import qualified Data.Aeson as JSON
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Aeson.Types (Pair, parseEither, toJSONKeyText)
import Data.ByteString (ByteString)
import qualified Data.ByteString.Lazy as Lazy
import qualified Data.ByteString.Lazy.Char8 as Lazy8
import Data.Char (isAlphaNum, isAscii)
import Data.Foldable (toList)
import qualified Data.HashMap.Strict as HashMap
import Data.Int (Int64)
import Data.List (isInfixOf, isPrefixOf, sort)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Text.Encoding (decodeUtf8, encodeUtf8)
import qualified Data.Text.Lazy as LazyText
import Data.Time (Day, TimeOfDay (..), fromGregorian)
import Data.Word (Word64)
import Fixture
import qualified Ollama.Native.Client as Client
import Ollama.Native.Contracts
import Ollama.Native.Operations (prepareChat)
import StructuredOutput
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Process (readProcess, readProcessWithExitCode)
import System.Timeout (timeout)
import Test.Hspec

spec :: Spec
spec = describe "structured output recipe" $ do
  it "has both downstream grammar probes configured" $ do
    converter <- lookupEnv "OLLAMA_SCHEMA_TO_GRAMMAR"
    recognizer <- lookupEnv "OLLAMA_GBNF_ACCEPTS"
    case (converter, recognizer) of
      (Nothing, Nothing) -> pendingWith "Set both OLLAMA_SCHEMA_TO_GRAMMAR and OLLAMA_GBNF_ACCEPTS to run the downstream grammar checks"
      (Just _, Just _) -> pure ()
      _ -> expectationFailure "Set both downstream grammar probe variables together"

  it "uses the same renamed and optional keys for Aeson" $ do
    JSON.toJSON (Observation "cloud" Nothing) `shouldBe`
      JSON.object ["subject" JSON..= JSON.String "cloud"]
    JSON.toJSON (Observation "cloud" (Just "low")) `shouldBe`
      JSON.object ["subject" JSON..= JSON.String "cloud", "note" JSON..= JSON.String "low"]

  forM_ [("Chat", "/api/chat", chatObservation), ("Generate", "/api/generate", generateObservation)] $
    \(name, path, run) -> describe name $ do
      let respond status body = withReply path (`shouldBe` observationSchema) status body run
      it "sends the derived schema and decodes an omitted optional field" $
        respond 200 (envelope path "{\"subject\":\"cloud\"}")
          `shouldReturn` Right (Observation "cloud" Nothing)
      it "decodes a present optional field" $
        respond 200 (envelope path "{\"subject\":\"cloud\",\"note\":\"low\"}")
          `shouldReturn` Right (Observation "cloud" (Just "low"))
      it "reports an unsuccessful HTTP request as a Client error" $ do
        result <- respond 503 "{}"
        case result of
          Left (Client.StructuredRequestFailed problem) -> do
            Client.failure problem `shouldBe` Client.UnexpectedStatus 503
            Client.remoteOutcome problem `shouldBe` Client.ReceivedStatus 503
          other -> expectationFailure ("expected a request error, got " ++ show other)
      it "reports an invalid Ollama envelope as a Client error" $ do
        result <- respond 200 "{}"
        case result of
          Left (Client.StructuredRequestFailed problem) ->
            Client.failure problem `shouldBe` Client.ProtocolFailed Client.MalformedResponse
          other -> expectationFailure ("expected an envelope error, got " ++ show other)
      it "reports malformed generated JSON after a successful reply" $
        respond 200 (envelope path "not JSON") `shouldReturn` Left Client.StructuredContentDecodeFailed
      it "reports valid generated JSON that does not match the result type" $
        respond 200 (envelope path "{\"subject\":\"cloud\",\"note\":null}")
          `shouldReturn` Left Client.StructuredContentDecodeFailed

  forM_ [("/api/chat", runChat, runChat, runChat), ("/api/generate", runGenerate, runGenerate, runGenerate)] $
    \(path, runCount, runScalar, runArray) -> describe ("generated JSON from " ++ show path) $ do
      it "rejects duplicate decoded field names without echoing the generated content" $ do
        let payload = "{\"count\":1,\"cou\\u006et\":2,\"private\":\"secret\"}"
        withReply path (const (pure ())) 200 (envelope path payload) runCount
          `shouldReturn` (Left Client.StructuredContentDecodeFailed :: Either Client.StructuredOutputError SignedCount)
      it "rejects duplicates inside an ignored member nested in an array" $ do
        let payload = "{\"count\":1,\"ignored\":[{\"extra\":1,\"extra\":2}]}"
        withReply path (const (pure ())) 200 (envelope path payload) runCount
          `shouldReturn` Left Client.StructuredContentDecodeFailed
      it "decodes scalar JSON surrounded by JSON whitespace" $
        withReply path (const (pure ())) 200 (envelope path "\t\"cloud\" \r\n") runScalar
          `shouldReturn` Right ("cloud" :: Text)
      it "decodes array JSON" $
        withReply path (const (pure ())) 200 (envelope path "[true,false]") runArray
          `shouldReturn` Right [True, False]

  it "reports invalid schema ahead of closed admission, while valid schema reaches admission" $ do
    client <- Client.withClient Client.localConfig pure
    model <- fixtureModel
    runChat @WideCount client model `shouldReturn` Left Client.InvalidStructuredSchema
    result <- runChat @Observation client model
    case result of
      Left (Client.StructuredRequestFailed problem) -> do
        Client.failure problem `shouldBe` Client.ClientClosed
        Client.failurePhase problem `shouldBe` Client.Admission
        Client.remoteOutcome problem `shouldBe` Client.Unsent
      other -> expectationFailure ("expected closed admission, got " ++ show other)

  it "applies the overall deadline to the admitted HTTP call after schema preparation" $
    withHttp (\peer -> readRequest peer >> sendHeaders peer 200 [("Content-Length", "100")] >> waitForClose peer) $ \port -> do
      cfg <- localAt port >>= checked "structured timeout" . Client.setLimits
        Client.defaultLimits { Client.overallTimeoutMicros = 250000 }
      model <- fixtureModel
      result <- Client.withClient cfg $ \client -> runGenerate @Observation client model
      case result of
        Left (Client.StructuredRequestFailed problem) -> do
          Client.failure problem `shouldBe` Client.TimedOut Client.OverallDeadline
          Client.failurePhase problem `shouldBe` Client.ReadBody
          Client.remoteOutcome problem `shouldBe` Client.ReceivedStatus 200
        other -> expectationFailure ("expected admitted HTTP call to time out, got " ++ show other)

  it "rejects independently named incompatible definitions before dispatch" $ do
    let value = ConflictingNames "text" True
    parseEither (parseJSONVia (codec @ConflictingNames)) (toJSONViaCodec value) `shouldBe` Right value
    expectSchemaRejection (runChat @ConflictingNames)
    expectSchemaRejection (runGenerate @ConflictingNames)

  it "shares independently named identical definitions" $ do
    let path = "/api/chat"
        checkSchema schema = do
          first <- referencedDefinition schema ["properties", "first", "$ref"]
          second <- referencedDefinition schema ["properties", "second", "$ref"]
          first `shouldBe` second
          snd first `shouldBe` stringSchema
    withReply path checkSchema 200 (envelope path "{\"first\":\"cloud\",\"second\":\"sky\"}")
      runChat `shouldReturn` Right (SharedNames "cloud" "sky")

  forM_ [("/api/chat", runChat), ("/api/generate", runGenerate)] $ \(path, run) ->
    it ("resolves nested recursive schema references sent to " ++ show path) $
      withReply path checkTreeReferences 200
        (envelope path "{\"root\":{\"label\":\"oak\",\"child\":{\"label\":\"twig\"}}}") run
        `shouldReturn` Right (Grove (Tree "oak" (Just (Tree "twig" Nothing))))

  it "assigns distinct stable aliases when a codec name already looks like an alias" $ do
    let path = "/api/chat"
        value = MarkedGrove (Tree "oak" Nothing) (Marker "tag")
        checkSchema schema = do
          (treeAlias, treeSchema) <- referencedDefinition schema ["properties", "root", "$ref"]
          (markerAlias, markerSchema) <- referencedDefinition schema ["properties", "marker", "$ref"]
          (treeAlias, markerAlias) `shouldBe` ("def1x", "def2x")
          atKeys ["properties", "label"] treeSchema `shouldBe` Just stringSchema
          atKeys ["properties", "tag"] markerSchema `shouldBe` Just stringSchema
    withReply path checkSchema 200 (envelope path "{\"root\":{\"label\":\"oak\"},\"marker\":{\"tag\":\"tag\"}}")
      runChat `shouldReturn` Right value

  forM_ [("/api/chat", runChat), ("/api/generate", runGenerate)] $ \(path, run) ->
    it ("reserves ordinary property grammar rules before naming a recursive definition in " ++ show path) $ do
      let value = RuleCollision (Tree "oak" (Just (Tree "twig" Nothing)))
          content = decodeUtf8 (Lazy.toStrict (JSON.encode (toJSONViaCodec value)))
          checkSchema schema = do
            (alias, definition) <- referencedDefinition schema ["properties", "tree", "$ref"]
            alias `shouldBe` "def3x"
            atKeys ["properties", "child", "$ref"] definition `shouldBe` Just (JSON.String ("#/$defs/" <> alias))
            checkGrammar schema $ \grammar -> do
              let rule = "ref-defs-" ++ Text.unpack alias
              lines grammar `shouldContain` ["tree ::= " ++ rule]
              lines grammar `shouldContain` [rule ++ "-child ::= " ++ rule]
      withReply path checkSchema 200 (envelope path content) run `shouldReturn` Right value

  forM_ [("Chat", "/api/chat", runChat @WideCount, runChat),
         ("Generate", "/api/generate", runGenerate @WideCount, runGenerate)] $
    \(name, path, wide, bounded) -> describe (name ++ " with Word64") $ do
      it "rejects an out-of-range schema bound before dispatch" $
        expectSchemaRejection wide
      it "converts a supported bounded field and decodes a multi-digit value" $ do
        let checkSchema schema = do
              atKeys ["properties", "count"] schema `shouldBe` Just (JSON.object
                ["type" JSON..= JSON.String "integer", "minimum" JSON..= (0 :: Int), "maximum" JSON..= (99999 :: Int)])
              checkGrammar schema $ \grammar ->
                filter ("count ::= " `isPrefixOf`) (lines grammar)
                  `shouldSatisfy` any ("[1-8] [0-9]{4}" `isInfixOf`)
        withReply path checkSchema 200 (envelope path "{\"count\":12345}") bounded
          `shouldReturn` Right (BoundedCount 12345)

  forM_ [("/api/chat", runChat), ("/api/generate", runGenerate)] $ \(path, run) ->
    it ("keeps the object as the grammar root for an empty key in " ++ show path) $ do
      let payload = "{\"\":\"cloud\"}"
          checkSchema schema = do
            (_, body) <- referencedDefinition schema ["$ref"]
            atKeys ["required"] body `shouldBe` Just (JSON.toJSON ["" :: Text])
            atKeys ["properties", ""] body `shouldBe` Just stringSchema
            checkGrammarValues schema [payload] ["\"cloud\""]
      withReply path checkSchema 200 (envelope path (Text.pack payload)) run
        `shouldReturn` Right (EmptyKey "cloud")

  forM_ [("/api/chat", runChat), ("/api/generate", runGenerate)] $ \(path, run) ->
    it ("keeps the root alias and a colliding property distinct in " ++ show path) $ do
      let payload = "{\"\":\"cloud\",\"ref-defs-rootx\":true}"
          checkSchema schema = do
            (alias, body) <- referencedDefinition schema ["$ref"]
            alias `shouldNotBe` "rootx"
            atKeys ["properties", ""] body `shouldBe` Just stringSchema
            atKeys ["properties", "ref-defs-rootx"] body `shouldBe`
              Just (JSON.object ["type" JSON..= JSON.String "boolean"])
            checkGrammarValues schema [payload]
              ["\"cloud\"", "{\"\":\"cloud\",\"ref-defs-rootx\":\"true\"}"]
      withReply path checkSchema 200 (envelope path (Text.pack payload)) run
        `shouldReturn` Right (EmptyKeyCollision "cloud" True)

  forM_ [("Chat", "/api/chat", runChat, runChat, runChat),
         ("Generate", "/api/generate", runGenerate, runGenerate, runGenerate)] $
    \(name, path, signed, capped, tight) -> describe (name ++ " with large integer bounds") $ do
      let lo = toInteger (minBound :: Int64)
          hi = toInteger (maxBound :: Int64)
      it "preserves the full Int64 range" $
        checkCountReply path signed (SignedCount minBound)
          [lo, lo + 1, lo + 2, 0, 10000000000000000, hi - 1, hi] [lo - 1, hi + 1]
      it "preserves a nonnegative range up to the signed maximum" $
        checkCountReply path capped (CappedCount hi) [0, 10000000000000000, hi - 1, hi] [-1, hi + 1]
      it "preserves a two-value range at the signed maximum" $
        checkCountReply path tight (TightCount hi) [hi - 1, hi] [hi - 2, hi + 1]

  forM_ [("minimum 100", expectSchemaRejection (runChat @Minimum100), expectSchemaRejection (runGenerate @Minimum100)),
         ("minimum 1010", expectSchemaRejection (runChat @Minimum1010), expectSchemaRejection (runGenerate @Minimum1010)),
         ("maximum -100", expectSchemaRejection (runChat @MaximumNeg100), expectSchemaRejection (runGenerate @MaximumNeg100))] $
    \(bound, chat, generate) -> do
      it ("rejects one-sided " ++ bound ++ " before dispatching Chat") chat
      it ("rejects one-sided " ++ bound ++ " before dispatching Generate") generate

  forM_ [("/api/chat", runChat), ("/api/generate", runGenerate)] $ \(path, run) ->
    it ("keeps unbounded Integer available in " ++ show path) $
      withReply path (`shouldBe` JSON.object ["type" JSON..= JSON.String "integer"]) 200 (envelope path "12345") run
        `shouldReturn` Right (12345 :: Integer)

  it "shows the pinned grammar admitting values below and above fractional bounds" $ do
    let schema = JSON.toJSON (jsonSchemaVia (codec @BoundedReading))
    atKeys ["properties", "reading", "minimum"] schema `shouldBe` Just (JSON.Number 1.5)
    atKeys ["properties", "reading", "maximum"] schema `shouldBe` Just (JSON.Number 2.5)
    checkGrammarValues schema
      ["{\"reading\":2.0}", "{\"reading\":1.0}", "{\"reading\":7.5}"] ["{\"reading\":true}"]

  forM_ [("Chat", "/api/chat", runChat @BoundedReading, runChat @CheckedReading),
         ("Generate", "/api/generate", runGenerate @BoundedReading, runGenerate @CheckedReading)] $
    \(name, path, bounded, checkedReading) -> describe (name ++ " with fractional numbers") $ do
      it "rejects a bounded number schema before dispatch" $
        expectSchemaRejection bounded
      it "sends an unbounded number schema and applies the final codec validation" $ do
        let respond payload = withReply path
              (`shouldBe` JSON.object ["type" JSON..= JSON.String "number"])
              200 (envelope path payload) checkedReading
        respond "2.0" `shouldReturn` Right (CheckedReading 2)
        respond "1.0" `shouldReturn` Left Client.StructuredContentDecodeFailed
        respond "7.5" `shouldReturn` Left Client.StructuredContentDecodeFailed

#if MIN_VERSION_autodocodec(0,7,0)
  it "rejects a bounded string nested in a Chat schema before dispatch" $
    expectSchemaRejection (runChat @BoundedText)
  it "rejects a bounded string nested in a Generate schema before dispatch" $
    expectSchemaRejection (runGenerate @BoundedText)
  it "rejects a string bound hidden by a literal schema before dispatch" $
    expectSchemaRejection (runChat @BoundedLiteral)
  it "rejects an invalid literal hidden behind compatible reference names" $
    expectSchemaRejection (runGenerate @NamedBoundedLiteral)
  it "advertises only the exact value of a valid bounded literal" $ do
    let checkSchema = (`shouldBe` JSON.object ["const" JSON..= JSON.String "ok"])
    withReply "/api/chat" checkSchema 200 (envelope "/api/chat" "\"ok\"") (runChat @ValidBoundedLiteral)
      `shouldReturn` Right (ValidBoundedLiteral "ok")
#endif

  forM_ [("Chat", "/api/chat", runChat), ("Generate", "/api/generate", runGenerate)] $
    \(name, path, run) -> describe (name ++ " with disjoint codecs") $ do
      let variants = [("date", Left (fromGregorian 2026 12 9)), ("time of day", Right (TimeOfDay 12 34 56))]
      forM_ variants $ \(variant, choice) -> it ("advertises a schema that accepts the encoded " ++ variant) $ do
        let expected = CalendarValue choice
            encoded = toJSONViaCodec expected
        withReply path (schemaAccepts encoded) 200 (envelope path (decodeUtf8 (Lazy.toStrict (JSON.encode encoded)))) run
          `shouldReturn` Right expected

  it "retains the decoder's disjoint check for an object matching both schema branches" $ do
    let path = "/api/chat"
        value = JSON.object ["day" JSON..= JSON.String "2026-12-09", "time" JSON..= JSON.String "12:34:56"]
    withReply path (schemaAccepts value) 200 (envelope path (decodeUtf8 (Lazy.toStrict (JSON.encode value))))
      (runChat @CalendarObject) `shouldReturn` Left Client.StructuredContentDecodeFailed

  forM_ [("/api/chat", runChat), ("/api/generate", runGenerate)] $ \(path, run) ->
    it ("sends unique required keys and the discriminator constraint to " ++ show path) $ do
      let expected = Entry "a"
          value = toJSONViaCodec expected
      withReply path (\schema -> checkEntryBranch schema >> schemaAccepts value schema) 200
        (envelope path (decodeUtf8 (Lazy.toStrict (JSON.encode value)))) run `shouldReturn` Right expected

  it "normalizes required keys in nested properties, array items and named definitions" $ do
    let path = "/api/generate"
        expected = EntryBatch [Entry "a"] [Entry "b"]
        value = toJSONViaCodec expected
        checkSchema schema = do
          inline <- require "inline item schema" (atKeys ["properties", "inline", "items"] schema)
          checkEntryBranch inline
          (_, definition) <- referencedDefinition schema ["properties", "named", "items", "$ref"]
          checkEntryBranch definition
          schemaAccepts value schema
    withReply path checkSchema 200 (envelope path (decodeUtf8 (Lazy.toStrict (JSON.encode value))))
      runGenerate `shouldReturn` Right expected

  it "preserves duplicate entries in a literal object's required field" $ do
    let path = "/api/chat"
        checkSchema schema = atKeys ["const"] schema `shouldBe` Just literalObject
    withReply path checkSchema 200 (envelope path (decodeUtf8 (Lazy.toStrict (JSON.encode literalObject))))
      runChat `shouldReturn` Right (LiteralObject literalObject)

  forM_ [("Chat", "/api/chat", runChat, runChat), ("Generate", "/api/generate", runGenerate, runGenerate)] $
    \(name, path, literalFirst, literalLast) -> describe (name ++ " with repeated property checks") $ do
      it "keeps both checks when the literal comes first" $
        checkCircleReply path literalFirst Circle
      it "keeps both checks when the literal comes last" $
        checkCircleReply path literalLast ReorderedCircle

  it "rejects unrepresentable property intersections before dispatching Chat" $
    expectSchemaRejection (runChat @ConflictingKind)

  it "rejects unrepresentable property intersections before dispatching Generate" $
    expectSchemaRejection (runGenerate @ConflictingKind)

  it "rejects a fractional literal checked as an integer before dispatch" $
    expectSchemaRejection (runChat @FractionalKind)

  it "uses a definite literal match beside an incompatible named alternative" $ do
    let path = "/api/chat"
    withReply path (\schema -> atKeys ["properties", "kind", "const"] schema
      `shouldBe` Just (JSON.String "circle")) 200 (envelope path "{\"kind\":\"circle\"}")
      runChat `shouldReturn` Right LiteralUnion

  forM_ [("/api/chat", runChat @LiteralDisjointUnion), ("/api/generate", runGenerate @LiteralDisjointUnion)] $
    \(path, run) -> it ("rules out a named branch in a disjoint union for " ++ show path) $
      withReply path (\schema -> atKeys ["properties", "kind", "const"] schema
        `shouldBe` Just (JSON.String "circle")) 200 (envelope path "{\"kind\":\"circle\"}")
        run `shouldReturn` Right LiteralDisjointUnion

  it "preserves exclusivity when collecting definitions from an object union" $ do
    parseEither (parseJSONVia (codec @LiteralObjectUnion))
      (JSON.object ["choice" JSON..= overlappingObject]) `shouldSatisfy` either (const True) (const False)
    expectSchemaRejection (runChat @LiteralObjectUnion)
    expectSchemaRejection (runGenerate @LiteralObjectUnion)

  forM_ [("/api/chat", runChat @NestedValueUnion, runChat @NestedObjectUnion),
         ("/api/generate", runGenerate @NestedValueUnion, runGenerate @NestedObjectUnion)] $
    \(path, runValue, runObject) -> describe ("nested disjoint literal checks for " ++ show path) $ do
      it "selects the outer value alternative when the inner union fails" $ do
        let payload = "{\"kind\":\"circle\"}"
            checkSchema schema = atKeys ["properties", "kind", "const"] schema
              `shouldBe` Just (JSON.String "circle")
        withReply path checkSchema 200 (envelope path payload) runValue
          `shouldReturn` Right NestedValueUnion

      it "selects the outer object alternative when the inner union fails" $ do
        let payload = "{\"choice\":{\"kind\":\"circle\"}}"
            checkSchema schema = atKeys ["properties", "choice", "const"] schema
              `shouldBe` Just circleObject
        withReply path checkSchema 200 (envelope path payload) runObject
          `shouldReturn` Right NestedObjectUnion

  forM_ [("/api/chat", runChat @NestedDateUnion, runChat @AmbiguousDateUnion, runChat @CyclicLiteralUnion),
         ("/api/generate", runGenerate @NestedDateUnion, runGenerate @AmbiguousDateUnion,
          runGenerate @CyclicLiteralUnion)] $
    \(path, runDate, runAmbiguous, runCyclic) -> describe ("nested literal proofs for " ++ show path) $ do
      it "selects an inner date alternative using the codec's parser" $ do
        let payload = "{\"kind\":\"2026-12-09\"}"
            checkSchema schema = atKeys ["properties", "kind", "const"] schema
              `shouldBe` Just (JSON.String "2026-12-09")
        withReply path checkSchema 200 (envelope path payload) runDate
          `shouldReturn` Right NestedDateUnion

      it "rejects a date that matches both the inner date codec and the outer literal" $
        expectSchemaRejection runAmbiguous

      it "rejects a disjoint literal proof that revisits a reference on the same input" $
        timeout 2000000 (expectSchemaRejection runCyclic) `shouldReturn` Just ()

  forM_ [ ("/api/chat", runChat @CyclicOrderedLiteral, runChat @CyclicObjectLiteral, runChat @MissingFirstLiteral)
        , ("/api/generate", runGenerate @CyclicOrderedLiteral, runGenerate @CyclicObjectLiteral,
           runGenerate @MissingFirstLiteral) ] $
    \(path, runOrdered, runObject, runMissingFirst) -> describe ("recursive literal check order for " ++ show path) $ do
      it "rejects a cycle in a disjoint choice before checking an ordered fallback" $
        timeout 2000000 (expectSchemaRejection runOrdered) `shouldReturn` Just ()

      it "rejects a cycle reached before a missing field in the same object" $
        timeout 2000000 (expectSchemaRejection runObject) `shouldReturn` Just ()

      it "selects the fallback if a missing field prevents reaching the cycle" $ do
        let payload = "{\"choice\":{\"token\":\"circle\"}}"
            checkSchema schema = atKeys ["properties", "choice", "const"] schema `shouldBe` Just tokenObject
        timeout 2000000 (withReply path checkSchema 200 (envelope path payload) runMissingFirst)
          `shouldReturn` Just (Right MissingFirstLiteral)

  forM_ [("/api/chat", runChat @DateWithNamedAlternative, runChat @DateWithNamedItems,
          runChat @AmbiguousDateWithNamedItems, runChat @ImpossibleDateWithNamedAlternative),
         ("/api/generate", runGenerate @DateWithNamedAlternative, runGenerate @DateWithNamedItems,
          runGenerate @AmbiguousDateWithNamedItems, runGenerate @ImpossibleDateWithNamedAlternative)] $
    \(path, runNamed, runItems, runAmbiguous, runImpossible) ->
      describe ("mixed literal proofs for " ++ show path) $ do
        let payload = "{\"kind\":\"2026-12-09\"}"
            checkDate schema = atKeys ["properties", "kind", "const"] schema
              `shouldBe` Just (JSON.String "2026-12-09")
        it "proves an exact date beside a named Boolean alternative" $
          withReply path checkDate 200 (envelope path payload) runNamed
            `shouldReturn` Right DateWithNamedAlternative

        it "rules out an array branch and preserves a shared named definition" $ do
          let checkSchema schema = do
                checkDate schema
                (flags, _) <- referencedDefinition schema ["properties", "flags", "$ref"]
                (_, item) <- referencedDefinition schema ["$defs", flags, "items", "$ref"]
                atKeys ["type"] item `shouldBe` Just (JSON.String "boolean")
          withReply path checkSchema 200 (envelope path "{\"kind\":\"2026-12-09\",\"flags\":[true]}") runItems
            `shouldReturn` Right (DateWithNamedItems [True])

        it "rejects a date that matches both disjoint branches before dispatch" $
          expectSchemaRejection runAmbiguous

        it "rejects a literal that neither branch accepts before dispatch" $
          expectSchemaRejection runImpossible

  it "keeps nested disjoint value alternatives flat on the wire" $ do
    let path = "/api/chat"
        checkSchema schema = do
          alternatives <- require "wire anyOf" (atKeys ["anyOf"] schema)
          case alternatives of
            JSON.Array options -> map (atKeys ["type"]) (toList options)
              `shouldBe` map (Just . JSON.String) ["string", "string", "boolean"]
            other -> expectationFailure ("expected an alternatives array, got " ++ show other)
          atKeys ["oneOf"] schema `shouldBe` Nothing
    withReply path checkSchema 200 (envelope path "true") (runChat @NestedWireUnion)
      `shouldReturn` Right (NestedWireUnion (Right True))

  it "discards an unsatisfiable branch when an enclosing literal selects its sibling" $ do
    let path = "/api/generate"
        checkSchema schema = atKeys ["properties", "choice", "const"] schema
          `shouldBe` Just circleObject
    withReply path checkSchema 200 (envelope path "{\"choice\":{\"kind\":\"circle\"}}")
      (runGenerate @LiteralWithImpossibleBranch) `shouldReturn` Right LiteralWithImpossibleBranch

  forM_ [("/api/chat", runChat @DateWithDiscardedDefinition, runChat @DateWithLiveDefinition),
         ("/api/generate", runGenerate @DateWithDiscardedDefinition, runGenerate @DateWithLiveDefinition)] $
    \(path, runDiscarded, runLive) -> describe ("definition reachability for " ++ show path) $ do
      it "discards an unsatisfiable definition after the literal selects another branch" $ do
        let checkSchema schema = do
              atKeys ["properties", "kind", "const"] schema `shouldBe` Just (JSON.String "2026-12-09")
              atKeys ["$defs"] schema `shouldBe` Nothing
        withReply path checkSchema 200 (envelope path "{\"kind\":\"2026-12-09\"}") runDiscarded
          `shouldReturn` Right DateWithDiscardedDefinition

      it "rejects the same definition when a sibling field still references it" $
        expectSchemaRejection runLive

  forM_ [("/api/chat", runChat @CanonicalMapLiteral, runChat @AliasingMapLiteral,
          runChat @AmbiguousMapLiteral, runChat @MixedMapLiteral),
         ("/api/generate", runGenerate @CanonicalMapLiteral, runGenerate @AliasingMapLiteral,
          runGenerate @AmbiguousMapLiteral, runGenerate @MixedMapLiteral)] $
    \(path, runCanonical, runAliasing, runAmbiguous, runMixed) ->
      describe ("map key validity in literal proofs for " ++ show path) $ do
        it "advertises and decodes a literal with canonical map keys" $ do
          let checkSchema schema =
                atKeys ["properties", "choice", "const"] schema `shouldBe` Just (mapLiteral "sky")
          withReply path checkSchema 200 (envelope path "{\"choice\":{\"sky\":\"cloud\"}}") runCanonical
            `shouldReturn` Right CanonicalMapLiteral

        it "rejects an alias in the selected branch without choosing the fallback" $
          expectSchemaRejection runAliasing

        it "counts a branch with aliasing keys when testing disjointness" $
          expectSchemaRejection runAmbiguous

        it "checks map keys even when the map value codec contains a reference" $
          expectSchemaRejection runMixed

  forM_ [("/api/chat", runChat @NamedTextMapLiteral, runChat @NamedMapFallbackLiteral, runChat @RecursiveLiteral),
         ("/api/generate", runGenerate @NamedTextMapLiteral, runGenerate @NamedMapFallbackLiteral,
          runGenerate @RecursiveLiteral)] $ \(path, runMap, runFallback, runRecursive) ->
    describe ("named literal branches for " ++ show path) $ do
      let reply literal run =
            let payload = decodeUtf8 (Lazy.toStrict (JSON.encode (JSON.object ["choice" JSON..= literal])))
                checkSchema schema = atKeys ["properties", "choice", "const"] schema `shouldBe` Just literal
            in withReply path checkSchema 200 (envelope path payload) run
      it "keeps the canonical object in the preferred named Text map" $
        reply (mapLiteral "sky") runMap `shouldReturn` Right (NamedTextMapLiteral (Map.singleton "sky" "cloud"))

      it "selects the fallback for a string that cannot decode as the named map" $
        reply (JSON.String "cloud") runFallback `shouldReturn` Right (NamedMapFallbackLiteral "cloud")

      it "follows a recursive reference on a smaller input" $
        reply (toJSONViaCodec literalTree) runRecursive `shouldReturn` Right (RecursiveLiteral literalTree)

  it "rejects a value-key map before dispatching Chat" $
    expectSchemaRejection (runChat @(Map.Map (Int, Int) Text))

  it "rejects a nested value-key map before dispatching Generate" $
    expectSchemaRejection (runGenerate @(Map.Map Text (Map.Map (Int, Int) Text)))

  it "requires an explicit schema for constrained object keys with aliasing spellings" $ do
    let decodeMap = JSON.eitherDecodeStrict' @(Map.Map Int Int)
    decodeMap "{\"1\":7}" `shouldBe` Right (Map.singleton 1 7)
    decodeMap "{\"one\":7}" `shouldSatisfy` either (const True) (const False)
    fmap Map.size (decodeMap "{\"1\":7,\"01\":8}") `shouldBe` Right 1
    expectSchemaRejection (runChat @(Map.Map Int Int))
    expectSchemaRejection (runGenerate @(Map.Map Text (HashMap.HashMap Int Int)))

  it "advertises an object for text-key maps and decodes that representation" $ do
    let path = "/api/chat"
        schema = JSON.object ["type" JSON..= JSON.String "object", "additionalProperties" JSON..= stringSchema]
    withReply path (`shouldBe` schema) 200 (envelope path "{\"sky\":\"cloud\"}")
      (runChat @(Map.Map Text Text)) `shouldReturn` Right (Map.singleton "sky" "cloud")

  it "preserves distinct String and lazy Text keys" $ do
    let schema = JSON.object ["type" JSON..= JSON.String "object", "additionalProperties" JSON..= stringSchema]
        payload = "{\"\":\"empty\",\"1\":\"one\",\"01\":\"zero one\",\"🌦\":\"sky\"}"
        values = [("", "empty"), ("1", "one"), ("01", "zero one"), ("🌦", "sky")]
        reply path = withReply path (`shouldBe` schema) 200 (envelope path payload)
    reply "/api/chat" (runChat @(Map.Map String Text)) `shouldReturn` Right (Map.fromList values)
    reply "/api/generate" (runGenerate @(HashMap.HashMap LazyText.Text Text))
      `shouldReturn` Right (HashMap.fromList [(LazyText.pack key, value) | (key, value) <- values])

  it "checks nested total text decoders for aliases before building the map" $ do
    let path = "/api/generate"
        reply payload = withReply path (const (pure ())) 200 (envelope path payload)
          (runGenerate @(Map.Map Text (Map.Map FoldedKey Text)))
    reply "{\"outer\":{\"sky\":\"cloud\"}}"
      `shouldReturn` Right (Map.singleton "outer" (Map.singleton (FoldedKey "sky") "cloud"))
    reply "{\"outer\":{\"sky\":\"cloud\",\"SKY\":\"rain\"}}"
      `shouldReturn` Left Client.StructuredContentDecodeFailed

  it "rejects equal map keys even when each key round-trips its spelling" $ do
    let path = "/api/chat"
        reply payload = withReply path (const (pure ())) 200 (envelope path payload)
          (runChat @(Map.Map CaseInsensitiveKey Text))
    reply "{\"SKY\":\"cloud\"}" `shouldReturn` Right (Map.singleton (CaseInsensitiveKey "SKY") "cloud")
    reply "{\"sky\":\"cloud\",\"SKY\":\"rain\"}" `shouldReturn` Left Client.StructuredContentDecodeFailed

  forM_ [("/api/chat", runChat @OrderedMaps, runChat @DisjointMaps),
         ("/api/generate", runGenerate @OrderedMaps, runGenerate @DisjointMaps)] $
    \(path, ordered, disjoint) -> describe ("map keys in codec unions for " ++ show path) $ do
      let reply text = withReply path (const (pure ())) 200 (envelope path text)
      it "rejects invalid keys in the preferred branch and preserves a genuine fallback" $ do
        reply "{\"sky\":\"cloud\",\"SKY\":\"cloud\"}" ordered
          `shouldReturn` Left Client.StructuredContentDecodeFailed
        reply "{\"sky\":\"cloud\"}" ordered
          `shouldReturn` Right (OrderedMaps (Left (Map.singleton (FoldedKey "sky") "cloud")))
        reply "{\"SKY\":\"rain\"}" ordered
          `shouldReturn` Right (OrderedMaps (Right (Map.singleton "SKY" "rain")))

      it "checks disjointness before rejecting a branch's invalid keys" $ do
        reply "{\"maps\":{\"sky\":\"cloud\",\"SKY\":\"cloud\"}}" disjoint
          `shouldReturn` Left Client.StructuredContentDecodeFailed
        reply "{\"maps\":{\"SKY\":\"rain\"}}" disjoint
          `shouldReturn` Right (DisjointMaps (Right (Map.singleton "SKY" "rain")))

  it "accepts a caller-supplied array schema for a value-key map" $ do
    let path = "/api/chat"
        schema = JSON.object ["type" JSON..= JSON.String "array"]
        reply = envelope path "[[[1,2],\"cloud\"]]"
    value <- withReply path (`shouldBe` schema) 200 reply $ \client model -> do
      checkedSchema <- checked "caller-supplied schema object" (validateObject (Lazy.toStrict (JSON.encode schema)))
      let inference = defaultInferenceOptions { inferenceFormat = Just (SchemaFormat checkedSchema) }
          options = defaultChatOptions { chatInferenceOptions = inference }
          input = chatInput model [userMessage "Describe the sky"] options
      result <- checked "request with explicit schema" =<< Client.runSingle client (prepareChat ConfiguredServer input)
      let content = chatContent (finalMessage result)
      checked "decode tuple-key map" (JSON.eitherDecodeStrict' @(Map.Map (Int, Int) Text) (encodeUtf8 content))
    value `shouldBe` Map.singleton (1, 2) "cloud"

  it "sends an explicit schema for runtime-selected fields" $ do
    let path = "/api/chat"
        schema = objectSchema ["color" JSON..= stringSchema] ["color"]
    withReply path (`shouldBe` schema) 200 (envelope path "{\"color\":\"grey\"}")
      (\client model -> chatSelectedFields client model ["color"])
      `shouldReturn` Right (KeyMap.singleton "color" (JSON.String "grey"))

runChat :: HasCodec a => Client.Client -> Model -> IO (Either Client.StructuredOutputError a)
runChat client model = Client.runStructuredChat client ConfiguredServer (helloInput model)

runGenerate :: HasCodec a => Client.Client -> Model -> IO (Either Client.StructuredOutputError a)
runGenerate client model = Client.runStructuredGenerate client ConfiguredServer
  (generateInput model "Say hello" "" defaultGenerateOptions)

expectSchemaRejection :: (Eq a, Show a) => (Client.Client -> Model -> IO (Either Client.StructuredOutputError a))
  -> Expectation
expectSchemaRejection run =
  withHttp (\peer -> readRequest peer >> fail "unsupported schema reached the wire") $ \port -> do
    cfg <- localAt port
    model <- fixtureModel
    Client.withClient cfg $ \client ->
      run client model `shouldReturn` Left Client.InvalidStructuredSchema

data Tree = Tree { treeLabel :: Text, treeChild :: Maybe Tree }
  deriving (Eq, Show)

instance HasCodec Tree where
  codec = named "Tree/~%" $ object "Tree" $
    Tree <$> requiredField' "label" .= treeLabel <*> optionalField' "child" .= treeChild

newtype Grove = Grove { groveRoot :: Tree }
  deriving (Eq, Show)

instance HasCodec Grove where
  codec = object "Grove" (Grove <$> requiredField' "root" .= groveRoot)

newtype Marker = Marker { markerTag :: Text } deriving (Eq, Show)

instance HasCodec Marker where
  codec = named "def1" $ object "Marker" (Marker <$> requiredField' "tag" .= markerTag)

data MarkedGrove = MarkedGrove { markedRoot :: Tree, groveMarker :: Marker } deriving (Eq, Show)

instance HasCodec MarkedGrove where
  codec = object "Marked Grove" $
    MarkedGrove <$> requiredField' "root" .= markedRoot <*> requiredField' "marker" .= groveMarker

data ConflictingNames = ConflictingNames Text Bool deriving (Eq, Show)

instance HasCodec ConflictingNames where
  codec = object "Conflicting definitions" $
    ConflictingNames <$> requiredFieldWith' "first" (named "Shared" codec) .= (\(ConflictingNames text _) -> text)
                     <*> requiredFieldWith' "second" (named "Shared" codec) .= (\(ConflictingNames _ flag) -> flag)

data SharedNames = SharedNames Text Text deriving (Eq, Show)

instance HasCodec SharedNames where
  codec = object "Identical definitions" $
    SharedNames <$> requiredFieldWith' "first" (named "Shared" codec) .= (\(SharedNames first _) -> first)
                <*> requiredFieldWith' "second" (named "Shared" codec) .= (\(SharedNames _ second) -> second)

newtype RuleCollision = RuleCollision { ruleTree :: Tree } deriving (Eq, Show)

instance HasCodec RuleCollision where
  codec = object "Rule collision" $
    RuleCollision <$> requiredField' "tree" .= ruleTree
                  <* (requiredFieldWith' "ref-defs-def1" detail .= const True)
                  <* (requiredFieldWith' "ref.defs.def1x" detail .= const True)
                  <* (requiredFieldWith' "ref" nested .= const True)
    where
      detail = object "Detail" (requiredField' "unrelated" .= id)
      nested = object "Reference prefix" $
        requiredFieldWith' "defs" (object "Definitions" (requiredFieldWith' "def2x" detail .= id)) .= id

newtype WideCount = WideCount { wideCount :: Word64 } deriving (Eq, Show)

instance HasCodec WideCount where
  codec = object "Wide count" (WideCount <$> requiredField' "count" .= wideCount)

newtype BoundedReading = BoundedReading { readingValue :: Double } deriving (Eq, Show)

instance HasCodec BoundedReading where
  codec = object "Bounded reading" $
    BoundedReading <$> requiredFieldWith' "reading" reading .= readingValue
    where
      reading = dimapCodec realToFrac realToFrac (scientificWithBoundsCodec (Bounds (Just 1.5) (Just 2.5)))

newtype CheckedReading = CheckedReading Double deriving (Eq, Show)

instance HasCodec CheckedReading where
  codec = BimapCodec decode encode scientificCodec
    where
      decode value
        | 1.5 <= value && value <= 2.5 = Right (CheckedReading (realToFrac value))
        | otherwise = Left "Reading outside the supported range"
      encode (CheckedReading value) = realToFrac value

#if MIN_VERSION_autodocodec(0,7,0)
newtype BoundedText = BoundedText { boundedText :: Text } deriving (Eq, Show)

instance HasCodec BoundedText where
  codec = object "Bounded text" $
    BoundedText <$> requiredFieldWith' "label" twoCharacters .= boundedText

newtype BoundedLiteral = BoundedLiteral Text deriving (Eq, Show)

instance HasCodec BoundedLiteral where
  codec = dimapCodec BoundedLiteral (\(BoundedLiteral value) -> value) (EqCodec "😀" twoCharacters)

newtype NamedBoundedLiteral = NamedBoundedLiteral Text deriving (Eq, Show)

instance HasCodec NamedBoundedLiteral where
  codec = dimapCodec NamedBoundedLiteral (\(NamedBoundedLiteral value) -> value) $
    named "Literal" (fixed (named "Literal" (fixed twoCharacters)))
    where
      fixed :: JSONCodec Text -> JSONCodec Text
      fixed = EqCodec "😀"

newtype ValidBoundedLiteral = ValidBoundedLiteral Text deriving (Eq, Show)

instance HasCodec ValidBoundedLiteral where
  codec = dimapCodec ValidBoundedLiteral (\(ValidBoundedLiteral value) -> value) (EqCodec "ok" twoCharacters)

twoCharacters :: JSONCodec Text
twoCharacters = textWithBoundsCodec (StringBounds (Just 2) (Just 2))
#endif

newtype BoundedCount = BoundedCount { boundedCount :: Word64 } deriving (Eq, Show)

instance HasCodec BoundedCount where
  codec = object "Bounded count" (BoundedCount <$> requiredFieldWith' "count" countCodec .= boundedCount)
    where
      countCodec = dimapCodec fromInteger toInteger (integerWithBoundsCodec (Bounds (Just 0) (Just 99999)))

newtype EmptyKey = EmptyKey { emptyKeyValue :: Text } deriving (Eq, Show)

instance HasCodec EmptyKey where
  codec = object "Empty key" (EmptyKey <$> requiredField' "" .= emptyKeyValue)

data EmptyKeyCollision = EmptyKeyCollision Text Bool deriving (Eq, Show)

instance HasCodec EmptyKeyCollision where
  codec = object "Empty key with collision" $
    EmptyKeyCollision <$> requiredField' "" .= (\(EmptyKeyCollision text _) -> text)
                      <*> requiredField' "ref-defs-rootx" .= (\(EmptyKeyCollision _ flag) -> flag)

newtype SignedCount = SignedCount { signedCountValue :: Int64 } deriving (Eq, Show)

instance HasCodec SignedCount where
  codec = object "Signed count" (SignedCount <$> requiredField' "count" .= signedCountValue)

newtype CappedCount = CappedCount { cappedCountValue :: Integer } deriving (Eq, Show)

instance HasCodec CappedCount where
  codec = object "Capped count" $
    CappedCount <$> requiredFieldWith' "count" (integerWithBoundsCodec (Bounds (Just 0) (Just signedMaximum)))
                .= cappedCountValue

newtype TightCount = TightCount { tightCountValue :: Integer } deriving (Eq, Show)

instance HasCodec TightCount where
  codec = object "Tight count" $
    TightCount <$> requiredFieldWith' "count" (integerWithBoundsCodec (Bounds (Just (signedMaximum - 1)) (Just signedMaximum)))
               .= tightCountValue

newtype Minimum100 = Minimum100 { minimum100Value :: Integer } deriving (Eq, Show)

instance HasCodec Minimum100 where
  codec = object "Minimum 100" $
    Minimum100 <$> requiredFieldWith' "count" (integerWithBoundsCodec (Bounds (Just 100) Nothing)) .= minimum100Value

newtype Minimum1010 = Minimum1010 { minimum1010Value :: Integer } deriving (Eq, Show)

instance HasCodec Minimum1010 where
  codec = object "Minimum 1010" $
    Minimum1010 <$> requiredFieldWith' "count" (integerWithBoundsCodec (Bounds (Just 1010) Nothing)) .= minimum1010Value

newtype MaximumNeg100 = MaximumNeg100 { maximumNeg100Value :: Integer } deriving (Eq, Show)

instance HasCodec MaximumNeg100 where
  codec = object "Maximum -100" $
    MaximumNeg100 <$> requiredFieldWith' "count" (integerWithBoundsCodec (Bounds Nothing (Just (-100))))
                  .= maximumNeg100Value

signedMaximum :: Integer
signedMaximum = toInteger (maxBound :: Int64)

newtype CalendarValue = CalendarValue { calendarValue :: Either Day TimeOfDay }
  deriving (Eq, Show)

instance HasCodec CalendarValue where
  codec = dimapCodec CalendarValue calendarValue (disjointEitherCodec codec codec)

newtype CalendarObject = CalendarObject { calendarObject :: Either Day TimeOfDay }
  deriving (Eq, Show)

instance HasCodec CalendarObject where
  codec = object "CalendarObject" $
    CalendarObject <$> disjointEitherCodec (requiredField' "day") (requiredField' "time") .= calendarObject

newtype Entry = Entry Text deriving (Eq, Show)

instance HasCodec Entry where
  codec = object "Entry" $ discriminatedUnionCodec "kind" encodeBranch $
    HashMap.singleton "entry" ("Entry", mapToDecoder Entry decodeBranch)
    where
      encodeBranch (Entry value) = ("entry", mapToEncoder value (requiredField' "id"))
      decodeBranch = requiredFieldWith' "kind" (literalTextCodec "entry") *> requiredField' "id"

data EntryBatch = EntryBatch { inlineEntries :: [Entry], namedEntries :: [Entry] }
  deriving (Eq, Show)

instance HasCodec EntryBatch where
  codec = object "EntryBatch" $
    EntryBatch <$> requiredField' "inline" .= inlineEntries
               <*> requiredFieldWith' "named" (listCodec (named "Entry" codec)) .= namedEntries

newtype LiteralObject = LiteralObject { getLiteralObject :: JSON.Value } deriving (Eq, Show)

instance HasCodec LiteralObject where
  codec = dimapCodec LiteralObject getLiteralObject (EqCodec literalObject codec)

literalObject :: JSON.Value
literalObject = JSON.object ["required" JSON..= ["a", "a" :: Text]]

data Circle = Circle deriving (Eq, Show)

instance HasCodec Circle where
  codec = object "Circle" $
    Circle <$ (requiredFieldWith' "kind" (literalTextCodec "circle") .= const "circle")
           <* (requiredField' "kind" .= const ("circle" :: Text))

data ReorderedCircle = ReorderedCircle deriving (Eq, Show)

instance HasCodec ReorderedCircle where
  codec = object "Reordered circle" $
    ReorderedCircle <$ (requiredField' "kind" .= const ("circle" :: Text))
                    <* (requiredFieldWith' "kind" (literalTextCodec "circle") .= const "circle")

data LiteralUnion = LiteralUnion deriving (Eq, Show)

instance HasCodec LiteralUnion where
  codec = object "Literal union" $
    LiteralUnion <$ (requiredFieldWith' "kind" (literalTextCodec "circle") .= const "circle")
                 <* (requiredFieldWith' "kind" branch .= const (Right "circle"))
    where
      branch = eitherCodec (named "Flag" (codec @Bool)) (codec @Text)

data LiteralDisjointUnion = LiteralDisjointUnion deriving (Eq, Show)

instance HasCodec LiteralDisjointUnion where
  codec = object "Disjoint literal union" $
    LiteralDisjointUnion <$ (requiredFieldWith' "kind" (literalTextCodec "circle") .= const "circle")
                         <* (requiredFieldWith' "kind" branch .= const (Right "circle"))
    where
      branch = disjointEitherCodec (named "Flag" (codec @Bool)) (codec @Text)

data LiteralObjectUnion = LiteralObjectUnion deriving (Eq, Show)

overlappingObject :: JSON.Value
overlappingObject = JSON.object ["tag" JSON..= JSON.String "same"]

instance HasCodec LiteralObjectUnion where
  codec = object "Literal object union" $
    LiteralObjectUnion <$ (requiredFieldWith' "choice" literal .= const overlappingObject)
                       <* (requiredFieldWith' "choice" branches .= const (Left "same"))
    where
      literal = EqCodec overlappingObject codec :: JSONCodec JSON.Value
      branches = object "Object branches" $ disjointEitherCodec
        (requiredFieldWith' "tag" (codec @Text))
        (requiredFieldWith' "tag" (named "Label" (codec @Text)))

data NestedValueUnion = NestedValueUnion deriving (Eq, Show)

instance HasCodec NestedValueUnion where
  codec = object "Nested value union" $
    NestedValueUnion <$ (requiredFieldWith' "kind" (literalTextCodec "circle") .= const "circle")
                     <* (requiredFieldWith' "kind" branches .= const (Right "circle"))
    where
      branches = disjointEitherCodec
        (disjointEitherCodec (codec @Day) (codec @TimeOfDay))
        (literalTextCodec "circle")

data NestedObjectUnion = NestedObjectUnion deriving (Eq, Show)

circleObject :: JSON.Value
circleObject = JSON.object ["kind" JSON..= JSON.String "circle"]

instance HasCodec NestedObjectUnion where
  codec = object "Nested object union" $
    NestedObjectUnion <$ (requiredFieldWith' "choice" literal .= const circleObject)
                      <* (requiredFieldWith' "choice" branches .= const (Right "circle"))
    where
      literal = EqCodec circleObject codec :: JSONCodec JSON.Value
      branches = object "Object branches" $ disjointEitherCodec
        (disjointEitherCodec (requiredFieldWith' "kind" (codec @Day))
                             (requiredFieldWith' "kind" (codec @TimeOfDay)))
        (requiredFieldWith' "kind" (literalTextCodec "circle"))

data LiteralWithImpossibleBranch = LiteralWithImpossibleBranch deriving (Eq, Show)

instance HasCodec LiteralWithImpossibleBranch where
  codec = object "Literal with an impossible alternative" $
    LiteralWithImpossibleBranch <$ (requiredFieldWith' "choice" literal .= const circleObject)
                                <* (requiredFieldWith' "choice" branches .= const (Right "circle"))
    where
      literal = EqCodec circleObject codec :: JSONCodec JSON.Value
      branches = object "Object branches" $
        disjointEitherCodec impossible (requiredFieldWith' "kind" (literalTextCodec "circle"))
      impossible = (,)
        <$> (requiredFieldWith' "kind" (literalTextCodec "circle") .= fst)
        <*> (requiredFieldWith' "kind" (codec @Bool) .= snd)

data NestedDateUnion = NestedDateUnion deriving (Eq, Show)

instance HasCodec NestedDateUnion where
  codec = object "Nested date union" $
    NestedDateUnion <$ (requiredFieldWith' "kind" dateLiteral .= const "2026-12-09")
                    <* (requiredFieldWith' "kind" branches .= const (Left (Left (fromGregorian 2026 12 9))))
    where
      branches = disjointEitherCodec calendarBranches (codec @Bool)

data AmbiguousDateUnion = AmbiguousDateUnion deriving (Eq, Show)

instance HasCodec AmbiguousDateUnion where
  codec = object "Ambiguous date union" $
    AmbiguousDateUnion <$ (requiredFieldWith' "kind" dateLiteral .= const "2026-12-09")
                       <* (requiredFieldWith' "kind" branches .= const (Right "2026-12-09"))
    where
      branches = disjointEitherCodec calendarBranches dateLiteral

dateLiteral :: JSONCodec Text
dateLiteral = literalTextCodec "2026-12-09"

calendarBranches :: JSONCodec (Either Day TimeOfDay)
calendarBranches = disjointEitherCodec (codec @Day) (codec @TimeOfDay)

data DateWithNamedAlternative = DateWithNamedAlternative deriving (Eq, Show)

instance HasCodec DateWithNamedAlternative where
  codec = object "Date beside named flag" $
    DateWithNamedAlternative <$ (requiredFieldWith' "kind" dateLiteral .= const "2026-12-09")
      <* (requiredFieldWith' "kind" (eitherCodec calendarBranches namedFlag) .= const dateChoice)

newtype DateWithNamedItems = DateWithNamedItems { dateFlags :: [Bool] }
  deriving (Eq, Show)

instance HasCodec DateWithNamedItems where
  codec = object "Date beside named flag items" $
    DateWithNamedItems <$ (requiredFieldWith' "kind" dateLiteral .= const "2026-12-09")
      <* (requiredFieldWith' "kind" (disjointEitherCodec calendarBranches namedFlagItems) .= const dateChoice)
      <*> (requiredFieldWith' "flags" (named "Flags" namedFlagItems) .= dateFlags)

data AmbiguousDateWithNamedItems = AmbiguousDateWithNamedItems deriving (Eq, Show)

instance HasCodec AmbiguousDateWithNamedItems where
  codec = object "Ambiguous date beside named flag items" $
    AmbiguousDateWithNamedItems <$ (requiredFieldWith' "kind" dateLiteral .= const "2026-12-09")
      <* (requiredFieldWith' "kind" choices .= const (Right (Left "2026-12-09")))
    where
      choices = disjointEitherCodec calendarBranches (eitherCodec dateLiteral namedFlagItems)

data ImpossibleDateWithNamedAlternative = ImpossibleDateWithNamedAlternative deriving (Eq, Show)

instance HasCodec ImpossibleDateWithNamedAlternative where
  codec = object "Nondate beside named flag" $
    ImpossibleDateWithNamedAlternative <$ (requiredFieldWith' "kind" (literalTextCodec "circle") .= const "circle")
      <* (requiredFieldWith' "kind" (eitherCodec (codec @Day) namedFlag) .= const (Left (fromGregorian 2026 12 9)))

namedFlag :: JSONCodec Bool
namedFlag = named "Flag" (codec @Bool)

namedFlagItems :: JSONCodec [Bool]
namedFlagItems = listCodec namedFlag

dateChoice :: Either (Either Day TimeOfDay) a
dateChoice = Left (Left (fromGregorian 2026 12 9))

data DateWithDiscardedDefinition = DateWithDiscardedDefinition deriving (Eq, Show)

instance HasCodec DateWithDiscardedDefinition where
  codec = object "Date beside a dead definition" (dateBesideDefinition DateWithDiscardedDefinition)

data DateWithLiveDefinition = DateWithLiveDefinition deriving (Eq, Show)

instance HasCodec DateWithLiveDefinition where
  codec = object "Date beside a live definition" $
    dateBesideDefinition DateWithLiveDefinition
      <* (optionalFieldWith' "stillUsed" impossibleDefinition .= const Nothing)

dateBesideDefinition :: a -> ObjectCodec a a
dateBesideDefinition result =
  result <$ (requiredFieldWith' "kind" dateLiteral .= const "2026-12-09")
    <* (requiredFieldWith' "kind" (eitherCodec (codec @Day) impossibleDefinition)
          .= const (Left (fromGregorian 2026 12 9)))

impossibleDefinition :: JSONCodec (Text, Bool)
impossibleDefinition = named "Impossible" $ object "Impossible" $
  (,) <$> (requiredFieldWith' "key" (literalTextCodec "circle") .= fst)
      <*> (requiredFieldWith' "key" (codec @Bool) .= snd)

newtype NestedWireUnion = NestedWireUnion (Either (Either Day TimeOfDay) Bool)
  deriving (Eq, Show)

instance HasCodec NestedWireUnion where
  codec = dimapCodec NestedWireUnion (\(NestedWireUnion result) -> result) $
    disjointEitherCodec calendarBranches codec

data CyclicLiteralUnion = CyclicLiteralUnion deriving (Eq, Show)

instance HasCodec CyclicLiteralUnion where
  codec = object "Cyclic literal union" $
    CyclicLiteralUnion <$ (requiredFieldWith' "kind" (literalTextCodec "circle") .= const "circle")
                       <* (requiredFieldWith' "kind" branches .= const (Right "circle"))
    where
      branches = disjointEitherCodec
        (disjointEitherCodec cyclic (codec @Text))
        (literalTextCodec "circle")
      cyclic = named "Cycle" cyclic :: JSONCodec Text

data CyclicOrderedLiteral = CyclicOrderedLiteral deriving (Eq, Show)

instance HasCodec CyclicOrderedLiteral where
  codec = object "Cyclic choice before an ordered fallback" $
    CyclicOrderedLiteral <$ intersectLiteral (JSON.String "circle") branches (const (Right "circle"))
    where
      branches = eitherCodec (disjointEitherCodec cyclic (codec @Text)) (literalTextCodec "circle")
      cyclic = named "Cycle" cyclic :: JSONCodec Text

data CyclicObjectLiteral = CyclicObjectLiteral deriving (Eq, Show)

instance HasCodec CyclicObjectLiteral where
  codec = tokenLiteral ((,) <$> tokenField <*> requiredFlag) CyclicObjectLiteral

data MissingFirstLiteral = MissingFirstLiteral deriving (Eq, Show)

instance HasCodec MissingFirstLiteral where
  codec = tokenLiteral (flip (,) <$> requiredFlag <*> tokenField) MissingFirstLiteral

tokenLiteral :: ObjectCodec (Text, Bool) (Text, Bool) -> a -> JSONCodec a
tokenLiteral fields result = object "Recursive token beside a required field" $
  result <$ intersectLiteral tokenObject branches (const (Right tokenObject))
  where
    branches = disjointEitherCodec (object "Token branch" fields) codec

tokenField :: ObjectCodec (Text, Bool) Text
tokenField = requiredFieldWith' "token" token .= fst
  where
    token = named "Token" $ dimapCodec (either id id) Left (eitherCodec (literalTextCodec "stop") token)

requiredFlag :: ObjectCodec (Text, Bool) Bool
requiredFlag = requiredField' "required" .= snd

tokenObject :: JSON.Value
tokenObject = JSON.object ["token" JSON..= JSON.String "circle"]

newtype FoldedKey = FoldedKey Text deriving (Eq, Ord, Show, JSON.FromJSON, JSON.ToJSON)

instance FromJSONKey FoldedKey where
  fromJSONKey = FromJSONKeyText (FoldedKey . Text.toCaseFold)

instance ToJSONKey FoldedKey where
  toJSONKey = toJSONKeyText (\(FoldedKey key) -> key)

data CanonicalMapLiteral = CanonicalMapLiteral deriving (Eq, Show)

instance HasCodec CanonicalMapLiteral where
  codec = intersectMapLiteral "sky" mapLiteralBranches (Left canonicalMap) CanonicalMapLiteral

data AliasingMapLiteral = AliasingMapLiteral deriving (Eq, Show)

instance HasCodec AliasingMapLiteral where
  codec = intersectMapLiteral "SKY" mapLiteralBranches (Left canonicalMap) AliasingMapLiteral

data AmbiguousMapLiteral = AmbiguousMapLiteral deriving (Eq, Show)

instance HasCodec AmbiguousMapLiteral where
  codec = intersectMapLiteral "SKY" (disjointEitherCodec (codec @(Map.Map FoldedKey Text)) (codec @JSON.Value))
    (Right (mapLiteral "SKY")) AmbiguousMapLiteral

data MixedMapLiteral = MixedMapLiteral deriving (Eq, Show)

instance HasCodec MixedMapLiteral where
  codec = intersectMapLiteral "SKY" (mapCodec (eitherCodec (codec @Text) namedFlag))
    (Left <$> canonicalMap) MixedMapLiteral

intersectMapLiteral :: JSON.Key -> JSONCodec b -> b -> a -> JSONCodec a
intersectMapLiteral key constraint sample result =
  object "Intersected map literal" (result <$ intersectLiteral (mapLiteral key) constraint (const sample))

intersectLiteral :: JSON.Value -> JSONCodec b -> (a -> b) -> ObjectCodec a b
intersectLiteral value constraint select =
  (requiredFieldWith' "choice" literal .= const value)
    *> (requiredFieldWith' "choice" constraint .= select)
  where
    literal = EqCodec value codec :: JSONCodec JSON.Value

mapLiteralBranches :: JSONCodec (Either (Map.Map FoldedKey Text) JSON.Value)
mapLiteralBranches = eitherCodec (named "Folded keys" codec) codec

namedMapBranches :: JSONCodec (Either (Map.Map Text Text) Text)
namedMapBranches = eitherCodec (named "Text map" codec) codec

newtype NamedTextMapLiteral = NamedTextMapLiteral (Map.Map Text Text) deriving (Eq, Show)

instance HasCodec NamedTextMapLiteral where
  codec = object "Named Text map literal" $
    BimapCodec (either (Right . NamedTextMapLiteral) (const (Left "Expected the map branch"))) id $
      intersectLiteral (mapLiteral "sky") namedMapBranches (\(NamedTextMapLiteral value) -> Left value)

newtype NamedMapFallbackLiteral = NamedMapFallbackLiteral Text deriving (Eq, Show)

instance HasCodec NamedMapFallbackLiteral where
  codec = object "Named map fallback literal" $
    BimapCodec (either (const (Left "Expected the fallback branch")) (Right . NamedMapFallbackLiteral)) id $
      intersectLiteral (JSON.String "cloud") namedMapBranches (\(NamedMapFallbackLiteral value) -> Right value)

newtype RecursiveLiteral = RecursiveLiteral Tree deriving (Eq, Show)

instance HasCodec RecursiveLiteral where
  codec = object "Recursive literal" $
    RecursiveLiteral <$> intersectLiteral (toJSONViaCodec literalTree) codec (\(RecursiveLiteral value) -> value)

literalTree :: Tree
literalTree = Tree "oak" (Just (Tree "twig" Nothing))

mapLiteral :: JSON.Key -> JSON.Value
mapLiteral key = JSON.object [key JSON..= JSON.String "cloud"]

canonicalMap :: Map.Map FoldedKey Text
canonicalMap = Map.singleton (FoldedKey "sky") "cloud"

newtype OrderedMaps = OrderedMaps (Either (Map.Map FoldedKey Text) (Map.Map Text Text))
  deriving (Eq, Show)

instance HasCodec OrderedMaps where
  codec = dimapCodec OrderedMaps (\(OrderedMaps result) -> result) $
    eitherCodec (mapCodec (literalTextCodec "cloud")) codec

newtype DisjointMaps = DisjointMaps (Either (Map.Map FoldedKey Text) (Map.Map Text Text))
  deriving (Eq, Show)

instance HasCodec DisjointMaps where
  codec = dimapCodec DisjointMaps (\(DisjointMaps result) -> result) $
    object "Disjoint maps" $ disjointEitherCodec
      (requiredFieldWith' "maps" (mapCodec (literalTextCodec "cloud")))
      (requiredField' "maps")

newtype CaseInsensitiveKey = CaseInsensitiveKey Text
  deriving (Show, JSON.FromJSON, JSON.ToJSON)

instance FromJSONKey CaseInsensitiveKey where
  fromJSONKey = FromJSONKeyText CaseInsensitiveKey

instance ToJSONKey CaseInsensitiveKey where
  toJSONKey = toJSONKeyText (\(CaseInsensitiveKey key) -> key)

instance Eq CaseInsensitiveKey where
  left == right = compare left right == EQ

instance Ord CaseInsensitiveKey where
  compare (CaseInsensitiveKey left) (CaseInsensitiveKey right) =
    compare (Text.toCaseFold left) (Text.toCaseFold right)

data ConflictingKind = ConflictingKind deriving (Eq, Show)

instance HasCodec ConflictingKind where
  codec = object "Conflicting kind" $
    ConflictingKind <$ (requiredField' "kind" .= const ("circle" :: Text))
                    <* (requiredField' "kind" .= const True)

data FractionalKind = FractionalKind deriving (Eq, Show)

instance HasCodec FractionalKind where
  codec = object "Fractional kind" $
    FractionalKind <$ (requiredFieldWith' "kind" literal .= const fractional)
                   <* (requiredField' "kind" .= const (1 :: Int))
    where
      fractional = JSON.Number 1.5
      literal = EqCodec fractional codec :: JSONCodec JSON.Value

checkCircleReply :: (Eq a, Show a) => ByteString
  -> (Client.Client -> Model -> IO (Either Client.StructuredOutputError a)) -> a -> Expectation
checkCircleReply path run expected = do
  let checkWire schema = do
        checkSchema schema
        checkGrammar schema $ \grammar ->
          lines grammar `shouldContain` ["kind ::= \"\\\"circle\\\"\""]
  withReply path checkWire 200 (envelope path "{\"kind\":\"circle\"}") run `shouldReturn` Right expected
  withReply path checkSchema 200 (envelope path "{\"kind\":\"square\"}") run
    `shouldReturn` Left Client.StructuredContentDecodeFailed
  where
    checkSchema schema = do
      atKeys ["required"] schema `shouldBe` Just (JSON.toJSON ["kind" :: Text])
      atKeys ["properties", "kind"] schema `shouldBe` Just (JSON.object ["const" JSON..= JSON.String "circle"])

checkEntryBranch :: JSON.Value -> Expectation
checkEntryBranch schema = case atKeys ["anyOf"] schema of
  Just (JSON.Array branches) | [branch] <- toList branches -> do
    required <- require "discriminated branch has required keys" (atKeys ["required"] branch)
    case JSON.fromJSON required of
      JSON.Success keys -> sort keys `shouldBe` ["id", "kind" :: Text]
      JSON.Error reason -> expectationFailure ("invalid required array: " ++ reason)
    atKeys ["properties", "kind", "const"] branch `shouldBe` Just (JSON.String "entry")
  _ -> expectationFailure ("expected one discriminator branch in " ++ show schema)

schemaAccepts :: JSON.Value -> JSON.Value -> Expectation
schemaAccepts value schema = case JSON.fromJSON schema of
  JSON.Error reason -> expectationFailure ("invalid wire schema: " ++ reason)
  JSON.Success parsed -> parsed `shouldSatisfy` validateAccordingTo value

checkTreeReferences :: JSON.Value -> Expectation
checkTreeReferences schema = do
  (alias, definition) <- referencedDefinition schema ["properties", "root", "$ref"]
  atKeys ["properties", "root", "$defs"] schema `shouldBe` Nothing
  atKeys ["properties", "label"] definition `shouldBe` Just stringSchema
  atKeys ["properties", "child", "$ref"] definition `shouldBe` Just (JSON.String ("#/$defs/" <> alias))
  checkGrammar schema $ \grammar -> do
    let rule = "ref-defs-" ++ Text.unpack alias
    lines grammar `shouldContain` [rule ++ "-child ::= " ++ rule]

checkGrammar :: JSON.Value -> (String -> Expectation) -> Expectation
checkGrammar schema check = do
  grammarProbe <- lookupEnv "OLLAMA_SCHEMA_TO_GRAMMAR"
  forM_ grammarProbe $ \probe -> readProcess probe [] (Lazy8.unpack (JSON.encode schema) ++ "\n") >>= check

checkGrammarValues :: JSON.Value -> [String] -> [String] -> Expectation
checkGrammarValues schema accepted rejected = do
  recognizer <- lookupEnv "OLLAMA_GBNF_ACCEPTS"
  forM_ recognizer $ \probe -> checkGrammar schema $ \grammar ->
    withSystemTempDirectory "ollama-grammar" $ \directory -> do
      let grammarFile = directory </> "schema.gbnf"
          check expected sample = do
            result <- timeout 2000000 (readProcessWithExitCode probe [grammarFile, sample] "")
            (status, _, diagnostic) <- require ("grammar recognizer finished for " ++ sample) result
            unless (status == expected) $ expectationFailure
              ("grammar recognizer for " ++ sample ++ " returned " ++ show status ++ ", expected " ++ show expected ++ "\n" ++ diagnostic)
      writeFile grammarFile grammar
      mapM_ (check ExitSuccess) accepted
      mapM_ (check (ExitFailure 1)) rejected

checkCountReply :: (Eq a, Show a, HasCodec a) => ByteString
  -> (Client.Client -> Model -> IO (Either Client.StructuredOutputError a))
  -> a -> [Integer] -> [Integer] -> Expectation
checkCountReply path run expected accepted rejected =
  withReply path checkSchema 200 (envelope path (decodeUtf8 (Lazy.toStrict (JSON.encode (toJSONViaCodec expected))))) run
    `shouldReturn` Right expected
  where
    count number = JSON.object ["count" JSON..= number]
    payload number = "{\"count\":" ++ show number ++ "}"
    checkSchema schema = do
      _ <- require "boundary schema uses explicit alternatives" (atKeys ["properties", "count", "anyOf"] schema)
      parsed <- case JSON.fromJSON schema of
        JSON.Error reason -> fail ("invalid wire schema: " ++ reason)
        JSON.Success value -> pure value
      forM_ accepted $ \number -> validateAccordingTo (count number) parsed `shouldBe` True
      forM_ rejected $ \number -> validateAccordingTo (count number) parsed `shouldBe` False
      checkGrammarValues schema (map payload accepted) (map payload rejected)

referencedDefinition :: JSON.Value -> [Text] -> IO (Text, JSON.Value)
referencedDefinition schema keys = do
  alias <- require "reference uses a plain definition ID" (atKeys keys schema >>= definitionId)
  definition <- require "reference resolves against root definitions" (atKeys ["$defs", alias] schema)
  pure (alias, definition)
  where
    definitionId (JSON.String reference) = do
      alias <- Text.stripPrefix "#/$defs/" reference
      guard (not (Text.null alias) && Text.all (\char -> isAscii char && isAlphaNum char) alias)
      pure alias
    definitionId _ = Nothing

atKeys :: [Text] -> JSON.Value -> Maybe JSON.Value
atKeys keys value = foldM step value keys
  where
    step (JSON.Object fields) key = KeyMap.lookup (Key.fromText key) fields
    step _ _ = Nothing

withReply :: ByteString -> (JSON.Value -> Expectation) -> Int -> ByteString
  -> (Client.Client -> Model -> IO a) -> IO a
withReply path checkSchema status body run = do
  received <- newEmptyMVar
  let serve peer = do
        readRequest peer >>= putMVar received
        sendResponse peer status body
  withHttp serve $ \port -> do
    cfg <- localAt port
    model <- fixtureModel
    result <- Client.withClient cfg (\client -> run client model)
    request <- takeMVar received
    wireMethod request `shouldBe` "POST"
    wireTarget request `shouldBe` path
    fields <- checked "structured request is a JSON object" (JSON.eitherDecodeStrict' (wireBody request))
    KeyMap.lookup "stream" fields `shouldBe` Just (JSON.Bool False)
    format <- require "structured request includes format" (KeyMap.lookup "format" fields)
    checkSchema format
    pure result

observationSchema :: JSON.Value
observationSchema = JSON.object
  [ "$comment" JSON..= JSON.String "Observation"
  , "type" JSON..= JSON.String "object"
  , "properties" JSON..= JSON.object ["subject" JSON..= stringSchema, "note" JSON..= stringSchema]
  , "required" JSON..= [JSON.String "subject"]
  ]

objectSchema :: [Pair] -> [Text] -> JSON.Value
objectSchema properties required = JSON.object
  [ "type" JSON..= JSON.String "object"
  , "properties" JSON..= JSON.object properties
  , "required" JSON..= required
  ]

stringSchema :: JSON.Value
stringSchema = JSON.object ["type" JSON..= JSON.String "string"]

envelope :: ByteString -> Text -> ByteString
envelope path content = Lazy.toStrict $ JSON.encode $ JSON.object
  [ "done" JSON..= True
  , if path == "/api/chat"
      then "message" JSON..= JSON.object ["role" JSON..= JSON.String "assistant", "content" JSON..= content]
      else "response" JSON..= content
  ]
