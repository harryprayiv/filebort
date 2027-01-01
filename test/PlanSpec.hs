module PlanSpec (spec) where

import Control.Exception (bracket)
import Control.Monad (unless)
import Data.ByteString.Char8 qualified as B
import Data.IORef
import Data.List (isInfixOf, sort)
import Data.Text (Text)
import Filebort.Naming (Job (..), Movie (..))
import Filebort.Plan
import Filebort.Release (Candidate (..))
import Filebort.Resolve
import Filebort.Sort (Kind (..), Sorting (..), classify, sortDownloads)
import Filebort.Stages (Config (..), acrossMounts, transfer)
import Filebort.Tmdb (Api (..), Keep (..), Kept (..), Series (..), askAgain, candidatesFrom, deskKeep, envelope, keptSearch, runKeep)
import Nixtune.Catalog.Crc (crcOfFile, crcOfFileWith)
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
    , searchShows = \t -> note ("search show " <> show t) >> pure (Right ([ Candidate 95396 "Severance" "Severance" "2022-02-17" 80 | t == "Severance" ] <> [ Candidate 87108 "Chernobyl" "Chernobyl" "2019-05-06" 70 | t == "Chernobyl" ]))
    , showDetails = \i -> note ("show " <> show i) >> pure (if i == 95396 then Right (Series 95396 "Severance" (Just 2022) [ 1, 2 ]) else if i == 87108 then Right (Series 87108 "Chernobyl" (Just 2019) [ 1 ]) else Left "no")
    , seasonOf = \i n -> pure (if i == 87108 && n == 1 then Right [ (1, "1:23:45"), (2, "Please Remain Calm"), (3, "Open Wide, O Earth") ] else if i == 95396 && n == 2 then Right [ (1, "Hello, Ms. Cobel"), (3, "Who Is Alive?") ] else Left "TMDB has nothing there (404)")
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
    movieHint (d <> "/in") (d <> "/in/Some Folder/whatever.mkv") `shouldReturn` MovieHint (Just "Wrong Title") (Just 2001) (Just 603)
    Right t <- planMovies o (tmdb asked) movieFormat (d <> "/in") (d <> "/buf")
    tWould t `shouldBe` 1
    readIORef asked `shouldReturn` [ "movie 603" ]
    out <- readIORef said
    any ("by nfo_id, confidence 100" `isInfixOf`) out `shouldBe` True
  it "does not let an NFO lying loose in the queue speak for the videos loose beside it" $ withRig "stray" $ \(d, o, _, asked) -> do
    let nfo ident = "<movie><title>The Matrix</title><year>1999</year><uniqueid type=\"tmdb\">" <> ident <> "</uniqueid></movie>"
        nobody = MovieHint Nothing Nothing Nothing
    put (d <> "/in/Twins.1988.mkv") "123456789"
    put (d <> "/in/Other.Film.2001.mkv") "12345678"
    put (d <> "/in/movie.nfo") (nfo "603")
    movieHint (d <> "/in") (d <> "/in/Twins.1988.mkv") `shouldReturn` nobody
    movieHint (d <> "/in/") (d <> "/in/Other.Film.2001.mkv") `shouldReturn` nobody
    -- so neither is named The Matrix: each is searched for by its own name
    Right _ <- planMovies o (tmdb asked) movieFormat (d <> "/in") (d <> "/buf")
    done <- readIORef asked
    done `shouldSatisfy` notElem "movie 603"
    done `shouldSatisfy` elem "search movie \"Twins\" 1988"
    -- an NFO named as a video is speaks for that video, and for no other
    put (d <> "/in/twins.1988.nfo") (nfo "2")
    movieHint (d <> "/in") (d <> "/in/Twins.1988.mkv") `shouldReturn` MovieHint (Just "The Matrix") (Just 1999) (Just 2)
    movieHint (d <> "/in") (d <> "/in/Other.Film.2001.mkv") `shouldReturn` nobody
  it "lets an unnamed NFO speak for its folder, and a named one for its video only" $ do
    speaksFor False [ "a.mkv" ] "a.mkv" "movie.nfo" `shouldBe` True
    speaksFor False [ "a.cd1.mkv", "a.cd2.mkv" ] "a.cd2.mkv" "movie.nfo" `shouldBe` True
    speaksFor False [ "a.mkv", "b.mkv" ] "b.mkv" "a.nfo" `shouldBe` False
    speaksFor False [ "a.mkv", "b.mkv" ] "a.mkv" "A.nfo" `shouldBe` True
    speaksFor True [ "a.mkv", "b.mkv" ] "a.mkv" "movie.nfo" `shouldBe` False
    speaksFor True [ "a.mkv" ] "a.mkv" "a.nfo" `shouldBe` True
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

  it "says how a long read is going: how much, of how much, and how fast" $ do
    readingLine 4402341478 1288490188 0 30 `shouldBe` "   read: 1.2 GB of 4.1 GB, 41.0 MB/s"
    readingLine 4402341478 1288490188 1288490188 30 `shouldBe` "   read: 1.2 GB of 4.1 GB, 0.0 MB/s"
    readingLine 0 524288 0 30 `shouldBe` "   read: 0.0 GB of 0.0 GB, 0.0 MB/s"
    checksumLine "3f2a9c01" 4402341478 97 `shouldBe` "   checksum: 3F2A9C01, 4.1 GB read in 97 s"

  it "tells a caller how far a checksum's read has got, and gives the same checksum" $ withRig "sofar" $ \(d, _, _, _) -> do
    B.writeFile (d <> "/nine") "123456789"
    seen <- newIORef []
    r <- crcOfFileWith (\n -> modifyIORef' seen (n :)) (d <> "/nine")
    r `shouldBe` Right "cbf43926"
    readIORef seen `shouldReturn` [ 9 ]
    crcOfFile (d <> "/nine") `shouldReturn` Right "cbf43926"

  it "says nothing about a read that is over before the first interval" $ withRig "quick" $ \(d, _, _, _) -> do
    B.writeFile (d <> "/nine") "123456789"
    said <- newIORef []
    r <- checksumSaying 30 (\l -> modifyIORef' said (l :)) (d <> "/nine")
    r `shouldBe` Right "cbf43926"
    readIORef said `shouldReturn` []

  it "reads a search as uniDork keeps it, inside its envelope, and as TMDB gives it" $ do
    let bare = "{\"page\":1,\"results\":[{\"id\":603,\"title\":\"The Matrix\",\"original_title\":\"The Matrix\",\"release_date\":\"1999-03-31\",\"popularity\":80.5}]}"
        kept = "{\"key\":\"The Matrix\",\"response\":{\"results\":[{\"id\":603,\"title\":\"The Matrix\",\"original_title\":\"The Matrix\",\"original_language\":\"en\",\"release_date\":\"1999-03-31\",\"popularity\":80.5,\"overview\":\"\"}]}}"
    candidatesFrom bare `shouldBe` Right [ Candidate 603 "The Matrix" "The Matrix" "1999-03-31" 80.5 ]
    candidatesFrom kept `shouldBe` candidatesFrom bare
    candidatesFrom "{\"key\":\"Nothing Like It\",\"response\":{\"results\":[]}}" `shouldBe` Right []
    keptSearch kept `shouldBe` KeptAnswer
    keptSearch bare `shouldBe` KeptAnswer

  it "tells a kept failure from a row that holds nothing it can read" $ do
    keptSearch "{\"key\":\"X\",\"error\":\"TMDB said 504\"}" `shouldBe` KeptFailure "TMDB said 504"
    keptSearch "{\"key\":\"X\"}" `shouldBe` KeptNothing
    keptSearch "{\"status_code\":7,\"status_message\":\"Invalid API key\"}" `shouldBe` KeptNothing
    keptSearch "not json" `shouldBe` KeptNothing

  it "asks again for a kept search once it is old: nothing found after a day, something after thirty" $ do
    let found = envelope "The Matrix" "{\"results\":[{\"id\":603,\"title\":\"The Matrix\"}]}"
        nothing = envelope "Not Yet There" "{\"results\":[]}"
        failure = "{\"key\":\"X\",\"error\":\"TMDB said 504\"}"
        day = 86400
    map (\(age, body) -> askAgain runKeep age body) [ (day - 1, nothing), (day, nothing), (day - 1, failure), (day, failure), (30 * day - 1, found), (30 * day, found), (0, "not json") ]
      `shouldBe` [ False, True, False, True, False, True, True ]
    -- at the desk a person is looking: nothing and a failure are always asked for again
    map (\(age, body) -> askAgain deskKeep age body) [ (0, nothing), (0, failure), (day - 1, found), (day, found) ] `shouldBe` [ True, True, False, True ]
    kEmpty runKeep `shouldBe` day

  it "keeps a search in uniDork's envelope, TMDB's body untouched inside it" $ do
    let body = "{\"page\":1,\"results\":[{\"id\":603,\"title\":\"The Matrix\",\"original_title\":\"The Matrix\",\"release_date\":\"1999-03-31\",\"popularity\":80.5}]}"
    envelope "The \"Matrix\"" body `shouldBe` "{\"key\":\"The \\\"Matrix\\\"\",\"response\":" <> body <> "}"
    candidatesFrom (envelope "Zat\244ichi" body) `shouldBe` candidatesFrom body
    keptSearch (envelope "The Matrix" body) `shouldBe` KeptAnswer

  it "knows the kernel's refusal to rename across two mounts by its message" $ do
    acrossMounts "renameDirectory:renamePath:rename '/a/x' to '/b/x': unsupported operation (Invalid cross-device link)" `shouldBe` True
    acrossMounts "renameDirectory:renamePath:rename '/a/x' to '/b/x': permission denied (Permission denied)" `shouldBe` False

  -- /dev/shm and the temporary directory are two file systems on most
  -- machines, so the rename is refused as on blade on 2026-12-28 and
  -- the copy is what moves the folder. Where they are one, the rename
  -- does it. Either way the folder has to arrive whole and leave.
  it "moves a folder into a library the rename may not reach, by copying" $ do
    tmp <- getTemporaryDirectory
    let from = tmp <> "/filebort-transfer-test/Some Movie (1999)"
        library = "/dev/shm/filebort-transfer-test"
        to = library <> "/Some Movie (1999)"
        copier = tmp <> "/filebort-transfer-test/copier"
        clean = removePathForcibly (tmp <> "/filebort-transfer-test") >> removePathForcibly library
    shm <- doesDirectoryExist "/dev/shm"
    if not shm
      then pendingWith "no /dev/shm here"
      else bracket clean (const clean) $ \_ -> do
        createDirectoryIfMissing True from
        createDirectoryIfMissing True library
        writeFile (from <> "/movie.mkv") "the film"
        -- Stands in for rsync -a FROM/ TO/ with what every machine has.
        writeFile copier "#!/bin/sh\nmkdir -p \"$3\" && cp -a \"$2\". \"$3\"\n"
        p <- getPermissions copier
        setPermissions copier (setOwnerExecutable True p)
        said <- newIORef []
        let cfg = Config "" "" library "" "" "" "" "" [] "ffprobe" copier (\l -> modifyIORef said (l :))
        moved <- transfer cfg True from to library
        moved `shouldBe` True
        readFile (to <> "/movie.mkv") `shouldReturn` "the film"
        doesDirectoryExist from `shouldReturn` False

  -- .inference/filebort.allium, EpisodeWithoutSeason
  it "takes an episode with no season for the one season a show has, and for none when it has several" $ do
    asked <- newIORef []
    let none = ShowHint Nothing Nothing Nothing Nothing
    one <- resolveEpisode (tmdb asked) "[Group] Chernobyl - 03 [1080p].mkv" "/q/[Group] Chernobyl - 03 [1080p].mkv" none
    one `shouldBe` EpisodeResolved 87108 (Job "Chernobyl" (Just 2019) 1 [ (3, "Open Wide, O Earth") ]) 40 "title_year"
    part <- resolveEpisode (tmdb asked) "Chernobyl.Part.2.mkv" "/q/Chernobyl.Part.2.mkv" none
    part `shouldBe` EpisodeResolved 87108 (Job "Chernobyl" (Just 2019) 1 [ (2, "Please Remain Calm") ]) 40 "title_year"
    several <- resolveEpisode (tmdb asked) "Severance - 03.mkv" "/q/Severance - 03.mkv" none
    several `shouldBe` SeasonUnknown 95396 "Severance" [ 3 ] 2
    -- "1-10 Title" under a show's folder: season 1 episode 10, were there one
    paired <- resolveEpisode (tmdb asked) "2-03 Who Is Alive.mp4" "/q/Severance/2-03 Who Is Alive.mp4" (ShowHint (Just "Severance") Nothing Nothing Nothing)
    paired `shouldBe` EpisodeResolved 95396 (Job "Severance" (Just 2022) 2 [ (3, "Who Is Alive?") ]) 40 "title_year"
    -- a season's folder still says the season
    inFolder <- resolveEpisode (tmdb asked) "Severance - 03.mkv" "/q/Severance/Season 2/Severance - 03.mkv" none
    inFolder `shouldBe` EpisodeResolved 95396 (Job "Severance" (Just 2022) 2 [ (3, "Who Is Alive?") ]) 40 "title_year"

  -- .inference/filebort.allium, SortSeesARun
  it "takes three or more files numbered under one title for TV, and not a movie in parts" $ do
    let big names = [ (n, 400000000) | n <- names ]
    classify 50000000 (big [ "[Group] Show - 01 [1080p].mkv", "[Group] Show - 02 [1080p].mkv", "[Group] Show - 03 [1080p].mkv" ]) `shouldBe` IsTv
    classify 50000000 (big [ "Doc.1of3.mkv", "Doc.2of3.mkv", "Doc.3of3.mkv" ]) `shouldBe` IsTv
    classify 50000000 (big [ "Show [1x01].mkv" ]) `shouldBe` IsTv
    classify 50000000 (big [ "1-10 Dickens of a Christmas.mp4", "1-11 Gone Fishin'.mp4", "2-03 A Friend in Deed.mp4" ]) `shouldBe` IsTv
    classify 50000000 (big [ "9-11 The Day.mkv" ]) `shouldBe` IsMovie
    classify 50000000 (big [ "1-10 A.mp4", "1-10 A.ia.mp4", "1-11 B.mp4" ]) `shouldBe` IsMovie
    classify 50000000 (big [ "Show - 01.mkv", "Show - 02.mkv" ]) `shouldBe` IsMovie
    classify 50000000 (big [ "Epic.Part.1.mkv", "Epic.Part.2.mkv", "Epic.Part.3.mkv" ]) `shouldBe` IsMovie
    classify 50000000 (big [ "Rocky - 1 - 1976.mkv", "Rocky - 2 - 1979.mkv", "Rocky - 3 - 1982.mkv" ]) `shouldBe` IsMovie
    classify 50000000 (big [ "Show - 01.mkv", "Show - 02.mkv", "Other - 03.mkv" ]) `shouldBe` IsMovie
    classify 50000000 (big [ "Show - 01.mkv", "Show - 01v2.mkv", "Show - 02.mkv" ]) `shouldBe` IsMovie

  it "judges a download whole: by where most of its bytes are, and TV by an episode in a name" $ do
    classify 50000000 [ ("01 Track.flac", 30000000), ("02 Track.flac", 28000000), ("cover.jpg", 400000) ] `shouldBe` IsMusic
    classify 50000000 [ ("Some.Movie.1999.1080p.mkv", 4000000000), ("Some.Movie.1999.srt", 60000) ] `shouldBe` IsMovie
    classify 50000000 [ ("Show.S01E01.mkv", 700000000), ("Show.S01E02.mkv", 700000000) ] `shouldBe` IsTv
    classify 50000000 [ ("Season 2/Show - 03.mkv", 700000000) ] `shouldBe` IsTv
    classify 50000000 [ ("book.epub", 900000), ("notes.txt", 100) ] `shouldBe` IsNeither
    classify 50000000 [] `shouldBe` IsNeither

  it "does not take a sample or a leftover clip for a movie or an episode" $ do
    classify 50000000 [ ("Some.Movie.1999.sample.mkv", 3000000), ("Some.Movie.1999.nfo", 900) ] `shouldBe` IsNeither
    classify 50000000 [ ("Show.S01E01.mkv", 49999999) ] `shouldBe` IsNeither
    classify 50000000 [ ("Show.S01E01.mkv", 50000000) ] `shouldBe` IsTv
    -- a short piece of music is still music
    classify 50000000 [ ("One Song.mp3", 4000000) ] `shouldBe` IsMusic
    classify 0 [ ("Some.Movie.1999.sample.mkv", 3000000) ] `shouldBe` IsMovie

  it "takes a concert film with its soundtrack for a movie, and an album with one video for music" $ do
    classify 50000000 [ ("Concert.2005.mkv", 6000000000), ("Soundtrack/01.flac", 40000000), ("Soundtrack/02.flac", 40000000) ] `shouldBe` IsMovie
    classify 50000000 [ ("01.flac", 300000000), ("02.flac", 300000000), ("Bonus/making of.mp4", 90000000) ] `shouldBe` IsMusic

  -- The landing folder and the two video queues are under the temporary
  -- directory, and the music queue under /dev/shm, so that music is
  -- taken by copy where those are two file systems, as on blade.
  it "sorts what has landed: a movie, a show and an album each to its queue, the rest left" $ do
    tmp <- getTemporaryDirectory
    let root = tmp <> "/filebort-sort-test"
        landing = root <> "/Complete"
        movies = root <> "/queue/Movies"
        tv = root <> "/queue/Episodic"
        music = "/dev/shm/filebort-sort-test"
        copier = root <> "/copier"
        clean = removePathForcibly root >> removePathForcibly music
        file path text = createDirectoryIfMissing True (reverse (drop 1 (dropWhile (/= '/') (reverse path)))) >> writeFile path text
    shm <- doesDirectoryExist "/dev/shm"
    if not shm
      then pendingWith "no /dev/shm here"
      else bracket clean (const clean) $ \_ -> do
        file (landing <> "/Some.Movie.1999.1080p/Some.Movie.1999.1080p.mkv") "a film, which is the bigger file here"
        file (landing <> "/Some.Movie.1999.1080p/Some.Movie.1999.srt") "words"
        file (landing <> "/Show.S01E01.mkv") "an episode"
        file (landing <> "/An Album (1971)/01 One.flac") "sound one"
        file (landing <> "/An Album (1971)/02 Two.flac") "sound two"
        file (landing <> "/An Album (1971)/cover.jpg") "art"
        file (landing <> "/A Book/book.epub") "pages"
        file (landing <> "/Taken.Already.2001.mkv") "the new one"
        file (movies <> "/Taken.Already.2001.mkv") "the old one"
        createDirectoryIfMissing True tv
        createDirectoryIfMissing True music
        writeFile copier "#!/bin/sh\ncp -a \"$3\" \"$4\"\n"
        p <- getPermissions copier
        setPermissions copier (setOwnerExecutable True p)
        said <- newIORef []
        let how = Sorting landing movies tv (Just music) 0 0 copier (\l -> modifyIORef said (l :))
        -- a dry run touches nothing
        sortDownloads True how
        doesFileExist (landing <> "/Show.S01E01.mkv") `shouldReturn` True
        doesPathExist (tv <> "/Show.S01E01.mkv") `shouldReturn` False
        -- a real one
        sortDownloads False how
        readFile (movies <> "/Some.Movie.1999.1080p/Some.Movie.1999.1080p.mkv") `shouldReturn` "a film, which is the bigger file here"
        doesFileExist (movies <> "/Some.Movie.1999.1080p/Some.Movie.1999.srt") `shouldReturn` True
        readFile (tv <> "/Show.S01E01.mkv") `shouldReturn` "an episode"
        readFile (music <> "/An Album (1971)/02 Two.flac") `shouldReturn` "sound two"
        doesFileExist (music <> "/An Album (1971)/cover.jpg") `shouldReturn` True
        doesPathExist (music <> "/.filebort-partial") `shouldReturn` False
        doesPathExist (landing <> "/Some.Movie.1999.1080p") `shouldReturn` False
        doesPathExist (landing <> "/Show.S01E01.mkv") `shouldReturn` False
        doesPathExist (landing <> "/An Album (1971)") `shouldReturn` False
        -- neither music nor video: left
        doesFileExist (landing <> "/A Book/book.epub") `shouldReturn` True
        -- a name the queue already has: left, and the one there not written over
        readFile (landing <> "/Taken.Already.2001.mkv") `shouldReturn` "the new one"
        readFile (movies <> "/Taken.Already.2001.mkv") `shouldReturn` "the old one"
        lines' <- readIORef said
        any ("movies 1, tv 1, music 1, neither 1, waiting 0, left 1" `isInfixOf`) lines' `shouldBe` True

  it "leaves a download that changed a moment ago, and one whose copy does not add up" $ do
    tmp <- getTemporaryDirectory
    let root = tmp <> "/filebort-sort-test2"
        landing = root <> "/Complete"
        music = "/dev/shm/filebort-sort-test2"
        liar = root <> "/liar"
        clean = removePathForcibly root >> removePathForcibly music
    shm <- doesDirectoryExist "/dev/shm"
    if not shm
      then pendingWith "no /dev/shm here"
      else bracket clean (const clean) $ \_ -> do
        createDirectoryIfMissing True (landing <> "/An Album")
        createDirectoryIfMissing True music
        writeFile (landing <> "/An Album/01.flac") "sound one"
        writeFile (landing <> "/An Album/02.flac") "sound two"
        said <- newIORef []
        let how settle program = Sorting landing (root <> "/m") (root <> "/t") (Just music) settle 0 program (\l -> modifyIORef said (l :))
        -- still for less than an hour: left
        sortDownloads False (how 3600 liar)
        doesFileExist (landing <> "/An Album/01.flac") `shouldReturn` True
        -- a copier that drops a file: the download stays, nothing is left behind
        writeFile liar "#!/bin/sh\nmkdir -p \"$4\" && cp \"$3\"01.flac \"$4\"\n"
        p <- getPermissions liar
        setPermissions liar (setOwnerExecutable True p)
        sortDownloads False (how 0 liar)
        sameFs <- doesPathExist (music <> "/An Album")
        -- where the two folders are one file system the rename took it and no copy was made
        unless sameFs $ do
          doesFileExist (landing <> "/An Album/02.flac") `shouldReturn` True
          doesPathExist (music <> "/.filebort-partial/An Album") `shouldReturn` False
          lines' <- readIORef said
          any ("does not add up" `isInfixOf`) lines' `shouldBe` True
