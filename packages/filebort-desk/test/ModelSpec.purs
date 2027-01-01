-- | The page's rules, tried with no browser and no library: what
-- | `update` gives for what happens, and what the wire format reads and
-- | writes. Run in the build (default.nix). A case that fails throws,
-- | naming itself, and the build stops.
module ModelSpec (main) where

import Prelude

import Data.Array (length)
import Data.Array as Data.Array
import Data.Either (Either(..))
import Data.Foldable (foldl)
import Data.Maybe (Maybe(..))
import Data.Tuple (Tuple(..), fst, snd)
import Data.String (Pattern(..), contains)
import Data.String as Data.String
import Desk.Model (Action(..), Choice(..), Cmd(..), Col(..), Host(..), Pane(..), Sheet(..), State, Tab(..), chosenCount, chosenRow, colSaid, initial, listKeys, marksOf, selOf, shared, shownIn, update, windowFor)
import Desk.Wire (Rows, parse, render)
import Effect (Effect)
import Effect.Console (log)
import Effect.Exception (throw)

check :: String -> Boolean -> Effect Unit
check name held = if held then pure unit else throw ("ModelSpec: " <> name)

-- | What is asked of which door, as text, so a case can compare it.
asked :: Array Cmd -> Array String
asked = map case _ of
  Get host path _ -> "GET " <> door host <> path
  Post host path body _ -> "POST " <> door host <> path <> " " <> render body
  After ms _ -> "AFTER " <> show ms
  where
  door = case _ of
    MusicDesk -> "music"
    VideoDesk -> "video"
    Catalog -> "catalog"

-- | Every action in turn, keeping the state.
after :: Array Action -> State -> State
after actions s = foldl (\state action -> fst (update action state)) s actions

desk :: String -> Either String Rows
desk body = Right (parse body)

musicHere :: Either String Rows
musicHere = desk "library\tmusic\nedits\t1\nfields\ttitle\tgenre\nreasons\twrong_item\tother\nquarantine\t1\n"

videoHere :: Either String Rows
videoHere = desk "library\tvideo\nedits\t0\nassign\t0\nquarantine\t1\nreasons\twrong_item\tother\n"

track :: String -> String -> String -> String
track path audio genre = path <> "\t" <> audio <> "\tTitle\tArtist\t\\N\tAlbum\t1959\t\\N\t" <> genre <> "\t1\t1\t2000\tflac\t44100\t16\t2\t900\t1000\t1\t0\t\\N\t1\t3\n"

-- | A track's line whose result is said to hold so many rows.
trackOf :: Int -> String -> String -> String -> String
trackOf total path audio genre = path <> "\t" <> audio <> "\tTitle\tArtist\t\\N\tAlbum\t1959\t\\N\t" <> genre <> "\t1\t1\t2000\tflac\t44100\t16\t2\t900\t1000\t1\t0\t\\N\t1\t" <> show total <> "\n"

main :: Effect Unit
main = do
  -- The wire.
  check "a value with a tab, a newline and a backslash reads back as written"
    (parse (render [ [ Just "a\tb\nc\\d", Nothing, Just "" ] ]) == [ [ Just "a\tb\nc\\d", Nothing, Just "" ] ])
  check "an absent value is not the text \\N" (parse "\\N\t\\\\N\n" == [ [ Nothing, Just "\\N" ] ])

  -- The doors.
  let both = after [ GotDesk MusicDesk musicHere, GotDesk VideoDesk videoHere ] initial
  check "with both doors answering the page opens on music" (both.tab == MusicTab)
  let alone = after [ GotDesk MusicDesk (Left "refused"), GotDesk VideoDesk videoHere ] initial
  check "with only the movie and TV door answering the page opens on movies" (alone.tab == MoviesTab)
  check "nothing is listed until both doors have answered or failed"
    (asked (snd (update (GotDesk MusicDesk musicHere) initial)) == [])

  -- Narrowing.
  let narrowed = update (Pick Genre (Is "music")) both
  check "choosing a genre asks for the files of that genre, a file a row"
    ( asked (snd narrowed) ==
        [ "POST catalog/v1/values of\tgenre\n"
        , "POST catalog/v1/values of\tartist\ngenre\tmusic\n"
        , "POST catalog/v1/values of\talbum\ngenre\tmusic\n"
        , "POST catalog/v1/query genre\tmusic\nevery\t1\noffset\t0\nlimit\t200\n"
        ]
    )
  let without = update (Pick Genre Without) both
  check "choosing the files with no genre asks for them as such"
    (asked (snd without) == [ "POST catalog/v1/values of\tgenre\n", "POST catalog/v1/values of\tartist\nwithout\tgenre\n", "POST catalog/v1/values of\talbum\nwithout\tgenre\n", "POST catalog/v1/query without\tgenre\nevery\t1\noffset\t0\nlimit\t200\n" ])

  -- A reply to an older question is dropped.
  let listed = fst (update (GotTracks both.seq false (desk (track "a.flac" "s1" "music" <> track "b.flac" "s2" "music" <> track "c.flac" "s3" "Jazz"))) both)
  check "the rows that came are listed, with the whole result's size" (listKeys listed == [ "a.flac", "b.flac", "c.flac" ] && listed.trackTotal == 3)
  check "a reply to a question since asked again is dropped"
    (listKeys (fst (update (GotTracks (both.seq - 1) false (desk (track "z.flac" "s9" "x"))) listed)) == [ "a.flac", "b.flac", "c.flac" ])
  check "listing asks what is said of the sounds listed"
    (asked (snd (update (GotTracks both.seq false (desk (track "a.flac" "s1" "music"))) both)) == [ "POST music/v1/marked subject\ts1\n" ])

  -- Choosing.
  let one = after [ Toggle "a.flac" false ] listed
  let range = after [ Toggle "c.flac" true ] one
  check "a row is chosen and let go by the same press" ((after [ Toggle "a.flac" false ] one).picked == [])
  check "with shift every row since the last is chosen" (range.picked == [ "a.flac", "b.flac", "c.flac" ])
  check "what the chosen share in a field is shown, and nothing when they differ"
    (shared (after [ Toggle "b.flac" false ] one) "genre" == Just "music" && shared range "genre" == Nothing)

  -- Marks.
  check "a favorite is said of the sound, with what it is called"
    (asked (snd (update (Favorite true) one)) == [ "POST music/v1/mark kind\tfavorite\nby\tdesk\nsubject\ts1\tArtist - Title\n" ])
  check "nothing chosen, nothing marked" (asked (snd (update (Favorite true) listed)) == [])
  let marked = fst (update (GotMarksOn listed.seq (desk "s1\tfavorite\t\t7\ns3\tlabel\tlate\t8\n")) listed)
  check "a mark on a sound is shown on its row" (map _.id (marksOf marked "a.flac") == [ 7 ] && marksOf marked "b.flac" == [])
  let wrong = after [ OpenWrong, SetReason "other", TypeNote "hums" ] one
  check "what is wrong goes with its reason and its note"
    (asked (snd (update SayWrong wrong)) == [ "POST music/v1/mark kind\twrong\nvalue\tother\nnote\thums\nby\tdesk\nsubject\ts1\tArtist - Title\n" ])
  check "a label with no word is not said" (asked (snd (update SayLabel (after [ OpenLabel ] one))) == [])

  -- Edits.
  let typed = after [ Toggle "b.flac" false, TypeField "genre" "Hard Bop", TypeField "title" "Title" ] one
  check "only a box that was changed is written, to every chosen file"
    (asked (snd (update ApplyEdit typed)) == [ "POST music/v1/edit set\tgenre\tHard Bop\nfile\ta.flac\nfile\tb.flac\n" ])
  check "boxes left as they were write nothing" (asked (snd (update ApplyEdit (after [ TypeField "genre" "music" ] one))) == [])
  let batch = fst (update (GotBatch (desk "12\t2\t2\n")) (fst (update ApplyEdit typed)))
  check "a batch is watched while any of it is still asked"
    (asked (snd (update (GotEdits 12 (desk "sum\t2\t1\t0\t2\t0\n")) batch)) == [ "AFTER 700" ])
  check "when a batch is done the list is asked for again"
    (length (asked (snd (update (GotEdits 12 (desk "sum\t2\t2\t0\t2\t0\n")) batch))) == 4)
  check "a reply about another batch is left alone" (asked (snd (update (GotEdits 11 (desk "")) batch)) == [])

  -- The cursor (PageKeepsTheCursor).
  let sent = fst (update ApplyEdit typed)
  check "what was sent to be written is let go, so the next files can be chosen" (sent.picked == [] && sent.rev.panel /= typed.rev.panel)
  let next = after [ GotBatch (desk "12\t2\t2\n"), Toggle "c.flac" false, TypeField "genre" "Bebop" ] sent
  let watched = fst (update (GotEdits 12 (desk "sum\t2\t0\t0\t2\t0\n")) next)
  check "a batch being watched does not draw the boxes again" (watched.rev.panel == next.rev.panel && watched.rev.batch /= next.rev.batch)
  let finished = fst (update (GotEdits 12 (desk "sum\t2\t1\t1\t2\t0\nb.flac\tgenre\tHard Bop\tmusic\tfailed\tthe file is read only\t\\N\n")) next)
  check "a batch finishing keeps what has been chosen and typed since" (finished.picked == [ "c.flac" ] && finished.typed == next.typed && finished.rev.panel == next.rev.panel)
  check "a batch says in brief how far it is, and what was refused"
    (map (\b -> [ b.changes, b.written, b.refused, b.files ]) finished.batch == Just [ 2, 1, 1, 2 ] && map (map _.error <<< _.rows) finished.batch == Just [ "the file is read only" ] && map _.working finished.batch == Just false)
  check "how a batch is doing is asked for in brief" (asked (snd (update (PollBatch 12) batch)) == [ "POST music/v1/edits batch\t12\nbrief\t1\n" ])
  let relisted = fst (update (GotTracks finished.seq false (desk (track "a.flac" "s1" "Hard Bop" <> track "c.flac" "s3" "Jazz"))) finished)
  check "the list coming again does not draw the boxes again while what is chosen is still listed" (relisted.picked == [ "c.flac" ] && relisted.rev.panel == next.rev.panel)
  check "a chosen file the list no longer has is let go"
    ((fst (update (GotTracks finished.seq false (desk (track "a.flac" "s1" "Hard Bop"))) finished)).picked == [])
  check "marks arriving do not draw the boxes again" ((fst (update (GotMarksOn next.seq (desk "s3\tfavorite\t\t7\n")) next)).rev.panel == next.rev.panel)
  check "asking for more while rows are on their way asks for nothing" (asked (snd (update More (fst (update More listed)))) == [])

  -- One file by itself.
  let opened = fst (update (OpenFile "9") both)
  check "opening a file asks for it whole and for what is said of it"
    (asked (snd (update (OpenFile "9") both)) == [ "POST video/v1/file file\t9\n", "POST video/v1/marked subject\t9\n" ])
  let movie = "file\t9\tmovie\tMystery.Movie.2019.mkv\tin\t/q/in/Mystery.Movie.2019.mkv\tstaging\tMystery Movie\t2019\t6000\t1080\th264\t99\n"
  check "a desk that cannot assign is not asked to search"
    (asked (snd (update (GotFile "9" (desk movie)) opened)) == [])
  let able = after [ GotDesk MusicDesk musicHere, GotDesk VideoDesk (desk "library\tvideo\nassign\t1\n"), OpenFile "9" ] initial
  check "a waiting file with a title read from its name is looked for at once, with its year"
    (asked (snd (update (GotFile "9" (desk movie)) able)) == [ "POST video/v1/search kind\tmovie\nq\tMystery Movie\nyear\t2019\n" ])
  let shown = fst (update (GotFile "9" (desk movie)) able)
  check "an IMDB id is looked for as one" (asked (snd (update Find (fst (update (TypeFind " tt0113277 ") shown)))) == [ "POST video/v1/search kind\tmovie\nimdb\ttt0113277\n" ])
  check "an answer from TMDB does not draw the box the title was typed in again"
    ((fst (update (GotFound "9" (desk "777\tMystery Movie\t\t2019-05-01\t\t\n")) shown)).rev.detail == shown.rev.detail)
  check "a mark made with a file on show is on that file, at the movie and TV door"
    (asked (snd (update (Favorite true) shown)) == [ "POST video/v1/mark kind\tfavorite\nby\tdesk\nsubject\t9\tMystery.Movie.2019.mkv\n" ])
  check "a moment typed as minutes and seconds is a still at that thousandth" (map _.extra (after [ TypeAt "50:00", AddStill ] shown).detail == Just [ 500 ])
  let episode = "file\t11\tepisode\tsev finale.mkv\tSev\t/q/tv/Sev/sev finale.mkv\tstaging\t\\N\t\\N\t3000\t1080\th264\t12\n"
  let ep = after [ GotWaiting (desk "10\tSeverance.S02E03.mkv\tSev\tSeverance\t\\N\n11\tsev finale.mkv\tSev\t\\N\t\\N\n12\tother.mkv\tElse\t\\N\t\\N\n"), OpenFile "11", GotFile "11" (desk episode) ] able
  check "an episode is not assigned before its show is chosen" (asked (snd (update AssignEpisode ep)) == [])
  let withShow = after [ PickShow { tmdb: "10", title: "Severance", original: "", date: "2022-02-18", overview: "", poster: "" }, TypeSeason "2", TypeEpisodes "3, 4" ] ep
  check "an episode is assigned with its show, its season and every episode typed"
    (asked (snd (update AssignEpisode withShow)) == [ "POST video/v1/assign-episode file\t11\nshow\t10\nseason\t2\nepisode\t3\nepisode\t4\n" ])
  -- The gray area (KindIsThePersonsToSay).
  let asMovie = fst (update (SayKind "movie") (after [ TypeFind "Mini Series" ] ep))
  check "a file read as an episode can be said to be a movie, and TMDB is then searched for a movie"
    (asked (snd (update Find asMovie)) == [ "POST video/v1/search kind\tmovie\nq\tMini Series\n" ])
  check "and it is assigned as a movie by its TMDB number"
    (asked (snd (update AssignNumber (fst (update (TypeTmdb "777") asMovie)))) == [ "POST video/v1/assign file\t11\ntmdb\t777\n" ])
  check "a file read as a movie can be said to be an episode, and TMDB is then searched for a show"
    (asked (snd (update Find (fst (update (SayKind "episode") shown)))) == [ "POST video/v1/search kind\ttv\nq\tMystery Movie\n" ])
  check "saying the other kind puts away what TMDB answered for the first"
    (map (\x -> length x.found) (fst (update (SayKind "episode") (fst (update (GotFound "9" (desk "777\tMystery Movie\t\t2019-05-01\t\t\n")) shown)))).detail == Just 0)
  check "a show said for a folder is said for the waiting files of that folder and no others"
    (asked (snd (update AssignFolder withShow)) == [ "POST video/v1/assign-show show\t10\nfile\t10\nfile\t11\n" ])

  -- Said again from anywhere, the show for chosen files, the console.
  check "a number alone in the box is looked for as a TMDB number" (asked (snd (update Find (fst (update (TypeFind "949") shown)))) == [ "POST video/v1/search kind\tmovie\ntmdb\t949\n" ])
  let reviewing = after [ Go ReviewTab, GotWaiting (desk "10\ta.mkv\tSev\t\\N\t\\N\t\\N\t\\N\n11\tsev finale.mkv\tSev\t\\N\t\\N\t10\tSeverance\n12\tother.mkv\tElse\t\\N\t\\N\t\\N\t\\N\n") ] able
  check "a waiting file shows the show that was said for it" (map _.hintName reviewing.waiting == [ "", "Severance", "" ])
  let some = after [ Toggle "12" false, OpenFile "11", GotFile "11" (desk episode), PickShow { tmdb: "10", title: "Severance", original: "", date: "", overview: "", poster: "" } ] reviewing
  check "with files chosen under Review the show is said for those, and the one on show"
    (asked (snd (update AssignFolder some)) == [ "POST video/v1/assign-show show\t10\nfile\t12\nfile\t11\n" ])
  let told = fst (update (GotFolder (desk "12\t\\N\tno season and episode\n11\tSeverance S2 E4\t\\N\n")) some)
  check "each file's answer is a line in the console, and what was chosen is let go"
    (told.picked == [] && Data.Array.take 3 told.log == [ "1 placed. 1 keep the show as a hint and need their season and episode said.", "File 11: Severance S2 E4", "File 12: no season and episode" ])
  check "what the page says is kept, newest first" (Data.Array.take 1 (fst (update (Favorite true) (fst (update (Marked "Marked as a favorite." (desk "")) shown)))).log == [ "Marked as a favorite." ])
  check "the console opens and closes" ((fst (update ToggleConsole shown)).console && not (fst (update ToggleConsole (fst (update ToggleConsole shown)))).console)

  -- Lists that hold only what is in view (PageDrawsOnlyWhatIsSeen).
  check "a list at its top holds its first rows" (windowFor 30 20 30000 0.0 800.0 1200000.0 == { first: 0, count: 100 })
  check "a list scrolled down holds the rows in view and thirty either side, in steps of twenty"
    (windowFor 30 20 30000 40000.0 800.0 1200000.0 == { first: 960, count: 100 })
  check "a small scroll moves no window" (windowFor 30 20 30000 40200.0 800.0 1200000.0 == windowFor 30 20 30000 40000.0 800.0 1200000.0)
  check "taller rows, as on a phone, are fewer in view and the window is smaller" ((windowFor 30 20 30000 0.0 800.0 3000000.0).count == 88)
  check "a list with nothing in it has a window all the same" ((windowFor 30 20 0 0.0 0.0 0.0).first == 0)
  let scrolled = fst (update (Scrolled RowsPane 40.0 80.0 120.0) listed)
  check "scrolling on inside one window leaves the window as it is" ((fst (update (Scrolled RowsPane 41.0 80.0 120.0) scrolled)).wins == scrolled.wins && scrolled.rev == listed.rev)
  let many = fst (update (GotTracks both.seq false (desk (track "a.flac" "s1" "music" <> "b.flac\ts2\tT\tA\t\\N\tAl\t1959\t\\N\tJazz\t1\t1\t2000\tflac\t44100\t16\t2\t900\t1000\t1\t0\t\\N\t1\t900\n"))) both)
  check "near the end of what has come, more is asked for by itself"
    (asked (snd (update (Scrolled RowsPane 0.0 80.0 80.0) many)) == [ "POST catalog/v1/query every\t1\noffset\t2\nlimit\t200\n" ])
  check "with everything here, nothing more is asked for" (asked (snd (update (Scrolled RowsPane 0.0 80.0 80.0) listed)) == [])
  let more = fst (update (GotTracks many.seq true (desk (track "c.flac" "s3" "Jazz"))) (fst (update More many)))
  check "more rows arriving leave the list where it was scrolled" (more.rev.rows == many.rev.rows && more.rev.win /= many.rev.win && length more.tracks == 3)
  let genres = fst (update (GotValues Genre both.seq (desk "Jazz\t2\nmusic\t5\n")) both)
  check "a column that holds what it held is not drawn again"
    ((fst (update (GotValues Genre genres.seq (desk "Jazz\t2\nmusic\t5\n")) genres)).rev.genre == genres.rev.genre)
  check "a column that holds something else is drawn again from its top"
    ((fst (update (GotValues Genre genres.seq (desk "Jazz\t3\n")) genres)).rev.genre /= genres.rev.genre)
  check "choosing a value changes how it looks and does not draw its column again"
    ((fst (update (Pick Genre (Is "Jazz")) genres)).rev.genre == genres.rev.genre && (fst (update (Pick Genre (Is "Jazz")) genres)).rev.sel /= genres.rev.sel)
  check "the list coming again after a batch stays where it was scrolled" (relisted.rev.rows == finished.rev.rows)
  let typedQ = update (TypeQ "mi") both
  check "typing in Find waits" (asked (snd typedQ) == [ "AFTER 350" ])
  check "when the typing has stopped the list is asked for again"
    (length (asked (snd (update (Paused (fst typedQ).typing) (fst typedQ)))) == 4)
  check "a letter typed since then puts that off" (asked (snd (update (Paused (fst typedQ).typing) (fst (update (TypeQ "mil") (fst typedQ))))) == [])

  -- Taking out.
  let review = after [ Go ReviewTab ] both
  check "review asks both doors what waits"
    (asked (snd (update (Go ReviewTab) both)) == [ "POST video/v1/pending ", "POST video/v1/pending-episodes ", "POST video/v1/marks kind\twrong\n", "POST video/v1/quarantined ", "POST video/v1/discarded ", "POST music/v1/marks kind\twrong\n", "POST music/v1/quarantined " ])
  check "taking out first asks what would go" (asked (snd (update (AskTakeOut VideoDesk [ 3 ]) review)) == [ "POST video/v1/quarantine mark\t3\ndry\t1\n" ])
  let dry = fst (update (GotDry VideoDesk [ 3 ] (desk "3\t9\t/m/Heat (1995)\t/q/Movies/Heat (1995)\t\\N\n")) review)
  check "what would go is shown before anything moves"
    ( case dry.sheet of
        DrySheet d -> d.lines == [ "/m/Heat (1995)" ] && d.marks == [ 3 ]
        _ -> false
    )
  check "and only then is it moved" (asked (snd (update TakeOut dry)) == [ "POST video/v1/quarantine mark\t3\n" ])
  check "with no question on show nothing is moved" (asked (snd (update TakeOut review)) == [])

  -- A title's subtitles and pictures, in its file's view.
  let
    kept =
      "file\t4\tmovie\tNo Runtime (2010).mkv\tNo Runtime (2010)\t/lib/No Runtime (2010)/No Runtime (2010).mkv\tlibrary\tNo Runtime\t2010\t5000\t1080\th264\t99\n"
        <> "movie\t9004\tNo Runtime\t2010\tnfo\t100\n"
        <> "sub\tinside\ten\ta stream of the video\t\t\n"
        <> "sub\tloose\tes\tSubs/3_Spanish.srt\t/lib/No Runtime (2010)/Subs/3_Spanish.srt\ta player does not look for it under this name\n"
        <> "sub\twrong\tth\tNo Runtime (2010).th.srt\t/lib/No Runtime (2010)/No Runtime (2010).th.srt\tits words are en\n"
        <> "art\tposter\t1\nart\tfanart\t0\nart\tlogo\t0\n"
        <> "want\ten\nwant\tes\nwant\tth\n"
    cared = after [ OpenFile "4", GotFile "4" (desk kept) ] able
    file4 = cared.detail >>= _.file
  check "a file's view has its subtitles, its title's pictures and the languages wanted"
    ( map (\f -> map _.kind f.subs) file4 == Just [ "inside", "loose", "wrong" ]
        && map (\f -> map _.lang f.subs) file4 == Just [ "en", "es", "th" ]
        && map (\f -> map _.there f.pics) file4 == Just [ true, false, false ]
        && map _.wants file4 == Just [ "en", "es", "th" ]
    )
  check "naming a subtitle for a language says which file, which subtitle and which language"
    (asked (snd (update (SubName "/lib/No Runtime (2010)/Subs/3_Spanish.srt" "es") cared)) == [ "POST video/v1/sub-name file\t4\npath\t/lib/No Runtime (2010)/Subs/3_Spanish.srt\nlang\tes\n" ])
  check "putting a subtitle aside says which"
    (asked (snd (update (SubOut "/lib/No Runtime (2010)/No Runtime (2010).th.srt") cared)) == [ "POST video/v1/sub-out file\t4\npath\t/lib/No Runtime (2010)/No Runtime (2010).th.srt\n" ])
  check "asking subdl gives a line for each language" (asked (snd (update (SubFetch [ "es", "th" ]) cared)) == [ "POST video/v1/sub-fetch file\t4\nlang\tes\nlang\tth\n" ])
  check "asking subdl for no language asks nothing" (asked (snd (update (SubFetch []) cared)) == [])
  let answer7 = update (Told "Named." (desk "  movie tt1  th  No Runtime\n    SUB th -> /lib/x.th.srt\n")) cared
  check "what the desk answers is said as it came, and the file is looked at again"
    ((fst answer7).said == "movie tt1  th  No Runtime  \x00b7  SUB th -> /lib/x.th.srt" && Data.Array.elem "POST video/v1/file file\t4\n" (asked (snd answer7)))
  check "an answer with nothing in it says what was done" ((fst (update (Told "Named." (desk "")) cared)).said == "Named.")
  check "a refusal is said as one" ((fst (update (Told "Named." (Left "400: that is not a subtitle of this video")) cared)).said /= "Named.")
  check "asking for TMDB's pictures says which file and which kind" (asked (snd (update (ArtOffers "poster") cared)) == [ "POST video/v1/art-offers file\t4\nkind\tposter\n" ])
  let offered = fst (update (GotOffers "4" "poster" (desk "/a.jpg\t2000\t3000\ten\n/b.jpg\t1000\t1500\t\n")) cared)
  check "TMDB's pictures are shown for choosing"
    (map (\d -> Tuple d.offerKind (map _.path d.offers)) offered.detail == Just (Tuple "poster" [ "/a.jpg", "/b.jpg" ]) && offered.rev.detail /= cared.rev.detail)
  check "pictures for another file that was open are dropped" ((fst (update (GotOffers "9" "poster" (desk "/a.jpg\t1\t1\t\n")) cared)).detail == cared.detail)
  check "asking again for the kind on show puts them away" (map _.offerKind (fst (update (ArtOffers "poster") offered)).detail == Just "" && asked (snd (update (ArtOffers "poster") offered)) == [])
  let chose = update (ArtSet "poster" "/a.jpg") offered
  check "choosing one says which file, kind and picture, and puts the rest away"
    (asked (snd chose) == [ "POST video/v1/art-set file\t4\nkind\tposter\npath\t/a.jpg\n" ] && map _.offers (fst chose).detail == Just [])
  check "a file is sent through the renamer again by its id alone" (asked (snd (update Again cared)) == [ "POST video/v1/again file\t4\n" ])
  check "none of these is asked with no file on show" (asked (snd (update Again both)) == [] && asked (snd (update (SubFetch [ "en" ]) both)) == [] && asked (snd (update (ArtOffers "poster") both)) == [])
  -- filebort-desk.allium, ShowsAreWhereTheyWereLeft and PicturesAreKeptByTheBrowser
  let twoShows = desk "12\tChernobyl\t2019\t5\t1\t5\t40\n13\tDark\t2017\t26\t3\t26\t41\n"
  let tv = fst (update (Go TvTab) both)
  let showsIn = fst (update (GotShows tv.seq twoShows) tv)
  let down = fst (update (Scrolled RowsPane 5000.0 800.0 40000.0) showsIn)
  let inAShow = case Data.Array.head down.shows of
        Nothing -> down
        Just aShow -> let within = fst (update (OpenShow aShow) down) in fst (update (GotEpisodes within.seq (desk "")) within)
  let closing = fst (update CloseShow inAShow)
  let back = fst (update (GotShows closing.seq twoShows) closing)
  let elsewhere = fst (update (Go MoviesTab) inAShow)
  let returned = fst (update (Go TvTab) elsewhere)
  let again7 = fst (update (GotShows returned.seq twoShows) returned)
  check "a new list of shows starts at its top" (showsIn.resume == 0.0 && showsIn.rowsAt == 0.0)
  check "a list says where it is scrolled to" (down.rowsAt == 5000.0)
  check "a show's episodes start at their top" (inAShow.resume == 0.0 && inAShow.open /= Nothing)
  check "back from a show, the list of shows is where it was left, with its rows there"
    (back.resume == 5000.0 && back.rowsAt == 5000.0 && back.wins.rows == down.wins.rows && back.left == Nothing && back.rev.rows /= inAShow.rev.rows)
  check "after another tab, the list of shows starts at its top" (again7.resume == 0.0 && again7.left == Nothing)
  check "a picture set from the page is asked for again, and one that was refused is not"
    ((fst (update (ArtDone (desk "ok\n")) cared)).art == cared.art + 1 && (fst (update (ArtDone (Left "400: no")) cared)).art == cared.art)
  -- filebort-desk.allium, ColumnsHoldSeveralChoices and ColumnIsSearched
  let cols = after
        [ GotValues Genre both.seq (desk "\\N\t4\nHip Hop\t9\nhip-hop\t3\nJazz\t7\nRap\t5\nrap\t2\n")
        , GotValues Artist both.seq (desk "Ahmad Jamal\t7\nMF DOOM\t12\n")
        ]
        both
  let two = after [ Pick Genre (Is "Rap"), PickAlso Genre (Is "rap") ] cols
  check "a second value is added to a column's choice, and the files of either are asked for"
    ( (selOf Genre two).picked == [ Is "Rap", Is "rap" ]
        && asked (snd (update (PickAlso Genre (Is "rap")) (after [ Pick Genre (Is "Rap") ] cols))) ==
          [ "POST catalog/v1/values of\tgenre\n"
          , "POST catalog/v1/values of\tartist\ngenre\tRap\ngenre\trap\n"
          , "POST catalog/v1/values of\talbum\ngenre\tRap\ngenre\trap\n"
          , "POST catalog/v1/query genre\tRap\ngenre\trap\nevery\t1\noffset\t0\nlimit\t200\n"
          ]
    )
  check "the same click again takes the value out" ((selOf Genre (after [ PickAlso Genre (Is "rap") ] two)).picked == [ Is "Rap" ])
  check "a plain click makes a value the column's only choice" ((selOf Genre (after [ Pick Genre (Is "Jazz") ] two)).picked == [ Is "Jazz" ])
  check "the All row lets go of all a column has chosen" ((selOf Genre (after [ Pick Genre Any ] two)).picked == [])
  check "a click with shift takes every value shown from the last one clicked"
    ((selOf Genre (after [ Pick Genre (Is "Hip Hop"), PickTo Genre (Is "Jazz") false ] cols)).picked == [ Is "Hip Hop", Is "hip-hop", Is "Jazz" ])
  check "a run taken with ctrl as well is added to what is chosen"
    ((selOf Genre (after [ Pick Genre (Is "Rap"), PickAlso Genre (Is "Hip Hop"), PickTo Genre (Is "hip-hop") true ] cols)).picked == [ Is "Rap", Is "Hip Hop", Is "hip-hop" ])
  check "the files whose tag says nothing are a value like another, chosen beside the rest"
    (asked (snd (update (PickAlso Genre Without) (after [ Pick Genre (Is "Rap") ] cols)))
        == [ "POST catalog/v1/values of\tgenre\n", "POST catalog/v1/values of\tartist\ngenre\tRap\nwithout\tgenre\n", "POST catalog/v1/values of\talbum\ngenre\tRap\nwithout\tgenre\n", "POST catalog/v1/query genre\tRap\nwithout\tgenre\nevery\t1\noffset\t0\nlimit\t200\n" ])
  let withArtist = after [ Pick Artist (Is "MF DOOM"), Pick Genre (Is "Rap") ] cols
  check "a choice in one column leaves another column's choice as it is"
    ((selOf Artist withArtist).picked == [ Is "MF DOOM" ] && (selOf Artist (after [ Pick Genre Any ] withArtist)).picked == [ Is "MF DOOM" ])
  check "a column that comes again is drawn at its first chosen row"
    (chosenRow Artist (after [ Pick Genre Any ] withArtist) == 2 && chosenRow Genre cols == 0
        && (fst (update (GotValues Artist withArtist.seq (desk (Data.String.joinWith "" (map (\i -> "A" <> show (1000 + i) <> "\t1\n") (Data.Array.range 1 400)) <> "MF DOOM\t12\n"))) withArtist)).wins.artist == { first: 360, count: 80 })
  let dropped = update (GotValues Artist withArtist.seq (desk "Ahmad Jamal\t7\n")) withArtist
  check "a value chosen in a column that the column no longer holds is let go, and the list asked for again"
    ((selOf Artist (fst dropped)).picked == [] && (fst dropped).seq /= withArtist.seq && length (asked (snd dropped)) == 4)
  let searched = update (TypeCol Genre " HIP ") cols
  check "a column's own box narrows what the column shows, without case, and asks for nothing"
    (map _.value (shownIn Genre (fst searched)) == [ Just "Hip Hop", Just "hip-hop" ] && asked (snd searched) == [] && (fst searched).rev.genre /= cols.rev.genre && (fst searched).seq == cols.seq)
  check "the box narrows no other column and nothing that is chosen"
    (length (shownIn Artist (fst searched)) == 2 && (selOf Genre (after [ Pick Genre (Is "Jazz"), TypeCol Genre "hip" ] cols)).picked == [ Is "Jazz" ])
  check "every value the box shows is added to what is chosen"
    ((selOf Genre (after [ Pick Genre (Is "Rap"), TypeCol Genre "hip", PickShown Genre ] cols)).picked == [ Is "Rap", Is "Hip Hop", Is "hip-hop" ])
  check "a shift click takes the run as the column shows it"
    ((selOf Genre (after [ TypeCol Genre "p", Pick Genre (Is "hip-hop"), PickTo Genre (Is "rap") false ] cols)).picked == [ Is "hip-hop", Is "Rap", Is "rap" ])
  check "the head of a column says how many it holds, how many are chosen and how many are shown"
    (colSaid Genre cols == "6" && colSaid Genre two == "2 of 6" && colSaid Genre (after [ TypeCol Genre "hip" ] two) == "2 of 6 \x00b7 2 shown, 2 chosen not shown")
  let cleared = update (ClearCol Genre) (after [ TypeCol Genre "hip" ] two)
  check "a column's clear lets go of its choice, empties its box and asks for the list again"
    ((selOf Genre (fst cleared)).picked == [] && (selOf Genre (fst cleared)).find == "" && (fst cleared).rev.box /= two.rev.box && length (asked (snd cleared)) == 4)

  -- filebort-desk.allium, WholeListIsChosen
  let long = fst (update (GotTracks two.seq false (desk (trackOf 5000 "a.flac" "s1" "Rap" <> trackOf 5000 "b.flac" "s2" "rap"))) two)
  let whole = after [ ChooseAll ] long
  check "All takes the list itself when not all of it is in the page" (whole.everything && whole.picked == [] && chosenCount whole == 5000)
  check "All takes the rows themselves when they are all in the page" (not (after [ ChooseAll ] listed).everything && (after [ ChooseAll ] listed).picked == [ "a.flac", "b.flac", "c.flac" ])
  check "with the list itself chosen no box says what the files share" (shared whole "genre" == Nothing)
  check "with the list itself chosen, marks are put on nothing" (asked (snd (update (Favorite true) whole)) == [])
  let asking = update ApplyEdit (after [ TypeField "genre" "Rap", TypeField "title" "" ] whole)
  check "writing to a whole list asks first, and sends nothing"
    ( asked (snd asking) == [] && case (fst asking).sheet of
        EverySheet e -> e.sets == [ Tuple "genre" "Rap" ] && e.files == 5000 && e.by == [ "Genre: Rap, rap" ]
        _ -> false
    )
  check "yes sends the fields and what narrows the list, and no path"
    (asked (snd (update WriteAll (fst asking))) == [ "POST music/v1/edit set\tgenre\tRap\nall\t1\ngenre\tRap\ngenre\trap\n" ])
  check "after yes the list itself is let go and the batch is of all its files"
    (not (fst (update WriteAll (fst asking))).everything && map _.asked (fst (update WriteAll (fst asking))).batch == Just 5000)
  check "a batch being written can be stopped, and one that is done cannot"
    (asked (snd (update StopBatch batch)) == [ "POST music/v1/stop batch\t12\n" ] && asked (snd (update StopBatch finished)) == [])
  check "a large batch is asked after every two seconds"
    (asked (snd (update (GotEdits 12 (desk "sum\t5000\t10\t0\t5000\t0\n")) (fst (update (GotBatch (desk "12\t5000\t5000\n")) (fst (update WriteAll (fst asking))))))) == [ "AFTER 2000" ])
  let unbound = fst (update (GotTracks both.seq false (desk (trackOf 90000 "a.flac" "s1" "Rap"))) both)
  check "a whole list that nothing narrows is not written to"
    (case (fst (update ApplyEdit (after [ ChooseAll, TypeField "genre" "Rap" ] unbound))).sheet of
        NoSheet -> true
        _ -> false)
  check "a row chosen by hand lets the list itself go" (not (after [ Toggle "a.flac" false ] whole).everything && (after [ Toggle "a.flac" false ] whole).picked == [ "a.flac" ])
  check "anything that changes what the list holds lets the list itself go" (not (after [ Pick Genre (Is "Jazz") ] whole).everything && not (after [ TypeQ "x", Search ] whole).everything)
  check "more rows coming leave the list itself chosen"
    ((fst (update (GotTracks whole.seq true (desk (trackOf 5000 "c.flac" "s3" "Rap"))) whole)).everything)

  -- filebort-desk.allium, FileIsThrownAway
  let films = fst (update (Go MoviesTab) both)
  let filmsIn = fst (update (GotMovies films.seq false (desk "7\t603\tThe Matrix\t1999\tlibrary\t/lib/The Matrix/m.mkv\t1080\thevc\t900\tm.mkv\t\\N\t\\N\t\\N\t2\n8\t78\tBlade Runner\t1982\tlibrary\t/lib/Blade Runner/sample.mkv\t480\th264\t40\tsample.mkv\t\\N\t\\N\t\\N\t2\n")) films)
  let lookedAt = fst (update (OpenFile "8") filmsIn)
  check "what would go is asked before anything is thrown away"
    (asked (snd (update (AskDiscard [ "8" ]) lookedAt)) == [ "POST video/v1/discard file\t8\ndry\t1\n" ])
  let sheeted = fst (update (GotDiscard [ "8" ] (desk "8\tmovie\t/lib/Blade Runner\t/q/.trash/2027-01-01/Blade Runner\t\\N\n")) lookedAt)
  check "the page says what would go and where"
    (case sheeted.sheet of
        ThrowSheet t -> t.files == [ "8" ] && t.lines == [ "/lib/Blade Runner  \x2192  /q/.trash/2027-01-01/Blade Runner" ]
        _ -> false)
  check "yes throws it away" (asked (snd (update Discard sheeted)) == [ "POST video/v1/discard file\t8\n" ])
  let thrown = update (Discarded (desk "8\tmovie\t/lib/Blade Runner\t/q/.trash/2027-01-01/Blade Runner\t\\N\n")) (fst (update Discard sheeted))
  check "what was thrown away is gone from the list and its view is closed, and the list is not asked for again"
    (map _.id (fst thrown).movies == [ "7" ] && (fst thrown).movieTotal == 1 && (fst thrown).detail == Nothing && (fst thrown).rev.rows == sheeted.rev.rows)
  check "what was thrown away is said, and what was not on disk is not said to be in the trash"
    ((fst thrown).said == "1 file is out of the database, and in the trash."
        && (fst (update (Discarded (desk "8\tmovie\t/lib/a\t/q/.trash/d/a\t\\N\n9\tmovie\t/lib/b\tit is not on disk any more; only the database forgets it\t\\N\n")) sheeted)).said == "2 files are out of the database. 1 went to the trash: the rest were not on disk any more.")
  check "what stayed is said with its reason"
    (contains (Pattern "stayed: the quarantine folder") (fst (update (Discarded (desk "8\tmovie\t/lib/Blade Runner\t\\N\tthe quarantine folder is on another file system\n")) sheeted)).said
        && map _.id (fst (update (Discarded (desk "8\tmovie\t/lib/Blade Runner\t\\N\tthe quarantine folder is on another file system\n")) sheeted)).movies == [ "7", "8" ])
  check "what is in the trash is said under Review"
    ((fst (update (GotTrash (desk "3\t4100000000\n")) both)).trashFiles == 3 && (fst (update (GotTrash (desk "3\t4100000000\n")) both)).trashBytes == "4100000000")
  log "filebort-desk: Model cases passed"
