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

[doc("Debug edit loop: unit tests and compile tests, about 5 s with an installed bs")]
[group("test")]
unit *ARGS: (_steps "test-unit test-compile" ARGS)

[doc("The default suite: everything but the unit tests, other linkers, loaders and CPUs, and the build runner")]
[group("test")]
fast *ARGS: (_steps "test-fast" ARGS)

[doc("The unit tests, the default suite, and what another linker, loader, CPU or build runner must judge. In CI, also upstream's tools compiled by bs")]
[group("test")]
test *ARGS: (_steps if env("CI", "") == "" { "test" } else { "test test-tools" } ARGS)

# The installed bs, a pinned release (.agents/setup, flake.nix), builds bs in
# under a second after an edit, and zig in ten. CI has zig build it, so that a
# bs that miscompiles bs hides nothing. A bs of this checkout is the one under
# test, never the builder. Maker's default job limit runs a step that is ready
# on the thread of the step it waited for, whose other dependants then wait
# too.
[private]
_steps STEPS *ARGS:
    #!/usr/bin/env bash
    set -uo pipefail
    builder=zig
    bs=$(command -v bs || true)
    if [ -z "${CI:-}" ] && [ -n "$bs" ] && [[ $(realpath "$bs") != {{ quote(justfile_directory()) }}/* ]]; then builder=$bs; fi
    log=$(mktemp)
    trap 'rm -f "$log"' EXIT
    if "$builder" build {{ STEPS }} -j$(({{ num_cpus() }} * 2)) --summary all {{ ARGS }} >"$log" 2>&1; then
        grep -E '^Build Summary' "$log"
        # Where the time went.
        sed -nE 's/^[ |]*\+- (.*) ([0-9]+)s( MaxRSS.*)?$/\2 s  \1/p' "$log" | sort -rnu | head -8
        exit 0
    fi
    grep -vE '^[ |]*\+- .* (cached|success|\(reused\)|\(+[0-9]+ more reused dependencies\))' "$log" >&2
    # Annotations are what GitHub's API shows of a job without its log.
    if [ -n "${GITHUB_ACTIONS:-}" ]; then
        tail -c 21000 "$log" | tr -d '\r' | split -C 3500 --filter='printf "::error::%s\n" "$(sed "s/%/%25/g" | sed ":a;N;\$!ba;s/\n/%0A/g")"'
    fi
    [ "$builder" = zig ] || echo "$("$bs" --version) built this. If zig's build passes, that bs is at fault: zig build {{ STEPS }} {{ ARGS }}" >&2
    exit 1

[doc("Check generated programs with upstream, then with bs. Pass part of a case's name to run only those")]
[group("test")]
generated case="":
    zig build test-generated {{ if case == "" { "" } else { quote("-Dcase=" + case) } }} --summary failures

[doc("Some of build.zig's test steps, such as test-link (`zig build --help` describes each)")]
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

[doc("Regenerate build.zig.zon.nix, the Nix package's Zig dependencies, after a dependency bump")]
[group("build")]
zon2nix:
    zon2nix --17 --nix=build.zig.zon.nix build.zig.zon

[doc("Lint Zig, Python, shell, Nix, Markdown, the workflows, and this justfile: ziglint fmt, ruff, shellcheck, nix fmt, oxfmt, actionlint, zizmor, baskingspot-lint, and just --fmt")]
[group("lint")]
lint:
    ziglint fmt --check src build.zig build.zig.zon tools bench
    ruff check
    ruff format --check
    shellcheck .agents/setup test/*/*.sh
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
ci: test (_steps "test-tools") lint ziglint conformance (conformance "--std")

[doc("What the macOS CI job runs: the tests that a Mac can run and both conformance measures, in one job")]
[group("ci")]
macos: (test-steps "test-unit" "test-macos") conformance (conformance "--std")
