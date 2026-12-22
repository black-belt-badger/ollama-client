{-# LANGUAGE OverloadedStrings #-}

module Ollama.Native.Client.Config where

import Data.ByteString (ByteString)
import qualified Data.ByteString.Char8 as BS8
import Data.Char (isAscii, isAsciiLower, isDigit, toLower)
import Data.Int (Int64)
import Data.List (dropWhileEnd)
import Data.Text (Text)
import qualified Data.Text as Text
import Data.Word (Word64)
import Network.URI (URI (..), URIAuth (..), parseURI)

-- | A validated HTTP(S) authority with no path prefix.
data ServerOrigin = ServerOrigin !Bool !ByteString !Int
  deriving (Eq)

-- | IO to obtain a bearer token. Called once per request that selects this
-- source, within the overall invocation deadline. Return 'Nothing' if the
-- token is unavailable.
newtype BearerSource = BearerSource (IO (Maybe ByteString))

-- | Permission to invoke prepared operations that use the configured server account.
data AccountPolicy = DenyServerAccount | AllowServerAccount
  deriving (Eq, Show)

-- | A configurable resource or duration limit.
data Limit
  = ConcurrentCalls | OverallTime | HeadersTime | ReadIdleTime
  | ResponseBytes | RecordBytes | UploadBytes | StagingBytes
  deriving (Eq, Show)

-- | Per-client policies. Durations are in microseconds and sizes in bytes.
-- Install an updated record with 'setLimits'.
data Limits = Limits
  { maxConcurrentCalls :: !Int
  , overallTimeoutMicros :: !Int
  , headersTimeoutMicros :: !Int
  , readIdleTimeoutMicros :: !Int
  , maxResponseBytes :: !Int
  , maxRecordBytes :: !Int
  , maxUploadBytes :: !Word64
  , maxStagingBytes :: !Word64
  } deriving (Eq, Show)

-- | Validation failures from the pure configuration setters.
data ConfigError = InvalidServerOrigin | PlaintextBearer | InvalidLimit Limit
  deriving (Eq, Show)

-- | Configuration shared by calls admitted to one client scope.
data ClientConfig = ClientConfig
  { serverOrigin :: !ServerOrigin
  , serverBearer :: Maybe BearerSource
  , serverAccount :: !AccountPolicy
  , cloudBearer :: Maybe BearerSource
  , clientLimits :: !Limits
  }

-- | Defaults for concurrent calls, deadlines, reads and blob staging.
defaultLimits :: Limits
defaultLimits = Limits 32 (30 * 60 * seconds) (120 * seconds) (120 * seconds)
  (32 * mib) (8 * mib) (1024 * 1024 * 1024) (2 * 1024 * 1024 * 1024)
  where
    seconds = 1000000
    mib = 1024 * 1024

-- | Local IPv4 loopback on port 11434, with neither credentials nor
-- server-account permission.
localConfig :: ClientConfig
localConfig = ClientConfig (ServerOrigin False "127.0.0.1" 11434)
  Nothing DenyServerAccount Nothing defaultLimits

cloudOrigin :: ServerOrigin
cloudOrigin = ServerOrigin True "ollama.com" 443

-- | Validate an HTTPS origin or a numeric loopback HTTP origin.
mkServerOrigin :: Text -> Either ConfigError ServerOrigin
mkServerOrigin input
  | Just uri <- parseURI (Text.unpack input)
  , Just auth <- uriAuthority uri
  , null (uriUserInfo auth)
  , uriPath uri `elem` ["", "/"]
  , null (uriQuery uri)
  , null (uriFragment uri)
  , let scheme = map toLower (uriScheme uri)
        hostname = map toLower (uriRegName auth)
        secure = scheme == "https:"
  , secure || (scheme == "http:" && hostname `elem` ["127.0.0.1", "[::1]"])
  , validHost hostname
  , Just port <- parsePort secure (uriPort auth) =
      Right (ServerOrigin secure (BS8.pack hostname) port)
  | otherwise = Left InvalidServerOrigin
  where
    validHost ('[':rest) = ':' `elem` rest && last rest == ']'
    validHost host = length host <= 253 && all validLabel (splitLabels (dropWhileEnd (== '.') host))
      && length (takeWhile (== '.') (reverse host)) <= 1
    validLabel [] = False
    validLabel label@(first:_) = length label <= 63
      && first /= '-' && last label /= '-'
      && all (\c -> isAscii c && (isAsciiLower c || isDigit c || c == '-')) label
    splitLabels host = case break (== '.') host of
      (label, []) -> [label]
      (label, _:rest) -> label : splitLabels rest
    parsePort secure "" = Just (if secure then 443 else 80)
    parsePort _ (':':digits)
      | all isDigit digits
      , let significant = dropWhile (== '0') digits
      , not (null significant) && length significant <= 5
      , [(port, "")] <- reads significant
      , port >= 1 && port <= 65535 = Just port
    parsePort _ _ = Nothing

-- | Replace origin, access credentials and account permission together.
-- The configured-server bearer requires HTTPS. The account policy applies
-- to operations prepared for the signed-in server account.
setServer :: ServerOrigin -> Maybe BearerSource -> AccountPolicy -> ClientConfig
  -> Either ConfigError ClientConfig
setServer origin@(ServerOrigin secure _ _) bearer policy cfg
  | not secure, Just _ <- bearer = Left PlaintextBearer
  | otherwise = Right cfg { serverOrigin = origin, serverBearer = bearer, serverAccount = policy }

-- | Set the bearer source used only by direct authenticated cloud operations.
setCloudBearer :: BearerSource -> ClientConfig -> ClientConfig
setCloudBearer bearer cfg = cfg { cloudBearer = Just bearer }

-- | Validate positive policies and the transport's signed upload length.
setLimits :: Limits -> ClientConfig -> Either ConfigError ClientConfig
setLimits limits cfg = case [kind | (kind, valid) <- checks, not valid] of
  kind:_ -> Left (InvalidLimit kind)
  [] -> Right cfg { clientLimits = limits }
  where
    checks =
      [ (ConcurrentCalls, maxConcurrentCalls limits > 0)
      , (OverallTime, overallTimeoutMicros limits > 0)
      , (HeadersTime, headersTimeoutMicros limits > 0)
      , (ReadIdleTime, readIdleTimeoutMicros limits > 0)
      , (ResponseBytes, maxResponseBytes limits > 0)
      , (RecordBytes, maxRecordBytes limits > 0)
      , (UploadBytes, maxUploadBytes limits > 0 && maxUploadBytes limits <= fromIntegral (maxBound :: Int64))
      , (StagingBytes, maxStagingBytes limits > 0)
      ]
