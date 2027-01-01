# filebort handoff

Written 2026-12-27, last changed 18:00 on 2027-01-01. The spec is `.inference/filebort.allium`; its DIRECTION section holds the same decisions and plan as this file, and the two must be changed together. The music half has a spec of its own, `.inference/filebort-music.allium`, which is nixtune's catalog spec carried over.

## What filebort is

filebort is a renamer for downloads: movies, TV and music. It names each file, puts it in the library, keeps a database of what it knows, and fetches the metadata the players read. Movies and TV are made ready for Kodi. Music is made ready for nixtune.

It is a repository of its own, `~/git/filebort`, in Haskell, built with Nix, under the AGPL version 3 or later.

It is one program and one NixOS module. `filebort music VERB` is the music side, which is the whole of nixtune's catalog. Every other verb is the movie and TV side, which is uniDork's pipeline. `services.filebort.music` and `services.filebort.video` turn each side on by itself.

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
10. Music, TV and movies in one module, now. 15:05, after the music had been delivered here as a library only and the rest put off to a later step of the assistant's plan: "i need you to do what I fucking asked and put the music, tv, and movie renaming funcitonality into one fucking module called filebort. I understand that there is a gray area between where nixtune-catalog and stuff works but that's the point of builidng this out."
11. When blade switches. Same message: "I won't switch until they have parity and we have refactored nixtune to import filebort for the capabilities it has lost."
12. The keys, once. Same message: "give me a command that brings all of them over to neoblade config's sops file for nix in one shot so I don't have to worry about that step later."
13. Tested more before it goes into his config. 20:29, sending his current `flake.nix`: "perhaps once we more thoroughly test it before I put it into my config." The `flake.nix` and `blade.nix` made for neoblade-config are held by him until then.

## The plan (proposed by the assistant, his to overrule)

### Roles

filebort is the librarian. nixtune and Kodi are the players. The librarian names files, keeps the databases and fetches metadata. A player plays what the librarian has put in order.

That gives one direction of dependency: nixtune depends on filebort, as a flake input pinned by nixtune's lock file. Someone who wants nixtune imports nixtune alone and filebort comes with it. Someone who wants only movies and TV for Kodi imports filebort alone. Nobody has to wire two repositories together by hand.

The movie pipeline and the music pipeline share tools (the JSON reader, the runner of child programs, psql, CRC-32, the walk) and conventions (the checksum in the name, a dry run before anything is written, PostgreSQL, keys handed over as systemd credentials). They share no naming logic. One repository buys one service definition and one set of conventions. It does not buy much shared code, and nobody should expect it to.

### Always running

For movies and TV, "always running" is a systemd timer that starts `filebort all`. systemd never starts a run while the last is still going. A download queue gains nothing from a program that never exits: there is no inotify over NFS, so such a program would poll, which is what the timer does, and every run then starts clean. The music catalog stays a resident program, because it paces itself over days against the machine's load.

### Databases

Two databases on one PostgreSQL server. The movie and TV database, `filebort`, keeps uniDork's tables unchanged, so a dump of uniDork's database restores into it as it is. The music database, `filebort-music`, has the catalog's tables unchanged. On blade the catalog's existing database is not migrated or merged: at the switch it and its role are renamed once, from `nixtune-catalog` to `filebort-music`, and nothing inside changes.

### Steps and gates

A step is not started until the gate before it is passed.

**Step 0. Verify on winsmuth.** Commands are below. Gate: on a copy of uniDork's real database filebort reports uniDork's counts (met 13:58), every renamed file gets the name uniDork gave it (met 14:27, 18028 of 18028), and a whole dry run touches no file (not yet run).

**Step 1. Movies and TV on blade.** filebort becomes a flake input of neoblade-config, its module is imported for blade, `hosts/blade.nix` goes in, uniDork's dump is restored on blade, `filebort repath` moves the stored paths to `/srv/video`, and dry runs are read. Then `dryRun = false` and a schedule, and uniDork on winsmuth is stopped in the same change. The two must never write the same folders. Gate: scheduled runs with no FAILED line for as long as Harry wants to watch.

**Step 2. Music is in filebort.** Done as code on 2026-12-27 at 15:05, on his word (decision 10). The catalog's 28 modules, its 17 verbs and its 307 tests are here, and `nix/module/filebort.nix` is one module with a music half and a video half. nixtune is not changed, and blade still runs nixtune's own `nixtune-catalog`. Gate to the next step: parity, below.

**Parity.** What it is taken to mean, his to change: filebort builds on his machines with no warnings and all tests pass; on blade the reporting verbs of `filebort music` print what `nixtune-catalog`'s print from the same live database; and on a copy of the queue, with dry runs, `filebort music run` names and places new music as `nixtune-catalog` does. The section "Parity" below has the commands.

**Step 3. nixtune imports filebort.** nixtune's flake gets filebort as an input, nixtune's `nixosModules.catalog` becomes filebort's music half, and `packages/nixtune-catalog` and `nix/module/catalog.nix` are removed from nixtune. Two complete example configurations are written: one machine (the player keeps the catalog, its roots are the thumb drive, nothing is put away), and a librarian elsewhere (filebort keeps the catalog and the video, players ask it). This is the refactor of decision 11. Not started.

**The switch on blade.** After parity and step 3 (decision 11). The section "Switching blade's music to filebort" below has it.

**Step 4. The rest of the front door.** Video settings named for filebort and not uniDork, Harry's own defaults (subtitle languages en, es, th; the name formats) turned into options with neutral defaults, a README and a LICENSE file, and optionally telling Kodi to scan after a move. This step renames and adds no behaviour, which is why it is last.

### Which copy of the music code runs

There are two copies of the catalog: nixtune's `packages/nixtune-catalog` and filebort's `src/Nixtune/Catalog`. nixtune's is the one that runs on blade until the switch. Until step 3 removes nixtune's copy, a fix to the music side has to be made in both.

### Risks, plainly

- Step 2 copied a catalog that works. The modules were copied with no change to what they do: the only edits are the program's name in messages, the default database name and the default scratch directory. Anything that differs between the two is therefore build wiring or one of those three, and the parity checks are there to find it.
- The files that came at 15:05 were compiled here with GHC 9.4.7 only. Harry's Nix build on winsmuth at 19:27 settled it: no warnings.
- The program is now linked with the threaded runtime and uses every core, because the music side needs it. The video unit sets `GHCRTS=-M256m -N1` to hold that side to one core and 256 MB as before. The video commands in step 0 below run without that setting, so there the heap has no limit.
- filebort has never talked to the real TMDB, subdl or fanart.tv. `filebort keys` and section E of step 0 are where that is found out. It has been built by Nix on winsmuth (12:46) and has read a copy of uniDork's real database (13:58, 14:27).
- The settings are named `UNIDORK_*`. That is right while uniDork's dev shell is what sets them, and wrong for anyone else. Step 4.
- A nixtune by itself keeps its catalog in PostgreSQL on the player, and a database wears an SD card. That cost exists today and where filebort lives does not change it.

### Open questions for Harry

1. Thumb drive: are the files catalogued where they are, with the drive never written to, or copied into a library under nixtune's names? The plan assumes the first.
2. Kodi: are the NFOs and artwork beside each video enough, or should filebort also tell Kodi to scan?
3. Timer or resident program for movies and TV? The plan assumes a timer.

## State on 2026-12-27

Built: every verb of uniDork's binary; the pipelines `filebort movies|tv|all`; `pending`, `status`, `backup`, `clean-stage`, `repath`, `check-names`, `keys`; every verb of nixtune's catalog as `filebort music VERB` (run plan status api sound check album suspects copies keys albums shelved names tidy untidy relist want); the NixOS module with `services.filebort.music` and `services.filebort.video`; the flake.

Tested in the assistant's workspace: built from nothing on GHC 9.4.7 with no warnings; 242 tests, no failures; the whole pipeline dry, real and a second time against PostgreSQL 16, real ffprobe, and stand-ins for TMDB, subdl and fanart.tv; the flake's outputs and the module evaluated against nixpkgs.

Tried on winsmuth by Harry, 2026-12-27 12:46: `nix build -L` built it with GHC 9.12.4 and all 242 tests passed. That compiler gave ten warnings the assistant's GHC 9.4.7 does not have: `head` and `tail` are flagged as partial (`-Wx-partial`), six times in the library and four in the tests. All ten are replaced, and the build no longer makes API documentation (`doHaddock = false`, as nixtune's deck and room packages have it), because Haddock warned about quoted words in comments. Not yet built again on 9.12.4, so "no warnings" there is still to be seen.

Also 12:46: the copy of uniDork's database was restored twice by accident. The second restore failed on every table with "already exists" and "duplicate key", which leaves the first restore as it was. uniDork's own database was only read. The errors list the real database's 25 tables with their columns. Compared by program with filebort's schema: the same 25 tables, and the same columns in every one. One of them shows the real TV search cache keyed with year -1, which is what filebort writes.

13:04, by Harry: the copy was made again cleanly and holds what uniDork's database holds: 19072 rows in `files` in both. `unidork status` on the real database: files 19072 (staging 7 movies and 52 episodes, buffer 337, library 17696), 5895 TMDB movies, 7102 associations, 7094 library movies, 20 pending review. filebort's own `status` on the copy has not been seen yet. His build still warned about `tail` on line 16 of `test/PrintSpec.hs`: the copy in his tree was the older one (the file as delivered at 12:48 has `drop 1` there). The check the assistant gave, `nix build -L 2> file`, read an empty log from a build Nix did not need to repeat, and is replaced by `nix log` in A.

13:58, by Harry: section C passed. This is the first time filebort read a database uniDork made. `diff` of the two `status` outputs showed only the lines allowed to differ: every count under files, movies, tv and cache is the same in both. filebort's extra lines on the copy: 980 missing, 1438 editions, 2431 versions, 20906 artwork_log rows. filebort listed no backups where uniDork listed ten, which is the 12:20 change working: it lists only dumps named for its own database, and the copy is named `filebort_test`. `filebort pending` listed 16 files with no association and 20 with rejected candidates, and uniDork's own count of pending review is 20.

14:04, by Harry: section D ran and proved nothing. uniDork and filebort each printed 0 DRY-RUN lines for movies and for TV, so neither had anything to rename or move: the files in staging have no association (they are the ones `pending` lists), and the 337 buffer rows have no folder left in the buffer. D can only say something once a download is waiting that uniDork can place.

Added at 14:10 because of that: `filebort check-names`, section D2 below. It needs no new download. For every file the database says was renamed, it works the name out again and sets it beside the name uniDork kept. It writes nothing. Tried in the assistant's workspace on names filebort had made itself: all the same; with a title changed in the database: every file of that title shown with both names.

14:27, by Harry: section D2 passed on the copy of his database. Movies: 7084 renamed files checked, 7084 the same, 0 differ. TV: 10944 renamed files checked, 10944 the same, 0 differ. For every one of the 18028 files uniDork renamed, filebort works out the folder and the name uniDork gave it, from the probe and the TMDB data uniDork stored. That proves the naming: the format, the tags made from a probe, the titles, the episode numbering. It does not prove the steps before it (probing a file with ffprobe, matching it to TMDB) or after it (moving files).

Added at 14:35: `filebort keys`, in the section on keys below. Harry remembered declaring more keys than one, and that subtitles "failed constantly".

15:05 to 15:30, in the assistant's workspace, after decision 10. The eleven catalog modules that were not here (Catalog, Settings, Schema, Machine, Pace, Verify, Analyse, Levels, Sound, Report, Api) and nine test files were copied from nixtune. Built from nothing on GHC 9.4.7: no warnings; 390 tests, 0 failures (83 of the movie and TV side, 307 of the music side, which is every test the catalog has). `filebort music run` against PostgreSQL 16 with a queue of one FLAC: the file named from its tags, written under the renamed folder, copied into the library, walked and probed; `music status` and `music shelved` reported it. The movie and TV run repeated under `GHCRTS=-M256m -N1`: dry run touched nothing, status and check-names as before. The module evaluated against nixpkgs with both halves on, each alone, and neither: units `filebort-music`, `filebort-music-api`, `filebort-video`; databases and accounts `filebort` and `filebort-music`; one `filebort` on the PATH, whose dispatch was run with stand-in programs. `keys-to-blade.sh` run with sops 3.11.0 on a made sops file with made keys.

Moved at 15:05, for anyone who had the 14:35 files: the options that were `services.filebort.*` (movies, tv, tmdbTokenFile, dryRun, schedule and the rest) are now `services.filebort.video.*`; `services.filebort.package` stays. The unit `filebort.service` is now `filebort-video.service`. `nix/module/filebort.nix` is now the top module and the old content of that file is `nix/module/video.nix`. Nothing was removed.

Tried on winsmuth by Harry, 19:27, with the 15:30 files in place. `nix build`, then `nix log .#filebort`: `grep -c "warning:"` printed 0 and the tests line read `390 examples, 0 failures`. This is the first build of the whole program, music included, by his Nix toolchain (GHC 9.12.4 when its log was last seen, at 12:46). `./result/bin/filebort music` listed the 17 verbs with the default database `postgresql:///filebort-music?host=/run/postgresql`.

Tried on winsmuth by Harry, 19:27: `keys-to-blade.sh` against the real `~/neoblade-config/secrets/blade.yaml`. sops decrypted and wrote with his key. Added `tmdb-token` (239 characters), `subdl-key` (49) and `fanart-key` (32), all three from the old-style files in `~/.config/uniDork/`, which means winsmuth has no readable `/run/secrets/unidork/`. Kept `acoustid`. `acoustid-user` is MISSING: there is no `~/acoustid-user.key`, and `~/.config/MusicBrainz/Picard.ini` exists and has no `acoustid_apikey` value in it. Four of the five names are in the sops file. No key was printed.

Tried on winsmuth by Harry, 19:48: the music test of section F, with the Nix-built program. `took in 1 from the queue`: 1. `files probed 1`, `new music shelved 1`. The two FLAC files, the two `.checksums` and `.sync_log` are where section F says, with the library copy named `... ~aaaaaaaa_~7660be58.flac` (the workspace's ffmpeg gave `14aa9da8`; section F says the checksum may differ). The music side runs from the one program on his machine against a database.

Said by Harry, 19:48: all five key names are in `secrets/blade.yaml` now, `acoustid-user` included.

Checked 19:50: the `hosts/blade.nix` that blade runs today (sent by Harry) against the one delivered for filebort. The delivered file is his file with two additions and no other difference: the `haveKey`, `haveTmdb`, `haveSubdl`, `haveFanart`, `video` and `queue` bindings in the `let`, and after the `acoustid-user` secret the block for `services.filebort.video`, the `/srv/video` mount and automount, and the three secrets. No line of his is changed or removed.

Not yet seen from Harry: `filebort keys` and `unidork secrets`; section E.

Made 20:45: the `flake.nix` for neoblade-config, from the one Harry sent at 20:29. It is his file with two additions and no other difference: the `filebort` input after `nixtune` (`git+file:///home/bismuth/git/filebort`, following nixpkgs) and `inputs.filebort.nixosModules.default` after nixtune's catalog module in `mkSystem`. Evaluated here with nixtune's catalog module beside filebort's, as blade would have them: with only `services.nixtune-catalog` on, as today, there is no filebort unit and no filebort database; with `services.filebort.video` on as `blade.nix` sets it, the units are `nixtune-catalog` and `filebort-video`, the video unit is wanted by nothing (it starts only by hand), no assertion fails. Held by Harry with `blade.nix` (decision 13). The two go in together or not at all: with `tmdb-token` in the sops file, `blade.nix` alone would not evaluate.

Found 20:40 while preparing a scratch run, and it matters for any test in uniDork's dev shell: that shell exports `UNIDORK_PATH_CONFIG`, a file naming the real movie library, and the `index` stage takes its folders from that file and not from `UNIDORK_PATH_LIBRARY`. A run pointed at scratch folders and a fresh database would still list the real library, hash all of it, and with `--apply` write NFOs and artwork into it. Shown here with a decoy library: with the variable set the index listed the decoy's folder; with `env -u UNIDORK_PATH_CONFIG` it listed none and the decoy was byte for byte unchanged after an apply. Section E2 removes the variable and checks the index line before applying. On blade the module does not set that variable, so the index takes the library option.

Tried here 20:40: section E2's run on a tree of links (a made movie folder and a made episode folder, a fresh database, the stand-in services). The dry run listed the two names it would give. The apply renamed and moved both links, wrote the NFOs, a subtitle and the artwork under the scratch libraries, and the original files and their folder listing were unchanged.

Tried on winsmuth by Harry, section E, reported 23:04: the whole dry run did not come back. Its output stops at `[probe] to probe: 4 (16 GB), cached: 8` and `start: Gods and Monsters.1998.WEB-DL.720p.mkv`. The program writes each line as it happens, so that is where it was: the first of four files it had not seen, between starting on it and finishing it. In that span it reads the whole file for its checksum, runs ffprobe (which is ended after five minutes), and writes one row. The output cannot say which of those it was in, or whether the read was slow or had stopped, because nothing was printed while a file was read. That was a defect of the build, not of his run. uniDork does the same read (`rhash --crc32` over the whole file), so the amount of reading is not new. Cause NOT KNOWN.

Changed 23:30 for that reason: while a file is read for its checksum the program says every 30 seconds how much has been read and how fast (`   read: 1.2 GB of 4.1 GB, 23.4 MB/s`), and when the read is over it says `   checksum: 3F2A9C01, 4.1 GB read in 97 s`. A read that has stopped says `0.0 MB/s`. So the last line says where a run is: `start:` or `read:` is the read; `checksum:` is ffprobe or the database. The same lines are printed by the index stage. Nothing was removed; a newly probed file now has one or more extra lines between `start:` and `done:`. Files changed: `src/Nixtune/Catalog/Crc.hs` (one function added, `crcOfFileWith`; filebort's copy now differs from nixtune's by that function), `src/Filebort/Plan.hs`, `src/Filebort/Stages.hs`, `src/Filebort/Library.hs`, `test/PlanSpec.hs`. Tried here on GHC 9.4.7: built from nothing with no warnings, 393 tests; a read fed 100 MB and then nothing printed `3.2 MB/s` at 30 seconds and `0.0 MB/s` at 60; the scratch run of E2 again, originals unchanged. 

Tried on winsmuth by Harry, 23:41, with the 23:30 files built by his Nix: `filebort movie-probe` on the copy database, by itself and printing to the terminal. It finished. The four files it had not seen, 16 GB, were read in 160, 173, 196 and 210 seconds (739 in all) at 21 to 25 MB/s, each with its `read:` lines, a `checksum:` line and `done:`, then `[probe] done`. So the probe works on his NAS and nothing in it hangs: at that speed the first file alone takes 160 seconds, and the dump of 23:04 ends inside those 160 seconds. The stage that looked stuck was reading. What made it look stuck was the test as written: all output went to a file, so the terminal showed nothing, and the program said nothing while it read. Section E now shows the output on the terminal as well. The warning count of this build has not been seen.

Seen in that output: two of the four files in the MOVIES queue are episodes, `Harry.Potter.and.the.Philosophers.Stone.S01E01...` and `...S01E02...`. The movie side will try to match them as a film. What it does with them is in the next dry run's `resolve` and `rename` lines and has to be read before any apply.

Tried on winsmuth by Harry, 23:53: section E, the whole dry run on the copy of his database, with the output on the terminal. It ran to its end. No file was renamed, moved or rewritten (the count is 0). It asked the real TMDB for the first time and was answered: both copies of Gods and Monsters were matched to tmdb:3033 and would be renamed to `Gods and Monsters (1998) [3.6 GB.720p.x264.8b.105min] ~B834D0F7` and `Gods and Monsters (1998) [3.7 GB.1080p.x265.10b.105min] ~70ECB531`. The two Harry Potter episodes in the movies queue were left alone (`no title/year parsed from the name`). The index found the library's 7096 folders, all but 2 known by their folder's checksum, and had nothing to do. The 52 files in the TV queue have no SxxEyy in their names and were left alone.

A FAULT FOUND IN THAT RUN, in filebort, and mended 00:30. Thirty of the forty movies it tried to match said `error: TMDB's answer has no results`, Princess Mononoke and MASH among them. TMDB was not asked about those: uniDork had kept their searches, and filebort misread what uniDork keeps. uniDork keeps a search inside an envelope, `{"key": the title, "response": {"results": [...]}}` (kernel.cache.Cached), and filebort looked for `results` at the top, found none, and called it an error. It also kept its own searches bare, which uniDork cannot read. Nothing was harmed: a dry run writes no match. But every title uniDork had already searched for could not be matched by filebort, on any database restored from uniDork, which is the database blade is to have. The same lines were in the output of section D at 14:04; that check looked only at the `DRY-RUN` lines and so did not see them. The check after section E looked for `FAILED|ERROR|REFUSED` in capitals and so did not see them either.

Mended: filebort now reads a kept search in uniDork's envelope or bare, gives a failure uniDork recorded as that failure without asking again (as uniDork does), asks again for a row it cannot read, and keeps what it asks in uniDork's envelope with TMDB's body untouched inside. This is for both search caches (movies and TV). The season cache and the kept details were already as uniDork has them. Files: `src/Filebort/Tmdb.hs`, `src/Filebort/Database.hs`, `test/PlanSpec.hs`. Tried here on GHC 9.4.7: built from nothing with no warnings in the program or the tests, 396 tests; against a database with three rows written as uniDork writes them: the answer was used and TMDB not asked, the recorded failure was given, the empty row was asked for again and kept in the envelope; the scratch run of E2 and the first fixture again, nothing changed. NOT TRIED: his build, and his database.

Not known from that run, to be compared with uniDork (section E3): whether filebort now says of each of those files what uniDork says; and the 17 `movie.nfo` files in the library that the nfo stage `would update` (copies of Django Unchained, Project Hail Mary, The Spy Who Loved Me, The Master, Iron Man 3, Dune Part Two, Pacific Rim), which is either stamps gone stale since new copies came in, in which case uniDork would update the same 17, or a difference between the two programs.

Tried on winsmuth by Harry, 2026-12-28 00:50, with the 00:30 files built by his Nix: section E3.

Resolve: the same. `has no results` is in filebort's output 0 times. uniDork said something of 36 files and filebort of 38, and the 36 lines are the same in both, word for word. The two that are filebort's alone are the Harry Potter episodes, which uniDork has not probed. The two copies of Gods and Monsters are in neither list: the dry run of 23:53 matched them in the copy. That is by design in both programs: `resolve` is not one of the stages a pipeline dry run holds back, so a dry run records a match it finds (uniDork's stage table has `resolve|no`). The delivery of 00:45 said uniDork's resolve dry run "writes no match"; that was wrong as a statement of what it can do. In this run it found none to write: all 36 stayed unmatched.

NFO stamps: NOT the same, cause NOT KNOWN. uniDork would update 0 `movie.nfo` files and filebort 17, the same 17 as at 23:53: every copy of seven movies. Read against uniDork's source since: the two programs ask the database the same questions, cluster the copies the same way, score and label them the same way and skip the same failed inserts. One thing stands out and is only a lead: if those seven have the TMDB ids they have on TMDB (Project Hail Mary 687163, Django Unchained 68718, Iron Man 3 68721, The Master 68722, Pacific Rim 68726, The Spy Who Loved Me 691, Dune Part Two 693134), they are next to each other when the ids are sorted as text, which is the order both programs work through the movies in. uniDork works in database sessions of 32 movies and, when a session fails twice, passes over the rest of it (`[versions] session failed twice, skipping chunk`). filebort has no sessions. A session failing at Project Hail Mary would leave exactly these seven without version rows in uniDork's database, so uniDork would want no stamp on them and filebort would. Section E4 has the commands that say whether that is it.

Tried on winsmuth by Harry, 2026-12-28 05:55: section E4. The lead was right, and the NFO difference is settled. uniDork's own output from E3 has `[versions] session failed: Error response from postgres; retrying once after settle`, then `session failed twice, skipping chunk`, then `WARNING: 1 session(s) failed after retry`. uniDork's database has no version rows at all for the seven movies; filebort's copy has 17, one for every copy. The NFO of The Master has no stamp lines in it now. So: one of uniDork's 34 sessions fails at Project Hail Mary (tmdb 687163), uniDork passes over the rest of that session, and the seven movies from there to the session's end have never been given their version stamps. filebort has no sessions, works all seven out, and would write the 17 stamps uniDork was meant to write. This is filebort doing more than uniDork does, not differently: what it would write for those seven is in the same form as the 2448 stamps the library already carries. Which statement PostgreSQL refuses for uniDork at that movie is NOT KNOWN and was not looked for; filebort's run over the same movie ended without a refusal.

What the first real run on this library would do, read from the dry run of 23:53 and this: rename the two copies of Gods and Monsters; fetch subtitles for Mutiny (2026); write version stamps into those 17 `movie.nfo` files; nothing else. Mutiny is not moved, because the library already has its folder.

One thing in those rows that is about the library and not the program: the 2.1 GB copy filed as Dune Part Two runs 126 minutes, 40 short of the other two.

Said by Harry, 2026-12-28 13:33: "Keep going. I'm not sure why you stopped but please don't stop pushing until this project is release ready. We have lots of work to do to disentangle this from nixtune and incorporating it into neoblade once properly tested against real music, TV, and movies. I'm happy that we exceeded unidork's capabilities but that is only 1/3 of the picture. We still need this FileBort database that allows Kodi and Nixtune to have files that are organized, renamed, and scraped for the extra metadata that we have come to use to make better decisions with how we present the media as well as organize it."

Done 2026-12-28 14:30 on that word, none of it needing a test of his first:

- Read against nixtune as it is published (branch `mixer`, commit bd67097 of 2026-12-25). filebort's 28 music modules were compared with it file by file. `Hear.hs` and one line of `Catalog.hs` had been changed here for no remaining reason and are put back to nixtune's text. What differs now is `Settings.hs` (the program's name, the default database and scratch directory), two messages in `Catalog.hs`, and `Crc.hs` (one function added). nixtune's player module never names the catalog's package or options; it reaches a catalog only over HTTP at `services.nixtune.catalog.url`. So the two come apart at one place, nixtune's flake.
- nixtune's side of step 3, as four files for the nixtune repository, HELD by Harry until parity: `flake.nix` (filebort as an input; `nixosModules.catalog` is `filebort.nixosModules.default`; `packages.nixtune-catalog` and its check gone; the catalog rehearsal on `services.filebort.music`), `README.md` (the catalog's passages), `nix/module/default.nix` (one option's description), `.inference/nixtune-catalog.allium` (a pointer to `filebort-music.allium`). To be removed there by him at the same time: `packages/nixtune-catalog` and `nix/module/catalog.nix`. The input's URL is `github:harryprayiv/filebort`, so filebort has to be there first.
- Step 4, the renaming: each movie and TV setting is `FILEBORT_X`, and uniDork's `UNIDORK_X` is read where that is not set, so every command in this file still works as written. The module sets the new names. The default subtitle language is `en` alone, in the program and in the module; `blade.nix` now names `en`, `es`, `th`, so blade is as before. CHANGED BEHAVIOUR to know: in a shell that sets no subtitle languages the program used to fetch en, es and th and now fetches en. `UNIDORK_PATH_CONFIG` is read only when the library was given as `UNIDORK_PATH_LIBRARY`: a run given `FILEBORT_PATH_LIBRARY` is no longer led to uniDork's roots file.
- `README.md` and `LICENSE` (AGPL 3) are in the repository.

Tried here on GHC 9.4.7: built from nothing, no warnings in the program or the tests, 396 tests; the scratch run with uniDork's names, originals unchanged; the index given its library by the new name with uniDork's roots file still exported: it scanned the new library and not the decoy; the module evaluated with the new names and with nixtune's catalog rehearsal settings. NOT TRIED: his build; nixtune's `nix flake check` with the held files.

Said by Harry, 2026-12-28 13:57, of the 14:30 files built by his Nix: "This new code tests fine." The warning count and the test line of that build were not pasted.

Tried on winsmuth by Harry, 2026-12-28 14:45: section E2, the real run on links, dry and then applied. PASSED, and it is the first time filebort has renamed, moved and fetched for real, against the real TMDB and subdl. The dry run read 13 movies (35 GB) and 52 episodes (5.8 GB) at 21 to 37 MB/s and its index line was `[index] 0 folder(s) on disk`. The apply renamed and moved both copies of Gods and Monsters (4 lines of RENAMED and promoted), fetched English and Spanish subtitles for each from subdl (Thai not found), wrote `movie.nfo` and a poster for each, indexed both, grouped them as two versions of one movie and stamped both NFOs. No line said failed, error, refused or abort. The real intake's file list was the same before and after: `diff` printed nothing. Left unmatched, as uniDork leaves them: The Accountant 2 (TMDB's title is "The Accountant²", 20 of the 40 needed), I sette samurai (30 of 40), three Memories episodes and two Harry Potter episodes sitting in the movies queue, a file with a Russian name, two tiny files named `KINGDOM  RG.mkv`, and the 52 TV files, which have no SxxEyy in their names. Each of these is for `movie-assign` or a rename by hand. Harry stopped before step 2 because the instruction "`diff` must print nothing" read as though the whole block should print nothing; the block's other lines are meant to print.

Written 2026-12-28 15:00 from Harry's current `modules/system/catalog.nix`: the three neoblade-config files for the music switch, HELD until parity and step 4: `modules/system/catalog.nix` (every `services.nixtune-catalog` is `services.filebort.music`, the unit `filebort-music`, the status file under `/run/filebort-music`; nothing else changed), `hosts/blade.nix` (the catalog's settings under `services.filebort.music`, the keys restarting `filebort-music.service`), and `flake.nix` (nixtune's catalog module no longer imported, since it is filebort's own; nixtune's filebort input made to follow this flake's). Parsed only. Other files in neoblade-config that name `nixtune-catalog` (the bar's music note, dashboards) have not been seen.

Tried on blade by Harry, 2026-12-28 15:15 to 16:36: step 1 of the plan (list item 2 below), movies and TV on blade. DONE as far as the first dry run. The neoblade `flake.nix` and `hosts/blade.nix` went in and blade was built and booted with `services.filebort.video`. uniDork's dump restored into the `filebort` database. `filebort repath /home/bismuth/NAS/video /srv/video` counted and then moved 79643 paths in seven columns. `sudo filebort status` on blade gives uniDork's counts: 19072 files, 7 and 52 staged, 337 in the buffer, 17696 in the library, 5895 TMDB movies, 7102 associations, 7094 library movies, 20 pending, 1438 editions, 2431 versions, 209 shows. `sudo filebort keys`: TMDB (239 characters), subdl (49) and fanart.tv (32) each accepted by its service, read from systemd credentials. `sudo filebort backup --init` made the backup root at `/srv/video/HT_Profile/~Backup-blade`, so the account can write the NAS. `filebort-video.service` started by hand ran the whole dry run and finished ("Deactivated successfully"): 20 minutes 13 seconds, 6 minutes 14 seconds of processor, memory peak 512M as systemd counts it, which includes file cache; the program's heap is held to 256 MB. Only the last 80 lines of its journal were pasted (TV artwork: 206 show folders, would fetch 0, skipped 342, 70 with no banner or poster on offer). The rename, move and NFO lines of that run have not been seen. uniDork on winsmuth has NOT been stopped and blade is still on `dryRun`.

Read 2026-12-28 16:43, the lines of blade's first dry run: three lines of the failure kind, all as on winsmuth: `details fetch failed` for two old unmatched files (4495, 4535), and Mutiny's move refused because the library has that folder. It would rename the two copies of Gods and Monsters, fetch en, es and th subtitles for Mutiny, update the 17 `movie.nfo` files, and fetch 2 logos. Movie artwork: would fetch 2, skipped 20564, 665 with nothing on offer. This is what was expected.

Music parity, first try, 16:43: FAILED TO RUN, the assistant's fault. The commands linked the program at `/tmp/filebort-real` as Harry and ran it as `nixtune-catalog`; the kernel does not let one account follow another's link in `/tmp` (`env: '/tmp/filebort-real': Permission denied`). filebort's three outputs were empty, so the `diff` lines printed nixtune-catalog's whole output and compared nothing. No harm: nothing was run against the database by filebort. nixtune-catalog's own status at that moment: 87905 files probed, 106570 tracks, 77183 verified, 1386 suspect. The commands now give the program's path itself, with `(readlink /tmp/filebort-real)`.

Music parity, second try, 16:46 on 2026-12-28, by Harry on blade: PASSED for the three verbs run. Against the live `nixtune-catalog` database, as the catalog's account, `filebort music status`, `suspects` and `shelved` printed what `nixtune-catalog status`, `suspects` and `shelved` printed: all three `diff` lines printed nothing, and the line counts are 21 and 21, 1109 and 1109, 1 and 1. Not yet compared: `copies`, `names`, `plan`, and the naming of a queue with dry runs on. Commands for `copies` and `names` went to Harry at 16:50. `plan` prints measurements of the machine at that moment and is left out.

Step 3 sent 16:50: the four nixtune files (current, made against nixtune `mixer` at bd67097, which is still the head of that branch on GitHub at 16:48) with the commands in the section "Step 3 on winsmuth" below.

17:23 on 2026-12-28, by Harry. Parity on blade: `copies Blackened` and `names` are the same in both programs too (`diff` empty; 2 and 2 lines, 408 and 408). With status, suspects and shelved that is every reading verb compared, all identical. Not compared: the naming of a queue with dry runs on. Step 3 on winsmuth: PASSED. With the four files in and the two removals made, `nix flake check --override-input filebort git+file:///home/bismuth/git/filebort` in nixtune ended `all checks passed!` with 0 lines holding "error"; it built the player rehearsal, the catalog rehearsal on `services.filebort.music` and the multiroom VM test. aarch64-linux was not checked (the check's own notice). Still to do for step 3: filebort published, `nix flake lock` in nixtune, nixtune published.

17:44 on 2026-12-28, by Harry. On blade the catalog's account is uid 983, gid 974. `/srv/music`, `/srv/music-queue` and `/srv/music-renamed` are NFS 4.1 mounts with `sec=sys`, each mode 777, and the account can write the queue. Five neoblade files name `nixtune-catalog`: `modules/system/catalog.nix` and `hosts/blade.nix` (both in the switch set), `hosts/blade-dashboards.nix` (the assistant's copy of 2026-12-24 names it only in series names, which do not change, and in panel texts), and `modules/home/polybar/catalog.nix` and `modules/roles.nix`, which the assistant has NOT SEEN.

His decisions, 17:44: the queue naming is compared right after the switch, before shelving's dry run is turned off. The video run is every three hours and at 04:00, and is also to be started each time transmission finishes a download.

Sent 17:55: the switch set for neoblade-config (`flake.nix`, `hosts/blade.nix`, `modules/system/catalog.nix`) and `rename-music.sql`. `blade.nix` in this set also takes the video half live: `dryRun = false` and `schedule = "*-*-* 00,03,04,06,09,12,15,18,21:00:00"`. It pins the music account to uid 983 and gid 974, the numbers `nixtune-catalog` had, so that what the old account made on the NAS is still the new account's. Tried here: the settings evaluated on filebort's module (uid 983, gid 974, the timer's calendar, `all --apply`, no failed assertion); the calendar read by `systemd-analyze`; `rename-music.sql` run on PostgreSQL 16, where it renamed both and, run a second time, stopped at the first statement and changed nothing. NOT TRIED: the three neoblade files evaluated as a whole, the boot, the units on blade. NOT BUILT: the start from transmission. Transmission is blade's `roles.seedbox`, whose module the assistant has not seen.

17:54 on 2026-12-28, by Harry: the switch's first command printed lines, and he stopped there as told. Nothing was moved or built. Three more neoblade files read the catalog by its old name and have to change with the switch: `modules/home/polybar/catalog.nix` (line 38, the status file `/run/nixtune-catalog/catalog.prom`; line 63, `is-active nixtune-catalog.service`; two comments), `hosts/blade-dashboards.nix` (line 1143, a panel on `node_systemd_unit_state{name="nixtune-catalog.service"}`; one comment) and `modules/roles.nix` (two lines of a description, no effect). None of them stops the build. Left as they are, the bar's music note would say the catalog is not running and that one panel would read 0. The assistant asked for the three files as they are now, to send back whole.

17:59 on 2026-12-28: Harry sent his current `blade-dashboards.nix`, `roles.nix`, `polybar/catalog.nix`, `seedbox.nix`, `targets.nix`, `fleet-hosts.nix`, `base.nix`, `renamer.nix` and `player.nix`. Sent back 18:10, made from those: the dashboards file (the panel on the unit, and the texts, by the new names), `roles.nix` (the catalog role's description), the polybar note (status file and unit by the new names) and `seedbox.nix` with the start from transmission. The set is now seven neoblade files and `rename-music.sql`.

The start from transmission, as built: `roles.seedbox.onDownloadDone.startUnits` (empty by default, and then nothing changes) and `.delaySeconds` (120). Transmission's service is sandboxed and cannot start a unit, so its done script writes `/run/seedbox-done/stamp`, a path unit outside the sandbox watches that file, and a service waits the delay and runs `systemctl start --no-block` on the units. The delay is longer than transmission's one minute idle-seeding limit, so the torrent has stopped before its files are renamed. `hosts/blade.nix` names `filebort-video.service`. A download that finishes while a run is going is taken by the next scheduled run. Tried here: `seedbox.nix` evaluated against nixpkgs with the option set and unset (settings, path unit, service, tmpfiles rules, no failed assertion; unset, none of it exists); the script's write seen by inotify as a close-after-write on an existing file; the dashboards file evaluated. NOT TRIED: any of it on blade. Not changed: a comment in `targets.nix` still says nixtune-catalog.

Seen in `seedbox.nix`: transmission downloads straight into `renameQue/Movies` and runs as bismuth (uid 1000). Whether the `filebort` account can rename what uid 1000 made on the video share has only been tried by `backup --init`. The first real run's journal is where a refusal would show (`grep -i "permission denied"`).

18:06 on 2026-12-28, by Harry: `./build boot blade` FAILED at evaluation, the assistant's fault: `modules/system/catalog.nix` set `systemd.services.filebort.music.unitConfig`, which is not an option. The unit is `filebort-music`. It is the same slip the rename made once before in filebort's own module, and the neoblade file had only been parsed, never evaluated. Nothing was deployed and nothing on blade changed; `rename-music.sql` was copied to blade's `/tmp`, which does nothing by itself. Fixed 18:15 and, this time, evaluated here: filebort's module with his `roles.nix`, the fixed `catalog.nix` and `seedbox.nix`, and blade's settings for both halves: no failed assertion; units `filebort-music`, `filebort-music-api`, `filebort-video`; the catalog waits for `/srv/music`; the three music mounts are there. Still NOT evaluated here: `flake.nix` and `hosts/blade.nix` as files, which need the whole repository.

18:22 on 2026-12-28, by Harry on blade: the build passed and blade was already running the new system when the rename was tried. `systemctl stop nixtune-catalog.service` said the unit is not loaded, and `rename-music.sql` stopped at its first statement: `database "filebort-music" already exists`. It changed nothing (it is one transaction). The list shows both databases: `nixtune-catalog`, which holds everything the catalog knew, untouched, and a new `filebort-music`, made empty by NixOS when the new system came up, which `filebort-music.service` has been filling from nothing since. This is the case the procedure warned about; the procedure gave no check that blade was still on the old system before the rename, which is the assistant's omission. Shelving is in its dry run, so the new unit has written nothing to the library. Sent 18:30: `recover-music.sql`, which prints both sizes, refuses unless `filebort-music` is under a tenth of `nixtune-catalog`, then drops the empty database and its role and renames the old database and role into their place. Tried here on PostgreSQL 16 both ways: with the old one big it ended with one database `filebort-music`, its table still there and owned by the renamed role; with the new one big it refused and dropped nothing.

18:30 on 2026-12-28, by Harry on blade: `recover-music.sql` PASSED. Before: `filebort-music` 8286 kB, `nixtune-catalog` 4096 MB. After: one database `filebort-music`, 4096 MB, owned by `filebort-music`, and no `nixtune-catalog` in the list. The two units were started on it. Blade's music is now kept by filebort on the database the catalog built. Not yet seen: the units' state, `sudo filebort music status` on it, the trigger, the first real video run, the queue naming.

19:01 on 2026-12-28, by Harry on blade, after the switch. Music: PASSED. `filebort-music.service`, `filebort-music-api.service`, `filebort-video.timer` and `seedbox-download-done.path` are active; the account is uid 983, gid 974; `sudo filebort music status` gives the catalog's counts (87905 files probed, 106570 tracks, 77183 verified, 1386 suspect) with `sound analysed` at 42706, up from 42610 at 16:43, so the catalog is working on the real database. The start from transmission: PASSED. Writing the stamp put `seedbox-download-done.service` into `activating`, and the video run followed. The timer's next run was 21:00.

The first real video run on blade: FAILED to move anything, and touched no file. No `permission denied`. Both copies of Gods and Monsters: `rename ... unsupported operation (Invalid cross-device link)` from the queue into the buffer, and the same for each buffer folder into the library. The cause is filebort's own unit, the assistant's fault: `nix/module/video.nix` listed the six folders in `ReadWritePaths`, systemd makes each such path a mount of its own inside the unit, and the kernel does not rename from one mount to another even on one share. No earlier test ran a real move under the unit: the real run on winsmuth was by hand, and blade's runs under the unit were dry. The two originals are still in the queue. The other lines are the known three (two details fetches, Mutiny's folder already in the library); the journal of that boot also holds the 16:15 dry run, which is why they appear twice.

Mended 19:20, three changes. `nix/module/video.nix`: new option `services.filebort.video.writablePaths`, whose default is the deepest directory the folders share (`/srv/video` on blade), so that queue, buffer and library are inside one writable path; where they share nothing but `/`, each queue goes with its buffer and the libraries by themselves. `src/Filebort/Stages.hs`: a folder move that is refused as crossing mounts is now done by rsync to the partial folder and a commit, as for two file systems; and a file rename that fails removes the buffer folder it had just made, if empty, so the move stage is not offered an empty folder as a movie. `test/PlanSpec.hs`: two tests. Tried here on GHC 9.4.7: no warnings in program or tests, 398 tests, 0 failures; one of the new tests moves a folder from the temporary directory to `/dev/shm` with the rename refused for real and a stand-in for rsync; the option evaluated for blade's folders (`/srv/video`), for folders apart, and set by hand. NOT TRIED: under systemd, which is where it failed.

Not changed, and worth knowing: the move stage offers any folder in the buffer for promotion, with or without a video in it, as uniDork's did.

20:06 on 2026-12-28, by Harry on winsmuth: the mended tree built by Nix (GHC 9.12.4) with 0 warnings and `398 examples, 0 failures`. His message said the second video run on blade and the queue naming had been run, but their output did not arrive with it; NOT SEEN.

Decided by Harry, 20:06: downloads are to land in ONE place, a new folder on the NAS called `torrents` with the same structure inside it as today's (`Complete/renameQue/...`, `incomplete`), and filebort is to send each finished download where it belongs: video to the video share, music to the music library. The `AMC` buffer stays on the video share. His reason: choosing a download folder by hand for each kind of content "has failed pretty badly". NOT BUILT. What it needs, as far as the assistant can see: (1) a sorting step that says of each finished download whether it is music, a movie or TV; (2) the rename stage able to take a file from the queue to the buffer across two file systems, which it cannot do today (it renames, and only the folder move from buffer to library has the rsync path); (3) music handed to the catalog's queue (`RenameQueue`), so that the catalog names it and checks it as it does everything else, and not written into the library directly; (4) the mounts and transmission's folders in neoblade-config. Open, asked of Harry: whether `torrents` is a shared folder of its own on the NAS, and how a download with both sound and video in it is to be judged.

20:15 on 2026-12-28, by Harry on blade. The second real video run, with the mended unit: PASSED. `ReadWritePaths=/srv/video`; `cross-device` 0 times; `promoted ->` twice, the two copies of Gods and Monsters now in `_Movies`; the only lines of the failure kind are the known three. Movies and TV are live on blade. The queue naming: NOT COMPARED. `/home/bismuth/shelve-old.txt` was gone (blade's home directory is not kept across a boot, and blade was booted for the mended unit); the new program's file has 153 lines. The old program's lines are still in the journal, and the commands sent at 20:40 take both sides from it into `/tmp`. The new side is taken from 18:35 on, after the database was put right: before that the unit ran on the empty one.

His answers, 20:15: `torrents` is a shared folder of its own on the NAS, exported as `/volume2/torrents`; the sorting rule is agreed (a download judged whole, by where most of its bytes are).

Built 20:40, rule OneDownloadFolder, the program's part. `src/Filebort/Sort.hs` (new): `classify` and `sortDownloads`. `filebort sort [--dry-run]`, and `filebort all` sorts first when a landing folder is set. Settings `FILEBORT_PATH_DOWNLOADS`, `FILEBORT_PATH_MUSIC_QUEUE`, `FILEBORT_TUNE_SORT_SETTLE`; module options `services.filebort.video.downloads.landing`, `.musicQueue`, `.settleSeconds`. With no landing folder set nothing changes. The assistant's choice, told to Harry: the two video queues stay where they are on the video share and the sorter is the one step that copies across shares, so the rename, subtitle and move stages, proven tonight on one share, are not touched; the copy costs the same wherever it is made. Music is taken to the catalog's queue, not into the library. A download is renamed into its queue on one file system and otherwise copied by rsync into `.filebort-partial` in the destination, every file's path and size compared on both sides, renamed into place, and only then removed from where it landed. A download that changed under two minutes ago waits. A name already in a queue is not written over. Tried here on GHC 9.4.7: no warnings in program or tests; 402 tests, 0 failures, four of them new (the rule; a movie, an episode and an album each to its queue with the album copied across two real file systems, a book left, a taken name left; a fresh download left; a copy that drops a file refused, with the download kept); the built program's `sort` run dry and real on a fixture; the module evaluated with and without a landing folder (`ReadWritePaths` `/srv/video`, the landing folder, the music queue). NOT TRIED: his build; any real download; blade. NOT BUILT: neoblade-config's part (the mount of the new share, transmission's folders, blade's settings), which waits for the share to exist. README.md does not yet tell of sorting.

20:35 on 2026-12-28, by Harry on blade. The queue naming, both sides from the journal: NO DIFFERENCE FOUND, and not a whole comparison. nixtune-catalog's side is every `shelve:` line of six and a half hours (539 lines); filebort's is two hours on the real database (229 lines). 228 of filebort's 229 lines are in nixtune-catalog's word for word: the same files, the same names given, the same reasons for leaving a file. The one line only filebort has is `MusicBrainz is busy` for one file, which is the weather and not the program. No file is named one way by one program and another way by the other. What only the old side has is lines filebort had not reached yet: it had not finished a whole pass of the queue in those two hours, so it had printed no summary line, none of the copies out of the renamed folder, and not the downloads further down the queue. `comm -13 /tmp/shelve-old.txt /tmp/shelve-new.txt` after a night's running is the whole comparison: it prints what only filebort said.

Also 20:35: the `torrents` share is there and blade can mount it: `/volume2/torrents` holds `Complete`, `incomplete` and `WATCH_FOLDER`, each owned by uid 1034, gid 100, mode 777. His build of the 20:40 tree was not reported.

Mended and added 21:00, in filebort. (1) Found by running the sorter here with the real rsync and no locale set: the program stopped at the first name outside ASCII (`cannot encode character`), and his queue has such names. The music verbs already set file names and output to UTF-8; now every verb does, at the start of `main`. On blade the units get a UTF-8 locale from systemd, so the runs there were not hit; a unit with no LANG would have been. (2) The sorter's copy is made readable and writable by every account (`rsync -a --chmod=ugo=rwX`): the account that sorts is not the one that takes music out of its queue, and a share goes by number. (3) `services.filebort.video.downloads.dryRun` (default on; `FILEBORT_SORT_DRY_RUN`): a run that works for real can have its sorting only say what it would do. Tried here on GHC 9.4.7: no warnings, 402 tests, 0 failures; the sorter with rsync 3.2.8, across two real file systems, with no locale, on a folder and a file with names outside ASCII and closed permissions: every file arrived with the same bytes (md5), folders 777 and files 666, nothing left where it landed, no partial folder left.

Sent 21:00, neoblade-config's part of rule OneDownloadFolder. `targets.nix`: blade gets the share `torrents` (transmission sees it at `~/NAS/torrents`). `modules/system/seedbox.nix`: `roles.seedbox.downloadDir`, `.incompleteDir` (defaults: the old folders) and `.alsoBind`. `hosts/blade.nix`: transmission downloads into `torrents/Complete` and keeps unfinished downloads in `torrents/incomplete`; the old two folders on the video share stay bound for torrents added before; `/srv/torrents` mounted for filebort; `services.filebort.video.downloads` with `landing = /srv/torrents/Complete`, the catalog's queue, `settleSeconds = 60`, and `dryRun = true`. Evaluated here with filebort's module, his `roles.nix` and the role files: no failed assertion; transmission's two folders, its six bound paths and the mounts it waits for; the video unit's `ReadWritePaths` (`/srv/video`, `/srv/torrents/Complete`, `/srv/music-queue`) and its four sorting settings. NOT evaluated: `targets.nix` and `hosts/blade.nix` as whole files. NOT TRIED: any of it on blade. Not known: whether the NAS lets filebort's account remove what transmission (uid 1000) wrote on the new share; the first real sort says (`could not be removed`).

20:55 on 2026-12-28, by Harry: `./build boot blade` FAILED at evaluation: `The option services.filebort.video.downloads does not exist`. Nothing was deployed. The neoblade files are right; the filebort that neoblade-config had locked was an earlier commit, without the new `video.nix`. neoblade-config takes filebort from a commit of the local checkout, and the assistant's step said only that the files "need to be in a commit" and gave neither the commands nor a check that the lock had moved. The commands now name the files to commit and compare the commit in `flake.lock` with the checkout's before building.

21:14 on 2026-12-28, by Harry on blade: the build went through with the lock moved, and `sudo filebort sort --dry-run` ran three times on the new share as he filled `Complete` with things from all over to try it. The sorter works there: 112 things judged on the last run, 18 movies, 3 TV, 26 music, 65 neither, nothing moved. Names outside ASCII printed (`Боги и монстры`, `⭐️`, `＂Red Elm＂`). Right by the rule and worth his eye: Harry Potter S01 is TV now (uniDork's queue had it among the movies); `Memories (1995)`, a film in three parts, is called TV because its files are named as episodes. Wrong in effect, though the rule was followed: four things are called a movie on 2 to 3 MB of video (`72 Hours`, `Primitive War`, `Pacific Heights`, and the like), which is a sample or a leftover clip and not a film; the rule has no least size. To be looked at: `Sade - Discography 1984-2012 [FLAC]`, 379 files and 29152 MB, called neither music nor video, so its files end in something the program does not take for audio. Most of the other "neither" lines are folders a renamer already emptied: a few files of scans, subtitles or notes, or nothing at all. They are said again on every run. Asked of Harry: a least size for video; what the Sade files are.

21:21 on 2026-12-28. Harry's answers: yes to a least size for video, 50 MB. The Sade folder's big files are `VTS_01_n.VOB`, a DVD's video; `.vob` is not among the extensions uniDork or filebort take for video, so "neither" is what the rule gives and the folder stays where it is. He also sent his whole neoblade-config as one file, and asked three things: that the renamer be made sure of, whether the music half still collects every property of a track, and for a filebort dashboard with the movie and TV library in it.

Built 21:50. (1) `downloads.leastVideoMB` (50; `FILEBORT_TUNE_SORT_MIN_VIDEO_MB`): a download whose video adds up to less is neither a movie nor TV, and its line says how little video it has. Music is not held to it. (2) The video half's counts for Prometheus: `filebort metrics [--write]`, and every run of `movies`, `tv` or `all` writes `FILEBORT_STATUS_FILE` when it ends, with when it ended, how long it took and whether it was dry. The module: `services.filebort.video.status.enable` (on), the file `/run/filebort-video/video.prom`, written also when a run starts, the directory kept between runs. Series: `filebort_video_files{stage}`, `filebort_video_movies{what}`, `filebort_video_tv{what}`, `filebort_video_cache{what}`, `filebort_video_last_run_timestamp_seconds`, `filebort_video_last_run_seconds`, `filebort_video_last_run_dry`, `filebort_video_written_timestamp_seconds`. (3) neoblade-config: `hosts/blade.nix` hands that directory to the node exporter; `hosts/blade-dashboards.nix` has ONE dashboard `Filebort` (uid `filebort`; it was `Music catalog`, uid `nixtune-catalog`, so an old bookmark no longer opens it): fifteen movie and TV panels on top, the thirty music panels unchanged under them. Tried here on GHC 9.4.7: no warnings, 403 tests, 0 failures; `metrics` and a dry `all` against PostgreSQL 16 wrote the file with every series; the module evaluated (the two start commands, the kept directory, the settings); the dashboards file evaluated against his own `panels.nix`, taken from the file he sent: two dashboards, 45 panels in `filebort`, no two overlapping. NOT TRIED: on blade; in Grafana.

The music half's properties, checked 21:40 by comparing files: 25 of the 28 catalog modules in filebort are byte for byte nixtune's of commit bd67097, among them Schema, Analyse, Levels, Sound, Verify and Identify, which are everything that measures a track and stores it. The three that differ are Settings (names and defaults), Catalog (two messages) and Crc (one added function). The database is the one nixtune-catalog built, renamed. On blade at 19:01 `sound analysed` had gone from 42610 to 42706 under filebort.

Transmission, from his config: the one warning in it is that a torrent's resume record holds its own absolute paths, its incomplete folder among them, which the RPC cannot change. The 21:00 change relocates nothing: it sets where NEW torrents go, and keeps both old folders bound into the daemon so that every old record still points at files it can see. Whether every record's path is one of the four bound folders is checked by the commands sent at 21:50 (the paths in the resume records, counted; the daemon's own list of torrents and how many it marks in error). NOT YET SEEN.

21:38 on 2026-12-28, by Harry on blade, with the 21:50 set built and booted (the build's own counts were not pasted). Music's properties: `music keys Blackened` printed every estimate of the key for three tracks and `music copies` reported 81597 sounds measured for level and noise: the measurements are in the database filebort reads. Transmission: 0 torrents marked in error; the resume records hold three folders, all on the video share: `.../Complete/renameQue/Movies` (9 records), `.../incomplete` (16) and `.../Complete/renameQue` itself (7). The first two are bound into the daemon. The third never was, before today's change or after it: those 7 torrents were added with `renameQue` as their folder and the daemon has not been able to see their files since the role was written. Nothing is in error because a stopped torrent is not looked at. To be mended with the next `blade.nix`: bind `renameQue` whole in place of `renameQue/Movies`. No record points anywhere else. `filebort metrics` on blade: 7096 library movies (7094 before the two copies of Gods and Monsters), 2450 versions, 209 shows, 10974 episode files, 337 in the buffer, 20 to review, 0 in either queue, 1042 gone. The queues are at 0 and `gone` is up by 62 because Harry moved what was in the queues into `torrents/Complete` to try the sorter, and the run at 21:00 retired the rows of files that were no longer there, which is what sweep is for; they are probed again when the sorter brings them back. The sorter's dry run with the least size: 3 things now said to have too little video, 15 movies, 3 TV, 26 music, 68 neither. NOT YET SEEN: the dashboard in Grafana; a real sort.

22:15 on 2026-12-28, by Harry on blade: the first real sort, by hand, seen part of the way. Twelve movies are in the movie queue on the video share (Armour of God, Chinatown, Frequency, Gods and Monsters, Gorky Park, I sette samurai, Normal, Pinoy Sexy Classics 2, Take Shelter, The Accountant 2, The Christophers, The Tragedy of Man). `could not be removed` 0 times and no `left where it landed` line, so on the new share filebort's account can remove what was put there by another account. The last line of the output was the sorter starting on `Top 50 Jazz Classics`, not its line of counts: three movies later in the alphabet (Vampire Hunter D, Warm Bodies, Боги и монстры) were not in the queue yet. Whether the run was still copying or had stopped early is NOT KNOWN; asked.

22:35 on 2026-12-28, by Harry on blade: the first real sort PASSED. It had been running, not stopped: it took about 55 minutes. Its line of counts: movies 15, tv 3, music 26, neither 68, waiting 0, left 0. `could not be removed` 0 times, nothing left where it landed, and all fifteen movies are in the movie queue on the video share. This is the first time the sorter changed files anywhere real, the first copy by rsync across two of his shares, and the answer to whether filebort's account may remove what another account put on the new share: it may. Not seen: the TV queue and the music queue listed; the midnight run taking the queues up. Sent 22:40: `hosts/blade.nix` with the sorting dry run off and transmission given `renameQue` whole. The command the assistant gave sent the sorter's output to a file, so nothing showed for 55 minutes; a sort by hand is better run through `tee`.

22:59 on 2026-12-28, from Harry on blade. (1) The midnight commands were run an hour before midnight, so the journal file was empty and their two counts of 0 say nothing; they are to be run again on the 29th. (2) `sudo filebort pending` listed 20 movie files with no candidates and 22 with candidates that were scored and rejected. Fifteen of the 22 were the same fault: the name on disk and TMDB's title differ only in how a character is written (the eleven "Zatôichi" films against TMDB's "Zatoichi", "Sex and Lucia" against "Sex and Lucía", "MASH" against "M*A*S*H", "The Great Buddha Plus" against "The Great Buddha+", "The Accountant 2" against "The Accountant²"). uniDork had the same fault. (3) Harry has looked at the Filebort dashboard in Grafana: the music panels are right, the video panels are empty, and the old "Music catalog" dashboard is still listed beside it.

Built 23:20 in answer, not yet built or run by Harry. (1) `Release.normalize` now takes the accents off Latin letters (U+00C0 to U+024F, by a table in `Release.unaccent`, no new dependency), drops asterisks, reads "+" as "plus" and a raised digit as the digit standing apart. All fifteen names above now score 50 against the title TMDB offered (tested with the names from his list). (2) `Resolve.resolveMovie`: when TMDB has nothing for a title in the file's year, the title is asked for again in any year (`searchMovies` with a year of 0, kept in `tmdb_search_cache` under `search_year = 0`, no schema change), and the year is weighed as before: the same title one year off scores 40 and is taken, further off scores 30 and is left for `movie-assign`. (3) `filebort pending` leaves out files whose stage is "missing". 410 tests, 0 failures, no warnings (GHC 9.4.7). DIFFERS from uniDork in all three, on purpose. Not changed: a file named in a third language ("I sette samurai" for Seven Samurai) still needs `movie-assign`, since TMDB's search answers carry only the English and original titles; two movies of one title and year ("The Return (2003)", "One Small Step (2018)") still need `movie-assign`.

The old dashboard: the fleet's Grafana providers have `disableDeletion = true`, so a dashboard whose file is gone stays in Grafana's own database as an ordinary dashboard. It is removed by hand in Grafana (the dashboard's settings, Delete). The video panels being empty is not explained yet: commands were given to see whether the file is written, whether the node exporter has the directory and whether Prometheus has the series.

19:02 on 2026-12-29, from Harry: the whole fleet is updated and working, the old "Music catalog" dashboard is gone after a reboot of blade, and neoblade-config's `flake.nix` now takes filebort from `github:harryprayiv/filebort` and nixtune from `github:harryprayiv/nixtune` (main; the mixer branch was rebased onto it, with player features added that are not the catalog's). So a change to filebort now reaches blade by being pushed to GitHub and `nix flake update filebort` in neoblade-config; the `git+file` steps earlier in this file are history. Whether the 23:20 matching change of the 28th is in what blade runs was not said.

19:17 on 2026-12-29, the `shelve:` comparison on blade, from the journals of both units: 3648 different lines from nixtune-catalog, 616 from filebort; 67 of filebort's are not among nixtune-catalog's, and 3099 of nixtune-catalog's are not among filebort's. The 3099 says little: the old journal covers weeks and a queue that has since been emptied and refilled. The 67, read from a paste whose lines were cut at the width of his terminal: 4 summary lines and 4 "and N more" lines (counts, which differ from pass to pass); 27 lines for the `.ape` files of one Goldberg Variations recording (Guillou), each "waits for the next pass: it could not be fingerprinted" with the reason cut off; 26 "HELD in the renamed directory, not copied" lines for files already in Renamed that carry Picard's " (1)", " (2)" numbers (Aya Hamada's Goldberg Variations, and two of Bezuijen's), which is `Shelve`'s rule for a crowded name whose sound AcoustID does not know; 6 "left in the queue" lines for a Jim Hall album AcoustID knows only at another length. No line among the 67 names a file differently from nixtune-catalog. Not read, because cut: the end of every line, so the reason fpcalc gave for the `.ape` files and the last counts of the summary lines. The last summary line seen: would have taken in 389 from the queue, 389 with tags written from their sound, 92 copied into the library, 0 duplicates, 56 not copied.

Sent 19:30 on 2026-12-29: `hosts/blade.nix` made from the one Harry attached that day, with `services.filebort.music.shelving.dryRun = false` and its comment changed, and nothing else changed. Not yet applied. Real shelving has not run anywhere; its first pass on blade is the first measurement.

19:57 on 2026-12-29, from Harry on blade: music shelving is running for real, the first time anywhere. Seen so far, from the journal of that boot, the pass not yet finished: 86 `shelve: took in` lines (50 files of a Jazz Masters compilation, 17 of Jim Hall's Live Vol. 2-4, 1 of Vieux Farka Toure's Les Racines, 10 of a Chico Hamilton Quintet album, 8 of Jim Hall in Berlin), every one with its tags written from its sound and a checksum in its name; 0 lines of HELD or left in the queue; no line with denied, cross-device, read-only or could not. Not seen yet: the pass's line of counts, any `[COPY]` line into the library, any FAILED line.

Read out of those 86 lines, for Harry to judge, none of them a fault of the move itself. (1) The Chico Hamilton download of ten tracks was placed on MusicBrainz's "Complete Studio Recordings (2006)" by The Original Chico Hamilton Quintet, as tracks 1 to 5 and 11 to 15: the recordings are those, the release is not the one downloaded, and the folder has a gap. (2) Jim Hall's Live Vol. 2-4, one download, went to three folders, "(Volume Two)", "(Volume Three)", "(Volume Four)", each numbered from 1; its tracks 07 and 14 were not among the lines yet. (3) Two titles of Jim Hall in Berlin came out doubled, "My Funny Valentine, My Funny Valentine" and "Blue Joe, Blue Joe"; the title is MusicBrainz's `title` field as given (`Ask.hs`), not put together here, and whether MusicBrainz has it so was not checked (its site refuses the fetch from here). (4) The folder for Vieux Farka Toure has no accent while the tag written has one.

The dry run's last line of counts, whole (19:17): 389 would be taken in, 389 with tags written, 92 copied, 0 duplicates, 56 not copied for having the same sound under other bytes, 161 left in the queue, 84 held in Renamed because their sound is not what their tags say, 0 failed, 7732 already in the library, 1852 under names that are not taken, 5 waiting, 2783 in Renamed still waiting for a checksum.

The `.ape` files of the Guillou Goldberg Variations: fpcalc (chromaprint 1.6.1) ends with 2, "Could not open the input file (No such file or directory)". Not explained. It is fpcalc that cannot open a path the catalog gave it, so it is either the name (a character that does not show in the journal) or the file not being where the walk listed it. Commands were given to list the folder with its names escaped and to run fpcalc on one file by hand. The Aya Hamada files are held by `Shelve`'s rule for a name that has numbered copies beside it and a sound AcoustID does not know, as read on the 29th.

20:09 on 2026-12-29, from Harry on blade. (1) fpcalc run by hand on the Guillou "var. 5.ape" prints a length (45 s) and a fingerprint, and `ls -b` shows the names plain. So fpcalc reads `.ape` and the names are sound. The 27 "could not open the input file" lines covered tracks 06 to 32 and none of 01 to 05, which is what a folder moved away part of the way through a pass leaves; Harry was moving folders between the queue and `torrents/Complete` on the 28th. Taken as that, not as a fault. Not proven: no such line has been seen since, and none is in the journal of the boot real shelving runs in. (2) DECIDED by Harry: a download whose recordings MusicBrainz has on another release is filed on that release, compilations included ("I don't mind if compilations go into their original album. I like that actually."). The Chico Hamilton result stands. (3) The doubled titles ("My Funny Valentine, My Funny Valentine") are left as MusicBrainz gives them. Taking "X, X" for "X" here would spoil titles that are written so ("Monday, Monday", "Corrina, Corrina"). (4) The real pass had not ended: no line of counts yet, `[COPY]` 0, FAILED 0.

22:26 on 2026-12-29, from Harry on blade: the first real shelving pass ended. Its line of counts: took in 350 from the queue (350 with tags written from their sound), copied 432 into the library, 0 duplicates, 58 not copied for having the same sound under other bytes, 161 left in the queue, 84 held in Renamed because their sound is not what their tags say, 31 FAILED, 7732 already in the library, 1852 under names that are not taken, 0 changed too lately, 5 waiting for the next pass, 2799 in Renamed still waiting for a checksum. In the journal: 25 `[COPY]` lines and 25 FAILED lines (the journal lists only some and says "and N more"), 5 "could not be fingerprinted" lines. NOT A PASS YET: the 31 failures and the 5 fingerprint lines have not been read. Commands were given to bring the FAILED lines whole to winsmuth.

22:37 on 2026-12-29, the failures read whole (Harry's `music-failed.txt`, 30 lines). (1) All 25 FAILED lines listed are one album, Zhu Xiao-Mei's Goldberg Variations in `Bach Goldberg Variations (1928-1996)/102 Xiao-Mei (Mirare, 1990)`, placed on "Variations Goldberg, BWV 988 (2007)" by "Jean-Sebastien Bach; Zhu Xiao-Mei", and all give one reason: "the tags did not read back as they were written, so the download was left as it is" (`Shelve.rewritten`, the comparison `taggedFrom now target /= tagged`). The album has 32 tracks and one could not be fingerprinted, so the 31 counted are taken to be this album alone; the six not listed were not seen. Nothing was lost: the file with new tags is written beside its destination, compared, and removed when the comparison fails, and the download stays in the queue. WHICH tag differs is NOT KNOWN. Not reproduced here with ffmpeg 6 on a made-up file carrying that artist, title and the usual old tags. It needs the tags of one of the real files; the ffprobe command was given. (2) The 5 fingerprint lines are not the `.ape` case: one is "Not enough audio data" (Varsano, `02. Vars. 16 to 30 - Aria.flac`), four are "Invalid data found when processing input" (Xiao-Mei `05 - Variation 4.flac` and three files of `Dance Classics - Volume 43-44/CD2`), which is ffmpeg saying the file is damaged. KNOWN GAP: such a file "waits for the next pass" and is fingerprinted again on every pass for ever; it should be held with its reason after it has failed the same way. Not built.

22:44 on 2026-12-29, from Harry on blade. (1) The tags `01 - Aria.flac` of the Xiao-Mei album came with are ordinary: TITLE, ALBUM, "ALBUM ARTIST" and album_artist (both Zhu Xiao-Mei), ARTIST, GENRE, TOTALTRACKS=32, DATE=2007, track=01. So the difference at read-back comes from what was written, not from what was there. SUSPECTED, NOT SHOWN: the artist written has two names joined with "; " ("Jean-Sebastien Bach; Zhu Xiao-Mei"), no file that passed that night is known to have had one, and a newer ffmpeg than the 6.x tried here may write a ";" value as two comments and read them back joined without the space. A two-command test on blade was given (write a FLAC with artist "One; Two", read it back). Whatever the cause, `Shelve.rewritten`'s message should name the tag and both values; it says only that they differ. Not built. (2) `flac -t` on `05 - Variation 4.flac`: LOST_SYNC after 2322600 samples, "ERROR during decoding". The file is damaged; fpcalc was right.

22:46 on 2026-12-29, from Harry on blade: ffmpeg 9.1 writes artist "One; Two" into a FLAC and reads it back as "One; Two". The semicolon was not the cause; that suspicion was wrong.

FOUND 23:10 on 2026-12-29, by reading `Probe.factsFrom` and shown here with ffmpeg 6: the file came with two tags for the album artist, `ALBUM ARTIST` and `album_artist`. ffmpeg puts a new value in place of the tag of exactly the name it is given (`album_artist`) and leaves `ALBUM ARTIST` with the old value. The catalog reads a tag by its name with case and punctuation taken out (`Probe.normal`: both are "albumartist") and keeps the first it meets, which was the old one. So the new file read back as album artist "Zhu Xiao-Mei", not what was written, and `Shelve.rewritten` refused it, rightly: the file would have gone into the library saying two things. Shown here: a file with those tags, written with a plain ffmpeg retag, read by `Probe.probe` gives `Just "Zhu Xiao-Mei"`. Any download that carries a tag under a second spelling was going to fail this way.

Built 23:20 in answer, not yet built or run by Harry. (1) `Retag.retag` takes ffprobe's path as its first argument, lists the names of the tags the file has (`ffprobe -of default=nw=1`, `Retag.namesIn`) and removes every one that says what a written tag says under another spelling (`Retag.staleNames`: the same name once case and punctuation are out, and not the same name to ffmpeg, which goes by case alone). `Catalog` passes `ffprobePath`. If the names cannot be listed the tags are written all the same and the read-back still decides. (2) `Shelve.rewritten`'s refusal says which tags differ and both values (`Shelve.differing`): "album artist read back as "X", written as "Y"". 413 tests, 0 failures, no warnings (GHC 9.4.7); one of the three new tests writes a FLAC with blade's file's tags, retags it and reads it back with `Probe`, and is marked pending where ffmpeg and ffprobe are not on the PATH (likely so in the Nix build). Nothing removed. One more ffprobe run for each file whose tags are written.

What is left before a release, in order, and whose move each is:

1. Harry: `filebort keys`, and section E2, the real run on links. These are the last tests on winsmuth.
2. Harry: step 1, movies and TV on blade, dry runs first. The held `flake.nix` and `blade.nix` for neoblade-config go in together.
3. Harry, with filebort on blade from step 2: the music parity commands (section "Parity"), filebort beside nixtune's catalog on the live database.
4. Harry: filebort published where nixtune's flake can fetch it, then the four held nixtune files and the two removals.
5. Claude, needing Harry's current `modules/system/catalog.nix` from neoblade-config: that file and `hosts/blade.nix` moved from `services.nixtune-catalog` to `services.filebort.music`, for the switch.
6. Harry: the switch on blade (section "Switching blade's music to filebort").
7. Claude, not started: one front door for what both halves know. Today the movie and TV database and the music database are two databases with two sets of verbs, and only the music half answers a player over HTTP. Kodi gets what it needs from files (NFO, artwork, version stamps). What a single `filebort status` and a read-only api over the movie and TV database should say is Harry's to decide before it is built.

Also seen: `[subs]` passes over eight buffer folders that are gone; `[move]` will not move Mutiny (2026) because the library already has that folder; 7 library folders have no poster and 69 shows no banner on offer. Whether fanart.tv accepted the key is not shown by `no banner`; `filebort keys` says.

Not tried: the music side with fpcalc, AcoustID, MusicBrainz or Essentia; the music api over HTTP; parity; any unit started; the real TMDB, subdl, fanart.tv (`filebort keys` asks all three); probing and matching a real download (section D, when one is waiting); a whole dry run (section E); a move across two file systems; the systemd unit and the root wrapper; the NAS; blade.

Changed at 12:20: `backup` counts, lists and prunes only dumps named for its own database (`NAME-YYYYmmdd-HHMMSS.dump`), so a folder shared with uniDork's dumps loses none of them. Found while writing the procedure below: uniDork's dev shell exports `UNIDORK_BACKUP_DIR`.

10:36 on 2026-12-31. Harry asked for the dashboard to show the titles last named in movies, TV and music, and for the catalog, the renamer and nixtune's index to read as one page. Built in the workspace from `main` at `861ee18`, sent as seven whole files counting this one, not yet applied or run on blade as far as is known: `src/Nixtune/Catalog/Report.hs` (`recent`, `recentKept`, `label`, `recentLines`), `src/Nixtune/Catalog/Catalog.hs` (`recount` reads the ten newest lots from `shelved`), `src/Filebort/Upkeep.hs` (`metrics` writes the ten newest movies and the ten newest seasons), `test/ReportSpec.hs` (six new examples), and the two specs (`VideoRecentlyNamed` in `filebort.allium`, `StatusRecentlyShelved` in `filebort-music.allium`). The new series are `filebort_video_recent{kind="movie"|"tv",title}` and `nixtune_catalog_recent{title}`, each with the time in seconds as its value. Tried: `filebort db-init` and `filebort metrics` against PostgreSQL 16 with rows put in by hand; a real node exporter read the file with no scrape error; the music query was run in psql against the real schema; 419 examples pass and a forced full recompile with GHC 9.4.7 has no warnings. Not tried: the catalog's own status file with the new lines in it, and anything on blade. The dashboard that reads the series is `hosts/blade-dashboards.nix` in neoblade-config, sent in the same reply; its tables were evaluated and not seen drawn. Offered and not built: the catalog asking the index to walk the library after it shelves new music. Today the index learns of new music at its daily walk or when a room's page asks, and the dashboard's "Newest music indexed" shows the gap.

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

`nix log` prints the log of the build that made `result`, whether it was built just now or earlier. The first `grep` must print 0. The second must print `403 examples, 0 failures`. If the first prints more than 0, `grep -B2 -A12 "warning:" /tmp/filebort-build.txt` shows each one; they contain file names and code, no key. Do not check with `nix build -L 2> file`: when nothing has changed Nix builds nothing and the file is empty, which proves nothing. The last command prints the verbs.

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

filebort uses five keys. That is all of them.

| Name in `secrets/blade.yaml` | Service | What it is for | Needed | Half |
|---|---|---|---|---|
| `tmdb-token` | TMDB, the long API Read Access Token | matching, NFO details, posters, logos | yes | video |
| `subdl-key` | subdl.com API key | subtitles a download did not bring | no | video |
| `fanart-key` | fanart.tv API key | show banners | no | video |
| `acoustid` | AcoustID application key | naming music from its sound | for music | music |
| `acoustid-user` | AcoustID user key | the same, required by AcoustID from 2027-01-01 | for music | music |

Since 19:48 on 2026-12-27 all five are in `secrets/blade.yaml` (the first four by `keys-to-blade.sh` at 19:27; `acoustid-user` after, by Harry's word). Picard's file on winsmuth had no key in it.

On winsmuth each of uniDork's three is a file in one of two places. The new style is sops, at `/run/secrets/unidork/` as `tmdb_token`, `opensubtitles_key` and `fanart_key`. The old style is plain files in `~/.config/uniDork/` as `tmdb-token`, `sub-token` and `fanart-token`. uniDork's dev shell uses the sops file when it can read it and the plain file when it cannot.

**All five into blade's sops file in one run.** `keys-to-blade.sh` (delivered beside this repository, not part of the program) does it. For each of the five names: if the name is already in the sops file it is left exactly as it is; otherwise the first source that exists and can be read is taken and written under that name. Sources, in order: for the three video keys, uniDork's sops file and then its older plain file; for `acoustid-user`, `~/acoustid-user.key` and then the key Picard keeps in `~/.config/MusicBrainz/Picard.ini`. A key goes to sops on standard input. The script prints names, source paths and lengths, never a key, so its whole output is safe to paste. It changes nothing if sops cannot decrypt the file. It does not commit.

winsmuth:
```fish
nix shell nixpkgs#sops --command bash ~/git/filebort-in2/keys-to-blade.sh
```

It ends with a list of the five names, each `yes` or `NO`. For a `NO`, put that key by itself in the first file listed for it and run the same line again; names already there are left alone.

One thing to check about subtitles. uniDork's config calls the subtitle key `opensubtitles` and describes it as an OpenSubtitles key. uniDork's code, and filebort's, ask subdl.com, which is another site with its own keys. A key from OpenSubtitles is refused by subdl. If the file holds an OpenSubtitles key, every subtitle request has been refused, which would be subtitles failing constantly. `filebort keys` says whether subdl accepts the key that is there.

winsmuth, in uniDork's dev shell:
```fish
unidork secrets
~/git/filebort/result/bin/filebort keys
```

`unidork secrets` says where each key is read from (sops or legacy) and whether the file can be read. `filebort keys` says, for each of the three video keys, where its file is, how many characters it has, and whether the service accepted it. Neither prints a key, so both outputs are safe to paste.

On blade, once step 1 is in: `sudo filebort keys` checks the three where they will be used. `hosts/blade.nix` declares each secret as soon as the sops file has its name, and the video half is not set up at all until `tmdb-token` is there.

### E. A whole dry run

winsmuth, in that shell:
```fish
env UNIDORK_DB_NAME=filebort_test UNIDORK_AUTO_BACKUP=0 ~/git/filebort/result/bin/filebort all --dry-run | tee /tmp/filebort-all.txt
grep -c -E "RENAMED|promoted ->|  updated:" /tmp/filebort-all.txt
grep -c -i -E "failed:|error:|refused|abort:" /tmp/filebort-all.txt
grep -i -E "failed:|error:|refused|abort:" /tmp/filebort-all.txt
tail -n 4 /tmp/filebort-all.txt
```

`tee` shows the output on the terminal and keeps it in the file. For each file it has not seen before the program reads the whole file over the NAS, and says every 30 seconds how far it has got and how fast. How long that takes is in its own lines: each `to probe: N (X GB)` and the index stage's `plan: X GB to hash` give the gigabytes, and on winsmuth over the NAS one gigabyte took about 45 seconds (23 MB/s, measured 23:41).

The first `grep` must print 0: no file renamed, moved or rewritten. The second counts the lines that say something went wrong or was refused, in capitals or not, and the third lists them. Each one is to be read: some are as they should be (a file with no year in its name), and on 2026-12-27 thirty were a fault in filebort. This run asks the real TMDB and, for show banners, fanart.tv. The index stage hashes every library folder the database does not already have with a checksum, which on a copy of your database should be few; if it starts hashing the whole library, stop it with Ctrl-C and send the `[index]` lines.

### E3. Does it say what uniDork says of the same files

After the mend of 00:30. uniDork's two commands here are dry runs of stages that write no file. `resolve` records a match in uniDork's database when it finds one, and `versions` writes its tables there, both as on any run of yours. filebort works on the copy.

winsmuth, in uniDork's dev shell:
```fish
unidork movies --dry-run --only=resolve > /tmp/unidork-resolve.txt
env UNIDORK_DB_NAME=filebort_test UNIDORK_AUTO_BACKUP=0 ~/git/filebort/result/bin/filebort movies --dry-run --only=resolve > /tmp/filebort-resolve.txt
grep -c "has no results" /tmp/filebort-resolve.txt
grep -F " ->  " /tmp/unidork-resolve.txt | sort > /tmp/unidork-resolve-lines.txt
grep -F " ->  " /tmp/filebort-resolve.txt | sort > /tmp/filebort-resolve-lines.txt
wc -l /tmp/unidork-resolve-lines.txt /tmp/filebort-resolve-lines.txt
diff /tmp/unidork-resolve-lines.txt /tmp/filebort-resolve-lines.txt
```

The first `grep` must print 0. `diff` should print only the four files uniDork has not probed yet, which are in filebort's list alone: the two copies of Gods and Monsters and the two Harry Potter episodes. Any other line is a difference between the two programs.

Then, in that shell:
```fish
unidork movies --dry-run --only=versions,nfo > /tmp/unidork-nfo.txt
env UNIDORK_DB_NAME=filebort_test UNIDORK_AUTO_BACKUP=0 ~/git/filebort/result/bin/filebort movies --dry-run --only=versions,nfo > /tmp/filebort-nfo.txt
grep -F "would update" /tmp/unidork-nfo.txt | sort > /tmp/unidork-nfo-lines.txt
grep -F "would update" /tmp/filebort-nfo.txt | sort > /tmp/filebort-nfo-lines.txt
wc -l /tmp/unidork-nfo-lines.txt /tmp/filebort-nfo-lines.txt
diff /tmp/unidork-nfo-lines.txt /tmp/filebort-nfo-lines.txt
```

`diff` printing nothing means both programs would update the same NFO files. None of these outputs has a key in it.

### E4. Why the two differ on 17 NFO stamps

Reads only: uniDork's output from E3, the version rows of the seven movies in each database, and the stamp lines one of the NFO files has now.

winsmuth, in uniDork's dev shell:
```fish
grep -c "session done" /tmp/unidork-nfo.txt
grep -i -E "failed|warning" /tmp/unidork-nfo.txt
psql -At -d dork -c "select me.tmdb_id, mv.folder_checksum, me.label, mv.version_label, mv.is_default from movie_editions me join movie_versions mv using (edition_id) where me.tmdb_id = any(array[687163, 68718, 68721, 68722, 68726, 691, 693134]::text[]) order by 1, 2" > /tmp/versions-unidork.txt
psql -At -d filebort_test -c "select me.tmdb_id, mv.folder_checksum, me.label, mv.version_label, mv.is_default from movie_editions me join movie_versions mv using (edition_id) where me.tmdb_id = any(array[687163, 68718, 68721, 68722, 68726, 691, 693134]::text[]) order by 1, 2" > /tmp/versions-filebort.txt
wc -l /tmp/versions-unidork.txt /tmp/versions-filebort.txt
diff /tmp/versions-unidork.txt /tmp/versions-filebort.txt
grep -n -E "videoasset|videoversion" "/home/bismuth/NAS/video/_Movies/The Master (2012) [1.9 GB.1080p.x264.8b.137min] ~3172956F/movie.nfo"
```

filebort's file should have 17 lines; if it has none, the ids above are not the ones in the database and the lead is wrong. If uniDork's file has none or fewer, uniDork never worked those movies out, and its own output (the second line) says why. If both have 17 and `diff` prints lines, those lines are the difference between the two programs. The last line prints the stamp the NFO has now, or nothing if it has none.

### E2. A real run, on links in /tmp

Section E changes nothing. This one lets filebort rename, move, write NFOs, fetch subtitles and artwork for real, on the downloads that are waiting now, without touching them: the intake is a tree of symbolic links in `/tmp` that point at the real files, the buffer and library are in `/tmp`, and the database is a fresh one. The real files are only read. It asks the real TMDB, subdl and fanart.tv.

`env -u UNIDORK_PATH_CONFIG` is in every line on purpose. uniDork's dev shell sets that variable to a file naming the real movie library, and the index stage would follow it there.

winsmuth, in uniDork's dev shell:
```fish
find /home/bismuth/NAS/video/_Unsorted/torrents/Complete/renameQue -type f | sort > /tmp/fb-intake-before.txt
rm -rf /tmp/fbv
mkdir -p /tmp/fbv/buffer /tmp/fbv/library /tmp/fbv/tvbuffer /tmp/fbv/tvlibrary
cp -rs /home/bismuth/NAS/video/_Unsorted/torrents/Complete/renameQue/Movies /tmp/fbv/intake
cp -rs /home/bismuth/NAS/video/_Unsorted/torrents/Complete/renameQue/Episodic /tmp/fbv/tvintake
dropdb --if-exists filebort_scratch
createdb filebort_scratch
env UNIDORK_DB_NAME=filebort_scratch ~/git/filebort/result/bin/filebort db-init
env -u UNIDORK_PATH_CONFIG UNIDORK_DB_NAME=filebort_scratch UNIDORK_AUTO_BACKUP=0 UNIDORK_PATH_INTAKE=/tmp/fbv/intake UNIDORK_PATH_BUFFER=/tmp/fbv/buffer UNIDORK_PATH_LIBRARY=/tmp/fbv/library UNIDORK_PATH_TV_INTAKE=/tmp/fbv/tvintake UNIDORK_PATH_TV_BUFFER=/tmp/fbv/tvbuffer UNIDORK_PATH_TV_LIBRARY=/tmp/fbv/tvlibrary ~/git/filebort/result/bin/filebort all --dry-run > /tmp/fbv/dry.txt 2>&1
grep "folder(s) on disk" /tmp/fbv/dry.txt
grep -c "DRY-RUN" /tmp/fbv/dry.txt
```

The dry run reads every waiting file once in full for its checksum, over the NAS, so it takes as long as that takes. The first `grep` must print `[index] 0 folder(s) on disk`. If it prints any other number, stop: the run is looking at a library outside `/tmp`. The second counts the names it would give; `grep "DRY-RUN" /tmp/fbv/dry.txt` lists them. Files it cannot place by itself are not in that count; `pending`, below, lists those.

Then, in that shell:
```fish
env -u UNIDORK_PATH_CONFIG UNIDORK_DB_NAME=filebort_scratch UNIDORK_AUTO_BACKUP=0 UNIDORK_PATH_INTAKE=/tmp/fbv/intake UNIDORK_PATH_BUFFER=/tmp/fbv/buffer UNIDORK_PATH_LIBRARY=/tmp/fbv/library UNIDORK_PATH_TV_INTAKE=/tmp/fbv/tvintake UNIDORK_PATH_TV_BUFFER=/tmp/fbv/tvbuffer UNIDORK_PATH_TV_LIBRARY=/tmp/fbv/tvlibrary ~/git/filebort/result/bin/filebort all --apply > /tmp/fbv/apply.txt 2>&1
grep -c -E "RENAMED|promoted ->" /tmp/fbv/apply.txt
grep -E "FAILED|ERROR|REFUSED" /tmp/fbv/apply.txt
find /tmp/fbv/library /tmp/fbv/tvlibrary -maxdepth 2
env UNIDORK_DB_NAME=filebort_scratch ~/git/filebort/result/bin/filebort pending
find /home/bismuth/NAS/video/_Unsorted/torrents/Complete/renameQue -type f | sort > /tmp/fb-intake-after.txt
diff /tmp/fb-intake-before.txt /tmp/fb-intake-after.txt
```

The `find` shows the library as filebort would make it: each movie folder and show folder, with the video as a link and the NFO, subtitles and artwork as real files beside it. `diff` must print nothing: the real intake has the same files as before. None of these outputs has a key in it.

What this does not show: real bytes being moved, and a move across two file systems. Only links move here.

To clean up after it, in that shell:
```fish
dropdb filebort_scratch
rm -rf /tmp/fbv
rm /tmp/fb-intake-before.txt /tmp/fb-intake-after.txt
```

### F. The music half, in /tmp

This makes a database of its own and three folders under `/tmp/fbm`, makes one four-second FLAC of a tone, and has `filebort music run` put it away. It touches no music of yours, no NAS and no database but the one it makes. It asks nothing of the network: with no AcoustID key given, a file is named from its tags.

winsmuth, in uniDork's dev shell:
```fish
dropdb --if-exists filebort_music_test
createdb filebort_music_test
mkdir -p /tmp/fbm/lib /tmp/fbm/queue /tmp/fbm/renamed
ffmpeg -v error -f lavfi -i sine=f=440:d=4 -metadata title=Probe -metadata artist=Nobody -metadata albumartist=Nobody -metadata album=Nothing -metadata date=2026 -metadata track=1 -metadata MUSICBRAINZ_TRACKID=aaaaaaaa-1111-2222-3333-444444444444 /tmp/fbm/queue/probe.flac
touch -d 2026-12-01 /tmp/fbm/queue/probe.flac
timeout 30 ~/git/filebort/result/bin/filebort music run --database postgresql:///filebort_music_test --root /tmp/fbm/lib --shelve-queue /tmp/fbm/queue --shelve-renamed /tmp/fbm/renamed --shelve-library /tmp/fbm/lib --percent 100 > /tmp/fbm/run.txt 2>&1
grep -c "took in 1 from the queue" /tmp/fbm/run.txt
~/git/filebort/result/bin/filebort music status --database postgresql:///filebort_music_test > /tmp/fbm/status.txt
grep -E "files probed|new music shelved" /tmp/fbm/status.txt
find /tmp/fbm/lib /tmp/fbm/renamed -type f
```

`music run` never ends by itself, so `timeout` stops it after 30 seconds, which is the expected way for that line to finish. The first `grep` must print 1. The second must print `files probed 1` and `new music shelved 1`. `find` must list two FLAC files, `/tmp/fbm/renamed/Nobody/Nothing (2026)/01 [Nobody_Nothing] Probe ~aaaaaaaa.flac` and `/tmp/fbm/lib/Nobody/Nothing (2026)/01 [Nobody_Nothing] Probe ~aaaaaaaa_~14aa9da8.flac`, with a `.checksums` file beside each and `/tmp/fbm/lib/.sync_log`. The eight characters after `_~` are the file's checksum and may differ with another ffmpeg. If any of the three is off, `/tmp/fbm/run.txt` is what to send back; it has no key in it. The database address has no host in it because uniDork's dev shell already says where its PostgreSQL is (`PGHOST`, `PGPORT`).

This is the result seen in the assistant's workspace at 15:22. It shows that the music side runs from this program against a database. It says nothing about parity with blade's catalog.

### G. Clean up

winsmuth, in that shell:
```fish
dropdb filebort_test
dropdb filebort_music_test
rm /tmp/dork-for-filebort.dump
rm -r /tmp/fbm
```

## Parity (music): filebort beside nixtune's catalog on blade

Nothing here is switched. It needs filebort built on blade, and blade running nixtune's catalog of 2026-12-25 (the batch that names music from its sound), so that both programs expect the same tables.

What each verb does to the live database: `suspects` and `copies` only read. `status`, `shelved` and `names` first make sure the tables exist, as `nixtune-catalog`'s own do, with statements that change nothing where the tables are already there. Against a database kept by an older catalog they would add the newer catalog's tables and columns. That is the reason for the requirement above.

NOT TRIED. Once step 1 is in, blade has the program already and needs no checkout: `ln -sfn (grep -o -m 1 "/nix/store/[a-z0-9]*-filebort-0.1.0.0/bin/filebort" /run/current-system/sw/bin/filebort | head -n 1) /tmp/filebort-real` (fish) links the real program, which the `filebort` command on the PATH wraps, at `/tmp/filebort-real`; another account cannot follow that link, so write `(readlink /tmp/filebort-real)` in place of `/tmp/filebort-result/bin/filebort` below and leave out the first two lines. Otherwise these assume a checkout of filebort on blade at `~/git/filebort`. The build's result is linked from `/tmp` so that the catalog's account can reach it. Both programs are run as the `nixtune-catalog` account, which is the only one the live database admits. `PGHOST` is given so that the database address needs no `?`.

blade:
```fish
cd ~/git/filebort
nix build --out-link /tmp/filebort-result
sudo -u nixtune-catalog nixtune-catalog status > /tmp/parity-status-old.txt
sudo -u nixtune-catalog env PGHOST=/run/postgresql /tmp/filebort-result/bin/filebort music status --database postgresql:///nixtune-catalog > /tmp/parity-status-new.txt
diff /tmp/parity-status-old.txt /tmp/parity-status-new.txt
sudo -u nixtune-catalog nixtune-catalog suspects > /tmp/parity-suspects-old.txt
sudo -u nixtune-catalog env PGHOST=/run/postgresql /tmp/filebort-result/bin/filebort music suspects --database postgresql:///nixtune-catalog > /tmp/parity-suspects-new.txt
diff /tmp/parity-suspects-old.txt /tmp/parity-suspects-new.txt
sudo -u nixtune-catalog nixtune-catalog shelved > /tmp/parity-shelved-old.txt
sudo -u nixtune-catalog env PGHOST=/run/postgresql /tmp/filebort-result/bin/filebort music shelved --database postgresql:///nixtune-catalog > /tmp/parity-shelved-new.txt
diff /tmp/parity-shelved-old.txt /tmp/parity-shelved-new.txt
```

Each `diff` should print nothing. The catalog is working while this runs, so a count in `status` can move by a few between the two lines of a pair; a line that differs in its wording, or a count that is far off, is what to send back. None of these outputs has a key in it.

The second part of parity is naming. The catalog's shelving has a dry run (`--dry-run`, `shelving.dryRun` in the module). The same queue given to both programs with dry runs on must give the same `shelve:` lines. Commands for that are not written: they need a copy of a real queue, and where to put one is Harry's call.

## Step 1: run movies and TV on blade (after step 0 passes)

In neoblade-config, in this order, all by Harry:

0. Whenever filebort changes: commit the change in `~/git/filebort`, run `nix flake update filebort` in neoblade-config, and before building check that `grep -c (git -C /home/bismuth/git/filebort rev-parse HEAD) /home/bismuth/neoblade-config/flake.lock` prints 1. A build against an older lock fails on any option the newer filebort added (2026-12-28 20:55).
1. Put the delivered `flake.nix` in the root of neoblade-config. It adds filebort as an input and imports its module. The input is `git+file:///home/bismuth/git/filebort`, which Nix locks to a commit of that checkout, so the checkout needs its files committed before `nix flake update filebort` can lock it. While the URL is a path on winsmuth, blade's own runner cannot evaluate blade (the reason `pelotero-engine` is on the forge); change the URL when the repository is somewhere blade can read. Without the import, `services.filebort` in `hosts/blade.nix` does not exist and blade does not evaluate.
2. The keys: `keys-to-blade.sh`, above, if it has not been run.
3. Put `blade.nix` in `hosts/`. It mounts `/volume2/video` at `/srv/video` read-write, sets the six folders under `services.filebort.video`, and leaves `dryRun` on with no schedule. It does not turn on `services.filebort.music`: blade's music stays with `services.nixtune-catalog` until the switch.
4. On the NAS, give blade's address Read/Write on the video share's NFS rule, and make sure the `filebort` account can write there.
5. Build and boot blade.
6. On winsmuth, take a fresh dump of uniDork's database; on blade, restore it into the `filebort` database before the first run, then `sudo filebort repath /home/bismuth/NAS/video /srv/video` to count and the same with `--apply` to move the paths.
7. `sudo systemctl start filebort-video.service` and read `journalctl -u filebort-video.service`. That is a dry run.
8. When it reads right: stop uniDork on winsmuth, set `dryRun = false` and a `schedule` under `services.filebort.video` in `hosts/blade.nix`, rebuild.

By hand on blade, `sudo filebort VERB` runs any movie or TV verb under the video account with its settings and keys: `sudo filebort status`, `sudo filebort pending`, `sudo filebort movie-assign FILE_ID TMDB_ID`. `sudo filebort music VERB` runs a music verb under the music account, and says that the music half is off for as long as it is.

## Step 3 on winsmuth: nixtune takes filebort

PASSED 17:23 on 2026-12-28 with the local checkout as the input. nixtune's flake names filebort as `github:harryprayiv/filebort`, which does not exist until Harry publishes it. The check below gives the flake his local checkout in its place with `--override-input`, which also keeps Nix from writing `flake.lock`. The four files are made against nixtune `mixer` at bd67097; the first two commands say whether his checkout is that and clean. If either says otherwise, stop: the files would overwrite work the assistant has not seen.

winsmuth:
```fish
git -C /home/bismuth/git/nixtune log --oneline -1
git -C /home/bismuth/git/nixtune status --short
diff -u /home/bismuth/git/nixtune/flake.nix /home/bismuth/git/dl/flake.nix
diff -u /home/bismuth/git/nixtune/README.md /home/bismuth/git/dl/README.md
diff -u /home/bismuth/git/nixtune/nix/module/default.nix /home/bismuth/git/dl/default.nix
mv /home/bismuth/git/dl/flake.nix /home/bismuth/git/nixtune/flake.nix
mv /home/bismuth/git/dl/README.md /home/bismuth/git/nixtune/README.md
mv /home/bismuth/git/dl/default.nix /home/bismuth/git/nixtune/nix/module/default.nix
mv /home/bismuth/git/dl/nixtune-catalog.allium /home/bismuth/git/nixtune/.inference/nixtune-catalog.allium
rm -r /home/bismuth/git/nixtune/packages/nixtune-catalog
rm /home/bismuth/git/nixtune/nix/module/catalog.nix
cd /home/bismuth/git/nixtune
nix flake check --override-input filebort git+file:///home/bismuth/git/filebort 2>&1 | tee /tmp/nixtune-check.txt
grep -c "error" /tmp/nixtune-check.txt
tail -n 15 /tmp/nixtune-check.txt
```

The first line must say bd67097 and the second must print nothing. The three `diff` lines print the changes, to be read before the `mv` lines. The `grep` must print 0. To undo all of it: `git -C /home/bismuth/git/nixtune restore .` puts back every changed and removed file.

After the check passes, in this order: filebort is published at `github:harryprayiv/filebort`; in nixtune `nix flake lock` writes the new input into `flake.lock`; nixtune is published; then the switch on blade.

## Switching blade's music to filebort, and movies and TV going live

Sent 17:55 on 2026-12-28. NOT TRIED. Needs first: filebort on GitHub, and nixtune's `mixer` on GitHub with step 3 in it, because the new `flake.nix` has nixtune follow this flake's filebort.

What changes: `modules/system/catalog.nix` and `hosts/blade.nix` set `services.filebort.music` where they set `services.nixtune-catalog`, with the same values. The units are `filebort-music` and `filebort-music-api`, the status file is `/run/filebort-music/catalog.prom`, the series keep their names (`nixtune_catalog_*`), and the api keeps its port, so `services.nixtune.catalog.url` on the players does not change. The account `filebort-music` is pinned to uid 983 and gid 974. `flake.nix` no longer imports `inputs.nixtune.nixosModules.catalog`. The video half gets `dryRun = false` and its schedule; uniDork on winsmuth must not be run on those folders from then on.

The database and its role are renamed by hand between the old units stopping and the reboot. If the reboot came first, NixOS would make an empty `filebort-music` database and the rename would be refused. That is what happened on 2026-12-28 at 18:22. The way out, with blade on the new system: stop `filebort-music.service` and `filebort-music-api.service`, `sudo -u postgres psql -f /tmp/recover-music.sql`, start the two units. Before running `rename-music.sql` anywhere, `systemctl is-active nixtune-catalog.service` must say `active`: that is the check the first procedure lacked.

winsmuth:
```fish
grep -n "services.nixtune-catalog\|nixtune-catalog.service\|run/nixtune-catalog" /home/bismuth/neoblade-config/modules/home/polybar/catalog.nix /home/bismuth/neoblade-config/modules/roles.nix /home/bismuth/neoblade-config/hosts/blade-dashboards.nix
diff -u /home/bismuth/neoblade-config/flake.nix /home/bismuth/git/dl/flake.nix
diff -u /home/bismuth/neoblade-config/hosts/blade.nix /home/bismuth/git/dl/blade.nix
diff -u /home/bismuth/neoblade-config/hosts/blade-dashboards.nix /home/bismuth/git/dl/blade-dashboards.nix
diff -u /home/bismuth/neoblade-config/modules/system/catalog.nix /home/bismuth/git/dl/catalog.nix
diff -u /home/bismuth/neoblade-config/modules/system/seedbox.nix /home/bismuth/git/dl/seedbox.nix
diff -u /home/bismuth/neoblade-config/modules/roles.nix /home/bismuth/git/dl/roles.nix
diff -u /home/bismuth/neoblade-config/modules/home/polybar/catalog.nix /home/bismuth/git/dl/polybar-catalog.nix
mv /home/bismuth/git/dl/flake.nix /home/bismuth/neoblade-config/flake.nix
mv /home/bismuth/git/dl/blade.nix /home/bismuth/neoblade-config/hosts/blade.nix
mv /home/bismuth/git/dl/blade-dashboards.nix /home/bismuth/neoblade-config/hosts/blade-dashboards.nix
mv /home/bismuth/git/dl/catalog.nix /home/bismuth/neoblade-config/modules/system/catalog.nix
mv /home/bismuth/git/dl/seedbox.nix /home/bismuth/neoblade-config/modules/system/seedbox.nix
mv /home/bismuth/git/dl/roles.nix /home/bismuth/neoblade-config/modules/roles.nix
mv /home/bismuth/git/dl/polybar-catalog.nix /home/bismuth/neoblade-config/modules/home/polybar/catalog.nix
cd /home/bismuth/neoblade-config
nix flake update nixtune
./build boot blade
scp /home/bismuth/git/dl/rename-music.sql bismuth@192.168.8.107:/tmp/rename-music.sql
```

The first line, the `grep`, printed eight lines at 17:54 and is why the set grew; with the seven files in, the same `grep` prints nothing. `polybar-catalog.nix` is `modules/home/polybar/catalog.nix` under another name for the download folder, which cannot hold two files called `catalog.nix`. If `./build boot blade` fails, nothing on blade has changed.

blade, the first line by itself:
```fish
sudo systemctl stop nixtune-catalog.service nixtune-catalog-api.service
sudo journalctl -u nixtune-catalog.service -o cat --since 2026-12-27 > /home/bismuth/catalog-old-journal.txt
grep "shelve:" /home/bismuth/catalog-old-journal.txt | sort -u > /home/bismuth/shelve-old.txt
sudo -u postgres psql -f /tmp/rename-music.sql
sudo -u postgres psql -l
```

The `psql -f` line must end with `COMMIT`. The list must have `filebort-music` and no `nixtune-catalog`. If it says `ERROR`, nothing was renamed: `sudo systemctl start nixtune-catalog.service nixtune-catalog-api.service` puts blade back as it was, and the reboot must wait. Otherwise:

blade:
```fish
sudo reboot
```

After blade is back:

blade:
```fish
systemctl is-active filebort-music.service filebort-music-api.service filebort-video.timer
systemctl is-active nixtune-catalog.service
id filebort-music
sudo filebort music status
systemctl list-timers filebort-video.timer
```

Three lines of `active`, then `inactive`, then uid 983 and gid 974, then the counts the catalog had (about 87905 files probed), then the next run of the video half.

The start from transmission, without waiting for a download. The first line writes the stamp as transmission's script does:

blade:
```fish
touch /run/seedbox-done/stamp
systemctl is-active seedbox-download-done.path seedbox-download-done.service
sudo journalctl -u filebort-video.service -b -o cat | grep -c -i "permission denied"
```

The second line says `active` and then `activating` during the two minutes of waiting. After them `filebort-video.service` runs, for real. The third line, once that run has ended, must print 0.

The queue naming, once the catalog has made its first pass (some minutes):

blade:
```fish
sudo journalctl -u filebort-music.service -b -o cat > /home/bismuth/catalog-new-journal.txt
grep "shelve:" /home/bismuth/catalog-new-journal.txt | sort -u > /home/bismuth/shelve-new.txt
diff /home/bismuth/shelve-old.txt /home/bismuth/shelve-new.txt
wc -l /home/bismuth/shelve-old.txt /home/bismuth/shelve-new.txt
```

`diff` should print nothing. Shelving stays in its dry run (`shelving.dryRun = true` in `hosts/blade.nix`) until that has been read.

## The desk (2026-12-31)

Harry asked for a way to flag media that is wrong as he comes across it, to favorite tracks, to edit tags as he did in iTunes with the database, the file and the file's name all following, and for one web app over both libraries that he can open on his Android TV, built on Deku. `.inference/filebort-desk.allium` is the spec for all of it and was written with the code. Read it before changing any of this.

What exists:

- `filebort music desk` (`src/Nixtune/Catalog/Desk.hs`), port 8612: marks, tag edits, quarantine and restore for music. The api stays read-only; this is a second process and port. Tag edits go through kid3-cli into a copy of the file, the copy is probed and must have the same audio id and read back every field as asked, and only then does it replace the file (`TagEdit.hs`). Then the catalog's row is stored and, unless `--keep-names`, the file is renamed by Tidy's own plan and log. `/v1/undo` puts a batch back.
- `filebort desk` (`src/Filebort/VideoDesk.hs`), port 8613: marks, lists of movies, shows and episodes, the pending list with the resolver's offers, `movie-assign` over HTTP, posters by file id, quarantine and restore by rename only.
- `src/Nixtune/Catalog/Marks.hs`: one `marks` table and one set of five endpoints, used over both databases. A music mark is on an audio id, a video mark on a file id, so a mark survives every rename.
- The api gained three read-only things: `POST /v1/values`, and `audio` and `without` lines in `/v1/query`.
- `packages/filebort-desk/`: the page. `Desk.Model` is the whole behaviour as a pure `update`; `Desk.Run` is the only module that performs a request; `Desk.View` only draws. `test/ModelSpec.purs` runs in the Nix build under node.
- `nix/module/desk.nix`: `services.filebort.desk`. It turns on the two desk units and the api for whichever halves are enabled and serves the page with nginx on port 8610, passing `/music/`, `/video/` and `/catalog/` on. `allowFrom` is empty by default and nothing is opened.

MPD indexes a folder whose name starts with a dot (tried with 0.23.14), so the music desk writes `.mpdignore` holding `*` at the top of the quarantine folder before it moves anything in, and moves nothing if it cannot. A player drops a file taken out at its next update.

A file taken out of the video library has the stage `quarantined` in `files`. No stage reads that word. `filebort pending` and the status file's recent titles do not know it yet and can still list such a file.

Tried in the workspace: the Haskell with GHC 9.4.7 (zero warnings, 451 examples), both desks against PostgreSQL 16 with real files and kid3-cli 3.9.5, the page in headless Chrome doing a batch genre edit with undo, marks, a quarantine and a restore, and the modules evaluated against nixos-unstable for both halves, each half alone and the desk off.

Not tried: `nix build .#filebort-desk` itself, the units on a machine (nginx, sandboxes, the firewall rule), kid3 as nixpkgs builds it, `/v1/assign` against TMDB, an Android TV, a library of real size.

### The second pass, 2026-12-31 evening

Harry used it for a day. What he reported, and what was done:

- The tag boxes lost the cursor while he typed. Cause, reproduced in headless Chrome: a batch being written redrew the whole side panel every 700 ms and, when done, reloaded the list with nothing chosen. The boxes are now redrawn only when the selection changes (`choose` in `Desk.Model` is the one function that changes it), the batch has its own part of the page, and a finished batch reloads the list keeping what is chosen and typed. Rule `PageKeepsTheCursor`.
- No way to assign an episode by hand. Now `filebort tv-assign FILE SHOW SEASON EPISODE[,EPISODE]` (`Stages.assignEpisode`), the desk's `/v1/assign-episode`, and `/v1/assign-show`, which takes a show and files and reads each file's season and episode from its name with the resolver's own code (`Stages.assignShow`). Both refuse a file that is not waiting (`Stages.waiting`), and both ask TMDB once more when the kept season lacks the episode (`Store.forgetSeason`).
- TMDB searched from the page: `/v1/search` by title or IMDB id (`VideoDesk.searchRows`), `/v1/season`.
- Stills: `/v1/still/ID/N` and `/big`, ffmpeg with the seek before the input, two at a time, kept by the browser for a day. The unit gets `FILEBORT_FFMPEG`.
- One file shown whole: `/v1/file`, and in the page `detailOf` in `Desk.View`. A movie's card and an episode's row now open the file; the small round control on each chooses it for marking several at once. Under Review, unplaced movies and the new list of unplaced episodes open the same view.

Moved: the TMDB number box that was under Review is now inside the file's own view.

### The third pass, 2026-12-31 19:00

Harry had a mini series that TMDB holds as one movie. Its three files came in by the TV queue, so the renamer read them as episodes and the desk refused his movie id.

- A waiting file's kind is now the person's to say (rule `KindIsThePersonsToSay`). `Stages.waiting` no longer asks the kind. `Stages.sayMovie` and `Stages.assignEpisode` call `Stages.requeue`, which moves the file and the files beside it that carry its name to the other queue by a rename, and `Store.movedQueue` moves its row and its probe cache with it. Then `Store.sayMovie` or `Store.sayEpisode` sets `media_kind`, removes the other kind's matches and writes the manual match.
- The file has to move. Tried with the real stages: with only the match written, `movie-rename` said "SKIP: outside root" for files lying in the TV queue. Each rename stage takes only what is under its own queue.
- In the page the file's view asks "A movie" or "An episode of a show" (`SayKind`, `Detail.as`), and searches TMDB for that kind.
- Several files said to be one movie each get a folder of their own ending in their checksum. Nothing names them part 1, 2, 3: the naming format has no part.
- `filebort movie-assign` on the command line is unchanged: it writes the match, does not check that the file is waiting, and does not move it. `filebort tv-assign` goes through `assignEpisode` and so does move a movie-queue file.
- Stills are now the first keyframe at or after the point, 240 wide, with keyframes only decoded; `/big` is the file's own width up to 1920. After the last keyframe the frame at the point is decoded instead. `VideoDesk.stillArgs` says why.

Not done in that pass, and asked for: anything in nixtune (the heart and flag, and the playback position and lyrics drift Harry reported); windowed lists in the desk's page, which is how nixtune's page stays fast (`sliceFor` and the spacer rows in its `Library.purs`); sending a library file back through the renamer after its match is said again (rule `MatchSaidOfALibraryFile` says why it is refused today).

### The fourth pass, 2026-12-31 19:38

- Any file can be said again, not only a waiting one (rule `AnyFileCanBeSaidAgain`). `Stages.placeable` replaces `waiting` and refuses only a missing file. `Stages.requeue` takes the file's stage: a waiting file takes every file beside it that carries its name, a file from the library, the buffer or quarantine takes its subtitles only, and `Store.movedQueue` makes the row waiting at the new path. `VideoDesk.sentBack` and `leftBehind` then move what the file left (its NFO and pictures, or its whole folder when that was the movie's own) to quarantine.
- A held file's row now says where it is (`PathIsWhereTheFileIs`): `takeOut` writes the held path, `putBack` the old one, and `prepare` puts right rows held before. `desk_quarantined` has a fourth state, `requeued`.
- `/v1/assign-show` keeps the show as `files.hint_show_tmdb_id` on every file it is given (`Store.sayShow`), whether or not the episode can be read. `/v1/pending-episodes` returns the hint and the show's name.
- `/v1/search` takes `tmdb N`. In the page a number alone in the search box is a TMDB number.
- Tags are written to `.ape` and `.wv`. An `.ape` file's audio id changes with its tags, because ffmpeg counts the tag at the end of the file into the last packet, so `TagEdit` falls back to comparing the decoded sound after checking the file still has the catalog's id; marks follow to the new id and an undo asks by the current id.
- The page has a console (`State.log`, `noted`, the `.console` panel), files can be chosen under Review, and held files open to be identified.

Asked for in that message and not built: editing which copies of a movie Kodi shows together as versions. `Filebort.Versions` and the `movie-versions` and `movie-nfo` stages make those for files the renamer named; nothing in the desk reads or writes them, and a copy from before the renamer is not in its table. Read `src/Filebort/Versions.hs` and `Library.hs` first.

### The fifth pass, 2027-01-01

Harry: the page felt sluggish and looked bad on his phone; take nixtune's lists as the model.

- The three columns, the track list and the card lists draw only what is in view (rule `PageDrawsOnlyWhatIsSeen`). `Desk.Model.windowFor` is nixtune's `sliceFor` with the row height left to the stylesheet: it works from how far the list is scrolled as a share of its height. `Desk.View.windowOf` draws the window between two spacers whose height is a multiple of the list's `--pitch`. Cards are held twelve to a group and windowed by groups; `desk.css` works a group's height out from the list's width.
- More tracks and movies come by scrolling (`Scrolled` in the model). There is no "Show more" button.
- A column is redrawn only when its values change (`column` in the model), and a chosen value changes class through `rev.sel`.
- Find searches 350 ms after the last letter (`TypeQ`, `Paused`). The Find button is gone; Enter still searches at once.
- `Desk.View.keepFocus` gives a redrawn row its focus back, through Deku's `Self` attribute and a zero timeout. The key of the focused row is a `Ref` made in `Main`, outside the state.
- The page is a shell as tall as the screen; on a narrow screen the columns are swiped between, a track is two lines, and what is chosen is a sheet at the foot (rule `PageFitsAPhone`).
- The desks' database sessions have JIT off (`Marks.prepare`). That alone took a page of movies from 0.43 s to 0.02 s.

### The sixth pass, 2027-01-01: the renamer

Harry asked for four things and for manuals: read `1x03` and every other common form of an episode's name; go back through the movie and TV libraries for subtitles that are there and correct; find movies whose length differs from the expected one, with multi-part movies in mind, as a dry run that only gives the database correct data first; and whether the naming schemes are configurable.

- **Episode names** (`Filebort.Episode`: `refOf`, `looseEpisode`; rules `EpisodeForms`, `EpisodeWithoutSeason`, `SortSeesARun`). `1x03` was already read between dots or spaces and was not read in brackets. Of 70 forms tried, 28 were read before and 62 are now. A name with an episode and no season ("Show - 03", "Part 3", "3of6") is that episode of the show's one season, and waits with a `tv-assign` command said when the show has several (`Resolve.SeasonUnknown`). `Tmdb.Series` has the show's season numbers for that. The sorter takes three or more files numbered under one title for TV.
- **Subtitles** (`Filebort.SubCheck`, pure; `Filebort.SubAudit`; rules `SubtitleRead`, `SubtitleAudit`, `SubtitleFetch`). `filebort subs-audit` writes the table `subtitle_audit` and no file. `filebort subs-fetch` asks subdl for what is missing, movies and episodes, and reads each file against the video before keeping it. The rename stage and `movie-subs` now check the same way and no longer fetch a language the video carries inside. subdl saying no is said with its reason; uniDork's reader took it for "not found".
- **Runtimes** (`Filebort.Runtimes`; rule `RuntimeAudit`). `filebort movie-runtimes` writes the table `runtime_audit` and nothing else.
- **`files.source_name`**: the name a file was downloaded under, kept from now on. `original_name` is written over by a rename and a move.
- **Naming schemes**: they are configurable and were before this pass. `services.filebort.video.movies.format` and `tv.format` (`FILEBORT_FORMAT_MOVIE`, `FILEBORT_FORMAT_TV`); blade sets neither, so it runs on the defaults, which are uniDork's. Music names are not configurable: `Nixtune.Catalog.Name` is the Picard script, in code.
- **`docs/MANUAL.md`** is new: how to use filebort, by task.

Found and NOT changed, because `movie-nfo` stamps what `movie-versions` decides into the NFOs Kodi reads, and Harry asked for the numbers first. They are in the spec under `Versions`:

1. The parts of a movie in two files are taken for two cuts.
2. A folder with two videos is known by its first.
3. `Versions.normalizedSeconds` multiplies a length by its frame rate over 23.976, so a copy at 29.97 frames a second is labelled "Extended Cut (150min)" beside a 120 minute copy of the same cut. Measured.
4. The cut a copy is named for is looked for in `original_name`, which the move has written over.

`filebort movie-runtimes` on blade says how many copies each of these touches. The fix is `Versions.analyze` taking lengths the way `Runtimes.compared` does, parts as one copy, and `source_name` for the cut's name.

Not tried: subdl itself (a stand-in answered from files), Harry's library, and a date-named daily show, which is not read at all.

### The seventh pass, 2027-01-01 07:12

Harry ran the sixth pass on blade and sent what it printed, with a failed genre edit from the desk and three asks: a way to edit a title's subtitles and artwork, a way to send a title back through the queue to pick up what uniDork left out, and that filebort sees the `.srt` that came with a video, ignores it and scrapes for one.

What blade's run showed is in `filebort.allium` under `RuntimeAudit`, `SubtitleAudit` and `SubtitleFetch`. In short: 7132 movie folders, 6221 fit, 31 parts, 317 short, 543 long, 0 named cuts, 41 fast copies; subtitles mostly missing for `es` and `th`; subdl answered and one subtitle was written; 44 episode files named `1-10 Title` were not read.

- **Genre edit** (`TagEdit.spare`, rule `EditLeavesOneValue` in the desk's spec): a FLAC holding GENRE twice could never read back as one value, because kid3 sets the first and leaves the rest. The extra values are taken out first.
- **`1-10 Title`** (`Episode.leadingPair`): read for a file in the TV queue, and by the sorter for three or more such files.
- **A download's own subtitles** (`LocalSubs.own`, `namedLang`, `harvestLocal`; rule `LocalSubtitles`): whose a subtitle is, and its language from its name or else its words. Before, an unlabelled `.srt` became `base.und.srt` and the language was fetched anyway, and a season's first episode took every episode's subtitles.
- **`loose`** is a fifth answer of the audit, and **`filebort subs-adopt`** renames those.
- **`filebort again FILE_ID...`** (`Stages.again`, `matchOf`; rule `Again`).
- **The desk** (`VideoDesk`: `/v1/file` now lists subtitles and pictures; `/v1/sub-name`, `/v1/sub-out`, `/v1/sub-fetch`, `/v1/art/ID/KIND`, `/v1/art-offers`, `/v1/art-set`, `/v1/again`; the page's `careOf`). `SubAudit.fetchOne` is the one place a subtitle is fetched and checked, for the run and for the desk.

`Versions` was not changed in this pass. It is in the eighth.

Not built, in the order I would take them: the heart and the flag on nixtune's own page (the music desk's `/v1/mark` is what it would call, through the room's nginx as the api is); the way back through the renamer for a library file whose match was wrong; windowed lists in the page; editing a movie's NFO; a label written into a file's tags.

### The eighth pass, 2027-01-01 10:25

Harry said "Go" to the Versions fix, and that scrolling in Movies and TV "CONSTANTLY jumps when I'm about to click on a title".

**The jump.** Found by reading `Desk.View.keepFocus`, then measured before anything was changed. A row that had the focus was given it again every time its list's window was drawn again, and a browser scrolls to what it gives the focus to. A title that had been opened and closed still held the focus's name, so the next scroll drew the window again and the list was thrown back to that title. Forty turns of the wheel after opening and closing a title in the middle of Movies: thrown back 13 times, ended 180 px from the start. TV the same. The track list had it too (6 times in thirty turns), after a track was chosen. Rules `ListMovesOnlyByTheHand`, `ShowsAreWhereTheyWereLeft` and `PicturesAreKeptByTheBrowser` in the desk's spec were written before the code.

- `keepFocus` gives a redrawn row the focus only when the focus is on nothing or on a list and the row is wholly in view. `focusNow` and `whollySeen` are the two questions it asks the browser; there is still no JavaScript of our own.
- A list scrolled while the focus is on nothing takes the focus itself (`scrolled`), so Page Down and the arrows go on scrolling after the focused row has left the page. Each list has `tabindex="-1"` for that.
- Closing a show used to bring the list of shows back near the show only by that same focus, and only among the first 96 shows. It is now kept on purpose: `State.left`, `resume`, `rowsAt`, and `startingAt` in the view.
- The desk answered every poster with `no-store` and every card is made again when the window moves: 482 picture requests for 9000 px of scrolling. A poster, and the 404 for one that is missing, may now be kept for ten minutes (`keepable 600`, `Api.absentFor`), and the page's poster addresses carry `?v=N`, where N goes up when a picture is set on the desk (`ArtDone`).

After: 0 throwbacks in Movies, TV and tracks at 1500 and 390 px; the list of shows back at exactly where it was; 164 pictures asked for once each and none on the way back up. 92 Model cases.

**Versions.** The four faults are fixed, rule `Versions` in `filebort.allium`, written first.

- `Runtimes.partSets` finds the parts of one copy (by length with a runtime, by name without, and named parts that do not add up are still one longer copy). `judgeGroup` uses it, so the audit and the versions agree. `Runtimes.seeFolder` is the one place a folder is looked at on disk, for both.
- `Versions.analyze` makes whole copies first, clusters them by the length they play for (`Runtimes.compared`, no frame-rate arithmetic), sets a named cut apart inside a cluster, and puts parts left over in "Incomplete (parts)". `normalizedSeconds` is gone.
- `Runtimes.withoutTitle` takes the movie's title out of a name before a cut or a part is looked for. The audit uses it too, so a few `cut` and `part` verdicts on blade may differ from the first run.
- The name is `files.source_name`, else `original_name`.
- `Library.videoOf` takes the first part by number, else the largest video. Only folders indexed from now on, or with `--force`.
- `movie-versions` says every stamp that changed and keeps it in the new table `version_changes`; `filebort version-changes` lists them.
- A movie's runtime for this stage is TMDB's, else its NFO's. Before it was TMDB's only.

533 examples, 0 failures. Tried through the real stage on the test library; what it printed is under `Versions` in the spec.

Not tried: blade. Not built: saying by hand which cut a copy is, which is the only way the 543 long copies on blade get a cut's name, since their downloaded names were written over before `source_name` existed.

## Where things are

- `README.md`, `LICENSE`: for someone who is not Harry.
- `flake.nix`, `default.nix`, `filebort.cabal`: the build.
- `app/FilebortMain.hs`: the verbs of both sides, the pipelines, the video settings.
- `src/Filebort/`: movies and TV. `Stages` (probe, resolve, rename, sweep, move), `Library` (index, versions, nfo), `Subdl`, `Art`, `Upkeep` (pending, status, backup, repath), `Recheck` (check-names), `Keys` (keys), `Database` and `Tables` (uniDork's schema and statements), `Tmdb`, `Fetch` (curl, with keys kept off the command line), and the pure parts: `Release`, `Episode`, `Naming`, `Format`, `Resolve`, `Versions`, `Index`, `Nfo`, `Xml`, `VideoFacts`, `LocalSubs`, `Plan`.
- `src/Nixtune/Catalog/`: music, 28 modules, a copy of nixtune's catalog under the names they have there. `Catalog` (the resident program and its stages), `Settings` (the flags), `Schema` (the tables), `Shelve`, `Name`, `Identify`, `Hear`, `Retag`, `Tidy` (putting new music away and naming it), `Verify`, `Ask`, `Print`, `Verdict` (checking a file's sound against its tags), `Analyse`, `Sound`, `Levels` (measuring), `Api` and `Report` (what a player and Prometheus read), `Machine`, `Pace` (how hard it works), and the tools: `Probe`, `Walk`, `Psql`, `Child`, `Json`, `Flac`, `Crc`, `Ascii`.
- `test/`: 533 examples. `AuditSpec.hs` is the sixth pass's: subtitles read and judged, the audit's answers, the runtime verdicts. `DeskSpec.hs` is the desk's: marks, edit requests, tag edits' pure parts, and where a quarantined video is held.
- `packages/filebort-desk/`: the desk's page (PureScript, Deku), with its own `default.nix`, `purs.nix`, `spago.yaml` and `spago.lock`.
- `nix/module/filebort.nix`: the one module. It imports `music.nix` (`services.filebort.music`), `video.nix` (`services.filebort.video`) and `desk.nix` (`services.filebort.desk`), holds `services.filebort.package`, and puts the one `filebort` command on the PATH.
- `.inference/filebort.allium`: the spec, the decisions, the plan, the test results. `.inference/filebort-music.allium`: the music half's spec. `.inference/filebort-desk.allium`: the desk's.
- Outside the repository: `flake.nix` and `hosts/blade.nix` for neoblade-config, both held until the tests are done, and `keys-to-blade.sh`.

## 2027-01-01, 13:37: movies named with their series first, and the empty Find box

Harry: `Wallace & Gromit꞉ A Matter of Loaf and Death (2008) (1080p BluRay x265 Ghost).mkv` and `Wallace & Gromit꞉ The Wrong Trousers (1993) (1080p BluRay x265 Ghost).mkv` were not placed, and the desk's TMDB search box was empty for them.

Found. (1) The desk: `/v1/file` and `/v1/pending` gave `files.hint_title`, which the movie side fills from an NFO only. So the Find box was empty and Review said "read as" with nothing after it for every movie without an NFO, and the search that runs by itself when a file is opened did not run. It had been so since the page was first made on 2026-12-31, against the spec's own rule PageShowsOneFile. (2) The resolver: both names were read correctly, title and year. TMDB's titles are `The Wrong Trousers` and `A Matter of Loaf and Death`, so each scored exactly 40 where 40 is needed. `A Close Shave (1995)` (1996 at TMDB) scored 30 and was rejected. The movie name reader had not changed since 2026-12-28.

NOT KNOWN: why blade had not placed the two he named. With TMDB's website's answers the old program places both at 40. blade's journal says which it was; the command was given to him.

Built. Rules SeriesBeforeTitle (`filebort.allium`) and NameIsRead (`filebort-desk.allium`), written first. `Release.hs`: `plainMarks`, `namesAfterSeries`, `readName`, `sameTitle`, `scoreMovies`; "&" is compared as "and". `Resolve.hs`: the whole title is asked for with plain marks, and the name alone when TMDB has nothing for the whole. `VideoDesk.hs`: `nameShown`. Because titles with a look-alike mark are asked for in new words, what `tmdb_search_cache` kept for the old words is not used for them.

Tried here on GHC 9.4.7: no warnings in program or tests, 543 tests, 0 failures, ten of them new. The old and new programs side by side on PostgreSQL 16 with real video files under these names and a stand-in for TMDB giving its website's titles and dates: old, every title and year empty in `/v1/pending` and `/v1/file`, scores 40, 40, 30; new, every title and year given, scores 50, 50, 40. NOT TRIED: his build; TMDB's API itself (the workspace cannot reach it; its website was read instead); the page in a browser; blade.

Seen and not changed: `Plan.movieHint` reads every NFO in a video's folder, so one stray movie NFO lying directly in the movie queue speaks for every loose video there. And a search TMDB answered with nothing, or a failure uniDork recorded, is kept for ever and not asked again.

## 2027-01-01, 15:52: columns that hold several choices, whole lists, and throwing away

Harry: he still could not select several items in a column (every spelling of Rap into Rap, anything with hip-hop in its name into Hip Hop); the music could not be filtered as in nixtune; a shift click on tracks selected the page's text; and junk files, samples that got renamed ("Blade runner is not 5 minutes long"), could only be marked wrong, with the desk then waiting for a name he never means to give. "Take influence from Nixtune." He said to start from his latest commit, `f001431`, and this does.

Read first: nixtune's `Browse.purs`, `Browsing.purs` and `Library.purs` at `a13403e`. Its column is a selection and an anchor; a plain click replaces, ctrl or cmd toggles, shift takes a run; a choice in one column is that column's alone. The desk's column held one value or none, and a choice in one reset the columns to its right. The api already passed several values of one name; only the page could not say them. Rules written before code: `ColumnsHoldSeveralChoices`, `ColumnIsSearched`, `WholeListIsChosen`, `BatchSaysHowFarItIs`, `ChoosingSelectsNoText`, `FileIsThrownAway` (desk spec), `Trash` and `TooShortToBeTheMovie` (`filebort.allium`).

- **Columns** (`Desk.Model`: `Sel`, `Pick`, `PickAlso`, `PickTo`, `PickShown`, `TypeCol`, `ClearCol`, `shownIn`, `colSaid`, `chosenRow`; `Desk.View.column`). Several choices, nixtune's clicks, a box at each value's left for a hand with no ctrl, a search box for each column, "Choose these N", a count and a clear in the head. CHANGED: a choice in a column no longer clears the columns to its right.
- **One narrowing rule** (`Api.narrowingOf`, `narrows`): `/v1/values`, `/v1/query` and the desk's whole-list edit all use it. New in it: values of a tag and `without` of the same tag together are either.
- **A whole list** (`Desk.askEditAll`, `readEditSets`, `maxEditAll` = 20,000; the page's `everything`, `EverySheet`, `WriteAll`). "All N" and ctrl with A choose the list by what narrows it; the desk finds the files. Asked first. Refused with nothing narrowing it.
- **A batch in brief, and Stop** (`/v1/edits` with `brief 1`, `/v1/stop`).
- **No text selected** by a shift click (stylesheet, and `noTextTaken`).
- **Throw away** (`VideoDesk.discard`, `/v1/discard`, `/v1/discarded`, table `desk_discarded` in `Tables.discardedDdl`; the page's `AskDiscard`, `ThrowSheet`). To `.trash` inside the quarantine folder, out of the database. Buttons: a file's view, a wrong mark, a held file, a file waiting under Review, and the chosen cards of Movies and TV.
- **`filebort trash [--empty] [--older-than=DAYS]`** (`Upkeep.trash`, `inTrash`): the one place a video is deleted.
- **A file under a fifth of its movie's runtime is not matched by name** (`Resolve.tooShortFor`, `MovieTooShort`).

Tried here: GHC 9.4.7, no warnings in program or tests, 553 examples, 0 failures; 130 Model cases with purs 0.15.16 from the locked packages. What was tried in a browser and against real files is under each rule in the specs. The scroll measures of the eighth pass were run again and still read 0.

NOT TRIED: his build, his newer GHC, blade, a real phone or television.

Not built: throwing away a music file; emptying the trash from the page (on purpose: the page never deletes); saying a copy's cut by hand, which the eighth pass named as next.

Seen and not changed: the music desk has one worker, so a batch of thousands holds up the batches asked after it until it is done or stopped. And this file is in `.inference/`: the assistant's earlier deliveries named `~/git/filebort/HANDOFF.md`, which was wrong.

## 2027-01-01, 18:00: the assistant's files replaced work that was not committed, and what was rebuilt

The 15:52 delivery was made from `f001431`, the newest commit on GitHub. Harry's working tree held later work that was not committed. Twenty whole files were moved over it, and his build then failed: `test/PlanSpec.hs` (his, not replaced) tests `speaksFor` and a two-argument `movieHint`, which had been in his `Plan.hs`. He committed the tree as it stood, `8503cae` "latest with errors", and this pass starts from it.

What of his survived, because those files were not among the twenty: `Tmdb.hs` (`Keep`, `runKeep`, `deskKeep`, `askAgain`), `Database.hs` (`rehintMovie`, `cachedWith`, and searches that age), `test/PlanSpec.hs`.

What was rebuilt by the assistant from those and from his tests, and is NOT his code: `Plan.speaksFor`, `Plan.movieHint` taking the queue's folder, the call of `rehintMovie` after each movie probe (`Stages.movieFiles`), and the desk's two TMDB searches going through `cachedWith deskKeep` (`VideoDesk`). Rules `NfoSpeaksForItsOwn` and `SearchIsAskedAgain` in `filebort.allium` are written from his code and tests; the rule text he had written is gone with his files.

NOT KNOWN: what else he had changed in the twenty files. Nothing in `8503cae` shows it. A copy may be in the Nix store from a local build made before the files were moved (`find /nix/store -maxdepth 4 -name Plan.hs -exec grep -l speaksFor {} +`).

Tried here: GHC 9.4.7, no warnings, 556 examples, 0 failures, his three new ones among them. The real probe stage on the test library with a `movie.nfo` lying loose in the movie queue beside two loose videos, one of which had been given its id before: "1 waiting file(s) were given the hint their NFOs give now", both files with no hint after, and a second run changed nothing. NOT TRIED: his build, blade.

The lesson is in the standing rules below: before whole files are moved into this repository, `git status` has to be clean or the files named in it have to be ones the delivery does not carry.

## Standing rules for whoever works on this next

- Never commit, push or write in any of Harry's repositories. Deliver files to him.
- Whole files replace what is there. Before a delivery is moved in, `git -C ~/git/filebort status --short` is run and read: a file it lists that the delivery also carries holds work the delivery would replace, and that work is committed and pushed first so the delivery can be made from it. The delivery's first command is that check.
- No key on a command line, in the journal or in the database. Verification commands must print no secret.
- Commands are for fish, labelled by machine, in order, with no wildcards, loops, shell variables or nested quoting, and with no program assumed to be installed.
- Code is delivered as file cards, one batch per destination folder, with the file-to-folder list in the message. Allium and markdown go as files.
- Every delivery says how to build and run it, what moved or went away, and what was and was not tested; the spec is updated in the same reply.
- No warnings in a build, and "no warnings" is only said of the compiler it was built with. No two source files with one name.
- When Harry asks for something to be built, it is built in that reply. It is not put into a later step of a plan.
