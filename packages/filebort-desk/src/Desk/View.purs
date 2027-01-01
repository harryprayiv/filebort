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
import Data.Array (elem, filter, find, index, length, null, range, slice)
import Data.Int (floor, toNumber)
import Data.Maybe (Maybe(..), fromMaybe, isJust, maybe)
import Data.Number as Number
import Data.Number.Format (fixed, toStringWith)
import Data.String (Pattern(..), contains, lastIndexOf)
import Data.String as String
import Data.Foldable (for_, lookup)
import Data.Tuple (Tuple(..))
import Deku.Attribute (Attribute, attr, cb, cb', prop', unsafeAttribute)
import Deku.Control (blank, elementify2, text, text_, (<#~>))
import Deku.Core (Nut)
import Deku.DOM as D
import Deku.Do as Deku
import Deku.Hooks (useMemoized)
import Desk.Model (Action(..), Caps, Choice(..), Col(..), Detail, FileInfo, Host(..), Known(..), MarkOn, MarkRow, Movie, Pane(..), Series, Sheet(..), State, Tab(..), Track, Win, caps, choiceOf, chosenCount, chosenRow, colSaid, heldIn, initial, listKeys, marksOf, selOf, shared, shownIn, stillsAt)
import Effect (Effect)
import Effect.Ref as Ref
import Effect.Timer (setTimeout)
import FRP.Event (Event, filterMap, mapAccum)
import Web.DOM.Element as Element
import Web.DOM.ParentNode (QuerySelector(..))
import Web.Event.Event as WE
import Web.HTML (window)
import Web.HTML.HTMLDocument as HTMLDocument
import Web.HTML.HTMLElement as HTMLElement
import Web.HTML.Window (document)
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

-- | What the head of a column shows: its count, whether anything is
-- | chosen in it, and how many values its box shows when it is typed in.
headOf :: Col -> State -> { said :: String, chosen :: Boolean, shown :: Int, searched :: Boolean }
headOf col s =
  { said: colSaid col s
  , chosen: not (null (selOf col s).picked)
  , shown: length (shownIn col s)
  , searched: String.trim (selOf col s).find /= ""
  }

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

-- | Pass a state through only when what is read from it has changed.
distinctBy :: forall k. Eq k => (State -> k) -> Event State -> Event State
distinctBy key = filterMap identity <<< mapAccum go Nothing
  where
  go prev s = Tuple (Just (key s)) (if prev == Just (key s) then Nothing else Just s)

-- | Where the focus is: on nothing (or on the page itself, which is
-- | where a browser leaves it when what had it is taken out of the
-- | page), on a list, or on something a person put it on.
data Focus = OnNothing | OnAList | Elsewhere

derive instance Eq Focus

focusNow :: Effect Focus
focusNow = do
  active <- window >>= document >>= HTMLDocument.activeElement
  case active of
    Nothing -> pure OnNothing
    Just el -> do
      let e = HTMLElement.toElement el
      cls <- Element.className e
      pure (if Element.tagName e == "BODY" then OnNothing else if contains (Pattern "vlist") cls then OnAList else Elsewhere)

-- | Whether a row is wholly in view in its list, so that giving it the
-- | focus scrolls nothing.
whollySeen :: Element.Element -> Effect Boolean
whollySeen el = do
  list <- Element.closest (QuerySelector ".vlist") el
  case list of
    Nothing -> pure false
    Just box -> do
      r <- Element.getBoundingClientRect el
      b <- Element.getBoundingClientRect box
      pure (r.top >= b.top - 1.0 && r.bottom <= b.bottom + 1.0)

-- | `focused` is the key of the row that last had the focus, kept
-- | outside the state because only drawing reads it (keepFocus).
app :: (Action -> Effect Unit) -> Ref.Ref String -> Event State -> Nut
app push focused states = Deku.do
  state <- useMemoized (states <|> pure initial)
  navEv <- useMemoized (distinctOn _.rev.nav state)
  -- Each column from its top, when what it holds has changed.
  genreEv <- useMemoized (distinctOn _.rev.genre state)
  artistEv <- useMemoized (distinctOn _.rev.artist state)
  albumEv <- useMemoized (distinctOn _.rev.album state)
  -- The rows of each list that are in the page, when its window moves.
  genreWinEv <- useMemoized (distinctBy _.wins.genre state)
  artistWinEv <- useMemoized (distinctBy _.wins.artist state)
  albumWinEv <- useMemoized (distinctBy _.wins.album state)
  rowsWinEv <- useMemoized (distinctBy (\s -> Tuple s.wins.rows s.rev.win) state)
  selEv <- useMemoized (distinctOn _.rev.sel state)
  -- The boxes the columns are searched by, made again only when the
  -- page itself empties one.
  boxEv <- useMemoized (distinctOn _.rev.box state)
  -- What the head of each column says, when it says something else.
  genreHeadEv <- useMemoized (distinctBy (headOf Genre) state)
  artistHeadEv <- useMemoized (distinctBy (headOf Artist) state)
  albumHeadEv <- useMemoized (distinctBy (headOf Album) state)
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

    -- A click with shift takes a run of rows. The browser would also
    -- take the text between as selected, so that is stopped where the
    -- button goes down (ChoosingSelectsNoText). The click still comes.
    noTextTaken :: Att
    noTextTaken = on "mousedown" \e -> for_ (ME.fromEvent e) \m -> when (ME.shiftKey m) (WE.preventDefault e)

    -- Ctrl or cmd with A, while a list has the focus, chooses all of it.
    allByKey :: Att
    allByKey = on "keydown" \e -> for_ (KE.fromEvent e) \k ->
      when ((KE.ctrlKey k || KE.metaKey k) && (KE.key k == "a" || KE.key k == "A")) do
        WE.preventDefault e
        push ChooseAll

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
    chosenClass s cls key = atE "class" ((pure s <|> pickEv) <#> \x -> if x.everything || key `elem` x.picked then cls <> " on" else cls)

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
    picture :: Int -> String -> Nut
    picture art file =
      h "img"
        [ at "src" ("video/v1/poster/" <> file <> (if art > 0 then "?v=" <> show art else ""))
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

    -- A list that has been scrolled says where to. When its window
    -- moves, its rows are made again, and a row that had the focus is
    -- gone: the focus is then on nothing, and the keys that scroll
    -- would scroll nothing. So a list scrolled while the focus is on
    -- nothing takes the focus itself. That moves nothing: the list is
    -- in view already.
    scrolled :: Pane -> WE.Event -> Effect Unit
    scrolled pane e = for_ (WE.currentTarget e >>= Element.fromEventTarget) \el -> do
      to <- Element.scrollTop el
      seen <- Element.clientHeight el
      full <- Element.scrollHeight el
      push (Scrolled pane to seen full)
      onWhat <- focusNow
      when (onWhat == OnNothing) (for_ (HTMLElement.fromElement el) HTMLElement.focus)

    -- A column drawn anew with its first chosen row at the top of what
    -- is seen. The rows are all one height, so the place is that row's
    -- share of the list's height.
    toRow :: Int -> Int -> Array Att
    toRow row total =
      if row <= 0 || total <= 0 then []
      else
        [ pure
            ( attr D.Self \(el :: Element.Element) -> void $ setTimeout 0 do
                full <- Element.scrollHeight el
                Element.setScrollTop (full * toNumber (max 0 (row - 1)) / toNumber total) el
            )
        ]

    -- A list drawn anew at the place it was left (the way back from a
    -- show). It is scrolled there a moment after it is made, when it
    -- is in the page and has its height.
    startingAt :: Number -> Array Att
    startingAt to =
      if to <= 0.0 then []
      else [ pure (attr D.Self \(el :: Element.Element) -> void (setTimeout 0 (Element.setScrollTop to el))) ]

    -- The rows of a list that are in the page, between two spacers as
    -- tall as the rows that are not. The stylesheet says how tall a row
    -- of each list is (--pitch), so it can differ on a phone.
    windowOf :: Int -> Win -> (Int -> Nut) -> Nut
    windowOf total win row =
      h "div" [ at "class" "vinner" ]
        ([ spacer first ] <> (if count > 0 then map row (range first (first + count - 1)) else []) <> [ spacer (total - first - count) ])
      where
      first = max 0 (min win.first (total - 1))
      count = max 0 (min win.count (total - first))

    spacer :: Int -> Nut
    spacer rows = h "div" [ at "class" "vspace", at "style" ("height: calc(var(--pitch) * " <> show (max 0 rows) <> ")") ] []

    -- A row that had the focus when its list's window moved has it
    -- again when it is drawn again, but only when that moves nothing
    -- and takes the focus from nothing: the row is wholly in view, and
    -- the focus is on nothing or on a list.
    --
    -- A browser scrolls to what it gives the focus to. Until
    -- 2027-01-01 the row was given the focus wherever it was, so a
    -- title that had been opened and closed pulled its list back to
    -- itself every time the window moved: measured, thirteen times in
    -- forty turns of the wheel (filebort-desk.allium,
    -- ListMovesOnlyByTheHand). And a box being typed in lost the focus
    -- to the row.
    --
    -- The row is handed over when it is made, which is before it is in
    -- the page, and an element that is not in the page cannot take the
    -- focus: so it is looked at a moment later. Tried without the
    -- wait: the focus fell to the page, and the next key went to the
    -- top of it.
    keepFocus :: String -> Array Att
    keepFocus key =
      [ on "focus" \_ -> Ref.write key focused
      , pure
          ( attr D.Self \(el :: Element.Element) -> do
              had <- Ref.read focused
              when (had == key) $ void $ setTimeout 0 do
                onWhat <- focusNow
                seen <- whollySeen el
                when (onWhat /= Elsewhere && seen) (for_ (HTMLElement.fromElement el) HTMLElement.focus)
          )
      ]

    -- One column (ColumnsHoldSeveralChoices, ColumnIsSearched). Its head
    -- says how many values it holds and how many are chosen, and has
    -- its clear; under it is the column's own box, which narrows what
    -- the column shows; then the All row and the values.
    --
    -- A click on a value makes it the only choice. With ctrl or cmd,
    -- or on the box at its left, it is added or taken out. With shift
    -- every value shown from the last one clicked is taken.
    column :: Col -> Pane -> String -> Event State -> Event State -> Event State -> (State -> Win) -> Nut
    column col pane title resetEv movedEv headEv win =
      h "div" [ at "class" "col" ]
        [ h "div" [ at "class" "colhead" ]
            [ h "h2" [] [ text_ title ]
            , h "span" [ at "class" "count" ] [ text (headEv <#> \s -> (headOf col s).said) ]
            , h "button"
                [ atE "class" (headEv <#> \s -> if (headOf col s).chosen || (headOf col s).searched then "colclear" else "colclear idle")
                , at "type" "button"
                , at "title" ("Back to every " <> String.toLower title <> ", and empty the box")
                , on "click" \_ -> push (ClearCol col)
                ]
                [ text_ "\x2715" ]
            ]
        , h "div" [ at "class" "colfind" ]
            [ boxEv <#~> \s0 ->
                h "input"
                  [ at "type" "search"
                  , at "placeholder" ("Search " <> String.toLower title <> "s")
                  , at "aria-label" ("Search the " <> String.toLower title <> " column")
                  , at "value" (selOf col s0).find
                  , on "input" (typing (TypeCol col))
                  ]
                  []
            , h "button"
                [ atE "class" (headEv <#> \s -> if (headOf col s).searched && (headOf col s).shown > 0 then "btn quiet these" else "btn quiet these off")
                , at "type" "button"
                , at "title" "Add every value shown to what is chosen"
                , on "click" \_ -> push (PickShown col)
                ]
                [ text (headEv <#> \s -> "Choose these " <> show (headOf col s).shown) ]
            ]
        , resetEv <#~> \s0 ->
            h "div" ([ at "class" "vlist vcol", at "tabindex" "-1", on "scroll" (scrolled pane), noTextTaken ] <> toRow (chosenRow col s0) (length (shownIn col s0) + 1))
              [ (pure s0 <|> movedEv) <#~> \s ->
                  let
                    held = shownIn col s
                  in
                    windowOf (length held + 1) (win s) \i ->
                      if i == 0 then allRow s (length (heldIn col s))
                      else case index held (i - 1) of
                        Nothing -> blank
                        Just v -> value s v
              ]
        ]
      where
      allRow s count =
        h "button"
          [ atE "class" ((pure s <|> selEv) <#> \x -> if null (selOf col x).picked then "val all on" else "val all"), at "type" "button", on "click" \_ -> push (Pick col Any) ]
          [ h "span" [ at "class" "word" ] [ text_ ("All (" <> show count <> ")") ] ]
      value s v =
        let
          to = choiceOf v
          label = case to of
            Is word -> word
            _ -> "(says nothing)"
        in
          h "button"
            [ atE "class" ((pure s <|> selEv) <#> \x -> if to `elem` (selOf col x).picked then "val on" else "val")
            , at "type" "button"
            , at "title" label
            , on "click" \e -> case ME.fromEvent e of
                Just m | ME.shiftKey m -> push (PickTo col to (ME.ctrlKey m || ME.metaKey m))
                Just m | ME.ctrlKey m || ME.metaKey m -> push (PickAlso col to)
                _ -> push (Pick col to)
            ]
            [ h "span"
                [ at "class" "tick"
                , at "title" "Add it to what is chosen, or take it out"
                , on "click" \e -> WE.stopPropagation e *> push (PickAlso col to)
                ]
                []
            , h "span" [ at "class" "word" ] [ text_ label ]
            , h "small" [] [ text_ (show v.count) ]
            ]

    sortHead :: State -> String -> String -> Nut
    sortHead s name label =
      h "button" [ at "class" "sort", at "type" "button", on "click" \_ -> push (SortBy name) ]
        [ text_ (label <> (if s.sort == name then (if s.desc then " \x25bc" else " \x25b2") else "")) ]

    tally :: Int -> Int -> Nut
    tally shown total =
      h "p" [ at "class" "more" ] [ text_ (if shown < total then show shown <> " of " <> show total <> " here, more as you scroll" else show total <> (if total == 1 then " row" else " rows")) ]

    trackRow :: State -> Track -> Nut
    trackRow s t =
      h "div" ([ chosenClass s "trow" t.path, at "title" t.path ] <> keepFocus t.path <> choosing t.path)
        [ h "span" [ at "class" "m" ] [ badges s t.path ]
        , h "span" [ at "class" "t" ] [ text_ (if t.title == "" then nameOf t.path else t.title) ]
        , h "span" [ at "class" "ar" ] [ text_ t.artist ]
        , h "span" [ at "class" "al" ] [ text_ t.album ]
        , h "span" [ at "class" "yr" ] [ text_ (String.take 4 (if t.originalDate == "" then t.date else t.originalDate)) ]
        , h "span" [ at "class" (if t.genre == "" then "ge none" else "ge") ] [ text_ (if t.genre == "" then "no genre" else t.genre) ]
        , h "span" [ at "class" "no" ] [ text_ t.track ]
        , h "span" [ at "class" "kd" ] [ text_ t.codec ]
        , h "span" [ at "class" "ln" ] [ text_ (lengthSaid t.ms) ]
        ]

    movieCard :: State -> Movie -> Nut
    movieCard s m =
      h "div" ([ chosenClass s "card" m.id, at "title" m.path ] <> keepFocus m.id <> opening m.id)
        [ h "div" [ at "class" "poster" ] [ picture s.art m.id, picker m.id ]
        , h "div" [ at "class" "what" ]
            [ h "b" [] [ text_ m.title ]
            , h "small" []
                [ text_
                    ( (if m.year == "" then "" else m.year <> " \x00b7 ") <> (if m.height == "" || m.height == "0" then "" else m.height <> "p ") <> m.codec <> " " <> sizeSaid m.bytes
                        <> (if m.stage == "library" then "" else " \x00b7 " <> m.stage)
                        <> (if m.tmdb == "" then " \x00b7 not placed" else "")
                    )
                ]
            , badges s m.id
            ]
        ]

    showCard :: State -> Series -> Nut
    showCard s show_ =
      h "button" ([ at "class" "card", at "type" "button", on "click" \_ -> push (OpenShow show_) ] <> keepFocus ("show " <> show_.id))
        [ h "div" [ at "class" "poster" ] [ picture s.art show_.file ]
        , h "div" [ at "class" "what" ]
            [ h "b" [] [ text_ show_.name ]
            , h "small" [] [ text_ ((if show_.year == "" then "" else show_.year <> " \x00b7 ") <> show show_.episodes <> " episodes, " <> show show_.seasons <> (if show_.seasons == 1 then " season" else " seasons")) ]
            ]
        ]

    -- Cards are held twelve to a group, and the groups are the rows of
    -- their list: twelve divides by the three, four and six columns the
    -- stylesheet lays cards out in, so every group is as tall as the next.
    cardsOf :: forall a. (State -> Array a) -> (State -> a -> Nut) -> State -> Nut
    cardsOf held card s =
      h "div" ([ at "class" "vlist vcards", at "tabindex" "-1", on "scroll" (scrolled RowsPane), noTextTaken ] <> startingAt s.resume)
        [ (pure s <|> rowsWinEv) <#~> \x ->
            windowOf ((length (held x) + 11) / 12) x.wins.rows \g ->
              h "div" [ at "class" "cards" ] (map (card x) (slice (g * 12) (g * 12 + 12) (held x)))
        ]

    list :: State -> Nut
    list s = case s.tab of
      MusicTab ->
        h "div" [ at "class" "list" ]
          [ h "div" [ at "class" "trow thead" ]
              [ h "span" [ at "class" "m" ] [], h "span" [ at "class" "t" ] [ sortHead s "title" "Title" ], h "span" [ at "class" "ar" ] [ sortHead s "artist" "Artist" ]
              , h "span" [ at "class" "al" ] [ sortHead s "album" "Album" ], h "span" [ at "class" "yr" ] [ sortHead s "year" "Year" ], h "span" [ at "class" "ge" ] [ sortHead s "genre" "Genre" ]
              , h "span" [ at "class" "no" ] [ text_ "#" ], h "span" [ at "class" "kd" ] [ text_ "Kind" ], h "span" [ at "class" "ln" ] [ text_ "Length" ]
              ]
          , h "div" [ at "class" "vlist vrows", at "tabindex" "-1", on "scroll" (scrolled RowsPane), noTextTaken, allByKey ]
              [ (pure s <|> rowsWinEv) <#~> \x ->
                  windowOf (length x.tracks) x.wins.rows \i -> maybe blank (trackRow x) (index x.tracks i)
              ]
          , (pure s <|> rowsWinEv) <#~> \x -> tally (length x.tracks) x.trackTotal
          ]
      MoviesTab ->
        h "div" [ at "class" "list" ]
          [ h "div" [ at "class" "sorts" ]
              ( [ Tuple "title" "Title", Tuple "year" "Year", Tuple "added" "Newest", Tuple "size" "Size" ] <#> \(Tuple name label) ->
                  button (if s.sort == name || (s.sort == "" && name == "title") then "chip on" else "chip") (SortBy name) (label <> (if s.sort == name && s.desc then " \x25bc" else ""))
              )
          , cardsOf _.movies movieCard s
          , (pure s <|> rowsWinEv) <#~> \x -> tally (length x.movies) x.movieTotal
          ]
      TvTab -> case s.open of
        Nothing ->
          h "div" [ at "class" "list" ]
            [ cardsOf _.shows showCard s
            , tally (length s.shows) (length s.shows)
            ]
        Just show_ ->
          h "div" [ at "class" "list" ]
            [ h "p" [ at "class" "crumb" ] [ button "btn" CloseShow "\x2039 Shows", h "b" [] [ text_ (" " <> show_.name) ] ]
            , h "div" [ at "class" "vlist episodes" ]
                ( s.episodes <#> \e ->
                    h "div" ([ chosenClass s "erow" e.id, at "title" e.path ] <> opening e.id)
                      [ h "span" [ at "class" "m" ] [ picker e.id, badges s e.id ]
                      , h "span" [ at "class" "no" ] [ text_ ("S" <> two e.season <> "E" <> two e.episode) ]
                      , h "span" [ at "class" "t" ] [ text_ (if e.title == "" then nameOf e.path else e.title) ]
                      , h "span" [ at "class" "kd" ] [ text_ ((if e.height == "" || e.height == "0" then "" else e.height <> "p ") <> e.codec) ]
                      , h "span" [ at "class" "fl" ] [ text_ (nameOf e.path) ]
                      ]
                )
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
            , at "placeholder" (if s.everything then "type to set it in all " <> show s.trackTotal else if isJust (shared s field) then "" else "they differ: left as they are")
            , on "input" (typing (TypeField field))
            ]
            []
        ]

    batchSaid :: State -> Nut
    batchSaid s = case s.batch of
      Nothing -> blank
      Just b ->
        h "div" [ at "class" "batch" ]
          ( [ h "h3" [] [ text_ (if b.working then "Writing tags\x2026" else "Tags written") ]
            , h "p" []
                [ text_
                    ( show b.written <> " of " <> show b.changes <> " changes written"
                        <> (if b.refused == 0 then "" else ", " <> show b.refused <> " refused")
                        <> ", in " <> show b.files <> (if b.files == 1 then " file" else " files")
                        <> (if b.took < b.asked then " (" <> show (b.asked - b.took) <> " of the " <> show b.asked <> " asked for are not files the catalog has read)" else "")
                        <> "."
                    )
                ]
            ]
              <> (if null b.rows then [] else [ h "ul" [ at "class" "fails" ] (b.rows <#> \e -> h "li" [] [ text_ (nameOf e.path <> ": " <> e.error) ]) ])
              <> (if b.refused > length b.rows then [ h "p" [ at "class" "hint" ] [ text_ ("The first " <> show (length b.rows) <> " refusals are shown.") ] ] else [])
              <> (if b.moved == 0 then [] else [ h "p" [] [ text_ (show b.moved <> (if b.moved == 1 then " file" else " files") <> " moved to the place the new tags name.") ] ])
              <> [ h "p" [ at "class" "acts" ] (if b.working then (if b.id > 0 then [ button "btn quiet" StopBatch "Stop" ] else []) else [ button "btn" UndoBatch "Undo this", button "btn quiet" ForgetBatch "Done" ]) ]
          )

    side :: State -> Nut
    side s =
      if s.tab == ReviewTab then blank
      else
        h "div" [ at "class" "side" ]
          ( [ h "h2" [] [ text_ (if s.everything then "All " <> show count <> " chosen" else show count <> " chosen") ]
            , h "p" [ at "class" "acts" ]
                -- The button says how many the list holds, which is known
                -- only when the list has come.
                [ h "button" [ at "class" "btn quiet", at "type" "button", at "title" "Everything the list holds, in the page or not", on "click" \_ -> push ChooseAll ]
                    [ text ((pure s <|> state) <#> \x -> if x.tab == MusicTab && x.trackTotal > 0 then "All " <> show x.trackTotal else "All") ]
                , button "btn quiet" ChooseNone "None"
                ]
            ]
              <>
                ( if count == 0 then [ h "p" [ at "class" "hint" ] [ text_ (if s.tab == MusicTab then "Choose rows with a click, a tap or Enter. Shift takes every row since the last. All, or ctrl with A, takes everything the list holds, in the page or not." else "Choose with the tick on a card. Shift takes every one since the last.") ] ]
                  else if s.everything then [ h "p" [ at "class" "hint" ] [ text_ "The whole list is chosen, by what narrows it. Its tags can be written. Favorites, wrong marks and labels are for rows chosen by hand." ] ]
                  else
                    [ h "p" [ at "class" "acts" ]
                        ( [ button "btn" (Favorite true) "\x2605 Favorite"
                          , button "btn quiet" (Favorite false) "Not a favorite"
                          , button "btn warn" OpenWrong "\x2691 Wrong\x2026"
                          , button "btn" OpenLabel "# Label\x2026"
                          ]
                            -- Junk is thrown away from here, several at once.
                            <> (if (s.tab == MoviesTab || s.tab == TvTab) && map _.quarantine (caps s.video) == Just true then [ button "btn warn" (AskDiscard (filter (_ `elem` listKeys s) s.picked)) "\x2716 Throw away\x2026" ] else [])
                        )
                    ]
                )
              <>
                ( case s.tab, map _.edits (caps s.music), count > 0 of
                    MusicTab, Just true, true ->
                      [ h "div" [ at "class" "tags" ]
                          ( [ h "h3" [] [ text_ "Tags" ] ]
                              <> map (tagBox s) (maybe [] _.fields (caps s.music))
                              <> [ h "p" [ at "class" "acts" ] [ button "btn go" ApplyEdit ("Write to " <> (if s.everything then "all " else "") <> show count <> (if count == 1 then " file" else " files") <> (if s.everything then "\x2026" else "")) ]
                                 , h "p" [ at "class" "hint" ] [ text_ (if s.everything then "Only the boxes you type in are written, and you are asked before anything is. An empty box sets nothing." else "Only the boxes you change are written. The file, the catalog and, where the new tags name another place, the file's name all follow.") ]
                                 ]
                          )
                      ]
                    MusicTab, Just false, _ -> [ h "p" [ at "class" "hint" ] [ text_ "This desk was started without kid3-cli, so it keeps marks and edits no tags." ] ]
                    _, _, _ -> []
                )
              <> (if count == 1 && not s.everything then [ h "p" [ at "class" "where" ] [ text_ (fromMaybe "" (find (_ `elem` s.picked) (listKeys s) >>= pathOf)) ] ] else [])
          )
      where
      count = chosenCount s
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
      EverySheet e ->
        modal ("Write to all " <> show e.files <> " files?")
          [ h "p" [] [ text_ "Every file the list holds is changed, the ones not in the page too:" ]
          , h "ul" [ at "class" "going" ] (e.by <#> \l -> h "li" [] [ text_ l ])
          , h "p" [] [ text_ "In each of them:" ]
          , h "ul" [ at "class" "going" ] (e.sets <#> \(Tuple field value) -> h "li" [] [ text_ (fieldSaid field <> " becomes \x201c" <> value <> "\x201d") ])
          , h "p" [ at "class" "hint" ] [ text_ "The music desk writes them one file at a time after you say yes, and says how far it is. The batch can be undone when it is done." ]
          , h "p" [ at "class" "acts" ] [ button "btn warn" WriteAll ("Write to all " <> show e.files), button "btn quiet" CloseSheet "Leave them" ]
          ]
      ThrowSheet t ->
        modal (if length t.files == 1 then "Throw this away?" else "Throw these " <> show (length t.files) <> " away?")
          [ h "p" [] [ text_ (if null t.lines then "The desk no longer knows them." else "Each goes to the trash with what carries its name, and is taken out of the database: its match, its marks and its place in the library. It is not deleted. On blade, sudo filebort trash --empty deletes what is in the trash.") ]
          , h "ul" [ at "class" "going" ] (t.lines <#> \l -> h "li" [] [ text_ l ])
          , h "p" [ at "class" "acts" ] ((if null t.lines then [] else [ button "btn warn" Discard "Throw away" ]) <> [ button "btn quiet" CloseSheet "Keep it" ])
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
                      , careOf s d f
                      , identify s d f
                      ]
              )
          , (pure s <|> bigEv) <#~> \x -> case x.detail >>= \dx -> map (Tuple dx.id) dx.big of
              Nothing -> blank
              Just (Tuple id point) ->
                h "button" [ at "class" "bigstill", at "type" "button", at "title" "Close", on "click" \_ -> push (Enlarge Nothing) ]
                  [ h "img" [ at "src" ("video/v1/still/" <> id <> "/" <> show point <> "/big"), at "alt" "" ] [] ]
          ]

    -- A title's subtitles and pictures, and the way back through the
    -- renamer. Only for a file that is somewhere: the desk lists
    -- neither for one that is gone.
    careOf :: State -> Detail -> FileInfo -> Nut
    careOf s d f =
      if null f.pics then blank
      else
        h "div" [ at "class" "care" ]
          [ h "h3" [] [ text_ "Subtitles" ]
          , if null f.subs then h "p" [ at "class" "hint" ] [ text_ "None inside the video and none in its folder." ]
            else
              h "ul" [ at "class" "subs" ]
                ( f.subs <#> \b ->
                    h "li" []
                      [ h "div" []
                          [ h "span" [ at "class" ("badge sub-" <> b.kind) ] [ text_ (subSaid b.kind) ]
                          , h "b" [] [ text_ (if b.lang == "" then "?" else b.lang) ]
                          , h "span" [ at "class" "subname" ] [ text_ b.name ]
                          , if b.note == "" then blank else h "small" [] [ text_ b.note ]
                          ]
                      , if b.path == "" then blank
                        else
                          h "p" [ at "class" "acts" ]
                            ( (filter (\l -> not (b.kind == "beside" && b.lang == l)) f.wants <#> \l -> button "btn quiet" (SubName b.path l) ("Name it " <> l))
                                <> [ button "btn warn" (SubOut b.path) "Put aside" ]
                            )
                      ]
                )
          , h "p" [ at "class" "acts" ]
              ( [ h "span" [ at "class" "hint" ] [ text_ "Ask subdl for:" ] ]
                  <> (f.wants <#> \l -> button (if covered f l then "btn quiet" else "btn") (SubFetch [ l ]) (if covered f l then l <> " again" else l))
                  <> (if null (lacking f) then [] else [ button "btn go" (SubFetch (lacking f)) "All it lacks" ])
              )
          , h "h3" [] [ text_ "Pictures" ]
          , h "div" [ at "class" "pics" ]
              ( f.pics <#> \p ->
                  h "div" [ at "class" ("pic pic-" <> p.kind) ]
                    [ if p.there then h "img" [ at "src" ("video/v1/art/" <> d.id <> "/" <> p.kind <> "?" <> show s.rev.detail), at "alt" p.kind, at "loading" "lazy" ] []
                      else h "span" [ at "class" "nopic" ] [ text_ ("no " <> p.kind) ]
                    , button (if d.offerKind == p.kind then "btn go" else "btn") (ArtOffers p.kind) (if d.offerKind == p.kind then "Close" else (if p.there then "Change the " else "Choose a ") <> p.kind <> "\x2026")
                    ]
              )
          , if d.offerKind == "" then blank
            else if null d.offers then h "p" [ at "class" "hint" ] [ text_ ("TMDB has no " <> d.offerKind <> " for it.") ]
            else
              h "div" [ at "class" ("offers offers-" <> d.offerKind) ]
                ( d.offers <#> \o ->
                    h "button" [ at "class" "offer", at "type" "button", at "title" ("Use this " <> d.offerKind), on "click" \_ -> push (ArtSet d.offerKind o.path) ]
                      [ h "img" [ at "src" ("https://image.tmdb.org/t/p/" <> (if d.offerKind == "poster" then "w185" else "w300") <> o.path), at "alt" "", at "loading" "lazy", at "referrerpolicy" "no-referrer" ] []
                      , h "small" [] [ text_ (o.width <> "\x00d7" <> o.height <> (if o.lang == "" then "" else "  " <> o.lang)) ]
                      ]
                )
          , if f.stage == "staging" then blank
            else
              h "p" [ at "class" "acts" ]
                [ button "btn" Again "Send it through the renamer again"
                , h "span" [ at "class" "hint" ] [ text_ "It goes back to its queue as what it is. The next run names it by the formats in force, writes its NFO, takes its subtitles along and fetches what it lacks." ]
                ]
          , if map _.quarantine (caps s.video) /= Just true then blank
            else
              h "p" [ at "class" "acts" ]
                [ button "btn warn" (AskDiscard [ d.id ]) "\x2716 Throw it away\x2026"
                , h "span" [ at "class" "hint" ] [ text_ "For a sample or other junk. It goes to the trash and out of the database, and nothing waits on it any more." ]
                ]
          ]
      where
      covered file l = isJust (find (\b -> b.lang == l && (b.kind == "inside" || b.kind == "beside")) file.subs)
      lacking file = filter (\l -> not (isJust (find (\b -> b.lang == l && b.kind /= "wrong" && b.kind /= "forced") file.subs))) file.wants
      subSaid = case _ of
        "inside" -> "inside the video"
        "beside" -> "beside it"
        "loose" -> "under another name"
        "wrong" -> "wrong"
        "forced" -> "forced"
        _ -> "language not told"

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
                        <> (if host == VideoDesk && map _.quarantine door == Just true then [ button "btn warn" (AskDiscard [ m.subject ]) "\x2716 Throw away\x2026" ] else [])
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
                                      <> (if door.quarantine then [ button "btn warn" (AskDiscard [ p.id ]) "\x2716 Throw away\x2026" ] else [])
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
                            , h "p" [ at "class" "acts" ] ([ button (if door.assign then "btn go" else "btn") (OpenFile w.id) "Look and identify\x2026" ] <> (if door.quarantine then [ button "btn warn" (AskDiscard [ w.id ]) "\x2716 Throw away\x2026" ] else []))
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
               , h "h2" [] [ text_ "Thrown away" ]
               , h "p" [ at "class" "hint" ]
                   [ text_
                       ( if s.trashFiles == 0 then "The trash is empty."
                         else show s.trashFiles <> (if s.trashFiles == 1 then " file is" else " files are") <> " in the trash" <> (if sizeSaid s.trashBytes == "" then "" else ", " <> sizeSaid s.trashBytes <> " together") <> ". Nothing here deletes them: on blade, sudo filebort trash lists them and sudo filebort trash --empty deletes them."
                       )
                   ]
               ]
        )
      where
      heldRow host x =
        h "li" []
          [ h "div" [] [ h "b" [] [ text_ (nameOf x.was) ], h "small" [] [ text_ (x.was <> (if x.state == "held" then "" else "  \x00b7 " <> x.state) <> (if x.error == "" then "" else "  \x00b7 " <> x.error)) ] ]
          , h "p" [ at "class" "acts" ]
              ( (if host == VideoDesk && x.state == "held" && x.file /= "" then [ button "btn go" (OpenFile x.file) "Look and identify\x2026" ] else [])
                  <> (if x.state == "held" || x.state == "failed" then [ button "btn" (PutBack host x.id) "Put back" ] else [])
                  <> (if host == VideoDesk && x.state == "held" && x.file /= "" then [ button "btn warn" (AskDiscard [ x.file ]) "\x2716 Throw away\x2026" ] else [])
              )
          ]

  h "div" [ at "class" "desk" ]
    [ h "header" [ at "class" "top" ]
        [ h "h1" [] [ text_ "filebort ", h "b" [] [ text_ "desk" ] ]
        , h "nav" [] [ tabButton MusicTab "Music", tabButton MoviesTab "Movies", tabButton TvTab "TV", tabButton ReviewTab "Review" ]
        , h "div" [ at "class" "find" ]
            [ h "input" [ at "type" "search", at "placeholder" "Find", at "aria-label" "Find", at "enterkeyhint" "search", on "input" (typing TypeQ), on "keydown" (entered Search) ] [] ]
        -- A line along the foot of the header while something is on its way.
        , h "div" [ atE "class" (state <#> \s -> if s.loading then "busy on" else "busy") ] []
        ]
    , navEv <#~> \s -> h "div" [ at "class" "under" ] [ away "The music desk" s.music, away "The movie and TV desk" s.video, filters s ]
    , h "div" [ atE "class" (navEv <#> \s -> if s.tab == MusicTab then "cols" else "cols off") ]
        [ h "div" [ at "class" "three" ]
            [ column Genre GenrePane "Genre" genreEv genreWinEv genreHeadEv _.wins.genre
            , column Artist ArtistPane "Artist" artistEv artistWinEv artistHeadEv _.wins.artist
            , column Album AlbumPane "Album" albumEv albumWinEv albumHeadEv _.wins.album
            ]
        ]
    , h "main" [ atE "class" (navEv <#> \s -> if s.tab == ReviewTab then "work off" else "work") ]
        [ rowsEv <#~> list
        -- On a narrow screen this is a sheet at the foot, there only
        -- while something is chosen or a batch is being written.
        , h "aside" [ atE "class" (state <#> \s -> if null s.picked && s.batch == Nothing then "" else "has") ] [ panelEv <#~> side, batchEv <#~> batchSaid ]
        ]
    , h "div" [ atE "class" (navEv <#> \s -> if s.tab == ReviewTab then "reviewing" else "reviewing off") ] [ reviewEv <#~> reviewOf ]
    -- What was just said, by the control that opens the console.
    , h "button" [ atE "class" (state <#> \s -> if s.said == "" then "said quiet" else "said"), at "type" "button", at "title" "Open the console", on "click" \_ -> push ToggleConsole ]
        [ h "b" [] [ text_ "Console" ], h "span" [ at "role" "status" ] [ text (state <#> _.said) ] ]
    , h "div" [ atE "class" (consoleEv <#> \s -> if s.console then "console open" else "console") ]
        [ h "p" [ at "class" "acts head" ] [ h "h2" [] [ text_ "Console" ], button "btn quiet" ToggleConsole "\x2715 Hide" ]
        , consoleEv <#~> \s ->
            if null s.log then h "p" [ at "class" "hint" ] [ text_ "Nothing has been said yet." ]
            else h "ol" [ at "class" "log" ] (s.log <#> \l -> h "li" [] [ text_ l ])
        ]
    , detailEv <#~> detailOf
    , sheetEv <#~> sheetOf
    ]
