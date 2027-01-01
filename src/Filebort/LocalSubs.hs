-- | The subtitle files that came with a download, taken along when its
-- video is renamed.
--
-- Ported from uniDork's Subs.harvestLocal, collectLocalSubs,
-- subsInDir, detectLang, freeUndPath, subExt, normLang, and Relang's
-- toIso6392, titleAliases, titleSeparators and splitMany. A subtitle
-- beside the video, or in a folder called subs, subtitles or sub, is
-- moved next to the renamed video as "base.LANG.ext" when its name
-- says which of the wanted languages it is, and as "base.und.ext"
-- when it does not.
module Filebort.LocalSubs
  ( subtitleExtensions
  , isSubtitleFile
  , detectLang
  , aliasesOf
  , normLang
  , harvestLocal
  ) where

import Control.Exception (IOException, try)
import Control.Monad (foldM)
import Data.List (find, nub)
import Data.Text (Text)
import Data.Text qualified as T
import Filebort.Naming (basenameNoExt)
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
toIso6392 l =
  lookup
    l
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

-- | Move the subtitles around a source video next to its new name.
-- What comes back is the languages now there.
harvestLocal :: (String -> IO ()) -> [Text] -> FilePath -> FilePath -> Text -> IO [Text]
harvestLocal say langs sourceFolder targetFolder base = do
  names <- listed sourceFolder
  here <- fmap concat . mapM (\n -> (\d -> [ (sourceFolder <> "/" <> n, T.pack n) | not d, isSubtitleFile (T.pack n) ]) <$> doesDirectoryExist (sourceFolder <> "/" <> n)) $ names
  deeper <- fmap concat . mapM (\n -> doesDirectoryExist (sourceFolder <> "/" <> n) >>= \d -> if d && T.toLower (T.pack n) `elem` [ "subs", "subtitles", "sub" ] then (\inner -> [ (sourceFolder <> "/" <> n <> "/" <> i, T.pack i) | i <- inner, isSubtitleFile (T.pack i) ]) <$> listed (sourceFolder <> "/" <> n) else pure []) $ names
  foldM step [] (here <> deeper)
  where
    step acc (path, name) = case detectLang langs name of
      Just l -> do
        let code = normLang l
            dest = targetFolder <> "/" <> T.unpack (base <> "." <> code <> subExt name)
            with = if code `elem` acc then acc else acc <> [ code ]
        there <- doesPathExist dest
        if there
          then pure with
          else do
            moved <- tryIO (renameFile path dest)
            case moved of
              Right () -> say ("    SUB local " <> T.unpack code <> " -> " <> dest) >> pure with
              Left why -> say ("    SUB local move failed: " <> why) >> pure acc
      Nothing -> do
        free <- firstFree [ targetFolder <> "/" <> T.unpack (base <> (if n == (1 :: Int) then ".und" else ".und." <> T.pack (show n)) <> subExt name) | n <- [ 1 .. 9 ] ]
        case free of
          Nothing -> pure acc
          Just dest -> do
            moved <- tryIO (renameFile path dest)
            either (\why -> say ("    SUB local move failed: " <> why)) (\() -> say ("    SUB local (unknown lang) -> " <> dest)) moved
            pure acc
    firstFree [] = pure Nothing
    firstFree (p : rest) = doesPathExist p >>= \there -> if there then firstFree rest else pure (Just p)
