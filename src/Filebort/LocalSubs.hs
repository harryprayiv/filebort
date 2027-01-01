-- | The subtitle files that came with a download, taken along when its
-- video is renamed.
--
-- Ported from uniDork's Subs.harvestLocal, collectLocalSubs,
-- subsInDir, detectLang, freeUndPath, subExt, normLang, and Relang's
-- toIso6392, titleAliases, titleSeparators and splitMany. A subtitle
-- beside the video, or in a folder called subs, subtitles or sub, is
-- moved next to the renamed video as "base.LANG.ext".
--
-- DIFFERS from uniDork in three ways, each asked for on 2027-01-01
-- ("filebort tends to see .srt files in the folder ... and ignore them
-- then it scrapes for one"). .inference/filebort.allium, LocalSubtitles.
--
--   1. WHOSE a subtitle is. uniDork took every subtitle in the
--      source folder for whichever video was renamed first, so in a
--      season's folder the first episode got every episode's
--      subtitles. Here a subtitle is a video's own (`own`) when the
--      video is the only one in the folder, when its name begins with
--      the video's, when it sits in a subs folder under the video's
--      name, or when its name has the video's season and episode.
--   2. WHICH LANGUAGE. uniDork knew a subtitle's language only from a
--      wanted language in its name, and called any other "und", which
--      counted for no language, so the language was fetched anyway.
--      Here the name is read for any language (`namedLang`), and a
--      name that says none is settled by the file's words
--      (SubCheck.told).
--   3. A subtitle of a language that is not wanted is left where it
--      is. uniDork moved it as "und".
module Filebort.LocalSubs
  ( subtitleExtensions
  , isSubtitleFile
  , detectLang
  , aliasesOf
  , normLang
  , Near (..)
  , around
  , own
  , namedLang
  , forced
  , codeOf
  , harvestLocal
  ) where

import Control.Exception (IOException, try)
import Control.Monad (foldM)
import Data.ByteString qualified as BS
import Data.List (find, nub, sortOn)
import Data.Maybe (isJust, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Filebort.Episode (ParsedEpisode (..), parseEpisodeName)
import Filebort.Naming (basenameNoExt, isVideo)
import Filebort.SubCheck (Told (..), cWords, decode, isText, readCues, told)
import System.Directory

subtitleExtensions :: [Text]
subtitleExtensions = [ ".srt", ".ass", ".ssa", ".sub", ".idx", ".vtt", ".sup" ]

isSubtitleFile :: Text -> Bool
isSubtitleFile name = any (`T.isSuffixOf` T.toLower name) subtitleExtensions

subExt :: Text -> Text
subExt name = maybe "" id (find (`T.isSuffixOf` T.toLower name) subtitleExtensions)

normLang :: Text -> Text
normLang = T.toLower . T.strip

toIso6392 :: Text -> Maybe Text
toIso6392 l = lookup l iso6392

iso6392 :: [(Text, Text)]
iso6392 =
    [ ("en", "eng"), ("ja", "jpn"), ("ko", "kor"), ("zh", "zho"), ("fr", "fra"), ("de", "deu"), ("it", "ita"), ("es", "spa"), ("pt", "por"), ("ru", "rus")
    , ("sv", "swe"), ("da", "dan"), ("no", "nor"), ("nl", "nld"), ("fi", "fin"), ("pl", "pol"), ("tr", "tur"), ("hi", "hin"), ("ar", "ara"), ("he", "heb")
    , ("th", "tha"), ("vi", "vie"), ("id", "ind"), ("hu", "hun"), ("cs", "ces"), ("ro", "ron"), ("el", "ell"), ("uk", "ukr")
    ]

titleAliases :: Text -> [Text]
titleAliases = \case
  "eng" -> [ "english", "eng", "en" ]
  "ita" -> [ "italian", "italiano", "ita", "it" ]
  "jpn" -> [ "japanese", "jpn", "jp" ]
  "kor" -> [ "korean", "kor", "kr" ]
  "fra" -> [ "french", "francais", "fran\231ais", "fra", "fre", "fr", "vf", "vff" ]
  "deu" -> [ "german", "deutsch", "ger", "deu", "de" ]
  "spa" -> [ "spanish", "espanol", "espa\241ol", "spa", "esp", "es" ]
  "por" -> [ "portuguese", "portugues", "portugu\234s", "por", "pt" ]
  "rus" -> [ "russian", "rus", "ru" ]
  "zho" -> [ "chinese", "mandarin", "cantonese", "zho", "chi", "zh" ]
  "swe" -> [ "swedish", "svenska", "swe", "sv" ]
  "dan" -> [ "danish", "dansk", "dan", "da" ]
  "nor" -> [ "norwegian", "norsk", "nor", "no" ]
  "nld" -> [ "dutch", "nederlands", "nld", "dut", "nl" ]
  "fin" -> [ "finnish", "suomi", "fin", "fi" ]
  "pol" -> [ "polish", "polski", "pol", "pl" ]
  "tha" -> [ "thai", "tha", "th" ]
  "tur" -> [ "turkish", "tur", "tr" ]
  "hin" -> [ "hindi", "hin", "hi" ]
  "ara" -> [ "arabic", "ara", "ar" ]
  "heb" -> [ "hebrew", "heb", "he" ]
  "vie" -> [ "vietnamese", "vie", "vi" ]
  "ind" -> [ "indonesian", "ind", "id" ]
  "hun" -> [ "hungarian", "hun", "hu" ]
  "ces" -> [ "czech", "ces", "cze", "cs" ]
  "ron" -> [ "romanian", "ron", "rum", "ro" ]
  "ell" -> [ "greek", "ell", "gre", "el" ]
  "ukr" -> [ "ukrainian", "ukr", "uk" ]
  _ -> []

-- | Which of the wanted languages a subtitle's name says it is.
detectLang :: [Text] -> Text -> Maybe Text
detectLang langs name = find hit langs
  where
    tokens = filter (not . T.null) (T.split (`elem` (" -_.,()[]/" :: String)) (T.toLower (basenameNoExt name)))
    hit l = any (`elem` aliasesOf l) tokens

-- | Every way a language is written in a file's name or a stream's
-- tag: "en", "eng", "english".
aliasesOf :: Text -> [Text]
aliasesOf l = maybe [ low ] (\iso -> nub (low : iso : titleAliases iso)) (toIso6392 low)
  where
    low = normLang l

tryIO :: IO a -> IO (Either String a)
tryIO act = either (\(e :: IOException) -> Left (show e)) Right <$> try act

listed :: FilePath -> IO [FilePath]
listed dir = either (const []) id <$> tryIO (listDirectory dir)

-- | A subtitle file near a video.
data Near = Near
  { nPath :: !FilePath
  , nName :: !Text
  -- ^ its file name
  , nUnder :: !(Maybe Text)
  -- ^ the folder it is in below a subs folder, "Subs/Show.S01E02/",
  -- where a release keeps one folder of subtitles for each episode
  , nInSubs :: !Bool
  -- ^ it is in a subs folder, not beside the video
  }
  deriving stock (Eq, Show)

-- | Every subtitle file in a folder, in its folders called subs,
-- subtitles or sub, and in the folders one below those.
around :: FilePath -> IO [Near]
around folder = do
  names <- listed folder
  split <- mapM (\n -> (,) n <$> doesDirectoryExist (folder <> "/" <> n)) names
  let here = [ Near (folder <> "/" <> n) (T.pack n) Nothing False | (n, False) <- split, isSubtitleFile (T.pack n) ]
  deeper <- fmap concat . mapM inSubs $ [ n | (n, True) <- split, T.toLower (T.pack n) `elem` [ "subs", "subtitles", "sub" ] ]
  pure (here <> deeper)
  where
    inSubs d = do
      let dir = folder <> "/" <> d
      inner <- listed dir
      parted <- mapM (\n -> (,) n <$> doesDirectoryExist (dir <> "/" <> n)) inner
      below <- fmap concat . mapM (\n -> (\files -> [ Near (dir <> "/" <> n <> "/" <> f) (T.pack f) (Just (T.pack n)) True | f <- files, isSubtitleFile (T.pack f) ]) <$> listed (dir <> "/" <> n)) $ [ n | (n, True) <- parted ]
      pure ([ Near (dir <> "/" <> n) (T.pack n) Nothing True | (n, False) <- parted, isSubtitleFile (T.pack n) ] <> below)

-- | The subtitles near a video that are its own. `video` is its file
-- name and `others` the names of the other videos in its folder.
-- `shared` says the folder is a queue's own top, where downloads that
-- have nothing to do with each other lie side by side.
--
-- A video alone in its folder has every subtitle there. An episode
-- has that only when the folder is named for the same episode, a
-- download of one episode: the last episode left in a season's folder
-- is alone too, and what still lies there is not its own.
own :: Bool -> Text -> Text -> [Text] -> [Near] -> [Near]
own shared folder video others = filter mine
  where
    stem = T.toLower (basenameNoExt video)
    episode = ref <$> parseEpisodeName (basenameNoExt video)
    sameEpisode t = isJust episode && (ref <$> parseEpisodeName t) == episode
    begins t = let low = T.toLower t in low == stem || (stem <> ".") `T.isPrefixOf` low
    alone = not shared && null others && (episode == Nothing || sameEpisode folder)
    mine n =
      alone
        || begins (basenameNoExt (nName n))
        || begins (nName n)
        || maybe False (\u -> T.toLower u == stem || sameEpisode u) (nUnder n)
        || sameEpisode (basenameNoExt (nName n))

-- | The part of a subtitle's name that can say its language: what
-- follows the video's name when it begins with it; the whole name in
-- a subs folder ("2_English.srt"); otherwise its last two words.
sayable :: Text -> Near -> [Text]
sayable video n
  | Just rest <- T.stripPrefix (T.toLower (basenameNoExt video) <> ".") (T.toLower (nName n)) = tokens rest
  | nInSubs n = tokens (T.toLower (nName n))
  | otherwise = lastTwo (tokens (T.toLower (nName n)))
  where
    tokens = filter (not . T.null) . T.split (`elem` (" -_.,()[]/" :: String)) . basenameNoExt
    lastTwo ts = drop (length ts - 2) ts

-- | The language a subtitle's name says it is, as a two-letter code:
-- any language known here, wanted or not. A two-letter code counts
-- only in the last two words of the name, since "it", "no", "de" and
-- "he" are words of titles too.
namedLang :: Text -> Near -> Maybe Text
namedLang video n = listToMaybe [ code | (code, _) <- iso6392, any (`elem` long code) span' || any (`elem` aliasesOf code) ending ]
  where
    span' = sayable video n
    ending = drop (length span' - 2) span'
    long code = filter ((> 2) . T.length) (aliasesOf code)

-- | A subtitle named as forced holds only the lines spoken in another
-- language, and is no subtitle of the whole video.
forced :: Near -> Bool
forced n = "forced" `elem` T.split (`elem` (" -_.,()[]/" :: String)) (T.toLower (nName n))

-- | What a subtitle's words say it is, as a two-letter code, where
-- that is one language.
codeOf :: Maybe Told -> Maybe Text
codeOf = \case
  Just (Tongue l) -> Just l
  Just (Script s) -> lookup s [ ("thai", "th"), ("kana", "ja"), ("hangul", "ko"), ("han", "zh"), ("greek", "el"), ("hebrew", "he"), ("devanagari", "hi") ]
  Nothing -> Nothing

-- | The language of a subtitle file: by its name, else by its words.
languageOf :: Text -> Near -> IO (Maybe Text)
languageOf video n = case namedLang video n of
  Just code -> pure (Just code)
  Nothing
    | not (isText (nName n)) -> pure Nothing
    | otherwise -> do
        size <- either (const 0) id <$> tryIO (getFileSize (nPath n))
        if size <= 0 || size > 8000000
          then pure Nothing
          else either (const Nothing) (codeOf . told . cWords . readCues (nName n) . decode) <$> tryIO (BS.readFile (nPath n))

-- | Move a video's own subtitles next to its new name. `source` is
-- the video where it lay, and `shared` says its folder is the queue's
-- own top. What comes back is the languages now there.
--
-- A subtitle of a wanted language goes to "base.LANG.ext", a forced
-- one to "base.LANG.forced.ext", one whose language neither its name
-- nor its words say to "base.und.ext". One of a language that is not
-- wanted stays where it is.
harvestLocal :: (String -> IO ()) -> [Text] -> Bool -> FilePath -> FilePath -> Text -> IO [Text]
harvestLocal say langs shared source targetFolder base = do
  let (eman, rid) = break (== '/') (reverse source)
      video = T.pack (reverse eman)
      folder = reverse (drop 1 rid)
  names <- listed folder
  near <- around folder
  let others = [ T.pack n | n <- names, isVideo (T.pack n), T.pack n /= video ]
      wanted = map normLang langs
      -- a forced one after the whole ones, so it never takes a
      -- language's plain name
      mine = sortOn (\n -> (forced n, nName n)) (own shared (T.pack (reverse (takeWhile (/= '/') (reverse folder)))) video others near)
  foldM (step wanted video) [] mine
  where
    step wanted video acc n = do
      lang <- languageOf video n
      case lang of
        Just code
          | code `notElem` wanted -> pure acc
          | otherwise -> do
              let dest = targetFolder <> "/" <> T.unpack (base <> "." <> code <> (if forced n then ".forced" else "") <> subExt (nName n))
                  with = if forced n || code `elem` acc then acc else acc <> [ code ]
              there <- doesPathExist dest
              if there
                then pure with
                else do
                  moved <- tryIO (renameFile (nPath n) dest)
                  case moved of
                    Right () -> say ("    SUB local " <> T.unpack code <> " -> " <> dest) >> pure with
                    Left why -> say ("    SUB local move failed: " <> why) >> pure acc
        Nothing -> do
          free <- firstFree [ targetFolder <> "/" <> T.unpack (base <> (if k == (1 :: Int) then ".und" else ".und." <> T.pack (show k)) <> subExt (nName n)) | k <- [ 1 .. 9 ] ]
          case free of
            Nothing -> pure acc
            Just dest -> do
              moved <- tryIO (renameFile (nPath n) dest)
              either (\why -> say ("    SUB local move failed: " <> why)) (\() -> say ("    SUB local (language not told) -> " <> dest)) moved
              pure acc
    firstFree [] = pure Nothing
    firstFree (p : rest) = doesPathExist p >>= \there -> if there then firstFree rest else pure (Just p)
