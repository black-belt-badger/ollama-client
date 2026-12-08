{-# LANGUAGE CApiFFI #-}

module DocLinks
  ( readUtf8
  , isExternalLink
  , decodePercent
  ) where

import Control.Monad (unless, when)
import qualified Data.ByteString as BS
import Data.Char (digitToInt, isAscii, isHexDigit, isSpace, toLower)
import Data.List (isPrefixOf, stripPrefix)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Encoding
import Foreign.C.String (CString, withCString)
import Foreign.C.Types (CInt (..))
import Foreign.Marshal.Alloc (allocaBytes)
import Foreign.Ptr (Ptr)
import System.Exit (die)
import System.Process (readProcess)

require :: Bool -> String -> IO ()
require ok msg = unless ok (die msg)

readUtf8 :: FilePath -> IO String
readUtf8 file = do
  bytes <- BS.readFile file
  case Encoding.decodeUtf8' bytes of
    Left _ -> die ("Invalid UTF-8 in file: " ++ file)
    Right contents -> pure (Text.unpack contents)

-- Use the platform IPv6 parser without DNS or a network connection.
foreign import capi unsafe "arpa/inet.h value AF_INET6" afInet6 :: CInt
foreign import capi unsafe "arpa/inet.h inet_pton"
  inetPton :: CInt -> CString -> Ptr () -> IO CInt

validLiteral :: String -> IO Bool
validLiteral ('v' : rest) =
  let (version, suffix) = span isHexDigit rest
  in pure (not (null version) && case suffix of
    '.' : _ : _ -> True
    _ -> False)
validLiteral address = do
  let (ip, zone) = break (== '%') address
      validZone = null zone || (length zone > 1 && '%' `notElem` drop 1 zone)
  if not validZone || '\0' `elem` address
    then pure False
    else withCString ip $ \input -> allocaBytes 16 $ \output ->
      (== 1) <$> inetPton afInet6 input output

isExternalLink :: String -> IO Bool
isExternalLink target =
  case stripPrefix "//" target of
    Just authority -> validAuthority False authority
    Nothing ->
      case span schemeChar target of
        (scheme@(first : _), ':' : rest)
          | asciiLetter first ->
              case stripPrefix "//" rest of
                Just authority -> do
                  when (map toLower scheme `elem` ["http", "https"]) $ do
                    let name = takeWhile (\c -> c `notElem` "/?#") authority
                        hostPort = reverse (takeWhile (/= '@') (reverse name))
                    require (not (null (takeWhile (/= ':') hostPort)))
                      "Missing HTTP host in Markdown link"
                  validAuthority True authority
                Nothing -> do
                  require (map toLower scheme `notElem` ["http", "https"])
                    "Missing HTTP host in Markdown link"
                  pure True
        _ -> pure False
  where
    -- Validate brackets only in the authority. Browser URLs permit them
    -- in paths, queries and fragments.
    validAuthority hasScheme uri = do
      let authority = takeWhile (\c -> c /= '/' && c /= '?' && c /= '#') uri
          host = reverse (takeWhile (/= '@') (reverse authority))
          urlDelimiters = filter (`elem` ("/?#@:[]" :: String))
      when (any (not . isAscii) authority) $ do
        normalized <- readProcess "uconv" ["-f", "UTF-8", "-t", "UTF-8", "-x", "Any-NFKC"] authority
        require (urlDelimiters normalized == urlDelimiters authority)
          "Unicode normalization introduces a delimiter in Markdown link authority"
      if null authority
        then pure hasScheme
        else if any (\c -> isSpace c || c < '!' || c == '\DEL') authority
          then pure False
          else validHost host
    validHost ('[' : rest) =
      case break (== ']') rest of
        (address, ']' : port) | null port || ":" `isPrefixOf` port -> do
          valid <- validLiteral address
          require (valid && not (any (\c -> c == '[' || c == ']') port))
            "Invalid bracketed host in Markdown link"
          pure True
        _ -> die "Invalid bracketed host in Markdown link"
    validHost host = pure (not (null host) &&
      not (any (\c -> c == '[' || c == ']') host))
    asciiLetter c = ('A' <= c && c <= 'Z') || ('a' <= c && c <= 'z')
    asciiDigit c = '0' <= c && c <= '9'
    schemeChar c = asciiLetter c || asciiDigit c || elem c "+.-"

decodePercent :: String -> IO String
decodePercent source =
  case Encoding.decodeUtf8' (BS.pack (bytes source)) of
    Left _ -> die "Invalid UTF-8 percent encoding in link"
    Right decoded -> pure (Text.unpack decoded)
  where
    bytes [] = []
    bytes ('%' : first : second : rest)
      | isHexDigit first && isHexDigit second =
          fromIntegral (16 * digitToInt first + digitToInt second) : bytes rest
    bytes (x : xs) =
      BS.unpack (Encoding.encodeUtf8 (Text.singleton x)) ++ bytes xs
