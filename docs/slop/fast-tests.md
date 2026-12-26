# Fast Debug tests

Use `just unit` while editing: the unit tests and `src/compile_tests`, which
start no compiler. `just test` adds the default suite and the integration
checks. `BS_TEST_TIMES=1` lists the slowest unit and compile tests. With an installed bs both build bs in under a second after an edit
([driver.md](driver.md), which also says where a new test goes). A cached test
step runs no assertions. To time execution, take the test executable from
`zig build test-unit --verbose` after an edit and run it directly.

## Model decisions where the compiler makes them

Keep the transition in production code. The driver owns files, clocks,
threads and child processes. Tests supply observations in a chosen order and
check the decisions against a simpler model. A flat enum or a queue cursor
usually suffices. Use nested states when a parent transition cancels or
drains several independent activities, as in a build with workers. Do not
duplicate the compiler in a test harness.

| Area | What the native tests exercise | What still needs a real boundary |
| --- | --- | --- |
| Compiler server | Feed two updates, exit and trailing bytes to the shared frame reader at every truncation. Only complete updates run. | Pipe flushing, client compatibility, build runner exit and diagnostics. |
| Frontend loader | Main and helper claim probes and lowering work. Reverse completion order, fail one job and drain the other. | Filesystem identity, import paths, mutexes and wakeups. |
| Zcu and Sema | Generate 32 eight-function graphs in memory. Shuffle analysis queues and compare emitted bodies with transitive closure from both exports, including duplicates and cycles. | Multi-file imports, std, error rendering and whole-program determinism. |
| InternPool | Interrupt initialization at each allocation. Successful construction and every partial state must release all owned memory. | Concurrent readers of published buffers. |
| Incremental | Drive retries through lazy, eager and disabled replay. Name and memory reruns preserve restrictions. | Compare edited, clean and cache-off builds for the same sources. |
| Replay | `src/compile_tests/edit_model.zig` makes 48 sequences of 16 random edits of a program in three files. A model of the program says its exit code or errors, the functions and variables a fresh traversal finds, and which functions must and which may be analyzed again. `edit_shapes.zig` edits a program that uses far more of the language, without a model: each build must give the errors, symbols, output and cache records of one without the cache, also after one that was killed or met a full disk. | Objects, link inputs, compiler_rt and shared libraries (`edits.zig`). |
| IR passes | `src/compile_tests/pass_programs.zig` compiles 400 random cases, half for the baseline x86_64 CPU and half for x86_64_v2, and compares what each observes, for six inputs, with an evaluator of its syntax tree. 200 of them run for aarch64-linux under qemu too. | `f16`, `@round`, `@mulAdd`, memory operands of inline assembly, memory order between threads, and the C ABI (`test/run`, `test/link_input`). |
| Manifest and Store | Cut a log at each byte, replace damaged tails and corrupt checksums. Compare eviction and merge plans with simple selection and first-writer models. | Locking, atomic replacement, hard links, reopening and mapping packs. |
| C and translation inputs | Feed header metadata and bytes around the timestamp threshold, including replacement and short reads. | Clang dependency output and actual include search. |
| Emit | Enumerate two workers and up to four jobs across publication, claim, completion and shutdown. Compare counters and actions with a per-job ownership model. | Real one- and multi-thread binaries and failure propagation. |
| Proof pass | Evaluate 84 guarded operations on all 256 byte values with wider arithmetic. Check the actual IR branch after proving, including cases where the check must stay. | Panic text, machine traps and target-specific lowering. |
| SSA | Generate 256 lifetime schedules. Check register occupancy, register pairs, survival and disjoint lifetimes. | Calling conventions, clobbers and executed spill code. |
| Linkers | Decode emitted objects and debug data. Index dSYM test symbols once, retaining every lookup and page boundary. | OS loading, TLS, signing, unwinding and cross-thread byte equality. |

## Where to move more program tests

1. **More of the language in random programs.** Both generators know
   functions, structs, arrays and pointers, and the one for the passes also
   errors, optionals, unions, slices, floats and vectors. For the cache, add
   the new shape's texts to `edit_shapes.txt`, then check that a deliberate bug
   in its rule fails.
2. **Proof and lowering.** Move each remaining `test/run/prove*` case only
   after a direct test distinguishes the relevant mistake. All 50 original
   programs also passed with proving disabled. Keep execution for bad proofs
   that would change a panic or value. For memory proofs, generate stores,
   aliases and joins; compare reads with a byte-array model.
3. **Build runner and tools.** Split child scheduling from spawn/wait. Feed
   successful, failed and cancelled completions to the build graph and C batch.
   Check that blocked dependents never start and every started child is reaped.
   Keep one real invocation per distinct protocol and toolchain contract.
4. **Pack publication and reuse.** Interrupt append, compact, publish and
   unlink. Reopening must see the old commit, the new commit or a miss, never
   a mixture. `compile_tests/failed_builds.zig` does so for whole builds: a hooked
   `std.Io` kills a forked build at each operation, fails one, or evicts the
   compilation while a build waits for its lock. Exercise block and batch reuse under a denied allocation budget.
5. **Backends and linkers.** Generate instruction fields, relocations, archive
   member dependencies and branch distances around encoding limits. Compare
   bytes or resolved addresses with an independent decoder. Keep actual ABI
   and OS tests. Static encoders need properties, not lifecycle states.
6. **Language and diagnostics.** Generate accepted and rejected neighbors for
   coercions, comptime limits and syntax differences in each language. Check
   source spans in memory. Keep CLI snapshots for presentation, lint policy,
   version discovery and path selection. The vendored parser, pure lint rules,
   hashing and formatting need examples or round trips, not new statecharts.

## Random programs and edits

Both tests derive what they expect from their own syntax tree, so a mistake in
the compiler cannot be in the expectation too. A failure prints its seed and a
reduced case. Both run everything through the production path: an edit build
takes 5 ms, so there is no model of the disk, and `elide` decides together with
the backend, so an interpreter of the IR would miss it.

To hunt, raise `n_seeds` and move `first_seed` in the test. After a change to a
pass or to invalidation, put a likely mistake in it and see that the test fails.
If it does not, the generator may lack the shape the mistake needs: a local
struct whose address a call takes was one in 700 cases, and a bug in sroa's
escape rule passed, until `Generator.lend` made more.

`edit_model.zig` compares the last two builds of a sequence with full ones,
which finds what the program does not show, such as lines. It does not find
these deliberate bugs, which `edits.zig` covers where it says so: errors of a
function that is no longer reached (covered), an inline result that went away
(covered), nodes of deleted declarations that stay in the manifest (they cost
space only, since an outdated node is analyzed again), and changed data that
only a function the walk did not enter points to (covered).
