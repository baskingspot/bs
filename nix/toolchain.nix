# bs's upstream Zig release.
#
# A plain function file, not a flake-parts module: flake.nix imports it once
# per system. It carries the tarball names and their sha256 checksums, which
# .agents/setup checks with the same values; keep the two in step.
#
# This is not the org's `zig` flake module. bs pins one exact release, and
# nixpkgs may not carry it, so the toolchain is the official build.
{ pkgs, system }:
let
  version = "0.17.1";
  # The org's pull-through cache in front of the Zig community mirrors. The
  # sha256 below still checks the bytes, so the mirror is not a trust anchor.
  mirror = "https://zig.baskingspot.dev";
  host =
    {
      x86_64-linux = {
        name = "x86_64-linux";
        sha256 = "3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a";
      };
      aarch64-linux = {
        name = "aarch64-linux";
        sha256 = "a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795";
      };
      aarch64-darwin = {
        name = "aarch64-macos";
        sha256 = "75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d";
      };
    }
    .${system};
in
{
  # The binary needs its lib/ beside it: bs finds its std there (`zig env`),
  # and the build finds upstream zig by it.
  zig = pkgs.stdenvNoCC.mkDerivation {
    pname = "zig";
    inherit version;
    src = pkgs.fetchurl {
      url = "${mirror}/zig-${host.name}-${version}.tar.xz";
      inherit (host) sha256;
    };
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;
    installPhase = ''
      mkdir -p $out/bin
      cp -r . $out/zig-${version}
      ln -s $out/zig-${version}/zig $out/bin/zig
    '';
  };

  # The release's source tree, for upstream/: test/behavior for the
  # conformance measure, and upstream's compiler source to read.
  zigSrc = pkgs.stdenvNoCC.mkDerivation {
    pname = "zig-src";
    inherit version;
    src = pkgs.fetchurl {
      url = "${mirror}/zig-${version}.tar.xz";
      sha256 = "1e89bf06610b769a8c77676c6c8d54b093a0db60f4891f2f91014829012f0e24";
    };
    dontConfigure = true;
    dontBuild = true;
    dontFixup = true;
    installPhase = "cp -r . $out";
  };
}
