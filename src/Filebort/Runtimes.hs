-- | Every movie in the library set against the length TMDB gives it:
-- which copies fit, which are a cut by their name, which are parts of
-- one movie that add up, and which are shorter or longer with nothing
-- to say why.
--
-- Not uniDork's. .inference/filebort.allium, RuntimeAudit. The one
-- thing written is the table runtime_audit: no file, no NFO, no
-- edition and no version is touched.
module Filebort.Runtimes
  ( Seen (..)
  , Verdict (..)
  , tolerance
  , compared
  , partNumber
  , cutNamed
  , cutLabels
  , withoutTitle
  , Parts (..)
  , partSets
  , judgeGroup
  , verdictText
  , Folder (..)
  , seeFolder
  , auditRuntimes
  ) where

import Control.Monad (forM, forM_, unless, when)
import Data.Char (isAlphaNum, isDigit, toLower)
import Data.IORef
import Data.List (isPrefixOf, nub, sortOn)
import Data.Maybe (fromMaybe, isJust, listToMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Filebort.Database (Store, command, int, n, optInt, query, statement, t, txt)
import Filebort.Episode (nOfMEpisode)
import Filebort.Naming (isVideo)
import Filebort.Plan (listed)
import Filebort.Stages (Config (..))
import Filebort.Tables (runtimeAuditDdl)
import Filebort.VideoFacts (Probed (..), Video (..), fromFfprobe, ffprobeArgs, probedFromJson)
import Nixtune.Catalog.Child (capture)
import System.Directory (doesDirectoryExist)

-- | One library folder of a movie, as the audit sees it.
data Seen = Seen
  { sKey :: !Text
  -- ^ the folder's checksum
  , sName :: !Text
  -- ^ its video's name, as downloaded where that is known, with the
  -- movie's own title taken out (withoutTitle)
  , sSeconds :: !Double
  -- ^ its length in seconds as it plays; of every part together when
  -- the folder holds the parts
  , sPal :: !Bool
  -- ^ it plays at 25 frames a second, so it may be a film sped up by
  -- four percent, as films are for PAL
  , sShape :: !(Int, Int, Text)
  -- ^ width, height and codec: the parts of one rip share them
  , sWhole :: !Bool
  -- ^ the folder itself holds parts, and sSeconds is their sum
  }
  deriving stock (Eq, Show)

data Verdict
  = Fits
  | Cut !Text
  -- ^ outside the tolerance, and the name says which cut
  | Part !Bool
  -- ^ one part of a movie in several files; whether the parts
  -- together fit
  | Short !Bool
  -- ^ shorter; whether it is under 60 percent
  | Long
  | Unknown !Text
  deriving stock (Eq, Show)

-- | How far from TMDB's runtime still fits: the greater of four
-- minutes and three percent. Chosen, not measured. TMDB gives whole
-- minutes, and a copy with or without a studio's opening and the full
-- credits differs by a few.
tolerance :: Double -> Double
tolerance expected = max 240 (expected * 0.03)

-- | The length a copy is compared by: the one of its own length and,
-- for a copy at 25 frames a second, its length slowed to film speed,
-- that is nearer the runtime. A film made at 25 frames a second is not
-- sped up and fits as it plays; a film sped up for PAL fits slowed.
--
-- The versions stage compares by this too (Versions.analyze). Until
-- 2027-01-01 it multiplied every length by its frame rate over film's,
-- which made a copy at 29.97 frames a second a quarter longer than it
-- is: one two-hour cut at 23.976, 29.97 and 50 frames a second came
-- out as 120, 150 and 250 minutes, three editions.
compared :: Double -> Seen -> Double
compared expected s = if sPal s && abs (slowed - expected) < abs (sSeconds s - expected) then slowed else sSeconds s
  where
    slowed = sSeconds s * 25 / (24000 / 1001)

-- | The part a name says it is: "cd1", "CD 2", "disc1", "disk 2",
-- "dvd1", "part 1", "pt2", "1of2".
partNumber :: Text -> Maybe Int
partNumber name = listToMaybe (mapMaybe id (zipWith at tokens (drop 1 tokens <> [ "" ])))
  where
    tokens = filter (not . T.null) (T.split (`elem` ("._ -[](){}" :: String)) (T.toLower name))
    words' = [ "cd", "disc", "disk", "dvd", "part", "pt" ]
    small x = if not (T.null x) && T.all isDigit x && T.length x <= 2 then (\k -> if k >= 1 && k <= 9 then Just k else Nothing) (read (T.unpack x) :: Int) else Nothing
    at tok next
      | tok `elem` words' = small next
      | Just k <- listToMaybe [ rest | w <- words', Just rest <- [ T.stripPrefix w tok ] ] >>= small = Just k
      | otherwise = nOfMEpisode tok >>= \k -> if k <= 9 then Just k else Nothing

-- | The cuts a name can say, in the order they are looked for.
cuts :: [(Text, Text)]
cuts =
  [ ("director", "Director's Cut"), ("extended", "Extended Cut"), ("unrated", "Unrated Cut"), ("theatrical", "Theatrical Cut")
  , ("ultimate", "Ultimate Cut"), ("final cut", "Final Cut"), ("remaster", "Remastered"), ("imax", "IMAX Edition")
  ]

cutLabels :: [Text]
cutLabels = map snd cuts

-- | The cut a name says it is.
cutNamed :: Text -> Maybe Text
cutNamed name = listToMaybe [ label | (needle, label) <- cuts, needle `T.isInfixOf` low ]
  where
    low = T.map (\c -> if c `elem` ("._-" :: String) then ' ' else c) (T.toLower name)

-- | A name in lower case, its words a space apart, with the first
-- place each title stands in it taken out. A cut or a part is looked
-- for in what is left, so a movie called "The Final Cut" is not a
-- Final Cut and "Deathly Hallows Part 1" is not a part.
withoutTitle :: [Text] -> Text -> Text
withoutTitle titles name = T.unwords (foldl cutOut (wordsOf name) (map wordsOf titles))
  where
    wordsOf = T.words . T.map (\c -> if isAlphaNum c then toLower c else ' ')
    cutOut ws title
      | null title = ws
      | otherwise = go ws
      where
        go [] = []
        go rest@(w : more)
          | title `isPrefixOf` rest = drop (length title) rest
          | otherwise = w : go more

-- | The copies of one movie that are parts of it.
data Parts = Parts
  { pFit :: ![[Seen]]
  -- ^ sets that are each one whole copy and together fit the runtime,
  -- every set in the order of its parts where their names give it
  , pNamed :: ![[Seen]]
  -- ^ sets known by their names alone: of one shape, each naming a
  -- different part. With a runtime, these are the ones that do not
  -- add up to it, as the two discs of a longer cut do not.
  , pSpare :: ![Seen]
  -- ^ copies in no fitting set that would fit with another: a part
  -- whose other half has been paired with a third copy. One of these
  -- can be in a named set as well.
  }

-- | With a runtime, a part is found by its length: copies that are
-- each too short, are of one width, height and codec, and together
-- fit. Every such copy of one shape when they all fit together, and
-- otherwise two at a time. What is then left is looked at by name.
-- With no runtime there is only the name.
partSets :: Maybe Double -> [Seen] -> Parts
partSets expected seen = case expected of
  Nothing -> Parts [] (byName [ s | s <- seen, sSeconds s > 0, not (sWhole s), cutNamed (sName s) == Nothing ]) []
  Just e ->
    let len = compared e
        fits s = abs (len s - e) <= tolerance e
        loose = [ s | s <- seen, sSeconds s > 0, not (fits s), len s < e, not (sWhole s), cutNamed (sName s) == Nothing ]
        together shape = [ s | s <- loose, sShape s == shape ]
        -- as they play, or all slowed when all are at 25 frames
        sumFits ss =
          let asPlayed = sum (map sSeconds ss)
           in length ss >= 2 && (abs (asPlayed - e) <= tolerance e || (all sPal ss && abs (asPlayed * 25 / (24000 / 1001) - e) <= tolerance e))
        pairs acc [] = reverse acc
        pairs acc (s : rest) = case [ o | o <- rest, sumFits [ s, o ] ] of
          o : _ -> pairs ([ s, o ] : acc) (filter ((/= sKey o) . sKey) rest)
          [] -> pairs acc rest
        sets = concat [ if sumFits mine then [ mine ] else pairs [] mine | shape <- nub (map sShape loose), let mine = together shape ]
        taken = map sKey (concat sets)
        named = byName [ s | s <- loose, sKey s `notElem` taken ]
        spare = [ s | s <- loose, sKey s `notElem` taken, any (\o -> sKey o /= sKey s && sumFits [ s, o ]) (together (sShape s)) ]
     in Parts (map inOrder sets) named spare
  where
    distinct ks = all isJust ks && length (nub ks) == length ks
    byName from =
      [ sortOn (partNumber . sName) mine
      | shape <- nub (map sShape from)
      , let mine = [ s | s <- from, sShape s == shape, isJust (partNumber (sName s)) ]
      , length mine >= 2
      , distinct (map (partNumber . sName) mine)
      ]
    inOrder ss = if distinct (map (partNumber . sName) ss) then sortOn (partNumber . sName) ss else ss

-- | The copies of one movie, each judged against the movie's runtime
-- in seconds.
--
-- The parts of a movie in several files are found two ways. By name,
-- when the files still have their downloaded names. And by length,
-- which is all there is for a file the renamer named, since its name
-- no longer says: copies that are each too short, are of one width,
-- height and codec, and together fit the runtime.
judgeGroup :: Maybe Int -> [Seen] -> [(Text, Verdict)]
judgeGroup expected seen = case expected of
  Nothing -> [ (sKey s, Unknown "TMDB has no runtime for it") | s <- seen ]
  Just e' ->
    let e = fromIntegral e' :: Double
        len = compared e
        fits s = abs (len s - e) <= tolerance e
        found = partSets (Just e) seen
        parts = map sKey (concat (pFit found) <> pSpare found)
        one s
          | sSeconds s <= 0 = Unknown "the file has no probe"
          | fits s = Fits
          | Just label <- cutNamed (sName s) = Cut label
          | len s < e && sKey s `elem` parts = Part True
          | len s < e && isJust (partNumber (sName s)) = Part False
          | len s < e = Short (len s < e * 0.6)
          | otherwise = Long
     in [ (sKey s, one s) | s <- seen ]

verdictText :: Verdict -> (Text, Text)
verdictText = \case
  Fits -> ("fits", "")
  Cut label -> ("cut", label)
  Part True -> ("part", "the parts together fit")
  Part False -> ("part", "its name says a part; the parts in the library do not add up to the runtime")
  Short True -> ("short", "under 60 percent: maybe a part, a sample or another title")
  Short False -> ("short", "")
  Long -> ("long", "")
  Unknown reason -> ("unknown", reason)

-- | A video's length by ffprobe alone: no checksum, so the file is
-- not read through.
lengthOf :: Config -> FilePath -> IO Double
lengthOf cfg path = do
  out <- capture 60 (cFfprobe cfg) (ffprobeArgs path) ""
  pure (either (const 0) (either (const 0) pDuration . fromFfprobe path "") out)

-- | One library folder as it is on disk.
data Folder = Folder
  { fSeen :: !Seen
  , fOwn :: !Double
  -- ^ the length of the one video the index knows
  , fVideos :: !Int
  , fThere :: !Bool
  , fFps :: !Double
  }

-- | A folder looked at: how many videos it holds and, when two or
-- more of them are named as parts, their lengths together, each
-- measured by ffprobe alone. `known` is the length the database has
-- for a folder with no probe.
seeFolder :: Config -> Text -> [Text] -> Text -> FilePath -> Maybe Probed -> Double -> IO Folder
seeFolder cfg key titles name dir probed known = do
  let fps = maybe 0 (vFps . pVideo) probed
      own = maybe known pDuration probed
      shape = maybe (0, 0, "") (\p -> (vWidth (pVideo p), vHeight (pVideo p), vCodec (pVideo p))) probed
      said = withoutTitle titles . T.pack
  there <- if null dir then pure False else doesDirectoryExist dir
  videos <- if there then filter (isVideo . T.pack) <$> listed dir else pure []
  let numbered = [ v | v <- videos, isJust (partNumber (said v)) ]
      parts = length videos >= 2 && length (nub (mapMaybe (partNumber . said) videos)) >= 2
  total <- if parts then sum <$> mapM (lengthOf cfg . ((dir <> "/") <>)) numbered else pure own
  pure (Folder (Seen key (withoutTitle titles name) total (fps > 24.9 && fps < 25.1) shape parts) own (length videos) there fps)

-- | Empty runtime_audit and fill it from the library as it is now.
auditRuntimes :: Config -> Store -> Int -> IO ()
auditRuntimes cfg store limit = do
  statement store runtimeAuditDdl
  cSay cfg "[movie-runtimes] every library movie against TMDB's runtime. Only the table runtime_audit is written."
  statement store "DELETE FROM runtime_audit"
  statement store "INSERT INTO runtime_audit (folder_checksum, tmdb_id, title, actual_sec, verdict, detail) SELECT lm.folder_checksum, '', lm.title, lm.actual_runtime_sec, 'unknown', 'the folder has no TMDB id' FROM library_movies lm WHERE lm.tmdb_id IS NULL OR lm.tmdb_id !~ '^[0-9]{1,9}$'"
  tally <- newIORef ([] :: [(Text, Int)])
  shown <- newIORef (0 :: Int)
  several <- newIORef (0 :: Int)
  let page after = do
        rows <- query store [ n after ] "SELECT DISTINCT ON (x.ident, x.folder_checksum) x.ident, x.folder_checksum, x.title, x.folder_path, x.runtime, x.actual_runtime_sec, f.probe_json, COALESCE(f.source_name, f.original_name, ''), m.runtime_min, x.original_title FROM (SELECT lm.*, (CASE WHEN lm.tmdb_id ~ '^[0-9]{1,9}$' THEN lm.tmdb_id::integer END) AS ident FROM library_movies lm) x LEFT JOIN files f ON f.crc32 = x.crc32 LEFT JOIN movies m ON m.tmdb_id = x.ident, _in WHERE x.ident > c1::integer ORDER BY x.ident, x.folder_checksum LIMIT 400"
        unless (null rows) $ do
          let idOf r = case r of i : _ -> int i; [] -> 0
              lastId = idOf (last rows)
              -- a movie's copies are judged together, so the last
              -- movie of a full page is left for the next one
              whole = length rows < 400 || all ((== lastId) . idOf) rows
              mine = if whole then rows else filter ((/= lastId) . idOf) rows
          forM_ (grouped idOf mine) group
          page (if whole then lastId else maximum (map idOf mine))
      grouped key = foldr (\r acc -> case acc of (g@(x : _)) : rest | key x == key r -> (r : g) : rest; _ -> [ r ] : acc) []
      group rows = do
        seen <- forM rows $ \case
          [ _, ck, title, folder, nfoMin, actual, probe, name, tmdbMin, original ] -> do
            let probed = either (const Nothing) Just (probedFromJson (fromMaybe "" probe))
            f <- seeFolder cfg (txt ck) [ txt title, txt original ] (txt name) (T.unpack (txt folder)) probed (maybe 0 fromIntegral (optInt actual))
            when (fVideos f > 1) (modifyIORef' several (+ 1))
            pure (fSeen f, (txt title, fOwn f, fVideos f, fThere f, fromMaybe 0 (optInt tmdbMin) `orElse` fromMaybe 0 (optInt nfoMin), fFps f))
          _ -> pure (Seen "" "" 0 False (0, 0, "") False, ("", 0, 0, False, 0, 0))
        let expectedMin = listToMaybe [ m | (_, (_, _, _, _, m, _)) <- seen, m > 0 ]
            expected = (* 60) <$> expectedMin
            tmdb = case rows of (i : _) : _ -> txt i; _ -> ""
        forM_ (zip seen (judgeGroup expected (map fst seen))) $ \((s, (title, own, videos, there, _, _)), (_, verdict)) -> do
          let (word, said) = verdictText verdict
              len = maybe (sSeconds s) (\e -> compared (fromIntegral e) s) expected
              off = maybe "" (\e -> let d = len - fromIntegral e in (if d >= 0 then "+" else "-") <> show (abs (round (d / 60)) :: Int) <> " min") expected
              notes =
                filter
                  (not . T.null)
                  [ said
                  , if word `elem` [ "short", "long", "cut", "part" ] then T.pack off else ""
                  , if sWhole s then T.pack (show videos) <> " parts in the folder, counted together" else if videos > 1 then T.pack (show videos) <> " videos in the folder; the index knows the first only" else ""
                  , if there then "" else "the folder is not there"
                  ]
              detail = T.intercalate "; " notes
          command
            store
            [ t (sKey s), t tmdb, t title, expected >>= n, n (round own :: Int), n (round len :: Int), t word, partNumber (sName s) >>= n, n (max 1 videos), t detail ]
            "INSERT INTO runtime_audit (folder_checksum, tmdb_id, title, expected_sec, actual_sec, compared_sec, verdict, part_no, videos, detail) SELECT c1, c2, c3, c4::integer, c5::integer, c6::integer, c7, c8::integer, c9::integer, c10 FROM _in ON CONFLICT (folder_checksum) DO NOTHING"
          modifyIORef' tally (bump word)
          k <- readIORef shown
          when (word /= "fits" && k < limit) $ do
            modifyIORef' shown (+ 1)
            cSay cfg ("  " <> T.unpack word <> "  tmdb:" <> T.unpack tmdb <> "  " <> T.unpack title <> "  " <> show (round (len / 60) :: Int) <> " min" <> maybe "" (\e -> " against " <> show (e `div` 60)) expected <> (if T.null detail then "" else "  (" <> T.unpack detail <> ")") <> "  ~" <> T.unpack (sKey s))
  page (0 :: Int)
  noId <- query store [] "SELECT count(*) FROM runtime_audit WHERE detail = 'the folder has no TMDB id'"
  counts <- readIORef tally
  let of' w = fromMaybe 0 (lookup w counts)
      total = sum (map snd counts)
  cSay cfg ("[movie-runtimes] " <> show total <> " folder(s): " <> show (of' "fits") <> " fit, " <> show (of' "cut") <> " a named cut, " <> show (of' "part") <> " a part, " <> show (of' "short") <> " short, " <> show (of' "long") <> " long, " <> show (of' "unknown") <> " unknown" <> (case noId of [ c ] : _ | int c > 0 -> "; and " <> show (int c) <> " with no TMDB id"; _ -> ""))
  many <- readIORef several
  when (many > 0) (cSay cfg ("[movie-runtimes] " <> show many <> " folder(s) hold more than one video"))
  k <- readIORef shown
  when (total - of' "fits" > k) (cSay cfg ("[movie-runtimes] " <> show k <> " of " <> show (total - of' "fits") <> " shown; --show=N shows more, and the table runtime_audit has them all"))
  where
    bump key counts = case lookup key counts of
      Just c -> (key, c + 1) : filter ((/= key) . fst) counts
      Nothing -> (key, 1) : counts
    orElse a b = if a > 0 then a else b
