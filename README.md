# filebort

filebort names, files and describes media, and keeps what it knows in PostgreSQL so that players can use it. It is one program and one NixOS module with two halves.

`filebort music` keeps a music library as a database: it names new music from its sound (AcoustID, MusicBrainz) and its tags, puts it into the library with its checksum in its name, reads every file, checks it against the recording its tags claim, and measures tempo, key and loudness. A player's page asks it over HTTP. It is the catalog of [nixtune](https://github.com/harryprayiv/nixtune), which now takes it from here.

Every other verb is movies and TV: files in a queue are matched to TMDB, renamed, given NFO files, subtitles and artwork that Kodi reads, and moved into the library. Copies of one movie are grouped into editions and versions. It is a port to Haskell of [uniDork](https://github.com/harryprayiv/uniDork) and keeps uniDork's database tables unchanged, so a dump of a uniDork database restores into it.

Licence: AGPL, version 3 or later. See `LICENSE`.

## State

Not released. As of 2026-12-28 the movie and TV half has been run against one real library of about 7,000 movies and 200 shows as dry runs only: it gives every existing file the name uniDork gave it, says of every unmatched file what uniDork says, and a whole dry run changes no file. It has not yet renamed or moved a real file. The music half is nixtune's catalog, which runs daily on that same library's music under nixtune's name; under filebort's name it has been run on a made library only. `HANDOFF.md` has what was tried, on what, and what was not.

## Build

```
nix build
./result/bin/filebort
./result/bin/filebort music
```

The build runs the tests. `nix develop` gives a shell with GHC, cabal, PostgreSQL's programs, ffmpeg, curl and rsync.

## The two halves as a service

```nix
{
  inputs.filebort.url = "github:harryprayiv/filebort";

  # in a NixOS configuration:
  imports = [ filebort.nixosModules.default ];
}
```

Each half is enabled by itself and needs nothing of the other.

Music, on the machine that can read the library:

```nix
services.filebort.music = {
  enable = true;
  roots = [ "/srv/music" ];
  api.enable = true;
  # New music dropped in the queue is named, moved to `renamed`, and
  # copied into the library. Leave this block out and nothing is moved.
  shelving = {
    enable = true;
    queue = "/srv/music-queue";
    renamed = "/srv/music-renamed";
    library = "/srv/music";
    dryRun = true;
  };
  # Naming from sound and the check against the tags.
  verify = {
    enable = true;
    contact = "you@example.org";
    acoustidKeyFile = "/run/secrets/acoustid";
    acoustidUserKeyFile = "/run/secrets/acoustid-user";
  };
};
```

Movies and TV:

```nix
services.filebort.video = {
  enable = true;
  movies = {
    intake = "/srv/video/queue/Movies";
    buffer = "/srv/video/renamed/Movies";
    library = "/srv/video/Movies";
  };
  tv = {
    intake = "/srv/video/queue/TV";
    buffer = "/srv/video/renamed/TV";
    library = "/srv/video/TV";
  };
  tmdbTokenFile = "/run/secrets/tmdb-token";
  # dryRun is true and there is no schedule until you say otherwise:
  # dryRun = false;
  # schedule = "hourly";
};
```

With either half on, `sudo filebort VERB` runs a movie or TV verb under the video account with its settings and keys, and `sudo filebort music VERB` runs a music verb under the music account. `nix/module/music.nix` and `nix/module/video.nix` describe every option at their tops.

## Two ways to use it with a player

One machine. A nixtune player keeps its own catalog: `services.filebort.music` on the player, its `roots` the drive the music is on, no `shelving`. Nothing is renamed or moved; the files are read where they are.

A librarian elsewhere. A machine that is always on and can write the library runs both halves: it names and files what is downloaded, and its music api answers every player (`services.nixtune.catalog.url` on each). Kodi reads the movie and TV library with its local-information scraper, from the NFO files and artwork filebort writes.

## Keys

| Setting | Service | For | Needed |
|---|---|---|---|
| `video.tmdbTokenFile` | TMDB, the API Read Access Token | matching, NFO details, posters | for movies and TV |
| `video.subdlKeyFile` | subdl.com | subtitles a download did not bring | no |
| `video.fanartKeyFile` | fanart.tv | show banners | no |
| `music.verify.acoustidKeyFile` | AcoustID application key | naming music from its sound | for that |
| `music.verify.acoustidUserKeyFile` | AcoustID user key | the same; AcoustID requires it from 2027-01-01 | for that |

Each is a file holding the key and nothing else. systemd reads it as root and hands it to the service as a credential. No key is put on a command line or in the journal. `sudo filebort keys` asks TMDB, subdl and fanart.tv whether they accept theirs and prints lengths, never a key.

## Movie and TV verbs

`filebort` with no verb lists them. The pipelines are `filebort movies`, `filebort tv` and `filebort all`, each with `--list`, `--dry-run` or `--apply`, and `--from=`, `--to=`, `--only=`, `--skip=` to choose stages. The stages for movies are probe, resolve, rename, sweep, subs, move, index, versions, nfo, artwork, artscan; for TV probe, resolve, rename, sweep, move, artwork, artscan.

A dry run holds back the stages that write files (rename, sweep, subs, move, nfo, artwork). The others run: a dry run probes new files, which reads each one in full for its checksum, and records a match it finds.

`pending` lists what could not be matched and `movie-assign FILE_ID TMDB_ID` settles one by hand. `status` counts. `check-names` says whether every file already renamed would be given the same name again. `backup` dumps the database. `repath OLD NEW` moves every stored path from one prefix to another, for a library that is mounted somewhere else.

## Settings without the module

The movie and TV half reads its settings from the environment. Each is `FILEBORT_X`; where that is not set, uniDork's `UNIDORK_X` is read, so the program runs unchanged in uniDork's development shell.

- `FILEBORT_DB_HOST`, `FILEBORT_DB_PORT`, `FILEBORT_DB_USER`, `FILEBORT_DB_NAME`
- `FILEBORT_PATH_INTAKE`, `FILEBORT_PATH_BUFFER`, `FILEBORT_PATH_LIBRARY`, and the same three with `TV_` before the last word
- `FILEBORT_TOKEN_TMDB`, `FILEBORT_TOKEN_SUB`, `FILEBORT_TOKEN_FANART`: files holding the keys
- `FILEBORT_FORMAT_MOVIE`, `FILEBORT_FORMAT_TV`: the name formats
- `FILEBORT_TUNE_SUB_LANGS`: subtitle languages with commas, `en` when not set
- `FILEBORT_ART_MOVIES`, `FILEBORT_ART_TV`: the kinds of artwork
- `FILEBORT_BACKUP_DIR`, `FILEBORT_BACKUP_KEEP`, `FILEBORT_BACKUP_AUTO_HOURS`, `FILEBORT_AUTO_BACKUP`
- `FILEBORT_PATH_CONFIG`: a file listing the library's folders, one a line, when there is more than one

`UNIDORK_PATH_CONFIG` is read only when the library itself was given as `UNIDORK_PATH_LIBRARY`.

The music half takes flags. `filebort music` lists them.

## Where things are

- `app/FilebortMain.hs`: the verbs of both halves.
- `src/Filebort/`: movies and TV.
- `src/Nixtune/Catalog/`: music, under the module names it had in nixtune.
- `nix/module/`: `filebort.nix` (the one module), `music.nix`, `video.nix`.
- `.inference/filebort.allium`, `.inference/filebort-music.allium`: the specs.
- `HANDOFF.md`: decisions, plan, and every test result with its date.
