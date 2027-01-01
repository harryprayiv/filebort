-- | Everything the page knows and every way it changes. `update` is the
-- | whole behaviour of the page: it takes what happened and what was,
-- | and gives what is and what to ask a door for next. Nothing here
-- | touches a browser, so it can be read, and tested, by itself.
module Desk.Model
  ( Action(..)
  , Batch
  , Detail
  , Subtitle
  , Picture
  , Shot
  , FileInfo
  , Found
  , Waiting
  , Win
  , Caps
  , Choice(..)
  , Cmd(..)
  , Col(..)
  , EditRow
  , Episode
  , Held
  , Host(..)
  , Known(..)
  , MarkOn
  , MarkRow
  , Movie
  , Offer
  , Pane(..)
  , Pending
  , Sel
  , Series
  , Sheet(..)
  , State
  , Tab(..)
  , Track
  , Val
  , caps
  , chosenCount
  , chosenRow
  , choiceOf
  , colSaid
  , heldIn
  , initial
  , listKeys
  , marksOf
  , pageSize
  , selOf
  , shared
  , shownIn
  , stillsAt
  , update
  , windowFor
  ) where

import Prelude

import Data.Array (all, catMaybes, drop, elem, filter, find, findIndex, index, length, nub, null, reverse, slice, sort, take)
import Data.Int (ceil, floor, toNumber)
import Data.Int as Int
import Data.String (Pattern(..), Replacement(..), contains, joinWith, replaceAll, split, toLower, trim)
import Data.String as String
import Data.String.CodeUnits (toCharArray)
import Data.Either (Either(..))
import Data.Maybe (Maybe(..), fromMaybe, isJust)
import Data.Tuple (Tuple(..), fst, snd)
import Desk.Wire (Rows, cell, whole)

-- | The music library's desk, the movie and TV library's desk, and the
-- | catalog's read-only api, which is where the music library is listed.
data Host = MusicDesk | VideoDesk | Catalog

derive instance Eq Host

data Cmd
  = Get Host String (Either String Rows -> Action)
  | Post Host String Rows (Either String Rows -> Action)
  | After Int Action

-- | What a door said it is and can do (GET /v1/desk).
type Caps =
  { edits :: Boolean
  , assign :: Boolean
  , quarantine :: Boolean
  , fields :: Array String
  , reasons :: Array String
  }

data Known = Asking | Away String | Here Caps

data Tab = MusicTab | MoviesTab | TvTab | ReviewTab

derive instance Eq Tab

data Col = Genre | Artist | Album

derive instance Eq Col

-- | A list with a scroll of its own: the three columns and the rows.
data Pane = GenrePane | ArtistPane | AlbumPane | RowsPane

derive instance Eq Pane

-- | The rows of a list that are in the page: from `first`, `count` of
-- | them. The rest are stood for by two spacers.
type Win = { first :: Int, count :: Int }

-- | The window at the start of a list.
atStart :: Win
atStart = { first: 0, count: 80 }

-- | Which rows to hold for a list of `total` rows of one height,
-- | scrolled to `at` of its `full` height with `seen` of it in view:
-- | the rows in view and `over` either side. The window moves `stride`
-- | rows at a time, so a small scroll draws nothing again. How tall a
-- | row is, is not asked: it is the list's height over its rows, so the
-- | stylesheet is free to make rows taller on a phone.
windowFor :: Int -> Int -> Int -> Number -> Number -> Number -> Win
windowFor over stride total at seen full
  | total <= 0 || full <= 0.0 = { first: 0, count: 2 * over + stride + 20 }
  | otherwise =
      let
        pitch = full / toNumber total
        firstSeen = floor (at / pitch)
      in
        { first: max 0 (((firstSeen - over) / stride) * stride), count: ceil (seen / pitch) + 2 * over + stride }

-- | One row of a column: the All row, the files whose tag says
-- | nothing, or one value.
data Choice = Any | Without | Is String

derive instance Eq Choice
derive instance Ord Choice

-- | What a column has chosen (filebort-desk.allium,
-- | ColumnsHoldSeveralChoices). The model is nixtune's column browser.
-- |
-- |   picked   the rows chosen, never Any. None chosen is All.
-- |   anchor   the last row clicked without shift, which a shift click
-- |            takes a run from
-- |   find     what is typed in the column's own box. It narrows what
-- |            the column shows and nothing else.
type Sel = { picked :: Array Choice, anchor :: Maybe Choice, find :: String }

nothingChosen :: Sel
nothingChosen = { picked: [], anchor: Nothing, find: "" }

-- | The most values a column is sent (the api's maxPage). A column that
-- | came with this many may have been cut short.
valueCap :: Int
valueCap = 4000

type Val = { value :: Maybe String, count :: Int }

type Track =
  { path :: String
  , audio :: String
  , title :: String
  , artist :: String
  , albumArtist :: String
  , album :: String
  , date :: String
  , originalDate :: String
  , genre :: String
  , disc :: String
  , track :: String
  , composer :: String
  , ms :: Int
  , codec :: String
  }

type Movie =
  { id :: String
  , tmdb :: String
  , title :: String
  , year :: String
  , stage :: String
  , path :: String
  , height :: String
  , codec :: String
  , bytes :: String
  , source :: String
  }

-- | A show. `file` is one of its files, which is how its picture is asked for.
type Series = { id :: String, name :: String, year :: String, episodes :: Int, seasons :: Int, files :: Int, file :: String }

type Episode =
  { id :: String
  , season :: Int
  , episode :: Int
  , title :: String
  , stage :: String
  , path :: String
  , height :: String
  , codec :: String
  }

-- | An open mark on something in the list.
type MarkOn = { subject :: String, kind :: String, value :: String, id :: Int }

type MarkRow =
  { id :: Int
  , subject :: String
  , value :: String
  , note :: String
  , seenAs :: String
  , by :: String
  }

type Offer = { tmdb :: String, title :: String, year :: String, score :: String }

type Pending = { id :: String, name :: String, folder :: String, title :: String, year :: String, offers :: Array Offer }

-- | Something held out of a library. `file` is the file's id at the movie
-- | and TV door, by which it is opened to be said again.
type Held = { id :: Int, file :: String, was :: String, state :: String, error :: String }

type EditRow = { path :: String, field :: String, value :: String, was :: String, state :: String, error :: String, movedTo :: String }

-- | A batch of edits as the music desk says it in brief: how many files
-- | it took of how many were asked, the changes asked, written and
-- | refused, the files they are in and how many of those moved, and the
-- | refused changes themselves (at most two hundred).
type Batch = { id :: Int, took :: Int, asked :: Int, changes :: Int, written :: Int, refused :: Int, files :: Int, moved :: Int, rows :: Array EditRow, working :: Boolean }

-- | One file of the movie and TV library, whole (POST /v1/file).
type FileInfo =
  { kind :: String
  , name :: String
  , folder :: String
  , path :: String
  , stage :: String
  , readTitle :: String
  , readYear :: String
  , seconds :: Int
  , height :: String
  , codec :: String
  , bytes :: String
  , matched :: Array String
  -- What a person can see to for this file (the video desk's
  -- /v1/file): its subtitles, its title's pictures, and the languages
  -- subtitles are wanted in.
  , subs :: Array Subtitle
  , pics :: Array Picture
  , wants :: Array String
  }

-- | One subtitle of a video: a stream inside it, or a file of its own.
-- `kind` is inside, beside, loose, wrong, forced or unknown, and
-- `path` is empty for a stream.
type Subtitle = { kind :: String, lang :: String, name :: String, path :: String, note :: String }

-- | One kind of picture of a title, poster, fanart or logo, and
-- whether its folder has it.
type Picture = { kind :: String, there :: Boolean }

-- | A picture TMDB has for a title.
type Shot = { path :: String, width :: String, height :: String, lang :: String }

-- | A movie or a show TMDB answered a search with.
type Found = { tmdb :: String, title :: String, original :: String, date :: String, overview :: String, poster :: String }

-- | The file on show by itself: what is known of it, its stills, and
-- | what is being done to say what it is.
type Detail =
  { id :: String
  , file :: Maybe FileInfo
  -- What the person says the file is, "movie" or "episode": at first
  -- what the renamer read it as, which is only the queue it came in by.
  , as :: String
  , marks :: Array MarkOn
  , q :: String
  , year :: String
  , asked :: Boolean
  , found :: Array Found
  , show :: Maybe Found
  , season :: String
  , episodes :: String
  , number :: String
  , at :: String
  , extra :: Array Int
  , big :: Maybe Int
  -- The pictures TMDB has of the kind being chosen, "" for none asked.
  , offerKind :: String
  , offers :: Array Shot
  }

-- | An episode file the renamer could not place.
type Waiting = { id :: String, name :: String, folder :: String, title :: String, year :: String, hint :: String, hintName :: String }

data Sheet
  = NoSheet
  | WrongSheet { reason :: String, note :: String }
  | LabelSheet { word :: String }
  | DrySheet { host :: Host, marks :: Array Int, lines :: Array String }
  -- A whole list is about to be written to: what is set, in how many
  -- files, and what narrows them.
  | EverySheet { sets :: Array (Tuple String String), files :: Int, by :: Array String }
  -- Files are about to be thrown away: which, and what would go.
  | ThrowSheet { files :: Array String, lines :: Array String }

type State =
  { music :: Known
  , video :: Known
  , tab :: Tab
  , q :: String
  , only :: Maybe String
  , seq :: Int
  , loading :: Boolean
  , said :: String
  -- How many times Find has been typed in, so that a search waits for
  -- the typing to stop.
  , typing :: Int
  -- The list is being asked for again as it is, and is to stay where
  -- it was scrolled when the answer comes.
  , quiet :: Boolean
  , wins :: { genre :: Win, artist :: Win, album :: Win, rows :: Win }
  -- Where the list of rows is scrolled to, as it last said.
  , rowsAt :: Number
  -- Where the list of shows was, and which of its rows were drawn,
  -- when a show was opened: it is there again when the show is closed.
  , left :: Maybe { at :: Number, win :: Win }
  -- Where a list that is drawn anew starts. Nothing but the way back
  -- from a show sets it: every other new list starts at its top.
  , resume :: Number
  -- A number the pictures' addresses carry. It goes up when a picture
  -- is set from the page, so that one is asked for again.
  , art :: Int
  -- Everything the page has said, newest first, and whether the panel
  -- that shows it is open.
  , log :: Array String
  , console :: Boolean
  -- music
  , genre :: Sel
  , artist :: Sel
  , album :: Sel
  , genres :: Array Val
  , artists :: Array Val
  , albums :: Array Val
  , sort :: String
  , desc :: Boolean
  , tracks :: Array Track
  , trackTotal :: Int
  , sounds :: Maybe (Array String)
  -- movies and TV
  , movies :: Array Movie
  , movieTotal :: Int
  , shows :: Array Series
  , open :: Maybe Series
  , episodes :: Array Episode
  -- what is chosen, and what is said of what is listed
  , picked :: Array String
  -- The list itself is chosen, by what narrows it, and not its rows
  -- one by one: everything it holds, in the page or not
  -- (WholeListIsChosen). Only the music list can be.
  , everything :: Boolean
  , last :: Maybe String
  , marksOn :: Array MarkOn
  , sheet :: Sheet
  , typed :: Array (Tuple String String)
  , batch :: Maybe Batch
  , detail :: Maybe Detail
  -- review
  , waiting :: Array Waiting
  , pending :: Array Pending
  , wrongMusic :: Array MarkRow
  , wrongVideo :: Array MarkRow
  , heldMusic :: Array Held
  , heldVideo :: Array Held
  -- What has been thrown away and is still in the trash: how many
  -- files, and their bytes together as the desk wrote them.
  , trashFiles :: Int
  , trashBytes :: String
  -- Which part of the page has to be drawn again. A part is drawn when
  -- its number changes, and typing changes none of them, so a box
  -- being typed in is never replaced under the cursor.
  , rev :: { nav :: Int, genre :: Int, artist :: Int, album :: Int, box :: Int, sel :: Int, win :: Int, rows :: Int, pick :: Int, panel :: Int, batch :: Int, detail :: Int, found :: Int, big :: Int, sheet :: Int, review :: Int, console :: Int }
  }

initial :: State
initial =
  { music: Asking
  , video: Asking
  , tab: MusicTab
  , q: ""
  , only: Nothing
  , seq: 0
  , loading: false
  , said: "Asking the library what it holds."
  , typing: 0
  , quiet: false
  , wins: { genre: atStart, artist: atStart, album: atStart, rows: atStart }
  , rowsAt: 0.0
  , left: Nothing
  , resume: 0.0
  , art: 0
  , log: []
  , console: false
  , genre: nothingChosen
  , artist: nothingChosen
  , album: nothingChosen
  , genres: []
  , artists: []
  , albums: []
  , sort: ""
  , desc: false
  , tracks: []
  , trackTotal: 0
  , sounds: Nothing
  , movies: []
  , movieTotal: 0
  , shows: []
  , open: Nothing
  , episodes: []
  , picked: []
  , everything: false
  , last: Nothing
  , marksOn: []
  , sheet: NoSheet
  , typed: []
  , batch: Nothing
  , detail: Nothing
  , waiting: []
  , pending: []
  , wrongMusic: []
  , wrongVideo: []
  , heldMusic: []
  , heldVideo: []
  , trashFiles: 0
  , trashBytes: "0"
  , rev: { nav: 0, genre: 0, artist: 0, album: 0, box: 0, sel: 0, win: 0, rows: 0, pick: 0, panel: 0, batch: 0, detail: 0, found: 0, big: 0, sheet: 0, review: 0, console: 0 }
  }

data Action
  = Start
  | GotDesk Host (Either String Rows)
  | Go Tab
  | TypeQ String
  | Search
  | Only (Maybe String)
  | Refresh
  -- music
  -- A column's rows: chosen alone, added or taken out, a run taken
  -- (and whether it is added to what is chosen), every row the
  -- column's box shows added, the box typed in, the column cleared.
  | Pick Col Choice
  | PickAlso Col Choice
  | PickTo Col Choice Boolean
  | PickShown Col
  | TypeCol Col String
  | ClearCol Col
  | SortBy String
  | More
  | GotValues Col Int (Either String Rows)
  | GotSounds Int (Either String Rows)
  | GotTracks Int Boolean (Either String Rows)
  | ShowSound String
  -- movies and TV
  | GotMovies Int Boolean (Either String Rows)
  | GotShows Int (Either String Rows)
  | OpenShow Series
  | CloseShow
  | GotEpisodes Int (Either String Rows)
  -- choosing and marking
  | Toggle String Boolean
  | ChooseAll
  | ChooseNone
  | GotMarksOn Int (Either String Rows)
  | Favorite Boolean
  | OpenWrong
  | SetReason String
  | TypeNote String
  | SayWrong
  | OpenLabel
  | TypeLabel String
  | SayLabel
  | Unmark Int
  | CloseSheet
  | Marked String (Either String Rows)
  -- editing tags
  | TypeField String String
  | ApplyEdit
  | WriteAll
  | GotBatch (Either String Rows)
  | PollBatch Int
  | GotEdits Int (Either String Rows)
  | UndoBatch
  | StopBatch
  | ForgetBatch
  -- review
  | GotPending (Either String Rows)
  | GotWrong Host (Either String Rows)
  | GotHeld Host (Either String Rows)
  | Assign String String
  | Settle Host Int String
  | AskTakeOut Host (Array Int)
  | GotDry Host (Array Int) (Either String Rows)
  | TakeOut
  | PutBack Host Int
  -- Throwing files away: asked what would go, answered, said yes to,
  -- done; and what is in the trash.
  | AskDiscard (Array String)
  | GotDiscard (Array String) (Either String Rows)
  | Discard
  | Discarded (Either String Rows)
  | GotTrash (Either String Rows)
  | Did Host String (Either String Rows)
  -- one file by itself
  | OpenFile String
  | CloseFile
  | GotFile String (Either String Rows)
  | GotFileMarks String (Either String Rows)
  | SayKind String
  | TypeFind String
  | TypeYear String
  | Find
  | GotFound String (Either String Rows)
  | PickShow Found
  | TypeSeason String
  | TypeEpisodes String
  | TypeTmdb String
  | AssignNumber
  | AssignEpisode
  | AssignFolder
  | GotFolder (Either String Rows)
  | TypeAt String
  | AddStill
  | Enlarge (Maybe Int)
  -- A title's subtitles and pictures, in its file's view.
  | SubName String String
  | SubOut String
  | SubFetch (Array String)
  | ArtOffers String
  | GotOffers String String (Either String Rows)
  | ArtSet String String
  | ArtDone (Either String Rows)
  | Again
  | Told String (Either String Rows)
  | GotWaiting (Either String Rows)
  | ToggleConsole
  | Scrolled Pane Number Number Number
  | Paused Int

-- | How many rows of a list are asked for at a time.
pageSize :: Int
pageSize = 200

caps :: Known -> Maybe Caps
caps (Here c) = Just c
caps _ = Nothing

here :: Known -> Boolean
here = isJust <<< caps

-- | The door the marks of the list on show are kept at.
doorOf :: State -> Host
doorOf s = if s.tab == MusicTab && not (isJust s.detail) then MusicDesk else VideoDesk

-- | The door the marks of the rows in the list are asked of.
listDoor :: State -> Host
listDoor s = if s.tab == MusicTab then MusicDesk else VideoDesk

-- | What a row of the list on show is chosen by: a music file's path,
-- | a movie's or an episode's file id.
listKeys :: State -> Array String
listKeys s = case s.tab of
  MusicTab -> map _.path s.tracks
  MoviesTab -> map _.id s.movies
  TvTab -> map _.id s.episodes
  ReviewTab -> map _.id s.pending <> map _.id s.waiting

-- | What a mark is on, for each row of the list on show, and what the
-- | row is called: a music file's sound, a video file's id.
subjects :: State -> Array { key :: String, subject :: String, called :: String }
subjects s = case s.tab of
  MusicTab -> s.tracks <#> \t -> { key: t.path, subject: t.audio, called: (if t.artist == "" then "" else t.artist <> " - ") <> (if t.title == "" then t.path else t.title) }
  MoviesTab -> s.movies <#> \m -> { key: m.id, subject: m.id, called: m.title <> (if m.year == "" then "" else " (" <> m.year <> ")") }
  TvTab -> s.episodes <#> \e -> { key: e.id, subject: e.id, called: maybe' s.open <> " S" <> two e.season <> "E" <> two e.episode <> (if e.title == "" then "" else " " <> e.title) }
  ReviewTab -> []
  where
  maybe' = fromMaybe "" <<< map _.name
  two n = (if n < 10 then "0" else "") <> show n

-- | What a mark would be put on: the file on show by itself when there
-- | is one, and otherwise the rows chosen in the list.
chosen :: State -> Array { key :: String, subject :: String, called :: String }
chosen s = case s.detail of
  Just d -> [ { key: d.id, subject: d.id, called: fromMaybe d.id (map _.name d.file) } ]
  Nothing -> filter (\x -> x.key `elem` s.picked) (subjects s)

-- | The points of a file its stills are taken from, in thousandths of
-- | its length: two from the opening, four from the body, and four
-- | from the last tenth, where the credits are.
stillsAt :: Array Int
stillsAt = [ 20, 50, 200, 400, 600, 800, 900, 930, 960, 980 ]

-- | A time as typed (minutes, m:ss or h:mm:ss) in seconds.
secondsOf :: String -> Maybe Int
secondsOf typed = case map (Int.fromString <<< trim) (split (Pattern ":") typed) of
  [ Just m ] -> Just (m * 60)
  [ Just m, Just sec ] -> Just (m * 60 + sec)
  [ Just h, Just m, Just sec ] -> Just (h * 3600 + m * 60 + sec)
  _ -> Nothing

-- | The whole numbers in what was typed, between commas or spaces.
numbersIn :: String -> Array Int
numbersIn typed = catMaybes (map Int.fromString (filter (_ /= "") (split (Pattern " ") (replaceAll (Pattern ",") (Replacement " ") typed))))

isImdb :: String -> Boolean
isImdb q = case toCharArray q of
  cs | length cs > 2 -> String.take 2 q == "tt" && all (\c -> c >= '0' && c <= '9') (drop 2 cs)
  _ -> false

-- | The open marks on a row of the list on show.
marksOf :: State -> String -> Array MarkOn
marksOf s key = case find (\x -> x.key == key) (subjects s) of
  Nothing -> []
  Just x -> filter (\m -> m.subject == x.subject) s.marksOn

-- | What the chosen tracks say in a field: the value they share, or
-- | nothing when they differ.
shared :: State -> String -> Maybe String
shared s field =
  -- With the list itself chosen nothing is said for them: most of its
  -- files are not in the page to be asked.
  if s.everything then Nothing
  else case nub (map get (filter (\t -> t.path `elem` s.picked) s.tracks)) of
    [ one ] -> Just one
    _ -> Nothing
  where
  get t = case field of
    "title" -> t.title
    "artist" -> t.artist
    "album_artist" -> t.albumArtist
    "album" -> t.album
    "date" -> t.date
    "original_date" -> t.originalDate
    "genre" -> t.genre
    "disc" -> t.disc
    "track" -> t.track
    "composer" -> t.composer
    _ -> ""

line :: Array String -> Array (Maybe String)
line = map Just

-- Each part of the page, marked to be drawn again.

nav :: State -> State
nav s = s { rev { nav = s.rev.nav + 1 } }

-- One column, drawn again from its top: what it holds has changed.
-- A column that has something chosen is drawn with its first chosen
-- row in the page, and the view scrolls it there: it is the row worth
-- seeing, in a list that may be thousands long.
column :: Col -> Array Val -> State -> State
column col held s = case col of
  Genre -> let s1 = s { genres = held } in s1 { wins { genre = around s1 }, rev { genre = s.rev.genre + 1 } }
  Artist -> let s1 = s { artists = held } in s1 { wins { artist = around s1 }, rev { artist = s.rev.artist + 1 } }
  Album -> let s1 = s { albums = held } in s1 { wins { album = around s1 }, rev { album = s.rev.album + 1 } }
  where
  around s1 = let row = chosenRow col s1 in if row == 0 then atStart else { first: max 0 (((row - 30) / 20) * 20), count: 80 }

-- One column, drawn again from its top, holding what it held: what
-- its own box shows of it has changed.
redrawn :: Col -> State -> State
redrawn col s = case col of
  Genre -> s { wins { genre = atStart }, rev { genre = s.rev.genre + 1 } }
  Artist -> s { wins { artist = atStart }, rev { artist = s.rev.artist + 1 } }
  Album -> s { wins { album = atStart }, rev { album = s.rev.album + 1 } }

-- Which rows of a list are in the page has changed, and nothing else.
windowed :: State -> State
windowed s = s { rev { win = s.rev.win + 1 } }

-- The rows, and with them each row's class and marks. Not the boxes
-- beside the list: those are drawn again only when what is chosen
-- changes (`choose`), so nothing that arrives takes the cursor out of
-- a box that is being typed in.
rows :: State -> State
-- A list of cards starts with eight groups of twelve, a list of rows
-- with eighty rows.
rows s = s { wins { rows = if s.tab == MusicTab then atStart else { first: 0, count: 8 } }, rowsAt = 0.0, resume = 0.0, rev { rows = s.rev.rows + 1, pick = s.rev.pick + 1 } }

remarked :: State -> State
remarked s = s { rev { pick = s.rev.pick + 1 } }

-- | What is chosen becomes this. The boxes are drawn again if it is
-- | not what was chosen before, and only then.
choose :: Array String -> State -> State
choose keys s =
  if sort keys == sort s.picked then s { picked = keys }
  else s { picked = keys, rev { pick = s.rev.pick + 1, panel = s.rev.panel + 1 } }

-- | The list itself is no longer what is chosen.
letGo :: State -> State
letGo s = if s.everything then s { everything = false, rev { pick = s.rev.pick + 1, panel = s.rev.panel + 1 } } else s

batched :: State -> State
batched s = s { rev { batch = s.rev.batch + 1 } }

-- The file on show by itself. What TMDB answered and the still shown
-- large are parts of their own inside it, so an answer arriving does
-- not draw the box the title was typed in again.
detailed :: State -> State
detailed s = s { rev { detail = s.rev.detail + 1, found = s.rev.found + 1, big = s.rev.big + 1 } }

answered :: State -> State
answered s = s { rev { found = s.rev.found + 1 } }

enlarged :: State -> State
enlarged s = s { rev { big = s.rev.big + 1 } }

sheet :: State -> State
sheet s = s { rev { sheet = s.rev.sheet + 1 } }

review :: State -> State
review s = s { rev { review = s.rev.review + 1 } }

-- | The lines a column's choice narrows a request by: one for each row
-- | chosen, and any of them passes a file.
narrowing :: String -> Sel -> Rows
narrowing name sel = sel.picked >>= case _ of
  Any -> []
  Without -> [ line [ "without", name ] ]
  Is value -> [ line [ name, value ] ]

-- | Everything that narrows the track list: the three columns, Find,
-- | and the sounds a mark names. A list is asked for by these lines, and
-- | a whole list is edited by the same ones.
narrowedBy :: State -> Rows
narrowedBy s =
  narrowing "genre" s.genre <> narrowing "artist" s.artist <> narrowing "album" s.album <> asked s.q
    <> map (\a -> line [ "audio", a ]) (fromMaybe [] s.sounds)

selOf :: Col -> State -> Sel
selOf col s = case col of
  Genre -> s.genre
  Artist -> s.artist
  Album -> s.album

setSel :: Col -> Sel -> State -> State
setSel col sel s = case col of
  Genre -> s { genre = sel }
  Artist -> s { artist = sel }
  Album -> s { album = sel }

heldIn :: Col -> State -> Array Val
heldIn col s = case col of
  Genre -> s.genres
  Artist -> s.artists
  Album -> s.albums

-- | The row a value of a column is chosen by.
choiceOf :: Val -> Choice
choiceOf v = case v.value of
  Just word | word /= "" -> Is word
  _ -> Without

-- | What a column shows: its values, narrowed by its own box to those
-- | that hold what is typed there, without regard to case.
shownIn :: Col -> State -> Array Val
shownIn col s =
  let
    typed = toLower (trim (selOf col s).find)
  in
    if typed == "" then heldIn col s
    else filter (\v -> contains (Pattern typed) (toLower (fromMaybe "" v.value))) (heldIn col s)

-- | What the head of a column says: how many values, how many of them
-- | are chosen, and how many its box shows.
colSaid :: Col -> State -> String
colSaid col s =
  let
    sel = selOf col s
    held = length (heldIn col s)
    shown = length (shownIn col s)
    hidden = length (filter (\c -> not (c `elem` map choiceOf (shownIn col s))) sel.picked)
  in
    (if null sel.picked then show held else show (length sel.picked) <> " of " <> show held)
      <> (if trim sel.find == "" then "" else " \x00b7 " <> show shown <> " shown" <> (if hidden > 0 then ", " <> show hidden <> " chosen not shown" else ""))

-- | The row of a column its first chosen value is on, as the column
-- | shows it: 0 is the All row, which is where a column with nothing
-- | chosen, or nothing chosen that it shows, starts.
chosenRow :: Col -> State -> Int
chosenRow col s =
  let
    picked = (selOf col s).picked
  in
    case findIndex (\v -> choiceOf v `elem` picked) (shownIn col s) of
      Just i -> i + 1
      Nothing -> 0

-- | How many things are chosen in the list on show: its rows, or all
-- | it holds when the list itself is chosen.
chosenCount :: State -> Int
chosenCount s = if s.everything then s.trackTotal else length (filter (_ `elem` listKeys s) s.picked)

-- | The rows between two rows of a column, both included, in the order
-- | the column shows them: what a shift click takes. The one row when
-- | the other is not shown.
spanBetween :: Choice -> Choice -> Array Choice -> Array Choice
spanBetween a b shown = case findIndex (_ == a) shown, findIndex (_ == b) shown of
  Just i, Just j -> slice (min i j) (max i j + 1) shown
  _, _ -> [ b ]

-- | What narrows the list, in words, for the sheet that asks before a
-- | whole list is written to.
narrowSaid :: State -> Array String
narrowSaid s =
  one "Genre" s.genre <> one "Artist" s.artist <> one "Album" s.album
    <> (if s.q == "" then [] else [ "Find: " <> s.q ])
    <> (case s.sounds of
          Just ids -> [ show (length ids) <> " marked recordings" ]
          Nothing -> [])
  where
  word = case _ of
    Is v -> v
    Without -> "(says nothing)"
    Any -> ""
  one name sel =
    if null sel.picked then []
    else [ name <> ": " <> joinWith ", " (map word (take 12 sel.picked)) <> (if length sel.picked > 12 then " and " <> show (length sel.picked - 12) <> " more" else "") ]

asked :: String -> Rows
asked q = if q == "" then [] else [ line [ "q", q ] ]

-- | The list is asked for again from its start, with nothing chosen.
fresh :: State -> State
fresh s = choose [] (letGo s { seq = s.seq + 1, loading = true, last = Nothing, typed = [] })

-- | The list is asked for again as far as it has been shown, with what
-- | is chosen and what is typed kept. A chosen row the answer no
-- | longer has is let go when the answer comes.
again :: State -> Tuple State (Array Cmd)
again s0 = case s.tab of
  MusicTab | here s.music -> Tuple s ([ tracksFrom s 0 (max pageSize (min 2000 (length s.tracks))) ] <> values s)
  _ -> Tuple s []
  where
  s = s0 { seq = s0.seq + 1, loading = true, quiet = true }

load :: State -> Tuple State (Array Cmd)
load s0 = case s.tab of
  MusicTab
    | not (here s.music) -> Tuple (rows s { loading = false, tracks = [], trackTotal = 0 }) []
    | otherwise -> case s.only, s.sounds of
        Just kind, Nothing -> Tuple s (values s <> [ Post MusicDesk "/v1/marks" [ line [ "kind", kind ], line [ "limit", "2000" ] ] (GotSounds s.seq) ])
        _, _ -> Tuple s (values s <> [ tracksFrom s 0 pageSize ])
  MoviesTab
    | not (here s.video) -> Tuple (rows s { loading = false, movies = [], movieTotal = 0 }) []
    | otherwise -> Tuple s [ moviesFrom s 0 ]
  TvTab
    | not (here s.video) -> Tuple (rows s { loading = false, shows = [], episodes = [] }) []
    | otherwise -> case s.open of
        Nothing -> Tuple s [ Post VideoDesk "/v1/shows" (asked s.q) (GotShows s.seq) ]
        Just show -> Tuple s [ Post VideoDesk "/v1/episodes" [ line [ "show", show.id ] ] (GotEpisodes s.seq) ]
  ReviewTab -> Tuple s { loading = false } (reviewing s)
  where
  s = fresh s0

-- | Ask what each column holds, narrowed by the columns before it.
values :: State -> Array Cmd
values s =
    [ Post Catalog "/v1/values" ([ line [ "of", "genre" ] ] <> asked s.q) (GotValues Genre s.seq)
    , Post Catalog "/v1/values" ([ line [ "of", "artist" ] ] <> narrowing "genre" s.genre <> asked s.q) (GotValues Artist s.seq)
    , Post Catalog "/v1/values" ([ line [ "of", "album" ] ] <> narrowing "genre" s.genre <> narrowing "artist" s.artist <> asked s.q) (GotValues Album s.seq)
    ]

tracksFrom :: State -> Int -> Int -> Cmd
tracksFrom s offset limit =
  Post Catalog "/v1/query"
    ( narrowedBy s
        <> [ line [ "every", "1" ], line [ "offset", show offset ], line [ "limit", show limit ] ]
        <> (if s.sort == "" then [] else [ line [ "sort", s.sort ] ])
        <> (if s.desc then [ line [ "desc", "1" ] ] else [])
    )
    (GotTracks s.seq (offset > 0))

moviesFrom :: State -> Int -> Cmd
moviesFrom s offset =
  Post VideoDesk "/v1/movies"
    ( asked s.q
        <> (case s.only of
              Just kind -> [ line [ "marked", kind ] ]
              Nothing -> [])
        <> [ line [ "sort", if s.sort == "" then "title" else s.sort ], line [ "offset", show offset ], line [ "limit", show pageSize ] ]
        <> (if s.desc then [ line [ "desc", "1" ] ] else [])
    )
    (GotMovies s.seq (offset > 0))

reviewing :: State -> Array Cmd
reviewing s =
  ( if here s.video then
      [ Post VideoDesk "/v1/pending" [] GotPending
      , Post VideoDesk "/v1/pending-episodes" [] GotWaiting
      , Post VideoDesk "/v1/marks" [ line [ "kind", "wrong" ] ] (GotWrong VideoDesk)
      , Post VideoDesk "/v1/quarantined" [] (GotHeld VideoDesk)
      , Post VideoDesk "/v1/discarded" [] GotTrash
      ]
    else []
  )
    <>
      ( if here s.music then
          [ Post MusicDesk "/v1/marks" [ line [ "kind", "wrong" ] ] (GotWrong MusicDesk)
          , Post MusicDesk "/v1/quarantined" [] (GotHeld MusicDesk)
          ]
        else []
      )

-- | Ask what is said of the rows on show.
marking :: State -> Array Cmd
marking s = case nub (map _.subject (subjects s)) of
  [] -> []
  ids -> [ Post (listDoor s) "/v1/marked" (map (\i -> line [ "subject", i ]) ids) (GotMarksOn s.seq) ]

subjectLines :: State -> Rows
subjectLines s = map (\x -> line [ "subject", x.subject, x.called ]) (chosen s)

failed :: String -> String -> State -> Tuple State (Array Cmd)
failed what why s = Tuple (s { loading = false, said = what <> ": " <> why }) []

-- | What happened, and what was: what is, and what to ask for next.
-- | Everything the page says on the way is kept for its console.
update :: Action -> State -> Tuple State (Array Cmd)
update action s0 = case step action s0 of
  Tuple s1 asks
    | s1.said /= "" && s1.said /= s0.said -> Tuple (noted [ s1.said ] s1) asks
    | otherwise -> Tuple s1 asks

-- | Lines kept for the console, newest first, the last two hundred.
noted :: Array String -> State -> State
noted lines s = s { log = take 200 (reverse lines <> s.log), rev { console = s.rev.console + 1 } }

step :: Action -> State -> Tuple State (Array Cmd)
step action s = case action of
  Start -> Tuple s [ Get MusicDesk "/v1/desk" (GotDesk MusicDesk), Get VideoDesk "/v1/desk" (GotDesk VideoDesk) ]

  GotDesk host got ->
    let
      known = case got of
        Left why -> Away why
        Right lines -> Here (readCaps lines)
      s1 = if host == MusicDesk then s { music = known } else s { video = known }
    in
      case s1.music, s1.video of
        Asking, _ -> Tuple s1 []
        _, Asking -> Tuple s1 []
        Away _, Away _ -> Tuple (nav s1 { said = "Neither library's desk is answering." }) []
        m, _ -> load (nav s1 { tab = if here m then MusicTab else MoviesTab, said = "" })

  Go tab -> load (nav s { tab = tab, only = Nothing, sounds = Nothing, sort = "", desc = false, open = Nothing, left = Nothing, marksOn = [] })

  -- The list is asked for again when the typing has stopped for a
  -- moment (Paused), so that Find answers as it is typed in.
  TypeQ text -> Tuple s { q = text, typing = s.typing + 1 } [ After 350 (Paused (s.typing + 1)) ]

  Paused n
    | n == s.typing && s.tab /= ReviewTab -> step Search s
    | otherwise -> Tuple s []

  Search -> load (nav s { typing = s.typing + 1, sounds = if isJust s.only then Nothing else s.sounds })

  Only kind -> load (nav s { only = kind, sounds = Nothing })

  Refresh -> load (nav s)

  -- A plain click: the column's only choice, or none for the All row.
  Pick col choice -> narrowTo col case choice of
    Any -> (selOf col s) { picked = [], anchor = Nothing }
    _ -> (selOf col s) { picked = [ choice ], anchor = Just choice }

  -- With ctrl or cmd, or on the row's box: added, or taken out.
  PickAlso col choice -> case choice of
    Any -> step (Pick col Any) s
    _ ->
      let
        sel = selOf col s
      in
        narrowTo col sel { picked = if choice `elem` sel.picked then filter (_ /= choice) sel.picked else sel.picked <> [ choice ], anchor = Just choice }

  -- With shift: every row shown from the anchor to this one.
  PickTo col choice also -> case choice of
    Any -> step (Pick col Any) s
    _ ->
      let
        sel = selOf col s
        run = spanBetween (fromMaybe choice sel.anchor) choice (map choiceOf (shownIn col s))
      in
        narrowTo col sel { picked = if also then nub (sel.picked <> run) else run, anchor = if isJust sel.anchor then sel.anchor else Just choice }

  PickShown col ->
    let
      sel = selOf col s
    in
      narrowTo col sel { picked = nub (sel.picked <> map choiceOf (shownIn col s)) }

  -- The column's own box narrows what the column shows, so only the
  -- column is drawn again, from its top. Nothing is asked for.
  TypeCol col text -> Tuple (redrawn col (setSel col (selOf col s) { find = text } s)) []

  -- The column's clear: its choice let go and its box emptied.
  ClearCol col ->
    let
      sel = selOf col s
      s1 = (redrawn col (setSel col nothingChosen s)) { rev { box = s.rev.box + 1, sel = s.rev.sel + 1 } }
    in
      if null sel.picked then Tuple s1 [] else load s1

  SortBy name -> load (if s.sort == name then s { desc = not s.desc } else s { sort = name, desc = false })

  -- While rows are on their way, asking for more asks for nothing:
  -- the same rows would come twice.
  More -> case s.tab, s.loading of
    MusicTab, false -> Tuple s { loading = true } [ tracksFrom s (length s.tracks) pageSize ]
    MoviesTab, false -> Tuple s { loading = true } [ moviesFrom s (length s.movies) ]
    _, _ -> Tuple s []

  GotValues col seq got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left why -> failed "The library's catalog" why s
        Right lines ->
          let
            counted = lines <#> \r -> { value: join (index r 0), count: whole 1 r }
            -- A column that holds what it held is left as it is, where
            -- it was scrolled.
            held = heldIn col s
            s1 = if counted == held then s else column col counted s
            -- A row chosen here that the column no longer holds is let
            -- go, and everything is asked for again without it
            -- (ColumnsHoldSeveralChoices). Not when the column came
            -- full: it may have been cut short.
            sel = selOf col s1
            kept = filter (_ `elem` map choiceOf counted) sel.picked
            anchor = sel.anchor >>= \a -> if a `elem` map choiceOf counted then Just a else Nothing
          in
            if length counted < valueCap && kept /= sel.picked then load ((setSel col sel { picked = kept, anchor = anchor } s1) { rev { sel = s1.rev.sel + 1 } })
            else Tuple s1 []

  GotSounds seq got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left why -> failed "The music desk" why s
        Right lines -> case nub (map (cell 1) lines) of
          [] -> Tuple (rows s { loading = false, sounds = Just [], tracks = [], trackTotal = 0, said = "Nothing is marked that way." }) []
          ids -> let s1 = s { sounds = Just ids } in Tuple s1 [ tracksFrom s1 0 pageSize ]

  GotTracks seq more got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left why -> failed "The library's catalog" why s
        Right lines ->
          let
            new = map readTrack lines
            listed = if more then s.tracks <> new else new
            -- More rows, or the same list asked for again, leave the
            -- list where it was scrolled; a new list starts at its top.
            drawn = if more || s.quiet then windowed <<< remarked else rows
            -- A chosen row the answer no longer has is let go.
            s1 = choose (filter (_ `elem` map _.path listed) s.picked) $ drawn s
              { loading = false
              , quiet = false
              , tracks = listed
              , trackTotal = fromMaybe (if more then s.trackTotal else 0) (map (whole 22) (first lines))
              , said = ""
              }
          in
            Tuple s1 (marking s1)

  ShowSound audio -> load (nav s { tab = MusicTab, only = Nothing, sounds = Just [ audio ], genre = nothingChosen, artist = nothingChosen, album = nothingChosen, q = "", rev { box = s.rev.box + 1, sel = s.rev.sel + 1 } })

  GotMovies seq more got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left why -> failed "The movie and TV desk" why s
        Right lines ->
          let
            new = map readMovie lines
            s1 = (if more then windowed <<< remarked else rows) s
              { loading = false
              , movies = if more then s.movies <> new else new
              , movieTotal = fromMaybe (if more then s.movieTotal else 0) (map (whole 13) (first lines))
              , said = ""
              }
          in
            Tuple s1 (marking s1)

  GotShows seq got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left why -> failed "The movie and TV desk" why s
        Right lines ->
          let
            listed = rows s { loading = false, said = "", shows = lines <#> \r -> { id: cell 0 r, name: cell 1 r, year: cell 2 r, episodes: whole 3 r, seasons: whole 4 r, files: whole 5 r, file: cell 6 r } }
          in
            -- Back from a show, the list is where it was left, with the
            -- rows there drawn.
            case s.left of
              Just was -> Tuple listed { left = Nothing, wins { rows = was.win }, rowsAt = was.at, resume = was.at } []
              Nothing -> Tuple listed []

  -- Where the list of shows is, is kept for the way back.
  OpenShow show -> load (nav s { open = Just show, left = if s.open == Nothing then Just { at: s.rowsAt, win: s.wins.rows } else s.left })

  CloseShow -> load (nav s { open = Nothing, episodes = [] })

  GotEpisodes seq got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left why -> failed "The movie and TV desk" why s
        Right lines ->
          let
            s1 = rows s
              { loading = false
              , said = ""
              , episodes = lines <#> \r -> { id: cell 0 r, season: whole 1 r, episode: whole 2 r, title: cell 3 r, stage: cell 4 r, path: cell 5 r, height: cell 6 r, codec: cell 7 r }
              }
          in
            Tuple s1 (marking s1)

  Toggle key ranged ->
    let
      keys = listKeys s
      between = case ranged, s.last >>= \l -> findIndex (_ == l) keys, findIndex (_ == key) keys of
        true, Just a, Just b -> slice (min a b) (max a b + 1) keys
        _, _, _ -> []
    in
      Tuple
        ( choose
            ( if not (null between) then nub (s.picked <> between)
              else if key `elem` s.picked then filter (_ /= key) s.picked
              else s.picked <> [ key ]
            )
            (letGo s { last = Just key })
        )
        []

  -- Everything the list holds. When some of it is not in the page, it
  -- is the list itself that is chosen (WholeListIsChosen).
  ChooseAll ->
    if s.tab == MusicTab && length s.tracks < s.trackTotal then
      Tuple (choose [] s { everything = true, typed = [], last = Nothing, rev { pick = s.rev.pick + 1, panel = s.rev.panel + 1 } }) []
    else Tuple (choose (listKeys s) (letGo s)) []

  ChooseNone -> Tuple (choose [] (letGo s { last = Nothing, typed = [] })) []

  GotMarksOn seq got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left _ -> Tuple s []
        Right lines -> Tuple (remarked s { marksOn = lines <#> \r -> { subject: cell 0 r, kind: cell 1 r, value: cell 2 r, id: whole 3 r } }) []

  Favorite yes
    | null (chosen s) -> Tuple s []
    | otherwise ->
        Tuple s
          [ Post (doorOf s) (if yes then "/v1/mark" else "/v1/unmark")
              ([ line [ "kind", "favorite" ], line [ "by", "desk" ] ] <> subjectLines s)
              (Marked (if yes then "Marked as a favorite." else "No longer a favorite."))
          ]

  OpenWrong -> Tuple (sheet s { sheet = WrongSheet { reason: "wrong_item", note: "" } }) []

  SetReason reason -> case s.sheet of
    WrongSheet w -> Tuple (sheet s { sheet = WrongSheet w { reason = reason } }) []
    _ -> Tuple s []

  TypeNote note -> case s.sheet of
    WrongSheet w -> Tuple s { sheet = WrongSheet w { note = note } } []
    _ -> Tuple s []

  SayWrong -> case s.sheet of
    WrongSheet w ->
      Tuple (sheet s { sheet = NoSheet })
        [ Post (doorOf s) "/v1/mark"
            ([ line [ "kind", "wrong" ], line [ "value", w.reason ], line [ "note", w.note ], line [ "by", "desk" ] ] <> subjectLines s)
            (Marked "Marked as wrong. It is under Review.")
        ]
    _ -> Tuple s []

  OpenLabel -> Tuple (sheet s { sheet = LabelSheet { word: "" } }) []

  TypeLabel word -> case s.sheet of
    LabelSheet _ -> Tuple s { sheet = LabelSheet { word } } []
    _ -> Tuple s []

  SayLabel -> case s.sheet of
    LabelSheet l
      | l.word /= "" ->
          Tuple (sheet s { sheet = NoSheet })
            [ Post (doorOf s) "/v1/mark" ([ line [ "kind", "label" ], line [ "value", l.word ], line [ "by", "desk" ] ] <> subjectLines s) (Marked ("Labelled " <> l.word <> ".")) ]
    _ -> Tuple s []

  Unmark id -> Tuple s [ Post (doorOf s) "/v1/unmark" [ line [ "id", show id ] ] (Marked "Taken back.") ]

  CloseSheet -> Tuple (sheet s { sheet = NoSheet }) []

  Marked what got -> case got of
    Left why -> failed "It was not marked" why s
    Right _ -> Tuple s { said = what } (marking s <> fileMarks s)

  TypeField field value -> Tuple s { typed = filter (\t -> fst t /= field) s.typed <> [ Tuple field value ] } []

  ApplyEdit ->
    let
      changed = filter (\t -> shared s (fst t) /= Just (snd t)) s.typed
    in
      if s.everything then
        -- The list itself: asked first, and an empty box sets nothing,
        -- so a field is never emptied in a whole list by a slip.
        case filter (\t -> snd t /= "") s.typed of
          [] -> Tuple s { said = "Nothing was typed in the boxes." } []
          sets
            | null (narrowedBy s) -> Tuple s { said = "Choose a genre, an artist or an album, or type in Find, first: the whole library is not changed at once." } []
            | otherwise -> Tuple (sheet s { sheet = EverySheet { sets, files: s.trackTotal, by: narrowSaid s } }) []
      else if null changed || null s.picked then Tuple s { said = "Nothing was changed in the boxes." } []
      else
        -- What was chosen has been sent, so it is let go: the next
        -- files can be chosen and typed for while these are written.
        Tuple (choose [] (batched s { typed = [], last = Nothing, batch = Just (batchOf 0 0 (length s.picked)), said = "" }))
          [ Post MusicDesk "/v1/edit"
              (map (\t -> line [ "set", fst t, snd t ]) changed <> map (\p -> line [ "file", p ]) s.picked)
              GotBatch
          ]

  -- Yes was said to the sheet: the fields and what narrows the list go
  -- to the music desk, which finds the files itself.
  WriteAll -> case s.sheet of
    EverySheet e ->
      Tuple (choose [] (letGo (sheet (batched s { sheet = NoSheet, typed = [], last = Nothing, batch = Just (batchOf 0 0 e.files), said = "" }))))
        [ Post MusicDesk "/v1/edit" (map (\t -> line [ "set", fst t, snd t ]) e.sets <> [ line [ "all", "1" ] ] <> narrowedBy s) GotBatch ]
    _ -> Tuple s []

  GotBatch got -> case got of
    Left why -> failed "The edit was not taken" why (batched s { batch = Nothing })
    Right lines -> case first lines of
      Nothing -> failed "The edit was not taken" "the desk said nothing" (batched s { batch = Nothing })
      Just r ->
        let
          id = whole 0 r
        in
          Tuple (batched s { batch = Just (batchOf id (whole 1 r) (whole 2 r)) }) [ After 400 (PollBatch id) ]

  PollBatch id -> case s.batch of
    Just b | b.id == id -> Tuple s [ Post MusicDesk "/v1/edits" [ line [ "batch", show id ], line [ "brief", "1" ] ] (GotEdits id) ]
    _ -> Tuple s []

  GotEdits id got -> case s.batch, got of
    Just b, Right lines | b.id == id ->
      let
        -- In brief: one line of counts, then the refused changes.
        sums = fromMaybe [] (find (\r -> cell 0 r == "sum") lines)
        refusals = filter (\r -> cell 0 r /= "sum") lines <#> \r -> { path: cell 0 r, field: cell 1 r, value: cell 2 r, was: cell 3 r, state: cell 4 r, error: cell 5 r, movedTo: cell 6 r }
        changes = whole 1 sums
        written = whole 2 sums
        refused = whole 3 sums
        working = written + refused < changes
        s1 = batched s { batch = Just b { rows = refusals, changes = changes, written = written, refused = refused, files = whole 4 sums, moved = whole 5 sums, working = working } }
      in
        -- A large batch is asked after less often.
        if working then Tuple s1 [ After (if b.asked > 200 then 2000 else 700) (PollBatch id) ]
        -- The files say something else now, and some have moved. The
        -- list is asked for again; what is chosen and typed stays.
        else again s1
    Just b, Left why | b.id == id -> failed "The music desk" why (batched s { batch = Just b { working = false } })
    _, _ -> Tuple s []

  UndoBatch -> case s.batch of
    Just b | not b.working -> Tuple (batched s { batch = Just (batchOf b.id b.took b.asked) }) [ Post MusicDesk "/v1/undo" [ line [ "batch", show b.id ] ] GotBatch ]
    _ -> Tuple s []

  -- What is not yet written is not written. The answer is the batch
  -- in brief, as any asking after it gets.
  StopBatch -> case s.batch of
    Just b | b.working && b.id > 0 -> Tuple s [ Post MusicDesk "/v1/stop" [ line [ "batch", show b.id ] ] (GotEdits b.id) ]
    _ -> Tuple s []

  ForgetBatch -> Tuple (batched s { batch = Nothing }) []

  GotPending got -> case got of
    Left why -> failed "The movie and TV desk" why s
    Right lines ->
      let
        offersOf id = filter (\r -> cell 0 r == "candidate" && cell 1 r == id) lines <#> \r -> { tmdb: cell 2 r, title: cell 3 r, year: cell 4 r, score: cell 5 r }
      in
        Tuple (review s { pending = filter (\r -> cell 0 r == "file") lines <#> \r -> { id: cell 1 r, name: cell 2 r, folder: cell 3 r, title: cell 4 r, year: cell 5 r, offers: offersOf (cell 1 r) } }) []

  GotWrong host got -> case got of
    Left why -> failed "The marks" why s
    Right lines ->
      let
        marks = lines <#> \r -> { id: whole 0 r, subject: cell 1 r, value: cell 3 r, note: cell 4 r, seenAs: cell 5 r, by: cell 6 r }
      in
        Tuple (review if host == MusicDesk then s { wrongMusic = marks } else s { wrongVideo = marks }) []

  GotHeld host got -> case got of
    Left why -> failed "What is held" why s
    Right lines ->
      let
        held = filter (\x -> x.state /= "restored") (lines <#> \r -> { id: whole 0 r, file: cell 2 r, was: cell 3 r, state: cell 5 r, error: cell 6 r })
        moving = not (null (filter (\x -> x.state == "asked" || x.state == "restore_asked") held))
      in
        Tuple (review if host == MusicDesk then s { heldMusic = held } else s { heldVideo = held })
          (if moving && s.tab == ReviewTab then [ After 1200 Refresh ] else [])

  Assign file tmdb
    | tmdb == "" -> Tuple s { said = "Type the movie's TMDB number first." } []
    | otherwise -> Tuple s { said = "Asking TMDB about " <> tmdb <> "." } [ Post VideoDesk "/v1/assign" [ line [ "file", file ], line [ "tmdb", tmdb ] ] (Did VideoDesk "Assigned. The next run of the renamer names it.") ]

  Settle host id how -> Tuple s [ Post host "/v1/settle" [ line [ "id", show id ], line [ "how", how ] ] (Did host ("Settled as " <> how <> ".")) ]

  AskTakeOut host ids -> Tuple s [ Post host "/v1/quarantine" (map (\i -> line [ "mark", show i ]) ids <> [ line [ "dry", "1" ] ]) (GotDry host ids) ]

  GotDry host ids got -> case got of
    Left why -> failed "It cannot be taken out" why s
    Right lines ->
      let
        said = if host == MusicDesk then map (cell 0) lines else lines <#> \r -> cell 2 r <> (if cell 4 r == "" then "" else "  (stays: " <> cell 4 r <> ")")
      in
        Tuple (sheet s { sheet = DrySheet { host, marks: ids, lines: said } }) []

  TakeOut -> case s.sheet of
    DrySheet d -> Tuple (sheet s { sheet = NoSheet }) [ Post d.host "/v1/quarantine" (map (\i -> line [ "mark", show i ]) d.marks) (Did d.host "Taken out of the library. It is held, and can be put back.") ]
    _ -> Tuple s []

  PutBack host id -> Tuple s [ Post host "/v1/restore" [ line [ "id", show id ] ] (Did host "Put back.") ]

  -- What would go is asked first, and shown.
  AskDiscard files
    | null files -> Tuple s []
    | otherwise -> Tuple s [ Post VideoDesk "/v1/discard" (map (\f -> line [ "file", f ]) files <> [ line [ "dry", "1" ] ]) (GotDiscard files) ]

  GotDiscard files got -> case got of
    Left why -> failed "It cannot be thrown away" why s
    Right lines ->
      Tuple (sheet s { sheet = ThrowSheet { files, lines: lines <#> \r -> cell 2 r <> (if cell 4 r /= "" then "  (stays: " <> cell 4 r <> ")" else if cell 3 r == "" then "" else "  \x2192  " <> cell 3 r) } }) []

  Discard -> case s.sheet of
    ThrowSheet t -> Tuple (sheet s { sheet = NoSheet }) [ Post VideoDesk "/v1/discard" (map (\f -> line [ "file", f ]) t.files) Discarded ]
    _ -> Tuple s []

  -- What went is gone from the lists in the page too, where they are,
  -- so nothing is asked for again and no list moves.
  Discarded got -> case got of
    Left why -> failed "Nothing was thrown away" why s
    Right lines ->
      let
        gone = map (cell 0) (filter (\r -> cell 4 r == "") lines)
        stayed = filter (_ /= "") (map (cell 4) lines)
        -- Where a thing went is a path; for one that was not on disk
        -- the desk says so in its place.
        moved = length (filter (\r -> cell 4 r == "" && String.take 1 (cell 3 r) == "/") lines)
        isGone id = id `elem` gone
        closing = case s.detail of
          Just d -> isGone d.id
          Nothing -> false
        s1 = s
          { movies = filter (\m -> not (isGone m.id)) s.movies
          , movieTotal = s.movieTotal - length (filter (\m -> isGone m.id) s.movies)
          , episodes = filter (\e -> not (isGone e.id)) s.episodes
          , detail = if closing then Nothing else s.detail
          , said = case stayed of
              [] ->
                show (length gone) <> (if length gone == 1 then " file is" else " files are") <> " out of the database"
                  <> (if moved == length gone then ", and in the trash." else ". " <> show moved <> " went to the trash: the rest were not on disk any more.")
              _ -> show (length gone) <> " thrown away, " <> show (length stayed) <> " stayed: " <> fromMaybe "" (first stayed)
          }
        s2 = windowed (remarked (choose (filter (not <<< isGone) s1.picked) (if closing then detailed s1 else s1)))
      in
        Tuple s2 (reviewing s2)

  GotTrash got -> case got of
    Right lines | Just r <- first lines -> Tuple (review s { trashFiles = whole 0 r, trashBytes = cell 1 r }) []
    _ -> Tuple s []

  Did host what got -> case got of
    Left why -> failed "It was not done" why s
    Right lines ->
      let
        -- The movie and TV desk answers a move with a line for each
        -- thing, and the reason at its end when it stayed where it was.
        refusals = if host == VideoDesk then filter (_ /= "") (map (\r -> cell (length r - 1) r) (filter (\r -> length r == 2 || length r == 5) lines)) else []
      in
        Tuple s { said = fromMaybe what (first refusals) } (reviewing s <> fileAgain s)

  OpenFile id ->
    let
      s1 = detailed s { detail = Just { id, file: Nothing, as: "movie", marks: [], q: "", year: "", asked: false, found: [], show: Nothing, season: "", episodes: "", number: "", at: "", extra: [], big: Nothing, offerKind: "", offers: [] } }
    in
      Tuple s1 (fileAgain s1 <> fileMarks s1)

  CloseFile -> Tuple (detailed s { detail = Nothing }) []

  GotFile id got -> case s.detail, got of
    Just d, Right lines | d.id == id ->
      case find (\r -> cell 0 r == "file") lines of
        Nothing -> Tuple (detailed s { detail = Nothing, said = "The library has no such file." }) []
        Just r ->
          let
            file =
              { kind: cell 2 r
              , name: cell 3 r
              , folder: cell 4 r
              , path: cell 5 r
              , stage: cell 6 r
              , readTitle: cell 7 r
              , readYear: cell 8 r
              , seconds: whole 9 r
              , height: cell 10 r
              , codec: cell 11 r
              , bytes: cell 12 r
              , matched:
                  (filter (\m -> cell 0 m == "movie") lines <#> \m -> cell 2 m <> (if cell 3 m == "" then "" else " (" <> cell 3 m <> ")") <> "  \x00b7  TMDB " <> cell 1 m <> "  \x00b7  " <> cell 4 m <> ", " <> cell 5 m <> "%")
                    <> (filter (\m -> cell 0 m == "episode") lines <#> \m -> cell 2 m <> " S" <> cell 3 m <> " E" <> cell 4 m <> (if cell 5 m == "" then "" else "  " <> cell 5 m) <> "  \x00b7  TMDB " <> cell 1 m <> "  \x00b7  " <> cell 6 m <> ", " <> cell 7 m <> "%")
              , subs: filter (\m -> cell 0 m == "sub") lines <#> \m -> { kind: cell 1 m, lang: cell 2 m, name: cell 3 m, path: cell 4 m, note: cell 5 m }
              , pics: filter (\m -> cell 0 m == "art") lines <#> \m -> { kind: cell 1 m, there: cell 2 m == "1" }
              , wants: filter (\m -> cell 0 m == "want") lines <#> cell 1
              }
            first' = d.file == Nothing
            d1 = d { file = Just file, as = if first' then file.kind else d.as, q = if first' then file.readTitle else d.q, year = if first' then file.readYear else d.year }
            s1 = detailed s { detail = Just d1 }
          in
            -- A file that is waiting, with a title read from its name,
            -- is looked for at once: that search is the first thing wanted.
            if first' && file.stage == "staging" && null file.matched && d1.q /= "" && map _.assign (caps s.video) == Just true then step Find s1
            else Tuple s1 []
    Just d, Left why | d.id == id -> failed "The movie and TV desk" why s
    _, _ -> Tuple s []

  GotFileMarks id got -> case s.detail, got of
    Just d, Right lines | d.id == id -> Tuple (remarked s { detail = Just d { marks = lines <#> \r -> { subject: cell 0 r, kind: cell 1 r, value: cell 2 r, id: whole 3 r } } }) []
    _, _ -> Tuple s []

  -- The file is a movie, or an episode of a show, whatever the renamer
  -- read it as. What TMDB answered for the other kind is put away.
  SayKind kind -> case s.detail of
    Just d | d.as /= kind -> Tuple (detailed s { detail = Just d { as = kind, found = [], asked = false, show = Nothing } }) []
    _ -> Tuple s []

  TypeFind text -> typing (_ { q = text })
  TypeYear text -> typing (_ { year = text })
  TypeSeason text -> typing (_ { season = text })
  TypeEpisodes text -> typing (_ { episodes = text })
  TypeTmdb text -> typing (_ { number = text })
  TypeAt text -> typing (_ { at = text })

  Find -> case s.detail of
    Just d | trim d.q /= "" ->
      let
        kind = if d.as == "episode" then "tv" else "movie"
        q = trim d.q
        asking =
          if isImdb q then [ line [ "imdb", q ] ]
          -- A number alone is a TMDB number: that one movie or show.
          else if isJust (Int.fromString q) then [ line [ "tmdb", q ] ]
          else [ line [ "q", q ] ] <> (if kind == "movie" && isJust (Int.fromString (trim d.year)) then [ line [ "year", trim d.year ] ] else [])
      in
        Tuple s { said = "Asking TMDB." } [ Post VideoDesk "/v1/search" ([ line [ "kind", kind ] ] <> asking) (GotFound d.id) ]
    _ -> Tuple s { said = "Type a title or an IMDB id (tt and digits) to look for." } []

  GotFound id got -> case s.detail, got of
    Just d, Right lines | d.id == id ->
      Tuple
        ( answered s
            { said = if null lines then "TMDB has nothing by that." else ""
            , detail = Just d { asked = true, found = lines <#> \r -> { tmdb: cell 0 r, title: cell 1 r, original: cell 2 r, date: cell 3 r, overview: cell 4 r, poster: cell 5 r } }
            }
        )
        []
    Just d, Left why | d.id == id -> failed "TMDB was not asked" why s
    _, _ -> Tuple s []

  PickShow found -> case s.detail of
    Just d -> Tuple (answered s { detail = Just d { show = Just found } }) []
    Nothing -> Tuple s []

  AssignNumber -> case s.detail of
    Just d -> step (Assign d.id (trim d.number)) s
    Nothing -> Tuple s []

  AssignEpisode -> case s.detail of
    Just d -> case d.show, Int.fromString (trim d.season), numbersIn d.episodes of
      Nothing, _, _ -> Tuple s { said = "Find the show and choose it first." } []
      _, Nothing, _ -> Tuple s { said = "Type the season. The specials are season 0." } []
      _, _, [] -> Tuple s { said = "Type the episode, or several with commas for a file that holds more than one." } []
      Just found, Just season, eps ->
        Tuple s { said = "Asking TMDB about that season." }
          [ Post VideoDesk "/v1/assign-episode"
              ([ line [ "file", d.id ], line [ "show", found.tmdb ], line [ "season", show season ] ] <> map (\e -> line [ "episode", show e ]) eps)
              (Did VideoDesk "Assigned. The next run of the renamer names it.")
          ]
    Nothing -> Tuple s []

  AssignFolder -> case s.detail of
    Just d -> case d.show, map _.folder d.file of
      Just found, Just folder ->
        let
          -- The files chosen under Review, when some are; otherwise
          -- every waiting file of that folder, whichever queue it is in.
          picked = filter (_ `elem` listKeys s) s.picked
          files =
            if s.tab == ReviewTab && not (null picked) then nub (picked <> [ d.id ])
            else nub (map _.id (filter (\w -> w.folder == folder) s.waiting) <> map _.id (filter (\p -> p.folder == folder) s.pending) <> [ d.id ])
        in
          if null files then Tuple s { said = "No waiting file is in that folder." } []
          else Tuple s { said = "Reading " <> show (length files) <> " names against " <> found.title <> "." } [ Post VideoDesk "/v1/assign-show" ([ line [ "show", found.tmdb ] ] <> map (\f -> line [ "file", f ]) files) GotFolder ]
      _, _ -> Tuple s { said = "Find the show and choose it first." } []
    Nothing -> Tuple s []

  GotFolder got -> case got of
    Left why -> failed "The show was not said" why s
    Right lines ->
      let
        placed = length (filter (\r -> cell 1 r /= "") lines)
        refused = filter (\r -> cell 2 r /= "") lines
      in
        -- Each file's answer is a line of its own in the console.
        Tuple
          ( noted (lines <#> \r -> "File " <> cell 0 r <> ": " <> (if cell 1 r /= "" then cell 1 r else cell 2 r))
              (choose [] s { said = show placed <> " placed." <> (if null refused then "" else " " <> show (length refused) <> " keep the show as a hint and need their season and episode said.") })
          )
          (reviewing s <> fileAgain s)

  AddStill -> case s.detail of
    Just d -> case secondsOf d.at, map _.seconds d.file of
      Just sec, Just long | long > 0 && sec >= 0 && sec < long -> Tuple (detailed s { detail = Just d { extra = nub (d.extra <> [ sec * 1000 / long ]) } }) []
      _, _ -> Tuple s { said = "Type a time inside the file: minutes, or minutes:seconds." } []
    Nothing -> Tuple s []

  Enlarge which -> case s.detail of
    Just d -> Tuple (enlarged s { detail = Just d { big = which } }) []
    Nothing -> Tuple s []

  -- One of the file's own subtitles named for a language, so a player
  -- finds it. The desk renames it and nothing else.
  SubName path lang -> case s.detail of
    Just d -> Tuple s { said = "Naming it." } [ Post VideoDesk "/v1/sub-name" [ line [ "file", d.id ], line [ "path", path ], line [ "lang", lang ] ] (Told "Named.") ]
    Nothing -> Tuple s []

  SubOut path -> case s.detail of
    Just d -> Tuple s { said = "Putting it aside." } [ Post VideoDesk "/v1/sub-out" [ line [ "file", d.id ], line [ "path", path ] ] (Told "Put aside.") ]
    Nothing -> Tuple s []

  -- subdl asked now, for these languages of this file.
  SubFetch langs -> case s.detail of
    Just d | not (null langs) -> Tuple s { said = "Asking subdl. Each file it has is read against the video before it is kept." } [ Post VideoDesk "/v1/sub-fetch" ([ line [ "file", d.id ] ] <> map (\l -> line [ "lang", l ]) langs) (Told "subdl was asked.") ]
    _ -> Tuple s []

  -- TMDB's pictures of one kind for this title. Asking for the kind
  -- that is showing puts them away.
  ArtOffers kind -> case s.detail of
    Just d
      | d.offerKind == kind -> Tuple (detailed s { detail = Just d { offerKind = "", offers = [] } }) []
      | otherwise -> Tuple s { said = "Asking TMDB for its pictures." } [ Post VideoDesk "/v1/art-offers" [ line [ "file", d.id ], line [ "kind", kind ] ] (GotOffers d.id kind) ]
    Nothing -> Tuple s []

  GotOffers id kind got -> case s.detail, got of
    Just d, Right lines | d.id == id ->
      Tuple
        ( detailed s
            { detail = Just d { offerKind = kind, offers = lines <#> \r -> { path: cell 0 r, width: cell 1 r, height: cell 2 r, lang: cell 3 r } }
            , said = if null lines then "TMDB has no " <> kind <> " for it." else "Choose one. The picture that is there now is kept aside in the folder, not deleted."
            }
        )
        []
    Just d, Left why | d.id == id -> failed "TMDB's pictures" why s
    _, _ -> Tuple s []

  ArtSet kind path -> case s.detail of
    Just d ->
      Tuple (detailed s { detail = Just d { offerKind = "", offers = [] }, said = "Fetching that picture." })
        [ Post VideoDesk "/v1/art-set" [ line [ "file", d.id ], line [ "kind", kind ], line [ "path", path ] ] ArtDone ]
    Nothing -> Tuple s []

  -- A picture that was set is asked for again wherever it is shown.
  ArtDone got -> step (Told "The picture is changed." got) (case got of
    Right _ -> s { art = s.art + 1 }
    Left _ -> s)

  -- The file sent through the renamer again as what it already is.
  Again -> case s.detail of
    Just d -> Tuple s { said = "Sending it back to its queue." } [ Post VideoDesk "/v1/again" [ line [ "file", d.id ] ] (Told "Sent back.") ]
    Nothing -> Tuple s []

  -- What the desk answered in words, said as it came, and the file
  -- looked at again.
  Told what got -> case got of
    Left why -> failed "It was not done" why s
    Right lines ->
      let
        words = filter (_ /= "") (map (\r -> trim (cell 0 r)) lines)
      in
        Tuple s { said = if null words then what else String.joinWith "  \x00b7  " words } (reviewing s <> fileAgain s)

  -- A list has been scrolled. Its window follows, and near the end of
  -- what has come, more is asked for.
  Scrolled pane at seen full ->
    let
      -- Cards are held twelve to a group, and the groups are the rows
      -- of their list (Desk.View.cardsOf).
      grouped n = (n + 11) / 12
      total = case pane, s.tab of
        GenrePane, _ -> length s.genres + 1
        ArtistPane, _ -> length s.artists + 1
        AlbumPane, _ -> length s.albums + 1
        RowsPane, MusicTab -> length s.tracks
        RowsPane, MoviesTab -> grouped (length s.movies)
        RowsPane, TvTab -> grouped (length s.shows)
        RowsPane, ReviewTab -> 0
      was = case pane of
        GenrePane -> s.wins.genre
        ArtistPane -> s.wins.artist
        AlbumPane -> s.wins.album
        RowsPane -> s.wins.rows
      now =
        if pane == RowsPane && s.tab /= MusicTab then windowFor 3 2 total at seen full
        else windowFor 30 20 total at seen full
      s0 = if pane == RowsPane then s { rowsAt = at } else s
      s1 =
        if now == was then s0
        else case pane of
          GenrePane -> s0 { wins { genre = now } }
          ArtistPane -> s0 { wins { artist = now } }
          AlbumPane -> s0 { wins { album = now } }
          RowsPane -> s0 { wins { rows = now } }
      shown = if s.tab == MusicTab then length s.tracks else length s.movies
      whole' = if s.tab == MusicTab then s.trackTotal else s.movieTotal
    in
      if pane == RowsPane && (s.tab == MusicTab || s.tab == MoviesTab) && shown < whole' && full - at - seen < 2.0 * seen then step More s1
      else Tuple s1 []

  ToggleConsole -> Tuple s { console = not s.console, rev { console = s.rev.console + 1 } } []

  GotWaiting got -> case got of
    Left why -> failed "The movie and TV desk" why s
    Right lines -> Tuple (review s { waiting = lines <#> \r -> { id: cell 0 r, name: cell 1 r, folder: cell 2 r, title: cell 3 r, year: cell 4 r, hint: cell 5 r, hintName: cell 6 r } }) []
  where
  -- A column's choice becomes this. When it is not the rows it had,
  -- everything the column narrows is asked for again; the other
  -- columns keep what they have chosen.
  narrowTo col sel =
    let
      s1 = (setSel col sel s) { rev { sel = s.rev.sel + 1 } }
    in
      if sel.picked == (selOf col s).picked then Tuple s1 [] else load s1

  batchOf id took asking = { id, took, asked: asking, changes: 0, written: 0, refused: 0, files: 0, moved: 0, rows: [], working: true }

  typing change = case s.detail of
    Just d -> Tuple s { detail = Just (change d) } []
    Nothing -> Tuple s []

  fileAgain x = case x.detail of
    Just d -> [ Post VideoDesk "/v1/file" [ line [ "file", d.id ] ] (GotFile d.id) ]
    Nothing -> []

  fileMarks x = case x.detail of
    Just d -> [ Post VideoDesk "/v1/marked" [ line [ "subject", d.id ] ] (GotFileMarks d.id) ]
    Nothing -> []

  first :: forall a. Array a -> Maybe a
  first = find (const true)

readCaps :: Rows -> Caps
readCaps lines =
  { edits: flag "edits"
  , assign: flag "assign"
  , quarantine: flag "quarantine"
  , fields: rest "fields"
  , reasons: rest "reasons"
  }
  where
  rest name = catMaybes (fromMaybe [] (map (drop 1) (find (\r -> cell 0 r == name) lines)))
  flag name = rest name == [ "1" ]

readTrack :: Array (Maybe String) -> Track
readTrack r =
  { path: cell 0 r
  , audio: cell 1 r
  , title: cell 2 r
  , artist: cell 3 r
  , albumArtist: cell 4 r
  , album: cell 5 r
  , date: cell 6 r
  , originalDate: cell 7 r
  , genre: cell 8 r
  , disc: cell 9 r
  , track: cell 10 r
  , ms: whole 11 r
  , codec: cell 12 r
  , composer: cell 20 r
  }

readMovie :: Array (Maybe String) -> Movie
readMovie r =
  { id: cell 0 r
  , tmdb: cell 1 r
  , title: cell 2 r
  , year: cell 3 r
  , stage: cell 4 r
  , path: cell 5 r
  , height: cell 6 r
  , codec: cell 7 r
  , bytes: cell 8 r
  , source: cell 10 r
  }
