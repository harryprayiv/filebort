module PlanSpec (spec) where

import Control.Exception (bracket)
import Data.ByteString.Char8 qualified as B
import Data.IORef
import Data.List (isInfixOf, sort)
import Data.Text (Text)
import Filebort.Naming (Movie (..))
import Filebort.Plan
import Filebort.Release (Candidate (..))
import Filebort.Resolve
import Filebort.Tmdb (Api (..), Series (..))
import System.Directory
import Test.Hspec

movieFormat, tvFormat :: Text
movieFormat = "{ny} [{gigabytes}.{vf}.{vc}.{bitdepth}b.{minutes}min] ~{crc32}/{ny} [{vc}_{bitdepth}b_{resolution}_{mbps}_{ac}-{channels}] ~{crc32}"
tvFormat = "{ny}/Season {s00}/{n} - S{s00}E{e00} - {t} [{vc}_{bitdepth}b_{resolution}_{mbps}_{ac}-{channels}] ~{crc32}"

-- | A TMDB that knows two Matrix films, one show and its second
-- season, and counts what it is asked.
tmdb :: IORef [String] -> Api
tmdb asked =
  Api
    { searchMovies = \t y -> note ("search movie " <> show t <> " " <> show y) >> pure (Right (if t == "The Matrix" then [ matrix, Candidate 604 "The Matrix Reloaded" "The Matrix Reloaded" "2003-05-15" 5 ] else if t == "Twins" then [ Candidate 1 "Twins" "Twins" "1988-12-09" 4, Candidate 2 "Twins" "Twins" "1988-01-01" 3 ] else []))
    , movieDetails = \i -> note ("movie " <> show i) >> pure (if i == 603 then Right (Movie 603 (Just "tt0133093") "The Matrix" (Just 1999) 136) else if i == 2 then Right (Movie 2 Nothing "Twins" (Just 1988) 84) else if i == 1 then Right (Movie 1 Nothing "Twins" (Just 1988) 107) else Left "no")
    , searchShows = \t -> note ("search show " <> show t) >> pure (Right [ Candidate 95396 "Severance" "Severance" "2022-02-17" 80 | t == "Severance" ])
    , showDetails = \i -> note ("show " <> show i) >> pure (if i == 95396 then Right (Series 95396 "Severance" (Just 2022)) else Left "no")
    , seasonOf = \_ n -> pure (if n == 2 then Right [ (1, "Hello, Ms. Cobel"), (3, "Who Is Alive?") ] else Left "TMDB has nothing there (404)")
    , findShowByImdb = \_ -> pure (Left "no")
    }
  where
    matrix = Candidate 603 "The Matrix" "The Matrix" "1999-03-31" 90
    note s = modifyIORef' asked (s :)

withRig :: String -> ((FilePath, Options, IORef [String], IORef [String]) -> IO a) -> IO a
withRig name act = do
  tmp <- getTemporaryDirectory
  let dir = tmp <> "/filebort-plan-" <> name
  bracket
    (removePathForcibly dir >> mapM_ (createDirectoryIfMissing True) [ dir <> "/in", dir <> "/buf", dir <> "/bin" ] >> pure dir)
    removePathForcibly
    $ \d -> do
      -- An ffprobe that says the same of every file: 83 minutes of
      -- 1080p HEVC, nine bytes long.
      B.writeFile (d <> "/bin/ffprobe") "#!/bin/sh\necho '{\"streams\":[{\"codec_type\":\"video\",\"codec_name\":\"hevc\",\"width\":1920,\"height\":1080,\"pix_fmt\":\"yuv420p10le\",\"avg_frame_rate\":\"24000/1001\",\"bit_rate\":\"5000000\"},{\"codec_type\":\"audio\",\"codec_name\":\"eac3\",\"channels\":6}],\"format\":{\"size\":\"9\",\"duration\":\"5025.0\"}}'\n"
      p <- getPermissions (d <> "/bin/ffprobe")
      setPermissions (d <> "/bin/ffprobe") (setOwnerExecutable True p)
      said <- newIORef []
      asked <- newIORef []
      act (d, Options (d <> "/bin/ffprobe") (Just (d <> "/state")) (\s -> modifyIORef' said (s :)), said, asked)

put :: FilePath -> String -> IO ()
put path bytes = createDirectoryIfMissing True (reverse (drop 1 (dropWhile (/= '/') (reverse path)))) >> B.writeFile path (B.pack bytes)

tree :: FilePath -> IO [FilePath]
tree dir = do
  names <- sort <$> listDirectory dir
  fmap concat . mapM (\n -> doesDirectoryExist (dir <> "/" <> n) >>= \isDir -> if isDir then map ((n <> "/") <>) <$> tree (dir <> "/" <> n) else pure [ n ]) $ names

spec :: Spec
spec = describe "planning a rename" $ do
  it "says the name a movie would get in the buffer, and writes nothing there or in the intake" $ withRig "movie" $ \(d, o, said, asked) -> do
    put (d <> "/in/The.Matrix.1999.1080p.BluRay.x264-GRP/The.Matrix.1999.1080p.BluRay.x264-GRP.mkv") "123456789"
    put (d <> "/in/The.Matrix.1999.1080p.BluRay.x264-GRP/Subs/deep.mkv") "not gone into"
    put (d <> "/in/garbage.mkv") "abc"
    was <- tree (d <> "/in")
    Right t <- planMovies o (tmdb asked) movieFormat (d <> "/in") (d <> "/buf")
    (tFiles t, tWould t, tUnresolved t) `shouldBe` (2, 1, 1)
    out <- reverse <$> readIORef said
    out `shouldSatisfy` elem ("  DRY-RUN: would rename -> " <> d <> "/buf/The Matrix (1999) [0.0 GB.1080p.x265.10b.83min] ~CBF43926/The Matrix (1999) [x265_10b_1920x1080_5.0 Mbps_EAC3-5.1] ~CBF43926.mkv")
    out `shouldSatisfy` elem "  SKIP: no year in its name and no NFO to go by"
    tree (d <> "/in") `shouldReturn` was
    tree (d <> "/buf") `shouldReturn` []
    tree (d <> "/state") `shouldReturn` [ "checksums.tsv" ]
  it "does not read a video again whose checksum it has kept" $ withRig "kept" $ \(d, o, _, asked) -> do
    let video = d <> "/in/The.Matrix.1999/The.Matrix.1999.mkv"
    put video "123456789"
    Right _ <- planMovies o (tmdb asked) movieFormat (d <> "/in") (d <> "/buf")
    -- The same size and time, other bytes: the kept checksum is used.
    time <- getModificationTime video
    B.writeFile video "987654321"
    setModificationTime video time
    said <- newIORef []
    Right _ <- planMovies o { oSay = \s -> modifyIORef' said (s :) } (tmdb asked) movieFormat (d <> "/in") (d <> "/buf")
    out <- readIORef said
    any ("~CBF43926.mkv" `isInfixOf`) out `shouldBe` True
  it "believes the TMDB id in a Kodi NFO beside the movie, and asks for no search" $ withRig "nfo" $ \(d, o, said, asked) -> do
    put (d <> "/in/Some Folder/whatever.mkv") "123456789"
    put (d <> "/in/Some Folder/movie.nfo") "<?xml version=\"1.0\"?>\n<movie>\n  <title>Wrong Title</title>\n  <year>2001</year>\n  <uniqueid type=\"imdb\">tt1</uniqueid>\n  <uniqueid type=\"tmdb\" default=\"true\">603</uniqueid>\n</movie>\n"
    put (d <> "/in/Some Folder/release.nfo") "ASCII art, not XML: imdb.com/title/tt0133093/"
    movieHint (d <> "/in/Some Folder/whatever.mkv") `shouldReturn` MovieHint (Just "Wrong Title") (Just 2001) (Just 603)
    Right t <- planMovies o (tmdb asked) movieFormat (d <> "/in") (d <> "/buf")
    tWould t `shouldBe` 1
    readIORef asked `shouldReturn` [ "movie 603" ]
    out <- readIORef said
    any ("by nfo_id, confidence 100" `isInfixOf`) out `shouldBe` True
  it "settles two candidates tied on title and year by the one whose running time is the file's" $ withRig "runtime" $ \(d, o, said, asked) -> do
    put (d <> "/in/Twins.1988.mkv") "123456789"
    Right t <- planMovies o (tmdb asked) movieFormat (d <> "/in") (d <> "/buf")
    tWould t `shouldBe` 1
    out <- readIORef said
    -- The file runs 83 minutes: tmdb 2 runs 84, tmdb 1 runs 107.
    any ("  tmdb 2  Twins (1988)" `isInfixOf`) out `shouldBe` True
  it "sees a file of the same checksum and size already in the target folder, and a different file in the way" $ withRig "there" $ \(d, o, _, asked) -> do
    put (d <> "/in/The.Matrix.1999.mkv") "123456789"
    let folder = d <> "/buf/The Matrix (1999) [0.0 GB.1080p.x265.10b.83min] ~CBF43926"
        file = "The Matrix (1999) [x265_10b_1920x1080_5.0 Mbps_EAC3-5.1] ~CBF43926.mkv"
    put (folder <> "/an older name ~cbf43926.mkv") "123456789"
    Right t <- planMovies o (tmdb asked) movieFormat (d <> "/in") (d <> "/buf")
    (tWould t, tDuplicate t, tConflict t) `shouldBe` (0, 1, 0)
    checkTarget folder file "CBF43926" 9 `shouldReturn` DuplicateOf (folder <> "/an older name ~cbf43926.mkv")
    checkTarget folder file "CBF43926" 10 `shouldReturn` ConflictAt (folder <> "/" <> file)
    checkTarget folder "an older name ~cbf43926.mkv" "00000000" 9 `shouldReturn` ConflictAt (folder <> "/an older name ~cbf43926.mkv")
    checkTarget (d <> "/buf/nowhere") file "CBF43926" 9 `shouldReturn` Free
  it "says the three-level name an episode would get, and passes over samples and extras" $ withRig "tv" $ \(d, o, said, asked) -> do
    put (d <> "/in/Severance.S02.2160p.WEB-DL/Severance.S02E03.2160p.WEB-DL.DDP5.1.x265-GRP.mkv") "123456789"
    put (d <> "/in/Severance.S02.2160p.WEB-DL/Sample/sample.mkv") "x"
    put (d <> "/in/Severance.S02.2160p.WEB-DL/Extras/Severance.S02E01.making.of.mkv") "x"
    put (d <> "/in/Severance.S02.2160p.WEB-DL/severance.s02e01.sample.mkv") "x"
    put (d <> "/in/Severance.S02.2160p.WEB-DL/Severance.S02E09.mkv") "no such episode"
    put (d <> "/in/Inception.2010.1080p.mkv") "a movie"
    collectEpisodes (d <> "/in") `shouldReturn` [ d <> "/in/Inception.2010.1080p.mkv", d <> "/in/Severance.S02.2160p.WEB-DL/Severance.S02E03.2160p.WEB-DL.DDP5.1.x265-GRP.mkv", d <> "/in/Severance.S02.2160p.WEB-DL/Severance.S02E09.mkv" ]
    Right t <- planEpisodes o (tmdb asked) tvFormat (d <> "/in") (d <> "/buf")
    (tFiles t, tWould t, tUnresolved t) `shouldBe` (3, 1, 2)
    out <- reverse <$> readIORef said
    out `shouldSatisfy` elem ("  DRY-RUN: would rename -> " <> d <> "/buf/Severance (2022)/Season 02/Severance - S02E03 - Who Is Alive [x265_10b_1920x1080_5.0 Mbps_EAC3-5.1] ~CBF43926.mkv")
    out `shouldSatisfy` elem "  SKIP: TMDB show 95396 season 2 has no episode [9]"
    out `shouldSatisfy` elem "  SKIP: no season and episode in its name or its folders"
    tree (d <> "/buf") `shouldReturn` []
  it "takes a show's id from a tvshow.nfo, and an IMDB id from any NFO when there is none" $ withRig "tvhint" $ \(d, _, _, _) -> do
    put (d <> "/in/Show (2019)/Season 01/ep 3.mkv") "x"
    put (d <> "/in/Show (2019)/tvshow.nfo") "<tvshow><title>Show</title><uniqueid type=\"tmdb\" default=\"true\"> 4242 </uniqueid></tvshow>"
    showHint (d <> "/in") (d <> "/in/Show (2019)/Season 01/ep 3.mkv") `shouldReturn` ShowHint (Just "Show") (Just 2019) (Just 4242) Nothing
    put (d <> "/in/Other.S01/Other.S01E02.mkv") "x"
    put (d <> "/in/Other.S01/info.nfo") "see https://www.imdb.com/title/tt0306414/ for more"
    showHint (d <> "/in") (d <> "/in/Other.S01/Other.S01E02.mkv") `shouldReturn` ShowHint (Just "Other") Nothing Nothing (Just "tt0306414")
  it "says so when the intake is not there, or the format has no slash" $ withRig "bad" $ \(d, o, _, asked) -> do
    Left a <- planMovies o (tmdb asked) movieFormat (d <> "/nowhere") (d <> "/buf")
    a `shouldBe` "the intake, " <> d <> "/nowhere, is not there"
    Left b <- planMovies o (tmdb asked) "{ny}" (d <> "/in") (d <> "/buf")
    b `shouldBe` "the movie format must contain '/' separating the folder's format from the file's"
