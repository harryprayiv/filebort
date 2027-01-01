-- | What uniDork's orchestrator did beside running the stages, where
-- it is about the renamer's own data: the files waiting for a decision
-- (pending), the counts (status), and a dump of the database before a
-- run that writes (backup).
--
-- Ported from nix/orchestrator.nix (cmd_pending, cmd_status) and
-- nix/postgres.nix (pg-backup) of uniDork. Starting, stopping and
-- restoring a PostgreSQL cluster of its own, which the orchestrator
-- also did, is not here: on blade the database is the system's.
module Filebort.Upkeep
  ( pending
  , status
  , metrics
  , writeMetrics
  , Backup (..)
  , backupInit
  , backupList
  , backupRun
  , repath
  , trash
  , inTrash
  ) where

import Control.Monad (forM, forM_, unless, when)
import Data.ByteString.Char8 qualified as B
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, sortOn)
import Data.Ord (Down (..))
import Data.Time.Clock (diffUTCTime, getCurrentTime)
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Data.Time.Format (defaultTimeLocale, formatTime)
import Filebort.Plan (listed, tryIO)
import Filebort.Database (Store, atomically, command, int, lead, query, s, statement, txt)
import Filebort.Database qualified as D
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import Nixtune.Catalog.Report (recentKept, recentLines)
import Nixtune.Catalog.Child (capture)
import Filebort.Tables (discardedDdl)
import System.Directory (createDirectoryIfMissing, doesFileExist, doesPathExist, getModificationTime, removeDirectory, removeFile, removePathForcibly, renameFile)

column :: Store -> B.ByteString -> IO [String]
column store sql = map (T.unpack . txt . lead) . filter (not . null) <$> query store [] sql

-- | uniDork: `unidork pending`. The movie files resolve could not
-- place, and for the doubtful ones what TMDB offered and how each
-- scored. `filebort movie-assign FILE_ID TMDB_ID` settles one. A file
-- that is no longer where it was (stage "missing") is left out: there
-- is nothing of it to name.
pending :: (String -> IO ()) -> Store -> IO ()
pending say store = do
  say "=== no association, no candidates ==="
  say "    (no year parsed from the name, or tmdb returned nothing)"
  mapM_ say =<< column store "SELECT '  ' || rpad(p.file_id::text, 7) || CASE WHEN p.folder IS NULL OR p.folder = p.stem THEN p.name ELSE p.folder || '/' || p.name END FROM (SELECT f.file_id, f.original_name AS name, substring(f.original_path from '([^/]+)/[^/]+$') AS folder, COALESCE(substring(f.original_name from '^(.*)\\.[^.]*$'), f.original_name) AS stem FROM files f LEFT JOIN associations a ON a.file_id = f.file_id LEFT JOIN resolve_candidates c ON c.file_id = f.file_id WHERE a.file_id IS NULL AND c.file_id IS NULL AND f.stage NOT IN ('buffer', 'missing') AND f.media_kind = 'movie') p ORDER BY p.file_id"
  say ""
  say "=== ambiguous, candidates the resolver scored and rejected ==="
  mapM_ (mapM_ say . lines) =<< column store "SELECT '  ' || rpad(p.file_id::text, 7) || CASE WHEN p.folder IS NULL OR p.folder = p.stem THEN p.name ELSE p.folder || '/' || p.name END || E'\\n' || string_agg('      ' || lpad(p.score::text, 3) || '  tmdb:' || rpad(p.tmdb_id::text, 8) || '  ' || p.title || ' (' || substr(p.release_date, 1, 4) || ')', E'\\n' ORDER BY p.score DESC, p.popularity DESC) FROM (SELECT f.file_id, f.original_name AS name, substring(f.original_path from '([^/]+)/[^/]+$') AS folder, COALESCE(substring(f.original_name from '^(.*)\\.[^.]*$'), f.original_name) AS stem, c.score, c.tmdb_id, c.title, c.release_date, c.popularity FROM resolve_candidates c JOIN files f USING (file_id) WHERE f.stage <> 'missing') p GROUP BY p.file_id, p.name, p.folder, p.stem ORDER BY p.file_id"
  say ""
  say "Pick one with:  filebort movie-assign FILE_ID TMDB_ID"

-- | uniDork: `unidork status`.
status :: (String -> IO ()) -> Store -> IO ()
status say store = forM_ sections $ \(title, counts) -> do
  say ("=== " <> title <> " ===")
  forM_ counts $ \(label, sql) -> column store ("SELECT COUNT(*)::text FROM " <> sql) >>= \c -> say ("  " <> label <> replicate (20 - length label) ' ' <> concat c)
  where
    sections =
      [ ("files", [ ("total:", "files"), ("staging (movie):", "files WHERE stage = 'staging' AND media_kind = 'movie'"), ("staging (episode):", "files WHERE stage = 'staging' AND media_kind = 'episode'"), ("buffer:", "files WHERE stage = 'buffer'"), ("library:", "files WHERE stage = 'library'"), ("missing:", "files WHERE stage = 'missing'") ])
      , ("movies", [ ("tmdb movies:", "movies"), ("associations:", "associations"), ("library_movies:", "library_movies"), ("pending review:", "(SELECT DISTINCT file_id FROM resolve_candidates) c"), ("editions:", "movie_editions"), ("versions:", "movie_versions") ])
      , ("tv", [ ("shows:", "shows"), ("episodes:", "episodes"), ("ep associations:", "episode_associations") ])
      , ("cache", [ ("probe_cache:", "probe_cache"), ("tmdb searches:", "tmdb_search_cache"), ("tmdb tv searches:", "tmdb_tv_search_cache"), ("season cache:", "tmdb_season_cache"), ("artwork_log:", "artwork_log") ])
      ]

-- | What `status` counts, in Prometheus's text format, for the node
-- exporter's textfile collector: every count as a series, the time
-- this was written, and when given, when the last run ended, how long
-- it took in seconds and whether it was a dry run.
--
-- After the counts, the titles last named, as
-- filebort_video_recent{kind,title}: its value is when the title was
-- last matched to a file, in seconds since 1970. kind="movie" is a
-- film and its year. kind="tv" is a season of a show and how many of
-- its episodes have files, so that a season that arrives whole is one
-- line and not ten. A file that is no longer where it was (stage
-- "missing") names nothing. The music half's Report.recentLines writes
-- the lines for both halves.
metrics :: Store -> Maybe (Integer, Integer, Bool) -> IO String
metrics store run = do
  now <- floor . utcTimeToPOSIXSeconds <$> getCurrentTime
  counted <- forM series $ \(name, label, sql) -> do
    c <- column store ("SELECT COUNT(*)::text FROM " <> sql)
    pure (name <> "{" <> label <> "} " <> concat c)
  let ran = case run of
        Nothing -> []
        Just (ended, seconds, dry) ->
          [ "filebort_video_last_run_timestamp_seconds " <> show ended
          , "filebort_video_last_run_seconds " <> show seconds
          , "filebort_video_last_run_dry " <> (if dry then "1" else "0")
          ]
  named <- forM lately $ \(kind, sql) -> do
    found <- query store [] (sql <> " LIMIT " <> B.pack (show recentKept))
    pure (recentLines ("filebort_video_recent{kind=\"" <> kind <> "\",") [ (title, at) | [ Just title, Just v ] <- found, Just (at, _) <- [ B.readInteger v ] ])
  let recent = map (T.unpack . decodeUtf8With lenientDecode) (concat named)
  pure (unlines (counted <> recent <> ran <> [ "filebort_video_written_timestamp_seconds " <> show (now :: Integer) ]))
  where
    lately =
      [ ("movie", "SELECT m.title || COALESCE(' (' || m.year::text || ')', ''), floor(extract(epoch FROM max(a.associated_at)))::bigint::text FROM associations a JOIN movies m ON m.tmdb_id = a.tmdb_id JOIN files f ON f.file_id = a.file_id WHERE f.stage <> 'missing' GROUP BY m.tmdb_id, m.title, m.year ORDER BY max(a.associated_at) DESC, m.tmdb_id")
      , ("tv", "SELECT w.name || ' S' || lpad(e.season::text, 2, '0') || ' (' || count(DISTINCT e.episode)::text || CASE WHEN count(DISTINCT e.episode) = 1 THEN ' episode)' ELSE ' episodes)' END, floor(extract(epoch FROM max(e.associated_at)))::bigint::text FROM episode_associations e JOIN shows w ON w.tmdb_show_id = e.tmdb_show_id JOIN files f ON f.file_id = e.file_id WHERE f.stage <> 'missing' GROUP BY w.tmdb_show_id, w.name, e.season ORDER BY max(e.associated_at) DESC, w.tmdb_show_id, e.season")
      ]
    files stage = ("filebort_video_files", "stage=\"" <> stage <> "\"")
    movies what = ("filebort_video_movies", "what=\"" <> what <> "\"")
    tv what = ("filebort_video_tv", "what=\"" <> what <> "\"")
    cache what = ("filebort_video_cache", "what=\"" <> what <> "\"")
    series =
      [ (n, l, sql)
      | ((n, l), sql) <-
          [ (files "staging_movie", "files WHERE stage = 'staging' AND media_kind = 'movie'")
          , (files "staging_episode", "files WHERE stage = 'staging' AND media_kind = 'episode'")
          , (files "buffer", "files WHERE stage = 'buffer'")
          , (files "library", "files WHERE stage = 'library'")
          , (files "missing", "files WHERE stage = 'missing'")
          , (movies "tmdb", "movies")
          , (movies "associations", "associations")
          , (movies "library", "library_movies")
          , (movies "pending_review", "(SELECT DISTINCT file_id FROM resolve_candidates) c")
          , (movies "editions", "movie_editions")
          , (movies "versions", "movie_versions")
          , (tv "shows", "shows")
          , (tv "episodes", "episodes")
          , (tv "associations", "episode_associations")
          , (cache "probe", "probe_cache")
          , (cache "tmdb_searches", "tmdb_search_cache")
          , (cache "tmdb_tv_searches", "tmdb_tv_search_cache")
          , (cache "seasons", "tmdb_season_cache")
          , (cache "artwork_log", "artwork_log")
          ]
      ]

-- | The same, written to a file whole: to a name beside it first and
-- renamed, so that a reader never sees half of it. A file that cannot
-- be written is said and is no reason to stop.
writeMetrics :: (String -> IO ()) -> FilePath -> Store -> Maybe (Integer, Integer, Bool) -> IO ()
writeMetrics say file store run = do
  text <- metrics store run
  written <- tryIO (writeFile (file <> ".tmp") text >> renameFile (file <> ".tmp") file)
  either (\why -> say ("[metrics] could not write " <> file <> ": " <> why)) pure written

-- | Where dumps go and how they are made.
data Backup = Backup
  { bDir :: !FilePath
  , bKeep, bAutoHours :: !Int
  , bPgDump, bPgRestore :: !FilePath
  , bTarget :: ![String]
  -- ^ pg_dump's arguments naming the server and the account
  , bDatabase :: !String
  }

marker :: Backup -> FilePath
marker b = bDir b <> "/.unidork-backup-root"

-- | Done once, by hand, with the backup volume mounted. The marker it
-- leaves is what every later dump looks for: a dump is never written
-- into a folder without it, so an unmounted NAS is not filled in with
-- a local folder of "backups".
backupInit :: (String -> IO ()) -> Backup -> IO ()
backupInit say b = do
  createDirectoryIfMissing True (bDir b)
  now <- getCurrentTime
  writeFile (marker b) (formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%SZ\n" now)
  say ("[backup] initialized backup root at " <> bDir b)

dumps :: Backup -> IO [FilePath]
dumps b = do
  -- only this database's own: a folder shared with another program's
  -- dumps (uniDork's, named dork-...) is neither counted nor pruned
  names <- filter (\name -> ".dump" `isSuffixOf` name && (bDatabase b <> "-") `isPrefixOf` name) <$> listed (bDir b)
  timed <- forM names (\name -> (,) name . either (const Nothing) Just <$> tryIO (getModificationTime (bDir b <> "/" <> name)))
  pure [ bDir b <> "/" <> name | (name, _) <- sortOn (Down . snd) timed ]

backupList :: (String -> IO ()) -> Backup -> IO ()
backupList say b = do
  ready <- doesFileExist (marker b)
  found <- if ready then dumps b else pure []
  if not ready then say ("(backup root not initialized: " <> marker b <> " is not there. With the volume mounted, run: filebort backup --init)") else if null found then say "(no backups yet)" else mapM_ say found

-- | A dump of the database, checked to be readable before it takes
-- its name, and the oldest dumps beyond the number kept removed. With
-- `auto`, nothing is done when the newest dump is younger than the
-- hours set. False when a dump was wanted and not made.
backupRun :: Bool -> (String -> IO ()) -> Backup -> IO Bool
backupRun auto say b = do
  ready <- doesFileExist (marker b)
  before <- if ready then dumps b else pure []
  now <- getCurrentTime
  age <- case before of
    newest : _ -> either (const Nothing) (\at -> Just (floor (diffUTCTime now at / 3600) :: Int)) <$> tryIO (getModificationTime newest)
    [] -> pure Nothing
  case () of
    _
      | not ready -> False <$ say ("[backup] REFUSING: " <> marker b <> " not found. If this is the first time, with the backup volume mounted, run: filebort backup --init. If the volume is not mounted, mount it; do not make the folder by hand.")
      | auto, Just h <- age, h < bAutoHours b -> True <$ say ("[backup] auto: newest backup is " <> show h <> "h old (< " <> show (bAutoHours b) <> "h), skipping")
      | otherwise -> do
          let dump = bDir b <> "/" <> bDatabase b <> "-" <> formatTime defaultTimeLocale "%Y%m%d-%H%M%S" now <> ".dump"
              partial = dump <> ".partial"
          say ("[backup] dumping " <> bDatabase b <> " -> " <> dump)
          made <- capture 3600 (bPgDump b) (bTarget b <> [ "-Fc", "--no-owner", "-f", partial, bDatabase b ]) ""
          checked <- either (pure . Left) (const (capture 600 (bPgRestore b) [ "--list", partial ] "")) made
          case checked of
            Left why -> False <$ say ("[backup] FAILED: " <> why <> ". Anything written is left at " <> partial)
            Right listing | B.null listing -> False <$ say ("[backup] FAILED: the dump did not verify, left at " <> partial)
            Right _ -> do
              renameFile partial dump
              say ("[backup] verified: " <> dump)
              after <- dumps b
              forM_ (drop (max 1 (bKeep b)) after) $ \old -> do
                say ("[backup] pruning " <> old)
                _ <- tryIO (removeFile old)
                pure ()
              unless (null after) (say "[backup] done")
              when (null after) (say "[backup] done, but the dump is not listed in its folder")
              pure True

-- | Every path the database holds moved from one root to another: for
-- a database carried from a machine that mounts the videos somewhere
-- else (uniDork on winsmuth has them under /home/bismuth/NAS/video,
-- blade under /srv/video). Without `apply` it only counts. Not in
-- uniDork, which never ran anywhere else.
repath :: Bool -> (String -> IO ()) -> Store -> FilePath -> FilePath -> IO ()
repath apply say store from to = atomically store $ do
  counts <- forM columns $ \(table, col) -> do
    rows <- query store [ s from ] ("SELECT COUNT(*) FROM " <> table <> ", _in WHERE " <> col <> " = c1 OR left(" <> col <> ", length(c1) + 1) = c1 || '/'")
    let found = case rows of (v : _) : _ -> int v; _ -> 0
    say ("  " <> B.unpack table <> "." <> B.unpack col <> replicate (36 - B.length table - B.length col) ' ' <> show found)
    when (apply && found > 0) (command store [ s from, s to ] ("UPDATE " <> table <> " SET " <> col <> " = c2 || substr(" <> col <> ", length(c1) + 1) FROM _in WHERE " <> col <> " = c1 OR left(" <> col <> ", length(c1) + 1) = c1 || '/'"))
    pure found
  say (if apply then "[repath] " <> show (sum counts) <> " path(s) moved from " <> from <> " to " <> to else "[repath] " <> show (sum counts) <> " path(s) begin with " <> from <> ". Nothing was changed; give --apply to move them to " <> to)
  where
    columns = [ ("files", "original_path"), ("files", "proposed_folder"), ("probe_cache", "original_path"), ("library_movies", "folder_path"), ("library_movies", "nfo_path"), ("library_movies", "video_file_path"), ("artwork_log", "path") ]

-- | Whether a path is inside a trash: the trash's own folder is named
-- `.trash`, the path is under it and goes nowhere else by a `..`.
-- `filebort trash --empty` deletes nothing this does not pass.
inTrash :: FilePath -> FilePath -> Bool
inTrash root path =
  "/.trash" `isSuffixOf` root
    && (root <> "/") `isPrefixOf` path
    && length path > length root + 1
    && not ("/../" `isInfixOf` (path <> "/"))
    && not ("/./" `isInfixOf` (path <> "/"))

-- | `filebort trash [--empty] [--older-than=DAYS]`: what the desk threw
-- away (filebort.allium, Trash). Listed, and with --empty deleted: the
-- one place filebort deletes a video. A row whose path is not inside
-- its trash is refused and said, and stays.
trash :: Bool -> Int -> (String -> IO ()) -> Store -> IO ()
trash empty olderThan say store = do
  statement store discardedDdl
  rows <- query store [ D.n olderThan ] "SELECT d.id, to_char(d.at, 'YYYY-MM-DD HH24:MI'), d.bytes, d.was, d.now_at, d.trash_root FROM desk_discarded d, _in WHERE d.now_at <> '' AND d.at <= now() - make_interval(days => c1::integer) ORDER BY d.id"
  let sizeSaid :: Integer -> String
      sizeSaid b
        | b >= 1073741824 = show (b * 10 `div` 1073741824 `div` 10) <> "." <> show (b * 10 `div` 1073741824 `mod` 10) <> " GB"
        | otherwise = show (b `div` 1048576) <> " MB"
      total = sum [ fromIntegral (int b) :: Integer | [ _, _, b, _, _, _ ] <- rows ]
  say ("[trash] " <> show (length rows) <> " thrown away" <> (if olderThan > 0 then " more than " <> show olderThan <> " day(s) ago" else "") <> ", " <> sizeSaid total <> " together")
  forM_ rows $ \case
    [ ident, at, bytes, was, now, rootOf ] -> do
      let path = T.unpack (txt now)
          trashRoot = T.unpack (txt rootOf)
          line = "  " <> T.unpack (txt at) <> "  " <> sizeSaid (fromIntegral (int bytes)) <> "  " <> T.unpack (txt was)
      if not empty
        then say line
        else
          if not (inTrash trashRoot path)
            then say ("  REFUSED, not inside a trash, so it is left: " <> path)
            else do
              gone <- tryIO (removePathForcibly path)
              still <- doesPathExist path
              case gone of
                Right () | not still -> do
                  -- The day's folder goes too once it holds nothing.
                  _ <- tryIO (removeDirectory (reverse (drop 1 (dropWhile (/= '/') (reverse path)))))
                  command store [ D.n (int ident) ] "DELETE FROM desk_discarded d USING _in WHERE d.id = c1::bigint"
                  say ("  deleted" <> drop 1 line)
                Right () -> say ("  NOT deleted, it is still there: " <> path)
                Left why -> say ("  NOT deleted: " <> path <> ": " <> why)
    _ -> pure ()
  unless empty (say "[trash] nothing was deleted. `filebort trash --empty` deletes these for good; with --older-than=DAYS only the older ones.")
