-- | Kodi's NFO files: the hints read out of them, and the ones written
-- beside every renamed video.
--
-- Ported from uniDork's Nfo namespace (parseMovieId, parseTitle,
-- parseScoring, uniqueIdOfType, descendantAttr, generate, sortTitle,
-- aspectRatio and the line builders), Rename.minimalNfoM and
-- escapeXml, and Tv.Nfo (parseShowId, generateShowNfo, minimalShowNfo,
-- episodeBlock) with Tv.Rename.episodeNfoFor. What is written is
-- uniDork's line for line, in its order, so a library holding both
-- reads the same to Kodi.
module Filebort.Nfo
  ( MovieNfo (..)
  , readMovie
  , readShowTmdb
  , escapeXml
  , sortTitle
  , aspectRatio
  , movieNfo
  , minimalMovieNfo
  , showNfo
  , minimalShowNfo
  , episodeNfo
  ) where

import Data.Char (isDigit)
import Data.Maybe (fromMaybe, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Filebort.Release (releaseYear)
import Filebort.Tmdb (Details (..), EpisodeDetails (..), ShowDetails (..))
import Filebort.VideoFacts
import Filebort.Xml

-- | What a movie NFO says that a hint is made of.
data MovieNfo = MovieNfo
  { nTitle :: !(Maybe Text)
  , nYear :: !(Maybe Int)
  , nTmdb :: !(Maybe Int)
  , nImdb :: !(Maybe Text)
  }
  deriving stock (Eq, Show)

natOf :: Text -> Maybe Int
natOf t = let s = T.strip t in if not (T.null s) && T.all isDigit s && T.length s < 18 then Just (read (T.unpack s)) else Nothing

optText :: Text -> Node -> Maybe Text
optText name n = case allText <$> findFirst name n of
  Just t | not (T.null t) -> Just t
  _ -> Nothing

uniqueId :: Text -> Node -> Maybe Text
uniqueId kind n = listToMaybe [ T.strip (allText u) | u <- named "uniqueid" n, attribute "type" u == Just kind ]

-- | A movie NFO read. Nothing for a file that is not well-formed XML
-- or has no <movie> in it. An id is <uniqueid type="tmdb">, else the
-- id attribute of a <tmdb> element; a year that is not a number is 0,
-- as in uniDork.
readMovie :: Text -> Maybe MovieNfo
readMovie doc = do
  root <- parse doc
  m <- findFirst "movie" root
  let ident kind = maybe (findFirst kind m >>= attribute "id") Just (uniqueId kind m)
  Just (MovieNfo (optText "title" m) (fromMaybe 0 . natOf <$> optText "year" m) (ident "tmdb" >>= natOf) (ident "imdb"))

-- | The TMDB id of a tvshow.nfo.
readShowTmdb :: Text -> Maybe Int
readShowTmdb doc = parse doc >>= uniqueId "tmdb" >>= natOf

escapeXml :: Text -> Text
escapeXml = T.replace ">" "&gt;" . T.replace "<" "&lt;" . T.replace "&" "&amp;"

-- | A title as it is sorted: its leading article dropped, the date
-- after it.
sortTitle :: Text -> Text -> Text
sortTitle title date = if T.null date then stripped else stripped <> " :: " <> date
  where
    lower = T.toLower title
    stripped
      | "the " `T.isPrefixOf` lower = T.drop 4 title
      | "an " `T.isPrefixOf` lower = T.drop 3 title
      | "a " `T.isPrefixOf` lower = T.drop 2 title
      | otherwise = title

shown :: (Show a) => a -> Text
shown = T.pack . show

-- | Width over height to three places.
aspectRatio :: Int -> Int -> Text
aspectRatio _ 0 = "0.000"
aspectRatio w h = shown (rounded `div` 1000) <> "." <> T.justifyRight 3 '0' (shown (rounded `mod` 1000))
  where
    rounded = (w * 1000 + h `div` 2) `div` h

tag :: Text -> Text -> Text
tag name value = "  <" <> name <> ">" <> escapeXml value <> "</" <> name <> ">"

optLine :: Text -> Text -> [Text]
optLine name value = [ tag name value | not (T.null value) ]

audioBlock :: Audio -> [Text]
audioBlock a =
  [ "      <audio>"
  , "        <codec>" <> escapeXml (aCodec a) <> "</codec>"
  , "        <language>" <> escapeXml (aLanguage a) <> "</language>"
  , "        <channels>" <> shown (aChannels a) <> "</channels>"
  , "      </audio>"
  ]

subtitleBlock :: (Text, Text) -> [Text]
subtitleBlock (_, language) = [ "      <subtitle>", "        <language>" <> escapeXml language <> "</language>", "      </subtitle>" ]

videoBlock :: Probed -> [Text] -> [Text]
videoBlock p extra =
  [ "      <video>"
  , "        <codec>" <> escapeXml (vCodec v) <> "</codec>"
  , "        <aspect>" <> aspectRatio (vWidth v) (vHeight v) <> "</aspect>"
  , "        <width>" <> shown (vWidth v) <> "</width>"
  , "        <height>" <> shown (vHeight v) <> "</height>"
  ]
    <> extra
    <> [ "      </video>" ]
  where
    v = pVideo p

fileinfo :: Probed -> [Text] -> [Text]
fileinfo p extra = [ "  <fileinfo>", "    <streamdetails>" ] <> videoBlock p extra <> concatMap audioBlock (pAudios p) <> concatMap subtitleBlock (pSubtitles p) <> [ "    </streamdetails>", "  </fileinfo>" ]

header :: Text
header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\" ?>"

-- | A number as uniDork printed a float: "7.5", "8.0".
float :: Double -> Text
float = shown

-- | The whole movie.nfo.
movieNfo :: Details -> Probed -> Text
movieNfo d p =
  T.intercalate "\n" $
    [ header
    , "<movie>"
    , tag "title" (dTitle d)
    , tag "originaltitle" (dOriginalTitle d)
    , tag "sorttitle" (sortTitle (dTitle d) (dReleaseDate d))
    , maybe "  <set />" (tag "set") (dCollection d)
    , "  <year>" <> maybe "" shown (releaseYear (dReleaseDate d)) <> "</year>"
    , "  <rating>" <> float (dVoteAverage d) <> "</rating>"
    , "  <votes>" <> shown (dVoteCount d) <> "</votes>"
    , tag "mpaa" (dMpaa d)
    , tag "id" imdb
    ]
      <> optLine "premiered" (dReleaseDate d)
      <> [ "  <uniqueid type=\"tmdb\" default=\"true\">" <> tmdb <> "</uniqueid>" ]
      <> [ "  <uniqueid type=\"imdb\">" <> escapeXml imdb <> "</uniqueid>" | not (T.null imdb) ]
      <> [ "  <uniqueid type=\"crc32\">" <> escapeXml (pCrc p) <> "</uniqueid>" | not (T.null (pCrc p)) ]
      <> [ tag "plot" (dOverview d), tag "tagline" (dTagline d), "  <runtime>" <> shown (dRuntime d) <> "</runtime>" ]
      <> map (tag "genre") (dGenres d)
      <> map (tag "tag") (dTags d)
      <> map (tag "country") (dCountries d)
      <> map (tag "studio") (dStudios d)
      <> concat [ [ "  <actor>", "    <name>" <> escapeXml name <> "</name>", "    <role>" <> escapeXml role <> "</role>", "  </actor>" ] | (name, role) <- dCast d ]
      <> map (tag "director") (dDirectors d)
      <> map (tag "credits") (dWriters d)
      <> fileinfo p []
      <> [ "  <imdb id='" <> imdb <> "'>http://www.imdb.com/title/" <> imdb <> "</imdb>" | not (T.null imdb) ]
      <> [ "  <tmdb id='" <> tmdb <> "'>http://www.themoviedb.org/movie/" <> tmdb <> "</tmdb>", "</movie>", "" ]
  where
    imdb = fromMaybe "" (dImdb d)
    tmdb = shown (dTmdb d)

-- | What is written when the kept TMDB details cannot be read.
minimalMovieNfo :: Int -> Text -> Maybe Int -> Text -> Text
minimalMovieNfo tmdb title year crc =
  T.intercalate
    "\n"
    [ header
    , "<movie>"
    , tag "title" title
    , "  <year>" <> maybe "" shown year <> "</year>"
    , "  <uniqueid type=\"tmdb\" default=\"true\">" <> shown tmdb <> "</uniqueid>"
    , "  <uniqueid type=\"crc32\">" <> escapeXml crc <> "</uniqueid>"
    , "  <id>" <> shown tmdb <> "</id>"
    , "</movie>"
    , ""
    ]

ratings :: Double -> Int -> [Text]
ratings average votes =
  [ line
  | votes > 0
  , line <-
      [ "  <ratings>"
      , "    <rating name=\"themoviedb\" max=\"10\" default=\"true\">"
      , "      <value>" <> float average <> "</value>"
      , "      <votes>" <> shown votes <> "</votes>"
      , "    </rating>"
      , "  </ratings>"
      ]
  ]

-- | The whole tvshow.nfo.
showNfo :: ShowDetails -> Text
showNfo d =
  T.intercalate "\n" $
    [ header
    , "<tvshow>"
    , tag "title" (shName d)
    , tag "originaltitle" (shOriginalName d)
    , tag "sorttitle" (sortTitle (shName d) (shFirstAirDate d))
    , tag "plot" (shOverview d)
    ]
      <> ratings (shVoteAverage d) (shVoteCount d)
      <> optLine "mpaa" (shRating d)
      <> [ "  <episodeguide>{" <> T.intercalate ", " guide <> "}</episodeguide>" ]
      <> optLine "premiered" (shFirstAirDate d)
      <> optLine "status" (shStatus d)
      <> [ "  <season>" <> shown (shSeasons d) <> "</season>" | shSeasons d > 0 ]
      <> map (tag "genre") (shGenres d)
      <> map (tag "studio") (shNetworks d)
      <> concat [ [ "  <actor>", "    <name>" <> escapeXml name <> "</name>", "    <role>" <> escapeXml role <> "</role>", "    <order>" <> shown order <> "</order>", "  </actor>" ] | (name, role, order) <- take 30 (shCast d) ]
      <> [ "  <uniqueid type=\"tmdb\" default=\"true\">" <> shown (shTmdb d) <> "</uniqueid>" ]
      <> [ "  <uniqueid type=\"imdb\">" <> escapeXml i <> "</uniqueid>" | Just i <- [ shImdb d ] ]
      <> [ "  <uniqueid type=\"tvdb\">" <> shown t <> "</uniqueid>" | Just t <- [ shTvdb d ] ]
      <> optLine "originallanguage" (shOriginalLanguage d)
      <> [ "</tvshow>", "" ]
  where
    guide = [ "\"tmdb\": \"" <> shown (shTmdb d) <> "\"" ] <> [ "\"imdb\": \"" <> i <> "\"" | Just i <- [ shImdb d ] ] <> [ "\"tvdb\": \"" <> shown t <> "\"" | Just t <- [ shTvdb d ] ]

minimalShowNfo :: Int -> Text -> Text
minimalShowNfo ident name =
  T.intercalate
    "\n"
    [ header
    , "<tvshow>"
    , tag "title" name
    , "  <episodeguide>{\"tmdb\": \"" <> shown ident <> "\"}</episodeguide>"
    , "  <uniqueid type=\"tmdb\" default=\"true\">" <> shown ident <> "</uniqueid>"
    , "</tvshow>"
    , ""
    ]

-- | The NFO beside an episode file: one <episodedetails> for each
-- episode the file holds, the stream details in the first. The season
-- is what TMDB says of it, when that is to hand; an episode's title is
-- TMDB's, and the one given when TMDB has none.
episodeNfo :: Text -> Int -> [(Int, Text)] -> [EpisodeDetails] -> Text -> Probed -> Text
episodeNfo showName season eps known crc p = T.intercalate "\n" ([ header ] <> concat [ block (i == (0 :: Int)) e | (i, e) <- zip [ 0 .. ] eps ] <> [ "" ])
  where
    block first (number, fallback) =
      let details = listToMaybe [ d | d <- known, eNumber d == number ]
          title = case details of
            Just d | not (T.null (eTitle d)) -> eTitle d
            _ -> fallback
          from f = maybe [] f details
       in [ "<episodedetails>", tag "title" title, tag "showtitle" showName, "  <season>" <> shown season <> "</season>", "  <episode>" <> shown number <> "</episode>" ]
            <> from (optLine "plot" . eOverview)
            <> from (optLine "aired" . eAirDate)
            <> from (\d -> [ "  <runtime>" <> shown r <> "</runtime>" | Just r <- [ eRuntime d ] ])
            <> from (\d -> ratings (eVoteAverage d) (eVoteCount d))
            <> [ "  <uniqueid type=\"crc32\">" <> escapeXml crc <> "</uniqueid>" ]
            <> from (\d -> [ "  <uniqueid type=\"tmdb\">" <> shown (eId d) <> "</uniqueid>" | eId d > 0 ])
            <> (if first then fileinfo p [ "        <durationinseconds>" <> shown (durationSeconds (pDuration p)) <> "</durationinseconds>" ] else [])
            <> [ "</episodedetails>" ]
