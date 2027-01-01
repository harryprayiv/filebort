# filebort: how to use it

This is the operator's manual. It says what filebort does by itself, how to look at what it did, and what to type when it needs a person. It was written from the code on 2027-01-01. Where this file and the code disagree, the code is right and this file needs fixing.

Every command here is for **blade**, where both halves run. `filebort` on blade is a wrapper that has to be run with `sudo`: it starts the real program under the account that owns the database, with the service's own settings and keys. No command here prints a key.

## 1. What runs, and when

filebort is one program with two halves. They share nothing but the binary.

| Half | What it keeps | Unit on blade | Database |
| --- | --- | --- | --- |
| Video | movies and TV: matched to TMDB, renamed, given NFOs, subtitles and artwork for Kodi, moved into the library | `filebort-video.service`, a one-shot started by `filebort-video.timer` and by Transmission when a download finishes | `filebort` |
| Music | the music library as a catalog: every file probed, checked against its tags, analysed; new music named and put away | `filebort-music.service`, always running | `filebort-music` |

Three more units answer over HTTP and never touch a file by themselves: `filebort-music-api` (the read-only catalog nixtune's page asks), `filebort-music-desk` and `filebort-video-desk` (the two back ends of the desk page). nginx serves the desk page at `http://blade.lan:8610/`.

The video run is started at 00:00, 03:00, 04:00, 06:00, 09:00, 12:00, 15:00, 18:00 and 21:00, and again each time Transmission finishes a download. It is `filebort all --apply`.

## 2. What happens to a download

1. Transmission finishes into `/srv/torrents/Complete`.
2. **sort** judges each download whole. Mostly audio by bytes: music, to the music queue. Otherwise video. Video is TV when a file has a season and episode in its name, sits in a season folder, or when three or more files are numbered under one title ("Show - 01", "Show - 02", "Show - 03"). Otherwise it is a movie. Under 50 MB of video it is neither and stays where it landed.
3. A movie goes to the movie queue, `/srv/video/_Unsorted/torrents/Complete/renameQue/Movies`. TV goes to `.../renameQue/Episodic`.
4. **probe** reads every video in the queue: checksum, length, codecs. **resolve** finds which TMDB movie or episode it is. **rename** moves it into the buffer, `.../AMC/Movies` or `.../AMC/Episodic`, under its new name, with its NFO and its subtitles. **move** takes the buffer into the library, `/srv/video/_Movies` or `/srv/video/_Episodic`.
5. For movies, **index** records the library folder, **versions** sorts the copies of one movie into cuts and qualities, **nfo** stamps those into each `movie.nfo` for Kodi, and **artwork** fetches pictures.

A file that resolve cannot place stays in its queue. Nothing is deleted, and it is tried again at every run. Section 5 is about those.

## 3. Looking at what it did

**blade**

```
sudo filebort status
```

Counts of files by stage (`staging` is the queue, `buffer`, `library`, `missing`), movies, shows, and the backups.

```
sudo filebort pending
```

The movie files resolve could not place, each with its file id and what TMDB offered.

```
journalctl -u filebort-video.service -n 200 --no-pager
```

The last run, stage by stage. Each stage starts with a line `==> movies resolve` or `==> tv rename`. The lines worth searching for are `SKIP`, `AMBIGUOUS`, `no SxxEyy`, `no show match` and `WARN`.

```
systemctl list-timers filebort-video.timer --no-pager
```

When the next run is.

The desk page, `http://blade.lan:8610/`, shows both libraries, the queues under Review, and a console of what it was told. Grafana's Library dashboard on blade has the counts and the titles recently named.

## 4. Running a stage by hand, and dry runs

Every pipeline can be listed, rehearsed or run:

**blade**

```
sudo filebort all --list
```

```
sudo filebort movies --dry-run
```

```
sudo filebort tv --dry-run --only=probe,resolve
```

```
sudo filebort all --apply
```

`--dry-run` runs every stage and writes the database, and no stage creates, moves or deletes a file. The stages that write files are marked `!` in `--list`. `--only=`, `--skip=`, `--from=` and `--to=` take stage names: `probe resolve rename sweep subs move index versions nfo artwork artscan` for movies, `probe resolve rename sweep move artwork artscan` for TV.

To start the scheduled run now, as the timer would:

```
sudo systemctl start filebort-video.service
```

To see what a rename would do with a folder of files that is not a queue, with no database at all, use `filebort plan`. Run `filebort` with no arguments for its flags.

## 5. When a file is not placed

### A movie

A file that runs for less than a fifth of the movie its name says is not matched by its name. The run says `TOO SHORT to be tmdb:78 Blade Runner: 5 min against 117`, and the file is under Review with the movie offered, to be said by hand or thrown away. This is what keeps a sample out of the library.

`sudo filebort pending` lists it with a file id and candidates. If you know the TMDB id:

**blade**

```
sudo filebort movie-assign FILE_ID TMDB_ID
```

`FILE_ID` and `TMDB_ID` are placeholders for two numbers: the first from `pending`, the second from the movie's page address on themoviedb.org. The next run renames it. On the desk the same thing is the file's view under Review: look at the stills, search TMDB by title, by TMDB number or by an IMDb id (`tt...`), and choose.

Why a movie is not placed: its name has no year and there is no NFO beside it; TMDB has nothing of that title and year; or two candidates score the same.

**Which NFO names which video.** An NFO with the same name as a video (`Twins.1988.nfo` beside `Twins.1988.mkv`, in any case of letters) names that video and no other. An NFO named for none of the videos in its folder (`movie.nfo`) names every video in that folder. The one exception is the queue's own top folder: the videos lying loose there are different downloads, so an NFO there that is named for none of them names nobody. To name one loose video with an NFO, give the NFO that video's name or put both in a folder of their own. A file that waits with no match is given the hint its NFOs give now at every probe, so an NFO you add, rename or take away counts at the next run.

**How long a TMDB answer is believed.** A search that found nothing, or failed, is kept for a day and then asked again at the next run. A search that found something is kept for thirty days. On the desk a search that found nothing or failed is asked again every time, and one that found something after a day. So a movie TMDB did not have last week is found by a later run without anything being done by hand. When TMDB cannot be reached, a kept answer is still used.

A movie named with its series first, `Wallace & Gromit: The Wrong Trousers (1993)`, is matched to TMDB's `The Wrong Trousers`. If TMDB has nothing for the whole name, the part after the colon or dash is searched alone. That answer is taken only when title, year and running time all agree; otherwise it is offered under Review.

### An episode

The journal's `tv resolve` stage says why, one line per file:

| Line | What it means | What to do |
| --- | --- | --- |
| `no SxxEyy in "NAME"` | the name has no episode in any form filebort reads | say the episode, below |
| `no show title` | nothing before the episode marker and no show folder | say the episode |
| `no show match: ...` | TMDB's search found no single show of that title | say the episode, or put a `{tmdb-N}` tag in the folder's name |
| `the name gives episode 3 and no season, and the show has 2 seasons` | the number alone does not say which season | say the episode; the line ends with the command, with `SEASON` left to fill in |
| `tv:N S2 has no episode 14` | TMDB's season has no such episode | the file is numbered another way (absolute numbering, a double episode) |

**blade**

```
sudo filebort tv-assign FILE_ID TMDB_SHOW_ID SEASON EPISODE
```

All four are placeholders for numbers. A file holding two episodes takes `3,4` as its episode. Season 0 is the specials. On the desk, select several files of one show under Review and say the show once: each file then only needs its episode read from its name.

### The names filebort reads as an episode

With a season: `S01E03`, `s01e03`, `S1E3`, `S01.E03`, `S01 E03`, `S01_E03`, `S01-E03`, `S01EP03`, `S01 Ep 03`, `Se01.Ep03`, `1x03`, `01x03`, `1x003`, `Season 1 Episode 3`, `Season1.Episode3`, `Series 2 Episode 1`, `S2 - 03`, and all of these in brackets: `[1x03]`, `(S01E03)`. Two episodes in one file: `S01E03E04`, `S01E03-E04`, `S01E03-04`, `S01E03+E04`, `S01E03&E04`, `1x03-04`, `1x03x04`, `1x03-1x04`. A version suffix is dropped: `S01E03v2`. The French, German, Italian and Spanish words work too: `Saison 1 Episode 3`, `Staffel 1 Folge 3`, `Stagione 1 Episodio 3`, `Temporada 1 Capitulo 3`.

With a season from the folder (`Season 4/`, `S6 .../`): `401`, `Ep 5`, `1of6`, a leading number.

A name that begins with its season and episode and a dash between: `1-10 Dickens of a Christmas`, `2-03 A Friend in Deed`. The show comes from the folder the files are in. If they lie loose in the queue with no show folder, select them under Review on the desk and say the show once.

With no season anywhere: `Show - 03`, `[Group] Show - 03v2 [1080p]`, `Show E03`, `Show Ep03`, `Show Episode 3`, `Show Part 3`, `Show 3of6`, `Show (3 of 6)`. These are renamed when TMDB's show has exactly one season. When it has several, the file waits and the journal says so.

Not read: `Show.103.Title` with no season folder, `Show.1.03.Title`, `Show 1-03` in the middle of a name, and a date, `Show.2024.03.15`. A daily show named by date has to be assigned by hand for now.

### A title that is placed and was never finished

A movie or an episode that uniDork placed, or that was in the library before either program, can be sent through the renamer again as what it already is:

**blade**

```
sudo filebort again FILE_ID
```

`FILE_ID` is a placeholder for the file's number, which is in the address of its view on the desk and in `sudo filebort pending`. Several numbers can be given. The file goes back to its queue with its match kept. The next run names it by the formats in force, writes its NFO, takes its subtitles along, fetches the ones it lacks, moves it back to the library and fetches its pictures. What it left behind, its old NFO, pictures and folder, goes to the quarantine folder. On the desk this is "Send it through the renamer again" in the file's view.

### A file that is in the wrong kind

A mini series sorted as TV that TMDB lists as a movie, or the other way round: open the file on the desk and say what it is as the other kind. The file is moved to the other queue with your answer as its match.

## 6. The names files are given

The names are formats with tokens. They are settings, not code. blade sets neither, so it runs on the defaults, which are the two strings uniDork shipped with:

```
movies:  {ny} [{gigabytes}.{vf}.{vc}.{bitdepth}b.{minutes}min] ~{crc32}/{ny} [{vc}_{bitdepth}b_{resolution}_{mbps}_{ac}-{channels}] ~{crc32}
tv:      {ny}/Season {s00}/{n} - S{s00}E{e00} - {t} [{vc}_{bitdepth}b_{resolution}_{mbps}_{ac}-{channels}] ~{crc32}
```

A movie format is `folder/file`. A TV format is `show folder/season folder/file`, exactly two slashes.

| Token | Gives | Example |
| --- | --- | --- |
| `{n}` | title, made safe for a file name | `The Matrix` |
| `{y}` | year | `1999` |
| `{ny}` | title and year | `The Matrix (1999)` |
| `{gigabytes}` | size | `8.0 GB` |
| `{minutes}` | length in minutes | `136` |
| `{crc32}` | checksum of the whole file | `ABCD1234` |
| `{vf}` | resolution class | `1080p` |
| `{vc}` | video codec | `x265` |
| `{bitdepth}` | bit depth | `10` |
| `{resolution}` | width by height | `1920x1080` |
| `{mbps}` | bit rate | `5.8 Mbps` |
| `{ac}` | audio codec of the first track | `EAC3` |
| `{channels}` | audio channels | `5.1` |
| `{s}` `{s00}` | season, plain and two digits (TV) | `2`, `02` |
| `{e00}` | episode or episodes, two digits (TV) | `03`, `03E04` |
| `{t}` | episode title or titles (TV) | `Who Is Alive` |

A token nobody knows renders as nothing.

To change a format, set it in `~/neoblade-config/hosts/blade.nix`, inside the `services.filebort.video` block:

```nix
movies.format = "{ny} [{vf}.{vc}] ~{crc32}/{ny} [{vf}] ~{crc32}";
tv.format = "{ny}/Season {s00}/{n} - S{s00}E{e00} - {t} ~{crc32}";
```

Three things to know before changing one:

- A new format names new files. It does not rename what is already in the library.
- Keep `~{crc32}` in the movie folder's name. The index reads a folder's identity from `~` and eight hex digits at its end, and passes over a folder without it.
- `sudo filebort check-names --show=20` works out the name of every file already renamed and sets it beside the name it was given, writing nothing. Run it after a change to see what the new format does to real titles, and run it now to see whether the defaults reproduce the names uniDork gave your library.

Music names are not configurable. They are your Picard script and `music.sh`, ported into `Nixtune.Catalog.Name`: `AlbumArtist/Album (Year)/NN [Artist_Album] Title ~uid_~CRC32.ext`.

## 7. Subtitles

Languages come from `services.filebort.video.subtitles.languages`. blade has `en`, `es`, `th`.

**What happens by itself.** When a video is renamed, its own subtitle files go with it. A subtitle is the video's own when the video is alone in its folder, when the subtitle's name begins with the video's, when it is in a `Subs` folder under the video's name, or when its name has the video's season and episode. Its language is what its name says (`Movie.en.srt`, `Subs/2_English.srt`), and when the name says nothing, what its words say. It is moved beside the video as `name.LANG.ext`. A subtitle of a language you do not want is left where it was.

For a movie, each wanted language that is then neither beside the video nor inside it as a stream is asked of subdl. Up to three of subdl's files are read against the video and the first with nothing wrong is saved. The `subs` stage does the same for movies waiting in the buffer. TV episodes take along what the download brought and are not fetched for during a run.

**Going back through the library.** Two commands, run by hand.

**blade**

```
sudo filebort subs-audit
```

Looks at every movie and episode in the library and writes no file. For each wanted language of each video it records one of four answers in the table `subtitle_audit`:

| Answer | Meaning |
| --- | --- |
| `inside` | the video carries a subtitle stream tagged with the language |
| `beside` | a file `name.LANG.*` is beside it and nothing was found wrong with it |
| `loose` | a good subtitle of the language is in the folder where a player will not find it: in a `Subs` folder, under another name, or named `name.und.srt` or `name.srt` with words of the language |
| `wrong` | one is named for the language and is wrong, with why |
| `missing` | none of these |

Wrong means one of: fewer than 20 lines; its last line ends more than 90 seconds after the video does (it is for a longer cut); its last line ends more than a quarter of the video before the end (it is for a shorter cut, or for part one of two); its words are another language than its name says. The language is told by script for Thai, Japanese, Korean, Chinese, Russian, Greek, Hebrew, Arabic and Hindi, and by the commonest short words for English, Spanish, French, German, Italian, Portuguese and Dutch. Picture subtitles (`.sub` with `.idx`, `.sup`) are counted as present and not read.

What the audit cannot tell: whether the lines are in time with the speech. A subtitle one second late throughout passes.

```
sudo filebort subs-audit --show=200
```

The same, listing the first 200 that are wrong or missing instead of 20.

```
sudo filebort subs-adopt --dry-run
```

Lists each loose subtitle and the name it would get, and renames nothing.

```
sudo filebort subs-adopt
```

Renames each loose subtitle to `name.LANG.ext` beside its video. A name that is taken is left. Run this before fetching: subdl is not asked for a language that is loose.

```
sudo filebort subs-fetch --dry-run
```

Says which titles subdl would be asked about and asks nothing.

```
sudo filebort subs-fetch --limit=50
```

Asks subdl for what the audit calls missing, 50 files a run. Each file subdl offers is read against the video before it is kept, so a subtitle for another cut is not written. A language that was asked for and not had is left alone for thirty days, so the next run moves on through the library. If subdl refuses (a bad key, the day's allowance spent) the run says so with subdl's reason and stops.

```
sudo filebort subs-fetch --limit=50 --replace-wrong
```

Also replaces the ones the audit calls wrong. The wrong file is renamed with `.wrong` after its name, once a good one is in hand. Kodi ignores it. Delete the `.wrong` files when you are satisfied.

Run `subs-audit` again after fetching to see the new counts. To count the table directly:

```
sudo -u filebort psql -d filebort -c "select state, count(*) from subtitle_audit group by state order by state"
```

The first run on blade, on 2027-01-01, asked subdl about five movies and wrote one Spanish subtitle, so the movie request works against subdl itself. The request for an episode has not been tried against subdl yet.

## 8. Lengths, cuts and versions

**blade**

```
sudo filebort movie-runtimes
```

Sets every movie folder in the library against TMDB's runtime and writes only the table `runtime_audit`. No file, NFO, edition or version is touched. Each folder gets a verdict:

| Verdict | Meaning |
| --- | --- |
| `fits` | within four minutes, or three percent for a long film |
| `cut` | outside that, and its downloaded name says which cut (Director's, Extended, Unrated, Theatrical, Ultimate, Final Cut, Remastered, IMAX) |
| `part` | one file of a movie in several: short copies of one movie, of one resolution and codec, that together fit; or a file named `cd1`, `part 2` whose other parts are not there |
| `short` | shorter with nothing to say why; under 60 percent is flagged as maybe a part, a sample or another title |
| `long` | longer with nothing to say why |
| `unknown` | TMDB has no runtime, the file has no probe, or the folder has no TMDB id |

A copy at 25 frames a second is tried both as it plays and slowed to film speed, since a film on a PAL disc runs four percent fast. A folder with more than one video is said; when its videos are named as parts they are measured and counted together.

```
sudo filebort movie-runtimes --show=300
```

Lists the first 300 that do not fit instead of 30.

```
sudo -u filebort psql -d filebort -c "select verdict, count(*) from runtime_audit group by verdict order by verdict"
```

TMDB gives one runtime for a movie. It has no list of a movie's cuts with their lengths, so the only cuts filebort knows are the ones your own copies and their names show.

**Versions.** `movie-versions` sorts the copies of one movie into editions (cuts) and versions (the same cut in different quality), and `movie-nfo` writes that into each `movie.nfo` so Kodi shows them together. It only looks at movies with more than one library folder.

How it decides, since 2027-01-01:

- **Whole copies first.** A folder is one copy. A folder holding `cd1` and `cd2` is one copy as long as both together. Folders that are the halves of one movie are one copy together: they are found by their lengths (each too short, same resolution and codec, together fitting the runtime), or by their names when no runtime is known.
- **Length is the length it plays for.** A copy at 25 frames a second is taken slowed to film speed only when that is nearer the runtime. No other frame rate changes anything.
- **Cuts.** Copies within 1.5 percent of one another in length are the same cut. The one nearest the runtime is the standard. A copy whose downloaded name says a cut (Director's, Extended, Unrated, Theatrical, Ultimate, Final Cut, Remastered, IMAX) is an edition of that name; the movie's own title is taken out of the name first. A cut with no name is labelled by its length: `Standard Cut (120min)`, `Extended Cut (196min)`, `Alternate Cut (133min)`.
- **Parts.** The parts of one copy are versions of their copy's cut, labelled `Part 1 of 2` or, when their names do not number them, `One of 2 parts`. A part whose other half is not in the library goes under `Incomplete (parts)`.
- **The default** is the best copy of the standard cut. A copy in one file wins over parts of the same quality.

The runtime is TMDB's, and the NFO's when TMDB has none.

**blade**

```
sudo filebort movie-versions
sudo filebort movie-nfo --dry-run
sudo filebort version-changes
```

The first works the versions out again and writes only the database. It lists every folder whose stamp is no longer what it was, as `"old" -> "new"`, the first 30 (`--show=N` for more), and keeps every one of them. The second lists the `movie.nfo` files that would be written and writes none. The third lists the latest changes kept (40, or `--show=N`), so a change made by a scheduled run can still be read afterwards.

The scheduled run does `versions` and `nfo` by itself. A `movie.nfo` is written only when its stamp changes.

A file renamed before 2027-01-01 has no downloaded name on record, so its cut can only be told by its length. That is why a long copy of Apocalypse Now shows as `Extended Cut (196min)` and not as Redux.

## 9. Music

The music half runs all the time at a share of the machine (`cpu.percent`, 65 on blade while it is busy). Each pass it walks `/srv/music`, probes what is new, checks files against their tags, analyses recordings, and puts new music away.

**New music.** A download sorted as music lands in the music queue. Each file is identified, named from its tags by the Picard rule, moved to the renamed folder, and copied into the library with its checksum in its name. A file whose sound the library already holds is not copied. A file the check doubts is held back.

**blade**

```
sudo filebort music status
```

How many files are at each stage of the catalog.

```
sudo filebort music shelved
```

The new files that were not put into the library, each with why.

```
sudo filebort music suspects
```

The files a witness disagrees with: a length that does not match the recording its tags name, a fingerprint that says another recording.

```
sudo filebort music marks
```

What you marked wrong on the desk and have not dealt with.

```
sudo filebort music names --limit 50
```

Names every file from its tags and counts how many are called exactly that in the library. Writes nothing.

```
sudo filebort music tidy
```

Says which files in a folder marked `[HQ]` or the like are not in the folder their tags give, and with `--all` every such file in the library. With `--apply` it renames them there, logged, and `sudo filebort music untidy --log FILE --apply` puts them back. `FILE` is a placeholder for the log `tidy` names when it runs.

```
journalctl -u filebort-music.service -n 100 --no-pager
```

`filebort music` with no verb lists every verb and flag, and needs no `sudo`.

## 10. The desk

`http://blade.lan:8610/` from the house. Nobody signs in, so it answers only the address ranges `services.filebort.desk.allowFrom` lists.

- **Music**: genre, artist and album columns over the track list. Choose tracks and edit their tags in a batch. An edit writes the file, checks the sound is unchanged, renames the file if its tags now name another place, and updates the catalog. Each batch can be undone.
- **The columns.** A click on a value makes it the column's only choice. Ctrl or cmd with a click, or a click on the box at the value's left, adds it or takes it out. Shift with a click takes every value from the last one clicked. The All row, and the x in the column's head, let go of all of it. A choice in one column leaves the other columns' choices alone.
- **A column's own box** narrows what that column shows to the values holding what you type, and nothing else. "Choose these N" adds every value shown. So every genre with `hop` in its name is: type `hop` in the genre column's box, press "Choose these".
- **A whole list.** "All N" in the panel, or ctrl with A in the track list, chooses everything the list holds, not only the rows in the page. Type in a tag box and press Write: the page says what will be set in how many files under which choices, and writes nothing until you say yes. The music desk then works through them one file at a time, says how far it is, and can be stopped. At most 20,000 files at once, and never the whole library with nothing chosen. An empty box sets nothing.
- **Movies** and **TV**: the libraries as cards. Open a title for its facts, stills and marks. A list stays where you scrolled it: opening and closing a title does not move it, and closing a show brings the list of shows back to where it was.
- **Review**: the queues and what is held. Identify a file by TMDB search, TMDB number or IMDb id; say the show for several files at once; switch a file between movie and TV.
- Any item can be favorited, labelled, or marked wrong with a note.
- **A file's view** lists its subtitles: the streams inside it and its own files, each with its language and whether a player finds it. A file can be named for a language, put aside (renamed with `.wrong`), and subdl can be asked for a language on the spot.
- The same view shows the title's poster, fanart and logo. "Change the poster" lists TMDB's pictures of that kind, and choosing one fetches it. The picture that was there is moved into `.filebort-art` in the same folder.
- **Send it through the renamer again** is there for any file that is not waiting in a queue.
- **Throw away** is for junk: a sample, a file that is not what it says. It is on a file's own view, on a wrong mark, on a held file and on a file waiting under Review, and for the cards chosen in Movies and TV. The page says what would go first. The file, with what carries its name, or its whole folder when it is a movie alone in one, goes to `.trash` inside the quarantine folder, and the file is taken out of the database: nothing waits on it any more. Nothing is deleted until `sudo filebort trash --empty`.
- **Take out** moves a file to the quarantine folder and never deletes it. A quarantined file can be put back, or identified and sent through the renamer again.
- The console, a panel that opens from its own control, lists what the desk was told and what it answered.

## 11. Undo and safety

**The trash.** What the desk threw away lies in `/srv/video/.filebort-quarantine/.trash`, each thing in a folder of its own under the day it went.

**blade**

```
sudo filebort trash
sudo filebort trash --empty --older-than=7
sudo filebort trash --empty
```

The first lists what is there and its size and deletes nothing. The second deletes what was thrown away more than seven days ago. The third deletes all of it. This is the only command in filebort that deletes a video, and it deletes only what is inside a folder named `.trash`.

- Every `--apply` run dumps the video database first, unless a dump is younger than two hours. `sudo filebort backup --list` shows them; they are in `/srv/video/HT_Profile/~Backup-blade`.
- rename and move never overwrite. A target that exists with the same checksum is a duplicate and is said; one with other bytes is a conflict and is said.
- A move across shares is an rsync checked file by file before the source is removed.
- Quarantine is a rename on the same share, under `/srv/video/.filebort-quarantine` for video and `.filebort-quarantine` at the top of the music library for music.
- The audits write one table each and no file.

## 12. Changing a setting

All of it is in `~/neoblade-config/hosts/blade.nix`: `services.filebort.video` (queues, formats, languages, schedule, `dryRun`, `downloads`), `services.filebort.music` (share of the machine, analysis, verification, shelving) and `services.filebort.desk`. The options themselves are documented at the top of `nix/module/video.nix`, `music.nix` and `desk.nix` in filebort's repository.

**winsmuth** (fish), after editing:

```
cd ~/neoblade-config
./build check
./build deploy blade
```

A change to filebort itself reaches blade only after it is pushed and the lock is moved with `nix flake update filebort` in `~/neoblade-config`.

## 13. When something looks wrong

| What you see | Look at |
| --- | --- |
| A download never showed up | `journalctl -u filebort-video.service -n 300 --no-pager` and search for `[sort]`: it says what each download was taken for and where it went |
| A movie sits in the queue | `sudo filebort pending`, then section 5 |
| An episode sits in the queue | the `tv resolve` lines of the last run, then section 5 |
| Kodi shows one movie twice with odd cut names | section 8: run `sudo filebort movie-runtimes` and read the verdicts for that title |
| Subtitles are for another cut or language | `sudo filebort subs-audit --show=200`, then `subs-fetch --replace-wrong`; or the file's view on the desk |
| A subtitle came with the download and is not used | `sudo filebort subs-audit`, then `sudo filebort subs-adopt --dry-run` |
| A genre edit on the desk is refused with "did not read back" | fixed on 2027-01-01 for files that hold a field twice; if it still happens the refusal says what the file read back as |
| Is a key accepted | `sudo filebort keys`: each key is there or not, and its service accepts it or not. No key is printed |
| The desk page does not load | `systemctl status filebort-music-desk filebort-video-desk nginx --no-pager` |
| The music queue is not emptying | `sudo filebort music shelved` |
