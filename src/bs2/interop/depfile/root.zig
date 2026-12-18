//! One complete `zig cc -MD -MV -MF` rule. The caller resolves paths
//! relative to the compiler's working directory.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

pub const Error = error{InvalidDepFile};

/// Constant space. The iterator and every path borrow the unchanged input.
/// On error discard the iterator and all dependencies seen so far.
pub const Iterator = struct {
    tokens: std.Build.Cache.DepTokenizer,

    pub fn init(bytes: []const u8) Error!Iterator {
        // Clang emits literal tabs in names, which DepTokenizer would split.
        // Require the final newline so a short read can't shorten a path.
        if (!std.mem.endsWith(u8, bytes, "\n") or std.mem.findAny(u8, bytes, "\x00\t") != null)
            return error.InvalidDepFile;
        var it: Iterator = .{ .tokens = .{ .bytes = bytes } };
        switch (it.tokens.next() orelse return error.InvalidDepFile) {
            .target, .target_must_resolve => {},
            else => return error.InvalidDepFile,
        }
        if (!std.mem.startsWith(u8, bytes[it.tokens.index..], " ")) return error.InvalidDepFile;
        return it;
    }

    /// Source first, then headers in emission order, including repeats.
    pub fn next(it: *Iterator) Error!?[]const u8 {
        const remaining = it.tokens.bytes[it.tokens.index..];
        if (remaining.len == 0) return null;
        const token = it.tokens.next() orelse {
            // A target without a source or a dangling continuation is incomplete.
            if (std.mem.eql(u8, remaining, "\n") or std.mem.eql(u8, remaining, "\r\n")) return null;
            return error.InvalidDepFile;
        };
        // -MV quotes prerequisites rather than backslash-escaping spaces.
        // Clang also converts literal backslashes to forward slashes.
        if (token != .prereq) return error.InvalidDepFile;
        const path = token.prereq;
        if (path.len == 0 or std.mem.findAny(u8, path, "\r\n\"\\") != null) return error.InvalidDepFile;
        const suffix = it.tokens.bytes[it.tokens.index..];
        if (suffix.len == 0 or (suffix[0] != ' ' and suffix[0] != '\n' and suffix[0] != '\r'))
            return error.InvalidDepFile;
        return path;
    }
};

/// A listener's source order is fixed. Clang may omit the depfile on a
/// fatal error, so retain one complete rule per source until replacement.
pub const History = struct {
    gpa: Allocator,
    rules: std.ArrayList([]const u8),

    pub fn init(gpa: Allocator) History {
        return .{ .gpa = gpa, .rules = .empty };
    }

    pub fn deinit(h: *History) void {
        for (h.rules.items) |rule| h.gpa.free(rule);
        h.rules.deinit(h.gpa);
        h.* = undefined;
    }

    /// Current paths borrow rule. Replayed paths borrow history until the
    /// next update for that source. A partial rule changes neither list.
    pub fn collect(h: ?*History, index: usize, rule: ?[]const u8, arena: Allocator, headers: *std.ArrayList([]const u8)) !void {
        const bytes = rule orelse if (h) |history| blk: {
            if (index >= history.rules.items.len) return;
            const old = history.rules.items[index];
            if (old.len == 0) return;
            break :blk old;
        } else return;
        const start = headers.items.len;
        errdefer headers.shrinkRetainingCapacity(start);
        var it = try Iterator.init(bytes);
        _ = try it.next(); // The driver watches explicit sources separately.
        while (try it.next()) |path| try headers.append(arena, path);

        const history = h orelse return;
        if (rule == null) return;
        while (history.rules.items.len <= index) try history.rules.append(history.gpa, "");
        const saved = try history.gpa.dupe(u8, bytes);
        history.gpa.free(history.rules.items[index]);
        history.rules.items[index] = saved;
    }
};

test "missing and partial updates retain only the last complete rule for each source" {
    const gpa = testing.allocator;
    var h: History = .init(gpa);
    defer h.deinit();
    var headers: std.ArrayList([]const u8) = .empty;
    defer headers.deinit(gpa);
    var rule = "b.o: b.c old.h\n".*;
    try History.collect(&h, 0, null, gpa, &headers);
    try History.collect(&h, 1, &rule, gpa, &headers);
    try testing.expectEqualStrings("old.h", headers.items[0]);
    @memset(&rule, 0);
    headers.clearRetainingCapacity();
    try History.collect(&h, 0, "a.o: a.c a.h\n", gpa, &headers);
    try testing.expectError(error.InvalidDepFile, History.collect(&h, 1, "b.o: b.c new.h \"\"\n", gpa, &headers));
    try History.collect(&h, 1, null, gpa, &headers);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "a.h", "old.h" }), headers.items);
    headers.clearRetainingCapacity();
    try History.collect(&h, 1, "b.o: b.c\n", gpa, &headers);
    try History.collect(&h, 1, null, gpa, &headers);
    try testing.expectEqual(0, headers.items.len);
}

test "Zig 0.17.1 cc -O0 -g -MD -MV -MF preserves quoted dollars and wraps lines" {
    const bytes =
        \\output\ object\ \#$$.o: "test #$.c" "a b.h" "a$b.h" "a#b.h" a:b.h a/b.h "a/ b.h" \
        \\  "a$$b.h"
        \\
    ;
    var it = try Iterator.init(bytes);
    for ([_][]const u8{ "test #$.c", "a b.h", "a$b.h", "a#b.h", "a:b.h", "a/b.h", "a/ b.h", "a$$b.h" }) |path| {
        try testing.expectEqualStrings(path, (try it.next()).?);
    }
    try testing.expectEqual(null, try it.next());
}

test "borrow paths without normalizing or deduplicating" {
    const bytes = "x.o: ../x.c \\\r\n  /a.h /a.h\r\n";
    var it = try Iterator.init(bytes);
    const source = (try it.next()).?;
    try testing.expect(source.ptr == bytes.ptr + 5);
    try testing.expectEqualStrings("../x.c", source);
    try testing.expectEqualStrings("/a.h", (try it.next()).?);
    try testing.expectEqualStrings("/a.h", (try it.next()).?);
    try testing.expectEqual(null, try it.next());
    try testing.expectEqual(null, try it.next());
}

fn readAll(bytes: []const u8) Error!void {
    var it = try Iterator.init(bytes);
    while (try it.next()) |_| {}
}

test "reject incomplete rules and ambiguous paths instead of losing dependencies" {
    const rule = "a.o: a.c \\\n  \"a b.h\"\n";
    for (0..rule.len) |n| try testing.expectError(error.InvalidDepFile, readAll(rule[0..n]));
    try readAll(rule);
    for ([_][]const u8{
        "a.o:\n",          "a.o: \n",           "a.o a.c\n",       "a.o: a.c\nb.o: b.c\n",
        "a.o: a.c \"\"\n", "a.o: a.c \"x\"y\n", "a.o: tab\tx.h\n", "a.o: a\x00.c\n",
    }) |bytes| try testing.expectError(error.InvalidDepFile, readAll(bytes));
}
