# filebort handoff

Written 2026-12-27. The spec is `.inference/filebort.allium`; its DIRECTION section holds the same decisions and plan as this file, and the two must be changed together.

## What filebort is

filebort is a renamer for downloads: movies, TV and music. It names each file, puts it in the library, keeps a database of what it knows, and fetches the metadata the players read. Movies and TV are made ready for Kodi. Music is made ready for nixtune.

It is a repository of its own, `~/git/filebort`, in Haskell, built with Nix, under the AGPL version 3 or later.

## What Harry decided (2026-12-27)

These are his decisions, in his words where quoted. They are not to be reopened without him.

1. The name is filebort. "I am calling it filebort and it is a completely seperate repo from nixtune."
2. It stays separate until it works, then nixtune pulls it in. "it obviously needs to live in a seperate place until I can fold it in (once it works properly)." "it seems like filebort needs to be a package that is pulled into nixtune eventually."
3. The goal. "I want all of the functionality from unidork as an always running service (complete with movie and TV database with metadata that I arrived at through thorough testing of unidork) combined with all of the renaming and metadata scraping and music database and organization stuff from nixtune."
4. What it is for. "a renamer for all of my downloads that does both movies and music and tv and then integrates them with my media players (Kodi and Nixtune respectively) in a nixy determinstic way."
5. nixtune works both ways. "I want nixtune to be it's own thing that people can use with their own bare files on a thumb drive and it will populate a nixtune style library of those OR they can have this filebort module running on a seperate machine like I do with the extra features that would offer."
6. Free software for anyone. "All FOSS, all agpl 3, all possible for others to use on their own setups."
7. The worry to design against. "I fear we are making it harder to use if we don't fold this in correctly."
8. Nothing changes on blade yet. `blade.nix` is for neoblade-config, and he moves it himself "once this is tested thoroughly".
9. From earlier the same day: the music renaming built in nixtune must not be broken, and blade is the machine this runs on, so that uniDork no longer has to run on winsmuth.

## The plan (proposed by the assistant, his to overrule)

### Roles

filebort is the librarian. nixtune and Kodi are the players. The librarian names files, keeps the databases and fetches metadata. A player plays what the librarian has put in order.

That gives one direction of dependency: nixtune depends on filebort, as a flake input pinned by nixtune's lock file. Someone who wants nixtune imports nixtune alone and filebort comes with it. Someone who wants only movies and TV for Kodi imports filebort alone. Nobody has to wire two repositories together by hand.

The movie pipeline and the music pipeline share tools (the JSON reader, the runner of child programs, psql, CRC-32, the walk) and conventions (the checksum in the name, a dry run before anything is written, PostgreSQL, keys handed over as systemd credentials). They share no naming logic. One repository buys one service definition and one set of conventions. It does not buy much shared code, and nobody should expect it to.

### Always running

For movies and TV, "always running" is a systemd timer that starts `filebort all`. systemd never starts a run while the last is still going. A download queue gains nothing from a program that never exits: there is no inotify over NFS, so such a program would poll, which is what the timer does, and every run then starts clean. The music catalog stays a resident program, because it paces itself over days against the machine's load.

### Databases

Two databases on one PostgreSQL server. The movie and TV database keeps uniDork's tables unchanged, so a dump of uniDork's database restores into it as it is. The music catalog's database on blade is not migrated, renamed or merged.

### Steps and gates

A step is not started until the gate before it is passed.

**Step 0. Verify on winsmuth.** Commands are below. Gate: on a copy of uniDork's real database filebort reports uniDork's counts, on the real intake it prints the DRY-RUN lines uniDork prints, and a whole dry run touches no file.

**Step 1. Movies and TV on blade.** filebort becomes a flake input of neoblade-config, its module is imported for blade, `hosts/blade.nix` goes in, uniDork's dump is restored on blade, `filebort repath` moves the stored paths to `/srv/video`, and dry runs are read. Then `dryRun = false` and a schedule, and uniDork on winsmuth is stopped in the same change. The two must never write the same folders. Gate: scheduled runs with no FAILED line for as long as Harry wants to watch.

**Step 2. The music catalog moves into filebort.** `packages/nixtune-catalog` moves from nixtune as files with no edit: modules, program, tests, `nix/module/catalog.nix`, spec. The program is still `nixtune-catalog`, the service still `services.nixtune-catalog`, the database and metrics keep their names. This also needs the naming of music from its sound (nixtune, 2026-12-25) to have run on blade to his satisfaction first. Gate: blade's catalog built from filebort passes its 307 tests and `nixtune-catalog status` gives the same counts before and after.

**Step 3. nixtune takes filebort.** nixtune's flake gets filebort as an input, nixtune's `nixosModules.catalog` becomes filebort's, and `packages/nixtune-catalog` is removed from nixtune. Two complete example configurations are written: one machine (the player keeps the catalog, its roots are the thumb drive, nothing is put away), and a librarian elsewhere (filebort keeps the catalog and the video, players ask it).

**Step 4. One front door.** One module with a video part and a music part, one program with `filebort music ...`, settings named for filebort and not uniDork, Harry's own defaults (subtitle languages en, es, th; the name formats) turned into options with neutral defaults, a README and a LICENSE file, and optionally telling Kodi to scan after a move. This step renames and adds no behaviour, which is why it is last.

### The rule until step 2

There are two copies of the seventeen music modules: nixtune's and filebort's. nixtune's is the one that runs. A fix to the music renaming is made in nixtune and copied to filebort, never the other way.

### Risks, plainly

- Step 2 moves a catalog that works. It is done as a move of files with no edits so that anything that breaks is the build wiring and not the behaviour.
- filebort has never talked to the real TMDB, subdl or fanart.tv, has never been built by Nix, and has never read a database uniDork made. Step 0 is where all three are found out.
- The settings are named `UNIDORK_*`. That is right while uniDork's dev shell is what sets them, and wrong for anyone else. Step 4.
- A nixtune by itself keeps its catalog in PostgreSQL on the player, and a database wears an SD card. That cost exists today and where filebort lives does not change it.

### Open questions for Harry

1. Thumb drive: are the files catalogued where they are, with the drive never written to, or copied into a library under nixtune's names? The plan assumes the first.
2. Kodi: are the NFOs and artwork beside each video enough, or should filebort also tell Kodi to scan?
3. Timer or resident program for movies and TV? The plan assumes a timer.

## State on 2026-12-27

Built: every verb of uniDork's binary; the pipelines `filebort movies|tv|all`; `pending`, `status`, `backup`, `clean-stage`, `repath`; the NixOS module `services.filebort`; the flake. The seventeen music modules are here as a library with their tests. No filebort verb puts music away: that stage works against the music catalog's database.

Tested in the assistant's workspace: built from nothing on GHC 9.4.7 with no warnings; 242 tests, no failures; the whole pipeline dry, real and a second time against PostgreSQL 16, real ffprobe, and stand-ins for TMDB, subdl and fanart.tv; the flake's outputs and the module evaluated against nixpkgs.

Tried on winsmuth by Harry, 2026-12-27 12:46: `nix build -L` built it with GHC 9.12.4 and all 242 tests passed. That compiler gave ten warnings the assistant's GHC 9.4.7 does not have: `head` and `tail` are flagged as partial (`-Wx-partial`), six times in the library and four in the tests. All ten are replaced, and the build no longer makes API documentation (`doHaddock = false`, as nixtune's deck and room packages have it), because Haddock warned about quoted words in comments. Not yet built again on 9.12.4, so "no warnings" there is still to be seen.

Also 12:46: the copy of uniDork's database was restored twice by accident. The second restore failed on every table with "already exists" and "duplicate key", which leaves the first restore as it was. uniDork's own database was only read. The errors list the real database's 25 tables with their columns. Compared by program with filebort's schema: the same 25 tables, and the same columns in every one. One of them shows the real TV search cache keyed with year -1, which is what filebort writes.

13:04, by Harry: the copy was made again cleanly and holds what uniDork's database holds: 19072 rows in `files` in both. `unidork status` on the real database: files 19072 (staging 7 movies and 52 episodes, buffer 337, library 17696), 5895 TMDB movies, 7102 associations, 7094 library movies, 20 pending review. filebort's own `status` on the copy has not been seen yet. His build still warned about `tail` on line 16 of `test/PrintSpec.hs`: the copy in his tree was the older one (the file as delivered at 12:48 has `drop 1` there). The check the assistant gave, `nix build -L 2> file`, read an empty log from a build Nix did not need to repeat, and is replaced by `nix log` in A.

13:58, by Harry: section C passed. This is the first time filebort read a database uniDork made. `diff` of the two `status` outputs showed only the lines allowed to differ: every count under files, movies, tv and cache is the same in both. filebort's extra lines on the copy: 980 missing, 1438 editions, 2431 versions, 20906 artwork_log rows. filebort listed no backups where uniDork listed ten, which is the 12:20 change working: it lists only dumps named for its own database, and the copy is named `filebort_test`. `filebort pending` listed 16 files with no association and 20 with rejected candidates, and uniDork's own count of pending review is 20.

14:04, by Harry: section D ran and proved nothing. uniDork and filebort each printed 0 DRY-RUN lines for movies and for TV, so neither had anything to rename or move: the files in staging have no association (they are the ones `pending` lists), and the 337 buffer rows have no folder left in the buffer. D can only say something once a download is waiting that uniDork can place.

Added at 14:10 because of that: `filebort check-names`, section D2 below. It needs no new download. For every file the database says was renamed, it works the name out again and sets it beside the name uniDork kept. It writes nothing. Tried in the assistant's workspace on names filebort had made itself: all the same; with a title changed in the database: every file of that title shown with both names.

14:27, by Harry: section D2 passed on the copy of his database. Movies: 7084 renamed files checked, 7084 the same, 0 differ. TV: 10944 renamed files checked, 10944 the same, 0 differ. For every one of the 18028 files uniDork renamed, filebort works out the folder and the name uniDork gave it, from the probe and the TMDB data uniDork stored. That proves the naming: the format, the tags made from a probe, the titles, the episode numbering. It does not prove the steps before it (probing a file with ffprobe, matching it to TMDB) or after it (moving files).

Added at 14:35: `filebort keys`, in the section on keys below. Harry remembered declaring more keys than one, and that subtitles "failed constantly".

Not tried: the real TMDB, subdl, fanart.tv (`filebort keys` asks all three); probing and matching a real download (section D, when one is waiting); a whole dry run (section E); a move across two file systems; the systemd unit and the root wrapper; the NAS; blade.

Changed at 12:20: `backup` counts, lists and prunes only dumps named for its own database (`NAME-YYYYmmdd-HHMMSS.dump`), so a folder shared with uniDork's dumps loses none of them. Found while writing the procedure below: uniDork's dev shell exports `UNIDORK_BACKUP_DIR`.

## Step 0: test it on winsmuth

Nothing here writes to a video, the library or uniDork's own database, with one exception that is named where it happens.

### A. Build

winsmuth:
```fish
cd ~/git/filebort
git add --intent-to-add .
nix build
nix log .#filebort > /tmp/filebort-build.txt
grep -c "warning:" /tmp/filebort-build.txt
grep examples /tmp/filebort-build.txt
./result/bin/filebort
```

`nix log` prints the log of the build that made `result`, whether it was built just now or earlier. The first `grep` must print 0. The second must print `242 examples, 0 failures`. Do not check with `nix build -L 2> file`: when nothing has changed Nix builds nothing and the file is empty, which proves nothing. The last command prints the verbs.

### B. A copy of uniDork's database

First enter uniDork's dev shell, and wait for its prompt.

winsmuth:
```fish
cd ~/git/uniDork
nix develop --command fish
```

Then, in that shell:
```fish
echo $UNIDORK_DB_PORT
unidork start
dropdb --if-exists filebort_test
pg_dump -Fc --no-owner -f /tmp/dork-for-filebort.dump dork
createdb filebort_test
pg_restore --no-owner -d filebort_test /tmp/dork-for-filebort.dump
psql -At -d dork -c "select count(*) from files"
psql -At -d filebort_test -c "select count(*) from files"
```

`echo` must print 5434. If it prints nothing, the dev shell's settings are not loaded; enter the shell the way you usually do and carry on from `unidork start`. `pg_dump`, `createdb` and `pg_restore` print nothing when they work. The two `psql` lines must print the same number. The block starts by dropping the copy, so it can be run again without harm; uniDork's own database, `dork`, is only read.

Everything below is run in this same shell, because it has uniDork's settings, psql, ffprobe, curl and rsync.

Every filebort command below starts with `env UNIDORK_DB_NAME=filebort_test UNIDORK_AUTO_BACKUP=0`, so that it works on the copy and takes no backup. Do not `set -x UNIDORK_DB_NAME`: the `unidork` command reads the same variable and would follow it to the copy.

### C. Does it read uniDork's data

winsmuth, in that shell:
```fish
unidork status > /tmp/unidork-status.txt
env UNIDORK_DB_NAME=filebort_test UNIDORK_AUTO_BACKUP=0 ~/git/filebort/result/bin/filebort db-init
env UNIDORK_DB_NAME=filebort_test UNIDORK_AUTO_BACKUP=0 ~/git/filebort/result/bin/filebort status > /tmp/filebort-status.txt
diff /tmp/unidork-status.txt /tmp/filebort-status.txt
env UNIDORK_DB_NAME=filebort_test UNIDORK_AUTO_BACKUP=0 ~/git/filebort/result/bin/filebort pending
```

`diff` may print only these: uniDork's `[pg-ensure]` line, filebort's four extra lines (`missing:`, `editions:`, `versions:`, `artwork_log:`), and the list of backups. Any line with a count under files, movies, tv or cache in the `diff` is a count that differs, and is what to send back.

### D. Does it name things as uniDork does

This is the one place uniDork's real database is written: `unidork movies --dry-run` probes and resolves whatever is in the intake and retires staging rows whose file is gone, as it does on any run of yours. It touches no file.

winsmuth, in that shell:
```fish
unidork movies --dry-run --to=move > /tmp/unidork-movies.txt
env UNIDORK_DB_NAME=filebort_test UNIDORK_AUTO_BACKUP=0 ~/git/filebort/result/bin/filebort movies --dry-run --to=move > /tmp/filebort-movies.txt
grep DRY-RUN /tmp/unidork-movies.txt | sort > /tmp/unidork-movies-dry.txt
grep DRY-RUN /tmp/filebort-movies.txt | sort > /tmp/filebort-movies-dry.txt
wc -l /tmp/unidork-movies-dry.txt /tmp/filebort-movies-dry.txt
diff /tmp/unidork-movies-dry.txt /tmp/filebort-movies-dry.txt
unidork tv --dry-run --to=move > /tmp/unidork-tv.txt
env UNIDORK_DB_NAME=filebort_test UNIDORK_AUTO_BACKUP=0 ~/git/filebort/result/bin/filebort tv --dry-run --to=move > /tmp/filebort-tv.txt
grep DRY-RUN /tmp/unidork-tv.txt | sort > /tmp/unidork-tv-dry.txt
grep DRY-RUN /tmp/filebort-tv.txt | sort > /tmp/filebort-tv-dry.txt
wc -l /tmp/unidork-tv-dry.txt /tmp/filebort-tv-dry.txt
diff /tmp/unidork-tv-dry.txt /tmp/filebort-tv-dry.txt
```

`diff` printing nothing means the two would do the same thing to every file. `wc -l` says how many lines were compared; if both are 0 the intake was empty and nothing was proved. Any line `diff` prints is a difference to send back: it has file names in it and no key.

### D2. Does it name the whole library as uniDork named it

winsmuth, in that shell:
```fish
env UNIDORK_DB_NAME=filebort_test UNIDORK_AUTO_BACKUP=0 ~/git/filebort/result/bin/filebort check-names > /tmp/filebort-check.txt
grep "check-names" /tmp/filebort-check.txt
cat /tmp/filebort-check.txt
```

The two lines `grep` prints are the result: how many renamed files were checked, how many get the same name today, how many differ. `cat` shows up to twenty differences for movies and twenty for TV, each with the name kept and the name worked out now. `--show=100` shows more.

A difference is not always the port's. The format may have been another when the file was renamed, or TMDB's title for it may have been fetched again since. The two names side by side show which. Differences that follow one pattern in the technical part of the name (size, codec, bit rate, channels) are the port's to fix.

### The keys

filebort uses three keys for movies and TV, the same three uniDork has in `nix/config.nix` under `secrets.entries`. nixtune's catalog uses two more for music. That is all of them.

| Name in `secrets/blade.yaml` | Service | What it is for | Needed | Setting |
|---|---|---|---|---|
| `tmdb-token` | TMDB, the long API Read Access Token | matching, NFO details, posters, logos | yes | `UNIDORK_TOKEN_TMDB` |
| `subdl-key` | subdl.com API key | subtitles a download did not bring | no | `UNIDORK_TOKEN_SUB` |
| `fanart-key` | fanart.tv API key | show banners | no | `UNIDORK_TOKEN_FANART` |
| `acoustid` | AcoustID application key | naming music from its sound | for music | nixtune's catalog |
| `acoustid-user` | AcoustID user key | the same, required by AcoustID from 2027-01-01 | for music | nixtune's catalog |

On winsmuth each of uniDork's three is a file in one of two places. The new style is sops, at `/run/secrets/unidork/` as `tmdb_token`, `opensubtitles_key` and `fanart_key`. The old style is plain files in `~/.config/uniDork/` as `tmdb-token`, `sub-token` and `fanart-token`. uniDork's dev shell uses the sops file when it can read it and the plain file when it cannot.

One thing to check about subtitles. uniDork's config calls the subtitle key `opensubtitles` and describes it as an OpenSubtitles key. uniDork's code, and filebort's, ask subdl.com, which is another site with its own keys. A key from OpenSubtitles is refused by subdl. If the file holds an OpenSubtitles key, every subtitle request has been refused, which would be subtitles failing constantly. `filebort keys` says whether subdl accepts the key that is there.

winsmuth, in uniDork's dev shell:
```fish
unidork secrets
~/git/filebort/result/bin/filebort keys
```

`unidork secrets` says where each key is read from (sops or legacy) and whether the file can be read. `filebort keys` says, for each key, where its file is, how many characters it has, and whether the service accepted it. Neither prints a key, so both outputs are safe to paste.

For blade, in step 1: the three values go into `secrets/blade.yaml` under the names in the table, each on one line, the way `acoustid` was added. `hosts/blade.nix` already declares each one as soon as the file has it, and the renamer is not set up at all until `tmdb-token` is there. On blade, `sudo filebort keys` then checks them where they will be used.

### E. A whole dry run

winsmuth, in that shell:
```fish
env UNIDORK_DB_NAME=filebort_test UNIDORK_AUTO_BACKUP=0 ~/git/filebort/result/bin/filebort all --dry-run > /tmp/filebort-all.txt
grep -c -E "RENAMED|promoted ->|  updated:" /tmp/filebort-all.txt
grep -E "FAILED|ERROR|REFUSED" /tmp/filebort-all.txt
tail -n 4 /tmp/filebort-all.txt
```

The first `grep` must print 0: no file renamed, moved or rewritten. The second lists anything that went wrong. This run asks the real TMDB and, for show banners, fanart.tv. The index stage hashes every library folder the database does not already have with a checksum, which on a copy of your database should be few; if it starts hashing the whole library, stop it with Ctrl-C and send the `[index]` lines.

### F. Clean up

winsmuth, in that shell:
```fish
dropdb filebort_test
rm /tmp/dork-for-filebort.dump
```

## Step 1: run it on blade (after step 0 passes)

In neoblade-config, in this order, all by Harry:

1. Add filebort as a flake input and import `filebort.nixosModules.default` for blade. Without the import, `services.filebort` in `hosts/blade.nix` does not exist and blade does not evaluate.
2. Put TMDB's v4 read access token in `secrets/blade.yaml` as `tmdb-token`. `subdl-key` and `fanart-key` are optional.
3. Put `blade.nix` in `hosts/`. It mounts `/volume2/video` at `/srv/video` read-write, sets the six folders, and leaves `dryRun` on with no schedule.
4. On the NAS, give blade's address Read/Write on the video share's NFS rule, and make sure the `filebort` account can write there.
5. Build and boot blade.
6. On winsmuth, take a fresh dump of uniDork's database; on blade, restore it into the `filebort` database before the first run, then `sudo filebort repath /home/bismuth/NAS/video /srv/video` to count and the same with `--apply` to move the paths.
7. `sudo systemctl start filebort.service` and read `journalctl -u filebort.service`. That is a dry run.
8. When it reads right: stop uniDork on winsmuth, set `dryRun = false` and a `schedule` in `hosts/blade.nix`, rebuild.

By hand on blade, `sudo filebort VERB` runs any verb under the service's account with its settings and keys: `sudo filebort status`, `sudo filebort pending`, `sudo filebort movie-assign FILE_ID TMDB_ID`.

## Where things are

- `flake.nix`, `default.nix`, `filebort.cabal`: the build.
- `app/FilebortMain.hs`: the verbs, the pipelines, the settings.
- `src/Filebort/`: movies and TV. `Stages` (probe, resolve, rename, sweep, move), `Library` (index, versions, nfo), `Subdl`, `Art`, `Upkeep` (pending, status, backup, repath), `Recheck` (check-names), `Keys` (keys), `Database` and `Tables` (uniDork's schema and statements), `Tmdb`, `Fetch` (curl, with keys kept off the command line), and the pure parts: `Release`, `Episode`, `Naming`, `Format`, `Resolve`, `Versions`, `Index`, `Nfo`, `Xml`, `VideoFacts`, `LocalSubs`, `Plan`.
- `src/Nixtune/Catalog/`: the seventeen music modules, a copy of nixtune's.
- `test/`: 245 tests.
- `nix/module/filebort.nix`: `services.filebort`.
- `.inference/filebort.allium`: the spec, the decisions, the plan, the test results.

## Standing rules for whoever works on this next

- Never commit, push or write in any of Harry's repositories. Deliver files to him.
- No key on a command line, in the journal or in the database. Verification commands must print no secret.
- Commands are for fish, labelled by machine, in order, with no wildcards, loops, shell variables or nested quoting, and with no program assumed to be installed.
- Code is delivered as file cards, one batch per destination folder, with the file-to-folder list in the message. Allium and markdown go as files.
- Every delivery says how to build and run it, what moved or went away, and what was and was not tested; the spec is updated in the same reply.
- No warnings in a build. No two source files with one name.
