# bs2: Design for Verification

Maximize the production behavior we can verify independently, deterministically and cheaply while preserving production performance. **Prioritize correctness, simplicity, verifiability and performance, in that order.**

## Architecture

- Give each independently verifiable domain its own Zig module. Keep mutable state and dependencies small enough to test the module alone and in composition.
- Use explicit state machines where history or ordering changes the answer. Use ordinary functions for transformations that depend only on their inputs.
- Keep the compiler core sans-I/O. The driver owns files, clocks, processes and threads. The core takes observations and returns decisions. Use the same production code in simulations.
- Name who owns each result, how long it lives, what invalidates it and what survives failure. Bound resource use and define what happens at exhaustion.
- Introduce only the machinery the problem needs. The existing compiler is a reference, not a requirement to preserve its internal boundaries or cache formats.

## Verification

- Derive expectations independently. For example, check incremental reachability against a fresh traversal of the logical program. Sharing the production edge filter can hide the same missing edge in both results. Check reuse separately so rebuilding everything cannot pass.
- Use property tests for input spaces, simple reference models for stateful behavior and deterministic simulation for timing, failures and event order. Record the seed and reduce failures to a small input or event sequence.
- Show that a regression test fails on the original defect or a deliberate mutation. Retire an expensive fixture only when the replacement catches that defect and preserves its distinct observations. Keep real execution for contracts such as ABI and OS loading.
- Build tests and their tools in Debug only, locally and in CI. No nightly CI.

## Performance

- Make construction, execution, observation and reset cheap. Measure verification throughput separately from production compile speed and generated code speed. A cached test result measures none of these.
- Compare alternatives on representative workloads. Preserve fidelity: exercise the same decisions, ownership rules and failure paths that ship.

## First bs2 milestone

Start with Zig 0.17.1 and static x86_64-linux Debug executables. Compile a small in-memory program, edit one declaration, then compare the incremental result with a clean build under different schedules and failures. Verify the executable on Linux. Defer Zig 0.16 in bs2; the product goal remains the latest two releases.

## Existing compiler and compatibility goals

bs is an independent Zig compiler aimed at Go-class compile speed. It does
not track upstream: it compiles two pinned Zig releases, the current one
and the one before it (today 0.17.1 and 0.16.0), each with the std
library shipped with it. When a new release ships, bs adds it and drops
the oldest.

### Existing compiler scope

- Language version: each compilation is in exactly one of the supported
  languages: the newest (0.17) unless the project opts into 0.16 with
  `.zig_version = "0.16"` in its `.bs.zon`. `bs build` reads the root
  package's `.bs.zon`, and dependencies use the root's language;
  `build-exe`, `test` and `run` take `--zig-version`, else the nearest
  `.bs.zon` (found as for lint), else the newest. `minimum_zig_version`
  is a lower bound and selects nothing: when a 0.17 build fails, a
  minimum of 0.16.x notes the `.bs.zon` fix, and one newer than the
  newest release notes that bs doesn't know that release. Each language
  is complete: its syntax, ZIR, semantics, std, compile errors and build
  system, all through bs's own Sema, backends and linkers; C and C++ go
  through the matching release's `zig cc` (`docs/slop/zig-0.16.md`).
- Targets: `x86_64-linux` (static ELF first), `aarch64-macos` (Mach-O,
  dynamically linked against libSystem, ad-hoc code signed), and
  `aarch64-linux` (static ELF, reusing the aarch64 backend and the ELF
  linker; started 2026-11-05).
- bs is the Debug compiler (owner, 2026-11-14: "we should basically only
  use bs when a debug build is used in zig"). It compiles Debug
  compilations on every target, aarch64 included, where upstream's own
  Debug uses LLVM: safety checks on, `builtin.mode == .debug`, and
  always-on optimization sized to compile fast (SSA, register allocation, inlining
  within a budget). Output stays debuggable: line tables, frame pointers,
  inlined frames; a request to omit frame pointers (`-fomit-frame-pointer`)
  is accepted and changes nothing. LLVM-class optimization
  (auto-vectorization, scheduling, heavy loop work) stays upstream's job,
  and bs hands it over itself: upstream zig of the same release compiles
  any compilation in a release mode (ReleaseSafe, ReleaseFast or
  ReleaseSmall, on any module, whether a build.zig hard-codes it or
  `-Doptimize` sets it), any compilation with `-fllvm` (what
  `.use_llvm = true` becomes) in any mode, and any with `-ffuzz` for a
  target other than x86_64-linux, where bs places no coverage points.
  This holds on every target, from the command line and from `bs build`
  steps alike. bs says so: a `note: upstream zig compiles …` on the
  command line, and one `note: upstream zig 0.17.1 compiled N steps: …`
  after `bs build`. Explicit `@Vector` code is lowered to
  SIMD registers (SSE/NEON), as upstream's Debug backend does, not
  scalarized. Cheap analyses that remove provably redundant work (bounds
  checks proven true, common subexpressions, invariant loads) are allowed
  within the compile-time budget; safety checks are never removed unless
  proven, and never move across source lines. Loop unrolling is allowed
  where its measured run-time gain on real programs justifies its
  compile-time and code-size cost (owner, 2026-11-05); report both.
- bs's x86_64 code uses instructions up to x86-64-v2 (SSE4.2). An explicit
  `-mcpu` past that (AVX models, which per-CPU kernel objects ask for) is
  accepted as upstream resolves it: `builtin.cpu` reports it, so the
  program's comptime choices are upstream's, and bs's SSE code runs on that
  CPU. What AVX would change in meaning is refused: vectors over 16 bytes
  passed by value in the C ABI, and YMM or ZMM operands in inline assembly
  (2026-11-05). The native target's host CPU stays clamped to x86-64-v2.
- bs's aarch64 code uses Advanced SIMD (NEON). An `-mcpu` with SVE or SME
  (neoverse_v1 to v3, a64fx) is accepted as upstream resolves it:
  `builtin.cpu` reports it, and inline assembly may use the SVE
  instructions bs's assembler encodes, while bs's own code stays NEON.
  The native host's CPU stays clamped (2026-11-14).
- Release modes are upstream zig's (above): Ghostty's ReleaseFast tool
  executables and libraries and fastmem's release fixtures go to zig. bs
  still compiles two things in a release mode itself, with its one code
  generation and the mode's `builtin.mode` and safety: its own build
  runner (ReleaseSafe, compiled in-process), and any compilation when
  `BS_FALLBACK=off` is set, which bs's tests use.
- C interop is in scope: `-lc`, `@cImport`, and C and C++ source files.
  translate-c (upstream's Aro-based Zig program in `lib/compiler/translate-c`)
  is built by bs itself, so `@cImport` needs no LLVM. C and C++ source files
  are compiled by the user's upstream `zig cc`/`zig c++` (Clang), and C++
  links against libc++ and libc++abi built from the zig lib directory's
  sources as upstream builds them; bs never compiles C or C++ itself.
  musl (`-target x86_64-linux-musl -lc`, libc built from the zig lib
  directory's sources through upstream Clang) follows when a target needs
  it.
- Out of scope unless the user asks: other targets, release-mode code
  generation and LLVM inside bs (both go to upstream zig), the C backend,
  a C or C++ compiler inside bs.
- CLI: drop-in for `zig build-exe`, `zig build-obj`, `zig run`, `zig test`, and `zig build`
  (bs compiles and runs the build runner and serves its compile steps over the
  `--listen=-` compiler protocol). One command is bs's own:
  `bs doc <symbol>`, rockorager's zigdoc rebuilt on bs's frontend
  (owner, 2026-11-24).
- bs's main users are coding agents. Shape compile errors for them, not for
  humans: exact locations, the facts an agent needs to fix the error, and
  fixes where bs knows them, in a form a program can parse. That is the
  command line's shape. Over `zig build`'s `--listen=-` protocol, compile
  errors carry upstream's text, without the `[code]` prefix or bs's
  notes, so that build scripts matching upstream's errors
  (`expect_errors`) see the same text.
- bs may reject more than upstream in two ways. Extra compile errors that
  catch real mistakes are allowed. And when a project asks for it, bs
  enforces ziglint's rules as compile errors on the project's own files,
  never on std or on dependencies. Lint is off unless the project's
  `.bs.zon` has a `lint` section (the schema of `.ziglint.zon`; bs does
  not read a `.ziglint.zon`, which is ziglint's alone); then ziglint
  0.8.1's defaults apply (every rule but Z033) unless that section
  changes them (owner, 2026-11-14). A compilation handed to upstream zig
  gets no lint. `// ziglint-ignore:` comments are the only per-line
  exception, and no flag or environment variable reports a finding
  without failing. ziglint 0.8.1 is the oracle for those rules, as
  upstream zig is for the language. With lint off, everything
  a supported release accepts must still compile and mean the same in
  that language, and each release's std and `test/behavior` must
  compile, since they are the conformance measure.

### Existing compiler architecture

- Frontend: upstream's tokenizer, Ast, Parse, AstGen and Zir of the
  newest supported release, vendored under `frontend/` (the `frontend`
  module, outside `src/` so that ziglint does not hold upstream's code to
  bs's rules) with upstream's notice, widened into one Ast and one ZIR
  that hold every supported release. An older release adds its own
  vendored Parse and builtin table, and AstGen lowers its trees with that
  release's meaning wherever the two differ, as upstream's AstGen of that
  release does (see `docs/slop/zig-0.16.md`). Do not reimplement them.
  Sema branches on the language only where meaning differs.
- Everything after ZIR is bs's own code: semantic analysis and comptime
  (Sema), the typed IR, the backends, and the linkers. A compilation in a
  release mode or with `-fllvm` is not bs's: upstream zig of the same
  release compiles it (see Scope).
- Speed comes from architecture, not micro-tuning:
  - a per-declaration cache persisted on disk across runs, keyed by ZIR
    content and dependencies;
  - analyzing runtime function bodies in parallel;
  - a comptime evaluator that runs compiled bytecode instead of walking ZIR;
  - fast backends: one shared SSA layer with a short, fixed pass list and
    linear-scan register allocation, lowered per architecture;
  - linkers that write their output once.
- Don't defer performance. When a measurable win is available, take it,
  especially in formats and interfaces (Atoms, cache entries, IR) that get
  harder to change once other code depends on them.
- Compile-time speed is a feature. Track it with benchmarks against upstream
  `zig` Debug builds of the same release (self-hosted x86_64 backend), and do not land
  regressions without saying so. Track the speed of the code bs generates
  against upstream Debug and ReleaseSafe builds the same way, and report
  each backend change's compile-time cost next to its run-time win.

## Upstream reference

- `.agents/setup` installs upstream `zig` 0.17.1 on `PATH` and zig 0.16.0
  at `~/.cache/bs/zig-<host>-0.16.0` in orbs, and symlinks their source
  trees at `upstream/` and `upstream-0.16/` (gitignored), which contain
  `src/Sema.zig`, `test/behavior/` and more. On a Mac satellite it leaves
  the owner's `zig` alone; use `~/.cache/bs/zig-aarch64-macos-0.17.1/zig`
  there.
- Upstream `zig` of the same release is the oracle for each language.
  When semantics are unclear, write a small program and compare bs's
  behavior and output with that release's. Do not guess from memory.
- Conformance measure: per language, the share of that release's
  `test/behavior` (and std, compile errors, cases, langref, c-abi) that bs
  compiles and passes on each target. Keep both languages' numbers
  visible. Measure them with `tools/conformance/run.py` (see
  `docs/slop/architecture.md`).
- Upstream is MIT licensed. Copying upstream code is allowed, but keep the
  upstream copyright notice with the copied code. Never send changes upstream;
  Zig does not accept LLM-authored contributions.

## Development

- bs is written in Zig 0.17.1, independently of the languages it
  compiles; its own Zig moves to the newest supported release when that
  release is added. Build with `zig build`; test with `zig build test`.
- A change to the existing compiler's Sema, frontend or caches runs the check chain in
  both languages, once 0.16 has numbers, and reports 0.17 compile-time
  numbers.
- `docs/slop/architecture.md` fixes the existing compiler's boundaries between stages (analysis units,
  InternPool stable hashes, typed IR, Atoms, cache model). Follow it, and
  update it in the same change when a boundary moves.
- Use `-Doptimize=fast` only for separate production benchmarks of bs, never for tests or verification throughput.
- The ziglint rules have their own conformance measure: ziglint 0.8.1's
  test suite, ported in `test/lint/`. Keep it visible. A ziglint release
  with new rules is ported deliberately, with its tests, by bumping the
  oracle version.
- Linux work runs in orbs. Verify aarch64-macos output on a real Mac (a Mac
  satellite for this project), not by inspection alone.
- The justfile is the command interface: `just test`, `just lint`,
  `just ziglint`, `just conformance`, and `just ci`, which runs what CI
  blocks on. Outside an orb, direnv loads the dev shell from `.envrc`, which
  provides the toolchain (the flake fetches the same official Zig build as
  `.agents/setup`; keep the two in step). The shell is already in it, so run
  commands directly. For another directory's dev shell, use
  `direnv exec <dir> <command>`. Run `just fmt` before you commit.

## House conventions

bs lives in the baskingspot org and follows its shape, with these
exceptions, which are deliberate:

- It is a program, not a library: the README does not follow the library
  template, and there is no docs site yet.
- The README has no LLM-disclosure footer.
- It does not use the org's `zig` Nix module, because bs pins one exact Zig
  release and nixpkgs may not carry it.
- The org's ast-grep house rules (`baskingspot-lint`) are library-API rules
  and do not run here. ziglint runs with line length (Z024) off, and CI
  blocks on it.

The rest is the org's:

- Commits are signed, and the subject is one line, `area: summary`. A body
  says why when the subject cannot. Do not rewrite pushed history. GitHub
  rejects an unsigned commit on `main`.
- Format and lint every language that ships or that CI depends on: `ziglint fmt`
  for Zig, ruff for Python, shellcheck for shell. `just lint` runs them.
  `tools/mchunt/` is a test driver and is exempt.
- Pin every GitHub Action by SHA with a version comment. The workflows call
  the shared ones in `baskingspot/gh-actions`.
- Design notes, research, and analysis written by agents go in
  `docs/slop/`. The README is for people and does not link there.
- The repository's GitHub settings come from `baskingspot/.github`. Do not
  change them by hand.
