//! Merges the functions and constants of a module that say the same, which
//! generic code makes many of: once types are erased, an `ArrayList(*A)` is
//! an `ArrayList(*B)`. LLVM merges functions too, but only after it has
//! optimized each.
//!
//! It works on the text that Module writes, whose own symbols are `@.f12`
//! (functions) and `@.c34` (constants), all without a significant address.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Hasher = @import("../InternPool.zig").Hasher;

const Item = struct {
    /// Its definition, in the text.
    start: usize,
    end: usize,
    /// Its references, in `refs`; the first of each function or constant
    /// is its own name.
    refs_start: usize,
    refs_end: usize,
    /// A hash of the definition without the names it refers to.
    shape: u128,
    /// The item that stands for this one: itself unless they are the same.
    root: u32,
};

const Ref = struct { start: usize, end: usize, item: ?u32 };

/// `text` with one definition for each set of equal ones, and every
/// reference to it. The caller owns the result.
pub fn merge(gpa: Allocator, text: []const u8) Allocator.Error![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var items: std.ArrayList(Item) = .empty;
    var names: std.StringHashMapUnmanaged(u32) = .empty;
    var at: usize = 0;
    while (at < text.len) {
        const line_end = if (std.mem.findScalarPos(u8, text, at, '\n')) |i| i + 1 else text.len;
        const line = text[at..line_end];
        const constant = std.mem.startsWith(u8, line, "@.c");
        const function = std.mem.startsWith(u8, line, "define internal ");
        const end = if (function) (std.mem.findPos(u8, text, at, "\n}\n") orelse text.len - 3) + 3 else line_end;
        if (constant or function) if (symbolPos(text, at, line_end)) |name| {
            try names.put(arena, text[name.start..name.end], @intCast(items.items.len));
            try items.append(arena, .{ .start = at, .end = end, .refs_start = 0, .refs_end = 0, .shape = 0, .root = @intCast(items.items.len) });
        };
        at = end;
    }

    var refs: std.ArrayList(Ref) = .empty;
    var next: usize = 0;
    at = 0;
    while (symbolPos(text, at, text.len)) |name| : (at = name.end) {
        while (next < items.items.len and items.items[next].end <= name.start) next += 1;
        if (next < items.items.len and items.items[next].start <= name.start) {
            const item = &items.items[next];
            if (item.refs_end == 0) item.refs_start = refs.items.len;
            item.refs_end = refs.items.len + 1;
        }
        try refs.append(arena, .{ .start = name.start, .end = name.end, .item = names.get(text[name.start..name.end]) });
    }

    for (items.items, 0..) |*item, i| {
        var hasher: Hasher = .init("llvm shape");
        at = item.start;
        for (refs.items[item.refs_start..item.refs_end]) |r| {
            hasher.bytes(text[at..r.start]);
            if (r.item == null) hasher.bytes(text[r.start..r.end]) else hasher.bytes(if (r.item.? == i) "self" else "other");
            at = r.end;
        }
        hasher.bytes(text[at..item.end]);
        item.shape = hasher.final();
    }

    // Merging two items can make those that refer to them equal.
    var seen: std.AutoHashMapUnmanaged(u128, u32) = .empty;
    var changed = true;
    while (changed) {
        changed = false;
        seen.clearRetainingCapacity();
        for (items.items, 0..) |*item, i| {
            if (item.root != i) continue;
            var hasher: Hasher = .init("llvm item");
            hasher.bytes(std.mem.asBytes(&item.shape));
            for (refs.items[item.refs_start..item.refs_end]) |r| if (r.item) |to| if (to != i) hasher.bytes(std.mem.asBytes(&rootOf(items.items, to)));
            const gop = try seen.getOrPut(arena, hasher.final());
            if (gop.found_existing) {
                item.root = gop.value_ptr.*;
                changed = true;
            } else gop.value_ptr.* = @intCast(i);
        }
    }

    var out: std.ArrayList(u8) = try .initCapacity(gpa, text.len);
    errdefer out.deinit(gpa);
    at = 0;
    next = 0;
    for (refs.items) |r| {
        // Whole definitions that others stand for go.
        while (next < items.items.len and items.items[next].start <= r.start) : (next += 1) if (items.items[next].root != next) {
            if (items.items[next].start > at) try out.appendSlice(gpa, text[at..items.items[next].start]);
            at = @max(at, items.items[next].end);
        };
        if (r.start < at) continue;
        try out.appendSlice(gpa, text[at..r.start]);
        const name = if (r.item) |i| refs.items[items.items[rootOf(items.items, i)].refs_start] else r;
        try out.appendSlice(gpa, text[name.start..name.end]);
        at = r.end;
    }
    try out.appendSlice(gpa, text[at..]);
    return out.toOwnedSlice(gpa);
}

fn rootOf(items: []const Item, i: u32) u32 {
    var root = i;
    while (items[root].root != root) root = items[root].root;
    return root;
}

/// The first `@.f12` or `@.c34` from `from` on that starts before `end`.
fn symbolPos(text: []const u8, from: usize, end: usize) ?struct { start: usize, end: usize } {
    var at = from;
    while (std.mem.findPos(u8, text[0..end], at, "@.")) |start| {
        at = start + 2;
        if (at == end or (text[at] != 'f' and text[at] != 'c')) continue;
        at += 1;
        const digits = at;
        while (at < end and std.ascii.isDigit(text[at])) at += 1;
        if (at != digits) return .{ .start = start, .end = at };
    }
    return null;
}

fn expectMerged(expected: []const u8, text: []const u8) !void {
    const got = try merge(testing.allocator, text);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

test "equal functions and constants become one, and so do those that use them" {
    try expectMerged(
        \\@"out" = alias i8, ptr @.f3
        \\@.c1 = private constant i8 1
        \\@.c3 = private constant i8 3
        \\define internal i8 @.f3() {
        \\  %a = load i8, ptr @.c1
        \\  ret i8 %a
        \\}
        \\define internal i8 @.f5() {
        \\  %a = call i8 @.f3()
        \\  ret i8 %a
        \\}
        \\!0 = !{ptr @.f3, ptr @.f5}
        \\
    ,
        \\@"out" = alias i8, ptr @.f4
        \\@.c1 = private constant i8 1
        \\@.c2 = private constant i8 1
        \\@.c3 = private constant i8 3
        \\define internal i8 @.f3() {
        \\  %a = load i8, ptr @.c1
        \\  ret i8 %a
        \\}
        \\define internal i8 @.f4() {
        \\  %a = load i8, ptr @.c2
        \\  ret i8 %a
        \\}
        \\define internal i8 @.f5() {
        \\  %a = call i8 @.f3()
        \\  ret i8 %a
        \\}
        \\define internal i8 @.f6() {
        \\  %a = call i8 @.f4()
        \\  ret i8 %a
        \\}
        \\!0 = !{ptr @.f4, ptr @.f6}
        \\
    );
}

test "a function that calls itself equals one that calls itself, not one that calls it" {
    const f1 = "define internal void @.f1() {\n  call void @.f1()\n}\n";
    const f2 = "define internal void @.f2() {\n  call void @.f2()\n}\n";
    const f3 = "define internal void @.f3() {\n  call void @.f1()\n}\n";
    try expectMerged(f1 ++ f3, f1 ++ f2 ++ f3);
}

test "definitions that differ in anything but names of equal things stay" {
    const text =
        \\@.c1 = private constant i8 1, align 1
        \\@.c2 = private constant i8 1, align 2
        \\@.n1 = internal global i8 0
        \\@.n2 = internal global i8 0
        \\define internal ptr @.f1() {
        \\  ret ptr @.n1
        \\}
        \\define internal ptr @.f2() {
        \\  ret ptr @.n2
        \\}
        \\define internal ptr @.f3() {
        \\  ret ptr @.f1
        \\}
        \\define internal ptr @.f4() {
        \\  ret ptr @.f2
        \\}
        \\
    ;
    try expectMerged(text, text);
}
