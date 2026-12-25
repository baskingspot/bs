# The bs release that builds bs in the edit loop (justfile), as published.
# .agents/setup installs the same one; keep the two in step.
{ pkgs, system }:
let
  version = "0.2.2";
  host =
    {
      x86_64-linux = {
        name = "linux-x64";
        sha256 = "c9fa20ca1bc0d3ac8be5e834b1f4b867fd612fcf78e438d4ec1a38afae9d7a18";
      };
      aarch64-linux = {
        name = "linux-arm64";
        sha256 = "7abe5e24d5bbc253b55a2a50ae173957c6e66662bb1cc6250f153624d71bf961";
      };
      aarch64-darwin = {
        name = "macos-arm64";
        sha256 = "54277845dd972e0593bb746dc4a921731999440469c058df9f6999fe75a7352c";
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
