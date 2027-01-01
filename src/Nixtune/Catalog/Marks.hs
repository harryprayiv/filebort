-- | What a person says about a thing in a library: that it is wrong,
-- that they like it, or a word of their own for it.
--
-- The programs name and judge files by rule. A mark is the other
-- direction: a person, looking at the library on a television or a
-- phone, says "this one is wrong", and it is kept until somebody deals
-- with it. Nothing is renamed, retagged or moved because of a mark
-- alone. A mark is a note with a place to act from (Desk, VideoDesk).
--
-- ONE TABLE, THE SAME IN BOTH HALVES. The music half and the movie and
-- TV half each have a database of their own and an account of their
-- own, and each keeps its marks in its own. The table and everything
-- that reads and writes it are here, once, over a `Db`, so a mark
-- means the same thing whichever library it is in and a page speaks to
-- both doors the same way.
--
-- WHAT A MARK IS ABOUT is a `subject`: text that stands for the thing
-- whatever it is called today. For music it is the audio id, so a mark
-- follows a file through a retag and a rename and covers every copy of
-- the same rip. For movies and TV it is the file's id in the renamer's
-- database, which is its checksum and size and survives a move. What
-- the thing was called when it was marked is kept beside it (`seen_as`)
-- for a person to read; nothing looks anything up by it.
--
-- THE THREE KINDS.
--
--   wrong     something is not right, with which of `reasons` and a
--             note. It is open until it is settled: fixed, dismissed,
--             or the thing was quarantined. One open mark for each
--             subject and reason; saying it again keeps the first and
--             takes the new note if there is one.
--   favorite  a person likes it. There or not there.
--   label     a word of the person's own ("for the car", "ask Sam").
--             Any number for a subject, each once.
--
-- NOTHING A CLIENT SENDS IS PART OF A STATEMENT. A request is read
-- into an `Ask` and checked here (`readAsk`), and its values reach the
-- database as rows copied into two temporary tables. Every statement
-- is a constant of this file.
module Nixtune.Catalog.Marks
  ( Kind (..)
  , kindWord
  , reasons
  , settlings
  , Ask (..)
  , readAsk
  , maxSubjects
  , schema
  , prepare
  , add
  , remove
  , settle
  , list
  , marked
  , route
  ) where

import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as B
import Data.Char (isSpace)
import Data.Maybe (fromMaybe)
import Nixtune.Catalog.Psql (Db, copyIn, exec, rows)

data Kind = Wrong | Favorite | Label
  deriving stock (Eq, Show, Enum, Bounded)

kindWord :: Kind -> ByteString
kindWord = \case
  Wrong -> "wrong"
  Favorite -> "favorite"
  Label -> "label"

-- | What can be wrong with a thing, as the words a mark carries. The
-- same five for a song, a movie and an episode, so one page asks the
-- same question of all of them.
--
--   wrong_item   it is not what it says it is: another recording,
--                another film, the wrong episode
--   wrong_tags   it is what it says, and its names or tags are wrong
--   bad_copy     damaged, cut short, a bad rip, the wrong language,
--                sound and picture apart
--   duplicate    the library has this already and does not need two
--   other        see the note
reasons :: [ByteString]
reasons = [ "wrong_item", "wrong_tags", "bad_copy", "duplicate", "other" ]

-- | How an open `wrong` mark can be closed. `quarantined` and
-- `restored` are written by the doors when they move a thing
-- (Desk, VideoDesk); a request may ask only for the first two.
settlings :: [ByteString]
settlings = [ "fixed", "dismissed", "quarantined", "restored" ]

-- | The most subjects one request may name: a whole selection in a
-- page, which is what a query's largest page is (Api.maxPage).
maxSubjects :: Int
maxSubjects = 4000

-- | A request about marks, read and checked.
data Ask = Ask
  { aKind :: !(Maybe Kind)
  , aValue :: !ByteString
  -- ^ a reason for `wrong`, the word for `label`, nothing for `favorite`
  , aNote :: !ByteString
  , aBy :: !ByteString
  -- ^ what the page calls itself: "living room tv"
  , aSubjects :: ![(ByteString, ByteString)]
  -- ^ each with what it is called now
  , aIds :: ![Int]
  -- ^ marks named by their own numbers
  , aHow :: !ByteString
  , aAll :: !Bool
  -- ^ settled marks too, when listing
  , aOffset, aLimit :: !Int
  }
  deriving stock (Eq, Show)

-- | Read a body: lines of a name, a tab and a value, in COPY's text
-- format, already split (Api.bodyLines).
--
--   kind     wrong, favorite or label
--   value    a reason or a label's word
--   note     at most 500 characters
--   by       at most 60
--   subject  the subject, and after another tab what it is called now;
--            any number of these lines
--   id       a mark's number; any number of these lines
--   how      fixed or dismissed
--   all      1 to list settled marks as well
--   offset, limit
--
-- A line with another name is left out. What is wrong with a request
-- is said in words a page can show.
readAsk :: [[Maybe ByteString]] -> Either String Ask
readAsk ls = do
  kind <- case one "kind" of
    Nothing -> Right Nothing
    Just w -> maybe (Left ("kind is one of: " <> B.unpack (B.unwords (map kindWord [ minBound .. maxBound ])))) (Right . Just) (lookup w [ (kindWord k, k) | k <- [ minBound .. maxBound ] ])
  let value = trim (fromMaybe "" (one "value"))
      note = trim (fromMaybe "" (one "note"))
      by = trim (fromMaybe "" (one "by"))
      how = fromMaybe "" (one "how")
      subjects = [ (s, fromMaybe "" called) | (Just "subject" : Just s : rest) <- ls, not (B.null s), let called = case rest of (c : _) -> c; [] -> Nothing ]
      ids = [ n | [ Just "id", Just v ] <- ls, Just (n, r) <- [ B.readInt v ], B.null r, n > 0 ]
  check (length subjects <= maxSubjects && length ids <= maxSubjects) ("at most " <> show maxSubjects <> " at once")
  check (B.length note <= 500) "a note is at most 500 characters"
  check (B.length by <= 60) "by is at most 60 characters"
  check (B.all (/= '\n') value) "a value is one line"
  case kind of
    Just Wrong -> check (B.null value || value `elem` reasons) ("a reason is one of: " <> B.unpack (B.unwords reasons))
    Just Label -> check (B.length value <= 60) "a label is at most 60 characters"
    Just Favorite -> check (B.null value) "a favorite has no value"
    Nothing -> Right ()
  check (B.null how || how `elem` take 2 settlings) "how is fixed or dismissed"
  Right
    Ask
      { aKind = kind
      , aValue = value
      , aNote = note
      , aBy = by
      , aSubjects = subjects
      , aIds = ids
      , aHow = how
      , aAll = one "all" == Just "1"
      , aOffset = max 0 (number "offset" 0)
      , aLimit = max 1 (min maxSubjects (number "limit" 500))
      }
  where
    one name = case [ v | [ Just k, Just v ] <- ls, k == name ] of
      (v : _) -> Just v
      [] -> Nothing
    number name fallback = case one name >>= B.readInt of
      Just (n, r) | B.null r -> n
      _ -> fallback
    trim = B.dropWhileEnd isSpace . B.dropWhile isSpace
    check ok why = if ok then Right () else Left why

-- | The table, made if it is not there. The same statements in both
-- databases.
schema :: [ByteString]
schema =
  [ "create table if not exists marks (\
    \ id bigserial primary key,\
    \ subject text not null,\
    \ kind text not null check (kind in ('wrong', 'favorite', 'label')),\
    \ value text not null default '',\
    \ note text not null default '',\
    \ seen_as text not null default '',\
    \ by text not null default '',\
    \ at timestamptz not null default now(),\
    \ settled_at timestamptz,\
    \ settled_how text check (settled_how in ('fixed', 'dismissed', 'quarantined', 'restored')))"
  -- One open mark of a kind and value for a subject. A settled one
  -- does not stop the same thing being said again later.
  , "create unique index if not exists marks_open on marks (subject, kind, value) where settled_at is null"
  , "create index if not exists marks_subject on marks (subject)"
  , "create index if not exists marks_kind on marks (kind) where settled_at is null"
  ]

-- | What a session needs before it is asked anything: the table, and
-- the two temporary tables a request's values are copied into.
prepare :: Db -> IO ()
prepare db = do
  -- As the api's session does (Api.session). PostgreSQL's planner has
  -- no counts for a session's temporary tables, takes them to be large,
  -- prices a statement over them in the millions, and on that price
  -- compiles it first (JIT). Seen with EXPLAIN ANALYZE on the movie
  -- list, 2027-01-01: 0.43 s a page of 200 of 3,000 movies, of which the
  -- statement itself was 0.01 s. With this, 0.02 s.
  exec db "set jit = off"
  mapM_ (exec db) schema
  exec db "create temporary table if not exists mark_in (subject text, seen_as text, id bigint)"
  exec db "create temporary table if not exists mark_one (kind text, value text, note text, by text, how text)"

-- | Put a request where the statements read it.
load :: Db -> Ask -> IO ()
load db a = do
  exec db "truncate mark_in, mark_one"
  copyIn db "mark_in (subject, seen_as)" [ [ Just s, Just called ] | (s, called) <- aSubjects a ]
  copyIn db "mark_in (id)" [ [ Just (B.pack (show n)) ] | n <- aIds a ]
  copyIn db "mark_one (kind, value, note, by, how)" [ [ kindWord <$> aKind a, Just (aValue a), Just (aNote a), Just (aBy a), Just (aHow a) ] ]

-- | Mark every subject named. The reply is a line for each: the
-- subject and the mark's number, which is the open mark's that was
-- already there when the same thing had been said before. A `wrong`
-- with no reason is `other`.
add :: Db -> Ask -> IO [[Maybe ByteString]]
add db a = do
  load db a
  rows
    db
    "insert into marks (subject, kind, value, note, seen_as, by)\
    \ select distinct on (i.subject) i.subject, o.kind, case when o.kind = 'wrong' and o.value = '' then 'other' else o.value end, o.note, i.seen_as, o.by\
    \ from mark_in i, mark_one o where i.subject is not null and o.kind is not null\
    \ on conflict (subject, kind, value) where settled_at is null\
    \ do update set note = case when excluded.note <> '' then excluded.note else marks.note end\
    \ returning subject, id"

-- | Take marks away, by subject, kind and value, or by their numbers.
-- A favorite or a label is deleted: it is there or it is not. A
-- `wrong` is never deleted. It is settled as dismissed, so that it was
-- said, and by whom, stays known. With no value, every open mark of
-- the kind on the subject goes. The reply is how many.
remove :: Db -> Ask -> IO [[Maybe ByteString]]
remove db a = do
  load db a
  exec db "create temporary table if not exists mark_hit (id bigint primary key, kind text)"
  exec db "truncate mark_hit"
  exec
    db
    "insert into mark_hit select m.id, m.kind from marks m where m.settled_at is null and\
    \ (m.id in (select id from mark_in where id is not null)\
    \ or exists (select 1 from mark_in i, mark_one o where i.subject = m.subject and o.kind = m.kind and (o.value = '' or o.value = m.value)))"
  exec db "delete from marks where id in (select id from mark_hit where kind <> 'wrong')"
  exec db "update marks set settled_at = now(), settled_how = 'dismissed' where id in (select id from mark_hit where kind = 'wrong')"
  rows db "select count(*) from mark_hit"

-- | Close open `wrong` marks, named by their numbers, as fixed or
-- dismissed. The reply is how many.
settle :: Db -> Ask -> IO [[Maybe ByteString]]
settle db a = do
  load db a
  rows
    db
    "with done as (update marks set settled_at = now(), settled_how = (select case when how = '' then 'fixed' else how end from mark_one)\
    \ where kind = 'wrong' and settled_at is null and id in (select id from mark_in where id is not null) returning 1)\
    \ select count(*) from done"

-- | The marks of a kind, newest first, a window at a time: the open
-- ones, or with `all` the settled ones too. Each line is ten fields:
--
--   the mark's number, subject, kind, value, note, what the subject
--   was called, by whom, when (unix seconds), when it was settled or
--   \N, and how or \N
list :: Db -> Ask -> IO [[Maybe ByteString]]
list db a = do
  load db a
  rows
    db
    ( "select m.id, m.subject, m.kind, m.value, m.note, m.seen_as, m.by, extract(epoch from m.at)::bigint,\
      \ extract(epoch from m.settled_at)::bigint, m.settled_how\
      \ from marks m, mark_one o where (o.kind is null or m.kind = o.kind) and (o.value = '' or m.value = o.value)"
        <> (if aAll a then "" else " and m.settled_at is null")
        <> " order by m.at desc, m.id desc offset "
        <> B.pack (show (aOffset a))
        <> " limit "
        <> B.pack (show (aLimit a))
    )

-- | The open marks on the subjects named, for a page to draw beside
-- what it is showing. Each line is the subject, the kind, the value
-- and the mark's number.
marked :: Db -> Ask -> IO [[Maybe ByteString]]
marked db a = do
  load db a
  rows
    db
    "select m.subject, m.kind, m.value, m.id from marks m\
    \ where m.settled_at is null and m.subject in (select subject from mark_in where subject is not null)\
    \ order by m.subject, m.kind, m.value"

-- | The part of a door that is about marks, the same at both:
--
--   POST /v1/mark     add                POST /v1/marks    list
--   POST /v1/unmark   remove             POST /v1/marked   marked
--   POST /v1/settle   settle
--
-- Nothing for any other target. A request that does not read is said
-- why, as `Left`, for the door to answer 400 with.
route :: ByteString -> [[Maybe ByteString]] -> Maybe (Either String (Db -> IO [[Maybe ByteString]]))
route target ls = case target of
  "/v1/mark" -> Just $ do
    a <- readAsk ls
    case (aKind a, aSubjects a) of
      (Nothing, _) -> Left "a mark needs a kind"
      (_, []) -> Left "a mark needs at least one subject"
      _ -> Right (`add` a)
  "/v1/unmark" -> Just $ do
    a <- readAsk ls
    if null (aIds a) && (null (aSubjects a) || aKind a == Nothing)
      then Left "say which marks: id lines, or a kind and subject lines"
      else Right (`remove` a)
  "/v1/settle" -> Just $ do
    a <- readAsk ls
    if null (aIds a) then Left "say which marks: id lines" else Right (`settle` a)
  "/v1/marks" -> Just ((\a -> (`list` a)) <$> readAsk ls)
  "/v1/marked" -> Just ((\a -> (`marked` a)) <$> readAsk ls)
  _ -> Nothing
