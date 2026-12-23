# bs2

`zig build bs2` installs `zig-out/bin/bs2`, bs's compiler behind bs2's own driver. It compiles with bs's Frontend, Zcu, Sema and Emit, so a language feature or bug belongs to both (owner, 2026-12-23). bs2 first had a `Sema`, an IR and a backend of its own. They were deleted when bs's proved to compile the real programs that they could not; the last commit with them is `7d1cf021`.

| Part | Where | What it does |
|---|---|---|
| Core | `src/Core.zig` | Runs bs's compiler as a library, without lint or C import |
| Session | `src/bs2/Session.zig` | One build at a time: runs the core, returns its image or diagnostics |
| Driver | `src/bs2/driver` | Arguments, C sources, libc, archives, the compiler protocol |
| Leaves | `src/bs2/common`, `interop`, `build` | Rules the driver needs that touch no file: import graphs, `zig cc` arguments, depfiles, protocol messages |

## A cached build does its own I/O

The session works in one of two ways. Without a cache it touches no disk: the compiler runs on a thread of its own with an `Io` whose file reads wait until the driver supplies the file, and `finish` returns the image. With a cache the compiler gets the real `Io` and reads the sources, bs's incremental cache (`src/Incremental.zig`) and the last output itself, because an edit build that waits for the driver on every stat is no longer fast. The driver always takes the second way unless `BS_CACHE=off` is set. `BS_CACHE_TIMING`, `BS_CACHE_CHECK` and `BS_CACHE_DONOR=off` work as in bs.

Executables and objects are linked straight to their destination. `run` and `test` keep theirs in `<cache>/o/<digest>/`. Under `--listen=-` a compilation has two such directories, and a build that changes the last output writes to the other, as `bs build`'s steps do, so that `zig build --watch` never sees a run step's program change under it. A program with `-lc` and the root of a static library are cached as objects. Zig's libc link runs only when the object, the other inputs or the target changed, and its output is stored under the hash of all of them. A `-fno-emit-bin` check is cached as an object that nobody links, because a check accepts undefined symbols. Every reply, also a failed one, lists the files the build and the last good build read.

A cached build trusts a file only if its inode, size and ctime are the recorded ones. Programs can set an mtime but not a ctime, so a file rewritten in place with its old size and mtime is still read again. std's files are checked like the project's: unlike `bs`, bs2 has no trusted lib directory, which costs an unchanged build about 1 ms. `bs2 build` runs Zig's own Maker, whose cache of `build.zig`'s configuration checks only the mtime, so there that one edit goes unnoticed, as with `zig build`.

An executable is static and at a fixed address, also with `-fPIE`, as with bs. A root file that cannot be read ends the process.

## Zig does what is not bs2's

`build-exe` and `run` also accept C and freestanding C++ sources. Joined or separate `-I` and `-D` options apply in command-line order to every source in the batch. Maker's `-cflags … --` sets additional flags for subsequent files, applied after the shared options. The next group replaces those flags and `-cflags --` clears them. The driver selects Zig 0.17.1 via `BS_ZIG` or `PATH`, runs `zig cc` or `zig c++` in Debug and reads the objects and dependency files before removing the batch directory. `zig build test-bs2-cc` exercises the actual toolchain separately from the edit loop.

`bs2 translate-c api.h -I include -DNAME=leaf` uses that same Zig installation to translate a header to stdout. Zig builds its translator in Debug with `ZIG_DEBUG_CMD=1`. The command preserves the order of include paths and definitions and forwards diagnostics and exit status.

`bs2 build` runs a Zig 0.17.1 build graph on x86_64 Linux. Zig builds Maker and its configurer in Debug, and Maker invokes bs2 for the project's Debug compile steps through `--listen=-`.

## Tests stay cheap

The former core's tests were 300,000 lines, and moving them one by one would have brought back the slow suite that bs2 was started to escape (owner, 2026-12-23). The default suite must take at most 60 s once the compiler is built.

`zig build test-bs2` (`just bs2-test`) is that suite. It holds the leaves' tests, the driver's cached rebuilds, a few command lines, and `test/bs2/corpus`: 5,679 small programs from the former core's tests, compiled as one executable that reports each wrong result by its case's name. To add a program, add a `case_N` to one of the corpus files. Do not add a compile per program: a Debug bs2 takes 4 s for an executable with std's panic handler, and under a millisecond for one more case.

These run on their own:

- `zig build test-bs2-programs` (`just bs2-programs`) checks 15,232 generated programs, first with upstream, then with bs2, each as one test executable. It takes about 55 s.
- `zig build test-bs2-cc` checks C and C++ inputs with the real toolchain.
- `zig build test-bs2-build` checks a project through upstream's Maker.
- `tools/conformance/bs2.py zig-out/bin/bs2` compares upstream's `test/behavior.zig`, or std's tests with `--std`, test by test.
- `tools/conformance/bs2_errors.py` compares compile errors with upstream's.
