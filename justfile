# bs: fast compiler for Zig 0.17. `just --list` shows the recipes.
# AGENTS.md holds the working conventions.

# Zig builds Maker before build.zig can set the test optimization mode.
export ZIG_DEBUG_CMD := "1"

[private]
default:
    @just --list

[doc("Build bs into zig-out/bin/bs. Time it with -Doptimize=fast")]
[group("build")]
build *ARGS:
    zig build {{ ARGS }}

[doc("A stripped fast bs for TARGET (such as x86_64-linux-musl, aarch64-linux-musl, or aarch64-macos), cross-compiled and installed to DIR/bin. The release workflow ships it")]
[group("build")]
release-build TARGET DIR:
    zig build install -Doptimize=fast -Dstrip -Dtarget={{ TARGET }} --prefix {{ DIR }}

[doc("Debug edit loop: unit tests and the default suite")]
[group("test")]
unit *ARGS:
    zig build test-unit --summary failures {{ ARGS }}

# At its default limit Maker runs a step that is ready on the thread of the
# step it waited for, whose other dependants then wait too.
[doc("The default suite: at most 60 s once the compiler is built")]
[group("test")]
fast:
    zig build test-fast -j$(({{ num_cpus() }} * 2)) --summary failures

[doc("The release modes, through LLVM: test/programs/corpus and upstream's test/behavior and test/c_abi in ReleaseSafe and ReleaseFast")]
[group("test")]
release-modes:
    zig build test-release --summary failures

[doc("Check generated programs with upstream, then with bs. Pass part of a case's name to run only those")]
[group("test")]
generated case="":
    zig build test-generated {{ if case == "" { "" } else { quote("-Dcase=" + case) } }} --summary failures

[doc("Unit tests, run tests, and the end-to-end checks in build.zig")]
[group("test")]
test *ARGS:
    zig build test --summary failures {{ ARGS }}

[doc("Some of the parts of `just test`, as CI's test jobs run them: test-unit, test-run (or test-run-1 and -2), test-edit, test-cache, test-link (or test-link-1 and -2), test-diag (`zig build --help` describes each)")]
[group("test")]
test-steps +STEPS:
    zig build {{ STEPS }} --summary failures

[doc("The conformance measure: upstream's test/behavior compiled by bs, or its std tests with --std (tools/conformance/run.py). Fails when bs passes fewer tests than upstream's baseline")]
[group("test")]
conformance *ARGS:
    tools/conformance/run.py {{ ARGS }}

[doc("Order checks: behavior built four ways on one thread, std built with the comptime evaluator off, eager, and off; each checked node by node against the build before (BS_CACHE_VERIFY=full) and required to give the same binary. Pass --bs <path> to skip building bs")]
[group("test")]
sched-check *ARGS:
    BS_CACHE_CHECK=1 tools/conformance/run.py --default-runner --edit-verify --sched-check {{ ARGS }}
    BS_CACHE_CHECK=1 tools/conformance/run.py --std --sched-check {{ ARGS }}

[doc("Lint Zig, Python, shell, Nix, Markdown, the workflows, and this justfile: ziglint fmt, ruff, shellcheck, nix fmt, oxfmt, actionlint, zizmor, baskingspot-lint, and just --fmt")]
[group("lint")]
lint:
    ziglint fmt --check src build.zig build.zig.zon tools bench
    ruff check
    ruff format --check
    shellcheck .agents/setup tools/*.sh test/*/*.sh
    nix fmt -- --ci
    oxfmt --check README.md AGENTS.md CHANGELOG.md .github
    actionlint
    zizmor .
    baskingspot-lint src
    just --fmt --check

[doc("ziglint with the rules in .ziglint.zon. CI blocks on it")]
[group("lint")]
ziglint:
    ziglint

[doc("ziglint's rules enforced by bs: bs builds every program in the files the lint section of .bs.zon covers (not emitting binaries where it can), so a finding fails the recipe. bench/realworld/vaxis_render.zig (needs libvaxis) and bench/workloads/vaxis-build (its own build root, where bs finds no config) stay unchecked")]
[group("lint")]
lint-bs:
    #!/usr/bin/env bash
    set -euo pipefail
    zig build -Dlint --prefix .zig-cache/lint-bs
    bs=$PWD/.zig-cache/lint-bs/bin/bs
    # bs and its build script.
    "$bs" build --prefix .zig-cache/lint-bs/out
    # Programs build.zig builds only to run them, and the tools' and
    # benchmarks' programs.
    for f in src/bench_link.zig src/bench_intern.zig src/bench_cache.zig tools/edithunt/scan.zig bench/workloads/hello/hello.zig bench/runtime/*.zig; do
        "$bs" build-exe -fno-emit-bin "$f"
    done
    # The conformance test runners, each with a test root.
    for r in tools/conformance/bs_runner.zig tools/conformance/test_runner.zig; do
        "$bs" test --test-no-exec -fno-emit-bin --test-runner "$r" bench/workloads/hello/hello.zig
    done
    # edithunt's swap project, as hunt.py builds it.
    cd tools/edithunt/swap
    deps=(--dep revo=root --dep vm --dep capi)
    "$bs" test --test-no-exec -fno-emit-bin "${deps[@]}" -Mroot=root.zig "${deps[@]}" -Mvm=vm.zig "${deps[@]}" -Mcapi=capi.zig

[doc("Format everything lint checks")]
[group("lint")]
fmt:
    ziglint fmt src build.zig build.zig.zon tools bench
    ruff format
    nix fmt
    oxfmt README.md AGENTS.md CHANGELOG.md .github
    just --fmt

[doc("What CI blocks on: the tests, lint, ziglint, and conformance (behavior and std)")]
[group("ci")]
ci: test (test-steps "test-build" "test-cc" "test-maker") release-modes lint ziglint conformance (conformance "--std")

[doc("What the macOS CI job runs: every test step and both conformance measures, in one job")]
[group("ci")]
macos: (test-steps "test-link" "test-run-1" "test-run-2" "test-edit" "test-unit" "test-cache" "test-diag") conformance (conformance "--std")
