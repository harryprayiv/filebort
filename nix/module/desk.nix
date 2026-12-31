# services.filebort.desk: the page a person corrects the libraries from.
#
# What the two halves got wrong is put right here: a thing is marked as
# wrong, as a favorite or with a label; a music file's tags are edited,
# and its row in the catalog and its name follow; a movie the resolver
# could not place is told which movie it is; and a file is taken out of
# a library to a quarantine folder, from which it can be put back.
# .inference/filebort-desk.allium is the rule for all of it.
#
# THREE THINGS RUN, each only where its half is on:
#
#   filebort-music-desk   services.filebort.music.desk (nix/module/music.nix)
#                         marks, tag edits and quarantine for music
#   filebort-video-desk   services.filebort.video.desk (nix/module/video.nix)
#                         marks, manual matches and quarantine for movies
#                         and TV
#   nginx                 the page itself (packages/filebort-desk), and
#                         three paths passed on to this machine's own
#                         ports: /music/ to the music desk, /video/ to
#                         the movie and TV desk, /catalog/ to the music
#                         half's read-only api, which is where the page
#                         lists the music library from
#
# Turning this on turns the desks on for each half that is enabled, and
# the api with the music half. A machine with one half gets a page with
# that half's tabs; the page asks each desk whether it is there.
#
# NOBODY SIGNS IN. Whoever can open the page can retag and move every
# file in both libraries. So the desks listen on this machine only, the
# page is the one way in, and this module opens the page's port to
# nobody until `allowFrom` names the ranges that may reach it. Do not
# put it on a port the internet can reach.
#
# On a television: open http://<this machine>:<port>/ in the TV's
# browser. Every control takes the focus and answers the remote's OK.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.filebort.desk;
  music = config.services.filebort.music;
  video = config.services.filebort.video;

  # An address another program on this machine can connect to, from the
  # address a service listens on.
  local =
    address:
    if
      builtins.elem address [
        "0.0.0.0"
        "::"
        ""
      ]
    then
      "127.0.0.1"
    else if lib.hasInfix ":" address then
      "[${address}]"
    else
      address;

  passOn = address: port: {
    proxyPass = "http://${local address}:${toString port}/";
    extraConfig = ''
      proxy_read_timeout 120s;
    '';
  };
in
{
  options.services.filebort.desk = {
    enable = lib.mkEnableOption ''
      the desk: a page to mark, retag, match and quarantine what is in
      the music, movie and TV libraries (nix/module/desk.nix)
    '';

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../../packages/filebort-desk { };
      defaultText = lib.literalExpression "pkgs.callPackage ../../packages/filebort-desk { }";
      description = "The page: a directory with index.html, index.js and css/.";
    };

    address = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0";
      description = "The address the page is served on.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8610;
      description = "The port the page is served on.";
    };

    allowFrom = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "192.168.8.0/24" ];
      description = ''
        Source ranges the firewall lets reach the page. Empty, the
        default, opens nothing: the page is then reachable from this
        machine alone, or by whatever rule you write yourself. Nobody
        signs in to the page, so name only ranges whose every machine
        may change the libraries.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = music.enable || video.enable;
        message = "services.filebort.desk.enable needs services.filebort.music.enable or services.filebort.video.enable: there is no library for the desk to show.";
      }
    ];

    services.filebort.music.desk.enable = lib.mkIf music.enable (lib.mkDefault true);
    services.filebort.music.api.enable = lib.mkIf music.enable (lib.mkDefault true);
    services.filebort.video.desk.enable = lib.mkIf video.enable (lib.mkDefault true);

    services.nginx = {
      enable = true;
      virtualHosts."filebort-desk" = {
        listen = [
          {
            addr = cfg.address;
            port = cfg.port;
          }
        ];
        root = cfg.package;
        # A batch of four thousand files is named in one request.
        extraConfig = ''
          client_max_body_size 4m;
        '';
        locations = {
          "/" = {
            index = "index.html";
          };
        }
        // lib.optionalAttrs (music.enable && music.desk.enable) {
          "/music/" = passOn music.desk.address music.desk.port;
        }
        // lib.optionalAttrs (music.enable && music.api.enable) {
          "/catalog/" = passOn music.api.address music.api.port;
        }
        // lib.optionalAttrs (video.enable && video.desk.enable) {
          "/video/" = passOn video.desk.address video.desk.port;
        };
      };
    };

    networking.firewall.extraCommands = lib.concatMapStrings (range: ''
      iptables -w -A nixos-fw -p tcp -s ${range} --dport ${toString cfg.port} -j nixos-fw-accept
    '') cfg.allowFrom;
  };
}
