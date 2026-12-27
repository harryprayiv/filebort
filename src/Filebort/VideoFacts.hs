-- | What ffprobe says about a video file, and the tags a name is made
-- of: "1080p", "x265", "5.1", "8.0 GB", "5.8 Mbps".
--
-- Ported from uniDork's Stage namespace (RawProbe, RawStream,
-- RawFormat, fromRaw, bitDepthFrom), Versions.parseFrameRate, and the
-- tag functions of its Rename namespace. Same thresholds, same
-- rounding, same spellings.
module Filebort.VideoFacts
  ( Probed (..)
  , Video (..)
  , Audio (..)
  , fromFfprobe
  , ffprobeArgs
  , bitDepthFrom
  , frameRate
  , durationSeconds
  , minutes
  , effectiveBitRate
  , gigabytes
  , mbps
  , vfTag
  , vcTag
  , acTag
  , channelsTag
  , resolutionStr
  , primaryAudio
  , probedToJson
  , probedFromJson
  ) where

import Data.ByteString (ByteString)
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With, encodeUtf8)
import Data.Text.Encoding.Error (lenientDecode)
import Data.Text.Read qualified as R
import Nixtune.Catalog.Json (Value (..))
import Nixtune.Catalog.Json qualified as Json

data Video = Video
  { vCodec :: !Text
  , vWidth, vHeight :: !Int
  , vBitDepth :: !Int
  , vPixFmt :: !Text
  , vBitRate :: !(Maybe Integer)
  , vFps :: !Double
  }
  deriving stock (Eq, Show)

data Audio = Audio
  { aCodec :: !Text
  , aChannels :: !Int
  , aLayout :: !Text
  , aLanguage :: !Text
  }
  deriving stock (Eq, Show)

data Probed = Probed
  { pPath :: !FilePath
  , pCrc :: !Text
  -- ^ CRC-32 of the whole file, eight upper-case hex digits, as rhash
  -- printed it for uniDork ("%C")
  , pSize :: !Integer
  , pDuration :: !Double
  , pVideo :: !Video
  , pAudios :: ![Audio]
  , pSubtitles :: ![(Text, Text)]
  -- ^ codec and language
  }
  deriving stock (Eq, Show)

ffprobeArgs :: FilePath -> [String]
ffprobeArgs path = [ "-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", path ]

txt :: ByteString -> Text
txt = decodeUtf8With lenientDecode

nat :: Text -> Maybe Integer
nat t = case R.decimal (T.strip t) of
  Right (n, "") -> Just n
  _ -> Nothing

-- | The bit depth ffprobe gives, and failing that what the pixel
-- format's name says.
bitDepthFrom :: Maybe Int -> Text -> Int
bitDepthFrom (Just n) _ = n
bitDepthFrom Nothing pixFmt
  | has [ "p10", "10le", "10be" ] = 10
  | has [ "p12", "12le", "12be" ] = 12
  | otherwise = 8
  where
    has = any (`T.isInfixOf` pixFmt)

-- | "24000/1001" as a number. Nothing sensible is 0.
frameRate :: Text -> Double
frameRate t = case T.splitOn "/" (T.strip t) of
  [ n, d ] -> case (float n, float d) of
    (Just a, Just b) -> if b <= 0 then 0 else a / b
    _ -> 0
  [ single ] -> fromMaybe 0 (float single)
  _ -> 0

float :: Text -> Maybe Double
float t = case R.signed R.double (T.strip t) of
  Right (d, "") -> Just d
  _ -> Nothing

-- | ffprobe's JSON for one file, with the checksum worked out apart.
-- The first video stream is the video. A file with none gets an empty
-- one, as in uniDork.
fromFfprobe :: FilePath -> Text -> ByteString -> Either String Probed
fromFfprobe path crc out = case Json.parse out of
  Nothing -> Left "ffprobe's answer is not JSON"
  Just doc ->
    let streams = case Json.at [ "streams" ] doc of
          Just (Array ss) -> ss
          _ -> []
        str name s = maybe "" txt (Json.at [ name ] s >>= Json.text)
        int name s = maybe 0 round (Json.at [ name ] s >>= Json.number) :: Int
        kind k s = str "codec_type" s == k
        language s = maybe "" txt (Json.at [ "tags", "language" ] s >>= Json.text)
        video = case filter (kind "video") streams of
          [] -> Video "" 0 0 8 "" Nothing 0
          v : _ ->
            let raw = (Json.at [ "bits_per_raw_sample" ] v >>= Json.text) >>= \b -> Just (maybe 8 fromIntegral (nat (txt b)))
                rate = (Json.at [ "bit_rate" ] v >>= Json.text) >>= nat . txt
             in Video (str "codec_name" v) (int "width" v) (int "height" v) (bitDepthFrom raw (str "pix_fmt" v)) (str "pix_fmt" v) rate (frameRate (let r = str "avg_frame_rate" v in if T.null r then "0/0" else r))
        size = fromMaybe 0 ((Json.at [ "format", "size" ] doc >>= Json.text) >>= nat . txt)
        duration = fromMaybe 0 ((Json.at [ "format", "duration" ] doc >>= Json.text) >>= float . txt)
     in Right
          Probed
            { pPath = path
            , pCrc = crc
            , pSize = size
            , pDuration = duration
            , pVideo = video
            , pAudios = [ Audio (str "codec_name" s) (int "channels" s) (str "channel_layout" s) (language s) | s <- streams, kind "audio" s ]
            , pSubtitles = [ (str "codec_name" s, language s) | s <- streams, kind "subtitle" s ]
            }

primaryAudio :: Probed -> Maybe Audio
primaryAudio = listToMaybe . pAudios

-- | Whole seconds, rounded down. Below zero is zero.
durationSeconds :: Double -> Integer
durationSeconds d = if d < 0 || isNaN d then 0 else floor d

minutes :: Double -> Integer
minutes d = durationSeconds d `div` 60

-- | The video stream's bit rate, and failing that the whole file's
-- size over its length.
effectiveBitRate :: Maybe Integer -> Integer -> Double -> Integer
effectiveBitRate (Just b) _ _ = b
effectiveBitRate Nothing size d = case durationSeconds d of
  0 -> 0
  secs -> size * 8 `div` secs

-- | "8.0 GB" under ten, "12 GB" from ten up, in units of 2^30.
gigabytes :: Integer -> Text
gigabytes = scaled 1073741824 " GB"

-- | "5.8 Mbps" under ten, "11 Mbps" from ten up, in millions.
mbps :: Integer -> Text
mbps = scaled 1000000 " Mbps"

scaled :: Integer -> Text -> Integer -> Text
scaled one unit n
  | whole >= 10 = shown ((n + one `div` 2) `div` one) <> unit
  | otherwise = shown whole <> "." <> shown (tenths `mod` 10) <> unit
  where
    tenths = (n * 10 + one `div` 2) `div` one
    whole = tenths `div` 10
    shown = T.pack . show

vfTag :: Int -> Int -> Text
vfTag w h
  | w >= 3000 || h >= 1700 = "2160p"
  | w >= 2300 || h >= 1300 = "1440p"
  | w >= 1800 || h >= 800 = "1080p"
  | w >= 1100 || h >= 700 = "720p"
  | h >= 540 = "576p"
  | h >= 380 = "480p"
  | otherwise = "SD"

vcTag :: Text -> Text
vcTag raw = case T.toLower raw of
  "hevc" -> "x265"
  "h265" -> "x265"
  "h264" -> "x264"
  "avc" -> "x264"
  "av1" -> "av1"
  "vp9" -> "vp9"
  "mpeg4" -> "xvid"
  other -> other

acTag :: Text -> Text
acTag raw = case T.toUpper raw of
  "TRUEHD" -> "TrueHD"
  "OPUS" -> "Opus"
  other -> other

channelsTag :: Int -> Text
channelsTag = \case
  1 -> "1.0"
  2 -> "2.0"
  6 -> "5.1"
  8 -> "7.1"
  n -> T.pack (show n)

resolutionStr :: Int -> Int -> Text
resolutionStr w h = T.pack (show w) <> "x" <> T.pack (show h)

-- | A probe as uniDork keeps it in files.probe_json
-- (Stage.ProbeResult.toJson), key for key, so rows either program
-- wrote are read by the other.
probedToJson :: Probed -> ByteString
probedToJson p =
  Json.render $
    Object
      [ ("video_path", String (encodeUtf8 (T.pack (pPath p))))
      , ("crc32", text (pCrc p))
      , ("size_bytes", num (pSize p))
      , ("duration_sec", Number (pDuration p))
      , ( "video"
        , Object
            [ ("codec", text (vCodec v))
            , ("width", num (vWidth v))
            , ("height", num (vHeight v))
            , ("bit_depth", num (vBitDepth v))
            , ("pix_fmt", text (vPixFmt v))
            , ("bit_rate", maybe Null num (vBitRate v))
            , ("fps", Number (vFps v))
            ]
        )
      , ("audios", Array [ Object [ ("codec", text (aCodec a)), ("channels", num (aChannels a)), ("channel_layout", text (aLayout a)), ("language", text (aLanguage a)) ] | a <- pAudios p ])
      , ("subtitles", Array [ Object [ ("codec", text c), ("language", text l) ] | (c, l) <- pSubtitles p ])
      ]
  where
    v = pVideo p
    text = String . encodeUtf8
    num :: (Integral a) => a -> Value
    num = Number . fromIntegral

-- | uniDork: Stage.ProbeResult.fromJson, with its older single "audio".
probedFromJson :: ByteString -> Either String Probed
probedFromJson body = case Json.parse body of
  Nothing -> Left "the kept probe is not JSON"
  Just doc -> do
    let str path = txt <$> (Json.at path doc >>= Json.text)
        int path = round <$> (Json.at path doc >>= Json.number) :: Maybe Integer
        need what = maybe (Left ("the kept probe has no " <> what)) Right
        audio a = Audio (maybe "" txt (Json.at [ "codec" ] a >>= Json.text)) (maybe 0 round (Json.at [ "channels" ] a >>= Json.number)) (maybe "" txt (Json.at [ "channel_layout" ] a >>= Json.text)) (maybe "" txt (Json.at [ "language" ] a >>= Json.text))
    path <- need "video_path" (str [ "video_path" ])
    crc <- need "crc32" (str [ "crc32" ])
    size <- need "size_bytes" (int [ "size_bytes" ])
    duration <- need "duration_sec" (Json.at [ "duration_sec" ] doc >>= Json.number)
    codec <- need "video codec" (str [ "video", "codec" ])
    Right
      Probed
        { pPath = T.unpack path
        , pCrc = crc
        , pSize = size
        , pDuration = duration
        , pVideo = Video codec (maybe 0 fromIntegral (int [ "video", "width" ])) (maybe 0 fromIntegral (int [ "video", "height" ])) (maybe 8 fromIntegral (int [ "video", "bit_depth" ])) (fromMaybe "" (str [ "video", "pix_fmt" ])) (int [ "video", "bit_rate" ]) (fromMaybe 0 (Json.at [ "video", "fps" ] doc >>= Json.number))
        , pAudios = case (Json.at [ "audios" ] doc, Json.at [ "audio" ] doc) of
            (Just (Array as), _) -> map audio as
            (_, Just a@(Object _)) -> [ audio a ]
            _ -> []
        , pSubtitles = case Json.at [ "subtitles" ] doc of
            Just (Array ss) -> [ (maybe "" txt (Json.at [ "codec" ] x >>= Json.text), maybe "" txt (Json.at [ "language" ] x >>= Json.text)) | x <- ss ]
            _ -> []
        }
