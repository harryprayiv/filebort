-- | The stages that work on the movie library itself: the index
-- (every library folder's NFO into library_movies), the versions (the
-- copies of one movie sorted into editions), and the version stamps
-- written into each movie.nfo.
--
-- Ported from uniDork: uniDork.batchedMain with Db.upsertWith
-- (movie-index), Versions.run (movie-versions) and Versions.stampNfos
-- (movie-nfo). The statements are uniDork's.
module Filebort.Library
  ( indexLibrary
  , buildVersions
  , stampNfos
  ) where

import Control.Exception (SomeException, try)
import Control.Monad (foldM, forM, forM_, unless, when)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.IORef
import Data.List (nubBy, sortOn)
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With, encodeUtf8)
import Data.Text.Encoding.Error (lenientDecode)
import Filebort.Index
import Filebort.Naming (isVideo)
import Filebort.Plan (baseOf, listed, probeFileSaying, tryIO)
import Filebort.Stages (Config (..), effectiveMtime, statOf)
import Filebort.Database (Store, command, commands, int, lead, n, optInt, query, s, statement, t, txt)
import Filebort.Database qualified as Store
import Filebort.Versions
import Filebort.VideoFacts
import System.Directory (doesDirectoryExist, doesFileExist, renameFile)

-- ---------------------------------------------------------------------
-- movie-index

-- | The folders of each library root.
collectFolders :: Config -> [FilePath] -> IO [FilePath]
collectFolders cfg roots = fmap concat . forM roots $ \root -> do
  names <- listed root
  cSay cfg ("scanning: " <> root <> " (" <> show (length names) <> " entries)")
  fmap concat . forM names $ \name -> do
    let path = root <> "/" <> name
    isDir <- doesDirectoryExist path
    pure [ path | isDir ]

claimOf :: FilePath -> Text
claimOf = fromMaybe "" . fChecksum . parseFolderName . T.pack . baseOf

-- | uniDork: Db.selectImportedCrcSql.
imported :: Store -> Text -> IO Bool
imported store claim
  | T.null claim = pure False
  | otherwise = not . null <$> query store [ t claim ] "SELECT crc32 FROM library_movies, _in WHERE folder_checksum = c1 AND crc32 IS NOT NULL"

videoOf :: FilePath -> IO (Maybe FilePath)
videoOf folder = do
  names <- listed folder
  pure (case filter (isVideo . T.pack) names of v : _ -> Just (folder <> "/" <> v); [] -> Nothing)

child :: Store -> Text -> ByteString -> ByteString -> ByteString -> [[Maybe ByteString]] -> IO ()
child store csum table columns select rows = do
  command store [ t csum ] ("DELETE FROM " <> table <> " USING _in WHERE folder_checksum = c1")
  commands store rows ("INSERT INTO " <> table <> " (folder_checksum, " <> columns <> ") SELECT c1, " <> select <> " FROM _in ON CONFLICT DO NOTHING")

-- | uniDork: Db.upsertWith. The movie's row and every child table of
-- it, replaced together.
saveMovie :: Config -> Store -> Text -> FilePath -> FilePath -> Maybe FilePath -> Maybe (Text, Integer, Integer) -> LibraryMovie -> IO ()
saveMovie cfg store csum folder nfo video verified m = Store.atomically store $ do
  cSay cfg ("upserting: " <> T.unpack (lKodi m) <> " (" <> T.unpack csum <> ")")
  let meta = parseFolderName (T.pack (baseOf folder))
      v = lVideo m
      crc = (\(c, _, _) -> c) <$> verified
      size = (\(_, z, _) -> z) <$> verified
      runtime = (\(_, _, r) -> r) <$> verified
  command
    store
    [ t (lKodi m), crc >>= t, size >>= n, lImdb m >>= t, lTmdb m >>= t, lTvdb m >>= t, t (lTitle m), t (lOriginal m), t (lSort m), lCollection m >>= t
    , lYear m >>= n, n (lRating m), n (lVotes m), t (lMpaa m), lRuntime m >>= n, t (lPlot m), t (lTagline m), s folder, s nfo, video >>= s
    ]
    "CREATE TEMPORARY TABLE IF NOT EXISTS _movie (LIKE _in)"
  statement store "TRUNCATE _movie"
  statement store "INSERT INTO _movie SELECT * FROM _in"
  command
    store
    [ t csum, fSize meta >>= t, fResolution meta >>= t, fCodec meta >>= t, fBitDepth meta >>= n, fRuntimeMin meta >>= n, runtime >>= n ]
    "INSERT INTO library_movies (kodi_id, crc32, size_bytes, imdb_id, tmdb_id, tvdb_id, title, original_title, sort_title, collection, year, rating, votes, mpaa, runtime, plot, tagline, folder_path, nfo_path, video_file_path, file_size_bytes, folder_checksum, parsed_size_str, parsed_resolution, parsed_codec, parsed_bit_depth, parsed_runtime_min, actual_runtime_sec) SELECT a.c1, a.c2, a.c3::bigint, a.c4, a.c5, a.c6, a.c7, a.c8, a.c9, a.c10, a.c11::integer, a.c12::double precision, a.c13::integer, a.c14, a.c15::integer, a.c16, a.c17, a.c18, a.c19, a.c20, NULL, b.c1, b.c2, b.c3, b.c4, b.c5::integer, b.c6::integer, b.c7::integer FROM _movie a, _in b ON CONFLICT (folder_checksum) DO UPDATE SET kodi_id = EXCLUDED.kodi_id, crc32 = EXCLUDED.crc32, size_bytes = EXCLUDED.size_bytes, imdb_id = EXCLUDED.imdb_id, tmdb_id = EXCLUDED.tmdb_id, tvdb_id = EXCLUDED.tvdb_id, title = EXCLUDED.title, original_title = EXCLUDED.original_title, sort_title = EXCLUDED.sort_title, collection = EXCLUDED.collection, year = EXCLUDED.year, rating = EXCLUDED.rating, votes = EXCLUDED.votes, mpaa = EXCLUDED.mpaa, runtime = EXCLUDED.runtime, plot = EXCLUDED.plot, tagline = EXCLUDED.tagline, folder_path = EXCLUDED.folder_path, nfo_path = EXCLUDED.nfo_path, video_file_path = EXCLUDED.video_file_path, file_size_bytes = EXCLUDED.file_size_bytes, parsed_size_str = EXCLUDED.parsed_size_str, parsed_resolution = EXCLUDED.parsed_resolution, parsed_codec = EXCLUDED.parsed_codec, parsed_bit_depth = EXCLUDED.parsed_bit_depth, parsed_runtime_min = EXCLUDED.parsed_runtime_min, actual_runtime_sec = EXCLUDED.actual_runtime_sec, imported_at = NOW()"
  let c = t csum
      pairs = map (\x -> [ c, t x ])
  child store csum "movie_video_streams" "codec, aspect, width, height" "c2, c3::double precision, c4::integer, c5::integer" [ [ c, t (stCodec v), n (stAspect v), n (stWidth v), n (stHeight v) ] ]
  child store csum "movie_audio_tracks" "track_order, codec, language, channels" "c2::integer, c3, c4, c5::integer" [ [ c, n i, t codec, t lang, n ch ] | (i, (codec, lang, ch)) <- zip [ 0 :: Int .. ] (lAudios m) ]
  child store csum "movie_subtitles" "track_order, language" "c2::integer, c3" [ [ c, n i, t lang ] | (i, lang) <- zip [ 0 :: Int .. ] (lSubtitles m) ]
  child store csum "movie_actors" "sort_order, name, role" "c2::integer, c3, c4" [ [ c, n i, t name, t role ] | (i, (name, role)) <- zip [ 0 :: Int .. ] (lActors m) ]
  child store csum "movie_genres" "genre" "c2" (pairs (lGenres m))
  child store csum "movie_tags" "tag" "c2" (pairs (lTags m))
  child store csum "movie_countries" "country" "c2" (pairs (lCountries m))
  child store csum "movie_studios" "studio" "c2" (pairs (lStudios m))
  child store csum "movie_directors" "director" "c2" (pairs (lDirectors m))
  child store csum "movie_credits" "credit" "c2" (pairs (lCredits m))

-- | One library folder: its NFO read, its video probed and checked
-- against the checksum in the folder's name, and all of it saved.
indexFolder :: Bool -> Config -> Store -> FilePath -> IO ()
indexFolder force cfg store folder = do
  let claim = claimOf folder
  skip <- if force then pure False else imported store claim
  if skip
    then cSay cfg ("  skip (already imported): " <> T.unpack claim)
    else do
      names <- listed folder
      case findFirstNfo names of
        Nothing -> cSay cfg ("  no nfo: " <> folder)
        Just nfoName -> do
          let nfo = folder <> "/" <> nfoName
          doc <- tryIO (BS.readFile nfo)
          case either (const Nothing) (readLibraryMovie . decodeUtf8With lenientDecode) doc of
            Nothing -> cSay cfg ("  NFO PARSE FAILED (" <> nfoName <> "): not a well-formed <movie>") >> cSay cfg ("  no nfo: " <> folder)
            Just m
              -- library_movies is keyed by the checksum in the
              -- folder's name; uniDork's insert fails for a folder
              -- with none and the folder is passed over
              | T.null claim -> cSay cfg ("  no ~CHECKSUM in the folder's name, not indexed: " <> folder)
              | otherwise -> do
                  video <- videoOf folder
                  probed <- maybe (pure (Left "no video")) (probeFileSaying (cSay cfg) (cFfprobe cfg)) video
                  case (video, probed) of
                    (Just path, Right p) -> do
                      Store.upsertMovieFile store path (T.pack (baseOf path)) (Nothing, Nothing, Nothing) "library" p
                      mtime <- maybe (pure 0) (effectiveMtime path . fst) =<< statOf path
                      Store.upsertProbeCache store path mtime p
                      when (pCrc p /= claim) $ cSay cfg ("  CRC MISMATCH: folder claims ~" <> T.unpack claim <> " but bytes hash to ~" <> T.unpack (pCrc p) <> " (corrected in-place)")
                      saveMovie cfg store claim folder nfo video (Just (pCrc p, pSize p, durationSeconds (pDuration p))) m
                    _ -> do
                      cSay cfg ("  WARN: no probe for " <> T.unpack claim)
                      saveMovie cfg store claim folder nfo video Nothing m

-- | uniDork: movie-index. The roots are the lines of the file
-- FILEBORT_PATH_CONFIG names, as with uniDork.
indexLibrary :: Bool -> Config -> Store -> [FilePath] -> IO ()
indexLibrary force cfg store roots = do
  cSay cfg "[index] listing library roots"
  folders <- collectFolders cfg roots
  cSay cfg ("[index] " <> show (length folders) <> " folder(s) on disk")
  fresh <- if force then pure folders else fmap concat (forM folders (\f -> (\known -> [ f | not known ]) <$> imported store (claimOf f)))
  cSay cfg ("[index] " <> show (length folders - length fresh) <> " skipped by folder tag (no filesystem access), " <> show (length fresh) <> " to examine")
  split <- forM fresh (\f -> (,) f <$> videoOf f)
  let withVideo = [ (f, v) | (f, Just v) <- split ]
      without = [ f | (f, Nothing) <- split ]
  sized <- fmap concat . forM withVideo $ \(f, v) -> do
    st <- statOf v
    case st of
      Nothing -> pure [ (0, f) ]
      Just (mtime, size)
        | force -> pure [ (size, f) ]
        | otherwise -> do
            eff <- effectiveMtime v mtime
            known <- Store.freshProbe store v eff size
            pure [ (size, f) | not known ]
  cSay cfg ("[index] " <> show (length withVideo) <> " with video, " <> show (length sized) <> " changed since last index, " <> show (length without) <> " without video (always examined)")
  let work = sortOn fst sized <> map ((,) 0) without
      total = sum (map fst work)
  if null work
    then cSay cfg "[index] nothing to do"
    else do
      cSay cfg ("[index] plan: " <> T.unpack (gigabytes total) <> " to hash")
      done <- newIORef (0 :: Int, 0 :: Integer)
      forM_ work $ \(bytes, folder) -> do
        r <- try (indexFolder force cfg store folder)
        case r of
          Left (e :: SomeException) -> cSay cfg ("  FAILED: " <> folder <> " (" <> show e <> ")")
          Right () -> pure ()
        modifyIORef' done (\(a, b) -> (a + 1, b + bytes))
        (a, b) <- readIORef done
        cSay cfg ("[index] folders " <> show a <> "/" <> show (length work) <> ", " <> T.unpack (gigabytes b) <> " of " <> T.unpack (gigabytes total))
      cSay cfg "[index] done"

-- ---------------------------------------------------------------------
-- movie-versions

-- | uniDork: Versions.run. Every movie with more than one copy in the
-- library has its editions and versions worked out again.
buildVersions :: Config -> Store -> IO ()
buildVersions cfg store = do
  tmdbs <- map (txt . lead) <$> query store [] "SELECT lm.tmdb_id FROM library_movies lm JOIN files f ON f.crc32 = lm.crc32 WHERE lm.tmdb_id IS NOT NULL AND f.probe_json IS NOT NULL GROUP BY lm.tmdb_id HAVING COUNT(*) > 1 ORDER BY lm.tmdb_id"
  cSay cfg ("[versions] " <> show (length tmdbs) <> " tmdb group(s) with multiple copies")
  statement store "DELETE FROM movie_editions"
  forM_ tmdbs $ \tmdb -> do
    command store [ t tmdb ] "DELETE FROM movie_editions USING _in WHERE tmdb_id = c1"
    rows <- query store [ t tmdb ] "SELECT lm.folder_checksum, f.probe_json, f.original_name FROM library_movies lm JOIN files f ON f.crc32 = lm.crc32, _in WHERE lm.tmdb_id = c1 AND f.probe_json IS NOT NULL"
    let facts = mapMaybe (\case [ fc, Just pj, name ] -> either (const Nothing) (Just . factsFromProbe (txt fc) (txt name)) (probedFromJson pj); _ -> Nothing) rows
    when (length facts > 1) $ do
      canon <- query store [ t tmdb ] "SELECT m.runtime_min FROM movies m, _in WHERE m.tmdb_id = CAST(NULLIF(c1, '') AS INTEGER) AND m.runtime_min IS NOT NULL"
      let canonical = case canon of (v : _) : _ -> optInt v; _ -> Nothing
      -- Two cuts whose lengths round to the same minute have the same
      -- key. uniDork's second insert fails on it and that edition is
      -- left out with its versions; the same is done here.
      forM_ (nubBy (\a b -> eKey a == eKey b) (analyze canonical facts)) $ \e -> do
        command store [ t tmdb, t (eKey e), t (eLabel e), n (eRuntimeSec e), bool (eStandard e) ] "INSERT INTO movie_editions (tmdb_id, edition_key, label, runtime_sec, is_standard) SELECT c1, c2, c3, c4::integer, c5::boolean FROM _in ON CONFLICT (tmdb_id, edition_key) DO NOTHING"
        commands
          store
          [ [ t tmdb, t (eKey e), t (mFolderChecksum (aFacts a)), t (mCrc (aFacts a)), n (aScore a), t (aVersionLabel a), bool (aDefault a) ] | a <- eMembers e ]
          "INSERT INTO movie_versions (edition_id, folder_checksum, crc32, score, version_label, is_default) SELECT me.edition_id, c3, c4, c5::bigint, c6, c7::boolean FROM _in JOIN movie_editions me ON me.tmdb_id = c1 AND me.edition_key = c2 ON CONFLICT (edition_id, folder_checksum) DO NOTHING"
  cSay cfg "[versions] done"
  where
    bool b = Just (if b then "t" else "f")

-- ---------------------------------------------------------------------
-- movie-nfo

-- | uniDork: Versions.stampNfos. Every library NFO gets the stamp its
-- movie's versions call for, and loses one it should no longer have.
stampNfos :: Bool -> Config -> Store -> IO ()
stampNfos dry cfg store = do
  rows <- query store [] "SELECT lm.tmdb_id, mv.folder_checksum, me.label, mv.version_label, CASE WHEN mv.is_default THEN 1 ELSE 0 END FROM movie_versions mv JOIN movie_editions me ON me.edition_id = mv.edition_id JOIN library_movies lm ON lm.folder_checksum = mv.folder_checksum WHERE lm.nfo_path IS NOT NULL ORDER BY lm.tmdb_id, me.label, mv.score DESC"
  let desired = labelsFor [ StampRow (txt a) (txt b) (txt c) (txt d) (int e == 1) | [ a, b, c, d, e ] <- rows ]
  cSay cfg ("[versions-nfo] " <> show (length desired) <> " folder(s) carry version stamps")
  let loop lastCk checked changed = do
        chunk <- query store [ t lastCk ] "SELECT lm.folder_checksum, lm.nfo_path FROM library_movies lm, _in WHERE lm.nfo_path IS NOT NULL AND lm.folder_checksum > c1 ORDER BY lm.folder_checksum LIMIT 400"
        case chunk of
          [] -> pure (checked :: Int, changed :: Int)
          _ -> do
            c <- foldM (\acc row -> case row of [ ck, path ] -> (acc +) <$> patch (lookup (txt ck) desired) (T.unpack (txt path)); _ -> pure acc) 0 chunk
            loop (txt (lead (last chunk))) (checked + length chunk) (changed + c)
  (checked, changed) <- loop "" 0 0
  cSay cfg ("[versions-nfo] checked " <> show checked <> " nfo(s), " <> (if dry then "would update" else "updated") <> " " <> show changed)
  where
    patch stamp path = do
      there <- doesFileExist path
      if not there
        then 0 <$ unless (stamp == Nothing) (cSay cfg ("  [versions-nfo] missing nfo, skipped: " <> path))
        else do
          read' <- tryIO (BS.readFile path)
          case read' of
            Left why -> 0 <$ cSay cfg ("  [versions-nfo] read failed, skipped: " <> path <> " (" <> why <> ")")
            Right bytes -> do
              let orig = decodeUtf8With lenientDecode bytes
                  wanted = applyStamp stamp orig
              if stamp /= Nothing && not ("</movie>" `T.isInfixOf` orig)
                then 0 <$ cSay cfg ("  [versions-nfo] no </movie> tag, skipped: " <> path)
                else
                  if wanted == orig
                    then pure 0
                    else
                      if dry
                        then 1 <$ cSay cfg ("  would update: " <> path)
                        else do
                          w <- tryIO (BS.writeFile (path <> ".filebort-tmp") (encodeUtf8 wanted) >> renameFile (path <> ".filebort-tmp") path)
                          case w of
                            Left why -> 0 <$ cSay cfg ("  [versions-nfo] WRITE FAILED: " <> path <> " (" <> why <> ")")
                            Right () -> 1 <$ cSay cfg ("  updated: " <> path)
