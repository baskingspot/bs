# The bs release that builds bs in the edit loop (justfile), as published.
# .agents/setup installs the same one; keep the two in step.
{ pkgs, system }:
let
  version = "0.2.0";
  host =
    {
      x86_64-linux = {
        name = "linux-x64";
        sha256 = "0c9ec94eb7ee26f2a8f889d7d8f81cc888d1e2df8152a3f3532ec009854eba23";
      };
      aarch64-linux = {
        name = "linux-arm64";
        sha256 = "6e9f8bc8dfb25e44046b321da9e9d1645ed69108c81858de41bd668560ed8d41";
      };
      aarch64-darwin = {
        name = "macos-arm64";
        sha256 = "b95e2a708f508f97efc2a2262325c75c93dadf52dc937f26a504625901f65f6b";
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
