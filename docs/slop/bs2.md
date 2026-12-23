# bs2

`zig build bs2` installs `zig-out/bin/bs2`, the command that will replace `bs`. It is bs's compiler and driver with a few differences, so a language feature or bug belongs to both (owner, 2026-12-23). bs2 first had a `Sema`, an IR and a backend of its own. They were deleted when bs's proved to compile the real programs that they could not; the last commit with them is `7d1cf021`.

| Part | Where | What it does |
|---|---|---|
| Driver | `src/cli.zig`, `options.zig`, `compilation.zig`, `protocol.zig`, `BuildRunner.zig` | bs's own: the command line, one compilation with its cache and link, the compiler protocol, `build` |
| Front | `src/Front.zig` | What bs2 changes in that driver |
| Release | `src/Release.zig`, `src/LlvmTools.zig`, `src/llvm_ir/` | The release modes on x86_64-linux, through LLVM's `opt` and `llc` |
| Core and session | `src/Core.zig`, `src/bs2/Session.zig` | Compiling from memory: LLVM IR for `Release.zig`, and images for tests |

## One driver, four differences

bs2 has bs's options, linkers, C and C++ support and cache, so a project builds with `bs2 build` if it builds with `bs build`. It first had a small driver of its own, which knew 40 options, linked libc through `zig cc` and let upstream Zig compile the build runner. Six of 12 real projects failed on an option it did not know, and nothing in it was better than bs's part for the same job, so it was deleted.

`Front.bs2` names what is left:

- **No lint.** A `lint` section in `.bs.zon` changes nothing (owner, 2026-12-23).
- **std is checked for edits like the project.** bs trusts the default zig lib directory; bs2 stats its files, which costs `bs2 build` about 10 ms with nothing changed and 20 ms after an edit, and reports them to `--watch`.
- **Release modes stay in bs2.** On x86_64-linux `-Ofast`, `-Osafe` and `-Osmall` go through bs's LLVM IR, never to upstream Zig. `-fllvm` asks for nothing by itself.
- **Its name.**

## Release modes

`Release.compile` analyzes the whole program into LLVM IR on every build and keeps LLVM's object under the hash of that IR. A second compilation without Zig code then links the object as it would link one of C's: into a static or glibc or musl executable, a shared library, an archive, or an object. So whatever bs can link in Debug works in a release mode too. compiler_rt is compiled the same way in ReleaseFast, once per bs2 and target, and linked as an archive. An unchanged build is answered from the record of its inputs, as position-independent builds are.

The root module's mode decides. A Debug program with a release-mode dependency uses bs's backend, which gives each module its mode's safety. Other targets refuse the release modes.

`-femit-llvm-ir=<path>` writes the IR. `BS_LLVM` names a directory with `opt` and `llc` to use instead of the installed ones.

### What LLVM gets

`llvm_ir/Module.zig` writes types, constants, data, symbols and line tables as LLVM text, and `llvm_ir/FuncGen.zig` each function, after `prove`. bs2 tells LLVM as much as it knows, and uses the latest LLVM (owner, 2026-12-23). A function that cannot be lowered fails the build and says why. Without debug info `llvm_ir/merge.zig` then keeps one of each set of equal functions and constants.

Values up to a register's size are LLVM values, slices and other pairs are two of them, and the rest are memory. An aggregate is read where it is when nothing can write that memory before its last use, and a `const` local with one initializer is that value's memory. Otherwise it is copied when loaded.

LLVM also gets facts, each kind behind a field of `Facts` so that it can be measured and tested alone. The unproven ones stay out: `dereferenceable` on `*T`, `noundef`, enum ranges in ReleaseSafe, and `readonly` on every `*const T`. The arms Zig marks unlikely, errors among them, are unlikely here too. Without that LLVM left zwasm's interpreter calls in place, and `fib(30)` took 1.44 times as long as Zig's.

In a labeled switch, `continue :label x` branches straight to its case. When two or more places continue with a value, each jumps through one shared table, as in upstream's code. Through one dispatch block instead, `ziggy fmt` executed 16% more instructions.

ReleaseSafe also touches each page of a large frame, so that a stack overflow hits the guard page, and with libc checks for overrun buffers on return. As in Zig, release modes have error return traces only with `-ferror-tracing`.

`BS_LLVM_WITHOUT` names facts and steps to leave out (`all`, `merge`, `forward`, `prune`, `thread`, or a field of `Facts`).

### What Zig's release modes have and these lack

- `-fsanitize-thread`, `-ffuzz`, link-time optimization, and CPUs past x86-64-v2 are refused.
- `-fno-stack-check`, `-fno-stack-protector`, `-fno-omit-frame-pointer` and `-mno-red-zone` are accepted and change nothing.
- Debug info has functions, inlined calls and lines, but no variables or types: a debugger cannot print locals.
- ReleaseFast drops frame pointers, which Zig keeps. Stack traces do not need them, but a profiler that walks frames does.
- `@cVaArg` of an aggregate, address spaces other than the generic one, and `@byteSwap` of a vector fail the build.

## Unproven checks

`--unproven` lists the safety checks in the program's own files that the compiler could not prove away (`src/Unproven.zig`). It needs a Debug build that generates code, and leaves the cache alone, because only functions a build generates are seen.

## `bs2 build` needs an installed Zig for its files, not to compile

bs2 compiles Zig's build runner (`Maker.zig`) and each project's `build.zig` itself, as `bs build` does. It still reads std and the runner's sources from an installed Zig 0.17.1's lib directory, and runs that Zig's Clang for C and C++.

A `check` step (`-fno-emit-bin`) is kept in the cache as an object that nobody links, so it accepts undefined symbols, as upstream's does.

## Tests stay cheap

The former core's tests were 300,000 lines, and moving them one by one would have brought back the slow suite that bs2 was started to escape (owner, 2026-12-23). The default suite must take at most 60 s once the compiler is built.

`zig build test-bs2` (`just bs2-test`) is that suite. It holds a test that compiles from memory, the driver's cached rebuilds, a few command lines, and `test/bs2/corpus`: 5,679 small programs from the former core's tests, compiled as one executable that reports each wrong result by its case's name. To add a program, add a `case_N` to one of the corpus files. Do not add a compile per program: a Debug bs2 takes 4 s for an executable with std's panic handler, and under a millisecond for one more case.

These run on their own:

- `zig build test-bs2-release` (`just bs2-release`) runs the corpus and upstream's `test/behavior` in ReleaseSafe and ReleaseFast, and the corpus once more with every fact and step that is optional left out. It also checks an error return trace and a stack overflow.
- `zig build test-bs2-programs` (`just bs2-programs`) checks 15,232 generated programs, first with upstream, then with bs2, each as one test executable. It takes about 55 s.
- `zig build test-bs2-cc` checks C and C++ inputs with the real toolchain.
- `zig build test-bs2-build` checks a project through upstream's Maker.
- `tools/conformance/bs2.py zig-out/bin/bs2` compares upstream's `test/behavior.zig`, or std's tests with `--std`, test by test.
- `tools/conformance/run.py --bs zig-out/bin/bs2` runs bs's conformance measures with bs2, compile errors among them.
