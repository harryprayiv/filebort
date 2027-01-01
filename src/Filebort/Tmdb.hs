-- | Asking TMDB, through curl.
--
-- The same six questions uniDork asks (Tmdb.searchURI, detailsURI,
-- Tv.Tmdb.searchURI, detailsURI, seasonURI, findByImdbURI), read into
-- only what naming needs. The token is TMDB's v4 read access token,
-- sent as "Authorization: Bearer". It goes to curl on its standard
-- input ("-H @-") and is never on a command line.
module Filebort.Tmdb
  ( Api (..)
  , Raw (..)
  , apiFrom
  , Series (..)
  , Details (..)
  , detailsFrom
  , ShowDetails (..)
  , showDetailsFrom
  , EpisodeDetails (..)
  , seasonDetailsFrom
  , live
  , encode
  , searchMovieUrl
  , movieUrl
  , searchShowUrl
  , showUrl
  , seasonUrl
  , findUrl
  , candidatesFrom
  , Kept (..)
  , keptSearch
  , Keep (..)
  , runKeep
  , deskKeep
  , askAgain
  , envelope
  , movieFrom
  , seriesFrom
  , seasonFrom
  , foundShowFrom
  ) where

import Control.Concurrent (threadDelay)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as B
import Data.Char (isAlphaNum, isAscii)
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Map.Strict qualified as M
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With, encodeUtf8)
import Data.Text.Encoding.Error (lenientDecode)
import Filebort.Naming (Movie (..))
import Filebort.Release (Candidate (..), releaseYear)
import Nixtune.Catalog.Child (capture)
import Nixtune.Catalog.Json (Value (..))
import Nixtune.Catalog.Json qualified as Json
import Numeric (showHex)

-- | A show as TMDB has it.
data Series = Series
  { sId :: !Int
  , sName :: !Text
  , sFirstAired :: !(Maybe Int)
  , sSeasons :: ![Int]
  -- ^ the numbers of its seasons, the specials (season 0) left out
  }
  deriving stock (Eq, Show)

-- | What can be asked. A record, so a test answers for TMDB.
data Api = Api
  { searchMovies :: Text -> Int -> IO (Either String [Candidate])
  , movieDetails :: Int -> IO (Either String Movie)
  , searchShows :: Text -> IO (Either String [Candidate])
  , showDetails :: Int -> IO (Either String Series)
  , seasonOf :: Int -> Int -> IO (Either String [(Int, Text)])
  -- ^ the episodes of a season: number and title
  , findShowByImdb :: Text -> IO (Either String Int)
  }

-- | A query value, percent-encoded.
encode :: Text -> String
encode = concatMap one . BS.unpack . encodeUtf8
  where
    one w
      | isAscii c && (isAlphaNum c || c `elem` ("-._~" :: String)) = [ c ]
      | otherwise = '%' : (if w < 16 then "0" else "") <> showHex w ""
      where
        c = toEnum (fromIntegral w)

base :: String
base = "https://api.themoviedb.org/3"

-- | A year of 0 asks for the title in any year.
searchMovieUrl :: Text -> Int -> String
searchMovieUrl title year = base <> "/search/movie?query=" <> encode title <> (if year == 0 then "" else "&year=" <> show year)

movieUrl :: Int -> String
movieUrl ident = base <> "/movie/" <> show ident <> "?append_to_response=credits,release_dates,keywords"

-- | The year is not sent, as in uniDork: it is weighed afterwards.
searchShowUrl :: Text -> String
searchShowUrl title = base <> "/search/tv?query=" <> encode title

showUrl :: Int -> String
showUrl ident = base <> "/tv/" <> show ident <> "?append_to_response=external_ids,content_ratings,credits"

seasonUrl :: Int -> Int -> String
seasonUrl ident n = base <> "/tv/" <> show ident <> "/season/" <> show n

findUrl :: Text -> String
findUrl imdb = base <> "/find/" <> encode imdb <> "?external_source=imdb_id"

txt :: ByteString -> Text
txt = decodeUtf8With lenientDecode

str :: ByteString -> Value -> Text
str name v = maybe "" txt (Json.at [ name ] v >>= Json.text)

int :: ByteString -> Value -> Maybe Int
int name v = round <$> (Json.at [ name ] v >>= Json.number)

-- | An answer as a document. uniDork keeps a search's answer inside an
-- envelope, {"key": the title, "response": the answer}
-- (kernel.cache.Cached), and a row of its search caches is read here
-- as it is kept; so an envelope is opened before the answer is read.
-- No answer of TMDB's has "response" at its top.
parsed :: ByteString -> Either String Value
parsed = maybe (Left "TMDB's answer is not JSON") (Right . opened) . Json.parse
  where
    opened doc = fromMaybe doc (Json.at [ "response" ] doc)

-- | What a row of tmdb_search_cache or tmdb_tv_search_cache holds.
data Kept
  = KeptAnswer
  -- ^ a search's results: uniDork's envelope with its "response", or
  -- TMDB's own body, which filebort kept bare before 2026-12-28
  | KeptFailure !Text
  -- ^ uniDork's envelope with an "error" and no response. uniDork
  -- gives the error and does not ask again (readCachedWith)
  | KeptNothing
  -- ^ neither, or not JSON: uniDork asks TMDB again, and so is this to
  deriving stock (Eq, Show)

keptSearch :: ByteString -> Kept
keptSearch body = case Json.parse body of
  Nothing -> KeptNothing
  Just doc
    | Just _ <- Json.at [ "response" ] doc -> KeptAnswer
    | Just (Array _) <- Json.at [ "results" ] doc -> KeptAnswer
    | Just why <- Json.at [ "error" ] doc >>= Json.text -> KeptFailure (txt why)
    | otherwise -> KeptNothing

-- | For how many seconds a kept search is believed: one with nothing in
-- it or a recorded failure, and one with something in it.
data Keep = Keep
  { kEmpty :: !Integer
  , kFound :: !Integer
  }
  deriving stock (Eq, Show)

-- | For the stages, which run by themselves every few hours: a title
-- TMDB had nothing for is asked for again after a day, so a movie
-- added to TMDB since is found; a title it had something for, after
-- thirty days.
runKeep :: Keep
runKeep = Keep 86400 (30 * 86400)

-- | For the desk, where a person is looking: nothing, or a failure, is
-- always asked for again, and an answer after a day.
deskKeep :: Keep
deskKeep = Keep 0 86400

-- | Whether a row kept that many seconds ago is asked for again
-- (.inference/filebort.allium, SearchIsAskedAgain). uniDork never
-- asked again.
askAgain :: Keep -> Integer -> ByteString -> Bool
askAgain keep seconds body = case keptSearch body of
  KeptNothing -> True
  KeptFailure _ -> seconds >= kEmpty keep
  KeptAnswer -> seconds >= (if either (const True) null (candidatesFrom body) then kEmpty keep else kFound keep)

-- | A search's answer as uniDork keeps it: TMDB's body, byte for byte,
-- as the "response" of an envelope whose "key" is what was searched
-- for. uniDork reads the body back with the decoder it reads TMDB
-- with, which passes over the fields it has no use for.
envelope :: Text -> ByteString -> ByteString
envelope key body = "{\"key\":" <> Json.render (String (encodeUtf8 key)) <> ",\"response\":" <> body <> "}"

-- | A search's results. A movie's name is under "title", a show's
-- under "name".
candidatesFrom :: ByteString -> Either String [Candidate]
candidatesFrom body = do
  doc <- parsed body
  case Json.at [ "results" ] doc of
    Just (Array rs) -> Right (mapMaybe one rs)
    _ -> Left "TMDB's answer has no results"
  where
    one r = do
      ident <- int "id" r
      let title = if T.null (str "title" r) then str "name" r else str "title" r
          original = if T.null (str "original_title" r) then str "original_name" r else str "original_title" r
          date = if T.null (str "release_date" r) then str "first_air_date" r else str "release_date" r
      if T.null title then Nothing else Just (Candidate ident title original date (fromMaybe 0 (Json.at [ "popularity" ] r >>= Json.number)))

movieFrom :: ByteString -> Either String Movie
movieFrom body = do
  doc <- parsed body
  ident <- maybe (Left "TMDB's movie has no id") Right (int "id" doc)
  let title = str "title" doc
      imdb = str "imdb_id" doc
  if T.null title
    then Left "TMDB's movie has no title"
    else Right (Movie ident (if T.null imdb then Nothing else Just imdb) title (releaseYear (str "release_date" doc)) (fromMaybe 0 (int "runtime" doc)))

seriesFrom :: ByteString -> Either String Series
seriesFrom body = do
  doc <- parsed body
  ident <- maybe (Left "TMDB's show has no id") Right (int "id" doc)
  let name = str "name" doc
      listed = [ n | s <- list [ "seasons" ] doc, Just n <- [ int "season_number" s ], n >= 1 ]
      -- a show's body always lists its seasons; one kept from before
      -- that was read is counted by number_of_seasons
      seasons = if null listed then [ 1 .. fromMaybe 0 (int "number_of_seasons" doc) ] else listed
  if T.null name then Left "TMDB's show has no name" else Right (Series ident name (releaseYear (str "first_air_date" doc)) seasons)

seasonFrom :: ByteString -> Either String [(Int, Text)]
seasonFrom body = do
  doc <- parsed body
  Right $ case Json.at [ "episodes" ] doc of
    Just (Array es) -> [ (n, str "name" e) | e <- es, Just n <- [ int "episode_number" e ] ]
    _ -> []

-- | The show an IMDB id is, or the show of the episode it is.
foundShowFrom :: ByteString -> Either String Int
foundShowFrom body = do
  doc <- parsed body
  let ids key field = case Json.at [ key ] doc of
        Just (Array rs) -> mapMaybe (int field) rs
        _ -> []
  case ids "tv_results" "id" <> ids "tv_episode_results" "show_id" of
    ident : _ -> Right ident
    [] -> Left "no tv_results or tv_episode_results for IMDB ID"

-- | The six questions, answered with TMDB's own JSON. `live` asks
-- TMDB; Filebort.Database puts uniDork's cache tables in front of it.
data Raw = Raw
  { rSearchMovie :: Text -> Int -> IO (Either String ByteString)
  , rMovie :: Int -> IO (Either String ByteString)
  , rSearchShow :: Text -> IO (Either String ByteString)
  , rShow :: Int -> IO (Either String ByteString)
  , rSeason :: Int -> Int -> IO (Either String ByteString)
  , rFind :: Text -> IO (Either String ByteString)
  }

-- | The answers read into what resolving needs.
apiFrom :: Raw -> Api
apiFrom r =
  Api
    { searchMovies = \t y -> (>>= candidatesFrom) <$> rSearchMovie r t y
    , movieDetails = \i -> (>>= movieFrom) <$> rMovie r i
    , searchShows = \t -> (>>= candidatesFrom) <$> rSearchShow r t
    , showDetails = \i -> (>>= seriesFrom) <$> rShow r i
    , seasonOf = \i n -> (>>= seasonFrom) <$> rSeason r i n
    , findShowByImdb = \i -> (>>= foundShowFrom) <$> rFind r i
    }

-- | TMDB through curl, a quarter of a second between questions (what
-- uniDork's artwork stage keeps to). An answer is kept for as long as
-- the program runs, so the files of one season ask about their show
-- once.
live :: FilePath -> ByteString -> IO Raw
live curl token = do
  kept <- newIORef M.empty
  let get :: String -> IO (Either String ByteString)
      get url = do
        before <- M.lookup url <$> readIORef kept
        case before of
          Just body -> pure (Right body)
          Nothing -> do
            threadDelay 250000
            out <- capture 60 curl [ "-sS", "--max-time", "30", "-H", "@-", "-w", "\n%{http_code}", url ] headers
            case out of
              Left why -> pure (Left why)
              Right answer ->
                let (body, code) = B.breakEnd (== '\n') answer
                 in case B.unpack code of
                      "200" -> modifyIORef' kept (M.insert url body) >> pure (Right body)
                      "401" -> pure (Left "TMDB refused the token (401)")
                      "404" -> pure (Left "TMDB has nothing there (404)")
                      "429" -> pure (Left "TMDB says it is being asked too fast (429)")
                      other -> pure (Left ("TMDB answered " <> other))
  pure (Raw (\t y -> get (searchMovieUrl t y)) (get . movieUrl) (get . searchShowUrl) (get . showUrl) (\i n -> get (seasonUrl i n)) (get . findUrl))
  where
    headers = "Authorization: Bearer " <> B.filter (`notElem` ("\r\n" :: String)) token <> "\nAccept: application/json\n"

-- ---------------------------------------------------------------------
-- Everything an NFO is written from
--
-- uniDork: Tmdb.Details.fromJson, Tv.Tmdb.ShowDetails.fromJson,
-- Tv.Tmdb.EpisodeDetails.fromJson.

data Details = Details
  { dTmdb :: !Int
  , dImdb :: !(Maybe Text)
  , dRuntime :: !Int
  , dTitle, dOriginalTitle, dOriginalLanguage, dOverview, dTagline, dReleaseDate :: !Text
  , dVoteAverage :: !Double
  , dVoteCount :: !Int
  , dGenres, dCountries, dStudios :: ![Text]
  , dCollection :: !(Maybe Text)
  , dMpaa :: !Text
  -- ^ the first certification TMDB has for the United States
  , dDirectors, dWriters :: ![Text]
  , dCast :: ![(Text, Text)]
  -- ^ name and character
  , dTags :: ![Text]
  }
  deriving stock (Eq, Show)

list :: [ByteString] -> Value -> [Value]
list path v = case Json.at path v of
  Just (Array xs) -> xs
  _ -> []

distinct :: [Text] -> [Text]
distinct = reverse . foldl (\seen x -> if x `elem` seen then seen else x : seen) []

detailsFrom :: ByteString -> Either String Details
detailsFrom body = do
  doc <- parsed body
  ident <- maybe (Left "TMDB's movie has no id") Right (int "id" doc)
  if T.null (str "title" doc) then Left "TMDB's movie has no title" else Right ()
  let named = filter (not . T.null) . map (str "name")
      crew = [ (str "name" c, str "job" c, str "department" c) | c <- list [ "credits", "crew" ] doc ]
      certs = [ filter (not . T.null) (map (str "certification") (list [ "release_dates" ] r)) | r <- list [ "release_dates", "results" ] doc, str "iso_3166_1" r == "US" ]
      imdb = str "imdb_id" doc
  Right
    Details
      { dTmdb = ident
      , dImdb = if T.null imdb then Nothing else Just imdb
      , dRuntime = fromMaybe 0 (int "runtime" doc)
      , dTitle = str "title" doc
      , dOriginalTitle = str "original_title" doc
      , dOriginalLanguage = str "original_language" doc
      , dOverview = str "overview" doc
      , dTagline = str "tagline" doc
      , dReleaseDate = str "release_date" doc
      , dVoteAverage = fromMaybe 0 (Json.at [ "vote_average" ] doc >>= Json.number)
      , dVoteCount = fromMaybe 0 (int "vote_count" doc)
      , dGenres = named (list [ "genres" ] doc)
      , dCountries = filter (not . T.null) (map (str "iso_3166_1") (list [ "production_countries" ] doc))
      , dStudios = named (list [ "production_companies" ] doc)
      , dCollection = (\c -> if T.null c then Nothing else Just c) . txt =<< (Json.at [ "belongs_to_collection", "name" ] doc >>= Json.text)
      , dMpaa = case certs of
          (c : _) : _ -> c
          _ -> ""
      , dDirectors = distinct [ n | (n, job, _) <- crew, job == "Director" ]
      , dWriters = distinct [ n | (n, _, dept) <- crew, dept == "Writing" ]
      , dCast = [ (str "name" c, str "character" c) | c <- list [ "credits", "cast" ] doc ]
      , dTags = named (list [ "keywords", "keywords" ] doc)
      }

data ShowDetails = ShowDetails
  { shTmdb :: !Int
  , shName, shOriginalName, shOriginalLanguage, shOverview, shFirstAirDate, shStatus :: !Text
  , shSeasons :: !Int
  , shGenres :: ![Text]
  , shRating :: !Text
  -- ^ the United States' content rating, else the first there is
  , shImdb :: !(Maybe Text)
  , shTvdb :: !(Maybe Int)
  , shVoteAverage :: !Double
  , shVoteCount :: !Int
  , shNetworks :: ![Text]
  , shCast :: ![(Text, Text, Int)]
  -- ^ name, character, order
  }
  deriving stock (Eq, Show)

showDetailsFrom :: ByteString -> Either String ShowDetails
showDetailsFrom body = do
  doc <- parsed body
  ident <- maybe (Left "TMDB's show has no id") Right (int "id" doc)
  if T.null (str "name" doc) then Left "TMDB's show has no name" else Right ()
  let ratings = [ (str "iso_3166_1" r, str "rating" r) | r <- list [ "content_ratings", "results" ] doc ]
      imdb = maybe "" txt (Json.at [ "external_ids", "imdb_id" ] doc >>= Json.text)
  Right
    ShowDetails
      { shTmdb = ident
      , shName = str "name" doc
      , shOriginalName = str "original_name" doc
      , shOriginalLanguage = str "original_language" doc
      , shOverview = str "overview" doc
      , shFirstAirDate = str "first_air_date" doc
      , shStatus = str "status" doc
      , shSeasons = fromMaybe 0 (int "number_of_seasons" doc)
      , shGenres = filter (not . T.null) (map (str "name") (list [ "genres" ] doc))
      , shRating = case ([ r | ("US", r) <- ratings, not (T.null r) ], [ r | (_, r) <- ratings, not (T.null r) ]) of
          (r : _, _) -> r
          ([], r : _) -> r
          _ -> ""
      , shImdb = if T.null imdb then Nothing else Just imdb
      , shTvdb = round <$> (Json.at [ "external_ids", "tvdb_id" ] doc >>= Json.number)
      , shVoteAverage = fromMaybe 0 (Json.at [ "vote_average" ] doc >>= Json.number)
      , shVoteCount = fromMaybe 0 (int "vote_count" doc)
      , shNetworks = filter (not . T.null) (map (str "name") (list [ "networks" ] doc))
      , shCast = [ (str "name" c, str "character" c, fromMaybe 0 (int "order" c)) | c <- list [ "credits", "cast" ] doc, not (T.null (str "name" c)) ]
      }

data EpisodeDetails = EpisodeDetails
  { eId, eNumber :: !Int
  , eTitle, eAirDate, eOverview :: !Text
  , eRuntime :: !(Maybe Int)
  , eVoteAverage :: !Double
  , eVoteCount :: !Int
  }
  deriving stock (Eq, Show)

seasonDetailsFrom :: ByteString -> Either String [EpisodeDetails]
seasonDetailsFrom body = do
  doc <- parsed body
  Right
    [ EpisodeDetails (fromMaybe 0 (int "id" e)) n (str "name" e) (str "air_date" e) (str "overview" e) (int "runtime" e) (fromMaybe 0 (Json.at [ "vote_average" ] e >>= Json.number)) (fromMaybe 0 (int "vote_count" e))
    | e <- list [ "episodes" ] doc
    , Just n <- [ int "episode_number" e ]
    ]
