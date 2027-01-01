-- | The copies of one movie in the library, sorted into editions (cuts
-- of different length or name) and versions (the same cut in different
-- quality), and the three Kodi lines an NFO carries for them.
--
-- The scores, the version labels and the stamp are uniDork's (its
-- Versions and Versions.Stamp namespaces). How copies are told apart
-- is not, since 2027-01-01: .inference/filebort.allium, Versions.
-- uniDork took every library folder for a copy, so the two halves of a
-- movie in two files were two cuts; it multiplied every length by its
-- frame rate over film's, so a copy at 29.97 frames a second was a
-- quarter longer than it is; and it looked for a cut's name in a name
-- the renamer had already written over.
module Filebort.Versions
  ( MediaFacts (..)
  , Assigned (..)
  , Edition (..)
  , factsFromProbe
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

import Data.Char (isAlpha)
import Data.List (nub, sortOn)
import Data.Maybe (isJust, listToMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Filebort.Nfo (escapeXml)
import Filebort.Runtimes (Parts (..), Seen (..), compared, cutLabels, cutNamed, partNumber, partSets, tolerance)
import Filebort.VideoFacts

-- | One library folder of a movie.
data MediaFacts = MediaFacts
  { mFolderChecksum :: !Text
  , mCrc :: !Text
  , mSize :: !Integer
  , mDuration :: !Double
  -- ^ the seconds it plays for; of its parts together when the folder
  -- holds the parts (mWhole)
  , mFps :: !Double
  , mWidth, mHeight, mBitDepth :: !Int
  , mVideoCodec :: !Text
  , mVideoBitRate :: !(Maybe Integer)
  , mAudioCodec :: !Text
  , mAudioChannels :: !Int
  , mRawName :: !Text
  -- ^ its video's name as it was downloaded, where that is known, with
  -- the movie's own title taken out (Runtimes.withoutTitle): a cut and
  -- a part are looked for in it
  , mWhole :: !Bool
  -- ^ the folder holds the parts of the movie, counted together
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

-- | A folder's facts: its checksum, the name to look in, the seconds
-- it plays for, whether those are of its parts together, and its probe.
factsFromProbe :: Text -> Text -> Double -> Bool -> Probed -> MediaFacts
factsFromProbe folder raw seconds whole p =
  MediaFacts folder (pCrc p) (pSize p) seconds (vFps v) (vWidth v) (vHeight v) (vBitDepth v) (vCodec v) (vBitRate v) (maybe "" aCodec a) (maybe 0 aChannels a) raw whole
  where
    v = pVideo p
    a = primaryAudio p

referenceFps, sameCutTolerance :: Double
referenceFps = 24000 / 1001
sameCutTolerance = 1.5e-2

relativeClose :: Double -> Double -> Bool
relativeClose a b = let hi = max a b in hi <= 0 || abs (a - b) / hi <= sameCutTolerance

-- | Things in order of length; one joins the cluster before it when it
-- is within the tolerance of that cluster's first.
clusterByCut :: (a -> Double) -> [a] -> [[a]]
clusterByCut len = reverse . map (reverse . snd) . foldl go [] . sortOn len
  where
    go acc x = case acc of
      (first, members) : rest | relativeClose first (len x) -> (first, x : members) : rest
      _ -> (len x, [ x ]) : acc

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

-- | The first of the best: a later one has to score higher to win.
bestBy :: (a -> Integer) -> [a] -> Maybe a
bestBy score = foldl (\acc x -> case acc of Just b | score x <= score b -> Just b; _ -> Just x) Nothing

versionLabel :: MediaFacts -> Text
versionLabel f = T.unwords [ vfTag (mWidth f) (mHeight f), vcTag (mVideoCodec f), T.pack (show (mBitDepth f)) <> "bit", "~" <> mCrc f ]

toMinutes :: Double -> Integer
toMinutes sec = max 0 (floor (sec / 60 + 0.5))

-- | The first index with the least (or, by `better`, the most) value.
firstBest :: (a -> a -> Bool) -> [a] -> Maybe Int
firstBest better xs = fst <$> foldl (\acc (i, x) -> case acc of Just (_, b) | not (better x b) -> acc; _ -> Just (i, x)) Nothing (zip [ 0 .. ] xs)

-- | One whole copy of the movie: a folder, or the folders that are its
-- parts in their order.
data Copy = Copy
  { cParts :: ![MediaFacts]
  , cSeconds :: !Double
  , cScore :: !Integer
  }

-- | An edition before its label is settled.
data Draft = Draft
  { dKey :: !Text
  , dLabel :: !Text
  , dNamed :: !Bool
  -- ^ the label is a cut's name, not a length
  , dSeconds :: !Double
  , dStandard :: !Bool
  , dCopies :: ![Copy]
  }

-- | The editions of one movie, from its library folders and the
-- runtime, in minutes, where one is known.
--
-- Folders become whole copies first. A folder is one copy. Folders
-- that are the parts of one copy (Runtimes.partSets) are one copy as
-- long as their sum. A part left over is no copy: it goes to an
-- edition of its own, "Incomplete (parts)", and is in no cut.
--
-- Whole copies within 1.5 percent of one another in length are one
-- cluster, and the standard cluster is the one nearest the runtime,
-- or, with no runtime, the one holding the best copy. Inside a cluster
-- the copies whose names say a cut are an edition of that name, apart
-- from the ones whose names say none; in the standard cluster a copy
-- named theatrical stays with the ones that say none.
--
-- The default version is the best copy of the standard edition. A
-- copy in one file wins over parts that score the same, and when parts
-- win the default is their first part.
analyze :: Maybe Int -> [MediaFacts] -> [Edition]
analyze canonicalMin facts = map finish drafts <> [ incomplete | not (null leftover) ]
  where
    expected = (\m -> fromIntegral (m * 60)) <$> canonicalMin :: Maybe Double
    pal f = mFps f > 24.9 && mFps f < 25.1
    slowed x = x * 25 / referenceFps
    seenOf f = Seen (mFolderChecksum f) (mRawName f) (mDuration f) (pal f) (mWidth f, mHeight f, mVideoCodec f) (mWhole f)
    factsOf s = [ f | f <- facts, mFolderChecksum f == sKey s ]

    -- the folders that are parts
    found = partSets expected (map seenOf facts)
    sets = filter ((>= 2) . length) (map (concatMap factsOf) (pFit found <> pNamed found))
    inSets = map mFolderChecksum (concat sets)
    spare = map sKey (pSpare found)
    tooShort f = case expected of
      Nothing -> True
      Just e -> let l = compared e (seenOf f) in l < e && abs (l - e) > tolerance e
    namedPart f = not (mWhole f) && mDuration f > 0 && cutNamed (mRawName f) == Nothing && isJust (partNumber (mRawName f)) && tooShort f
    stray f = mFolderChecksum f `notElem` inSets && (mFolderChecksum f `elem` spare || namedPart f)
    leftover = filter stray facts
    singles = [ f | f <- facts, mFolderChecksum f `notElem` inSets, not (stray f) ]

    -- the length a copy is clustered by
    lengthOf f = case expected of
      Just e -> compared e (seenOf f)
      Nothing
        | pal f && not (near (mDuration f)) && near (slowed (mDuration f)) -> slowed (mDuration f)
        | otherwise -> mDuration f
      where
        near x = any (relativeClose x . mDuration) [ o | o <- singles, not (pal o) ]
    lengthOfSet ps =
      let asPlayed = sum (map mDuration ps)
       in case expected of
            Just e | all pal ps && abs (slowed asPlayed - e) < abs (asPlayed - e) -> slowed asPlayed
            _ -> asPlayed
    -- copies in one file come first, so that they win over parts that
    -- score the same
    copies = [ Copy [ f ] (lengthOf f) (qualityScore f) | f <- singles ] <> [ Copy ps (lengthOfSet ps) (minimum (map qualityScore ps)) | ps <- sets ]
    inOneFile c = length (cParts c) == 1
    bestCopy cs = bestBy cScore (filter inOneFile cs <> filter (not . inOneFile) cs)

    clusters = clusterByCut cSeconds copies
    meanOf c = if null c then 0 else sum (map cSeconds c) / fromIntegral (length c)
    runtimes = map meanOf clusters
    byRuntime = expected >>= \e -> firstBest (<) [ abs (rt - e) | rt <- runtimes ]
    byScore = firstBest (>) [ maybe 0 cScore (bestCopy c) | c <- clusters ]
    std = maybe byScore Just byRuntime
    stdRuntime = maybe 0 (\i -> sum (take 1 (drop i runtimes))) std

    cutOf c = listToMaybe [ l | l <- cutLabels, l `elem` mapMaybe (cutNamed . mRawName) (cParts c) ]
    minutesSaid rt = T.pack (show (toMinutes rt)) <> "min"
    draftsOf i cluster =
      let isStd = std == Just (i :: Int)
          rt = meanOf cluster
          theatrical = "Theatrical Cut"
          -- in the standard cluster, theatrical is the cut that says nothing
          named c = case cutOf c of
            Just l | isStd && l == theatrical -> Nothing
            other -> other
          plain = [ c | c <- cluster, named c == Nothing ]
          saysTheatrical = any ((== Just theatrical) . cutOf) plain
          byLength
            | isStd = "Standard Cut (" <> minutesSaid rt <> ")"
            | rt > stdRuntime = "Extended Cut (" <> minutesSaid rt <> ")"
            | otherwise = "Alternate Cut (" <> minutesSaid rt <> ")"
          key = "rt-" <> T.pack (show (toMinutes rt))
          groups =
            [ (key, if saysTheatrical then theatrical else byLength, saysTheatrical, plain) | not (null plain) ]
              <> [ (key <> "-" <> T.filter isAlpha (T.toLower l), l, True, cs) | l <- cutLabels, let cs = [ c | c <- cluster, named c == Just l ], not (null cs) ]
       in zipWith (\j (k, label, isName, cs) -> Draft k label isName rt (isStd && j == (0 :: Int)) cs) [ 0 .. ] groups
    drafts = concat (zipWith draftsOf [ 0 .. ] clusters)

    -- a cut's name borne by two editions gets each one's minutes
    repeated l = length [ () | d <- drafts, dNamed d, dLabel d == l ] > 1
    labelOf d = if dNamed d && repeated (dLabel d) then dLabel d <> " (" <> minutesSaid (dSeconds d) <> ")" else dLabel d

    defaultFolder = case bestCopy (concat [ dCopies d | d <- drafts, dStandard d ]) of
      Just c -> mFolderChecksum <$> listToMaybe (cParts c)
      Nothing -> mFolderChecksum <$> bestBy qualityScore leftover
    isDefault f = defaultFolder == Just (mFolderChecksum f)

    numbered ps = let ks = map (partNumber . mRawName) ps in all isJust ks && length (nub ks) == length ks
    membersOf c = case cParts c of
      [ f ] -> [ Assigned f (cScore c) (versionLabel f) (isDefault f) ]
      ps ->
        let n = T.pack (show (length ps))
            said k = if numbered ps then "Part " <> T.pack (show (k :: Int)) <> " of " <> n else "One of " <> n <> " parts"
         in zipWith (\k f -> Assigned f (cScore c) (said k <> " " <> versionLabel f) (isDefault f)) [ 1 .. ] ps
    finish d = Edition (dKey d) (labelOf d) (max 0 (floor (dSeconds d))) (dStandard d) (concatMap membersOf (dCopies d))

    incomplete =
      Edition
        "parts"
        "Incomplete (parts)"
        0
        False
        [ Assigned f (qualityScore f) (maybe "A part" (\k -> "Part " <> T.pack (show k)) (partNumber (mRawName f)) <> " " <> versionLabel f) (isDefault f) | f <- leftover ]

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
