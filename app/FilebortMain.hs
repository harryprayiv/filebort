-- | filebort: uniDork's movie and TV pipeline, in Haskell.
--
-- It is run as uniDork's own binary is: a verb and its arguments, with
-- the settings in the environment. Each setting is FILEBORT_X, and
-- where FILEBORT_X is not set uniDork's own UNIDORK_X is read, so the
-- program runs as it is in uniDork's devshell (`lookupEnv`, below).
-- The verbs are uniDork's.
module Main (main) where

import Control.Exception (IOException, bracket, try)
import Control.Monad (forM_, unless, when)
import Data.ByteString.Char8 qualified as B
import Data.Char (isSpace)
import Data.List (isPrefixOf)
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Filebort.Art
import Filebort.Fetch (Net (..))
import Filebort.Keys
import Filebort.Library
import Filebort.Plan
import Filebort.Recheck (checkNames)
import Filebort.Runtimes (auditRuntimes)
import Filebort.Sort (Sorting (..), sortDownloads)
import Filebort.Stages
import Filebort.Database qualified as Store
import Filebort.SubAudit qualified as SubAudit
import Filebort.Subdl (fetchMissing, fixSubs)
import Filebort.Tmdb (Raw, apiFrom, live)
import Filebort.Upkeep
import Filebort.VideoDesk qualified as VideoDesk
import GHC.IO.Encoding (setFileSystemEncoding, setLocaleEncoding, utf8)
import Nixtune.Catalog.Api qualified as Api
import Nixtune.Catalog.Catalog qualified as Catalog
import Nixtune.Catalog.Desk qualified as Desk
import Nixtune.Catalog.Machine (describe, survey)
import Nixtune.Catalog.Settings (Command (..))
import Nixtune.Catalog.Settings qualified as Settings
import Nixtune.Catalog.Verify qualified as Verify
import Data.Time.Clock.POSIX (getPOSIXTime)
import System.Environment (getArgs)
import System.Environment qualified as Environment
import Data.IORef (newIORef, readIORef, writeIORef)
import System.Exit (exitFailure)
import System.IO (BufferMode (..), hPutStrLn, hSetBuffering, hSetEncoding, stderr, stdout)

-- | The formats in uniDork's nix/config.nix.
movieFormat, tvFormat :: Text
movieFormat = "{ny} [{gigabytes}.{vf}.{vc}.{bitdepth}b.{minutes}min] ~{crc32}/{ny} [{vc}_{bitdepth}b_{resolution}_{mbps}_{ac}-{channels}] ~{crc32}"
tvFormat = "{ny}/Season {s00}/{n} - S{s00}E{e00} - {t} [{vc}_{bitdepth}b_{resolution}_{mbps}_{ac}-{channels}] ~{crc32}"

usage :: String
usage =
  unlines
    [ "filebort music VERB [options]   the music library: run, status, shelved, suspects, check, names, tidy, api and the rest"
    , "    `filebort music` with no verb lists them all with their options"
    , ""
    , "filebort movies|tv|all  --list | --dry-run | --apply  [--from=ID] [--to=ID] [--only=ID,ID] [--skip=ID,ID]"
    , "    movies: probe resolve rename sweep subs move index versions nfo artwork artscan"
    , "    tv:     probe resolve rename sweep move artwork artscan"
    , "    --dry-run runs every stage, and those marked ! in --list touch no file"
    , ""
    , "filebort VERB [args]            one stage, by uniDork's verb:"
    , "    db-init                   make every table uniDork has, if it is not there"
    , "    movie-probe               intake to files(stage=staging)"
    , "    sort [--dry-run]          what has landed in FILEBORT_PATH_DOWNLOADS: movies and TV to their queues,"
    , "                              music to FILEBORT_PATH_MUSIC_QUEUE; `all` does this first"
    , "    movie-resolve             staging files to TMDB associations"
    , "    movie-identify            the same, said and not written"
    , "    movie-rename [--dry-run]  staging to buffer, by FILEBORT_FORMAT_MOVIE"
    , "    movie-assign FILE_ID TMDB_ID   say by hand which movie a file is"
    , "    tv-assign FILE_ID TMDB_SHOW_ID SEASON EPISODE[,EPISODE]"
    , "                                   say by hand which episode a file is (season 0 is the specials)"
    , "    movie-move [FOLDER] [--dry-run]   buffer to library"
    , "    movie-reconcile  tv-reconcile     probe the buffer again, after changing it by hand"
    , "    tv-probe  tv-resolve  tv-identify  tv-rename [--dry-run]  tv-move [FOLDER] [--dry-run]"
    , "    movie-subs [--dry-run]    fetch the subtitles buffer movies lack, from subdl"
    , "    again FILE_ID...          send files through the renamer again as what they already are: each goes back to its queue"
    , "                              with its match kept, and the next run names it by the formats in force, writes its NFO,"
    , "                              takes its subtitles along, fetches the ones it lacks and its pictures"
    , "    subs-audit [--show=N]     every movie and episode in the library, for each language wanted: is a subtitle"
    , "                              inside the video, beside it, beside it and wrong (too few lines, ends well before"
    , "                              or after the video, words of another language), or missing. Writes the table"
    , "                              subtitle_audit and no file"
    , "    subs-adopt [--dry-run]    rename each subtitle the audit found in its video's folder under another name"
    , "                              (base.und.srt, English.srt, Subs/2_English.srt) to base.LANG.ext beside the video"
    , "    subs-fetch [--dry-run] [--limit=N] [--replace-wrong]"
    , "                              ask subdl for what the audit calls missing, movies and episodes, N files a run (50);"
    , "                              each subtitle is read against the video before it is kept. --replace-wrong also"
    , "                              replaces the wrong ones, which are renamed with .wrong after their names"
    , "    movie-runtimes [--show=N] every library movie's length against TMDB's runtime: fits, a named cut, a part of a"
    , "                              movie in several files, short, long. Writes the table runtime_audit and nothing else"
    , "    movie-index [--force] [ROOTS_FILE]   library folders to files and library_movies"
    , "    movie-versions [--show=N] the copies of one movie sorted into editions (database only): parts of one movie are"
    , "                              one copy, lengths are as they play, and every stamp that changes is said and kept"
    , "    version-changes [--show=N] the latest stamps movie-versions changed: what each was and what it is"
    , "    movie-nfo [--dry-run]     stamp the version lines into each movie.nfo"
    , "    movie-artwork [--dry-run]  tv-artwork [--dry-run]   fetch artwork into library folders"
    , "    artwork-scan              artwork_log made to say what artwork is on disk"
    , "    sweep-stage               retire staging rows whose file is gone"
    , "    clean-stage               empty probe_cache, so the next probe reads every file again"
    , "    repath /OLD /NEW [--apply]   move every path in the database from one root to another"
    , "    check-names [--show=N]    work out again the name of every file already renamed, and set it"
    , "                              beside the name it was given; nothing is written"
    , "    keys                      is each key there, and does its service accept it; no key is printed"
    , "    pending                   the movie files resolve could not place, with what TMDB offered"
    , "    trash [--empty] [--older-than=DAYS]"
    , "                              what the desk threw away, and with --empty its deletion for good:"
    , "                              the one command here that deletes a video"
    , "    desk                      answer a page over HTTP, for ever: the library to look at, marks, a movie assigned"
    , "                              by hand, a file taken out. FILEBORT_DESK_LISTEN (127.0.0.1:8613) is where;"
    , "                              FILEBORT_PATH_QUARANTINE is where a file taken out is held, on the library's file system;"
    , "                              FILEBORT_FFMPEG (ffmpeg) makes the stills of a file"
    , "    status                    counts of files by stage, movies, shows, caches, and the backups"
    , "    metrics [--write]         the same counts in Prometheus's text format; --write puts them in FILEBORT_STATUS_FILE,"
    , "                              which every run of movies, tv or all also does when it ends"
    , "    backup [--init|--list|--auto]   dump the database into FILEBORT_BACKUP_DIR (pg_dump -Fc)"
    , "    sweep-missing             delete the retired rows"
    , ""
    , "filebort plan movies|tv --intake DIR --buffer DIR --tmdb-token-file PATH [--format TEXT] [--state DIR]"
    , "    what rename would do, with no database"
    , ""
    , "Settings are read from the environment, under uniDork's names:"
    , "    FILEBORT_DB_HOST FILEBORT_DB_PORT FILEBORT_DB_USER FILEBORT_DB_NAME"
    , "    FILEBORT_PATH_INTAKE FILEBORT_PATH_BUFFER FILEBORT_PATH_LIBRARY"
    , "    FILEBORT_PATH_TV_INTAKE FILEBORT_PATH_TV_BUFFER FILEBORT_PATH_TV_LIBRARY"
    , "    FILEBORT_PATH_DOWNLOADS FILEBORT_PATH_MUSIC_QUEUE FILEBORT_TUNE_SORT_SETTLE FILEBORT_TUNE_SORT_MIN_VIDEO_MB"
    , "        where every download lands, the music half's queue, the seconds a download must have been still (120),"
    , "        and the megabytes of video under which a download is not taken for a movie or TV (50);"
    , "        with the first not set nothing is sorted; FILEBORT_SORT_DRY_RUN=1 has `all --apply` only say what sorting would do"
    , "    FILEBORT_FORMAT_MOVIE FILEBORT_FORMAT_TV    (uniDork's own when not set)"
    , "    FILEBORT_TOKEN_TMDB                        a file holding TMDB's v4 read access token"
    , "    FILEBORT_TOKEN_SUB FILEBORT_TOKEN_FANART    files holding the subdl and fanart.tv keys (both optional)"
    , "    FILEBORT_TUNE_SUB_LANGS FILEBORT_TUNE_SUB_DELAY_MS FILEBORT_ART_MOVIES FILEBORT_ART_TV"
    , "    FILEBORT_ART_THROTTLE_TMDB_MS FILEBORT_ART_THROTTLE_FANART_MS FILEBORT_PATH_CONFIG"
    , "    FILEBORT_BACKUP_DIR FILEBORT_BACKUP_KEEP FILEBORT_BACKUP_AUTO_HOURS FILEBORT_AUTO_BACKUP"
    , "        with FILEBORT_BACKUP_DIR set, --apply dumps the database first unless a dump is younger than the hours set"
    , "    FILEBORT_TUNE_SUB_LANGS                    subtitle languages, with commas; en when not set"
    , "    each of these is read as UNIDORK_... when FILEBORT_... is not set, so the program runs in uniDork's devshell as it is"
    , "    FILEBORT_PSQL FILEBORT_FFPROBE FILEBORT_CURL FILEBORT_RSYNC FILEBORT_PG_DUMP FILEBORT_PG_RESTORE   where those programs are, when not on the PATH"
    ]

failed :: String -> IO a
failed why = hPutStrLn stderr ("filebort: " <> why) >> exitFailure

-- | A setting. FILEBORT_X, or uniDork's UNIDORK_X when that is not
-- set. The names after the prefix are uniDork's. FILEBORT_PSQL and
-- the other five that say where a program is have no uniDork name.
lookupEnv :: String -> IO (Maybe String)
lookupEnv name = do
  own <- Environment.lookupEnv name
  case (own, drop (length ("FILEBORT_" :: String)) name) of
    (Nothing, rest) | take 9 name == "FILEBORT_" -> Environment.lookupEnv ("UNIDORK_" <> rest)
    _ -> pure own

env :: String -> IO String
env name = lookupEnv name >>= maybe (failed (name <> " is not set")) pure

envOr :: String -> String -> IO String
envOr name fallback = fromMaybe fallback <$> lookupEnv name

strip :: String -> String
strip = reverse . dropWhile (== '/') . reverse

config :: IO Config
config =
  Config
    <$> (strip <$> env "FILEBORT_PATH_INTAKE")
    <*> (strip <$> env "FILEBORT_PATH_BUFFER")
    <*> (strip <$> env "FILEBORT_PATH_LIBRARY")
    <*> (strip <$> env "FILEBORT_PATH_TV_INTAKE")
    <*> (strip <$> env "FILEBORT_PATH_TV_BUFFER")
    <*> (strip <$> env "FILEBORT_PATH_TV_LIBRARY")
    <*> (T.pack <$> envOr "FILEBORT_FORMAT_MOVIE" (T.unpack movieFormat))
    <*> (T.pack <$> envOr "FILEBORT_FORMAT_TV" (T.unpack tvFormat))
    <*> (filter (not . T.null) . map T.strip . T.splitOn "," . T.pack <$> envOr "FILEBORT_TUNE_SUB_LANGS" "en")
    <*> envOr "FILEBORT_FFPROBE" "ffprobe"
    <*> envOr "FILEBORT_RSYNC" "rsync"
    <*> pure putStrLn

-- | Where downloads land and how they are sorted, or nothing when
-- FILEBORT_PATH_DOWNLOADS is not set: there is then no sorting.
sorting :: IO (Maybe Sorting)
sorting = do
  landing <- lookupEnv "FILEBORT_PATH_DOWNLOADS"
  case landing of
    Nothing -> pure Nothing
    Just l -> do
      c <- config
      queue <- lookupEnv "FILEBORT_PATH_MUSIC_QUEUE"
      settle <- envOr "FILEBORT_TUNE_SORT_SETTLE" "120"
      seconds <- if not (null settle) && all (`elem` [ '0' .. '9' ]) settle && length settle < 8 then pure (read settle :: Int) else failed "FILEBORT_TUNE_SORT_SETTLE is not a number of seconds"
      least <- envOr "FILEBORT_TUNE_SORT_MIN_VIDEO_MB" "50"
      megabytes <- if not (null least) && all (`elem` [ '0' .. '9' ]) least && length least < 8 then pure (read least :: Integer) else failed "FILEBORT_TUNE_SORT_MIN_VIDEO_MB is not a number of megabytes"
      pure (Just (Sorting (strip l) (cIntake c) (cTvIntake c) (strip <$> queue) seconds (megabytes * 1000000) (cRsync c) putStrLn))

-- | The database, with its tables checked for.
withStore :: Bool -> (Store.Store -> IO a) -> IO a
withStore needSchema act = do
  host <- envOr "FILEBORT_DB_HOST" "localhost"
  port <- envOr "FILEBORT_DB_PORT" "5434"
  user <- envOr "FILEBORT_DB_USER" "postgres"
  name <- envOr "FILEBORT_DB_NAME" "filebort"
  psql <- envOr "FILEBORT_PSQL" "psql"
  let target = (if "/" `isPrefixOf` host then "host=" <> host else "host=" <> host) <> " port=" <> port <> " user=" <> user <> " dbname=" <> name
  bracket (Store.open psql target) Store.close $ \store -> do
    when needSchema $ do
      ready <- Store.hasSchema store
      unless ready (failed ("the database " <> name <> " has no uniDork tables. Restore a uniDork backup into it, or run: filebort db-init"))
    act store

tmdb :: IO Raw
tmdb = do
  file <- env "FILEBORT_TOKEN_TMDB"
  token <- B.filter (not . isSpace) <$> B.readFile file
  when (B.null token) (failed ("the TMDB token file, " <> file <> ", is empty"))
  curl <- envOr "FILEBORT_CURL" "curl"
  live curl token

-- | Where dumps of the database go, when FILEBORT_BACKUP_DIR says.
backup :: IO (Maybe Backup)
backup = do
  dir <- lookupEnv "FILEBORT_BACKUP_DIR"
  host <- envOr "FILEBORT_DB_HOST" "localhost"
  port <- envOr "FILEBORT_DB_PORT" "5434"
  user <- envOr "FILEBORT_DB_USER" "postgres"
  name <- envOr "FILEBORT_DB_NAME" "filebort"
  let number var fallback = maybe fallback (\v -> if not (null v) && all (`elem` ['0' .. '9']) v && length v < 6 then read v else fallback) <$> lookupEnv var
  keep <- number "FILEBORT_BACKUP_KEEP" 10
  hours <- number "FILEBORT_BACKUP_AUTO_HOURS" 2
  dump <- envOr "FILEBORT_PG_DUMP" "pg_dump"
  restore <- envOr "FILEBORT_PG_RESTORE" "pg_restore"
  pure ((\d -> Backup (strip d) keep hours dump restore [ "-h", host, "-p", port, "-U", user ] name) <$> dir)

-- | A key kept in a file. Nothing when the setting, the file or the
-- key is not there.
keyFile :: String -> Maybe FilePath -> IO (Maybe Text)
keyFile name fallback = do
  path <- maybe fallback Just <$> lookupEnv name
  case path of
    Nothing -> pure Nothing
    Just file -> do
      read' <- try (B.readFile file) :: IO (Either IOException B.ByteString)
      pure (case read' of
        Right bytes | key <- T.strip (T.pack (B.unpack bytes)), not (T.null key) -> Just key
        _ -> Nothing)

-- | What is where a key's file should be.
keyFound :: String -> Maybe FilePath -> IO Found
keyFound name fallback = do
  path <- maybe fallback Just <$> lookupEnv name
  case path of
    Nothing -> pure NotSet
    Just file -> do
      read' <- try (B.readFile file) :: IO (Either IOException B.ByteString)
      pure $ case read' of
        Left why -> NoFile file (show why)
        Right bytes -> let key = T.strip (T.pack (B.unpack bytes)) in if T.null key then Empty file else Key file key

-- | `filebort keys`: each key looked at and tried against its service.
-- Fails when TMDB's, the one key nothing works without, is not accepted.
keys :: IO ()
keys = do
  n <- net
  home <- envOr "HOME" "/var/empty"
  let one label name fallback needed note try' = do
        found <- keyFound name fallback
        putStrLn (label <> "  (" <> name <> ")")
        case found of
          NotSet -> False <$ putStrLn ("  not set" <> without)
          NoFile file why -> False <$ putStrLn ("  " <> file <> ": cannot be read (" <> why <> ")" <> without)
          Empty file -> False <$ putStrLn ("  " <> file <> ": the file is empty" <> without)
          Key file key -> do
            putStrLn ("  " <> file <> ": " <> show (T.length key) <> " characters")
            mapM_ (putStrLn . ("  NOTE: " <>)) (note key)
            answer <- try' n key
            case answer of
              Accepted -> True <$ putStrLn "  accepted by the service"
              Refused why -> False <$ putStrLn ("  REFUSED by the service: " <> why)
        where
          without = if needed then ". Nothing can be matched without it." else ". " <> label <> " is optional."
  tmdbOk <- one "TMDB" "FILEBORT_TOKEN_TMDB" Nothing True (maybe [] pure . tmdbShape) tryTmdb
  _ <- one "subdl" "FILEBORT_TOKEN_SUB" Nothing False (const []) trySubdl
  _ <- one "fanart.tv" "FILEBORT_TOKEN_FANART" (Just (home <> "/.config/uniDork/fanart-token")) False (const []) tryFanart
  unless tmdbOk exitFailure

net :: IO Net
net = do
  home <- envOr "HOME" "/var/empty"
  let number name fallback = maybe fallback (\v -> if not (null v) && all (`elem` ['0' .. '9']) v && length v < 8 then read v else fallback) <$> lookupEnv name
      kinds name fallback = parseKinds . T.pack <$> envOr name fallback
  Net
    <$> envOr "FILEBORT_CURL" "curl"
    <*> keyFile "FILEBORT_TOKEN_TMDB" Nothing
    <*> keyFile "FILEBORT_TOKEN_SUB" Nothing
    <*> keyFile "FILEBORT_TOKEN_FANART" (Just (home <> "/.config/uniDork/fanart-token"))
    <*> number "FILEBORT_TUNE_SUB_DELAY_MS" 2000
    <*> number "FILEBORT_ART_THROTTLE_TMDB_MS" 250
    <*> number "FILEBORT_ART_THROTTLE_FANART_MS" 500
    <*> kinds "FILEBORT_ART_MOVIES" "poster"
    <*> kinds "FILEBORT_ART_TV" "banner"

-- | The library's roots: the lines of the file given, or of the one
-- FILEBORT_PATH_CONFIG names, or the movie library alone.
--
-- uniDork's UNIDORK_PATH_CONFIG is read only when the library itself
-- was named uniDork's way, by UNIDORK_PATH_LIBRARY. uniDork's devshell
-- sets that file to the real library; a run given another library as
-- FILEBORT_PATH_LIBRARY is not led back to the real one by it.
roots :: Config -> Maybe FilePath -> IO [FilePath]
roots c given = do
  own <- Environment.lookupEnv "FILEBORT_PATH_CONFIG"
  libraryOwn <- Environment.lookupEnv "FILEBORT_PATH_LIBRARY"
  theirs <- if libraryOwn == Nothing then Environment.lookupEnv "UNIDORK_PATH_CONFIG" else pure Nothing
  let named = case own of Just f -> Just f; Nothing -> theirs
  file <- maybe (pure named) (pure . Just) given
  case file of
    Nothing -> pure [ cLibrary c ]
    Just f -> map (strip . T.unpack) . filter (not . T.null) . map T.strip . T.lines . T.pack . B.unpack <$> B.readFile f

-- | One of uniDork's verbs.
verb :: String -> [String] -> IO ()
verb name rest = case name of
  "db-init" -> withStore False Store.initSchema >> putStrLn "[db-init] every uniDork table is there"
  "metrics" -> do
    file <- lookupEnv "FILEBORT_STATUS_FILE"
    case (file, "--write" `elem` rest) of
      (Just f, True) -> withStore True (\st -> writeMetrics putStrLn f st Nothing)
      (Nothing, True) -> failed "FILEBORT_STATUS_FILE is not set, so there is nowhere to write to"
      _ -> withStore True (\st -> metrics st Nothing) >>= putStr
  "sort" -> sorting >>= maybe (failed "FILEBORT_PATH_DOWNLOADS is not set, so there is nothing to sort") (sortDownloads dry)
  "movie-probe" -> staged probeMovies
  "movie-resolve" -> staged (\c s -> tmdb >>= resolveMovies False c s)
  "movie-identify" -> staged (\c s -> tmdb >>= resolveMovies True c s)
  "repath" -> case filter (not . ("--" `isPrefixOf`)) rest of
    [ from, to ] | "/" `isPrefixOf` from, "/" `isPrefixOf` to -> withStore True (\st -> repath ("--apply" `elem` rest) putStrLn st (strip from) (strip to))
    _ -> failed "usage: filebort repath /OLD/ROOT /NEW/ROOT [--apply]"
  "clean-stage" -> putStrLn "[clean-stage] truncating probe_cache" >> withStore True (`Store.statement` "TRUNCATE probe_cache") >> putStrLn "[clean-stage] done (files and associations left intact)"
  "check-names" -> staged (\c st -> checkNames c st (fromMaybe 20 (listToMaybe [ k | f <- rest, Just v <- [ dropPrefix "--show=" f ], Just k <- [ readNat v ] ])))
  "keys" -> keys
  "pending" -> withStore True (pending putStrLn)
  -- What the desk threw away, and with --empty its deletion: the one
  -- command here that deletes a video.
  "trash" -> withStore True (trash ("--empty" `elem` rest) (fromMaybe 0 (listToMaybe [ k | f <- rest, Just v <- [ dropPrefix "--older-than=" f ], Just k <- [ readNat v ] ])) putStrLn)
  -- The desk: a door for a page to look at the library, mark what is
  -- wrong in it, assign a movie by hand and take a file out
  -- (Filebort.VideoDesk). It runs until it is stopped.
  "desk" -> do
    c <- config
    at <- envOr "FILEBORT_DESK_LISTEN" "127.0.0.1:8613"
    quarantine <- fmap strip <$> lookupEnv "FILEBORT_PATH_QUARANTINE"
    key <- lookupEnv "FILEBORT_TOKEN_TMDB"
    host <- envOr "FILEBORT_DB_HOST" "localhost"
    port <- envOr "FILEBORT_DB_PORT" "5434"
    user <- envOr "FILEBORT_DB_USER" "postgres"
    dbName <- envOr "FILEBORT_DB_NAME" "filebort"
    psql <- envOr "FILEBORT_PSQL" "psql"
    ffmpeg <- envOr "FILEBORT_FFMPEG" "ffmpeg"
    let target = "host=" <> host <> " port=" <> port <> " user=" <> user <> " dbname=" <> dbName
        (h, p) = case break (== ':') (reverse at) of
          (trop, _ : tsoh) | [ (n, "") ] <- reads (reverse trop) -> (reverse tsoh, n)
          _ -> ("127.0.0.1", 8613)
    VideoDesk.desk
      VideoDesk.VideoDesk
        { VideoDesk.vListen = (h, p)
        , VideoDesk.vOpen = Store.dbOf <$> Store.open psql target
        , VideoDesk.vMovies = cLibrary c
        , VideoDesk.vTv = cTvLibrary c
        , VideoDesk.vBuffer = cBuffer c
        , VideoDesk.vQuarantine = quarantine
        , VideoDesk.vTmdb =
            ( \_ ->
                VideoDesk.Asking $ \work -> do
                  out <- newIORef Nothing
                  staged (\cfg st -> tmdb >>= \raw -> work cfg st raw >>= writeIORef out . Just)
                  readIORef out >>= maybe (ioError (userError "the renamer's store gave no answer")) pure
            )
              <$> key
        , VideoDesk.vFfmpeg = ffmpeg
        , VideoDesk.vNet = net
        , VideoDesk.vSubLangs = cSubLangs c
        }
  "status" -> withStore True (status putStrLn) >> putStrLn "=== backups ===" >> backup >>= maybe (putStrLn "  (FILEBORT_BACKUP_DIR is not set)") (backupList (putStrLn . ("  " <>)))
  "backup" -> backup >>= \case
    Nothing -> failed "FILEBORT_BACKUP_DIR is not set"
    Just b
      | "--init" `elem` rest -> backupInit putStrLn b
      | "--list" `elem` rest -> backupList putStrLn b
      | otherwise -> backupRun ("--auto" `elem` rest) putStrLn b >>= \ok -> unless ok exitFailure
  "db-migrate" -> verb "db-init" rest
  "db-tv-init" -> verb "db-init" rest
  "movie-rename" -> staged (\c s -> net >>= \n -> renameMovies dry c s (fetchMissing n (cSay c)))
  "movie-subs" -> staged (\c s -> net >>= \n -> fixSubs dry c n s)
  "subs-audit" -> staged (\c s -> SubAudit.audit c s (flagged "--show=" 20))
  "again" -> case mapM readNat (filter ((/= "-") . take 1) rest) of
    Just files@(_ : _) -> staged $ \c s -> do
      raw <- tmdb
      forM_ files $ \f -> again c s raw f >>= either (\why -> putStrLn ("[again] " <> show f <> ": " <> why)) (\() -> putStrLn ("[again] " <> show f <> ": sent back to its queue; the next run names it"))
    _ -> failed "usage: filebort again FILE_ID..., each a number"
  "subs-adopt" -> staged (SubAudit.adopt dry)
  "subs-fetch" -> staged (\c s -> net >>= \n -> SubAudit.fetch dry ("--replace-wrong" `elem` rest) c n s (flagged "--limit=" 50))
  "movie-runtimes" -> staged (\c s -> auditRuntimes c s (flagged "--show=" 30))
  "movie-index" -> staged (\c s -> roots c folder >>= indexLibrary ("--force" `elem` rest) c s)
  "movie-versions" -> staged (buildVersions (flagged "--show=" 30))
  "version-changes" -> staged (versionChanges (flagged "--show=" 40))
  "movie-nfo" -> staged (stampNfos dry)
  "movie-artwork" -> staged (\c s -> net >>= \n -> movieArtwork dry c n s)
  "tv-artwork" -> staged (\c s -> net >>= \n -> tvArtwork dry c n s)
  "artwork-scan" -> staged scanArtwork
  "movie-move" -> staged (\c s -> moveMovies dry c s folder)
  "movie-reconcile" -> staged reconcileMovies
  "movie-assign" -> case mapM readNat (filter (not . ("--" `isPrefixOf`)) rest) of
    Just [ file, movie ] -> staged (\c s -> tmdb >>= \raw -> assignMovie c s raw file movie)
    _ -> failed "usage: filebort movie-assign FILE_ID TMDB_ID, both numbers"
  -- Say by hand which episode a file is: what an NFO beside the file
  -- was written to do. EPISODES is one number, or several with commas
  -- for a file that holds more than one.
  "tv-assign" -> case filter (not . ("--" `isPrefixOf`)) rest of
    [ file, ident, season, eps ]
      | Just [ f, i ] <- mapM readNat [ file, ident ]
      , Just se <- readNat season
      , Just es <- mapM readNat (words (map (\c -> if c == ',' then ' ' else c) eps))
      , not (null es) ->
          staged (\c s -> tmdb >>= \raw -> assignEpisode c s raw f i se es >>= either (const exitFailure) pure)
    _ -> failed "usage: filebort tv-assign FILE_ID TMDB_SHOW_ID SEASON EPISODE[,EPISODE], all numbers"
  "tv-reconcile" -> staged reconcileEpisodes
  "tv-probe" -> staged probeEpisodes
  "tv-resolve" -> staged (\c s -> tmdb >>= resolveEpisodes False c s)
  "tv-identify" -> staged (\c s -> tmdb >>= resolveEpisodes True c s)
  "tv-rename" -> staged (renameEpisodes dry)
  "tv-move" -> staged (\c s -> moveShows dry c s folder)
  "sweep-stage" -> staged sweepStale
  "sweep-missing" -> withStore True Store.sweepMissing >> putStrLn "[sweep-missing] cleared stage='missing' rows"
  other -> failed ("unknown verb '" <> other <> "'. Run filebort with no arguments for the list")
  where
    dry = "--dry-run" `elem` rest
    folder = listToMaybe (filter (not . ("--" `isPrefixOf`)) rest)
    staged act = config >>= \c -> withStore True (act c)
    dropPrefix pre f = if pre `isPrefixOf` f then Just (drop (length pre) f) else Nothing
    flagged pre fallback = fromMaybe fallback (listToMaybe [ k | f <- rest, Just v <- [ dropPrefix pre f ], Just k <- [ readNat v ] ])
    readNat t = if not (null t) && all (`elem` ['0' .. '9']) t && length t < 10 then Just (read t :: Int) else Nothing

-- | The stages of a pipeline, in uniDork's order: its id, whether it
-- writes files, and the verb.
stages :: String -> [(String, Bool, String)]
stages kind
  | kind == "movies" =
      [ ("probe", False, "movie-probe"), ("resolve", False, "movie-resolve"), ("rename", True, "movie-rename"), ("sweep", True, "sweep-stage"), ("subs", True, "movie-subs"), ("move", True, "movie-move")
      , ("index", False, "movie-index"), ("versions", False, "movie-versions"), ("nfo", True, "movie-nfo"), ("artwork", True, "movie-artwork"), ("artscan", False, "artwork-scan")
      ]
  | otherwise = [ ("probe", False, "tv-probe"), ("resolve", False, "tv-resolve"), ("rename", True, "tv-rename"), ("sweep", True, "sweep-stage"), ("move", True, "tv-move"), ("artwork", True, "tv-artwork"), ("artscan", False, "artwork-scan") ]

pipeline :: [String] -> [String] -> IO ()
pipeline kinds flags = do
  let value name = listToMaybe [ drop (length name + 1) f | f <- flags, (name <> "=") `isPrefixOf` f ]
      listOf name = maybe [] (map T.unpack . T.splitOn "," . T.pack) (value name)
      chosen kind =
        let all' = stages kind
            ids = map (\(i, _, _) -> i) all'
            from = maybe all' (\f -> dropWhile (\(i, _, _) -> i /= f) all') (value "--from")
            upTo = maybe from (\f -> reverse (dropWhile (\(i, _, _) -> i /= f) (reverse from))) (value "--to")
            only = case listOf "--only" of
              [] -> upTo
              wanted -> filter (\(i, _, _) -> i `elem` wanted) upTo
         in (ids, filter (\(i, _, _) -> i `notElem` listOf "--skip") only)
      unknown = [ f | f <- flags, f `notElem` [ "--list", "--dry-run", "--apply" ], not (any (\p -> (p <> "=") `isPrefixOf` f) [ "--from", "--to", "--only", "--skip" ]) ]
      named = concat [ listOf "--only", listOf "--skip", maybe [] pure (value "--from"), maybe [] pure (value "--to") ]
  unless (null unknown) (failed ("not understood: " <> unwords unknown))
  forM_ named $ \i -> unless (i `elem` map (\(x, _, _) -> x) (stages "movies")) (failed ("no such stage: " <> i))
  let run = "--apply" `elem` flags || "--dry-run" `elem` flags
  forM_ kinds $ \kind -> do
    let (_, plan) = chosen kind
    putStrLn (kind <> ":")
    forM_ plan $ \(ident, writes, v) -> putStrLn ("  " <> (if writes then "! " else "  ") <> ident <> replicate (9 - length ident) ' ' <> v)
  if not run
    then unless ("--list" `elem` flags) (failed "nothing was run. Give --dry-run or --apply (or --list to only see the stages)")
    else do
      -- uniDork's orchestrator: --apply "takes a throttled auto-backup
      -- first", and goes on with a warning when the backup fails
      when ("--apply" `elem` flags) $ do
        auto <- envOr "FILEBORT_AUTO_BACKUP" "1"
        b <- backup
        case b of
          Just b' | auto == "1" -> backupRun True putStrLn b' >>= \ok -> unless ok (putStrLn "[filebort] WARNING: the backup before this run failed (backup root not mounted?). Going on. Run 'filebort backup --init' with the volume mounted.")
          _ -> pure ()
      let passed = [ "--dry-run" | "--apply" `notElem` flags ]
      began <- getPOSIXTime
      -- With a folder downloads land in, a whole run sorts it first, so
      -- that what it sends to the two queues is taken by this same run.
      when (kinds == [ "movies", "tv" ]) $ do
        s <- sorting
        -- FILEBORT_SORT_DRY_RUN=1 holds the sorting to saying what it
        -- would do while the rest of the run works for real.
        held <- envOr "FILEBORT_SORT_DRY_RUN" "0"
        forM_ s $ \how -> putStrLn "==> sort" >> sortDownloads ("--apply" `notElem` flags || held == "1") how
      -- the artwork inventory covers movies and shows alike, so it is
      -- run once, after every kind (uniDork's orchestrator: a global stage)
      forM_ kinds $ \kind -> forM_ (snd (chosen kind)) $ \(ident, _, v) -> unless (ident == "artscan") $ do
        putStrLn ("==> " <> kind <> " " <> ident)
        verb v passed
      when (any (any (\(i, _, _) -> i == "artscan") . snd . chosen) kinds) $ do
        putStrLn "==> artscan"
        verb "artwork-scan" passed
      -- The counts, and when this run ended and how long it took, for
      -- whoever watches from outside (FILEBORT_STATUS_FILE).
      statusFile <- lookupEnv "FILEBORT_STATUS_FILE"
      forM_ statusFile $ \f -> do
        ended <- getPOSIXTime
        withStore True (\st -> writeMetrics putStrLn f st (Just (floor ended, floor (ended - began), "--apply" `notElem` flags)))

flagsOf :: [String] -> Either String [(String, String)]
flagsOf [] = Right []
flagsOf (name@('-' : '-' : _) : value : rest) = ((name, value) :) <$> flagsOf rest
flagsOf (other : _) = Left ("not understood: " <> other)

plan' :: String -> [String] -> IO ()
plan' kind rest = case flagsOf rest of
  Left why -> failed why
  Right given -> do
    let need name = maybe (Left ("missing " <> name)) Right (lookup name given)
        known = [ "--intake", "--buffer", "--tmdb-token-file", "--format", "--state", "--ffprobe", "--curl" ]
    case (filter (`notElem` known) (map fst given), need "--intake", need "--buffer", need "--tmdb-token-file") of
      (unknown : _, _, _, _) -> failed ("not understood: " <> unknown)
      ([], Right intake, Right buffer, Right tokenFile) -> do
        token <- B.filter (not . isSpace) <$> B.readFile tokenFile
        when (B.null token) (failed "the TMDB token file is empty")
        api <- apiFrom <$> live (fromMaybe "curl" (lookup "--curl" given)) token
        let options = Options (fromMaybe "ffprobe" (lookup "--ffprobe" given)) (lookup "--state" given) putStrLn
            format fallback = maybe fallback T.pack (lookup "--format" given)
        done <- if kind == "movies" then planMovies options api (format movieFormat) (strip intake) (strip buffer) else planEpisodes options api (format tvFormat) (strip intake) (strip buffer)
        either failed (const (pure ())) done
      (_, i, b, tk) -> failed (unwords [ why | Left why <- [ i, b, tk ] ])

-- | `filebort music ...`: the music side. It is nixtune's catalog,
-- whole: the library kept as a database, new music named from its
-- sound and put away, every file checked against its tags, and the
-- answers a player's page asks for. The verbs and their flags are the
-- catalog's (Nixtune.Catalog.Settings says them all).
music :: [String] -> IO ()
music args = do
  -- File names are UTF-8 whatever the unit's locale says. Without this
  -- a name outside ASCII could not be passed to ffprobe from a service
  -- started with LANG unset.
  setFileSystemEncoding utf8
  setLocaleEncoding utf8
  case Settings.parse args of
    Left problem -> hPutStrLn stderr problem >> exitFailure
    Right (Run s) -> Catalog.serve s
    Right (Plan rs) -> survey rs >>= mapM_ putStrLn . describe
    Right (Status s) -> Catalog.status s
    Right (Want s w) -> Catalog.want s w
    Right (Api s) -> Api.answer s
    Right (Sound s file) -> Catalog.hear s file
    Right (Check s file) -> Verify.check s file
    Right (AlbumOf s file) -> Verify.albumOf s file
    Right (Suspects s) -> Verify.suspects s
    Right (Albums s word) -> Verify.albumsLike s word
    Right (Copies s word) -> Verify.copiesLike s word
    Right (Keys s word) -> Verify.keysLike s word
    Right (Shelved s) -> Catalog.shelved s
    Right (Names s) -> Catalog.names s
    Right (Tidy s) -> Catalog.tidy s
    Right (Untidy s) -> Catalog.untidy s
    Right (Relist s) -> Catalog.relist s
    Right (Desk s) -> Desk.desk s
    Right (Marked s) -> Desk.marks s

main :: IO ()
main = do
  -- File names and what is printed are UTF-8 whatever the locale is,
  -- for every verb. A unit started with no LANG otherwise cannot print
  -- or pass on a name outside ASCII, and stops at the first one.
  setFileSystemEncoding utf8
  setLocaleEncoding utf8
  hSetEncoding stdout utf8
  hSetEncoding stderr utf8
  hSetBuffering stdout LineBuffering
  args <- getArgs
  case args of
    [] -> putStr usage
    [ h ] | h `elem` [ "help", "--help", "-h" ] -> putStr usage
    "plan" : kind : rest | kind `elem` [ "movies", "tv" ] -> plan' kind rest
    "music" : rest -> music rest
    "movies" : flags -> pipeline [ "movies" ] flags
    "tv" : flags -> pipeline [ "tv" ] flags
    "all" : flags -> pipeline [ "movies", "tv" ] flags
    name : rest -> verb name rest
