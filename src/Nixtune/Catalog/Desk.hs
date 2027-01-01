-- | The music library's desk: `filebort music desk`.
--
-- The api (Api) only reads, and that is how it stays. This is a second
-- door, run as the same account on a port of its own, for what a
-- person does to the library by hand: mark a thing, change its tags,
-- have it taken out. Who may reach it is a firewall's to say, apart
-- from who may reach the api.
--
-- WHAT IT ANSWERS. Bodies and replies are lines in COPY's text format,
-- as the api's are.
--
--   GET  /v1/desk         what this door is and can do: lines of a name
--                         and its values. `library music`; `edits 1`
--                         when kid3-cli is configured and 0 when not;
--                         `fields` and the names a tag can be edited
--                         by; `reasons` and the words a thing can be
--                         wrong by; `quarantine 1`.
--
--   POST /v1/mark, /v1/unmark, /v1/settle, /v1/marks, /v1/marked
--                         Marks, which are the same at the movie and TV
--                         door (Marks.route). A subject here is an
--                         audio id.
--
--   POST /v1/edit         Change tags. `set`, a field and a value, once
--                         for each field; `file` and a path as a query
--                         gives it, once for each file. Every file gets
--                         every value. The reply is one line: the
--                         batch's number, how many files it took and
--                         how many it was asked for. The work is done
--                         after the reply (THE WORK, below).
--
--   POST /v1/edit         with a line `all 1`: the same change in every
--                         file of a list. In place of `file` lines the
--                         body has what narrows the list, as the api's
--                         /v1/query takes it (`genre`, `artist`,
--                         `album`, `without`, `q`, `audio`), and the
--                         files are the ones that rule passes
--                         (Api.narrowingOf). 400 when nothing narrows
--                         it, when it holds no file, and when it holds
--                         more than `maxEditAll`.
--
--   POST /v1/edits        with a line `brief 1`: one line, the word
--                         `sum` and five numbers (changes asked,
--                         written, refused; files; files moved), then
--                         the refused changes, at most 200 of them.
--
--   POST /v1/edits        How a batch is getting on. `batch` and its
--                         number. A line for each file and field: the
--                         path, the field, the value asked, what the
--                         file said before, the state (asked, applied,
--                         failed), why it failed, and where the file is
--                         now if its new tags named another place.
--
--   POST /v1/stop         Stop a batch. `batch` and its number. Every
--                         change of it still waiting is marked failed,
--                         as stopped, and is not written. What was
--                         written stays, and /v1/undo puts it back. The
--                         reply is the batch in brief.
--
--   POST /v1/undo         Put a batch back. `batch` and its number. A
--                         new batch that asks, for everything the old
--                         one applied, for the value the file had
--                         before. The reply is as /v1/edit's.
--
--   POST /v1/quarantine   Take every file of a marked sound out of the
--                         library. `mark` and an open wrong mark's
--                         number, once for each. With `dry 1` nothing
--                         is asked for and the reply is the files that
--                         would go, one path a line. Without, the reply
--                         is how many files were asked for.
--
--   POST /v1/restore      Put a quarantined file back. `id` and its
--                         number in /v1/quarantined, once for each.
--
--   POST /v1/quarantined  What is out of the library or on its way: the
--                         number, the mark's, the audio id, where it
--                         was, where it is held, the state (asked,
--                         held, failed, restore_asked, restored), why
--                         it failed, and when (unix seconds).
--
-- THE WORK IS DONE BY ONE WORKER, after the reply, a file at a time. A
-- request only writes down what is wanted. That keeps a page's request
-- short however many files it names, makes a batch something a page
-- can watch, and means there is one place where the library is
-- written to from this door.
--
-- AN EDIT is, for each file, in this order:
--
--   1. The tags are written into a copy and the copy is checked: the
--      same sound, and every field reading back as asked. Then it
--      takes the file's place (TagEdit). A file that fails here is as
--      it was.
--   2. What the file now says is stored, as the catalog stores what a
--      probe reads, so a query shows the new tags at once.
--   3. Where the new tags name another place for the file (Name), it
--      is renamed there by the same code as `filebort music tidy`, with
--      the same refusals, the same log and the same undo (Tidy). The
--      catalog's row follows it. With --keep-names this step is left
--      out, and a later tidy does it.
--
-- A value equal to what the file already says is marked applied
-- without touching the file.
--
-- QUARANTINE moves a file out of the library and changes nothing in
-- it. It goes to the same path under the quarantine folder, which by
-- default is `.filebort-quarantine` at the top of the file's own root:
-- one file system, so the move is a rename. The catalog's walk leaves
-- out a name that starts with a dot. MPD does not, so the desk puts a
-- `.mpdignore` holding `*` at the top of the folder before anything is
-- moved into it, which MPD obeys (closedToPlayers). The row says
-- where it was, and /v1/restore moves it back if nothing has taken its
-- place. The mark it was quarantined for is settled as quarantined.
-- Nothing is ever deleted by this door.
module Nixtune.Catalog.Desk
  ( desk
  , marks
  , schema
  , EditAsk (..)
  , readEditAsk
  , readEditSets
  , maxEditAll
  , quarantineOf
  , latest
  ) where

import Control.Concurrent (forkIO, threadDelay)
import Control.Concurrent.MVar (MVar, modifyMVar, newEmptyMVar, newMVar, tryPutMVar, tryTakeMVar)
import Control.Exception (SomeException, try)
import Control.Monad (forM, forM_, forever, unless, void, when)
import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as B
import Data.Map.Strict qualified as M
import Data.Maybe (fromMaybe, isJust)
import Data.Text qualified as T
import Nixtune.Catalog.Api (Query, Request (..), bodyLines, named, narrowingOf, narrows, plain, readQuery, serveOn, tsv)
import Nixtune.Catalog.Catalog (Outcome (..), gotTables, shelveLock, store, taggedFiles, text, untext)
import Nixtune.Catalog.Marks qualified as Marks
import Nixtune.Catalog.Probe (Facts (audioId), Tools (..), leadingNumber)
import Nixtune.Catalog.Psql (Db, copyIn, exec, rows)
import Nixtune.Catalog.Psql qualified as Psql
import Nixtune.Catalog.Settings (Settings (..))
import Nixtune.Catalog.Shelve (firstFree, folderOf, move, nameOf, tryIO)
import Nixtune.Catalog.TagEdit (Field, clean, edit, fieldWord, fields, readField)
import Nixtune.Catalog.Tidy (Move (..))
import Nixtune.Catalog.Tidy qualified as Tidy
import Nixtune.Catalog.Walk (nameCrc)
import System.Directory (createDirectoryIfMissing, doesPathExist)
import System.IO (IOMode (AppendMode), hPutStrLn, stderr, withFile)
import System.Posix.Files (fileSize, getFileStatus, modificationTime)

say :: String -> IO ()
say = hPutStrLn stderr

-- | The desk's own tables, made if they are not there.
--
--   edits        one row for each file and field of a batch: what was
--                asked, what the file said before, and what became of
--                it. `path` is the file's whole path when it was asked
--                and `rel` its path under its root, which is what a
--                page knows it by. `moved_to` is its path under its
--                root after a rename.
--   quarantined  one row for each file taken out, or asked to be.
schema :: [ByteString]
schema =
  [ "create sequence if not exists edit_batches"
  , "create table if not exists edits (\
    \ id bigserial primary key,\
    \ batch bigint not null,\
    \ path text not null,\
    \ rel text not null,\
    \ audio_id text not null,\
    \ field text not null,\
    \ value text not null,\
    \ was text,\
    \ state text not null default 'asked' check (state in ('asked', 'applied', 'failed')),\
    \ error text,\
    \ moved_to text,\
    \ undoes bigint,\
    \ asked_at timestamptz not null default now(),\
    \ done_at timestamptz)"
  , "create index if not exists edits_asked on edits (id) where state = 'asked'"
  , "create index if not exists edits_batch on edits (batch)"
  , "create table if not exists quarantined (\
    \ id bigserial primary key,\
    \ mark bigint,\
    \ audio_id text not null,\
    \ was text not null,\
    \ root text not null,\
    \ rel text not null,\
    \ held_at text,\
    \ state text not null default 'asked' check (state in ('asked', 'held', 'failed', 'restore_asked', 'restored')),\
    \ error text,\
    \ asked_at timestamptz not null default now(),\
    \ done_at timestamptz)"
  , "create index if not exists quarantined_waiting on quarantined (id) where state in ('asked', 'restore_asked')"
  ]

-- | What a session of the desk needs before it is asked anything.
prepare :: Db -> IO ()
prepare db = do
  mapM_ (exec db) schema
  Marks.prepare db
  gotTables db
  exec db "create temporary table if not exists edit_set (field text, value text)"
  exec db "create temporary table if not exists edit_resound (was text, now text)"
  exec db "create temporary table if not exists edit_file (rel text)"
  exec db "create temporary table if not exists edit_done (id bigint, error text, moved_to text)"
  exec db "create temporary table if not exists edit_moved (was text, now text, rel text, size bigint, mtime bigint, name_crc text)"
  exec db "create temporary table if not exists desk_one (n bigint, word text)"
  -- What narrows a whole list that is to be edited, as the api keeps
  -- it for a query (Api.named).
  exec db "create temporary table if not exists wanted_of (kind text, value text)"

-- | A request to change tags, read and checked.
data EditAsk = EditAsk
  { eSet :: ![(Field, ByteString)]
  , eFiles :: ![ByteString]
  }
  deriving stock (Eq, Show)

-- | Read /v1/edit's body. A field may be set once. A value is one line
-- of text (TagEdit.clean); a disc or a track is a number, or a number
-- and a total as "3/12", or empty to remove it.
readEditAsk :: [[Maybe ByteString]] -> Either String EditAsk
readEditAsk ls = do
  sets <- readEditSets ls
  let files = [ f | [ Just "file", Just f ] <- ls, not (B.null f) ]
  when (null files) (Left "no files: a line of file and a path")
  when (length files > Marks.maxSubjects) (Left ("at most " <> show Marks.maxSubjects <> " files at once"))
  Right (EditAsk sets files)

-- | The `set` lines of an edit, read and checked.
readEditSets :: [[Maybe ByteString]] -> Either String [(Field, ByteString)]
readEditSets ls = do
  sets <- forM [ (f, v) | [ Just "set", Just f, v ] <- ls ] $ \(f, v) -> do
    field <- maybe (Left ("a field is one of: " <> B.unpack (B.unwords (map fieldWord fields)))) Right (readField f)
    value <- maybe (Left ("the value for " <> B.unpack f <> " is not text a tag can hold")) Right (clean (fromMaybe "" v))
    when (fieldWord field `elem` [ "disc", "track" ] && not (B.null value) && not (isJust (leadingNumber value))) (Left (B.unpack f <> " takes a number"))
    Right (field, value)
  when (null sets) (Left "nothing to set: a line of set, a field and a value")
  when (length (M.toList (M.fromList sets)) /= length sets) (Left "a field is set once in a request")
  Right sets

-- | The most files one edit of a whole list may be of. A list is
-- chosen whole with one click, so this is what a slip can cost.
maxEditAll :: Int
maxEditAll = 20000

-- | Where a file under `root` is held when it is taken out: the folder
-- given, or a hidden one at the top of its own root.
quarantineOf :: Maybe FilePath -> FilePath -> FilePath
quarantineOf given root = fromMaybe (root <> "/.filebort-quarantine") given

-- | Of rows asked for one file, the last asked for each field.
latest :: Ord f => [(f, v)] -> [(f, v)]
latest = M.toList . M.fromList

-- ---------------------------------------------------------------------
-- The door

-- | A database session kept between requests and opened again when it
-- has gone away, as the api keeps its own.
type Held = MVar (Maybe Db)

withDb :: Settings -> Held -> (Db -> IO a) -> IO (Either String a)
withDb s held work = modifyMVar held $ \current -> do
  r <- try $ do
    db <- maybe (Psql.open (psqlPath s) (database s) >>= \d -> prepare d >> pure d) pure current
    out <- work db
    pure (db, out)
  case r of
    Right (db, out) -> pure (Just db, Right out)
    Left (e :: SomeException) -> do
      say ("desk: the database did not answer: " <> show e)
      forM_ current (\db -> try (Psql.close db) :: IO (Either SomeException ()))
      pure (Nothing, Left "the catalog's database is not answering")

-- | Listen, answer, and do the work asked for, for ever.
desk :: Settings -> IO ()
desk s = do
  held <- newMVar Nothing
  wake <- newEmptyMVar
  -- Before the door opens, so a first request finds the tables.
  made <- withDb s held (const (pure ()))
  either (\why -> say ("desk: " <> why)) pure made
  say
    ( "desk: "
        <> maybe "no kid3-cli is configured (--kid3), so tags are not edited" (const "tags are edited with kid3-cli") (kid3Path s)
        <> "; files taken out go to "
        <> maybe "a folder named .filebort-quarantine at the top of each root" id (quarantineDir s)
        <> (if keepNames s then "; an edited file keeps its name" else "; an edited file is renamed where its new tags name another place")
    )
  void (forkIO (worker s wake))
  serveOn "desk" (listenOn s) (route s held wake)

route :: Settings -> Held -> MVar () -> Request -> ByteString -> IO ByteString
route s held wake r body = case (target r, method r) of
  ("/v1/desk", "GET") ->
    pure . tsv $
      [ [ Just "library", Just "music" ]
      , [ Just "edits", Just (if isJust (kid3Path s) then "1" else "0") ]
      , Just "fields" : map (Just . fieldWord) fields
      , Just "reasons" : map Just Marks.reasons
      , [ Just "quarantine", Just "1" ]
      ]
  (t, "POST")
    | Just asked <- Marks.route t ls -> either refuse (answering tsv) asked
    | t == "/v1/edit", Nothing <- kid3Path s -> refuse "this desk has no kid3-cli (--kid3), so it does not edit tags"
    -- A whole list: what narrows it is sent, and no path.
    | t == "/v1/edit", lookup "all" pairs == Just "1" -> case readEditSets ls of
        Left why -> refuse why
        Right sets
          | not (narrows whole) -> refuse "an edit of a whole list needs what narrows it: a genre, artist, album, without, q or audio line"
          | otherwise -> do
              asked <- withDb s held (askEditAll sets whole)
              case asked of
                Left why -> pure (plain 503 (B.pack why <> "\n"))
                Right (Left why) -> refuse why
                Right (Right reply) -> tsv reply <$ nudge
    | t == "/v1/edit" -> case readEditAsk ls of
        Left why -> refuse why
        Right a -> answering tsv (askEdit a) <* nudge
    | t == "/v1/edits" ->
        if lookup "brief" pairs == Just "1"
          then withBatch (\n db -> load db n "" >> ((<>) <$> rows db briefStatement <*> rows db refusedStatement))
          else withBatch (\n db -> load db n "" >> rows db batchStatement)
    | t == "/v1/undo" -> withBatch askUndo <* nudge
    -- What a batch has not yet written is not written. A file the
    -- worker has in hand at that moment is still finished.
    | t == "/v1/stop" -> withBatch (\n db -> load db n "" >> exec db "update edits e set state = 'failed', error = 'stopped before it was written', done_at = now() from desk_one o where e.batch = o.n and e.state = 'asked'" >> rows db briefStatement)
    | t == "/v1/quarantine" -> case marksNamed of
        [] -> refuse "say which: a line of mark and an open wrong mark's number"
        ids -> answering tsv (askQuarantine (lookup "dry" pairs == Just "1") ids) <* nudge
    | t == "/v1/restore" -> case numbers "id" of
        [] -> refuse "say which: a line of id and a number from /v1/quarantined"
        ids -> answering tsv (askRestore ids) <* nudge
    | t == "/v1/quarantined" -> answering tsv (`rows` quarantinedStatement)
  (t, _) | t `elem` known -> pure (plain 405 "POST only, but for GET /v1/desk\n")
  _ -> pure (plain 404 "no such thing here\n")
  where
    ls = bodyLines body
    pairs = [ (k, v) | [ Just k, Just v ] <- ls ]
    whole = readQuery body
    numbers name = [ n | (k, v) <- pairs, k == name, Just (n, rest) <- [ B.readInt v ], B.null rest, n > 0 ]
    marksNamed = take Marks.maxSubjects (numbers "mark")
    known = [ "/v1/desk", "/v1/mark", "/v1/unmark", "/v1/settle", "/v1/marks", "/v1/marked", "/v1/edit", "/v1/edits", "/v1/undo", "/v1/stop", "/v1/quarantine", "/v1/restore", "/v1/quarantined" ]
    refuse why = pure (plain 400 (B.pack why <> "\n"))
    answering shape work = either (\why -> plain 503 (B.pack why <> "\n")) shape <$> withDb s held work
    withBatch work = case numbers "batch" of
      (n : _) -> answering tsv (work n)
      [] -> refuse "say which: a line of batch and its number"
    nudge = void (tryPutMVar wake ())

-- | Put one number and one word where a statement reads them.
load :: Db -> Int -> ByteString -> IO ()
load db n word = do
  exec db "truncate desk_one"
  copyIn db "desk_one (n, word)" [ [ Just (B.pack (show n)), Just word ] ]

-- | What a file says now for a field, over the catalog's row for it
-- (t) and the field's name (s.field).
wasSql :: ByteString
wasSql =
  "case s.field when 'title' then t.title when 'artist' then t.artist when 'album_artist' then t.album_artist\
  \ when 'album' then t.album when 'date' then t.date when 'original_date' then t.original_date when 'genre' then t.genre\
  \ when 'disc' then t.disc::text when 'track' then t.track::text\
  \ when 'composer' then (select g.value from tags g where g.path = t.path and g.key = 'composer') end"

askEdit :: EditAsk -> Db -> IO [[Maybe ByteString]]
askEdit a db = do
  exec db "truncate edit_set, edit_file"
  copyIn db "edit_set (field, value)" [ [ Just (fieldWord f), Just v ] | (f, v) <- eSet a ]
  copyIn db "edit_file (rel)" [ [ Just f ] | f <- eFiles a ]
  batch <- rows db "select nextval('edit_batches')"
  let n = case batch of
        [ [ Just v ] ] -> v
        _ -> "0"
  exec db $
    "insert into edits (batch, path, rel, audio_id, field, value, was, state, done_at)\
    \ select "
      <> n
      <> ", f.path, f.rel, t.audio_id, s.field, s.value, w.was,\
         \ case when coalesce(w.was, '') = s.value then 'applied' else 'asked' end,\
         \ case when coalesce(w.was, '') = s.value then now() end\
         \ from (select distinct rel from edit_file) a join files f on f.rel = a.rel and f.stage = 'probed' join tracks t on t.path = f.path\
         \ cross join edit_set s cross join lateral (select "
      <> wasSql
      <> " as was) w"
  taken <- rows db ("select count(distinct path) from edits where batch = " <> n)
  pure [ [ Just n, one taken, Just (B.pack (show (length (eFiles a)))) ] ]
  where
    one = \case
      [ [ v ] ] -> v
      _ -> Nothing

-- | Ask for the same change in every file a list holds: the files the
-- catalog's own rule passes for what narrows it (Api.narrowingOf),
-- which is what the page was listing. Refused, with nothing written
-- down, when that is more than `maxEditAll` files or none. The reply
-- is askEdit's: the batch, and the number of files twice.
askEditAll :: [(Field, ByteString)] -> Query -> Db -> IO (Either String [[Maybe ByteString]])
askEditAll sets q db = do
  named db q
  counted <- rows db ("select count(*) from tracks t join files f on f.path = t.path where f.stage = 'probed'" <> narrowingOf q)
  let files = case counted of
        [ [ Just v ] ] | Just (k, rest) <- B.readInt v, B.null rest -> k
        _ -> 0
  if files > maxEditAll
    then pure (Left ("that is " <> show files <> " files, and at most " <> show maxEditAll <> " are changed at once: narrow the list"))
    else
      if files == 0
        then pure (Left "the list holds no file")
        else do
          exec db "truncate edit_set"
          copyIn db "edit_set (field, value)" [ [ Just (fieldWord f), Just v ] | (f, v) <- sets ]
          batch <- rows db "select nextval('edit_batches')"
          let n = case batch of
                [ [ Just v ] ] -> v
                _ -> "0"
          exec db $
            "insert into edits (batch, path, rel, audio_id, field, value, was, state, done_at)\
            \ select "
              <> n
              <> ", f.path, f.rel, t.audio_id, s.field, s.value, w.was,\
                 \ case when coalesce(w.was, '') = s.value then 'applied' else 'asked' end,\
                 \ case when coalesce(w.was, '') = s.value then now() end\
                 \ from tracks t join files f on f.path = t.path\
                 \ cross join edit_set s cross join lateral (select "
              <> wasSql
              <> " as was) w where f.stage = 'probed'"
              <> narrowingOf q
          let count = Just (B.pack (show files))
          pure (Right [ [ Just n, count, count ] ])

-- | How a batch is getting on, in one line: the word `sum`, the
-- changes asked, written and refused, the files they are in, and how
-- many of those moved.
briefStatement :: ByteString
briefStatement =
  "select 'sum', count(*), count(*) filter (where e.state = 'applied'), count(*) filter (where e.state = 'failed'),\
  \ count(distinct e.path), count(distinct e.path) filter (where coalesce(e.moved_to, '') <> '')\
  \ from edits e, desk_one o where e.batch = o.n"

-- | The changes of a batch that were refused, at most two hundred, as
-- batchStatement gives them.
refusedStatement :: ByteString
refusedStatement =
  "select e.rel, e.field, e.value, e.was, e.state, e.error, e.moved_to from edits e, desk_one o where e.batch = o.n and e.state = 'failed' order by e.rel, e.field limit 200"

batchStatement :: ByteString
batchStatement =
  "select e.rel, e.field, e.value, e.was, e.state, e.error, e.moved_to from edits e, desk_one o where e.batch = o.n order by e.rel, e.field"

-- | A new batch that asks for what the files said before a batch
-- changed them. A file that was renamed is asked for where it is now.
askUndo :: Int -> Db -> IO [[Maybe ByteString]]
askUndo old db = do
  load db old ""
  batch <- rows db "select nextval('edit_batches')"
  let n = case batch of
        [ [ Just v ] ] -> v
        _ -> "0"
  exec db $
    "insert into edits (batch, path, rel, audio_id, field, value, was, undoes)\
    \ select "
      <> n
      -- The id the file has now, not the one it had when it was edited:
      -- a Monkey's Audio file's id changes with its tags (TagEdit).
      <> ", f.path, f.rel, coalesce(t.audio_id, e.audio_id), e.field, coalesce(e.was, ''), e.value, e.batch\
         \ from edits e join desk_one o on e.batch = o.n\
         \ join files f on f.root = (select root from files where path = e.path) and f.rel = coalesce(e.moved_to, e.rel) and f.stage = 'probed'\
         \ left join tracks t on t.path = f.path\
         \ where e.state = 'applied' and coalesce(e.was, '') <> e.value"
  taken <- rows db ("select count(distinct path) from edits where batch = " <> n)
  pure [ [ Just n, case taken of [ [ v ] ] -> v; _ -> Nothing, Nothing ] ]

askQuarantine :: Bool -> [Int] -> Db -> IO [[Maybe ByteString]]
askQuarantine dry ids db = do
  exec db "truncate mark_in"
  copyIn db "mark_in (id)" [ [ Just (B.pack (show n)) ] | n <- ids ]
  let found =
        "select m.id, m.subject, f.path, f.root, f.rel from marks m join tracks t on t.audio_id = m.subject\
        \ join files f on f.path = t.path and f.stage = 'probed'\
        \ where m.kind = 'wrong' and m.settled_at is null and m.id in (select id from mark_in where id is not null)\
        \ and not exists (select 1 from quarantined q where q.was = f.path and q.state in ('asked', 'held', 'restore_asked'))"
  if dry
    then rows db ("select rel from (" <> found <> ") would order by rel")
    else rows db ("with put as (insert into quarantined (mark, audio_id, was, root, rel) " <> found <> " returning 1) select count(*) from put")

askRestore :: [Int] -> Db -> IO [[Maybe ByteString]]
askRestore ids db = do
  exec db "truncate mark_in"
  copyIn db "mark_in (id)" [ [ Just (B.pack (show n)) ] | n <- ids ]
  rows db "with back as (update quarantined set state = 'restore_asked', error = null where state = 'held' and id in (select id from mark_in where id is not null) returning 1) select count(*) from back"

quarantinedStatement :: ByteString
quarantinedStatement =
  "select id, mark, audio_id, rel, held_at, state, error, extract(epoch from coalesce(done_at, asked_at))::bigint from quarantined\
  \ where state <> 'restored' order by id desc limit 2000"

-- ---------------------------------------------------------------------
-- The work

-- | Do what has been asked for, a few files at a time, for as long as
-- the desk runs. It has a session of its own: a psql child answers one
-- caller at a time. It looks when it is nudged and every ten seconds,
-- so work written down before a restart is picked up after it.
worker :: Settings -> MVar () -> IO ()
worker s wake = forever $ do
  r <- try $ do
    db <- Psql.open (psqlPath s) (database s)
    prepare db
    -- One desk works on a library at a time.
    alone <- rows db ("select pg_try_advisory_lock(" <> deskLock <> ")")
    if alone /= [ [ Just "t" ] ]
      then say "desk: another desk is at work on this database, so this one only keeps marks and waits" >> Psql.close db >> threadDelay 60000000
      else forever $ do
        busy <- (||) <$> editSome s db <*> moveSome s db
        unless busy (void (tryTakeMVar wake) >> waitFor wake 10)
  case r of
    Left (e :: SomeException) -> say ("desk: the work stopped and starts again in ten seconds: " <> show e) >> threadDelay 10000000
    Right () -> pure ()

-- | The lock one desk holds on a database. A number of this program's
-- own, beside the one putting new music away holds (shelveLock).
deskLock :: ByteString
deskLock = "8611122402"

-- | Wait to be nudged, at most this many seconds.
waitFor :: MVar () -> Int -> IO ()
waitFor wake seconds = go (seconds * 10)
  where
    go 0 = pure ()
    go n = do
      got <- tryTakeMVar wake
      case got of
        Just () -> pure ()
        Nothing -> threadDelay 100000 >> go (n - 1 :: Int)

-- | How many files' edits are done before any is written down.
editChunk :: Int
editChunk = 20

-- | Edit the next few files that have edits asked. False when there
-- was nothing to do.
editSome :: Settings -> Db -> IO Bool
editSome s db = case kid3Path s of
  Nothing -> pure False
  Just kid3 -> do
    asked <- rows db "select id, path, audio_id, field, value from edits where state = 'asked' order by id limit 2000"
    let perFile = M.toList (M.fromListWith (flip (<>)) [ (p, [ (i, audio, f, v) ]) | [ Just i, Just p, Just audio, Just f, Just v ] <- asked ])
        firstId (_, rs) = minimum [ maybe 0 fst (B.readInt i) | (i, _, _, _) <- rs ]
        chosen = take editChunk (M.elems (M.fromList [ (firstId x, x) | x <- perFile ]))
    if null chosen
      then pure False
      else do
        let tools = Tools (ffprobePath s) (ffmpegPath s)
        done <- forM chosen $ \(path, rs) -> do
          let audio = case rs of
                ((_, a, _, _) : _) -> a
                [] -> ""
              wanted = latest [ (field, v) | (_, _, f, v) <- rs, Just field <- [ readField f ] ]
          result <- edit kid3 tools (untext path) audio wanted
          pure (path, [ i | (i, _, _, _) <- rs ], result)
        -- What each file now says, as a probe's reading of it is kept.
        store db [ Read' path facts | (path, _, Right facts) <- done ]
        -- A file whose audio id changed with its tags (TagEdit: Monkey's
        -- Audio) takes its marks with it, unless another file still has
        -- the old id.
        let resound = [ (old, audioId facts) | ((_, rs), (_, _, Right facts)) <- zip chosen done, ((_, old, _, _) : _) <- [ rs ], audioId facts /= old ]
        unless (null resound) $ do
          exec db "truncate edit_resound"
          copyIn db "edit_resound (was, now)" [ [ Just old, Just new ] | (old, new) <- resound ]
          exec db "update marks m set subject = r.now from edit_resound r where m.subject = r.was and not exists (select 1 from tracks t where t.audio_id = r.was) and not exists (select 1 from marks o where o.subject = r.now and o.kind = m.kind and o.value = m.value and o.settled_at is null)"
        stat <- forM [ path | (path, _, Right _) <- done ] (\path -> (,) path <$> sizeAndTime (untext path))
        exec db "truncate edit_moved"
        copyIn db "edit_moved (was, size, mtime)" [ [ Just path, Just (B.pack (show size)), Just (B.pack (show time)) ] | (path, Just (size, time)) <- stat ]
        exec db "update files f set size = m.size, mtime = m.mtime from edit_moved m where f.path = m.was"
        moved <- if keepNames s then pure M.empty else renameEdited s db [ path | (path, _, Right _) <- done ]
        exec db "truncate edit_done"
        copyIn
          db
          "edit_done (id, error, moved_to)"
          [ [ Just i, either (Just . text) (const Nothing) result, M.lookup path moved ]
          | (path, ids, result) <- done
          , i <- ids
          ]
        exec db "update edits e set state = case when d.error is null then 'applied' else 'failed' end, error = d.error, moved_to = d.moved_to, done_at = now() from edit_done d where e.id = d.id"
        forM_ [ (path, why) | (path, _, Left why) <- done ] (\(path, why) -> say ("desk: not edited: " <> untext path <> ": " <> why))
        say ("desk: " <> show (length [ () | (_, _, Right _) <- done ]) <> " files edited" <> (if M.null moved then "" else ", " <> show (M.size moved) <> " of them renamed"))
        pure True

sizeAndTime :: FilePath -> IO (Maybe (Integer, Integer))
sizeAndTime path = either (const Nothing) Just <$> tryIO ((\st -> (fromIntegral (fileSize st), floor (toRational (modificationTime st)))) <$> getFileStatus path)

-- | Rename the edited files whose new tags name another place, and
-- give back, by old whole path, each one's new path under its root.
--
-- The plan is Tidy's, made over every file the catalog has under the
-- root, so that a file is never planned onto a name another file has
-- or would get; of that plan only the moves of the files just edited
-- are made. They are made as a tidy makes them: logged before each,
-- under the lock putting new music away holds, with what else is in
-- an emptied folder following. If the lock is not to be had within a
-- minute the files keep their names, and a later tidy moves them.
renameEdited :: Settings -> Db -> [ByteString] -> IO (M.Map ByteString ByteString)
renameEdited _ _ [] = pure M.empty
renameEdited s db edited = do
  everything' <- taggedFiles db
  let mine = M.fromList [ (p, ()) | p <- edited ]
      byRoot = M.toList (M.fromListWith (flip (<>)) [ (root, [ (rel, t) ]) | (root, rel, t) <- everything' ])
  fmap M.unions . forM byRoot $ \(rootB, under) -> do
    let root = untext rootB
        (moves, _) = Tidy.plan True Nothing under
        whole m = Move (T.pack root <> "/" <> mFrom m) (T.pack root <> "/" <> mTo m)
        wanted = [ m | m <- moves, M.member (rootB <> "/" <> text (T.unpack (mFrom m))) mine ]
    if null wanted
      then pure M.empty
      else do
        locked <- lockWithin 60
        if not locked
          then say "desk: the edited files keep their names for now: new music was being put away for a minute. `filebort music tidy --all` moves them" >> pure M.empty
          else do
            let logPath = fromMaybe (root <> "/.tidy_log") (logFile s)
            (_, failed) <- withFile logPath AppendMode (\h -> B.hPutStr h (text ("root=" <> root <> "\n")) >> Tidy.apply (Just h) (map whole wanted))
            let made = [ m | m <- wanted, whole m `notElem` map fst failed ]
            forM_ failed (\(m, why) -> say ("desk: not renamed: " <> T.unpack (mFrom m) <> ": " <> why))
            forM_ (playlistDir s) (\dir -> void (Tidy.playlists True dir made))
            stats <- forM made $ \m -> do
              let now' = root <> "/" <> T.unpack (mTo m)
              st <- sizeAndTime now'
              pure (m, now', st)
            exec db "truncate edit_moved"
            copyIn
              db
              "edit_moved (was, now, rel, size, mtime, name_crc)"
              [ [ Just (rootB <> "/" <> text (T.unpack (mFrom m))), Just (text now'), Just (text (T.unpack (mTo m))), Just (B.pack (show size)), Just (B.pack (show time)), nameCrc (text now') ]
              | (m, now', Just (size, time)) <- stats
              ]
            -- The catalog's row follows the file. A row left from a
            -- file that once had the new name makes way.
            exec db "begin"
            exec db "delete from tracks where path in (select now from edit_moved)"
            exec db "delete from tags where path in (select now from edit_moved)"
            exec
              db
              "insert into files (path, root, rel, size, mtime, name_crc, stage, seen_walk, first_seen, probed_at)\
              \ select m.now, f.root, m.rel, m.size, m.mtime, m.name_crc, 'probed', f.seen_walk, f.first_seen, now() from edit_moved m join files f on f.path = m.was\
              \ on conflict (path) do update set stage = 'probed', size = excluded.size, mtime = excluded.mtime, name_crc = excluded.name_crc, seen_walk = excluded.seen_walk, error = null"
            exec db "update tracks t set path = m.now from edit_moved m where t.path = m.was"
            exec db "update tags g set path = m.now from edit_moved m where g.path = m.was"
            exec db "update files set stage = 'gone' where path in (select was from edit_moved)"
            exec db "commit"
            void (rows db ("select pg_advisory_unlock(" <> shelveLock <> ")"))
            pure (M.fromList [ (rootB <> "/" <> text (T.unpack (mFrom m)), text (T.unpack (mTo m))) | (m, _, Just _) <- stats ])
  where
    lockWithin :: Int -> IO Bool
    lockWithin n = do
      got <- rows db ("select pg_try_advisory_lock(" <> shelveLock <> ")")
      if got == [ [ Just "t" ] ]
        then pure True
        else if n <= 0 then pure False else threadDelay 1000000 >> lockWithin (n - 1)

-- | Take out, or put back, the next few files asked for. False when
-- there was nothing to do.
-- | The quarantine folder, there and closed to players. MPD indexes a
-- folder whose name starts with a dot like any other (tried with MPD
-- 0.23.14), so the name alone keeps nothing out. A file `.mpdignore`
-- holding `*` does: MPD then leaves out everything in the folder and
-- under it. Nothing is moved into a folder that has not got one.
closedToPlayers :: FilePath -> IO (Either String ())
closedToPlayers top = tryIO $ do
  createDirectoryIfMissing True top
  there <- doesPathExist (top <> "/.mpdignore")
  unless there (writeFile (top <> "/.mpdignore") "*\n")

moveSome :: Settings -> Db -> IO Bool
moveSome s db = do
  asked <- rows db "select id, was, root, rel, held_at, state from quarantined where state in ('asked', 'restore_asked') order by id limit 50"
  if null asked
    then pure False
    else do
      done <- forM asked $ \case
        [ Just i, Just was, Just root, Just rel, _, Just "asked" ] -> do
          let top = quarantineOf (quarantineDir s) (untext root)
              dest = top <> "/" <> untext rel
          shut <- closedToPlayers top
          free <- either (const (pure Nothing)) (const (firstFree (folderOf dest) (nameOf dest))) shut
          case free of
            Nothing -> pure (i, Just (either ("the quarantine folder could not be closed to players: " <>) (const "no free name for it in the quarantine folder") shut), Nothing, False)
            Just to -> do
              r <- move (untext was) (folderOf to) to
              pure (i, either Just (const Nothing) r, Just (text to), True)
        [ Just i, Just was, _, _, Just held, Just "restore_asked" ] -> do
          taken <- doesPathExist (untext was)
          if taken
            then pure (i, Just "something is where it was, so it stays held", Just held, False)
            else do
              r <- move (untext held) (folderOf (untext was)) (untext was)
              pure (i, either Just (const Nothing) r, Just held, False)
        row -> pure (fromMaybe "0" (case row of (i : _) -> i; [] -> Nothing), Just "a row this desk does not understand", Nothing, False)
      exec db "truncate edit_done"
      copyIn db "edit_done (id, error, moved_to)" [ [ Just i, text <$> why, held ] | (i, why, held, _) <- done ]
      exec db "begin"
      -- Taken out: the file is no longer in the library, and the mark
      -- it was taken out for is settled.
      exec
        db
        "update quarantined q set state = 'held', held_at = d.moved_to, error = null, done_at = now() from edit_done d\
        \ where q.id = d.id and d.error is null and q.state = 'asked'"
      exec db "update files set stage = 'gone' where path in (select q.was from quarantined q join edit_done d on d.id = q.id where q.state = 'held')"
      exec
        db
        "update marks set settled_at = now(), settled_how = 'quarantined' where settled_at is null and kind = 'wrong'\
        \ and id in (select q.mark from quarantined q join edit_done d on d.id = q.id where q.state = 'held')"
      -- Put back: the catalog reads it again on its next pass.
      exec
        db
        "update quarantined q set state = 'restored', error = null, done_at = now() from edit_done d\
        \ where q.id = d.id and d.error is null and q.state = 'restore_asked'"
      exec db "update files set stage = 'found' where stage = 'gone' and path in (select q.was from quarantined q join edit_done d on d.id = q.id where q.state = 'restored')"
      exec db "update marks set settled_how = 'restored' where settled_how = 'quarantined' and id in (select q.mark from quarantined q join edit_done d on d.id = q.id where q.state = 'restored')"
      -- Failed: a file asked out is said failed; one asked back stays held.
      exec
        db
        "update quarantined q set state = case when q.state = 'asked' then 'failed' else 'held' end, error = d.error, done_at = now() from edit_done d\
        \ where q.id = d.id and d.error is not null and q.state in ('asked', 'restore_asked')"
      exec db "commit"
      forM_ done $ \(i, why, _, out) -> forM_ why (\w -> say ("desk: " <> (if out then "not taken out" else "not put back") <> ": " <> B.unpack i <> ": " <> w))
      say ("desk: " <> show (length [ () | (_, Nothing, _, _) <- done ]) <> " files moved in or out of quarantine")
      pure True

-- ---------------------------------------------------------------------
-- `filebort music marks`

-- | List what has been marked wrong and not dealt with, newest first.
marks :: Settings -> IO ()
marks s = do
  db <- Psql.open (psqlPath s) (database s)
  Marks.prepare db
  found <-
    rows
      db
      ( "select m.id, m.value, m.note, m.by, to_char(m.at, 'YYYY-MM-DD HH24:MI'), m.seen_as,\
        \ (select count(*) from tracks t join files f on f.path = t.path and f.stage = 'probed' where t.audio_id = m.subject)\
        \ from marks m where m.kind = 'wrong' and m.settled_at is null order by m.at desc limit "
          <> B.pack (show (listed s))
      )
  when (null found) (putStrLn "nothing is marked wrong")
  forM_ found $ \case
    [ Just i, Just reason, Just note, Just by, Just at, Just called, Just files' ] -> do
      putStrLn (B.unpack i <> "  " <> B.unpack at <> "  " <> B.unpack reason <> (if B.null by then "" else "  by " <> untext by) <> "  (" <> B.unpack files' <> " files hold this sound)")
      putStrLn ("      " <> untext called)
      unless (B.null note) (putStrLn ("      " <> untext note))
    _ -> pure ()
  Psql.close db
