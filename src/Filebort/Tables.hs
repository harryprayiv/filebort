-- | uniDork's database, as it is.
--
-- Every statement here is copied by a script out of uniDork's
-- snapshots/namespace.u (commit c01b815): the Ddl definitions of its Db,
-- Tv.Db and Art namespaces, in the order Db.createSchema and
-- Tv.Db.createSchema run them, with Db.migrate's ALTERs. Nothing was
-- retyped and nothing was changed, so a dump uniDork took restores into
-- a database filebort then uses as it stands: the same tables, the same
-- columns, the same keys. Every statement is "IF NOT EXISTS", so running
-- them against uniDork's own database changes nothing in it.
--
-- GENERATED. To change the schema, add statements after these; do not
-- edit the copied ones.
module Filebort.Tables
  ( statements
  , subtitleAuditDdl
  , runtimeAuditDdl
  , versionChangesDdl
  , discardedDdl
  ) where

import Data.ByteString (ByteString)

statements :: [ByteString]
statements =
  -- Db.libraryMoviesDdl
  [ "CREATE TABLE IF NOT EXISTS library_movies (\n  id                 SERIAL PRIMARY KEY,\n  folder_checksum    TEXT NOT NULL UNIQUE,\n  crc32              TEXT,\n  size_bytes         BIGINT,\n  kodi_id            TEXT NOT NULL DEFAULT '',\n  imdb_id            TEXT,\n  tmdb_id            TEXT,\n  tvdb_id            TEXT,\n  title              TEXT NOT NULL DEFAULT '',\n  original_title     TEXT NOT NULL DEFAULT '',\n  sort_title         TEXT NOT NULL DEFAULT '',\n  collection         TEXT,\n  year               INTEGER,\n  rating             DOUBLE PRECISION NOT NULL DEFAULT 0,\n  votes              INTEGER NOT NULL DEFAULT 0,\n  mpaa               TEXT NOT NULL DEFAULT '',\n  runtime            INTEGER,\n  plot               TEXT NOT NULL DEFAULT '',\n  tagline            TEXT NOT NULL DEFAULT '',\n  folder_path        TEXT,\n  nfo_path           TEXT,\n  video_file_path    TEXT,\n  file_size_bytes    BIGINT,\n  parsed_size_str    TEXT,\n  parsed_resolution  TEXT,\n  parsed_codec       TEXT,\n  parsed_bit_depth   INTEGER,\n  parsed_runtime_min INTEGER,\n  actual_runtime_sec INTEGER,\n  imported_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),\n  updated_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()\n)"
  -- Db.childDdl
  , "CREATE TABLE IF NOT EXISTS movie_video_streams (id SERIAL PRIMARY KEY, folder_checksum TEXT NOT NULL REFERENCES library_movies(folder_checksum) ON DELETE CASCADE, codec TEXT NOT NULL DEFAULT '', aspect DOUBLE PRECISION NOT NULL DEFAULT 0, width INTEGER NOT NULL DEFAULT 0, height INTEGER NOT NULL DEFAULT 0)"
  , "CREATE TABLE IF NOT EXISTS movie_audio_tracks (id SERIAL PRIMARY KEY, folder_checksum TEXT NOT NULL REFERENCES library_movies(folder_checksum) ON DELETE CASCADE, track_order INTEGER NOT NULL DEFAULT 0, codec TEXT NOT NULL DEFAULT '', language TEXT NOT NULL DEFAULT '', channels INTEGER NOT NULL DEFAULT 0)"
  , "CREATE TABLE IF NOT EXISTS movie_subtitles (id SERIAL PRIMARY KEY, folder_checksum TEXT NOT NULL REFERENCES library_movies(folder_checksum) ON DELETE CASCADE, track_order INTEGER NOT NULL DEFAULT 0, language TEXT NOT NULL DEFAULT '')"
  , "CREATE TABLE IF NOT EXISTS movie_actors (id SERIAL PRIMARY KEY, folder_checksum TEXT NOT NULL REFERENCES library_movies(folder_checksum) ON DELETE CASCADE, sort_order INTEGER NOT NULL DEFAULT 0, name TEXT NOT NULL DEFAULT '', role TEXT NOT NULL DEFAULT '')"
  , "CREATE TABLE IF NOT EXISTS movie_genres (folder_checksum TEXT NOT NULL REFERENCES library_movies(folder_checksum) ON DELETE CASCADE, genre TEXT NOT NULL, PRIMARY KEY (folder_checksum, genre))"
  , "CREATE TABLE IF NOT EXISTS movie_tags (folder_checksum TEXT NOT NULL REFERENCES library_movies(folder_checksum) ON DELETE CASCADE, tag TEXT NOT NULL, PRIMARY KEY (folder_checksum, tag))"
  , "CREATE TABLE IF NOT EXISTS movie_countries (folder_checksum TEXT NOT NULL REFERENCES library_movies(folder_checksum) ON DELETE CASCADE, country TEXT NOT NULL, PRIMARY KEY (folder_checksum, country))"
  , "CREATE TABLE IF NOT EXISTS movie_studios (folder_checksum TEXT NOT NULL REFERENCES library_movies(folder_checksum) ON DELETE CASCADE, studio TEXT NOT NULL, PRIMARY KEY (folder_checksum, studio))"
  , "CREATE TABLE IF NOT EXISTS movie_directors (folder_checksum TEXT NOT NULL REFERENCES library_movies(folder_checksum) ON DELETE CASCADE, director TEXT NOT NULL, PRIMARY KEY (folder_checksum, director))"
  , "CREATE TABLE IF NOT EXISTS movie_credits (folder_checksum TEXT NOT NULL REFERENCES library_movies(folder_checksum) ON DELETE CASCADE, credit TEXT NOT NULL, PRIMARY KEY (folder_checksum, credit))"
  -- Db.tmdbMoviesDdl
  , "CREATE TABLE IF NOT EXISTS movies (\n  tmdb_id           INTEGER PRIMARY KEY,\n  imdb_id           TEXT,\n  tvdb_id           TEXT,\n  title             TEXT NOT NULL DEFAULT '',\n  original_title    TEXT NOT NULL DEFAULT '',\n  original_language TEXT NOT NULL DEFAULT '',\n  year              INTEGER,\n  runtime_min       INTEGER,\n  overview          TEXT NOT NULL DEFAULT '',\n  tagline           TEXT NOT NULL DEFAULT '',\n  mpaa              TEXT NOT NULL DEFAULT '',\n  vote_average      DOUBLE PRECISION NOT NULL DEFAULT 0,\n  vote_count        INTEGER NOT NULL DEFAULT 0,\n  collection        TEXT,\n  details_json      TEXT NOT NULL,\n  fetched_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()\n)"
  -- Db.filesDdl
  , "CREATE TABLE IF NOT EXISTS files (\n  file_id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,\n  crc32           TEXT NOT NULL,\n  size_bytes      BIGINT NOT NULL,\n  original_path   TEXT NOT NULL,\n  original_name   TEXT NOT NULL,\n  duration_sec    DOUBLE PRECISION NOT NULL DEFAULT 0,\n  video_codec     TEXT NOT NULL DEFAULT '',\n  width           INTEGER NOT NULL DEFAULT 0,\n  height          INTEGER NOT NULL DEFAULT 0,\n  bit_depth       INTEGER NOT NULL DEFAULT 8,\n  probe_json      TEXT NOT NULL,\n  hint_title      TEXT,\n  hint_year       INTEGER,\n  hint_tmdb_id    INTEGER,\n  proposed_name   TEXT,\n  proposed_folder TEXT,\n  stage           TEXT NOT NULL DEFAULT 'library',\n  media_kind      TEXT NOT NULL DEFAULT 'movie',\n  probed_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),\n  UNIQUE (crc32, size_bytes)\n)"
  -- Db.probeCacheDdl
  , "CREATE TABLE IF NOT EXISTS probe_cache (\n  original_path TEXT PRIMARY KEY,\n  mtime         BIGINT NOT NULL,\n  size_bytes    BIGINT NOT NULL,\n  file_id       BIGINT REFERENCES files(file_id) ON DELETE SET NULL,\n  cached_at     TIMESTAMPTZ NOT NULL DEFAULT NOW()\n)"
  -- Db.associationsDdl
  , "CREATE TABLE IF NOT EXISTS associations (\n  file_id       BIGINT NOT NULL REFERENCES files(file_id) ON DELETE CASCADE,\n  tmdb_id       INTEGER NOT NULL REFERENCES movies(tmdb_id) ON DELETE CASCADE,\n  confidence    INTEGER NOT NULL DEFAULT 0,\n  match_source  TEXT NOT NULL DEFAULT '',\n  associated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),\n  PRIMARY KEY (file_id, tmdb_id)\n)"
  -- Db.resolveCandidatesDdl
  , "CREATE TABLE IF NOT EXISTS resolve_candidates (\n  file_id      BIGINT NOT NULL REFERENCES files(file_id) ON DELETE CASCADE,\n  tmdb_id      INTEGER NOT NULL,\n  score        INTEGER NOT NULL DEFAULT 0,\n  title        TEXT NOT NULL DEFAULT '',\n  release_date TEXT NOT NULL DEFAULT '',\n  popularity   DOUBLE PRECISION NOT NULL DEFAULT 0,\n  suggested_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),\n  PRIMARY KEY (file_id, tmdb_id)\n)"
  , "CREATE INDEX IF NOT EXISTS idx_resolve_candidates_score ON resolve_candidates(file_id, score DESC)"
  -- Db.editionsDdl
  , "CREATE TABLE IF NOT EXISTS movie_editions (\n  edition_id    BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,\n  tmdb_id       TEXT NOT NULL,\n  edition_key   TEXT NOT NULL,\n  label         TEXT NOT NULL DEFAULT '',\n  runtime_sec   INTEGER NOT NULL DEFAULT 0,\n  is_standard   BOOLEAN NOT NULL DEFAULT false,\n  built_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),\n  UNIQUE (tmdb_id, edition_key)\n)"
  -- Db.versionsDdl
  , "CREATE TABLE IF NOT EXISTS movie_versions (\n  version_id      BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,\n  edition_id      BIGINT NOT NULL REFERENCES movie_editions(edition_id) ON DELETE CASCADE,\n  folder_checksum TEXT NOT NULL REFERENCES library_movies(folder_checksum) ON DELETE CASCADE,\n  crc32           TEXT NOT NULL DEFAULT '',\n  score           BIGINT NOT NULL DEFAULT 0,\n  version_label   TEXT NOT NULL DEFAULT '',\n  is_default      BOOLEAN NOT NULL DEFAULT false,\n  UNIQUE (edition_id, folder_checksum)\n)"
  -- Db.cacheDdl
  , "CREATE TABLE IF NOT EXISTS tmdb_search_cache (search_title TEXT NOT NULL, search_year INTEGER NOT NULL, payload TEXT NOT NULL, fetched_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), PRIMARY KEY (search_title, search_year))"
  , "CREATE INDEX IF NOT EXISTS idx_tmdb_search_fetched ON tmdb_search_cache(fetched_at DESC)"
  -- Tv.Db.showsDdl
  , "CREATE TABLE IF NOT EXISTS shows (\n  tmdb_show_id      INTEGER PRIMARY KEY,\n  imdb_id           TEXT,\n  tvdb_id           TEXT,\n  name              TEXT NOT NULL DEFAULT '',\n  original_name     TEXT NOT NULL DEFAULT '',\n  original_language TEXT NOT NULL DEFAULT '',\n  first_air_year    INTEGER,\n  status            TEXT NOT NULL DEFAULT '',\n  rating            TEXT NOT NULL DEFAULT '',\n  details_json      TEXT NOT NULL,\n  fetched_at        TIMESTAMPTZ NOT NULL DEFAULT NOW()\n)"
  -- Tv.Db.episodesDdl
  , "CREATE TABLE IF NOT EXISTS episodes (\n  tmdb_show_id INTEGER NOT NULL REFERENCES shows(tmdb_show_id) ON DELETE CASCADE,\n  season       INTEGER NOT NULL,\n  episode      INTEGER NOT NULL,\n  title        TEXT NOT NULL DEFAULT '',\n  air_date     TEXT,\n  runtime_min  INTEGER,\n  fetched_at   TIMESTAMPTZ NOT NULL DEFAULT NOW(),\n  PRIMARY KEY (tmdb_show_id, season, episode)\n)"
  -- Tv.Db.episodeAssociationsDdl
  , "CREATE TABLE IF NOT EXISTS episode_associations (\n  file_id       BIGINT  NOT NULL REFERENCES files(file_id) ON DELETE CASCADE,\n  tmdb_show_id  INTEGER NOT NULL,\n  season        INTEGER NOT NULL,\n  episode       INTEGER NOT NULL,\n  confidence    INTEGER NOT NULL DEFAULT 0,\n  match_source  TEXT NOT NULL DEFAULT '',\n  associated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),\n  PRIMARY KEY (file_id, tmdb_show_id, season, episode),\n  FOREIGN KEY (tmdb_show_id, season, episode)\n    REFERENCES episodes(tmdb_show_id, season, episode) ON DELETE CASCADE\n)"
  -- Tv.Db.cacheDdl
  , "CREATE TABLE IF NOT EXISTS tmdb_tv_search_cache (search_title TEXT NOT NULL, search_year INTEGER NOT NULL, payload TEXT NOT NULL, fetched_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), PRIMARY KEY (search_title, search_year))"
  , "CREATE TABLE IF NOT EXISTS tmdb_season_cache (tmdb_show_id INTEGER NOT NULL, season INTEGER NOT NULL, payload TEXT NOT NULL, fetched_at TIMESTAMPTZ NOT NULL DEFAULT NOW(), PRIMARY KEY (tmdb_show_id, season))"
  -- Tv.Db.alterFilesDdl
  , "ALTER TABLE files ADD COLUMN IF NOT EXISTS media_kind TEXT NOT NULL DEFAULT 'movie'"
  , "ALTER TABLE files ADD COLUMN IF NOT EXISTS hint_show_tmdb_id INTEGER"
  , "ALTER TABLE files ADD COLUMN IF NOT EXISTS hint_imdb_id TEXT"
  , "ALTER TABLE files ADD COLUMN IF NOT EXISTS hint_season INTEGER"
  , "ALTER TABLE files ADD COLUMN IF NOT EXISTS hint_episode INTEGER"
  -- Db.migrate
  , "ALTER TABLE library_movies ADD COLUMN IF NOT EXISTS crc32 TEXT"
  , "ALTER TABLE library_movies ADD COLUMN IF NOT EXISTS size_bytes BIGINT"
  , "ALTER TABLE library_movies ADD COLUMN IF NOT EXISTS actual_runtime_sec INTEGER"
  , "ALTER TABLE files ADD COLUMN IF NOT EXISTS stage TEXT NOT NULL DEFAULT 'library'"
  -- Art.artworkLogDdl
  , "CREATE TABLE IF NOT EXISTS artwork_log (\n  scope      TEXT NOT NULL,\n  item_key   TEXT NOT NULL,\n  kind       TEXT NOT NULL,\n  path       TEXT NOT NULL,\n  fetched_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),\n  PRIMARY KEY (scope, item_key, kind)\n)"
  -- Db.indexDdl
  , "CREATE INDEX IF NOT EXISTS idx_library_movies_kodi       ON library_movies(kodi_id)"
  , "CREATE INDEX IF NOT EXISTS idx_library_movies_imdb       ON library_movies(imdb_id)"
  , "CREATE INDEX IF NOT EXISTS idx_library_movies_tmdb       ON library_movies(tmdb_id)"
  , "CREATE INDEX IF NOT EXISTS idx_library_movies_tvdb       ON library_movies(tvdb_id)"
  , "CREATE INDEX IF NOT EXISTS idx_library_movies_year       ON library_movies(year)"
  , "CREATE INDEX IF NOT EXISTS idx_library_movies_title      ON library_movies(title)"
  , "CREATE INDEX IF NOT EXISTS idx_library_movies_collection ON library_movies(collection)"
  , "CREATE INDEX IF NOT EXISTS idx_library_movies_crc        ON library_movies(crc32)"
  , "CREATE INDEX IF NOT EXISTS idx_actors_name               ON movie_actors(name)"
  , "CREATE INDEX IF NOT EXISTS idx_files_crc                 ON files(crc32)"
  , "CREATE INDEX IF NOT EXISTS idx_files_original_path       ON files(original_path)"
  , "CREATE INDEX IF NOT EXISTS idx_files_stage               ON files(stage)"
  , "CREATE INDEX IF NOT EXISTS idx_movies_imdb               ON movies(imdb_id)"
  , "CREATE INDEX IF NOT EXISTS idx_movies_title              ON movies(title)"
  , "CREATE INDEX IF NOT EXISTS idx_assoc_tmdb                ON associations(tmdb_id)"
  , "CREATE INDEX IF NOT EXISTS idx_movie_editions_tmdb       ON movie_editions(tmdb_id)"
  , "CREATE INDEX IF NOT EXISTS idx_movie_versions_edition    ON movie_versions(edition_id)"
  , "CREATE INDEX IF NOT EXISTS idx_movie_versions_folder     ON movie_versions(folder_checksum)"
  -- Tv.Db.indexDdl
  , "CREATE INDEX IF NOT EXISTS idx_episodes_show     ON episodes(tmdb_show_id)"
  , "CREATE INDEX IF NOT EXISTS idx_ep_assoc_episode  ON episode_associations(tmdb_show_id, season, episode)"
  , "CREATE INDEX IF NOT EXISTS idx_files_media_kind  ON files(media_kind)"
  , "CREATE INDEX IF NOT EXISTS idx_shows_name        ON shows(name)"
  , "ALTER TABLE artwork_log ADD COLUMN IF NOT EXISTS origin TEXT NOT NULL DEFAULT 'fetched'"
  -- filebort's own, after uniDork's
  -- The name a file had when it was first seen, which is the name it
  -- was downloaded under. original_name is the name it has now: a
  -- rename and a move write over it, and with it whatever the download
  -- said of a cut or a part ("Directors.Cut", "cd1"). A file seen
  -- before this column was made has it only while it still waits in a
  -- queue.
  , "ALTER TABLE files ADD COLUMN IF NOT EXISTS source_name TEXT"
  , "UPDATE files SET source_name = original_name WHERE source_name IS NULL AND stage = 'staging'"
  , subtitleAuditDdl
  , runtimeAuditDdl
  , versionChangesDdl
  ]

-- | What `filebort subs-audit` found for each library file and each
-- wanted language (Filebort.SubAudit): 'inside', 'beside', 'wrong' or
-- 'missing'. tried_at is when subdl was last asked for it and had
-- nothing that could be kept.
subtitleAuditDdl :: ByteString
subtitleAuditDdl = "CREATE TABLE IF NOT EXISTS subtitle_audit (\n  file_id    BIGINT NOT NULL REFERENCES files(file_id) ON DELETE CASCADE,\n  lang       TEXT NOT NULL,\n  state      TEXT NOT NULL,\n  path       TEXT,\n  detail     TEXT NOT NULL DEFAULT '',\n  checked_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),\n  tried_at   TIMESTAMPTZ,\n  PRIMARY KEY (file_id, lang)\n)"

-- | What `filebort movie-runtimes` found for each library movie folder
-- (Filebort.Runtimes).
runtimeAuditDdl :: ByteString
runtimeAuditDdl = "CREATE TABLE IF NOT EXISTS runtime_audit (\n  folder_checksum TEXT PRIMARY KEY,\n  tmdb_id         TEXT NOT NULL DEFAULT '',\n  title           TEXT NOT NULL DEFAULT '',\n  expected_sec    INTEGER,\n  actual_sec      INTEGER,\n  compared_sec    INTEGER,\n  verdict         TEXT NOT NULL,\n  part_no         INTEGER,\n  videos          INTEGER NOT NULL DEFAULT 1,\n  detail          TEXT NOT NULL DEFAULT '',\n  checked_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()\n)"

-- | Every time `filebort movie-versions` gave a library folder another
-- stamp than it had: what it was and what it is. Rows are only added.
-- .inference/filebort.allium, Versions.
versionChangesDdl :: ByteString
versionChangesDdl = "CREATE TABLE IF NOT EXISTS version_changes (\n  change_id       BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,\n  folder_checksum TEXT NOT NULL,\n  tmdb_id         TEXT NOT NULL DEFAULT '',\n  title           TEXT NOT NULL DEFAULT '',\n  was_label       TEXT NOT NULL DEFAULT '',\n  is_label        TEXT NOT NULL DEFAULT '',\n  changed_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()\n)"

-- | What was thrown away: which file it was, where it was, the folder
-- of its own it is in in the trash (nothing when it was not on disk any
-- more; what went with it lies in the same folder), the trash it
-- is in, and its size. `filebort trash` reads this and `filebort trash
-- --empty` deletes by it (Upkeep).
discardedDdl :: ByteString
discardedDdl =
  "create table if not exists desk_discarded (\
  \ id bigserial primary key,\
  \ file_id bigint not null,\
  \ crc32 text not null default '',\
  \ name text not null default '',\
  \ kind text not null default '',\
  \ was text not null,\
  \ now_at text not null default '',\
  \ trash_root text not null default '',\
  \ bytes bigint not null default 0,\
  \ at timestamptz not null default now())"
