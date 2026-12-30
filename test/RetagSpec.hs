module RetagSpec (spec) where

import Control.Monad (void)
import Nixtune.Catalog.Child (capture)
import Nixtune.Catalog.Probe (Facts (..), Tools (..), probe)
import Nixtune.Catalog.Retag
import System.Directory (findExecutable, getTemporaryDirectory, removePathForcibly)
import Test.Hspec

spec :: Spec
spec = describe "writing a file out again with new tags" $ do
  it "copies every stream as it is and says what kind of file to write, the name ending in .tmp" $
    retagArgs "flac" "/q/a.flac" "/r/b.flac.tmp" [ ("title", "So What"), ("MUSICBRAINZ_ALBUMID", "") ]
      `shouldBe` [ "-v", "error", "-nostdin", "-y", "-i", "/q/a.flac", "-map", "0", "-c", "copy", "-map_metadata", "0", "-metadata", "title=So What", "-metadata", "MUSICBRAINZ_ALBUMID=", "-f", "flac", "/r/b.flac.tmp" ]
  it "writes an Ogg file's tags on its audio stream, where it keeps them" $
    retagArgs "opus" "a.opus" "b.tmp" [ ("title", "x") ]
      `shouldBe` [ "-v", "error", "-nostdin", "-y", "-i", "a.opus", "-map", "0", "-c", "copy", "-map_metadata", "0", "-map_metadata:s:a:0", "0:s:a:0", "-metadata:s:a:0", "title=x", "-f", "opus", "b.tmp" ]
  it "writes ID3 2.4 into an MP3, and no line break into any tag" $
    retagArgs "mp3" "a.mp3" "b.tmp" [ ("title", "one\ntwo") ]
      `shouldBe` [ "-v", "error", "-nostdin", "-y", "-i", "a.mp3", "-map", "0", "-c", "copy", "-map_metadata", "0", "-id3v2_version", "4", "-metadata", "title=onetwo", "-f", "mp3", "b.tmp" ]
  it "knows the kinds of file it writes by their extension" $
    map formatOf [ "FLAC", "mp3", "oga", "opus", "m4a" ] `shouldBe` [ Just "flac", Just "mp3", Just "ogg", Just "opus", Nothing ]
  it "writes nothing for a kind of file it does not know" $
    retag "/nowhere/ffprobe" "/nowhere/ffmpeg" "a.m4a" "b.tmp" [] `shouldReturn` Left "tags are not written to this kind of file"
  it "reads the names of a file's tags out of ffprobe's lines" $
    namesIn "TAG:TITLE=Aria\nTAG:ALBUM ARTIST=Zhu Xiao-Mei\nTAG:album_artist=Zhu Xiao-Mei\nTAG:comment=a=b\nnot a tag\nTAG:TITLE=again\n"
      `shouldBe` [ "TITLE", "ALBUM ARTIST", "album_artist", "comment" ]
  it "finds the tags that say what a written tag says under another spelling" $ do
    -- blade, 2026-12-29: the names of the file that was refused
    staleNames [ "TITLE", "ALBUM", "ALBUM ARTIST", "album_artist", "ARTIST", "GENRE", "TOTALTRACKS", "DATE", "track" ] [ ("title", "x"), ("artist", "x"), ("album", "x"), ("album_artist", "x"), ("date", "x"), ("track", "1"), ("TRACKTOTAL", "32"), ("TOTALTRACKS", "32") ]
      `shouldBe` [ "ALBUM ARTIST" ]
    staleNames [ "Album_Artist", "ALBUMARTIST", "Track Number", "Disc-Total", "MusicBrainz Track Id" ] [ ("album_artist", "x"), ("track", "1"), ("DISCTOTAL", "1"), ("MUSICBRAINZ_TRACKID", "x") ]
      `shouldBe` [ "ALBUMARTIST", "Disc-Total", "MusicBrainz Track Id" ]
    staleNames [ "ALBUM ARTIST" ] [ ("title", "x") ] `shouldBe` []
  it "leaves no old album artist under another spelling for the catalog to read back (needs ffmpeg and ffprobe)" $ do
    found <- (,) <$> findExecutable "ffmpeg" <*> findExecutable "ffprobe"
    case found of
      (Just ffmpeg, Just ffprobe) -> do
        tmp <- getTemporaryDirectory
        let from = tmp <> "/filebort-retag-from.flac"
            to = tmp <> "/filebort-retag-to.flac.tmp"
            done = removePathForcibly from >> removePathForcibly to
        -- the tags blade's file came with
        void (capture 60 ffmpeg [ "-v", "error", "-nostdin", "-y", "-f", "lavfi", "-i", "sine=d=1", "-metadata", "TITLE=Aria", "-metadata", "ALBUM ARTIST=Zhu Xiao-Mei", "-metadata", "album_artist=Zhu Xiao-Mei", "-metadata", "ARTIST=Zhu Xiao-Mei", "-metadata", "DATE=2007", "-metadata", "track=01", from ] "")
        wrote <- retag ffprobe ffmpeg from to [ ("title", "Variations Goldberg, BWV 988: Aria"), ("artist", "J. S. Bach; Zhu Xiao-Mei"), ("album_artist", "J. S. Bach; Zhu Xiao-Mei"), ("track", "1") ]
        back <- probe (Tools ffprobe ffmpeg) to
        names <- either (const []) namesIn <$> capture 60 ffprobe [ "-v", "error", "-show_entries", "format_tags", "-of", "default=nw=1", "-i", to ] ""
        done
        wrote `shouldBe` Right ()
        (albumArtist <$> back) `shouldBe` Right (Just "J. S. Bach; Zhu Xiao-Mei")
        names `shouldNotContain` [ "ALBUM ARTIST" ]
      _ -> pendingWith "ffmpeg and ffprobe are not on the PATH here"
