{-# LANGUAGE OverloadedStrings #-}

module CheckDocs
  ( checkDocs, checkGuides, checkHaddock, checkHackageDocs, checkLinks, docFixtures
  , prepareHackageDocs, renderGuides
  ) where

import qualified CMarkGFM as Markdown
import Control.Exception (bracket, tryJust)
import Control.Monad (foldM, forM, forM_, unless, when)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import Data.Char (GeneralCategory (..), generalCategory, isHexDigit, isLetter, isMark, toLower)
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, mapAccumL, nub, stripPrefix)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Encoding
import DocLinks (decodePercent, isExternalLink, readUtf8)
import SourceArchive (documentationTree, fileNames, stageArchive)
import System.Directory (copyFile, createDirectory, createDirectoryIfMissing, doesFileExist,
                         getTemporaryDirectory, listDirectory, removeFile, removePathForcibly)
import System.Exit (ExitCode (..), die)
import System.FilePath ((</>), isAbsolute, makeRelative, replaceExtension, splitDirectories,
                        takeDirectory, takeExtension, takeFileName)
import System.IO.Error (isDoesNotExistError)
import System.Posix.Files (createLink, createSymbolicLink, getSymbolicLinkStatus, isDirectory, isRegularFile)
import System.Posix.Temp (mkdtemp)
import System.Process (callProcess, readProcessWithExitCode)
import Text.HTML.TagSoup (Tag (TagClose, TagOpen, TagText), parseTags, renderTags)

require :: Bool -> String -> IO ()
require ok msg = unless ok (die msg)

markdownExtensions :: [Markdown.CMarkExtension]
markdownExtensions = [Markdown.extTable, Markdown.extAutolink, Markdown.extStrikethrough, Markdown.extTaskList]

markdownNodes :: String -> [Markdown.Node]
markdownNodes = flatten . Markdown.commonmarkToNode [Markdown.optFootnotes] markdownExtensions . Text.pack
  where
    flatten node@(Markdown.Node _ _ children) = node : concatMap flatten children

markdownTargets :: String -> [String]
markdownTargets = concatMap targets . markdownNodes
  where
    targets (Markdown.Node _ node _) = case node of
      Markdown.LINK url _ -> [Text.unpack url]
      Markdown.HTML_INLINE html -> htmlTargets (Text.unpack html)
      Markdown.HTML_BLOCK html -> htmlTargets (Text.unpack html)
      _ -> []

htmlTargets :: String -> [String]
htmlTargets = tagTargets . parseTags

tagTargets :: [Tag String] -> [String]
tagTargets tags =
  [href | TagOpen name attrs <- tags, map toLower name == "a",
          Just href <- [lookup "href" [(map toLower key, value) | (key, value) <- attrs]]]

htmlAnchors :: [Tag String] -> Set.Set String
htmlAnchors tags = Set.fromList
  [value | TagOpen name attrs <- tags, (key, value) <- attrs, key == "id" || (name == "a" && key == "name")]

headingAnchors :: String -> [Text.Text]
headingAnchors source = snd (mapAccumL reserve Map.empty headings)
  where
    headings = [foldMap headingText children | Markdown.Node _ (Markdown.HEADING _) children <- markdownNodes source]
    headingText (Markdown.Node _ node children) = case node of
      Markdown.TEXT value -> value
      Markdown.CODE value -> value
      Markdown.IMAGE _ _ -> Text.empty
      Markdown.SOFTBREAK -> Text.singleton '\n'
      _ -> foldMap headingText children
    -- GitHub slugs use the visible heading text and avoid collisions with
    -- all earlier headings, including those with an authored numeric suffix.
    reserve :: Map.Map Text.Text Int -> Text.Text -> (Map.Map Text.Text Int, Text.Text)
    reserve used heading =
      let base = Text.map (\c -> if c == ' ' then '-' else c) $
            Text.filter anchorCharacter (Text.toLower (Text.strip heading))
          available n
            | Map.member candidate used = available (n + 1)
            | otherwise = (candidate, n)
            where candidate = if n == 0 then base else base <> Text.pack ('-' : show n)
          (anchor, index) = available (Map.findWithDefault 0 base used)
      in (Map.insert base index (Map.insert anchor 0 used), anchor)
    anchorCharacter c = c == ' ' || c == '-' || isLetter c || isMark c ||
      generalCategory c `elem` [ConnectorPunctuation, DecimalNumber, LetterNumber]

manual, guide, cookbook, examples, liveExample, structuredExample :: FilePath
manual = "docs/user/README.md"
guide = "docs/user/public-client-guide.md"
cookbook = "docs/user/cookbook.md"
examples = "examples/OllamaExamples.hs"
liveExample = "examples/local-chat/Main.hs"
structuredExample = "examples/StructuredOutput.hs"

appReadme, appManifest, appFixture :: FilePath
appReadme = "examples/local-chat/README.md"
appManifest = "examples/local-chat/ollama-client-quickstart.cabal"
appFixture = "examples/local-chat/fixture/Main.hs"

guidePages :: [FilePath]
guidePages = [manual, guide, cookbook]

renderedGuide :: FilePath -> FilePath
renderedGuide page = replaceExtension page "html"

-- Only sibling user guides change destinations in the HTML edition.
renderedLink :: String -> String
renderedLink href =
  let (path, suffix) = break (`elem` ("?#" :: String)) href
  in if path `elem` map takeFileName guidePages then renderedGuide path ++ suffix else href

headingTag :: String -> Bool
headingTag name = name `elem` ["h1", "h2", "h3", "h4", "h5", "h6"]

renderGuides :: FilePath -> IO ()
renderGuides = visitGuides BS.writeFile

checkGuides :: FilePath -> IO ()
checkGuides = visitGuides $ \file expected -> do
  actual <- BS.readFile file
  require (actual == expected) ("Stale rendered guide: " ++ file ++ ". Run ./tools/verify-release --render-guides")

visitGuides :: (FilePath -> BS.ByteString -> IO ()) -> FilePath -> IO ()
visitGuides output root = forM_ guidePages $ \page -> do
  markdown <- readUtf8 (root </> page)
  let body = Text.unpack (Markdown.commonmarkToHtml [Markdown.optFootnotes] markdownExtensions (Text.pack markdown))
      (unused, tags) = mapAccumL addNavigation (map Text.unpack (headingAnchors markdown)) (parseTags body)
      title = renderTags [TagText (takeWhile (/= '\n') (drop 2 markdown))]
      html = unlines
        [ "<!doctype html>", "<!-- Generated from " ++ page ++ " by ./tools/verify-release --render-guides. -->"
        , "<html lang=\"en\"><head><meta charset=\"utf-8\">"
        , "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
        , "<title>" ++ title ++ "</title>"
        , "<style>body{font:1rem/1.6 system-ui,sans-serif;max-width:76ch;margin:2rem auto;padding:0 1rem}"
        , "pre{overflow:auto;padding:1rem;border:1px solid}th,td{padding:.25rem .5rem;text-align:left}</style>"
        , "</head><body><main>", renderTags tags, "</main></body></html>"
        ]
  require (null unused) ("Failed to render headings in " ++ page)
  output (root </> renderedGuide page) (Encoding.encodeUtf8 (Text.pack html))
  where
    addNavigation (anchor : rest) (TagOpen name attrs) | headingTag name =
      (rest, TagOpen name (("id", anchor) : attrs))
    addNavigation ids (TagOpen "a" attrs) =
      (ids, TagOpen "a" [(key, if key == "href" then renderedLink val else val) | (key, val) <- attrs])
    addNavigation ids tag = (ids, tag)

exampleFiles :: [FilePath]
exampleFiles = [examples, liveExample, structuredExample, appReadme, appManifest, appFixture]

readerLinks :: [(FilePath, [String])]
readerLinks =
  [ (manual, ["public-client-guide.md#run-chat-offline", "public-client-guide.md#configure-a-live-server",
              "public-client-guide.md#choose-an-executor", "public-client-guide.md#choose-origins-and-credentials",
              "public-client-guide.md#manage-client-scope", "public-client-guide.md#set-deadlines-and-cancel",
              "cookbook.md#stream-an-answer", "cookbook.md#handle-typed-failures",
              "cookbook.md#decode-structured-output", "cookbook.md#upload-a-blob",
              "../../" ++ examples, "../../" ++ appReadme])
  , (guide, ["README.md", "cookbook.md", "#configure-a-live-server", "#select-packages",
             "cookbook.md#stream-an-answer", "cookbook.md#handle-typed-failures",
             "cookbook.md#test-a-downstream-streaming-caller-offline",
             "../../" ++ examples, "../../" ++ liveExample, "../../" ++ appReadme, "../../" ++ appManifest])
  , (cookbook, ["public-client-guide.md#run-chat-offline", "#handle-typed-failures",
                "../../" ++ examples, "../../" ++ structuredExample, "../../" ++ appFixture])
  ]

readmeBase :: String
readmeBase = "https://github.com/black-belt-badger/ollama-client/blob/ff62d376b82ef3dfe000a9e3f56a06b215e834c3/"

checkDocs :: FilePath -> [FilePath] -> IO ()
checkDocs root docs = do
  forM_ ["CLAUDE.md", "GEMINI.md"] $ \name -> do
    contents <- readUtf8 (root </> name)
    require (lines contents == ["@AGENTS.md"])
      ("Expected shared instruction import in " ++ name ++ ": @AGENTS.md")
  let requiredLinks = Map.fromList $
        [ (".github/copilot-instructions.md", ["../AGENTS.md", "../.agents/HARNESS.md"])
        , ("AGENTS.md", [".agents/HARNESS.md", ".agents/present.md", ".agents/workflow-v1.md",
                         ".agents/agents/haskell-reviewer.md", "CONTRIBUTING.md#focused-checks",
                         "CONTRIBUTING.md#closeout"])
        , ("README.md", [readmeBase ++ manual, readmeBase ++ guide ++ "#run-chat-offline",
                         "https://hackage.haskell.org/package/ollama-client-0.1.0.0",
                         "https://github.com/black-belt-badger/ollama-client/blob/main/.agents/present.md"])
        ] ++ readerLinks
  forM_ (Map.keys requiredLinks) $ \name -> require (name `elem` docs) ("Missing reader page: " ++ name)
  forM_ docs $ \name -> do
    targets <- markdownTargets <$> readUtf8 (root </> name)
    forM_ (Map.findWithDefault [] name requiredLinks) $ \link ->
      require (link `elem` targets) ("Missing reader link in " ++ name ++ ": " ++ link)
    checkTargets root name targets
  putStrLn ("Verified Markdown links and provider instruction imports in " ++ root)

checkLinks :: FilePath -> FilePath -> IO ()
checkLinks root name = markdownTargets <$> readUtf8 (root </> name) >>= checkTargets root name

checkTargets :: FilePath -> FilePath -> [String] -> IO ()
checkTargets root name targets = forM_ targets $ \link -> do
  let (linkPath, fragment) = break (== '#') link
      (path, _) = break (== '?') linkPath
  external <- isExternalLink path
  case stripPrefix readmeBase path of
    Just local | name == "README.md" -> checkLocalLink root name link local fragment
    _ -> unless external $ do
      checkLocalLink root name link path fragment
      when (name == "README.md" && not (null path)) $
        die ("Relative file link on Hackage: " ++ link)

checkLocalLink :: FilePath -> FilePath -> String -> String -> String -> IO ()
checkLocalLink root name link rawPath fragmentRaw = do
  pathName <- decodePercent rawPath
  fragment <- decodePercent (drop 1 fragmentRaw)
  let diagnostic = "Broken documentation link in " ++ name ++ ": " ++ link
  relative <- maybe (die diagnostic) pure (resolveTarget name pathName)
  exists <- withinCheckout (null fragment) root (splitDirectories relative)
  require exists diagnostic
  let target = root </> relative
  when (takeExtension target == ".md" && not (null fragment)) $ do
    anchors <- headingAnchors <$> readUtf8 target
    require (Text.pack fragment `elem` anchors)
      ("Broken documentation heading link in " ++ name ++ ": " ++ link)
  when (takeExtension target == ".html" && not (null fragment)) $ do
    anchors <- htmlAnchors . parseTags <$> readUtf8 target
    require (Set.member fragment anchors)
      ("Missing rendered heading in " ++ target ++ ": #" ++ fragment)
  where
    withinCheckout allowDirectory = walk
      where
        walk _ [] = pure allowDirectory
        walk parent (entry : rest) = do
          let path = parent </> entry
          status <- tryJust (\e -> if isDoesNotExistError e then Just () else Nothing)
            (getSymbolicLinkStatus path)
          case status of
            Left () -> pure False
            Right info
              | null rest -> pure (isRegularFile info || (allowDirectory && isDirectory info))
              | isDirectory info -> walk path rest
              | otherwise -> pure False

resolveTarget :: FilePath -> FilePath -> Maybe FilePath
resolveTarget page target
  | isAbsolute path = Nothing
  | otherwise = foldr (</>) "" . reverse <$> foldM step [] (splitDirectories path)
  where
    path = if null target then page else takeDirectory page </> target
    step parents "." = Just parents
    step [] ".." = Nothing
    step (_ : parents) ".." = Just parents
    step parents entry = Just (entry : parents)

checkHaddock :: FilePath -> IO ()
checkHaddock root = do
  indexLinks <- htmlTargets <$> readUtf8 (root </> "index.html")
  require (haddockPage `elem` indexLinks) "Missing Client module link in Haddock index"
  checkHaddockReader root

checkHaddockReader :: FilePath -> IO ()
checkHaddockReader root = do
  hrefs <- htmlTargets <$> readUtf8 (root </> haddockPage)
  forM_ hrefs $ \href -> do
    let path = takeWhile (\c -> c /= '?' && c /= '#') href
        pointsTo page = path == page || ("/" ++ page) `isSuffixOf` path
    when (any pointsTo guidePages) $
      die ("Haddock must link to the rendered Client guides: " ++ href)
    when (any (pointsTo . renderedGuide) guidePages) $ do
      external <- isExternalLink path
      require (not external) ("Haddock must use the bundled Client guides: " ++ href)
  forM_ haddockLinks $ \link ->
    require (link `elem` hrefs) ("Missing rendered reader link: " ++ link)
  checkTargets root haddockPage haddockLinks
  forM_ readerLinks $ \(page, required) -> do
    let rendered = renderedGuide page
    links <- htmlTargets <$> readUtf8 (root </> rendered)
    forM_ (map renderedLink required) $ \link ->
      require (link `elem` links) ("Missing rendered reader link in " ++ rendered ++ ": " ++ link)
    checkTargets root rendered links
  checkLinks root appReadme
  forM_ haddockSymbols $ \symbol -> do
    let names = [prefix ++ namespace ++ symbol
                | prefix <- ["", haddockPage], namespace <- ["#v:", "#t:"]]
    require (any (`elem` hrefs) names) ("Missing Client Haddock symbol link: " ++ symbol)

haddockPage :: FilePath
haddockPage = "Ollama-Native-Client.html"

haddockLinks :: [String]
haddockLinks =
  [ renderedGuide manual, renderedGuide guide ++ "#run-chat-offline"
  , renderedGuide guide ++ "#select-packages", renderedGuide guide ++ "#configure-a-live-server"
  , renderedGuide guide ++ "#choose-origins-and-credentials", renderedGuide guide ++ "#set-deadlines-and-cancel"
  , renderedGuide cookbook ++ "#stream-an-answer", renderedGuide cookbook ++ "#handle-typed-failures"
  , renderedGuide cookbook ++ "#decode-structured-output", renderedGuide cookbook ++ "#upload-a-blob"
  , examples, liveExample, appReadme
  ]

apiRepository :: String
apiRepository = "https://github.com/black-belt-badger/ollama-api"

lockedApiRevision :: [FilePath] -> IO String
lockedApiRevision locks = do
  revisions <- mapM readLock locks
  case nub revisions of
    [pin] -> pure pin
    _ -> die ("Expected a single API revision across the Stack locks: " ++ show (zip locks revisions))
  where
    -- Stack writes the revision immediately before the Git URL in both
    -- the completed and original entries for a Git dependency.
    readLock lock = do
      rows <- lines <$> readUtf8 lock
      let pins = [pin | (row, next) <- zip rows (drop 1 rows),
                        next == "    git: " ++ apiRepository ++ ".git",
                        Just pin <- [stripPrefix "    commit: " row]]
      case pins of
        [completed, original] | completed == original && length completed == 40
                                && all isHexDigit completed -> pure completed
        _ -> die ("Expected matching completed and original API revisions in " ++ lock)

checkGuideApiRevision :: FilePath -> String -> IO ()
checkGuideApiRevision root pin = do
  tags <- parseTags <$> readUtf8 (root </> renderedGuide guide)
  let startsSection (TagOpen "h2" _) = True
      startsSection _ = False
      hasId ident (TagOpen "h2" attrs) = lookup "id" attrs == Just ident
      hasId _ _ = False
      section ident = tagTargets (takeWhile (not . startsSection) (drop 1 (dropWhile (not . hasId ident) tags)))
      tree = apiRepository ++ "/tree/"
      selections = filter (isPrefixOf tree) (section "select-packages")
  require ("#select-packages" `elem` section "run-chat-offline")
    "Bundled Chat walkthrough must link to the package selection instructions"
  require (selections == [tree ++ pin])
    ("Bundled guide API revision must match the Stack locks: expected " ++ tree ++ pin ++ ", found " ++ show selections)
  putStrLn ("Verified bundled guide API revision " ++ pin)

haddockSymbols :: [String]
haddockSymbols =
  [ "withClient", "runSingle", "setServer", "runStream", "runStreamWithTerminal", "ClientError"
  , "runStructuredChat", "runStructuredGenerate", "StructuredOutputError", "runUpload", "UploadSource"
  ]

-- Cabal's Hackage layout includes the highlighted source for hidden modules.
-- Stage a validated archive before changing any generated HTML.
hackageRoot :: FilePath
hackageRoot = "ollama-client-0.1.0.0-docs"

withStagedDocs :: FilePath -> FilePath -> (FilePath -> [FilePath] -> IO ()) -> IO ()
withStagedDocs archive staging action = do
  verified <- documentationTree hackageRoot archive
  _ <- stageArchive staging verified
  action (staging </> hackageRoot) (map (makeRelative hackageRoot) (fileNames verified))

prepareHackageDocs :: FilePath -> FilePath -> [FilePath] -> IO ()
prepareHackageDocs raw output locks = do
  apiRevision <- lockedApiRevision locks
  bracket (mkdtemp (output </> "staging.XXXXXX")) removePathForcibly $ \work -> do
    let staging = work </> "source"
        verification = work </> "verified"
        filename = hackageRoot ++ ".tar.gz"
        repaired = work </> filename
    createDirectory staging
    withStagedDocs raw staging $ \root files -> do
      when (generatedPathsPage `elem` files) (removeFile (root </> generatedPathsPage))
      repairHaddock root
      repairSourceAnchors (root </> "src")
    -- Staging and HTML repair create fresh timestamps and inherit local ownership.
    callProcess "tar"
      [ "--format=ustar", "--sort=name", "--mtime=@0"
      , "--owner=0", "--group=0", "--numeric-owner", "--mode=u=rwX,go=rX"
      , "-czf", repaired, "-C", staging, hackageRoot
      ]
    createDirectory verification
    withStagedDocs repaired verification (checkHackageLinks apiRevision)
    createLink repaired (output </> filename)

checkHackageDocs :: FilePath -> [FilePath] -> IO ()
checkHackageDocs archive locks = do
  apiRevision <- lockedApiRevision locks
  temporary <- getTemporaryDirectory
  bracket (mkdtemp (temporary </> "client-haddock.XXXXXX")) removePathForcibly $ \staging ->
    withStagedDocs archive staging (checkHackageLinks apiRevision)

hiddenAttributions :: [String]
hiddenAttributions = map ("Ollama.Native.Client." ++) ["Config", "Runtime", "Stream", "Structured"]

modulePage :: String -> FilePath
modulePage name = map (\c -> if c == '.' then '-' else c) name ++ ".html"

-- Haddock assigns a type and its same-named constructor the same source
-- fragment. Keep existing inbound links on the declaration and retarget
-- the constructor's own link. Preserve all unrelated markup byte for byte.
repairSourceAnchors :: FilePath -> IO ()
repairSourceAnchors directory = do
  pages <- listDirectory directory
  forM_ pages $ \file -> when (takeExtension file == ".html") $ do
    let path = directory </> file
    original <- BS8.readFile path
    let repaired = BS8.concat (rewrite file Set.empty original)
    when (original /= repaired) (BS8.writeFile path repaired)
  where
    marker = "<span id=\""
    rewrite file seen input =
      case BS8.breakSubstring marker input of
        (before, rest) | BS8.null rest -> [before]
        (before, rest) ->
          let (key, suffix) = BS8.break (== '"') (BS8.drop (BS8.length marker) rest)
              link = "\"><span class=\"annot\"><a href=\"" <> BS8.pack file <> "#"
              (target, after)
                | Set.member key seen = (key <> "-constructor", redirect link key suffix)
                | otherwise = (key, suffix)
          in before : marker : target : rewrite file (Set.insert key seen) after
    redirect link key suffix =
      case BS8.stripPrefix (link <> key <> "\"") suffix of
        Just trailing -> link <> key <> "-constructor\"" <> trailing
        Nothing -> suffix

-- Haddock 2.31 links instance provenance to module pages even when the archive
-- only includes the corresponding highlighted source. Keep all other HTML.
repairHaddock :: FilePath -> IO ()
repairHaddock root = do
  let page = root </> haddockPage
      redirect html hidden = do
        let prefix = "Defined in <a href=\""
            original = prefix <> BS8.pack (modulePage hidden) <> "\""
            source = "src/" ++ hidden ++ ".html"
            chunks = splitBytes original html
        if original `BS.isInfixOf` html
          then do
            exists <- doesFileExist (root </> source)
            require exists ("Missing hyperlinked Haddock source: " ++ source)
            putStrLn (modulePage hidden ++ " -> " ++ source ++ " (" ++ show (length chunks - 1) ++ " links)")
            pure (BS.intercalate (prefix <> BS8.pack source <> "\"") chunks)
          else pure html
  html <- BS.readFile page
  redirected <- foldM redirect html hiddenAttributions
  let repaired = repairInstanceAnchors redirected
  when (repaired /= html) (BS.writeFile page repaired)

splitBytes :: BS.ByteString -> BS.ByteString -> [BS.ByteString]
splitBytes delimiter input =
  let (prefix, rest) = BS.breakSubstring delimiter input
  in prefix : if BS.null rest then [] else splitBytes delimiter (BS.drop (BS.length delimiter) rest)

-- Haddock emits bare method anchors inside instances without defining them.
-- Each method signature gets a target scoped to its enclosing instance.
repairInstanceAnchors :: BS.ByteString -> BS.ByteString
repairInstanceAnchors html = case splitBytes details html of
  first : instances -> BS.intercalate details (first : map repair instances)
  [] -> html
  where
    details = "<details id=\"i:id:"
    method = "<p class=\"src\"><a href=\"#v:"
    repair instanceHTML =
      let (instanceId, _) = BS8.break (== '"') instanceHTML
          (body, rest) = BS.breakSubstring "</details>" instanceHTML
      in case splitBytes method body of
        first : methods -> first <> BS.concat (map (addAnchor instanceId) methods) <> rest
        [] -> instanceHTML
    addAnchor instanceId signature =
      let (name, suffix) = BS8.break (== '"') signature
          (declaration, rest) = BS.breakSubstring "</p>" suffix
          original = "\"#v:" <> name <> "\""
          anchor = "i:id:" <> instanceId <> ":v:" <> name
      in "<p class=\"src\" id=\"" <> anchor <> "\"><a href=\"#" <> anchor <>
         BS.intercalate ("\"#" <> anchor <> "\"") (splitBytes original declaration) <> rest

-- Cabal generates this private module with the installation directories of
-- the machine building the docs. Incoming links must pass the normal link
-- check against the retained files after we omit its source page.
generatedPathsPage :: FilePath
generatedPathsPage = "src/Paths_ollama_client.html"

checkPortable :: FilePath -> BS.ByteString -> IO ()
checkPortable member bytes =
  require (not (any (`BS.isInfixOf` folded) roots || any localUrl (drop 1 urls)))
    ("Machine-local path in Haddock member: " ++ member)
  where
    folded = BS8.map toLower bytes
    roots = ["/home/", "/users/", "/root/", "/tmp/", "/private/var/folders/",
             "/workspace/", "/workspaces/", "/.codex/worktrees/", "/.stack-work/",
             ":\\users\\", ":\\temp\\", "\\appdata\\local\\temp\\"]
    urls = splitBytes "file:/" folded
    -- Haddock's JavaScript help quotes the bare "file://" scheme. Only a
    -- following path or authority makes that example a local resource URL.
    localUrl suffix = case BS8.uncons suffix of
      Just ('/', rest) -> case BS8.uncons rest of
        Just (c, _) -> c `notElem` (" \t\n\r\"'<>`)" :: String)
        Nothing -> False
      _ -> True

checkHackageLinks :: String -> FilePath -> [FilePath] -> IO ()
checkHackageLinks apiRevision root files = do
  require (generatedPathsPage `notElem` files) "Unexpected generated Paths source page"
  forM_ files $ \file -> BS.readFile (root </> file) >>= checkPortable file
  indexLinks <- htmlTargets <$> readUtf8 (root </> "doc-index.html")
  require (any ((== haddockPage) . takeWhile (/= '#')) indexLinks)
    "Missing Client module link in Hackage Haddock index"
  forM_ hiddenAttributions $ \hidden ->
    require (modulePage hidden `notElem` files) ("Unexpected hidden Haddock module page: " ++ hidden)
  pages <- forM (filter ((== ".html") . takeExtension) files) $ \page -> do
    tags <- parseTags <$> readUtf8 (root </> page)
    -- Highlighted source can divide a visible path across tags, and HTML
    -- entities can encode either text or attribute values.
    checkPortable page (Encoding.encodeUtf8 (Text.pack (concat [t | TagText t <- tags])))
    forM_ [v | TagOpen _ attrs <- tags, (_, v) <- attrs] $
      checkPortable page . Encoding.encodeUtf8 . Text.pack
    let targets = Set.fromList
          [value | TagOpen name attrs <- tags, (key, value) <- attrs,
            (name, key) `elem` [("a", "href"), ("link", "href"), ("script", "src"), ("img", "src")]]
    pure (page, (targets, htmlAnchors tags))
  let indexed = Map.fromList pages
      members = Set.fromList files
  broken <- fmap concat $ forM pages $ \(page, (targets, _)) -> do
    fmap concat $ forM (Set.toAscList targets) $ \link -> do
      let (linkPath, fragmentRaw) = break (== '#') link
          (rawPath, _) = break (== '?') linkPath
          diagnostic = "Broken Haddock archive link in " ++ page ++ ": " ++ link
      external <- isExternalLink rawPath
      if "file:" `isPrefixOf` map toLower rawPath
        then pure [diagnostic]
        else if external || "/package/" `isPrefixOf` rawPath
          then pure []
          else do
            path <- decodePercent rawPath
            fragment <- decodePercent (drop 1 fragmentRaw)
            let valid target = Set.member target members &&
                  (null fragment || maybe True (Set.member fragment . snd) (Map.lookup target indexed))
            pure [diagnostic | not (maybe False valid (resolveTarget page path))]
  require (null broken) (unlines broken)
  checkHaddockReader root
  checkGuideApiRevision root apiRevision
  putStrLn ("Verified file and fragment links in " ++ show (length pages) ++ " Haddock archive pages")

docFixtures :: FilePath -> IO ()
docFixtures checker = do
  temporary <- getTemporaryDirectory
  bracket (mkdtemp (temporary </> "client-doc-check.XXXXXX")) removePathForcibly $ \scratch -> do
    let fixture = scratch </> "guide.md"
        run = readProcessWithExitCode checker ["doc-fixture", scratch, "guide.md"] ""
    writeFile (scratch </> "target.md") "# Run Chat offline\n"
    createSymbolicLink "target.md" (scratch </> "alias.md")
    writeFile fixture $ unlines
      [ "[reference][target]"
      , "[target]: target.md#run-chat-offline"
      , "Inline <a href='target.md'>link</a>."
      , ""
      , "<div><a href='target.md'>block link</a></div>"
      , ""
      , "```markdown"
      , "[ignored](missing.md) <a href='missing.md'>ignored</a>"
      , "```"
      ]
    (code, out, err) <- run
    require (code == ExitSuccess) ("Valid documentation fixture failed: " ++ out ++ err)
    forM_ [ ("Inline <a href='missing.md'>link</a>", "Broken documentation link")
          , ("<div><a href='missing.md'>block link</a></div>", "Broken documentation link")
          , ("[Bad heading](target.md#unknown)", "Broken documentation heading link")
          , ("[Symlink](alias.md)", "Broken documentation link")
          , ("[Outside root](../guide.md)", "Broken documentation link")
          ] $ \(source, diagnostic) -> do
      writeFile fixture source
      (result, stdout, stderr) <- run
      require (result /= ExitSuccess && diagnostic `isInfixOf` (stdout ++ stderr))
        ("Expected " ++ diagnostic ++ " for " ++ source ++ ": " ++ stdout ++ stderr)
    writeFile (scratch </> "README.md") "[Guide](target.md)"
    (status, output, errors) <- readProcessWithExitCode checker ["doc-fixture", scratch, "README.md"] ""
    require (status /= ExitSuccess && "Relative file link on Hackage" `isInfixOf` (output ++ errors))
      "Expected a relative README file link to fail even when the file exists"
    renderedFixtures checker scratch
    putStrLn "Documentation link fixtures passed"

renderedFixtures :: FilePath -> FilePath -> IO ()
renderedFixtures checker root = do
  forM_ (guidePages ++ exampleFiles) $ \file -> do
    createDirectoryIfMissing True (takeDirectory (root </> file))
    copyFile file (root </> file)
  renderGuides root
  let anchors = renderTags . concatMap (\href -> [TagOpen "a" [("href", href)], TagText "link", TagClose "a"])
      writeModule links = writeFile (root </> haddockPage) (anchors (links ++ map ("#v:" ++) haddockSymbols))
      run = readProcessWithExitCode checker ["haddock", root] ""
      reject diagnostic = do
        (code, out, err) <- run
        require (code /= ExitSuccess && diagnostic `isInfixOf` (out ++ err))
          ("Expected rendered fixture to fail with " ++ diagnostic ++ ": " ++ out ++ err)
  writeFile (root </> "index.html") (anchors [haddockPage])
  writeModule haddockLinks
  (code, out, err) <- run
  require (code == ExitSuccess) ("Valid rendered fixture failed: " ++ out ++ err)
  writeModule [renderedGuide manual, renderedGuide guide, renderedGuide cookbook, examples, liveExample]
  reject "Missing rendered reader link"
  writeModule (haddockLinks ++ [guide ++ "#run-chat-offline"])
  reject "Haddock must link to the rendered Client guides"
  writeModule (haddockLinks ++ ["https://github.com/example/client/blob/old/" ++ renderedGuide guide ++ "#run-chat-offline"])
  reject "Haddock must use the bundled Client guide"
  writeModule haddockLinks
  writeFile (root </> renderedGuide guide) "<h2>Run Chat offline</h2>"
  reject "Missing rendered heading"
  renderGuides root
  removeFile (root </> examples)
  reject "Broken documentation link"
  copyFile examples (root </> examples)
  removeFile (root </> appManifest)
  reject "Broken documentation link"
  copyFile appManifest (root </> appManifest)
  hackageFixtures checker root (anchors (haddockLinks ++ map ("#v:" ++) haddockSymbols))

hackageFixtures :: FilePath -> FilePath -> String -> IO ()
hackageFixtures checker root moduleHtml = do
  let input = root </> "input"
      tree = input </> hackageRoot
      output = root </> "output"
      raw = root </> "raw.tar.gz"
      hidden = "Ollama.Native.Client.Config"
      source = "src/" ++ hidden ++ ".html"
      page = tree </> haddockPage
      lock = root </> "stack.yaml.lock"
      otherLock = root </> "other.yaml.lock"
      oldRevision = "4733e4d47d3b259fe4c00942835c35a8dae3b724"
      commit = "    commit: " ++ oldRevision
      gitUrl = "    git: " ++ apiRepository ++ ".git"
      attribution = "Defined in <a href=\"" ++ modulePage hidden ++ "\">Config</a>"
      method ident = "<details id=\"i:id:" ++ ident ++ "\"><p class=\"src\"><a href=\"#v:show\">show</a></p></details>"
      symbols = concatMap (\name -> "<span id=\"v:" ++ name ++ "\"></span>") haddockSymbols
      broken = moduleHtml ++ symbols ++ attribution ++ method "one" ++ method "two"
      pack = callProcess "tar" ["--format=ustar", "-czf", raw, "-C", input, hackageRoot]
      run args = readProcessWithExitCode checker args ""
      prepare = run ["prepare-hackage-docs", raw, output, lock]
      rejected diagnostic (code, out, err) =
        require (code /= ExitSuccess && diagnostic `isInfixOf` (out ++ err))
          ("Expected Haddock archive rejection for " ++ diagnostic ++ ": " ++ out ++ err)
      empty = listDirectory output >>= \files -> require (null files) "Rejected Haddock archive left output"
  createDirectoryIfMissing True (takeDirectory (tree </> source))
  createDirectory output
  copyFile "stack.yaml.lock" lock
  writeFile otherLock $ unlines ["packages:", "- completed:", commit, gitUrl, "  original:", commit, gitUrl]
  forM_ (["index.html"] ++ guidePages ++ map renderedGuide guidePages ++ exampleFiles) $ \file -> do
    createDirectoryIfMissing True (takeDirectory (tree </> file))
    copyFile (root </> file) (tree </> file)
  writeFile (tree </> source) "<p>Config source</p>"
  writeFile (tree </> generatedPathsPage) "<p>/var/tmp/local-build</p>"
  copyFile (tree </> "index.html") (tree </> "doc-index.html")
  writeFile page broken
  pack
  run ["check-hackage-docs", raw, lock] >>= rejected "Unexpected generated Paths source page"
  run ["prepare-hackage-docs", raw, output, lock, otherLock] >>= rejected "single API revision across the Stack locks"
  empty
  writeFile page (broken ++ "<a href=\"" ++ generatedPathsPage ++ "\">generated</a>")
  pack
  prepare >>= rejected generatedPathsPage
  empty
  writeFile page broken
  forM_ [("extra.bin", "prefix\NUL/home/build-user/secret"),
         ("extra.bin", "C:\\Users\\fixture\\build"),
         ("extra.js", "const value = 'FiLe:///private/build';"),
         ("extra.html", "<span>/tm</span><span>p/secret</span>"),
         ("extra.html", "<div title='/&#x68;ome/build-user'>help</div>")] $ \(name, content) -> do
    BS8.writeFile (tree </> name) content
    pack
    prepare >>= rejected ("Machine-local path in Haddock member: " ++ name)
    empty
    removeFile (tree </> name)
  BS8.writeFile (tree </> "help.js") "help('file://')"
  writeFile page (broken ++ "<a href=\"#absent\">broken</a>")
  pack
  prepare >>= rejected "#absent"
  empty
  writeFile page broken
  createSymbolicLink haddockPage (tree </> "alias.html")
  pack
  prepare >>= rejected "Unexpected TAR member typeflag"
  empty
  removeFile (tree </> "alias.html")
  let htmlGuide = renderedGuide guide
      replacePin tag@(TagOpen "a" attrs)
        | Just href <- lookup "href" attrs
        , (apiRepository ++ "/tree/") `isPrefixOf` href =
          TagOpen "a" (("href", apiRepository ++ "/tree/" ++ oldRevision) : filter ((/= "href") . fst) attrs)
        | otherwise = tag
      replacePin tag = tag
  rendered <- readUtf8 (root </> htmlGuide)
  writeFile (tree </> htmlGuide) (renderTags (map replacePin (parseTags rendered)))
  pack
  prepare >>= rejected "Bundled guide API revision must match the Stack locks"
  empty
  copyFile (root </> htmlGuide) (tree </> htmlGuide)
  pack
  (code, out, err) <- prepare
  require (code == ExitSuccess) ("Valid Hackage documentation did not repair: " ++ out ++ err)
  original <- readUtf8 page
  require (original == broken) "Haddock preparation modified the source tree"
  putStrLn "Hackage archive link and staging fixtures passed"
