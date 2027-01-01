-- | The two audits where they are plain functions: a subtitle read and
-- judged against its video (Filebort.SubCheck), what is found for a
-- language of a video (Filebort.SubAudit), what subdl is asked for an
-- episode, and a movie's copies against its runtime
-- (Filebort.Runtimes). .inference/filebort.allium: SubtitleRead,
-- SubtitleAudit, SubtitleFetch, RuntimeAudit.
module AuditSpec (spec) where

import Data.ByteString qualified as BS
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (encodeUtf16LE)
import Filebort.LocalSubs (Near (..), codeOf, forced, namedLang, own)
import Filebort.Runtimes
import Filebort.SubAudit
import Filebort.SubCheck
import Filebort.Subdl
import Test.Hspec

stamp :: Double -> Text
stamp s =
  let whole = floor s :: Int
      two k = T.justifyRight 2 '0' (T.pack (show k))
   in two (whole `div` 3600) <> ":" <> two (whole `mod` 3600 `div` 60) <> ":" <> two (whole `mod` 60) <> ",000"

-- | An .srt of forty cues spread evenly up to `end` seconds, its lines
-- taken in turn from the ones given.
srtOf :: Double -> [Text] -> Text
srtOf end spoken = T.unlines (concat [ [ T.pack (show k), stamp (at k) <> " --> " <> stamp (at k + 2), spoken !! (k `mod` length spoken), "" ] | k <- [ 1 .. 40 :: Int ] ])
  where
    at k = (end - 2) * fromIntegral k / 40

english, spanish, portuguese, french, german, thai, russian :: [Text]
english = [ "What are you doing with that?", "I don't know what you have in mind.", "This is not the way it was.", "You know that we are with you.", "He said they would be there for your sake." ]
spanish = [ "No lo s\233, pero me parece que es una broma.", "\191Qu\233 es lo que quieres de m\237?", "Los ni\241os est\225n en la casa con su madre.", "Si te digo que no, es por algo.", "Para m\237 esto es muy bueno, como siempre." ]
portuguese = [ "Eu n\227o sei o que voc\234 quer de mim.", "Isso \233 uma coisa que ele n\227o sabe.", "Voc\234 est\225 com os meninos em casa.", "Mas eu n\227o posso fazer isso para voc\234.", "Ela disse que n\227o era um problema meu." ]
french = [ "Je ne sais pas ce que vous voulez.", "C'est une chose que tu ne sais pas.", "Il est dans la maison avec les enfants.", "Mais nous ne pouvons pas faire \231a pour vous.", "Elle a dit que ce n'est pas un probl\232me." ]
german = [ "Ich wei\223 nicht, was du von mir willst.", "Das ist nicht so, wie es war.", "Wir haben hier ein Problem mit der Sache.", "Sie ist mit den Kindern in dem Haus.", "Aber ich kann das nicht f\252r dich tun." ]
thai = [ "\3593\3633\3609\3652\3617\3656\3619\3641\3657\3623\3656\3634\3588\3640\3603\3605\3657\3629\3591\3585\3634\3619\3629\3632\3652\3619", "\3648\3586\3634\3610\3629\3585\3623\3656\3634\3592\3632\3617\3634\3607\3637\3656\3609\3637\3656\3614\3619\3640\3656\3591\3609\3637\3657" ]
russian = [ "\1071 \1085\1077 \1079\1085\1072\1102, \1095\1090\1086 \1090\1099 \1093\1086\1095\1077\1096\1100 \1086\1090 \1084\1077\1085\1103.", "\1069\1090\1086 \1085\1077 \1090\1072\1082, \1082\1072\1082 \1073\1099\1083\1086 \1088\1072\1085\1100\1096\1077.", "\1054\1085\1072 \1089\1082\1072\1079\1072\1083\1072, \1095\1090\1086 \1101\1090\1086 \1085\1077 \1084\1086\1103 \1087\1088\1086\1073\1083\1077\1084\1072." ]

cuesFor :: Double -> [Text] -> Cues
cuesFor end spoken = readCues "x.srt" (srtOf end spoken)

spec :: Spec
spec = describe "the audits" $ do
  describe "a subtitle file read" $ do
    it "reads a time with hours, without them, and with a comma or a dot" $
      map clock [ "01:02:03,450", "1:02:03.45", "02:03.450", "00:00:00,000", "soon", "1:2" ] `shouldBe` [ Just 3723.45, Just 3723.45, Just 123.45, Just 0, Nothing, Just 62 ]
    it "counts the cues of an .srt and knows where they start and end" $ do
      let cues = cuesFor 6000 english
      (cCount cues, round (cFirst cues) :: Int, round (cLast cues) :: Int) `shouldBe` (40, 149, 6000)
      take 5 (cWords cues) `shouldBe` [ "i", "don't", "know", "what", "you" ]
    it "reads a .vtt, whose times may have no hours, and not its header" $ do
      let cues = readCues "x.vtt" "WEBVTT\n\nNOTE made by hand\n\n00:01.000 --> 00:04.000 align:start\n<v Roger>Hello <i>there</i>\n\n01:00:05.500 --> 01:00:07.000\nGoodbye\n"
      (cCount cues, cFirst cues, cLast cues, cWords cues) `shouldBe` (2, 1, 3607, [ "hello", "there", "goodbye" ])
    it "reads an .ass by its Dialogue lines, without what is in braces" $ do
      let cues = readCues "x.ass" "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:03.50,Default,,0,0,0,,{\\an8}Hello, you\\Nthere\nDialogue: 0,0:10:00.00,0:10:02.00,Default,,0,0,0,,Bye\nComment: 0,0:20:00.00,0:20:02.00,Default,,0,0,0,,not said\n"
      (cCount cues, cFirst cues, cLast cues, cWords cues) `shouldBe` (2, 1, 602, [ "hello", "you", "there", "bye" ])
    it "reads UTF-16 with its mark, and UTF-8 with one" $ do
      cCount (readCues "x.srt" (decode (BS.pack [ 0xFF, 0xFE ] <> encodeUtf16LE (srtOf 600 english)))) `shouldBe` 40
      T.take 1 (decode (BS.pack [ 0xEF, 0xBB, 0xBF, 0x31 ])) `shouldBe` "1"
    it "knows which endings are text" $ map isText [ "a.srt", "a.en.ASS", "a.vtt", "a.sub", "a.idx", "a.sup" ] `shouldBe` [ True, True, True, False, False, False ]
  describe "a subtitle judged against its video" $ do
    it "finds nothing wrong with one that ends where the video does, or some minutes before" $ do
      judge 6000 "en" (cuesFor 6000 english) `shouldBe` []
      judge 6000 "en" (cuesFor 5400 english) `shouldBe` []
      -- the length of the video not known
      judge 0 "en" (cuesFor 5400 english) `shouldBe` []
    it "says when it runs past the end: it is for a longer cut" $ judge 6000 "en" (cuesFor 6600 english) `shouldBe` [ RunsPast 600 ]
    it "says when it stops far short: it is for a shorter cut or the first of two parts" $ do
      judge 6000 "en" (cuesFor 3000 english) `shouldBe` [ StopsShort 3000 ]
      -- a quarter of the video is allowed for, and never less than three minutes
      judge 6000 "en" (cuesFor 4500 english) `shouldBe` []
      judge 6000 "en" (cuesFor 4400 english) `shouldBe` [ StopsShort 1600 ]
      judge 1300 "en" (cuesFor 1125 english) `shouldBe` []
      judge 1300 "en" (cuesFor 900 english) `shouldBe` [ StopsShort 400 ]
      judge 300 "en" (cuesFor 125 english) `shouldBe` []
    it "says when it has next to nothing in it" $ judge 6000 "en" (readCues "x.srt" "1\n00:00:01,000 --> 00:00:02,000\nHello\n") `shouldBe` [ TooFew 1 ]
    it "tells the language of its words: by the commonest short words" $ do
      map (told . cWords . cuesFor 600) [ english, spanish, portuguese, french, german ] `shouldBe` map (Just . Tongue) [ "en", "es", "pt", "fr", "de" ]
      judge 600 "es" (cuesFor 600 english) `shouldBe` [ NotLanguage "en" ]
      judge 600 "en" (cuesFor 600 spanish) `shouldBe` [ NotLanguage "es" ]
      judge 600 "es" (cuesFor 600 spanish) `shouldBe` []
      judge 600 "pt" (cuesFor 600 spanish) `shouldBe` [ NotLanguage "es" ]
    it "tells it by its script where that is not Latin" $ do
      told (cWords (cuesFor 600 thai)) `shouldBe` Just (Script "thai")
      judge 600 "th" (cuesFor 600 thai) `shouldBe` []
      judge 600 "en" (cuesFor 600 thai) `shouldBe` [ NotLanguage "thai" ]
      judge 600 "th" (cuesFor 600 english) `shouldBe` [ NotLanguage "en" ]
      judge 600 "uk" (cuesFor 600 russian) `shouldBe` []
      judge 600 "ru" (cuesFor 600 russian) `shouldBe` []
    it "does not judge a language it cannot tell, or a file with too few words to say" $ do
      -- Swedish is not one of the seven told by their words
      judge 600 "sv" (cuesFor 600 english) `shouldBe` []
      told (take 59 (cWords (cuesFor 600 english))) `shouldBe` Nothing
      told (cWords (cuesFor 600 (english <> spanish <> french <> german))) `shouldBe` Nothing
    it "puts a reason in words" $ map why [ TooFew 3, RunsPast 600, StopsShort 1500, NotLanguage "es" ] `shouldBe` [ "has 3 cue(s)", "its last cue ends 10 min after the video does", "its last cue ends 25 min before the video does", "its words are es" ]
  describe "what the subtitle audit finds for a language" $ do
    let good = Just (cuesFor 6000 english)
        short = Just (cuesFor 3000 english)
        cand path proper lang cues = Cand path proper lang cues
    it "says inside when the video carries a stream of the language, under any of its names" $ do
      judged 6000 [ "eng", "spa" ] [] "en" `shouldBe` Found Inside Nothing "a stream of the video"
      judged 6000 [ "English" ] [] "en" `shouldBe` Found Inside Nothing "a stream of the video"
      fState (judged 6000 [ "eng" ] [] "th") `shouldBe` Missing
    it "says beside for a file named for the video and the language with nothing wrong, and for a picture subtitle, which is not read" $ do
      judged 6000 [] [ cand "/m/M.en.srt" True (Just "en") good ] "en" `shouldBe` Found Beside (Just "/m/M.en.srt") ""
      judged 6000 [] [ cand "/m/M.eng.sup" True (Just "en") Nothing ] "en" `shouldBe` Found Beside (Just "/m/M.eng.sup") "not text, so not read"
    it "says loose for a good one the player will not find: under another name, or with no language in its name" $ do
      judged 6000 [] [ cand "/m/Subs/2_English.srt" False (Just "en") good ] "en" `shouldBe` Found Loose (Just "/m/Subs/2_English.srt") "not named for the video"
      judged 6000 [] [ cand "/m/M.und.srt" True Nothing good ] "en" `shouldBe` Found Loose (Just "/m/M.und.srt") "its name does not say its language"
      judged 6000 [] [ cand "/m/Release.Name.srt" False Nothing good ] "en" `shouldBe` Found Loose (Just "/m/Release.Name.srt") "its name does not say its language"
      -- its words are English, so it is nothing for Spanish
      fState (judged 6000 [] [ cand "/m/M.und.srt" True Nothing good ] "es") `shouldBe` Missing
      -- a proper one wins over a loose one
      judged 6000 [] [ cand "/m/Subs/English.srt" False (Just "en") good, cand "/m/M.en.srt" True (Just "en") good ] "en" `shouldBe` Found Beside (Just "/m/M.en.srt") ""
    it "says wrong with why, unless another file of the language is right" $ do
      judged 6000 [] [ cand "/m/M.en.srt" True (Just "en") short ] "en" `shouldBe` Found Wrong (Just "/m/M.en.srt") "its last cue ends 50 min before the video does"
      judged 6000 [] [ cand "/m/M.es.srt" True (Just "es") good ] "es" `shouldBe` Found Wrong (Just "/m/M.es.srt") "its words are en"
      fState (judged 6000 [] [ cand "/m/M.en.srt" True (Just "en") short, cand "/m/M.en.hi.srt" True (Just "en") good ] "en") `shouldBe` Beside
    it "says missing with nothing there, or only another language" $ do
      judged 6000 [] [] "en" `shouldBe` Found Missing Nothing ""
      judged 6000 [] [ cand "/m/M.es.srt" True (Just "es") good ] "en" `shouldBe` Found Missing Nothing ""
  describe "the subtitles that came with a video" $ do
    let near name = Near ("/d/" <> T.unpack name) name Nothing False
        inSubs name = Near ("/d/Subs/" <> T.unpack name) name Nothing True
        under group name = Near ("/d/Subs/" <> T.unpack group <> "/" <> T.unpack name) name (Just group) True
        names = map nName
    it "are all of them for a movie alone in its folder" $
      names (own False "Movie.2019.1080p" "Movie.2019.1080p.mkv" [] [ near "Movie.2019.1080p.srt", near "Other.Release.Name.srt", inSubs "2_English.srt", inSubs "3_Spanish.srt" ])
        `shouldBe` [ "Movie.2019.1080p.srt", "Other.Release.Name.srt", "2_English.srt", "3_Spanish.srt" ]
    it "are the ones named for it where other videos lie beside it, as in a season's folder" $ do
      let season = [ near "Show.S01E01.1080p.srt", near "Show.S01E02.1080p.en.srt", near "show.s01e02.es.srt", near "Show - 1x02.th.srt", near "Featurette.srt", under "Show.S01E02.1080p" "2_English.srt", under "Show.S01E03.1080p" "2_English.srt", inSubs "English.srt" ]
      map nPath (own False "Show.S01" "Show.S01E02.1080p.mkv" [ "Show.S01E01.1080p.mkv", "Show.S01E03.1080p.mkv" ] season)
        `shouldBe` [ "/d/Show.S01E02.1080p.en.srt", "/d/show.s01e02.es.srt", "/d/Show - 1x02.th.srt", "/d/Subs/Show.S01E02.1080p/2_English.srt" ]
    it "are not every file left in a season's folder for the episode that is renamed last" $
      names (own False "Show.S01" "Show.S01E03.1080p.mkv" [] [ near "Show.S01E01.1080p.srt", near "Show.S01E03.1080p.srt", inSubs "English.srt" ]) `shouldBe` [ "Show.S01E03.1080p.srt" ]
    it "are all of them for one episode downloaded in a folder of its own" $
      names (own False "Show.S01E03.1080p.WEB" "Show.S01E03.1080p.WEB.mkv" [] [ inSubs "2_English.srt", inSubs "3_English.srt" ]) `shouldBe` [ "2_English.srt", "3_English.srt" ]
    it "are only the ones named for it in the queue's own top" $
      names (own True "Movies" "Movie.2019.mkv" [] [ near "Movie.2019.srt", near "Another.Film.srt" ]) `shouldBe` [ "Movie.2019.srt" ]
    it "say their language in their name: after the video's name, anywhere in a subs folder, or at the end" $ do
      let lang video n = namedLang video n
      map (lang "Movie.2019.mkv") [ near "Movie.2019.en.srt", near "Movie.2019.eng.forced.srt", near "Movie.2019.English.srt", near "Movie.2019.srt", near "Movie.2019.und.srt", near "Movie.2019.pt-BR.srt" ]
        `shouldBe` [ Just "en", Just "en", Just "en", Nothing, Nothing, Just "pt" ]
      map (lang "Movie.2019.mkv") [ inSubs "2_English.srt", inSubs "Spanish (Latin America).srt", inSubs "Thai.srt", inSubs "French.srt", inSubs "eng.srt", inSubs "25_Chinese.srt" ]
        `shouldBe` [ Just "en", Just "es", Just "th", Just "fr", Just "en", Just "zh" ]
      -- a release's own name, with no language at its end
      map (lang "movie.mkv") [ near "The.French.Connection.1971.BluRay.srt", near "It.2017.1080p.srt", near "No.Country.for.Old.Men.2007.srt", near "Da.5.Bloods.2020.srt", near "The.French.Connection.1971.fr.srt", near "It.2017.ita.srt" ]
        `shouldBe` [ Nothing, Nothing, Nothing, Nothing, Just "fr", Just "it" ]
      -- a two-letter word of the title is no language
      map (lang "It.2017.1080p.mkv") [ near "It.2017.1080p.srt", near "It.2017.1080p.en.srt" ] `shouldBe` [ Nothing, Just "en" ]
    it "say their language in their words when their name does not" $ do
      map (codeOf . told . cWords . cuesFor 600) [ english, spanish, thai, russian ] `shouldBe` [ Just "en", Just "es", Just "th", Nothing ]
      map forced [ near "M.en.forced.srt", near "M.en.srt", inSubs "English (Forced).srt" ] `shouldBe` [ True, False, True ]
  describe "subdl asked for the library" $ do
    it "asks for an episode by its show, season and number" $
      searchUrlTv "k" 95396 2 3 [ "en", "th" ] `shouldBe` "https://api.subdl.com/api/v1/subtitles?api_key=k&type=tv&subs_per_page=30&unpack=1&tmdb_id=95396&season_number=2&episode_number=3&languages=EN%2cTH"
    it "gives subdl's refusal as a reason, and not as nothing found" $ do
      unpacksFrom "{\"status\":false,\"error\":\"Invalid api key\"}" `shouldBe` Left "subdl said no: Invalid api key"
      unpacksFrom "{\"status\":false}" `shouldBe` Right []
    it "offers every file of a language in the order it would choose them, with the episode each is of" $ do
      let body = "{\"status\":true,\"subtitles\":[{\"url\":\"/s/1.zip\",\"unpack_files\":[{\"file_n_id\":\"f1\",\"name\":\"a.srt\",\"language\":\"EN\",\"format\":\"srt\",\"hi\":true,\"url\":\"/n/f1\",\"season\":2,\"episode\":3},{\"file_n_id\":\"f2\",\"name\":\"a.ass\",\"language\":\"en\",\"format\":\"ass\",\"url\":\"/n/f2\"},{\"file_n_id\":\"f3\",\"name\":\"b.srt\",\"language\":\"EN\",\"format\":\"SRT\",\"url\":\"/n/f3\",\"season\":2,\"episode\":4}]}]}"
      fmap (map uId . candidates "en") (unpacksFrom body) `shouldBe` Right [ "f3", "f1", "f2" ]
      fmap (map uEpisode) (unpacksFrom body) `shouldBe` Right [ Just 3, Nothing, Just 4 ]
  describe "a movie's copies against its runtime" $ do
    let hd = (1920, 1080, "hevc")
        sd = (720, 480, "mpeg4")
        copy key name seconds shape = Seen key name seconds False shape False
        verdicts expected = map snd . judgeGroup expected
    it "allows four minutes, or three percent of a long film" $ map tolerance [ 5400, 7200, 12000 ] `shouldBe` [ 240, 240, 360 ]
    it "says fits within that, and short or long outside it" $ do
      verdicts (Just 7200) [ copy "A" "M" 7200 hd, copy "B" "M" 7430 hd, copy "C" "M" 6970 hd, copy "D" "M" 7500 hd, copy "E" "M" 6000 hd, copy "F" "M" 4000 hd ]
        `shouldBe` [ Fits, Fits, Fits, Long, Short False, Short True ]
    it "says a cut when the name says which" $ do
      verdicts (Just 7200) [ copy "A" "M.1999.Directors.Cut.1080p" 8400 hd, copy "B" "M.1999.EXTENDED" 8000 hd, copy "C" "M.Theatrical" 7200 hd ] `shouldBe` [ Cut "Director's Cut", Cut "Extended Cut", Fits ]
      map cutNamed [ "M.Final.Cut.1982", "M.IMAX", "M.1999.1080p" ] `shouldBe` [ Just "Final Cut", Just "IMAX Edition", Nothing ]
    it "reads the part a name says it is" $
      map partNumber [ "M.cd1.avi", "M CD 2", "M.Disc1", "M - part 2", "M.pt3", "M.1of2", "M.1999.1080p", "M.Part.12", "Apollo 13", "dvdrip.M", "M.cd0" ] `shouldBe` [ Just 1, Just 2, Just 1, Just 2, Just 3, Just 1, Nothing, Nothing, Nothing, Nothing, Nothing ]
    it "takes short copies of one shape that add up for the parts of one movie, names or no names" $ do
      verdicts (Just 7200) [ copy "A" "M ~AA" 3500 sd, copy "B" "M ~BB" 3650 sd, copy "C" "M ~CC" 7190 hd ] `shouldBe` [ Part True, Part True, Fits ]
      -- three of them, and a fourth of another shape that is only short
      verdicts (Just 9000) [ copy "A" "M" 3000 sd, copy "B" "M" 3000 sd, copy "C" "M" 3010 sd, copy "D" "M" 3000 hd ] `shouldBe` [ Part True, Part True, Part True, Short True ]
      -- two that add up among three
      verdicts (Just 7200) [ copy "A" "M" 3600 sd, copy "B" "M" 3590 sd, copy "C" "M" 5000 sd ] `shouldBe` [ Part True, Part True, Short False ]
    it "says a part whose others are not there, by its name" $
      verdicts (Just 7200) [ copy "A" "M.cd1" 3500 sd ] `shouldBe` [ Part False ]
    it "does not take two short copies that do not add up for parts" $
      verdicts (Just 7200) [ copy "A" "M" 5000 sd, copy "B" "M" 5100 sd ] `shouldBe` [ Short False, Short False ]
    it "counts a folder that holds its parts as the whole it adds up to" $
      verdicts (Just 7200) [ Seen "A" "M.cd1" 7150 False sd True ] `shouldBe` [ Fits ]
    it "takes a copy at 25 frames a second as it plays or slowed to film speed, whichever is nearer" $ do
      -- a film sped up for PAL: 115 minutes on the disc, 120 in the cinema
      verdicts (Just 7200) [ Seen "A" "M" 6912 True sd False ] `shouldBe` [ Fits ]
      -- a film made at 25 frames a second fits as it plays
      verdicts (Just 7200) [ Seen "A" "M" 7200 True sd False ] `shouldBe` [ Fits ]
      -- and the same length at film's own rate does not
      verdicts (Just 7200) [ Seen "A" "M" 6700 False sd False ] `shouldBe` [ Short False ]
      map (round . compared 7200) [ Seen "A" "M" 6912 True sd False, Seen "B" "M" 7200 True sd False, Seen "C" "M" 6912 False sd False ] `shouldBe` [ 7207, 7200, 6912 :: Int ]
    it "does not lengthen a copy at 29.97 or 50 frames a second" $
      verdicts (Just 7200) [ Seen "A" "M" 7200 False hd False, Seen "B" "M" 7200 False sd False ] `shouldBe` [ Fits, Fits ]
    it "takes the movie's own title out of a name before a cut or a part is looked for in it" $ do
      map (cutNamed . withoutTitle [ "The Final Cut" ]) [ "The.Final.Cut.2004.1080p.BluRay", "The.Final.Cut.2004.Directors.Cut" ] `shouldBe` [ Nothing, Just "Director's Cut" ]
      cutNamed (withoutTitle [ "Blade Runner" ] "Blade.Runner.The.Final.Cut.1982.2160p") `shouldBe` Just "Final Cut"
      map (partNumber . withoutTitle [ "Harry Potter and the Deathly Hallows: Part 1", "" ]) [ "Harry.Potter.and.the.Deathly.Hallows.Part.1.2010.1080p.mkv", "Harry.Potter.and.the.Deathly.Hallows.Part.1.2010.cd2.avi" ] `shouldBe` [ Nothing, Just 2 ]
      withoutTitle [ "M", "M - Eine Stadt sucht einen M\246rder" ] "M.1931.Remastered.720p" `shouldBe` "1931 remastered 720p"
      withoutTitle [] "Some.Film_(1999)-cd1.avi" `shouldBe` "some film 1999 cd1 avi"
    it "gives the sets of parts, each in the order its names say" $ do
      let keys = map (map sKey)
          found = partSets (Just 7200) [ copy "B" "cd2" 3650 sd, copy "A" "cd1" 3500 sd, copy "C" "" 7190 hd ]
      (keys (pFit found), keys (pNamed found), map sKey (pSpare found)) `shouldBe` ([ [ "A", "B" ] ], [], [])
      -- the two discs of a longer cut: known by their names, and they do not fit
      let longer = partSets (Just 7200) [ copy "A" "disc 1" 4500 sd, copy "B" "disc 2" 4500 sd ]
      (keys (pFit longer), keys (pNamed longer)) `shouldBe` ([], [ [ "A", "B" ] ])
      -- three halves: two are one copy and the third is left over
      let three = partSets (Just 7200) [ copy "A" "" 3600 sd, copy "B" "" 3590 sd, copy "C" "" 3610 sd ]
      (keys (pFit three), map sKey (pSpare three)) `shouldBe` ([ [ "A", "B" ] ], [ "C" ])
      -- no runtime: the names alone, and two copies that name the same part are no set
      keys (pNamed (partSets Nothing [ copy "A" "cd1" 3600 sd, copy "B" "cd2" 3590 sd ])) `shouldBe` [ [ "A", "B" ] ]
      keys (pNamed (partSets Nothing [ copy "A" "cd1" 3600 sd, copy "B" "cd1" 3590 sd ])) `shouldBe` []
    it "says unknown with no runtime, and for a file with no length" $ do
      verdicts Nothing [ copy "A" "M" 7200 hd ] `shouldBe` [ Unknown "TMDB has no runtime for it" ]
      verdicts (Just 7200) [ copy "A" "M" 0 hd ] `shouldBe` [ Unknown "the file has no probe" ]
    it "puts each verdict in a word for the table" $ map (fst . verdictText) [ Fits, Cut "x", Part True, Part False, Short True, Long, Unknown "y" ] `shouldBe` [ "fits", "cut", "part", "part", "short", "long", "unknown" ]
