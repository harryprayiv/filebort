-- | Reading a season and episode out of a TV file's name and the
-- folders it is in.
--
-- Ported from uniDork's Tv.Parse namespace, function for function,
-- with its test cases (test/EpisodeSpec.hs). "S01E02", "S01E01E02",
-- "S01E01-02", "1x004", "S01 E02", "Season 1 Episode 2", a version
-- suffix ("E02v2"), a year as the season ("S2024E01"), and, when the
-- name has none of those, a season folder with "401", "Ep 5", "1of6"
-- or a bare leading number in the file name.
module Filebort.Episode
  ( Ref (..)
  , ParsedEpisode (..)
  , refFromToken
  , eTokenEpisodes
  , parseEpisodeName
  , bareEpisode
  , nOfMEpisode
  , refFromFolders
  , seasonOfFolder
  , parseShowFolder
  , cleanShowQuery
  , tmdbTagFromFolders
  , imdbTagFromFolders
  , foldersOfPath
  , relFolders
  , isExtrasDir
  , isSampleName
  ) where

import Data.Char (isDigit)
import Data.Maybe (isJust, listToMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Filebort.Release (cleanTitle, findEnclosedYearAny, isQualityToken, tokenAsYear, tokenize)

data Ref = Ref
  { season :: !Int
  , episodes :: ![Int]
  }
  deriving stock (Eq, Show)

data ParsedEpisode = ParsedEpisode
  { titlePrefix :: !(Maybe Text)
  -- ^ what the name says before the season and episode
  , ref :: !Ref
  }
  deriving stock (Eq, Show)

digitsOnly :: Text -> Bool
digitsOnly t = not (T.null t) && T.all isDigit t

natOf :: Text -> Maybe Int
natOf t = if digitsOnly t && T.length t < 18 then Just (T.foldl' (\n c -> n * 10 + fromEnum c - 48) 0 t) else Nothing

seasonValid :: Int -> Bool
seasonValid s = s <= 99 || (s >= 1900 && s <= 2030)

-- | "02v2" is "02".
stripVersion :: Text -> Text
stripVersion t = case T.splitOn "v" t of
  [ _ ] -> t
  parts -> if digitsOnly (last parts) then T.intercalate "v" (init parts) else t

-- | "01" or "01-02": episode numbers joined by dashes.
epSegment :: Text -> Maybe [Int]
epSegment t =
  let parts = filter (not . T.null) (T.splitOn "-" t)
      nats = mapMaybe natOf parts
   in if not (null parts) && length nats == length parts then Just nats else Nothing

-- | One token that is a whole reference: "S01E02", "1x04". A season of
-- zero is specials; a reference whose episodes are all zero is filed
-- under season zero too, which is where TMDB keeps a special numbered
-- "S04E00".
refFromToken :: Text -> Maybe Ref
refFromToken tok
  | Just rest <- T.stripPrefix "s" lower = case T.splitOn "e" (stripVersion rest) of
      seasonSeg : epSegsRaw -> do
        s <- natOf seasonSeg
        let epSegs = filter (not . T.null) epSegsRaw
            parsed = mapMaybe epSegment epSegs
        if length parsed == length epSegs then finalize s (concat parsed) else Nothing
      [] -> Nothing
  | otherwise = case T.splitOn "x" lower of
      [ a, b ] | not (T.null a), not (T.null b) -> do
        s <- natOf a
        eps <- epSegment b
        if s <= 99 then finalize s eps else Nothing
      _ -> Nothing
  where
    lower = T.toLower tok
    finalize s eps
      | not (seasonValid s) || null eps || length eps > 3 || any (> 999) eps = Nothing
      | s == 0 = Just (Ref 0 eps)
      | any (/= 0) eps = Just (Ref s eps)
      | otherwise = Just (Ref 0 eps)

-- | "E02", "E02E03", "E02-03" on their own, after a season token.
eTokenEpisodes :: Text -> Maybe [Int]
eTokenEpisodes tok
  | not ("e" `T.isPrefixOf` lower) = Nothing
  | otherwise =
      let segs = filter (not . T.null) (T.splitOn "e" lower)
          parsed = mapMaybe epSegment segs
       in if not (null segs) && length parsed == length segs then Just (concat parsed) else Nothing
  where
    lower = stripVersion (T.toLower tok)

-- | "S01" as a season.
sTokenSeason :: Text -> Maybe Int
sTokenSeason t = do
  rest <- T.stripPrefix "s" (T.toLower t)
  n <- natOf rest
  if seasonValid n then Just n else Nothing

seasonNat :: Text -> Maybe Int
seasonNat t = natOf t >>= \n -> if seasonValid n then Just n else Nothing

plainEpisode :: Text -> Maybe Int
plainEpisode t = natOf t >>= \n -> if n >= 1 && n <= 999 then Just n else Nothing

nth :: Int -> [a] -> Maybe a
nth i = listToMaybe . drop i

indexed :: [a] -> [(Int, a)]
indexed = zip [ 0 .. ]

-- | The number after "ep", "episode", "part" or "pt".
episodeAfterMarker :: [Text] -> Maybe Int
episodeAfterMarker tokens =
  listToMaybe
    [ e | (i, t) <- indexed tokens, T.toLower t `elem` [ "ep", "episode", "part", "pt" ], Just e <- [ nth (i + 1) tokens >>= plainEpisode ] ]

-- | Several references in one name, "1x087 - 1x088": the first, with
-- the episodes of the later ones of the same season added, three at
-- most.
mergeAdjacentRefs :: [(Int, Ref)] -> Maybe (Int, Ref)
mergeAdjacentRefs [] = Nothing
mergeAdjacentRefs ((i, r0) : rest) = Just (i, foldl step r0 (map snd rest))
  where
    step acc r =
      let merged = episodes acc <> episodes r
       in if season r == season r0 && length merged <= 3 then Ref (season r0) merged else acc

scanAdjacentSE :: [Text] -> Maybe (Int, Ref)
scanAdjacentSE tokens =
  listToMaybe [ (i, Ref s eps) | (i, t) <- indexed tokens, Just s <- [ sTokenSeason t ], Just eps <- [ nth (i + 1) tokens >>= eTokenEpisodes ] ]

scanSeasonWordEpisode :: [Text] -> Maybe (Int, Ref)
scanSeasonWordEpisode tokens =
  listToMaybe
    [ (i, Ref s [ e ])
    | (i, t) <- indexed tokens
    , Just (s, restAt) <- [ seasonAndRest i t ]
    , Just e <- [ episodeAfterMarker (drop restAt tokens) ]
    ]
  where
    seasonAndRest i t
      | T.toLower t `elem` [ "season", "series" ] = (\s -> (s, i + 2)) <$> (nth (i + 1) tokens >>= seasonNat)
      | otherwise = (\s -> (s, i + 1)) <$> sTokenSeason t

-- | A file's name, without its extension, read as an episode.
parseEpisodeName :: Text -> Maybe ParsedEpisode
parseEpisodeName name = case mergeAdjacentRefs single of
  Just hit -> Just (build hit)
  Nothing -> case scanAdjacentSE tokens of
    Just hit -> Just (build hit)
    Nothing -> build <$> scanSeasonWordEpisode tokens
  where
    tokens = tokenize name
    single = [ (i, r) | (i, t) <- indexed tokens, Just r <- [ refFromToken t ] ]
    build (i, r) =
      let title = cleanTitle (T.intercalate " " (take i tokens))
       in ParsedEpisode (if T.null title then Nothing else Just title) r

-- | "401" in season 4 is episode 1.
concatEpisode :: Int -> Text -> Maybe Int
concatEpisode s tok
  | digitsOnly tok
  , Just epStr <- T.stripPrefix (T.pack (show s)) tok
  , T.length epStr == 2
  , Just e <- natOf epStr
  , e >= 1
  , e <= 99 =
      Just e
  | otherwise = Nothing

-- | "1of6".
nOfMEpisode :: Text -> Maybe Int
nOfMEpisode tok = case T.breakOn "of" (T.toLower tok) of
  (_, "") -> Nothing
  (before, after) -> if digitsOnly before && digitsOnly (T.drop 2 after) then plainEpisode before else Nothing

-- | The episode in a name that has no season in it, given the season
-- its folder says.
bareEpisode :: Maybe Int -> Text -> Maybe Int
bareEpisode seasonOpt fileName = firstJust [ fromConcat, episodeAfterMarker tokens, listToMaybe (mapMaybe nOfMEpisode tokens), listToMaybe tokens >>= plainEpisode ]
  where
    tokens = tokenize fileName
    fromConcat = seasonOpt >>= \s -> listToMaybe (mapMaybe (concatEpisode s) tokens)
    firstJust = listToMaybe . mapMaybe id

-- | The season a folder's name gives: "Season 4", "S6 Death Comes to
-- Town".
seasonOfFolder :: Text -> Maybe Int
seasonOfFolder name = case listToMaybe [ s | (i, t) <- indexed tokens, T.toLower t == "season", Just s <- [ nth (i + 1) tokens >>= seasonNat ] ] of
  Just s -> Just s
  Nothing -> listToMaybe (mapMaybe sTokenSeason tokens)
  where
    tokens = tokenize name

-- | The season from the nearest folder that names one, and the episode
-- from the file's name.
refFromFolders :: [Text] -> Text -> Maybe Ref
refFromFolders folders fileName = do
  s <- listToMaybe (mapMaybe seasonOfFolder (reverse folders))
  e <- bareEpisode (Just s) fileName
  Just (Ref s [ e ])

isSeasonOnly :: Text -> Bool
isSeasonOnly t = case T.stripPrefix "s" (T.toLower t) >>= natOf of
  Just n -> n <= 99
  Nothing -> False

-- | Where a show's title stops in a folder name.
isCutToken :: Text -> Bool
isCutToken t = isJust (refFromToken t) || isSeasonOnly t || isJust (tokenAsYear t) || isQualityToken t || T.toLower t `elem` [ "season", "complete" ]

-- | A show folder's name as a title and perhaps a year.
parseShowFolder :: Text -> Maybe (Text, Maybe Int)
parseShowFolder name = case findEnclosedYearAny name of
  Just (before, y) ->
    let cleaned = cleanTitle before
     in if T.null cleaned then Nothing else Just (cleaned, Just y)
  Nothing ->
    let t = T.strip (T.intercalate " " (takeWhile (not . isCutToken) (tokenize name)))
     in if T.null t then Nothing else Just (t, Nothing)

titleCutToken :: Text -> Bool
titleCutToken t =
  T.toLower t `elem` [ "season", "seasons", "stagione", "stagioni", "saison", "saisons", "temporada", "staffel", "collection", "complete", "tvrip" ]
    || isSeasonOnly t
    || isJust (refFromToken t)
    || isQualityToken t

-- | A title as it is searched for: cut at the first word that is not
-- part of it, with "the", "a", "an" and stray marks dropped from the
-- end.
cleanShowQuery :: Text -> (Text, Maybe Int)
cleanShowQuery raw = case findEnclosedYearAny raw of
  Just (before, y) -> (cut before, Just y)
  Nothing -> (cut raw, Nothing)
  where
    cut name = T.strip (T.intercalate " " (dropTrailingNoise (takeWhile (not . titleCutToken) (tokenize name))))
    dropTrailingNoise = reverse . dropWhile noise . reverse
    noise t = T.toLower t `elem` [ "the", "a", "an", "-", "\8211", "\8212", "+", "&", ":", "_" ]

-- | "{tmdb-1274}" in a folder's name.
braceTagValue :: Text -> Text -> Maybe Text
braceTagValue key name = case T.breakOn open name of
  (_, "") -> Nothing
  (_, found) -> case T.breakOn "}" (T.drop (T.length open) found) of
    (_, "") -> Nothing
    (value, _) -> Just (T.strip value)
  where
    open = "{" <> key <> "-"

tmdbTagFromFolders :: [Text] -> Maybe Int
tmdbTagFromFolders = listToMaybe . mapMaybe tag
  where
    tag name = case braceTagValue "tmdb" name of
      Just v -> natOf (T.strip v)
      Nothing -> braceTagValue "tmdbid" name >>= natOf . T.strip

imdbTagFromFolders :: [Text] -> Maybe Text
imdbTagFromFolders = listToMaybe . mapMaybe tag
  where
    tag name = do
      v <- maybe (braceTagValue "imdbid" name) Just (braceTagValue "imdb" name)
      if "tt" `T.isPrefixOf` T.strip v then Just (T.strip v) else Nothing

-- | Every folder of a path, without the file.
foldersOfPath :: Text -> [Text]
foldersOfPath full = case filter (not . T.null) (T.splitOn "/" full) of
  [] -> []
  parts -> init parts

-- | The folders between a root and a file.
relFolders :: Text -> Text -> [Text]
relFolders root full = foldersOfPath (maybe full id (T.stripPrefix (root <> "/") full))

-- | A folder the TV intake walk does not go into.
isExtrasDir :: Text -> Bool
isExtrasDir name =
  T.toLower (T.strip name)
    `elem` [ "featurettes", "featuretts", "extras", "extra", "special features", "deleted scenes", "behind the scenes", "bonus", "bonus features", "interviews"
           , "trailers", "trailer", "samples", "sample", "subs", "subtitles", "proof", "screens", "screenshots", "artwork", "covers", "@eadir"
           ]

isSampleName :: Text -> Bool
isSampleName = T.isInfixOf "sample" . T.toLower
