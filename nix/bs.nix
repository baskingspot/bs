# The bs release that builds bs in the edit loop (justfile), as published.
# .agents/setup installs the same one; keep the two in step.
{ pkgs, system }:
let
  version = "0.2.3";
  host =
    {
      x86_64-linux = {
        name = "linux-x64";
        sha256 = "7fad64570918d50115d2c0bde5a5a53e0311a18bcedcad249438b2d66197fc32";
      };
      aarch64-linux = {
        name = "linux-arm64";
        sha256 = "0c95a6957515d3b7de7c67c04d82472dafefec9fcd2db2858c2b71e248eeb319";
      };
      aarch64-darwin = {
        name = "macos-arm64";
        sha256 = "7f96ddc51de6098e0f9be8418cc73e9ad88d5a3cca07846222f5fc2818d6d5f0";
      };
    }
    .${system};
in
pkgs.stdenvNoCC.mkDerivation {
  pname = "bs-release";
  inherit version;
  src = pkgs.fetchurl {
    url = "https://github.com/baskingspot/bs/releases/download/v${version}/bs-v${version}-${host.name}.tar.gz";
    inherit (host) sha256;
  };
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;
  installPhase = "install -D bs $out/bin/bs";
}
