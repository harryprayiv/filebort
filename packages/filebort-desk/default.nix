# The desk's page: a Deku application (PureScript) that speaks to the
# two desks and the catalog's api through three paths beside it, which
# the host's nginx passes on (nix/module/desk.nix). Built into index.js
# beside index.html and css/.
#
# Built as nixtune's page is (nixtune, packages/nixtune-web/default.nix),
# from spago.lock directly, with nothing but nixpkgs. Each registry
# package in the lock is one fixed-output fetch of the registry's
# tarball, checked against the `integrity` hash the lock records, so the
# inputs are pinned by content and the build runs with the network off.
# No npm, no node_modules. The compiler is upstream's static release of
# purs 0.15.16 (./purs.nix says why it is not nixpkgs' purescript) and
# the bundler is nixpkgs' esbuild; spago itself is not needed to build.
# spago remains the tool that EDITS the lock: `spago install` in this
# directory, then commit spago.yaml and spago.lock together.
#
# The page's rules are tried in the build: test/ModelSpec.purs runs
# under node with no browser and no library, and a case that fails
# stops the build.
{
  lib,
  stdenvNoCC,
  callPackage,
  fetchurl,
  esbuild,
  nodejs,
}:
let
  purs = callPackage ./purs.nix { };

  lock = builtins.fromJSON (builtins.readFile ./spago.lock);

  # Every package the lock resolves. Only registry packages are
  # supported; a git or local dependency would need its own fetch, and
  # none is used.
  packages = lib.mapAttrsToList (
    name: p:
    assert lib.assertMsg (p.type == "registry")
      "filebort-desk: spago.lock entry ${name} has type ${p.type}; only registry packages are fetched here";
    {
      inherit name;
      tarball = fetchurl {
        url = "https://packages.registry.purescript.org/${name}/${p.version}.tar.gz";
        hash = p.integrity;
      };
    }
  ) lock.packages;

  # The registry packs each tarball as one directory, <name>-<version>/,
  # holding src/ and the manifest. Each is unpacked under deps/<name>/
  # with that directory stripped, so the compile glob is the same for
  # all.
  unpack = lib.concatMapStringsSep "\n" (p: ''
    mkdir -p deps/${p.name}
    tar -xzf ${p.tarball} -C deps/${p.name} --strip-components=1
  '') packages;
in
stdenvNoCC.mkDerivation {
  pname = "filebort-desk";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./src
      ./test
      ./index.html
      ./css
    ];
  };

  nativeBuildInputs = [
    purs
    esbuild
    # Runs test/ModelSpec.purs in the build. Not in what is installed.
    nodejs
  ];

  buildPhase = ''
    runHook preBuild

    ${unpack}

    purs compile 'src/**/*.purs' 'test/**/*.purs' 'deps/*/src/**/*.purs'

    # purs writes ES modules into files named .js; this tells node so.
    echo '{ "type": "module" }' > package.json
    echo 'import { main } from "./output/ModelSpec/index.js"; main();' > check.mjs
    node check.mjs

    # The bundle starts from Main, which does not import the tests, so
    # none of them reach index.js.
    echo 'import { main } from "./output/Main/index.js"; main();' > entry.js
    esbuild entry.js \
      --bundle \
      --minify \
      --platform=browser \
      --format=iife \
      --outfile=index.js

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp index.html index.js $out/
    cp -r css $out/
    runHook postInstall
  '';

  meta = {
    description = "filebort's desk: a page to mark, retag, match and quarantine what is in the libraries";
    license = lib.licenses.agpl3Plus;
    platforms = purs.meta.platforms;
  };
}
