-- | Saying what the rename stages would do, and doing none of it.
--
-- This walks an intake directory the way uniDork's probe stages do
-- (Stage.collectWork for movies, Tv.Stage.collectVideos for TV), works
-- out each video's checksum and ffprobe facts, takes the hints the
-- folders and NFOs give (Stage.nfoHint, Tv.Stage.episodeHints),
-- resolves each file against TMDB (Filebort.Resolve), and prints the name
-- uniDork's rename stage would give it in the buffer, with the same
-- checks Rename.executeOne and Tv.Rename.executeEpisode make first: a
-- file of that checksum and size already in the target folder, or a
-- different file already under the target name.
--
-- NOTHING IS WRITTEN to intake, buffer or library. The one file this
-- writes is its own: the checksums it has worked out, in `oState`, so
-- that a second run does not read every video again. A checksum is
-- kept against the file's path, size and time of last change.
--
-- MEMORY. One file is in hand at a time. A checksum is a fold over the
-- file in chunks, ffprobe's answer is a few kilobytes, and a line is
-- printed and forgotten. uniDork's probe stage held about a gigabyte
-- on a 6,967 title library, which is why it never ran on blade.
module Filebort.Plan
  ( Options (..)
  , Tally (..)
  , planMovies
  , planEpisodes
  , collectMovies
  , collectEpisodes
  , probeFile
  , probeFileSaying
  , readingLine
  , checksumLine
  , checksumSaying
  , parentOf
  , baseOf
  , listed
  , tryIO
  , movieHint
  , speaksFor
  , showHint
  , Check (..)
  , checkTarget
  ) where

import Control.Concurrent (forkIO, killThread, threadDelay)
import Control.Exception (IOException, bracket, try)
import Control.Monad (foldM, forM)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as B
import Data.Char (isDigit, toLower, toUpper)
import Data.IORef
import Data.List (nub, sort)
import Data.Map.Strict qualified as M
import Data.Maybe (listToMaybe, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With, encodeUtf8)
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time.Clock.POSIX (utcTimeToPOSIXSeconds)
import Filebort.Episode
import Filebort.Naming
import Filebort.Nfo (MovieNfo (..), readMovie, readShowTmdb)
import Filebort.VideoFacts
import Filebort.Release (Candidate (..))
import Filebort.Resolve
import Filebort.Tmdb (Api)
import Nixtune.Catalog.Child (capture)
import Nixtune.Catalog.Crc (crcOfFile, crcOfFileWith)
import GHC.Clock (getMonotonicTime)
import Numeric (showFFloat)
import System.Directory

data Options = Options
  { oFfprobe :: !FilePath
  , oState :: !(Maybe FilePath)
  -- ^ a directory of this program's own, for the checksums it has
  -- worked out
  , oSay :: !(String -> IO ())
  }

data Tally = Tally
  { tFiles, tWould, tDuplicate, tConflict, tUnresolved, tUnread :: !Int
  }
  deriving stock (Eq, Show)

tryIO :: IO a -> IO (Either String a)
tryIO act = either (\(e :: IOException) -> Left (show e)) Right <$> try act

listed :: FilePath -> IO [FilePath]
listed dir = either (const []) sort <$> tryIO (listDirectory dir)

-- | Movies: the videos directly inside each folder of the intake, then
-- the videos loose in the intake itself. A folder inside a folder is
-- not gone into.
collectMovies :: FilePath -> IO [FilePath]
collectMovies intake = do
  names <- listed intake
  folders <- filterDirs names
  inFolders <- concat <$> mapM (\f -> loose (intake <> "/" <> f)) folders
  atRoot <- loose intake
  pure (inFolders <> atRoot)
  where
    filterDirs = fmap concat . mapM (\n -> (\d -> [ n | d ]) <$> doesDirectoryExist (intake <> "/" <> n))
    loose dir = do
      names <- listed dir
      fmap concat . forM (filter (isVideo . T.pack) names) $ \n -> do
        isDir <- doesDirectoryExist (dir <> "/" <> n)
        pure [ dir <> "/" <> n | not isDir ]

-- | TV: every video down to four folders deep, passing over extras and
-- sample folders and any file with "sample" in its name.
collectEpisodes :: FilePath -> IO [FilePath]
collectEpisodes = go (0 :: Int)
  where
    go depth dir = do
      names <- listed dir
      fmap concat . forM names $ \n -> do
        let path = dir <> "/" <> n
        isDir <- doesDirectoryExist path
        if isDir
          then if depth >= 4 || isExtrasDir (T.pack n) then pure [] else go (depth + 1) path
          else pure [ path | isVideo (T.pack n), not (isSampleName (T.pack n)) ]

parentOf :: FilePath -> FilePath
parentOf = reverse . drop 1 . dropWhile (/= '/') . reverse

baseOf :: FilePath -> FilePath
baseOf = reverse . takeWhile (/= '/') . reverse

nfosOf :: FilePath -> IO [Text]
nfosOf folder = do
  names <- listed folder
  fmap concat . forM (filter (T.isSuffixOf ".nfo" . T.pack) names) $ \n ->
    either (const []) (\b -> [ decodeUtf8With lenientDecode b ]) <$> tryIO (BS.readFile (folder <> "/" <> n))

-- | Whether an NFO speaks for a video in the folder they share
-- (.inference/filebort.allium, NfoSpeaksForItsOwn). `loose` is whether
-- that folder is the queue itself; `videos` are the folder's videos;
-- all the names are without their folders.
--
-- An NFO named as a video, whatever the case of the letters, speaks
-- for that video and for no other. An NFO named for none of the videos
-- (movie.nfo) speaks for the folder, every video in it; but not in the
-- queue's own folder, where the videos lying loose are different
-- downloads and it speaks for nobody.
speaksFor :: Bool -> [FilePath] -> FilePath -> FilePath -> Bool
speaksFor loose videos video nfo
  | named nfo == named video = True
  | named nfo `elem` map named videos = False
  | otherwise = not loose
  where
    named = map toLower . T.unpack . basenameNoExt . T.pack

-- | What the NFOs that speak for a movie say (uniDork: Stage.nfoHint,
-- which took every NFO in the folder). `root` is the queue the video
-- lies in. Every such .nfo that is a Kodi movie NFO counts
-- (Filebort.Nfo). Two that name different TMDB ids cancel each other
-- out, and the title and year are still used.
movieHint :: FilePath -> FilePath -> IO MovieHint
movieHint root video = do
  let folder = parentOf video
      trimmed = reverse . dropWhile (== '/') . reverse
      loose = trimmed folder == trimmed root
  names <- listed folder
  let videos = filter (isVideo . T.pack) names
      mine = [ n | n <- names, ".nfo" `T.isSuffixOf` T.pack n, speaksFor loose videos (baseOf video) n ]
  texts <- fmap concat . forM mine $ \n ->
    either (const []) (\b -> [ decodeUtf8With lenientDecode b ]) <$> tryIO (BS.readFile (folder <> "/" <> n))
  let found = mapMaybe readMovie texts
      ids = nub (mapMaybe nTmdb found)
  pure
    MovieHint
      { hTitle = listToMaybe (mapMaybe nTitle found)
      , hYear = listToMaybe (mapMaybe nYear found)
      , hTmdb = case ids of
          [ single ] -> Just single
          _ -> Nothing
      }

-- | An IMDB id out of any text: what follows "imdb.com/title/".
imdbIn :: Text -> Maybe Text
imdbIn raw = case T.breakOn needle raw of
  (_, "") -> Nothing
  (_, found) ->
    let seg = T.strip (fst (T.breakOn "/" (T.drop (T.length needle) found)))
     in if "tt" `T.isPrefixOf` seg && T.length seg >= 7 then Just seg else Nothing
  where
    needle = "imdb.com/title/"

-- | What the folders and NFOs around a TV file say: the title from the
-- file's name or the folder at the top, the year from that folder, the
-- show's id from a tvshow.nfo beside the file or in the top folder,
-- and, with no id, an IMDB address in any NFO in those two places.
showHint :: FilePath -> FilePath -> IO ShowHint
showHint root video = do
  let name = basenameNoExt (T.pack (baseOf video))
      folders = relFolders (T.pack root) (T.pack video)
      top = listToMaybe folders
      folderParse = top >>= parseShowFolder
      here = parentOf video
      places = here : [ root <> "/" <> T.unpack t | Just t <- [ top ], root <> "/" <> T.unpack t /= here ]
      showIdIn dir = do
        names <- listed dir
        case filter ((== "tvshow.nfo") . T.toLower . T.pack) names of
          n : _ -> either (const Nothing) (readShowTmdb . decodeUtf8With lenientDecode) <$> tryIO (BS.readFile (dir <> "/" <> n))
          [] -> pure Nothing
      firstOf f = foldM (\acc dir -> maybe (f dir) (pure . Just) acc) Nothing places
  ident <- firstOf showIdIn
  imdb <- case ident of
    Just _ -> pure Nothing
    Nothing -> firstOf (fmap (listToMaybe . mapMaybe imdbIn) . nfosOf)
  pure
    ShowHint
      { sTitle = case parseEpisodeName name >>= titlePrefix of
          Just t -> Just t
          Nothing -> case fst <$> folderParse of
            Just t -> Just t
            -- a file by itself in the queue, "Show - 03.mkv"
            Nothing -> looseEpisode name >>= lTitle
      , sYear = folderParse >>= snd
      , sTmdb = ident
      , sImdb = imdb
      }

-- | What stands in the way of a rename, as uniDork checks it.
data Check
  = Free
  | DuplicateOf !FilePath
  -- ^ a file with this checksum in its name and of this size is
  -- already in the target folder
  | ConflictAt !FilePath
  -- ^ a different file is there
  deriving stock (Eq, Show)

-- | The target folder, the target file in it, the checksum and the
-- size.
checkTarget :: FilePath -> FilePath -> Text -> Integer -> IO Check
checkTarget folder file crc size = do
  names <- listed folder
  let tagged = [ n | n <- names, T.isInfixOf ("~" <> T.toUpper crc) (T.toUpper (T.pack n)) ]
  sizes <- forM tagged $ \n -> either (const Nothing) Just <$> tryIO (getFileSize (folder <> "/" <> n))
  there <- doesPathExist (folder <> "/" <> file)
  pure $ case (tagged, [ n | (n, Just s) <- zip tagged sizes, s == size ]) of
    (_ : _, same : _) -> DuplicateOf (folder <> "/" <> same)
    (_ : _, []) -> ConflictAt (folder <> "/" <> file)
    ([], _) -> if there then ConflictAt (folder <> "/" <> file) else Free

-- | The checksums worked out before: path, size and time against the
-- checksum.
type Sums = IORef (M.Map (FilePath, Integer, Integer) Text)

sumsFile :: FilePath -> FilePath
sumsFile dir = dir <> "/checksums.tsv"

loadSums :: Maybe FilePath -> IO Sums
loadSums Nothing = newIORef M.empty
loadSums (Just dir) = do
  _ <- tryIO (createDirectoryIfMissing True dir)
  body <- either (const "") id <$> tryIO (BS.readFile (sumsFile dir))
  newIORef (M.fromList [ ((T.unpack path, s, t), crc) | line <- B.lines body, [ path, size, time, crc ] <- [ T.splitOn "\t" (decodeUtf8With lenientDecode line) ], Just s <- [ num size ], Just t <- [ num time ] ])
  where
    num t = if not (T.null t) && T.all isDigit t then Just (read (T.unpack t)) else Nothing

-- | A file's facts with nothing kept: its checksum worked out by
-- reading all of it, and what ffprobe says.
probeFile :: FilePath -> FilePath -> IO (Either String Probed)
probeFile = probeFileSaying (\_ -> pure ())

-- | What is said while a file is read for its checksum: how much of it
-- has been read, and how fast over the time since the last line.
--
--   "   read: 1.2 GB of 4.1 GB, 23.4 MB/s"
--
-- A read that has stopped says 0.0 MB/s, which is how a NAS that has
-- gone away is told from one that is slow.
readingLine :: Integer -> Integer -> Integer -> Int -> String
readingLine size now before seconds =
  "   read: " <> T.unpack (gigabytes now) <> " of " <> T.unpack (gigabytes size) <> ", " <> showFFloat (Just 1) rate "" <> " MB/s"
  where
    rate = fromIntegral (now - before) / 1048576 / fromIntegral (max 1 seconds) :: Double

-- | A file's checksum, with a line every `seconds` for as long as the
-- read lasts. A file read in less than that says nothing.
checksumSaying :: Int -> (String -> IO ()) -> FilePath -> IO (Either String String)
checksumSaying seconds say path = do
  size <- either (const 0) id <$> tryIO (getFileSize path)
  seen <- newIORef (0 :: Integer)
  let tick before = do
        threadDelay (seconds * 1000000)
        now <- readIORef seen
        say (readingLine size now before seconds)
        tick now
  bracket (forkIO (tick 0)) killThread (\_ -> crcOfFileWith (writeIORef seen) path)

-- | What is said when a file has been read to its end.
--
--   "   checksum: 3F2A9C01, 4.1 GB read in 97 s"
checksumLine :: String -> Integer -> Int -> String
checksumLine crc size seconds = "   checksum: " <> map toUpper crc <> ", " <> T.unpack (gigabytes size) <> " read in " <> show seconds <> " s"

-- | The same as probeFile, saying every half minute how the read for
-- the checksum is going, and a line when it is over. A video of
-- several gigabytes on a NAS takes minutes to read, and without these
-- lines a slow read, a read that has stopped and a program that has
-- hung all look the same: a `start:` line and nothing after it. With
-- them the last line says where it is: `start:` or `read:` is the
-- read; `checksum:` is ffprobe, which has five minutes, or the
-- database.
probeFileSaying :: (String -> IO ()) -> FilePath -> FilePath -> IO (Either String Probed)
probeFileSaying say ffprobe path = do
  began <- getMonotonicTime
  worked <- checksumSaying 30 say path
  ended <- getMonotonicTime
  size <- either (const 0) id <$> tryIO (getFileSize path)
  either (\_ -> pure ()) (\c -> say (checksumLine c size (round (ended - began)))) worked
  case worked of
    Left why -> pure (Left ("its checksum could not be worked out: " <> why))
    Right c -> either (Left . ("ffprobe: " <>)) (fromFfprobe path (T.pack (map toUpper c))) <$> capture 300 ffprobe (ffprobeArgs path) ""

-- | A file's facts: its checksum, kept or worked out, and what ffprobe
-- says.
probe :: Options -> Sums -> FilePath -> IO (Either String Probed)
probe o sums path = do
  stat <- tryIO ((,) <$> getFileSize path <*> (floor . utcTimeToPOSIXSeconds <$> getModificationTime path))
  case stat of
    Left why -> pure (Left why)
    Right (size, time) -> do
      known <- M.lookup (path, size, time) <$> readIORef sums
      crc <- case known of
        Just c -> pure (Right c)
        Nothing -> do
          worked <- crcOfFile path
          case worked of
            Left why -> pure (Left why)
            Right c -> do
              let upper = T.pack (map toUpper c)
              modifyIORef' sums (M.insert (path, size, time) upper)
              case oState o of
                Just dir | '\t' `notElem` path, '\n' `notElem` path -> () <$ tryIO (BS.appendFile (sumsFile dir) (encodeUtf8 (T.intercalate "\t" [ T.pack path, T.pack (show size), T.pack (show time), upper ]) <> "\n"))
                _ -> pure ()
              pure (Right upper)
      case crc of
        Left why -> pure (Left ("its checksum could not be worked out: " <> why))
        Right c -> do
          out <- capture 300 (oFfprobe o) (ffprobeArgs path) ""
          pure (either (Left . ("ffprobe: " <>)) (fromFfprobe path c) out)

count :: IORef Tally -> (Tally -> Tally) -> IO ()
count = modifyIORef'

report :: Options -> String -> Tally -> IO ()
report o what t =
  oSay o (what <> ": " <> show (tFiles t) <> " video(s); " <> show (tWould t) <> " would be renamed, " <> show (tDuplicate t) <> " are duplicates of a file already in the buffer, " <> show (tConflict t) <> " have a different file in the way, " <> show (tUnresolved t) <> " were not matched, " <> show (tUnread t) <> " could not be read. Nothing was written")

said :: Options -> IORef Tally -> FilePath -> FilePath -> FilePath -> Probed -> IO ()
said o tally _source folder file p = do
  check <- checkTarget folder file (pCrc p) (pSize p)
  case check of
    Free -> count tally (\t -> t { tWould = tWould t + 1 }) >> oSay o ("  DRY-RUN: would rename -> " <> folder <> "/" <> file)
    DuplicateOf other -> count tally (\t -> t { tDuplicate = tDuplicate t + 1 }) >> oSay o ("  DRY-RUN: would remove source as verified duplicate of " <> other)
    ConflictAt other -> count tally (\t -> t { tConflict = tConflict t + 1 }) >> oSay o ("  SKIP: different file already at " <> other)

candidate :: (Candidate, Int) -> String
candidate (c, s) = "      " <> show s <> "  tmdb " <> show (cId c) <> "  " <> T.unpack (cTitle c) <> " (" <> T.unpack (T.take 4 (cDate c)) <> ")  popularity " <> show (cPopularity c)

-- | What the movie rename stage would do with everything in the
-- intake. The format is "folder/file".
planMovies :: Options -> Api -> Text -> FilePath -> FilePath -> IO (Either String Tally)
planMovies o api format intake buffer = case splitMovieFormat format of
  Left why -> pure (Left why)
  Right fmt -> do
    there <- doesDirectoryExist intake
    if not there
      then pure (Left ("the intake, " <> intake <> ", is not there"))
      else do
        sums <- loadSums (oState o)
        tally <- newIORef (Tally 0 0 0 0 0 0)
        videos <- collectMovies intake
        oSay o ("[movies] " <> intake <> ": " <> show (length videos) <> " video(s) found. DRY RUN: no file will be created, moved, or deleted")
        mapM_ (one fmt sums tally) videos
        t <- readIORef tally
        report o "[movies]" t
        pure (Right t)
  where
    unresolved tally why = count tally (\t -> t { tUnresolved = tUnresolved t + 1 }) >> oSay o ("  SKIP: " <> why)
    one fmt sums tally video = do
      count tally (\t -> t { tFiles = tFiles t + 1 })
      oSay o ("processing: " <> video)
      facts <- probe o sums video
      case facts of
        Left why -> count tally (\t -> t { tUnread = tUnread t + 1 }) >> oSay o ("  SKIP: no probe (" <> why <> ")")
        Right p -> do
          hint <- movieHint intake video
          outcome <- resolveMovie api (T.pack (baseOf video)) (pDuration p) hint
          case outcome of
            MovieResolved m confidence how -> do
              let (folder, file) = movieTarget fmt m p
              oSay o ("  tmdb " <> show (mTmdb m) <> "  " <> T.unpack (mTitle m) <> maybe "" (\y -> " (" <> show y <> ")") (mYear m) <> "  by " <> T.unpack how <> ", confidence " <> show confidence)
              said o tally video (buffer <> "/" <> T.unpack folder) (T.unpack file) p
            MovieNoHint -> unresolved tally "no year in its name and no NFO to go by"
            MovieNoResults -> unresolved tally "TMDB has no movie of that title and year"
            MovieAmbiguous scored -> do
              unresolved tally "no single high-scoring match; the candidates were"
              mapM_ (oSay o . candidate) (take 8 scored)
            MovieTooShort c fileMin movieMin -> unresolved tally ("too short to be " <> T.unpack (cTitle c) <> ": " <> show fileMin <> " min against " <> show movieMin <> ". A sample?")
            MovieError why -> unresolved tally ("TMDB could not be asked: " <> why)

-- | What the TV rename stage would do with everything in the TV
-- intake. The format is "show/season/file".
planEpisodes :: Options -> Api -> Text -> FilePath -> FilePath -> IO (Either String Tally)
planEpisodes o api format intake buffer = case splitTvFormat format of
  Left why -> pure (Left why)
  Right fmt -> do
    there <- doesDirectoryExist intake
    if not there
      then pure (Left ("the TV intake, " <> intake <> ", is not there"))
      else do
        sums <- loadSums (oState o)
        tally <- newIORef (Tally 0 0 0 0 0 0)
        videos <- collectEpisodes intake
        oSay o ("[tv] " <> intake <> ": " <> show (length videos) <> " video(s) found. DRY RUN: no file will be created, moved, or deleted")
        mapM_ (one fmt sums tally) videos
        t <- readIORef tally
        report o "[tv]" t
        pure (Right t)
  where
    unresolved tally why = count tally (\t -> t { tUnresolved = tUnresolved t + 1 }) >> oSay o ("  SKIP: " <> why)
    one fmt sums tally video = do
      count tally (\t -> t { tFiles = tFiles t + 1 })
      oSay o ("processing: " <> video)
      -- Resolved before it is read: a file that is no episode is not
      -- worth a checksum.
      hint <- showHint intake video
      outcome <- resolveEpisode api (T.pack (baseOf video)) (T.pack video) hint
      case outcome of
        EpisodeResolved ident job confidence how -> do
          facts <- probe o sums video
          case facts of
            Left why -> count tally (\t -> t { tUnread = tUnread t + 1 }) >> oSay o ("  SKIP: no probe (" <> why <> ")")
            Right p -> do
              let (showF, seasonF, file) = episodeTarget fmt job p
              oSay o ("  tmdb show " <> show ident <> "  " <> T.unpack (jShow job) <> "  season " <> show (jSeason job) <> " episode " <> show (map fst (jEpisodes job)) <> "  by " <> T.unpack how <> ", confidence " <> show confidence)
              said o tally video (buffer <> "/" <> T.unpack showF <> "/" <> T.unpack seasonF) (T.unpack file) p
        NoEpisodeRef -> unresolved tally "no season and episode in its name or its folders"
        NoShowHint -> unresolved tally "no show title to search for"
        NoShowMatch why -> unresolved tally ("no show matched: " <> why)
        ShowDetailsFailed ident why -> unresolved tally ("TMDB show " <> show ident <> " could not be read: " <> why)
        SeasonFailed ident s why -> unresolved tally ("TMDB show " <> show ident <> " season " <> show s <> " could not be read: " <> why)
        EpisodeMissing ident s eps -> unresolved tally ("TMDB show " <> show ident <> " season " <> show s <> " has no episode " <> show eps)
        SeasonUnknown ident series eps seasons -> unresolved tally ("its name gives episode " <> show eps <> " and no season, and TMDB show " <> show ident <> " (" <> T.unpack series <> ") " <> seasonsSaid seasons)
