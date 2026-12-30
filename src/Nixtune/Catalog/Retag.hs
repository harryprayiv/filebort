-- | Writing a file out again with new tags and the same sound.
--
-- ffmpeg copies every stream of the file as it is, packet for packet,
-- into a new file of the same kind, with the tags it is given in place
-- of the ones of the same names. Nothing is decoded and nothing is
-- encoded. The file it is given is only read.
--
-- WHAT THE NEW FILE KEEPS: the sound, bit for bit (Shelve reads it
-- back and does not go on unless that is so), a cover picture in a
-- FLAC or an MP3, and every tag that was not given anew.
--
-- WHAT IT DOES NOT KEEP, because ffmpeg writes the container afresh:
-- a FLAC's seek table, padding and application blocks; an MP3's UFID,
-- PRIV and GEOB frames, and the name of the encoder in its first
-- frame (the count of samples to skip at the start and the end, which
-- is what gapless playing needs, is kept: that was checked with a LAME
-- file on 2026-12-25). An Ogg or Opus file with a cover picture is not
-- written at all: ffmpeg cannot put the picture back, it says so, and
-- the file is held for it.
module Nixtune.Catalog.Retag
  ( retag
  , retagArgs
  , formatOf
  , staleNames
  , namesIn
  ) where

import Data.ByteString.Char8 qualified as B
import Data.Char (isAlphaNum, toLower)
import Data.List (nub)
import Nixtune.Catalog.Child (capture)

-- | What ffmpeg calls the kind of file an extension is, for the kinds
-- whose tags are written (Identify.writable).
formatOf :: String -> Maybe String
formatOf ext = case map toLower ext of
  "flac" -> Just "flac"
  "mp3" -> Just "mp3"
  "ogg" -> Just "ogg"
  "oga" -> Just "ogg"
  "opus" -> Just "opus"
  _ -> Nothing

-- | What ffmpeg is run with. The output's kind is said outright, since
-- its name ends in ".tmp". A tag given with nothing after the "=" is
-- removed.
retagArgs :: String -> FilePath -> FilePath -> [(String, String)] -> [String]
retagArgs format from to tags =
  [ "-v", "error", "-nostdin", "-y", "-i", from, "-map", "0", "-c", "copy", "-map_metadata", "0" ]
    <> (if ogg then [ "-map_metadata:s:a:0", "0:s:a:0" ] else [])
    <> (if format == "mp3" then [ "-id3v2_version", "4" ] else [])
    <> concat [ [ if ogg then "-metadata:s:a:0" else "-metadata", name <> "=" <> clean value ] | (name, value) <- tags ]
    <> [ "-f", format, to ]
  where
    -- An Ogg file keeps its tags with its audio stream, not the file.
    ogg = format `elem` [ "ogg", "opus" ]
    clean = filter (`notElem` ("\0\r\n" :: String))

-- | How long one file may take, in seconds. It is a copy of the file.
patience :: Int
patience = 600

-- | The names a file's tags have that say the same thing as a tag
-- about to be written, under another spelling: "ALBUM ARTIST" beside
-- album_artist, "Track Number" beside track. ffmpeg puts a new value
-- in place of the tag of exactly that name and leaves the others, and
-- the catalog reads a tag by its name with case and punctuation taken
-- out (Probe.normal), first one found. So a file that came with
-- "ALBUM ARTIST" kept its old album artist there, the catalog read
-- that one back, and the file was refused as not holding what was
-- written (blade, 2026-12-29, 31 files of one album). These are the
-- names to remove.
--
-- A name that differs from a written one only in case is the same
-- tag to ffmpeg, which puts the new value in its place, and is not
-- among them.
staleNames :: [String] -> [(String, String)] -> [String]
staleNames have tags = nub [ h | h <- have, any (stale h . fst) tags ]
  where
    stale h w = bare h == bare w && not (null (bare h)) && key h /= key w
    bare = map toLower . filter isAlphaNum
    key = map toLower

-- | The names of the tags in what `ffprobe -of default=nw=1` prints
-- for format_tags and stream_tags: lines of "TAG:name=value".
namesIn :: B.ByteString -> [String]
namesIn out = nub [ B.unpack (B.takeWhile (/= '=') rest) | l <- B.lines out, Just rest <- [ B.stripPrefix "TAG:" l ], B.elem '=' rest ]

-- | Write `from` to `to` with these tags, and without the tags of
-- `from` that say the same things under other spellings. The
-- extension is `from`'s. If the names in `from` cannot be read, the
-- tags are written all the same: Shelve reads the new file back and
-- refuses it if it does not say what was written.
retag :: FilePath -> FilePath -> FilePath -> FilePath -> [(String, String)] -> IO (Either String ())
retag ffprobe ffmpeg from to tags = case formatOf (reverse (takeWhile (/= '.') (reverse from))) of
  Nothing -> pure (Left "tags are not written to this kind of file")
  Just format -> do
    listed <- capture 60 ffprobe [ "-v", "error", "-threads", "1", "-show_entries", "format_tags:stream_tags", "-of", "default=nw=1", "-i", from ] ""
    let gone = [ (name, "") | name <- staleNames (either (const []) namesIn listed) tags ]
    out <- capture patience ffmpeg (retagArgs format from to (gone <> tags)) ""
    pure (either (Left . B.unpack . B.take 300 . B.pack) (const (Right ())) out)
