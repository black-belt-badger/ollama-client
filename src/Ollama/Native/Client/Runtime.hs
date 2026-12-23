{-# LANGUAGE MagicHash #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

module Ollama.Native.Client.Runtime where

import Control.Concurrent (ThreadId, myThreadId)
import Control.Concurrent.STM
import Control.Exception
import Control.Monad (unless, void)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import Data.Char (toLower)
import Data.IORef
import Data.Word (Word64)
import GHC.Clock (getMonotonicTimeNSec)
import GHC.Exts (keepAlive#)
import GHC.IO (IO (..))
import qualified Network.HTTP.Client as HTTP
import qualified Network.HTTP.Client.Internal as HTTPInternal
import Network.HTTP.Types.Status (statusCode)
import qualified Network.Socket as Socket
import Ollama.BlobDigest (BlobUpload, blobUploadStatuses)
import Ollama.Native.Client.Config
import Ollama.Native.Client.Transport (TransportSettings, transportSettings)
import qualified Ollama.Native.Contracts as API
import qualified Ollama.Native.Operations as API
import System.Timeout (Timeout, timeout)
import System.X509 (getSystemCertificateStore)

-- | The phase in which an invocation observed a failure.
data Phase
  = Admission | Routing | CredentialLookup | UploadPreflight | OpenThroughHeaders
  | ReadBody | DecodeBody | ProgressCallback | TerminalCallback | Release
  deriving (Eq, Show)

-- | The timer that expired.
data Deadline = OverallDeadline | HeadersDeadline | ReadIdleDeadline
  deriving (Eq, Show)

-- | Redacted categories from the selected prepared response interpreter.
data ProtocolFailure
  = MalformedResponse | MissingBody | UnexpectedBody | IncompleteSingle
  | EmbeddingCardinality Int Int | EmptyEmbeddingVector Int
  | InconsistentEmbeddingWidth Int Int Int | UnsupportedContentEncoding
  deriving (Eq, Show)

-- | An owned resource whose release reported a failure. Logical response
-- close and physical connection close both report 'ResponseRelease'.
data CleanupFailure = ResponseRelease | SourceRelease | SnapshotRelease
  deriving (Eq, Show)

-- | A redacted, matchable failure category. Limit sizes are values of the configured caps.
data Failure
  = ClientClosed | AtCapacity | UnsupportedIdentity | ServerAccountDenied
  | MissingBearer | InvalidBearer | BearerLookupFailed
  | LimitExceeded Limit Word64 | TimedOut Deadline | TransportFailed | UnexpectedStatus Int
  | ProtocolFailed ProtocolFailure | ProviderFailed | IncompleteStream
  | CallbackFailed | SourceUnavailable | SourceNotRegular | StagingFailed
  | DigestMismatch | CleanupFailed CleanupFailure
  deriving (Eq, Show)

-- | The strongest evidence available about the request at the point it failed.
data RemoteOutcome
  = Unsent                   -- ^ Client has evidence that dispatch did not occur.
  | Unknown                  -- ^ Dispatch may have occurred. No response status was observed.
  | ReceivedStatus Int       -- ^ Headers established a status. Interpretation may still fail.
  | KnownSuccess Int         -- ^ Interpretation established success before a later failure.
  | KnownUpload BlobUpload   -- ^ Interpretation established an upload disposition before a later failure.
  deriving (Eq, Show)

-- | Contains only classifications and safe numeric facts. The cleanup field
-- records the first additional release failure when a primary failure exists.
data ClientError = ClientError
  { failure :: !Failure
  , failurePhase :: !Phase
  , remoteOutcome :: !RemoteOutcome
  , additionalCleanupFailure :: !(Maybe CleanupFailure)
  } deriving (Eq, Show)

-- | A synchronous failure before entering the caller’s scoped action.
data ClientSetupException = ClientSetupFailed
  deriving (Eq, Show)
instance Exception ClientSetupException

data Fault = Fault !Phase !Failure
  deriving (Show)
instance Exception Fault

data Resources = Resources
  { config :: !ClientConfig
  , manager :: !HTTP.Manager
  , connectionOwners :: !ConnectionOwners
  , stagedBytes :: !(TVar Word64)
  }

type ConnectionOwner = (Invocation, IORef (Maybe HTTPInternal.Connection))
type ConnectionOwners = TVar [(ThreadId, ConnectionOwner)]

-- Closing drops the shared resources immediately. Admitted calls retain
-- their own reference until they have released all resources.
data Scope = Open !Resources !Int | Closing !Int
-- | An opaque client handle whose lifetime is governed by 'withClient'.
newtype Client = Client (TVar Scope)

data Invocation = Invocation
  { overallDeadline :: !Integer
  , earlierDeadline :: !(IORef (Maybe (Deadline, Phase)))
  , currentPhase :: !(IORef Phase)
  , outcome :: !(IORef RemoteOutcome)
  , cleanupFailure :: !(IORef (Maybe CleanupFailure))
  , faultBeforeCleanup :: !(IORef (Maybe Fault))
  }

-- | Open a scoped client, close admission on scope exit and drain admitted calls.
-- Keep the handle within the callback. Calls after admission closes return
-- 'ClientClosed'. External asynchronous exceptions propagate after cleanup.
withClient :: ClientConfig -> (Client -> IO a) -> IO a
withClient = withClientTransport (transportSettings getSystemCertificateStore Socket.close')

-- Private seams for synthetic manager settings and local transport fixtures.
withClientSettings :: HTTP.ManagerSettings -> ClientConfig -> (Client -> IO a) -> IO a
withClientSettings = withClientTransport . const

withClientTransport :: TransportSettings -> ClientConfig -> (Client -> IO a) -> IO a
withClientTransport transport cfg action = mask $ \restore -> do
  owners <- newTVarIO []
  let recordClose release = do
        owner <- connectionOwner owners
        case owner of
          Just (invocation, _) -> void (recordCleanup invocation ResponseRelease release)
          Nothing -> release
      settings = transport recordClose
  mgr <- catchSync (HTTP.newManager (ownConnections owners (oneAttempt settings))) (throwIO ClientSetupFailed)
  staged <- newTVarIO 0
  scope <- newTVarIO (Open (Resources cfg mgr owners staged) 0)
  let close = do
        atomically $ modifyTVar' scope $ \state -> case state of
          Open _ count -> Closing count
          Closing count -> Closing count
        atomically $ readTVar scope >>= \state -> case state of
          Closing 0 -> pure ()
          _ -> retry
  restore (action (Client scope)) `finally` close

oneAttempt :: HTTP.ManagerSettings -> HTTP.ManagerSettings
oneAttempt = HTTP.managerSetProxy HTTP.noProxy . suppressReuse
  where
    suppressReuse settings = settings
      { HTTP.managerIdleConnectionCount = 0
      , HTTP.managerRetryableException = const False
      , HTTP.managerResponseTimeout = HTTP.responseTimeoutNone
      }

-- With pooling and redirects disabled, responseOpen acquires one connection
-- on the calling thread. The pool can retire it at headers or body EOF and
-- can swallow close exceptions. Give physical close to the invocation so it
-- runs outside the pool after status selection and response interpretation.
ownConnections :: ConnectionOwners -> HTTP.ManagerSettings -> HTTP.ManagerSettings
ownConnections owners settings = settings
  { HTTP.managerRawConnection = attach <$> HTTP.managerRawConnection settings
  , HTTP.managerTlsConnection = attach <$> HTTP.managerTlsConnection settings
  }
  where
    attach connect address hostname port = mask_ $ do
      owner <- connectionOwner owners
      case owner of
        Nothing -> throwIO (userError "HTTP connection has no invocation owner")
        Just (_, slot) -> do
          connection <- connect address hostname port
          writeIORef slot (Just connection)
          pure connection { HTTPInternal.connectionClose = pure () }

connectionOwner :: ConnectionOwners -> IO (Maybe ConnectionOwner)
connectionOwner owners = lookup <$> myThreadId <*> readTVarIO owners

-- http-client also attaches a weak close finalizer to its read buffer.
-- Retain the entire connection while explicitly running its close action.
closePhysical :: HTTPInternal.Connection -> IO ()
closePhysical connection = case HTTPInternal.connectionClose connection of
  IO close -> IO $ \state -> keepAlive# connection state close

admit :: TVar Scope -> STM (Either Failure Resources)
admit scope = do
  state <- readTVar scope
  case state of
    Closing _ -> pure (Left ClientClosed)
    Open resources count
      | count >= maxConcurrentCalls (clientLimits (config resources)) -> pure (Left AtCapacity)
      | otherwise -> do
          writeTVar scope (Open resources (count + 1))
          pure (Right resources)

releaseCall :: TVar Scope -> STM ()
releaseCall scope = modifyTVar' scope $ \state -> case state of
  Open resources count -> Open resources (count - 1)
  Closing count -> Closing (count - 1)

runInvocation :: Client -> (Resources -> Invocation -> IO a) -> IO (Either ClientError a)
runInvocation (Client scope) action = mask $ \restore -> do
  start <- monotonic
  admission <- atomically (admit scope)
  case admission of
    Left rejected -> pure (Left (ClientError rejected Admission Unsent Nothing))
    Right resources -> flip finally (atomically (releaseCall scope)) $ do
      let budget = overallTimeoutMicros (clientLimits (config resources))
          end = start + nanos budget
      invocation <- Invocation end <$> newIORef Nothing <*> newIORef Admission
        <*> newIORef Unsent <*> newIORef Nothing <*> newIORef Nothing
      result <- try $ restore $ do
        now <- monotonic
        if now >= end
          then pure Nothing
          else do
            value <- timeout (microsLeft end now) (action resources invocation)
            finished <- monotonic
            pure (if finished < end then value else Nothing)
      phase <- readIORef (currentPhase invocation)
      remote <- readIORef (outcome invocation)
      releaseFailure <- readIORef (cleanupFailure invocation)
      (deadline, deadlinePhase) <- maybe (OverallDeadline, phase) id <$> readIORef (earlierDeadline invocation)
      priorFault <- readIORef (faultBeforeCleanup invocation)
      let report (Fault failedPhase primary) = Left (ClientError primary failedPhase remote
            (case primary of
              CleanupFailed kind | releaseFailure == Just kind -> Nothing
              _ -> releaseFailure))
      pure $ case result of
        Left fault -> report fault
        Right Nothing -> maybe
          (Left (ClientError (TimedOut deadline) deadlinePhase remote releaseFailure)) report priorFault
        Right (Just value) -> case releaseFailure of
          Nothing -> Right value
          Just problem -> Left (ClientError (CleanupFailed problem) Release remote Nothing)

monotonic :: IO Integer
monotonic = toInteger <$> getMonotonicTimeNSec

nanos :: Int -> Integer
nanos micros = toInteger micros * 1000

microsLeft :: Integer -> Integer -> Int
microsLeft end now = fromInteger ((end - now + 999) `div` 1000)

-- Stage timers run only when they are strictly earlier than the invocation
-- timer. The caller supplies its own exception-safe acquisition boundary.
stageTimer :: Invocation -> Phase -> Deadline -> Int -> IO a -> IO a
stageTimer invocation phase deadline duration action = do
  setPhase invocation phase
  now <- monotonic
  let end = now + nanos duration
  if end >= overallDeadline invocation
    then action
    else do
      writeIORef (earlierDeadline invocation) (Just (deadline, phase))
      result <- timeout (microsLeft end now) action
      finished <- monotonic
      case result of
        Just value | finished < end -> do
          writeIORef (earlierDeadline invocation) Nothing
          pure value
        _ -> throwIO (Fault phase (TimedOut deadline))

setPhase :: Invocation -> Phase -> IO ()
setPhase invocation = writeIORef (currentPhase invocation)

catchSync :: IO a -> IO a -> IO a
catchSync action onFailure = action `catch` \(err :: SomeException) ->
  case (fromException err :: Maybe SomeAsyncException, fromException err :: Maybe Timeout) of
    (Nothing, Nothing) -> onFailure
    _ -> throwIO err

atPhase :: Invocation -> Phase -> Failure -> IO a -> IO a
atPhase invocation phase problem action = do
  setPhase invocation phase
  catchSync action (throwIO (Fault phase problem))

-- Keep an observed primary fault if the invocation timer interrupts release.
-- External cancellation still leaves the executor as an exception.
preserveFault :: Invocation -> IO a -> IO a
preserveFault invocation action = action `catch` \fault -> do
  writeIORef (faultBeforeCleanup invocation) (Just fault)
  throwIO fault

recordCleanup :: Invocation -> CleanupFailure -> IO () -> IO Bool
recordCleanup invocation kind release = do
  priorPhase <- readIORef (currentPhase invocation)
  setPhase invocation Release
  closed <- catchSync (release >> pure True) $ do
    modifyIORef' (cleanupFailure invocation) (\prior -> case prior of
      Nothing -> Just kind
      Just _ -> prior)
    pure False
  setPhase invocation priorPhase
  pure closed

routeRequest :: Resources -> Invocation -> API.RequestHead -> IO HTTP.Request
routeRequest resources invocation head' = do
  setPhase invocation Routing
  (ServerOrigin secure hostname port, selected) <- case (API.requestDestination head', API.requestIdentity head') of
    (API.ConfiguredServer, API.ConfiguredByExecutor) -> pure (serverOrigin cfg, serverBearer cfg)
    (API.ConfiguredServer, API.SignedInServerAccount)
      | serverAccount cfg == AllowServerAccount -> pure (serverOrigin cfg, serverBearer cfg)
      | otherwise -> throwIO (Fault Routing ServerAccountDenied)
    (API.OllamaCloud, API.PublicCloudCatalog) -> pure (cloudOrigin, Nothing)
    (API.OllamaCloud, API.DirectCloudBearer) -> case cloudBearer cfg of
      Nothing -> throwIO (Fault Routing MissingBearer)
      source -> pure (cloudOrigin, source)
    _ -> throwIO (Fault Routing UnsupportedIdentity)
  auth <- case selected of
    Nothing -> pure []
    Just (BearerSource lookupToken) -> do
      key <- atPhase invocation CredentialLookup BearerLookupFailed (lookupToken >>= evaluate)
      token <- maybe (throwIO (Fault CredentialLookup MissingBearer)) pure key
      valid <- atPhase invocation CredentialLookup BearerLookupFailed (evaluate (validBearer token))
      unless valid (throwIO (Fault CredentialLookup InvalidBearer))
      pure [("Authorization", "Bearer " <> token)]
  pure HTTP.defaultRequest
    { HTTP.secure = secure
    , HTTP.host = hostname
    , HTTP.port = port
    , HTTP.method = API.requestMethod head'
    , HTTP.path = API.requestPath head'
    , HTTP.queryString = if BS.null query then "" else "?" <> query
    , HTTP.requestHeaders =
        [("Accept-Encoding", "identity"), ("Connection", "close")]
        ++ maybe [] (\contentType -> [("Content-Type", contentType)]) (API.requestContentType head')
        ++ auth
    , HTTP.cookieJar = Nothing
    , HTTP.redirectCount = 0
    , HTTP.checkResponse = \_ _ -> pure ()
    , HTTP.decompress = const False
    , HTTP.responseTimeout = HTTP.responseTimeoutNone
    , HTTPInternal.onRequestBodyException = throwIO
    }
  where
    cfg = config resources
    query = API.requestQuery head'

validBearer :: ByteString -> Bool
validBearer token = not (BS.null value) && BS.all allowed value && BS.all (== 61) padding
  where
    (value, padding) = BS.break (== 61) token
    allowed byte = (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
      || (byte >= 48 && byte <= 57) || byte `elem` [45, 46, 95, 126, 43, 47]

preparedBody :: API.BodyBytes -> HTTP.RequestBody
preparedBody API.NoBody = HTTP.RequestBodyBS BS.empty
preparedBody (API.JSONBytes bytes) = HTTP.RequestBodyLBS bytes

withResponse :: Resources -> Invocation -> HTTP.Request
  -> (HTTP.Response HTTP.BodyReader -> IO a) -> IO a
withResponse resources invocation request use = mask $ \restore -> do
  thread <- myThreadId
  physical <- newIORef Nothing
  acquired <- newIORef Nothing
  let owners = connectionOwners resources
      register = atomically (modifyTVar' owners ((thread, (invocation, physical)) :))
      unregister = atomically (modifyTVar' owners (filter (\(_, (_, slot)) -> slot /= physical)))
      open = do
        writeIORef (outcome invocation) Unknown
        response <- atPhase invocation OpenThroughHeaders TransportFailed
          (HTTP.responseOpen request mgr >>= awaitFinal)
        writeIORef acquired (Just response)
        writeIORef (outcome invocation) (ReceivedStatus (responseCode response))
        pure response
      mgr = manager resources
      -- http-client handles 100 and 103 internally. Other interim statuses
      -- have no body, so its pool has already released its view of the socket.
      -- The invocation owns the physical connection, including unread bytes.
      awaitFinal response
        | code >= 100 && code < 200 && code /= 101 = do
            HTTP.responseClose response
            connection <- readIORef physical >>= maybe
              (throwIO (userError "missing connection after informational response")) pure
            HTTPInternal.getResponse (HTTPInternal.mMaxHeaderLength mgr)
              (HTTPInternal.mMaxNumberHeaders mgr) Nothing request
              (HTTPInternal.dummyManaged connection) Nothing >>= awaitFinal
        | otherwise = pure response
        where code = responseCode response
      limits = clientLimits (config resources)
      close release = do
        _ <- recordCleanup invocation ResponseRelease release
        pure ()
      cleanup =
        (readIORef acquired >>= mapM_ (close . HTTP.responseClose))
          `finally` (readIORef physical >>= mapM_ (close . closePhysical))
  bracket_ register unregister $
    preserveFault invocation (do
      response <- stageTimer invocation OpenThroughHeaders HeadersDeadline (headersTimeoutMicros limits) open
      restore (use response)) `finally` cleanup

responseCode :: HTTP.Response a -> Int
responseCode = statusCode . HTTP.responseStatus

selectStatus :: Either API.UnexpectedStatus a -> IO a
selectStatus = either (\(API.UnexpectedStatus code) -> throwIO (Fault OpenThroughHeaders (UnexpectedStatus code))) pure

checkEncoding :: Invocation -> HTTP.Request -> HTTP.Response a -> IO ()
checkEncoding invocation request response = do
  setPhase invocation DecodeBody
  unless (emptyByHttp || all identityHeader codings) $
    throwIO (Fault DecodeBody (ProtocolFailed UnsupportedContentEncoding))
  where
    code = responseCode response
    emptyByHttp = HTTP.method request == "HEAD" || code == 204 || code == 304 || code < 200
    codings = [value | (name, value) <- HTTP.responseHeaders response, name == "Content-Encoding"]
    identityHeader value = not (BS.null value) && all identity (BS8.split ',' value)
    identity = (== "identity") . BS8.map toLower . BS8.dropWhileEnd whitespace . BS8.dropWhile whitespace
    whitespace c = c == ' ' || c == '\t'

timedRead :: Limits -> Invocation -> HTTP.BodyReader -> IO ByteString
timedRead limits invocation readChunk =
  stageTimer invocation ReadBody ReadIdleDeadline (readIdleTimeoutMicros limits)
    (atPhase invocation ReadBody TransportFailed readChunk)

readBounded :: Limits -> Invocation -> HTTP.BodyReader -> IO ByteString
readBounded limits invocation readChunk = go (maxResponseBytes limits) []
  where
    go remaining reversed = do
      chunk <- timedRead limits invocation readChunk
      if BS.null chunk
        then pure (BS.concat (reverse reversed))
        else if BS.length chunk > remaining
          then throwIO (Fault ReadBody (LimitExceeded ResponseBytes (fromIntegral (maxResponseBytes limits))))
          else go (remaining - BS.length chunk) (chunk : reversed)

protocol :: Either API.ProtocolError a -> IO a
protocol = either (throwIO . Fault DecodeBody . classify) pure
  where
    classify err = case err of
      API.ProviderError _ -> ProviderFailed
      API.MalformedResponse _ -> ProtocolFailed MalformedResponse
      API.MissingBody -> ProtocolFailed MissingBody
      API.UnexpectedBody -> ProtocolFailed UnexpectedBody
      API.IncompleteSingle -> ProtocolFailed IncompleteSingle
      API.EmbeddingCardinality expected actual -> ProtocolFailed (EmbeddingCardinality expected actual)
      API.EmptyEmbeddingVector index -> ProtocolFailed (EmptyEmbeddingVector index)
      API.InconsistentEmbeddingWidth index expected actual ->
        ProtocolFailed (InconsistentEmbeddingWidth index expected actual)

finishBody :: Bool -> Resources -> Invocation -> HTTP.Request -> HTTP.Response HTTP.BodyReader
  -> API.SingleBody a -> IO a
finishBody isUpload resources invocation request response rule = do
  checkEncoding invocation request response
  bytes <- readBounded (clientLimits (config resources)) invocation (HTTP.responseBody response)
  setPhase invocation DecodeBody
  value <- protocol (API.interpretBody rule bytes)
  let code = responseCode response
  writeIORef (outcome invocation) $ case if isUpload then lookup code blobUploadStatuses else Nothing of
    Nothing -> KnownSuccess code
    Just disposition -> KnownUpload disposition
  pure value

-- | Execute once, selecting the prepared body rule using the actual HTTP status.
-- An unexpected status leaves the body unread. The returned 'ClientError'
-- records the strongest observed 'RemoteOutcome'.
runSingle :: Client -> API.PreparedSingle a -> IO (Either ClientError a)
runSingle client operation = runInvocation client $ \resources invocation -> do
  let (head', body) = API.singleRequest operation
  routed <- routeRequest resources invocation head'
  let request = routed { HTTP.requestBody = preparedBody body }
  withResponse resources invocation request $ \response -> do
    rule <- selectStatus (API.singleResponse operation (responseCode response))
    finishBody False resources invocation request response rule
