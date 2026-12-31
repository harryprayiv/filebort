# The video half of filebort: movies and TV, uniDork's pipeline in
# Haskell (.inference/filebort.allium), as a service.
#
# services.filebort.video. It needs neither the music half
# (nix/module/music.nix) nor nixtune.
#
# ============================================================================
# WHAT IT DOES
# ============================================================================
#
# One run is `filebort all`: for movies the stages probe, resolve, rename,
# sweep, subs, move, index, versions, nfo, artwork; for TV probe,
# resolve, rename, sweep, move, artwork; then the artwork inventory
# once. They are uniDork's stages under uniDork's names, against a
# database with uniDork's tables.
#
# With dryRun, which is the default, a run is `filebort all --dry-run`: every
# stage runs, the database is written, and no file is created, moved or
# deleted. The journal says what would be done. Set dryRun = false once
# that reads right.
#
# schedule is a systemd calendar expression. Left null there is no
# timer and a run is started by hand: systemctl start filebort-video.service.
#
# ============================================================================
# BY HAND
# ============================================================================
#
# `filebort` is put on the machine's PATH as a wrapper that has to be run
# as root. It starts the real program as a transient unit under the
# service's account, with the same settings and the same keys, and
# gives its output to the terminal:
#
#   sudo filebort status
#   sudo filebort pending
#   sudo filebort movie-assign 1234 603
#   sudo filebort movies --dry-run --only=probe,resolve
#
# ============================================================================
# THE DATABASE
# ============================================================================
#
# A database named after the account, on this machine's PostgreSQL,
# reached over the local socket as that account. Every run begins with
# `filebort db-init`, which makes any table that is not there and touches
# none that is. To carry uniDork's data over, restore its dump into
# the database BEFORE the first run:
#
#   sudo -u filebort pg_restore --no-owner -d filebort /path/to/filebort-YYYYmmdd-HHMMSS.dump
#
# ============================================================================
# THE KEYS
# ============================================================================
#
# tmdbTokenFile is TMDB's v4 read access token and is needed.
# subdlKeyFile and fanartKeyFile are optional: without the first no
# subtitle is fetched from subdl, without the second no banner from
# fanart.tv. systemd reads each file as root and hands it to the
# program as a credential, so the files stay root's. No key is ever an
# argument of a program or a line in the journal.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkEnableOption mkOption types;
  cfg = config.services.filebort.video;
  package = config.services.filebort.package;

  three = about: {
    intake = mkOption {
      type = types.str;
      description = "Where new ${about} are dropped.";
    };
    buffer = mkOption {
      type = types.str;
      description = "Where renamed ${about} wait before they go to the library. On the same file system as the intake, so a rename is a rename.";
    };
    library = mkOption {
      type = types.str;
      description = "The ${about} library.";
    };
  };

  postgres = config.services.postgresql.package;

  environment = {
    FILEBORT_DB_HOST = "/run/postgresql";
    FILEBORT_DB_PORT = toString config.services.postgresql.settings.port;
    FILEBORT_DB_USER = cfg.user;
    FILEBORT_DB_NAME = cfg.user;
    FILEBORT_PATH_INTAKE = cfg.movies.intake;
    FILEBORT_PATH_BUFFER = cfg.movies.buffer;
    FILEBORT_PATH_LIBRARY = cfg.movies.library;
    FILEBORT_PATH_TV_INTAKE = cfg.tv.intake;
    FILEBORT_PATH_TV_BUFFER = cfg.tv.buffer;
    FILEBORT_PATH_TV_LIBRARY = cfg.tv.library;
    FILEBORT_FORMAT_MOVIE = cfg.movies.format;
    FILEBORT_FORMAT_TV = cfg.tv.format;
    FILEBORT_TUNE_SUB_LANGS = lib.concatStringsSep "," cfg.subtitles.languages;
    FILEBORT_TUNE_SUB_DELAY_MS = toString cfg.subtitles.delayMs;
    FILEBORT_ART_MOVIES = lib.concatStringsSep "," cfg.artwork.movies;
    FILEBORT_ART_TV = lib.concatStringsSep "," cfg.artwork.tv;
    FILEBORT_AUTO_BACKUP = if cfg.backup.dir != null then "1" else "0";
    # The program is built to run the music side on every core with no
    # limit on its heap. This side is held to one core and 256 MB, as
    # it was built before the music side came in.
    GHCRTS = "-M256m -N1";
    FILEBORT_PSQL = "${postgres}/bin/psql";
    FILEBORT_PG_DUMP = "${postgres}/bin/pg_dump";
    FILEBORT_PG_RESTORE = "${postgres}/bin/pg_restore";
    FILEBORT_FFPROBE = "${pkgs.ffmpeg-headless}/bin/ffprobe";
    # The desk takes a file's stills with it (GET /v1/still).
    FILEBORT_FFMPEG = "${pkgs.ffmpeg-headless}/bin/ffmpeg";
    FILEBORT_CURL = "${pkgs.curl}/bin/curl";
    FILEBORT_RSYNC = "${pkgs.rsync}/bin/rsync";
  }
  // lib.optionalAttrs cfg.status.enable {
    FILEBORT_STATUS_FILE = cfg.status.file;
  }
  // lib.optionalAttrs (cfg.downloads.landing != null) (
    {
      FILEBORT_PATH_DOWNLOADS = cfg.downloads.landing;
      FILEBORT_TUNE_SORT_SETTLE = toString cfg.downloads.settleSeconds;
      FILEBORT_SORT_DRY_RUN = if cfg.downloads.dryRun then "1" else "0";
      FILEBORT_TUNE_SORT_MIN_VIDEO_MB = toString cfg.downloads.leastVideoMB;
    }
    // lib.optionalAttrs (cfg.downloads.musicQueue != null) {
      FILEBORT_PATH_MUSIC_QUEUE = cfg.downloads.musicQueue;
    }
  )
  // lib.optionalAttrs (cfg.backup.dir != null) {
    FILEBORT_BACKUP_DIR = cfg.backup.dir;
    FILEBORT_BACKUP_KEEP = toString cfg.backup.keep;
    FILEBORT_BACKUP_AUTO_HOURS = toString cfg.backup.everyHours;
  };

  # A key's name as a credential and the file it is read from.
  keys = lib.filterAttrs (_: file: file != null) {
    tmdb = cfg.tmdbTokenFile;
    subdl = cfg.subdlKeyFile;
    fanart = cfg.fanartKeyFile;
  };
  credentials = lib.mapAttrsToList (name: file: "${name}:${file}") keys;

  # The program with each key's setting pointed at the credential
  # systemd made of it.
  run = pkgs.writeShellScript "filebort-with-keys" ''
    export FILEBORT_TOKEN_TMDB="$CREDENTIALS_DIRECTORY/tmdb"
    ${lib.optionalString (cfg.subdlKeyFile != null) ''export FILEBORT_TOKEN_SUB="$CREDENTIALS_DIRECTORY/subdl"''}
    export FILEBORT_TOKEN_FANART="$CREDENTIALS_DIRECTORY/fanart"
    exec ${lib.getExe package} "$@"
  '';

  # The folders a run reads and writes.
  folders = [
    cfg.movies.intake
    cfg.movies.buffer
    cfg.movies.library
    cfg.tv.intake
    cfg.tv.buffer
    cfg.tv.library
  ]
  ++ lib.optional (cfg.backup.dir != null) cfg.backup.dir;

  # The deepest directory all of them are under, or "/" when they share
  # none. The unit is given this one directory to write in, and not the
  # folders one by one, for a reason found on a real run (2026-12-28):
  # systemd makes each path in ReadWritePaths a mount of its own inside
  # the unit, and the kernel refuses to rename a file from one mount to
  # another ("Invalid cross-device link") even when both are the same
  # share. A queue, a buffer and a library on one share must be inside
  # one path of that list for a file to be renamed from one to the next.
  parts = path: lib.filter (p: p != "") (lib.splitString "/" path);
  shared =
    a: b:
    if a == [ ] || b == [ ] || lib.head a != lib.head b then
      [ ]
    else
      [ (lib.head a) ] ++ shared (lib.tail a) (lib.tail b);
  under = paths: "/" + lib.concatStringsSep "/" (lib.foldl' shared (parts (lib.head paths)) (map parts (lib.tail paths)));
  ancestor = under folders;

  # When the folders share nothing but "/": each queue with its buffer,
  # because a file is always renamed from the one into the other, and
  # the libraries and the backup folder by themselves. A folder moved
  # from a buffer into a library on another of these paths is copied by
  # rsync, which the program does when the rename is refused.
  apart = lib.unique (
    lib.concatMap
      (
        pair:
        let
          a = under pair;
        in
        if a == "/" then pair else [ a ]
      )
      [
        [
          cfg.movies.intake
          cfg.movies.buffer
        ]
        [
          cfg.tv.intake
          cfg.tv.buffer
        ]
      ]
    ++ [
      cfg.movies.library
      cfg.tv.library
    ]
    ++ lib.optional (cfg.backup.dir != null) cfg.backup.dir
  );

  # Where downloads land and the music queue, when downloads are sorted.
  # They are paths of their own, beside the one above and never joined
  # with it: the deepest directory a download share, a video share and a
  # music queue have in common is the one all the machine's shares are
  # mounted under, and the unit is not to write there. What is sorted
  # out of the landing folder is on another share anyway and is copied.
  sortPaths = lib.optionals (cfg.downloads.landing != null) (
    [ cfg.downloads.landing ] ++ lib.optional (cfg.downloads.musicQueue != null) cfg.downloads.musicQueue
  );

  # `sudo filebort status`, `pending`, `movies --dry-run` and the rest,
  # by hand: started as a transient unit under the service's account
  # with the service's settings and keys. nix/module/filebort.nix puts
  # `filebort` on the PATH and hands everything but `music ...` to this.
  byHand = pkgs.writeShellScript "filebort-video-by-hand" ''
    exec ${config.systemd.package}/bin/systemd-run --quiet --collect --pipe --wait \
      -p User=${cfg.user} -p Group=${cfg.group} -p MemoryMax=${cfg.memoryMax} \
      ${lib.concatMapStringsSep " " (c: "-p ${lib.escapeShellArg "LoadCredential=${c}"}") credentials} \
      ${lib.concatStringsSep " " (lib.mapAttrsToList (k: v: lib.escapeShellArg "--setenv=${k}=${v}") environment)} \
      ${run} "$@"
  '';
in
{
  options.services.filebort.video = {
    enable = mkEnableOption "the video half of filebort: movies and TV renamed, described and put away";

    runner = mkOption {
      type = types.nullOr types.path;
      default = null;
      internal = true;
      description = "What `filebort ...` on the PATH runs for the movie and TV verbs. Set by this module; nix/module/filebort.nix reads it.";
    };

    desk = {
      enable = mkEnableOption ''
        filebort-video-desk, a door for a page to look at the movie and
        TV library, mark what is wrong in it, assign a movie by hand and
        have a file taken out to a quarantine folder
        (.inference/filebort-desk.allium)
      '';
      address = mkOption {
        type = types.str;
        default = "127.0.0.1";
        description = ''
          The address the desk listens on. Nobody signs in to it, so
          the default is this machine only, where
          services.filebort.desk's page passes requests on to it.
        '';
      };
      port = mkOption {
        type = types.port;
        default = 8613;
        description = "The port the desk listens on.";
      };
      quarantine = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "/srv/video/.quarantine";
        description = ''
          Where a movie or an episode taken out of the library is held.
          It must be on the same file system as the libraries, since a
          file is moved there by a rename and never copied, inside
          `writablePaths`, and somewhere Kodi does not read. With null
          the desk keeps marks and takes nothing out.
        '';
      };
    };

    user = mkOption {
      type = types.str;
      default = "filebort";
      description = ''
        The account the renamer runs as, and the name of its database.
        It has to be able to write the six directories. When the videos
        are on an NFS share, this is the account whose id the share's
        files carry. An account other than `filebort` is not made here.
      '';
    };

    group = mkOption {
      type = types.str;
      default = "filebort";
      description = "The group it runs as.";
    };

    movies = three "movies" // {
      format = mkOption {
        type = types.str;
        default = "{ny} [{gigabytes}.{vf}.{vc}.{bitdepth}b.{minutes}min] ~{crc32}/{ny} [{vc}_{bitdepth}b_{resolution}_{mbps}_{ac}-{channels}] ~{crc32}";
        description = "The folder and the file a movie is given, with one `/` between them. uniDork's own.";
      };
    };

    tv = three "episodes" // {
      format = mkOption {
        type = types.str;
        default = "{ny}/Season {s00}/{n} - S{s00}E{e00} - {t} [{vc}_{bitdepth}b_{resolution}_{mbps}_{ac}-{channels}] ~{crc32}";
        description = "The show folder, the season folder and the file an episode is given. uniDork's own.";
      };
    };

    tmdbTokenFile = mkOption {
      type = types.str;
      description = "A file holding TMDB's v4 read access token, on one line.";
    };

    subdlKeyFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "A file holding the subdl.com API key. Null: no subtitle is fetched; the ones a download brings are still taken along.";
    };

    fanartKeyFile = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "A file holding the fanart.tv API key. Null: no show banner is fetched.";
    };

    subtitles = {
      languages = mkOption {
        type = types.listOf types.str;
        default = [ "en" ];
        example = [
          "en"
          "es"
          "th"
        ];
        description = "The languages every movie should have a subtitle file in, as two-letter codes.";
      };
      delayMs = mkOption {
        type = types.ints.unsigned;
        default = 2000;
        description = "The wait before each question to subdl, in milliseconds.";
      };
    };

    artwork = {
      movies = mkOption {
        type = types.listOf (
          types.enum [
            "poster"
            "fanart"
            "logo"
          ]
        );
        default = [
          "poster"
          "fanart"
          "logo"
        ];
        description = "The artwork fetched into each movie folder.";
      };
      tv = mkOption {
        type = types.listOf (
          types.enum [
            "poster"
            "fanart"
            "logo"
            "banner"
          ]
        );
        default = [ "banner" ];
        description = "The artwork fetched into each show folder.";
      };
    };

    backup = {
      dir = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = ''
          Where a dump of the database is written before a run that
          writes files. Null: no dump. The directory has to be made
          ready once, by hand, with its volume mounted:
          `sudo filebort backup --init`. Without that every dump is refused
          and the run goes on with a warning.
        '';
      };
      keep = mkOption {
        type = types.ints.positive;
        default = 10;
        description = "How many dumps are kept.";
      };
      everyHours = mkOption {
        type = types.ints.unsigned;
        default = 2;
        description = "No dump is made while the newest is younger than this.";
      };
    };

    status = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Keep a file of counts in Prometheus's text format: files at
          each stage, movies, shows and episodes, what waits for a
          person, when the last run ended and how long it took. Written
          when a run starts and again when it ends. Add status.directory
          to the node exporter's textfile directories
          (--collector.textfile.directory) and the series
          filebort_video_* are in Prometheus.
        '';
      };

      directory = mkOption {
        type = types.str;
        default = "/run/filebort-video";
        readOnly = true;
        description = "Where the file of counts is. The unit's runtime directory, kept between runs.";
      };

      file = mkOption {
        type = types.str;
        default = "/run/filebort-video/video.prom";
        readOnly = true;
        description = "The file of counts.";
      };
    };

    downloads = {
      landing = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "/srv/torrents/Complete";
        description = ''
          The one folder every download lands in, or null: nothing is
          sorted, and each queue is filled by whatever fills it today.

          With it, a run begins by sorting. Each thing directly inside
          this folder is one download and is judged whole: music when
          its audio files hold more bytes than its video files, video
          otherwise; video is TV when a file in it has an episode in
          its name or is in a season's folder, and a movie when none
          has. A movie goes to movies.intake, TV to tv.intake, music to
          downloads.musicQueue. Anything with neither sound nor video
          in it stays and is said in the journal. Nothing already in a
          queue under the same name is written over.

          A download is renamed into its queue when both are on one
          file system and copied by rsync when they are not, checked
          file by file and byte count by byte count before what landed
          is removed.
        '';
      };

      musicQueue = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "/srv/music-queue";
        description = ''
          Where music that has landed is taken: the folder the music
          half puts new music away from (services.filebort.music
          .shelving.queue), on this machine or wherever that half
          runs. Null: music stays where it landed and is said. The
          video half's account has to be able to write here, and the
          music half's account to take away what it writes.
        '';
      };

      dryRun = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Have a run only say what sorting would do, whatever dryRun
          above says: which download is what, and where it would go.
          `sudo filebort sort` by hand sorts for real either way, and
          `sudo filebort sort --dry-run` never does.
        '';
      };

      leastVideoMB = mkOption {
        type = types.ints.unsigned;
        default = 50;
        description = ''
          A download whose video files add up to less than this many
          megabytes is not taken for a movie or TV: it is a sample, or
          what a renamer left behind. It stays where it landed and is
          said. Music is not held to this.
        '';
      };

      settleSeconds = mkOption {
        type = types.ints.unsigned;
        default = 120;
        description = ''
          A download that changed less than this long ago is left for
          the next run. A program that finishes a download moves it
          into the landing folder a file at a time.
        '';
      };
    };

    dryRun = mkOption {
      type = types.bool;
      default = true;
      description = "Run every stage and touch no file. The database is written either way.";
    };

    writablePaths = mkOption {
      type = types.listOf types.str;
      default = (if ancestor == "/" then apart else [ ancestor ]) ++ sortPaths;
      defaultText = lib.literalExpression "the deepest directory the six folders and backup.dir share; when they share none, each queue with its buffer, and the libraries";
      example = [ "/srv/video" ];
      description = ''
        What the unit may write to; everything else on the machine is
        read-only to it. Each path listed is a mount of its own inside
        the unit, and a file cannot be renamed from one mount to
        another. Folders that are on one file system and have a file
        renamed between them (a queue and its buffer always; a buffer
        and a library on the same share) must therefore be under ONE of
        these paths. The default does that whenever the folders share a
        directory. When they share nothing but "/", each queue is put
        with its buffer and the libraries are listed by themselves; a
        folder that then has to cross from a buffer to a library is
        copied by rsync where it would have been renamed.
      '';
    };

    schedule = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "*-*-* 04:30:00";
      description = "When a run is started, as a systemd calendar expression. Null: only by hand.";
    };

    memoryMax = mkOption {
      type = types.str;
      default = "512M";
      description = ''
        The most memory a run may hold, ffprobe, curl and rsync
        included. The program itself is built to stop at 256 MB of
        heap; the whole pipeline on a small library peaked at 16 MB.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    services.filebort.video.runner = byHand;

    users.users = lib.mkIf (cfg.user == "filebort") {
      filebort = {
        isSystemUser = true;
        inherit (cfg) group;
      };
    };
    users.groups = lib.mkIf (cfg.group == "filebort") { filebort = { }; };

    services.postgresql = {
      enable = true;
      ensureDatabases = [ cfg.user ];
      ensureUsers = [
        {
          name = cfg.user;
          ensureDBOwnership = true;
        }
      ];
    };

    systemd.services.filebort-video = {
      description = "filebort: movies and TV renamed, described and put away";
      after = [
        "network-online.target"
        "postgresql.target"
      ];
      wants = [ "network-online.target" ];
      requires = [ "postgresql.target" ];
      unitConfig.RequiresMountsFor = folders ++ sortPaths;
      inherit environment;
      serviceConfig = {
        Type = "oneshot";
        ExecStartPre = [ "${run} db-init" ] ++ lib.optional cfg.status.enable "${run} metrics --write";
        # /run/filebort-video, for the file of counts. Kept when a run
        # ends, or the counts would be gone between runs.
        RuntimeDirectory = "filebort-video";
        RuntimeDirectoryMode = "0755";
        RuntimeDirectoryPreserve = "yes";
        ExecStart = "${run} all ${if cfg.dryRun then "--dry-run" else "--apply"}";
        User = cfg.user;
        Group = cfg.group;
        LoadCredential = credentials;
        MemoryMax = cfg.memoryMax;
        Nice = 10;
        IOSchedulingClass = "idle";
        TimeoutStartSec = "infinity";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = "read-only";
        ReadWritePaths = cfg.writablePaths;
      };
    };

    systemd.services.filebort-video-desk = lib.mkIf cfg.desk.enable {
      description = "filebort: the movie and TV library's desk (marks, manual matches, quarantine)";
      wantedBy = [ "multi-user.target" ];
      after = [
        "network.target"
        "postgresql.target"
      ];
      wants = [ "postgresql.target" ];
      unitConfig.RequiresMountsFor = [
        cfg.movies.library
        cfg.tv.library
      ];
      environment =
        environment
        // {
          FILEBORT_DESK_LISTEN = "${cfg.desk.address}:${toString cfg.desk.port}";
        }
        // lib.optionalAttrs (cfg.desk.quarantine != null) {
          FILEBORT_PATH_QUARANTINE = cfg.desk.quarantine;
        };
      serviceConfig = {
        # The tables are the renamer's to make. Before its first run
        # there are none, and this makes them.
        ExecStartPre = [ "${run} db-init" ];
        ExecStart = "${run} desk";
        Restart = "always";
        RestartSec = 5;
        User = cfg.user;
        Group = cfg.group;
        LoadCredential = credentials;
        MemoryMax = "512M";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = "read-only";
        ReadWritePaths = cfg.writablePaths;
      };
    };

    systemd.timers.filebort-video = lib.mkIf (cfg.schedule != null) {
      description = "filebort's movie and TV run, on its schedule";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.schedule;
        Persistent = true;
      };
    };
  };
}
