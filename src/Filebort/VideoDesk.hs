-- | The movie and TV library's desk: `filebort desk`.
--
-- The stages name what arrives and put it away, on a timer, with
-- nobody watching. This is the door for a person: look at what the
-- library holds, mark what is wrong with it, say which movie a file
-- the resolver could not place is, and have a thing taken out. It is
-- the music half's desk (Nixtune.Catalog.Desk) for the other library,
-- and a page speaks to both the same way: the listening is the api's
-- (Api.serveOn), the marks are the same table and the same code
-- (Marks), and bodies and replies are lines in COPY's text format.
--
-- WHAT IT ANSWERS.
--
--   GET  /v1/desk         `library video`; `edits 0`: nothing of a
--                         video's own tags is edited here; `assign 1`
--                         when a TMDB key is there to check a movie's
--                         number with, 0 when not; `quarantine 1` when
--                         a folder for it is configured, 0 when not;
--                         `reasons` and the words a thing can be wrong
--                         by.
--
--   POST /v1/mark, /v1/unmark, /v1/settle, /v1/marks, /v1/marked
--                         Marks (Marks.route). A subject is a file's
--                         id in the renamer's database, which is its
--                         checksum and size and so the same file
--                         wherever it is moved.
--
--   POST /v1/movies       Movie files, one line each. `q` is text that
--                         must be in the title, the original title or
--                         the file's name; `marked` and a kind of mark
--                         keeps the files with an open mark of that
--                         kind; `sort` is title, year, added or size
--                         and `desc 1` turns it round; `offset` and
--                         `limit` are the window. Fourteen fields: the
--                         file's id, the TMDB number, title, year,
--                         stage, path, height, codec, size, length in
--                         seconds, how it was matched, how sure, when
--                         (unix seconds), and how many lines the whole
--                         result has.
--
--   POST /v1/shows        Shows with files, one line each: the TMDB
--                         number, name, first year, episodes with a
--                         file, seasons, files, and the id of one of
--                         its files, to ask for its picture by. `q` as
--                         above.
--
--   POST /v1/episodes     The files of one show: `show` and its number.
--                         The file's id, season, episode, the
--                         episode's title, stage, path, height, codec,
--                         size, length in seconds.
--
--   POST /v1/pending      What `filebort pending` prints, for a page:
--                         a line `file`, its id, name, folder, and the
--                         title and year read from its name, for each
--                         movie file the resolver could not place; and
--                         after it a line `candidate`, the file's id,
--                         the TMDB number, title, year and score for
--                         each movie TMDB offered for it.
--
--   POST /v1/assign       Say which movie a file is: `file` and its id,
--                         `tmdb` and the movie's number. It is
--                         `filebort movie-assign`, with its check that
--                         TMDB knows the number. The next run of the
--                         stages renames the file as that movie. Only
--                         a file that is waiting is taken
--                         (Stages.waiting), whichever queue it came in
--                         by: a file read as an episode becomes a
--                         movie (Stages.sayMovie).
--
--   POST /v1/assign-episode
--                         Say which episode a file is: `file`, `show`
--                         (the show's TMDB number), `season`, and
--                         `episode` once for each episode the file
--                         holds. It is `filebort tv-assign`. A file
--                         read as a movie becomes an episode.
--
--   POST /v1/assign-show  Say which show files are of: `show`, and
--                         `file` once for each. Each file's season and
--                         episode are read from its name, as
--                         tv-resolve reads them. A line for each file:
--                         its id, what it was matched to, and why not
--                         when it was not.
--
--   POST /v1/pending-episodes
--                         The files read as episodes that are waiting
--                         with no match: id, name, folder, and the
--                         title and year read from the name.
--
--   POST /v1/search       Ask TMDB: `kind` movie or tv, and `q` a title
--                         (with `year` for a movie, if wanted) or
--                         `imdb` an IMDB id. A line for each answer:
--                         the TMDB number, title, original title, date,
--                         the start of the overview, the poster's path.
--
--   POST /v1/season       The episodes of a season: `show`, `season`.
--                         A line for each: its number and its title.
--
--   POST /v1/file         One file whole: `file` and its id. A line
--                         `file` with its id, kind, name, folder, path,
--                         stage, the title and year read from its
--                         name, its length in seconds, height, codec
--                         and size; then a line `movie` (the TMDB
--                         number, title, year, how it was matched, how
--                         surely) or lines `episode` (the show's
--                         number, its name, season, episode, the
--                         episode's title, how, how surely).
--
--   GET  /v1/still/ID/N   The first keyframe at or after N thousandths
--                         of the way through a file (0 to 999), as a
--                         JPEG 240 wide. /v1/still/ID/N/big is that
--                         keyframe at the file's own width, 1920 at
--                         most. ffmpeg seeks before it reads and
--                         decodes keyframes only, so a still is one
--                         frame decoded; two are made at a time at
--                         most. After a file's last keyframe the frame
--                         at that point is decoded instead. 404 when
--                         the file is not there or has no length.
--
--   GET  /v1/poster/ID    The picture in a file's folder, for a page
--                         to show: poster.jpg, folder.jpg or the
--                         file's own -poster.jpg, there or one or two
--                         folders up (a season's is its show's). 404
--                         when there is none. Either answer may be
--                         kept by the browser for ten minutes.
--
--   POST /v1/quarantine   Take a marked file out of the library.
--                         `mark` and an open wrong mark's number, once
--                         for each; `dry 1` to be told what would go
--                         and move nothing. THE MOVE, below.
--
--   POST /v1/restore      Put one back: `id` and its number in
--                         /v1/quarantined.
--
--   POST /v1/discard      Throw files away. `file` and a file's id, once
--                         for each, at most 200; `dry 1` to be told what
--                         would go and move nothing. What goes is the
--                         file with what carries its name, or the folder
--                         whole for a movie alone in a folder of its own
--                         (`discard`). It is moved into `.trash` inside
--                         the quarantine folder, under the day's date
--                         and a folder named by the file's number,
--                         and the file is taken out of the database:
--                         its row, its matches and offers, its folder's
--                         row in the library's index, and its place
--                         among the held; its open marks are settled as
--                         discarded. The reply is a line for each: the
--                         id, movie or episode, where it was, where it
--                         is or would be, and why not when it stayed.
--                         Nothing is deleted: `filebort trash --empty`
--                         does that.
--
--   POST /v1/discarded    One line: how many thrown-away files are in
--                         the trash and their bytes together.
--
--   POST /v1/quarantined  What is out: the number, the mark's, the
--                         file's id, where it was, where it is held,
--                         the state (held, restored, failed), why it
--                         failed, and when (unix seconds).
--
-- THE MOVE is a rename and nothing else. A movie that is the only
-- file of the library in a folder of its own, directly under the movie
-- library, goes as that folder, with its NFO, its pictures and its
-- subtitles. Any other file (an episode, or one of two copies of a
-- movie that share a folder) goes with
-- the files beside it that carry its name (an episode's NFO, its
-- subtitles, its thumbnail). They go to the same place under the
-- quarantine folder. A library is tens of gigabytes a film, so nothing
-- is copied: a quarantine folder on another file system than the
-- library is refused, and says so. Nothing is ever deleted here.
--
-- A file taken out has the stage `quarantined` in the renamer's
-- table. No stage reads that word, so the file is neither in the
-- library nor missing: it is not counted, not renamed again, and not
-- swept away with the rows of files that are gone. Putting it back
-- gives it the stage it had.
module Filebort.VideoDesk
  ( VideoDesk (..)
  , Asking (..)
  , desk
  , searchRows
  , nameShown
  , stillArgs
  , schema
  , sortOf
  , sidecars
  , trashOf
  , posterNames
  , heldPath
  ) where

import Control.Concurrent.MVar (MVar, modifyMVar, newMVar)
import Control.Exception (SomeException, try)
import Control.Monad (forM, forM_, unless, when)
import Data.ByteString (ByteString)
import Data.ByteString.Char8 qualified as B
import Data.Char (toLower)
import Data.List (isPrefixOf, isSuffixOf)
import Data.Maybe (fromMaybe, isJust, mapMaybe)
import Control.Concurrent.QSem (QSem, newQSem, signalQSem, waitQSem)
import Control.Exception (bracket_)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8With, encodeUtf8)
import Data.Text.Encoding.Error (lenientDecode)
import Filebort.Database (Store)
import Filebort.Database qualified as Store
import Filebort.Art qualified as Art
import Filebort.Fetch (Net)
import Filebort.Naming (basenameNoExt)
import Filebort.Release (readName)
import Filebort.Tables (discardedDdl)
import Filebort.Stages (Config, Match (..), acrossMounts, again, assignEpisode, assignShow, matchOf, sayMovie, sidecars)
import Filebort.SubAudit (asideSubtitle, fetchFile, nameSubtitle, subtitlesOf)
import Filebort.VideoFacts (Probed (..), probedFromJson)
import Filebort.Tmdb (Api (..), Raw (..), apiFrom, deskKeep)
import Nixtune.Catalog.Api (Request (..), absentFor, bodyLines, keepable, plain, respond, serveOn, tsv)
import Nixtune.Catalog.Child (capture)
import Nixtune.Catalog.Json (Value (..))
import Nixtune.Catalog.Json qualified as Json
import Nixtune.Catalog.Catalog (text, untext)
import Nixtune.Catalog.Marks qualified as Marks
import Nixtune.Catalog.Psql (Db, copyIn, exec, rows)
import Nixtune.Catalog.Psql qualified as Psql
import Nixtune.Catalog.Shelve (tryIO)
import Data.Time.Clock (getCurrentTime, utctDay)
import System.Directory (createDirectoryIfMissing, doesFileExist, doesPathExist, getFileSize, listDirectory, renamePath)
import System.IO (hPutStrLn, stderr)

-- | What the desk is run with.
data VideoDesk = VideoDesk
  { vListen :: !(String, Int)
  , vOpen :: !(IO Db)
  -- ^ a new session on the renamer's database
  , vMovies :: !FilePath
  -- ^ the movie library's root
  , vTv :: !FilePath
  -- ^ the TV library's root
  , vBuffer :: !FilePath
  -- ^ where a movie is named before it is moved to the library
  , vQuarantine :: !(Maybe FilePath)
  , vTmdb :: !(Maybe Asking)
  -- ^ the renamer's own store and TMDB, when a TMDB key is there
  , vFfmpeg :: !FilePath
  , vNet :: !(IO Net)
  -- ^ how subdl and TMDB's pictures are fetched, keys read afresh
  , vSubLangs :: ![T.Text]
  -- ^ the languages subtitles are wanted in
  }

-- | Work done with the renamer's configuration, its store and TMDB, as
-- a stage is run: a movie or an episode assigned, TMDB searched.
newtype Asking = Asking (forall a. (Config -> Store -> Raw -> IO a) -> IO a)

say :: String -> IO ()
say = hPutStrLn stderr

-- | The desk's own table, beside the marks. `was` and `held_at` are
-- what was moved: a folder, or a file whose companions went with it
-- (`companions`, their names, a tab between).
schema :: [ByteString]
schema =
  [ "create table if not exists desk_quarantined (\
    \ id bigserial primary key,\
    \ mark bigint,\
    \ file_id bigint not null,\
    \ was text not null,\
    \ held_at text not null,\
    \ companions text not null default '',\
    \ was_stage text not null,\
    \ state text not null check (state in ('held', 'restored', 'failed', 'requeued')),\
    \ error text,\
    \ at timestamptz not null default now(),\
    \ done_at timestamptz)"
  , discardedDdl
  ]

-- | The trash: a folder inside the quarantine folder, so it is on the
-- library's file system and the desk may write there.
trashOf :: FilePath -> FilePath
trashOf quarantine = quarantine <> "/.trash"

prepare :: Db -> IO ()
prepare db = do
  mapM_ (exec db) schema
  -- `requeued`: a held file that was said again and sent back to a
  -- queue. The table may have been made before that state was known.
  exec db "alter table desk_quarantined drop constraint if exists desk_quarantined_state_check"
  exec db "alter table desk_quarantined add constraint desk_quarantined_state_check check (state in ('held', 'restored', 'failed', 'requeued'))"
  -- Rows held before a held file's path was kept (PathIsWhereTheFileIs)
  -- still say the library. Once put right, this finds nothing.
  exec db "update files f set original_path = q.held_at || substring(f.original_path from length(q.was) + 1) from desk_quarantined q where q.state = 'held' and f.stage = 'quarantined' and (f.original_path = q.was or left(f.original_path, length(q.was) + 1) = q.was || '/')"
  Marks.prepare db
  -- `discarded`: what an open mark is settled as when its file is
  -- thrown away. The table is Marks', made before that word was known.
  exec db "alter table marks drop constraint if exists marks_settled_how_check"
  exec db "alter table marks add constraint marks_settled_how_check check (settled_how in ('fixed', 'dismissed', 'quarantined', 'restored', 'discarded'))"
  exec db "create temporary table if not exists vdesk_gone (file_id bigint, crc32 text, name text, kind text, was text, now_at text, trash_root text, bytes bigint, folder text, whole boolean, error text)"
  exec db "create temporary table if not exists vdesk_ask (word text, kind text, n bigint)"
  exec db "create temporary table if not exists vdesk_put (mark bigint, file_id bigint, was text, held_at text, companions text, was_stage text, error text)"

-- | What /v1/movies can be ordered by, as SQL over a file (f), its
-- movie (m) and its association (a). Any other name is the title.
sortOf :: ByteString -> ByteString
sortOf = \case
  "year" -> "coalesce(m.year, f.hint_year)"
  "added" -> "coalesce(a.associated_at, f.probed_at)"
  "size" -> "f.size_bytes"
  _ -> "lower(coalesce(m.title, f.original_name))"

-- | The names a folder's picture can have, for a video of this name,
-- most wanted first.
posterNames :: FilePath -> [FilePath]
posterNames video = [ "poster.jpg", "poster.png", "folder.jpg", stem <> "-poster.jpg" ]
  where
    stem = case break (== '.') (reverse video) of
      (_, _ : mets) | not (null mets) -> reverse mets
      _ -> video

-- | Where a path is held: under the quarantine folder, in a folder
-- named as the library it was in, at the path it had in that library.
-- So with the libraries /srv/video/Movies and /srv/video/TV,
-- /srv/video/Movies/Heat (1995) is held at Q/Movies/Heat (1995), and
-- an episode at Q/TV/Show/Season 02/its name. A path in neither
-- library (a file still in a queue) is held at Q/other/its name.
heldPath :: [FilePath] -> FilePath -> FilePath -> FilePath
heldPath roots quarantine was = case [ nameOf root <> drop (length root) was | root <- roots, not (null root), (root <> "/") `isPrefixOf` was ] of
  (under : _) -> quarantine <> "/" <> under
  [] -> quarantine <> "/other/" <> nameOf was

parentOf :: FilePath -> FilePath
parentOf = reverse . drop 1 . dropWhile (/= '/') . reverse

nameOf :: FilePath -> FilePath
nameOf = reverse . takeWhile (/= '/') . reverse

type Held = MVar (Maybe Db)

withDb :: VideoDesk -> Held -> (Db -> IO a) -> IO (Either String a)
withDb v held work = modifyMVar held $ \current -> do
  r <- try $ do
    db <- maybe (vOpen v >>= \d -> prepare d >> pure d) pure current
    out <- work db
    pure (db, out)
  case r of
    Right (db, out) -> pure (Just db, Right out)
    Left (e :: SomeException) -> do
      say ("desk: the database did not answer: " <> show e)
      forM_ current (\db -> try (Psql.close db) :: IO (Either SomeException ()))
      pure (Nothing, Left "the renamer's database is not answering")

-- | Listen and answer, for ever.
desk :: VideoDesk -> IO ()
desk v = do
  held <- newMVar Nothing
  made <- withDb v held (const (pure ()))
  either (\why -> say ("desk: " <> why)) pure made
  say
    ( "desk: movies and TV; "
        <> maybe "no quarantine folder is configured (FILEBORT_PATH_QUARANTINE), so nothing is taken out" ("files taken out go to " <>) (vQuarantine v)
        <> maybe "; no TMDB key, so nothing is assigned by hand or searched for here" (const "; movies and episodes can be assigned by hand") (vTmdb v)
    )
  stills <- newQSem 2
  serveOn "desk" (vListen v) (route v held stills)

-- | What TMDB answered, as lines for a page: the number, the title,
-- the original title, the date, the start of the overview and the
-- poster's path. `kind` is movie or tv. A search's answer has
-- `results`; a /find by IMDB id has `movie_results` and `tv_results`,
-- and the one of the kind asked for is read. uniDork's envelope around
-- a kept search (Tmdb.parsed) is opened.
searchRows :: ByteString -> ByteString -> Either String [[Maybe ByteString]]
searchRows kind body = case Json.parse body of
  Nothing -> Left "TMDB's answer is not JSON"
  Just outer ->
    let doc = fromMaybe outer (Json.at [ "response" ] outer)
        found = case (Json.at [ "results" ] doc, Json.at [ if kind == "tv" then "tv_results" else "movie_results" ] doc) of
          (Just (Array rs), _) -> Just rs
          (_, Just (Array rs)) -> Just rs
          -- One movie or show asked for by its number: the answer is
          -- the thing itself.
          _ | Just _ <- Json.at [ "id" ] doc >>= Json.number -> Just [ doc ]
          _ -> Nothing
     in maybe (Left "TMDB's answer has no results") (Right . mapMaybe one) found
  where
    word name r = fromMaybe "" (Json.at [ name ] r >>= Json.text)
    either' a b r = if B.null (word a r) then word b r else word a r
    short = encodeUtf8 . T.take 280 . T.unwords . T.words . decodeUtf8With lenientDecode
    one r = do
      ident <- Json.at [ "id" ] r >>= Json.number
      let title = either' "title" "name" r
      if B.null title
        then Nothing
        else
          Just
            [ Just (B.pack (show (round ident :: Int)))
            , Just title
            , Just (either' "original_title" "original_name" r)
            , Just (either' "release_date" "first_air_date" r)
            , Just (short (word "overview" r))
            , Just (word "poster_path" r)
            ]

-- | The title and year a movie file was read as, where a row gives its
-- name, an NFO's title and an NFO's year at these places: the NFO's
-- when it gave both, which is when the resolver goes by it, and
-- otherwise what the file's name says. The database keeps only what an
-- NFO said, so the name is read here
-- (.inference/filebort-desk.allium, NameIsRead).
nameShown :: Int -> Int -> Int -> [Maybe ByteString] -> [Maybe ByteString]
nameShown nameAt titleAt yearAt row = case (cell nameAt, cell titleAt, cell yearAt) of
  (_, Just _, Just _) -> row
  (Just name, _, _) ->
    let (title, year) = readName (basenameNoExt (decodeUtf8With lenientDecode name))
     in [ if i == titleAt then Just (encodeUtf8 title) else if i == yearAt then B.pack . show <$> year else c | (i, c) <- zip [ 0 .. ] row ]
  _ -> row
  where
    cell i = case drop i row of
      Just v : _ | not (B.null v) -> Just v
      _ -> Nothing

-- | What ffmpeg is run with for one still. The seek comes before the
-- input, so ffmpeg jumps to the keyframe before that second. With
-- `keyOnly` it decodes keyframes only (-skip_frame nokey) and the
-- still is the first keyframe at or after the second: one frame
-- decoded, however long the stretch between keyframes (tried with
-- ffmpeg 6: a tenth of the time of the other way on a 4K file with
-- 12.5 s between keyframes). Without it, every frame from the keyframe
-- to the second is decoded and the still is the frame at the second:
-- the only way in the last stretch of a file, which has no keyframe
-- after it. `small` is 240 wide, scaled the fast way, for a row of
-- stills; otherwise the frame keeps its own width, 1920 at most.
stillArgs :: FilePath -> Double -> Bool -> Bool -> [String]
stillArgs path second small keyOnly =
  [ "-nostdin", "-loglevel", "error" ]
    <> (if keyOnly then [ "-skip_frame", "nokey" ] else [])
    <> [ "-ss", show (max 0 second) ]
    <> (if keyOnly then [ "-noaccurate_seek" ] else [])
    <> [ "-i", path, "-frames:v", "1", "-an", "-sn", "-dn"
       , "-vf", if small then "scale=240:-2:flags=fast_bilinear" else "scale='min(1920,iw)':-2"
       , "-pix_fmt", "yuvj420p", "-q:v", if small then "9" else "4", "-f", "mjpeg", "pipe:1"
       ]

route :: VideoDesk -> Held -> QSem -> Request -> ByteString -> IO ByteString
route v held stills r body = case (target r, method r) of
  ("/v1/desk", "GET") ->
    pure . tsv $
      [ [ Just "library", Just "video" ]
      , [ Just "edits", Just "0" ]
      , [ Just "assign", Just (if isJust (vTmdb v) then "1" else "0") ]
      , [ Just "quarantine", Just (if isJust (vQuarantine v) then "1" else "0") ]
      , Just "reasons" : map Just Marks.reasons
      ]
  (t, "GET") | Just rest <- B.stripPrefix "/v1/poster/" t, Just (n, "") <- B.readInt rest -> poster n
  (t, "GET")
    | Just rest <- B.stripPrefix "/v1/art/" t
    , Just (n, more) <- B.readInt rest
    , Just name <- Art.pictureName (decodeUtf8With lenientDecode (B.drop 1 more)) ->
        picture n name
  (t, "GET")
    | Just rest <- B.stripPrefix "/v1/still/" t
    , Just (n, more) <- B.readInt rest
    , Just (at, size) <- B.readInt (B.drop 1 more)
    , B.take 1 more == "/"
    , size `elem` [ "", "/big" ]
    , at >= 0
    , at < 1000 ->
        still n at (B.null size)
  (t, "POST")
    | Just asked <- Marks.route t ls -> either refuse (answering tsv) asked
    | t == "/v1/movies" -> answering tsv (\db -> ask db (word "q") (word "marked") 0 >> rows db moviesStatement)
    | t == "/v1/shows" -> answering tsv (\db -> ask db (word "q") "" 0 >> rows db showsStatement)
    | t == "/v1/episodes" -> case numbers "show" of
        (n : _) -> answering tsv (\db -> ask db "" "" n >> rows db episodesStatement)
        [] -> refuse "say which: a line of show and its number"
    | t == "/v1/pending" -> answering (tsv . map (\row -> if take 1 row == [ Just "file" ] then nameShown 2 4 5 row else row)) (`rows` pendingStatement)
    | t == "/v1/assign" -> case (numbers "file", numbers "tmdb") of
        (file : _, movie : _) -> tmdbWork $ \cfg store raw ->
          either (\why -> plain 400 (text why <> "\n")) (const (plain 200 "ok\n")) <$> sentBack store [ file ] (sayMovie cfg store raw file movie)
        _ -> refuse "a line of file and its id, and a line of tmdb and the movie's number"
    | t == "/v1/assign-episode" -> case (numbers "file", numbers "show", numbers0 "season", numbers0 "episode") of
        (file : _, ident : _, season : _, eps@(_ : _)) -> tmdbWork $ \cfg store raw ->
          either (\why -> plain 400 (text why <> "\n")) (const (plain 200 "ok\n")) <$> sentBack store [ file ] (assignEpisode cfg store raw file ident season eps)
        _ -> refuse "a line each of file, show and season, and a line of episode for each episode the file holds"
    | t == "/v1/assign-show" -> case (numbers "show", numbers "file") of
        (ident : _, files@(_ : _)) -> tmdbWork $ \cfg store raw ->
          tsv . map (\(file, said) -> [ Just (B.pack (show file)), either (const Nothing) (Just . text) said, either (Just . text) (const Nothing) said ]) <$> sentBack store (take 500 files) (assignShow cfg store raw ident (take 500 files))
        _ -> refuse "a line of show and its TMDB number, and a line of file for each file"
    | t == "/v1/pending-episodes" ->
        answering tsv (`rows` "select f.file_id, f.original_name, substring(f.original_path from '([^/]+)/[^/]+$'), f.hint_title, f.hint_year, f.hint_show_tmdb_id, s.name from files f left join episode_associations a on a.file_id = f.file_id left join shows s on s.tmdb_show_id = f.hint_show_tmdb_id where a.file_id is null and f.media_kind = 'episode' and f.stage = 'staging' order by f.original_path limit 2000")
    | t == "/v1/search" -> case (word "kind", word "q", word "imdb") of
        (kind, q, imdb)
          | kind `notElem` [ "movie", "tv" ] -> refuse "a line of kind: movie or tv"
          -- A TMDB number: that one movie or show, as TMDB holds it.
          | (ident : _) <- numbers "tmdb" -> tmdbWork $ \_ store raw -> answered kind <$> (if kind == "movie" then rMovie else rShow) (Store.cached store raw) ident
          | not (B.null imdb) ->
              if B.take 2 imdb == "tt" && B.length imdb < 16 && B.all (`elem` ['0' .. '9']) (B.drop 2 imdb) && B.length imdb > 2
                -- TMDB itself, not the store in front of it: for an id it
                -- already holds, the store answers with a number and no name.
                then tmdbWork $ \_ _ raw -> answered kind <$> rFind raw (decodeUtf8With lenientDecode imdb)
                else refuse "an IMDB id is tt and digits"
          | B.null q || B.length q > 200 -> refuse "a line of q, the title to look for, or a line of imdb"
          | kind == "movie" -> tmdbWork $ \_ store raw -> answered kind <$> rSearchMovie (Store.cachedWith deskKeep store raw) (decodeUtf8With lenientDecode q) (number "year" 0)
          | otherwise -> tmdbWork $ \_ store raw -> answered kind <$> rSearchShow (Store.cachedWith deskKeep store raw) (decodeUtf8With lenientDecode q)
    | t == "/v1/season" -> case (numbers "show", numbers0 "season") of
        (ident : _, season : _) -> tmdbWork $ \_ store raw ->
          either (\why -> plain 400 (text why <> "\n")) (tsv . map (\(e, title) -> [ Just (B.pack (show e)), Just (encodeUtf8 title) ])) <$> seasonOf (apiFrom (Store.cached store raw)) ident season
        _ -> refuse "a line of show and a line of season"
    | t == "/v1/file" -> case numbers "file" of
        (n : _) -> do
          found <- withDb v held (\db -> ask db "" "" n >> (,) <$> rows db fileStatement <*> rows db whereStatement)
          case found of
            Left why -> pure (plain 503 (B.pack why <> "\n"))
            Right (facts, place) -> tsv . (map (\row -> if take 1 row == [ Just "file" ] && take 1 (drop 2 row) == [ Just "movie" ] then nameShown 3 7 8 row else row) facts <>) <$> care place
        [] -> refuse "say which: a line of file and its id"
    -- One of a video's own subtitle files given the name a player
    -- looks for, in the language a person says.
    | t == "/v1/sub-name" -> placed $ \video _ -> either (plain 400 . B.pack . (<> "\n")) (\dest -> plain 200 ("named " <> text (nameOf dest) <> "\n")) <$> nameSubtitle video (untext (word "path")) (decodeUtf8With lenientDecode (word "lang"))
    | t == "/v1/sub-out" -> placed $ \video _ -> either (plain 400 . B.pack . (<> "\n")) (\dest -> plain 200 ("put aside as " <> text (nameOf dest) <> "\n")) <$> asideSubtitle video (untext (word "path"))
    -- subdl asked now for this file, in the languages given or else
    -- every wanted one it lacks.
    | t == "/v1/sub-fetch" -> case numbers "file" of
        (n : _) -> tmdbWork $ \cfg store _ -> do
          net <- vNet v
          said <- fetchFile cfg net store n [ decodeUtf8With lenientDecode l | (k, l) <- pairs, k == "lang", not (B.null l), B.length l <= 3, B.all (`elem` [ 'a' .. 'z' ]) l ]
          pure (plain 200 (B.unlines (map text (if null said then [ "nothing was asked for: give a line of lang" ] else said))))
        [] -> refuse "say which: a line of file and its id, and a line of lang for each language"
    -- What TMDB has of one kind of picture for this file's title.
    | t == "/v1/art-offers" -> case numbers "file" of
        (n : _) -> tmdbWork $ \_ store _ -> do
          net <- vNet v
          match <- matchOf store n
          case match of
            Nothing -> pure (plain 400 "the database does not say which title it is; say it first\n")
            Just m -> do
              let (seg, ident) = case m of
                    MovieIs i -> ("movie", i)
                    EpisodeIs i _ _ -> ("tv", i)
              got <- Art.offers net seg ident (decodeUtf8With lenientDecode (word "kind"))
              pure (either (\why -> plain 503 (text why <> "\n")) (\found -> tsv [ [ Just (encodeUtf8 path), Just (B.pack (show w)), Just (B.pack (show h)), Just (encodeUtf8 lang) ] | (path, w, h, lang) <- take 60 found ]) got)
        [] -> refuse "say which: a line of file and its id, and a line of kind: poster, fanart or logo"
    | t == "/v1/art-set" -> placed $ \_ folder -> do
        net <- vNet v
        either (plain 400 . B.pack . (<> "\n")) (\dest -> plain 200 ("the " <> word "kind" <> " is now TMDB's " <> word "path" <> ", kept as " <> text (nameOf dest) <> "\n")) <$> Art.setPicture net folder (decodeUtf8With lenientDecode (word "kind")) (decodeUtf8With lenientDecode (word "path"))
    -- Files sent through the renamer again as what they are.
    | t == "/v1/again" -> case numbers "file" of
        files@(_ : _) -> tmdbWork $ \cfg store raw -> do
          done <- sentBack store (take 200 files) (mapM (\f -> (,) f <$> again cfg store raw f) (take 200 files))
          pure (plain 200 (B.unlines [ B.pack (show f) <> ": " <> either text (const "sent back to its queue; the next run names it") outcome | (f, outcome) <- done ]))
        [] -> refuse "say which: a line of file for each file"
    | t == "/v1/quarantine" -> case (vQuarantine v, numbers "mark") of
        (Nothing, _) -> refuse "this desk has no quarantine folder (FILEBORT_PATH_QUARANTINE), so it takes nothing out"
        (_, []) -> refuse "say which: a line of mark and an open wrong mark's number"
        (Just q, ids) -> answering tsv (takeOut v q (word "dry" == "1") (take Marks.maxSubjects ids))
    | t == "/v1/discard" -> case (vQuarantine v, numbers "file") of
        (Nothing, _) -> refuse "this desk has no quarantine folder (FILEBORT_PATH_QUARANTINE), and the trash is inside it, so nothing is thrown away"
        (_, []) -> refuse "say which: a line of file for each file"
        (Just q, files) -> answering tsv (discard v q (word "dry" == "1") (take 200 files))
    | t == "/v1/discarded" -> answering tsv (`rows` "select count(*), coalesce(sum(bytes), 0) from desk_discarded where now_at <> ''")
    | t == "/v1/restore" -> case numbers "id" of
        [] -> refuse "say which: a line of id and a number from /v1/quarantined"
        ids -> answering tsv (putBack ids)
    | t == "/v1/quarantined" -> answering tsv (`rows` "select id, mark, file_id, was, held_at, state, error, extract(epoch from coalesce(done_at, at))::bigint from desk_quarantined where state in ('held', 'failed') order by id desc limit 2000")
  (t, _) | t `elem` known -> pure (plain 405 "POST only, but for GET /v1/desk and /v1/poster\n")
  _ -> pure (plain 404 "no such thing here\n")
  where
    ls = bodyLines body
    pairs = [ (k, val) | [ Just k, Just val ] <- ls ]
    word name = fromMaybe "" (lookup name pairs)
    numbers name = filter (> 0) (numbers0 name)
    -- A season can be 0: the specials.
    numbers0 name = [ n | (k, val) <- pairs, k == name, Just (n, rest) <- [ B.readInt val ], B.null rest, n >= 0, n < 100000000 ]
    answered kind = either (\why -> plain 503 (text why <> "\n")) (either (\why -> plain 503 (text why <> "\n")) tsv . searchRows kind)
    -- Files said again: each that was not waiting has been sent back
    -- to a queue by what ran, and what it left behind is seen to.
    sentBack :: Store -> [Int] -> IO a -> IO a
    sentBack store files act = do
      before <- mapM (Store.fileKind store) files
      done <- act
      forM_ (zip files before) $ \(file, was) -> do
        now <- Store.fileKind store file
        case (was, now) of
          (Just (_, stage, _, path), Just (_, "staging", _, at)) | stage /= "staging" && at /= path -> leftBehind v held file stage (T.unpack path)
          _ -> pure ()
      pure done
    -- Work with the renamer's store and TMDB. What goes wrong in it
    -- (TMDB not reached, the store not opened) is the reply.
    tmdbWork :: (Config -> Store -> Raw -> IO ByteString) -> IO ByteString
    tmdbWork work = case vTmdb v of
      Nothing -> refuse "this desk has no TMDB key, so it cannot ask TMDB"
      Just (Asking with) -> do
        done <- try (with work)
        pure (either (\(e :: SomeException) -> plain 503 (B.pack (show e) <> "\n")) id done)
    number name fallback = case numbers name of
      (n : _) -> n
      [] -> fallback
    known = [ "/v1/discard", "/v1/discarded", "/v1/sub-name", "/v1/sub-out", "/v1/sub-fetch", "/v1/art-offers", "/v1/art-set", "/v1/again", "/v1/assign-episode", "/v1/assign-show", "/v1/pending-episodes", "/v1/search", "/v1/season", "/v1/file", "/v1/desk", "/v1/mark", "/v1/unmark", "/v1/settle", "/v1/marks", "/v1/marked", "/v1/movies", "/v1/shows", "/v1/episodes", "/v1/pending", "/v1/assign", "/v1/quarantine", "/v1/restore", "/v1/quarantined" ]
    refuse why = pure (plain 400 (B.pack why <> "\n"))
    answering shape work = either (\why -> plain 503 (B.pack why <> "\n")) shape <$> withDb v held work
    ask :: Db -> ByteString -> ByteString -> Int -> IO ()
    ask db w kind n = do
      exec db "truncate vdesk_ask"
      copyIn db "vdesk_ask (word, kind, n)" [ [ Just w, Just kind, Just (B.pack (show n)) ] ]
    -- The window and the order are numbers and words of this file.
    window = " offset " <> B.pack (show (max 0 (min 10000000 (number "offset" 0)))) <> " limit " <> B.pack (show (max 1 (min 2000 (number "limit" 200))))
    moviesStatement =
      "select f.file_id, m.tmdb_id, coalesce(m.title, f.hint_title, f.original_name), coalesce(m.year, f.hint_year), f.stage, f.original_path,\
      \ f.height, f.video_codec, f.size_bytes, round(f.duration_sec)::bigint, a.match_source, a.confidence,\
      \ extract(epoch from coalesce(a.associated_at, f.probed_at))::bigint, count(*) over ()\
      \ from files f left join associations a on a.file_id = f.file_id left join movies m on m.tmdb_id = a.tmdb_id cross join vdesk_ask o\
      \ where f.media_kind = 'movie' and f.stage not in ('missing', 'quarantined')\
      \ and (o.word = '' or position(lower(o.word) in lower(coalesce(m.title, '') || ' ' || coalesce(m.original_title, '') || ' ' || f.original_name)) > 0)\
      \ and (o.kind = '' or exists (select 1 from marks k where k.subject = f.file_id::text and k.kind = o.kind and k.settled_at is null))\
      \ order by "
        <> sortOf (word "sort")
        <> (if word "desc" == "1" then " desc" else " asc")
        <> " nulls last, f.file_id"
        <> window
    showsStatement =
      "select s.tmdb_show_id, s.name, s.first_air_year, count(distinct (e.season, e.episode)), count(distinct e.season), count(distinct e.file_id), min(e.file_id)\
      \ from shows s join episode_associations e on e.tmdb_show_id = s.tmdb_show_id\
      \ join files f on f.file_id = e.file_id and f.stage not in ('missing', 'quarantined') cross join vdesk_ask o\
      \ where (o.word = '' or position(lower(o.word) in lower(s.name)) > 0)\
      \ group by s.tmdb_show_id, s.name, s.first_air_year order by lower(s.name)"
    episodesStatement =
      "select f.file_id, e.season, e.episode, coalesce(p.title, ''), f.stage, f.original_path, f.height, f.video_codec, f.size_bytes, round(f.duration_sec)::bigint\
      \ from episode_associations e join files f on f.file_id = e.file_id and f.stage not in ('missing', 'quarantined')\
      \ left join episodes p on p.tmdb_show_id = e.tmdb_show_id and p.season = e.season and p.episode = e.episode cross join vdesk_ask o\
      \ where e.tmdb_show_id = o.n order by e.season, e.episode, f.file_id"
    pendingStatement =
      "select kind, file_id, c1, c2, c3, c4 from (\
      \ select 'file' as kind, f.file_id, f.original_name as c1, substring(f.original_path from '([^/]+)/[^/]+$') as c2, f.hint_title as c3, f.hint_year::text as c4, 1000000 as score\
      \ from files f left join associations a on a.file_id = f.file_id\
      \ where a.file_id is null and f.stage not in ('buffer', 'missing', 'quarantined') and f.media_kind = 'movie'\
      \ union all\
      \ select 'candidate', c.file_id, c.tmdb_id::text, c.title, left(c.release_date, 4), c.score::text, c.score\
      \ from resolve_candidates c join files f on f.file_id = c.file_id where f.stage not in ('missing', 'quarantined')\
      \ ) pending order by file_id, score desc"
    fileStatement =
      "select * from (\
      \ select 'file' as what, f.file_id::text as a, f.media_kind as b, f.original_name as c, substring(f.original_path from '([^/]+)/[^/]+$') as d, f.original_path as e, f.stage as g,\
      \ f.hint_title as h, f.hint_year::text as i, round(f.duration_sec)::bigint::text as j, f.height::text as k, f.video_codec as l, f.size_bytes::text as m, 0 as o1, 0 as o2\
      \ from files f, vdesk_ask o where f.file_id = o.n\
      \ union all\
      \ select 'movie', m.tmdb_id::text, m.title, m.year::text, a.match_source, a.confidence::text, null, null, null, null, null, null, null, 1, 0\
      \ from associations a join movies m on m.tmdb_id = a.tmdb_id, vdesk_ask o where a.file_id = o.n\
      \ union all\
      \ select 'episode', s.tmdb_show_id::text, s.name, e.season::text, e.episode::text, coalesce(p.title, ''), e.match_source, e.confidence::text, null, null, null, null, null, 2, e.season * 10000 + e.episode\
      \ from episode_associations e join shows s on s.tmdb_show_id = e.tmdb_show_id\
      \ left join episodes p on p.tmdb_show_id = e.tmdb_show_id and p.season = e.season and p.episode = e.episode, vdesk_ask o where e.file_id = o.n\
      \ ) whole order by o1, o2"
    still n at small = do
      found <- withDb v held (\db -> ask db "" "" n >> rows db "select f.original_path, f.duration_sec::text from files f, vdesk_ask o where f.file_id = o.n and f.stage <> 'missing'")
      case found of
        Right [ [ Just path, Just long ] ] | [ (seconds, "") ] <- reads (B.unpack long) :: [(Double, String)], seconds > 0 -> do
          there <- doesFileExist (untext path)
          if not there
            then pure (plain 404 "the file is not where the database says\n")
            else do
              let second = seconds * fromIntegral at / 1000
                  taking keyOnly = capture 40 (vFfmpeg v) (stillArgs (untext path) second small keyOnly) ""
              got <- bracket_ (waitQSem stills) (signalQSem stills) $ do
                cheap <- taking True
                -- Nothing came: the second is in the file's last
                -- stretch, after its last keyframe.
                if either (const False) ((> 100) . B.length) cheap then pure cheap else taking False
              pure $ case got of
                Right jpeg | B.length jpeg > 100 -> keepable 86400 "image/jpeg" jpeg
                Right _ -> plain 404 "ffmpeg found no picture there\n"
                Left why -> plain 503 (text why <> "\n")
        _ -> pure (plain 404 "no such file, or no length is known for it\n")
    poster n = do
      found <- withDb v held (\db -> ask db "" "" n >> rows db "select f.original_path from files f, vdesk_ask o where f.file_id = o.n")
      case found of
        Right [ [ Just path ] ] -> do
          let file = untext path
              dirs = take 3 (iterate parentOf (parentOf file))
              candidates = [ d <> "/" <> name | d <- dirs, name <- posterNames (nameOf file), not (null d) ]
          there <- firstThat candidates
          case there of
            -- A card is made again whenever its list's window moves,
            -- and asks for its picture each time: so the browser may
            -- keep the picture, and the answer that there is none, for
            -- ten minutes. The page asks past that when it has set a
            -- picture itself (its addresses carry a number).
            Nothing -> pure (absentFor 600 "no picture beside it\n")
            Just p -> do
              got <- tryIO (B.readFile p)
              pure (either (const (plain 404 "the picture could not be read\n")) (keepable 600 (if ".png" `isSuffixOf` map toLower p then "image/png" else "image/jpeg")) got)
        _ -> pure (plain 404 "no such file\n")
    -- Where a file is and what it is: its path, its kind, its length,
    -- its probe and its stage.
    whereStatement = "select f.original_path, f.media_kind, f.duration_sec::text, f.probe_json, f.stage from files f, vdesk_ask o where f.file_id = o.n"
    -- The folder a title's pictures are in: a movie's own, and for an
    -- episode its show's, which is the one above its season's.
    titleFolder path kind = if kind == "episode" then parentOf (parentOf (untext path)) else parentOf (untext path)
    -- What a person can see to for this file: its subtitles, and the
    -- pictures of its title.
    care place = case place of
      [ [ Just path, Just kind, long, probe, Just stage ] ] | stage /= "missing" -> do
        let seconds = case reads (B.unpack (fromMaybe "0" long)) :: [(Double, String)] of
              [ (d, "") ] -> d
              _ -> 0
            streams = either (const []) (map snd . pSubtitles) (probedFromJson (fromMaybe "" probe))
            folder = titleFolder path kind
        subs <- either (const []) id <$> tryIO (subtitlesOf (untext path) seconds streams)
        pics <- mapM (\k -> (,) k <$> maybe (pure False) (\name -> doesFileExist (folder <> "/" <> name)) (Art.pictureName k)) [ "poster", "fanart", "logo" ]
        pure
          ( [ Just "sub" : map (Just . encodeUtf8) row | row <- subs ]
              <> [ [ Just "art", Just (encodeUtf8 k), Just (if there then "1" else "0") ] | (k, there) <- pics ]
              <> [ [ Just "want", Just (encodeUtf8 l) ] | l <- vSubLangs v ]
          )
      _ -> pure []
    -- Work on a file that is somewhere: its video and its title's folder.
    placed work = case numbers "file" of
      (n : _) -> do
        found <- withDb v held (\db -> ask db "" "" n >> rows db whereStatement)
        case found of
          Right [ [ Just path, Just kind, _, _, Just stage ] ] | stage /= "missing" -> work (untext path) (titleFolder path kind)
          Right _ -> pure (plain 404 "no such file\n")
          Left why -> pure (plain 503 (B.pack why <> "\n"))
      [] -> refuse "say which: a line of file and its id"
    picture n name = do
      found <- withDb v held (\db -> ask db "" "" n >> rows db whereStatement)
      case found of
        Right [ [ Just path, Just kind, _, _, _ ] ] -> do
          let p = titleFolder path kind <> "/" <> name
          ok <- firstThat [ p ]
          case ok of
            Nothing -> pure (plain 404 "no such picture\n")
            Just _ -> either (const (plain 404 "the picture could not be read\n")) (respond 200 (if ".png" `isSuffixOf` p then "image/png" else "image/jpeg")) <$> tryIO (B.readFile p)
        _ -> pure (plain 404 "no such file\n")
    firstThat [] = pure Nothing
    firstThat (p : rest) = do
      ok <- doesFileExist p
      small <- if ok then either (const False) (< 8000000) <$> tryIO (getFileSize p) else pure False
      if small then pure (Just p) else firstThat rest

-- | A file that was in the library, named in the buffer, or held in
-- quarantine has been sent back to a queue to be named again. What it
-- left is of the name it had: its NFO, its pictures, and its folder if
-- that was the movie's own and no other file of the library is in it.
-- That goes to the quarantine folder, since nothing is deleted here;
-- with no quarantine folder it stays, and the journal says so. A file
-- that was held is no longer listed as held.
leftBehind :: VideoDesk -> Held -> Int -> T.Text -> FilePath -> IO ()
leftBehind v held file stage old = do
  let folder = parentOf old
      asking :: Db -> FilePath -> Int -> IO ()
      asking db w n = exec db "truncate vdesk_ask" >> copyIn db "vdesk_ask (word, kind, n)" [ [ Just (text w), Just "", Just (B.pack (show n)) ] ]
  _ <- withDb v held (\db -> asking db "" file >> exec db "update desk_quarantined q set state = 'requeued', done_at = now() from vdesk_ask o where q.state = 'held' and q.file_id = o.n")
  when (stage `elem` [ "library", "buffer" ]) $ case vQuarantine v of
    Nothing -> say ("desk: file " <> show file <> " was sent back to be named again; what it left in " <> folder <> " stays there, since no quarantine folder is configured")
    Just q -> do
      others <- withDb v held (\db -> asking db folder 0 >> rows db "select count(*) from files f, vdesk_ask o where f.stage in ('library', 'buffer') and left(f.original_path, length(o.word) + 1) = o.word || '/'")
      let own = parentOf folder `elem` [ vMovies v, vBuffer v ] && others == Right [ [ Just "0" ] ]
          to = heldPath [ vMovies v, vTv v ] q
          carry from = do
            taken <- doesPathExist (to from)
            moved <- if taken then pure (Left "something is already held under that name") else tryIO (createDirectoryIfMissing True (parentOf (to from)) >> renamePath from (to from))
            either (\why -> say ("desk: left behind: " <> from <> ": " <> why)) pure moved
      if own
        then carry folder
        else do
          names <- either (const []) id <$> tryIO (listDirectory folder)
          mapM_ (\name -> carry (folder <> "/" <> name)) (sidecars (nameOf old) names)

-- | Throw files away (filebort-desk.allium, FileIsThrownAway). Each
-- goes to the trash with what carries its name, or with its folder
-- when it is a movie alone in a folder of its own: directly under the
-- library or the buffer, or a folder that was taken out whole. Then it
-- is taken out of the database. A file that is not on disk any more is
-- taken out of the database all the same. Nothing is deleted.
discard :: VideoDesk -> FilePath -> Bool -> [Int] -> Db -> IO [[Maybe ByteString]]
discard v quarantine dry ids db = do
  day <- show . utctDay <$> getCurrentTime
  let trash = trashOf quarantine
      under = trash <> "/" <> day
  exec db "truncate mark_in"
  copyIn db "mark_in (id)" [ [ Just (B.pack (show n)) ] | n <- ids ]
  named <- rows db "select f.file_id, f.original_path, f.media_kind, f.stage, coalesce(f.crc32, ''), coalesce(f.size_bytes, 0), f.original_name from files f where f.file_id in (select id from mark_in where id is not null) order by f.file_id"
  done <- forM named $ \case
    [ Just file, Just pathB, Just kind, Just _stage, Just crc, Just bytes, nameB ] -> do
      let path = untext pathB
          folder = parentOf path
      exec db "truncate vdesk_ask"
      copyIn db "vdesk_ask (word, kind, n)" [ [ Just (text folder), Just "", Just "0" ] ]
      sharing <- rows db "select count(*) from files f, vdesk_ask o where f.stage <> 'missing' and left(f.original_path, length(o.word) + 1) = o.word || '/'"
      heldWhole <- rows db "select count(*) from desk_quarantined q, vdesk_ask o where q.state = 'held' and q.held_at = o.word"
      let alone = sharing == [ [ Just "1" ] ]
          own = parentOf folder `elem` filter (not . null) [ vMovies v, vBuffer v ] || heldWhole /= [ [ Just "0" ] ]
          whole = kind == "movie" && not (null folder) && alone && own
          was = if whole then folder else path
      there <- doesPathExist was
      beside <- if whole || not there then pure [] else either (const []) (sidecars (nameOf path)) <$> tryIO (listDirectory folder)
      -- Each thing thrown away has a folder of its own in the day's
      -- folder, named by the file's number, so what went with it lies
      -- with it and is deleted with it.
      holder <- if there then free under (B.unpack file) else pure ""
      let to = if there then holder <> "/" <> nameOf was else ""
      result <-
        if dry || not there
          then pure (Right ())
          else moving was to beside
      pure
        [ Just file, Just crc, Just (fromMaybe "" nameB), Just kind, Just (text was), Just (text to), Just (text holder), Just (text trash), Just bytes, Just (text folder), Just (if whole then "t" else "f")
        , either (Just . text) (const Nothing) result
        ]
    _ -> pure []
  unless dry $ do
    exec db "truncate vdesk_gone"
    copyIn db "vdesk_gone (file_id, crc32, name, kind, was, now_at, trash_root, bytes, folder, whole, error)" [ [ file, crc, name, kind, was, holder, root, bytes, folder, whole, why ] | [ file, crc, name, kind, was, _, holder, root, bytes, folder, whole, why ] <- done ]
    exec db "begin"
    exec db "insert into desk_discarded (file_id, crc32, name, kind, was, now_at, trash_root, bytes) select file_id, crc32, name, kind, was, now_at, trash_root, bytes from vdesk_gone where error is null"
    -- The library's index knows a movie by its folder. A folder that
    -- went whole, and one that has lost the video it was known by, is
    -- taken out of it, and with it the versions and the audit that
    -- hang on it.
    exec db "delete from runtime_audit r using library_movies lm, vdesk_gone g where g.error is null and r.folder_checksum = lm.folder_checksum and lm.folder_path = g.folder and (g.whole or lm.crc32 = g.crc32)"
    exec db "delete from library_movies lm using vdesk_gone g where g.error is null and lm.folder_path = g.folder and (g.whole or lm.crc32 = g.crc32)"
    exec db "update marks set settled_at = now(), settled_how = 'discarded' where settled_at is null and subject in (select file_id::text from vdesk_gone where error is null)"
    exec db "delete from desk_quarantined q using vdesk_gone g where g.error is null and q.file_id = g.file_id"
    -- Its matches, the offers for it and its subtitle audit go with
    -- the row (on delete cascade).
    exec db "delete from files f using vdesk_gone g where g.error is null and f.file_id = g.file_id"
    exec db "commit"
  pure [ [ file, kind, was, if to == Just "" then Just "it is not on disk any more; only the database forgets it" else to, why ] | [ file, _, _, kind, was, to, _, _, _, _, _, why ] <- done ]
  where
    -- A name in the day's folder of the trash that nothing has: the
    -- file's number, or with another number after it.
    free :: FilePath -> FilePath -> IO FilePath
    free dir name = go (1 :: Int)
      where
        go n = do
          let candidate = dir <> "/" <> (if n == 1 then name else name <> " " <> show n)
          taken <- doesPathExist candidate
          if taken && n < 1000 then go (n + 1) else pure candidate
    moving was to beside = do
      r <- tryIO (createDirectoryIfMissing True (parentOf to) >> renamePath was to)
      case r of
        Left why
          | acrossMounts why -> pure (Left "the quarantine folder is on another file system than this file, and the trash is inside it. Nothing was moved")
          | otherwise -> pure (Left why)
        Right () -> do
          forM_ beside $ \name -> do
            moved <- tryIO (renamePath (parentOf was <> "/" <> name) (parentOf to <> "/" <> name))
            either (\why -> say ("desk: left behind: " <> parentOf was <> "/" <> name <> ": " <> why)) pure moved
          pure (Right ())

-- | Take out what the marks named. The reply is a line for each: the
-- mark, the file's id, where it was, where it is held or would be, and
-- why not when it could not be moved.
takeOut :: VideoDesk -> FilePath -> Bool -> [Int] -> Db -> IO [[Maybe ByteString]]
takeOut v quarantine dry ids db = do
  exec db "truncate mark_in"
  copyIn db "mark_in (id)" [ [ Just (B.pack (show n)) ] | n <- ids ]
  named <-
    rows
      db
      "select m.id, f.file_id, f.original_path, f.media_kind, f.stage from marks m join files f on f.file_id::text = m.subject\
      \ where m.kind = 'wrong' and m.settled_at is null and m.subject ~ '^[0-9]+$' and m.id in (select id from mark_in where id is not null)\
      \ and f.stage not in ('missing', 'quarantined') order by m.id"
  done <- forM named $ \case
    [ Just mark, Just file, Just pathB, Just kind, Just stage ] -> do
      let path = untext pathB
          folder = parentOf path
      -- How many of the library's files that folder holds. A second
      -- copy of the movie beside this one is not what was marked.
      exec db "truncate vdesk_ask"
      copyIn db "vdesk_ask (word, kind, n)" [ [ Just (text folder), Just "", Just "0" ] ]
      sharing <- rows db "select count(*) from files f, vdesk_ask o where f.stage not in ('missing', 'quarantined') and left(f.original_path, length(o.word) + 1) = o.word || '/'"
      let -- A movie alone in a folder of its own, directly under the
          -- library.
          whole = kind == "movie" && parentOf folder == vMovies v && not (null folder) && sharing == [ [ Just "1" ] ]
          was = if whole then folder else path
          held = heldPath [ vMovies v, vTv v ] quarantine was
      beside <- if whole then pure [] else either (const []) (sidecars (nameOf path)) <$> tryIO (listDirectory folder)
      taken <- doesPathExist held
      result <-
        if taken
          then pure (Left "something is already held under that name")
          else if dry then pure (Right ()) else moving was held beside
      pure [ Just mark, Just file, Just (text was), Just (text held), Just (text (concatMap (<> "\t") beside)), Just stage, either (Just . text) (const Nothing) result ]
    _ -> pure []
  unless dry $ do
    exec db "truncate vdesk_put"
    copyIn db "vdesk_put (mark, file_id, was, held_at, companions, was_stage, error)" (filter (not . null) done)
    exec db "begin"
    exec db "insert into desk_quarantined (mark, file_id, was, held_at, companions, was_stage, state, error, done_at) select mark, file_id, was, held_at, companions, was_stage, case when error is null then 'held' else 'failed' end, error, now() from vdesk_put"
    -- Every file that was under what moved, not only the one marked:
    -- two copies of a movie can share its folder.
    -- The row says where the file is now (PathIsWhereTheFileIs).
    exec db "update files f set stage = 'quarantined', original_path = p.held_at || substring(f.original_path from length(p.was) + 1) from vdesk_put p where p.error is null and f.stage not in ('missing', 'quarantined') and (f.original_path = p.was or left(f.original_path, length(p.was) + 1) = p.was || '/')"
    exec db "update marks set settled_at = now(), settled_how = 'quarantined' where settled_at is null and id in (select mark from vdesk_put where error is null)"
    exec db "commit"
  pure [ [ mark, file, was, held, why ] | [ mark, file, was, held, _, _, why ] <- done ]
  where
    moving was held beside = do
      r <- tryIO (createDirectoryIfMissing True (parentOf held) >> renamePath was held)
      case r of
        Left why
          | acrossMounts why -> pure (Left "the quarantine folder is on another file system than the library, and a library file is not copied. Put it on the same one")
          | otherwise -> pure (Left why)
        Right () -> do
          -- What carries its name goes with it. One that will not is
          -- said and left; the video is out either way.
          forM_ beside $ \name -> do
            moved <- tryIO (renamePath (parentOf was <> "/" <> name) (parentOf held <> "/" <> name))
            either (\why -> say ("desk: left behind: " <> parentOf was <> "/" <> name <> ": " <> why)) pure moved
          pure (Right ())

-- | Put back what is held, where nothing has taken its place. The
-- reply is a line for each: its number and why not, or nothing.
putBack :: [Int] -> Db -> IO [[Maybe ByteString]]
putBack ids db = do
  exec db "truncate mark_in"
  copyIn db "mark_in (id)" [ [ Just (B.pack (show n)) ] | n <- ids ]
  held <- rows db "select id, was, held_at, companions from desk_quarantined where state = 'held' and id in (select id from mark_in where id is not null) order by id"
  done <- forM held $ \case
    [ Just i, Just wasB, Just heldB, Just beside ] -> do
      let was = untext wasB
          at = untext heldB
      taken <- doesPathExist was
      r <-
        if taken
          then pure (Left "something is where it was, so it stays held")
          else tryIO (createDirectoryIfMissing True (parentOf was) >> renamePath at was)
      when (either (const False) (const True) r) $
        forM_ (filter (not . null) (map untext (B.split '\t' beside))) $ \name ->
          tryIO (renamePath (parentOf at <> "/" <> name) (parentOf was <> "/" <> name))
      pure [ Just i, either (Just . text) (const Nothing) r ]
    _ -> pure []
  exec db "truncate vdesk_put"
  copyIn db "vdesk_put (mark, error)" (filter (not . null) done)
  exec db "begin"
  exec db "update files f set stage = q.was_stage, original_path = q.was || substring(f.original_path from length(q.held_at) + 1) from desk_quarantined q join vdesk_put p on p.mark = q.id where p.error is null and f.stage = 'quarantined' and (f.original_path = q.held_at or left(f.original_path, length(q.held_at) + 1) = q.held_at || '/')"
  exec db "update marks set settled_how = 'restored' where settled_how = 'quarantined' and id in (select q.mark from desk_quarantined q join vdesk_put p on p.mark = q.id where p.error is null)"
  exec db "update desk_quarantined q set state = 'restored', error = null, done_at = now() from vdesk_put p where p.mark = q.id and p.error is null"
  exec db "update desk_quarantined q set error = p.error from vdesk_put p where p.mark = q.id and p.error is not null"
  exec db "commit"
  pure (filter (not . null) done)
