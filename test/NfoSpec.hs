-- | Reading and writing NFOs, the subtitles that come with a download,
-- and the stored form of a probe. uniDork's own cases for
-- Nfo.aspectRatio and Nfo.sortTitle are carried over.
module NfoSpec (spec) where

import Data.Text qualified as T
import Filebort.LocalSubs
import Filebort.Nfo
import Filebort.Tmdb
import Filebort.VideoFacts
import Filebort.Xml
import Test.Hspec

probed :: Probed
probed = Probed "/x/a.mkv" "ABCD1234" 2600000000 5025.5 (Video "hevc" 1920 1080 10 "yuv420p10le" (Just 5000000) 23.976) [ Audio "eac3" 6 "5.1" "eng" ] [ ("subrip", "eng") ]

spec :: Spec
spec = describe "NFOs, subtitles and the stored probe" $ do
  describe "the XML reader" $ do
    it "reads elements, attributes in either quote, entities, comments and CDATA" $
      parse "<?xml version=\"1.0\"?>\n<!-- c --><a x=\"1\" y='two &amp; 2'><b>T&#233;l&#xE9; &lt;3</b><c/><![CDATA[<raw>]]></a>\n"
        `shouldBe` Just (Element "a" [ ("x", "1"), ("y", "two & 2") ] [ Element "b" [] [ Text' "T\233l\233 <3" ], Element "c" [] [], Text' "<raw>" ])
    it "gives nothing for what is not well formed: a scene NFO, an unclosed element, two roots" $ do
      parse "  ___ ASCII art ___ \n imdb.com/title/tt0133093/ <3" `shouldBe` Nothing
      parse "<movie><title>x</movie>" `shouldBe` Nothing
      parse "<a/><b/>" `shouldBe` Nothing
  describe "a movie NFO read for a hint" $ do
    it "gives the title, the year and the ids of the uniqueid elements" $
      readMovie "<movie><title>The Return of the King</title><year>2003</year><uniqueid type=\"imdb\">tt0167260</uniqueid><uniqueid type=\"tmdb\" default=\"true\"> 122 </uniqueid></movie>"
        `shouldBe` Just (MovieNfo (Just "The Return of the King") (Just 2003) (Just 122) (Just "tt0167260"))
    it "takes the id attribute of a <tmdb> element when there is no uniqueid, as uniDork's own NFOs carry both" $
      readMovie "<movie><title>T</title><tmdb id='603'>http://www.themoviedb.org/movie/603</tmdb><imdb id='tt0133093'>x</imdb></movie>"
        `shouldBe` Just (MovieNfo (Just "T") Nothing (Just 603) (Just "tt0133093"))
    it "reads a year that is no number as 0, and nothing from a file with no movie in it" $ do
      fmap nYear (readMovie "<movie><title>T</title><year>soon</year></movie>") `shouldBe` Just (Just 0)
      readMovie "<tvshow><title>T</title></tvshow>" `shouldBe` Nothing
    it "reads back the id from the NFO it writes itself" $ do
      let d = either error id (detailsFrom "{\"id\":603,\"imdb_id\":\"tt0133093\",\"title\":\"The Matrix\",\"release_date\":\"1999-03-31\"}")
      readMovie (movieNfo d probed) `shouldBe` Just (MovieNfo (Just "The Matrix") (Just 1999) (Just 603) (Just "tt0133093"))
      readShowTmdb (minimalShowNfo 95396 "Severance") `shouldBe` Just 95396
  describe "an NFO written" $ do
    it "rounds an aspect ratio to three places (uniDork: Nfo.aspectRatio.test)" $
      map (uncurry aspectRatio) [ (1920, 1080), (640, 480), (1280, 720), (100, 100), (100, 0) ] `shouldBe` [ "1.778", "1.333", "1.778", "1.000", "0.000" ]
    it "sorts a title without its article, the date after (uniDork: Nfo.sortTitle.test)" $ do
      sortTitle "A Lobster Tale" "2006-01-01" `shouldBe` "Lobster Tale :: 2006-01-01"
      sortTitle "The Matrix" "1999-03-31" `shouldBe` "Matrix :: 1999-03-31"
      sortTitle "An American Tail" "1986-11-21" `shouldBe` "American Tail :: 1986-11-21"
      sortTitle "Inception" "2010-07-15" `shouldBe` "Inception :: 2010-07-15"
      sortTitle "Inception" "" `shouldBe` "Inception"
    it "is uniDork's minimal movie NFO, line for line" $
      T.lines (minimalMovieNfo 603 "Fish & Chips" (Just 1999) "ABCD1234")
        `shouldBe` [ "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\" ?>", "<movie>", "  <title>Fish &amp; Chips</title>", "  <year>1999</year>", "  <uniqueid type=\"tmdb\" default=\"true\">603</uniqueid>", "  <uniqueid type=\"crc32\">ABCD1234</uniqueid>", "  <id>603</id>", "</movie>" ]
    it "puts the stream details in the first episode of a file that holds two, and falls back to the given title" $ do
      let nfo = T.lines (episodeNfo "Severance" 2 [ (1, "One"), (2, "Two") ] [ EpisodeDetails 11 1 "Hello" "2025-01-17" "" (Just 49) 8.1 0 ] "ABCD1234" probed)
      length (filter (== "<episodedetails>") nfo) `shouldBe` 2
      length (filter (== "  <fileinfo>") nfo) `shouldBe` 1
      filter ("  <title>" `T.isPrefixOf`) nfo `shouldBe` [ "  <title>Hello</title>", "  <title>Two</title>" ]
      nfo `shouldSatisfy` elem "        <durationinseconds>5025</durationinseconds>"
      nfo `shouldSatisfy` notElem "  <ratings>"
  describe "TMDB's details" $
    it "take the United States' first certification that is one, directors by job, writers by department, each once" $ do
      let d = either error id (detailsFrom "{\"id\":1,\"title\":\"T\",\"release_dates\":{\"results\":[{\"iso_3166_1\":\"DE\",\"release_dates\":[{\"certification\":\"16\"}]},{\"iso_3166_1\":\"US\",\"release_dates\":[{\"certification\":\"\"},{\"certification\":\"R\"}]}]},\"credits\":{\"crew\":[{\"name\":\"A\",\"job\":\"Director\",\"department\":\"Directing\"},{\"name\":\"A\",\"job\":\"Writer\",\"department\":\"Writing\"},{\"name\":\"A\",\"job\":\"Screenplay\",\"department\":\"Writing\"}]}}")
      (dMpaa d, dDirectors d, dWriters d, dImdb d, dCollection d) `shouldBe` ("R", [ "A" ], [ "A" ], Nothing, Nothing)
  describe "a subtitle that came with a download" $
    it "is told its language from its name, among the languages wanted" $ do
      detectLang [ "en", "es", "th" ] "The.Matrix.English.srt" `shouldBe` Just "en"
      detectLang [ "en", "es", "th" ] "movie.spa.srt" `shouldBe` Just "es"
      detectLang [ "en", "es", "th" ] "movie [ESP].ass" `shouldBe` Just "es"
      detectLang [ "en", "es", "th" ] "movie.th.srt" `shouldBe` Just "th"
      detectLang [ "en", "es", "th" ] "movie.french.srt" `shouldBe` Nothing
      detectLang [ "en" ] "weird.srt" `shouldBe` Nothing
      map isSubtitleFile [ "a.SRT", "a.idx", "a.mkv" ] `shouldBe` [ True, True, False ]
  describe "a probe as it is stored" $ do
    it "comes back as it went in" $
      probedFromJson (probedToJson probed) `shouldBe` Right (probed { pDuration = 5025.5 })
    it "is read from what uniDork stored, with its older single audio" $
      fmap (\p -> (pCrc p, pSize p, vBitRate (pVideo p), pAudios p)) (probedFromJson "{\"video_path\":\"/a.mkv\",\"crc32\":\"AA\",\"size_bytes\":9,\"duration_sec\":1.5,\"video\":{\"codec\":\"hevc\",\"width\":1,\"height\":2,\"bit_depth\":10,\"pix_fmt\":\"p\",\"bit_rate\":null,\"fps\":24.0},\"audio\":{\"codec\":\"aac\",\"channels\":2,\"channel_layout\":\"stereo\"}}")
        `shouldBe` Right ("AA", 9, Nothing, [ Audio "aac" 2 "stereo" "" ])
