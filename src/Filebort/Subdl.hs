-- | Subtitles from subdl.com, for the languages a movie has none of
-- beside it.
--
-- Ported from uniDork's Subs namespace (searchByImdb, searchByTmdb,
-- pickUnpackForLanguage, saveOneLanguage, withThrottle) and Subs.Fix
-- (movie-subs): the same question, the same choice, the same names.
module Filebort.Subdl
  ( Unpack (..)
  , unpacksFrom
  , pickUnpack
  , searchUrl
  , Outcome (..)
  , fetchAndSave
  , fetchMissing
  , missingLangs
  , fixSubs
  ) where

import Control.Monad (forM, unless)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import Filebort.Fetch
import Filebort.LocalSubs (normLang)
import Filebort.Plan (listed, tryIO)
import Filebort.Stages (Config (..))
import Filebort.Database (Store, int, lead, n, query, txt)
import Filebort.Tmdb (encode)
import Nixtune.Catalog.Json (Value (..))
import Nixtune.Catalog.Json qualified as Json
import System.Directory (doesDirectoryExist)

-- | One subtitle file inside what subdl has for a movie.
data Unpack = Unpack
  { uId, uName, uLanguage, uFormat :: !Text
  , uHearingImpaired :: !Bool
  , uUrl :: !Text
  }
  deriving stock (Eq, Show)

str :: ByteString -> Value -> Maybe Text
str key v = decodeUtf8With lenientDecode <$> (Json.at [ key ] v >>= Json.text)

-- | Every unpacked file of a search's answer. A file without its id,
-- name, language, format or URL makes its whole subtitle entry
-- unreadable, and an entry without a URL the whole answer, as with
-- uniDork's decoder.
unpacksFrom :: ByteString -> Either String [Unpack]
unpacksFrom body = case Json.parse body of
  Nothing -> Left "subdl's answer was not JSON"
  Just v -> case Json.at [ "status" ] v of
    Just (Bool _) -> concat <$> mapM entry (list (Json.at [ "subtitles" ] v))
    _ -> Left "subdl's answer has no status"
  where
    list = \case
      Just (Array xs) -> xs
      _ -> []
    entry e = case str "url" e of
      Nothing -> Left "a subtitle in subdl's answer has no url"
      Just _ -> Right (fromMaybe [] (mapM unpack (list (Json.at [ "unpack_files" ] e))))
    unpack f = Unpack <$> str "file_n_id" f <*> str "name" f <*> str "language" f <*> str "format" f <*> Just (Json.at [ "hi" ] f == Just (Bool True)) <*> str "url" f

-- | The file for a language: an .srt before any other format, and one
-- not for the hard of hearing before one that is.
pickUnpack :: Text -> [Unpack] -> Maybe Unpack
pickUnpack lang files = listToMaybe (filter (not . uHearingImpaired) pool <> pool)
  where
    matching = filter ((== normLang lang) . normLang . uLanguage) files
    srt = filter ((== "srt") . normLang . uFormat) matching
    pool = if null srt then matching else srt

-- | The search for a movie by its IMDB id, or by its TMDB id when it
-- has none.
searchUrl :: Text -> Either Text Int -> [Text] -> Text
searchUrl key movie langs =
  "https://api.subdl.com/api/v1/subtitles?api_key="
    <> T.pack (encode key)
    <> "&type=movie&subs_per_page=30&unpack=1&"
    <> either (\imdb -> "imdb_id=" <> T.pack (encode imdb)) (\tmdb -> "tmdb_id=" <> T.pack (show tmdb)) movie
    <> "&languages="
    <> T.pack (encode (T.intercalate "," (map T.toUpper langs)))

data Outcome = NotFound Text | Saved Text FilePath | Errored Text String
  deriving stock (Eq, Show)

rateLimited :: String -> Bool
rateLimited e = any (`T.isInfixOf` T.toLower (T.pack e)) [ "429", "too many", "rate" ]

-- | A question asked after a wait, and up to twice more, each after
-- four times the wait before, when the answer says "too fast".
throttled :: Int -> IO (Either String a) -> IO (Either String a)
throttled delayMs op = go (1 :: Int) delayMs
  where
    go attempt wait = do
      pause wait
      r <- op
      case r of
        Left e | rateLimited e, attempt < 3 -> go (attempt + 1) (wait * 4)
        _ -> pure r

-- | uniDork: fetchAndSaveByImdb, fetchAndSaveByTmdb. One search for
-- all the languages, then one download for each.
fetchAndSave :: Net -> Text -> Either Text Int -> FilePath -> Text -> [Text] -> IO [Outcome]
fetchAndSave net key movie folder base langs = do
  found <- throttled (nSubDelayMs net) ((>>= unpacksFrom) <$> get net [ "Accept: application/json" ] (searchUrl key movie langs))
  case found of
    Left why -> pure [ Errored (normLang l) why | l <- langs ]
    Right files -> forM langs $ \lang -> do
      let code = normLang lang
      case pickUnpack lang files of
        Nothing -> pure (NotFound code)
        Just f -> do
          body <- throttled (nSubDelayMs net) (get net [ "Accept: */*" ] ("https://dl.subdl.com/" <> T.intercalate "/" (filter (not . T.null) (T.splitOn "/" (uUrl f)))))
          case body of
            Left why -> pure (Errored code why)
            Right bytes -> do
              let path = folder <> "/" <> T.unpack (base <> "." <> code <> "." <> T.filter (/= '/') (normLang (uFormat f)))
              either (Errored code) (const (Saved code path)) <$> tryIO (BS.writeFile path bytes)

say :: (String -> IO ()) -> [Outcome] -> IO ()
say out = mapM_ $ \case
  Saved lang path -> out ("    SUB " <> T.unpack lang <> " -> " <> path)
  NotFound lang -> out ("    SUB " <> T.unpack lang <> " not found")
  Errored lang why -> out ("    SUB " <> T.unpack lang <> " error: " <> why)

-- | uniDork: Rename.maybeFetchSubsM. What the rename stage does for
-- the languages a movie brought no subtitle of. Nothing without a
-- subdl key.
fetchMissing :: Net -> (String -> IO ()) -> [Text] -> Maybe Text -> Int -> FilePath -> Text -> IO ()
fetchMissing net out missing imdb tmdb folder base = case nSubToken net of
  Just key | not (null missing) -> fetchAndSave net key (maybe (Right tmdb) Left imdb) folder base missing >>= say out
  _ -> pure ()

-- | The languages with no file "base.lang.*" in a folder.
missingLangs :: [FilePath] -> Text -> [Text] -> [Text]
missingLangs entries base = filter (\l -> not (any ((base <> "." <> normLang l <> ".") `T.isPrefixOf`) (map T.pack entries)))

-- | uniDork: Subs.Fix.run (movie-subs). Every movie in the buffer is
-- checked for the subtitles it should have, and the missing fetched.
fixSubs :: Bool -> Config -> Net -> Store -> IO ()
fixSubs dry cfg net store = do
  mounted <- doesDirectoryExist (cBuffer cfg)
  case () of
    _
      | not mounted -> cSay cfg ("[subs] buffer root not mounted, refusing: " <> cBuffer cfg)
      | null (cSubLangs cfg) -> cSay cfg "[subs] no languages configured (FILEBORT_TUNE_SUB_LANGS)"
      | not dry, Nothing <- nSubToken net -> cSay cfg "[subs] no sub token readable (FILEBORT_TOKEN_SUB)"
      | otherwise -> do
          unless (not dry) (cSay cfg "[subs] DRY RUN: no files will be created")
          let loop lastId checked fetched = do
                rows <- query store [ n lastId ] "SELECT f.file_id, f.proposed_folder, f.proposed_name, m.imdb_id, m.tmdb_id FROM files f JOIN associations a ON a.file_id = f.file_id JOIN movies m ON m.tmdb_id = a.tmdb_id, _in WHERE f.stage = 'buffer' AND f.media_kind = 'movie' AND f.proposed_folder IS NOT NULL AND f.proposed_name IS NOT NULL AND f.file_id > c1::bigint ORDER BY f.file_id LIMIT 100"
                case rows of
                  [] -> pure (checked :: Int, fetched :: Int)
                  _ -> do
                    counts <- forM rows $ \case
                      [ _, folder, base, imdb, tmdb ] -> one (T.unpack (txt folder)) (txt base) (decodeUtf8With lenientDecode <$> imdb) (int tmdb)
                      _ -> pure 0
                    loop (int (lead (last rows))) (checked + length rows) (fetched + sum counts)
          (checked, fetched) <- loop (0 :: Int) 0 0
          cSay cfg ("[subs] done (" <> show checked <> " checked, " <> show fetched <> " with missing sidecars)")
  where
    one folder base imdb tmdb = do
      there <- doesDirectoryExist folder
      if not there
        then 0 <$ cSay cfg ("  SKIP (folder gone, run move or sweep): " <> folder)
        else do
          entries <- listed folder
          case missingLangs entries base (cSubLangs cfg) of
            [] -> pure (0 :: Int)
            missing -> do
              cSay cfg ("  " <> T.unpack base <> " missing: " <> T.unpack (T.intercalate ", " (map normLang missing)))
              unless dry (fetchMissing net (cSay cfg) missing imdb tmdb folder base)
              pure 1
