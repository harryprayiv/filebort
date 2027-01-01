-- | The library's stages where they are plain functions: versions and
-- their NFO stamp, the folder name and the NFO the index reads, the
-- choice of a subtitle and of artwork. uniDork's own test cases for
-- Versions, Versions.Stamp, Nfo.parseFolderName, Subs and Art are
-- carried over.
module LibrarySpec (spec) where

import Data.List (sort)
import Data.Text (Text)
import Data.Text qualified as T
import Filebort.Art
import Filebort.Fetch
import Filebort.Index
import Filebort.Keys
import Filebort.Library (videoOf)
import Filebort.Recheck
import Filebort.Subdl
import Filebort.Versions
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory, removePathForcibly)
import Test.Hspec

facts :: Text -> Double -> Double -> Int -> Int -> Int -> Text -> Text -> MediaFacts
facts crc dur fps w h depth codec raw = MediaFacts ("F" <> crc) crc 1000 dur fps w h depth codec Nothing "" 0 raw False

spec :: Spec
spec = describe "the library's stages" $ do
  describe "versions" $ do
    let film = facts "AAA" 7200 23.976 1920 1080 8 "x264" "m 1999 1080p"
        pal = facts "BBB" 6900 25 1920 1080 8 "x264" "m 1999 pal"
        ext = facts "CCC" 7680 23.976 1920 1080 8 "x264" "m extended"
        sd crc dur raw = facts crc dur 23.976 640 480 8 "xvid" raw
        labels = map (\e -> (eLabel e, eStandard e, map aVersionLabel (eMembers e)))
        defaults es = [ mCrc (aFacts a) | e <- es, a <- eMembers e, aDefault a ]
    it "sees a PAL copy as the same cut" $ map (map (mCrc . aFacts) . eMembers) (analyze (Just 120) [ film, pal ]) `shouldBe` [ [ "BBB", "AAA" ] ]
    it "sees a PAL copy as the same cut with no runtime known" $ map (length . eMembers) (analyze Nothing [ film, pal ]) `shouldBe` [ 2 ]
    it "keeps a longer cut apart" $ sort (map (length . eMembers) (analyze (Just 120) [ film, pal, ext ])) `shouldBe` [ 1, 2 ]
    it "clusters within 1.5 percent of a cluster's first" $ clusterByCut id [ 100, 101, 103, 200 :: Double ] `shouldBe` [ [ 100, 101 ], [ 103 ], [ 200 ] ]
    -- Tried 2027-01-01 with the code before: these three were 120, 150
    -- and 250 minutes, three editions.
    it "does not make a copy longer for its frame rate" $ do
      let ntsc = (facts "NTS" 7200 29.97 720 480 8 "mpeg2video" "m dvd") { mFolderChecksum = "FN" }
          fifty = (facts "FIF" 7200 50 1920 1080 8 "x264" "m 50p") { mFolderChecksum = "FF" }
      map (\e -> (eLabel e, length (eMembers e))) (analyze (Just 120) [ film, ntsc, fifty ]) `shouldBe` [ ("Standard Cut (120min)", 3) ]
      map (\e -> (eLabel e, length (eMembers e))) (analyze Nothing [ film, ntsc, fifty ]) `shouldBe` [ ("Standard Cut (120min)", 3) ]
    it "leaves a film made at 25 frames a second at its own length" $
      map (\e -> (eLabel e, eRuntimeSec e)) (analyze (Just 120) [ film, (facts "EUR" 7200 25 1920 1080 8 "x264" "m") { mFolderChecksum = "FE" } ]) `shouldBe` [ ("Standard Cut (120min)", 7200) ]
    it "scores resolution over bit depth" $ do
      let fourK = facts "A" 7200 23.976 3840 2160 10 "x265" "4k"
          hd10 = facts "B" 7200 23.976 1920 1080 10 "x265" "hd10"
          hd8 = facts "C" 7200 23.976 1920 1080 8 "x265" "hd8"
      (qualityScore fourK > qualityScore hd10, qualityScore hd10 > qualityScore hd8) `shouldBe` (True, True)
    it "makes the best copy of the standard cut the default" $ do
      let hd = facts "HD" 7200 23.976 1920 1080 8 "x264" "m 1080p"
          uhd = facts "UHD" 7200 23.976 3840 2160 10 "x265" "m 2160p"
          editions = analyze (Just 120) [ hd, uhd, ext { mCrc = "EXT" } ]
      defaults editions `shouldBe` [ "UHD" ]
      map (\e -> (eLabel e, eStandard e, eKey e)) editions `shouldBe` [ ("Standard Cut (120min)", True, "rt-120"), ("Extended Cut", False, "rt-128-extendedcut") ]
    it "with no runtime known, takes the cut holding the best copy as standard" $
      [ eStandard e | e <- analyze Nothing [ film, ext { mWidth = 3840, mHeight = 2160 } ] ] `shouldBe` [ False, True ]
    it "labels a copy by its picture" $ versionLabel (facts "AB12" 1 24 3840 2160 10 "hevc" "x") `shouldBe` "2160p x265 10bit ~AB12"
    -- Seen on blade, 2027-01-01: K-PAX as two folders of 60 minutes
    -- against 120. Before, they were one cut of 60 minutes.
    it "takes the two halves of a movie for one copy, not for a cut" $ do
      let editions = analyze (Just 120) [ sd "P1" 3600 "", sd "P2" 3610 "" ]
      labels editions `shouldBe` [ ("Standard Cut (120min)", True, [ "One of 2 parts 480p xvid 8bit ~P1", "One of 2 parts 480p xvid 8bit ~P2" ]) ]
      defaults editions `shouldBe` [ "P1" ]
    it "numbers the parts their names number, in that order" $
      labels (analyze (Just 120) [ sd "P2" 3610 "cd2", sd "P1" 3600 "cd1" ])
        `shouldBe` [ ("Standard Cut (120min)", True, [ "Part 1 of 2 480p xvid 8bit ~P1", "Part 2 of 2 480p xvid 8bit ~P2" ]) ]
    it "puts parts beside a whole copy of the same cut, and the whole copy is the default" $ do
      let editions = analyze (Just 120) [ sd "P1" 3600 "cd1", sd "P2" 3610 "cd2", film ]
      map (\e -> (eLabel e, length (eMembers e))) editions `shouldBe` [ ("Standard Cut (120min)", 3) ]
      defaults editions `shouldBe` [ "AAA" ]
    it "takes named parts that do not add up to the runtime for one longer copy" $
      labels (analyze (Just 120) [ film, sd "P1" 4500 "disc 1", sd "P2" 4500 "disc 2" ])
        `shouldBe` [ ("Standard Cut (120min)", True, [ "1080p x264 8bit ~AAA" ]), ("Extended Cut (150min)", False, [ "Part 1 of 2 480p xvid 8bit ~P1", "Part 2 of 2 480p xvid 8bit ~P2" ]) ]
    it "with no runtime, knows parts by their names alone" $
      labels (analyze Nothing [ sd "P1" 3600 "cd1", sd "P2" 3610 "cd2" ]) `shouldBe` [ ("Standard Cut (120min)", True, [ "Part 1 of 2 480p xvid 8bit ~P1", "Part 2 of 2 480p xvid 8bit ~P2" ]) ]
    it "keeps a part left over out of every cut" $ do
      let editions = analyze (Just 120) [ film, sd "P1" 3600 "cd1" ]
      labels editions `shouldBe` [ ("Standard Cut (120min)", True, [ "1080p x264 8bit ~AAA" ]), ("Incomplete (parts)", False, [ "Part 1 480p xvid 8bit ~P1" ]) ]
      defaults editions `shouldBe` [ "AAA" ]
    it "counts a folder that holds its parts as one copy of their length together" $
      map (\e -> (eLabel e, length (eMembers e))) (analyze (Just 120) [ film, (sd "W" 7190 "cd1") { mWhole = True } ]) `shouldBe` [ ("Standard Cut (120min)", 2) ]
    it "sets a named cut apart from copies of its length that name none" $
      labels (analyze (Just 120) [ film, (facts "UNR" 7230 23.976 1920 1080 8 "x264" "m unrated") { mFolderChecksum = "FU" } ])
        `shouldBe` [ ("Standard Cut (120min)", True, [ "1080p x264 8bit ~AAA" ]), ("Unrated Cut", False, [ "1080p x264 8bit ~UNR" ]) ]
    it "keeps theatrical with the standard cut" $
      map (\e -> (eLabel e, eStandard e, length (eMembers e))) (analyze (Just 120) [ film, (facts "THE" 7210 23.976 1280 720 8 "x264" "m theatrical 720p") { mFolderChecksum = "FT" }, ext ])
        `shouldBe` [ ("Theatrical Cut", True, 2), ("Extended Cut", False, 1) ]
    it "tells two cuts of one name apart by their minutes" $
      map eLabel (analyze (Just 120) [ film, ext, (facts "EX2" 9000 23.976 1920 1080 8 "x264" "m extended") { mFolderChecksum = "FX" } ])
        `shouldBe` [ "Standard Cut (120min)", "Extended Cut (128min)", "Extended Cut (150min)" ]
    it "labels a longer copy with no cut named by its length" $
      map eLabel (analyze (Just 147) [ facts "A" 8820 23.976 1920 1080 8 "x264" "", (facts "B" 11760 23.976 1920 1080 8 "x264" "") { mFolderChecksum = "FB2" }, (facts "C" 8000 23.976 1920 1080 8 "x264" "") { mFolderChecksum = "FC2" } ])
        `shouldBe` [ "Alternate Cut (133min)", "Standard Cut (147min)", "Extended Cut (196min)" ]
  describe "the video a library folder is known by" $ do
    let inFolder name files act = do
          tmp <- getTemporaryDirectory
          let dir = tmp <> "/filebort-videoof-" <> name
          removePathForcibly dir
          createDirectoryIfMissing True dir
          mapM_ (\(f, bytes) -> writeFile (dir <> "/" <> f) (replicate bytes 'x')) files
          r <- act dir
          removePathForcibly dir
          pure (fmap (drop (length dir + 1)) r)
    it "is the largest of several, which a sample beside the movie is not" $
      inFolder "largest" [ ("a sample.mkv", 10), ("the movie.mkv", 500), ("movie.nfo", 900) ] videoOf `shouldReturn` Just "the movie.mkv"
    it "is the first part by its number when they are named as parts" $
      inFolder "parts" [ ("film cd2.avi", 600), ("film cd1.avi", 500) ] videoOf `shouldReturn` Just "film cd1.avi"
    it "is the one video, and nothing when there is none" $ do
      inFolder "one" [ ("film.mkv", 5) ] videoOf `shouldReturn` Just "film.mkv"
      inFolder "none" [ ("movie.nfo", 5) ] videoOf `shouldReturn` Nothing
  describe "the stamp in movie.nfo" $ do
    it "labels as Kodi shows them" $
      kodiLabelsForGroup
        [ StampRow "122" "ck-a" "Theatrical Cut" "1080p x264 8bit ~aaaa1111" False
        , StampRow "122" "ck-b" "Extended Cut" "2160p x265 10bit ~bbbb2222" True
        , StampRow "122" "ck-c" "Extended Cut" "1080p x264 8bit ~cccc3333" False
        ]
        `shouldBe` [ ("ck-a", ("Theatrical Cut", False)), ("ck-b", ("Extended Cut 2160p x265 10bit", True)), ("ck-c", ("Extended Cut 1080p x264 8bit", False)) ]
    it "keeps the checksum on two copies of one quality" $
      map (fst . snd) (kodiLabelsForGroup [ StampRow "1" "a" "Cut" "1080p x264 8bit ~AAAA" True, StampRow "1" "b" "Cut" "1080p x264 8bit ~BBBB" False ])
        `shouldBe` [ "1080p x264 8bit ~AAAA", "1080p x264 8bit ~BBBB" ]
    it "puts the lines before </movie>, once, and takes them out again" $ do
      let nfo = T.intercalate "\n" [ "<movie>", "  <title>X</title>", "</movie>", "" ]
          stamped = applyStamp (Just ("Director's Cut 2160p", True)) nfo
      stamped `shouldBe` T.intercalate "\n" [ "<movie>", "  <title>X</title>", "  <hasvideoversions>true</hasvideoversions>", "  <videoassettitle>Director's Cut 2160p</videoassettitle>", "  <isdefaultvideoversion>true</isdefaultvideoversion>", "</movie>", "" ]
      applyStamp (Just ("Director's Cut 2160p", True)) stamped `shouldBe` stamped
      applyStamp Nothing stamped `shouldBe` nfo
    it "leaves an NFO with no </movie> alone" $ applyStamp (Just ("x", False)) "<movie>" `shouldBe` "<movie>"
  describe "the index" $ do
    it "reads a library folder's name" $
      parseFolderName "Predator Badlands (2025) [1.4 GB.1080p.x265.8b.107min] ~DC958F5B"
        `shouldBe` FolderMeta (Just "1.4 GB") (Just "1080p") (Just "x265") (Just 8) (Just 107) (Just "DC958F5B")
    it "reads a Kodi movie NFO whole" $ do
      let nfo =
            "<?xml version=\"1.0\"?><movie><title>Heat</title><originaltitle>Heat</originaltitle><sorttitle>Heat</sorttitle><year>1995</year><runtime>170</runtime>"
              <> "<ratings><rating name=\"imdb\"><value>8.3</value><votes>700000</votes></rating><rating name=\"themoviedb\" default=\"true\"><value>7.9</value><votes>7000</votes></rating></ratings>"
              <> "<mpaa>R</mpaa><plot>A crew.</plot><tagline>A Los Angeles crime saga</tagline><uniqueid type=\"imdb\">tt0113277</uniqueid><uniqueid type=\"tmdb\" default=\"true\">949</uniqueid>"
              <> "<genre>Crime</genre><genre>Drama</genre><country>United States of America</country><studio>Regency</studio><director>Michael Mann</director><credits>Michael Mann</credits>"
              <> "<set><name>None</name><overview/></set><actor><name>Al Pacino</name><role>Vincent Hanna</role></actor>"
              <> "<fileinfo><streamdetails><video><codec>hevc</codec><aspect>2.4</aspect><width>1920</width><height>800</height></video><audio><codec>dts</codec><language>eng</language><channels>6</channels></audio><subtitle><language>eng</language></subtitle></streamdetails></fileinfo></movie>"
      fmap (\m -> (lKodi m, lTmdb m, lTitle m, lYear m, lRuntime m, (lRating m, lVotes m), lCollection m)) (readLibraryMovie nfo)
        `shouldBe` Just ("tt0113277", Just "949", "Heat", Just 1995, Just 170, (7.9, 7000), Just "None")
      fmap (\m -> (lGenres m, lDirectors m, lActors m, lVideo m, lAudios m, lSubtitles m)) (readLibraryMovie nfo)
        `shouldBe` Just ([ "Crime", "Drama" ], [ "Michael Mann" ], [ ("Al Pacino", "Vincent Hanna") ], Stream "hevc" 2.4 1920 800, [ ("dts", "eng", 6) ], [ "eng" ])
    it "takes movie.nfo before any other" $ findFirstNfo [ "a.nfo", "Movie.NFO", "b.mkv" ] `shouldBe` Just "Movie.NFO"
  describe "subtitles from subdl" $ do
    let body = "{\"status\":true,\"subtitles\":[{\"url\":\"/s/1.zip\",\"unpack_files\":[{\"file_n_id\":\"f1\",\"name\":\"a.srt\",\"language\":\"EN\",\"format\":\"srt\",\"hi\":true,\"url\":\"/n/f1\"},{\"file_n_id\":\"f2\",\"name\":\"a.ass\",\"language\":\"en\",\"format\":\"ass\",\"url\":\"/n/f2\"},{\"file_n_id\":\"f3\",\"name\":\"b.srt\",\"language\":\"EN\",\"format\":\"SRT\",\"url\":\"/n/f3\"},{\"file_n_id\":\"f4\",\"name\":\"c.srt\",\"language\":\"TH\",\"format\":\"srt\",\"hi\":true,\"url\":\"/n/f4\"}]}]}"
    it "takes an .srt not for the hard of hearing, and one that is when there is no other" $ do
      fmap (fmap uId . pickUnpack "en") (unpacksFrom body) `shouldBe` Right (Just "f3")
      fmap (fmap uId . pickUnpack "TH") (unpacksFrom body) `shouldBe` Right (Just "f4")
      fmap (fmap uId . pickUnpack "es") (unpacksFrom body) `shouldBe` Right Nothing
    it "refuses an answer that is not subdl's" $ unpacksFrom "{\"subtitles\":[]}" `shouldBe` Left "subdl's answer has no status"
    it "asks by IMDB id, else by TMDB id, with the languages in capitals" $ do
      searchUrl "k&y" (Left "tt1375666") [ "en", "th" ] `shouldBe` "https://api.subdl.com/api/v1/subtitles?api_key=k%26y&type=movie&subs_per_page=30&unpack=1&imdb_id=tt1375666&languages=EN%2cTH"
      searchUrl "k" (Right 27205) [ "es" ] `shouldBe` "https://api.subdl.com/api/v1/subtitles?api_key=k&type=movie&subs_per_page=30&unpack=1&tmdb_id=27205&languages=ES"
    it "knows which languages a folder lacks" $
      missingLangs [ "M ~AA.en.srt", "M ~AA.mkv", "M ~AA.und.srt" ] "M ~AA" [ "en", "ES", "th" ] `shouldBe` [ "ES", "th" ]
    it "never says a key" $
      scrub (Net "curl" (Just "tmdbsecret") (Just "subsecret") Nothing 0 0 0 [] []) "curl: (6) https://x/?api_key=subsecret Bearer tmdbsecret" `shouldBe` "curl: (6) https://x/?api_key=[key] Bearer [key]"
  describe "artwork" $ do
    it "reads the kinds wanted" $ (parseKinds "poster, Fanart,clearlogo", parseKinds "") `shouldBe` ([ "poster", "fanart", "logo" ], [])
    it "takes an English PNG logo" $ (pickLogo [ ("/a.svg", "en"), ("/b.png", "de"), ("/c.png", "en") ], pickLogo [ ("/a.svg", "en"), ("/b.svg", "") ], pickLogo []) `shouldBe` (Just "/c.png", Nothing, Nothing)
    it "takes an English banner, else the first" $ (pickBanner "{\"tvbanner\":[{\"url\":\"u1\",\"lang\":\"de\"},{\"url\":\"u2\",\"lang\":\"en\"}]}", pickBanner "{\"tvbanner\":[{\"url\":\"u1\"}]}", pickBanner "{}") `shouldBe` (Just "u2", Just "u1", Nothing)
    it "reads the poster and the backdrop" $ (pairOf "{\"poster_path\": \"/p.jpg\", \"backdrop_path\": null}", pairOf "{\"id\": 13}") `shouldBe` ((Just "/p.jpg", Nothing), (Nothing, Nothing))
    it "names each kind's file" $ map (destFor "/l/M") [ "poster", "fanart", "logo", "banner" ] `shouldBe` [ "/l/M/poster.jpg", "/l/M/fanart.jpg", "/l/M/clearlogo.png", "/l/M/banner.jpg" ]
    it "finds a show's TMDB id in tvshow.nfo" $ do
      extractNfoTmdbId "<tvshow>\n  <title>X</title>\n  <uniqueid type=\"tmdb\" default=\"true\">\n  4589\n  </uniqueid>\n</tvshow>" `shouldBe` Just 4589
      extractNfoTmdbId "<tvshow></tvshow>" `shouldBe` Nothing
  describe "a name worked out again, beside the name kept" $
    it "says whether the folder, the name, both or neither differ" $
      map (verdict ("F", "n")) [ ("F", "n"), ("G", "n"), ("F", "m"), ("G", "m") ] `shouldBe` [ Same, FolderDiffers, NameDiffers, BothDiffer ]
  describe "trying a key" $ do
    it "knows TMDB's short API key from the long token filebort needs" $ do
      fmap (take 22) (tmdbShape "0123456789abcdef0123456789ABCDEF") `shouldBe` Just "this is 32 hex digits,"
      tmdbShape "eyJhbGciOiJIUzI1NiJ9.eyJhdWQiOiJ4In0.sig" `shouldBe` Nothing
    it "reads subdl's yes, its no with the reason it gives, and an answer that is not subdl's" $
      map subdlAnswer [ "{\"status\":true,\"subtitles\":[]}", "{\"status\":false,\"error\":\"Invalid api key\"}", "{\"status\":false}", "<html>", "{}" ]
        `shouldBe` [ Accepted, Refused "Invalid api key", Refused "subdl said no and gave no reason", Refused "the answer was not JSON", Refused "the answer has no status, so it is not subdl's" ]
