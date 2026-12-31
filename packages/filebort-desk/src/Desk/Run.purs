-- | The one place the page does anything but work out its next state:
-- | a request to a door, or a wait.
module Desk.Run
  ( run
  ) where

import Prelude

import Affjax (printError)
import Affjax.RequestBody as RequestBody
import Affjax.ResponseFormat as ResponseFormat
import Affjax.StatusCode (StatusCode(..))
import Affjax.Web as AX
import Data.Either (Either(..))
import Data.HTTP.Method (Method(..))
import Data.Maybe (Maybe(..))
import Data.String (Pattern(..), contains, trim)
import Data.Time.Duration (Milliseconds(..))
import Desk.Model (Action, Cmd(..), Host(..))
import Desk.Wire (Rows, parse, render)
import Effect (Effect)
import Effect.Aff (Aff, delay, launchAff_)
import Effect.Class (liftEffect)
import Data.Int (toNumber)

-- | Where each door is, beside the page. The page's own server passes
-- | these three on (nix/desk.nix).
at :: Host -> String -> String
at host path = prefix <> path
  where
  prefix = case host of
    MusicDesk -> "music"
    VideoDesk -> "video"
    Catalog -> "catalog"

run :: (Action -> Effect Unit) -> Cmd -> Effect Unit
run dispatch = case _ of
  Get host path got -> launchAff_ (ask GET host path Nothing >>= liftEffect <<< dispatch <<< got)
  Post host path body got -> launchAff_ (ask POST host path (Just body) >>= liftEffect <<< dispatch <<< got)
  After ms action -> launchAff_ (delay (Milliseconds (toNumber ms)) *> liftEffect (dispatch action))

ask :: Method -> Host -> String -> Maybe Rows -> Aff (Either String Rows)
ask method host path body = do
  got <- AX.request
    ( AX.defaultRequest
        { url = at host path
        , method = Left method
        , content = map (RequestBody.string <<< render) body
        , responseFormat = ResponseFormat.string
        }
    )
  pure case got of
    Left failed -> Left (printError failed)
    Right reply -> case reply.status of
      StatusCode code
        | code >= 200 && code < 300 -> Right (parse reply.body)
        -- A page of HTML is the page's own server speaking, not a
        -- door: the door is not passed on here, or is not running.
        | code == 502 || code == 504 || contains (Pattern "<html") reply.body -> Left "nothing answers there"
        | otherwise -> Left (trim reply.body)
