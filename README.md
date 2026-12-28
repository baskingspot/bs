<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/static/logo-dark.svg">
    <img src="docs/static/logo.svg" alt="bs" height="48">
  </picture>
</h1>

bs compiles Zig 0.17.1, with the std library that ships with it, for x86_64 and aarch64 Linux and Apple Silicon macOS. It takes the same commands and flags as `zig build-exe`, `zig build-obj`, `zig run`, `zig test`, and `zig build`, so a project's own `build.zig` builds with it unchanged. Debug builds keep safety checks, line tables and frame pointers. bs compiles Debug only: it hands a release build to upstream `zig` and says so.

Its compile errors are written for coding agents: an exact location, the facts needed to fix the error, and the fix when bs knows it, in a form a program can parse.

bs is incubating.

## Install

bs needs upstream Zig 0.17.1 on `PATH`: it compiles that release's std library, and hands C and C++ sources to its `zig cc`. Without it, or with another version, bs stops and says so. `--zig-lib-dir` or `ZIG_LIB_DIR` point it at a lib directory instead.

With Homebrew, on macOS or Linux:

```sh
brew install --cask baskingspot/tap/bs
```

With [mise](https://mise.jdx.dev), next to the zig it needs, in a project's `mise.toml`:

```toml
[tools]
zig = "0.17.1"
"github:baskingspot/bs" = "latest"
```

With Nix, pinned to a release, which brings the Zig 0.17.1 it needs:

```sh
nix run github:baskingspot/bs/v0.2.3 -- build-exe main.zig
```

Or download `bs-<version>-<platform>.tar.gz` for `linux-x64`, `linux-arm64`, or `macos-arm64` from [the releases](https://github.com/baskingspot/bs/releases), check it against `SHA256SUMS`, and put `bs` on `PATH`.

## Build it

bs builds with upstream Zig 0.17.1:

```sh
zig build -Doptimize=fast
```

The compiler is `zig-out/bin/bs`. A debug build of bs is about ten times slower, so time only a fast one.

C and C++ sources and `-lc` go through upstream's `zig cc`. bs looks for upstream `zig` in `BS_ZIG`, then on `PATH`, where it passes over a `zig` that is bs itself. bs compiles the std library of that zig, which must be 0.17.1; a bs built from source falls back to the lib directory of the zig that built it.

## Use it

```sh
bs new hello        # a small project with tests set up, in ./hello
bs build-exe main.zig
bs run main.zig -- arg
bs test lib.zig
bs build            # in a project with a build.zig
bs build -Doptimize=fast   # a release build, which upstream zig compiles
bs lint             # style and common mistakes, as .ziglint.zon says
```

`bs new` writes a module, a program that uses it, tests that run on [testingx](https://github.com/baskingspot/testingx), an `AGENTS.md`, and two of the [baskingspot skills](https://github.com/baskingspot/skills) for coding agents. The project is ordinary Zig, which `zig build` builds too.

`bs lint` is [ziglint](https://github.com/baskingspot/ziglint), built in: it takes ziglint's options and reads the project's `.ziglint.zon`.

`bs help` lists every command. `bs --version` prints bs's own version; `bs version` prints the Zig version it compiles, as `zig version` does. A release mode such as `-OReleaseFast` goes to upstream `zig`, and so do `-fsanitize-thread` and `-fllvm`, which `.use_llvm = true` in a `build.zig` becomes. bs names what `zig` compiled. A flag that upstream accepts and bs cannot honor yet fails with a message that says so.

## Work on it

Run `just unit` while editing: the unit tests and small programs compiled in the test's own process. `just fast` compiles and checks most test programs, and `just test` runs everything. All of them build bs in Debug, with the pinned bs release that the dev shell installs, which takes under a second after an edit; without one, or in CI, with `zig`.

Direnv loads the dev shell, and `just ci` runs what CI runs. `just` lists the recipes, including `just conformance`, which measures the share of upstream's `test/behavior` that bs passes. In an Amp orb, `.agents/setup` installs the same toolchain without Nix. [`AGENTS.md`](AGENTS.md) has the scope, the architecture decisions, and the working conventions.

## License

MIT. See [`LICENSE`](LICENSE). Code copied from upstream Zig keeps its own MIT notice, in [`LICENSE-ZIG`](LICENSE-ZIG). The logo files in `docs/static/` are baskingspot marks and are not covered by either. See [`docs/static/LICENSE`](docs/static/LICENSE).
