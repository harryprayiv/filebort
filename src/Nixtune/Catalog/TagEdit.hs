-- | Changing the tags of a file that is already in the library, by a
-- person's hand.
--
-- WHY NOT Retag. Retag has ffmpeg write the whole file out again,
-- which is right for new music: it is being copied into the library
-- anyway and gets every tag anew. It drops what ffmpeg does not carry:
-- an MP3's UFID frame, which is where Picard keeps the MusicBrainz
-- recording id, its PRIV and GEOB frames, a FLAC's seek table and
-- padding. A library file edited that way to fix its genre would lose
-- the id the catalog knows its recording by. An edit must change the
-- tags it was asked to change and nothing else.
--
-- So an edit is made by kid3-cli, which changes tags through TagLib
-- and leaves the rest of the file as it was. Seen on 2026-12-31 with
-- kid3 3.9.5: FLAC, MP3, M4A, Ogg Vorbis and Opus files took new
-- values and kept their sound and their other tags, and an MP3 kept
-- its UFID frame. A WAV did not read back with what was written, and
-- is not among `writable`.
--
-- AN EDIT NEVER TRUSTS THE PROGRAM THAT MADE IT. kid3-cli ends with
-- success whether or not it wrote anything, and for a file that is not
-- there. So:
--
--   1. The file is copied to a name beside it that starts with a dot,
--      which the catalog's walk and MPD both leave out.
--   2. kid3-cli changes the copy.
--   3. The copy is probed as any file is (Probe). It must have the
--      audio id the catalog has for the file, and every field asked
--      for must read back as asked (`agrees`).
--   4. Only then is the copy renamed over the file, which on one
--      file system either happens or does not.
--
-- If any step fails the copy is removed, the file is as it was, and
-- the reason is said. The cost is one copy of the file for each edit;
-- what it buys is that a failed or half-made edit cannot be what is
-- left in the library.
--
-- A VALUE REACHES kid3-cli AS JSON, in its own request form, with
-- every character outside ASCII written as an escape. kid3-cli's
-- other form splits a line into words by quotes, and a title can hold
-- any quote there is. The arguments are plain ASCII, so the locale the
-- service runs in does not matter either.
--
-- A TAG UNDER ANOTHER SPELLING. A file can say its album artist under
-- "ALBUM ARTIST" where kid3 writes ALBUMARTIST, and the catalog reads
-- the first it finds of a name without its case and punctuation
-- (Probe.normal). Left alone, the old value would be read back and the
-- edit refused (Retag.staleNames tells of the 31 files that taught
-- this). Such names are removed first, in a run of their own, by the
-- exact name the file has. One that kid3 takes for its own name of a
-- frame ("TRACK NUMBER") cannot be removed that way; the read-back
-- then decides, as for everything else.
module Nixtune.Catalog.TagEdit
  ( Field (..)
  , fields
  , fieldWord
  , readField
  , kid3Name
  , spare
  , readAs
  , writable
  , clean
  , said
  , agrees
  , request
  , staleIn
  , hiddenBeside
  , edit
  ) where

import Control.Exception (IOException, try)
import Control.Monad (void)
import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as B
import Data.Char (isControl, ord, toLower)
import Data.List (nub)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8', encodeUtf8)
import Nixtune.Catalog.Child (capture)
import Nixtune.Catalog.Probe (Facts (..), Tools (..), leadingNumber, normal, probe)
import Nixtune.Catalog.Retag (namesIn)
import Numeric (showHex)
import System.Directory (copyFile, removeFile, renameFile)

-- | What of a file's tags a person can change.
data Field = Title | Artist | AlbumArtist | Album | Date | OriginalDate | Genre | Disc | Track | Composer
  deriving stock (Eq, Ord, Show, Enum, Bounded)

fields :: [Field]
fields = [ minBound .. maxBound ]

-- | A field as a request names it. For the ones the catalog has a
-- column for it is the column's name.
fieldWord :: Field -> ByteString
fieldWord = \case
  Title -> "title"
  Artist -> "artist"
  AlbumArtist -> "album_artist"
  Album -> "album"
  Date -> "date"
  OriginalDate -> "original_date"
  Genre -> "genre"
  Disc -> "disc"
  Track -> "track"
  Composer -> "composer"

readField :: ByteString -> Maybe Field
readField w = lookup w [ (fieldWord f, f) | f <- fields ]

-- | kid3's name for the frame, the same for every kind of file.
kid3Name :: Field -> String
kid3Name = \case
  Title -> "title"
  Artist -> "artist"
  AlbumArtist -> "albumartist"
  Album -> "album"
  Date -> "date"
  OriginalDate -> "originaldate"
  Genre -> "genre"
  Disc -> "discnumber"
  Track -> "tracknumber"
  Composer -> "composer"

-- | The names the probe reads the field from, without case and
-- punctuation, in the probe's own order (Probe.factsFrom).
readAs :: Field -> [ByteString]
readAs = \case
  Title -> [ "title" ]
  Artist -> [ "artist" ]
  AlbumArtist -> [ "albumartist" ]
  Album -> [ "album" ]
  Date -> [ "date", "year" ]
  OriginalDate -> [ "originaldate", "tdor", "originalyear" ]
  Genre -> [ "genre" ]
  Disc -> [ "disc", "discnumber" ]
  Track -> [ "track", "tracknumber" ]
  Composer -> [ "composer" ]

-- | The kinds of file an edit is made to, by extension. Each was
-- written and read back on 2026-12-31. A kind that is not here is
-- refused before anything is copied.
writable :: FilePath -> Bool
writable path = case break (== '.') (takeWhile (/= '/') (reverse path)) of
  -- The ending, the dot, and at least one character of a name.
  (dne, _ : _ : _) -> map toLower (reverse dne) `elem` [ "flac", "mp3", "m4a", "ogg", "oga", "opus", "ape", "wv" ]
  _ -> False

-- | A value as it is written: one line, with no character a tag
-- cannot hold, and nothing but text at either end. Nothing when it is
-- not UTF-8 or is longer than a tag should be.
clean :: ByteString -> Maybe ByteString
clean v = case decodeUtf8' v of
  Left _ -> Nothing
  Right t
    | T.length t > 2000 -> Nothing
    -- Characters are judged as characters: a byte of a letter outside
    -- ASCII would pass for a control character on its own.
    | otherwise -> Just (encodeUtf8 (T.strip (T.map (\c -> if isControl c then ' ' else c) t)))

-- | What a probed file says for a field.
said :: Field -> Facts -> Maybe ByteString
said f x = case f of
  Title -> title x
  Artist -> artist x
  AlbumArtist -> albumArtist x
  Album -> album x
  Date -> date x
  OriginalDate -> originalDate x
  Genre -> genre x
  Disc -> B.pack . show <$> disc x
  Track -> B.pack . show <$> track x
  Composer -> lookup "composer" (tags x)

-- | Whether what a file says is what was asked. An empty value asks
-- for the tag to be gone. A disc or a track is its number: "3/12"
-- asked and 3 read is the same.
agrees :: Field -> ByteString -> Maybe ByteString -> Bool
agrees f asked got
  | B.null asked = maybe True B.null got
  | f `elem` [ Disc, Track ] = case (leadingNumber asked, got >>= leadingNumber) of
      (Just a, Just b) -> a == b
      _ -> False
  | otherwise = got == Just asked

-- | One request to kid3-cli, in its JSON form: set a frame, by name,
-- to a value. An empty value removes the frame. Plain ASCII whatever
-- the value holds.
request :: String -> ByteString -> String
request name value = "{\"method\":\"set\",\"params\":[" <> quoted (T.pack name) <> "," <> quoted (either (const "") id (decodeUtf8' value)) <> "]}"
  where
    quoted t = "\"" <> concatMap escape (T.unpack t) <> "\""
    escape c
      | c == '"' = "\\\""
      | c == '\\' = "\\\\"
      | ord c >= 0x20 && ord c < 0x7f = [ c ]
      | ord c < 0x10000 = unit (ord c)
      -- Outside the first plane a character is two units.
      | otherwise = let n = ord c - 0x10000 in unit (0xd800 + n `div` 0x400) <> unit (0xdc00 + n `mod` 0x400)
    unit n = let h = showHex n "" in "\\u" <> replicate (4 - length h) '0' <> h

-- | The names among a file's own that say what a field says under a
-- spelling the probe would read in place of the one kid3 writes.
-- `have` is the names as ffprobe prints them, where the frame kid3
-- writes shows as one of `written`.
staleIn :: [String] -> [Field] -> [String]
staleIn have asked = nub [ h | h <- have, f <- asked, normal (B.pack h) `elem` readAs f, map toLower h `notElem` written ]
  where
    -- What ffprobe calls the frames kid3 writes, in every kind of
    -- file (seen 2026-12-31): its own short names for some, the
    -- frame's for an MP3's original date.
    written = [ "title", "artist", "album_artist", "album", "date", "originaldate", "tdor", "genre", "disc", "track", "composer" ]

-- | How many values a field has beyond its first, from what ffprobe
-- lists of the file ("TAG:NAME=value" lines).
--
-- A FLAC, Ogg or Opus file can hold one name several times: Picard
-- writes two genres as two GENRE comments. ffprobe shows them as one
-- value with semicolons between, "Experimental Hip-Hop;Experimental
-- Hip Hop". kid3's `set genre` changes the first and leaves the rest,
-- so the file read back as "New;Experimental Hip Hop" and the edit
-- was refused (seen on 23 files of one album, 2027-01-01). kid3 names
-- the second value "genre[1]", and setting that to nothing removes
-- it; asked of a file with no second value it does nothing.
--
-- A semicolon inside one value counts too, which asks for a removal
-- that finds nothing to remove. At most twenty.
spare :: ByteString -> Field -> Int
spare listed f = min 20 (maximum (0 : [ B.count ';' value | row <- B.lines listed, Just rest <- [ B.stripPrefix "TAG:" row ], let (name, eq) = B.break (== '=') rest, normal name `elem` readAs f, let value = B.drop 1 eq ]))

-- | The name an edit's copy has: beside the file, hidden, and ending
-- as the file does, since kid3 goes by the ending.
hiddenBeside :: FilePath -> FilePath
hiddenBeside path = dir <> ".filebort-edit-" <> name
  where
    (eman, rid) = break (== '/') (reverse path)
    name = reverse eman
    dir = reverse rid

-- | How long kid3-cli may take with one file, in seconds.
patience :: Int
patience = 300

-- | Change these fields of one file, whose audio id the catalog has
-- as `audio`. On success the file holds the new tags and the same
-- sound, and what it now says is given back as probed. On failure the
-- file is as it was.
edit :: FilePath -> Tools -> FilePath -> ByteString -> [(Field, ByteString)] -> IO (Either String Facts)
edit kid3 tools path audio asked
  | null asked = pure (Left "nothing was asked for")
  | not (writable path) = pure (Left "tags are not written to this kind of file")
  | otherwise = do
      let tmp = hiddenBeside path
      copied <- try (copyFile path tmp)
      case copied of
        Left (e :: IOException) -> pure (Left ("the file could not be copied to work on: " <> show e))
        Right () -> do
          result <- written tmp
          case result of
            Left why -> discard tmp >> pure (Left why)
            Right facts -> do
              moved <- try (renameFile tmp path)
              case moved of
                Left (e :: IOException) -> discard tmp >> pure (Left ("the new file could not be put in place: " <> show e))
                Right () -> pure (Right facts)
  where
    decoded file = capture 900 (ffmpeg tools) [ "-nostdin", "-v", "error", "-i", file, "-map", "0:a:0", "-f", "hash", "-hash", "sha256", "-" ] ""
    sameSound tmp = do
      was <- decoded path
      now <- decoded tmp
      pure $ case (was, now) of
        (Right a, Right b) -> not (B.null a) && a == b
        _ -> False
    discard tmp = void (try (removeFile tmp) :: IO (Either IOException ()))
    run tmp requests = capture patience kid3 (concatMap (\r -> [ "-c", r ]) (requests <> [ "{\"method\":\"save\"}" ]) <> [ tmp ]) ""
    written tmp = do
      listed <- capture 60 (ffprobe tools) [ "-v", "error", "-threads", "1", "-show_entries", "format_tags:stream_tags", "-of", "default=nw=1", "-i", tmp ] ""
      let stale = staleIn (either (const []) namesIn listed) (map fst asked)
          -- A field with more than one value (see `spare`): every
          -- value after the first is taken out, so the one that is
          -- set is the only one left.
          others = [ request (kid3Name f <> "[1]") "" | (f, _) <- asked, _ <- [ 1 .. spare (either (const "") id listed) f ] ]
      -- In a run of their own: asked for together with the new values,
      -- kid3 kept the old name and dropped the new value.
      removed <- if null stale && null others then pure (Right "") else run tmp ([ request name "" | name <- stale ] <> others)
      set <- run tmp [ request (kid3Name f) v | (f, v) <- asked ]
      case (removed, set) of
        (Left e, _) -> pure (Left ("kid3-cli: " <> e))
        (_, Left e) -> pure (Left ("kid3-cli: " <> e))
        _ -> do
          probed <- probe tools tmp
          -- A Monkey's Audio file's audio id changes with its tags:
          -- ffmpeg's reader counts the tag at the end of the file into
          -- the last packet. So where the id differs, the two files
          -- are decoded and the sound itself is compared.
          --
          -- That comparison is of the copy with the file. It says the
          -- edit changed no sound; it does not say the file is the one
          -- the catalog read. So the file itself is probed first, and
          -- has to have the id the catalog holds for it.
          same <- case probed of
            Right facts | audioId facts /= audio -> do
              original <- probe tools path
              if fmap audioId original == Right audio then sameSound tmp else pure False
            _ -> pure True
          pure $ case probed of
            Left e -> Left ("the edited file could not be read back: " <> e)
            Right facts
              | not same -> Left "the edited file does not hold the same sound, so the file was left as it was"
              | otherwise -> case [ f | (f, v) <- asked, not (agrees f v (said f facts)) ] of
                  [] -> Right facts
                  (f : _) -> Left ("the file did not read back with the new " <> B.unpack (fieldWord f) <> (maybe "" (\g -> ": it says " <> show (B.unpack g)) (said f facts)) <> ", so it was left as it was")
