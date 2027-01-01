-- | uniDork's database, read and written.
--
-- Every statement here is the one uniDork runs, table for table and
-- column for column (the uniDork name is beside each), so the two
-- programs can work on one database and a dump of uniDork's restores
-- into what filebort uses. The database is reached through the catalog's
-- Psql: one long-lived psql child, values in and out through COPY and
-- never written into a statement.
--
-- HOW A VALUE GETS INTO A STATEMENT. There is one temporary table,
-- _in, of twenty text columns. The values of a statement are copied
-- into it as a row (`put`), and the statement reads them from there
-- with a cast: "... FROM _in" and "c2::bigint". uniDork bound
-- parameters to prepared statements; this is that, through psql.
module Filebort.Database
  ( Store
  , dbOf
  , open
  , close
  , initSchema
  , hasSchema
  , freshProbe
  , upsertMovieFile
  , rehintMovie
  , upsertEpisodeFile
  , upsertProbeCache
  , MovieRow (..)
  , unresolvedMovies
  , recordMatch
  , recordCandidates
  , assignManually
  , fileKind
  , sayMovie
  , movedQueue
  , sayEpisode
  , sayShow
  , forgetSeason
  , EpisodeRow (..)
  , unresolvedEpisodes
  , recordEpisodeMatch
  , cached
  , cachedWith
  , Renamable (..)
  , renamableMovies
  , priorTarget
  , promoteToBuffer
  , deleteProbeCache
  , retireMissing
  , episodeFileIds
  , RenamableEpisode (..)
  , renamableEpisodes
  , showBody
  , seasonBody
  , staleStaging
  , cleanOrphanCache
  , sweepMissing
  , Identity (..)
  , fileByPath
  , updatePathById
  , updatePathByName
  , command
  , commands
  , query
  , statement
  , atomically
  , t
  , s
  , n
  , txt
  , int
  , optInt
  , lead
  ) where

import Control.Exception (SomeException, throwIO, try)
import Control.Monad (forM_, unless, void)
import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as B
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With, encodeUtf8)
import Data.Text.Encoding.Error (lenientDecode)
import Filebort.Release (Candidate (..), releaseYear)
import Filebort.Tables (statements)
import Filebort.Tmdb
import Filebort.VideoFacts
import Nixtune.Catalog.Psql (Db)
import Nixtune.Catalog.Psql qualified as Psql

newtype Store = Store Db

-- | The session itself, for what keeps its statements elsewhere and
-- copies its values in its own way: the desk's marks (Marks), which
-- are the music half's code over this database.
dbOf :: Store -> Db
dbOf (Store db) = db

open :: FilePath -> String -> IO Store
open psql target = do
  db <- Psql.open psql target
  Psql.exec db ("create temporary table _in (" <> B.intercalate ", " [ "c" <> B.pack (show i) <> " text" | i <- [ 1 .. 20 :: Int ] ] <> ")")
  pure (Store db)

close :: Store -> IO ()
close (Store db) = Psql.close db

-- | Every table uniDork has, made if it is not there.
initSchema :: Store -> IO ()
initSchema (Store db) = mapM_ (Psql.exec db) statements

hasSchema :: Store -> IO Bool
hasSchema (Store db) = (== [ [ Just "t" ] ]) <$> Psql.rows db "select to_regclass('files') is not null and to_regclass('probe_cache') is not null and to_regclass('episode_associations') is not null"

t :: Text -> Maybe ByteString
t = Just . encodeUtf8

s :: String -> Maybe ByteString
s = t . T.pack

n :: (Show a) => a -> Maybe ByteString
n = Just . B.pack . show

txt :: Maybe ByteString -> Text
txt = maybe "" (decodeUtf8With lenientDecode)

int :: Maybe ByteString -> Int
int = maybe 0 (maybe 0 (fromIntegral . fst) . B.readInteger)

-- | The first column of a row. Nothing for a row with no columns.
lead :: [Maybe ByteString] -> Maybe ByteString
lead = \case
  v : _ -> v
  [] -> Nothing

optInt :: Maybe ByteString -> Maybe Int
optInt = (>>= fmap (fromIntegral . fst) . B.readInteger)

-- | The values of the next statement.
put :: Db -> [[Maybe ByteString]] -> IO ()
put db rs = do
  Psql.exec db "truncate _in"
  unless (all null rs) $ Psql.copyIn db ("_in (" <> B.intercalate ", " [ "c" <> B.pack (show i) | i <- [ 1 .. maximum (map length rs) ] ] <> ")") rs

run :: Db -> [Maybe ByteString] -> ByteString -> IO ()
run db values sql = put db [ values ] >> Psql.exec db sql

ask :: Db -> [Maybe ByteString] -> ByteString -> IO [[Maybe ByteString]]
ask db values sql = put db [ values ] >> Psql.rows db sql

-- | uniDork: Stage.probeCacheFreshSql. Whether a file at this path, of
-- this size and not changed since, has been probed.
freshProbe :: Store -> FilePath -> Integer -> Integer -> IO Bool
freshProbe (Store db) path mtime size =
  (/= [ [ Just "0" ] ]) <$> ask db [ s path, n mtime, n size ] "SELECT COUNT(*) FROM probe_cache pc JOIN files f ON f.file_id = pc.file_id, _in WHERE pc.original_path = c1 AND pc.mtime >= c2::bigint AND pc.size_bytes = c3::bigint AND f.stage <> 'missing'"

facts :: FilePath -> Text -> Probed -> [Maybe ByteString]
facts path name p = [ t (pCrc p), n (pSize p), s path, t name, n (pDuration p), t (vCodec v), n (vWidth v), n (vHeight v), n (vBitDepth v), Just (probedToJson p) ]
  where
    v = pVideo p

common :: ByteString
common = "original_path = EXCLUDED.original_path, original_name = EXCLUDED.original_name, duration_sec = EXCLUDED.duration_sec, video_codec = EXCLUDED.video_codec, width = EXCLUDED.width, height = EXCLUDED.height, bit_depth = EXCLUDED.bit_depth, probe_json = EXCLUDED.probe_json, hint_title = COALESCE(EXCLUDED.hint_title, files.hint_title), hint_year = COALESCE(EXCLUDED.hint_year, files.hint_year)"

-- | uniDork: Stage.upsertFileSql.
upsertMovieFile :: Store -> FilePath -> Text -> (Maybe Text, Maybe Int, Maybe Int) -> Text -> Probed -> IO ()
upsertMovieFile (Store db) path name (title, year, tmdb) stage p =
  run db (facts path name p <> [ title >>= t, year >>= n, tmdb >>= n, t stage ]) $
    "INSERT INTO files (crc32, size_bytes, original_path, original_name, source_name, duration_sec, video_codec, width, height, bit_depth, probe_json, hint_title, hint_year, hint_tmdb_id, stage) SELECT c1, c2::bigint, c3, c4, c4, c5::double precision, c6, c7::integer, c8::integer, c9::integer, c10, c11, c12::integer, c13::integer, c14 FROM _in ON CONFLICT (crc32, size_bytes) DO UPDATE SET "
      <> common
      <> ", hint_tmdb_id = COALESCE(EXCLUDED.hint_tmdb_id, files.hint_tmdb_id), stage = EXCLUDED.stage, probed_at = NOW()"

-- | A waiting movie file with no match is given the hint its NFOs give
-- now, which may be none. Whether anything was changed. A file that
-- has a match, or has left this stage, is not touched.
rehintMovie :: Store -> FilePath -> Text -> (Maybe Text, Maybe Int, Maybe Int) -> IO Bool
rehintMovie (Store db) path stage (title, year, tmdb) = do
  differing <- ask db [ s path, t stage, title >>= t, year >>= n, tmdb >>= n ] ("SELECT f.file_id FROM files f, _in WHERE " <> which <> " AND (f.hint_title, f.hint_year, f.hint_tmdb_id) IS DISTINCT FROM (c3, c4::integer, c5::integer)")
  if null differing
    then pure False
    else True <$ Psql.exec db ("UPDATE files f SET hint_title = c3, hint_year = c4::integer, hint_tmdb_id = c5::integer FROM _in WHERE " <> which)
  where
    which = "f.original_path = c1 AND f.stage = c2 AND f.media_kind = 'movie' AND NOT EXISTS (SELECT 1 FROM associations a WHERE a.file_id = f.file_id)"

-- | uniDork: Tv.Stage.upsertFileSql. The hints are the title, the
-- year, the show's TMDB id, an IMDB id, the season and the episode.
upsertEpisodeFile :: Store -> FilePath -> Text -> (Maybe Text, Maybe Int, Maybe Int, Maybe Text, Maybe Int, Maybe Int) -> Text -> Probed -> IO ()
upsertEpisodeFile (Store db) path name (title, year, showId, imdb, season, episode) stage p =
  run db (facts path name p <> [ title >>= t, year >>= n, showId >>= n, imdb >>= t, season >>= n, episode >>= n, t stage ]) $
    "INSERT INTO files (crc32, size_bytes, original_path, original_name, source_name, duration_sec, video_codec, width, height, bit_depth, probe_json, hint_title, hint_year, hint_show_tmdb_id, hint_imdb_id, hint_season, hint_episode, stage, media_kind) SELECT c1, c2::bigint, c3, c4, c4, c5::double precision, c6, c7::integer, c8::integer, c9::integer, c10, c11, c12::integer, c13::integer, c14, c15::integer, c16::integer, c17, 'episode' FROM _in ON CONFLICT (crc32, size_bytes) DO UPDATE SET "
      <> common
      <> ", hint_show_tmdb_id = COALESCE(EXCLUDED.hint_show_tmdb_id, files.hint_show_tmdb_id), hint_imdb_id = COALESCE(EXCLUDED.hint_imdb_id, files.hint_imdb_id), hint_season = COALESCE(EXCLUDED.hint_season, files.hint_season), hint_episode = COALESCE(EXCLUDED.hint_episode, files.hint_episode), stage = EXCLUDED.stage, media_kind = EXCLUDED.media_kind, probed_at = NOW()"

-- | uniDork: Stage.upsertProbeCacheSql.
upsertProbeCache :: Store -> FilePath -> Integer -> Probed -> IO ()
upsertProbeCache (Store db) path mtime p =
  run db [ s path, n mtime, n (pSize p), t (pCrc p) ] "INSERT INTO probe_cache (original_path, mtime, size_bytes, file_id) SELECT c1, c2::bigint, c3::bigint, (SELECT file_id FROM files WHERE crc32 = c4 AND size_bytes = c3::bigint) FROM _in ON CONFLICT (original_path) DO UPDATE SET mtime = EXCLUDED.mtime, size_bytes = EXCLUDED.size_bytes, file_id = EXCLUDED.file_id, cached_at = NOW()"

data MovieRow = MovieRow
  { mrId :: !Int
  , mrName :: !Text
  , mrDuration :: !Double
  , mrTitle :: !(Maybe Text)
  , mrYear, mrTmdb :: !(Maybe Int)
  , mrPath :: !Text
  }
  deriving stock (Eq, Show)

-- | uniDork: Resolve.selectUnresolvedChunkSql, a hundred at a time.
unresolvedMovies :: Store -> Int -> IO [MovieRow]
unresolvedMovies (Store db) after =
  map row <$> ask db [ n after ] "SELECT f.file_id, f.original_name, f.duration_sec, f.hint_title, f.hint_year, f.hint_tmdb_id, f.original_path FROM files f LEFT JOIN associations a ON a.file_id = f.file_id, _in WHERE a.file_id IS NULL AND f.stage <> 'buffer' AND f.media_kind = 'movie' AND f.file_id > c1::bigint ORDER BY f.file_id LIMIT 100"
  where
    row r = case r of
      [ i, name, d, title, y, tm, path ] -> MovieRow (int i) (txt name) (maybe 0 (read . B.unpack) d) (decodeUtf8With lenientDecode <$> title) (optInt y) (optInt tm) (txt path)
      _ -> MovieRow 0 "" 0 Nothing Nothing Nothing ""

-- | uniDork: Resolve.writeMatch: the association, and every other one
-- of the file's that was not made by hand removed.
recordMatch :: Store -> Int -> Int -> Int -> Text -> IO ()
recordMatch (Store db) file tmdb confidence source = do
  run db [ n file, n tmdb, n confidence, t source ] "INSERT INTO associations (file_id, tmdb_id, confidence, match_source) SELECT c1::bigint, c2::integer, c3::integer, c4 FROM _in ON CONFLICT (file_id, tmdb_id) DO UPDATE SET confidence = EXCLUDED.confidence, match_source = EXCLUDED.match_source, associated_at = NOW() WHERE associations.match_source <> 'manual'"
  Psql.exec db "DELETE FROM associations USING _in WHERE file_id = c1::bigint AND tmdb_id <> c2::integer AND match_source <> 'manual'"

-- | uniDork: Resolve.writeCandidates: what was offered for a file that
-- was not matched, in place of what was offered before.
recordCandidates :: Store -> Int -> [(Candidate, Int)] -> IO ()
recordCandidates (Store db) file scored = do
  run db [ n file ] "DELETE FROM resolve_candidates USING _in WHERE file_id = c1::bigint"
  unless (null scored) $ do
    put db [ [ n file, n (cId c), n score, t (cTitle c), t (cDate c), n (cPopularity c) ] | (c, score) <- scored ]
    Psql.exec db "INSERT INTO resolve_candidates (file_id, tmdb_id, score, title, release_date, popularity) SELECT DISTINCT ON (c2) c1::bigint, c2::integer, c3::integer, c4, c5, c6::double precision FROM _in ON CONFLICT (file_id, tmdb_id) DO UPDATE SET score = EXCLUDED.score, title = EXCLUDED.title, release_date = EXCLUDED.release_date, popularity = EXCLUDED.popularity, suggested_at = NOW()"

-- | uniDork: Resolve.assignWrite: every association of the file
-- removed, this one put in as made by hand, and what was offered for
-- it forgotten. A match made by hand is never replaced by resolve.
assignManually :: Store -> Int -> Int -> IO ()
assignManually (Store db) file tmdb = do
  run db [ n file, n tmdb ] "DELETE FROM associations USING _in WHERE file_id = c1::bigint"
  Psql.exec db "INSERT INTO associations (file_id, tmdb_id, confidence, match_source) SELECT c1::bigint, c2::integer, 100, 'manual' FROM _in ON CONFLICT (file_id, tmdb_id) DO UPDATE SET confidence = 100, match_source = 'manual', associated_at = NOW()"
  Psql.exec db "DELETE FROM resolve_candidates USING _in WHERE file_id = c1::bigint"

-- | What a file was read as, where it has got to, its name and its
-- path. Nothing for a number no file has.
fileKind :: Store -> Int -> IO (Maybe (Text, Text, Text, Text))
fileKind (Store db) file = do
  rs <- ask db [ n file ] "SELECT f.media_kind, f.stage, f.original_name, f.original_path FROM files f, _in WHERE f.file_id = c1::bigint"
  pure $ case rs of
    [ [ kind@(Just _), stage@(Just _), name@(Just _), path@(Just _) ] ] -> Just (txt kind, txt stage, txt name, txt path)
    _ -> Nothing

-- | A person has said a waiting file is this movie, whichever queue it
-- came in by: it is a movie from here on, any episode it was matched
-- to is forgotten, and the movie is its match, made by hand.
sayMovie :: Store -> Int -> Int -> IO ()
sayMovie store@(Store db) file tmdb = atomically store $ do
  run db [ n file ] "UPDATE files f SET media_kind = 'movie' FROM _in WHERE f.file_id = c1::bigint"
  Psql.exec db "DELETE FROM episode_associations USING _in WHERE file_id = c1::bigint"
  assignManually store file tmdb

-- | And that it is these episodes of this show: it is an episode from
-- here on, any movie it was matched to or offered is forgotten, and
-- the episodes are its match, made by hand.
sayEpisode :: Store -> Int -> Int -> Int -> [Int] -> IO ()
sayEpisode store@(Store db) file ident season eps = atomically store $ do
  run db [ n file ] "UPDATE files f SET media_kind = 'episode' FROM _in WHERE f.file_id = c1::bigint"
  Psql.exec db "DELETE FROM associations USING _in WHERE file_id = c1::bigint"
  Psql.exec db "DELETE FROM resolve_candidates USING _in WHERE file_id = c1::bigint"
  recordEpisodeMatch store file ident season eps 100 "manual"

-- | A waiting file has been moved by hand from one queue to the other
-- (Stages.requeue): the row follows it, and so does what is kept of
-- its probe, so that the other queue's probe stage does not read the
-- whole file again to find what is already known.
movedQueue :: Store -> Int -> Text -> Text -> IO ()
movedQueue store@(Store db) file from to = atomically store $ do
  -- Waiting, wherever it came from: a file sent back from the library
  -- or from quarantine is the rename stage's to name again.
  run db [ n file, t from, t to ] "UPDATE files f SET original_path = c3, stage = 'staging' FROM _in WHERE f.file_id = c1::bigint"
  Psql.exec db "DELETE FROM probe_cache USING _in WHERE original_path = c3"
  Psql.exec db "UPDATE probe_cache p SET original_path = c3 FROM _in WHERE p.original_path = c2"

-- | A person has said a file is of this show without saying which
-- episode: it is an episode from here on, any movie it was matched to
-- or offered is forgotten, and the show is its hint, which is what an
-- NFO beside it would have given. tv-resolve reads the hint at every
-- run (unresolvedEpisodes) and looks for no other show.
sayShow :: Store -> Int -> Int -> IO ()
sayShow store@(Store db) file ident = atomically store $ do
  run db [ n file, n ident ] "UPDATE files f SET media_kind = 'episode', hint_show_tmdb_id = c2::integer FROM _in WHERE f.file_id = c1::bigint"
  Psql.exec db "DELETE FROM associations USING _in WHERE file_id = c1::bigint"
  Psql.exec db "DELETE FROM resolve_candidates USING _in WHERE file_id = c1::bigint"

-- | Forget what TMDB said of a season, so that it is asked again. A
-- kept season is never asked for twice by itself, and a show still
-- being broadcast gains episodes after its season was first kept.
forgetSeason :: Store -> Int -> Int -> IO ()
forgetSeason (Store db) ident season = run db [ n ident, n season ] "DELETE FROM tmdb_season_cache USING _in WHERE tmdb_show_id = c1::integer AND season = c2::integer"

data EpisodeRow = EpisodeRow
  { erId :: !Int
  , erName :: !Text
  , erTitle :: !(Maybe Text)
  , erYear, erShow :: !(Maybe Int)
  , erImdb :: !(Maybe Text)
  , erPath :: !Text
  }
  deriving stock (Eq, Show)

-- | uniDork: Tv.Resolve.selectUnresolvedTvChunkSql.
unresolvedEpisodes :: Store -> Int -> IO [EpisodeRow]
unresolvedEpisodes (Store db) after =
  map row <$> ask db [ n after ] "SELECT f.file_id, f.original_name, f.hint_title, f.hint_year, f.hint_show_tmdb_id, f.hint_imdb_id, f.original_path FROM files f LEFT JOIN episode_associations a ON a.file_id = f.file_id, _in WHERE a.file_id IS NULL AND f.media_kind = 'episode' AND f.stage = 'staging' AND f.file_id > c1::bigint ORDER BY f.file_id LIMIT 100"
  where
    row r = case r of
      [ i, name, title, y, sh, imdb, path ] -> EpisodeRow (int i) (txt name) (decodeUtf8With lenientDecode <$> title) (optInt y) (optInt sh) (decodeUtf8With lenientDecode <$> imdb) (txt path)
      _ -> EpisodeRow 0 "" Nothing Nothing Nothing Nothing ""

-- | uniDork: Tv.Resolve.writeMatch.
recordEpisodeMatch :: Store -> Int -> Int -> Int -> [Int] -> Int -> Text -> IO ()
recordEpisodeMatch (Store db) file ident season eps confidence source = do
  run db [ n file ] "DELETE FROM episode_associations USING _in WHERE file_id = c1::bigint"
  put db [ [ n file, n ident, n season, n e, n confidence, t source ] | e <- eps ]
  Psql.exec db "INSERT INTO episode_associations (file_id, tmdb_show_id, season, episode, confidence, match_source) SELECT c1::bigint, c2::integer, c3::integer, c4::integer, c5::integer, c6 FROM _in ON CONFLICT (file_id, tmdb_show_id, season, episode) DO UPDATE SET confidence = EXCLUDED.confidence, match_source = EXCLUDED.match_source, associated_at = NOW()"

one :: [[Maybe ByteString]] -> Maybe ByteString
one rs = case rs of
  [ Just v ] : _ -> Just v
  _ -> Nothing

-- | TMDB with uniDork's cache tables in front of it: a search in
-- tmdb_search_cache or tmdb_tv_search_cache, a movie in movies, a show
-- in shows, a season in tmdb_season_cache with its episodes in
-- episodes. An IMDB id is looked for in shows before TMDB is asked.
-- uniDork: Tmdb.cachedSearchWith, cachedDetailsWith,
-- Tv.Tmdb.cachedSearchWith, cachedShowDetailsWith, cachedSeasonWith,
-- and the lookupShowByImdbDb of Tv.Resolve.resolveShowPick.
--
-- A kept search is believed for as long as `runKeep` says, and
-- `cachedWith` takes another measure (.inference/filebort.allium,
-- SearchIsAskedAgain).
cached :: Store -> Raw -> Raw
cached = cachedWith runKeep

cachedWith :: Keep -> Store -> Raw -> Raw
cachedWith life (Store db) raw =
  Raw
    { rSearchMovie = \title year -> searching title (ask db [ t title, n year ] ("SELECT payload, " <> age <> " FROM tmdb_search_cache, _in WHERE search_title = c1 AND search_year = c2::integer")) (rSearchMovie raw title year) $ \body ->
        run db [ t title, n year, Just body ] "INSERT INTO tmdb_search_cache (search_title, search_year, payload) SELECT c1, c2::integer, c3 FROM _in ON CONFLICT (search_title, search_year) DO UPDATE SET payload = EXCLUDED.payload, fetched_at = NOW()"
    , rMovie = \ident -> through (ask db [ n ident ] "SELECT details_json FROM movies, _in WHERE tmdb_id = c1::integer") (rMovie raw ident) $ \body ->
        forM_ (detailsFrom body) $ \d ->
          run db [ n ident, dImdb d >>= t, t (dTitle d), t (dOriginalTitle d), t (dOriginalLanguage d), releaseYear (dReleaseDate d) >>= n, (if dRuntime d == 0 then Nothing else n (dRuntime d)), t (dOverview d), t (dTagline d), t (dMpaa d), n (dVoteAverage d), n (dVoteCount d), dCollection d >>= t, Just body ] $
            "INSERT INTO movies (tmdb_id, imdb_id, tvdb_id, title, original_title, original_language, year, runtime_min, overview, tagline, mpaa, vote_average, vote_count, collection, details_json) SELECT c1::integer, c2, NULL, c3, c4, c5, c6::integer, c7::integer, c8, c9, c10, c11::double precision, c12::integer, c13, c14 FROM _in "
              <> "ON CONFLICT (tmdb_id) DO UPDATE SET imdb_id = EXCLUDED.imdb_id, tvdb_id = EXCLUDED.tvdb_id, title = EXCLUDED.title, original_title = EXCLUDED.original_title, original_language = EXCLUDED.original_language, year = EXCLUDED.year, runtime_min = EXCLUDED.runtime_min, overview = EXCLUDED.overview, tagline = EXCLUDED.tagline, mpaa = EXCLUDED.mpaa, vote_average = EXCLUDED.vote_average, vote_count = EXCLUDED.vote_count, collection = EXCLUDED.collection, details_json = EXCLUDED.details_json, fetched_at = NOW()"
    , rSearchShow = \title -> searching title (ask db [ t title ] ("SELECT payload, " <> age <> " FROM tmdb_tv_search_cache, _in WHERE search_title = c1 AND search_year = -1")) (rSearchShow raw title) $ \body ->
        run db [ t title, Just body ] "INSERT INTO tmdb_tv_search_cache (search_title, search_year, payload) SELECT c1, -1, c2 FROM _in ON CONFLICT (search_title, search_year) DO UPDATE SET payload = EXCLUDED.payload, fetched_at = NOW()"
    , rShow = \ident -> through (ask db [ n ident ] "SELECT details_json FROM shows, _in WHERE tmdb_show_id = c1::integer") (rShow raw ident) $ \body ->
        forM_ (showDetailsFrom body) $ \d ->
          run db [ n ident, shImdb d >>= t, shTvdb d >>= n, t (shName d), t (shOriginalName d), t (shOriginalLanguage d), releaseYear (shFirstAirDate d) >>= n, t (shStatus d), t (shRating d), Just body ] $
            "INSERT INTO shows (tmdb_show_id, imdb_id, tvdb_id, name, original_name, original_language, first_air_year, status, rating, details_json) SELECT c1::integer, c2, c3, c4, c5, c6, c7::integer, c8, c9, c10 FROM _in "
              <> "ON CONFLICT (tmdb_show_id) DO UPDATE SET imdb_id = EXCLUDED.imdb_id, tvdb_id = EXCLUDED.tvdb_id, name = EXCLUDED.name, original_name = EXCLUDED.original_name, original_language = EXCLUDED.original_language, first_air_year = EXCLUDED.first_air_year, status = EXCLUDED.status, rating = EXCLUDED.rating, details_json = EXCLUDED.details_json, fetched_at = NOW()"
    , rSeason = \ident season -> through (ask db [ n ident, n season ] "SELECT payload FROM tmdb_season_cache, _in WHERE tmdb_show_id = c1::integer AND season = c2::integer") (rSeason raw ident season) $ \body ->
        forM_ (seasonDetailsFrom body) $ \eps -> do
          run db [ n ident, n season, Just body ] "INSERT INTO tmdb_season_cache (tmdb_show_id, season, payload) SELECT c1::integer, c2::integer, c3 FROM _in ON CONFLICT (tmdb_show_id, season) DO UPDATE SET payload = EXCLUDED.payload, fetched_at = NOW()"
          unless (null eps) $ do
            put db [ [ n ident, n season, n (eNumber e), t (eTitle e), t (eAirDate e), eRuntime e >>= n ] | e <- eps ]
            -- An episode can only be kept for a show that is: a season
            -- asked for before its show is left out of `episodes`.
            Psql.exec db "INSERT INTO episodes (tmdb_show_id, season, episode, title, air_date, runtime_min) SELECT DISTINCT ON (c3) c1::integer, c2::integer, c3::integer, c4, c5, c6::integer FROM _in WHERE EXISTS (SELECT 1 FROM shows WHERE tmdb_show_id = c1::integer) ON CONFLICT (tmdb_show_id, season, episode) DO UPDATE SET title = EXCLUDED.title, air_date = EXCLUDED.air_date, runtime_min = EXCLUDED.runtime_min, fetched_at = NOW()"
    , rFind = \imdb -> do
        known <- one <$> ask db [ t imdb ] "SELECT tmdb_show_id FROM shows, _in WHERE imdb_id = c1"
        case known of
          Just ident -> pure (Right ("{\"tv_results\":[{\"id\":" <> ident <> "}]}"))
          Nothing -> rFind raw imdb
    }
  where
    through look fetch keep = do
      before <- one <$> look
      case before of
        Just body -> pure (Right body)
        Nothing -> do
          got <- fetch
          forM_ got keep
          pure got
    -- How long ago a row was kept, in seconds.
    age = "floor(extract(epoch FROM now() - fetched_at))::bigint"
    -- A search. What is kept is uniDork's envelope (Tmdb.envelope),
    -- so each program reads what the other kept. A row young enough
    -- (Tmdb.askAgain) that holds an answer is the answer, and one that
    -- holds uniDork's record of a failure is that failure. Anything
    -- else is asked for again and kept over, with the time. Only an
    -- answer results can be read from is kept, as uniDork keeps only
    -- what it could read. If TMDB cannot be asked, an answer that is
    -- kept is still the answer, however old.
    searching key look fetch store = do
      before <- look
      let kept = case before of
            [ Just body, seconds ] : _ -> Just (body, maybe 0 (maybe 0 fst . B.readInteger) seconds)
            _ -> Nothing
      case kept of
        Just (body, seconds) | not (askAgain life seconds body) -> pure $ case keptSearch body of
          KeptFailure why -> Left (T.unpack why)
          _ -> Right body
        _ -> do
          got <- fetch
          case (got, kept) of
            (Right body, _) -> Right body <$ forM_ (candidatesFrom body) (\_ -> store (envelope key body))
            (Left _, Just (body, _)) | keptSearch body == KeptAnswer -> pure (Right body)
            (Left why, _) -> pure (Left why)

data Renamable = Renamable
  { rnFile :: !Int
  , rnCrc, rnPath :: !Text
  , rnProbe :: !ByteString
  , rnTmdb :: !Int
  , rnImdb :: !(Maybe Text)
  , rnTitle :: !Text
  , rnYear :: !(Maybe Int)
  , rnDetails :: !ByteString
  }
  deriving stock (Eq, Show)

-- | uniDork: Rename.selectRenamableChunkSql, fifty at a time.
renamableMovies :: Store -> Int -> IO [Renamable]
renamableMovies (Store db) after =
  concatMap row <$> ask db [ n after ] "SELECT f.file_id, f.crc32, f.original_path, f.probe_json, m.tmdb_id, m.imdb_id, m.title, m.year, m.details_json FROM files f JOIN associations a ON a.file_id = f.file_id JOIN movies m ON m.tmdb_id = a.tmdb_id, _in WHERE f.stage = 'staging' AND f.file_id > c1::bigint ORDER BY f.file_id LIMIT 50"
  where
    row r = case r of
      [ i, crc, path, probe, tm, imdb, title, y, details ] -> [ Renamable (int i) (txt crc) (txt path) (fromMaybe "" probe) (int tm) (decodeUtf8With lenientDecode <$> imdb) (txt title) (optInt y) (fromMaybe "" details) ]
      _ -> []

-- | uniDork: Rename.selectProposedSql. Where a file of this checksum
-- was renamed to before.
priorTarget :: Store -> Text -> IO (Maybe Text)
priorTarget (Store db) crc = fmap (decodeUtf8With lenientDecode) . one <$> ask db [ t crc ] "SELECT proposed_folder FROM files, _in WHERE crc32 = c1 AND proposed_folder IS NOT NULL"

-- | uniDork: Rename.promoteToBufferSql.
promoteToBuffer :: Store -> Text -> Text -> Text -> Text -> Text -> Integer -> IO ()
promoteToBuffer (Store db) path name base folder crc size =
  run db [ t path, t name, t base, t folder, t crc, n size ] "UPDATE files SET original_path = c1, original_name = c2, proposed_name = c3, proposed_folder = c4, stage = 'buffer' FROM _in WHERE crc32 = c5 AND size_bytes = c6::bigint"

-- | uniDork: Rename.deleteProbeCacheSql.
deleteProbeCache :: Store -> Text -> IO ()
deleteProbeCache (Store db) path = run db [ t path ] "DELETE FROM probe_cache USING _in WHERE original_path = c1"

-- | uniDork: Rename.retireMissingSql.
retireMissing :: Store -> Text -> IO ()
retireMissing (Store db) path = run db [ t path ] "UPDATE files SET stage = 'missing' FROM _in WHERE original_path = c1 AND stage = 'staging'"

-- | uniDork: Tv.Rename.selectEpisodeFileIdsSql, twenty-five files at a
-- time.
episodeFileIds :: Store -> Int -> IO [Int]
episodeFileIds (Store db) after = map (int . lead) <$> ask db [ n after ] "SELECT DISTINCT f.file_id FROM files f JOIN episode_associations a ON a.file_id = f.file_id, _in WHERE f.stage = 'staging' AND f.media_kind = 'episode' AND f.file_id > c1::bigint ORDER BY f.file_id LIMIT 25"

data RenamableEpisode = RenamableEpisode
  { reFile :: !Int
  , reCrc, rePath :: !Text
  , reProbe :: !ByteString
  , reShow :: !Int
  , reShowName :: !Text
  , reFirstAired :: !(Maybe Int)
  , reSeason, reEpisode :: !Int
  , reTitle :: !Text
  }
  deriving stock (Eq, Show)

-- | uniDork: Tv.Rename.selectEpisodeRenamableChunkSql: a row for each
-- episode of each file, the files in order.
renamableEpisodes :: Store -> Int -> Int -> IO [RenamableEpisode]
renamableEpisodes (Store db) after upTo =
  concatMap row <$> ask db [ n after, n upTo ] "SELECT f.file_id, f.crc32, f.original_path, f.probe_json, s.tmdb_show_id, s.name, s.first_air_year, a.season, a.episode, e.title FROM files f JOIN episode_associations a ON a.file_id = f.file_id JOIN shows s ON s.tmdb_show_id = a.tmdb_show_id JOIN episodes e ON e.tmdb_show_id = a.tmdb_show_id AND e.season = a.season AND e.episode = a.episode, _in WHERE f.stage = 'staging' AND f.media_kind = 'episode' AND f.file_id > c1::bigint AND f.file_id <= c2::bigint ORDER BY f.file_id, a.season, a.episode"
  where
    row r = case r of
      [ i, crc, path, probe, sh, name, y, se, ep, title ] -> [ RenamableEpisode (int i) (txt crc) (txt path) (fromMaybe "" probe) (int sh) (txt name) (optInt y) (int se) (int ep) (txt title) ]
      _ -> []

-- | uniDork: Tv.Tmdb.selectShowSql.
showBody :: Store -> Int -> IO (Maybe ByteString)
showBody (Store db) ident = one <$> ask db [ n ident ] "SELECT details_json FROM shows, _in WHERE tmdb_show_id = c1::integer"

-- | uniDork: Tv.Tmdb.selectSeasonSql.
seasonBody :: Store -> Int -> Int -> IO (Maybe ByteString)
seasonBody (Store db) ident season = one <$> ask db [ n ident, n season ] "SELECT payload FROM tmdb_season_cache, _in WHERE tmdb_show_id = c1::integer AND season = c2::integer"

-- | uniDork: Rename.sweepStaleStagingChunkSql.
staleStaging :: Store -> Int -> Int -> IO [(Int, Text)]
staleStaging (Store db) after limit = concatMap row <$> ask db [ n after ] ("SELECT file_id, original_path FROM files, _in WHERE stage = 'staging' AND file_id > c1::bigint ORDER BY file_id LIMIT " <> B.pack (show (max 1 limit)))
  where
    row r = case r of
      [ i, path ] -> [ (int i, txt path) ]
      _ -> []

-- | uniDork: Rename.cleanOrphanCacheSql.
cleanOrphanCache :: Store -> IO ()
cleanOrphanCache (Store db) = Psql.exec db "DELETE FROM probe_cache WHERE file_id IS NULL OR file_id IN (SELECT file_id FROM files WHERE stage = 'missing')"

-- | uniDork: Rename.sweepMissingSql.
sweepMissing :: Store -> IO ()
sweepMissing (Store db) = Psql.exec db "DELETE FROM files WHERE stage = 'missing'"

data Identity = Identity
  { idFile :: !Int
  , idCrc :: !Text
  , idSize :: !Integer
  , idName :: !Text
  }
  deriving stock (Eq, Show)

-- | uniDork: Move.selectFileByPathSql.
fileByPath :: Store -> Text -> IO (Maybe Identity)
fileByPath (Store db) path = do
  rs <- ask db [ t path ] "SELECT f.file_id, f.crc32, f.size_bytes, f.original_name FROM files f, _in WHERE f.original_path = c1"
  pure $ case rs of
    [ i, crc, size, name ] : _ -> Just (Identity (int i) (txt crc) (maybe 0 (maybe 0 fst . B.readInteger) size) (txt name))
    _ -> Nothing

-- | uniDork: Move.updateFilePathSql.
updatePathById :: Store -> Text -> Text -> Text -> Integer -> IO ()
updatePathById (Store db) path name crc size = run db [ t path, t name, t crc, n size ] "UPDATE files SET original_path = c1, original_name = c2, stage = 'library' FROM _in WHERE crc32 = c3 AND size_bytes = c4::bigint"

-- | uniDork: Tv.Move.updatePathSql, which the movie move uses too.
updatePathByName :: Store -> Text -> Text -> Text -> IO ()
updatePathByName (Store db) path name old = void (run db [ t path, t name, t old ] "UPDATE files SET original_path = c1, original_name = c2, stage = 'library' FROM _in WHERE original_path = c3")

-- ---------------------------------------------------------------------
-- for the stages that keep their statements beside their own code

-- | A statement run with these values in _in.
command :: Store -> [Maybe ByteString] -> ByteString -> IO ()
command (Store db) = run db

-- | A statement run once over many rows of values in _in.
commands :: Store -> [[Maybe ByteString]] -> ByteString -> IO ()
commands (Store db) rows sql = unless (null rows) (put db rows >> Psql.exec db sql)

query :: Store -> [Maybe ByteString] -> ByteString -> IO [[Maybe ByteString]]
query (Store db) = ask db

statement :: Store -> ByteString -> IO ()
statement (Store db) = Psql.exec db

-- | All of it or none of it.
atomically :: Store -> IO a -> IO a
atomically (Store db) act = do
  Psql.exec db "BEGIN"
  done <- try act
  case done of
    Right a -> a <$ Psql.exec db "COMMIT"
    Left (e :: SomeException) -> try (Psql.exec db "ROLLBACK") >>= \(_ :: Either SomeException ()) -> throwIO e
