# bs itself, for `nix run github:baskingspot/bs` and the Cachix cache.
#
# Fast and stripped, as the release binaries are: a debug bs is about
# 10x slower, and nothing here is built to be debugged.
#
# The version comes from build.zig.zon, which is what `bs --version` prints
# and what release-prep.py rewrites. If that line ever stops matching, this
# evaluation fails instead of shipping a stale version.
{
  lib,
  stdenvNoCC,
  callPackage,
  makeWrapper,
  # The pinned upstream release, from nix/toolchain.nix.
  zig,
}:
let
  version = lib.head (
    builtins.match ''[ ]*\.version = "([^"]+)".*'' (
      lib.findFirst (line: lib.hasInfix ".version = " line) "" (
        lib.splitString "\n" (builtins.readFile ../build.zig.zon)
      )
    )
  );
  # The whole tree: build.zig's configure step opens test/ and tools/ while
  # it declares its steps, whether or not this build runs them, so trimming
  # the source makes the configure step panic.
  src = ../.;
  # The Zig dependencies, from build.zig.zon.nix (`just zon2nix` regenerates it
  # after a dependency bump), so that the build needs no network.
  zigPackages = callPackage ../build.zig.zon.nix { zig_0_17 = zig; };
in
stdenvNoCC.mkDerivation {
  pname = "bs";
  inherit version src;
  nativeBuildInputs = [
    zig
    makeWrapper
  ];
  dontConfigure = true;
  dontBuild = true;
  installPhase = ''
    runHook preInstall
    export ZIG_GLOBAL_CACHE_DIR=$TMPDIR/zig-global
    zig build install --prefix $out -Doptimize=fast -Dstrip \
      --cache-dir $TMPDIR/zig-local --system ${zigPackages}
    runHook postInstall
  '';
  # bs compiles Zig 0.17.1's std with the zig beside it, and hands C and C++
  # to that zig's `cc`, so the binary is useless without the release it was
  # built against. Wrapped, `nix run` works on a machine with no zig.
  postFixup = ''
    wrapProgram $out/bin/bs \
      --prefix PATH : ${lib.makeBinPath [ zig ]}
  '';
  meta = {
    description = "Fast compiler for Zig 0.17";
    homepage = "https://baskingspot.dev";
    mainProgram = "bs";
  };
}
