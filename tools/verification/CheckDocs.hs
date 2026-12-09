module CheckDocs (checkDocs, checkGuides, checkHaddock, checkLinks, docFixtures, renderGuides) where

import qualified CMarkGFM as Markdown
import Control.Exception (bracket, tryJust)
import Control.Monad (foldM, forM_, unless, when)
import qualified Data.ByteString as Bytes
import Data.Char (GeneralCategory (..), generalCategory, isLetter, isMark, toLower)
import Data.List (isInfixOf, mapAccumL)
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Encoding
import DocLinks (decodePercent, isExternalLink, readUtf8)
import GuideHttp (withGuideSite)
import System.Directory (copyFile, createDirectoryIfMissing, getTemporaryDirectory, removeFile, removePathForcibly)
import System.Exit (ExitCode (..), die)
import System.FilePath ((</>), isAbsolute, replaceExtension, splitDirectories, takeDirectory, takeExtension, takeFileName)
import System.IO.Error (isDoesNotExistError)
import System.Posix.Files (createSymbolicLink, getSymbolicLinkStatus, isDirectory, isRegularFile)
import System.Posix.Temp (mkdtemp)
import System.Process (readProcessWithExitCode)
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
htmlTargets html =
  [href | TagOpen name attrs <- parseTags html, map toLower name == "a",
          Just href <- [lookup "href" [(map toLower key, value) | (key, value) <- attrs]]]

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

guidePages :: [FilePath]
guidePages = [manual, guide, cookbook]

guideHtml :: [FilePath]
guideHtml = map (flip replaceExtension "html") guidePages

exampleFiles :: [FilePath]
exampleFiles = [examples, liveExample, structuredExample]

readerLinks :: [(FilePath, [String])]
readerLinks =
  [ (manual, ["public-client-guide.md#run-chat-offline", "public-client-guide.md#configure-a-live-server",
              "cookbook.md#stream-an-answer", "cookbook.md#handle-typed-failures",
              "cookbook.md#decode-structured-output", "../../" ++ examples])
  , (guide, ["README.md", "cookbook.md", "#configure-a-live-server", "#select-packages",
             "cookbook.md#stream-an-answer", "cookbook.md#handle-typed-failures",
             "../../" ++ examples, "../../" ++ liveExample])
  , (cookbook, ["public-client-guide.md#run-chat-offline", "#handle-typed-failures",
                "../../" ++ examples, "../../" ++ structuredExample])
  ]

-- Only the three sibling user guides change destinations in the HTML edition.
renderedLink :: String -> String
renderedLink href =
  let (path, suffix) = break (`elem` "?#") href
  in if path `elem` map takeFileName guidePages then replaceExtension path "html" ++ suffix else href

headingTag :: String -> Bool
headingTag name = name `elem` ["h1", "h2", "h3", "h4", "h5", "h6"]

renderGuides :: FilePath -> IO ()
renderGuides = visitGuides Bytes.writeFile

checkGuides :: FilePath -> IO ()
checkGuides = visitGuides $ \file expected -> do
  actual <- Bytes.readFile file
  require (actual == expected) ("Stale rendered guide: " ++ file ++ ". Run ./tools/verify-release --render-guides")

visitGuides :: (FilePath -> Bytes.ByteString -> IO ()) -> FilePath -> IO ()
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
  output (root </> replaceExtension page "html") (Encoding.encodeUtf8 (Text.pack html))
  where
    addNavigation (anchor : rest) (TagOpen name attrs) | headingTag name =
      (rest, TagOpen name (("id", anchor) : attrs))
    addNavigation ids (TagOpen "a" attrs) =
      (ids, TagOpen "a" [(key, if key == "href" then renderedLink val else val) | (key, val) <- attrs])
    addNavigation ids tag = (ids, tag)

checkDocs :: FilePath -> [FilePath] -> IO ()
checkDocs root docs = do
  forM_ ["CLAUDE.md", "GEMINI.md"] $ \name -> do
    contents <- readUtf8 (root </> name)
    require (lines contents == ["@AGENTS.md"])
      ("Expected shared instruction import in " ++ name ++ ": @AGENTS.md")
  let requiredLinks = Map.fromList $
        [ (".github/copilot-instructions.md", ["../AGENTS.md", "../.agents/HARNESS.md"])
        , ("AGENTS.md", [".agents/HARNESS.md", ".agents/present.md"])
        , ("README.md", [manual, guide ++ "#run-chat-offline"])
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
  unless external (checkLocalLink root name link path fragment)

checkLocalLink :: FilePath -> FilePath -> String -> String -> String -> IO ()
checkLocalLink root name link rawPath fragmentRaw = do
  pathName <- decodePercent rawPath
  fragment <- decodePercent (drop 1 fragmentRaw)
  let diagnostic = "Broken documentation link in " ++ name ++ ": " ++ link
      path = if null pathName then name else takeDirectory name </> pathName
  relative <- maybe (die diagnostic) pure (resolve path)
  exists <- withinCheckout (null fragment) root (splitDirectories relative)
  require exists diagnostic
  let target = root </> relative
  when (takeExtension target == ".md" && not (null fragment)) $ do
    anchors <- headingAnchors <$> readUtf8 target
    require (Text.pack fragment `elem` anchors)
      ("Broken documentation heading link in " ++ name ++ ": " ++ link)
  where
    resolve path
      | isAbsolute path = Nothing
      | otherwise = foldr (</>) "" . reverse <$> foldM step [] (splitDirectories path)
    step parents "." = Just parents
    step [] ".." = Nothing
    step (_ : parents) ".." = Just parents
    step parents entry = Just (entry : parents)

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

checkHaddock :: FilePath -> IO ()
checkHaddock root = do
  let index = "index.html"
  withGuideSite root ([index, haddockPage] ++ guideHtml ++ exampleFiles) $ \fetch -> do
    let follow page href = do
          (target, fragment, body) <- fetch page href
          unless (null fragment) $ do
            anchor <- decodePercent fragment
            let headings = [ident | TagOpen name attrs <- parseTags body, headingTag name, Just ident <- [lookup "id" attrs]]
            require (anchor `elem` headings) ("Missing rendered heading in " ++ target ++ ": #" ++ anchor)
          pure body
        expectLink page hrefs link =
          require (link `elem` hrefs) ("Missing rendered reader link in " ++ page ++ ": " ++ link)
    indexLinks <- htmlTargets <$> follow index index
    expectLink index indexLinks haddockPage
    hrefs <- htmlTargets <$> follow index haddockPage
    forM_ haddockLinks $ \link -> do
      expectLink haddockPage hrefs link
      _ <- follow haddockPage link
      pure ()
    forM_ haddockSymbols $ \symbol -> do
      let names = [prefix ++ namespace ++ symbol
                  | prefix <- ["", haddockPage], namespace <- ["#v:", "#t:"]]
      require (any (`elem` hrefs) names) ("Missing Client Haddock symbol link: " ++ symbol)
    forM_ readerLinks $ \(markdownPage, requiredLinks) -> do
      let page = replaceExtension markdownPage "html"
      links <- htmlTargets <$> follow page (takeFileName page)
      forM_ (map renderedLink requiredLinks) (expectLink page links)
      forM_ links $ \link -> do
        external <- isExternalLink link
        unless external $ do
          _ <- follow page link
          pure ()
  checkGuides root
  putStrLn ("Verified rendered Haddock reader links, headings and shipped examples over HTTP in " ++ root)

haddockPage :: FilePath
haddockPage = "Ollama-Native-Client.html"

haddockLinks :: [String]
haddockLinks =
  [ renderedLinkPage manual
  , renderedLinkPage guide ++ "#run-chat-offline"
  , renderedLinkPage guide ++ "#configure-a-live-server"
  , renderedLinkPage cookbook ++ "#stream-an-answer"
  , renderedLinkPage cookbook ++ "#handle-typed-failures"
  , renderedLinkPage cookbook ++ "#decode-structured-output"
  , examples
  , liveExample
  ]
  where renderedLinkPage page = replaceExtension page "html"

haddockSymbols :: [String]
haddockSymbols =
  [ "withClient", "runSingle", "setServer", "runStream", "runStreamWithTerminal", "ClientError"
  , "runStructuredChat", "runStructuredGenerate", "StructuredOutputError"
  ]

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
    renderedFixtures checker scratch
    putStrLn "Documentation link fixtures passed"

renderedFixtures :: FilePath -> FilePath -> IO ()
renderedFixtures checker root = do
  forM_ (guidePages ++ exampleFiles) $ \file -> do
    createDirectoryIfMissing True (takeDirectory (root </> file))
    copyFile file (root </> file)
  let anchors = renderTags . concatMap (\href -> [TagOpen "a" [("href", href)], TagText "link", TagClose "a"])
      writeModule links = writeFile (root </> haddockPage) (anchors (links ++ map ("#v:" ++) haddockSymbols))
      run = readProcessWithExitCode checker ["haddock", root] ""
      reject diagnostic = do
        (code, out, err) <- run
        require (code /= ExitSuccess && diagnostic `isInfixOf` (out ++ err))
          ("Expected rendered fixture to fail with " ++ diagnostic ++ ": " ++ out ++ err)
      walkthrough = root </> replaceExtension guide "html"
  renderGuides root
  writeFile (root </> "index.html") (anchors [haddockPage])
  writeModule haddockLinks
  (code, out, err) <- run
  require (code == ExitSuccess) ("Valid rendered fixture failed: " ++ out ++ err)
  writeModule [manual, guide, cookbook, examples, liveExample]
  reject "Missing rendered reader link"
  writeModule haddockLinks
  html <- readUtf8 walkthrough
  let withoutHeading (TagOpen name attrs) = TagOpen name (filter ((/= "run-chat-offline") . snd) attrs)
      withoutHeading tag = tag
  writeFile walkthrough (renderTags (map withoutHeading (parseTags html)))
  reject "Missing rendered heading"
  renderGuides root
  appendFile walkthrough "<!-- stale -->\n"
  reject "Stale rendered guide"
  renderGuides root
  removeFile (root </> examples)
  reject "Broken rendered reader link"
