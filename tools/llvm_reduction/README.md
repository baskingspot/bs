# LLVM 23 reduction benchmark

Run from the repository root on x86-64-v2 Linux with Zig 0.17.1, Python 3.10+,
`cc`, GNU binutils and LLVM 23 (`opt-23` and `llc-23`, or `opt` and `llc` on
`PATH`). No downloads, LLVM libraries linked into bs2, or changes to native
code generation. No default build or CI step runs the experiment.

```sh
# Only the Zig tests and emitter, without external LLVM tools:
ZIG_DEBUG_CMD=1 zig build test-bs2-reduction
# Also verify LLVM IR and run the Debug differential and trap tests:
python3 tools/llvm_reduction/run.py --verify-only
# Run those checks first, then measure production optimization and execution:
python3 tools/llvm_reduction/run.py --rounds 11
```

The driver uses a temporary directory under `.zig-cache`. To inspect the IR,
run `zig-out/bin/emit-reduction` from the first command in an empty directory.
It writes one `.ll` file per variant. The emitter and tests always use Debug.
The differential harness uses `llc -O0`, Zig Debug and a reverse-order 128-bit
reference. It covers tails, overlap, maximum inputs, the exact u32 bound,
checked fallback and three distinct arithmetic traps.

## What changes between kernels

`Session.next` supplies the actual bs2 worker input for `dot.zig`. The emitter
validates it and recognizes only a four-block unsigned reduction with at most
64 values. The fixture promises two readable, possibly overlapping spans of
`n` bytes. IR widths alone cannot establish pointer validity. A u16 index
starts at zero, increments by one and stops before `n`. A zero-seeded u64 sum
accumulates expressions of widened byte loads, literals, checked additions
and multiplications. Other shapes fail closed.

| Variant | Arithmetic |
| --- | --- |
| checked | i64 with overflow traps, without Zig panic diagnostics |
| unchecked | plain i64, a control valid only on nonoverflowing inputs |
| flags | i64 with proved unsigned no-wrap (`nuw`) |
| proved | i32 with the same `nuw`, zero-extended on return |

The proof bounds every intermediate, even before multiplication by zero,
then multiplies the term bound by 65535. Both proof variants require success.
The extra Debug fixtures use checked i64 if the proof fails. Compare flags
to unchecked for the flag alone, proved to flags for narrowing, and proved
to checked for the combined effect.

## Reading the measurements

The driver pins to the first permitted CPU (use `taskset` to choose another),
warms each variant once and shuffles each round with seed 430. It prints
medians and inclusive quartiles in milliseconds.

- `opt -O3` and `llc -O3` wall times include startup and file I/O. A separate
  `opt -time-passes` run gives pass CPU time. Replay rows feed upstream Zig's
  **unoptimized** ReleaseFast and ReleaseSafe bitcode through the same LLVM 23
  pipeline. `scalar-Fast` uses the ReleaseFast input with loop vectorization
  disabled, as in Zig 0.17.1's `src/zig_llvm.cpp`. Compare it with `replay-Fast`
  to separate the pipeline change from the effect of the proof. Safe includes
  panic support, so its module is much larger. These
  times exclude the frontend, proof, emission and linking. They do not measure
  end-to-end compilation or the optimizer embedded in Zig.
- Fast and Safe are stock upstream objects. Every object links separately
  against the same optimized `search.o` without LTO. Process CPU time covers
  256 queries over 4096 rows of 256 synthetic bytes, best-row selection and
  checksum, excluding initialization and printing. Each run must reproduce
  checksum `14344746901033943397`. Sizes count the `kernel` symbol only.
  Results describe this bounded search, not general Zig performance.
