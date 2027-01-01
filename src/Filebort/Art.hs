-- | Artwork beside the library's folders: poster.jpg, fanart.jpg,
-- clearlogo.png for movies and shows, banner.jpg for shows; and the
-- inventory of what is there.
--
-- Ported from uniDork's Art namespace (movie-artwork, tv-artwork,
-- artwork-scan). Posters and backdrops come from the TMDB details
-- already kept in the database, logos from TMDB's images, banners
-- from fanart.tv by TVDB id. A file already there is never fetched
-- again.
module Filebort.Art
  ( parseKinds
  , pickLogo
  , pickBanner
  , pairOf
  , destFor
  , extractNfoTmdbId
  , offersFrom
  , offers
  , setPicture
  , pictureName
  , movieArtwork
  , tvArtwork
  , scanArtwork
  ) where

import Control.Monad (forM, forM_, unless, when)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.Char (isDigit)
import Data.IORef
import Data.List (find, nub, partition)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import Filebort.Fetch
import Filebort.Plan (listed, tryIO)
import Filebort.Stages (Config (..))
import Filebort.Database (Store, command, commands, lead, query, s, statement, t, txt)
import Filebort.Tmdb (movieUrl)
import Nixtune.Catalog.Json (Value (..))
import Nixtune.Catalog.Json qualified as Json
import Data.Time.Clock.POSIX (getPOSIXTime)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesPathExist, renameFile)

validMovieKinds, validTvKinds :: [Text]
validMovieKinds = [ "poster", "fanart", "logo" ]
validTvKinds = [ "poster", "fanart", "logo", "banner" ]

-- | "poster, Fanart,clearlogo" is poster, fanart, logo.
parseKinds :: Text -> [Text]
parseKinds = filter (not . T.null) . nub . map (norm . T.toLower . T.strip) . T.splitOn ","
  where
    norm k = if k == "clearlogo" then "logo" else k

destFor :: FilePath -> Text -> FilePath
destFor folder = \case
  "poster" -> folder <> "/poster.jpg"
  "fanart" -> folder <> "/fanart.jpg"
  "logo" -> folder <> "/clearlogo.png"
  "banner" -> folder <> "/banner.jpg"
  kind -> folder <> "/" <> T.unpack kind <> ".jpg"

str :: ByteString -> Value -> Maybe Text
str key v = decodeUtf8With lenientDecode <$> (Json.at [ key ] v >>= Json.text)

list :: ByteString -> Value -> [Value]
list key v = case Json.at [ key ] v of
  Just (Array xs) -> xs
  _ -> []

-- | The poster and the backdrop of a TMDB details body.
pairOf :: ByteString -> (Maybe Text, Maybe Text)
pairOf body = case Json.parse body of
  Just v -> (nonEmpty (str "poster_path" v), nonEmpty (str "backdrop_path" v))
  Nothing -> (Nothing, Nothing)
  where
    nonEmpty = \case
      Just p | not (T.null p) -> Just p
      _ -> Nothing

-- | A PNG logo: an English one, else one with no language, else the
-- first.
pickLogo :: [(Text, Text)] -> Maybe Text
pickLogo entries = fst <$> (maybe (maybe (case pngs of e : _ -> Just e; [] -> Nothing) Just (find ((== "") . snd) pngs)) Just (find ((== "en") . snd) pngs))
  where
    pngs = filter ((".png" `T.isInfixOf`) . fst) entries

logosFrom :: ByteString -> Maybe [(Text, Text)]
logosFrom body = Json.parse body >>= \v -> mapM (\l -> (,) <$> str "file_path" l <*> Just (fromMaybe "" (str "iso_639_1" l))) (list "logos" v)

-- | The banner of a fanart.tv answer: an English one, else the first.
pickBanner :: ByteString -> Maybe Text
pickBanner body = do
  v <- Json.parse body
  entries <- mapM (\b -> (,) <$> str "url" b <*> Just (fromMaybe "" (str "lang" b))) (list "tvbanner" v)
  fst <$> maybe (case entries of e : _ -> Just e; [] -> Nothing) Just (find ((== "en") . snd) entries)

-- | The TMDB id of a tvshow.nfo, read the way uniDork's artwork stage
-- reads it: the text of the first element carrying type="tmdb".
extractNfoTmdbId :: Text -> Maybe Int
extractNfoTmdbId nfo = case T.breakOn "type=\"tmdb\"" nfo of
  (_, rest) | not (T.null rest), (_, gt) <- T.breakOn ">" rest, not (T.null gt), (inner, lt) <- T.breakOn "<" (T.drop 1 gt), not (T.null lt) -> nat (T.strip inner)
  _ -> Nothing

nat :: Text -> Maybe Int
nat x = if not (T.null x) && T.all isDigit x && T.length x < 18 then Just (read (T.unpack x)) else Nothing

tmdbImg :: Text -> Text
tmdbImg p = "https://image.tmdb.org/t/p/original" <> p

bearer :: Text -> [Text]
bearer tok = [ "Authorization: Bearer " <> tok ]

-- | What TMDB has of one kind of picture for a title, from its images
-- answer: the picture's path there, its width, its height and its
-- language, in TMDB's own order, which is by votes.
offersFrom :: Text -> ByteString -> [(Text, Int, Int, Text)]
offersFrom kind body = case Json.parse body of
  Nothing -> []
  Just v -> [ (path, size "width" p, size "height" p, fromMaybe "" (str "iso_639_1" p)) | p <- list key v, Just path <- [ str "file_path" p ], fits path ]
  where
    key = case kind of
      "fanart" -> "backdrops"
      "logo" -> "logos"
      _ -> "posters"
    size name p = maybe 0 round (Json.at [ name ] p >>= Json.number) :: Int
    -- a logo is kept as clearlogo.png, so only a PNG will do
    fits path = if kind == "logo" then ".png" `T.isSuffixOf` path else ".jpg" `T.isSuffixOf` path

-- | Ask TMDB for a title's pictures of one kind. `seg` is "movie" or
-- "tv".
offers :: Net -> Text -> Int -> Text -> IO (Either String [(Text, Int, Int, Text)])
offers net seg ident kind = case nTmdbToken net of
  Nothing -> pure (Left "no TMDB key readable")
  Just tok -> do
    pause (nTmdbThrottleMs net)
    fmap (offersFrom kind) <$> get net (bearer tok) ("https://api.themoviedb.org/3/" <> seg <> "/" <> T.pack (show ident) <> "/images")

-- | The file a kind of picture is kept as, without its folder.
pictureName :: Text -> Maybe FilePath
pictureName kind = if kind `elem` [ "poster", "fanart", "logo" ] then Just (drop 1 (destFor "" kind)) else Nothing

-- | Put one of TMDB's pictures in a title's folder as its poster,
-- fanart or logo. `path` is the picture's path at TMDB, "/abc.jpg".
-- The picture that was there is moved into ".filebort-art" in the
-- same folder, under the time and its name, and is not deleted.
setPicture :: Net -> FilePath -> Text -> Text -> IO (Either String FilePath)
setPicture net folder kind path = case pictureName kind of
  Nothing -> pure (Left "a kind is poster, fanart or logo")
  Just name
    | not wellFormed -> pure (Left "that is not a picture's path at TMDB")
    | otherwise -> do
        let dest = folder <> "/" <> name
        got <- get net [] (tmdbImg path)
        case got of
          Left why -> pure (Left ("TMDB's picture could not be had: " <> why))
          Right bytes
            | BS.length bytes < 1000 -> pure (Left "TMDB's picture came empty")
            | otherwise -> tryIO $ do
                BS.writeFile (dest <> ".part") bytes
                there <- doesPathExist dest
                when there $ do
                  now <- round <$> getPOSIXTime :: IO Int
                  createDirectoryIfMissing True (folder <> "/.filebort-art")
                  renameFile dest (folder <> "/.filebort-art/" <> show now <> "-" <> name)
                renameFile (dest <> ".part") dest
                pure dest
  where
    wellFormed = "/" `T.isPrefixOf` path && T.length path < 80 && T.all (\c -> c `elem` ([ 'a' .. 'z' ] <> [ 'A' .. 'Z' ] <> [ '0' .. '9' ] <> "._")) (T.drop 1 path) && not (".." `T.isInfixOf` path) && (if kind == "logo" then ".png" else ".jpg") `T.isSuffixOf` path

logoUrl :: Net -> Text -> Text -> IO (Maybe Text)
logoUrl net seg tmdb = case nTmdbToken net of
  Nothing -> pure Nothing
  Just tok -> do
    pause (nTmdbThrottleMs net)
    got <- get net (bearer tok) ("https://api.themoviedb.org/3/" <> seg <> "/" <> tmdb <> "/images?include_image_language=en,null")
    pure (either (const Nothing) (\b -> logosFrom b >>= pickLogo) got >>= Just . tmdbImg)

ensureSchema :: Store -> IO ()
ensureSchema store = do
  statement store "CREATE TABLE IF NOT EXISTS artwork_log (scope TEXT NOT NULL, item_key TEXT NOT NULL, kind TEXT NOT NULL, path TEXT NOT NULL, fetched_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), PRIMARY KEY (scope, item_key, kind))"
  statement store "ALTER TABLE artwork_log ADD COLUMN IF NOT EXISTS origin TEXT NOT NULL DEFAULT 'fetched'"

logArt :: Store -> [(Text, Text, Text, FilePath)] -> IO ()
logArt store rows = commands store [ [ t a, t b, t c, s d ] | (a, b, c, d) <- rows ] "INSERT INTO artwork_log (scope, item_key, kind, path) SELECT c1, c2, c3, c4 FROM _in ON CONFLICT (scope, item_key, kind) DO UPDATE SET path = EXCLUDED.path, fetched_at = NOW()"

data Stats = Stats { done, skipped, failed :: !Int }

-- | One kind for one folder: skipped when the file is there, else
-- fetched from the URL `find'` gives. True when a file was written.
step :: Bool -> Config -> Net -> IORef Stats -> String -> FilePath -> Text -> IO (Maybe Text) -> Int -> IO Bool
step dry cfg net stats label folder kind find' throttle = do
  let dest = destFor folder kind
      count f = modifyIORef' stats f
  there <- doesPathExist dest
  if there
    then False <$ count (\x -> x { skipped = skipped x + 1 })
    else do
      url <- find'
      case url of
        Nothing -> False <$ (cSay cfg ("  [" <> label <> "] no " <> T.unpack kind <> ": " <> folder) >> count (\x -> x { failed = failed x + 1 }))
        Just _ | dry -> False <$ (cSay cfg ("  would fetch " <> T.unpack kind <> ": " <> folder) >> count (\x -> x { done = done x + 1 }))
        Just u -> do
          got <- download net u dest
          case got of
            Right () -> True <$ (cSay cfg ("  " <> T.unpack kind <> ": " <> folder) >> pause throttle >> count (\x -> x { done = done x + 1 }))
            Left why -> False <$ (cSay cfg ("  [" <> label <> "] " <> T.unpack kind <> " FAILED: " <> folder <> " (" <> why <> ")") >> count (\x -> x { failed = failed x + 1 }))

kindsOf :: Config -> String -> String -> [Text] -> [Text] -> IO [Text]
kindsOf cfg label setting valid raw = do
  let (good, bad) = partition (`elem` valid) raw
  forM_ bad (\k -> cSay cfg ("[" <> label <> "] unsupported " <> (if label == "artwork" then "movie" else "tv") <> " kind ignored: " <> T.unpack k))
  when (null good) (cSay cfg ("[" <> label <> "] no valid kinds configured (" <> setting <> "); nothing to do"))
  pure good

summary :: Bool -> Config -> String -> IORef Stats -> IO ()
summary dry cfg label stats = readIORef stats >>= \x -> cSay cfg ("[" <> label <> "] " <> (if dry then "would fetch" else "fetched") <> " " <> show (done x) <> ", skipped " <> show (skipped x) <> ", failed " <> show (failed x))

-- | uniDork: Art.movies (movie-artwork).
movieArtwork :: Bool -> Config -> Net -> Store -> IO ()
movieArtwork dry cfg net store = do
  kinds <- kindsOf cfg "artwork" "FILEBORT_ART_MOVIES" validMovieKinds (nArtMovies net)
  unless (null kinds) $ do
    ensureSchema store
    cSay cfg ("[artwork] kinds: " <> T.unpack (T.intercalate ", " kinds))
    when (nTmdbToken net == Nothing) (cSay cfg "[artwork] no tmdb token; cached details only, no logo or fallback fetches")
    stats <- newIORef (Stats 0 0 0)
    let loop lastCk = do
          rows <- query store [ s (cLibrary cfg), t lastCk ] "SELECT lm.folder_checksum, lm.folder_path, lm.tmdb_id, COALESCE(m.details_json, '') FROM library_movies lm LEFT JOIN movies m ON m.tmdb_id::text = lm.tmdb_id, _in WHERE lm.folder_path IS NOT NULL AND lm.tmdb_id IS NOT NULL AND lm.folder_path LIKE c1 || '/%' AND lm.folder_checksum > c2 ORDER BY lm.folder_checksum LIMIT 400"
          unless (null rows) $ do
            logs <- fmap concat . forM rows $ \case
              [ ck, folder', tmdb', cached ] -> do
                let folder = T.unpack (txt folder')
                    tmdb = txt tmdb'
                isDir <- doesDirectoryExist folder
                if not isDir
                  then [] <$ modifyIORef' stats (\x -> x { skipped = skipped x + 1 })
                  else do
                    pair <-
                      if any (`elem` [ "poster", "fanart" ]) kinds
                        then case pairOf (fromMaybe "" cached) of
                          (Nothing, Nothing) | Just tok <- nTmdbToken net, Just tid <- nat tmdb -> do
                            pause (nTmdbThrottleMs net)
                            either (const (Nothing, Nothing)) pairOf <$> get net (bearer tok) (T.pack (movieUrl tid))
                          known -> pure known
                        else pure (Nothing, Nothing)
                    fmap concat . forM kinds $ \kind -> do
                      let url = case kind of
                            "poster" -> pure (tmdbImg <$> fst pair)
                            "fanart" -> pure (tmdbImg <$> snd pair)
                            "logo" -> logoUrl net "movie" tmdb
                            _ -> pure Nothing
                      wrote <- step dry cfg net stats "artwork" folder kind url (nTmdbThrottleMs net)
                      pure [ ("movie", txt ck, kind, destFor folder kind) | wrote ]
              _ -> pure []
            unless dry (logArt store logs)
            loop (txt (lead (last rows)))
    loop ""
    summary dry cfg "artwork" stats

-- | The show folders of the TV library with a tvshow.nfo that names a
-- TMDB id.
showRoots :: Config -> IO [(FilePath, Int)]
showRoots cfg = do
  names <- listed (cTvLibrary cfg)
  fmap concat . forM (filter ((/= ".") . take 1) names) $ \name -> do
    let dir = cTvLibrary cfg <> "/" <> name
    nfo <- tryIO (BS.readFile (dir <> "/tvshow.nfo"))
    pure [ (dir, sid) | Right bytes <- [ nfo ], Just sid <- [ extractNfoTmdbId (decodeUtf8With lenientDecode bytes) ] ]

-- | uniDork: Art.tvBanners (tv-artwork). A TVDB id found on the way
-- is written to the show's row, so the next run does not ask again.
tvArtwork :: Bool -> Config -> Net -> Store -> IO ()
tvArtwork dry cfg net store = do
  kinds <- kindsOf cfg "tv-artwork" "FILEBORT_ART_TV" validTvKinds (nArtTv net)
  unless (null kinds) $ do
    ensureSchema store
    cSay cfg ("[tv-artwork] kinds: " <> T.unpack (T.intercalate ", " kinds))
    when ("banner" `elem` kinds && nFanartToken net == Nothing) (cSay cfg "[tv-artwork] banner requested but no fanart.tv key (FILEBORT_TOKEN_FANART); banners will fail")
    roots <- showRoots cfg
    cSay cfg ("[tv-artwork] " <> show (length roots) <> " show folder(s)")
    meta <- query store [] "SELECT tmdb_show_id::text, COALESCE(tvdb_id, ''), details_json FROM shows"
    stats <- newIORef (Stats 0 0 0)
    healed <- newIORef []
    logs <- fmap concat . forM roots $ \(dir, sid) -> do
      let sidT = T.pack (show sid)
          (known, details) = case [ (txt b, fromMaybe "" c) | [ a, b, c ] <- meta, txt a == sidT ] of
            x : _ -> x
            [] -> ("", "")
          pair = if any (`elem` [ "poster", "fanart" ]) kinds then pairOf details else (Nothing, Nothing)
          tvdb
            | not (T.null known) = pure (Just known)
            | Just tok <- nTmdbToken net = do
                pause (nTmdbThrottleMs net)
                got <- get net (bearer tok) ("https://api.themoviedb.org/3/tv/" <> sidT <> "/external_ids")
                pure (either (const Nothing) (\b -> Json.parse b >>= Json.at [ "tvdb_id" ] >>= Json.number) got >>= \d -> if d > 0 then Just (T.pack (show (round d :: Integer))) else Nothing)
            | otherwise = pure Nothing
          banner = case nFanartToken net of
            Nothing -> pure Nothing
            Just key -> do
              found <- tvdb
              case found of
                Nothing -> pure Nothing
                Just tv -> do
                  when (T.null known) (modifyIORef' healed ((sidT, tv) :))
                  pause (nFanartThrottleMs net)
                  either (const Nothing) pickBanner <$> get net [] ("https://webservice.fanart.tv/v3/tv/" <> tv <> "?api_key=" <> key)
      fmap concat . forM kinds $ \kind -> do
        let url = case kind of
              "poster" -> pure (tmdbImg <$> fst pair)
              "fanart" -> pure (tmdbImg <$> snd pair)
              "logo" -> logoUrl net "tv" sidT
              "banner" -> banner
              _ -> pure Nothing
        wrote <- step dry cfg net stats "tv-artwork" dir kind url 0
        pure [ ("tv", sidT, kind, destFor dir kind) | wrote ]
    unless dry $ do
      logArt store logs
      found <- nub <$> readIORef healed
      forM_ found (\(sid, tv) -> command store [ t tv, t sid ] "UPDATE shows SET tvdb_id = c1 FROM _in WHERE tmdb_show_id::text = c2")
    summary dry cfg "tv-artwork" stats

-- | uniDork: Art.scanAll (artwork-scan). artwork_log made to say what
-- is on disk: a row for each file there, none for one that is not.
scanArtwork :: Config -> Store -> IO ()
scanArtwork cfg store = do
  ensureSchema store
  let apply scope kinds items = do
        found <- fmap concat . forM items $ \(key, folder) -> forM kinds $ \kind -> (,) (key, kind, destFor folder kind) <$> doesPathExist (destFor folder kind)
        commands store [ [ t scope, t k, t kind, s dest ] | ((k, kind, dest), True) <- found ] "INSERT INTO artwork_log (scope, item_key, kind, path, origin) SELECT c1, c2, c3, c4, 'scan' FROM _in ON CONFLICT (scope, item_key, kind) DO UPDATE SET path = EXCLUDED.path, fetched_at = NOW()"
        commands store [ [ t scope, t k, t kind ] | ((k, kind, _), False) <- found ] "DELETE FROM artwork_log a USING _in WHERE a.scope = c1 AND a.item_key = c2 AND a.kind = c3"
      loop lastCk count = do
        rows <- query store [ s (cLibrary cfg), t lastCk ] "SELECT lm.folder_checksum, lm.folder_path FROM library_movies lm, _in WHERE lm.folder_path IS NOT NULL AND lm.folder_path LIKE c1 || '/%' AND lm.folder_checksum > c2 ORDER BY lm.folder_checksum LIMIT 400"
        case rows of
          [] -> pure (count :: Int)
          _ -> apply "movie" validMovieKinds [ (txt ck, T.unpack (txt f)) | [ ck, f ] <- rows ] >> loop (txt (lead (last rows))) (count + length rows)
  movies <- loop "" 0
  roots <- showRoots cfg
  apply "tv" validTvKinds [ (T.pack (show sid), dir) | (dir, sid) <- roots ]
  cSay cfg ("[artwork-scan] inventoried " <> show movies <> " movie folder(s), " <> show (length roots) <> " show(s); query artwork_log for coverage")
