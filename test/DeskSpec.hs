module DeskSpec (spec) where

import Data.ByteString.Char8 qualified as B
import Data.Either (isLeft)
import Filebort.Stages (requeued)
import Filebort.Upkeep (inTrash)
import Filebort.VideoDesk (heldPath, posterNames, nameShown, searchRows, sidecars, sortOf, stillArgs, trashOf)
import Nixtune.Catalog.Api (bodyLines)
import Nixtune.Catalog.Desk (EditAsk (..), latest, maxEditAll, quarantineOf, readEditAsk, readEditSets)
import Nixtune.Catalog.Marks (Ask (..), Kind (..), maxSubjects, readAsk, reasons)
import Nixtune.Catalog.Marks qualified as Marks
import Nixtune.Catalog.TagEdit
import Test.Hspec

-- | A body as a page sends it: fields between tabs, a line each.
body :: [[B.ByteString]] -> B.ByteString
body = B.unlines . map (B.intercalate "\t")

asked :: [[B.ByteString]] -> Either String Ask
asked = readAsk . bodyLines . body

edits :: [[B.ByteString]] -> Either String EditAsk
edits = readEditAsk . bodyLines . body

-- | What a request read as, or the test fails saying why it did not.
having :: Either String a -> (a -> Expectation) -> Expectation
having r check = either expectationFailure check r

spec :: Spec
spec = do
  describe "the title and year a movie file is shown as" $ do
    let name = Just "Wallace & Gromit\234\158\137 The Wrong Trousers (1993) (1080p BluRay x265 Ghost).mkv"
    it "is read from its name when no NFO gave both" $ do
      nameShown 1 2 3 [ Just "7", name, Nothing, Nothing, Just "x" ] `shouldBe` [ Just "7", name, Just "Wallace & Gromit: The Wrong Trousers", Just "1993", Just "x" ]
      nameShown 1 2 3 [ Just "7", name, Just "half an NFO", Nothing ] `shouldBe` [ Just "7", name, Just "Wallace & Gromit: The Wrong Trousers", Just "1993" ]
      nameShown 1 2 3 [ Just "7", Just "Some.Movie.1080p.mkv", Nothing, Nothing ] `shouldBe` [ Just "7", Just "Some.Movie.1080p.mkv", Just "Some Movie", Nothing ]
    it "is the NFO's when it gave both" $
      nameShown 1 2 3 [ Just "7", name, Just "Heat", Just "1995" ] `shouldBe` [ Just "7", name, Just "Heat", Just "1995" ]
  describe "an edit of a whole list" $ do
    it "reads its fields as any edit's, with no file named" $ do
      readEditSets (bodyLines (body [ [ "set", "genre", "Rap" ], [ "all", "1" ], [ "genre", "rap" ] ])) `shouldBe` Right [ (Genre, "Rap") ]
      readEditSets (bodyLines (body [ [ "all", "1" ], [ "genre", "rap" ] ])) `shouldSatisfy` isLeft
      readEditSets (bodyLines (body [ [ "set", "track", "x" ] ])) `shouldSatisfy` isLeft
    it "is of twenty thousand files at most" $ maxEditAll `shouldBe` 20000
  describe "the trash" $ do
    it "is a folder inside the quarantine folder" $ trashOf "/srv/video/.filebort-quarantine" `shouldBe` "/srv/video/.filebort-quarantine/.trash"
    it "deletes only what is inside a trash" $ do
      let root = "/srv/video/.filebort-quarantine/.trash"
      map (inTrash root)
        [ root <> "/2027-01-01/Blade Runner (1982)"
        , root <> "/2027-01-01/sample.mkv"
        , root
        , root <> "/"
        , "/srv/video/_Movies/Blade Runner (1982)"
        , root <> "/../../_Movies"
        , root <> "/2027-01-01/../../../_Movies"
        , root <> "x/2027"
        ]
        `shouldBe` [ True, True, False, False, False, False, False, False ]
      -- a row that names another folder as its trash is refused whatever its path
      inTrash "/srv/video/_Movies" "/srv/video/_Movies/Heat (1995)" `shouldBe` False
      inTrash "" "/anything" `shouldBe` False
  describe "a request about marks" $ do
    it "reads a kind, a reason, a note, who, and every subject with what it is called" $ do
      having (asked [ [ "kind", "wrong" ], [ "value", "bad_copy" ], [ "note", " cuts out " ], [ "by", "living room tv" ], [ "subject", "abc", "Loose/odd.ogg" ], [ "subject", "def" ] ]) $ \a -> do
        aKind a `shouldBe` Just Wrong
        aValue a `shouldBe` "bad_copy"
        aNote a `shouldBe` "cuts out"
        aBy a `shouldBe` "living room tv"
        aSubjects a `shouldBe` [ ("abc", "Loose/odd.ogg"), ("def", "") ]
    it "takes a tab and a line end inside a value as COPY writes them" $ do
      having (asked [ [ "kind", "label" ], [ "value", "for\\tthe car" ], [ "subject", "abc", "a\\\\b" ] ]) $ \a -> do
        aValue a `shouldBe` "for\tthe car"
        aSubjects a `shouldBe` [ ("abc", "a\\b") ]
    it "refuses a kind it does not know, a reason it does not know, and a favorite with a value" $ do
      asked [ [ "kind", "hated" ], [ "subject", "x" ] ] `shouldSatisfy` isLeft
      asked [ [ "kind", "wrong" ], [ "value", "ugly" ], [ "subject", "x" ] ] `shouldSatisfy` isLeft
      asked [ [ "kind", "favorite" ], [ "value", "very" ], [ "subject", "x" ] ] `shouldSatisfy` isLeft
    it "takes every reason, and a wrong with none" $ do
      mapM_ (\r -> fmap aValue (asked [ [ "kind", "wrong" ], [ "value", r ], [ "subject", "x" ] ]) `shouldBe` Right r) reasons
      fmap aValue (asked [ [ "kind", "wrong" ], [ "subject", "x" ] ]) `shouldBe` Right ""
    it "refuses a note, a label or a name that is too long, and more subjects than a page selects" $ do
      asked [ [ "kind", "wrong" ], [ "note", B.replicate 501 'n' ], [ "subject", "x" ] ] `shouldSatisfy` isLeft
      asked [ [ "kind", "label" ], [ "value", B.replicate 61 'l' ], [ "subject", "x" ] ] `shouldSatisfy` isLeft
      asked [ [ "kind", "favorite" ], [ "by", B.replicate 61 'b' ], [ "subject", "x" ] ] `shouldSatisfy` isLeft
      asked ([ "kind", "favorite" ] : replicate (maxSubjects + 1) [ "subject", "x" ]) `shouldSatisfy` isLeft
    it "reads marks named by number, and leaves out what is not a number above nothing" $
      fmap aIds (asked [ [ "id", "7" ], [ "id", "0" ], [ "id", "-3" ], [ "id", "9x" ], [ "id", "12" ] ]) `shouldBe` Right [ 7, 12 ]
    it "lets a mark be settled as fixed or dismissed and as nothing else" $ do
      fmap aHow (asked [ [ "id", "1" ], [ "how", "dismissed" ] ]) `shouldBe` Right "dismissed"
      asked [ [ "id", "1" ], [ "how", "quarantined" ] ] `shouldSatisfy` isLeft
    it "keeps a window within bounds" $ do
      having (asked [ [ "offset", "-5" ], [ "limit", "999999" ] ]) $ \a -> do
        (aOffset a, aLimit a) `shouldBe` (0, maxSubjects)
  describe "the marks part of a door" $ do
    it "knows its five targets and no other" $ do
      map (\t -> maybe False (const True) (Marks.route t [])) [ "/v1/mark", "/v1/unmark", "/v1/settle", "/v1/marks", "/v1/marked", "/v1/edit", "/" ]
        `shouldBe` [ True, True, True, True, True, False, False ]
    it "refuses a mark with no kind or no subject before the database is asked" $ do
      let refused t ls = case Marks.route t (bodyLines (body ls)) of
            Just (Left _) -> True
            _ -> False
      refused "/v1/mark" [ [ "subject", "x" ] ] `shouldBe` True
      refused "/v1/mark" [ [ "kind", "favorite" ] ] `shouldBe` True
      refused "/v1/unmark" [ [ "kind", "favorite" ] ] `shouldBe` True
      refused "/v1/settle" [ [ "how", "fixed" ] ] `shouldBe` True
      refused "/v1/mark" [ [ "kind", "favorite" ], [ "subject", "x" ] ] `shouldBe` False
  describe "a request to change tags" $ do
    it "reads each field once and every file" $ do
      having (edits [ [ "set", "genre", "Jazz" ], [ "set", "album_artist", "Miles Davis" ], [ "file", "a/b.flac" ], [ "file", "c.mp3" ] ]) $ \a -> do
        eSet a `shouldBe` [ (Genre, "Jazz"), (AlbumArtist, "Miles Davis") ]
        eFiles a `shouldBe` [ "a/b.flac", "c.mp3" ]
    it "takes an empty value, which removes the tag" $
      fmap eSet (edits [ [ "set", "genre", "" ], [ "file", "a.flac" ] ]) `shouldBe` Right [ (Genre, "") ]
    it "refuses a field it does not know, a field set twice, no field and no file" $ do
      edits [ [ "set", "mood", "blue" ], [ "file", "a.flac" ] ] `shouldSatisfy` isLeft
      edits [ [ "set", "genre", "Jazz" ], [ "set", "genre", "Bop" ], [ "file", "a.flac" ] ] `shouldSatisfy` isLeft
      edits [ [ "file", "a.flac" ] ] `shouldSatisfy` isLeft
      edits [ [ "set", "genre", "Jazz" ] ] `shouldSatisfy` isLeft
    it "takes a track as a number or a number of a total, and nothing else" $ do
      fmap eSet (edits [ [ "set", "track", "3/12" ], [ "file", "a.flac" ] ]) `shouldBe` Right [ (Track, "3/12") ]
      edits [ [ "set", "track", "three" ], [ "file", "a.flac" ] ] `shouldSatisfy` isLeft
      edits [ [ "set", "disc", "B" ], [ "file", "a.flac" ] ] `shouldSatisfy` isLeft
    it "goes by the last value asked for a field of a file" $
      latest [ (Genre, "Jazz" :: String), (Title, "A"), (Genre, "Bop") ] `shouldBe` [ (Title, "A"), (Genre, "Bop") ]
  describe "where a file taken out is held" $ do
    it "is a hidden folder at the top of its own root unless one is given" $ do
      quarantineOf Nothing "/srv/music" `shouldBe` "/srv/music/.filebort-quarantine"
      quarantineOf (Just "/srv/held") "/srv/music" `shouldBe` "/srv/held"
  describe "an edit of a file's tags" $ do
    it "names every field as the catalog's column and reads the name back" $
      map (readField . fieldWord) fields `shouldBe` map Just fields
    it "is made to the kinds of file that read back, by their ending in any case" $
      map writable [ "a.flac", "a.MP3", "x/y.m4a", "a.ogg", "a.oga", "a.opus", "a.wav", "a.aiff", "flac", "a.flac.txt" ]
        `shouldBe` [ True, True, True, True, True, True, False, False, False, False ]
    it "asks kid3-cli in JSON, in plain ASCII whatever the value holds" $ do
      request "genre" "Jazz" `shouldBe` "{\"method\":\"set\",\"params\":[\"genre\",\"Jazz\"]}"
      request "title" "a \"b\" \\ c" `shouldBe` "{\"method\":\"set\",\"params\":[\"title\",\"a \\\"b\\\" \\\\ c\"]}"
      request "title" "N\195\164w \230\151\165" `shouldBe` "{\"method\":\"set\",\"params\":[\"title\",\"N\\u00e4w \\u65e5\"]}"
      request "title" "\240\159\142\181" `shouldBe` "{\"method\":\"set\",\"params\":[\"title\",\"\\ud83c\\udfb5\"]}"
      request "ALBUM ARTIST" "" `shouldBe` "{\"method\":\"set\",\"params\":[\"ALBUM ARTIST\",\"\"]}"
      all (\c -> c >= ' ' && c < '\DEL') (request "title" "tab\there \195\169\226\128\147") `shouldBe` True
    it "makes a value one line of text with nothing but text at its ends" $ do
      clean "  Jazz  " `shouldBe` Just "Jazz"
      clean "two\nlines\r" `shouldBe` Just "two lines"
      clean "N\195\164w" `shouldBe` Just "N\195\164w"
      clean "\255\254" `shouldBe` Nothing
      clean (B.replicate 2001 'x') `shouldBe` Nothing
    it "takes a file to agree when it says what was asked" $ do
      agrees Genre "Jazz" (Just "Jazz") `shouldBe` True
      agrees Genre "Jazz" (Just "music") `shouldBe` False
      agrees Genre "Jazz" Nothing `shouldBe` False
    it "takes an empty value to ask for the tag to be gone" $ do
      agrees Genre "" Nothing `shouldBe` True
      agrees Genre "" (Just "") `shouldBe` True
      agrees Genre "" (Just "music") `shouldBe` False
    it "compares a disc and a track as numbers" $ do
      agrees Track "3/12" (Just "3") `shouldBe` True
      agrees Track "03" (Just "3") `shouldBe` True
      agrees Track "4" (Just "3") `shouldBe` False
      agrees Disc "2" Nothing `shouldBe` False
    it "finds a tag that says the same under a spelling the probe would read first" $ do
      staleIn [ "ALBUM ARTIST", "TITLE", "album_artist" ] [ AlbumArtist ] `shouldBe` [ "ALBUM ARTIST" ]
      staleIn [ "Album Artist", "Track Number", "YEAR" ] [ AlbumArtist, Track, Date ] `shouldBe` [ "Album Artist", "Track Number", "YEAR" ]
    it "leaves the names kid3 writes, and names of fields not asked for" $ do
      staleIn [ "TITLE", "title", "album_artist", "TDOR", "track", "disc", "GENRE" ] fields `shouldBe` []
      staleIn [ "ALBUM ARTIST" ] [ Genre ] `shouldBe` []
    it "counts the values a field has beyond its first, which are taken out before it is set" $ do
      let listed = "TAG:TITLE=Waterlogged (skit)\nTAG:GENRE=Experimental Hip-Hop;Experimental Hip Hop\nTAG:ARTIST=A;B;C\nTAG:album_artist=JJ DOOM\nTAG:DATE=2012\n"
      map (spare listed) [ Genre, Artist, AlbumArtist, Title, Date, Composer ] `shouldBe` [ 1, 2, 0, 0, 0, 0 ]
      spare "" Genre `shouldBe` 0
      spare ("TAG:GENRE=" <> B.replicate 50 ';') Genre `shouldBe` 20
    it "works on a copy beside the file, hidden, ending as the file does" $ do
      hiddenBeside "/srv/music/A/B (1959)/01 x.flac" `shouldBe` "/srv/music/A/B (1959)/.filebort-edit-01 x.flac"
      hiddenBeside "x.mp3" `shouldBe` ".filebort-edit-x.mp3"
  describe "taking a movie or an episode out of the library" $ do
    it "holds a path under the quarantine folder as it was under its library" $ do
      let roots = [ "/srv/video/Movies", "/srv/video/TV" ]
      heldPath roots "/srv/video/.held" "/srv/video/Movies/Heat (1995)" `shouldBe` "/srv/video/.held/Movies/Heat (1995)"
      heldPath roots "/srv/video/.held" "/srv/video/Movies/Heat (1995)/Heat (1995) - 4K.mkv" `shouldBe` "/srv/video/.held/Movies/Heat (1995)/Heat (1995) - 4K.mkv"
      heldPath roots "/srv/video/.held" "/srv/video/TV/Severance/Season 02/Severance S02E01.mkv" `shouldBe` "/srv/video/.held/TV/Severance/Season 02/Severance S02E01.mkv"
    it "holds a file that is in neither library by its name alone" $
      heldPath [ "/srv/video/Movies", "" ] "/q" "/srv/intake/Mystery.2019.mkv" `shouldBe` "/q/other/Mystery.2019.mkv"
    it "does not take a library whose name another's starts with for that other" $
      heldPath [ "/srv/video/Movies" ] "/q" "/srv/video/Movies2/A/a.mkv" `shouldBe` "/q/other/a.mkv"
    it "takes with a video the files beside it that carry its name, and no others" $
      sidecars "Severance S02E01.mkv" [ "Severance S02E01.mkv", "Severance S02E01.nfo", "Severance S02E01-thumb.jpg", "Severance S02E01.en.srt", "Severance S02E010.mkv", "Severance S02E02.nfo", "season.nfo" ]
        `shouldBe` [ "Severance S02E01.nfo", "Severance S02E01-thumb.jpg", "Severance S02E01.en.srt" ]
    it "looks for a folder's picture under the names Kodi uses, the folder's own first" $
      posterNames "Heat (1995).mkv" `shouldBe` [ "poster.jpg", "poster.png", "folder.jpg", "Heat (1995)-poster.jpg" ]
    it "orders movies by a name it knows, and by title for any other" $ do
      sortOf "year" `shouldBe` "coalesce(m.year, f.hint_year)"
      sortOf "size; drop table files" `shouldBe` sortOf "title"
  describe "what TMDB answered, as lines for the page" $ do
    it "reads a movie search: number, title, original title, date, overview on one line, poster" $
      searchRows "movie" "{\"results\":[{\"id\":949,\"title\":\"Heat\",\"original_title\":\"Heat\",\"release_date\":\"1995-12-15\",\"overview\":\"A  thief\\nand a cop.\",\"poster_path\":\"/h.jpg\"},{\"id\":5}]}"
        `shouldBe` Right [ [ Just "949", Just "Heat", Just "Heat", Just "1995-12-15", Just "A thief and a cop.", Just "/h.jpg" ] ]
    it "reads a show search by its name and first air date" $
      searchRows "tv" "{\"results\":[{\"id\":10,\"name\":\"Severance\",\"original_name\":\"Severance\",\"first_air_date\":\"2022-02-18\",\"overview\":\"\",\"poster_path\":null}]}"
        `shouldBe` Right [ [ Just "10", Just "Severance", Just "Severance", Just "2022-02-18", Just "", Just "" ] ]
    it "reads a find by IMDB id for the kind asked for, and not the other" $ do
      let found = "{\"movie_results\":[{\"id\":949,\"title\":\"Heat\",\"release_date\":\"1995-12-15\"}],\"tv_results\":[{\"id\":10,\"name\":\"Severance\"}]}"
      map (take 2) <$> searchRows "movie" found `shouldBe` Right [ [ Just "949", Just "Heat" ] ]
      map (take 2) <$> searchRows "tv" found `shouldBe` Right [ [ Just "10", Just "Severance" ] ]
    it "opens the envelope uniDork keeps a search in" $
      map (take 1) <$> searchRows "movie" "{\"key\":\"heat\",\"response\":{\"results\":[{\"id\":949,\"title\":\"Heat\"}]}}" `shouldBe` Right [ [ Just "949" ] ]
    it "says so when the answer is not TMDB's" $ do
      searchRows "movie" "<html>" `shouldBe` Left "TMDB's answer is not JSON"
      searchRows "movie" "{\"status_code\":7}" `shouldBe` Left "TMDB's answer has no results"
  describe "a still of a file" $ do
    it "seeks before the file is read, decodes keyframes only, and never seeks to before the start" $ do
      take 10 (stillArgs "/m/a b.mkv" 754.5 True True) `shouldBe` [ "-nostdin", "-loglevel", "error", "-skip_frame", "nokey", "-ss", "754.5", "-noaccurate_seek", "-i", "/m/a b.mkv" ]
      stillArgs "/m/a.mkv" (-3) False True !! 6 `shouldBe` "0.0"
      ("scale=240:-2:flags=fast_bilinear" `elem` stillArgs "/m/a.mkv" 1 True True) `shouldBe` True
      ("scale='min(1920,iw)':-2" `elem` stillArgs "/m/a.mkv" 1 False True) `shouldBe` True
    it "decodes on to the second itself when told to, for the stretch after the last keyframe" $
      take 6 (stillArgs "/m/a.mkv" 39 True False) `shouldBe` [ "-nostdin", "-loglevel", "error", "-ss", "39.0", "-i" ]
  describe "a file put in a queue" $ do
    let queues = [ "/q/movies", "/q/tv" ]
    it "keeps its folder's name and its own under the queue" $
      requeued queues "/q/movies" "/q/tv/Mini.Series.2019/Part1.mkv" `shouldBe` "/q/movies/Mini.Series.2019/Part1.mkv"
    it "goes directly under the queue when it lay directly under one" $
      requeued queues "/q/tv" "/q/movies/odd.mkv" `shouldBe` "/q/tv/odd.mkv"
    it "takes only its nearest folder from a deeper place" $
      requeued queues "/q/movies" "/q/tv/a/b/c.mkv" `shouldBe` "/q/movies/b/c.mkv"
    it "comes back from the library, or from quarantine, under the folder it was named into" $ do
      requeued queues "/q/movies" "/lib/Movies/Heat (1995) ~AB12/Heat (1995) ~AB12.mkv" `shouldBe` "/q/movies/Heat (1995) ~AB12/Heat (1995) ~AB12.mkv"
      requeued queues "/q/tv" "/lib/.held/TV/Show/Season 02/e.mkv" `shouldBe` "/q/tv/Season 02/e.mkv"
  describe "one movie or show asked for by its TMDB number" $
    it "is read as one line, as a search's answers are" $
      searchRows "movie" "{\"id\":949,\"title\":\"Heat\",\"original_title\":\"Heat\",\"release_date\":\"1995-12-15\",\"overview\":\"x\",\"poster_path\":\"/h.jpg\"}"
        `shouldBe` Right [ [ Just "949", Just "Heat", Just "Heat", Just "1995-12-15", Just "x", Just "/h.jpg" ] ]
  describe "kinds of file whose tags are written" $
    it "takes Monkey's Audio and WavPack, and still not WAV" $ do
      map writable [ "a/b.ape", "a/b.WV", "a/b.wav" ] `shouldBe` [ True, True, False ]
