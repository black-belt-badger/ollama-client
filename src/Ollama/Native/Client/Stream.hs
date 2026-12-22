module Ollama.Native.Client.Stream where

import Control.Exception (evaluate, throwIO)
import Data.ByteString (ByteString)
import qualified Data.ByteString as BS
import Data.IORef (writeIORef)
import qualified Network.HTTP.Client as HTTP
import Ollama.Native.Client.Config
import Ollama.Native.Client.Runtime
import Ollama.Native.Contracts (ProtocolError)
import Ollama.Native.Framing
import qualified Ollama.Native.Operations as API

-- | The caller’s decision after handling a progress record.
data StreamControl = Continue | Stop
  deriving (Eq, Show)

-- | A completed result or an explicit early stop.
data StreamResult a = Completed a | Stopped
  deriving (Eq, Show)

-- | Return the complete terminal value, including any final delta.
runStream :: Client -> API.PreparedStream p f -> (p -> IO StreamControl)
  -> IO (Either ClientError (StreamResult f))
runStream client operation onPart =
  runStreamWithTerminal client operation onPart pure

-- | Handle the complete terminal value at most once in the calling thread.
-- Progress handlers run sequentially. Returning 'Stop' discards buffered data.
-- EOF before a terminal record after 'Continue' is 'IncompleteStream'.
-- Both 'Completed' and 'Stopped' require successful response release.
runStreamWithTerminal :: Client -> API.PreparedStream p f -> (p -> IO StreamControl)
  -> (f -> IO r) -> IO (Either ClientError (StreamResult r))
runStreamWithTerminal client operation onPart onFinal =
  runInvocation client $ \resources invocation -> do
    let (head', body) = API.streamRequest operation
    routed <- routeRequest resources invocation head'
    let request = routed { HTTP.requestBody = preparedBody body }
        limits = clientLimits (config resources)
    withResponse resources invocation request $ \response -> do
      let code = responseCode response
      decode <- selectStatus (API.streamResponse operation code)
      checkEncoding invocation request response
      case positiveByteCount (maxRecordBytes limits) of
        Nothing -> throwIO (Fault DecodeBody (LimitExceeded RecordBytes 0))
        Just limit -> readRecords invocation limit decode
          (timedRead limits invocation (HTTP.responseBody response))
          onPart (\final -> do
            writeIORef (outcome invocation) (KnownSuccess code)
            onFinal final)

-- The reader consumes at most one record before giving control to the caller.
-- The same loop accepts a counted BodyReader in the offline tests.
readRecords :: Invocation -> PositiveByteCount
  -> (ByteString -> Either ProtocolError (API.Record p f))
  -> IO ByteString -> (p -> IO StreamControl) -> (f -> IO r) -> IO (StreamResult r)
readRecords invocation limit decode readChunk onPart onFinal = requestChunk fresh
  where
    fresh = startFraming limit
    requestChunk framer = do
      chunk <- readChunk
      if BS.null chunk
        then maybe incomplete (\bytes -> handleRecord bytes incomplete) (finishFraming framer)
        else next framer chunk
    next framer chunk = do
      setPhase invocation DecodeBody
      case frameNext framer chunk of
        Left (RecordTooLarge cap) -> throwIO (Fault DecodeBody (LimitExceeded RecordBytes (fromIntegral cap)))
        Right (NeedInput pending) -> requestChunk pending
        Right (Frame bytes remaining) -> handleRecord bytes (next fresh remaining)
    handleRecord bytes more
      | BS.all (\byte -> byte == 32 || byte == 9 || byte == 13) bytes = more
      | otherwise = do
          setPhase invocation DecodeBody
          record <- protocol (decode bytes)
          case record of
            API.Progress part -> do
              decision <- atPhase invocation ProgressCallback CallbackFailed (onPart part >>= evaluate)
              case decision of
                Stop -> pure Stopped
                Continue -> more
            API.Terminal final -> Completed <$> atPhase invocation TerminalCallback CallbackFailed (onFinal final)
    incomplete = throwIO (Fault DecodeBody IncompleteStream)
