# The driver and the tests

One driver takes every command, on every target. Until 2026-12-23 there were two commands, `bs` and a rewrite, `bs2`. bs2 first had a `Sema`, an IR and a backend of its own, which were deleted when bs's proved to compile the real programs that they could not (the last commit with them is `7d1cf021`). Then bs2 took bs's driver too, and with macOS passing it took bs's name.

| Part | Where | What it does |
|---|---|---|
| Driver | `src/cli.zig`, `options.zig`, `compilation.zig`, `protocol.zig`, `BuildRunner.zig` | The command line, one compilation with its cache and link, the compiler protocol, `build` |
| Core and session | `src/Core.zig`, `src/Session.zig` | Compiling from memory, for tests |

Two things changed for people who used `bs` before:

- **Lint is off** (owner, 2026-12-23), so a `lint` section in `.bs.zon` changes nothing. The rules, their driver code and their tests are still there: `zig build -Dlint` builds a bs with them, and `zig build test-lint -Dlint` tests it.
- **std is checked for edits like the project,** because people edit it too. That costs `bs build` about 10 ms with nothing changed and 20 ms after an edit, and `--watch` sees those edits.

## Upstream zig compiles release modes

bs compiles Debug only (architecture.md, "Hand-off to upstream zig"). `bs build-exe -OReleaseFast`, `bs build --release`, `bs build -Doptimize=fast` and a step that build.zig itself makes in a release mode go to upstream zig (owner, 2026-12-25). From 2026-12-24 to 2026-12-25 they were errors, so that one compiler built all of a project, but then `bs build test` failed in projects whose tests include a release build. A Debug program with a release-mode dependency uses bs's backend, which gives each module its mode's safety.

For a day bs had an LLVM step of its own on x86_64 Linux: it wrote LLVM IR from the typed IR and ran LLVM 23.1.8's `opt` and `llc` (`src/llvm_ir/`, last in `b48c2798`). It built all 14 real programs with Zig's output, took 5 to 10% less CPU than Zig through the same LLVM, and its programs ran as fast as Zig's: 1.00 of the time in ReleaseFast and 0.97 in ReleaseSafe over 11 programs. That was too little for a second backend, with its own C calling convention, to be worth keeping while the goals are correctness, Debug compile speed and Debug run time.

Its one gain for Debug programs stayed: compiler_rt's functions as LLVM optimizes them, which upstream Zig now compiles when bs is built (`src/RtCode.zig`; architecture.md, "compiler_rt").

## C functions that bs refuses or that differ

Clang is the reference, because upstream Zig passes vectors of 128-bit integers in registers where Clang has them in memory. Functions that pass or return some vectors fail the build on x86_64 with an error that names the type: vectors of more than one `f80`; vectors of `bool` whose bytes, rounded up to 16, are fewer than the vector's size, such as those of 257 to 384; and vectors of `f80`, of more than one `f128`, or of over 64 `bool`s as variadic arguments. Clang sizes a vector of `long double` by 10-byte elements. For those bool lengths its `sizeof` says 64 bytes, while its arrays and stack arguments take 48. Its variadic calls put those vectors elsewhere than its own `va_arg` reads. With AVX bs also refuses vectors of over 16 bytes (architecture.md, "Where upstream supports more").

A C struct with a `_Float16` field does not match an `extern struct` with an `f16` field on x86_64, in stock Zig either: Clang passes the C one in a vector register, and Zig's as one with a `__fp16` field, in memory. A pointer to the struct avoids it. bs follows stock Zig, whose objects it can be linked with and whose test/c_abi checks this.

Clang disagrees with itself about some variadic calls, and bs then does what its caller or its callee does. With AVX, its `va_arg` can misread a `@Vector(1, u128)` that its own call passed. On any x86_64 CPU it can misread the variadic arguments of a function that has a parameter of over 64 bools. Both fail with Clang on the two sides (`tools/abihunt/hunt.py --bs clang --cc var`).

## `bs build` needs an installed Zig for its files, not to compile

bs compiles Zig's build runner (`Maker.zig`) and each project's `build.zig` itself. It reads std and the runner's sources from an installed Zig 0.17.1's lib directory, and runs that Zig's Clang for C and C++.

A `check` step (`-fno-emit-bin`) is kept in the cache as an object that nobody links, so it accepts undefined symbols, as upstream's does.

## Tests stay cheap

The former core's tests were 300,000 lines, and moving them one by one would have brought back the slow suite that bs2 was started to escape (owner, 2026-12-23). All of `just test` should take well under a minute after an edit to bs (owner, 2026-12-24).

`zig build test-fast` (`just fast`) is that suite. To add a test, take the first of these that can show the defect:

1. A unit test beside the code, or a case in `src/compile_tests.zig`, which compiles in memory: no file, no child. Every `test/diag` program is one, for its own target, except those that import std (`test-fast` compiles those together, once), and so are the links whose result is an error or a symbol in the image. The programs compile against `src/compile_tests/stub_lib`, a std of a few hundred lines, in about 10 ms each; the real std takes a Debug bs 4 s.
2. A `case_N` in `test/programs/corpus`: 5,679 small programs from the former core's tests, compiled as one executable that reports each wrong result by its case's name. One more case costs under a millisecond.
3. A program in `test/run`, when the result is a panic, a signal, a stack trace, or output. `test/programs/programs.zig` compiles them all into one executable, which forks a child for each and compares it with the program's `//!` headers. A `//! link:` header names the C, assembly and Zig objects it links, and `//! frames:` the frames of its trace. A program that exports its own `memcpy` cannot join them: bs then compiles everything twice. Programs with `//! libc: true` are a second executable, linked against glibc and seven shared libraries, one of them bs's own; build.zig (`addPrograms`) compiles it for a CPU with AVX2, for the programs that ask for one.
4. An edit in `src/compile_tests/edits.zig`, when the cache on disk is the subject. The driver runs in the test's process; only what it links runs as a child. `compile_tests/driver.zig` checks what the driver answers a build step.

Start a process, or read and write files, only when nothing in memory can catch the bug (owner, 2026-12-23). What is left is what another program judges:

- `zig build test-link`: `test/run`'s programs for aarch64-linux under qemu, compiled as one executable (`//! targets: x86_64-linux` keeps one out: x86 assembly, or a result that differs), and links that upstream's linker, glibc's loader, musl or an unwinder must accept.
- `zig build test-build`: one `bs build` project, because upstream's build runner is at the other end of the protocol. `BS_BUILD_RUNNER` has bs start the build runner that runs the test instead of compiling one, which takes a Debug bs 5 s on two cores. Its fuzz test panics after a few runs, so it shows that the fuzzer runs and reports, and `compile_tests/driver.zig` that the counters count.

`just test` runs these two, the unit tests and the default suite, and prints its slowest steps. In CI it also runs `zig build test-tools`, as `just ci` does: bs compiles upstream's build runner and translate-c, and they run.

`test/runner.zig` runs the unit and compile tests, a process per CPU, and prints only failures and what those tests wrote. A test that crashes fails alone. `BS_TEST_TIMES=1` lists the slowest tests. After an edit to bs, an installed bs v0.2.1 builds and runs `just test` in 22 s on a 4-core orb and `just unit` in 7 s (2026-12-24).

An installed bs builds all of it when there is one (owner, 2026-12-24): after an edit, bs v0.2.1 compiles a Debug bs in 0.1 s and zig in 10 s, and the code runs two to three times as fast. `.agents/setup` and the dev shell (`nix/bs.nix`) install the same pinned release. CI builds with zig, so a bs that miscompiles bs hides nothing there, and a run that fails under bs names the zig command to compare with. The bs in this checkout is the one under test and never the builder.

These run on their own:

- `zig build test-generated` (`just generated`) checks 15,232 generated programs, first with upstream, then with bs, each as one test executable. It takes about 55 s.
- `zig build test-macos` runs `test/run`'s programs, C, Objective-C and the cache on a Mac.
- `tools/conformance/whole.py zig-out/bin/bs` compares upstream's `test/behavior.zig`, or std's tests with `--std`, test by test.
- `tools/conformance/run.py --bs zig-out/bin/bs` runs the other conformance measures, compile errors among them.
