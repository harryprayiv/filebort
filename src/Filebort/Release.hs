-- | Reading a title and a year out of a release name, and weighing
-- what TMDB offers against them.
--
-- Ported from uniDork's Tmdb namespace (tokenize, cleanTitle,
-- normalize, tokenAsYear, findEnclosedYear, findYearIndex,
-- parseReleaseName, qualityTokens, tokenOverlapPercent,
-- scoreCandidate, releaseYear), Tv.Tmdb.scoreShow, and kernel.score
-- (tiedAtBest, popularityWinner, resolveTie, pickBest). The numbers
-- are uniDork's: 40 points to be considered at all, a tie broken only
-- by a candidate three times as popular as the next.
module Filebort.Release
  ( Parsed (..)
  , tokenize
  , cleanTitle
  , normalize
  , tokenAsYear
  , findEnclosedYearAny
  , findYearIndex
  , isQualityToken
  , parseReleaseName
  , releaseYear
  , overlapPercent
  , Candidate (..)
  , scoreMovie
  , scoreShow
  , scoreThreshold
  , tiedAtBest
  , resolveTie
  , pickBest
  ) where

import Data.Maybe (isJust, listToMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Read qualified as R

-- | What a release name was read as.
data Parsed = Parsed
  { rTitle :: !Text
  , rYear :: !Int
  }
  deriving stock (Eq, Show)

-- | Split at dots, underscores and spaces.
tokenize :: Text -> [Text]
tokenize = filter (not . T.null) . T.split (`elem` ("._ " :: String))

cleanTitle :: Text -> Text
cleanTitle = T.strip . T.intercalate " " . tokenize

-- | A title as titles are compared: lower case, quotes dropped, marks
-- turned to spaces, a leading "the", "an" or "a" dropped.
normalize :: Text -> Text
normalize t
  | Just rest <- T.stripPrefix "the " joined = rest
  | Just rest <- T.stripPrefix "an " joined = rest
  | Just rest <- T.stripPrefix "a " joined = rest
  | otherwise = joined
  where
    dropped = T.filter (`notElem` ("'\"`\8216\8217\8220\8221" :: String)) (T.toLower t)
    spaced = T.map (\c -> if c `elem` (".,:\42889\720;!?()[]{}-\8211\8212_&/" :: String) then ' ' else c) dropped
    joined = T.intercalate " " (filter (not . T.null) (T.splitOn " " spaced))

natOf :: Text -> Maybe Int
natOf t = case R.decimal t of
  Right (n, "") -> Just n
  _ -> Nothing

-- | Four digits from 1900 to 2030.
tokenAsYear :: Text -> Maybe Int
tokenAsYear t
  | T.length t == 4, Just n <- natOf t, n >= 1900, n <= 2030 = Just n
  | otherwise = Nothing

-- | "Title (1999) ..." or "Title [1999] ...": what is before the
-- bracket, and the year. Round brackets are tried first.
findEnclosedYearAny :: Text -> Maybe (Text, Int)
findEnclosedYearAny name = case enclosed '(' ')' of
  Just r -> Just r
  Nothing -> enclosed '[' ']'
  where
    enclosed open close = listToMaybe (mapMaybe (at open close) [ 0 .. T.length name - 1 ])
    at open close i
      | T.index name i == open
      , Just y <- tokenAsYear (T.take 4 (T.drop (i + 1) name))
      , T.take 1 (T.drop (i + 5) name) == T.singleton close =
          Just (T.strip (T.take i name), y)
      | otherwise = Nothing

-- | Which token is the year: the first year followed by a quality
-- token, else the last year. The first token is never the year, so
-- "1917.1080p" has none and "Blade.Runner.2049.2017" has 2017.
findYearIndex :: [Text] -> Maybe Int
findYearIndex tokens = case filter followed years of
  i : _ -> Just i
  [] -> if null years then Nothing else Just (last years)
  where
    years = [ i | (i, t) <- zip [ 0 .. ] tokens, i /= 0, isJust (tokenAsYear t) ]
    followed i = maybe False isQualityToken (listToMaybe (drop (i + 1) tokens))

isQualityToken :: Text -> Bool
isQualityToken t = T.toLower t `elem` qualityTokens

qualityTokens :: [Text]
qualityTokens =
  [ "1080p", "720p", "2160p", "4k", "480p", "576p", "uhd", "bluray", "blu-ray", "bdrip", "webrip", "web-dl", "webdl", "web"
  , "hdrip", "dvdrip", "hdtv", "remux", "cam", "ts", "telesync", "hdcam", "x264", "x265", "hevc", "avc", "h264", "h265", "av1"
  , "xvid", "ddp", "ddp5", "dts", "ac3", "aac", "atmos", "truehd", "flac", "eac3", "8bit", "10bit", "12bit", "hdr", "hdr10"
  , "hdr10+", "dv", "dolby", "amzn", "nf", "hulu", "atvp", "max", "dsnp", "mtv", "pmtp", "ma", "internal", "upscaled", "proper"
  , "repack", "unrated", "extended", "theatrical", "remastered", "anniversary", "directors"
  ]

-- | A release name read as a title and a year, or nothing when it has
-- no year to go by.
parseReleaseName :: Text -> Maybe Parsed
parseReleaseName name = case findEnclosedYearAny name of
  Just (before, year) ->
    let cleaned = cleanTitle before
     in if T.null cleaned then Nothing else Just (Parsed cleaned year)
  Nothing -> do
    let tokens = tokenize name
    i <- findYearIndex tokens
    year <- listToMaybe (drop i tokens) >>= tokenAsYear
    let title = T.strip (T.intercalate " " (filter (not . isQualityToken) (take i tokens)))
    if T.null title then Nothing else Just (Parsed title year)

-- | The year a TMDB date starts with.
releaseYear :: Text -> Maybe Int
releaseYear date = if T.length date < 4 then Nothing else tokenAsYear (T.take 4 date)

-- | How many of the shorter title's words the longer one has, in
-- hundredths.
overlapPercent :: Text -> Text -> Int
overlapPercent a b
  | null ta || null tb = 0
  | otherwise = length (filter (`elem` larger) smaller) * 100 `div` length smaller
  where
    toks = filter (not . T.null) . T.splitOn " "
    ta = toks a
    tb = toks b
    (smaller, larger) = if length ta < length tb then (ta, tb) else (tb, ta)

-- | What TMDB offers: a movie or a show.
data Candidate = Candidate
  { cId :: !Int
  , cTitle :: !Text
  , cOriginal :: !Text
  , cDate :: !Text
  , cPopularity :: !Double
  }
  deriving stock (Eq, Show)

titleScore :: Int -> Text -> Candidate -> Int
titleScore exact query c
  | q == t || q == o = exact
  | best >= 75 = 20
  | best >= 50 = 10
  | otherwise = 0
  where
    q = normalize query
    t = normalize (cTitle c)
    o = normalize (cOriginal c)
    best = max (overlapPercent q t) (overlapPercent q o)

yearScore :: Maybe Int -> Candidate -> Int
yearScore wanted c = case (wanted, releaseYear (cDate c)) of
  (Just py, Just ry)
    | ry == py -> 20
    | abs (ry - py) == 1 -> 10
  _ -> 0

-- | A movie: 30 for the title outright, 20 for the year, 50 for an id
-- an NFO gave.
scoreMovie :: Parsed -> Maybe Int -> Candidate -> Int
scoreMovie p hint c = (if hint == Just (cId c) then 50 else 0) + titleScore 30 (rTitle p) c + yearScore (Just (rYear p)) c

-- | A show: 40 for the title outright, since a show is often named
-- with no year at all.
scoreShow :: Text -> Maybe Int -> Maybe Int -> Candidate -> Int
scoreShow title year hint c = (if hint == Just (cId c) then 50 else 0) + titleScore 40 title c + yearScore year c

scoreThreshold :: Int
scoreThreshold = 40

-- | The candidates that share the best score, if the best is enough.
tiedAtBest :: [(a, Int)] -> Maybe (Int, [(a, Int)])
tiedAtBest [] = Nothing
tiedAtBest scored
  | best < scoreThreshold = Nothing
  | otherwise = Just (best, filter ((== best) . snd) scored)
  where
    best = maximum (map snd scored)

-- | One of several tied candidates, when it is over three times as
-- popular as the next. The first of two equally popular ones leads,
-- as in uniDork's fold.
resolveTie :: (a -> Double) -> [(a, b)] -> Maybe (a, b)
resolveTie _ [] = Nothing
resolveTie _ [ only ] = Just only
resolveTie popularity (first : rest) =
  let (winner, second) = foldl step (first, 0) rest
   in if second * 3 < popularity (fst winner) then Just winner else Nothing
  where
    step (best, runner) cur
      | p > popularity (fst best) = (cur, popularity (fst best))
      | p > runner = (best, p)
      | otherwise = (best, runner)
      where
        p = popularity (fst cur)

pickBest :: (a -> Double) -> [(a, Int)] -> Maybe (a, Int)
pickBest popularity scored = tiedAtBest scored >>= resolveTie popularity . snd
