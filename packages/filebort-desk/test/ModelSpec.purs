-- | The page's rules, tried with no browser and no library: what
-- | `update` gives for what happens, and what the wire format reads and
-- | writes. Run in the build (default.nix). A case that fails throws,
-- | naming itself, and the build stops.
module ModelSpec (main) where

import Prelude

import Data.Array (length)
import Data.Either (Either(..))
import Data.Foldable (foldl)
import Data.Maybe (Maybe(..))
import Data.Tuple (fst, snd)
import Desk.Model (Action(..), Choice(..), Cmd(..), Col(..), Host(..), Sheet(..), State, Tab(..), initial, listKeys, marksOf, shared, update)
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
    (asked (snd (update (GotEdits 12 (desk "a.flac\tgenre\tHard Bop\tmusic\tapplied\t\\N\t\\N\nb.flac\tgenre\tHard Bop\tmusic\tasked\t\\N\t\\N\n")) batch)) == [ "AFTER 700" ])
  check "when a batch is done the list is asked for again"
    (length (asked (snd (update (GotEdits 12 (desk "a.flac\tgenre\tHard Bop\tmusic\tapplied\t\\N\t\\N\n")) batch))) == 4)
  check "a reply about another batch is left alone" (asked (snd (update (GotEdits 11 (desk "")) batch)) == [])

  -- Taking out.
  let review = after [ Go ReviewTab ] both
  check "review asks both doors what waits"
    (asked (snd (update (Go ReviewTab) both)) == [ "POST video/v1/pending ", "POST video/v1/marks kind\twrong\n", "POST video/v1/quarantined ", "POST music/v1/marks kind\twrong\n", "POST music/v1/quarantined " ])
  check "taking out first asks what would go" (asked (snd (update (AskTakeOut VideoDesk [ 3 ]) review)) == [ "POST video/v1/quarantine mark\t3\ndry\t1\n" ])
  let dry = fst (update (GotDry VideoDesk [ 3 ] (desk "3\t9\t/m/Heat (1995)\t/q/Movies/Heat (1995)\t\\N\n")) review)
  check "what would go is shown before anything moves"
    ( case dry.sheet of
        DrySheet d -> d.lines == [ "/m/Heat (1995)" ] && d.marks == [ 3 ]
        _ -> false
    )
  check "and only then is it moved" (asked (snd (update TakeOut dry)) == [ "POST video/v1/quarantine mark\t3\n" ])
  check "with no question on show nothing is moved" (asked (snd (update TakeOut review)) == [])
  log "filebort-desk: Model cases passed"
