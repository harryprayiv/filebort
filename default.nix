# filebort, the renamer: uniDork's movie and TV pipeline
# (src/Filebort/Stages.hs) and nixtune's putting away of new music
# (src/Nixtune/Catalog/Shelve.hs). Built with nixpkgs' Haskell set and
# written out rather than generated, so that evaluating the flake
# builds nothing. The dependency lists mirror filebort.cabal.
#
# The test suite runs in the build. It makes directories under the
# build's temporary directory and runs shell scripts standing in for
# ffprobe and psql; it starts no database and asks nothing of the
# network.
#
# psql, ffprobe, curl, rsync, pg_dump and pg_restore are found on the
# PATH unless FILEBORT_PSQL, FILEBORT_FFPROBE, FILEBORT_CURL,
# FILEBORT_RSYNC, FILEBORT_PG_DUMP and FILEBORT_PG_RESTORE say where
# they are. nix/module/filebort.nix sets all six.
{
  lib,
  haskellPackages,
}:
let
  hp = haskellPackages;
in
hp.mkDerivation {
  pname = "filebort";
  version = "0.1.0.0";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./filebort.cabal
      ./app
      ./src
      ./test
    ];
  };
  isLibrary = true;
  isExecutable = true;
  libraryHaskellDepends = with hp; [
    array
    base
    bytestring
    containers
    directory
    process
    text
    time
    unix
  ];
  executableHaskellDepends = with hp; [
    base
    bytestring
    text
  ];
  testHaskellDepends = with hp; [
    base
    bytestring
    containers
    directory
    hspec
    QuickCheck
    text
    unix
  ];
  # No API documentation is built: nothing reads it, and Haddock
  # warns about every quoted word in a comment that is not a name.
  # nixtune's deck and room packages do the same.
  doHaddock = false;
  homepage = "https://github.com/harryprayiv/filebort";
  description = "A renamer for music, movies and TV";
  license = lib.licenses.agpl3Plus;
  mainProgram = "filebort";
}
