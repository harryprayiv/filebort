{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Downloads sorted by what they are.
--
-- Every download lands in one folder. This says of each thing in that
-- folder whether it is music, a movie or TV, and takes it to where the
-- rest of the program expects that kind: a movie to the movie queue, TV
-- to the TV queue, music to the queue the music half names and puts
-- away from. Anything else stays where it is and is said.
--
-- A DOWNLOAD IS JUDGED WHOLE. One thing directly inside the folder, a
-- file or a folder with everything in it, is one download and goes to
-- one place. It is music when its audio files hold more bytes than its
-- video files, and video otherwise. Video is TV when any video file in
-- it has an episode in its name or sits in a season's folder, and a
-- movie when none does. Video that adds up to less than a least size
-- (50 MB unless set otherwise) is a sample or what a renamer left
-- behind, not a film or an episode: such a download is neither, and
-- stays. A concert film with a folder of its soundtrack
-- is therefore a movie, and an album with one video in it is music.
--
-- HOW IT IS TAKEN. By a rename when the two folders are on one file
-- system. When they are not, or the kernel refuses the rename as
-- crossing mounts, it is copied by rsync into ".filebort-partial"
-- inside the destination, its files counted and their sizes added up
-- on both sides, renamed from there to its place, and only then removed
-- from where it landed. A copy that fails or does not add up leaves the
-- download where it landed. What is copied is made readable and
-- writable by every account, because the account that sorts is not the
-- one that works on the queue afterwards. The music half and the movie queue pass
-- over names that begin with a dot, so a copy under way is not taken
-- for a download.
--
-- Nothing already at the destination is written over: a download whose
-- name is taken there stays where it landed and is said.
module Filebort.Sort
  ( Kind (..)
  , Sorting (..)
  , classify
  , sortDownloads
  ) where

import Control.Exception (IOException, try)
import Control.Monad (forM, forM_, unless, when)
import Data.ByteString.Char8 qualified as B
import Data.List (isInfixOf, isPrefixOf, nub, sort)
import Data.Maybe (mapMaybe)
import Data.Text qualified as T
import Data.Time.Clock.POSIX (getPOSIXTime, utcTimeToPOSIXSeconds)
import Filebort.Episode (Loose (..), LooseForm (..), leadingPair, looseEpisode, parseEpisodeName, seasonOfFolder)
import Filebort.Naming (basenameNoExt, isVideo)
import Filebort.Release (tokenAsYear, tokenize)
import Nixtune.Catalog.Child (capture)
import Nixtune.Catalog.Walk (isAudio)
import System.Directory

data Kind = IsMusic | IsMovie | IsTv | IsNeither
  deriving (Eq, Show)

data Sorting = Sorting
  { sLanding :: !FilePath
  -- ^ where downloads land
  , sMovies :: !FilePath
  -- ^ the movie queue
  , sTv :: !FilePath
  -- ^ the TV queue
  , sMusic :: !(Maybe FilePath)
  -- ^ the music half's queue, or nothing: music is then left and said
  , sSettle :: !Int
  -- ^ seconds a download must have been still
  , sLeastVideo :: !Integer
  -- ^ bytes of video under which a download is not a movie or TV
  , sRsync :: !FilePath
  , sSay :: !(String -> IO ())
  }

-- | What a download is, from its files: each one's path inside the
-- download, with "/" between folders, and its size.
classify :: Integer -> [(FilePath, Integer)] -> Kind
classify least files
  | audio == 0 && video == 0 = IsNeither
  | audio > video = IsMusic
  | video < least = IsNeither
  | any episodic videos || aRun || paired = IsTv
  | otherwise = IsMovie
  where
    videos = [ f | f@(path, _) <- files, isVideo (T.pack path) ]
    -- Three or more videos numbered one after another under one title
    -- and with no season said, "[Group] Show - 03 [1080p]"
    -- (.inference/filebort.allium, SortSeesARun). "Part 3" is left
    -- out: it is how a movie in parts and a sequel are named too.
    -- three or more that all begin "1-10 Title", no two the same
    paired =
      let refs = mapMaybe leadingPair [ basenameNoExt (last (T.splitOn "/" (T.pack path))) | (path, _) <- videos ]
       in length videos >= 3 && length refs == length videos && length (nub refs) == length refs
    aRun =
      let names = [ basenameNoExt (last (T.splitOn "/" (T.pack path))) | (path, _) <- videos ]
          loose = mapMaybe looseEpisode names
          years = nub (concatMap (mapMaybe tokenAsYear . map (T.dropAround (`elem` ("[](){}" :: String))) . tokenize) names)
       in length names >= 3
            && length loose == length names
            && all ((/= ByPart) . lForm) loose
            && length (nub (map (fmap T.toLower . lTitle) loose)) == 1
            && length (nub (map lEpisodes loose)) == length loose
            && length years <= 1
    audio = audioBytes files
    video = videoBytes files
    episodic (path, _) =
      let parts = T.splitOn "/" (T.pack path)
       in case reverse parts of
            [] -> False
            name : folders -> maybe False (const True) (parseEpisodeName name) || any (maybe False (const True) . seasonOfFolder) folders

audioBytes, videoBytes :: [(FilePath, Integer)] -> Integer
audioBytes files = sum [ size | (path, size) <- files, isAudio (B.pack path), not (isVideo (T.pack path)) ]
videoBytes files = sum [ size | (path, size) <- files, isVideo (T.pack path) ]

tryIO :: IO a -> IO (Either String a)
tryIO act = either (\(e :: IOException) -> Left (show e)) Right <$> try act

listed :: FilePath -> IO [FilePath]
listed dir = either (const []) sort <$> tryIO (listDirectory dir)

-- | Every file under a path, as its path from there and its size. A
-- file by itself is one entry under its own name.
filesOf :: FilePath -> IO [(FilePath, Integer)]
filesOf top = do
  isDir <- doesDirectoryExist top
  if isDir then go "" else (\s -> [ (baseOf top, s) ]) <$> sizeOf top
  where
    sizeOf path = either (const 0) id <$> tryIO (getFileSize path)
    go rel = do
      names <- listed (top <> rel)
      fmap concat . forM names $ \n -> do
        let here = rel <> "/" <> n
        isDir <- doesDirectoryExist (top <> here)
        if isDir then go here else (\s -> [ (drop 1 here, s) ]) <$> sizeOf (top <> here)

baseOf :: FilePath -> FilePath
baseOf = reverse . takeWhile (/= '/') . reverse

-- | The latest change to a download: its own and that of every folder
-- and file in it, in seconds. Transmission moves a finished download
-- here file by file, and each file it adds changes its folder.
latestChange :: FilePath -> IO Integer
latestChange top = do
  own <- stamp top
  isDir <- doesDirectoryExist top
  if not isDir
    then pure own
    else do
      names <- listed top
      inner <- mapM (\n -> latestChange (top <> "/" <> n)) names
      pure (maximum (own : inner))
  where
    stamp path = either (const 0) (floor . utcTimeToPOSIXSeconds) <$> tryIO (getModificationTime path)

partialName :: FilePath
partialName = ".filebort-partial"

-- | Take one download to a folder. What comes back is why it was not
-- taken, or nothing.
carry :: Sorting -> FilePath -> FilePath -> IO (Maybe String)
carry s from destDir = do
  let name = baseOf from
      to = destDir <> "/" <> name
  there <- doesPathExist to
  if there
    then pure (Just ("something of that name is already at " <> to))
    else do
      made <- tryIO (createDirectoryIfMissing True destDir)
      case made of
        Left why -> pure (Just why)
        Right () -> do
          renamed <- tryIO (renamePath from to)
          case renamed of
            Right () -> pure Nothing
            Left why
              | "cross-device link" `isInfixOf` why -> byCopy name to
              | otherwise -> pure (Just why)
  where
    byCopy name to = do
      let partialDir = destDir <> "/" <> partialName
          partial = partialDir <> "/" <> name
      isDir <- doesDirectoryExist from
      prepared <- tryIO (removePathForcibly partial >> createDirectoryIfMissing True partialDir)
      case prepared of
        Left why -> pure (Just why)
        Right () -> do
          -- A folder is copied as its contents into a folder of the
          -- same name; a file as itself.
          -- The copy is left open to every account. It is handed
          -- from one account to another: the one that sorts is not
          -- the one that names music and takes it out of its queue,
          -- and a share goes by an account's number. A folder only its
          -- maker may write in could never be emptied by the other.
          copied <- capture 86400 (sRsync s) ([ "-a", "--chmod=ugo=rwX" ] <> (if isDir then [ from <> "/", partial <> "/" ] else [ from, partial ])) ""
          case copied of
            Left why -> giveUp partial ("the copy failed: " <> why)
            Right _ -> do
              before <- filesOf from
              after <- filesOf partial
              if sort before /= sort after
                then giveUp partial ("the copy does not add up: " <> show (length before) <> " files and " <> show (sum (map snd before)) <> " bytes here, " <> show (length after) <> " files and " <> show (sum (map snd after)) <> " bytes there")
                else do
                  placed <- tryIO (renamePath partial to)
                  case placed of
                    Left why -> giveUp partial why
                    Right () -> do
                      removed <- tryIO (removePathForcibly from)
                      either (\why -> sSay s ("  warn: it is at " <> to <> ", and what landed could not be removed: " <> why)) pure removed
                      _ <- tryIO (removeDirectory partialDir)
                      pure Nothing
    giveUp partial why = tryIO (removePathForcibly partial) >> pure (Just why)

-- | Sort what has landed. With `dry` it says what it would do and
-- touches nothing.
sortDownloads :: Bool -> Sorting -> IO ()
sortDownloads dry s = do
  let say = sSay s
      destinations = [ sMovies s, sTv s ] <> maybe [] pure (sMusic s)
  there <- doesDirectoryExist (sLanding s)
  if not there
    then say ("[sort] the folder downloads land in is not there: " <> sLanding s)
    else do
      when dry (say "[sort] DRY RUN: nothing will be moved, copied or removed")
      -- What an earlier run left half copied is of no use: the download
      -- it was a copy of is still where it landed.
      unless dry (forM_ destinations (\d -> tryIO (removePathForcibly (d <> "/" <> partialName))))
      now <- floor <$> getPOSIXTime
      names <- listed (sLanding s)
      counts <- forM names $ \name -> do
        let path = sLanding s <> "/" <> name
            -- A queue that is inside the landing folder is not a download.
            holdsQueue = any (\d -> d == path || (path <> "/") `isPrefixOf` d) destinations
        if "." `isPrefixOf` name || holdsQueue
          then pure Nothing
          else do
            changed <- latestChange path
            if now - changed < fromIntegral (sSettle s)
              then say ("[sort] " <> name <> ": changed " <> show (now - changed) <> " s ago, left for the next run") >> pure (Just "waiting")
              else do
                files <- filesOf path
                let kind = classify (sLeastVideo s) files
                    bytes = sum (map snd files)
                    summary = show (length files) <> " file(s), " <> show (bytes `div` 1000000) <> " MB"
                    send label destDir
                      | dry = say ("[sort] " <> name <> ": " <> label <> " (" <> summary <> "), DRY-RUN: would go to " <> destDir) >> pure (Just label)
                      | otherwise = do
                          say ("[sort] " <> name <> ": " <> label <> " (" <> summary <> ") -> " <> destDir)
                          refused <- carry s path destDir
                          case refused of
                            Nothing -> pure (Just label)
                            Just why -> say ("  left where it landed: " <> why) >> pure (Just "left")
                case kind of
                  IsMovie -> send "movie" (sMovies s)
                  IsTv -> send "tv" (sTv s)
                  IsMusic -> case sMusic s of
                    Just queue -> send "music" queue
                    Nothing -> say ("[sort] " <> name <> ": music (" <> summary <> "), left: no music queue is set (FILEBORT_PATH_MUSIC_QUEUE)") >> pure (Just "left")
                  IsNeither
                    | videoBytes files > 0 -> say ("[sort] " <> name <> ": only " <> show (videoBytes files `div` 1000000) <> " MB of video, too little for a movie or an episode (" <> summary <> "), left") >> pure (Just "other")
                    | otherwise -> say ("[sort] " <> name <> ": neither music nor video (" <> summary <> "), left") >> pure (Just "other")
      let count label = length [ () | Just l <- counts, l == label ]
      say ("[sort] movies " <> show (count "movie") <> ", tv " <> show (count "tv") <> ", music " <> show (count "music") <> ", neither " <> show (count "other") <> ", waiting " <> show (count "waiting") <> ", left " <> show (count "left"))
