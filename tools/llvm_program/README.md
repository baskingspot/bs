# Whole programs through LLVM 23

`emit-program` turns a Zig root and its imports into one LLVM module.
The Debug emitter builds the unchanged Zig 0.17.1 `zig init` executable
and nine standalone x86-64-v2 Linux workloads.

## A stock Linux main

Run `BS_FALLBACK=off python3 tools/llvm_program/run.py --main` to compare
exit status, stdout and stderr with Zig Debug across three argument and
environment combinations. This check needs LLVM 23 `opt`, `llc` and
`ld.lld` (optionally suffixed `-23`), GNU `as`, and GCC's static libgcc
for `__udivmodti4`. Zig builds the reference separately. Only bs2's
Session supplies functions to the LLVM emitter.

```sh
export BS_FALLBACK=off
zig build test-bs2-llvm-program
mkdir hello && (cd hello && zig init)
zig-out/bin/emit-program --main hello/src/main.zig checked hello.ll upstream/lib/std --dep=hello=root.zig
opt-23 -passes=verify -disable-output hello.ll
llc-23 -O0 -mcpu=x86-64-v2 -filetype=obj hello.ll -o hello.o
as tools/llvm_program/{main,strings,memset}.s -o start.o
ld.lld-23 --eh-frame-hdr -static start.o hello.o "$(gcc -print-libgcc-file-name)" -o app
./app one 'two words'
```

`--main` selects `Session.requestMain`, including bs2's normal process
initializer for `std.process.Init`. `main.s` reads the kernel vectors,
installs the static ELF TLS image and calls the generated wrapper, which
passes the arguments and decodes the result according to Session. The
executable needs `PT_PHDR` for std's stack unwinder. GNU ld can omit it
in static binaries, causing a trap during environment initialization.
Without `--main` the emitter keeps the export-based entry convention.

For a full module graph, put `build-exe` and the original Zig module
arguments after the std directory instead of specifying a separate source:

```sh
zig-out/bin/emit-program --main checked app.ll upstream/lib/std build-exe \
    --dep parser -Mroot=src/main.zig --dep tables=data -Mparser=lib/parser.zig -Mdata=generated.zig
```

bs2's driver resolves `--dep` aliases in the scope of each `-M` module.
The emitter accepts Debug module options only. This form builds the
unmodified [zf CLI](https://github.com/natecraddock/zf/tree/e00f9e978b6a7126d1b35fa8ffd49b62042ad6f3)
with its generated tables and dependencies. Filter mode was compared with
Zig Debug; interactive terminal behavior was not tested.

## Standalone workloads

[KiBi sort](https://github.com/neverclear86/KiBi-Computers/blob/b8efc300b988cf34d72eb3cda412325d5c0a7755/os/bin/sort.zig)
merges two arrays of line records, switching source and destination slices
after each pass. Numeric comparisons parse signed decimals into pairs of
slices. Both compilers use the original command, including `main`, and the
same entry and Linux adapters as `seq`. For this stdin/stdout filter,
`wasi.zig` also supplies blocking reads, `fs.zig` rejects named files and
`-o` with I/O errors, and `memory.zig` treats static storage as committed.
KiBi limits input to 262144 lines and rejects a full 4 MiB buffer before
the next read. It ignores write failures on stdout.

[KiBi seq](https://github.com/neverclear86/KiBi-Computers/blob/b8efc300b988cf34d72eb3cda412325d5c0a7755/os/bin/seq.zig)
parses command-line options and signed fixed-point numbers, scales the
operands, and writes the sequence with optional padding and separators.
Both compilers use the same unmodified application and library sources,
including `kibi.zig`, `cli.zig` and all of `io.zig`. `argv.s` passes Linux
argc and argv to the entry in `seq.zig`. Only the OS interfaces are local:
`process.zig` supplies arguments (4096 strings, 64 KiB including terminators),
`wasi.zig` implements single-vector blocking writes, and `errno.zig` maps
argument and write errors. KiBi's own `process.zig` requires a 32-bit ABI.

[KiBi basename](https://github.com/neverclear86/KiBi-Computers/blob/b8efc300b988cf34d72eb3cda412325d5c0a7755/os/bin/basename.zig)
uses the same entry and OS adapters. Its option parser initializes the
argument index with `@min(1, argv.len)`. The result fits in one bit, so
the emitter checks against 1 before narrowing to the byte carrier.

Livia's freestanding `user/wc.zig` reads stdin in 512-byte chunks and
counts lines, words and bytes. Both compilers use the entire file unchanged,
including `main`. A one-line entry calls it. `sys.zig` replaces Livia's
RISC-V OS interface with Linux read and the one three-decimal print format
used here. Read failure exits 1. Printing is best effort; use blocking I/O.

`paths.zig` sends batches of file names to [globlin](https://github.com/The-King-of-Toasters/globlin/tree/61924270127713e3b4fa5b6ace27abdaf73ef34d).
Its unmodified `match` handles wildcard backtracking, classes, negation and
nested alternatives. The driver reads a sequence of frames on stdin. Each
frame contains a pattern followed by zero or more paths. Prefix the frame
and each string with its byte length as a little-endian u16, excluding the
prefix. Frame payloads can be at most 32766 bytes. Each path produces one
byte, 0 or 1, in order. Read errors, invalid frames and write errors exit
with 1, 2 and 3. Use trusted patterns within globlin's ten-level brace limit.

`adler.zig` streams stdin through Zig 0.17.1's unmodified
`lib/std/hash/Adler32.zig` and writes the checksum as a little-endian u32.
Only the entry point and Linux I/O are ours. The runner copies the module
from the repository's `upstream/` checkout next to the driver in its work
directory and prints its SHA256. Both compilers compile `Adler32.permute`
from that file, including the slice argument, nested loops and inline
unrolling. It needs no other module at runtime. Read and write errors exit
with 1 and 3 respectively.

`lines.zig` counts LF bytes from stdin like `wc -l` and prints the count in
decimal. Four functions handle streaming, counting, formatting and Linux I/O.
The count excludes a final unterminated line. It accepts binary files and
short reads and writes. Read and write failures exit with 1 and 3 respectively.

`match.zig` finds a 256-byte pattern in a noisy 4096-byte signal. Feed it
binary records on stdin, pattern first. For each record it writes the earliest
zero-based offset minimizing the sum of squared byte differences, as one
little-endian u64. It tries all 3841 overlapping windows. Exit status is 0
at a record boundary, 1 on read error, 2 on truncated input and 3 on a failed
or short write. Use blocking files. It accepts short reads but does not retry
interrupted syscalls or handle signals.

## Run from the repository root

Use Zig 0.17.1, Python 3.10+, GNU binutils, `wc`, `cc` (Zig Debug panic
support only), and LLVM 23 `opt` and `llc` on PATH, optionally suffixed `-23`.

```sh
# Debug emitter and unit tests only, no LLVM tools required
ZIG_DEBUG_CMD=1 zig build test-bs2-llvm-program
# Debug verification, including native execution
python3 tools/llvm_program/run.py
# Debug verification followed by the production benchmark
python3 tools/llvm_program/run.py --benchmark --rounds 11
```

The third-party workloads run separately. Supply the pinned source file;
the runner checks its SHA256 before copying it byte for byte. It uses the
repository's Zig 0.17.1 `upstream/` source tree for std and the path corpus.

```sh
git clone https://github.com/SparkBubble/livia-kernel .zig-cache/livia
git -C .zig-cache/livia checkout --detach 8942d294f6a0357a1e36e8f9c7f349f749048b1e
python3 tools/llvm_program/run.py --livia .zig-cache/livia/user/wc.zig --benchmark --rounds 11
```

Omit `--benchmark` for Debug only. The runner checks Zig Debug and the
emitted programs against GNU `wc -lwc` in the C locale on 16 MiB of
repeated Zig `src/Sema.zig`. It replaces VT and FF with spaces in this
corpus because Livia separates words only on space, tab, CR and LF. A
Python regex checks this distinction, binary input and split words.

Use the same checkout for [Livia tail](https://github.com/SparkBubble/livia-kernel/blob/8942d294f6a0357a1e36e8f9c7f349f749048b1e/user/tail.zig):

```sh
export BS_FALLBACK=off
python3 tools/llvm_program/run.py --tail .zig-cache/livia/user/tail.zig
python3 tools/llvm_program/run.py --tail .zig-cache/livia/user/tail.zig --benchmark --rounds 11
```

Both compilers build the unchanged `main`, option parser, heap growth loop
and backward scan. `tail.zig` supplies Linux `brk`, blocking I/O and
arguments for `tail [-n N]` on stdin. It rejects file operands with status
2. GNU `tail` supplies 44 Debug answers including binary inputs around the
64 KiB read and 1 MiB growth boundaries. Check malformed counts and I/O
errors separately. On a lone LF, Livia returns empty output, unlike GNU.

The benchmark reads a seeded 32 MiB file. Its last ten records span 8 MiB
and end without LF. The runner compares the entire suffix after every run.
Wall time includes heap growth, scanning, writing to a pipe and collecting
the output. All four production builds link `argv.s` and `strings.s`.
Replay build time starts with captured bitcode, so it excludes Zig's frontend.

```sh
git clone https://github.com/The-King-of-Toasters/globlin .zig-cache/globlin
git -C .zig-cache/globlin checkout --detach 61924270127713e3b4fa5b6ace27abdaf73ef34d
python3 tools/llvm_program/run.py --globlin .zig-cache/globlin/src/glob.zig --benchmark --rounds 11
```

Without `--benchmark`, only Debug runs. The driver replays 1232 active
literal assertions from globlin's tests, including its two `matchSame`
cases. It also checks ten queries on every file under `lib`, `src` and
`test`, sorted by relative path. Zig Debug supplies the expected result
byte for every query and path. The benchmark times only the tree queries,
including framing and I/O, and compares every byte after each run. All
production variants link the same freestanding `memset` because Zig emits
a call to initialize aggregate storage. No filesystem traversal is timed.

To keep a standalone Debug binary, set `app` to `lines` or `match`:

```sh
app=lines
zig-out/bin/emit-program tools/llvm_program/$app.zig proved app.ll
opt-23 -passes=verify -disable-output app.ll
llc-23 -O0 -mcpu=x86-64-v2 -filetype=obj app.ll -o app.o
as tools/llvm_program/start.s -o start.o
ld --defsym=entry=$app start.o app.o -o $app
./lines < README.md
wc -l < README.md
```

## Run KiBi seq, basename and sort

```sh
git clone https://github.com/neverclear86/KiBi-Computers .zig-cache/kibi
git -C .zig-cache/kibi checkout --detach b8efc300b988cf34d72eb3cda412325d5c0a7755
python3 tools/llvm_program/run_seq.py .zig-cache/kibi
python3 tools/llvm_program/run_seq.py .zig-cache/kibi --benchmark --rounds 11
python3 tools/llvm_program/run_seq.py .zig-cache/kibi --app basename
python3 tools/llvm_program/run_seq.py .zig-cache/kibi --app basename --benchmark --rounds 11
python3 tools/llvm_program/run_seq.py .zig-cache/kibi --app sort
python3 tools/llvm_program/run_seq.py .zig-cache/kibi --app sort --benchmark --rounds 11
```

The runner verifies SHA256 for the application and a manifest of 25
library files before installing the two extra adapters for sort.
Zig Debug and both checked and proved Debug IR
at LLVM -O0 and -O3 must agree
on stdout, stderr and exit status, including usage errors, overflow and
`/dev/full`. Only `--benchmark` adds Zig ReleaseFast and a runtime control
replaying its raw bitcode with the same LLVM -O3 as bs2. All timed
builds link the same freestanding `strlen` and
`memcpy` helpers. One warm-up precedes randomized, CPU-pinned rounds. Build
time includes assembly through linking with a fresh Zig local cache. Run time
includes process startup and regular-file output for `seq -w -s, -125000.00
.25 124999.75`. The runner compares all 11 MB against Debug and an independent
Python sequence outside the timer.

The `basename -s .zig` benchmark passes all 886 Zig files under
`upstream/lib` as sorted paths relative to `upstream`. Python's `Path.stem`
supplies an independent answer. The sub-millisecond run includes Python
argument handling and process launch, so it cannot isolate loop speed.

The `sort -nu -t: -k2,2` benchmark reads 100003 records from a cached
file. Seed 430 generates integer cents rendered with varying trailing zeros.
Python keeps the first row for each integer and sorts those integers to
check stable deduplication independently of the decimal parser. The odd
number of merge passes also exercises the final copy back. Debug cases
include binary input, missing newlines, invalid options, storage limits
and sizes on both sides of the 8192-record allocation boundary.

## The backend lowers the whole call graph

A fresh session supplies every body through `Session.next`. The emitter
indexes jobs by ticket and looks up their direct relocations in the same
revision. It checks each direct call's argument and result widths against the
resolved definition. For the workloads the shared assembly entry calls the linker's choice of
export (`fn () usize`) and exits with its result. Other programs can use the
same stub or supply their own. No application names are built into the emitter.

The scalar subset includes 8/16/32/64-bit integer carriers, checked signed
and unsigned arithmetic, wrapping arithmetic with optional overflow flags,
signed truncating division, unsigned division and remainder,
bitwise operations, ordinary left and signed and unsigned right shifts,
comparisons, casts, branches, loops and joins, stack
slots, loads and stores, integer atomics, direct and indirect calls and
Linux syscalls. Pointers use
64-bit carriers. Valid memory and pointer ranges are the source's obligation.
Checks trap without Zig panic text. The emitter targets closed programs, not
interoperation with arbitrary C objects. Pass a std directory after the
output path to resolve `std:` imports and optionally `--dep=name` to bind
one named module to a sibling `name.zig` or `--dep=name=file.zig` for a
different path relative to the source directory. Error statuses use normal
returns. The active error trace follows calls through a thread-local pointer
in executables and a global pointer in single-threaded standalone workloads.
The emitter supports private read-only, writable and zero-filled storage,
including absolute 64-bit data pointers with offsets and callback tables. Packed LLVM fields
preserve the original byte layout. Dynamic `@memcpy` retains Sema's length
and overlap checks: two unsigned saturating subtractions give the absolute
distance between addresses. The emitter also supports disjoint fixed copies,
partial Debug fills, 8/16-byte snapshots, byte equality, mask reductions
and scans, byte-vector AND, packed dword arithmetic, exact shifts and
saturating left shifts. Scalar f32 and f64 arithmetic, comparisons, casts,
`@min`, `@max`, `@floor`, `@ceil`, `@trunc`, `@sqrt`, `@round`, `@sin`, `@cos`,
`@exp` and `@log` use integer carriers. For the last five, LLVM can emit calls to
the math runtime. To supply Zig 0.17.1's
Debug compiler-rt, replace the assembly and link steps above with:

```sh
zig build-obj -Odebug -target x86_64-linux -mcpu=x86_64_v2 -fcompiler-rt tools/llvm_program/strings.s -femit-bin=runtime.o
as tools/llvm_program/{main,memset}.s -o start.o
ld.lld-23 --eh-frame-hdr -static start.o hello.o runtime.o "$(gcc -print-libgcc-file-name)" -o app
```

Unary and binary f80 and f128 operations use bs2's existing two-word
math ABI. For example, `std.json` rounds binary128 values when parsing
decimal tokens as integers. Build the Debug helpers below and add `math.o`
before `runtime.o` on the link line for programs that use them:

```sh
zig build-obj -Odebug -target x86_64-linux -mcpu=x86_64_v2 src/bs2/math_runtime.zig -femit-bin=math.o
```

`proved` passes a parameter as `float` or `double` if a scalar float
operation reads it, or if its function only hands it on to such a parameter.
Integer bits would cross register files on both sides of the call. Exports
and functions whose address is taken keep integer parameters, because an
indirect call knows only widths. The choice cannot change a value: LLVM's
bitcasts keep every bit, including those of signaling NaNs.

Calls pass an `extern struct` of integers over 8 bytes as separate words.
Up to 16 bytes, the record uses two registers if both are free, otherwise
the stack. Larger records always use the stack. The callee must be an export
whose integer parameters list the register words first, then the stack words.
For example, `extern fn f(Big, u64, u64, u64, u64, u64, u64) u64` can call
an export with the six scalars followed by the three words of `Big`. The
emitter rejects a record on the stack while a register remains free, a final
word of 3, 5, 6 or 7 bytes, more than 64 words and two-register results.

The emitter rejects unresolved
strong calls, variadic calls, floating-point register ABIs and other
unimplemented IR before writing the output file.
Limits: 4096 files of up to 16 MiB each, 64 KiB per stack slot or fixed
copy, no stack probing.

`checked` always lowers ordinary IR. Other modes try the [reduction
recognizer](../llvm_reduction/) on each leaf with a u16 length and a proven
u32 bound. `unchecked` keeps a wide sum without overflow checks,
`flags` adds no-wrap flags, and `proved` also narrows to u32. In the matcher,
65,535 squared differences of at most 65,025 each fit.

Inside other functions, `flags` and `proved` mark additions and
multiplications as no-wrap and drop sign checks where the same compiler
module bounds a sum over a one-block loop. The native backend drops the
same checks. A length without a small bound, such as a slice's `usize`,
gives no such proof.

In `proved` mode the module also bounds the offsets such a loop adds to
each base defined before it. If the base plus its largest offset fits, no
address in the loop wraps. LLVM checks that once per base, before the loop.
The original check stays in place and traps only if the first check failed
and the address wraps, so the order of traps and writes cannot change. Since
the first check is loop-invariant, `opt -O3` splits the loop on it and can
vectorize the half without checks. The module offers a guard only if it
removes the last trap from the body, for at most four bases and offsets
below half the address space. `usize` lengths, bounds checks and bodies with
branches or calls keep their old code. The Debug driver runs `spans.zig`
with and without the guard. It compares the file each loop leaves behind
with a bytewise model for overlapping and wrapping ranges.

For a byte slice indexed immediately on the true edge of `i < len`,
`proved` compares `i` with `min(len, 2^64 - base)`. Saturating the second
operand at `maxInt(usize)` leaves the minimum unchanged even at base zero.
LLVM can compute that limit once before a scan. A failed comparison exits
normally when `i >= len` and traps otherwise. This checks only addresses
actually formed, even if the scan stops before the end of the slice.

For a constant stride greater than one, the largest index that fits is
`(maxInt(usize) - base) / stride`. Its successor also fits. When the slice
check, multiply and pointer addition are adjacent, `proved` checks the
index once against the smaller of that exclusive limit and the slice
length. LLVM can reuse the limit across indices into the same slice.
For checked `usize` subtraction, `proved` traps when `lhs < rhs` before
emitting `sub nuw`, so LLVM can track a descending index without wrap.

When a dynamic loop body starts by forming `a + i` and `b + i` before any
effects, the larger unsigned base gives the limit for both. Only the two
matched byte addresses can use that proof. For a zero-based forward copy
with no other effects or carried values, `proved` emits one private loop
per module so LLVM need only vectorize it once. It copies the prefix that
fits before trapping on overflow. It makes no disjointness assumption:
overlapping views still see earlier writes, and `@memcpy` keeps its own
overlap check before the loop.

When the header defines `i`, later uses of that loop parameter also have
the header comparison available. For the same base, length and index,
`proved` branches on that result again at the access. LLVM can discard
the branch in `i < s.len and s[i] >= '0' and s[i] <= '9'`. After the loop,
`s[i]` still traps on exhaustion, after any intervening writes.

For dynamically indexed stack slots, `proved` tells LLVM that the base
address has a clear sign bit on x86-64 Linux. After inlining, LLVM can
combine that fact with an index range to prove that addition cannot wrap.
This gives no bound on a caller-supplied pointer. Taking the integer address
of every slot for this purpose would inhibit scalar replacement. For a
constant Debug fill starting at a stack slot, `proved` also exposes the
exact byte range with `llvm.memset.inline` if it fits the slot and is at
most 512 bytes. Larger or unknown fills keep `rep stosb` to bound code size.

The native backend and `proved` query the same `integer_facts` module on
validated IR. It borrows the function for one block at a time. Both backends
can omit checks for guarded indices, repeated bounds checks, and arithmetic
that fits the logical Zig type. LLVM gets `nuw` or `nsw` only for the matching
unsigned or signed operation. An unchecked input, wrapping operation or
observable overflow bit still has its original semantics. `checked` keeps
the checks as an independent comparison.

In ordinary IR, `flags` and `proved` also recognize counters that start at
zero and advance at most once per iteration of an unsigned `i < n` loop.
Since the counter never exceeds `i`, adding one cannot overflow. LLVM can
then turn a conditional increment into a comparison and an addition without
a branch. `proved` also expresses indexed memory addresses as `getelementptr`
after the checked address calculation. This exposes the stride for scalar
loads and stores and for both ends of fixed-size aggregate copies.
Compare `checked`, `flags`, `proved-scalar` and `proved` on `lines`.

The native and LLVM backends share one recognizer for byte copies and swaps
in either direction, and one set of conditions for widening those of a small
fixed size. In `proved` mode, LLVM can load and store a full vector when both
ranges fit the address space and no byte is read again after it changed. A
copy may overlap a source above its destination. A swap needs disjoint ranges
or one range swapped with itself, as sorting often does. Otherwise the
original loop still runs. This preserves the effect of earlier stores
on later reads, including when the two ranges differ by only one byte.

`proved` can carry a counter across batches. It starts at zero, bounded by
an unsigned total. Before the inner loop, a checked `total + n` reserves
room for at most `n` increments. The outer back edge must carry both the
new total and the resulting counter. Every other back edge must leave both
unchanged. Independently, for a prefix of a stack array, the slice check
proves `n <= slot_bytes / stride`. On the true edge of `i < n`, adding
`i * stride` to the slot address cannot wrap. The total and slice checks
remain. Compare `flags`, `proved-scalar` and `proved` on Livia.

`proved` also uses the true edge of a checked unsigned `i + span <= len`.
In a block reached only by that edge, adding a constant through `span`
cannot wrap. Indexing against the same length requires a strictly smaller
offset. A single-block inner loop can use a window of `stride` elements
when its cursor starts at `i`, its counter runs from zero to a constant
trip count by ones, and `stride <= span / trips`. At iteration `k` the
cursor is `i + k * stride`, so even the last window fits. Extra incoming
edges invalidate this argument. The guard stays in place. For byte offsets
in that window from one base, checking the largest offset actually used
against `maxInt(usize) - base` covers every smaller one. The check runs at
the first address calculation and never crosses a store, volatile read,
call or other observable effect.

Debug checks compare all applications with Zig Debug and independent Python
oracles. They cover binary data, ties, boundary offsets, decimal transitions,
I/O errors, an overflow trap, repeated same-signature calls, and a renamed
stride-two reduction that must fall back to checked code.

## What the benchmark measures

The line counter and checksum read the same seeded 64 MiB file and must
match `wc -l` and Python's `zlib.adler32` respectively. Debug also checks
lengths on either side of the 16-byte unroll, the 5552-byte reduction
interval and the 16384-byte read buffer.
The matcher reads 384 distinct records from a cached
file, compares 377,585,664 byte pairs and writes 3072 bytes to a pipe. A
seeded generator flips one bit in every eighth pattern byte. It checks that
no other window can tie or win using a partial sum lower bound, falling back
to exhaustive search when needed. Every run must return the exact expected
bytes. Run time includes launch, I/O and exit. Input preparation and output comparison are outside the timer.

The driver pins to one CPU, warms each variant once, shuffles builds and
runs separately with seed 430, and prints medians and inclusive quartiles.
Full build wall time includes assembling the entry, reading source, frontend,
proof and IR emission where applicable, optimization, object generation and
`ld -s`. Zig gets a fresh local cache per build; global and OS caches are warm.
Both target x86-64-v2 without stack probing or stack protectors. Compiler
installation and building the Debug emitter itself are outside the timer.
The experimental path pays for separate `opt -O3` and `llc -O3` processes
and intermediate files. The Zig baseline uses `zig build-obj -OReleaseFast
-fllvm -fstrip` and the same assembler and linker. Compare `.text` as well as
ELF size: Zig's unwind table can cost a page. `zig-no-unwind` disables it.

`replay` uses Zig's unoptimized ReleaseFast bitcode in the same external LLVM
pipeline. Only tail also times the build from bitcode. Both `-scalar` rows turn off
loop vectorization as Zig 0.17.1 does; other passes may still use SIMD.
Replay may warn about unrecognized disabled CPU features. Results apply to
these workloads only.
