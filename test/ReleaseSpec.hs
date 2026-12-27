-- | uniDork's own test cases for its Tmdb and kernel.score namespaces,
-- carried over, with cases added where it had none.
module ReleaseSpec (spec) where

import Filebort.Release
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
