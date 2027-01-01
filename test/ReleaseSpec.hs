-- | uniDork's own test cases for its Tmdb and kernel.score namespaces,
-- carried over, with cases added where it had none.
module ReleaseSpec (spec) where

import Data.IORef (modifyIORef', newIORef, readIORef)
import Filebort.Naming (Movie (..))
import Filebort.Release
import Filebort.Resolve (MovieHint (..), MovieOutcome (..), resolveMovie, tooShortFor)
import Filebort.Tmdb (Api (..))
import Test.Hspec

c :: Int -> Double -> Candidate
c ident = Candidate ident "t" "t" ""

spec :: Spec
spec = describe "reading a release name and weighing TMDB's candidates" $ do
  it "finds which token is the year (uniDork: Tmdb.findYearIndex.test)" $ do
    findYearIndex (tokenize "Some.Movie.2004.mkv") `shouldBe` Just 2
    findYearIndex (tokenize "Some.Movie.2004.1080p.mkv") `shouldBe` Just 2
    findYearIndex (tokenize "Blade.Runner.2049.2017.1080p.mkv") `shouldBe` Just 3
    findYearIndex (tokenize "Blade.Runner.2049.2017.mkv") `shouldBe` Just 3
    findYearIndex (tokenize "1917.1080p.mkv") `shouldBe` Nothing
  it "normalises a title (uniDork: Tmdb.normalize.unicode.test)" $ do
    normalize "Avatar\42889 Fire and Ash" `shouldBe` "avatar fire and ash"
    normalize "Avatar: Fire and Ash" `shouldBe` "avatar fire and ash"
    normalize "Movie\8212Title" `shouldBe` "movie title"
    normalize "Don\8217t Look Up" `shouldBe` "dont look up"
    normalize "The Matrix" `shouldBe` "matrix"
  it "takes the accents off Latin letters and leaves other writing alone" $ do
    unaccent "Zat\244ichi" `shouldBe` "Zatoichi"
    unaccent "Luc\237a \198on Stra\223e \321\243d\378" `shouldBe` "Lucia AEon Strasse Lodz"
    unaccent "\1041\1086\1075\1080 \19971\20154\12398\20365" `shouldBe` "\1041\1086\1075\1080 \19971\20154\12398\20365"
  it "compares titles with accents, asterisks, a plus and a raised digit read plainly" $ do
    normalize "Zat\244ichi's Cane Sword" `shouldBe` normalize "Zatoichi's Cane Sword"
    normalize "Sex and Lucia" `shouldBe` normalize "Sex and Luc\237a"
    normalize "MASH" `shouldBe` normalize "M*A*S*H"
    normalize "The Great Buddha Plus" `shouldBe` normalize "The Great Buddha+"
    normalize "The Accountant 2" `shouldBe` normalize "The Accountant\178"
  it "scores the names blade's pending list had at 30 or less as the same title" $ do
    let offered title date = Candidate 1 title title date 1
        named name = maybe (Parsed "" 0) id (parseReleaseName name)
    scoreMovie (named "Zat\244ichi at Large (1972) [0.9G.576p.x264.8b.88min] ~581A07A8") Nothing (offered "Zatoichi at Large" "1972-01-15") `shouldBe` 50
    scoreMovie (named "Sex and Lucia (2001) [2.7G.1080p.x264.8b.127min] ~960F9DEC") Nothing (offered "Sex and Luc\237a" "2001-08-24") `shouldBe` 50
    scoreMovie (named "MASH (1970) [4.0G.1080p.x265.10b.115min] ~0128A1DB") Nothing (offered "M*A*S*H" "1970-01-25") `shouldBe` 50
    scoreMovie (named "The Great Buddha Plus (2017) [4.3G.1080p.x265.10b.103min] ~B330C317") Nothing (offered "The Great Buddha+" "2017-10-13") `shouldBe` 50
    scoreMovie (named "The.Accountant.2.2025.1080p.WEB-DL.DDP5.1.x265-NeoNoir") Nothing (offered "The Accountant\178" "2025-04-23") `shouldBe` 50
    -- a title in another language than TMDB's two is still not the same title
    scoreMovie (named "I sette samurai (1954) WEBRip 1080p HEVC EAC3 ITA JPN SUB ITA - Lullozzo") Nothing (Candidate 346 "Seven Samurai" "\19971\20154\12398\20365" "1954-04-26" 1) `shouldBe` 30
  describe "a title TMDB has nothing for in the file's year" $ do
    let api asked answers =
          Api
            { searchMovies = \t y -> modifyIORef' asked (<> [ (t, y) ]) >> pure (Right (maybe [] id (lookup y answers)))
            , movieDetails = \i -> pure (Right (Movie i Nothing "The Big Gundown" (Just 1967) 110))
            , searchShows = \_ -> pure (Right [])
            , showDetails = \_ -> pure (Left "not asked")
            , seasonOf = \_ _ -> pure (Left "not asked")
            , findShowByImdb = \_ -> pure (Left "not asked")
            }
        gundown date = Candidate 26593 "The Big Gundown" "La resa dei conti" date 3
        noHint = MovieHint Nothing Nothing Nothing
    it "is asked for again in any year, and a year off is enough" $ do
      asked <- newIORef []
      out <- resolveMovie (api asked [ (0, [ gundown "1967-03-03" ]) ]) "The Big Gundown (1966) [x265].mkv" 5640 noHint
      readIORef asked `shouldReturn` [ ("The Big Gundown", 1966), ("The Big Gundown", 0) ]
      out `shouldBe` MovieResolved (Movie 26593 Nothing "The Big Gundown" (Just 1967) 110) 40 "title_year"
    it "is left to be picked by hand when the only one is further off" $ do
      asked <- newIORef []
      out <- resolveMovie (api asked [ (0, [ gundown "1969-03-03" ]) ]) "The Big Gundown (1966) [x265].mkv" 5640 noHint
      out `shouldBe` MovieAmbiguous [ (gundown "1969-03-03", 30) ]
    it "is not asked for again when TMDB had something in that year" $ do
      asked <- newIORef []
      _ <- resolveMovie (api asked [ (1966, [ gundown "1966-11-29" ]) ]) "The Big Gundown (1966) [x265].mkv" 5640 noHint
      readIORef asked `shouldReturn` [ ("The Big Gundown", 1966) ]
    it "has no results when TMDB has nothing in any year" $ do
      asked <- newIORef []
      out <- resolveMovie (api asked []) "The Big Gundown (1966) [x265].mkv" 5640 noHint
      out `shouldBe` MovieNoResults
    -- The owner, 2027-01-01: "They are samples that made it into
    -- renaming. Blade runner is not 5 minutes long."
    it "does not take a file that runs for less than a fifth of the movie, and offers the movie for it" $ do
      asked <- newIORef []
      out <- resolveMovie (api asked [ (1966, [ gundown "1966-11-29" ]) ]) "The Big Gundown (1966) [x265].mkv" 300 noHint
      out `shouldBe` MovieTooShort (gundown "1966-11-29") 5 110
    it "takes a file said by an id whatever its length" $ do
      asked <- newIORef []
      out <- resolveMovie (api asked []) "sample.mkv" 300 (MovieHint Nothing Nothing (Just 26593))
      out `shouldBe` MovieResolved (Movie 26593 Nothing "The Big Gundown" (Just 1967) 110) 100 "nfo_id"
    it "counts a fifth of the runtime: a half and a third of a movie are over it" $ do
      map (tooShortFor 110) [ 300, 1319, 1320, 2200, 3300 ] `shouldBe` [ True, True, False, False, False ]
      -- nothing is too short for a movie with no runtime, and a file of no known length is not judged
      (tooShortFor 0 300, tooShortFor 110 0) `shouldBe` (False, False)
  describe "a movie named with its series before its title" $ do
    let trousers = "Wallace & Gromit\42889 The Wrong Trousers (1993) (1080p BluRay x265 Ghost).mkv"
        loaf = "Wallace & Gromit\42889 A Matter of Loaf and Death (2008) (1080p BluRay x265 Ghost).mkv"
        shave = "Wallace & Gromit\42889 A Close Shave (1995) (1080p BluRay x265 Ghost).mkv"
        movie i title date = Candidate i title title date 5
        noHint = MovieHint Nothing Nothing Nothing
        run name seconds answers = do
          seen <- newIORef []
          let api =
                Api
                  { searchMovies = \t y -> modifyIORef' seen (<> [ (t, y) ]) >> pure (Right (maybe [] id (lookup (t, y) answers)))
                  , movieDetails = \i -> pure (Right (Movie i Nothing "found" Nothing (if i == 9 then 110 else 30)))
                  , searchShows = \_ -> pure (Right [])
                  , showDetails = \_ -> pure (Left "not asked")
                  , seasonOf = \_ _ -> pure (Left "not asked")
                  , findShowByImdb = \_ -> pure (Left "not asked")
                  }
          out <- resolveMovie api name seconds noHint
          (,) out <$> readIORef seen
        placedAs out = case out of
          MovieResolved m s _ -> Just (mTmdb m, s)
          _ -> Nothing
    it "is asked for with a plain colon, and is TMDB's title outright" $ do
      (a, askedA) <- run trousers 1740 [ (("Wallace & Gromit: The Wrong Trousers", 1993), [ movie 531 "The Wrong Trousers" "1993-12-17" ]) ]
      placedAs a `shouldBe` Just (531, 50)
      askedA `shouldBe` [ ("Wallace & Gromit: The Wrong Trousers", 1993) ]
      (b, _) <- run loaf 1740 [ (("Wallace & Gromit: A Matter of Loaf and Death", 2008), [ movie 14447 "A Matter of Loaf and Death" "2008-12-25" ]) ]
      placedAs b `shouldBe` Just (14447, 50)
    it "is taken with TMDB's year one off, as any title outright is" $ do
      (a, _) <- run shave 1800 [ (("Wallace & Gromit: A Close Shave", 1995), [ movie 532 "A Close Shave" "1996-04-10" ]) ]
      placedAs a `shouldBe` Just (532, 40)
    it "is not taken for its short name where a candidate has the whole title" $
      scoreMovies (Parsed "Spider-Man: Homecoming" 2017) [ movie 1 "Spider-Man: Homecoming" "2017-07-05", movie 2 "Homecoming" "2017-01-01" ] `shouldBe` [ (movie 1 "Spider-Man: Homecoming" "2017-07-05", 50), (movie 2 "Homecoming" "2017-01-01", 40) ]
    it "is asked for by its name alone when TMDB has nothing for the whole, and taken if the length agrees" $ do
      (a, seen) <- run trousers 1740 [ (("The Wrong Trousers", 1993), [ movie 531 "The Wrong Trousers" "1993-12-17" ]) ]
      placedAs a `shouldBe` Just (531, 40)
      seen `shouldBe` [ ("Wallace & Gromit: The Wrong Trousers", 1993), ("Wallace & Gromit: The Wrong Trousers", 0), ("The Wrong Trousers", 1993) ]
    it "is only offered by its name alone when the length, the year or the title does not agree" $ do
      let asking found = fst <$> run trousers 1740 [ (("The Wrong Trousers", 1993), [ found ]) ]
      asking (movie 9 "The Wrong Trousers" "1993-12-17") `shouldReturn` MovieAmbiguous [ (movie 9 "The Wrong Trousers" "1993-12-17", 30) ]
      asking (movie 3 "The Wrong Trousers" "1994-01-01") `shouldReturn` MovieAmbiguous [ (movie 3 "The Wrong Trousers" "1994-01-01", 30) ]
      asking (movie 4 "The Wrong Trousers Again" "1993-01-01") `shouldReturn` MovieAmbiguous [ (movie 4 "The Wrong Trousers Again" "1993-01-01", 30) ]
    it "has a name after each colon or dash standing apart, and none without one" $ do
      namesAfterSeries "Star Wars: Episode V - The Empire Strikes Back" `shouldBe` [ "Episode V - The Empire Strikes Back", "The Empire Strikes Back" ]
      namesAfterSeries "Spider-Man" `shouldBe` []
      namesAfterSeries "Alien:" `shouldBe` []
  it "reads the look-alikes of marks a file's name cannot hold, and \"&\" as \"and\"" $ do
    plainMarks "Who\8217s There\65311 A\65295B\65306 C" `shouldBe` "Who's There? A/B: C"
    normalize "Wallace & Gromit\42889 X" `shouldBe` normalize "Wallace and Gromit: X"
  it "reads something to search by from every name" $ do
    readName "Wallace & Gromit\42889 The Wrong Trousers (1993) (1080p BluRay x265 Ghost)" `shouldBe` ("Wallace & Gromit: The Wrong Trousers", Just 1993)
    readName "Some.Movie.1080p.BluRay.x264-GRP" `shouldBe` ("Some Movie", Nothing)
    readName "Some Movie (1080p BluRay)" `shouldBe` ("Some Movie", Nothing)
    readName "1917.1080p" `shouldBe` ("1917", Nothing)
  it "reads a bare year (uniDork: Tmdb.parseReleaseName.bareYear.test)" $
    parseReleaseName "Some.Movie.2004" `shouldBe` Just (Parsed "Some Movie" 2004)
  it "reads a year in brackets before anything else, round ones first" $ do
    parseReleaseName "The Matrix (1999) [1080p]" `shouldBe` Just (Parsed "The Matrix" 1999)
    parseReleaseName "Some_Movie [2004] x265" `shouldBe` Just (Parsed "Some Movie" 2004)
    parseReleaseName "2001 A Space Odyssey (1968)" `shouldBe` Just (Parsed "2001 A Space Odyssey" 1968)
  it "leaves quality words out of the title, and reads nothing with no year" $ do
    parseReleaseName "The.Matrix.REMASTERED.1999.1080p.BluRay" `shouldBe` Just (Parsed "The Matrix" 1999)
    parseReleaseName "garbage no year or title" `shouldBe` Nothing
    parseReleaseName "(1999)" `shouldBe` Nothing
  it "counts shared words (uniDork: Tmdb.tokenOverlapPercent.test)" $ do
    overlapPercent "hot tube time machine" "hot tub time machine" `shouldBe` 75
    overlapPercent "avatar fire and ash" "avatar fire and ash" `shouldBe` 100
    overlapPercent "foo bar" "foo baz" `shouldBe` 50
    overlapPercent "completely different" "totally other" `shouldBe` 0
    overlapPercent "" "anything" `shouldBe` 0
    overlapPercent "single" "single word" `shouldBe` 100
  it "scores a movie: 30 for the title, 20 for the year, 10 for a year one off" $ do
    let matrix = Candidate 603 "The Matrix" "The Matrix" "1999-03-31" 9
    scoreMovie (Parsed "The Matrix" 1999) Nothing matrix `shouldBe` 50
    scoreMovie (Parsed "Matrix" 2000) Nothing matrix `shouldBe` 40
    scoreMovie (Parsed "The Matrix" 2005) Nothing matrix `shouldBe` 30
    scoreMovie (Parsed "Some Other Film" 1999) Nothing matrix `shouldBe` 20
    scoreMovie (Parsed "Other" 2010) (Just 603) matrix `shouldBe` 50
  it "scores a show: 40 for the title, so a show named with no year can still be taken" $ do
    let show' = Candidate 95396 "Severance" "Severance" "2022-02-17" 50
    scoreShow "Severance" Nothing Nothing show' `shouldBe` 40
    scoreShow "Severance" (Just 2022) Nothing show' `shouldBe` 60
    scoreShow "Severance" (Just 2021) Nothing show' `shouldBe` 50
  it "picks a tied candidate only when it is over three times as popular (uniDork: kernel.score.pickBest.test)" $ do
    let a = c 1 5
        b = c 2 1
        d = c 3 2
    pickBest cPopularity [ (a, 50), (b, 50) ] `shouldBe` Just (a, 50)
    pickBest cPopularity [ (d, 50), (b, 50) ] `shouldBe` Nothing
    pickBest cPopularity [ (a, 30) ] `shouldBe` Nothing
    pickBest cPopularity [ (b, 60), (a, 50) ] `shouldBe` Just (b, 60)
  it "takes a year only from 1900 to 2030" $
    map tokenAsYear [ "1899", "1900", "2030", "2031", "199", "19999", "abcd" ] `shouldBe` [ Nothing, Just 1900, Just 2030, Nothing, Nothing, Nothing, Nothing ]
