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
  , plainMarks
  , namesAfterSeries
  , normalize
  , unaccent
  , tokenAsYear
  , findEnclosedYearAny
  , findYearIndex
  , isQualityToken
  , parseReleaseName
  , readName
  , releaseYear
  , overlapPercent
  , Candidate (..)
  , scoreMovie
  , scoreMovies
  , sameTitle
  , scoreShow
  , scoreThreshold
  , tiedAtBest
  , resolveTie
  , pickBest
  ) where

import Data.Map.Strict qualified as M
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

-- | The marks a file's name cannot hold, or that are awkward in one,
-- are often written with a character that looks the same: a colon as
-- U+A789 or U+FF1A, a question mark as U+FF1F. Each is the plain mark
-- here, so that a title is asked for and shown as it is written
-- everywhere else.
plainMarks :: Text -> Text
plainMarks = T.map (\c -> M.findWithDefault c c marks)
  where
    marks =
      M.fromList $
        zip "\42889\65306\8758\720\1417" (repeat ':')
          <> zip "\65295\8260\8725\10744" (repeat '/')
          <> zip "\65340\8726\10741" (repeat '\\')
          <> zip "\8216\8217\700\65287" (repeat '\'')
          <> zip "\8220\8221\65282" (repeat '"')
          <> zip "\65290\8727" (repeat '*')
          <> zip "\65372\8739" (repeat '|')
          <> [ ('\65311', '?'), ('\65281', '!'), ('\65286', '&'), ('\65308', '<'), ('\65310', '>'), ('\160', ' ') ]

-- | What a title calls the movie after the name of its series:
-- "Wallace & Gromit: The Wrong Trousers" has "The Wrong Trousers". A
-- title with several such marks has a name after each, the longest
-- first (.inference/filebort.allium, SeriesBeforeTitle).
namesAfterSeries :: Text -> [Text]
namesAfterSeries title = filter (not . T.null . normalize) (map (T.intercalate " ") (after (T.words (T.replace ":" ": " (plainMarks title)))))
  where
    after = \case
      w : rest@(_ : _)
        | ":" `T.isSuffixOf` w || w `elem` [ "-", "\8211", "\8212" ] -> rest : after rest
        | otherwise -> after rest
      _ -> []

-- | A title as titles are compared: lower case, accents taken off the
-- Latin letters, quotes and asterisks dropped, marks turned to spaces,
-- "+" read as "plus" and "&" as "and", a raised digit read as the digit standing apart,
-- a leading "the", "an" or "a" dropped. So "Zat\244ichi" is "zatoichi",
-- "M*A*S*H" is "mash", "The Great Buddha+" is "great buddha plus" and
-- "The Accountant\178" is "accountant 2".
normalize :: Text -> Text
normalize t
  | Just rest <- T.stripPrefix "the " joined = rest
  | Just rest <- T.stripPrefix "an " joined = rest
  | Just rest <- T.stripPrefix "a " joined = rest
  | otherwise = joined
  where
    dropped = T.filter (`notElem` ("'\"`*" :: String)) (T.toLower (unaccent (plainMarks t)))
    spaced = T.concatMap mark dropped
    mark c
      | c `elem` (".,:;!?()[]{}<>|\\-\8211\8212_/" :: String) = " "
      | c == '&' = " and "
      | c == '+' = " plus "
      | Just d <- lookup c raised = T.pack [ ' ', d ]
      | otherwise = T.singleton c
    raised = zip "\8304\185\178\179\8308\8309\8310\8311\8312\8313" "0123456789"
    joined = T.intercalate " " (filter (not . T.null) (T.splitOn " " spaced))

-- | The Latin letters with their accents off: every letter from U+00C0
-- to U+024F that is a plain letter with marks on it, and the joined
-- and barred ones (ae, oe, ss, o, l, d, th) written out. Other writing
-- is left as it is.
unaccent :: Text -> Text
unaccent = T.concatMap one
  where
    one c
      | c < '\192' = T.singleton c
      | Just bare <- M.lookup c single = T.singleton bare
      | Just written <- lookup c several = written
      | otherwise = T.singleton c
    single = M.fromList (zip accented plain)
    accented = "\192\&\193\&\194\&\195\&\196\&\197\&\199\&\200\&\201\&\202\&\203\&\204\&\205\&\206\&\207\&\209\&\210\&\211\&\212\&\213\&\214\&\217\&\218\&\219\&\220\&\221\&\224\&\225\&\226\&\227\&\228\&\229\&\231\&\232\&\233\&\234\&\235\&\236\&\237\&\238\&\239\&\241\&\242\&\243\&\244\&\245\&\246\&\249\&\250\&\251\&\252\&\253\&\255\&\256\&\257\&\258\&\259\&\260\&\261\&\262\&\263\&\264\&\265\&\266\&\267\&\268\&\269\&\270\&\271\&\274\&\275\&\276\&\277\&\278\&\279\&\280\&\281\&\282\&\283\&\284\&\285\&\286\&\287\&\288\&\289\&\290\&\291\&\292\&\293\&\296\&\297\&\298\&\299\&\300\&\301\&\302\&\303\&\304\&\308\&\309\&\310\&\311\&\313\&\314\&\315\&\316\&\317\&\318\&\323\&\324\&\325\&\326\&\327\&\328\&\332\&\333\&\334\&\335\&\336\&\337\&\340\&\341\&\342\&\343\&\344\&\345\&\346\&\347\&\348\&\349\&\350\&\351\&\352\&\353\&\354\&\355\&\356\&\357\&\360\&\361\&\362\&\363\&\364\&\365\&\366\&\367\&\368\&\369\&\370\&\371\&\372\&\373\&\374\&\375\&\376\&\377\&\378\&\379\&\380\&\381\&\382\&\416\&\417\&\431\&\432\&\461\&\462\&\463\&\464\&\465\&\466\&\467\&\468\&\469\&\470\&\471\&\472\&\473\&\474\&\475\&\476\&\478\&\479\&\480\&\481\&\486\&\487\&\488\&\489\&\490\&\491\&\492\&\493\&\496\&\500\&\501\&\504\&\505\&\506\&\507\&\512\&\513\&\514\&\515\&\516\&\517\&\518\&\519\&\520\&\521\&\522\&\523\&\524\&\525\&\526\&\527\&\528\&\529\&\530\&\531\&\532\&\533\&\534\&\535\&\536\&\537\&\538\&\539\&\542\&\543\&\550\&\551\&\552\&\553\&\554\&\555\&\556\&\557\&\558\&\559\&\560\&\561\&\562\&\563\&"
    plain = "AAAAAACEEEEIIIINOOOOOUUUUYaaaaaaceeeeiiiinooooouuuuyyAaAaAaCcCcCcCcDdEeEeEeEeEeGgGgGgGgHhIiIiIiIiIJjKkLlLlLlNnNnNnOoOoOoRrRrRrSsSsSsSsTtTtUuUuUuUuUuUuWwYyYZzZzZzOoUuAaIiOoUuUuUuUuUuAaAaGgKkOoOojGgNnAaAaAaEeEeIiIiOoOoRrRrUuUuSsTtHhAaEeOoOoOoOoYy"
    several = [ ('\198', "AE"), ('\230', "ae"), ('\216', "O"), ('\248', "o"), ('\223', "ss"), ('\338', "OE"), ('\339', "oe"), ('\321', "L"), ('\322', "l"), ('\272', "D"), ('\273', "d"), ('\208', "D"), ('\240', "d"), ('\222', "Th"), ('\254', "th"), ('\305', "i") ]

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
    let cleaned = plainMarks (cleanTitle before)
     in if T.null cleaned then Nothing else Just (Parsed cleaned year)
  Nothing -> do
    let tokens = tokenize (plainMarks name)
    i <- findYearIndex tokens
    year <- listToMaybe (drop i tokens) >>= tokenAsYear
    let title = T.strip (T.intercalate " " (filter (not . isQualityToken) (take i tokens)))
    if T.null title then Nothing else Just (Parsed title year)

-- | What a movie file's name is read as, for a person to see and
-- search by: the title and year `parseReleaseName` gives, or, for a
-- name with no year, its words before the first one about quality.
readName :: Text -> (Text, Maybe Int)
readName name = case parseReleaseName name of
  Just p -> (rTitle p, Just (rYear p))
  Nothing -> (if T.null early then plainMarks (cleanTitle name) else early, Nothing)
  where
    early = T.intercalate " " (takeWhile (not . isQualityToken . T.dropAround (`elem` ("[](){}" :: String))) (tokenize (plainMarks name)))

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

-- | Whether a title is a candidate's own, in English or as it was
-- first called.
sameTitle :: Text -> Candidate -> Bool
sameTitle title c = titleScore 1 title c == 1

-- | What TMDB answered for a movie's whole title, each with its score.
-- Where nothing there is called the whole title outright, one called
-- what the title has after its series' name is that movie as surely:
-- TMDB knows it by the series' name too, or it would not have been
-- the answer.
scoreMovies :: Parsed -> [Candidate] -> [(Candidate, Int)]
scoreMovies p candidates
  | any (sameTitle (rTitle p)) candidates = [ (c, whole c) | c <- candidates ]
  | otherwise = [ (c, maximum (whole c : [ scoreMovie p { rTitle = name } Nothing c | name <- names, sameTitle name c ])) | c <- candidates ]
  where
    whole = scoreMovie p Nothing
    names = namesAfterSeries (rTitle p)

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
