module TransportFixture (rawCloseSettings) where

import qualified Network.HTTP.Client as HTTP
import qualified Network.HTTP.Client.Internal as HTTPInternal

-- Decorate the socket close that http-client's pool normally invokes.
rawCloseSettings :: (IO () -> IO ()) -> HTTP.ManagerSettings
rawCloseSettings closeSocket = HTTP.defaultManagerSettings { HTTP.managerRawConnection = do
  connectRaw <- HTTP.managerRawConnection HTTP.defaultManagerSettings
  pure $ \address host port -> do
    connection <- connectRaw address host port
    pure connection { HTTPInternal.connectionClose = closeSocket (HTTPInternal.connectionClose connection) } }
