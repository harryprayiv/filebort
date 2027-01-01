-- | uniDork's stages that get a download into the library: probe,
-- resolve, rename, sweep and move, for movies and for TV.
--
-- Each is the stage of the same name in uniDork, working on the same
-- rows of the same database and printing the same lines:
--
--   probe    Stage.runProbeAt, Tv.Stage.runProbeAtTv
--   resolve  Resolve.runWith, Tv.Resolve.runWith
--   rename   Rename.runNew and executeOne, Tv.Rename.applyTv and
--            executeEpisode
--   sweep    Rename.sweepStaleStaging, sweepMissing
--   move     Move.run and moveFolder, Tv.Move.run and moveShow
--
-- WHAT WRITES WHERE. probe and resolve write only to the database.
-- rename moves a video out of the intake into a new folder of the
-- buffer, writes its NFO there and takes the subtitles that came with
-- it. move takes a folder of the buffer into the library, and for a
-- show that the library already has, merges into it; a video already
-- there is never written over. With `dry` set, rename and move say
-- what they would do and touch no file.
--
-- A file is moved with rename(2) when it stays on one file system.
-- Across two, uniDork ran rsync and so does this: `cRsync`.
--
-- MEMORY. A stage reads its rows a chunk at a time (50 or 100, as in
-- uniDork) and one video is in hand at once.
module Filebort.Stages
  ( Config (..)
  , probeMovies
  , probeEpisodes
  , reconcileMovies
  , reconcileEpisodes
  , assignMovie
  , assignEpisode
  , assignShow
  , sayMovie
  , Match (..)
  , matchOf
  , again
  , requeued
  , sidecars
  , placeable
  , resolveMovies
  , resolveEpisodes
  , renameMovies
  , renameEpisodes
  , sweepStale
  , moveMovies
  , moveShows
  , statOf
  , effectiveMtime
  , transfer
  , acrossMounts
  ) where

import Control.Monad (forM, forM_, unless, void, when)
import Data.ByteString qualified as BS
import Data.IORef
import Data.Char (toLower)
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, sortOn)
import Data.Maybe (listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (encodeUtf8)
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Filebort.Episode (ParsedEpisode (..), Ref (..), parseEpisodeName)
import Filebort.LocalSubs (aliasesOf, harvestLocal, normLang)
import Filebort.Naming
import Filebort.Nfo
import Filebort.Plan (baseOf, collectEpisodes, collectMovies, listed, movieHint, parentOf, probeFileSaying, showHint, tryIO)
import Filebort.Release (Candidate (..), scoreThreshold)
import Filebort.Resolve
import Filebort.Database (EpisodeRow (..), Identity (..), MovieRow (..), Renamable (..), RenamableEpisode (..), Store)
import Filebort.Database qualified as Store
import Filebort.Tmdb
import Filebort.VideoFacts
import Nixtune.Catalog.Child (capture)
import System.Directory
import System.Posix.Files (deviceID, getFileStatus)

data Config = Config
  { cIntake, cBuffer, cLibrary :: !FilePath
  , cTvIntake, cTvBuffer, cTvLibrary :: !FilePath
  , cMovieFormat, cTvFormat :: !Text
  , cSubLangs :: ![Text]
  , cFfprobe, cRsync :: !FilePath
  , cSay :: !(String -> IO ())
  }

u :: Text -> String
u = T.unpack

statOf :: FilePath -> IO (Maybe (Integer, Integer))
statOf path = either (const Nothing) Just <$> tryIO ((,) <$> (floor . utcTimeToPOSIXSeconds <$> getModificationTime path) <*> getFileSize path)

-- | A video's time of last change, or that of the newest NFO beside
-- it if that is later, so that a new NFO has the video probed again
-- (uniDork: Stage.effectiveMtime).
effectiveMtime :: FilePath -> Integer -> IO Integer
effectiveMtime video mtime = do
  names <- listed (parentOf video)
  times <- forM (filter (T.isSuffixOf ".nfo" . T.pack) names) (fmap (maybe 0 fst) . statOf . ((parentOf video <> "/") <>))
  pure (maximum (mtime : times))

-- ---------------------------------------------------------------------
-- probe

-- | The videos not probed since they last changed, the smallest first.
toProbe :: Store -> [FilePath] -> IO [(Integer, FilePath)]
toProbe store videos = do
  stale <- forM videos $ \v -> do
    st <- statOf v
    case st of
      Nothing -> pure [ (0, v) ]
      Just (mtime, size) -> do
        eff <- effectiveMtime v mtime
        fresh <- Store.freshProbe store v eff size
        pure [ (size, v) | not fresh ]
  pure (sortOn fst (concat stale))

probing :: Config -> Store -> String -> String -> FilePath -> IO [FilePath] -> (FilePath -> Probed -> IO ()) -> IO ()
probing cfg store label stage root collect keep = do
  there <- doesDirectoryExist root
  if not there
    then cSay cfg ("[" <> label <> "] root not found: " <> root)
    else do
      videos <- collect
      cSay cfg ("[" <> label <> "] " <> root <> " (" <> stage <> "): " <> show (length videos) <> " video(s) found")
      work <- toProbe store videos
      cSay cfg ("[" <> label <> "] to probe: " <> show (length work) <> " (" <> u (gigabytes (sum (map fst work))) <> "), cached: " <> show (length videos - length work))
      forM_ work $ \(_, video) -> do
        cSay cfg ("  start: " <> baseOf video)
        facts <- probeFileSaying (cSay cfg) (cFfprobe cfg) video
        case facts of
          Left why -> cSay cfg ("   FAIL: " <> baseOf video <> "  " <> why)
          Right p -> do
            keep video p
            st <- statOf video
            eff <- maybe (pure 0) (effectiveMtime video . fst) st
            Store.upsertProbeCache store video eff p
            cSay cfg ("   done: " <> baseOf video)
      cSay cfg ("[" <> label <> "] done")

movieFiles :: Config -> Store -> FilePath -> Text -> IO ()
movieFiles cfg store root stage = do
  probing cfg store "probe" (u stage) root (collectMovies root) $ \video p -> do
    h <- movieHint root video
    Store.upsertMovieFile store video (T.pack (baseOf video)) (hTitle h, hYear h, hTmdb h) stage p
  -- A file probed before is not probed again, so the hint it was given
  -- then would stand. A file that waits with no match is given the
  -- hint its NFOs give now, which may be none: an NFO that has been
  -- taken away, or that no longer speaks for it, names it no more
  -- (NfoSpeaksForItsOwn).
  there <- doesDirectoryExist root
  when there $ do
    videos <- collectMovies root
    changed <- forM videos $ \video -> do
      h <- movieHint root video
      Store.rehintMovie store video stage (hTitle h, hYear h, hTmdb h)
    let count = length (filter id changed)
    when (count > 0) (cSay cfg ("[probe] " <> show count <> " waiting file(s) were given the hint their NFOs give now"))

episodeFiles :: Config -> Store -> FilePath -> Text -> IO ()
episodeFiles cfg store root stage = probing cfg store "tv-probe" (u stage) root (collectEpisodes root) $ \video p -> do
  h <- showHint root video
  let r = ref <$> parseEpisodeName (basenameNoExt (T.pack (baseOf video)))
  Store.upsertEpisodeFile store video (T.pack (baseOf video)) (sTitle h, sYear h, sTmdb h, sImdb h, season <$> r, r >>= listToMaybe . episodes) stage p

probeMovies, probeEpisodes :: Config -> Store -> IO ()
probeMovies cfg store = movieFiles cfg store (cIntake cfg) "staging"
probeEpisodes cfg store = episodeFiles cfg store (cTvIntake cfg) "staging"

-- | Probe what is in the buffer again, as rows of stage "buffer"
-- (uniDork's movie-reconcile and tv-reconcile): for a buffer whose
-- folders were changed by hand.
reconcileMovies, reconcileEpisodes :: Config -> Store -> IO ()
reconcileMovies cfg store = movieFiles cfg store (cBuffer cfg) "buffer"
reconcileEpisodes cfg store = episodeFiles cfg store (cTvBuffer cfg) "buffer"

-- | Say by hand which movie a file is (uniDork: Resolve.assign). The
-- movie has to be one TMDB knows, since the association points at it.
assignMovie :: Config -> Store -> Raw -> Int -> Int -> IO ()
assignMovie cfg store raw file tmdb = do
  known <- movieDetails (apiFrom (Store.cached store raw)) tmdb
  case known of
    Left _ -> cSay cfg ("[assign] REFUSED: tmdb:" <> show tmdb <> " details fetch failed, nothing written")
    Right _ -> Store.assignManually store file tmdb >> cSay cfg ("[assign] file " <> show file <> " -> tmdb:" <> show tmdb <> " (manual, confidence 100)")

-- | Why a match cannot be said by hand of this file, or where it has
-- got to, its name and its path when it can. Any file the database
-- holds can be said again, wherever it is: waiting, named and not yet
-- moved, in the library, or held in quarantine (requeue sends it back
-- to be named again). Only a file the database calls missing cannot.
--
-- What the renamer read the file as is not asked. It reads a kind from
-- the queue a file arrived in, and TMDB files some mini series as one
-- movie and some films as a show: which it is, is the person's to say
-- (sayMovie, assignEpisode).
placeable :: Store -> Int -> IO (Either String (Text, Text, Text))
placeable store file = do
  known <- Store.fileKind store file
  pure $ case known of
    Nothing -> Left ("there is no file " <> show file)
    Just (_, stage, name, path)
      | stage == "missing" -> Left ("file " <> show file <> " is not where the database says, so it cannot be named")
      | otherwise -> Right (stage, name, path)

-- | The names in a folder that go with a video file when it is moved
-- by itself: those that start with its name without the ending,
-- followed by a dot or a hyphen (its subtitles, its NFO, its
-- thumbnail). The video itself is not among them.
sidecars :: FilePath -> [FilePath] -> [FilePath]
sidecars video names = [ name | name <- names, name /= video, (stem <> ".") `isPrefixOf` name || (stem <> "-") `isPrefixOf` name ]
  where
    stem = case break (== '.') (reverse video) of
      (_, _ : mets) | not (null mets) -> reverse mets
      _ -> video

-- | Whether a name is a subtitle's, by its ending.
subtitle :: FilePath -> Bool
subtitle name = any (`isSuffixOf` map toLower name) [ ".srt", ".ass", ".ssa", ".sub", ".idx", ".vtt", ".sup", ".smi" ]

-- | Where a file goes when it is put in a queue: under its folder's
-- name and its own, or directly under the queue for a file that lay
-- directly under one of the queues.
requeued :: [FilePath] -> FilePath -> FilePath -> FilePath
requeued queues to path
  | parentOf path `elem` queues = to <> "/" <> baseOf path
  | otherwise = to <> "/" <> baseOf (parentOf path) <> "/" <> baseOf path

-- | Put a file in the queue of the kind a person has said it is, to be
-- named there at the next run. The rename stages take only files
-- under their own queue (they skip any other as "outside root"), so a
-- file said to be a movie has to lie in the movie queue to be named as
-- one; and a file already named, in the library or held in quarantine,
-- has to go back to a queue to be named again. The move is a rename;
-- across file systems it is refused. A waiting file takes every file
-- beside it that carries its name. A file from anywhere else takes its
-- subtitles only: its NFO and pictures are of the name it is losing,
-- and are left for whoever sent it (the desk moves them to quarantine).
-- The row follows, waiting, with what is kept of its probe. The path
-- it has afterwards.
requeue :: Config -> Store -> Bool -> Int -> Text -> FilePath -> IO (Either String FilePath)
requeue cfg store toMovies file stage path
  | stage == "staging" && (to <> "/") `isPrefixOf` path = pure (Right path)
  | otherwise = do
      let target = requeued [ cIntake cfg, cTvIntake cfg ] to path
      there <- doesFileExist path
      taken <- doesPathExist target
      if not there
        then pure (Left ("file " <> show file <> " is not at " <> path))
        else
          if taken
            then pure (Left ("a file of that name is already in the " <> queue <> " queue: " <> target))
            else do
              beside <- either (const []) (filter (\name -> stage == "staging" || subtitle name) . sidecars (baseOf path)) <$> tryIO (listDirectory (parentOf path))
              moved <- tryIO (createDirectoryIfMissing True (parentOf target) >> renameFile path target)
              case moved of
                Left why
                  | acrossMounts why -> pure (Left ("the " <> queue <> " queue is on another file system than the file, and a file is not copied there here"))
                  | otherwise -> pure (Left why)
                Right () -> do
                  forM_ beside $ \name -> tryIO (renameFile (parentOf path <> "/" <> name) (parentOf target <> "/" <> name))
                  -- The queue folder it leaves, if that left it empty.
                  when (stage == "staging" && parentOf path `notElem` [ cIntake cfg, cTvIntake cfg ]) (void (tryIO (removeDirectory (parentOf path))))
                  written <- tryIO (Store.movedQueue store file (T.pack path) (T.pack target))
                  case written of
                    Right () -> do
                      cSay cfg ("[assign] file " <> show file <> " put in the " <> queue <> " queue: " <> target)
                      pure (Right target)
                    Left why -> do
                      -- The row did not follow: the file goes back.
                      _ <- tryIO (renameFile target path)
                      pure (Left why)
  where
    to = if toMovies then cIntake cfg else cTvIntake cfg
    queue = if toMovies then "movie" else "TV" :: String

-- | Say by hand which movie a file is, wherever it is and whatever it
-- was read as (the desk's /v1/assign). The movie has to be one TMDB
-- knows. The file is put in the movie queue (requeue), where the movie
-- rename stage names it at its next run.
sayMovie :: Config -> Store -> Raw -> Int -> Int -> IO (Either String ())
sayMovie cfg store raw file tmdb = do
  let refuse why = cSay cfg ("[assign] REFUSED: " <> why <> ", nothing written") >> pure (Left why)
  can <- placeable store file
  case can of
    Left why -> refuse why
    Right (stage, _, path) -> do
      known <- movieDetails (apiFrom (Store.cached store raw)) tmdb
      case known of
        Left why -> refuse ("TMDB has no movie " <> show tmdb <> " (" <> why <> ")")
        Right _ -> do
          placed <- requeue cfg store True file stage (u path)
          case placed of
            Left why -> refuse why
            Right _ -> do
              Store.sayMovie store file tmdb
              cSay cfg ("[assign] file " <> show file <> " -> tmdb:" <> show tmdb <> " (manual, confidence 100)")
              pure (Right ())

-- | What the database says a file is.
data Match
  = MovieIs !Int
  | EpisodeIs !Int !Int ![Int]
  -- ^ the show, the season and the episodes
  deriving stock (Eq, Show)

-- | A file's match: what resolve or a person said of it, and for a
-- movie that was indexed where it lay, what its NFO says.
matchOf :: Store -> Int -> IO (Maybe Match)
matchOf store file = do
  kind <- fmap (\(k, _, _, _) -> k) <$> Store.fileKind store file
  if kind == Just "episode"
    then do
      rows <- Store.query store [ Store.n file ] "SELECT a.tmdb_show_id, a.season, a.episode FROM episode_associations a, _in WHERE a.file_id = c1::bigint ORDER BY a.season, a.episode"
      pure $ case rows of
        [ ident, season, _ ] : _ -> Just (EpisodeIs (Store.int ident) (Store.int season) [ Store.int e | [ _, _, e ] <- rows ])
        _ -> Nothing
    else do
      rows <- Store.query store [ Store.n file ] "SELECT x.tmdb FROM (SELECT a.tmdb_id AS tmdb, 0 AS rank, a.confidence FROM associations a, _in WHERE a.file_id = c1::bigint UNION ALL SELECT (CASE WHEN lm.tmdb_id ~ '^[0-9]{1,9}$' THEN lm.tmdb_id::integer END), 1, 0 FROM library_movies lm JOIN files f ON f.crc32 = lm.crc32, _in WHERE f.file_id = c1::bigint) x WHERE x.tmdb IS NOT NULL ORDER BY x.rank, x.confidence DESC LIMIT 1"
      pure $ case rows of
        [ ident ] : _ -> Just (MovieIs (Store.int ident))
        _ -> Nothing

-- | Send a file through the renamer again as what it already is:
-- `filebort again`, and the desk's /v1/again. It goes back to its
-- queue with its match kept, and the next run names it by the formats
-- in force, writes its NFO, takes its subtitles along and fetches the
-- ones it lacks, moves it to the library and fetches its pictures.
-- This is how a file uniDork placed picks up what uniDork left out.
again :: Config -> Store -> Raw -> Int -> IO (Either String ())
again cfg store raw file = do
  match <- matchOf store file
  case match of
    Nothing -> pure (Left ("the database does not say which title file " <> show file <> " is; say it first"))
    Just (MovieIs tmdb) -> sayMovie cfg store raw file tmdb
    Just (EpisodeIs ident season eps) -> assignEpisode cfg store raw file ident season eps

-- | Say by hand which episodes of which show a file is: `filebort
-- tv-assign`, and the desk's /v1/assign-episode. The show and the
-- season have to be ones TMDB knows, and every episode has to be in
-- that season. This is what an NFO beside the file was written by
-- hand to do. tv-resolve only looks at files with no match, so a
-- match made here is never replaced by it.
assignEpisode :: Config -> Store -> Raw -> Int -> Int -> Int -> [Int] -> IO (Either String ())
assignEpisode cfg store raw file ident season eps = do
  let api = apiFrom (Store.cached store raw)
      refuse why = cSay cfg ("[tv-assign] REFUSED: " <> why <> ", nothing written") >> pure (Left why)
  can <- placeable store file
  case can of
    Left why -> refuse why
    Right (stage, _, path)
      | null eps -> refuse "no episode was named"
      | otherwise -> do
          details <- showDetails api ident
          case details of
            Left why -> refuse ("TMDB has no show " <> show ident <> " (" <> why <> ")")
            Right series -> do
              kept <- seasonOf api ident season
              -- An episode the kept season lacks may have been added
              -- since it was kept: TMDB is asked once more.
              got <- case kept of
                Right known | any (`notElem` map fst known) eps -> Store.forgetSeason store ident season >> seasonOf api ident season
                _ -> pure kept
              case got of
                Left why -> refuse ("TMDB has no season " <> show season <> " of " <> u (sName series) <> " (" <> why <> ")")
                Right known -> case [ e | e <- eps, e `notElem` map fst known ] of
                  [] -> do
                    placed <- requeue cfg store False file stage (u path)
                    case placed of
                      Left why -> refuse why
                      Right _ -> do
                        Store.sayEpisode store file ident season eps
                        cSay cfg ("[tv-assign] file " <> show file <> " -> tv:" <> show ident <> " " <> u (sName series) <> " S" <> show season <> " E" <> u (T.intercalate "," (map (T.pack . show) eps)) <> " (manual, confidence 100)")
                        pure (Right ())
                  missing -> refuse ("season " <> show season <> " of " <> u (sName series) <> " has no episode " <> u (T.intercalate "," (map (T.pack . show) missing)))

-- | Say which show files are of, and have each file's season and
-- episode read from its name and folders as tv-resolve reads them
-- (the desk's /v1/assign-show). For a folder whose files are numbered
-- and whose show the resolver could not find. For each file, what it
-- was matched to, or why it was not.
assignShow :: Config -> Store -> Raw -> Int -> [Int] -> IO [(Int, Either String String)]
assignShow cfg store raw ident files = do
  let api = apiFrom (Store.cached store raw)
  forM files $ \file -> do
    can <- placeable store file
    -- Whatever its episode turns out to be, the file is of this show:
    -- it goes to the TV queue with the show as its hint.
    queued <- case can of
      Left why -> pure (Left why)
      Right (stage, name, path) -> fmap (\at -> (name, T.pack at)) <$> requeue cfg store False file stage (u path)
    said <- case queued of
      Left why -> pure (Left why)
      Right (name, path) -> do
        Store.sayShow store file ident
        let resolve = resolveEpisode api name path (ShowHint Nothing Nothing (Just ident) Nothing)
        first <- resolve
        -- As in assignEpisode: a kept season may be older than the episode.
        outcome <- case first of
          EpisodeMissing found se _ -> Store.forgetSeason store found se >> resolve
          _ -> pure first
        case outcome of
          EpisodeResolved found job _ _ -> do
            Store.sayEpisode store file found (jSeason job) (map fst (jEpisodes job))
            pure (Right (u (jShow job) <> " S" <> show (jSeason job) <> " E" <> u (T.intercalate "," (map (T.pack . show . fst) (jEpisodes job)))))
          NoEpisodeRef -> pure (Left "the show is kept as its hint; its name has no season and episode, so say which episode it is")
          NoShowHint -> pure (Left "no show")
          NoShowMatch why -> pure (Left why)
          ShowDetailsFailed _ why -> pure (Left ("TMDB has no such show (" <> why <> ")"))
          SeasonFailed _ se why -> pure (Left ("TMDB has no season " <> show se <> " of it (" <> why <> ")"))
          EpisodeMissing _ se missing -> pure (Left ("season " <> show se <> " has no episode " <> u (T.intercalate "," (map (T.pack . show) missing))))
          SeasonUnknown _ series eps seasons -> pure (Left ("the show is kept as its hint; its name gives episode " <> u (T.intercalate "," (map (T.pack . show) eps)) <> " and no season, and " <> u series <> " " <> seasonsSaid seasons <> ", so say which episode it is"))
    cSay cfg ("[tv-assign] file " <> show file <> " as tv:" <> show ident <> " -> " <> either ("REFUSED: " <>) id said)
    pure (file, said)

-- ---------------------------------------------------------------------
-- resolve

-- | Rows a chunk at a time, each chunk starting after the last row of
-- the one before.
chunked :: (Int -> IO [a]) -> (a -> Int) -> (a -> IO ()) -> IO Int
chunked next key act = go 0 0
  where
    go after done = do
      rows <- next after
      case rows of
        [] -> pure done
        _ -> mapM_ act rows >> go (key (last rows)) (done + length rows)

parentName :: Text -> Text
parentName path = case reverse (filter (not . T.null) (T.splitOn "/" path)) of
  _ : d : _ -> d
  _ -> ""

-- | Match every unresolved movie file. With `identify`, say what would
-- be matched and write no match.
resolveMovies :: Bool -> Config -> Store -> Raw -> IO ()
resolveMovies identify cfg store raw = do
  let api = apiFrom (Store.cached store raw)
  when identify (cSay cfg "[resolve] IDENTIFY: nothing is written to associations")
  total <- chunked (Store.unresolvedMovies store) mrId $ \row -> do
    outcome <- resolveMovie api (mrName row) (mrDuration row) (MovieHint (mrTitle row) (mrYear row) (mrTmdb row))
    let folder = parentName (mrPath row)
        shownName = if T.null folder || folder == basenameNoExt (mrName row) then mrName row else folder <> "/" <> mrName row
        headLine = "  " <> show (mrId row) <> "  " <> u shownName
        record = unless identify
    case outcome of
      MovieResolved m confidence source -> do
        record (Store.recordMatch store (mrId row) (mTmdb m) confidence source >> Store.recordCandidates store (mrId row) [])
        cSay cfg (headLine <> "  ->  tmdb:" <> show (mTmdb m) <> (if source == "nfo_id" then " (nfo id)" else " (" <> show confidence <> "%)"))
      MovieNoHint -> cSay cfg (headLine <> "  ->  no title/year parsed from the name")
      MovieNoResults -> record (Store.recordCandidates store (mrId row) []) >> cSay cfg (headLine <> "  ->  tmdb returned no results")
      MovieAmbiguous scored -> do
        record (Store.recordCandidates store (mrId row) scored)
        cSay cfg (headLine <> "  ->  AMBIGUOUS, " <> show (length scored) <> " candidate(s), best " <> show (maximum (0 : map snd scored)) <> " of " <> show scoreThreshold <> " needed")
        forM_ (take 5 scored) $ \(c, sc) -> cSay cfg ("        " <> show sc <> "%  tmdb:" <> show (cId c) <> "  " <> u (cTitle c) <> " (" <> u (T.take 4 (cDate c)) <> ")")
      MovieTooShort c fileMin movieMin -> do
        record (Store.recordCandidates store (mrId row) [ (c, min 30 (scoreThreshold - 10)) ])
        cSay cfg (headLine <> "  ->  TOO SHORT to be tmdb:" <> show (cId c) <> " " <> u (cTitle c) <> ": " <> show fileMin <> " min against " <> show movieMin <> ". A sample? It is under Review, to be said by hand or thrown away")
      MovieError why -> cSay cfg (headLine <> "  ->  error: " <> why)
  cSay cfg ("[resolve] done (" <> show total <> " file(s))")

resolveEpisodes :: Bool -> Config -> Store -> Raw -> IO ()
resolveEpisodes identify cfg store raw = do
  let api = apiFrom (Store.cached store raw)
  when identify (cSay cfg "[tv-resolve] IDENTIFY: nothing is written to episode_associations")
  total <- chunked (Store.unresolvedEpisodes store) erId $ \row -> do
    outcome <- resolveEpisode api (erName row) (erPath row) (ShowHint (erTitle row) (erYear row) (erShow row) (erImdb row))
    let file = "  file " <> show (erId row) <> " -> "
    case outcome of
      EpisodeResolved ident job confidence source -> do
        unless identify (Store.recordEpisodeMatch store (erId row) ident (jSeason job) (map fst (jEpisodes job)) confidence source)
        cSay cfg (file <> "tv:" <> show ident <> " S" <> show (jSeason job) <> " E" <> u (T.intercalate "," (map (T.pack . show . fst) (jEpisodes job))) <> " (" <> show confidence <> "%, " <> u source <> ")")
      NoEpisodeRef -> cSay cfg (file <> "no SxxEyy in \"" <> u (erName row) <> "\"")
      NoShowHint -> cSay cfg (file <> "no show title")
      NoShowMatch why -> cSay cfg (file <> "no show match: " <> why)
      ShowDetailsFailed ident why -> cSay cfg (file <> "show " <> show ident <> " details failed: " <> why)
      SeasonFailed ident se why -> cSay cfg (file <> "tv:" <> show ident <> " S" <> show se <> " season fetch failed: " <> why)
      EpisodeMissing ident se eps -> cSay cfg (file <> "tv:" <> show ident <> " S" <> show se <> " has no episode " <> u (T.intercalate "," (map (T.pack . show) eps)))
      SeasonUnknown ident series eps seasons -> cSay cfg (file <> "tv:" <> show ident <> " " <> u series <> ": the name gives episode " <> u (T.intercalate "," (map (T.pack . show) eps)) <> " and no season, and the show " <> seasonsSaid seasons <> ". Say it: filebort tv-assign " <> show (erId row) <> " " <> show ident <> " SEASON " <> u (T.intercalate "," (map (T.pack . show) eps)))
  cSay cfg ("[tv-resolve] done (" <> show total <> " file(s))")

-- ---------------------------------------------------------------------
-- rename

-- | The entries of a folder with "~CRC" in their names, any case.
crcTagged :: FilePath -> Text -> IO [FilePath]
crcTagged folder crc = filter (T.isInfixOf ("~" <> T.toUpper crc) . T.toUpper . T.pack) <$> listed folder

firstOfSize :: FilePath -> Integer -> [FilePath] -> IO (Maybe FilePath)
firstOfSize _ _ [] = pure Nothing
firstOfSize folder size (name : rest) = do
  st <- statOf (folder <> "/" <> name)
  if fmap snd st == Just size then pure (Just name) else firstOfSize folder size rest

write :: FilePath -> Text -> IO ()
write path = BS.writeFile path . encodeUtf8

-- | What one rename came to, as uniDork prints it.
data Renamed
  = Did !FilePath
  | Would !FilePath
  | Duplicate !FilePath
  | WouldDuplicate !FilePath
  | Gone
  | Conflict !FilePath
  | Failed !String

sayRenamed :: Config -> FilePath -> Renamed -> IO ()
sayRenamed cfg source = \case
  Did target -> cSay cfg ("  RENAMED -> " <> target)
  Would target -> cSay cfg ("  DRY-RUN: would rename -> " <> target)
  Duplicate target -> cSay cfg ("  DUPLICATE -> source removed (already at " <> target <> ")")
  WouldDuplicate target -> cSay cfg ("  DRY-RUN: would remove source as verified duplicate of " <> target)
  Gone -> cSay cfg ("  RETIRED (source gone): " <> source)
  Conflict target -> cSay cfg ("  SKIP: different file already at " <> target)
  Failed why -> cSay cfg ("  ERROR: " <> why)

-- | One video out of the intake and into its folder of the buffer.
-- uniDork: Rename.executeOne, and the same steps of
-- Tv.Rename.executeEpisode. `before` writes the NFOs, once the folder
-- is known to be free.
renameOne :: Bool -> Config -> Store -> FilePath -> FilePath -> FilePath -> Text -> Probed -> IO () -> ([Text] -> IO ()) -> IO Renamed
renameOne dry cfg store intake source folder base p before after = do
  let ext = fileExt (T.pack source)
      target = folder <> "/" <> u base <> u ext
      sourceFolder = parentOf source
      settle path name nameBase = do
        Store.promoteToBuffer store (T.pack path) (T.pack name) nameBase (T.pack folder) (pCrc p) (pSize p)
        st <- statOf path
        forM_ st $ \(mtime, _) -> effectiveMtime path mtime >>= \eff -> Store.upsertProbeCache store path eff p
        Store.deleteProbeCache store (T.pack source)
      -- In the queue's own top a video has only the subtitles named
      -- for it; in a download's folder, LocalSubs.own says which.
      harvest nameBase = either (const []) id <$> tryIO (harvestLocal (cSay cfg) (cSubLangs cfg) (sourceFolder == intake) source folder nameBase)
  tagged <- crcTagged folder (pCrc p)
  same <- firstOfSize folder (pSize p) tagged
  sourceThere <- doesFileExist source
  targetThere <- doesPathExist target
  case (tagged, same) of
    (_ : _, Just name)
      | dry -> pure (WouldDuplicate (folder <> "/" <> name))
      | otherwise -> do
          _ <- harvest (basenameNoExt (T.pack name))
          _ <- tryIO (removeFile source)
          settle (folder <> "/" <> name) name (basenameNoExt (T.pack name))
          pure (Duplicate (folder <> "/" <> name))
    (_ : _, Nothing) -> pure (Conflict target)
    ([], _)
      | not sourceThere -> do
          mounted <- doesDirectoryExist intake
          when mounted (Store.retireMissing store (T.pack source))
          pure Gone
      | targetThere -> pure (Conflict target)
      | dry -> pure (Would target)
      | otherwise -> do
          moved <- tryIO (createDirectoryIfMissing True folder >> before >> renameFile source target)
          case moved of
            Left why -> do
              -- The folder was made for this file. Left empty in the
              -- buffer it would be offered to the move stage as a
              -- movie. removeDirectory takes only an empty one.
              _ <- tryIO (removeDirectory folder)
              pure (Failed why)
            Right () -> do
              local <- harvest base
              _ <- tryIO (after local)
              settle target (u base <> u ext) base
              pure (Did target)

-- | `fetch` is given the languages a movie brought no subtitle of,
-- its IMDB id, its TMDB id, its new folder and its new name without
-- the extension (uniDork: Rename.maybeFetchSubsM).
renameMovies :: Bool -> Config -> Store -> ([Text] -> Maybe Text -> Int -> Double -> FilePath -> Text -> IO ()) -> IO ()
renameMovies dry cfg store fetch = case splitMovieFormat (cMovieFormat cfg) of
  Left why -> cSay cfg ("[rename] " <> why)
  Right fmt -> do
    if dry then cSay cfg "[rename] DRY RUN: no files will be created, moved, or deleted" else void (tryIO (createDirectoryIfMissing True (cBuffer cfg)))
    total <- chunked (Store.renamableMovies store) rnFile $ \row -> do
      let source = u (rnPath row)
      cSay cfg ("processing: " <> source)
      prior <- Store.priorTarget store (rnCrc row)
      forM_ prior $ \where' -> cSay cfg ("  note: previously renamed this file -> " <> u where')
      case probedFromJson (rnProbe row) of
        Left why -> cSay cfg ("  ERROR: " <> why)
        -- Not in uniDork, which checks this for TV only: a row's path
        -- can be outside the movie intake (the same bytes probed in
        -- the TV intake take the row over, the key being checksum and
        -- size), and a file is not moved out of a place this stage
        -- was not given.
        Right _ | not ((T.pack (cIntake cfg) <> "/") `T.isPrefixOf` rnPath row) -> cSay cfg ("  SKIP: outside root " <> cIntake cfg <> ": " <> source)
        Right p -> do
          let m = Movie (rnTmdb row) (rnImdb row) (rnTitle row) (rnYear row) 0
              (folderName, fileName) = movieTarget fmt m p
              folder = cBuffer cfg <> "/" <> u folderName
              base = T.dropEnd (T.length (fileExt (T.pack source))) fileName
              nfo = either (const (minimalMovieNfo (rnTmdb row) (rnTitle row) (rnYear row) (rnCrc row))) (`movieNfo` p) (detailsFrom (rnDetails row))
          outcome <- renameOne dry cfg store (cIntake cfg) source folder base p (write (folder <> "/movie.nfo") nfo) (\local -> fetch (filter (\l -> normLang l `notElem` local && not (any (`elem` aliasesOf l) (map (normLang . snd) (pSubtitles p)))) (cSubLangs cfg)) (rnImdb row) (rnTmdb row) (pDuration p) folder base)
          sayRenamed cfg source outcome
    cSay cfg ("[rename] done (" <> show total <> " file(s))")

renameEpisodes :: Bool -> Config -> Store -> IO ()
renameEpisodes dry cfg store = case splitTvFormat (cTvFormat cfg) of
  Left _ -> cSay cfg "[tv-rename] tvFormat must be exactly show/season/file (two '/')"
  Right fmt -> do
    if dry then cSay cfg "[tv-rename] DRY RUN: no files will be created, moved, or deleted" else void (tryIO (createDirectoryIfMissing True (cTvBuffer cfg)))
    count <- newIORef (0 :: Int)
    let go after = do
          ids <- Store.episodeFileIds store after
          unless (null ids) $ do
            rows <- Store.renamableEpisodes store after (last ids)
            forM_ (grouped rows) $ \job -> modifyIORef' count (+ 1) >> one fmt job
            go (last ids)
        grouped [] = []
        grouped (r : rest) = let (mine, others) = span ((== reFile r) . reFile) rest in (r : mine) : grouped others
    go 0
    total <- readIORef count
    cSay cfg ("[tv-rename] done (" <> show total <> " file(s))")
  where
    under root path = (root <> "/") `T.isPrefixOf` path
    one _ [] = pure ()
    one fmt rows@(first : _) = do
      let source = u (rePath first)
      cSay cfg ("processing: " <> source)
      if not (under (T.pack (cTvIntake cfg)) (rePath first))
        then cSay cfg ("  SKIP: outside root " <> cTvIntake cfg <> ": " <> source)
        else case probedFromJson (reProbe first) of
          Left why -> cSay cfg ("  SKIP: bad probe for " <> source <> " (" <> why <> ")")
          Right p -> do
            let job = Job (reShowName first) (reFirstAired first) (reSeason first) [ (reEpisode r, reTitle r) | r <- rows ]
                (showF, seasonF, fileName) = episodeTarget fmt job p
                showDir = cTvBuffer cfg <> "/" <> u showF
                folder = showDir <> "/" <> u seasonF
                base = T.dropEnd (T.length (fileExt (T.pack source))) fileName
                nfos = do
                  showJson <- Store.showBody store (reShow first)
                  seasonJson <- Store.seasonBody store (reShow first) (reSeason first)
                  createDirectoryIfMissing True showDir
                  there <- doesPathExist (showDir <> "/tvshow.nfo")
                  unless there (write (showDir <> "/tvshow.nfo") (maybe (minimalShowNfo (reShow first) (reShowName first)) (either (const (minimalShowNfo (reShow first) (reShowName first))) showNfo . showDetailsFrom) showJson))
                  write (folder <> "/" <> u base <> ".nfo") (episodeNfo (reShowName first) (reSeason first) (jEpisodes job) (maybe [] (either (const []) id . seasonDetailsFrom) seasonJson) (reCrc first) p)
            outcome <- renameOne dry cfg store (cTvIntake cfg) source folder base p nfos (const (pure ()))
            sayRenamed cfg source outcome

-- ---------------------------------------------------------------------
-- sweep

-- | Retire every staging row whose file is gone, and the probes kept
-- for rows that are gone. Refused when either intake is not there:
-- an unmounted share would retire everything.
sweepStale :: Config -> Store -> IO ()
sweepStale cfg store = do
  movies <- doesDirectoryExist (cIntake cfg)
  tv <- doesDirectoryExist (cTvIntake cfg)
  if not movies
    then cSay cfg ("[sweep-stale] intake root not mounted, refusing: " <> cIntake cfg)
    else
      if not tv
        then cSay cfg ("[sweep-stale] tv intake root not mounted, refusing: " <> cTvIntake cfg)
        else do
          retired <- newIORef (0 :: Int)
          checked <- chunked (\after -> Store.staleStaging store after 100) fst $ \(_, path) -> do
            there <- doesPathExist (u path)
            unless there $ do
              Store.retireMissing store path
              modifyIORef' retired (+ 1)
              cSay cfg ("  retired (source gone): " <> u path)
          Store.cleanOrphanCache store
          cSay cfg "[sweep-stale] cleared orphaned probe_cache rows"
          gone <- readIORef retired
          cSay cfg ("[sweep-stale] checked " <> show checked <> " row(s), retired " <> show gone <> " to stage='missing'")

-- ---------------------------------------------------------------------
-- move

sameDevice :: FilePath -> FilePath -> IO Bool
sameDevice a b = either (const False) id <$> tryIO ((==) <$> (deviceID <$> getFileStatus a) <*> (deviceID <$> getFileStatus b))

-- | Remove a tree, refusing anything that is not an absolute path
-- below the root (uniDork: Move.removeFolderTree).
removeTree :: FilePath -> IO (Either String ())
removeTree path
  | path `elem` [ "", "/" ] || take 1 path /= "/" = pure (Left ("refusing to delete suspicious path: '" <> path <> "'"))
  | otherwise = tryIO (removePathForcibly path)

rsync :: Config -> FilePath -> FilePath -> IO (Either String ())
rsync cfg from to = either Left (const (Right ())) <$> capture 86400 (cRsync cfg) [ "-a", from <> "/", to <> "/" ] ""

-- | A folder into a place that is not there yet: a rename on one file
-- system; across two, rsync to ".unidork-partial" under the library,
-- a rename from there, and the source removed.
transfer :: Config -> Bool -> FilePath -> FilePath -> FilePath -> IO Bool
transfer cfg sameDev from to library
  | sameDev = do
      cSay cfg "  transfer: atomic rename (same filesystem)"
      moved <- tryIO (renameDirectory from to)
      case moved of
        Right () -> pure True
        -- One file system, and the kernel still says two: the folders
        -- are two mounts of it, as systemd makes of two writable paths
        -- of a unit. The copy does what the rename may not.
        Left why
          | acrossMounts why -> do
              cSay cfg "  transfer: the rename was refused as crossing mounts, so rsync to partial, then commit"
              byCopy
          | otherwise -> cSay cfg ("  abort: move failed: " <> why) >> pure False
  | otherwise = do
      cSay cfg "  transfer: rsync to partial, then commit (cross filesystem)"
      byCopy
  where
    byCopy = do
      let partial = library <> "/.unidork-partial/" <> baseOf from
      _ <- tryIO (createDirectoryIfMissing True (library <> "/.unidork-partial"))
      copied <- rsync cfg from partial
      case copied of
        Left why -> cSay cfg ("  abort: rsync to partial failed: " <> why) >> pure False
        Right () -> do
          committed <- tryIO (renameDirectory partial to)
          case committed of
            Left why -> cSay cfg ("  abort: commit from partial failed: " <> why) >> pure False
            Right () -> do
              cleaned <- removeTree from
              either (\why -> cSay cfg ("  warn: source cleanup failed: " <> why)) pure cleaned
              pure True

-- | Whether a failed rename's message is the kernel's EXDEV.
acrossMounts :: String -> Bool
acrossMounts why = "cross-device link" `isInfixOf` why

-- | Whether the file at a buffer path is the one the database has
-- there: a row for the path, and the size on disk the row's.
verify :: Store -> FilePath -> IO (FilePath, Bool, Maybe Identity)
verify store path = do
  ident <- Store.fileByPath store (T.pack path)
  st <- statOf path
  pure (path, maybe False (\i -> fmap snd st == Just (idSize i)) ident, ident)

repoint :: Config -> Store -> FilePath -> FilePath -> (FilePath, Bool, Maybe Identity) -> IO ()
repoint cfg store from to (old, ok, ident) = do
  let new = to <> drop (length from) old
  case (ok, ident) of
    (True, Just i) -> Store.updatePathById store (T.pack new) (T.pack (baseOf new)) (idCrc i) (idSize i)
    _ -> do
      cSay cfg ("  WARN identity-unverified, path updated by name: " <> old)
      Store.updatePathByName store (T.pack new) (T.pack (baseOf new)) (T.pack old)

-- | The folders of a buffer to promote: the one named, or all of them.
toPromote :: Config -> String -> FilePath -> Maybe String -> IO [FilePath]
toPromote cfg label buffer only = case only of
  Just name
    | name `elem` [ "", ".", ".." ] || '/' `elem` name -> cSay cfg ("refusing to move: invalid folder name: '" <> name <> "'") >> pure []
    | otherwise -> do
        there <- doesDirectoryExist (buffer <> "/" <> name)
        if there then pure [ buffer <> "/" <> name ] else cSay cfg ("no such buffer folder: " <> name) >> pure []
  Nothing -> do
    names <- listed buffer
    dirs <- fmap concat . forM names $ \n -> (\d -> [ buffer <> "/" <> n | d ]) <$> doesDirectoryExist (buffer <> "/" <> n)
    cSay cfg ("[" <> label <> "] " <> show (length dirs) <> " folder(s) to promote")
    pure dirs

sweepPartial :: Config -> String -> FilePath -> IO ()
sweepPartial cfg label library = do
  let partial = library <> "/.unidork-partial"
  there <- doesDirectoryExist partial
  when there $ do
    cSay cfg ("[" <> label <> "] sweeping crashed partial transfers: " <> partial)
    removeTree partial >>= either (\why -> cSay cfg ("[" <> label <> "] sweep failed: " <> why)) pure

-- | Movie folders from the buffer into the library. A folder the
-- library already has is left where it is.
moveMovies :: Bool -> Config -> Store -> Maybe String -> IO ()
moveMovies dry cfg store only = do
  there <- doesDirectoryExist (cBuffer cfg)
  if not there
    then cSay cfg ("buffer not found: " <> cBuffer cfg)
    else do
      when dry (cSay cfg "[move] DRY RUN: no files will be moved or deleted")
      folders <- toPromote cfg "move" (cBuffer cfg) only
      unless (dry || null folders) (sweepPartial cfg "move" (cLibrary cfg))
      forM_ folders $ \folder -> do
        let to = cLibrary cfg <> "/" <> baseOf folder
        cSay cfg ("MOVE: " <> baseOf folder)
        taken <- doesDirectoryExist to
        if taken
          then cSay cfg ("  abort: destination already exists in library: " <> to)
          else do
            names <- listed folder
            let videos = [ folder <> "/" <> n | n <- take 1 (filter (isVideo . T.pack) names) ]
            cSay cfg ("  " <> show (length videos) <> " video file(s)")
            checked <- mapM (verify store) videos
            let good = length [ () | (_, True, _) <- checked ]
            cSay cfg ("  identity verified: " <> show good <> "/" <> show (length checked))
            sameDev <- sameDevice folder (cLibrary cfg)
            if dry
              then do
                cSay cfg ("  DRY-RUN: would create new library folder at " <> to <> " via " <> (if sameDev then "atomic rename" else "rsync to partial then commit"))
                cSay cfg ("  DRY-RUN: would update " <> show good <> " by identity, " <> show (length checked - good) <> " by name")
              else do
                moved <- transfer cfg sameDev folder to (cLibrary cfg)
                when moved $ do
                  mapM_ (repoint cfg store folder to) checked
                  cSay cfg ("  promoted -> " <> to)

-- | Every video under a folder, however deep.
videosUnder :: FilePath -> IO [FilePath]
videosUnder dir = do
  names <- listed dir
  fmap concat . forM names $ \n -> do
    isDir <- doesDirectoryExist (dir <> "/" <> n)
    if isDir then videosUnder (dir <> "/" <> n) else pure [ dir <> "/" <> n | isVideo (T.pack n) ]

-- | One tree into another that is there already, entry by entry: a
-- folder the target lacks is moved whole, one it has is gone into, a
-- video the target already has is left where it is and said, and any
-- other file takes the place of the one there (uniDork:
-- Tv.Move.mergeTree).
mergeTree :: Config -> FilePath -> FilePath -> IO ()
mergeTree cfg from to = do
  _ <- tryIO (createDirectoryIfMissing True to)
  names <- listed from
  forM_ names $ \n -> do
    let a = from <> "/" <> n
        b = to <> "/" <> n
    isDir <- doesDirectoryExist a
    there <- doesDirectoryExist b
    exists <- doesPathExist b
    if isDir
      then if there then mergeTree cfg a b else tryIO (renameDirectory a b) >>= either (\why -> cSay cfg ("    merge dir failed: " <> n <> " " <> why)) pure
      else
        if exists && isVideo (T.pack n)
          then cSay cfg ("    skip (exists): " <> n)
          else tryIO (renameFile a b) >>= either (\why -> cSay cfg ("    file move failed: " <> n <> " " <> why)) pure
  void (tryIO (removeDirectory from))

-- | Show folders from the TV buffer into the TV library. A show the
-- library already has is merged into.
moveShows :: Bool -> Config -> Store -> Maybe String -> IO ()
moveShows dry cfg store only = do
  there <- doesDirectoryExist (cTvBuffer cfg)
  if not there
    then cSay cfg ("tv buffer not found: " <> cTvBuffer cfg)
    else do
      when dry (cSay cfg "[tv-move] DRY RUN: no files will be moved or deleted")
      folders <- toPromote cfg "tv-move" (cTvBuffer cfg) only
      unless (dry || null folders) (sweepPartial cfg "tv-move" (cTvLibrary cfg))
      forM_ folders $ \folder -> do
        let library = cTvLibrary cfg
            to = library <> "/" <> baseOf folder
        cSay cfg ("TV-MOVE: " <> baseOf folder)
        videos <- videosUnder folder
        cSay cfg ("  " <> show (length videos) <> " video file(s)")
        checked <- mapM (verify store) videos
        let good = length [ () | (_, True, _) <- checked ]
        cSay cfg ("  identity verified: " <> show good <> "/" <> show (length checked))
        sameDev <- sameDevice folder library
        merge <- doesDirectoryExist to
        if dry
          then do
            cSay cfg ("  DRY-RUN: would " <> (if merge then "merge into existing show folder" else "create new show folder") <> " at " <> to <> " via " <> (if merge then (if sameDev then "mergeTree" else "rsync into existing") else (if sameDev then "atomic rename" else "rsync to partial then commit")))
            cSay cfg ("  DRY-RUN: would update " <> show good <> " by identity, " <> show (length checked - good) <> " by name")
          else do
            moved <-
              if merge
                then
                  if sameDev
                    then cSay cfg "  merge: same-device, mergeTree" >> mergeTree cfg folder to >> pure True
                    else do
                      cSay cfg "  merge: cross-device, rsync into existing"
                      copied <- rsync cfg folder to
                      case copied of
                        Left why -> cSay cfg ("  abort: rsync failed: " <> why) >> pure False
                        Right () -> removeTree folder >>= either (\why -> cSay cfg ("  warn: cleanup failed: " <> why)) pure >> pure True
                else transfer cfg sameDev folder to library
            when moved $ do
              mapM_ (repoint cfg store folder to) checked
              cSay cfg ("  promoted -> " <> to)
