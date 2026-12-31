# filebort as a service: one module for music, movies and TV.
#
#   services.filebort.music   the music library kept as a database: new
#                             music named from its sound and put away,
#                             every file checked and measured, a
#                             player's page answered (nix/module/music.nix)
#   services.filebort.video   movies and TV: matched to TMDB, renamed,
#                             given NFOs, subtitles and artwork for
#                             Kodi, and put away (nix/module/video.nix)
#
# Each half is enabled by itself and needs nothing of the other. One
# machine can run both, or a player can run the music half alone on
# its own files.
#
# With either half on, `filebort` is on the machine's PATH. It has to be
# run as root, and starts the real program under the account of the
# half that the verb belongs to, with that half's settings:
#
#   sudo filebort music status          as filebort-music
#   sudo filebort music shelved
#   sudo filebort status                movies and TV, as the video account
#   sudo filebort pending
#   sudo filebort movies --dry-run
#   sudo filebort keys
#
# `filebort` with no verb, or `filebort music` with none, lists the verbs
# and needs neither root nor a half to be on.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.filebort;

  off = half: pkgs.writeShellScript "filebort-${half}-is-off" ''
    echo "filebort: the ${half} half is not enabled on this machine (services.filebort.${half}.enable)." >&2
    exit 1
  '';
  music = if cfg.music.runner != null then cfg.music.runner else off "music";
  video = if cfg.video.runner != null then cfg.video.runner else off "video";

  byHand = pkgs.writeShellScriptBin "filebort" ''
    case "''${1:-}" in
      "" | help | --help | -h) exec ${lib.getExe cfg.package} "$@" ;;
    esac
    if [ "$1" = music ] && [ "$#" = 1 ]; then
      exec ${lib.getExe cfg.package} music
    fi
    if [ "$(${pkgs.coreutils}/bin/id -u)" != 0 ]; then
      echo "filebort: run it as root (sudo filebort ...). It starts the program under the account that owns the database." >&2
      exit 1
    fi
    if [ "$1" = music ]; then
      shift
      exec ${music} "$@"
    fi
    exec ${video} "$@"
  '';
in
{
  imports = [
    ./music.nix
    ./video.nix
    ./desk.nix
  ];

  options.services.filebort.package = lib.mkOption {
    type = lib.types.package;
    default = pkgs.callPackage ../../default.nix { };
    defaultText = lib.literalExpression "pkgs.callPackage ../../default.nix { }";
    description = "The filebort package: one program for music, movies and TV.";
  };

  config = lib.mkIf (cfg.music.enable || cfg.video.enable) {
    environment.systemPackages = [ byHand ];
  };
}
