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
  , Cand (..)
  , judged
  , audit
  , adopt
  , fetch
  , fetchFile
  , subtitlesOf
  , nameSubtitle
  , asideSubtitle
  ) where

import Control.Monad (foldM, forM, forM_, unless, when)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as B
import Data.IORef
import Data.List (find)
import Data.Maybe (fromMaybe, isJust, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import Data.Text.Read qualified as R
import Filebort.Database (Store, command, commands, int, lead, n, query, statement, t, txt)
import Filebort.Fetch
import Filebort.LocalSubs (Near (..), aliasesOf, around, codeOf, forced, namedLang, normLang, own, subtitleExtensions)
import Filebort.Naming (basenameNoExt, isVideo)
import Filebort.Plan (baseOf, listed, parentOf, tryIO)
import Filebort.Stages (Config (..))
import Filebort.SubCheck
import Filebort.Subdl (Unpack (..), candidates, searchUrl, searchUrlTv, throttled, unpacksFrom)
import Filebort.Tables (subtitleAuditDdl)
import Filebort.VideoFacts (Probed (..), probedFromJson)
import System.Directory (doesFileExist, getFileSize, renameFile)

data State = Inside | Beside | Loose | Wrong | Missing
  deriving stock (Eq, Show)

stateText :: State -> Text
stateText = \case
  Inside -> "inside"
  Beside -> "beside"
  Loose -> "loose"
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

-- | One of a video's own subtitle files, as the audit sees it.
data Cand = Cand
  { cPath :: !FilePath
  , cProper :: !Bool
  -- ^ it is beside the video and its name begins with the video's,
  -- which is where a player looks
  , cLang :: !(Maybe Text)
  -- ^ the language its name says
  , cCues :: !(Maybe Cues)
  -- ^ what it holds, when it is text that could be read
  }
  deriving stock (Eq, Show)

-- | One language of one video, from what the video carries inside,
-- its own subtitle files, and its length.
judged :: Double -> [Text] -> [Cand] -> Text -> Found
judged duration streams cands lang
  | any (`elem` aliasesOf lang) (map normLang streams) = Found Inside Nothing "a stream of the video"
  | Just c <- find (\c -> cProper c && sound c) named = Found Beside (Just (cPath c)) (unread c)
  | Just c <- find sound (named <> worded) = Found Loose (Just (cPath c)) (if cLang c == Nothing then "its name does not say its language" else "not named for the video")
  | c : _ <- named = Found Wrong (Just (cPath c)) (T.unpack (T.intercalate ", " (map (T.pack . why) (faults c))))
  | otherwise = Found Missing Nothing ""
  where
    named = [ c | c <- cands, cLang c == Just (normLang lang) ]
    -- a file whose name says no language, when its words are this one
    worded = [ c | c <- cands, cLang c == Nothing, Just cues <- [ cCues c ], says (told (cWords cues)) ]
    faults c = maybe [] (judge duration lang) (cCues c)
    sound = null . faults
    unread c = if isJust (cCues c) then "" else "not text, so not read"
    says = \case
      Just (Tongue l) -> l == normLang lang
      Just (Script x) -> scriptOf lang == Just x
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
      folder <- newIORef ("", ([] :: [FilePath], [] :: [Near]))
      let entriesOf dir = do
            (was, names) <- readIORef folder
            if was == dir then pure names else ((,) <$> listed dir <*> around dir) >>= \fresh -> writeIORef folder (dir, fresh) >> pure fresh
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
                      (names, near) <- entriesOf (parentOf video)
                      let name = T.pack (baseOf video)
                          stem = basenameNoExt name
                          others = [ T.pack o | o <- names, isVideo (T.pack o), T.pack o /= name ]
                          mine = filter (not . forced) (own False (T.pack (baseOf (parentOf video))) name others near)
                          streams = either (const []) (map snd . pSubtitles) (probedFromJson (fromMaybe "" probe))
                          seconds = either (const 0) fst (R.double (txt duration)) :: Double
                      read' <- forM mine (\near1 -> Cand (nPath near1) (not (nInSubs near1) && (stem <> ".") `T.isPrefixOf` nName near1) (namedLang name near1) <$> cuesOf (nPath near1))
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
        cSay cfg ("[subs-audit] " <> label <> ": " <> show (of' Inside) <> " inside the video, " <> show (of' Beside) <> " beside it, " <> show (of' Loose) <> " in the folder under another name, " <> show (of' Wrong) <> " wrong, " <> show (of' Missing) <> " missing (one count for each language of each file)")
      missing <- readIORef gone
      when (missing > 0) (cSay cfg ("[subs-audit] " <> show missing <> " file(s) the database has in the library are not there, and were passed over"))
      when (sum [ c | ((_, Loose), c) <- counts ] > 0) (cSay cfg "[subs-audit] `filebort subs-adopt` gives the ones under another name the name a player looks for. subs-fetch does not ask subdl for those.")
      k <- readIORef shown
      let problems = sum [ c | ((_, s), c) <- counts, s `elem` [ Wrong, Missing ] ]
      when (problems > k) (cSay cfg ("[subs-audit] " <> show k <> " of " <> show problems <> " shown; --show=N shows more, and the table subtitle_audit has them all"))
  where
    bump key counts = case lookup key counts of
      Just c -> (key, c + 1) : filter ((/= key) . fst) counts
      Nothing -> (key, 1) : counts

-- | Give each subtitle the audit found under another name the name a
-- player looks for, "base.LANG.ext" beside its video. A rename and
-- nothing else; a name that is taken is left.
adopt :: Bool -> Config -> Store -> IO ()
adopt dry cfg store = do
  statement store subtitleAuditDdl
  rows <- query store [] "SELECT a.file_id, a.lang, a.path, f.original_path FROM subtitle_audit a JOIN files f ON f.file_id = a.file_id WHERE a.state = 'loose' AND a.path IS NOT NULL AND f.stage = 'library' ORDER BY a.file_id, a.lang"
  cSay cfg ("[subs-adopt] " <> show (length rows) <> " subtitle(s) in their video's folder under another name" <> (if dry then ". DRY RUN: nothing is renamed" else ""))
  done <- fmap sum . forM rows $ \case
    [ i, l, from, video ] -> do
      let source = T.unpack (txt from)
          ext = maybe "" T.unpack (find (`T.isSuffixOf` T.toLower (T.pack source)) subtitleExtensions)
          dest = parentOf (T.unpack (txt video)) <> "/" <> T.unpack (basenameNoExt (T.pack (baseOf (T.unpack (txt video)))) <> "." <> txt l) <> ext
      there <- doesFileExist source
      taken <- doesFileExist dest
      if not there
        then (0 :: Int) <$ cSay cfg ("  SKIP (not there, audit again): " <> source)
        else
          if taken
            then 0 <$ cSay cfg ("  SKIP (that name is taken): " <> dest)
            else
              if dry
                then 1 <$ cSay cfg ("  would name " <> source <> "  ->  " <> baseOf dest)
                else do
                  moved <- tryIO (renameFile source dest)
                  case moved of
                    Left reason -> 0 <$ cSay cfg ("  FAILED " <> source <> ": " <> reason)
                    Right () -> do
                      command store [ i, l, t (T.pack dest) ] "UPDATE subtitle_audit a SET state = 'beside', path = c3, detail = 'named by subs-adopt', checked_at = NOW() FROM _in WHERE a.file_id = c1::bigint AND a.lang = c2"
                      1 <$ cSay cfg ("  " <> source <> "  ->  " <> baseOf dest)
    _ -> pure 0
  cSay cfg ("[subs-adopt] done: " <> show done <> (if dry then " would be renamed" else " renamed"))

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

-- | subdl asked through one memory for a run, so that one movie is
-- asked about once however many copies of it there are, and a file is
-- fetched once: subdl allows a key so many of each in a day.
type Asker = [Text] -> Text -> IO (Either String BS.ByteString)

asker :: Net -> IO Asker
asker net = do
  kept <- newIORef ([] :: [(Text, BS.ByteString)])
  pure $ \headers url -> do
    had <- lookup url <$> readIORef kept
    case had of
      Just body -> pure (Right body)
      Nothing -> do
        got <- throttled (nSubDelayMs net) (get net headers url)
        forM_ got (\body -> modifyIORef' kept ((url, body) :))
        pure got

-- | What the audit calls missing, asked of subdl. Each file subdl
-- offers is read against the video before it is kept.
fetch :: Bool -> Bool -> Config -> Net -> Store -> Int -> IO ()
fetch dry replace cfg net store limit = do
  statement store subtitleAuditDdl
  audited <- query store [] "SELECT count(*) FROM subtitle_audit"
  case (nSubToken net, audited) of
    (_, [ c ] : _) | int c == 0 -> cSay cfg "[subs-fetch] the audit is empty. Run `filebort subs-audit` first."
    (Nothing, _) | not dry -> cSay cfg "[subs-fetch] no subdl key readable (FILEBORT_TOKEN_SUB)"
    _ -> do
      asking <- asker net
      -- A language subdl was asked for in the last thirty days and
      -- had nothing to keep for is not asked for again yet, so a run
      -- moves on through the library and does not ask about the same
      -- first files every time.
      let states = if replace then "'missing','wrong'" else "'missing'"
          due = "a.state IN (" <> states <> ") AND (a.tried_at IS NULL OR a.tried_at < NOW() - INTERVAL '30 days')"
      files <- query store [] ("SELECT f.file_id, f.original_path, f.media_kind, f.duration_sec FROM files f WHERE f.stage = 'library' AND EXISTS (SELECT 1 FROM subtitle_audit a WHERE a.file_id = f.file_id AND " <> due <> ") ORDER BY f.file_id LIMIT " <> B.pack (show (max 1 limit)))
      cSay cfg ("[subs-fetch] " <> show (length files) <> " file(s) this run (--limit=" <> show limit <> ")" <> (if dry then ". DRY RUN: subdl is not asked and no file is written" else ""))
      (done, refused) <-
        foldM
          ( \(acc, stopped) row ->
              if stopped
                then pure (acc, True)
                else do
                  wanted <- case row of
                    i : _ -> query store [ i ] ("SELECT a.lang, a.state, a.path FROM subtitle_audit a, _in WHERE a.file_id = c1::bigint AND " <> due <> " ORDER BY a.lang")
                    [] -> pure []
                  (\(k, stop) -> (acc + k, stop)) <$> fetchOne dry replace cfg net store asking row [ (txt l, txt state, T.unpack . txt . Just <$> old) | [ l, state, old ] <- wanted ]
          )
          (0 :: Int, False)
          files
      when refused (cSay cfg "[subs-fetch] subdl refused, so this run stops here. Nothing asked for is marked as tried.")
      loose <- query store [] "SELECT count(*) FROM subtitle_audit WHERE state = 'loose'"
      forM_ loose (\case [ c ] | int c > 0 -> cSay cfg ("[subs-fetch] " <> show (int c) <> " more have a subtitle in the folder under another name and were not asked about: `filebort subs-adopt` names those"); _ -> pure ())
      left <- query store [] ("SELECT count(DISTINCT a.file_id), count(DISTINCT a.file_id) FILTER (WHERE " <> due <> ") FROM subtitle_audit a JOIN files f ON f.file_id = a.file_id WHERE f.stage = 'library' AND a.state IN (" <> states <> ")")
      cSay cfg ("[subs-fetch] done: " <> show done <> " subtitle(s) " <> (if dry then "would be asked for" else "written") <> (case left of [ a, b ] : _ -> "; " <> show (int a) <> " file(s) still lack one, " <> show (int b) <> " of them not yet asked about"; _ -> ""))

-- | One file's languages asked of subdl, for a person at the desk: no
-- audit is needed and nothing waits thirty days. A subtitle of that
-- name that is already there is put aside as ".wrong" once a good one
-- is in hand. What comes back is every line that was said.
fetchFile :: Config -> Net -> Store -> Int -> [Text] -> IO [String]
fetchFile cfg net store file langs = do
  statement store subtitleAuditDdl
  said <- newIORef ([] :: [String])
  let quiet = cfg { cSay = \line -> modifyIORef' said (line :) }
  rows <- query store [ n file ] "SELECT f.file_id, f.original_path, f.media_kind, f.duration_sec FROM files f, _in WHERE f.file_id = c1::bigint AND f.stage <> 'missing'"
  case (rows, nSubToken net) of
    ([], _) -> pure [ "there is no file " <> show file ]
    (_, Nothing) -> pure [ "no subdl key readable (FILEBORT_TOKEN_SUB)" ]
    (row@[ _, path, _, _ ] : _, _) -> do
      let video = T.unpack (txt path)
          stem = basenameNoExt (T.pack (baseOf video))
      names <- listed (parentOf video)
      let there lang = listToMaybe [ parentOf video <> "/" <> name | name <- names, (stem <> "." <> lang <> ".") `T.isPrefixOf` T.pack name, any (`T.isSuffixOf` T.toLower (T.pack name)) subtitleExtensions, not ("forced" `T.isInfixOf` T.toLower (T.pack name)) ]
      asking <- asker net
      _ <- fetchOne False True quiet net store asking row [ (l, maybe "missing" (const "wrong") (there l), there l) | l <- map normLang langs ]
      reverse <$> readIORef said
    _ -> pure [ "there is no file " <> show file ]

-- | One file: subdl searched once for its languages, and for each up
-- to three of what it has tried, the first that is not wrong for this
-- video kept. How many were written, and whether subdl refused.
fetchOne :: Bool -> Bool -> Config -> Net -> Store -> Asker -> [Maybe BS.ByteString] -> [(Text, Text, Maybe FilePath)] -> IO (Int, Bool)
fetchOne dry replace cfg net store asking row wanted = case row of
  [ i, path, kind, duration ] -> do
    let video = T.unpack (txt path)
        base = basenameNoExt (T.pack (baseOf video))
        seconds = either (const 0) fst (R.double (txt duration)) :: Double
        langs = [ l | (l, _, _) <- wanted ]
    who <- asked store (int i) (txt kind)
    there <- doesFileExist video
    case who of
      _ | not there -> (0, False) <$ cSay cfg ("  SKIP (not there, audit again): " <> video)
      Nothing -> (0, False) <$ (unless dry (tried i langs) >> cSay cfg ("  SKIP (the database does not say which title it is): " <> video))
      Just title -> do
        let naming = case title of
              AMovie (Left imdb) -> "movie " <> T.unpack imdb
              AMovie (Right tmdb) -> "movie tmdb:" <> show tmdb
              AEpisode s se e -> "tv:" <> show s <> " S" <> show se <> "E" <> show e
        cSay cfg ("  " <> naming <> "  " <> T.unpack (T.intercalate "," langs) <> "  " <> T.unpack base)
        case nSubToken net of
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
                wrote <- sum <$> forM wanted (\(l, state, old) -> language i video base seconds (mine offered) l state old)
                -- what was written is 'beside' now; the rest was asked for and not had
                (wrote, False) <$ tried i langs
          _ -> pure (length langs, False)
  _ -> pure (0, False)
  where
    -- only what was asked for: a wrong one passed over without
    -- --replace-wrong has not been tried
    tried i langs = commands store [ [ i, t l ] | l <- langs ] "UPDATE subtitle_audit a SET tried_at = NOW() FROM _in WHERE a.file_id = c1::bigint AND a.lang = c2 AND a.state IN ('missing', 'wrong')"
    language i video base seconds offered lang state old = go (take 3 (candidates lang offered))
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
              case faults of
                fault : _ -> cSay cfg ("    " <> T.unpack lang <> ": " <> T.unpack (uName f) <> " not kept, " <> why fault) >> go rest
                [] -> do
                  -- a wrong one of this name is put aside first
                  aside <- case (state, old) of
                    ("wrong", Just was) | replace -> either Just (const Nothing) <$> tryIO (renameFile was (was <> ".wrong"))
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

-- | Every subtitle a video has, for a person to look at: the streams
-- inside it, then its own files, each with the language its name
-- says, the language its words say, whether a player finds it, and
-- what is wrong with it for that language. Rows of
--   kind, language, name, path, note
-- where kind is inside, beside, loose, wrong, forced or unknown.
subtitlesOf :: FilePath -> Double -> [Text] -> IO [[Text]]
subtitlesOf video seconds streams = do
  let dir = parentOf video
      name = T.pack (baseOf video)
      stem = basenameNoExt name
  names <- listed dir
  near <- around dir
  let others = [ T.pack o | o <- names, isVideo (T.pack o), T.pack o /= name ]
  files <- forM (own False (T.pack (baseOf dir)) name others near) $ \near1 -> do
    cues <- if forced near1 then pure Nothing else cuesOf (nPath near1)
    let proper = not (nInSubs near1) && (stem <> ".") `T.isPrefixOf` nName near1
        byName = namedLang name near1
        byWords = cues >>= codeOf . told . cWords
        lang = maybe byWords Just byName
        faults = case (lang, cues) of
          (Just l, Just c) -> judge seconds l c
          (Nothing, Just c) -> judge seconds "" c
          _ -> []
        shown = T.pack (drop (length dir + 1) (nPath near1))
        kind
          | forced near1 = "forced"
          | not (null faults) = "wrong"
          | lang == Nothing = "unknown"
          | proper && isJust byName = "beside"
          | otherwise = "loose"
        note
          | forced near1 = "only the lines in another language"
          | not (null faults) = T.intercalate ", " (map (T.pack . why) faults)
          | lang == Nothing = if isJust cues then "its name and its words do not say its language" else "not text, so not read"
          | kind == "loose" = if isJust byName then "a player does not look for it under this name" else "its words are " <> fromMaybe "" lang <> "; its name does not say so"
          | otherwise = ""
    pure [ kind, fromMaybe "" lang, shown, T.pack (nPath near1), note ]
  pure ([ [ "inside", normLang l, "a stream of the video", "", "" ] | l <- streams ] <> files)

-- | Give one of a video's own subtitle files the name a player looks
-- for, in a language a person says: "base.LANG.ext" beside the video.
-- A rename; a name that is taken is refused.
nameSubtitle :: FilePath -> FilePath -> Text -> IO (Either String FilePath)
nameSubtitle video sub lang
  | T.null code || T.length code > 3 || not (T.all (`elem` [ 'a' .. 'z' ]) code) = pure (Left "a language is two or three letters, as en, es, th")
  | otherwise = do
      mine <- ownPaths video
      let ext = maybe "" T.unpack (find (`T.isSuffixOf` T.toLower (T.pack sub)) subtitleExtensions)
          wasForced = "forced" `T.isInfixOf` T.toLower (T.pack (baseOf sub))
          dest = parentOf video <> "/" <> T.unpack (basenameNoExt (T.pack (baseOf video)) <> "." <> code <> (if wasForced then ".forced" else "")) <> ext
      taken <- doesFileExist dest
      if sub `notElem` mine
        then pure (Left "that is not a subtitle of this video")
        else
          if dest == sub
            then pure (Right dest)
            else if taken then pure (Left (baseOf dest <> " is there already")) else either Left (const (Right dest)) <$> tryIO (renameFile sub dest)
  where
    code = normLang lang

-- | Put one of a video's own subtitle files aside: its name with
-- ".wrong" after it, which no player reads. Nothing is deleted.
asideSubtitle :: FilePath -> FilePath -> IO (Either String FilePath)
asideSubtitle video sub = do
  mine <- ownPaths video
  taken <- doesFileExist (sub <> ".wrong")
  if sub `notElem` mine
    then pure (Left "that is not a subtitle of this video")
    else if taken then pure (Left (baseOf sub <> ".wrong is there already")) else either Left (const (Right (sub <> ".wrong"))) <$> tryIO (renameFile sub (sub <> ".wrong"))

ownPaths :: FilePath -> IO [FilePath]
ownPaths video = do
  let dir = parentOf video
      name = T.pack (baseOf video)
  names <- listed dir
  near <- around dir
  pure (map nPath (own False (T.pack (baseOf dir)) name [ T.pack o | o <- names, isVideo (T.pack o), T.pack o /= name ] near))
