-- | The names uniDork gives: a movie's folder and file, a show's
-- folder, season folder and episode file.
--
-- Ported from uniDork's Rename.resolveTokenM, Rename.titleYearM,
-- Rename.fileExt, uniDork.renameNewCombined, Tv.Rename.splitTvFormat
-- and Tv.Rename.resolveEpisodeToken. The tokens:
--
--   {n} title        {y} year          {ny} "Title (Year)"
--   {gigabytes}      {minutes}         {crc32}
--   {vf} 1080p       {vc} x265         {bitdepth} 10
--   {resolution} 1920x1080             {mbps} 5.8 Mbps
--   {ac} EAC3        {channels} 5.1
--   TV only: {s} {s00} season, {e00} "01E02", {t} episode titles
--
-- A token nobody knows renders as nothing.
module Filebort.Naming
  ( Movie (..)
  , Job (..)
  , videoExtensions
  , isVideo
  , fileExt
  , basenameNoExt
  , splitMovieFormat
  , splitTvFormat
  , movieTarget
  , episodeTarget
  , movieToken
  , episodeToken
  ) where

import Data.List (find)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Filebort.Format (Part, parseFormat, render, sanitize)
import Filebort.VideoFacts

-- | A movie as TMDB has it.
data Movie = Movie
  { mTmdb :: !Int
  , mImdb :: !(Maybe Text)
  , mTitle :: !Text
  , mYear :: !(Maybe Int)
  , mRuntime :: !Int
  -- ^ minutes; 0 when TMDB has none
  }
  deriving stock (Eq, Show)

-- | One file of a show: which episodes it is, with their titles.
data Job = Job
  { jShow :: !Text
  , jFirstAired :: !(Maybe Int)
  , jSeason :: !Int
  , jEpisodes :: ![(Int, Text)]
  }
  deriving stock (Eq, Show)

videoExtensions :: [Text]
videoExtensions = [ ".mkv", ".mp4", ".m4v", ".avi", ".mov", ".wmv", ".flv", ".mpeg", ".mpg", ".m2ts", ".mts", ".ts", ".webm" ]

isVideo :: Text -> Bool
isVideo name = any (`T.isSuffixOf` T.toLower name) videoExtensions

-- | A video's extension, lower case with its dot, or nothing.
fileExt :: Text -> Text
fileExt path = fromMaybe "" (find (`T.isSuffixOf` T.toLower path) videoExtensions)

-- | A file name without what follows its last dot.
basenameNoExt :: Text -> Text
basenameNoExt name = case T.splitOn "." name of
  [ _ ] -> name
  parts -> T.intercalate "." (init parts)

-- | "folder/file": the file's format is after the last slash.
splitMovieFormat :: Text -> Either String ([Part], [Part])
splitMovieFormat full = case reverse (T.splitOn "/" full) of
  file : folder@(_ : _) -> Right (parseFormat (T.intercalate "/" (reverse folder)), parseFormat file)
  _ -> Left "the movie format must contain '/' separating the folder's format from the file's"

-- | "show/season/file", exactly.
splitTvFormat :: Text -> Either String ([Part], [Part], [Part])
splitTvFormat full = case T.splitOn "/" full of
  [ a, b, c ] -> Right (parseFormat a, parseFormat b, parseFormat c)
  _ -> Left "the TV format must contain exactly two '/': show, season, file"

shown :: (Show a) => a -> Text
shown = T.pack . show

-- | The tokens a movie and an episode share.
common :: Probed -> Text -> Maybe Text
common p = \case
  "gigabytes" -> Just (gigabytes (pSize p))
  "vf" -> Just (vfTag (vWidth v) (vHeight v))
  "vc" -> Just (vcTag (vCodec v))
  "bitdepth" -> Just (shown (vBitDepth v))
  "minutes" -> Just (shown (minutes (pDuration p)))
  "crc32" -> Just (pCrc p)
  "resolution" -> Just (resolutionStr (vWidth v) (vHeight v))
  "mbps" -> Just (mbps (effectiveBitRate (vBitRate v) (pSize p) (pDuration p)))
  "ac" -> Just (maybe "noaudio" (acTag . aCodec) (primaryAudio p))
  "channels" -> Just (maybe "0" (channelsTag . aChannels) (primaryAudio p))
  _ -> Nothing
  where
    v = pVideo p

movieToken :: Movie -> Probed -> Text -> Text
movieToken m p = \case
  "ny" -> sanitize (mTitle m) <> " (" <> year <> ")"
  "n" -> sanitize (mTitle m)
  "y" -> year
  other -> fromMaybe "" (common p other)
  where
    year = maybe "0000" shown (mYear m)

episodeToken :: Job -> Probed -> Text -> Text
episodeToken j p = \case
  "n" -> name
  "y" -> maybe "0000" shown (jFirstAired j)
  "ny" -> maybe name (\y -> name <> " (" <> shown y <> ")") (jFirstAired j)
  "s" -> shown (jSeason j)
  "s00" -> pad2 (jSeason j)
  "e00" -> T.intercalate "E" (map (pad2 . fst) (jEpisodes j))
  "t" -> sanitize (T.intercalate " + " (map snd (jEpisodes j)))
  other -> fromMaybe "" (common p other)
  where
    name = sanitize (jShow j)
    pad2 n = T.justifyRight 2 '0' (shown n)

-- | Where a movie goes under the buffer: the folder, and the video
-- file in it. The NFO beside it is always "movie.nfo".
movieTarget :: ([Part], [Part]) -> Movie -> Probed -> (Text, Text)
movieTarget (folder, file) m p = (render (movieToken m p) folder, render (movieToken m p) file <> fileExt (T.pack (pPath p)))

-- | Where an episode goes under the TV buffer: show folder, season
-- folder, file.
episodeTarget :: ([Part], [Part], [Part]) -> Job -> Probed -> (Text, Text, Text)
episodeTarget (showF, seasonF, file) j p = (render tok showF, render tok seasonF, render tok file <> fileExt (T.pack (pPath p)))
  where
    tok = episodeToken j p
