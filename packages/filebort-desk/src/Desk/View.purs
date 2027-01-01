-- | What the page shows. It only reads the state and says what happened;
-- | every decision is Desk.Model's.
-- |
-- | The page is in parts, and a part is drawn again only when its own
-- | number in `State.rev` changes. A row of a list is not drawn again
-- | when it is chosen: its class and its marks follow the state by
-- | themselves. That is what lets a television's remote keep its place
-- | in a list while rows are chosen, and a box keep its cursor while it
-- | is typed in.
module Desk.View
  ( app
  ) where

import Prelude

import Control.Alt ((<|>))
import Data.Array (elem, filter, find, length, null)
import Data.Int (floor)
import Data.Maybe (Maybe(..), fromMaybe, isJust, maybe)
import Data.Number as Number
import Data.Number.Format (fixed, toStringWith)
import Data.String (Pattern(..), lastIndexOf)
import Data.String as String
import Data.Foldable (for_, lookup)
import Data.Tuple (Tuple(..))
import Deku.Attribute (Attribute, cb, cb', prop', unsafeAttribute)
import Deku.Control (blank, elementify2, text, text_, (<#~>))
import Deku.Core (Nut)
import Deku.Do as Deku
import Deku.Hooks (useMemoized)
import Desk.Model (Action(..), Caps, Choice(..), Col(..), Detail, FileInfo, Host(..), Known(..), MarkOn, MarkRow, Sheet(..), State, Tab(..), Val, caps, initial, listKeys, marksOf, shared, stillsAt)
import Effect (Effect)
import FRP.Event (Event, filterMap, mapAccum)
import Web.DOM.Element as Element
import Web.Event.Event as WE
import Web.HTML.HTMLInputElement as Input
import Web.UIEvent.KeyboardEvent as KE
import Web.UIEvent.MouseEvent as ME

type Att = Event (Attribute Void)

h :: String -> Array Att -> Array Nut -> Nut
h = elementify2

at :: String -> String -> Att
at key v = pure (unsafeAttribute { key, value: prop' v })

atE :: String -> Event String -> Att
atE key = map \v -> unsafeAttribute { key, value: prop' v }

on :: String -> (WE.Event -> Effect Unit) -> Att
on key f = pure (unsafeAttribute { key, value: cb' (cb f) })

-- | Pass a state through only when the chosen number has changed.
distinctOn :: (State -> Int) -> Event State -> Event State
distinctOn key = filterMap identity <<< mapAccum go (-1)
  where
  go prev s = Tuple (key s) (if prev == key s then Nothing else Just s)

reasonSaid :: String -> String
reasonSaid = case _ of
  "wrong_item" -> "Not what it says it is"
  "wrong_tags" -> "Wrong names or tags"
  "bad_copy" -> "Bad copy"
  "duplicate" -> "Duplicate"
  "other" -> "Something else"
  word -> word

fieldSaid :: String -> String
fieldSaid = case _ of
  "album_artist" -> "Album artist"
  "original_date" -> "First released"
  "title" -> "Title"
  "artist" -> "Artist"
  "album" -> "Album"
  "date" -> "Date"
  "genre" -> "Genre"
  "disc" -> "Disc"
  "track" -> "Track"
  "composer" -> "Composer"
  word -> word

lengthSaid :: Int -> String
lengthSaid ms = show (seconds / 60) <> ":" <> (if seconds `mod` 60 < 10 then "0" else "") <> show (seconds `mod` 60)
  where
  seconds = ms / 1000

sizeSaid :: String -> String
sizeSaid bytes = case Number.fromString bytes of
  Just n | n >= 1.0e9 -> toStringWith (fixed 1) (n / 1.0e9) <> " GB"
  Just n | n >= 1.0e6 -> show (floor (n / 1.0e6)) <> " MB"
  _ -> ""

nameOf :: String -> String
nameOf path = maybe path (\i -> String.drop (i + 1) path) (lastIndexOf (Pattern "/") path)

app :: (Action -> Effect Unit) -> Event State -> Nut
app push states = Deku.do
  state <- useMemoized (states <|> pure initial)
  navEv <- useMemoized (distinctOn _.rev.nav state)
  colsEv <- useMemoized (distinctOn _.rev.cols state)
  rowsEv <- useMemoized (distinctOn _.rev.rows state)
  pickEv <- useMemoized (distinctOn _.rev.pick state)
  panelEv <- useMemoized (distinctOn _.rev.panel state)
  batchEv <- useMemoized (distinctOn _.rev.batch state)
  detailEv <- useMemoized (distinctOn _.rev.detail state)
  foundEv <- useMemoized (distinctOn _.rev.found state)
  bigEv <- useMemoized (distinctOn _.rev.big state)
  consoleEv <- useMemoized (distinctOn _.rev.console state)
  sheetEv <- useMemoized (distinctOn _.rev.sheet state)
  reviewEv <- useMemoized (distinctOn _.rev.review state)
  let
    button :: String -> Action -> String -> Nut
    button cls action label = h "button" [ at "class" cls, at "type" "button", on "click" \_ -> push action ] [ text_ label ]

    typing :: (String -> Action) -> WE.Event -> Effect Unit
    typing say e = for_ (WE.target e >>= Input.fromEventTarget) \box -> Input.value box >>= push <<< say

    entered :: Action -> WE.Event -> Effect Unit
    entered action e = for_ (KE.fromEvent e) \k -> when (KE.key k == "Enter") (push action)

    -- A row is chosen by a click, a tap, Enter or the space bar. With
    -- the shift key it is chosen with every row since the last one.
    choosing :: String -> Array Att
    choosing key =
      [ at "tabindex" "0"
      , on "click" \e -> push (Toggle key (maybe false ME.shiftKey (ME.fromEvent e)))
      , on "keydown" \e -> for_ (KE.fromEvent e) \k ->
          when (KE.key k == "Enter" || KE.key k == " ") do
            WE.preventDefault e
            push (Toggle key (KE.shiftKey k))
      ]

    -- A movie's card or an episode's row is opened, to be seen whole.
    opening :: String -> Array Att
    opening key =
      [ at "tabindex" "0"
      , on "click" \_ -> push (OpenFile key)
      , on "keydown" \e -> for_ (KE.fromEvent e) \k -> when (KE.key k == "Enter") (push (OpenFile key))
      ]

    -- And chosen, for marking many at once, by a control of its own.
    picker :: String -> Nut
    picker key =
      h "button"
        [ at "class" "picker"
        , at "type" "button"
        , at "title" "Choose, to mark several at once"
        , on "click" \e -> WE.stopPropagation e *> push (Toggle key (maybe false ME.shiftKey (ME.fromEvent e)))
        , on "keydown" WE.stopPropagation
        ]
        [ text_ "\x2713" ]

    -- The class of a row, and its marks, follow the state without the
    -- row being drawn again.
    chosenClass :: State -> String -> String -> Att
    chosenClass s cls key = atE "class" ((pure s <|> pickEv) <#> \x -> if key `elem` x.picked then cls <> " on" else cls)

    badges :: State -> String -> Nut
    badges s key = (pure s <|> pickEv) <#~> \x -> badgesOf (marksOf x key)

    badgesOf :: Array MarkOn -> Nut
    badgesOf these =
      h "span" [ at "class" "badges" ]
        ( these <#> \m -> case m.kind of
            "favorite" -> h "span" [ at "class" "badge fav", at "title" "A favorite" ] [ text_ "\x2605" ]
            "wrong" -> h "span" [ at "class" "badge wrong", at "title" "Marked as wrong. Settle it under Review." ] [ text_ ("\x2691 " <> reasonSaid m.value) ]
            _ ->
              h "button"
                [ at "class" "badge label"
                , at "type" "button"
                , at "title" "Take this label off"
                , on "click" \e -> WE.stopPropagation e *> push (Unmark m.id)
                ]
                [ text_ ("#" <> m.value) ]
        )

    -- The picture in a file's folder. Where there is none the desk
    -- answers 404 and the picture takes itself out of the page.
    picture :: String -> Nut
    picture file =
      h "img"
        [ at "src" ("video/v1/poster/" <> file)
        , at "loading" "lazy"
        , at "alt" ""
        , on "error" \e -> for_ (WE.target e >>= Element.fromEventTarget) (Element.setAttribute "class" "off")
        ]
        []

    tabButton :: Tab -> String -> Nut
    tabButton tab label =
      h "button"
        [ atE "class" (navEv <#> \s -> if s.tab == tab then "tab on" else "tab")
        , at "type" "button"
        , on "click" \_ -> push (Go tab)
        ]
        [ text_ label ]

    away :: String -> Known -> Nut
    away what = case _ of
      Away why -> h "p" [ at "class" "away" ] [ text_ (what <> " is not answering (" <> why <> "), so it is not shown.") ]
      _ -> blank

    filters :: State -> Nut
    filters s =
      h "div" [ at "class" "filters" ]
        ( ( if s.tab == MusicTab || s.tab == MoviesTab then
              [ chip Nothing "Everything", chip (Just "favorite") "\x2605 Favorites", chip (Just "wrong") "\x2691 Marked wrong", chip (Just "label") "# Labelled" ]
            else []
          )
            <> (if isJust s.sounds && s.only == Nothing then [ button "chip on" (Only Nothing) "One marked sound \x2715" ] else [])
            <> [ button "chip" Refresh "\x21bb Ask again" ]
        )
      where
      chip kind label = button (if s.only == kind && not (isJust s.sounds && kind == Nothing) then "chip on" else "chip") (Only kind) label

    column :: Col -> String -> Choice -> Array Val -> Nut
    column col title choice values =
      h "div" [ at "class" "col" ]
        [ h "h2" [] [ text_ title ]
        , h "div" [ at "class" "vals" ]
            ( [ value Any ("All (" <> show (length values) <> ")") "" ]
                <> (values <#> \v -> case v.value of
                      Nothing -> value Without "(says nothing)" (show v.count)
                      Just "" -> value Without "(says nothing)" (show v.count)
                      Just word -> value (Is word) word (show v.count))
            )
        ]
      where
      value to label count =
        h "button"
          [ at "class" (if choice == to then "val on" else "val"), at "type" "button", on "click" \_ -> push (Pick col to) ]
          [ h "span" [] [ text_ label ], h "small" [] [ text_ count ] ]

    sortHead :: State -> String -> String -> Nut
    sortHead s name label =
      h "th" []
        [ h "button" [ at "class" "sort", at "type" "button", on "click" \_ -> push (SortBy name) ]
            [ text_ (label <> (if s.sort == name then (if s.desc then " \x25bc" else " \x25b2") else "")) ]
        ]

    more :: Int -> Int -> Nut
    more shown total =
      if shown < total then h "p" [ at "class" "more" ] [ text_ (show shown <> " of " <> show total <> " shown. "), button "btn" More "Show more" ]
      else h "p" [ at "class" "more" ] [ text_ (show total <> (if total == 1 then " row." else " rows.")) ]

    list :: State -> Nut
    list s = case s.tab of
      MusicTab ->
        h "div" [ at "class" "list" ]
          [ h "table" [ at "class" "rows" ]
              [ h "thead" []
                  [ h "tr" []
                      [ h "th" [] [], sortHead s "title" "Title", sortHead s "artist" "Artist", sortHead s "album" "Album", sortHead s "year" "Year", sortHead s "genre" "Genre"
                      , h "th" [] [ text_ "#" ], h "th" [] [ text_ "Kind" ], h "th" [] [ text_ "Length" ]
                      ]
                  ]
              , h "tbody" []
                  ( s.tracks <#> \t ->
                      h "tr" ([ chosenClass s "row" t.path, at "title" t.path ] <> choosing t.path)
                        [ h "td" [] [ badges s t.path ]
                        , h "td" [ at "class" "main" ] [ text_ (if t.title == "" then nameOf t.path else t.title) ]
                        , h "td" [] [ text_ t.artist ]
                        , h "td" [] [ text_ t.album ]
                        , h "td" [] [ text_ (String.take 4 (if t.originalDate == "" then t.date else t.originalDate)) ]
                        , h "td" [ at "class" (if t.genre == "" then "none" else "") ] [ text_ (if t.genre == "" then "none" else t.genre) ]
                        , h "td" [] [ text_ t.track ]
                        , h "td" [] [ text_ t.codec ]
                        , h "td" [] [ text_ (lengthSaid t.ms) ]
                        ]
                  )
              ]
          , more (length s.tracks) s.trackTotal
          ]
      MoviesTab ->
        h "div" [ at "class" "list" ]
          [ h "div" [ at "class" "sorts" ]
              ( [ Tuple "title" "Title", Tuple "year" "Year", Tuple "added" "Newest", Tuple "size" "Size" ] <#> \(Tuple name label) ->
                  button (if s.sort == name || (s.sort == "" && name == "title") then "chip on" else "chip") (SortBy name) (label <> (if s.sort == name && s.desc then " \x25bc" else ""))
              )
          , h "div" [ at "class" "cards" ]
              ( s.movies <#> \m ->
                  h "div" ([ chosenClass s "card" m.id, at "title" m.path ] <> opening m.id)
                    [ h "div" [ at "class" "poster" ] [ picture m.id, picker m.id ]
                    , h "div" [ at "class" "what" ]
                        [ h "b" [] [ text_ m.title ]
                        , h "span" [] [ text_ (if m.year == "" then "" else " " <> m.year) ]
                        , h "small" []
                            [ text_
                                ( (if m.height == "" || m.height == "0" then "" else m.height <> "p ") <> m.codec <> " " <> sizeSaid m.bytes
                                    <> (if m.stage == "library" then "" else " \x00b7 " <> m.stage)
                                    <> (if m.tmdb == "" then " \x00b7 not placed" else "")
                                )
                            ]
                        , badges s m.id
                        ]
                    ]
              )
          , more (length s.movies) s.movieTotal
          ]
      TvTab -> case s.open of
        Nothing ->
          h "div" [ at "class" "list" ]
            [ h "div" [ at "class" "cards" ]
                ( s.shows <#> \show_ ->
                    h "button" [ at "class" "card", at "type" "button", on "click" \_ -> push (OpenShow show_) ]
                      [ h "div" [ at "class" "poster" ] [ picture show_.file ]
                      , h "div" [ at "class" "what" ]
                          [ h "b" [] [ text_ show_.name ]
                          , h "span" [] [ text_ (if show_.year == "" then "" else " " <> show_.year) ]
                          , h "small" [] [ text_ (show show_.episodes <> " episodes in " <> show show_.seasons <> (if show_.seasons == 1 then " season" else " seasons")) ]
                          ]
                      ]
                )
            , more (length s.shows) (length s.shows)
            ]
        Just show_ ->
          h "div" [ at "class" "list" ]
            [ h "p" [ at "class" "crumb" ] [ button "btn" CloseShow "\x2039 Shows", h "b" [] [ text_ (" " <> show_.name) ] ]
            , h "table" [ at "class" "rows" ]
                [ h "thead" [] [ h "tr" [] [ h "th" [] [], h "th" [] [ text_ "Episode" ], h "th" [] [ text_ "Title" ], h "th" [] [ text_ "Picture" ], h "th" [] [ text_ "File" ] ] ]
                , h "tbody" []
                    ( s.episodes <#> \e ->
                        h "tr" ([ chosenClass s "row" e.id, at "title" e.path ] <> opening e.id)
                          [ h "td" [] [ picker e.id, badges s e.id ]
                          , h "td" [] [ text_ ("S" <> two e.season <> "E" <> two e.episode) ]
                          , h "td" [ at "class" "main" ] [ text_ e.title ]
                          , h "td" [] [ text_ ((if e.height == "" || e.height == "0" then "" else e.height <> "p ") <> e.codec) ]
                          , h "td" [] [ text_ (nameOf e.path) ]
                          ]
                    )
                ]
            ]
      ReviewTab -> blank
      where
      two n = (if n < 10 then "0" else "") <> show n

    tagBox :: State -> String -> Nut
    tagBox s field =
      h "label" [ at "class" "tag" ]
        [ h "span" [] [ text_ (fieldSaid field) ]
        , h "input"
            [ at "type" "text"
            , at "value" (fromMaybe (fromMaybe "" (shared s field)) (lookup field s.typed))
            , at "placeholder" (if isJust (shared s field) then "" else "they differ: left as they are")
            , on "input" (typing (TypeField field))
            ]
            []
        ]

    batchSaid :: State -> Nut
    batchSaid s = case s.batch of
      Nothing -> blank
      Just b ->
        let
          failures = filter (\e -> e.state == "failed") b.rows
          moved = filter (\e -> e.movedTo /= "") b.rows
          written = length (filter (\e -> e.state == "applied") b.rows)
        in
          h "div" [ at "class" "batch" ]
            ( [ h "h3" [] [ text_ (if b.working then "Writing tags\x2026" else "Tags written") ]
              , h "p" []
                  [ text_
                      ( show written <> " of " <> show (length b.rows) <> " changes written"
                          <> (if null failures then "" else ", " <> show (length failures) <> " refused")
                          <> ", in " <> show b.took <> " of " <> show b.asked <> " files"
                          <> (if b.took < b.asked then " (the rest are not files the catalog has read)" else "")
                          <> "."
                      )
                  ]
              ]
                <> (if null failures then [] else [ h "ul" [ at "class" "fails" ] (failures <#> \e -> h "li" [] [ text_ (nameOf e.path <> ": " <> e.error) ]) ])
                <> (if null moved then [] else [ h "p" [] [ text_ (show (length moved) <> " changes moved a file to the place its new tags name.") ] ])
                <> (if b.working then [] else [ h "p" [ at "class" "acts" ] [ button "btn" UndoBatch "Undo this", button "btn quiet" ForgetBatch "Done" ] ])
            )

    side :: State -> Nut
    side s =
      if s.tab == ReviewTab then blank
      else
        h "div" [ at "class" "side" ]
          ( [ h "h2" [] [ text_ (show count <> " chosen") ]
            , h "p" [ at "class" "acts" ] [ button "btn quiet" ChooseAll "All shown", button "btn quiet" ChooseNone "None" ]
            ]
              <>
                ( if count == 0 then [ h "p" [ at "class" "hint" ] [ text_ "Choose rows with a click, a tap or Enter. Shift takes every row since the last." ] ]
                  else
                    [ h "p" [ at "class" "acts" ]
                        [ button "btn" (Favorite true) "\x2605 Favorite"
                        , button "btn quiet" (Favorite false) "Not a favorite"
                        , button "btn warn" OpenWrong "\x2691 Wrong\x2026"
                        , button "btn" OpenLabel "# Label\x2026"
                        ]
                    ]
                )
              <>
                ( case s.tab, map _.edits (caps s.music), count > 0 of
                    MusicTab, Just true, true ->
                      [ h "div" [ at "class" "tags" ]
                          ( [ h "h3" [] [ text_ "Tags" ] ]
                              <> map (tagBox s) (maybe [] _.fields (caps s.music))
                              <> [ h "p" [ at "class" "acts" ] [ button "btn go" ApplyEdit ("Write to " <> show count <> (if count == 1 then " file" else " files")) ]
                                 , h "p" [ at "class" "hint" ] [ text_ "Only the boxes you change are written. The file, the catalog and, where the new tags name another place, the file's name all follow." ]
                                 ]
                          )
                      ]
                    MusicTab, Just false, _ -> [ h "p" [ at "class" "hint" ] [ text_ "This desk was started without kid3-cli, so it keeps marks and edits no tags." ] ]
                    _, _, _ -> []
                )
              <> (if count == 1 then [ h "p" [ at "class" "where" ] [ text_ (fromMaybe "" (find (_ `elem` s.picked) (listKeys s) >>= pathOf)) ] ] else [])
          )
      where
      count = length (filter (_ `elem` listKeys s) s.picked)
      pathOf key = case s.tab of
        MusicTab -> Just key
        MoviesTab -> map _.path (find (\m -> m.id == key) s.movies)
        TvTab -> map _.path (find (\e -> e.id == key) s.episodes)
        ReviewTab -> Nothing

    sheetOf :: State -> Nut
    sheetOf s = case s.sheet of
      NoSheet -> blank
      WrongSheet w ->
        modal "What is wrong with it?"
          [ h "div" [ at "class" "reasons" ]
              (reasons <#> \r -> button (if w.reason == r then "chip on" else "chip") (SetReason r) (reasonSaid r))
          , h "input" [ at "type" "text", at "class" "wide", at "placeholder" "A note, if it helps", at "value" w.note, on "input" (typing TypeNote), on "keydown" (entered SayWrong) ] []
          , h "p" [ at "class" "acts" ] [ button "btn warn" SayWrong "Mark as wrong", button "btn quiet" CloseSheet "Leave it" ]
          ]
      LabelSheet l ->
        modal "Label"
          [ h "input" [ at "type" "text", at "class" "wide", at "placeholder" "A word of your own", at "value" l.word, on "input" (typing TypeLabel), on "keydown" (entered SayLabel) ] []
          , h "p" [ at "class" "acts" ] [ button "btn go" SayLabel "Label them", button "btn quiet" CloseSheet "Leave it" ]
          ]
      DrySheet d ->
        modal "Take this out of the library?"
          [ h "p" [] [ text_ (if null d.lines then "Nothing would move: the library no longer holds it." else "These are moved to the quarantine folder. Nothing is deleted, and each can be put back.") ]
          , h "ul" [ at "class" "going" ] (d.lines <#> \l -> h "li" [] [ text_ l ])
          , h "p" [ at "class" "acts" ] ((if null d.lines then [] else [ button "btn warn" TakeOut "Take out" ]) <> [ button "btn quiet" CloseSheet "Leave it" ])
          ]
      where
      reasons = case caps (if s.tab == MusicTab then s.music else s.video) of
        Just c | not (null c.reasons) -> c.reasons
        _ -> [ "wrong_item", "wrong_tags", "bad_copy", "duplicate", "other" ]
      modal title kids = h "div" [ at "class" "sheet" ] [ h "div" [ at "class" "box" ] ([ h "h2" [] [ text_ title ] ] <> kids) ]

    clock :: Int -> String
    clock total = (if total >= 3600 then show (total / 3600) <> ":" <> two ((total / 60) `mod` 60) else show (total / 60)) <> ":" <> two (total `mod` 60)
      where
      two n = (if n < 10 then "0" else "") <> show n

    stageSaid :: String -> String
    stageSaid = case _ of
      "staging" -> "waiting to be named"
      "buffer" -> "named, waiting to be moved"
      "library" -> "in the library"
      word -> word

    still :: Detail -> FileInfo -> Int -> Nut
    still d f point =
      h "button" [ at "class" "still", at "type" "button", on "click" \_ -> push (Enlarge (Just point)) ]
        [ h "img" [ at "src" ("video/v1/still/" <> d.id <> "/" <> show point), at "loading" "lazy", at "alt" "" ] []
        , h "span" [] [ text_ (clock (f.seconds * point / 1000)) ]
        ]

    identify :: State -> Detail -> FileInfo -> Nut
    identify s d f =
      if f.stage == "missing" then
        h "p" [ at "class" "hint" ] [ text_ "This file is not where the library says it is, so it cannot be named." ]
      else if map _.assign (caps s.video) /= Just true then
        h "p" [ at "class" "hint" ] [ text_ "This desk has no TMDB key, so nothing is looked up or assigned here." ]
      else
        h "div" [ at "class" "identify" ]
          [ h "h3" [] [ text_ "What is this?" ]
          , h "p" [ at "class" "acts" ]
              [ button (if episode then "chip" else "chip on") (SayKind "movie") "A movie"
              , button (if episode then "chip on" else "chip") (SayKind "episode") "An episode of a show"
              ]
          , if f.stage == "staging" then blank
            else
              h "p" [ at "class" "hint" ]
                [ text_
                    ( (if f.stage == "quarantined" then "This file is held out of the library." else "This file is already named.")
                        <> " Saying what it is sends it back to the queue, and the next run of the renamer names it and puts it away as that. What it leaves behind, its NFO and pictures, goes to the quarantine folder."
                    )
                ]
          , if d.as == f.kind || f.stage /= "staging" then blank
            else
              h "p" [ at "class" "hint" ]
                [ text_
                    ( "The renamer read this as " <> (if f.kind == "episode" then "an episode" else "a movie") <> ", from the queue it arrived in. Saying what it is moves the file to the "
                        <> (if episode then "TV" else "movie")
                        <> " queue, and the next run names it there."
                    )
                ]
          , h "p" [ at "class" "acts" ]
              ( [ h "input" [ at "type" "text", at "class" "grow", at "placeholder" "A title, a TMDB number, or an IMDB id such as tt0113277", at "value" d.q, on "input" (typing TypeFind), on "keydown" (entered Find) ] [] ]
                  <> (if episode then [] else [ h "input" [ at "type" "text", at "inputmode" "numeric", at "class" "year", at "placeholder" "year", at "value" d.year, on "input" (typing TypeYear), on "keydown" (entered Find) ] [] ])
                  <> [ button "btn go" Find "Ask TMDB" ]
              )
          , (pure s <|> foundEv) <#~> \x -> case x.detail of
              Nothing -> blank
              Just dx ->
                h "div" []
                  [ h "ul" [ at "class" "found" ]
                      ( dx.found <#> \r ->
                          h "li" []
                            [ if r.poster == "" then h "div" [ at "class" "thumb" ] []
                              else h "img" [ at "class" "thumb", at "src" ("https://image.tmdb.org/t/p/w92" <> r.poster), at "loading" "lazy", at "referrerpolicy" "no-referrer", at "alt" "" ] []
                            , h "div" []
                                [ h "b" [] [ text_ r.title ]
                                , h "span" [] [ text_ (" " <> String.take 4 r.date) ]
                                , h "small" [] [ text_ ((if r.original == "" || r.original == r.title then "" else r.original <> "  \x00b7  ") <> "TMDB " <> r.tmdb) ]
                                , h "p" [] [ text_ r.overview ]
                                ]
                            , if episode then button (if map _.tmdb dx.show == Just r.tmdb then "btn go" else "btn") (PickShow r) "This show"
                              else button "btn go" (Assign dx.id r.tmdb) "It is this"
                            ]
                      )
                  , case episode, dx.show of
                      true, Just chosen ->
                        h "div" [ at "class" "episode" ]
                          [ h "p" [] [ text_ "Show: ", h "b" [] [ text_ (chosen.title <> " " <> String.take 4 chosen.date) ] ]
                          , h "p" [ at "class" "acts" ]
                              [ h "input" [ at "type" "text", at "inputmode" "numeric", at "class" "year", at "placeholder" "season", at "value" dx.season, on "input" (typing TypeSeason) ] []
                              , h "input" [ at "type" "text", at "class" "year", at "placeholder" "episode", at "value" dx.episodes, on "input" (typing TypeEpisodes), on "keydown" (entered AssignEpisode) ] []
                              , button "btn go" AssignEpisode "It is this episode"
                              ]
                          , h "p" [ at "class" "acts" ]
                              [ button "btn" AssignFolder
                                  ( if x.tab == ReviewTab && chosenHere x > 0 then "The " <> show (chosenHere x + (if dx.id `elem` x.picked then 0 else 1)) <> " chosen files are this show"
                                    else "Every waiting file in \x201c" <> f.folder <> "\x201d is this show"
                                  )
                              ]
                          , h "p" [ at "class" "hint" ] [ text_ "That keeps the show as a hint on every one of those files and reads each file's season and episode from its name. A file with no season and episode in its name keeps the hint and waits for you to say its episode. The console lists what happened to each." ]
                          ]
                      _, _ -> blank
                  ]
          , if episode then blank
            else
              h "p" [ at "class" "acts" ]
                [ h "input" [ at "type" "text", at "inputmode" "numeric", at "class" "number", at "placeholder" "TMDB number", at "value" d.number, on "input" (typing TypeTmdb), on "keydown" (entered AssignNumber) ] []
                , button "btn" AssignNumber "It is this number"
                ]
          ]
      where
      episode = d.as == "episode"
      chosenHere x = length (filter (_ `elem` listKeys x) x.picked)

    detailOf :: State -> Nut
    detailOf s = case s.detail of
      Nothing -> blank
      Just d ->
        h "div" [ at "class" "sheet file" ]
          [ h "div" [ at "class" "box wide" ]
              ( [ h "p" [ at "class" "acts head" ] [ h "h2" [] [ text_ (maybe "Asking\x2026" _.name d.file) ], button "btn quiet" CloseFile "\x2715 Close" ] ]
                  <> case d.file of
                    Nothing -> []
                    Just f ->
                      [ h "p" [ at "class" "where" ] [ text_ f.path ]
                      , h "p" [ at "class" "facts" ]
                          [ text_
                              ( (if f.kind == "episode" then "Episode" else "Movie") <> "  \x00b7  " <> stageSaid f.stage
                                  <> (if f.seconds > 0 then "  \x00b7  " <> clock f.seconds else "")
                                  <> (if f.height == "" || f.height == "0" then "" else "  \x00b7  " <> f.height <> "p " <> f.codec)
                                  <> (if sizeSaid f.bytes == "" then "" else "  \x00b7  " <> sizeSaid f.bytes)
                              )
                          ]
                      , if null f.matched then h "p" [ at "class" "hint" ] [ text_ "Not matched to anything." ]
                        else h "ul" [ at "class" "matched" ] (f.matched <#> \m -> h "li" [] [ text_ m ])
                      , h "p" [ at "class" "acts" ]
                          [ (pure s <|> pickEv) <#~> \x -> badgesOf (maybe [] _.marks x.detail)
                          , button "btn" (Favorite true) "\x2605 Favorite"
                          , button "btn quiet" (Favorite false) "Not a favorite"
                          , button "btn warn" OpenWrong "\x2691 Wrong\x2026"
                          , button "btn" OpenLabel "# Label\x2026"
                          ]
                      , h "h3" [] [ text_ "Stills: the opening, the body, and the last tenth, where the credits are. Open one to see it large." ]
                      , if f.seconds <= 0 then h "p" [ at "class" "hint" ] [ text_ "No length is known for this file, so no stills are taken." ]
                        else h "div" [ at "class" "stills" ] (map (still d f) (stillsAt <> d.extra))
                      , if f.seconds <= 0 then blank
                        else
                          h "p" [ at "class" "acts" ]
                            [ h "input" [ at "type" "text", at "class" "number", at "placeholder" "minutes or m:ss", at "value" d.at, on "input" (typing TypeAt), on "keydown" (entered AddStill) ] []
                            , button "btn" AddStill "Show that moment"
                            ]
                      , identify s d f
                      ]
              )
          , (pure s <|> bigEv) <#~> \x -> case x.detail >>= \dx -> map (Tuple dx.id) dx.big of
              Nothing -> blank
              Just (Tuple id point) ->
                h "button" [ at "class" "bigstill", at "type" "button", at "title" "Close", on "click" \_ -> push (Enlarge Nothing) ]
                  [ h "img" [ at "src" ("video/v1/still/" <> id <> "/" <> show point <> "/big"), at "alt" "" ] [] ]
          ]

    wrongList :: Host -> Maybe Caps -> Array MarkRow -> Nut
    wrongList host door marks =
      if null marks then h "p" [ at "class" "hint" ] [ text_ "Nothing." ]
      else
        h "ul" [ at "class" "marks" ]
          ( marks <#> \m ->
              h "li" []
                [ h "div" []
                    [ h "b" [] [ text_ (if m.seenAs == "" then m.subject else m.seenAs) ]
                    , h "span" [ at "class" "badge wrong" ] [ text_ (reasonSaid m.value) ]
                    , h "small" [] [ text_ ((if m.note == "" then "" else m.note <> "  ") <> (if m.by == "" then "" else "(" <> m.by <> ")")) ]
                    ]
                , h "p" [ at "class" "acts" ]
                    ( (if host == MusicDesk then [ button "btn" (ShowSound m.subject) "Show it" ] else [])
                        <> [ button "btn" (Settle host m.id "fixed") "Fixed", button "btn quiet" (Settle host m.id "dismissed") "Not wrong" ]
                        <> (if map _.quarantine door == Just true then [ button "btn warn" (AskTakeOut host [ m.id ]) "Take out\x2026" ] else [])
                    )
                ]
          )

    reviewOf :: State -> Nut
    reviewOf s =
      h "div" [ at "class" "review" ]
        ( ( case caps s.video of
              Nothing -> []
              Just door ->
                [ h "h2" [] [ text_ "Movies the renamer could not place" ]
                , if null s.pending then h "p" [ at "class" "hint" ] [ text_ "Nothing." ]
                  else
                    h "ul" [ at "class" "marks" ]
                      ( s.pending <#> \p ->
                          h "li" []
                            [ h "div" [ chosenClass s "pickrow" p.id ] [ picker p.id, h "b" [] [ text_ p.name ], h "small" [] [ text_ ("in " <> p.folder <> ", read as " <> p.title <> (if p.year == "" then "" else " (" <> p.year <> ")")) ] ]
                            , if door.assign then
                                h "p" [ at "class" "acts" ]
                                  ( (p.offers <#> \o -> button "btn" (Assign p.id o.tmdb) (o.title <> (if o.year == "" then "" else " (" <> o.year <> ")") <> " \x00b7 " <> o.score))
                                      <> [ button "btn go" (OpenFile p.id) "Look and identify\x2026" ]
                                  )
                              else h "p" [ at "class" "hint" ] [ text_ "This desk has no TMDB key, so a movie is not assigned here." ]
                            ]
                      )
                , h "h2" [] [ text_ "Episodes the renamer could not place" ]
                , if null s.waiting then h "p" [ at "class" "hint" ] [ text_ "Nothing." ]
                  else
                    h "ul" [ at "class" "marks" ]
                      ( s.waiting <#> \w ->
                          h "li" []
                            [ h "div" [ chosenClass s "pickrow" w.id ]
                                [ picker w.id
                                , h "b" [] [ text_ w.name ]
                                , h "small" [] [ text_ ("in " <> w.folder <> (if w.title == "" then "" else ", read as " <> w.title)) ]
                                , if w.hint == "" then blank
                                  else h "span" [ at "class" "badge label", at "title" "The show said for this file. The renamer looks for no other. It still needs a season and episode." ] [ text_ ("show: " <> (if w.hintName == "" then "TMDB " <> w.hint else w.hintName)) ]
                                ]
                            , h "p" [ at "class" "acts" ] [ button (if door.assign then "btn go" else "btn") (OpenFile w.id) "Look and identify\x2026" ]
                            ]
                      )
                , h "h2" [] [ text_ "Marked wrong: movies and TV" ]
                , wrongList VideoDesk (Just door) s.wrongVideo
                ]
          )
            <>
              ( case caps s.music of
                  Nothing -> []
                  Just door -> [ h "h2" [] [ text_ "Marked wrong: music" ], wrongList MusicDesk (Just door) s.wrongMusic ]
              )
            <> [ h "h2" [] [ text_ "Held out of the library" ]
               , if null s.heldMusic && null s.heldVideo then h "p" [ at "class" "hint" ] [ text_ "Nothing." ]
                 else h "ul" [ at "class" "marks" ] (map (heldRow MusicDesk) s.heldMusic <> map (heldRow VideoDesk) s.heldVideo)
               ]
        )
      where
      heldRow host x =
        h "li" []
          [ h "div" [] [ h "b" [] [ text_ (nameOf x.was) ], h "small" [] [ text_ (x.was <> (if x.state == "held" then "" else "  \x00b7 " <> x.state) <> (if x.error == "" then "" else "  \x00b7 " <> x.error)) ] ]
          , h "p" [ at "class" "acts" ]
              ( (if host == VideoDesk && x.state == "held" && x.file /= "" then [ button "btn go" (OpenFile x.file) "Look and identify\x2026" ] else [])
                  <> (if x.state == "held" || x.state == "failed" then [ button "btn" (PutBack host x.id) "Put back" ] else [])
              )
          ]

  h "div" [ at "class" "desk" ]
    [ h "header" [ at "class" "top" ]
        [ h "h1" [] [ text_ "filebort ", h "b" [] [ text_ "desk" ] ]
        , h "nav" [] [ tabButton MusicTab "Music", tabButton MoviesTab "Movies", tabButton TvTab "TV", tabButton ReviewTab "Review" ]
        , h "div" [ at "class" "find" ]
            [ h "input" [ at "type" "search", at "placeholder" "Find", at "aria-label" "Find", on "input" (typing TypeQ), on "keydown" (entered Search) ] []
            , button "btn" Search "Find"
            ]
        ]
    , navEv <#~> \s -> h "div" [ at "class" "under" ] [ away "The music desk" s.music, away "The movie and TV desk" s.video, filters s ]
    -- What was just said, by the control that opens the console.
    , h "button" [ atE "class" (state <#> \s -> if s.said == "" then "said quiet" else "said"), at "type" "button", at "title" "Open the console", on "click" \_ -> push ToggleConsole ]
        [ h "b" [] [ text_ "Console" ], h "span" [ at "role" "status" ] [ text (state <#> _.said) ] ]
    , h "div" [ atE "class" (consoleEv <#> \s -> if s.console then "console open" else "console") ]
        [ h "p" [ at "class" "acts head" ] [ h "h2" [] [ text_ "Console" ], button "btn quiet" ToggleConsole "\x2715 Hide" ]
        , consoleEv <#~> \s ->
            if null s.log then h "p" [ at "class" "hint" ] [ text_ "Nothing has been said yet." ]
            else h "ol" [ at "class" "log" ] (s.log <#> \l -> h "li" [] [ text_ l ])
        ]
    , h "div" [ atE "class" (navEv <#> \s -> if s.tab == MusicTab then "cols" else "cols off") ]
        [ colsEv <#~> \s -> h "div" [ at "class" "three" ] [ column Genre "Genre" s.genre s.genres, column Artist "Artist" s.artist s.artists, column Album "Album" s.album s.albums ] ]
    , h "main" [ atE "class" (navEv <#> \s -> if s.tab == ReviewTab then "work off" else "work") ]
        [ rowsEv <#~> list
        , h "aside" [] [ panelEv <#~> side, batchEv <#~> batchSaid ]
        ]
    , h "div" [ atE "class" (navEv <#> \s -> if s.tab == ReviewTab then "reviewing" else "reviewing off") ] [ reviewEv <#~> reviewOf ]
    , detailEv <#~> detailOf
    , sheetEv <#~> sheetOf
    ]
