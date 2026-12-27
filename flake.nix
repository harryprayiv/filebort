{
  description = "filebort: a renamer for music, movies and TV";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # nix build            the program and the library, tests run in the build
      # nix run . -- status  the program (it needs its settings; see its usage)
      packages = forAllSystems (pkgs: rec {
        filebort = pkgs.callPackage ./default.nix { };
        default = filebort;
      });

      # The same thing checked: `nix flake check` builds it and runs
      # its tests.
      checks = forAllSystems (pkgs: {
        filebort = self.packages.${pkgs.stdenv.hostPlatform.system}.filebort;
      });

      # Another flake builds on the library (nixtune takes the music
      # modules from here) by taking this flake as an input and calling
      # the same file with its own package set:
      #   filebort = pkgs.callPackage "${inputs.filebort}/default.nix" { };

      # services.filebort: the movie and TV renamer as a service
      # (nix/module/filebort.nix).
      nixosModules = {
        filebort = ./nix/module/filebort.nix;
        default = self.nixosModules.filebort;
      };

      # ghc and cabal with the package's dependencies, and the programs
      # it runs.
      devShells = forAllSystems (pkgs: {
        default = pkgs.haskellPackages.shellFor {
          packages = _: [ self.packages.${pkgs.stdenv.hostPlatform.system}.filebort ];
          nativeBuildInputs = [
            pkgs.cabal-install
            pkgs.ffmpeg-headless
            pkgs.curl
            pkgs.rsync
            pkgs.postgresql
          ];
        };
      });
    };
}
