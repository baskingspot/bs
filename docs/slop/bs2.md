# bs2: a compiler over revisions

Design for the `bs2` branch. Run `just bs2-test` for the bs2 Debug suite. The existing compiler remains the reference.

`zig build bs2` installs `zig-out/bin/bs2`. On x86_64 Linux, try `bs2 run app.zig` or `bs2 build-exe app.zig` with `pub fn main() u8 { return 42; }`. An exported `main` still takes precedence, and `-fentry=<name>` selects only exports. Otherwise the root's `pub fn main()` can return `void` (exit 0), `u8` (the exit status), `!void` or `!u8`. Errors exit 1 without printing an error name or return trace. Eleven `!u8` programs matched Zig 0.17.1 exit codes both as executables and as objects linked by `ld`. Zig also accepts `noreturn`, outside this slice.

`pub fn main(init: std.process.Init.Minimal)` borrows `init.args.vector` and `init.environ.block.slice` from the Linux stack. The entry stub skips the null after the arguments and counts environment entries up to their own null. The environment slice permits an index equal to its length to read that sentinel. Both a bs2 executable and a system-linked object matched Zig on 49 combinations of argument and environment counts. An alias must resolve to the same declaration as `std.process.Init.Minimal`, even after an edit. `init.args.iterate()` uses the standard library's `skip` and `next` methods. Each argument, including an empty one, retains its zero sentinel.

For `pub fn main(init: std.process.Init)`, bs2 compiles `process_start.zig` as part of the same program. The wrapper receives `Minimal`, builds the arena, allocator, threaded I/O, environment map and preopens, then calls the application's `main`. It converts the result to an exit status before tearing down the owners. The unmodified Zig 0.17.1 starter application matched Zig's stdout and stderr with empty arguments and arguments containing spaces.

Private helpers can borrow `Minimal` or just a slice of its argument vector. A file filter passed `args[2..]` to a helper and matched a byte model on 314 inputs, including empty arguments and lines split across reads. A pipe check observed a complete line before end of input.

Programs can open a file named on the command line, stream its bytes and close it on each return from a loop. The compiler follows Zig's own `std.os.linux.openat`, `read`, `write` and `close` declarations. A file copier matched Zig on 114 cases as both an executable and a system-linked object, including non-ASCII paths, missing files and a directory read. A stdin filter matched on 270 cases, including every nonzero argument byte and inputs larger than a megabyte.

`std.Io.Writer.fixed` can write bytes and slices into caller storage. Its callback table refers to functions that take the writer itself by pointer. Checking that signature needs the identity of the pointed-to type, even when its layout is still being computed. A nested scope in `defaultRebase` temporarily hides the tail of the buffer. Its deferred store restores the tail both after a drain and before propagating an error. A byte model checked 78 `fixedDrain` cases against both Zig and bs2, including partial writes.

The x86_64 backend lowers the volatile Linux `syscall` template with up to six arguments. The last three use R10, R8 and R9. An in-memory native probe replaces the syscall instruction with register stores. The IR interpreter never executes host syscalls. A separate executable checked `preadv` and a file mapping at different nonzero offsets against Zig.

Zero-parameter `callconv(.naked)` definitions returning `void`, `noreturn` or a single-register integer can contain volatile assembly statements. Sema lowers them to a separate instruction list with no SSA values or stack frame. It accepts immediate and register `movl`, register and base-displacement `movq`, immediate `andq` and `subq`, register `testq`, `xorl`, `popq` and indirect `callq`, `syscall`, `ret` or `retq`, and `ud2`. A `jz` to a single-digit forward label names an instruction in the same template. The x86_64 emitter binds its displacement after encoding, starts at the first instruction and appends `ud2` for implicit unreachable. Zig code can call through an explicit cast to a callable prototype. IR replay rejects these bodies.

A compile-time `if` can select an assembly statement. `.cfi_undefined %%rip` emits no code. The atom retains the first byte offset at which the caller's return address becomes undefined. Both ELF writers emit an `.eh_frame` entry for that span, starting with the SysV entry rule and ending the caller chain at the directive. Objects relocate the entry against `.text`. Executables index entries in text order through `PT_GNU_EH_FRAME`. This covers explicit return-address cutoffs, not general CFI or unwinding through arbitrary stack adjustments.

`bs2 build-obj math.zig` emits a relocatable `math.o` with all exports and their local dependencies. As in Zig, a public Zig `main` also demands `_start`, even in an object. A private `main` does not. The system linker produced working static executables for five startup cases. Local references use PC32; calls to globals use PLT32. A system-linked C caller checked two exports on 8,192 pairs of 64-bit arguments.

`bs2 build-lib math.zig` puts the same relocatable object in `libmath.a`. Its GNU index includes only defined global symbols. Both a system-linked C caller and a Zig build graph using `addLibrary` and `linkLibrary` consumed these libraries. A static library can also include explicit object files and objects compiled from C sources, even without a Zig root. The writer preserves member boundaries and order. It cannot emit a shared library.

`-fno-emit-bin` checks executables, objects, static libraries and tests without generating or linking them. The driver still reports semantic errors. Maker receives a digest for a successful check, even though there is no output file.

Executable and object output share a DWARF 4 writer. The prologue names the declaration. Sema marks definitions and block exits with declaration-relative lines, so moving an unchanged function reuses its code and rows. The x86 emitter records line changes only when it emits instructions. Expanded inline bodies use the caller's line. Object files relocate the compilation unit's section offsets, low and high addresses, and the start of the line program. Linking a bs2 object directly or from an archive recovers its rows by text offset. One span can include a private helper from another file. Foreign objects still use the member name and line one.

`build-exe` and `run` accept explicit `.o` and `.a` paths. An `extern fn` supplies a signature without creating a codegen job. Every link sees the current object bytes, even when the Zig sources are unchanged. A six-argument call and a call through another C function returned 167 with direct objects, a two-member archive and the system linker. Global functions can refer to read-only data, writable data and BSS across objects and archive members. The static linker resolves PC32 displacements and replaces supported GOT loads with direct addresses. A mixed Zig and C image with 1 MiB of zero-filled data took 9,281 bytes on disk.

Initialized data can hold absolute 64-bit pointers into data sections or to the start of a function. The resolver follows these references into archives. A pointer to a local helper names the containing code span and an offset. It never publishes the helper's name. Two C objects with identically named static helpers returned 45, matching the system linker for both direct and archive inputs. The ELF writer fills the slots after placing every section. The UBSan runtime remains unsupported.

With `-lc`, bs2 compiles the Zig program to an ELF relocatable object with a C `main` entry point. The driver passes that object and snapshots of the other link inputs, in order, to Zig 0.17.1 for the C startup files and final link. Zig never sees the application's Zig sources. On x86_64 Linux, GNU executables use dynamic glibc and musl executables use static musl. The driver bypasses the executable cache because it does not track changes to the runtime files. A mixed Zig and C program checks callbacks, `errno`, buffered output and exit handlers on both paths in `test-bs2-cc`.

Both commands also accept C and freestanding C++ sources. Joined or separate `-I` and `-D` options apply in command-line order to every source in the batch. Maker's `-cflags … --` sets additional flags for subsequent files, applied after the shared options. The next group replaces those flags and `-cflags --` clears them. The driver selects Zig 0.17.1 via `BS_ZIG` or `PATH`, runs `zig cc` or `zig c++` in Debug and reads the objects and dependency files before removing the batch directory. `zig build test-bs2-cc` exercises the actual toolchain separately from the edit loop. In one `--listen=-` session a header edit changed the result from 42 to an error, then 19, then 42 again. The server reported the header on every update and never replaced the first image with a failed build.

`bs2 translate-c api.h -I include -DNAME=leaf` uses that same Zig installation to translate a header to stdout. Zig builds its translator in Debug with `ZIG_DEBUG_CMD=1`. The command preserves the order of include paths and definitions and forwards diagnostics and exit status.

Measure native conformance with `zig build bs2` and `python3 tools/conformance/bs2.py --native zig-out/bin/bs2`. Zig 0.17.1 and bs2 each compile the unmodified `upstream/test/behavior.zig` root for x86_64-linux-musl Debug. Zig's runner determines which tests apply and which skip. The comparison runs the bs2 image by index and matches full names and outcomes, regardless of discovery order. Missing, extra or duplicate tests fail the check. Keep this separate from the fast edit loop and the per-file sweep: combining files changes which callbacks can run.

`zig build coverage-bs2` compiles and links each Zig 0.17.1 behavior file as an independent test root. It inventories top-level tests before asking the session to compile. A failed file contributes no linked tests. The baseline was 0 of 122 roots, with 2,258 tests and 11 additional files without top-level tests. Nested imports brought that to 1 root and 1 test. This is a measure of reach, not a count of passing tests. It runs no images and stays out of the edit loop. Separately, `bs2 test upstream/test/behavior/decltest.zig` runs that first root unmodified.

The default sweep uses `upstream/test` as the module directory and `behavior` as the subtree, matching the imports in `behavior.zig`. Pass `directory subtree` after the options to do this for another suite. Each file keeps its module-relative path for imports, embedded files and type names. The sweep does not run the importing harness or apply its target filters. Pass just `directory` for standalone roots like `bs2 test file.zig`. Both modes report the same subtree-relative paths and file-local test names.

`zig build coverage-bs2 -- --individual` retries each top-level test in blocked files by its root ZIR declaration index, valid only for the same source and language. The session still follows imports and compiles required code and exports. Only the selected test becomes a test root. Count imported tests only when visiting their own file as a root. Whole-file attempts retain normal `bs2 test` discovery. Neither attempt runs code.

`zig build coverage-bs2 -- --execute` runs one test per process on x86_64 Linux. Each process has five seconds to exit with exactly one matching status byte, the same default budget as the native comparison. It runs a whole-file image directly only if it contains a single root test and no imported tests. Otherwise it uses exact retries even for fully linked files. After adding layout queries, the whole-file singleton passed. Exact retries added 25 passes and 8 skips. The compiler blocked 2,224 of 2,258. Exact selection accounted for all 197 previously ambiguous tests. Isolated passes do not imply the file compiles or passes as a suite.

Add `--jsonl` after `--execute` to compare revisions by relative file path and runner name. Each line records one result and, for blocked tests, the first compiler error. Compare identities as well as totals: one newly passing test can hide another that regressed. If ZIR generation fails, `#N` identifies the zero-based top-level test in source order.

Group blocked rows by `blocker` and `site` to find shared blockers. `site.path` is relative to the sweep directory, or `std:` followed by a path relative to `upstream/lib/std`. Line and byte column start at one. A `diagnostic` site points to the compiler's source span. A `declaration` site points to the start of the declaration being checked, not necessarily the offending expression. A shared declaration can contain several independent problems. The field is absent when neither site is known.

Unsigned operations support `u8`, `u16`, `u32`, `u64` and pointer-sized `usize` on x86_64. A separate generated grid compared 2,899 checks with upstream Zig in Debug. The composition suite checks the high bit across calls, loop transfers, saturation, division, reversal and checked narrowing.

Unsigned locals from `u1` through `u7` occupy a byte. Addition, subtraction, multiplication and bit reversal use the logical width. A wider return type cannot hide overflow. The property test checks all 196,596 operand pairs across the seven widths and nine arithmetic forms. `@addWithOverflow`, `@subWithOverflow` and `@mulWithOverflow` evaluate their operands once and expose the wrapped result and a `u1` flag. For a full-width operation the flag follows the arithmetic in the same IR block, so x86 can read it before another instruction changes it.

Private calls and type arguments preserve logical widths such as `u21` across revisions, independently of the storage width and the declaring file's instruction indices. A cast from three bytes to `u24` reads exactly three bytes. Unsigned arithmetic checks the logical width. Multiplication also checks the high half of the machine product: dropping that check let a `u9` square of 256 return zero instead of trapping. Padded integers have no C ABI here.

Local `f32` and `f64` values travel as raw bits in the IR and through private integer argument slots. The interpreter uses Zig floats and the x86 emitter uses scalar SSE operations. Comparisons preserve unordered results for NaNs. Runtime `@floatFromInt` rounds directly to the requested precision. `@intFromFloat` checks the truncated result, so a negative fraction greater than -1 converts to unsigned zero. A C caller using integer exports checked 824 bit round trips and 2,425 conversions through both compilers' objects.

`@abs`, `@sqrt`, `@floor`, `@ceil`, `@trunc` and `@round` keep their operand's precision. An enclosing result type can determine the precision before rounding. For example, the literal immediately halfway between the last `f32` below 0.5 and 0.5 itself rounds to zero at comptime precision but to one when `@round` expects `f32`. A C caller checked 99,744 bit patterns through direct calls, private helpers and folded expressions, including signed zero and signaling NaNs.

Exported and external functions pass floating-point arguments in the System V SSE bank and return them in XMM0. A C caller checked 80 mixed signatures through Zig and bs2 objects, including signed extension, NaN bits, calls that overwrite both register banks and stack arguments. Both matched all 135,168 observations. A translated header can name a pointer to an `extern struct` with integer fields. The build graph check compares the layout with C, lets C update a field and calls back into a Zig export. It passes no record by value.

Imported float constants retain their width and bits on replay. A vector type retains its lane type and length. An 8- or 16-lane byte vector load snapshots exactly those bytes before evaluating later operands, which may write to the same array. Comparing with another vector or a broadcast byte yields one mask shared by `@bitCast` and reductions, with lane zero in bit zero. A C caller checked `@reduce(.And, ...)` and `@reduce(.Or, ...)` feeding a local tagged union switch for all 65,536 equality masks through both compilers' objects.

`vector_scan` checks when reducing selected lane indices can use a bit scan. The true lanes must contain their indices and the false lanes must never win the reduction. An empty mask returns the false-lane value. Zig, C and C++ share the baseline CPU by default or `-mcpu x86_64_v2` when requested. Changing the model invalidates code and check-only results. For each model, `std.mem.findScalarPos` matched Zig and an independent search on 85,650 inputs.

`compiler/reduction` bounds sums carried around a one-block counted loop. If the body runs at most `n` times and each term is at most `t`, no prefix of the sum exceeds the seed plus `n * t`. A checked addition, product, difference or sign conversion that fits in that range needs no trap. The LLVM emitters write no-wrap flags and the x86 backend omits the branch. The module covers bodies of up to 64 values, allocates nothing and claims nothing for a slice with an unbounded `usize` length. Its property test compares every proof with wide arithmetic on random expressions, with seeds on both sides of the first overflow.

The same module gives the largest offset the loop adds to each base. The LLVM emitter checks once per base, before the loop, that their sum fits, and lets the original check trap only if that check failed, so LLVM can split off and vectorize a loop without checks. The x86 backend does not use this guard.

`compiler/integer_facts` also covers loops of unknown length and bodies that branch. Inside a loop guarded by `index < len`, both the index and a variable that holds the previous index are below `len`, provided the variable starts at zero or at a checked `len - n` and every repeat sets it to the index. Both backends drop that bounds check. The LLVM emitter also tests once, before the loop, that `len` is below 2^32 and every base below 2^63. Then no address of an element or its fields can wrap, and each original check traps only if that test failed. The module offers this test only for an innermost loop with no other check, call or volatile access, so the second copy LLVM makes is one without checks. In zf, linuxwave and TinyVG that copy makes the optimized code 2 to 4% larger.

A sum of selected lanes can count set bits only when the two choices are one and zero and the lane can hold the full count. Byte masks and unsigned widening keep their own snapshots. The extracted `validate slice` test from Zig's `unicode.zig` runs at comptime and runtime, including the 550-byte array splat and malformed suffixes. A separate UTF-16LE converter matched Zig and a byte model on 1,501 inputs, including invalid sequences and splits at the end of a 128-byte read.

The corresponding signed types support comparisons, checked, wrapping and saturating arithmetic, widening and checked casts. A native comparison with Zig matched 256 cases, including 82 traps. Zig 0.17.1 truncates signed `/` on known operands and accepts `%` with negative operands only when the remainder is zero. Both `<<` and `>>` check the count before x86 can mask it. The interpreter exercises all 65,536 pairs of `u8` operands and `i8` counts, including negative counts.

`@divTrunc`, `@divFloor`, `@divCeil` and `@divExact` check that the quotient fits the declared width. Exact division also checks the remainder from the same machine instruction. Runtime `@rem` and `@mod` need the quotient to fit only the storage width: `-16` and `-1` as `i5` produce remainder zero even though their quotient overflows. Both compilers agreed on 20,896 ordinary results and 348 boundary cases, including 330 traps, across 13 widths.

Signed `>>` rounds toward negative infinity. `<<` keeps the low bits, and `+|`, `-|` and `*|` clamp before widening. On overflow the wrapped sum or difference has the opposite sign from the mathematical result. A product can wrap more than once, so x86 reads the sign of the full product instead. Nine in-memory functions check all 461,820 nontrapping signed byte cases against Zig 0.17.1 Debug. A separate linked comparison covered 500 typed constants and 7,319 runtime cases across `i8`, `i16`, `i32`, `i64` and `isize`.

Signed integers such as `i3` and `i21` fill the unused bits with their sign. For arithmetic that can overflow, Sema shifts the logical sign bit up to the carrier's sign bit, reads the overflow flag before shifting back and scales only one factor of a product. Narrowing checks the logical width even if the source and destination share a carrier. A Python integer model, Zig and bs2 agreed on 82,773 values and 66 traps across ten widths from `i1` to `i63`.

`@shlExact` and `@shrExact` reject lost bits when folding and trap at runtime. `<<|` clamps according to the original sign and checks the entire count, even when the low byte is zero. Native code reverses the shift and compares with the original. The independent interpreter checks the mathematical product or the discarded bits.

`@clz`, `@ctz` and `@popCount` use the logical bit width, including when the operand is itself a count. The IR interpreter and native code check all 256 byte inputs truncated to each width from one to eight bits. Counting a `u0` returns `u0` zero after evaluating the operand.

For 512 exports computing `(((x +| y) -| (y >> @intCast(n))) *| 3) << 1`, Debug `build-obj` took 49.8 ms before and 48.6 ms after on `u64` with byte-identical output, and 50.0 ms on `i64` (21 interleaved runs, medians including startup, overlapping quartiles). Signed code used 177 bytes per function versus 139 unsigned. Two million calls with varying operands took 9.63 ms signed versus 8.21 ms for upstream Debug and 8.71 ms unsigned in bs2 (15-run medians including the driver loop). The checkpoint rejected the signed workload, so it has no before time.

Immutable local arrays can contain integers or records with scalar fields. A `for` over a `[]const Point` parameter can call a method on each point. Initializers run in source order even when the field layout differs. By-value arguments capture the record before a later argument can change it. A pointer receiver sees the live record. A slice uses two scalar slots. The pointer can occupy R9 while the length goes on the stack. Neither convention crosses an exported ABI. Layout reads invalidate code that embeds an offset or stride; a method body edit alone leaves its callers reusable. Ignoring layout reads made the five-revision check incorrectly reuse one method after its receiver changed size.

`std.mem.splitScalar` returns a specialized record. Its `next` method updates an optional index in that record and returns an optional slice into the original input. Null marks exhaustion and differs from a present empty field, even after a trailing delimiter. Nine sequences matched Zig, including repeated calls after exhaustion. The POSIX path helpers also matched on 23 examples.

Private calls use a final pointer for any result storage the caller must supply. Records write their fields there and return that address. Slices return the address and write the length there. A C caller checked nested generic and inline calls over 1,638,400 combinations of elements, bounds and indices with both bs2 and Zig.

Zig programmers must keep the storage behind their runtime pointers valid. bs2 follows Zig's diagnostics without requiring a separate proof that a callee never retains a pointer. Tests for accepted programs that could dereference expired storage compare incremental and fresh images without executing them. The compiler still owns the materialization of temporary values, private ABI copies and comptime results. An interpreter address cannot become a runtime pointer.

Initialization is a separate question. When a caller reads an undefined word after a call, `call_outputs` identifies stores and forwarded outputs in the callee's IR. The session follows the current revision's call bindings, even for reused code. A missing write, a cycle or a write of the wrong width cannot establish initialization. Each snapshot owns its output facts and relocation indices, so the previous IR can be released.

Local records can supply field defaults. An initializer reads a default only for a field it omits. Resolving a static function through a struct needs no field layout. A call follows re-exports, checks visibility and resolves private sibling calls in their defining namespace. Editing a sibling leaves the public method and its caller reusable. Six seeded integer hash functions from `std.hash.Murmur2_32`, `Murmur2_64` and `Murmur3_32` matched Zig 0.17.1 on 397,440 inputs. Truncating a 64-bit seed in the comparison program changed 65,944 results.

Top-level constant arrays live in read-only data. Their users depend on element layout and length. Editing just the contents replaces the bytes and reuses the code. Eight generated field orders and 240 slice calls matched Zig, including empty arrays and values above the signed 64-bit range.

Local integer arrays can use lengths computed from scalar declarations. A writable slice borrows the original array, so other views see its updates. `@memset` snapshots the fill once. `@memcpy` checks both ranges, equal lengths and byte overlap before the first write. The same loop serves one element or a million. An in-memory check tries 2,401 combinations of endpoints and inspects every byte even after a trap. Comparing pointer distance with the element count instead of the byte count let overlapping `i32` copies through and failed the wide-element check.

`@memmove` chooses a safe direction for overlapping ranges. An array sentinel takes one storage element beyond the logical length. Returning or reassigning a zero-terminated slice requires proof that the new view still ends in zero, including the payload of an error union. A C caller checked both compilers on 52,240 moves and fallible slice calls against independent byte snapshots and bounds.

`std.ArrayList(T).initBuffer` borrows caller storage. The list can change its length without changing other views of the same bytes. A method returning an element pointer preserves the stride and mutability of `T`. Removing an element can mark it `undefined`: replay makes exactly those bytes unreadable while Debug machine code fills them with `0xaa`. A grid of lengths and indices checks every byte, including after a bounds failure.

Private, exported and extern functions can borrow integer locals and array elements as `*T` or `*const T`. Each pointer takes one SysV address slot. The caller must supply valid, aligned objects and respect const access. Unborrowed scalars stay in SSA. An `undefined` scalar has no value until a definite store, including a store in both arms of a branch. The assignment model checks 32 combinations in memory. Replacing the second arm with the first made both the original native test and its in-memory replacement fail on `3` versus `11`.

Compound element assignment computes the address once, before the right hand side. A replay checks the exact order of index calls and all nine pairs of positions in a three-byte array. Separately, a C caller tested all 65,536 inputs and nine address pairs through both bs2 and Zig objects. All 589,824 observations matched the caller's independent array updates.

Private integer globals live in writable data or zero-filled BSS in both executable and relocatable output. Changing only an initializer reuses the readers and writers. Widening the global invalidates both. Removing the type check reused three functions when only one was still valid. A system-linked C caller checked 65,536 successive updates to three globals against its own arithmetic, with both bs2 and Zig 0.17.1 objects.

Indexing requires `index < len`; slicing permits `start <= end <= len`. Known violations produce diagnostics. Runtime violations trap before a load. An in-memory test runs the actual lowered function over 49 endpoint pairs, including values above 32 bits, and compares each call's address and length with arithmetic on the original inputs. Replacing the element stride with one byte made it fail with `CallMismatch`. That let us replace 25 process launches with three native checks for the successful call and the two distinct bounds traps. Conditional assignments inside loops rejoin with the previous value when the condition is false.

Unsigned comparisons support nested `if` expressions and early returns. Both runtime arms demand callees, but only the selected arm runs. Conditions in `if` and `while` can negate comparisons with `!` and short-circuit with `and` or `or`. For example, `x != 0 and 100 / x > 2` skips the division when `x` is zero. Each loop iteration returns to the first comparison, even when a later block makes the final decision.

A `const` can name a comparison or compound condition. Its aliases read the same value without repeating the initializer's calls. Functions can accept and return `bool`. The IR stores a boolean in a byte, but Sema records the language type in each signature dependency. Changing `bool` to `u8` invalidates a caller even when the register assignment stays the same.

Boolean equality and inequality evaluate the two operands once in source order, including calls returning booleans. A four-row truth table returned 105 with both compilers. Replacing equality with inequality in the implementation changed it to zero.

An integer or enum `switch` can yield a boolean. It keeps the type across a join even though `u8` uses the same register. A C caller checked ten actual `std.ascii` functions, including grouped ranges, whitespace and case conversion, against the C locale for all 256 inputs through both compilers' objects.

An `if` used as a local initializer or call argument rejoins the two arms. Each arm jumps with one value, zero-extending it to the common width if needed. The merge names the split and the two actual predecessors, so nested expressions can finish in their own join blocks. Only definitions visible at the split and the merged value are available to the continuation. The validator checks this without allocating.

When the tail of a labeled block returns or repeats a loop, only breaks reach the continuation. The last break jumps forward with zero arguments. Its definitions dominate that continuation, and earlier breaks join it in reverse order. The x86 emitter patches this single incoming jump at its destination, just like a branch.

When both arms of a runtime `if` fall through, assignments read earlier writes in the same arm. Only changed outer variables cross the join, up to 16. Each predecessor supplies the final definitions in merge order, using the incoming value for any variable it left untouched. Multiple values travel at their exact storage widths through the IR argument list and land in fresh stack slots on x86_64. A single value still travels in RAX.

Either arm can run a plain `while` or `for`. The guard's false edge supplies the loop's final values, including the initial values on zero iterations. The other arm starts from the split. Four functions covering braced and unbraced loops, ranges and slices matched Zig 0.17.1 Debug and an independent model on all 256 byte inputs each.

A `while` carries up to 16 values. Each assignment sees earlier writes. The body can end with an unlabelled `break` or `continue`, or guard either with a simple `if`. A `continue` runs the continue expression with the current locals. A `break` reserves one of the 16 slots for a flag that skips the condition on re-entry, so neither the continue expression nor another condition runs. A return guard exits directly.

Nested `while` loops transfer inner writes through the enclosing loop's step even when the outer body makes no assignments of its own. An unlabelled `break` or `continue` affects only the innermost loop.

`for (first..last)` snapshots both bounds before entering the loop. A descending range overflows before the first iteration. Ranges, arrays and slices advance their private counter on `continue` and set it to the length on `break`. An independent sum checks 144 pairs of endpoints, including 66 descending ranges, in memory.

Each back edge transfers all current values together so a swap preserves both originals. The interpreter snapshots the values; native code orders the copies and uses ECX to break cycles. The validator checks that each edge comes from the body and supplies the entire header. The last repeat bounds the backend's scan for calls. The loop condition and the code after the loop both read the header values, including when the condition fails immediately. The interpreter charges one unit of fuel per block and returns `BudgetExceeded` at exhaustion. Native code has no artificial iteration limit.

The interpreter checks a nested classifier on all 256 byte inputs in memory. Native checks covered all six comparisons around the high bit of each supported width. A stress test with 8,192 guards reading the same local took 1.18 s because validation traced every read back to the entry block. Entry definitions are visible everywhere. Checking those directly cut the same Debug run to 159 ms. Other ancestor reads still walk the predecessor chain.

`bs2 test app.zig --test-filter increment` selects top-level tests in the root and in main-module files reached by selected callers. Repeated filters match any substring of the full name. Unnamed tests always run in reached files. An unused import adds no tests. A call reaches its callee's namespace before its arguments, even though the argument calls run first. Replay preserves both orders. Normal executable builds skip test declarations.

```zig
fn increment(x: u8) u8 { return x + 1; }
test "increment" { if (increment(41) != 42) return error.Wrong; }
```

Tests and private functions can propagate errors through direct `try` calls. Success continues, `error.SkipZigTest` skips the test and any other error fails it. A selected unsupported body fails compilation. Inferred error unions support `void`, `bool` and scalar integers through 32 bits. The private calling convention stores the status in the low byte and the payload above it. The interpreter checks all 256 byte inputs, including payloads equal to the failure and skip codes. A failed call bypasses subsequent calls.

For wider integers and borrowed slices, the private callee returns a status byte and writes the payload to caller storage only on success. `try` and `catch` branch on the status before loading any of those bytes. Slice payloads still obey the same lifetime rules as plain slice returns.

A fallible private Zig function has one address for all compatible callback types. That entry shares the declaration's local storage with direct calls. On failure it returns the shared error number above the low status byte, where a successful call would carry a payload. The caller maps that number to its own error set. Both sides use relocations by name so later imports and cache edits can renumber errors. Direct calls keep their compact convention. A function used both ways can therefore need two code entries.

An explicit error set can be anonymous or a file-level constant. Callers check set inclusion by name, even across files. A change to a named set rechecks the declaring function's returns as well as its callers.

The private ABI distinguishes ordinary failures from `SkipZigTest`. When `catch |err|` compares error names, Sema can expand a fallible call chain and assign a byte to each name within that capture. Success keeps zero. A 256th distinct name exhausts the budget. An ordinary call still receives runtime arguments, even when expansion exposes a constant. A `noinline` function returning `anyerror!T` keeps its own frame. For supported callback payloads the caller reads the error identity from the shared entry, even if it saves the result before inspecting it.

A captured `anyerror!void` call expands only a leaf, a function that makes no fallible calls. Any other callee keeps its own frame and returns the error's identity through its shared entry, the one function pointers use. Expanding those callees copied their call graphs at every site: when each function captured the three before it, text grew 2.5 times per function and the tenth exhausted the budget. It now grows by about 960 bytes per function, and 200 functions compile in 0.2 seconds with a Debug bs2.

An inferred error set takes the same shared entry, but its catch also needs the exact member names. Sema collects them by analyzing the callee once with runtime parameters and shares the result across bodies. A query nested four deep is deferred: the outermost query finishes that callee first, then restarts on the cached answers, so call depth never uses up the native stack. Zig rejects a cycle between inferred sets, so this always ends. A function's own calls add nothing to the set being collected. A generic instance with a record or pointer argument shares its set only within one body.

Fallible scalar calls can also share a frame. A small payload travels above the status byte and a wider one goes into the caller's result slot. A caller with a closed error set can share the callee if the inferred set fits. Otherwise Sema expands the callee to identify the return that introduced an unexpected error. When an entry forwards an error's identity it reports failure as one, regardless of the callee's private numbering. A caller that knows the only possible error can then use the status directly.

On a scope exit, Sema saves the result before running the reached `defer` actions in reverse order. An error exit interleaves `errdefer` in the same order. A Linux file checksum program matched Zig on 76 inputs as an executable and as an object linked by `ld`. It opened the same file 1,100 times with a 128-descriptor limit, closing each handle at the end of its loop iteration.

Debug error returns record a frame after cleanup. A handler that recovers restores the saved index without clearing older addresses. A rethrow keeps the failure and adds its own frame. `@errorReturnTrace()` exposes a writable `std.lang.StackTrace`. The default slice holds the first 32 addresses; the index counts failures even after it fills.

The ELF entry owns the trace and passes its address in R15. Zig calls inherit it. A C entry starts without a trace, saves the caller's R15 when it needs its own trace and restores R15 on return. Changing a callee's calling convention therefore invalidates direct callers even if their argument slots still match. The test runner resets the index and slice before each test. IR replay uses frame ownership and symbolic instruction addresses instead of host pointers. It can count and recover failures without allocating virtual memory until the entry trace becomes visible.

Direct returns and `try` can narrow an inferred runtime leaf to an explicit set. The proof walks blocks and both sides of branches, accepts simple scalar returns and checks literal errors by name. It rejects calls, external reads and unknown instructions. Only narrowing adds the leaf's source to the caller's replay checks. An independent C caller checked both paths through `std.unicode.utf8CodepointSequenceLength` for all 2,097,152 `u21` values against Zig 0.17.1 Debug.

`catch return` sends the fallback to the caller's return type, so `std.fmt.charToDigit` can yield a byte on success and its caller can return 65536 on failure. An independent C caller checked all bytes in bases 2 through 36 and checked `std.math.add`, `sub` and `mul` on all `u8` and `i8` pairs plus 225 `u16` pairs. Both compilers matched all 402,851 observations.

Private boolean and integer optionals through 32 bits use the same payload position. A present `false` or zero has a different status byte from `null`. `if` captures, `orelse` and a direct `catch` evaluate the input once and visit only the selected arm at execution. A C caller checked the value and call counts for all 65,536 signed 16-bit inputs on the present, absent and failed paths through both compilers' objects.

For a full-width optional result such as `?usize`, the caller reserves a status byte and passes its address in the last argument slot. The callee returns all 64 payload bits. A generic slice search matched a C model on 1,572,864 calls through each compiler, including zero, the largest `usize`, absence and a slice split across register and stack arguments.

Private full-width optional parameters take two consecutive argument slots: the payload, then the status byte (0 for present, 1 for null). A C model checked 262,144 calls through each compiler, passing `std.math.cast(usize, x)` or a bare `usize` to a helper with the payload in the last argument register and the status on the stack.

Referencing a named struct with `comptime { _ = Namespace; }` reaches its tests and checks once. The file and container distinguish a nested test from a root test with the same name. For a struct returned by a type function, the arguments also matter. Calling `Cases(u8)`, `Cases(u32)` and `Cases(u8)` discovers two sets of tests. The snapshot owns the arguments until the queue finishes analyzing the tests. It never borrows a layout cache from the interpreter.

The isolated sweep counts top-level tests first. `tools/conformance/bs2.py` then requests any nested tests Zig selected by their exact file and name. The requests share parsed dependency syntax, but each gets a fresh session and image. Batching 87 such requests for std cut the extra time from 47.1 to 13.5 seconds on a four-core Linux orb. All 3,431 comparison rows stayed byte-identical, including blocked and unselected tests.

An explicit `comptime f(args)` or local `comptime { ... }` runs the same typed IR interpreter used to check generated code. The argument wrapper can capture known scalars. The graph owns virtual arrays, string data and call frames. The caller retains the result, namespace visits and declarations demanded by type queries. `comptime try f()` unwraps the error during compilation. `try comptime f()` instead propagates it from the caller, so a failing test can still compile.

A runtime-style `for` inside an evaluation lowers once and runs in the interpreter. If a live call in its body needs a `comptime` argument that varies by iteration, the evaluation restarts from its original budget with the innermost loop expanded. Each loop is expanded at most once, so the restarts are bounded by the number of loops. Lowering reaches only live calls, so a dead call never causes a restart or resolves its callee.

File-level `comptime` blocks run when analysis reaches their namespace. Parsing a file alone does not run its checks. Each check can demand more files, including through a cycle, without adding runtime code. A missing library file suspends just the current check. A failed edit leaves the last successful revision available for reuse. A three-file cycle selected the same tests as Zig, including when only the leaf matched the filter. Skipping imported checks let a failing edit through and broke the in-memory regression.

The interpreter suspends at each executed call with its caller, site and argument words. Sema supplies a body only on entry. A broken function or an extern behind an untaken edge therefore cannot fail evaluation just because its signature was bound. In a three-file regression, changing the selected leaf to call a missing function failed compilation. Changing only the argument to skip that leaf then produced 17. The eager graph builder reported the missing function again.

Scalar parameters are known during comptime analysis. Cache each lowered body by declaration instance and argument words, then execute it on every call. Reusing the first body for a second argument returned 36 instead of 42. Runtime analysis never sees those words and must still check both arms.

Generic instances distinguish explicit types, inferred `anytype` arguments and comptime scalar values. An `inline fn` expands in its caller's IR with its own source bindings. Its early returns join before control returns to the caller. An in-memory check covers every byte input across nested guarded returns. Scalar `@TypeOf` queries infer a single or peer type without running the queried calls. A switch over `@typeInfo` can select the corresponding scalar case.

`@call(.always_inline, ...)` accepts literal argument tuples. A comptime callback names a file and declaration; the passing site checks its prototype, and the specialized body rebinds it by parameter position. A `void` context takes no runtime slot. Generic pointer parameters preserve mutability, including through paired byte views. `std.math.gcd`, `std.sort.isSorted`, `std.mem.swap` and `std.unicode.utf8ValidCodepoint` matched independent C checks on 2,177,416 inputs through each compiler.

Taking a function address demands its body even when the only reference is in an immutable dispatch table. Sema checks the callback signature before erasing it to a word. The linker resolves that word to a function entry. The IR interpreter uses an opaque token scoped to the replay graph, so it never calls a host address. Across 162 edits to four table slots and one function body, both directly linked executables and re-linked objects matched a model of the selected functions. The two sessions reused 1,910 units.

For `comptime` byte strings and `anytype` tuples, the instance owns the bytes, tuple boundaries, literal values and runtime field types. Only runtime fields take argument slots. A string used as data can change its contents without changing the reader. A string used to specialize code requires an exact byte match on replay, including embedded zeros.

`@embedFile` requests bytes from the driver only when analysis reaches the expression. A module alias selects its root file, which can be binary. Otherwise the path is relative to the declaring file and bounded by its module. A revision observes each file once, even if it is also Zig source. A byte request alone never parses it. The snapshot owns the path and zero-terminated data until replacement or rollback. A same-length edit can reuse a runtime reader, but it must invalidate a specialization that used the old contents. In the compiler server, even a missing file stays on the watch list.

Scalar enums retain declaration identity across aliases. A use depends on the entire definition: adding a field can change both implicit numbering and which backing integers are valid. `@fromBackingInt` checks sparse tags before a switch can treat its last arm as exhaustive. A C caller checked all 65,536 values of a `u16` for each of three tags through two string-specialized tuple calls, against both bs2 and Zig 0.17.1 objects.

Packed structs up to 64 bits can contain integers, booleans and enums with an explicit tag type. Fields occupy consecutive bits in declaration order, starting at the low bit. Supplied expressions run in source order. The declaring file owns defaults and enum tags. Reordering the tags changes a caller's default flags even when neither the record nor its width changes.

Grow frames and scratch at suspension rather than reserving the maximum on every invocation. Building an object with 1,024 exports folding one call each took 200 ms instead of 410 ms with the full reservation (nine interleaved Debug runs, medians, byte-identical output).

Runtime signature checks cannot validate a folded result after an imported helper's body changes. Reanalyze the unit containing the evaluation on edits and retain unrelated units. Removing this check incorrectly reused both functions in a three-file edit instead of just the runtime helper. An identical executable request still takes the relink path.

Each declaration starts with Zig's quota of 1,000 backward branches. Charge a reached comptime or inline call and each loop repeat, including `continue`, but never a synthetic edge implementing `break`. A reached `@setEvalBranchQuota` can raise the shared limit without restoring work already spent. A separately analyzed runtime generic starts a fresh count at the largest limit requested by its callers before analysis. Declaration replay preserves the limit at each call site.

The library tail can share pending quotas of 8,192 or more, where the lowering graph already has its maximum allowance. Analyze those bodies in demand order with their real quotas. Keep an exact tail key if any spends more than 8,192 branches, requests a higher limit or forwards the allowance to another generic. Nested and speculative charges count even when their frame restores the caller's budget. Only a fresh analysis can establish this bound.

Independent resource limits are eight nested explicit evaluations, 1,024 definitions per unit, 1,024 interpreter frames, 65,536 scratch words and as many virtual bytes, and 32,768 blocks per execution.

Expanding a call removes its frame. An interpreter instruction at the entry to an expanded body keeps the charge on the executed path. A known `switch` checks all its labels but visits only the selected body. The standard format parser used exactly 50 branches for one placeholder and 250 for five in both compilers. The parser also agreed with Zig on 221 valid cases and the diagnostics for 31 invalid ones.

Format arguments can refer to a field by the name at a comptime index. Tuple names are decimal positions. Record names follow declaration order and select by spelling, even if the receiving record orders its fields differently. The list of names lives in declaration scratch, so it can outlive the evaluation graph without becoming a persistent type identity.

Local struct helpers use the same work queue as top-level functions. A helper belongs to its enclosing declaration and the first local binding of that struct. Aliases and bare sibling calls share the function. Changing a filter preserves that identity. Editing the enclosing body invalidates the helper because AstGen may have substituted a captured literal into it. Methods can also capture integer literals, scalar casts and file-level scalar aliases. Runtime captures remain unsupported. Lookup failures retain the file, spelling and token span from the failing expression, including failures inside an imported alias initializer.

When a generic function returns a struct, its arguments distinguish the methods of each specialization. A method call on a returned record refers back to the constructor binding. Replay resolves the constructor first, then looks up the method on the current receiver. Local records with captured arguments belong to one revision, so callers that read those layouts need fresh analysis. A folded `?comptime_int` preserves null and the full integer independently of the target's register width.

Comptime integer arguments retain their declared type and mathematical value. The common case fits a signed 130-bit word. Larger literals, negations and left shifts spill into bounded sign-and-magnitude storage. `wide_literal` checks the 65,536-bit limit before allocating. A retained argument owns its limbs, contributes its value to the specialization key and takes no runtime slot. These operations do not imply general runtime arithmetic at those widths.

`wide_literal` checks implicit numeric conversions against the known value, or the whole source integer range when the value is unknown. Zig 0.17.1 folds `@floatFromInt` through `f128`, whereas `@floatCast` rounds a `comptime_int` directly. For example, 2¹⁹⁰ + 2¹³⁷ + 1 rounds down to 2¹⁹⁰ through `f128` and up to the next `f64` directly. A `comptime_float` argument contributes all 128 bits to its specialization key and takes no runtime slot.

A type factory can capture a record of scalar options and build a constant table in a loop. Each caller evaluates the initializer once, checks that every byte was written and copies the bytes out of the interpreter. Failure leaves the previous snapshot intact. Switching among three `std.hash.crc` configurations over five edits produced byte-identical fresh and retained executables for each revision. Both compilers matched a bit-by-bit model on 135 inputs per edit.

An inline comptime return can point into an immutable array snapshot. Sema supplies the type of the copy, and the interpreter records its exact address on each execution. A read-only view of a mutable array gives no such guarantee. The evaluator checks each pointer in the result, including those in nested records and string tables. It gives each supported snapshot one offset in a read-only atom and replaces pointers with relocations. Zero-bit elements need no allocation. The caller keeps the bytes and relocations, never interpreter addresses or the evaluation's factory member cache.

A slice can also point into a constant that the evaluation only read, as in `const r = comptime tail(&k)`. Zig keeps `r.ptr` equal to `&k[1]`, so a copy with equal bytes is wrong. Each interpreter input records its owner: the binding in the calling frame, or the symbol of a named constant. A returned byte, integer, enum or record slice, and a byte slice in a returned record, is rebuilt from that owner and the offset. bs2 rejects such a slice when it can find neither owner. An array returned by value keeps its rows in a new table, and each slice in a row is a relocation to its source constant plus an offset. An enclosing evaluation captures the constants a table names before the table itself, so both sides compare the same addresses. Arrays of enum or record slices are still rejected as comptime results.

Unnamed arrays, such as the operand of `f(&.{ 7, 8, 9 })`, have no owner, so the result keeps a copy. The freeze first collects every view, groups the views by allocation, then copies each allocation once. Two views therefore overlap in the result as they did in the evaluation. Byte fields of one record live outside the result table, so when two of them share an allocation, that allocation gets a symbol made from its contents. Zig may merge equal unnamed constants, but a named constant always keeps its own symbol.

An `inline for` that captures rows by value reads each row in a frame of its own. The bytes come from that frame, but each slice's address comes from the relocations of the emitted table, so a captured row and `rows[i]` agree. A literal that a table views only in part is never pooled with another table's copy.

Private fixed-array parameters snapshot the elements before evaluating the next argument. A pointer to an array borrows its elements instead. Array results use caller-owned storage. Zig 0.17.1 and bs2 objects matched 4,276,324 independent C checks of `std.sort.insertion`, `std.fmt.digits2`, `std.mem.readVarInt` and `std.mem.writeInt`, including untouched bytes around the modified ranges.

Plain results and inferred error unions are distinct signature facts. A bare statement requires `void`. An explicit discard still evaluates its operand, including calls and checked casts to `u0`. Both tests and functions lower an early return or a trailing `unreachable` through the same control flow. A read of a top-level scalar constant records its type and value; changing `const` to `var` invalidates the read even if the initializer stays identical.

`try std.testing.expect(condition)` compiles the actual function in Zig 0.17.1's `testing.zig`. A call through a direct import, a namespace or a function alias records the spelling used by the caller. Each revision resolves that path again to check visibility, signature and demand. An unchanged caller can redirect its relocation without regenerating code. Only reached project namespaces register tests.

The driver locates std through `--zig-lib-dir`, `ZIG_LIB_DIR` or the selected compiler's `zig env`, in that order. `std:std.zig` and the project's `std.zig` have distinct identities. When a library source is unavailable in memory, analysis suspends at the current declaration. The session retains earlier units and returns the requested path. Cancellation discards the attempt. When std is a dependency, the compiler supplies startup and skips std's root checks. When std itself is under test, its root checks run and `@import("std")` resolves to that same root.

Unsigned `+`, `-` and `*` diagnose constant overflow and trap at runtime. Wrapping and saturating forms use the operand width before return coercion. For instance, `@as(u8, 16) *% 16` yields zero and `@as(u8, 16) *| 16` yields 255 even in a `u16` return. Two untyped literals have no width at which to wrap or saturate. Bitwise `&`, `|` and `^` use the same coercions. `~` needs a typed operand and lowers to XOR with that width's mask.

`@byteSwap` and `@bitReverse` also use the operand width. Reversing the bits of `@as(u8, 1)` gives 128 even when the caller expects `u32`. The IR tests track each individual input bit to its expected position, independently of the builtins used for constant folding.

Unsigned `/` and `%` diagnose a known zero divisor even when the dividend is a runtime value. A runtime zero traps. Sema and the IR interpreter share the typed evaluator. Tests compare it against Zig's native operations on 6,048 combinations across `u8`, `u16` and `u32`. Independently, 195,840 nonzero-divisor cases check that the remainder is smaller than the divisor and that multiplying the quotient back and adding the remainder recovers the dividend.

`@intCast` checks that a value fits, while `@truncate` keeps the destination's low bits. A call argument can take its cast width from the callee. Resolve that signature before analyzing arguments, then record the call after its arguments so nested calls still execute in source order. Changing an imported parameter from `u16` to `u8` can turn an unchanged caller's cast of 298 into a trap.

`bs2 test` runs one image. When any unit can make a syscall or the driver links external code, it leaves the standard streams to the tests and passes a private Unix socket as `--bs2-fd=N`. For each test the driver flushes the name to stderr, sends one byte to let startup call the test, then reads one status byte and prints the result. This puts the test's own stderr between its name and result. Missing, extra or unknown statuses and inconsistent exit codes fail the run.

`-fno-emit-bin` stops after analysis. `--test-no-exec -femit-bin=tests` writes a standalone image. Without arguments it writes each status byte to stdout and exits with 0 for success, 1 for test failures or 2 for a failed write. The driver uses this buffered path when all the IR is available and proves the tests cannot write to stdout. In 12 paired Debug runs on the Linux orb, 1,024 named tests calling a shared increment function took a median 84 ms from process launch through reporting, compared with 86 ms before the change. Always waiting for the socket took 140 ms in a separate run.

The session requests a root basename and one canonical package path at a time. `supply` consumes borrowed bytes and returns the next path or null. A driver that cannot supply a file cancels the revision. A failed supply discards pending work and retains its diagnostic until the next request or deinit. The CLI publishes a complete image by atomic replacement for `build-exe` or a temporary link for `run`.

`bs2 build-exe --listen=-` serves successive updates for one root in the Zig 0.17.1 compiler protocol. It reports the files read, then either the digest of a published image or an error bundle without a digest. A Linux pipe test drove one process through exit 42, a syntax error, exit 7, an out-of-range value, a missing file and a failed publication. Every recovery returned the expected image and the original executable stayed intact. This exercises the compiler side of the protocol. It does not run a build script.

When a function or comptime block fails during `build-obj`, the session can report up to 16 distinct error sites in analysis order. It checks the remaining pending functions or independent comptime blocks using only files already supplied. It skips work that needs another file and publishes no code from the failed revision. The session owns the diagnostics until cancellation, the next request or teardown. Both the CLI and the compiler protocol read the same list.

`bs2 test --listen=-` builds the filtered test image without executing it. A check-only update returns a digest of the selected inputs without writing an image. The image itself accepts `--listen=-` to report test names and run tests by index, even if a restart precedes the next run. With three tests, one test and no tests, valid transcripts matched Zig 0.17.1 byte for byte. A Debug Zig Maker and configurer drove both protocols through `addTest` and `addRunArtifact`. The compiler and test process have separate protocols; only the latter sees individual test results.

An image that uses `std.testing.allocator` initializes the standard `SafeAllocator` before each test and tears it down afterward, even for failures and skips. If the image reaches `std.testing.io_instance`, the runner also initializes `Io.Threaded` with the process environment and tears it down before checking for leaks. An image that only reads `std.testing.environ` gets a fresh view of the process environment before each test without pulling in the allocator or I/O.

The runner reports the body status, logged errors and leaks separately and resets the counters between requests. A log error or leak prevents a pass or skip. The comparison confirms the last result with another metadata request and a clean exit, since test output and protocol replies share stdout.

`bs2 build` runs a Zig 0.17.1 build graph on x86_64 Linux. Zig builds Maker and its configurer in Debug. Maker invokes bs2 for the project's supported Debug compilation steps. `zig build test-bs2-build` runs a project with a library and generated `addOptions` module separately from the edit loop. The executable is named `configurer` to check that a project artifact with the tool's name still goes through bs2. The same graph builds tests and uses `addObject` to link a separately compiled Zig object into another executable, which must return 43.

For a pure Zig executable with an explicit library directory, the driver can reuse a published image across Maker processes. It keys the manifest by compiler contents, arguments, working directory and resolved target. It hashes the watched paths and bytes as it supplies them to the session. On a hit it rereads those inputs, verifies the executable's contents and execute permission, and returns the original watch list. A missing, damaged or oversized manifest (over 8 MiB) costs a rebuild. Checks, tests and builds with C sources, objects or archives still go through the session on every invocation.

An imported enum option depends on both the selected member and the defining enum. Reordering its tags invalidates a caller even if the option text stays unchanged. A byte slice option can change contents without recompiling an indexed load. Changing its length or losing the trailing sentinel requires a fresh bounds check.

`bs2 run --dep api=lib -Mapp=src/main.zig -Mlib=lib/main.zig` gives the main module an import named `api`. Each `--dep` belongs to the next `-M`. The driver maps `mod:lib:main.zig` and its siblings to the directory of the declared root. Discovery borrows the graph until supply finishes or the request is canceled. Each file owns its resolved import paths and can be reused only while those bindings still match. Like std, named dependencies load on demand and contribute no tests to the main module.

**A build answers a question about one immutable revision.** Given the same inputs and requested roots, a fresh session, an edited session and a session with a different legal work order must give the same answer. History may change how much work we do. It must never decide which program we compile.

## A module is the unit of parallel development

`build.zig` defines the import graph. Each leaf below `src/bs2/` owns its `root.zig`, private implementation and tests. The parent directories group related work. Give a new leaf only the imports its production interface needs. Consumers construct inputs using the public API; they cannot reach into a sibling's implementation. `Session.zig` composes the executable slice while we replace its internals. Keep the reference compiler separate.

Run `zig build test-elf` to change relocation handling without compiling the frontend. `zig build test-bs2` runs every leaf and the composition tests, and `test-unit` includes that suite. Tests and their tools use Debug. A focused check should need no installed bs, project directory, worker pool or external toolchain beyond the build compiler. Keep a few real OS checks at the boundary where bytes become a running program.

Keep evaluation, dependency reads and diagnostic locations in Sema. Give a rule only the facts it needs. For example, `scalar_peers` folds operand kinds, widths and knownness in source order. It never reads a local or emits an instruction. `local_namespace` can find both owners of a conditional type in ZIR, but Sema selects the live arm and records the reads that can change it.

Run `zig build test-scalar_peers`, `test-float_coercion`, `test-error_sets`, `test-local_namespace` or `test-iteration` for those rules. Focused Debug edits took 1.1–3.3 seconds including Maker on a four-core Linux orb. Ignoring the second conditional arm failed the namespace check. The split alone did not speed up a full run: 22.6 seconds before and 22.7 after with warm binaries and fresh results.

Use `test-pointer_type` for pointer peers, `test-atomic_rules` for atomic orders and operations, and `test-extern_type` for C representation. The pointer model classifies a whole set independently of the production fold. Rejecting a prefix too early would miss a later C pointer that changes the answer. `test-switch_cases` and `test-comptime_call` check decisions that need AstGen output but no running session.

When the bug depends on how Sema combines those rules, run `zig build test-bs2-session -Dfilter='nested record results survive'`. Repeat `-Dfilter` to include more tests. Each substring must match a named test. The ordinary Zig runner also runs the unnamed imports and the filter check. Three regressions that failed before the fix rebuilt and passed in 6.00 seconds on a four-core Linux orb, including 62 ms of execution. `just bs2-test` still runs the entire bs2 suite.

Use `zig build test-bs2-programs` to explore combinations from real applications. Reduce the application to a small operation, then add a family in `program_cases.zig`. Each option adds one feature. Every subset must be legal Zig with a known result. One upstream Debug test batch checks those predictions first. A separate Debug tool takes the same sources as data, so changing a generator does not rebuild Sema. It starts a fresh session for each program and runs the resulting IR in memory. The reported time excludes generation, the upstream batch and opening the input file. Keep native checks for ABI and machine code. The replay ends a callee's stack allocations when it returns, so a read through a pointer to them traps instead of finding the old value.

For repeated edits, run `just bs2-programs` and click **Rebuild** in Zig's web UI. Run `just bs2-programs pop-2` for a single case with its compiler error trace. Restart to change the case or build graph. Only the checker needs a live compiler. Maker reuses an unchanged upstream batch and checks new predictions before running bs2 when the generator changes.

On a four-core Linux orb, a one-off Sema rebuild and sweep of 1,408 programs took 15.9 seconds. With the compiler live, the same edits took a median 2.85 seconds checking serially and 1.86 seconds with up to four workers. Each worker writes only its own results. After they finish, the checker reduces failures in feature-mask order. Reverting the three fixes reproduced the same 32 failures and three reductions with one, three and four CPUs.

The checker groups a failure with the subset that keeps the fewest features and produces the same diagnostic category, trap or pair of expected and actual values. It prints the reduced sources. Run `zig build test-bs2-programs -Dcase=pop-2` to replay one program. For example, eight failures derived from `revo`’s `ArrayList(?*Item).pop()` needed only a generic factory returning `?T` for `T = ?*u8`. The result must distinguish an absent element, a present null and a present pointer. After fixing the signature, rerun the whole matrix before going back to the application.

Keep each distinct failure as a named session test in `program_tests.zig`. For `pop-2`, `try regression(.pop, 2)` renders and checks the same program in memory without running upstream Zig. Add new options at the end of the packed struct to keep existing masks stable. Run the reduced cases with `zig build test-bs2-session -Dfilter=program_tests.test.` or as part of `just bs2-test`.

For repeated edits, run `just bs2-focus 'nested record results survive'` with one quoted argument per filter. Open the URL Zig prints and click **Rebuild** after saving. Restart to change filters or the build graph. The compiler stays live, and the focused step always runs the tests instead of hashing the Debug binary to look up a previous result. The full suite keeps its usual caching.

On a four-core Linux orb with Zig 0.17.1 and Debug Maker, the first live build took 14.9 seconds. From Rebuild to the test summary, three changes to the Sema expansion limit took a median 0.93 seconds and three changes to the fixture's delta and expected result took 0.43 seconds. With the test result cache enabled, the same live edits took 2.01 and 1.38 seconds. Both runs kept debug info and allocation traces.

For a faster edit loop, add `-Dstrip` to `test-bs2-session` or run `zig build test-bs2 -Dstrip --seed=0xb52 -j64`. Zig skips writing debug info for the session binary and collecting allocation stack traces. Debug safety and leak checks still run. Omit `-Dstrip` to diagnose failures with stack traces.

On a four-core Linux orb, three paired Sema edits with `-Dfilter='method result dispatch'` took a median 5.20 seconds with `-Dstrip` and 6.37 seconds without it, including test execution. Across three runs per configuration, rebuilding the aggregate session binary after a comment edit and running all 6,389 session tests took a median 25.38 seconds with `-Dstrip` and 30.10 seconds without it. Running the four shards directly took 7.45 and 9.28 seconds respectively, with identical test names and results.

The aggregate step batches domains into native test binaries. A new domain runs on its own until a group exports its module name. With a warm toolchain and empty local caches on one four-core orb, the same 357 native tests and two protocol cases took 23.1 seconds with 37 runners and 12.7 seconds with seven. Running the native binaries directly took 2.29 and 2.10 seconds respectively. Most of the saving comes from compiling fewer copies of the test harness. Use `ZIG_DEBUG_CMD=1` outside the dev shell when invoking Zig directly so Maker itself builds in Debug.

On x86_64 Linux, four processes share the session test binary. Each runs every fourth test using Zig's runner, with its own allocator and seed state. Running the binary without `--shard` still runs every test. Interleaving the four lists gave the same 4,829 names in the same order as interleaving three. Across four uncached runs per configuration on a four-core orb, the median time for the last shard to finish fell from 9.17 seconds to 6.89 seconds, excluding compilation. Median peak proportional memory across the runners rose from 97 to 108 MiB.

Maker can run a shard inline before it starts the others when it runs out of jobs. `just bs2-test` gives it 64 jobs without changing the shard count. On the same four-core orb, 4,528 tests with warm binaries and uncached results took 13.48, 13.43 and 13.75 seconds with 64 jobs, versus 14.22, 24.60 and 24.68 with 12. Use `just bs2-test 1` to serialize the steps when debugging.

The nine driver and coverage tests now share that binary and its copy of `Session`. The smoke tests still run the real driver. Across six alternating pairs of edits to the scalar expansion budget in `Sema.zig`, median `zig build test-bs2` time fell from 9.17 to 7.67 seconds on a four-core Linux orb. CPU time fell from 22.61 to 18.32 seconds. Editing a host now rebuilds the session tests too. Use `test-bs2-driver` or `test-coverage` to check just that host.

An exhaustive check can validate an immutable function once with `prepareReplay`. Each execution still checks its arguments and call trace, resets its scratch state and enforces the fuel limit. Across seven alternating Debug runs, checking all 65,536 mixed signed and unsigned byte pairs against ordered arithmetic, Zig, interpreted IR and native code dropped from 429 ms to 226 ms. Both versions caught the same wrong signed comparison.

For an edit, `checkFiles` executes the fresh session's IR against an expected result, compares the fresh and incremental ELF images byte for byte, and leaves the caller to check reuse. Reused functions retain machine code, so the incremental session alone cannot supply that IR. Keep native checks for behavior the interpreter cannot observe, such as passing a wide optional's status pointer on the stack for both a value and `null`.

The 64 generic and float checks went from 91 process launches to 30. With allocation stack traces disabled for the generic revision loop but leak checking still on, the median fell from 391 ms to 284 ms across nine interleaved Debug runs. Dropping the declaring file from callback identity and confusing integer width with storage width broke the same five tests in both versions.

The behavior sweep borrows each root's inventory syntax for all its retries. It can also share syntax for up to 32 dependencies with a combined source budget of 2 MiB. It rereads and compares their bytes on every request. Each session still owns its indexing, names, diagnostics and code. Sharing large imports cut the median sweep from 3.90 to 3.01 seconds across five interleaved runs per version. All 2,258 results matched byte for byte.

For repeated source edits, run `just bs2-live`, open the URL Zig prints and click **Rebuild** after saving. Read failures and source locations in the terminal. Zig keeps the compilers alive and reruns the whole suite, including the driver checks. The seed stays fixed. Twelve Maker jobs let the session shards overlap the driver checks. Use `just bs2-live 1` for repeatable failure order. Restart after changing the build graph and verify with `zig build test-bs2` before landing. Zig 0.17.1's `--watch` aborts on the orb's Linux 6.1 kernel because the kernel rejects `AT_HANDLE_FID`.

| Area | Independently testable leaves, in dependency order | Contract between owners |
| --- | --- | --- |
| Common | `source`, `target`, then `diagnostic`, `request` | Immutable bytes, file spans, target facts and options. The host supplies observations. |
| Compiler | `frontend`, `types`, `comptime`, `sema`, `ir`, `ssa`, `optimize` | Sema resolves names and language effects. Lowering consumes sealed IR without borrowing semantic state. Compare optimizations with independent interpretation. |
| Code generation | `x86_64`, `aarch64`, `abi`, `mir`, `regalloc`, `asm` | Encoders accept concrete instructions. Allocation sees registers, constraints and flow; selection owns instruction semantics. |
| Link | `atom`, `archive`, `resolve`, `elf`, `macho`, `dwarf` | Producers lend bytes and ordered relocations. Resolution selects definitions. Image writers assign addresses and patch output only. |
| Session | `scheduler`, `revision`, `cache`, `compilation` | The scheduler owns ticket validity, the revision owns facts, and compilation decides what to demand. Persistence can be discarded. |
| Driver | `cli`, `toolchain`, `host`, `main` | Parse commands and plan discovery in memory. Only the host performs external operations. |
| Build | `protocol`, `package`, `runner` | A byte stream produces commands; project configuration and commands produce ordinary compilation requests. |
| Interop | `translate_c`, `cc`, `runtime` | Plan external work and account for headers and tool versions. Use upstream translation and Clang. Return generated sources, objects and helper demands. |
| Tooling | `test_runner`, `lint`, `doc` | Test roots use the normal pipeline. Tools consume shared syntax, source spans and semantic facts. |

This is an ownership map, not a list of implemented modules. Add a module with its first useful operation and a check that can distinguish a broken implementation. Don't create placeholder packages. If a dependency would form a cycle, pass a smaller fact or move the coordination to the caller.

## Integration follows working programs

1. Keep the executable proof green while extracting independent modules. Change an imported function's signature, compare clean and retained images, and check that a body-only edit still reuses the caller. Test arithmetic at the operand width before widening the return.
2. Add parameters, multiple calls, locals and branches. Run the same program through `build-exe` and `run`; verify failure never publishes stale output. Separate CLI decisions from the host adapter.
3. Grow types, comptime memory and control flow through aggregates, pointers, loops, error unions and generics. Add `test` with filtering, failure and exit reporting. Measure upstream behavior and std coverage by feature.
4. Exercise the build protocol, package resolution, C translation and object ingestion together on real `build.zig` projects. Add persistence only after measuring its value against in-memory reuse.
5. Verify AArch64 Linux and macOS executable behavior, ABI and debug information on their targets. Restore the previous Zig release and compare both languages before replacing the reference compiler.

These are composition gates. Encoders, archive readers and protocol decoding can proceed before the compiler can use them. A module test never substitutes for the first test of its connection to a consumer.

## Start with the observable contract

A request names the root module, requested product (executable or tests), language, target, module configuration and Debug options. The revision supplies the input bytes, logical paths, import mappings and other observations, including absence. A request for tests changes the roots and runner, not the compiler pipeline.

- Success returns an image and its debug information. For fixed paths, options and toolchain, require byte equality across bs2 schedules and histories. Against upstream Zig, compare behavior, safety, ABI and source locations, not identical instruction choices.
- Invalid source returns current diagnostics, no executable. Preserve semantic order where Zig specifies it. Derive other ordering from source and stable identities, never worker completion order.
- Cancellation, exhaustion and infrastructure failure return distinct failures. Never report an older image as the result of a failed build. No partial build becomes a reuse baseline.
- Observe work separately: record which units ran, which results were reused and which atoms changed. A compiler that always rebuilds can produce the right bytes and still fail the reuse contract.

The first build is an edit from an empty snapshot. An editor or test can retain the session. For pure Zig executables, separate invocations can reuse a successful build through an 8 MiB manifest. The driver checks the compiler, arguments, target, source bytes and output digest before returning the whole image. When an input changes, the session can still reuse independently keyed declarations.

The manifest pairs application code with a bounded reverse dependency graph. A call to `lib.read()` reads the binding of `lib` and the public signature of `read`. Editing only the body of `read` leaves its caller valid. Retargeting `lib`, making `read` private or changing its parameter type invalidates the caller. Folded scalar reads follow each constant alias to its initializer. A hit replays the current demands and namespace visits, so a removed call cannot keep code reachable. The graph covers file-level functions with primitive signatures and supported reads. Other bodies still go through semantic analysis. If the graph exceeds 1 MiB, the session discards that proof and can still reuse independent leaves.

For direct builds, `Reachability` can also reuse the previous program after a value edit. `ValueInputs` separates up to 64 literal values from the surrounding source in the eagerly loaded application files. It accepts top-level strings with unchanged source and decoded lengths, and boolean field defaults at the end of a line. The session records which functions read each value, including reads through memoized results. Reads outside a replaceable body prevent this shortcut for that value.

Before requesting the next file, replay reanalyzes changed readers due at that point. The emitted code and private data can change, but outgoing calls, bindings and other effects must still agree. A changed demand, unsupported effect or different later source resumes normal discovery with the bytes already supplied. A hit borrows the manifest for the rest of the build and skips decoding individual declarations. On seven paired `zf` builds, alternating version and sort-order edits took a median 52 ms, compared with 28 ms in original bs. All four edits and reversions produced the same executable bytes as clean builds.

For a byte-only check the session lends the driver a buffer sized to the previous source length plus one. The extra byte distinguishes EOF from growth. If the file grew, the driver finishes reading from the same descriptor. Otherwise the session can keep the observed bytes through a miss and share their digest with the executable index. The previous length never establishes a hit. Across 13 paired runs this cut median `zf` edit time from 53 to 50 ms, with 50 of 52 edits faster.

The driver can also supply syntax during application discovery and specialization. Main package, standard library and named module sources from 2 KiB through 1 MiB share the same slots. One larger named source up to 8 MiB gets a separate slot. Each entry belongs to one compiler binary and must match the current source bytes. The session borrows native syntax columns, newline offsets and instruction use counts from the driver's buffers, with a 64 MiB read budget. Slot collisions, damage, read errors and exhaustion fall back to parsing. The session still resolves imports and builds semantic indexes for the current revision.

On a cold executable build, the third eligible application suspension starts read-ahead from the imports of already supplied files. For a std file with more than four imports, predict siblings only if two imports were supplied after that file. A back edge to std and the outstanding request do not count. The driver considers up to 128 distinct paths, with 3 MiB total and 128 KiB per file including the sentinel. Only demanded files get parsed and take syntax slots.

In 12 balanced cold trials on four Linux cores, optimized bs2 building Debug `zf` saved a median 241 ms (11.6%) over no read-ahead, `linuxwave` saved 450 ms (25.4%) and zig-clap's subcommands example saved 115 ms (8.6%). The `zig init` starter did no read-ahead. Compared with reading up to 256 paths without the sibling check, unused reads fell from 213 to 76 on `zf` and 227 to 60 on `linuxwave`, at a cost of 1 ms and 48 ms respectively. All images matched byte for byte.

On an edit, the first suspended application body gives the driver a position in the previous watch list. The driver considers up to 32 paths during application analysis and up to eight more during library specialization. Each batch reads at most 1 MiB of current std and named dependency sources. It supplies validated syntax or, for files without a slot, raw bytes.

The core consults either batch only on demand and moves each accepted file to the consumed prefix. A specialization that consumed predicted inputs records the expanded prefix, as if it had suspended for each file. After each supply, even on failure, the driver records watches and source hashes in that order. Unused candidates contribute no files or diagnostics. A failed parse, conflicting file claim or ZON dependency takes the usual suspension path. A rejected candidate leaves no ownership claims because the real read can have different imports. A body that consulted the error table must restart on its next missing import because the new file can add names.

The process startup wrapper can request dozens of imports before its first successful analysis. A 16 KiB transcript records each next library path against the preceding library sources, generated wrapper and root declaration names and visibility. A match lets the driver supply that file without repeating the incomplete analysis. A mismatch resumes normal discovery. The session still analyzes the completed wrapper.

For executable builds, the session analyzes application and startup functions before library bodies. The pending library calls, their specializations, error numbering, shared data and namespace visits describe the application boundary. The session stores the library's native code, relocations, debug rows and data as a group. It also records up to 16 distinct public root membership answers from analyzed and replayed declarations. It checks those answers before reusing the group. An unrelated declaration leaves them intact. A public `panic` handler, opaque root reads, excess names, unguarded calls into application code or an unrepresentable argument rule out group reuse.

The application supplies fresh bytes for its own strings. A library lookup records which application symbol and offset provided the first copy of a string, or that the string was absent. Both answers matter: an edit can break sharing or introduce it. Standalone pooled strings can move or disappear. Descriptor tables and unpooled data still have to match, including their symbols.

An exact group hit still skips every library body. After a miss the session analyzes sensitive instances such as comptime strings and callbacks, then tries the remainder of the same image. It drains the root and startup specializations before those first demanded by private imports, so a new caller need not reorder shared dependencies. This second lookup has its own source, atom and data offsets and string observations. It rejects application callbacks, overlapping symbols and unmatched reverse demands on those instances. A partial hit keeps the original record, so restoring the original format can hit the full group again.

Both lookups preserve the order of library sources and the error names contributed by application files between them. File visits follow library paths and nested visits use the path and container instruction, independent of discovery slots. Adding or removing a private import can therefore leave the proof intact. A full lookup with a guarded application callback still requires the original file slots and visits.

The group can include one runtime callback passed directly to a library function. The session checks that the call resolves to the same capture-free local method it inspected at the boundary. The key covers the method, its enclosing source, its position and its bindings to std. Other application reads rule out this shortcut.

The driver reserves 64 KiB of the manifest budget for one replacement index and a change to the declaration bytes. Each replacement refers directly to the verified base by checksum and length. The driver never chains edits. An oversized change replaces the base, and a stale or damaged edit leaves the base usable.

On a group hit, the driver supplies each later library source in the original demand order. The session checks the bytes without parsing them. At the first change it resumes ordinary analysis with the buffered prefix, so an obsolete import cannot cause a spurious error. A failed read reconstructs the current import site. A group that exceeds the budget yields its space to individual declarations. Measure process-to-process edits separately from retained sessions and unchanged executable hits.

## A result records three different relationships

The smallest useful reusable unit is a separately answerable question, not an instruction or necessarily an entire declaration. Begin with declarations, function signatures and runtime bodies. Add layout, field defaults, inferred error sets and generic instances when actual programs require them. A file's syntax and import summary are separate inputs to these questions.

| Relationship | Meaning | Example |
| --- | --- | --- |
| Read | A fact that justified the answer. A changed fact can invalidate it. | A call reads a signature. `@hasDecl` reads presence of one name, including a negative result. |
| Demand | Work required if this result is reachable now. | A non-inlined runtime call requires a callee body even if the signature did not change. |
| Contribution | An observable part of the build owned by this result. | A symbol, diagnostic, export, test, runtime helper request or debug record. |

These are logical distinctions. Store typed slices with each result, not three copies of a graph. A relationship can play more than one role. For example, inlining both reads a body and can change the need for an out-of-line copy. Keep semantic demand distinct from linker liveness: eliminating machine code must not hide a required semantic error.

This separation is the main design decision. **Valid does not mean reachable. Reachable does not mean changed.** Reusing a result must replay its demands and contributions, not just return its value. Recomputing a result replaces its old relationships, even if its value compares equal. Otherwise a later edit can consult a stale dependency.

## One owner advances the revision

`Session` owns the last successful snapshot and at most one mutable attempt. Use direct Zig calls for local evaluation. Only work that crosses an ownership or I/O boundary needs an explicit request and completion. Do not turn each expression, intern lookup or dependency into an event.

1. **Begin.** Pin the input revision and configuration. Give the attempt a fresh generation. Start with an empty reached set, a work queue and a sparse overlay on the last successful snapshot.
2. **Discover.** Parse and lower the root with the vendored frontend. Resolve imports in language order, retaining required syntax or missing-file diagnostics even for semantically unused declarations. Discover exports, root comptime work and requested tests. A speculative input is not itself a root.
3. **Demand and validate.** For each required question, compare its own inputs and validate its previously observed facts in order. On the first changed fact, stop following old reads and evaluate the current question. Never publish diagnostics or demands merely because validation visited an old producer. If validation would force a stale branch, encounters an ambiguous identity or cannot establish a dependency, evaluate afresh.
4. **Evaluate.** The semantic evaluator reads through a recording context. It returns a typed result, its observations, demands and contributions. Compare each exposed fact with its prior value. An unchanged signature can leave callers valid even when the body changed. Replay the accepted result's demands exactly once per question in this attempt.
5. **Lower.** Pass sealed typed IR and the facts it needs to a backend. Its output is symbolic atoms, debug records and any newly required helpers. Feed new demands back through the same queue. Keep ordered language effects on the owner. Never finalize while runnable work, pending completions or unresolved required questions remain.
6. **Finish.** Resolve global contributions such as exports and names in canonical order. If a final name contradicts a provisional read, discard the attempt and start a new generation with the resolved names pinned. Never union the two attempts' demands. Detect repeated conflicting resolutions and report an internal failure rather than retrying forever. With no errors, plan layout and fill the output buffer. Commit by swapping the completed snapshot. On error, return owned diagnostics and discard tentative results.

Initially walk the reached results each revision. Use a per-attempt visited table, not a full scan of historical units. This costs a traversal even for a small edit. Measure it before adding reverse edges, retained reach counts or a no-change shortcut. A no-change shortcut must account for previously missing inputs too. The old compiler's lazy replay is a performance baseline, not a second execution mode to reproduce.

### The session coordinates work without owning the algorithms

The first public operation is `compile(request, sources)` on a session. Inside, a small state machine coordinates the frontend, evaluator and code generator. Each domain also runs directly with ordinary data. The synchronous driver runs each issued batch before asking for more. The simulator holds the same jobs and returns completions in a chosen order.

| State | Input | Decision |
| --- | --- | --- |
| Idle | Begin | Pin inputs, create attempt, queue roots. |
| Active | Advance | Do local work, issue a bounded batch, or wait if only outstanding jobs can make progress. |
| Active | Current completion | Consume its ticket, accept its result and enqueue newly required work. |
| Active | No work or tickets | Resolve outstanding semantic cycles, then finalize or restart with corrected facts. Never treat blocked questions as success. |
| Active | Cancellation or fatal failure | Stop issuing, disallow commit and drain borrowed work. |
| Draining | Last borrow released | Discard attempt, return failure and become idle. If there are no borrows this happens immediately. |
| Any | Unknown, stale or consumed ticket | Reject it without changing the active build. The submitter retains ownership of rejected data. |

Finalization returns the outcome and leaves the session idle. Semantic errors are data until diagnosis finishes; a worker discovering an error first must not win a race to determine the diagnostic set.

### Cycles and comptime need language rules

Deduplicate runtime demand by key. Mutually recursive functions can each use the other's signature without recursively requesting its body value. A pointer to a named type can use its identity before its layout is known. A by-value layout requesting itself needs a diagnostic. Detect a recursive read on the active evaluation stack and let the semantic question decide what is legal. A validation cycle alone is not proof of a program error.

Keep comptime execution inside semantic evaluation initially. A comptime call reads the body and the facts it observes; its caller inherits them. Do not cache executions that depend on mutable pointer state, escaping allocations, effects or evaluation budget unless those observations and effects can be represented faithfully. Start by rerunning them. Preserve branch quotas and source order. Avoid a second evaluator until measurements justify one.

### Identity and memory are part of correctness

- A declaration key identifies its logical owner and name, not its source offset, ZIR index or content. Specializations include canonical comptime arguments. Keep configuration in the session's reuse domain. If anonymous declarations cannot be matched safely, invalidate the enclosing unit.
- Distinguish the identity of a question from the version of each answer. Use small typed IDs within the session. Compare actual facts before retaining a version; a hash can accelerate comparison. Never order output by an allocator address, worker ID or discovery race.
- Source positions are observable. Retain revision-correct spans or regenerate debug and diagnostic records on movement. Start conservatively by invalidating affected results. Do not retain pointers into a replaced parse tree or a worker scratch arena.
- The driver owns pinned input bytes until the core releases them. The session owns durable identities and accepted result storage. The attempt owns pending work and provisional data. Workers borrow sealed inputs and transfer owned outputs. An escaping result must own or pin everything it references. Reclaim superseded storage after the last borrow, not at the end of an unbounded editor session.
- Bound outstanding work and scratch memory. At capacity, stop issuing or run ready work locally. Release optional retained data before returning an allocation failure. Allow a session reset between attempts to bound identity growth. A reset must produce the same next answer as a fresh session. Test with limited allocators before choosing production limits.

## Keep the core callable without an operating system

These are ownership boundaries, not a requirement to create a package per row. Start with ordinary Zig files and typed slices. Share value definitions below their users. No domain imports the CLI or needs a fake filesystem to exercise a decision.

| Owner | Takes | Produces | Does not own |
| --- | --- | --- | --- |
| Driver | CLI or build protocol, host environment | Frozen request, input observations, delivered diagnostics and executable | Language decisions |
| Source and frontend | Named bytes, language and module mappings | Syntax, ZIR, declaration index, import requirements and source spans | Filesystem discovery or cache policy |
| Session | Request, revision, prior results and completions | Required work, accepted results, reached contributions and final outcome | OS handles or worker threads |
| Semantics | ZIR, question, fact reader and local evaluation state | Typed facts, IR, reads, demands and diagnostics | Cross-build persistence or thread scheduling |
| Backend | Typed IR, target, sealed facts and scratch | Machine code and data with symbolic relocations, helper demands and debug records | Final addresses or files |
| Linker | Ordered atoms, target and caller-provided storage | Layout, relocation diagnostics and image bytes | Paths to open, mapping or publication |

Initially the driver passes a complete in-memory source set and runs work synchronously. For external discovery, let the core request missing observations in batches. The driver pins the first answer per input for that attempt, including absence, and restarts if it detects a conflicting observation. Do not imply the OS provides an atomic project snapshot. A read failure is different from an absent path.

Use one writer for shared semantic state. Start parallelism at independent frontend jobs and sealed function lowering. A job ticket identifies the attempt and work item. Accept a completion only once for a live ticket. Drain or discard late results and release their storage before retiring borrowed inputs. A deterministic executor chooses legal completion orders without real threads. Real worker tests still cover synchronization and publication.

Give the linker a checked layout pass and a fill operation over a writable slice. A test can provide memory and the driver can provide a mapped temporary output. This preserves the option to write the executable once. Only the driver publishes it. A publication failure must fail the command even if the in-memory compilation succeeded.

## The first executable should distinguish the designs

Start with Zig 0.17.1, x86_64 Linux, Debug and a static ELF. Use a small explicit startup object that calls an exported C-ABI function and exits with its return value. Keep it outside the language implementation. This tests real calls, relocations and execution without requiring std startup, inline assembly support or a special case for `main`.

```zig
const Config = struct {};
fn leaf() u8 { return 7; }
export fn answer() u8 {
    return if (@hasDecl(Config, "alt")) Config.alt else leaf();
}
```

Upstream Zig 0.17.1 `build-obj -O Debug -target x86_64-linux` and GNU ld supplied the independent baseline. bs2 used its own semantic analysis, x86 emitter and static linker after the vendored frontend. Both produced the following outcomes on Linux. The tests also check reuse and reachability inside bs2.

| Revision | Upstream observation | What bs2 must demonstrate |
| --- | --- | --- |
| Empty `Config`, leaf returns 7 | Exit 7 | Discover a negative lookup and a runtime demand. |
| Change 7 to 9 | Exit 9 | Regenerate the leaf. Reuse the caller's semantic result and symbolic code if its inputs and spans are unchanged. |
| Add `pub const x = 1;` | Exit 9 | The answer to the `alt` lookup stays absent. Refresh any moved source positions. |
| Replace `x` with `pub const alt: u8 = 42;` | Exit 42 | Invalidate the negative lookup. Stop demanding the leaf. |
| Change the unreachable leaf to return 256 | Exit 42 | No semantic overflow diagnostic from the unused body. |
| Remove `alt` | `u8` cannot represent `256` at line 2, column 23 | Reach the broken leaf. Return no image. |
| Restore 7 | Exit 7 | Recover without leaking stale errors or state from the failed attempt. |

## Unchanged requests can skip the frontend

`Session.beginFiles` discovers imports from `root.zig` and visits reachable declarations. A hit retains the symbolic code and replays its call demand. The driver pulls jobs with `next` only when it has capacity. No separate worker queue is required. Jobs own their inputs. `accept` checks the generation and issued state. Only `finish` can commit, after linking succeeds.

The model generates 128 revisions (seed `0xb52`) of eight functions with two exports. It walks the generated calls independently, predicts the exact set of codegen jobs, shuffles completions and compares each image byte for byte with a fresh build. Separate tests cover cancellation, stale and duplicate results, allocation failures, signature changes, line shifts and syntax errors. Five deliberate mutations failed: dropping demand on a hit, ignoring absence, retaining a stale diagnostic, always rebuilding and accepting a cancelled generation.

Four eight-step traces also cross imported signature changes with a worker result delivered before or after a failed link. A retry supplies a replacement object under the same name. Disabling ticket generation checks failed at seed `0xb520`, step 4. A separate regression covers an actual diagnostic mismatch: replay used to report an invalid nested argument before checking the outer callee. A failed binding now sends the whole caller back through ordinary analysis.

The initial single-file Debug test executable took a median 155 ms over nine uncached executions on the x86_64 Linux orb, including native ELF launches. The base image has frame pointers and line records for `answer` and `leaf` at lines 4 and 2. Checked addition traps with `ud2` on overflow; it has no Zig panic trace yet.

The two-function example was too small to distinguish fresh from incremental compilation reliably. `zig build bench-bs2` scales the same example to 4,096 exported callers. Each timing includes producing a caller-owned image. The benchmark checks the image and reuse counts outside the timed region. Median of seven runs in Debug on the x86_64 Linux orb:

| 4,096 callers | First slice | Declaration-local locations | Also skip identical requests' analysis |
| --- | ---: | ---: | ---: |
| Fresh | 3,469 ms | 264 ms | 263 ms |
| Unchanged | 251 ms | 254 ms | 9 ms |
| Leaf edit | 253 ms | 249 ms | 250 ms |
| Introduce `alt` | 3,544 ms | 271 ms | 279 ms |

Computing each return location from the start of the file scanned the same lines thousands of times. Start at the declaration's known position instead. Identical contents for **every previously imported file**, including the root, and the same entry permit relinking the committed units without parsing. Cancellation or link failure leaves that snapshot intact. Include future options in this comparison or disable it. These are verification costs, not production speed estimates.

## An edit in an imported file skips unchanged files

`compileFiles` accepts a complete set of package-relative paths and source bytes. Resolve `.zig` imports relative to the importing file. Normalization collapses aliases and rejects walks above the package root. A file retains paths, never pointers to imported files that another revision could retire. The frontend discovers imports even in unused code. Unimported inputs supply no exports or diagnostics. A visited set terminates import cycles. File discovery order determines export order, independent of how the driver orders the inputs.

A call accepts up to 64 source parameters and 64 IR slots after lowering. Each mask fits in one machine word. Comptime arguments consume no slots, slices consume two, and a hidden result pointer consumes one. A private 128-bit vector occupies one IR slot pointing to an immutable snapshot. The layout marks that slot after erasure and expansion. Native calls pass the contents by value.

The signature owns one entry per declared parameter in its symbol arena. Cached prototypes use the file arena. Resolution copies the columns before changing a cached prototype. Integer calls share empty floating-point masks. Other calls keep the masks and any extended result destination in the IR arena, and workers copy them along with the instructions.

`sysv_amd64` assigns six integer and eight SSE registers independently. Spills follow source order starting at RBP + 16. Scalars take eight bytes. Vectors share the SSE bank with C floats and spill to 16 bytes at the next 16-byte boundary. The caller reserves space for its largest outgoing call including padding at the bottom of its frame. The caller extends narrow integers to 32 bits according to the parameter type. Exported functions do the same for narrow results. A byte model checks mixed spills and a native Debug Zig caller and callee check the generated transfers.

Sema emits ordered definitions for parameters, constants, calls, widening and checked arithmetic. A local initializer runs once. Nested calls finish before the enclosing call records its contiguous range of argument references. Each call has its own signature dependency and relocation, even when several call the same function. The work queue demands that function once. Arithmetic uses the wider operand type before widening to the return type. Changing a field from `u8` to `u16` can therefore invalidate code even when the number stays the same.

The model explores two outgoing calls per function. A mutation that validated only the first signature incorrectly reused two units instead of one after an edit to the second. The ELF test separately decodes call destinations in 64 shuffled layouts (seed `0xe1f`). The IR interpreter consumes an expected call trace, so a repeated initializer or reordered argument fails even if the final answer matches. The x86 emitter keeps the latest result in EAX and saves values that must survive later operations in frame slots. Pending definitions live until generation finishes. Each worker copies its input so cancellation never invalidates a running job.

Each file owns its source, syntax, ZIR and declaration index. The active and committed snapshots can share the same immutable file. On cancellation, discard only files absent from the committed snapshot; on commit, do the reverse. A cached call still resolves the current alias and checks visibility and signature. Non-exported symbols include their file name so two files can both define `pick`. The linker records the file for each line entry.

With 4,096 callers the same Debug benchmark took 256 ms to edit a leaf in the caller file and 42 ms to edit it in `lib.zig`. Both cases regenerated just the leaf. The split build took 275 ms fresh, 11 ms unchanged and 279 ms when the lookup changed in the root. Holding frontend scratch buffers in the file arenas originally retained 29.8 MB. Letting the frontend free temporaries and reserving declaration and unit tables reduced this to 10.1 MB. `bench-bs2` reports requested bytes still allocated after a fresh build, excluding the output image, in KiB. This is neither peak memory nor process RSS.

## How to decide whether to continue

1. **One-shot build.** Compile the direct call into an image in memory. Verify exit status, frame and line information, and a Debug safety failure. Reuse the vendored frontend. Admit existing encoders, atom types and ELF routines only where they can run without the old compilation coordinator.
2. **Revision build.** Run the table through the same production entry point with a retained session and a fresh one. Require identical images or diagnostics, then check work counters. The graph model starts from generated logical operations, never the compiler's edge iterator. Verify edge recording separately from traversal.
3. **Simulation.** Vary job order, cancel during lowering, deliver duplicate and stale completions, fail allocations and exhaust a bounded queue. Compare the next successful build with a fresh session. Record seeds, reduce failing traces and preserve real regressions. Prove the checks reject a dropped demand, an ignored negative lookup, an obsolete diagnostic and unconditional rebuilding.
4. **Measure before scaling.** In Debug, time setup, execution, observation and reset separately. Report cases per second, allocations, peak retained bytes and edit-to-result time including recompilation. Separately benchmark production compiler builds on identical inputs against the existing compiler and pinned Zig Debug. Measure cold, no-change, leaf and high-fan-out changes, plus output size and runtime. Compare a simple fresh traversal with retained validation before investing in finer invalidation.

Do not remove the reference compiler or its distinct integration checks at this gate. If the design holds, expand toward `build-exe`, `run`, `test`, std, conformance, persistent reuse and the remaining targets. Restore the rolling two-release contract. Defer disk formats, generic query frameworks, a parallel semantic scheduler and a new build runner until a measured need or a language requirement forces the decision.
