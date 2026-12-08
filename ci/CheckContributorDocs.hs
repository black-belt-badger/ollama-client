module Main (main) where

import Control.Exception (IOException, bracket, try, tryJust)
import Control.Monad (foldM, forM_, unless)
import Data.Char (isAlphaNum, isSpace, toLower)
import Data.List (isInfixOf, isPrefixOf, stripPrefix)
import System.Directory (createDirectory, getTemporaryDirectory, removePathForcibly)
import System.Environment (getArgs)
import System.Exit (die)
import System.FilePath ((</>), isAbsolute, splitDirectories, takeDirectory, takeExtension)
import System.IO (readFile')
import System.IO.Error (isDoesNotExistError)
import System.Posix.Files (createSymbolicLink, getSymbolicLinkStatus, isDirectory, isRegularFile)
import System.Posix.Temp (mkdtemp)

main :: IO ()
main = do
  args <- getArgs
  case args of
    ["--self-test"] -> fixtures
    root : docs@(_ : _) -> checkDocs root docs
    _ -> die "Usage: runghc ci/CheckContributorDocs.hs ROOT MARKDOWN_FILES... | --self-test"

checkDocs :: FilePath -> [FilePath] -> IO ()
checkDocs root docs = do
  forM_ ["CLAUDE.md", "GEMINI.md"] $ \name -> do
    contents <- readDoc name
    unless (lines contents == ["@AGENTS.md"]) $
      fail ("Expected @AGENTS.md in " ++ name)
  let copilot = ".github/copilot-instructions.md"
  instructions <- readDoc copilot
  unless ("../AGENTS.md" `elem` markdownLinks instructions) $
    fail ("Expected ../AGENTS.md link in " ++ copilot)
  _ <- readDoc "AGENTS.md"
  forM_ docs $ \name -> do
    contents <- readDoc name
    forM_ (markdownLinks contents) $ \link ->
      unless (any (`isPrefixOf` link) ["https://", "http://", "mailto:"]) $ do
        let (path, hash) = break (== '#') link
            diagnostic = "Broken contributor link in " ++ name ++ ": " ++ link
        target <- if null path then pure name else case resolve (takeDirectory name) path of
          Just relative -> pure relative
          Nothing -> fail diagnostic
        exists <- regularFileWithin root target
        unless exists (fail diagnostic)
        unless (null (drop 1 hash) || takeExtension target /= ".md") $ do
          markdown <- readFile' (root </> target)
          unless (drop 1 hash `elem` headings markdown) $
            fail ("Broken contributor heading in " ++ name ++ ": " ++ link)
  putStrLn ("Verified contributor links and assistant entry points in " ++ root)
  where
    readDoc name = do
      unless (resolve "." name == Just name) (fail ("Invalid contributor document path: " ++ name))
      regular <- regularFileWithin root name
      unless regular (fail ("Expected regular contributor document: " ++ name))
      readFile' (root </> name)

-- Check the repository's inline links and ATX headings outside fenced examples.
markdownLinks :: String -> [String]
markdownLinks = concatMap links . proseLines
  where
    links [] = []
    links line@(_ : rest) = case stripPrefix "](" line of
      Just destination -> case break (== ')') destination of
        (target, ')' : after) | not (null target) -> target : links after
        _ -> links rest
      Nothing -> links rest

headings :: String -> [String]
headings markdown =
  [ slug heading
  | line <- proseLines markdown
  , let (hashes, suffix) = span (== '#') (dropWhile (== ' ') line)
  , not (null hashes) && length hashes <= 6
  , ' ' : heading <- [suffix]
  ]
  where
    slug = map (\c -> if c == ' ' then '-' else c)
      . filter (\c -> isAlphaNum c || c `elem` " -_") . map toLower . unwords . words

proseLines :: String -> [String]
proseLines = scan Nothing . lines
  where
    scan _ [] = []
    scan fence (line : rest) =
      let start = dropWhile (== ' ') line
      in case fence of
        Just (character, marker) ->
          case stripPrefix marker start of
            Just suffix | all (\c -> c == character || isSpace c) suffix -> scan Nothing rest
            _ -> scan fence rest
        Nothing -> case start of
          c : _ | c `elem` "`~", let marker = takeWhile (== c) start, length marker >= 3 ->
            scan (Just (c, marker)) rest
          _ -> line : scan Nothing rest

resolve :: FilePath -> FilePath -> Maybe FilePath
resolve directory path
  | isAbsolute path = Nothing
  | otherwise = foldr (</>) "" . reverse <$> foldM step [] (splitDirectories (directory </> path))
  where
    step parents "." = Just parents
    step [] ".." = Nothing
    step (_ : parents) ".." = Just parents
    step parents name = Just (name : parents)

regularFileWithin :: FilePath -> FilePath -> IO Bool
regularFileWithin root relative = walk root (splitDirectories relative)
  where
    walk _ [] = pure False
    walk parent (name : rest) = do
      let path = parent </> name
      status <- tryJust (\e -> if isDoesNotExistError e then Just () else Nothing)
        (getSymbolicLinkStatus path)
      case status of
        Left () -> pure False
        Right entry
          | null rest -> pure (isRegularFile entry)
          | isDirectory entry -> walk path rest
          | otherwise -> pure False

fixtures :: IO ()
fixtures = do
  temporary <- getTemporaryDirectory
  bracket (mkdtemp (temporary </> "contributor-docs-fixtures.XXXXXX")) removePathForcibly fixture

fixture :: FilePath -> IO ()
fixture root = do
  let files = ["AGENTS.md", "CLAUDE.md", "GEMINI.md", ".github/copilot-instructions.md", "guide/README.md"]
      write name = writeFile (root </> name)
      check = checkDocs root files
      reject diagnostic = do
        result <- try check
        case result of
          Left err | diagnostic `isInfixOf` show (err :: IOException) -> pure ()
          _ -> fail ("Expected contributor fixture to fail with " ++ diagnostic ++ ", got " ++ show result)
  createDirectory (root </> ".github")
  createDirectory (root </> "guide")
  write "AGENTS.md" "# Shared instructions\n"
  write "CLAUDE.md" "@AGENTS.md\n"
  write "GEMINI.md" "@AGENTS.md\n"
  write ".github/copilot-instructions.md" "Read [AGENTS.md](../AGENTS.md).\n"
  write "guide/README.md" "[Shared](../AGENTS.md#shared-instructions)\n```md\n[x](missing)\n```\n"
  check
  write "GEMINI.md" "@MISSING.md\n"
  reject "Expected @AGENTS.md in GEMINI.md"
  write "GEMINI.md" "@AGENTS.md\n"
  write ".github/copilot-instructions.md" "Read AGENTS.md.\n"
  reject "Expected ../AGENTS.md link"
  write ".github/copilot-instructions.md" "Read [AGENTS.md](../AGENTS.md).\n"
  write "guide/README.md" "[Shared](../AGENTS.md#missing)\n"
  reject "Broken contributor heading"
  write "guide/README.md" "[Shared](../missing.md)\n"
  reject "Broken contributor link"
  write "guide/README.md" "[Shared](../../AGENTS.md)\n"
  reject "Broken contributor link"
  createSymbolicLink "../AGENTS.md" (root </> "guide/link.md")
  write "guide/README.md" "[Shared](link.md)\n"
  reject "Broken contributor link"
  putStrLn "Contributor link fixtures passed"
