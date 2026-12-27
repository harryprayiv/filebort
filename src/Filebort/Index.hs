-- | A movie of the library as its Kodi NFO and its folder's name
-- describe it: what the library index keeps.
--
-- Ported from uniDork's Nfo namespace (parseMovie and what it calls,
-- parseFolderName) with its Movie record.
module Filebort.Index
  ( LibraryMovie (..)
  , Stream (..)
  , FolderMeta (..)
  , parseFolderName
  , readLibraryMovie
  , findFirstNfo
  ) where

import Data.Char (isDigit)
import Data.List (find)
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Read qualified as R
import Filebort.Xml

-- | The video stream an NFO describes.
data Stream = Stream
  { stCodec :: !Text
  , stAspect :: !Double
  , stWidth, stHeight :: !Int
  }
  deriving stock (Eq, Show)

data LibraryMovie = LibraryMovie
  { lKodi :: !Text
  , lImdb, lTmdb, lTvdb :: !(Maybe Text)
  , lTitle, lOriginal, lSort :: !Text
  , lCollection :: !(Maybe Text)
  , lRuntime, lYear :: !(Maybe Int)
  , lRating :: !Double
  , lVotes :: !Int
  , lMpaa, lPlot, lTagline :: !Text
  , lGenres, lTags, lCountries, lStudios, lDirectors, lCredits :: ![Text]
  , lVideo :: !Stream
  , lAudios :: ![(Text, Text, Int)]
  -- ^ codec, language, channels
  , lSubtitles :: ![Text]
  , lActors :: ![(Text, Text)]
  -- ^ name and role
  }
  deriving stock (Eq, Show)

-- | What a library folder's name says: "Title (Year) [1.4
-- GB.1080p.x265.8b.107min] ~DC958F5B".
data FolderMeta = FolderMeta
  { fSize, fResolution, fCodec :: !(Maybe Text)
  , fBitDepth, fRuntimeMin :: !(Maybe Int)
  , fChecksum :: !(Maybe Text)
  }
  deriving stock (Eq, Show)

-- | A number with nothing around it, as uniDork's Nat.fromText.
nat :: Text -> Maybe Int
nat t = if not (T.null t) && T.all isDigit t && T.length t < 18 then Just (read (T.unpack t)) else Nothing

float :: Text -> Maybe Double
float t = case R.signed R.double t of
  Right (d, "") -> Just d
  _ -> Nothing

after :: Text -> Text -> Maybe Text
after sep t = case T.breakOn sep t of
  (_, rest) | not (T.null rest) -> Just (T.strip (T.drop (T.length sep) rest))
  _ -> Nothing

parseFolderName :: Text -> FolderMeta
parseFolderName name = FolderMeta size (present [ "2160p", "1440p", "1080p", "720p", "576p", "480p" ]) (present [ "x265", "x264", "av1", "vp9", "xvid", "h265", "h264" ]) depth runtime (after "~" name)
  where
    content = case T.breakOn "[" name of
      (_, rest) | not (T.null rest), (inner, close) <- T.breakOn "]" (T.drop 1 rest), not (T.null close) -> inner
      _ -> ""
    present = find (`T.isInfixOf` content)
    depth
      | "10b" `T.isInfixOf` content = Just 10
      | "12b" `T.isInfixOf` content = Just 12
      | "8b" `T.isInfixOf` content = Just 8
      | otherwise = Nothing
    runtime = find ("min" `T.isSuffixOf`) (T.splitOn "." content) >>= nat . T.dropEnd 3
    size = case T.breakOn "GB" content of
      (before, rest) | not (T.null rest) -> Just (T.strip (before <> "GB"))
      _ -> Nothing

optText :: Text -> Node -> Maybe Text
optText name n = case allText <$> findFirst name n of
  Just t | not (T.null t) -> Just t
  _ -> Nothing

textOr :: Text -> Text -> Node -> Text
textOr d name = fromMaybe d . optText name

-- | A Kodi movie NFO read whole. Nothing for a file that is not
-- well-formed XML or has no <movie> in it.
readLibraryMovie :: Text -> Maybe LibraryMovie
readLibraryMovie doc = do
  root <- parse doc
  m <- findFirst "movie" root
  let ident kind = case [ T.strip (allText x) | x <- named "uniqueid" m, attribute "type" x == Just kind ] of
        v : _ -> Just v
        [] -> findFirst kind m >>= attribute "id"
      imdb = ident "imdb"
      texts name = map allText (named name m)
      collection = case findFirst "set" m >>= findFirst "name" of
        Just n | not (T.null (T.strip (allText n))) -> Just (T.strip (allText n))
        _ -> optText "set" m
      (rating, votes) = case findFirst "ratings" m of
        Nothing -> (fromMaybe 0 (float (textOr "0" "rating" m)), fromMaybe 0 (nat (textOr "0" "votes" m)))
        Just rs ->
          let found =
                [ (attribute "name" r, attribute "default" r, fromMaybe 0 (float (T.strip (allText v))), fromMaybe 0 (nat (T.strip (allText c))))
                | r <- named "rating" rs
                , Just v <- [ findFirst "value" r ]
                , Just c <- [ findFirst "votes" r ]
                ]
              pick = listToMaybe ([ x | x@(_, Just "true", _, _) <- found ] <> [ x | x@(Just "imdb", _, _, _) <- found ] <> found)
           in maybe (0, 0) (\(_, _, r, v) -> (r, v)) pick
      details = findFirst "fileinfo" m >>= findFirst "streamdetails"
      stream = case details >>= findFirst "video" of
        Just v -> Stream (textOr "" "codec" v) (fromMaybe 0 (float (textOr "0" "aspect" v))) (fromMaybe 0 (nat (textOr "0" "width" v))) (fromMaybe 0 (nat (textOr "0" "height" v)))
        Nothing -> Stream "" 0 0 0
      -- uniDork reads the streams of the whole document, and gives up
      -- on all of them when there is no <video> among them
      streams = case findFirst "streamdetails" m of
        Just sd | Just _ <- findFirst "video" sd -> Just sd
        _ -> Nothing
  Just
    LibraryMovie
      { lKodi = fromMaybe (fromMaybe "" imdb) (optText "id" m)
      , lImdb = imdb
      , lTmdb = ident "tmdb"
      , lTvdb = ident "tvdb"
      , lTitle = textOr "" "title" m
      , lOriginal = textOr "" "originaltitle" m
      , lSort = textOr "" "sorttitle" m
      , lCollection = collection
      , lRuntime = fromMaybe 0 . nat <$> optText "runtime" m
      , lYear = fromMaybe 0 . nat <$> optText "year" m
      , lRating = rating
      , lVotes = votes
      , lMpaa = textOr "" "mpaa" m
      , lPlot = textOr "" "plot" m
      , lTagline = textOr "" "tagline" m
      , lGenres = texts "genre"
      , lTags = texts "tag"
      , lCountries = texts "country"
      , lStudios = texts "studio"
      , lDirectors = texts "director"
      , lCredits = texts "credits"
      , lVideo = if streams == Nothing then Stream "" 0 0 0 else stream
      , lAudios = [ (textOr "" "codec" a, textOr "" "language" a, fromMaybe 0 (nat (textOr "0" "channels" a))) | Just sd <- [ streams ], a <- named "audio" sd ]
      , lSubtitles = [ textOr "" "language" x | Just sd <- [ streams ], x <- named "subtitle" sd ]
      , lActors = [ (textOr "" "name" a, textOr "" "role" a) | a <- named "actor" m ]
      }

-- | movie.nfo when there is one, else the first .nfo.
findFirstNfo :: [FilePath] -> Maybe FilePath
findFirstNfo files = case find ((== "movie.nfo") . T.toLower . T.pack) files of
  Just m -> Just m
  Nothing -> find (T.isSuffixOf ".nfo" . T.pack) files
