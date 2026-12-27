{
  config,
  lib,
  modulesPath,
  ...
}:
let
  # Whether secrets/blade.yaml has the AcoustID key yet. A sops file's key
  # names are in cleartext, so this reads no secret.
  haveAcoustid =
    builtins.pathExists config.homelab.secretsFile
    && lib.hasInfix "\nacoustid:" ("\n" + builtins.readFile config.homelab.secretsFile);
  # The same for your own AcoustID user key, `acoustid-user`.
  haveAcoustidUser =
    builtins.pathExists config.homelab.secretsFile
    && lib.hasInfix "\nacoustid-user:" ("\n" + builtins.readFile config.homelab.secretsFile);
  # The same for the renamer's three keys (services.filebort, below).
  haveKey =
    name:
    builtins.pathExists config.homelab.secretsFile
    && lib.hasInfix "\n${name}:" ("\n" + builtins.readFile config.homelab.secretsFile);
  haveTmdb = haveKey "tmdb-token";
  haveSubdl = haveKey "subdl-key";
  haveFanart = haveKey "fanart-key";

  # Where the NAS's video share is mounted for the renamer, and the
  # folders in it that uniDork works on from winsmuth (uniDork's
  # nix/config.nix, where the same share is /home/bismuth/NAS/video).
  video = "/srv/video";
  queue = "${video}/_Unsorted/torrents/Complete";
in
{
  imports = [
    (modulesPath + "/installer/scan/not-detected.nix")
    ./blade-disko.nix

    # The Dijkstra testnet node, its chain database on the NAS, running from
    # boot.
    ./blade-cardano.nix
  ];

  boot.loader.timeout = 10;
  boot.plymouth.enable = false;

  boot.initrd.availableKernelModules = [
    "ahci"
    "xhci_pci"
    "usbhid"
    "usb_storage"
    "sd_mod"
    "sdhci_pci"
  ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ "kvm-intel" ];
  boot.extraModulePackages = [ ];

  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;

  # IPv6 off machine-wide, deliberately. Kept because a VPN that does not carry
  # v6 leaks over it, and the window before the tunnel exists is real.
  #
  # This replaces the two raw boot.kernel.sysctl entries. Same sysctls
  # underneath, but it is the supported option that other modules check, and it
  # also tells NetworkManager not to attempt v6 configuration the kernel has
  # just refused.
  #
  # Do NOT replace this with a per-interface sysctl
  # (net.ipv6.conf.<iface>.disable_ipv6). Those become silent no-ops if the NIC
  # is ever renamed, with no error anywhere.
  networking.enableIPv6 = false;

  # Out-of-band access. base.nix sets PermitRootLogin = "no" and password auth is
  # off, so without this the only way into a machine with a broken lock screen or
  # broken graphics is physical.
  #
  # base.nix now carries two real ed25519 keys and this list is empty, so it
  # contributes nothing. Lists MERGE, so an empty list here is not an override:
  # it is a placeholder that makes people think this file owns ssh keys. base.nix
  # owns them. Left in place only as a pointer.
  users.users.bismuth.openssh.authorizedKeys.keys = [
    # Add per-machine keys in modules/system/base.nix, not here.
  ];

  # The runner this host presents to its own forge. services.forgejo-runner
  # connects with this UUID and the runner token in secrets/blade.yaml rather
  # than registering at every start. Read from the old registration file:
  #   sudo cat /var/lib/private/gitea-runner/blade/.runner
  roles.forge.runnerUuid = "fd35ae47-0bf1-4d9d-9629-966c2ca8dcd3";

  # llmq-bench runs here overnight, unattended, against oracle. With nobody
  # logged in there is no ssh agent, so it has a key of its own, kept as a
  # sops secret rather than a file in a home that is wiped at boot. The
  # public half, hosts/blade-llmq-bench.pub, is what oracle accepts, and
  # oracle accepts it only from this machine's address and only for the
  # commands llmq-bench's --control sends (hosts/oracle.nix). Declared only
  # once the public half is committed, so the private half has to be in
  # secrets/blade.yaml by the same commit.
  homelab.secrets.llmq-bench-ssh-key = lib.mkIf (builtins.pathExists ./blade-llmq-bench.pub) {
    owner = config.homelab.user.name;
    group = "users";
    mode = "0400";
    reason = "llmq-bench's ssh key for oracle. Without it an unattended benchmark cannot switch llama-server or drop oracle's page cache, and --preflight fails at its ssh line. Replace it by making a new pair, putting the private half here and the public half in hosts/blade-llmq-bench.pub.";
  };

  # ==========================================================================
  # IMPERMANENCE
  # ==========================================================================
  #
  # This line was MISSING, and its absence was invisible. The manifest consumer
  # existed, seven modules populated the manifest, three tools shipped in the
  # closure to migrate and audit it, and the row that was about to be reinstalled
  # never turned any of it on. A reinstall from that state produces btrfs with a
  # permanent root and a config that reports success.
  #
  # modules/system/impermanence.nix now asserts that a physical row with a btrfs
  # root has this set, so the omission cannot recur silently.
  #
  # It does NOT wipe the root by itself. That is modules/system/rollback.nix,
  # which is the remaining blocker: `nix flake check` currently fails on
  # homelab.impermanence.rollbackImplemented and is SUPPOSED to.
  homelab.impermanence.enable = true;

  # ==========================================================================
  # /persist MUST BE MOUNTED IN INITRD. DISKO DOES NOT DO THIS FOR YOU.
  # ==========================================================================
  #
  # Verified on the machine, before this line existed:
  #
  #   nix eval '.#nixosConfigurations.blade.config.fileSystems."/persist"' --json
  #     "neededForBoot": false, and no x-initrd.mount in options
  #
  #   nix eval '.#nixosConfigurations.blade.config.fileSystems."/"' --json
  #     options WITH x-initrd.mount
  #
  # Disko generates a fileSystems entry from each subvolume's `mountpoint` and
  # sets nothing else. `/` got x-initrd.mount because it is the root, not because
  # disko decided anything about it.
  #
  # sops-nix reads /etc/ssh/ssh_host_ed25519_key during activation to derive its
  # age identity. Under impermanence that key is a bind mount out of /persist. A
  # /persist mounted after activation reads as EMPTY, the identity is wrong, and
  # every secret on the machine fails to decrypt with an error naming neither ssh
  # nor sops.
  #
  # This MERGES with disko's generated entry rather than conflicting: different
  # attributes of the same attrset, no priority contest. NixOS adds
  # x-initrd.mount from neededForBoot. Confirmed: after this line, /persist
  # evaluates to neededForBoot true with x-initrd.mount present.
  fileSystems."/persist".neededForBoot = true;

  # The pin every client holds. Public by construction, git-tracked in
  # cleartext. Setting it here is what lets homebeacon-keycheck catch a
  # half-done rotation on this machine, at the boot that caused it, rather
  # than as SIGNATURE MISMATCH on every client.
  roles.homebeacon.pinFile = ../keys/homebeacon-pub.pem;

  # llmq-index's database: pgvector added to the Postgres the forge role
  # already runs here, a database `llmq_rag` owned by bismuth, reached over
  # the local socket with peer authentication. No port is opened, so
  # llmq-index runs on this machine. Postgres's data directory is already in
  # the forge role's persistence manifest, so the index survives the
  # rollback. The embedding and chat models are on oracle; the client
  # settings are in modules/home/lab/scripts.nix.
  services.open-slop.rag = {
    enable = true;
    owner = config.homelab.user.name;
  };

  # How hard the music catalog may work on this machine. The catalog itself
  # is the `catalog` role (targets.nix, modules/system/catalog.nix); only
  # its pace is a fact of blade.
  #
  # 5 percent of the two cores while anything else is running, which on
  # blade is always: forgejo, the cache, the seedbox, the node and
  # Prometheus never leave it idle for two minutes. 50 percent on the rare
  # stretch when everything else has used under 5 percent for that long.
  # The first pass over the library reads every file once in full and will
  # take days at this pace. That is the intent.
  #
  # This block used to enable the service here, with the root
  # /home/bismuth/NAS/music/Music. Blade has no music share, the catalog's
  # account cannot enter a 0700 home, and the option did not exist because
  # the module was not imported. All three are the role's business now.
  roles.catalog.musicExport = "/volume2/music/Music";

  # New music dropped in /volume2/music/RenameQueue on the NAS is named
  # from its tags, moved to /volume2/music/Renamed, and copied into the
  # library with its checksum in its name (nixtune's nix/module/catalog.nix,
  # "Putting new music away"). The role mounts the two directories and
  # makes the library's mount writable; modules/system/catalog.nix.
  roles.catalog.shelving.enable = true;
    
  services.nixtune-catalog = {
    analysis.enable = true;
    cpu = {
      percent = 65;
      idlePercent = 75;
    };
    # New music is put away by the catalog: roles.catalog.shelving, above,
    # turns it on and says where the three directories are. Only this is
    # set here. With dryRun the journal says what would be moved and
    # copied and nothing is written; take the line out to let it work.
    shelving.dryRun = true;
    # Every file is checked against the recording its tags say it is
    # (nixtune's nix/module/catalog.nix, "The check against the tags").
    # MusicBrainz is asked about lengths with the contact alone. AcoustID
    # is asked only once the key below is in secrets/blade.yaml.
    verify = {
      enable = true;
      contact = "harryprayiv@gmail.com";
      acoustidKeyFile = lib.mkIf haveAcoustid config.sops.secrets.acoustid.path;
      acoustidUserKeyFile = lib.mkIf haveAcoustidUser config.sops.secrets."acoustid-user".path;
    };
  };

  # The AcoustID application key, from https://acoustid.org/new-application.
  # Declared only once secrets/blade.yaml has it, for the reason given at
  # llmq-index-gateway-keys below: a declared secret the file lacks fails
  # sops-nix at activation, and with it every other secret on blade. Until
  # then blade builds, and the catalog checks lengths and compares files
  # without asking AcoustID.
  #
  # Root's and nobody else's: systemd reads it as root and hands it to the
  # catalog as a credential (LoadCredential in nixtune's catalog module).
  homelab.secrets.acoustid = lib.mkIf haveAcoustid {
    reason = "The catalog's AcoustID key. Without it nixtune-catalog still runs and still checks each file's length against MusicBrainz, but does not ask AcoustID what a sound is, so no file reaches the verdict `verified`.";
    rotateManual = ''
      Sign in at https://acoustid.org/my-applications, make a new
      application, and put its API key in secrets/blade.yaml as the value of
      `acoustid`, on one line with nothing else. Nothing else changes with
      it. The old application can then be deleted there.
    '';
    restartUnits = [ "nixtune-catalog.service" ];
  };

  # Your own AcoustID user key, which AcoustID wants with every lookup
  # from 1 January 2027 (https://acoustid.org/webservice). Declared only
  # once secrets/blade.yaml has it, as the application key above is.
  homelab.secrets."acoustid-user" = lib.mkIf haveAcoustidUser {
    reason = "The catalog's AcoustID user key. AcoustID says it refuses lookups without one from 1 January 2027; from then, without it, no new music is named from its sound and no file reaches the verdict `verified`.";
    rotateManual = ''
      Sign in at https://acoustid.org, open your API key page, and put the
      user key shown there in secrets/blade.yaml as the value of
      `acoustid-user`, on one line with nothing else.
    '';
    restartUnits = [ "nixtune-catalog.service" ];
  };

  # Movies and TV are put away by filebort, uniDork's pipeline in Haskell
  # (github.com/harryprayiv/filebort; its nix/module/filebort.nix says
  # what a run is). The whole block waits for `tmdb-token` in
  # secrets/blade.yaml, as the AcoustID keys above wait for theirs: until
  # it is there blade builds without the renamer.
  #
  # dryRun is on: a run says what it would do and touches no file. There
  # is no schedule, so a run is started by hand:
  #   sudo systemctl start filebort.service
  #   journalctl -u filebort.service
  # Do not let it work for real (dryRun = false) while uniDork on winsmuth
  # still runs on the same folders.
  #
  # The option services.filebort exists only once the filebort flake is
  # an input of this repository and its `nixosModules.default` is imported
  # for blade.
  services.filebort = lib.mkIf haveTmdb {
    enable = true;
    movies = {
      intake = "${queue}/renameQue/Movies";
      buffer = "${queue}/AMC/Movies";
      library = "${video}/_Movies";
    };
    tv = {
      intake = "${queue}/renameQue/Episodic";
      buffer = "${queue}/AMC/Episodic";
      library = "${video}/_Episodic";
    };
    tmdbTokenFile = config.sops.secrets."tmdb-token".path;
    subdlKeyFile = lib.mkIf haveSubdl config.sops.secrets."subdl-key".path;
    fanartKeyFile = lib.mkIf haveFanart config.sops.secrets."fanart-key".path;
    artwork.tv = [
      "banner"
      "poster"
    ];
    # Its own folder, not uniDork's HT_Profile/~Backup: the dumps of the
    # two are named alike, and keeping the newest ten here would remove
    # uniDork's. Made ready once, with the share mounted:
    #   sudo filebort backup --init
    backup.dir = "${video}/HT_Profile/~Backup-blade";
  };

  # The video share, read-write, mounted on first use: the pair
  # modules/system/catalog.nix uses for the music. The NAS has to give
  # this machine's address Read/Write on the video share's NFS rule, and
  # the `filebort` account has to be able to write there (on a Synology:
  # "Map all users to admin" in that rule, or the account's id owning the
  # folders).
  systemd.mounts = lib.mkIf haveTmdb [
    {
      description = "the NAS's video, for the renamer";
      what = "${config.homelab.nas.host}:/volume2/video";
      where = video;
      type = "nfs";
      options = "rw,soft,timeo=150,retrans=3";
      mountConfig.TimeoutSec = "30s";
      partOf = config.homelab.presence.units;
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
    }
  ];
  systemd.automounts = lib.mkIf haveTmdb [
    {
      description = "the NAS's video for the renamer, mounted on first use";
      where = video;
      partOf = config.homelab.presence.units;
      wantedBy = if config.homelab.presence.units != [ ] then config.homelab.presence.units else [ "multi-user.target" ];
      after = config.homelab.presence.units;
      automountConfig.TimeoutIdleSec = "6000";
    }
  ];
  systemd.tmpfiles.rules = lib.mkIf haveTmdb [ "d ${video} 0755 root root -" ];

  homelab.secrets."tmdb-token" = lib.mkIf haveTmdb {
    reason = "TMDB's v4 read access token, for the movie and TV renamer. Without it filebort cannot tell which movie or show a file is, and the renamer is not set up at all.";
    rotateManual = ''
      Sign in at https://www.themoviedb.org/settings/api and copy the "API
      Read Access Token" (the long one, not the short API key) into
      secrets/blade.yaml as the value of `tmdb-token`, on one line with
      nothing else.
    '';
  };
  homelab.secrets."subdl-key" = lib.mkIf haveSubdl {
    reason = "The subdl.com API key. Without it filebort fetches no subtitles; the ones a download brings are still taken along.";
    rotateManual = ''
      Sign in at https://subdl.com, open the API page of your account, and
      put the key in secrets/blade.yaml as the value of `subdl-key`, on one
      line with nothing else.
    '';
  };
  homelab.secrets."fanart-key" = lib.mkIf haveFanart {
    reason = "The fanart.tv API key. Without it filebort fetches no show banners.";
    rotateManual = ''
      Sign in at https://fanart.tv/get-an-api-key/ and put the personal API
      key in secrets/blade.yaml as the value of `fanart-key`, on one line
      with nothing else.
    '';
  };

  # The gateway that serves the index and its web page runs here as a user
  # service (programs.llmq.indexGateway, enabled in
  # modules/home/lab/scripts.nix wherever the database is), because the
  # database admits only its owner over the local socket. Its keys are this
  # secret: one `name key` line per client, each key 24 characters or more.
  # The page asks for one and sends it on every call.
  #
  # Declared only once secrets/blade.yaml has the key. A declared secret the
  # file lacks fails sops-nix at activation, and with it every other secret
  # on blade; a sops file's keys are in cleartext, so this is checked here
  # at evaluation instead. Until the key is added, blade builds without the
  # index gateway rather than failing to activate.
  homelab.secrets.llmq-index-gateway-keys = lib.mkIf (builtins.pathExists config.homelab.secretsFile && lib.hasInfix "\nllmq-index-gateway-keys:" ("\n" + builtins.readFile config.homelab.secretsFile)) {
    owner = config.homelab.user.name;
    group = "users";
    mode = "0400";
    reason = "Bearer keys for the gateway that serves llmq-index and its web page on blade. Without it the gateway does not start. Rotate by editing the lines; each client, the page included, then needs the new key.";
  };

  # A user service runs only while its user has a session, and nobody logs
  # in to blade to start one. Lingering starts bismuth's user manager at
  # boot, so the index gateway is up whether or not anyone is logged in.
  # oracle sets the same for its own user services (hosts/oracle.nix).
  #
  # The name is written out rather than taken from config.homelab.user.name:
  # an attribute name under users.users that depends on config makes NixOS
  # evaluate config to learn which users exist, and base.nix derives
  # homelab.persist.system from users.users, so that evaluation recurses.
  users.users.bismuth.linger = true;

  # fileSystems for /, /boot, /nix, /persist and /var/log come from
  # ./blade-disko.nix. Declaring them here as well is a conflict, not an
  # override: disko emits fsType = "btrfs" for / while the old hand-written
  # block said ext4, and the module system errors rather than picking one.
  #
  # THE MACHINE HAS NOT BEEN REPARTITIONED YET. Its running root is still the
  # ext4 filesystem at UUID df9982ec-8bd7-40e6-9c21-2ff06e6fb1bc, and /boot is
  # still the vfat ESP at 801D-1BB4. Those UUIDs are recorded here only so the
  # pre-disko state is recoverable: DO NOT DEPLOY THIS CONFIG TO BLADE until the
  # reinstall happens, because the generated fstab describes a disk layout that
  # does not exist yet and the machine will not boot. ./build's layout guard
  # enforces this and currently refuses.
  #
  # Until then this row is build-and-evaluate only.
  # fileSystems."/" = {
  #   device = "/dev/disk/by-uuid/df9982ec-8bd7-40e6-9c21-2ff06e6fb1bc";
  #   fsType = "ext4";
  #   options = [
  #     "noatime"
  #     "nodiratime"
  #     "discard"
  #   ];
  # };

  # fileSystems."/boot" = {
  #   device = "/dev/disk/by-uuid/801D-1BB4";
  #   fsType = "vfat";
  #   options = [
  #     "noatime"
  #     "nodiratime"
  #     "discard"
  #   ];
  # };

  # NO swapDevices HERE, deliberately.
  #
  # It used to declare a /swapfile of 8192 MiB. Under this layout that file lands
  # on @root, which the rollback deletes on every boot, on a subvolume carrying
  # compress=zstd:1, where a btrfs swapfile must be NOCOW and uncompressed. Swap
  # is now an 8 GiB partition outside btrfs, declared in blade-disko.nix, and
  # disko generates the swapDevices entry from it. One owner per knob.
  #
  # Verify after any layout change. `--json` on this option ERRORS, because the
  # swapDevices submodule declares `label` with no default and --json forces
  # every attribute:
  #   nix eval .#nixosConfigurations.blade.config.swapDevices \
  #     --apply 'map (s: s.device)' --json

  # homelab.nas = {
  #   host = "192.168.8.110";

  #   gitUid = 1035;

  #   # Mountpoints are computed as ${homelab.nas.base}/${name}, and base defaults
  #   # to /home/${user}/NAS. So these land at /home/bismuth/NAS/{plutus,photos,
  #   # books,video}.
  #   #
  #   # The old config mounted these directly under $HOME (/home/bismuth/video and
  #   # so on). Any state written before that migration stores the OLD prefix, and
  #   # for transmission that includes a per-torrent incomplete-dir with no RPC
  #   # accessor. See NEOBLADE-DESIGN.md section 11C before touching torrent state.
  #   shares = {
  #     plutus.export = "/volume2/homes/plutus";
  #     photos.export = "/volume2/photo";
  #     books.export = "/volume2/books";
  #     video = {
  #       export = "/volume2/video";
  #       # false on purpose: an automount that has not fired is an empty local
  #       # directory, and a daemon writing into it fills the root SSD.
  #       automount = false;
  #     };
  #   };
  # };

  roles.seedbox.tunnel = {
    address = "10.72.142.17/32";
    # perRelayTimeout is 8 rather than the 15s default. TimeoutStartSec is
    # computed as perRelayTimeout * length + 30, so at 15s this list would give
    # the unit 435 seconds before systemd kills the attempt. A relay that has not
    # handshaked in 8 seconds is not going to, so the shorter value costs nothing
    # and caps worst case at 246s.
    perRelayTimeout = 8;

    relays = [
      # Tier 1: Switzerland. Six distinct address blocks, so this is genuine
      # failure-domain diversity rather than one rack in Zurich.
      { tier = 1; publicKey = "/iivwlyqWqxQ0BVWmJRhcXIFdJeo0WbHQ/hZwuXaN3g="; endpoint = "193.32.127.66:51820"; hostname = "ch-zrh-wg-001"; }
      { tier = 1; publicKey = "qcvI02LwBnTb7aFrOyZSWvg4kb7zNW9/+rS6alnWyFE="; endpoint = "193.32.127.67:51820"; hostname = "ch-zrh-wg-002"; }
      { tier = 1; publicKey = "5Ms10UxGjCSzwImTrvEjcygsWY8AfMIdYyRvgFuTqH8="; endpoint = "193.32.127.68:51820"; hostname = "ch-zrh-wg-003"; }
      { tier = 1; publicKey = "dV/aHhwG0fmp0XuvSvrdWjCtdyhPDDFiE/nuv/1xnRM="; endpoint = "193.32.127.70:51820"; hostname = "ch-zrh-wg-005"; }
      { tier = 1; publicKey = "wDjbvO94t0UI1RlimpEFFv7kJ6DngthvuRX6uBN0wAA="; endpoint = "193.32.127.84:51820"; hostname = "ch-zrh-wg-006"; }
      { tier = 1; publicKey = "66NPINP4+1AlojLP0J6O9GxdloiegNnGMV4Yit9Kzg0="; endpoint = "179.43.189.66:51820"; hostname = "ch-zrh-wg-201"; }
      { tier = 1; publicKey = "gSLSfY2zNFRczxHndeda258z+ayMvd7DqTlKYlKWJUo="; endpoint = "46.19.136.226:51820"; hostname = "ch-zrh-wg-202"; }
      { tier = 1; publicKey = "45ud3I5O6GmPXTrMJiqkiPMI/ubucDqzGaiq3CHJXk8="; endpoint = "138.199.6.194:51820"; hostname = "ch-zrh-wg-401"; }
      { tier = 1; publicKey = "7VCMEE+Oljm/qKfQJSUCOYPtRSwdOnuPyqo5Vob+GRY="; endpoint = "138.199.6.207:51820"; hostname = "ch-zrh-wg-402"; }
      { tier = 1; publicKey = "zfNQqDyPmSUY8+20wxACe/wpk4Q5jpZm5iBqjXj2hk8="; endpoint = "138.199.6.233:51820"; hostname = "ch-zrh-wg-404"; }
      { tier = 1; publicKey = "6rXNS6RlZ9YLZQjaEbfzAmt/6izpuMg/8LYI9jBK+i0="; endpoint = "135.136.18.194:51820"; hostname = "ch-zrh-wg-502"; }
      { tier = 1; publicKey = "ybC4yewkIBN+x530P5iiDdZs3mhY6xHIZOlVHMSobg0="; endpoint = "77.243.184.2:51820"; hostname = "ch-zrh-wg-503"; }
      { tier = 1; publicKey = "5ioE7vTw80KVx0S/zYOZonR5ZkR+uiNJogR9Pyqtwzg="; endpoint = "77.243.184.130:51820"; hostname = "ch-zrh-wg-504"; }

      # Tier 2: Spain and Romania. Only reached if every Swiss relay above fails
      # to hand shake, which would be a Mullvad outage rather than a config
      # problem.
      { tier = 2; publicKey = "asbfbY0oP07dBdmVNDSuO3o5rbkGnR56PkXTGXO7YFg="; endpoint = "185.188.61.195:51820"; hostname = "es-bcn-wg-001"; }
      { tier = 2; publicKey = "SoTWu5Cf7JSfaPVftMrTVzeyICGc7oc+ODl6GfqzUHA="; endpoint = "185.188.61.225:51820"; hostname = "es-bcn-wg-002"; }
      { tier = 2; publicKey = "TQDQ/SUW7pme5aRWFT4ugr9YAABS/uwJNZgqYKTM+iU="; endpoint = "185.253.99.30:51820"; hostname = "es-bcn-wg-101"; }
      { tier = 2; publicKey = "GqDjspXPQWM3V5nh1M9IhnxgiIwctvxuFyj73oYTRwo="; endpoint = "185.253.99.98:51820"; hostname = "es-bcn-wg-102"; }
      { tier = 2; publicKey = "oPpPeyiQhUYqtOxwR387dmFfII8OK5LX2RPyns1rx2U="; endpoint = "45.134.213.194:51820"; hostname = "es-mad-wg-101"; }
      { tier = 2; publicKey = "1Wo/cQeVHX2q9k95nxN+48lgkGLsPQ+uesRb/9XdY1Y="; endpoint = "45.134.213.207:51820"; hostname = "es-mad-wg-102"; }
      { tier = 2; publicKey = "CEUbaXAA3Ps8gVTMeKUqfBJjH/BlFU4Cbcu534UcpAo="; endpoint = "146.70.74.98:51820"; hostname = "es-mad-wg-203"; }
      { tier = 2; publicKey = "wm5CMcNkMDUZUwkOTxu77GWuAIW+2MgLkX5crELsfj0="; endpoint = "135.136.16.130:51820"; hostname = "es-mad-wg-204"; }
      { tier = 2; publicKey = "iU/iHnlIwcV3J06NokgORdvooCjn2DpwtmN6xkgAA1Y="; endpoint = "135.136.4.130:51820"; hostname = "es-mad-wg-205"; }
      { tier = 2; publicKey = "aEObX8ThiHcN/Y40UqY8dXaGMJsVQUWhrEphbpuQRkw="; endpoint = "193.19.207.195:51820"; hostname = "es-vlc-wg-001"; }
      { tier = 2; publicKey = "JEDqyG7iGjy/rYsE/9H7y0Sz8Sl+KWYYUvkPG7NnCjk="; endpoint = "193.19.207.225:51820"; hostname = "es-vlc-wg-002"; }
      { tier = 2; publicKey = "GXMzYnE3HXLneV+gZVFFN5W4lKFfVrGUBoPxjHv0ZD4="; endpoint = "37.120.246.130:51820"; hostname = "ro-buh-wg-011"; }
      { tier = 2; publicKey = "kNbrS8vyscFk3mKMambSi5BZXIFu/4ZZzGNn+rK/3RE="; endpoint = "135.136.63.2:51820"; hostname = "ro-buh-wg-012"; }
      { tier = 2; publicKey = "Yz2+M0v1najjyIx2/gwaZZdnVAtK9CDVDON4544IDC8="; endpoint = "135.136.63.130:51820"; hostname = "ro-buh-wg-013"; }
    ];
  };
}