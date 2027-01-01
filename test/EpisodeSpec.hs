-- | uniDork's own test cases for its Tv.Parse namespace, carried over.
module EpisodeSpec (spec) where

import Filebort.Episode
import Test.Hspec

spec :: Spec
spec = describe "reading a season and episode" $ do
  it "from one token (uniDork: Tv.Parse.refFromToken.test)" $ do
    let yes t s es = refFromToken t `shouldBe` Just (Ref s es)
        no t = refFromToken t `shouldBe` Nothing
    yes "S01E02" 1 [ 2 ]
    yes "s10e09" 10 [ 9 ]
    yes "S01E01E02" 1 [ 1, 2 ]
    yes "S01E01-E02" 1 [ 1, 2 ]
    yes "S01E01-02" 1 [ 1, 2 ]
    yes "S04E03E" 4 [ 3 ]
    yes "S00E02" 0 [ 2 ]
    yes "S04E00" 0 [ 0 ]
    yes "S2005e17" 2005 [ 17 ]
    yes "S2024E01" 2024 [ 1 ]
    yes "1x004" 1 [ 4 ]
    yes "1x02" 1 [ 2 ]
    yes "2x10" 2 [ 10 ]
    yes "S01E02v2" 1 [ 2 ]
    mapM_ no [ "se7en", "sample", "soundtrack", "S01", "S01E", "x265", "1920x1080", "1280x720" ]
  it "from an episode token on its own (uniDork: Tv.Parse.eTokenEpisodes.test)" $ do
    eTokenEpisodes "E02" `shouldBe` Just [ 2 ]
    eTokenEpisodes "e2" `shouldBe` Just [ 2 ]
    eTokenEpisodes "E02E03" `shouldBe` Just [ 2, 3 ]
    eTokenEpisodes "E02-E03" `shouldBe` Just [ 2, 3 ]
    eTokenEpisodes "E02-03" `shouldBe` Just [ 2, 3 ]
    eTokenEpisodes "E02v2" `shouldBe` Just [ 2 ]
    eTokenEpisodes "edge" `shouldBe` Nothing
    eTokenEpisodes "720p" `shouldBe` Nothing
  it "from a whole name (uniDork: Tv.Parse.parseEpisodeName.test, .forms.test, .dualEpisode.test)" $ do
    let is name s es title = parseEpisodeName name `shouldBe` Just (ParsedEpisode title (Ref s es))
    is "Severance.S02E03.2160p.WEB-DL.DDP5.1.x265-GROUP" 2 [ 3 ] (Just "Severance")
    is "The.Wire.S05E01E02.720p.BluRay" 5 [ 1, 2 ] (Just "The Wire")
    is "S01E01" 1 [ 1 ] Nothing
    parseEpisodeName "Inception.2010.1080p.BluRay" `shouldBe` Nothing
    is "The Office S01 E02 720p" 1 [ 2 ] (Just "The Office")
    is "Fargo.S01.E03.HDTV" 1 [ 3 ] (Just "Fargo")
    is "Doctor Who Season 1 Episode 2" 1 [ 2 ] (Just "Doctor Who")
    is "Sherlock Series 2 Episode 1" 2 [ 1 ] (Just "Sherlock")
    is "Bleach.S01E02v2.1080p" 1 [ 2 ] (Just "Bleach")
    fmap ref (parseEpisodeName "Doraemon - 1x087 - 1x088 - Le bacche - I regali") `shouldBe` Just (Ref 1 [ 87, 88 ])
    fmap ref (parseEpisodeName "Doraemon - 1x004 - La macchina eco") `shouldBe` Just (Ref 1 [ 4 ])
    fmap ref (parseEpisodeName "Sherlock.S04E00.The.Abominable.Bride") `shouldBe` Just (Ref 0 [ 0 ])
  -- Not uniDork's: .inference/filebort.allium, EpisodeForms. Each of
  -- these was tried on the parser as ported, on 2027-01-01, and was
  -- not read.
  it "from one token in the forms uniDork did not read" $ do
    let yes t s es = refOf t `shouldBe` Just (Ref s es)
    yes "[1x03]" 1 [ 3 ]
    yes "(1x03)" 1 [ 3 ]
    yes "[S01E03]" 1 [ 3 ]
    yes "S01-E03" 1 [ 3 ]
    yes "S01EP03" 1 [ 3 ]
    yes "S01E03+E04" 1 [ 3, 4 ]
    yes "S01E03&E04" 1 [ 3, 4 ]
    yes "1x03x04" 1 [ 3, 4 ]
    yes "1x03-1x04" 1 [ 3, 4 ]
    yes "S01E03a" 1 [ 3 ]
    yes "S01E02" 1 [ 2 ]
    mapM_ (\t -> refOf t `shouldBe` Nothing) [ "se7en", "sample", "soundtrack", "S01", "S01E", "x265", "1920x1080", "1280x720", "1920x1080x24", "step2", "[1080p]", "(2019)", "S.W.A.T", "3D", "1x03-2x04" ]
  it "from a whole name in those forms, the title without a group's tag or a dash" $ do
    let is name s es title = parseEpisodeName name `shouldBe` Just (ParsedEpisode title (Ref s es))
    is "Show [1x03] Title" 1 [ 3 ] (Just "Show")
    is "Show (1x03) Title" 1 [ 3 ] (Just "Show")
    is "Show - 1x03 - Title" 1 [ 3 ] (Just "Show")
    is "Show.S01-E03.Title" 1 [ 3 ] (Just "Show")
    is "Show.S01.EP03" 1 [ 3 ] (Just "Show")
    is "Show S01 Ep03" 1 [ 3 ] (Just "Show")
    is "Show.Se01.Ep03" 1 [ 3 ] (Just "Show")
    is "Show.Season1.Episode3" 1 [ 3 ] (Just "Show")
    is "Show S01 - 03" 1 [ 3 ] (Just "Show")
    is "[Group] Show S2 - 03 [1080p]" 2 [ 3 ] (Just "Show")
    is "Show.Stagione.1.Episodio.3" 1 [ 3 ] (Just "Show")
    is "Show.Temporada.1.Capitulo.3" 1 [ 3 ] (Just "Show")
    is "Show.Staffel.1.Folge.3" 1 [ 3 ] (Just "Show")
    is "Show.Saison.1.Episode.3" 1 [ 3 ] (Just "Show")
    is "Show (2019) S01E03" 1 [ 3 ] (Just "Show (2019)")
  it "reads no season and episode out of a movie's name" $
    mapM_
      (\n -> parseEpisodeName n `shouldBe` Nothing)
      [ "Inception.2010.1080p.BluRay", "Se7en.1995.1080p", "Blade.Runner.2049.2017.2160p", "The.Godfather.Part.2.1974.1080p", "2001.A.Space.Odyssey.1968", "Apollo.13.1995.720p"
      , "Ocean's 11 - 2001 - 1080p", "District.9.2009", "Step.Up.2.2008", "Series 7 The Contenders 2001", "Season of the Witch 2011", "S.W.A.T. 2003", "12 Angry Men (1957)"
      , "Saw 3D 2010", "Cars 3 - 2017", "Rocky - 4 - 1985", "Show.103.Title", "Show.1.03.Title", "Show.2024.03.15.Guest", "Show.E103"
      ]
  -- Seen on blade, 2027-01-01: 44 files of one show named this way.
  it "from a name that begins with its season and episode and a dash between" $ do
    map leadingPair [ "1-10 Dickens of a Christmas", "2-03 A Friend in Deed.ia", "1-05 Swing Low Sweet Chariot Race (a", "12-101 Long Running" ] `shouldBe` map Just [ Ref 1 [ 10 ], Ref 2 [ 3 ], Ref 1 [ 5 ], Ref 12 [ 101 ] ]
    map leadingPair [ "1-10", "Show 1-10 Title", "1-1 Title", "2001-03 Title", "1-2003 Title", "0-10 Title", "9 - 11 Title", "a-10 Title", "1-10-12 Title" ] `shouldBe` replicate 9 Nothing
    -- and it is no season and episode to the sorter's reading of one name
    parseEpisodeName "9-11 The Day" `shouldBe` Nothing
  it "from a name with an episode and no season, and says how it read it" $ do
    let is name eps form title = looseEpisode name `shouldBe` Just (Loose title eps form)
    is "Show - 03" [ 3 ] ByDash (Just "Show")
    is "Show - 03 - Title" [ 3 ] ByDash (Just "Show")
    is "[Group] Show - 03 [1080p][ABCD1234]" [ 3 ] ByDash (Just "Show")
    is "[Group] Show - 03v2 [1080p]" [ 3 ] ByDash (Just "Show")
    is "Show.E03.Title" [ 3 ] ByWord (Just "Show")
    is "Show.Ep03.Title" [ 3 ] ByWord (Just "Show")
    is "Show.Episode.3" [ 3 ] ByWord (Just "Show")
    is "Show.E103" [ 103 ] ByWord (Just "Show")
    is "Show.3of6" [ 3 ] ByCount (Just "Show")
    is "Show (3 of 6)" [ 3 ] ByCount (Just "Show")
    is "Show.Part.3" [ 3 ] ByPart (Just "Show")
    is "Show.Pt3" [ 3 ] ByPart (Just "Show")
    mapM_ (\n -> looseEpisode n `shouldBe` Nothing) [ "Inception.2010.1080p.BluRay", "Ocean's 11 - 2001 - 1080p", "Cars 3 - 2017", "Movie - 1080p - x265", "Toy Story 3 - [1080p]", "Show.103.Title", "Episode.1999", "Up.2009.1080p" ]
  it "from a name with no season in it (uniDork: Tv.Parse.bareEpisode.test, .nOfMEpisode.test)" $ do
    bareEpisode (Just 4) "Rick and Morty - 401 - Edge" `shouldBe` Just 1
    bareEpisode (Just 1) "Show - Part 2" `shouldBe` Just 2
    bareEpisode (Just 1) "Doc 1of6 The Beginning" `shouldBe` Just 1
    bareEpisode (Just 2) "Ep 5 - Whatever" `shouldBe` Just 5
    map nOfMEpisode [ "1of6", "10of12", "profile", "season" ] `shouldBe` [ Just 1, Just 10, Nothing, Nothing ]
  it "from the folders a file is in (uniDork: Tv.Parse.refFromFolders.test)" $ do
    refFromFolders [ "Rick and Morty", "Season 4" ] "Rick and Morty - 401 - Edge of Tomorty" `shouldBe` Just (Ref 4 [ 1 ])
    refFromFolders [ "Rick and Morty", "Season 4" ] "Rick and Morty - 410 - Star Mort" `shouldBe` Just (Ref 4 [ 10 ])
    refFromFolders [ "Kids in the Hall", "S6 Death Comes to Town" ] "5 - The Butterfly Is to Blame" `shouldBe` Just (Ref 6 [ 5 ])
    refFromFolders [ "S01 - Apollo 11" ] "01_We Choose to Go to the Moon" `shouldBe` Just (Ref 1 [ 1 ])
    refFromFolders [ "S03 - An Empire of Terror" ] "Ep 5 - The Victory Over Democracy" `shouldBe` Just (Ref 3 [ 5 ])
    refFromFolders [ "Some Show", "Season 1" ] "13 - Plain Episode Thirteen" `shouldBe` Just (Ref 1 [ 13 ])
    refFromFolders [ "Some Show" ] "No Season Folder Here" `shouldBe` Nothing
    refFromFolders [ "Movies" ] "The Matrix 1999 1080p" `shouldBe` Nothing
  it "reads a show folder's name (uniDork: Tv.Parse.parseShowFolder.test)" $ do
    parseShowFolder "Severance (2022)" `shouldBe` Just ("Severance", Just 2022)
    parseShowFolder "Severance.S01.2160p.WEB-DL" `shouldBe` Just ("Severance", Nothing)
    parseShowFolder "The.Wire.Season.1.Complete" `shouldBe` Just ("The Wire", Nothing)
    parseShowFolder "Better.Call.Saul" `shouldBe` Just ("Better Call Saul", Nothing)
  it "cleans a title before searching for it (uniDork: Tv.Parse.cleanShowQuery.test)" $ do
    cleanShowQuery "Yellowstone (2018) -" `shouldBe` ("Yellowstone", Just 2018)
    cleanShowQuery "Silicon Valley (2014) -" `shouldBe` ("Silicon Valley", Just 2014)
    cleanShowQuery "The Smurfs Collection 1" `shouldBe` ("The Smurfs", Nothing)
    cleanShowQuery "DORAEMON - stagione 1 -TVRip-" `shouldBe` ("DORAEMON", Nothing)
    cleanShowQuery "Malcolm in the Middle - The Complete Collection" `shouldBe` ("Malcolm in the Middle", Nothing)
    cleanShowQuery "Severance" `shouldBe` ("Severance", Nothing)
  it "reads an id tag in a folder's name (uniDork: Tv.Parse.folderTag.test)" $ do
    tmdbTagFromFolders [ "Six Feet Under {tmdb-1274}", "Season 01" ] `shouldBe` Just 1274
    tmdbTagFromFolders [ "Show {tmdbid-555}" ] `shouldBe` Just 555
    tmdbTagFromFolders [ "Plain Show", "Season 1" ] `shouldBe` Nothing
    imdbTagFromFolders [ "The Wire {imdb-tt0306414}" ] `shouldBe` Just "tt0306414"
    imdbTagFromFolders [ "No Tags Here" ] `shouldBe` Nothing
  it "names the folders between a root and a file (uniDork: Tv.Stage.relFolders.test)" $ do
    relFolders "/x" "/x/Show (2022)/Season 01/ep.mkv" `shouldBe` [ "Show (2022)", "Season 01" ]
    relFolders "/x" "/x/Pack.S01.2160p/ep.mkv" `shouldBe` [ "Pack.S01.2160p" ]
    relFolders "/x" "/x/loose.mkv" `shouldBe` []
