//! The general-purpose allocator of a bs process.
//!
//! In ReleaseSafe it is std's SafeAllocator, as std.start would pick, but
//! over SmpAllocator instead of the page allocator. Over the page allocator
//! it reuses no memory, so every freed bucket and large block is unmapped,
//! and with CodeGen workers each unmap interrupts every other core to flush
//! its TLB: std's tests took 14 s on one thread and 17 s on four. It still
//! catches double and mismatched frees and corrupted allocation footers; a
//! write after free no longer faults, since the memory stays mapped.
//!
//! In Debug it is the same, for the same reason: over the page allocator the
//! unmaps took a third of a Debug bs's CPU time and half its wall time, and
//! the test suite runs little else (2026-12-24). It also fills freed memory
//! and checks that nobody wrote to it. It records no stack trace per
//! allocation, which made a Debug bs 3–4x slower and `zig build test` with
//! it (2026-11-04). `BS_ALLOC_TRACES=<frames>` records them, to find where a
//! leaked or doubly freed block came from, and takes the page allocator, so
//! that every use after free faults. That holds with libc linked too: a bs
//! for macOS always links libSystem, and std.start still picks SafeAllocator
//! with traces there, which on aarch64-macos unwind through DWARF CFI and
//! made a Debug bs about 4x slower.
//!
//! In every mode it keeps up to 16 MiB of freed large blocks for reuse
//! (`BlockCache`). More buys little: on ghostty's lib-vt, 128 MiB took 1 s off
//! a 9.9 s cold build at 145 MB more peak memory, 16 MiB 0.6 s at 32 MB.

const std = @import("std");
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

const BlockCache = @import("BlockCache.zig");

const Gpa = @This();

block_cache: BlockCache,
safe: std.heap.SafeAllocator,

const use_safe = builtin.mode == .debug or (builtin.mode == .safe and !builtin.link_libc);
const use_block_cache = !builtin.link_libc;

/// `gpa` must not move: the allocator points into it.
pub fn init(gpa: *Gpa, process: std.process.Init) Allocator {
    gpa.block_cache = .init(std.heap.smp_allocator, 16 << 20);
    if (use_safe) {
        const traces = process.environ_map.get("BS_ALLOC_TRACES");
        const frames = if (traces) |v| std.fmt.parseInt(usize, v, 10) catch 7 else 0;
        gpa.safe = .init(if (traces == null) gpa.block_cache.allocator() else std.heap.page_allocator, .{ .stack_trace_frames = frames });
        return gpa.safe.allocator();
    }
    return if (use_block_cache) gpa.block_cache.allocator() else process.gpa;
}

/// Reports leaks, as std.start does for the allocator it made.
pub fn deinit(gpa: *Gpa) void {
    if (use_safe) _ = gpa.safe.deinit();
    gpa.* = undefined;
}
