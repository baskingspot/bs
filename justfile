# bs: fast Debug-mode compiler for Zig 0.17 and 0.16. `just --list` shows the recipes.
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

[doc("Debug edit loop: run native unit, property, model and simulation tests, plus bs2's Linux smoke tests")]
[group("test")]
unit *ARGS:
    zig build test-unit --summary failures {{ ARGS }}

# Give Maker enough jobs to start all session shards together.
[doc("Run only bs2's Debug tests and Linux smoke checks")]
[group("test")]
bs2-test jobs="64":
    zig build test-bs2 --seed=0xb52 -j{{ quote(jobs) }} --summary all

[doc("Keep bs2 Debug compilers live. Click Rebuild in Zig's web UI after edits")]
[group("test")]
bs2-live jobs="12":
    zig build test-bs2 --webui=127.0.0.1:0 -fincremental --seed=0xb52 -j{{ quote(jobs) }} --summary all

[doc("Keep a Debug session test compiler live. Pass one or more test name substrings and click Rebuild after edits")]
[group("test")]
[positional-arguments]
bs2-focus +filters:
    #!/usr/bin/env bash
    exec zig build test-bs2-session "${@/#/-Dfilter=}" --webui=127.0.0.1:0 -fincremental --seed=0xb52 --summary all

[doc("Keep the Debug program checker live. Click Rebuild after edits. Pass a case name to replay just that program")]
[group("test")]
bs2-programs case="":
    zig build test-bs2-programs {{ if case == "" { "" } else { quote("-Dcase=" + case) } }} --webui=127.0.0.1:0 -fincremental --seed=0xb52 --summary all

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
    zig build
    bs=$PWD/zig-out/bin/bs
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
ci: test lint ziglint conformance (conformance "--std")

[doc("What the macOS CI job runs: every test step and both conformance measures, in one job")]
[group("ci")]
macos: (test-steps "test-link" "test-run-1" "test-run-2" "test-edit" "test-unit" "test-cache" "test-diag") conformance (conformance "--std")
