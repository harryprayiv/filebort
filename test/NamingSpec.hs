-- | uniDork's own test cases for its Rename and Stage namespaces,
-- carried over, and the two formats of its nix/config.nix rendered
-- whole.
module NamingSpec (spec) where

import Data.ByteString.Char8 qualified as B
import Filebort.Format
import Filebort.Naming
import Filebort.VideoFacts
import Test.Hspec

-- | uniDork's Stage.exampleFfprobeJson.
ffprobeSays :: B.ByteString
ffprobeSays =
  B.unlines
    [ "{ \"streams\": ["
    , "  { \"codec_type\": \"video\", \"codec_name\": \"hevc\", \"width\": 1920, \"height\": 1080, \"pix_fmt\": \"yuv420p10le\", \"avg_frame_rate\": \"24000/1001\", \"bit_rate\": \"5000000\" },"
    , "  { \"codec_type\": \"audio\", \"codec_name\": \"eac3\", \"channels\": 6, \"channel_layout\": \"5.1\", \"tags\": { \"language\": \"eng\" } },"
    , "  { \"codec_type\": \"subtitle\", \"codec_name\": \"subrip\", \"tags\": { \"language\": \"eng\" } }"
    , "], \"format\": { \"size\": \"2600000000\", \"duration\": \"5025.024000\" } }"
    ]

probed :: Probed
probed = either error id (fromFfprobe "/movies/x.mkv" "ABCD1234" ffprobeSays)

movieFormat, tvFormat :: ([Part], [Part])
movieFormat = either error id (splitMovieFormat "{ny} [{gigabytes}.{vf}.{vc}.{bitdepth}b.{minutes}min] ~{crc32}/{ny} [{vc}_{bitdepth}b_{resolution}_{mbps}_{ac}-{channels}] ~{crc32}")
tvFormat = (fst movieFormat, snd movieFormat)

spec :: Spec
spec = describe "naming" $ do
  it "parses a format (uniDork: Rename.parseFormat.test)" $ do
    parseFormat "" `shouldBe` []
    parseFormat "hello" `shouldBe` [ Literal "hello" ]
    parseFormat "{a}" `shouldBe` [ Token "a" ]
    parseFormat "x{a}y" `shouldBe` [ Literal "x", Token "a", Literal "y" ]
    parseFormat "{a}{b}" `shouldBe` [ Token "a", Token "b" ]
    parseFormat "{ny} [{vf}]" `shouldBe` [ Token "ny", Literal " [", Token "vf", Literal "]" ]
    parseFormat "a{b" `shouldBe` [ Literal "a", Literal "{b" ]
  it "tightens a rendered name (uniDork: Rename.tighten.test)" $ do
    tighten "hello  world" `shouldBe` "hello world"
    tighten "  hello   world  " `shouldBe` "hello world"
    tighten "a__b" `shouldBe` "a_b"
    tighten "a___b" `shouldBe` "a_b"
    tighten "[x_y_]" `shouldBe` "[x_y]"
    tighten "[_x_y]" `shouldBe` "[x_y]"
  it "makes a title safe for a file name" $ do
    sanitize "Mission: Impossible - Dead Reckoning, Part One" `shouldBe` "Mission Impossible - Dead Reckoning Part One"
    sanitize "Don't Look Up" `shouldBe` "Dont Look Up"
    sanitize "Who Is Alive?" `shouldBe` "Who Is Alive"
    sanitize "Face/Off" `shouldBe` "Face Off"
    sanitize "WALL\183E" `shouldBe` "WALL\183E"
  it "sizes in gigabytes (uniDork: Rename.gigabytes.test)" $
    map gigabytes [ 0, 1073741824, 5368709120, 8589934592, 12884901888, 25769803776, 429496729 ] `shouldBe` [ "0.0 GB", "1.0 GB", "5.0 GB", "8.0 GB", "12 GB", "24 GB", "0.4 GB" ]
  it "rates in megabits (uniDork: Rename.mbps.test)" $
    map mbps [ 0, 1500000, 5800000, 11000000, 31000000 ] `shouldBe` [ "0.0 Mbps", "1.5 Mbps", "5.8 Mbps", "11 Mbps", "31 Mbps" ]
  it "names a picture size (uniDork: Rename.vfTag.test)" $
    map (uncurry vfTag) [ (3840, 2160), (3840, 2080), (1920, 1080), (1920, 800), (1920, 1040), (1280, 720), (720, 576), (720, 404), (640, 360) ]
      `shouldBe` [ "2160p", "2160p", "1080p", "1080p", "1080p", "720p", "576p", "480p", "SD" ]
  it "names codecs and channels (uniDork: Rename.vcTag.test, Rename.channelsTag.test)" $ do
    map vcTag [ "hevc", "HEVC", "h264", "av1", "mpeg4", "vc1" ] `shouldBe` [ "x265", "x265", "x264", "av1", "xvid", "vc1" ]
    map channelsTag [ 2, 6, 8, 3 ] `shouldBe` [ "2.0", "5.1", "7.1", "3" ]
    map acTag [ "eac3", "truehd", "opus", "dts", "pcm_s16le" ] `shouldBe` [ "EAC3", "TrueHD", "Opus", "DTS", "PCM_S16LE" ]
  it "works out the bit depth (uniDork: Stage.bitDepthFrom.test)" $ do
    bitDepthFrom (Just 10) "yuv420p" `shouldBe` 10
    bitDepthFrom (Just 8) "yuv420p10le" `shouldBe` 8
    bitDepthFrom Nothing "yuv420p10le" `shouldBe` 10
    bitDepthFrom Nothing "yuv420p12le" `shouldBe` 12
    bitDepthFrom Nothing "yuv420p" `shouldBe` 8
    bitDepthFrom Nothing "" `shouldBe` 8
  it "reads ffprobe's answer (uniDork: Stage.fromRaw.test, Stage.fromRawTracks.test)" $ do
    (pPath probed, pCrc probed, pSize probed, durationSeconds (pDuration probed)) `shouldBe` ("/movies/x.mkv", "ABCD1234", 2600000000, 5025)
    let v = pVideo probed
    (vCodec v, vWidth v, vHeight v, vBitDepth v, vBitRate v) `shouldBe` ("hevc", 1920, 1080, 10, Just 5000000)
    (vFps v > 23.9 && vFps v < 24.0) `shouldBe` True
    pAudios probed `shouldBe` [ Audio "eac3" 6 "5.1" "eng" ]
    pSubtitles probed `shouldBe` [ ("subrip", "eng") ]
  it "works a bit rate out of the size and the length when the stream gives none" $ do
    effectiveBitRate Nothing 2600000000 5025.9 `shouldBe` 4139303
    effectiveBitRate Nothing 1000 0.5 `shouldBe` 0
    effectiveBitRate (Just 7) 1000 10 `shouldBe` 7
  it "names a movie's folder and file by uniDork's format" $
    movieTarget movieFormat (Movie 603 (Just "tt0133093") "The Matrix" (Just 1999) 136) probed
      `shouldBe` ("The Matrix (1999) [2.4 GB.1080p.x265.10b.83min] ~ABCD1234", "The Matrix (1999) [x265_10b_1920x1080_5.0 Mbps_EAC3-5.1] ~ABCD1234.mkv")
  it "writes 0000 for a movie TMDB gives no year, and noaudio for a silent file" $
    movieTarget movieFormat (Movie 1 Nothing "Untitled: A Film" Nothing 0) (probed { pAudios = [] })
      `shouldBe` ("Untitled A Film (0000) [2.4 GB.1080p.x265.10b.83min] ~ABCD1234", "Untitled A Film (0000) [x265_10b_1920x1080_5.0 Mbps_noaudio-0] ~ABCD1234.mkv")
  it "names an episode's three levels by uniDork's format" $ do
    let fmt = either error id (splitTvFormat "{ny}/Season {s00}/{n} - S{s00}E{e00} - {t} [{vc}_{bitdepth}b_{resolution}_{mbps}_{ac}-{channels}] ~{crc32}")
    episodeTarget fmt (Job "Severance" (Just 2022) 2 [ (3, "Who Is Alive?") ]) probed
      `shouldBe` ("Severance (2022)", "Season 02", "Severance - S02E03 - Who Is Alive [x265_10b_1920x1080_5.0 Mbps_EAC3-5.1] ~ABCD1234.mkv")
    episodeTarget fmt (Job "The Wire" Nothing 5 [ (1, "More with Less"), (2, "Unconfirmed Reports") ]) probed
      `shouldBe` ("The Wire", "Season 05", "The Wire - S05E01E02 - More with Less Unconfirmed Reports [x265_10b_1920x1080_5.0 Mbps_EAC3-5.1] ~ABCD1234.mkv")
  it "wants a slash in the movie format and exactly two in the TV format" $ do
    either id (const "") (splitMovieFormat "{ny}") `shouldBe` "the movie format must contain '/' separating the folder's format from the file's"
    either id (const "") (splitTvFormat "{ny}/{t}") `shouldBe` "the TV format must contain exactly two '/': show, season, file"
    fst tvFormat `shouldBe` fst movieFormat
  it "knows a video by its extension, and a name without it" $ do
    map isVideo [ "a.MKV", "a.mp4", "a.nfo", "a.ts", "a.srt" ] `shouldBe` [ True, True, False, True, False ]
    map basenameNoExt [ "The.Matrix.1999.mkv", "noext", "a.b" ] `shouldBe` [ "The.Matrix.1999", "noext", "a" ]
