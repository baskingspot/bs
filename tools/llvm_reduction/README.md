# LLVM 23 reduction benchmark

Run from the repository root on x86-64-v2 Linux with Zig 0.17.1, Python 3.10+,
`cc`, GNU binutils and LLVM 23 (`opt-23` and `llc-23`, or `opt` and `llc` on
`PATH`). No downloads or LLVM libraries linked into bs2. No default build or CI step runs the experiment.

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
reference. It covers tails, overlap, maximum inputs, all 65,536 pairs of
byte values, both sides of the u32 bound, checked fallback and three distinct
arithmetic traps.

## What changes between kernels

`Session.next` supplies the actual bs2 worker inputs for `dot.zig` and
`distance.zig`. The emitter accepts only a four-block reduction with at most
64 values. Each fixture promises two readable, possibly overlapping spans of
`n` bytes. IR widths alone cannot establish pointer validity. The index starts
at zero, increments by one and stops before `n`. A zero-seeded u64 sum
accumulates products of bytes or squared differences between them. The
emitter rejects products of distinct signed differences: their product can
be negative, so the cast to u64 can fail.

| Variant | Arithmetic |
| --- | --- |
| checked | i64 with overflow traps, without Zig panic diagnostics |
| unchecked | plain i64, a control valid only on nonoverflowing inputs |
| flags | i64 with proved unsigned no-wrap (`nuw`) |
| proved | i32 with the same `nuw`, zero-extended on return |

`src/bs2/compiler/reduction` recognizes the loop and proves its bounds
before either emitter or the native x86 backend runs. `reduction.zig` here
only checks the leaf ABI and expresses the proof as types and flags.

The proof bounds every intermediate, even before multiplication by zero.
For a `u16` length it checks that 65,535 terms fit in u32. A `usize` length
needs a runtime guard. A difference is between −255 and 255, so its square
is at most 65,025. In `proved`, at most 66,051 such terms fit in u32. The
emitter divides the maximum sum by the term bound ahead of time, then
compares `n` with that limit once. Larger rows take the checked i64 path.
`flags` uses the corresponding u64 limit. The dot product isolates `nuw`
from narrowing; the distance comparison includes the guards and fallback.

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
- Fast and Safe are stock upstream objects. Each search links its variants
  against the same optimized `search.o` without LTO. Process CPU time covers
  256 queries over 4096 rows of 256 synthetic bytes, best-row selection and
  checksum, excluding initialization and printing. The largest dot product
  must give checksum `14344746901033943397`, and the smallest squared distance
  must give `7785924770134295377`. Sizes count the `kernel` symbol only.
  These two searches do not measure whole applications.
