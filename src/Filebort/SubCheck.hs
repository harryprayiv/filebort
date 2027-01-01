-- | A subtitle file read and judged against the video it is for: does
-- it have cues, do they end where the video ends, and are its words of
-- the language its name says.
--
-- Not uniDork's, which fetched a subtitle and kept whatever came.
-- .inference/filebort.allium, SubtitleRead. All of it is pure.
--
-- What is NOT judged, and cannot be from the file: whether the cues
-- are in time with the speech.
module Filebort.SubCheck
  ( Cues (..)
  , isText
  , decode
  , readCues
  , clock
  , Told (..)
  , told
  , scriptOf
  , Why (..)
  , judge
  , why
  ) where

import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.Char (isAlpha, isDigit, ord)
import Data.List (sortOn)
import Data.Maybe (mapMaybe)
import Data.Ord (Down (..))
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf16BEWith, decodeUtf16LEWith, decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import Data.Text.Read qualified as R

-- | What a subtitle file holds.
data Cues = Cues
  { cCount :: !Int
  , cFirst :: !Double
  -- ^ when the first cue starts, in seconds
  , cLast :: !Double
  -- ^ when the last cue ends
  , cWords :: ![Text]
  -- ^ its words, lower case
  }
  deriving stock (Eq, Show)

-- | The endings whose files are text that is read here. A .sub is not
-- among them: it is as often a picture subtitle with an .idx beside it.
isText :: Text -> Bool
isText name = any (`T.isSuffixOf` T.toLower name) [ ".srt", ".vtt", ".ass", ".ssa" ]

-- | A subtitle file's bytes as text: UTF-16 when it begins with that
-- mark, UTF-8 otherwise, with what is neither left as a mark.
decode :: ByteString -> Text
decode bytes
  | BS.take 2 bytes == BS.pack [ 0xFF, 0xFE ] = decodeUtf16LEWith lenientDecode (BS.drop 2 bytes)
  | BS.take 2 bytes == BS.pack [ 0xFE, 0xFF ] = decodeUtf16BEWith lenientDecode (BS.drop 2 bytes)
  | otherwise = T.dropWhile (== '\xFEFF') (decodeUtf8With lenientDecode bytes)

-- | "01:02:03,450", "1:02:03.45" and "02:03.450" as seconds.
clock :: Text -> Maybe Double
clock t = case map T.strip (T.splitOn ":" (T.strip t)) of
  [ h, m, s ] -> (\a b c -> a * 3600 + b * 60 + c) <$> whole h <*> whole m <*> seconds s
  [ m, s ] -> (\b c -> b * 60 + c) <$> whole m <*> seconds s
  _ -> Nothing
  where
    whole x = if not (T.null x) && T.all isDigit x && T.length x < 6 then Just (fromIntegral (T.foldl' (\n c -> n * 10 + ord c - 48) (0 :: Int) x)) else Nothing
    seconds x = case R.double (T.replace "," "." x) of
      Right (d, rest) | T.null (T.strip rest) -> Just d
      _ -> Nothing

-- | A line's words: what is in angle brackets and braces taken out,
-- every mark turned to a space.
wordsOf :: Text -> [Text]
wordsOf = T.words . T.map (\c -> if isAlpha c || c == '\'' then c else ' ') . T.toLower . untagged
  where
    untagged t = case T.break (`elem` ("<{" :: String)) t of
      (before, "") -> before
      (before, rest) ->
        let close = if "<" `T.isPrefixOf` rest then '>' else '}'
         in before <> " " <> untagged (T.drop 1 (T.dropWhile (/= close) rest))

-- | The cues of a file, by its ending: .ass and .ssa by their
-- "Dialogue:" lines, anything else by its "start --> end" lines, which
-- is both .srt and .vtt.
readCues :: Text -> Text -> Cues
readCues name body
  | any (`T.isSuffixOf` T.toLower name) [ ".ass", ".ssa" ] = build (mapMaybe dialogue rows) (concatMap (wordsOf . T.replace "\\N" " " . T.replace "\\n" " ") [ text | Just (_, _, text) <- map dialogueParts rows ])
  | otherwise = build (mapMaybe arrow rows) (concatMap wordsOf (filter spoken rows))
  where
    rows = map (T.dropWhileEnd (== '\r')) (T.lines body)
    build times ws = Cues (length times) (if null times then 0 else minimum (map fst times)) (if null times then 0 else maximum (map snd times)) ws
    arrow row = case T.breakOn "-->" row of
      (_, "") -> Nothing
      (a, b) -> (,) <$> clock a <*> clock (T.takeWhile (/= ' ') (T.strip (T.drop 3 b)))
    spoken row = not (T.null (T.strip row)) && not ("-->" `T.isInfixOf` row) && not (T.all isDigit (T.strip row)) && not (any (`T.isPrefixOf` row) [ "WEBVTT", "NOTE", "STYLE" ])
    dialogueParts row = case T.stripPrefix "Dialogue:" row of
      Nothing -> Nothing
      Just rest -> case T.splitOn "," rest of
        _ : start : end : more | length more >= 7 -> Just (start, end, T.intercalate "," (drop 6 more))
        _ -> Nothing
    dialogue row = dialogueParts row >>= \(a, b, _) -> (,) <$> clock a <*> clock b

-- | What a file's words say it is written in.
data Told
  = Script !Text
  -- ^ mostly letters of one script that is not Latin: "thai", "kana",
  -- "hangul", "han", "cyrillic", "greek", "hebrew", "arabic",
  -- "devanagari"
  | Tongue !Text
  -- ^ Latin letters, and the commonest short words of one language:
  -- its two-letter code
  deriving stock (Eq, Show)

scriptOfChar :: Char -> Maybe Text
scriptOfChar c
  | within 0x0E00 0x0E7F = Just "thai"
  | within 0x3040 0x30FF = Just "kana"
  | within 0xAC00 0xD7AF || within 0x1100 0x11FF = Just "hangul"
  | within 0x4E00 0x9FFF || within 0x3400 0x4DBF = Just "han"
  | within 0x0400 0x04FF = Just "cyrillic"
  | within 0x0370 0x03FF = Just "greek"
  | within 0x0590 0x05FF = Just "hebrew"
  | within 0x0600 0x06FF = Just "arabic"
  | within 0x0900 0x097F = Just "devanagari"
  | otherwise = Nothing
  where
    within lo hi = ord c >= lo && ord c <= hi

-- | The script a language is written in, for the languages that are
-- not written in Latin letters. Japanese is told by its kana, which
-- every Japanese sentence has; Chinese by Han with no kana.
scriptOf :: Text -> Maybe Text
scriptOf lang = lookup (T.toLower lang) table
  where
    table =
      [ ("th", "thai"), ("ja", "kana"), ("ko", "hangul"), ("zh", "han"), ("el", "greek"), ("he", "hebrew"), ("hi", "devanagari"), ("mr", "devanagari"), ("ne", "devanagari") ]
        <> [ (l, "cyrillic") | l <- [ "ru", "uk", "bg", "sr", "mk", "be", "kk" ] ]
        <> [ (l, "arabic") | l <- [ "ar", "fa", "ur" ] ]

-- | The commonest short words of the languages told apart by them.
common :: [(Text, [Text])]
common =
  [ ("en", T.words "the and you that is it of to what this not with have are was for your we i'm don't he she they his her there would about just know")
  , ("es", T.words "que de no la el es y en lo un por una los se con para qu\233 me si pero las mi est\225 como te yo bien esto muy")
  , ("fr", T.words "je de est pas le vous la tu que un il et les ne une ce en on \231a des pour qui dans mais nous c'est j'ai bien elle")
  , ("de", T.words "ich sie das ist du nicht die und es der was wir er zu ein in mit mir den wie auf dass so eine aber hier haben")
  , ("it", T.words "che non di \232 la il un per sono mi ho lo ma ti una si con cosa le se come io ci questo bene del della")
  , ("pt", T.words "que n\227o de o \233 eu um voc\234 para uma isso se com ele os em me est\225 por mas como ela bem na do da meu")
  , ("nl", T.words "de het een ik je van en dat is niet in te op wat dit met voor er maar zijn heb hij ze aan naar ook")
  ]

-- | What a file's words say it is written in, or nothing when there
-- are too few to say or they do not point one way. At least sixty
-- words; a script by more than half the letters; a language by more of
-- its common words than any other's by a fifth, and by one word in six.
told :: [Text] -> Maybe Told
told ws
  | length ws < 60 = Nothing
  | otherwise = case sortOn (Down . snd) scripts of
      (s, k) : _ | k * 2 > letters -> Just (Script (if s == "han" && lookupCount "kana" * 20 > letters then "kana" else s))
      _ -> case sortOn (Down . snd) tongues of
        (l, a) : (_, b) : _ | a * 6 >= length ws, a * 5 >= b * 6 -> Just (Tongue l)
        _ -> Nothing
  where
    letters = length (filter isAlpha (concatMap T.unpack ws))
    scripts = [ (s, length [ () | w <- ws, c <- T.unpack w, scriptOfChar c == Just s ]) | s <- [ "thai", "kana", "hangul", "han", "cyrillic", "greek", "hebrew", "arabic", "devanagari" ] ]
    lookupCount s = maybe 0 id (lookup s scripts)
    tongues = [ (l, length (filter (`elem` list) ws)) | (l, list) <- common ]

-- | What is wrong with a subtitle for a video.
data Why
  = TooFew !Int
  -- ^ fewer than twenty cues: how many
  | RunsPast !Double
  -- ^ its last cue ends this many seconds after the video does
  | StopsShort !Double
  -- ^ its last cue ends this many seconds before the video does
  | NotLanguage !Text
  -- ^ its words are of this language or script and its name says
  -- another
  deriving stock (Eq, Show)

-- | A subtitle's cues against the video's length in seconds (0 when it
-- is not known) and the language its name says, as a two-letter code.
-- Nothing in the list: nothing was found wrong.
--
-- The numbers are chosen, not measured. A subtitle for a longer cut
-- runs past the end; one for a shorter cut, or for the first of two
-- parts, stops far short. Credits have no cues, so a subtitle that
-- fits still stops before the end: up to a quarter of the video, and
-- never less than three minutes, is allowed for.
judge :: Double -> Text -> Cues -> [Why]
judge duration lang cues =
  [ TooFew (cCount cues) | cCount cues < 20 ]
    <> [ RunsPast (cLast cues - duration) | duration > 0, cCount cues >= 20, cLast cues > duration + 90 ]
    <> [ StopsShort (duration - cLast cues) | duration > 0, cCount cues >= 20, cLast cues < duration - max 180 (duration / 4) ]
    <> case (told (cWords cues), scriptOf lang) of
      (Just (Script s), Just wanted) | s /= wanted -> [ NotLanguage s ]
      (Just (Script s), Nothing) -> [ NotLanguage s ]
      (Just (Tongue l), Just _) -> [ NotLanguage l ]
      (Just (Tongue l), Nothing) | T.toLower lang `elem` map fst common, l /= T.toLower lang -> [ NotLanguage l ]
      _ -> []

-- | A reason in words.
why :: Why -> String
why = \case
  TooFew n -> "has " <> show n <> " cue(s)"
  RunsPast s -> "its last cue ends " <> minutes s <> " after the video does"
  StopsShort s -> "its last cue ends " <> minutes s <> " before the video does"
  NotLanguage l -> "its words are " <> T.unpack l
  where
    minutes s = show (round (s / 60) :: Int) <> " min"
