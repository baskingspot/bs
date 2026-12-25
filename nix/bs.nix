# The bs release that builds bs in the edit loop (justfile), as published.
# .agents/setup installs the same one; keep the two in step.
{ pkgs, system }:
let
  version = "0.2.1";
  host =
    {
      x86_64-linux = {
        name = "linux-x64";
        sha256 = "66a9e35d25532e68dcf5342b95c9e931340c7d1546b805abe731406ac88033ac";
      };
      aarch64-linux = {
        name = "linux-arm64";
        sha256 = "a5d61eb09cf740996cca5fc1939cfd728aa72e76fa9caf496d9248bebf89a516";
      };
      aarch64-darwin = {
        name = "macos-arm64";
        sha256 = "e905a6f6167904064f64760989e76ad58ade2318bec4659115e94618f799d933";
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
