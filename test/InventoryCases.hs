{-# LANGUAGE OverloadedStrings #-}

-- Synthetic requests and expected wire data adapted from the MIT-licensed
-- ollama-api cookbook at bad11c0d1e2afa0d3de60398bd80cc6fbad9a29f.
module InventoryCases (endpointRecipes) where

import Data.ByteString (ByteString)
import qualified Data.ByteString.Char8 as BS
import qualified Data.ByteString.Lazy as LBS
import Data.List.NonEmpty (NonEmpty ((:|)))
import qualified Data.Text as Text
import Ollama.Native.Contracts
import Ollama.Native.Operations
import Fixture (chatChunks, checked, fixtureModel, helloFixture, helloInput, require)
import InventoryFixture (ExpectedRequest, Recipe, json, local, noBody, single, streamed, upload)

endpointRecipes :: [Recipe]
endpointRecipes = inference ++ embeddings ++ decisions ++ readiness ++ inventory
  ++ lifecycle ++ blobs ++ accounts ++ web

inference :: [Recipe]
inference =
  [ ("prepareChat", do
        input <- helloInput <$> fixtureModel
        single (chatRequest "false" "") (prepareChat ConfiguredServer input) 200 helloFixture chatText "Hello!")
  , ("prepareChat/cloud", do
        input <- helloInput <$> fixtureModel
        single (json "/api/chat" OllamaCloud DirectCloudBearer (chatBody "false" ""))
          (prepareChat OllamaCloud input) 200 helloFixture chatText "Hello!")
  , ("prepareChatStream", do
        input <- helloInput <$> fixtureModel
        streamed (chatRequest "true" "") (prepareChatStream ConfiguredServer input) 200 chatChunks
          chatResult (["Hel", "lo!"], "Hello!", Just 2))
  , ("prepareChatStream/cloud", do
        input <- helloInput <$> fixtureModel
        streamed (json "/api/chat" OllamaCloud DirectCloudBearer (chatBody "true" ""))
          (prepareChatStream OllamaCloud input) 200 chatChunks
          chatResult (["Hel", "lo!"], "Hello!", Just 2))
  , ("prepareNativeChat", do
        input <- helloInput <$> fixtureModel
        single (chatRequest "false" runnerField) (prepareNativeChat controls Nothing input) 200 helloFixture
          (chatText . inferenceReplyValue) "Hello!")
  , ("prepareNativeChatStream", do
        input <- helloInput <$> fixtureModel
        streamed (chatRequest "true" runnerField) (prepareNativeChatStream controls Nothing input) 200 chatChunks
          (\parts final -> chatResult (map inferenceReplyValue parts) (inferenceReplyValue final))
          (["Hel", "lo!"], "Hello!", Just 2))
  , ("prepareGenerate", generateSingle ConfiguredServer ConfiguredByExecutor)
  , ("prepareGenerate/cloud", generateSingle OllamaCloud DirectCloudBearer)
  , ("prepareGenerateStream", do
        input <- generate <$> fixtureModel
        streamed (generateRequest "true" "") (prepareGenerateStream ConfiguredServer input) 200
          [generateProgress, "{\"response\":\"sky.\",\"done\":true}\n"] generateResult (["Blue ", "sky."], "Blue sky."))
  , ("prepareGenerateStream/cloud", do
        input <- generate <$> fixtureModel
        streamed (json "/api/generate" OllamaCloud DirectCloudBearer (generateBody "true" ""))
          (prepareGenerateStream OllamaCloud input) 200
          [generateProgress, "{\"response\":\"sky.\",\"done\":true}\n"] generateResult (["Blue ", "sky."], "Blue sky."))
  , ("prepareNativeGenerate", do
        input <- generate <$> fixtureModel
        template <- require "template" (nonEmptyText "{{ .Prompt }}")
        single (generateRequest "false" templateField)
          (prepareNativeGenerate defaultInferenceControls (Just template) Nothing input) 200 nativeDone
          (\reply -> let final = inferenceReplyValue reply
                     in (generateText (nativeGenerateCompletion final), generateContext final))
          ("Blue sky.", Just [7, 9]))
  , ("prepareNativeGenerateStream", do
        input <- generate <$> fixtureModel
        template <- require "template" (nonEmptyText "{{ .Prompt }}")
        streamed (generateRequest "true" templateField)
          (prepareNativeGenerateStream defaultInferenceControls (Just template) Nothing input) 200
          [generateProgress, "{\"response\":\"sky.\",\"done\":true,\"context\":[7,9]}\n"]
          (\parts reply -> let final = inferenceReplyValue reply
                           in (generateResult (map inferenceReplyValue parts) (nativeGenerateCompletion final),
                               generateContext final))
          ((["Blue ", "sky."], "Blue sky."), Just [7, 9]))
  ]
  where
    controls = defaultInferenceControls { inferenceRunner = nonEmptyText "mlx" }
    runnerField = ",\"runner\":\"mlx\""
    chatRequest mode extra = local "/api/chat" (chatBody mode extra)
    chatBody mode extra =
      "{\"model\":\"fixture\",\"messages\":[{\"role\":\"user\",\"content\":\"Say hello\"}],\"stream\":"
        <> mode <> extra <> "}"
    chatText = chatContent . finalMessage
    chatResult parts final =
      let deltas = map chatContent parts ++ [chatText final]
      in (deltas, Text.concat deltas, evalCount (chatMetrics final))

    generate model = generateInput model "Describe the sky" "" defaultGenerateOptions
    generateSingle destination identity = do
      input <- generate <$> fixtureModel
      single (json "/api/generate" destination identity (generateBody "false" ""))
        (prepareGenerate destination input) 200 generateFixture generateText "Blue sky."
    generateRequest mode extra = local "/api/generate" (generateBody mode extra)
    generateBody mode extra =
      "{\"model\":\"fixture\",\"prompt\":\"Describe the sky\",\"system\":\"\",\"stream\":" <> mode <> extra <> "}"
    templateField = ",\"template\":\"{{ .Prompt }}\""
    generateFixture = "{\"response\":\"Blue sky.\",\"done\":true}"
    generateProgress = "{\"response\":\"Blue \",\"done\":false}\n"
    nativeDone = "{\"response\":\"Blue sky.\",\"done\":true,\"context\":[7,9]}"
    generateText = generateContent . finalOutput
    generateResult parts final =
      let deltas = map generateContent parts ++ [generateText final]
      in (deltas, Text.concat deltas)

embeddings :: [Recipe]
embeddings =
  [ ("prepareEmbed", portable ConfiguredServer ConfiguredByExecutor)
  , ("prepareEmbed/cloud", portable OllamaCloud DirectCloudBearer)
  , ("prepareEmbed/local-extensions", do
        input <- fixtureModel >>= batch
        prepared <- checked "Embed extensions" (prepareEmbed LocalEmbedExtensions input)
        single (local "/api/embed" (prefix <> "}"))
          prepared 200 fixture (vectors . replyValue) expected)
  , ("prepareEmbedWithRunner", do
        input <- fixtureModel >>= batch
        runner <- require "runner" (nonEmptyText "mlx")
        prepared <- checked "Embed input" (prepareEmbedWithRunner runner input)
        single (local "/api/embed" (prefix <> ",\"runner\":\"mlx\"}"))
          prepared 200 fixture (vectors . replyValue) expected)
  , ("prepareLegacyEmbeddings", do
        model <- fixtureModel
        let request = LegacyEmbeddingsRequest model Nothing "red" Nothing Nothing
        single (local "/api/embeddings" "{\"model\":\"fixture\",\"prompt\":\"red\",\"options\":null}")
          (prepareLegacyEmbeddings request) 200 "{\"embedding\":[1,0]}" (legacyEmbedding . replyValue) [1, 0])
  ]
  where
    portable destination identity = do
      input <- fixtureModel >>= batch
      prepared <- checked "Embed input" (prepareEmbed (PortableEmbed destination) input)
      single (json "/api/embed" destination identity (prefix <> "}"))
        prepared 200 fixture (vectors . replyValue) expected
    batch model = checked "Embed request" $
      embedInput model (TextInput (TextBatch ("red" :| ["blue"]))) defaultEmbedOptions
    prefix = "{\"model\":\"fixture\",\"input\":[\"red\",\"blue\"]"
    fixture = "{\"embeddings\":[[1,0],[0,1]]}"
    expected = [[1, 0], [0, 1]]

decisionQuestions :: ByteString
decisionQuestions = "{\"ready\":{\"type\":\"noul\",\"instructions\":\"Is the report ready?\"}}"

decisionRequest :: IO SystemOneRequest
decisionRequest = do
  model <- fixtureModel
  state <- require "decision state" (mkState "Draft reviewed")
  questions <- checked "Questions" (parseQuestions decisionQuestions)
  pure (mkSystemOneRequest model state questions [] Nothing)

decisionFixture :: ByteString
decisionFixture =
  "{\"model\":\"fixture\",\"answers\":{\"ready\":{\"type\":\"noul\",\"noul\":0.75}},\"usage\":{\"input_tokens\":5,\"output_tokens\":1}}"

decisions :: [Recipe]
decisions =
  [ ("prepareSystemOne", decision ConfiguredServer ConfiguredByExecutor)
  , ("prepareSystemOne/cloud", decision OllamaCloud DirectCloudBearer)
  , ("prepareNativeSystemOne", do
        input <- decisionRequest
        let raw = BS.init decisionFixture <> ",\"prompt_eval_cached_count\":2}"
        single (local "/v1/systemone" body)
          (prepareNativeSystemOne Nothing (nativeSystemOneFromRequest input)) 200 raw
          (\reply -> let value = replyValue reply
                     in (nativeDecisionAnswers value, nativeDecisionCachedTokens value))
          ([("ready", NativeNoulAnswer 0.75)], Just 2))
  ]
  where
    decision destination identity = do
      input <- decisionRequest
      single (json "/v1/systemone" destination identity body)
        (prepareSystemOne destination input) 200 decisionFixture systemOneAnswers [("ready", NoulAnswer 0.75)]
    body = "{\"model\":\"fixture\",\"state\":\"Draft reviewed\",\"questions\":"
      <> LBS.fromStrict decisionQuestions <> "}"

localGet :: ByteString -> ExpectedRequest
localGet path = noBody "GET" path ConfiguredServer ConfiguredByExecutor ""

readiness :: [Recipe]
readiness =
  [ ("prepareRoot", single (localGet "/") prepareRoot 200 "Ollama is running" readinessText "Ollama is running")
  , ("prepareRootHead", readHead "/" prepareRootHead)
  , ("prepareVersion", single (localGet "/api/version") prepareVersion 200
        "{\"version\":\"0.1.2\"}" replyValue (ServerVersion "0.1.2"))
  , ("prepareVersionHead", readHead "/api/version" prepareVersionHead)
  , ("prepareTagsHead", readHead "/api/tags" prepareTagsHead)
  , ("prepareStatus", single (localGet "/api/status") prepareStatus 200
        "{\"cloud\":{\"disabled\":true,\"source\":\"env\"}}" (serverCloudStatus . replyValue)
        (CloudStatus True "env"))
  ]
  where
    readHead path prepared =
      single (noBody "HEAD" path ConfiguredServer ConfiguredByExecutor "") prepared 200 "" id ()

catalogFixture :: ByteString
catalogFixture =
  "{\"models\":[{\"name\":\"fixture\",\"capabilities\":[\"completion\"],\"remote_host\":\"https://example.com\","
    <> "\"details\":{\"runner\":\"mlx\",\"context_length\":8192}}]}"

inventory :: [Recipe]
inventory =
  [ ("prepareTags", single tags (prepareTags ConfiguredServer) 200 catalogFixture
        (map availableName . replyValue) [Just "fixture"])
  , ("prepareTags/cloud", single (noBody "GET" "/api/tags" OllamaCloud PublicCloudCatalog "")
        (prepareTags OllamaCloud) 200 catalogFixture (map availableName . replyValue) [Just "fixture"])
  , ("prepareNativeTags", single tags (prepareNativeTags ConfiguredServer) 200 catalogFixture
        (map nativeTag . replyValue) [(Just "fixture", Just ["completion"], Just (Just "mlx"))])
  , ("prepareTagsDiscovery", single tags (prepareTagsDiscovery ConfiguredServer) 200 catalogFixture
        (map (\entry -> (tagDiscoveryName entry, tagDiscoveryRemoteHost entry)) . replyValue)
        [(Just "fixture", DiscoveryPresent "https://example.com")])
  , ("prepareNativeTags/cloud", single cloudTags (prepareNativeTags OllamaCloud) 200 catalogFixture
        (map nativeTag . replyValue) [(Just "fixture", Just ["completion"], Just (Just "mlx"))])
  , ("prepareTagsDiscovery/cloud", single cloudTags (prepareTagsDiscovery OllamaCloud) 201 catalogFixture
        (map (\entry -> (tagDiscoveryName entry, tagDiscoveryRemoteHost entry)) . replyValue)
        [(Just "fixture", DiscoveryPresent "https://example.com")])
  , ("prepareShow", do
        input <- showInput <$> fixtureModel
        single showRequest (prepareShow input) 200 showFixture (description . replyValue) (Just "FROM fixture"))
  , ("prepareShowDiscovery", do
        input <- showInput <$> fixtureModel
        single showRequest (prepareShowDiscovery input) 200 showFixture (capabilities . replyValue)
          (Just (DiscoveryPresent ["completion"])))
  , ("preparePS", single ps preparePS 200 psFixture
        (map (\entry -> (runningModel entry, runningContext entry)) . replyValue)
        [(Just "fixture", Just 8192)])
  , ("prepareNativePS", single ps prepareNativePS 200 psFixture
        (map (\entry -> (runningModel (nativeRunningModel entry), nativeRunningRunner entry)) . replyValue)
        [(Just "fixture", Just "mlx")])
  ]
  where
    tags = localGet "/api/tags"
    cloudTags = noBody "GET" "/api/tags" OllamaCloud PublicCloudCatalog ""
    nativeTag entry = (availableName (nativeTagModel entry), nativeTagCapabilities entry,
      showDetailsRunner <$> nativeTagDetails entry)
    showInput model = defaultShowInput model False
    showRequest = local "/api/show" "{\"model\":\"fixture\",\"verbose\":false}"
    showFixture = "{\"modelfile\":\"FROM fixture\",\"capabilities\":[\"completion\"]}"
    description (ShowModel result) = showModelfile result
    description (ShowAllManifests _) = Nothing
    capabilities (ShowDiscoveryModel result) = Just (showDiscoveryCapabilities result)
    capabilities (ShowDiscoveryAllManifests _) = Nothing
    ps = localGet "/api/ps"
    psFixture = "{\"models\":[{\"model\":\"fixture\",\"runner\":\"mlx\",\"context_length\":8192}]}"

lifecycle :: [Recipe]
lifecycle =
  [ ("preparePull", do
        input <- pull
        complete "/api/pull" (transfer "false") (preparePull input))
  , ("preparePullStream", do
        input <- pull
        progress "/api/pull" (transfer "true") (preparePullStream input)
          "{\"status\":\"downloading\",\"total\":4,\"completed\":2}" ("downloading", Just 2, Just 4))
  , ("prepareCreate", do
        model <- fixtureModel
        config <- creationConfig
        complete "/api/create" (create "false") (prepareCreate model config))
  , ("prepareCreateStream", do
        model <- fixtureModel
        config <- creationConfig
        progress "/api/create" (create "true") (prepareCreateStream model config)
          "{\"status\":\"writing manifest\"}" ("writing manifest", Nothing, Nothing))
  , ("preparePush", do
        input <- push
        complete "/api/push" (transfer "false") (preparePush input))
  , ("preparePushStream", do
        input <- push
        progress "/api/push" (transfer "true") (preparePushStream input)
          "{\"status\":\"uploading\",\"total\":4,\"completed\":2}" ("uploading", Just 2, Just 4))
  , ("prepareCopy", do
        source <- fixtureModel
        target <- require "destination name" (mkModel "fixture-copy")
        single (local "/api/copy" "{\"destination\":\"fixture-copy\",\"source\":\"fixture\"}")
          (prepareCopy (CopyRequest source target)) 200 "" (fmap replyValue) Nothing)
  , ("prepareDelete", do
        input <- require "delete request" (mkDeleteRequest "fixture-copy")
        single (("DELETE", "/api/delete", "", ConfiguredServer, ConfiguredByExecutor,
                 Just "application/json"), JSONBytes "{\"model\":\"fixture-copy\"}")
          (prepareDelete input) 200 "" id ())
  ]
  where
    pull = (\model -> PullInput model Nothing False) <$> fixtureModel
    push = (\model -> PushInput model False) <$> fixtureModel
    transfer mode = "{\"model\":\"fixture\",\"stream\":" <> mode <> "}"
    creationConfig = checked "Create configuration" (parseCreateConfig "{\"from\":\"base-fixture\"}")
    create mode = "{\"model\":\"fixture\",\"stream\":" <> mode <> ",\"from\":\"base-fixture\"}"
    success = "{\"status\":\"success\"}"
    status = progressStatus . replyValue
    complete path body prepared = single (local path body) prepared 200 success status "success"
    progress path body prepared partial expected =
      streamed (local path body) prepared 200 [partial <> "\n", success <> "\n"]
        (\parts final -> (map progressFields parts, status final))
        ([expected], "success")
    progressFields reply =
      let value = replyValue reply
      in (progressStatus value, progressCompleted value, progressTotal value)

blobs :: [Recipe]
blobs =
  [ ("prepareBlobHead", do
        digest <- parsed
        single (noBody "HEAD" path ConfiguredServer ConfiguredByExecutor "")
          (prepareBlobHead digest) 200 "" id BlobPresent)
  , ("prepareBlobUpload", do
        digest <- parsed
        upload path digest (prepareBlobUpload digest))
  ]
  where
    -- SHA-256 of the three ASCII bytes abc.
    hex = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    parsed = checked "Digest" (parseBlobDigest ("sha256:" <> Text.pack hex))
    path = "/api/blobs/sha256:" <> BS.pack hex

usageQuery :: UsageQuery
usageQuery = UsageQuery Days7 Self False

usageFixture :: ByteString
usageFixture =
  "{\"range\":\"7d\",\"scope\":\"self\",\"granularity\":\"day\","
  <> "\"from\":\"2026-01-01T00:00:00Z\",\"until\":\"2026-01-08T12:00:00Z\","
  <> "\"totals\":{\"request_count\":0},\"buckets\":[" <> BS.intercalate "," (map bucket [1..8]) <> "]}"
  where
    day :: Int -> ByteString
    day n = "2026-01-0" <> BS.pack (show n)
    bucket n = "{\"from\":\"" <> day n <> "T00:00:00Z\",\"until\":"
      <> (if n == 8 then "\"2026-01-08T12:00:00Z\",\"partial\":true" else "\"" <> day (n + 1) <> "T00:00:00Z\"")
      <> ",\"request_count\":0}"

accounts :: [Recipe]
accounts =
  [ ("prepareUsage", usage ConfiguredServer SignedInServerAccount)
  , ("prepareUsage/cloud", usage OllamaCloud DirectCloudBearer)
  , ("prepareBalance", balance ConfiguredServer SignedInServerAccount)
  , ("prepareBalance/cloud", balance OllamaCloud DirectCloudBearer)
  , ("prepareMe", single (accountRequest "POST" "/api/me") prepareMe 200
        ("{\"id\":\"12345678-1234-1234-1234-123456789abc\",\"email\":\"reader@example.com\","
          <> "\"name\":\"Reader\",\"plan\":\"free\"}")
        (\reply -> let user = replyValue reply in (userName user, userPlan user)) ("Reader", "free"))
  , ("prepareSignout", single (accountRequest "POST" "/api/signout") prepareSignout 200 "null" id ())
  , ("prepareDisconnect", do
        prepared <- checked "Encoded segment" (prepareDisconnect "Zml4dHVyZQ")
        single (accountRequest "DELETE" "/api/user/keys/Zml4dHVyZQ") prepared 200 "null" id ())
  ]
  where
    usage destination identity =
      single (noBody "GET" "/api/usage" destination identity "range=7d&scope=self")
        (prepareUsage destination usageQuery) 200 usageFixture
        (\reply -> let value = replyValue reply
                   in (usageRange value, usageScope value, length (usageBuckets value))) (Days7, Self, 8)
    balance destination identity = single (noBody "GET" "/api/balance" destination identity "")
      (prepareBalance destination) 200 "{\"purchased\":{\"balance_usd\":2.50}}"
      replyValue (Balance IncludedUnavailable (Just 2.5))
    accountRequest method path = noBody method path ConfiguredServer SignedInServerAccount ""

searchFixture :: ByteString
searchFixture = "{\"results\":[{\"title\":\"First hit\"},{\"title\":\"Second hit\"}]}"

web :: [Recipe]
web =
  [ ("prepareWebSearch", search "/api/web_search" OllamaCloud DirectCloudBearer prepareWebSearch)
  , ("prepareWebFetch", fetch "/api/web_fetch" OllamaCloud DirectCloudBearer prepareWebFetch)
  , ("prepareWebSearchExperimental", search "/api/experimental/web_search" ConfiguredServer
        SignedInServerAccount prepareWebSearchExperimental)
  , ("prepareWebFetchExperimental", fetch "/api/experimental/web_fetch" ConfiguredServer
        SignedInServerAccount prepareWebFetchExperimental)
  , ("prepareModelRecommendations", single (localGet "/api/experimental/model-recommendations")
        prepareModelRecommendations 200
        ("{\"recommendations\":[{\"model\":\"fixture-local\",\"description\":\"Local\"},"
          <> "{\"model\":\"fixture:cloud\",\"description\":\"Hosted\"}]}")
        (map recommendedModel . recommendations . replyValue) ["fixture-local", "fixture:cloud"])
  ]
  where
    search path destination identity prepare = do
      input <- checked "Search request" (mkSearchRequest "fixture" (Just 2))
      single (json path destination identity "{\"max_results\":2,\"query\":\"fixture\"}")
        (prepare input) 200 searchFixture (map (\(SearchResult title _ _) -> title) . replyValue) [Just "First hit", Just "Second hit"]
    fetch path destination identity prepare = do
      input <- checked "Fetch request" (mkFetchRequest "https://example.com/hello")
      single (json path destination identity "{\"url\":\"https://example.com/hello\"}")
        (prepare input) 200 "{\"title\":\"Hello page\",\"content\":\"Hello!\",\"links\":[]}"
        replyValue (FetchResult (Just "Hello page") (Just "Hello!") (Just []))
