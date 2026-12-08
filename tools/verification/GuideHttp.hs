{-# LANGUAGE OverloadedStrings #-}

module GuideHttp (withGuideSite) where

import Control.Monad (unless)
import qualified Data.ByteString.Lazy as Bytes
import Data.List (stripPrefix)
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Encoding
import qualified Network.HTTP.Client as HTTP
import Network.HTTP.Types (hContentType, status200, status404)
import Network.URI (parseURI, parseURIReference, relativeTo, uriAuthority, uriFragment, uriPath, uriScheme)
import qualified Network.Wai as Wai
import Network.Wai.Handler.Warp (testWithApplication)
import System.Directory (doesFileExist)
import System.Exit (die)
import System.FilePath ((</>), splitDirectories, takeExtension)

-- Serve only the pages and sources that make up the reader journey.
withGuideSite :: FilePath -> [FilePath] -> ((FilePath -> String -> IO (FilePath, String, String)) -> IO a) -> IO a
withGuideSite root files use = testWithApplication (pure serve) $ \port -> do
  manager <- HTTP.newManager (HTTP.managerSetProxy HTTP.noProxy HTTP.defaultManagerSettings)
  let base = "http://127.0.0.1:" ++ show port ++ "/package/ollama-client/docs/"
  use (fetch manager base)
  where
    mime file
      | takeExtension file == ".html" = "text/html; charset=utf-8"
      | otherwise = "text/plain; charset=utf-8"
    routes = Map.fromList
      [ (map Text.pack (["package", "ollama-client", "docs"] ++ splitDirectories file), file)
      | file <- files
      ]
    serve request respond = do
      let missing = respond (Wai.responseLBS status404 [] "")
      case Map.lookup (Wai.pathInfo request) routes of
        Nothing -> missing
        Just file -> do
          exists <- doesFileExist (root </> file)
          if exists
            then respond (Wai.responseFile status200 [(hContentType, mime file)] (root </> file) Nothing)
            else missing

    fetch manager base page href = do
      let diagnostic = "Broken rendered reader link in " ++ page ++ ": " ++ href
      (origin, destination) <- maybe (die diagnostic) pure $ do
        origin <- parseURI base
        from <- parseURI (base ++ page)
        link <- parseURIReference href
        pure (origin, link `relativeTo` from)
      unless (uriScheme destination == uriScheme origin && uriAuthority destination == uriAuthority origin) (die diagnostic)
      target <- maybe (die diagnostic) pure (stripPrefix (uriPath origin) (uriPath destination))
      request <- HTTP.parseRequest (show destination { uriFragment = "" })
      response <- HTTP.httpLbs request { HTTP.redirectCount = 0, HTTP.checkResponse = \_ _ -> pure () } manager
      unless (HTTP.responseStatus response == status200 &&
        lookup hContentType (HTTP.responseHeaders response) == Just (mime target)) (die diagnostic)
      body <- either (const (die diagnostic)) (pure . Text.unpack)
        (Encoding.decodeUtf8' (Bytes.toStrict (HTTP.responseBody response)))
      pure (target, drop 1 (uriFragment destination), body)
