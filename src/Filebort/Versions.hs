-- | The copies of one movie in the library, sorted into editions (cuts
-- of different length) and versions (the same cut in different
-- quality), and the three Kodi lines an NFO carries for them.
--
-- Ported from uniDork's Versions and Versions.Stamp namespaces: the
-- same tolerance, the same scores, the same labels.
module Filebort.Versions
  ( MediaFacts (..)
  , Assigned (..)
  , Edition (..)
  , factsFromProbe
  , normalizedSeconds
  , relativeClose
  , clusterByCut
  , qualityScore
  , versionLabel
  , analyze
  , StampRow (..)
  , kodiLabelsForGroup
  , labelsFor
  , applyStamp
  , stripCrcSuffix
  ) where

import Data.List (sortOn)
import Data.Text (Text)
import Data.Text qualified as T
import Filebort.Nfo (escapeXml)
import Filebort.VideoFacts

data MediaFacts = MediaFacts
  { mFolderChecksum :: !Text
  , mCrc :: !Text
  , mSize :: !Integer
  , mDuration :: !Double
  , mFps :: !Double
  , mWidth, mHeight, mBitDepth :: !Int
  , mVideoCodec :: !Text
  , mVideoBitRate :: !(Maybe Integer)
  , mAudioCodec :: !Text
  , mAudioChannels :: !Int
  , mRawName :: !Text
  }
  deriving stock (Eq, Ord, Show)

data Assigned = Assigned
  { aFacts :: !MediaFacts
  , aScore :: !Integer
  , aVersionLabel :: !Text
  , aDefault :: !Bool
  }
  deriving stock (Eq, Show)

data Edition = Edition
  { eKey :: !Text
  , eLabel :: !Text
  , eRuntimeSec :: !Integer
  , eStandard :: !Bool
  , eMembers :: ![Assigned]
  }
  deriving stock (Eq, Show)

factsFromProbe :: Text -> Text -> Probed -> MediaFacts
factsFromProbe folder raw p =
  MediaFacts folder (pCrc p) (pSize p) (pDuration p) (vFps v) (vWidth v) (vHeight v) (vBitDepth v) (vCodec v) (vBitRate v) (maybe "" aCodec a) (maybe 0 aChannels a) raw
  where
    v = pVideo p
    a = primaryAudio p

referenceFps, sameCutTolerance :: Double
referenceFps = 24000 / 1001
sameCutTolerance = 1.5e-2

-- | A running time brought to film speed, so that a PAL copy (25
-- frames a second, 4% shorter) is seen as the same cut.
normalizedSeconds :: MediaFacts -> Double
normalizedSeconds f = if mFps f > 0 then mDuration f * mFps f / referenceFps else mDuration f

relativeClose :: Double -> Double -> Bool
relativeClose a b = let hi = max a b in hi <= 0 || abs (a - b) / hi <= sameCutTolerance

-- | Copies in order of length; one joins the cluster before it when
-- it is within the tolerance of that cluster's first.
clusterByCut :: [MediaFacts] -> [[MediaFacts]]
clusterByCut = reverse . map reverse . foldl go [] . sortOn (\f -> (normalizedSeconds f, f))
  where
    go acc f = case acc of
      active@(_ : _) : rest | relativeClose (normalizedSeconds (last active)) (normalizedSeconds f) -> (f : active) : rest
      _ -> [ f ] : acc

clusterRuntimeSec :: [MediaFacts] -> Double
clusterRuntimeSec c = if null c then 0 else sum (map normalizedSeconds c) / fromIntegral (length c)

resolutionRank :: Int -> Int -> Integer
resolutionRank w h
  | w >= 3000 || h >= 1700 = 5
  | w >= 2300 || h >= 1300 = 4
  | w >= 1800 || h >= 800 = 3
  | w >= 1100 || h >= 700 = 2
  | h >= 540 = 1
  | otherwise = 0

videoCodecRank :: Text -> Integer
videoCodecRank c
  | l == "av1" = 3
  | l `elem` [ "hevc", "h265", "x265" ] = 2
  | l `elem` [ "avc", "h264", "x264" ] = 1
  | otherwise = 0
  where
    l = T.toLower c

-- | uniDork: Relang.codecRank.
audioCodecRank :: Text -> Integer
audioCodecRank c
  | l `elem` [ "truehd", "dts-hd", "flac", "pcm_s24le", "pcm_s16le", "mlp" ] = 2
  | l `elem` [ "dts", "eac3", "ac3", "aac", "opus", "vorbis", "mp3" ] = 1
  | otherwise = 0
  where
    l = T.toLower c

qualityScore :: MediaFacts -> Integer
qualityScore f =
  resolutionRank (mWidth f) (mHeight f) * 1000000000
    + fromIntegral (mBitDepth f) * 10000000
    + maybe 0 (`div` 1000000) (mVideoBitRate f) * 10000
    + videoCodecRank (mVideoCodec f) * 1000
    + fromIntegral (mAudioChannels f) * 10
    + audioCodecRank (mAudioCodec f)

-- | The first of the best: a later copy has to score higher to win.
bestByScore :: [MediaFacts] -> Maybe MediaFacts
bestByScore = foldl (\acc f -> case acc of Just b | qualityScore f <= qualityScore b -> Just b; _ -> Just f) Nothing

versionLabel :: MediaFacts -> Text
versionLabel f = T.unwords [ vfTag (mWidth f) (mHeight f), vcTag (mVideoCodec f), T.pack (show (mBitDepth f)) <> "bit", "~" <> mCrc f ]

toMinutes :: Double -> Integer
toMinutes sec = max 0 (floor (sec / 60 + 0.5))

cutTokens :: [(Text, Text)]
cutTokens =
  [ ("director", "Director's Cut")
  , ("extended", "Extended Cut")
  , ("unrated", "Unrated Cut")
  , ("theatrical", "Theatrical Cut")
  , ("ultimate", "Ultimate Cut")
  , ("final cut", "Final Cut")
  , ("remaster", "Remastered")
  , ("imax", "IMAX Edition")
  ]

editionLabel :: [MediaFacts] -> Bool -> Double -> Double -> Text
editionLabel cluster isStd rt stdRt = case [ l | (needle, l) <- cutTokens, any (T.isInfixOf needle . T.toLower . mRawName) cluster ] of
  l : _ -> l
  []
    | isStd -> "Standard Cut (" <> mins <> "min)"
    | rt > stdRt -> "Extended Cut (" <> mins <> "min)"
    | otherwise -> "Alternate Cut (" <> mins <> "min)"
  where
    mins = T.pack (show (toMinutes rt))

-- | The first index with the least (or, by `better`, the most) value.
firstBest :: (a -> a -> Bool) -> [a] -> Maybe Int
firstBest better xs = fst <$> foldl (\acc (i, x) -> case acc of Just (_, b) | not (better x b) -> acc; _ -> Just (i, x)) Nothing (zip [ 0 .. ] xs)

-- | The editions of one movie. The standard cut is the cluster whose
-- length is nearest the runtime TMDB gives, or, with no runtime known,
-- the cluster holding the best copy. The default version is the best
-- copy of the standard cut.
analyze :: Maybe Int -> [MediaFacts] -> [Edition]
analyze canonicalMin facts = zipWith build [ 0 .. ] clusters
  where
    clusters = clusterByCut facts
    runtimes = map clusterRuntimeSec clusters
    byRuntime = canonicalMin >>= \m -> firstBest (<) [ abs (rt - fromIntegral (m * 60)) | rt <- runtimes ]
    byScore = firstBest (>) [ maybe 0 qualityScore (bestByScore c) | c <- clusters ]
    std = maybe byScore Just byRuntime
    stdRuntime = maybe 0 (runtimes !!) std
    defaultCrc = std >>= bestByScore . (clusters !!) >>= Just . mCrc
    build i cluster =
      let rt = clusterRuntimeSec cluster
          isStd = std == Just (i :: Int)
       in Edition ("rt-" <> T.pack (show (toMinutes rt))) (editionLabel cluster isStd rt stdRuntime) (max 0 (floor rt)) isStd [ Assigned f (qualityScore f) (versionLabel f) (defaultCrc == Just (mCrc f)) | f <- cluster ]

-- ---------------------------------------------------------------------
-- the stamp in movie.nfo

data StampRow = StampRow
  { sTmdb, sFolderChecksum, sEditionLabel, sVersionLabel :: !Text
  , sDefault :: !Bool
  }
  deriving stock (Eq, Show)

stripCrcSuffix :: Text -> Text
stripCrcSuffix = fst . T.breakOn " ~"

-- | Grouped by a key, the groups and their members in the order met.
groupBy' :: (a -> Text) -> [a] -> [(Text, [a])]
groupBy' key = foldl (\acc x -> upsert (key x) x acc) []
  where
    upsert k v = \case
      [] -> [ (k, [ v ]) ]
      (k', vs) : rest
        | k' == k -> (k', vs <> [ v ]) : rest
        | otherwise -> (k', vs) : upsert k v rest

-- | What Kodi shows for each copy of one movie: the edition alone when
-- it has one copy; the quality alone when the movie has one edition;
-- else both. Two copies of one quality keep their checksum apart.
kodiLabelsForGroup :: [StampRow] -> [(Text, (Text, Bool))]
kodiLabelsForGroup rows = concatMap edition editions
  where
    editions = groupBy' sEditionLabel rows
    multi = length editions > 1
    edition (label, members) =
      let quals = map (stripCrcSuffix . sVersionLabel) members
          single = length members == 1
          one r =
            let qual = stripCrcSuffix (sVersionLabel r)
                part = if length (filter (== qual) quals) > 1 then sVersionLabel r else qual
             in (sFolderChecksum r, (if single then label else if multi then label <> " " <> part else part, sDefault r))
       in map one members

-- | The stamps of every movie, by folder checksum.
labelsFor :: [StampRow] -> [(Text, (Text, Bool))]
labelsFor = concatMap (kodiLabelsForGroup . snd) . groupBy' sTmdb

isStampLine :: Text -> Bool
isStampLine l = any (`T.isInfixOf` l) [ "<hasvideoversions", "<isdefaultvideoversion", "<videoassettitle", "<videoassetid", "<videoassettype" ]

stampLines :: Text -> Bool -> [Text]
stampLines label isDef =
  [ "  <hasvideoversions>true</hasvideoversions>", "  <videoassettitle>" <> escapeXml label <> "</videoassettitle>" ]
    <> [ "  <isdefaultvideoversion>true</isdefaultvideoversion>" | isDef ]

-- | An NFO with its stamp lines taken out and, when a stamp is given,
-- the new ones put before </movie>. An NFO with no </movie> is left as
-- it is when a stamp is wanted.
applyStamp :: Maybe (Text, Bool) -> Text -> Text
applyStamp stamp nfo = case stamp of
  Nothing -> T.intercalate "\n" kept
  Just (label, isDef)
    | "</movie>" `T.isInfixOf` nfo -> T.intercalate "\n" (before <> stampLines label isDef <> after)
    | otherwise -> nfo
  where
    kept = filter (not . isStampLine) (T.splitOn "\n" nfo)
    (before, after) = break ("</movie>" `T.isInfixOf`) kept
