-- | The subtitles of the whole library, looked at and, where one is
-- missing, fetched and checked before it is kept.
--
-- Not uniDork's, whose movie-subs looked at the movies in the buffer
-- and at no episode. .inference/filebort.allium: SubtitleAudit,
-- SubtitleFetch.
--
-- `audit` writes the table subtitle_audit and no file. `fetch` reads
-- that table and writes subtitle files beside videos.
module Filebort.SubAudit
  ( State (..)
  , Found (..)
  , stateText
  , besideOf
  , judged
  , audit
  , fetch
  ) where

import Control.Monad (foldM, forM, forM_, unless, when)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as B
import Data.IORef
import Data.List (find)
import Data.Maybe (fromMaybe, isJust)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import Data.Text.Read qualified as R
import Filebort.Database (Store, command, commands, int, lead, n, query, statement, t, txt)
import Filebort.Fetch
import Filebort.LocalSubs (aliasesOf, detectLang, isSubtitleFile, normLang)
import Filebort.Naming (basenameNoExt)
import Filebort.Plan (baseOf, listed, parentOf, tryIO)
import Filebort.Stages (Config (..))
import Filebort.SubCheck
import Filebort.Subdl (Unpack (..), candidates, searchUrl, searchUrlTv, throttled, unpacksFrom)
import Filebort.Tables (subtitleAuditDdl)
import Filebort.VideoFacts (Probed (..), probedFromJson)
import System.Directory (doesFileExist, getFileSize, renameFile)

data State = Inside | Beside | Wrong | Missing
  deriving stock (Eq, Show)

stateText :: State -> Text
stateText = \case
  Inside -> "inside"
  Beside -> "beside"
  Wrong -> "wrong"
  Missing -> "missing"

-- | What was found for one language of one video.
data Found = Found
  { fState :: !State
  , fPath :: !(Maybe FilePath)
  -- ^ the file beside the video that was judged
  , fDetail :: !String
  }
  deriving stock (Eq, Show)

-- | The subtitle files beside a video that are its own: they begin
-- with the video's name without its ending, and a dot. What is after
-- that dot is given with each, "en.srt" of "Movie.en.srt". A file
-- named as forced holds only the lines in another language and is no
-- subtitle of the whole video, so it is left out.
besideOf :: Text -> [FilePath] -> [(FilePath, Text)]
besideOf base entries =
  [ (e, rest)
  | e <- entries
  , isSubtitleFile (T.pack e)
  , Just rest <- [ T.stripPrefix (base <> ".") (T.pack e) ]
  , "forced" `notElem` T.split (`elem` (".-_ " :: String)) (T.toLower rest)
  ]

-- | One language of one video, from what the video carries inside,
-- the files beside it (each with its cues when it is text that could
-- be read), and the video's length.
judged :: Double -> [Text] -> [(FilePath, Text, Maybe Cues)] -> Text -> Found
judged duration streams beside lang
  | any (`elem` aliasesOf lang) (map normLang streams) = Found Inside Nothing "a stream of the video"
  | otherwise = case named of
      [] -> case unnamed of
        (path, _, _) : _ -> Found Beside (Just path) "named without its language"
        [] -> Found Missing Nothing ""
      first@(worst, _, _) : _ -> case find (null . faults) named of
        Just (path, _, cues) -> Found Beside (Just path) (if isJust cues then "" else "not text, so not read")
        Nothing -> Found Wrong (Just worst) (T.unpack (T.intercalate ", " (map (T.pack . why) (faults first))))
  where
    named = [ s | s@(_, rest, _) <- beside, detectLang [ lang ] rest == Just lang ]
    -- a file whose name says no language, when its words are this one
    unnamed = [ s | s@(_, rest, Just cues) <- beside, all (\l -> detectLang [ l ] rest == Nothing) known, null (judge duration lang cues), says lang (told (cWords cues)) ]
    known = [ "en", "es", "fr", "de", "it", "pt", "nl", "th", "ja", "ko", "zh", "ru", lang ]
    faults (_, _, cues) = maybe [] (judge duration lang) cues
    says l = \case
      Just (Tongue l') -> l' == normLang l
      Just (Script s) -> scriptOf l == Just s
      Nothing -> False

-- | A subtitle file's cues, when it is text. One that is empty or
-- cannot be read has no cues, which is wrong; one over 8 MB is no
-- subtitle's text and is not read.
cuesOf :: FilePath -> IO (Maybe Cues)
cuesOf path
  | not (isText (T.pack path)) = pure Nothing
  | otherwise = do
      size <- either (const 0) id <$> tryIO (getFileSize path)
      if size > 8000000
        then pure Nothing
        else Just . either (const (Cues 0 0 0 [])) (readCues (T.pack path) . decode) <$> tryIO (BS.readFile path)

-- | Every library video, judged for every wanted language. Nothing
-- but subtitle_audit is written.
audit :: Config -> Store -> Int -> IO ()
audit cfg store limit = do
  statement store subtitleAuditDdl
  let langs = map normLang (cSubLangs cfg)
  if null langs
    then cSay cfg "[subs-audit] no languages configured (FILEBORT_TUNE_SUB_LANGS)"
    else do
      cSay cfg ("[subs-audit] the library's movies and episodes, for " <> T.unpack (T.intercalate ", " langs) <> ". No file is written.")
      tally <- newIORef ([] :: [((Text, State), Int)])
      shown <- newIORef (0 :: Int)
      gone <- newIORef (0 :: Int)
      folder <- newIORef ("", [] :: [FilePath])
      let entriesOf dir = do
            (was, names) <- readIORef folder
            if was == dir then pure names else listed dir >>= \fresh -> writeIORef folder (dir, fresh) >> pure fresh
          loop after = do
            rows <- query store [ n after ] "SELECT f.file_id, f.original_path, f.media_kind, f.duration_sec, f.probe_json FROM files f, _in WHERE f.stage = 'library' AND f.file_id > c1::bigint ORDER BY f.file_id LIMIT 200"
            unless (null rows) $ do
              forM_ rows $ \case
                [ i, path, kind, duration, probe ] -> do
                  let video = T.unpack (txt path)
                  there <- doesFileExist video
                  if not there
                    then modifyIORef' gone (+ 1)
                    else do
                      names <- entriesOf (parentOf video)
                      let mine = besideOf (basenameNoExt (T.pack (baseOf video))) names
                          streams = either (const []) (map snd . pSubtitles) (probedFromJson (fromMaybe "" probe))
                          seconds = either (const 0) fst (R.double (txt duration)) :: Double
                      read' <- forM mine (\(name, rest) -> (\cues -> (parentOf video <> "/" <> name, rest, cues)) <$> cuesOf (parentOf video <> "/" <> name))
                      let found = [ (l, judged seconds streams read' l) | l <- langs ]
                      -- when subdl was last asked is kept while the answer is the same
                      commands store [ [ i, t l, t (stateText (fState f)), fPath f >>= t . T.pack, t (T.pack (fDetail f)) ] | (l, f) <- found ] "INSERT INTO subtitle_audit (file_id, lang, state, path, detail) SELECT c1::bigint, c2, c3, c4, c5 FROM _in ON CONFLICT (file_id, lang) DO UPDATE SET state = EXCLUDED.state, path = EXCLUDED.path, detail = EXCLUDED.detail, checked_at = NOW(), tried_at = CASE WHEN subtitle_audit.state = EXCLUDED.state THEN subtitle_audit.tried_at END"
                      forM_ found $ \(l, f) -> do
                        modifyIORef' tally (bump (txt kind, fState f))
                        k <- readIORef shown
                        when (fState f `elem` [ Wrong, Missing ] && k < limit) $ do
                          modifyIORef' shown (+ 1)
                          cSay cfg ("  " <> T.unpack (txt kind) <> " " <> show (int i) <> " " <> T.unpack l <> " " <> T.unpack (stateText (fState f)) <> (if null (fDetail f) then "" else ": " <> fDetail f) <> "  " <> fromMaybe video (fPath f))
                _ -> pure ()
              loop (int (lead (last rows)))
      loop (0 :: Int)
      statement store "DELETE FROM subtitle_audit a USING files f WHERE f.file_id = a.file_id AND f.stage <> 'library'"
      -- a language no longer wanted
      statement store ("DELETE FROM subtitle_audit WHERE lang NOT IN (" <> B.intercalate "," [ "'" <> B.pack (filter (`elem` [ 'a' .. 'z' ]) (T.unpack l)) <> "'" | l <- langs ] <> ")")
      counts <- readIORef tally
      forM_ [ ("movie", "movies"), ("episode", "tv") ] $ \(kind, label) -> do
        let of' s = fromMaybe 0 (lookup (kind, s) counts)
        cSay cfg ("[subs-audit] " <> label <> ": " <> show (of' Inside) <> " inside the video, " <> show (of' Beside) <> " beside it, " <> show (of' Wrong) <> " wrong, " <> show (of' Missing) <> " missing (one count for each language of each file)")
      missing <- readIORef gone
      when (missing > 0) (cSay cfg ("[subs-audit] " <> show missing <> " file(s) the database has in the library are not there, and were passed over"))
      k <- readIORef shown
      let problems = sum [ c | ((_, s), c) <- counts, s `elem` [ Wrong, Missing ] ]
      when (problems > k) (cSay cfg ("[subs-audit] " <> show k <> " of " <> show problems <> " shown; --show=N shows more, and the table subtitle_audit has them all"))
  where
    bump key counts = case lookup key counts of
      Just c -> (key, c + 1) : filter ((/= key) . fst) counts
      Nothing -> (key, 1) : counts

-- | Which title subdl is asked about for a file.
data Asked = AMovie !(Either Text Int) | AEpisode !Int !Int !Int

asked :: Store -> Int -> Text -> IO (Maybe Asked)
asked store file kind
  | kind == "episode" = do
      rows <- query store [ n file ] "SELECT a.tmdb_show_id, a.season, a.episode FROM episode_associations a, _in WHERE a.file_id = c1::bigint ORDER BY a.season, a.episode LIMIT 1"
      pure (case rows of [ s, se, e ] : _ -> Just (AEpisode (int s) (int se) (int e)); _ -> Nothing)
  | otherwise = do
      -- what resolve said of it, or else what the NFO the index read says
      rows <- query store [ n file ] "SELECT x.imdb_id, x.tmdb_id FROM (SELECT m.imdb_id, m.tmdb_id::text AS tmdb_id, 0 AS rank, a.confidence FROM associations a JOIN movies m ON m.tmdb_id = a.tmdb_id, _in WHERE a.file_id = c1::bigint UNION ALL SELECT COALESCE(NULLIF(lm.imdb_id, ''), m.imdb_id), lm.tmdb_id, 1, 0 FROM library_movies lm JOIN files f ON f.crc32 = lm.crc32 LEFT JOIN movies m ON m.tmdb_id = (CASE WHEN lm.tmdb_id ~ '^[0-9]{1,9}$' THEN lm.tmdb_id::integer END), _in WHERE f.file_id = c1::bigint) x ORDER BY x.rank, x.confidence DESC LIMIT 1"
      pure $ case rows of
        [ imdb, tmdb ] : _
          | Just i <- decodeUtf8With lenientDecode <$> imdb, "tt" `T.isPrefixOf` i -> Just (AMovie (Left i))
          | Right (k, "") <- R.decimal (txt tmdb) -> Just (AMovie (Right k))
        _ -> Nothing

-- | What the audit calls missing, asked of subdl. Each file subdl
-- offers is read against the video before it is kept.
fetch :: Bool -> Bool -> Config -> Net -> Store -> Int -> IO ()
fetch dry replace cfg net store limit = do
  statement store subtitleAuditDdl
  audited <- query store [] "SELECT count(*) FROM subtitle_audit"
  case (nSubToken net, audited) of
    (_, [ c ] : _) | int c == 0 -> cSay cfg "[subs-fetch] the audit is empty. Run `filebort subs-audit` first."
    (Nothing, _) | not dry -> cSay cfg "[subs-fetch] no subdl key readable (FILEBORT_TOKEN_SUB)"
    (key, _) -> do
      -- One movie is asked about once in a run however many copies of
      -- it there are, and a file is fetched once: subdl allows a key
      -- so many of each in a day.
      kept <- newIORef ([] :: [(Text, BS.ByteString)])
      let asking headers url = do
            had <- lookup url <$> readIORef kept
            case had of
              Just body -> pure (Right body)
              Nothing -> do
                got <- throttled (nSubDelayMs net) (get net headers url)
                forM_ got (\body -> modifyIORef' kept ((url, body) :))
                pure got
      -- A language subdl was asked for in the last thirty days and
      -- had nothing to keep for is not asked for again yet, so a run
      -- moves on through the library and does not ask about the same
      -- first files every time.
      let states = if replace then "'missing','wrong'" else "'missing'"
          due = "a.state IN (" <> states <> ") AND (a.tried_at IS NULL OR a.tried_at < NOW() - INTERVAL '30 days')"
      files <- query store [] ("SELECT f.file_id, f.original_path, f.media_kind, f.duration_sec FROM files f WHERE f.stage = 'library' AND EXISTS (SELECT 1 FROM subtitle_audit a WHERE a.file_id = f.file_id AND " <> due <> ") ORDER BY f.file_id LIMIT " <> B.pack (show (max 1 limit)))
      cSay cfg ("[subs-fetch] " <> show (length files) <> " file(s) this run (--limit=" <> show limit <> ")" <> (if dry then ". DRY RUN: subdl is not asked and no file is written" else ""))
      (done, refused) <- foldM (\(acc, stopped) row -> if stopped then pure (acc, True) else (\(k, stop) -> (acc + k, stop)) <$> one asking key due row) (0 :: Int, False) files
      when refused (cSay cfg "[subs-fetch] subdl refused, so this run stops here. Nothing asked for is marked as tried.")
      left <- query store [] ("SELECT count(DISTINCT a.file_id), count(DISTINCT a.file_id) FILTER (WHERE " <> due <> ") FROM subtitle_audit a JOIN files f ON f.file_id = a.file_id WHERE f.stage = 'library' AND a.state IN (" <> states <> ")")
      cSay cfg ("[subs-fetch] done: " <> show done <> " subtitle(s) " <> (if dry then "would be asked for" else "written") <> (case left of [ a, b ] : _ -> "; " <> show (int a) <> " file(s) still lack one, " <> show (int b) <> " of them not yet asked about"; _ -> ""))
  where
    -- only what was asked for: a wrong one passed over without
    -- --replace-wrong has not been tried
    tried i langs = commands store [ [ i, t l ] | l <- langs ] "UPDATE subtitle_audit a SET tried_at = NOW() FROM _in WHERE a.file_id = c1::bigint AND a.lang = c2 AND a.state IN ('missing', 'wrong')"
    one asking key due = \case
      [ i, path, kind, duration ] -> do
        let video = T.unpack (txt path)
            base = basenameNoExt (T.pack (baseOf video))
            seconds = either (const 0) fst (R.double (txt duration)) :: Double
        wanted <- query store [ i ] ("SELECT a.lang, a.state, a.path FROM subtitle_audit a, _in WHERE a.file_id = c1::bigint AND " <> due <> " ORDER BY a.lang")
        who <- asked store (int i) (txt kind)
        there <- doesFileExist video
        case who of
          _ | not there -> (0, False) <$ cSay cfg ("  SKIP (not there, audit again): " <> video)
          Nothing -> (0, False) <$ (unless dry (tried i [ txt l | l : _ <- wanted ]) >> cSay cfg ("  SKIP (the database does not say which title it is): " <> video))
          Just title -> do
            let langs = [ txt l | l : _ <- wanted ]
                naming = case title of
                  AMovie (Left imdb) -> "movie " <> T.unpack imdb
                  AMovie (Right tmdb) -> "movie tmdb:" <> show tmdb
                  AEpisode s se e -> "tv:" <> show s <> " S" <> show se <> "E" <> show e
            cSay cfg ("  " <> naming <> "  " <> T.unpack (T.intercalate "," langs) <> "  " <> T.unpack base)
            case key of
              Just k | not dry -> do
                let url = case title of
                      AMovie m -> searchUrl k m langs
                      AEpisode s se e -> searchUrlTv k s se e langs
                    mine = case title of
                      AEpisode _ _ e -> filter (\f -> maybe True (\x -> x == 0 || x == e) (uEpisode f))
                      AMovie _ -> id
                found <- (>>= unpacksFrom) <$> asking [ "Accept: application/json" ] url
                case found of
                  Left reason -> (0, True) <$ cSay cfg ("    subdl: " <> reason)
                  Right offered -> do
                    wrote <- fmap sum . forM wanted $ \case
                      [ l, state, old ] -> language asking i video base seconds (mine offered) (txt l) (txt state) (T.unpack . txt . Just <$> old)
                      _ -> pure 0
                    -- what was written is 'beside' now; the rest was asked for and not had
                    (wrote, False) <$ tried i langs
              _ -> pure (length langs, False)
      _ -> pure (0, False)
    -- up to three of what subdl has for the language, the first that
    -- is not wrong for this video kept
    language asking i video base seconds offered lang state old = go (take 3 (candidates lang offered))
      where
        go [] = 0 <$ cSay cfg ("    " <> T.unpack lang <> ": " <> (if null (candidates lang offered) then "subdl has none" else "none of what subdl has is right for this video"))
        go (f : rest) = do
          let format = T.filter (/= '/') (normLang (uFormat f))
              dest = parentOf video <> "/" <> T.unpack (base <> "." <> lang <> "." <> format)
          body <- asking [ "Accept: */*" ] ("https://dl.subdl.com/" <> T.intercalate "/" (filter (not . T.null) (T.splitOn "/" (uUrl f))))
          case body of
            Left reason -> cSay cfg ("    " <> T.unpack lang <> ": " <> T.unpack (uName f) <> " could not be had: " <> reason) >> go rest
            Right bytes -> do
              let faults = if isText (T.pack dest) then judge seconds lang (readCues (T.pack dest) (decode bytes)) else []
              if not (null faults)
                then cSay cfg ("    " <> T.unpack lang <> ": " <> T.unpack (uName f) <> " not kept, " <> why (head' faults)) >> go rest
                else do
                  -- a wrong one of this name is put aside first
                  aside <- case (state, old) of
                    ("wrong", Just path) | replace -> either Just (const Nothing) <$> tryIO (renameFile path (path <> ".wrong"))
                    _ -> pure Nothing
                  taken <- doesFileExist dest
                  case (aside, taken) of
                    (Just reason, _) -> 0 <$ cSay cfg ("    " <> T.unpack lang <> ": the wrong one could not be put aside: " <> reason)
                    (_, True) -> 0 <$ cSay cfg ("    " <> T.unpack lang <> ": " <> dest <> " is there already, left")
                    _ -> do
                      wrote <- tryIO (BS.writeFile (dest <> ".part") bytes >> renameFile (dest <> ".part") dest)
                      case wrote of
                        Left reason -> 0 <$ cSay cfg ("    " <> T.unpack lang <> ": could not be written: " <> reason)
                        Right () -> do
                          command store [ i, t lang, t (T.pack dest) ] "UPDATE subtitle_audit a SET state = 'beside', path = c3, detail = 'fetched from subdl', checked_at = NOW() FROM _in WHERE a.file_id = c1::bigint AND a.lang = c2"
                          (1 :: Int) <$ cSay cfg ("    SUB " <> T.unpack lang <> " -> " <> dest)
    head' = \case
      x : _ -> x
      [] -> TooFew 0
