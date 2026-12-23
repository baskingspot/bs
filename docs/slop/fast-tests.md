# Fast Debug tests

Use `just unit` while editing. It runs the native suites without building bs,
the web tools or a directory of programs. `just test` still runs the integration
checks. A cached Zig test step runs no assertions. To time execution, take the
test executable from `zig build test-unit --verbose` after an edit and run it
directly with `--seed=1`.

`test-unit` includes bs's default suite, `zig build test-fast`, which compiles
`test/run`, `test/diag` and `test/programs/corpus` in a few compilations.
[driver.md](driver.md) says where a new test goes.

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
| Manifest and Store | Cut a log at each byte, replace damaged tails and corrupt checksums. Compare eviction and merge plans with simple selection and first-writer models. | Locking, atomic replacement, hard links, reopening and mapping packs. |
| C and translation inputs | Feed header metadata and bytes around the timestamp threshold, including replacement and short reads. | Clang dependency output and actual include search. |
| Emit | Enumerate two workers and up to four jobs across publication, claim, completion and shutdown. Compare counters and actions with a per-job ownership model. | Real one- and multi-thread binaries and failure propagation. |
| Proof pass | Evaluate 84 guarded operations on all 256 byte values with wider arithmetic. Check the actual IR branch after proving, including cases where the check must stay. | Panic text, machine traps and target-specific lowering. |
| SSA | Generate 256 lifetime schedules. Check register occupancy, register pairs, survival and disjoint lifetimes. | Calling conventions, clobbers and executed spill code. |
| Linkers | Decode emitted objects and debug data. Index dSYM test symbols once, retaining every lookup and page boundary. | OS loading, TLS, signing, unwinding and cross-thread byte equality. |

## Where to move more program tests

1. **Replay and edit builds.** Model `Replay.walk`, `settle` and invalidation
   together. Generate edits that add and remove a dependency, change a name,
   or leave a result hash unchanged. Compare live nodes and effects with a
   fresh graph traversal. Retry tests alone cannot establish graph correctness.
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
   a mixture. Exercise block and batch reuse under a denied allocation budget.
5. **Backends and linkers.** Generate instruction fields, relocations, archive
   member dependencies and branch distances around encoding limits. Compare
   bytes or resolved addresses with an independent decoder. Keep actual ABI
   and OS tests. Static encoders need properties, not lifecycle states.
6. **Language and diagnostics.** Generate accepted and rejected neighbors for
   coercions, comptime limits and syntax differences in each language. Check
   source spans in memory. Keep CLI snapshots for presentation, lint policy,
   version discovery and path selection. The vendored parser, pure lint rules,
   hashing and formatting need examples or round trips, not new statecharts.
