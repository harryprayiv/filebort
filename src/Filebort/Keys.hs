-- | The keys filebort is given, looked at and tried: is each one
-- there, and does the service it is for accept it. No key is ever
-- printed: what is said of a key is where its file is, how long it
-- is, and what the service answered.
--
-- Not in uniDork, whose `unidork secrets` says only whether each file
-- can be read.
module Filebort.Keys
  ( Found (..)
  , Answer (..)
  , tmdbShape
  , subdlAnswer
  , tryTmdb
  , trySubdl
  , tryFanart
  ) where

import Data.ByteString (ByteString)
import Data.Char (isHexDigit)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import Filebort.Fetch
import Filebort.Tmdb (encode)
import Nixtune.Catalog.Json (Value (..))
import Nixtune.Catalog.Json qualified as Json

-- | What was found where a key should be.
data Found
  = NotSet
  -- ^ no setting names a file
  | NoFile FilePath String
  -- ^ the file cannot be read, and why
  | Empty FilePath
  | Key FilePath Text
  deriving stock (Eq, Show)

-- | What a service said to a key.
data Answer = Accepted | Refused String
  deriving stock (Eq, Show)

-- | What a TMDB key is by its look. TMDB gives two: a short "API key"
-- of 32 hex digits, and the long "API Read Access Token". filebort
-- sends the key as a bearer token, which is the long one.
tmdbShape :: Text -> Maybe String
tmdbShape key
  | T.length key == 32 && T.all isHexDigit key = Just "this is 32 hex digits, which is TMDB's short API key. filebort needs the long API Read Access Token from the same page"
  | otherwise = Nothing

tryTmdb :: Net -> Text -> IO Answer
tryTmdb net key = either Refused (const Accepted) <$> get net [ "Authorization: Bearer " <> key, "Accept: application/json" ] "https://api.themoviedb.org/3/authentication"

-- | subdl answers a search with "status": true, or false and an
-- "error" in words.
subdlAnswer :: ByteString -> Answer
subdlAnswer body = case Json.parse body of
  Nothing -> Refused "the answer was not JSON"
  Just v -> case Json.at [ "status" ] v of
    Just (Bool True) -> Accepted
    Just (Bool False) -> Refused (maybe "subdl said no and gave no reason" (T.unpack . decodeUtf8With lenientDecode) (Json.at [ "error" ] v >>= Json.text))
    _ -> Refused "the answer has no status, so it is not subdl's"

-- | One search, for a movie subdl is sure to have.
trySubdl :: Net -> Text -> IO Answer
trySubdl net key = do
  got <- get net [ "Accept: application/json" ] ("https://api.subdl.com/api/v1/subtitles?api_key=" <> T.pack (encode key) <> "&type=movie&subs_per_page=1&tmdb_id=603&languages=EN")
  pure (either Refused (\body -> case subdlAnswer body of Refused why -> Refused (scrub net why); a -> a) got)

-- | One show's artwork list.
tryFanart :: Net -> Text -> IO Answer
tryFanart net key = either Refused (const Accepted) <$> get net [] ("https://webservice.fanart.tv/v3/tv/371980?api_key=" <> T.pack (encode key))
