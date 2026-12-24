# The driver, the release modes and the tests

One driver takes every command, on every target. Until 2026-12-23 there were two commands, `bs` and a rewrite, `bs2`. bs2 first had a `Sema`, an IR and a backend of its own, which were deleted when bs's proved to compile the real programs that they could not (the last commit with them is `7d1cf021`). Then bs2 took bs's driver too, and with macOS passing it took bs's name.

| Part | Where | What it does |
|---|---|---|
| Driver | `src/cli.zig`, `options.zig`, `compilation.zig`, `protocol.zig`, `BuildRunner.zig` | The command line, one compilation with its cache and link, the compiler protocol, `build` |
| Release | `src/Release.zig`, `src/LlvmTools.zig`, `src/llvm_ir/` | The release modes on x86_64-linux, through LLVM's `opt` and `llc` |
| Core and session | `src/Core.zig`, `src/Session.zig` | Compiling from memory: LLVM IR for `Release.zig`, and images for tests |

Two things changed for people who used `bs` before:

- **Lint is off** (owner, 2026-12-23), so a `lint` section in `.bs.zon` changes nothing. The rules, their driver code and their tests are still there: `zig build -Dlint` builds a bs with them, and `zig build test-lint -Dlint` tests it.
- **std is checked for edits like the project,** because people edit it too. That costs `bs build` about 10 ms with nothing changed and 20 ms after an edit, and `--watch` sees those edits.

## Release modes

`Release.compile` analyzes the whole program into LLVM IR on every build and keeps LLVM's object under the hash of that IR. A second compilation without Zig code then links the object as it would link one of C's: into a static or glibc or musl executable, a shared library, an archive, or an object. So whatever bs can link in Debug works in a release mode too. compiler_rt is compiled the same way in ReleaseFast, once per bs and target, and linked as an archive. An unchanged build is answered from the record of its inputs, as position-independent builds are.

The root module's mode decides. A Debug program with a release-mode dependency uses bs's backend, which gives each module its mode's safety. A release build that bs cannot do itself, for another target, with an option listed below, or on a machine without LLVM 23.1.8's `opt` and `llc`, goes to upstream Zig (architecture.md, "Hand-off to upstream zig").

A Debug program on x86_64-linux uses LLVM for its compiler_rt functions alone, when LLVM is installed (`src/RtCode.zig`; architecture.md, "compiler_rt").

`-femit-llvm-ir=<path>` writes the IR. `BS_LLVM` names a directory with `opt` and `llc` to use instead of the installed ones.

### What LLVM gets

`llvm_ir/Module.zig` writes types, constants, data, symbols and line tables as LLVM text, and `llvm_ir/FuncGen.zig` each function, after `prove`. bs tells LLVM as much as it knows, and uses the latest LLVM (owner, 2026-12-23). A function that cannot be lowered fails the build and says why. Without debug info `llvm_ir/merge.zig` then keeps one of each set of equal functions and constants.

Values up to a register's size are LLVM values, slices and other pairs are two of them, and the rest are memory. An aggregate is read where it is when nothing can write that memory before its last use, and a `const` local with one initializer is that value's memory. Otherwise it is copied when loaded.

The value or local of a function's last `return` is built in the memory for the result, also inside an optional or error union. LLVM does that alone only for the result of another call. A local of at most 128 bytes keeps memory of its own, because LLVM moves fields to registers only there: in place, the line and column that `superhtml` counts made its formatter 1.6 times slower. zwasm pops a 2.6 KB frame per call and drops it: in ReleaseSafe the two copies took 40% of `fib(30)`, and with one left LLVM inlines the function and drops that one too.

LLVM also gets facts, each kind behind a field of `Facts` so that it can be measured and tested alone. The unproven ones stay out: `dereferenceable` on `*T`, `noundef`, enum ranges in ReleaseSafe, and `readonly` on every `*const T`. The arms Zig marks unlikely, errors among them, are unlikely here too. Without that LLVM left zwasm's interpreter calls in place, and `fib(30)` took 1.44 times as long as Zig's.

In a labeled switch, `continue :label x` branches straight to its case. When two or more places continue with a value, each jumps through one shared table, as in upstream's code. Through one dispatch block instead, `ziggy fmt` executed 16% more instructions.

ReleaseSafe also touches each page of a large frame, so that a stack overflow hits the guard page, and with libc checks for overrun buffers on return. `-f[no-]stack-check`, `-f[no-]stack-protector`, `-m[no-]red-zone` and `-f[no-]omit-frame-pointer` change that per module, with Zig's defaults (`Frontend.CodeFlags`). As in Zig, release modes have error return traces only with `-ferror-tracing`.

`BS_LLVM_WITHOUT` names facts and steps to leave out (`all`, `merge`, `forward`, `prune`, `thread`, `in_result`, or a field of `Facts`).

### What Zig's release modes have and these lack

- `-fsanitize-thread`, `-ffuzz` and link-time optimization: such a build goes to upstream Zig.
- Debug info has functions, inlined calls and lines, but no variables or types: a debugger cannot print locals.
- Address spaces other than the generic one, and the calling conventions `x86_64_vectorcall`, `x86_64_regcall_v3_sysv` and `x86_64_interrupt`, fail the build.
- C functions that pass or return some vectors fail the build with an error that names the type, on every CPU, and in Debug on x86_64 too, but for the last two kinds: vectors of more than one `f80`; vectors of `bool` whose bytes, rounded up to 16, are fewer than the vector's size, such as those of 257 to 384; vectors of `f80`, of more than one `f128`, or of over 64 `bool`s as variadic arguments; vectors of over 16 bytes in the Windows convention; and vectors of over 64 `bool`s with `preserve_none`, on which LLVM, and so Clang, crashes. Clang sizes a vector of `long double` by 10-byte elements. For those bool lengths its `sizeof` says 64 bytes, while its arrays and stack arguments take 48. Its variadic calls put those vectors elsewhere than its own `va_arg` reads. The Windows signatures differ from Clang's too.

### C vectors

`FuncGen.passing` and `result` give C functions of vectors the LLVM signatures Clang gives them, and LLVM assigns the registers. `c_abi.Free` counts the registers as Clang does to decide what goes in memory, shared with bs's own backend. With AVX a vector of up to 32 bytes is an argument in a register, with AVX-512 one of up to 64, and others are in memory. Clang is the reference, because upstream Zig passes vectors of 128-bit integers in registers where Clang has them in memory. Clang returns every vector as an LLVM value and does not count the pointer that LLVM may add among the arguments, so bs does the same. bs's own backend refuses all of these with AVX (architecture.md, "Where upstream supports more").

A C struct with a `_Float16` field does not match an `extern struct` with an `f16` field on x86_64, in stock Zig either: Clang passes the C one in a vector register, and Zig's as one with a `__fp16` field, in memory. A pointer to the struct avoids it. bs follows stock Zig, whose objects it can be linked with and whose test/c_abi checks this.

Clang disagrees with itself about some variadic calls, and bs then does what its caller or its callee does. With AVX, its `va_arg` can misread a `@Vector(1, u128)` that its own call passed. On any x86_64 CPU it can misread the variadic arguments of a function that has a parameter of over 64 bools. Both fail with Clang on the two sides (`tools/abihunt/hunt.py --bs clang --cc var`).

`preserve_none` has other registers for a 4-byte integer than for an 8-byte one, so the integer that a word of a struct becomes matters: it is as wide as the word's first field if the rest is padding (`c_abi.intWordBytes`).

With `preserve_none`, Clang 22, which Zig 0.17.1 bundles and a build's C is compiled with, passes the address of an argument in memory while it has a general register for it, and LLVM 23 always the argument itself. bs does as Clang 22, and counts the twelve registers for that (`c_abi.Free.none`). It refuses an `i128` with one of them left, on which LLVM 23 and Clang 22 can crash, and an argument in memory with one left if LLVM may have taken that for a vector result. An object that a newer Clang compiled expects the other.

## `bs build` needs an installed Zig for its files, not to compile

bs compiles Zig's build runner (`Maker.zig`) and each project's `build.zig` itself. It reads std and the runner's sources from an installed Zig 0.17.1's lib directory, and runs that Zig's Clang for C and C++.

A `check` step (`-fno-emit-bin`) is kept in the cache as an object that nobody links, so it accepts undefined symbols, as upstream's does.

## Tests stay cheap

The former core's tests were 300,000 lines, and moving them one by one would have brought back the slow suite that bs2 was started to escape (owner, 2026-12-23). The default suite must take at most 60 s once the compiler is built.

`zig build test-fast` (`just fast`) is that suite. From an empty cache `just fast` takes 41 to 44 s on a 4-core orb, and plain `zig build test-fast` 50 to 56 s, because its job limit keeps ready steps waiting (2026-12-23). To add a test, take the first of these that can show the defect:

1. A unit test beside the code, or a case in `src/compile_tests.zig`, which compiles in memory: no file, no child. Every `test/diag` program is one, for its own target, except those that import std (`test-fast` compiles those together, once), and so are the links whose result is an error or a symbol in the image. The programs compile against `src/compile_tests/stub_lib`, a std of a few hundred lines, in about 10 ms each; the real std takes a Debug bs 4 s.
2. A `case_N` in `test/programs/corpus`: 5,679 small programs from the former core's tests, compiled as one executable that reports each wrong result by its case's name. One more case costs under a millisecond.
3. A program in `test/run`, when the result is a panic, a signal, a stack trace, or output. `test/programs/programs.zig` compiles them all into one executable, which forks a child for each and compares it with the program's `//!` headers. A `//! link:` header names the C, assembly and Zig objects it links, and `//! frames:` the frames of its trace. A program that exports its own `memcpy` cannot join them: bs then compiles everything twice. Programs with `//! libc: true` are a second executable, linked against glibc and seven shared libraries, one of them bs's own; build.zig (`addPrograms`) compiles it for a CPU with AVX2, for the programs that ask for one.
4. An edit in `src/compile_tests/edits.zig`, when the cache on disk is the subject. The driver runs in the test's process; only what it links runs as a child. `compile_tests/driver.zig` checks what the driver answers a build step.

Start a process, or read and write files, only when nothing in memory can catch the bug (owner, 2026-12-23). What is left is what another program judges:

- `zig build test-link` takes about 20 s: programs for aarch64-linux under qemu, compiled as one executable, and links that upstream's linker, glibc's loader, musl or an unwinder must accept.
- `zig build test-build` takes about 10 s: one `bs build` project, because upstream's build runner is at the other end of the protocol.

`just test` runs these two, the unit tests and the default suite.

These run on their own:

- `zig build test-release` (`just release-modes`) runs the corpus and upstream's `test/behavior` in ReleaseSafe and ReleaseFast. It also checks an error return trace and a stack overflow.
- `zig build test-generated` (`just generated`) checks 15,232 generated programs, first with upstream, then with bs, each as one test executable. It takes about 55 s.
- `zig build test-macos` runs `test/run`'s programs, C, Objective-C and the cache on a Mac.
- `tools/conformance/whole.py zig-out/bin/bs` compares upstream's `test/behavior.zig`, or std's tests with `--std`, test by test.
- `tools/conformance/run.py --bs zig-out/bin/bs` runs the other conformance measures, compile errors among them.
