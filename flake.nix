{
  # The org's binary cache, so `nix run` fetches bs instead of building it.
  # Nix asks once whether to accept these settings from a flake.
  nixConfig = {
    extra-substituters = [ "https://baskingspot.cachix.org" ];
    extra-trusted-public-keys = [
      "baskingspot.cachix.org-1:4KDZc1xfJdL8VGAOZo1SkOgZlqMNH+thBzux9J66EjU="
    ];
  };

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-parts.follows = "baskingspot/flake-parts";
    baskingspot = {
      url = "github:baskingspot/nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = with inputs.baskingspot.flakeModules; [
        base
        shell
      ];

      # bs runs on x86_64 Linux and Apple Silicon macOS, and builds for
      # aarch64 Linux too, so a native aarch64 Linux host gets a shell.
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];

      perSystem =
        {
          pkgs,
          config,
          system,
          ...
        }:
        let
          # The pinned upstream Zig release (nix/toolchain.nix).
          toolchain = import ./nix/toolchain.nix { inherit pkgs system; };
          orgPkgs = pkgs.extend inputs.baskingspot.overlays.default;
        in
        {
          packages.zig = toolchain.zig;
          packages.default = pkgs.callPackage ./nix/package.nix { inherit (toolchain) zig; };

          devShells.default = pkgs.mkShell {
            inputsFrom = [
              config.devShells.base
              config.devShells.shell
            ];
            packages = [
              toolchain.zig
              orgPkgs.zig-bin."0.17".ziglint
              pkgs.python3
              pkgs.ruff
            ]
            # Runs aarch64-linux test binaries here, as .agents/setup's
            # qemu-user-static does in orbs. A native aarch64 host needs no
            # emulator.
            ++ pkgs.lib.optionals (pkgs.stdenv.hostPlatform.isLinux && pkgs.stdenv.hostPlatform.isx86_64) [
              pkgs.qemu-user
            ];
            env = {
              ZIG_DEBUG_CMD = "1";
              ZIG_SRC = toolchain.zigSrc;
            }
            # bs's release modes run on x86_64 Linux only.
            // pkgs.lib.optionalAttrs (system == "x86_64-linux") {
              BS_LLVM = "${toolchain.llvm}/bin";
            };
            shellHook = ''
              if [ ! -e upstream ] || [ -L upstream ]; then
                ln -sfn "$ZIG_SRC" upstream
              fi
            '';
          };
        };
    };
}
