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
    # Generates build.zig.zon.nix (`just zon2nix`): the Zig dependencies,
    # transitive ones included, as fixed-output fetches for the package.
    zon2nix = {
      url = "github:jcollie/zon2nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      imports = with inputs.baskingspot.flakeModules; [
        base
        shed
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
              config.devShells.shed
              config.devShells.shell
            ];
            packages = [
              toolchain.zig
              (import ./nix/bs.nix { inherit pkgs system; })
              orgPkgs.zig-bin."0.17".ziglint
              inputs.zon2nix.packages.${system}.zon2nix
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
              # bs needs the upstream compiler, not the shell's cache wrapper.
              BS_ZIG = "${toolchain.zig}/bin/zig";
              ZIG_SRC = toolchain.zigSrc;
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
