-- | Everything the page knows and every way it changes. `update` is the
-- | whole behaviour of the page: it takes what happened and what was,
-- | and gives what is and what to ask a door for next. Nothing here
-- | touches a browser, so it can be read, and tested, by itself.
module Desk.Model
  ( Action(..)
  , Batch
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
  , Pending
  , Series
  , Sheet(..)
  , State
  , Tab(..)
  , Track
  , Val
  , caps
  , initial
  , listKeys
  , marksOf
  , pageSize
  , shared
  , update
  ) where

import Prelude

import Data.Array (catMaybes, drop, elem, filter, find, findIndex, index, length, nub, null, slice)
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

-- | What a column narrows the list to: anything, files whose tag says
-- | nothing, or one value.
data Choice = Any | Without | Is String

derive instance Eq Choice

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

type Held = { id :: Int, was :: String, state :: String, error :: String }

type EditRow = { path :: String, field :: String, value :: String, was :: String, state :: String, error :: String, movedTo :: String }

type Batch = { id :: Int, took :: Int, asked :: Int, rows :: Array EditRow, working :: Boolean }

data Sheet
  = NoSheet
  | WrongSheet { reason :: String, note :: String }
  | LabelSheet { word :: String }
  | DrySheet { host :: Host, marks :: Array Int, lines :: Array String }

type State =
  { music :: Known
  , video :: Known
  , tab :: Tab
  , q :: String
  , only :: Maybe String
  , seq :: Int
  , loading :: Boolean
  , said :: String
  -- music
  , genre :: Choice
  , artist :: Choice
  , album :: Choice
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
  , last :: Maybe String
  , marksOn :: Array MarkOn
  , sheet :: Sheet
  , typed :: Array (Tuple String String)
  , batch :: Maybe Batch
  -- review
  , pending :: Array Pending
  , numbers :: Array (Tuple String String)
  , wrongMusic :: Array MarkRow
  , wrongVideo :: Array MarkRow
  , heldMusic :: Array Held
  , heldVideo :: Array Held
  -- Which part of the page has to be drawn again. A part is drawn when
  -- its number changes, and typing changes none of them, so a box
  -- being typed in is never replaced under the cursor.
  , rev :: { nav :: Int, cols :: Int, rows :: Int, pick :: Int, panel :: Int, sheet :: Int, review :: Int }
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
  , genre: Any
  , artist: Any
  , album: Any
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
  , last: Nothing
  , marksOn: []
  , sheet: NoSheet
  , typed: []
  , batch: Nothing
  , pending: []
  , numbers: []
  , wrongMusic: []
  , wrongVideo: []
  , heldMusic: []
  , heldVideo: []
  , rev: { nav: 0, cols: 0, rows: 0, pick: 0, panel: 0, sheet: 0, review: 0 }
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
  | Pick Col Choice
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
  | GotBatch (Either String Rows)
  | PollBatch Int
  | GotEdits Int (Either String Rows)
  | UndoBatch
  | ForgetBatch
  -- review
  | GotPending (Either String Rows)
  | GotWrong Host (Either String Rows)
  | GotHeld Host (Either String Rows)
  | TypeNumber String String
  | Assign String String
  | Settle Host Int String
  | AskTakeOut Host (Array Int)
  | GotDry Host (Array Int) (Either String Rows)
  | TakeOut
  | PutBack Host Int
  | Did Host String (Either String Rows)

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
doorOf s = if s.tab == MusicTab then MusicDesk else VideoDesk

-- | What a row of the list on show is chosen by: a music file's path,
-- | a movie's or an episode's file id.
listKeys :: State -> Array String
listKeys s = case s.tab of
  MusicTab -> map _.path s.tracks
  MoviesTab -> map _.id s.movies
  TvTab -> map _.id s.episodes
  ReviewTab -> []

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

chosen :: State -> Array { key :: String, subject :: String, called :: String }
chosen s = filter (\x -> x.key `elem` s.picked) (subjects s)

-- | The open marks on a row of the list on show.
marksOf :: State -> String -> Array MarkOn
marksOf s key = case find (\x -> x.key == key) (subjects s) of
  Nothing -> []
  Just x -> filter (\m -> m.subject == x.subject) s.marksOn

-- | What the chosen tracks say in a field: the value they share, or
-- | nothing when they differ.
shared :: State -> String -> Maybe String
shared s field = case nub (map get (filter (\t -> t.path `elem` s.picked) s.tracks)) of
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

cols :: State -> State
cols s = s { rev { cols = s.rev.cols + 1 } }

rows :: State -> State
rows s = s { rev { rows = s.rev.rows + 1, pick = s.rev.pick + 1, panel = s.rev.panel + 1 } }

pick :: State -> State
pick s = s { rev { pick = s.rev.pick + 1, panel = s.rev.panel + 1 } }

panel :: State -> State
panel s = s { rev { panel = s.rev.panel + 1 } }

sheet :: State -> State
sheet s = s { rev { sheet = s.rev.sheet + 1 } }

review :: State -> State
review s = s { rev { review = s.rev.review + 1 } }

narrowing :: String -> Choice -> Rows
narrowing name = case _ of
  Any -> []
  Without -> [ line [ "without", name ] ]
  Is value -> [ line [ name, value ] ]

asked :: String -> Rows
asked q = if q == "" then [] else [ line [ "q", q ] ]

-- | The list is asked for again from its start, with nothing chosen.
fresh :: State -> State
fresh s = s { seq = s.seq + 1, loading = true, picked = [], last = Nothing, typed = [] }

load :: State -> Tuple State (Array Cmd)
load s0 = case s.tab of
  MusicTab
    | not (here s.music) -> Tuple (rows s { loading = false, tracks = [], trackTotal = 0 }) []
    | otherwise -> case s.only, s.sounds of
        Just kind, Nothing -> Tuple s (values <> [ Post MusicDesk "/v1/marks" [ line [ "kind", kind ], line [ "limit", "2000" ] ] (GotSounds s.seq) ])
        _, _ -> Tuple s (values <> [ tracksFrom s 0 ])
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
  values =
    [ Post Catalog "/v1/values" ([ line [ "of", "genre" ] ] <> asked s.q) (GotValues Genre s.seq)
    , Post Catalog "/v1/values" ([ line [ "of", "artist" ] ] <> narrowing "genre" s.genre <> asked s.q) (GotValues Artist s.seq)
    , Post Catalog "/v1/values" ([ line [ "of", "album" ] ] <> narrowing "genre" s.genre <> narrowing "artist" s.artist <> asked s.q) (GotValues Album s.seq)
    ]

tracksFrom :: State -> Int -> Cmd
tracksFrom s offset =
  Post Catalog "/v1/query"
    ( narrowing "genre" s.genre <> narrowing "artist" s.artist <> narrowing "album" s.album <> asked s.q
        <> map (\a -> line [ "audio", a ]) (fromMaybe [] s.sounds)
        <> [ line [ "every", "1" ], line [ "offset", show offset ], line [ "limit", show pageSize ] ]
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
      , Post VideoDesk "/v1/marks" [ line [ "kind", "wrong" ] ] (GotWrong VideoDesk)
      , Post VideoDesk "/v1/quarantined" [] (GotHeld VideoDesk)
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
  ids -> [ Post (doorOf s) "/v1/marked" (map (\i -> line [ "subject", i ]) ids) (GotMarksOn s.seq) ]

subjectLines :: State -> Rows
subjectLines s = map (\x -> line [ "subject", x.subject, x.called ]) (chosen s)

failed :: String -> String -> State -> Tuple State (Array Cmd)
failed what why s = Tuple (s { loading = false, said = what <> ": " <> why }) []

update :: Action -> State -> Tuple State (Array Cmd)
update action s = case action of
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

  Go tab -> load (nav s { tab = tab, only = Nothing, sounds = Nothing, sort = "", desc = false, open = Nothing, marksOn = [], batch = Nothing })

  TypeQ text -> Tuple s { q = text } []

  Search -> load (nav s { sounds = if isJust s.only then Nothing else s.sounds })

  Only kind -> load (nav s { only = kind, sounds = Nothing })

  Refresh -> load (nav s)

  Pick col choice ->
    load case col of
      Genre -> s { genre = choice, artist = Any, album = Any }
      Artist -> s { artist = choice, album = Any }
      Album -> s { album = choice }

  SortBy name -> load (if s.sort == name then s { desc = not s.desc } else s { sort = name, desc = false })

  More -> case s.tab of
    MusicTab -> Tuple s { loading = true } [ tracksFrom s (length s.tracks) ]
    MoviesTab -> Tuple s { loading = true } [ moviesFrom s (length s.movies) ]
    _ -> Tuple s []

  GotValues col seq got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left why -> failed "The library's catalog" why s
        Right lines ->
          let
            values = lines <#> \r -> { value: join (index r 0), count: whole 1 r }
          in
            Tuple
              ( cols case col of
                  Genre -> s { genres = values }
                  Artist -> s { artists = values }
                  Album -> s { albums = values }
              )
              []

  GotSounds seq got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left why -> failed "The music desk" why s
        Right lines -> case nub (map (cell 1) lines) of
          [] -> Tuple (rows s { loading = false, sounds = Just [], tracks = [], trackTotal = 0, said = "Nothing is marked that way." }) []
          ids -> let s1 = s { sounds = Just ids } in Tuple s1 [ tracksFrom s1 0 ]

  GotTracks seq more got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left why -> failed "The library's catalog" why s
        Right lines ->
          let
            new = map readTrack lines
            s1 = rows s
              { loading = false
              , tracks = if more then s.tracks <> new else new
              , trackTotal = fromMaybe (if more then s.trackTotal else 0) (map (whole 22) (first lines))
              , said = ""
              }
          in
            Tuple s1 (marking s1)

  ShowSound audio -> load (nav s { tab = MusicTab, only = Nothing, sounds = Just [ audio ], genre = Any, artist = Any, album = Any, q = "" })

  GotMovies seq more got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left why -> failed "The movie and TV desk" why s
        Right lines ->
          let
            new = map readMovie lines
            s1 = rows s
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
        Right lines -> Tuple (rows s { loading = false, said = "", shows = lines <#> \r -> { id: cell 0 r, name: cell 1 r, year: cell 2 r, episodes: whole 3 r, seasons: whole 4 r, files: whole 5 r, file: cell 6 r } }) []

  OpenShow show -> load (nav s { open = Just show })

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
        ( pick
            if not (null between) then s { picked = nub (s.picked <> between), last = Just key }
            else if key `elem` s.picked then s { picked = filter (_ /= key) s.picked, last = Just key }
            else s { picked = s.picked <> [ key ], last = Just key }
        )
        []

  ChooseAll -> Tuple (pick s { picked = listKeys s }) []

  ChooseNone -> Tuple (pick s { picked = [], last = Nothing, typed = [] }) []

  GotMarksOn seq got
    | seq /= s.seq -> Tuple s []
    | otherwise -> case got of
        Left _ -> Tuple s []
        Right lines -> Tuple (pick s { marksOn = lines <#> \r -> { subject: cell 0 r, kind: cell 1 r, value: cell 2 r, id: whole 3 r } }) []

  Favorite yes
    | null s.picked -> Tuple s []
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
    Right _ -> Tuple s { said = what } (marking s)

  TypeField field value -> Tuple s { typed = filter (\t -> fst t /= field) s.typed <> [ Tuple field value ] } []

  ApplyEdit ->
    let
      changed = filter (\t -> shared s (fst t) /= Just (snd t)) s.typed
    in
      if null changed || null s.picked then Tuple s { said = "Nothing was changed in the boxes." } []
      else
        Tuple (panel s { typed = [], batch = Just { id: 0, took: 0, asked: length s.picked, rows: [], working: true }, said = "" })
          [ Post MusicDesk "/v1/edit"
              (map (\t -> line [ "set", fst t, snd t ]) changed <> map (\p -> line [ "file", p ]) s.picked)
              GotBatch
          ]

  GotBatch got -> case got of
    Left why -> failed "The edit was not taken" why (panel s { batch = Nothing })
    Right lines -> case first lines of
      Nothing -> failed "The edit was not taken" "the desk said nothing" (panel s { batch = Nothing })
      Just r ->
        let
          id = whole 0 r
        in
          Tuple (panel s { batch = Just { id, took: whole 1 r, asked: whole 2 r, rows: [], working: true } }) [ After 400 (PollBatch id) ]

  PollBatch id -> case s.batch of
    Just b | b.id == id -> Tuple s [ Post MusicDesk "/v1/edits" [ line [ "batch", show id ] ] (GotEdits id) ]
    _ -> Tuple s []

  GotEdits id got -> case s.batch, got of
    Just b, Right lines | b.id == id ->
      let
        edits = lines <#> \r -> { path: cell 0 r, field: cell 1 r, value: cell 2 r, was: cell 3 r, state: cell 4 r, error: cell 5 r, movedTo: cell 6 r }
        working = not (null (filter (\e -> e.state == "asked") edits))
        s1 = panel s { batch = Just b { rows = edits, working = working } }
      in
        if working then Tuple s1 [ After 700 (PollBatch id) ]
        -- The files say something else now, and some have moved.
        else load s1
    Just b, Left why | b.id == id -> failed "The music desk" why (panel s { batch = Just b { working = false } })
    _, _ -> Tuple s []

  UndoBatch -> case s.batch of
    Just b | not b.working -> Tuple (panel s { batch = Just b { working = true, rows = [] } }) [ Post MusicDesk "/v1/undo" [ line [ "batch", show b.id ] ] GotBatch ]
    _ -> Tuple s []

  ForgetBatch -> Tuple (panel s { batch = Nothing }) []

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
        held = filter (\x -> x.state /= "restored") (lines <#> \r -> { id: whole 0 r, was: cell 3 r, state: cell 5 r, error: cell 6 r })
        moving = not (null (filter (\x -> x.state == "asked" || x.state == "restore_asked") held))
      in
        Tuple (review if host == MusicDesk then s { heldMusic = held } else s { heldVideo = held })
          (if moving && s.tab == ReviewTab then [ After 1200 Refresh ] else [])

  TypeNumber file text -> Tuple s { numbers = filter (\t -> fst t /= file) s.numbers <> [ Tuple file text ] } []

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

  Did host what got -> case got of
    Left why -> failed "It was not done" why s
    Right lines ->
      let
        -- The movie and TV desk answers a move with a line for each
        -- thing, and the reason at its end when it stayed where it was.
        refusals = if host == VideoDesk then filter (_ /= "") (map (\r -> cell (length r - 1) r) (filter (\r -> length r == 2 || length r == 5) lines)) else []
      in
        Tuple s { said = fromMaybe what (first refusals) } (reviewing s)
  where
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
