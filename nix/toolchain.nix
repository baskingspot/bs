# bs's upstream Zig release.
#
# A plain function file, not a flake-parts module: flake.nix imports it once
# per system. It carries the tarball names and their sha256 checksums, which
# .agents/setup checks with the same values; keep the two in step.
#
# It also carries LLVM's `opt` and `llc`, which bs's release modes run.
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

  # LLVM's `opt` and `llc`, of the release that src/LlvmTools.zig names;
  # nixpkgs carries another one. The tarball holds all of LLVM, so it is
  # streamed, and the hash is of the two tools.
  llvm =
    let
      llvmVersion = "23.1.8";
      name = "LLVM-${llvmVersion}-Linux-X64";
      tools =
        pkgs.runCommand "llvm-tools-unpatched-${llvmVersion}"
          {
            nativeBuildInputs = [
              pkgs.curl
              pkgs.cacert
              pkgs.zstd
            ];
            outputHashMode = "recursive";
            outputHash = "sha256-EsXpjAHnruH6pHzqxXvWO0ONE2UWZax5BTF21Y3+mlY=";
          }
          ''
            set -o pipefail
            mkdir $out
            curl -fsSL https://github.com/llvm/llvm-project/releases/download/llvmorg-${llvmVersion}/${name}.tar.zst |
              zstd -d --long=31 |
              tar -x -C $out --strip-components=1 ${name}/bin/opt ${name}/bin/llc
          '';
    in
    pkgs.stdenv.mkDerivation {
      pname = "llvm-tools";
      version = llvmVersion;
      src = tools;
      nativeBuildInputs = [ pkgs.autoPatchelfHook ];
      buildInputs = [
        pkgs.stdenv.cc.cc.lib
        pkgs.zlib
      ];
      dontConfigure = true;
      dontBuild = true;
      dontStrip = true;
      installPhase = "cp -r . $out";
    };
}
