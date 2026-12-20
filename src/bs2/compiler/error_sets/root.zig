const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;

pub const InternOrder = std.array_hash_map.String(void);

/// An explicit type borrows unique, decoded names. Null is anyerror, not
/// error{} or an inferred set (whose identity belongs to its function).
pub const Set = struct {
    members: ?[]const []const u8,

    pub const all: Set = .{ .members = null };

    pub fn contains(set: Set, name: []const u8) bool {
        for (set.members orelse return true) |other| if (std.mem.eql(u8, name, other)) return true;
        return false;
    }

    pub fn missing(dest: Set, src: []const []const u8) ?[]const u8 {
        const fields = dest.members orelse return null;
        if (fields.ptr == src.ptr and fields.len == src.len) return null;
        for (src, 0..) |name, i| {
            // Replaying an unchanged declaration in new ZIR stays linear.
            if (i < fields.len and std.mem.eql(u8, name, fields[i])) continue;
            if (!dest.contains(name)) return name;
        }
        return null;
    }

    pub fn subsetOf(src: Set, dest: Set) bool {
        if (dest.members == null) return true;
        return dest.missing(src.members orelse return false) == null;
    }

    pub const Mismatch = struct { from: Set, to: Set };

    pub fn storedMismatch(src: Set, dest: Set, writable: bool) ?Mismatch {
        if (!src.subsetOf(dest)) return .{ .from = src, .to = dest };
        if (writable and !dest.subsetOf(src)) return .{ .from = dest, .to = src };
        return null;
    }

    /// On a failed subset check Zig lists every missing name in source
    /// order, even though the type in the primary diagnostic is sorted.
    pub fn mismatchNotes(src: Set, dest: Set, arena: Allocator) ![]const []const u8 {
        const members = src.members orelse return &.{"global error set cannot cast into a smaller set"};
        var notes: std.ArrayList([]const u8) = .empty;
        for (members) |name| {
            if (dest.contains(name)) continue;
            try notes.append(arena, try arena.print("'error.{s}' not a member of destination error set", .{name}));
        }
        return notes.items;
    }

    pub fn intersects(a: Set, b: Set) bool {
        const fields = b.members orelse return a.members == null or a.members.?.len != 0;
        for (fields) |name| if (a.contains(name)) return true;
        return false;
    }

    /// Canonical spelling must not reorder reflected fields or private codes.
    pub fn sorted(set: Set, arena: Allocator) !Set {
        const members = try arena.dupe([]const u8, set.members orelse return .all);
        std.mem.sort([]const u8, members, {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
        return .{ .members = members };
    }

    pub fn eql(a: Set, b: Set) bool {
        const left = a.members orelse return b.members == null;
        const right = b.members orelse return false;
        return left.len == right.len and a.missing(right) == null;
    }

    pub fn sameNames(a: Set, b: Set) bool {
        const left = a.members orelse return b.members == null;
        const right = b.members orelse return false;
        if (left.len != right.len) return false;
        for (left, right) |x, y| if (!std.mem.eql(u8, x, y)) return false;
        return true;
    }

    pub fn merge(a: Set, b: Set, arena: Allocator) !Set {
        const left = a.members orelse return .all;
        const right = b.members orelse return .all;
        var merged: Merge = .{};
        try merged.add(left);
        try merged.add(right);
        return .{ .members = try merged.finish(arena) };
    }

    fn earlier(codes: *const InternOrder, a: []const u8, b: []const u8) bool {
        return codes.getIndex(a).? < codes.getIndex(b).?;
    }

    /// Unlike `||`, peer resolution reflects names in intern order, even
    /// when a name first appeared outside the declarations being joined.
    pub fn resolve(peers: []const Set, codes: *const InternOrder, arena: Allocator) !Set {
        for (peers) |peer| if (peer.members == null) return .all;
        var merged: Members = .empty;
        for (peers) |peer| for (peer.members.?) |name| {
            if (!codes.contains(name)) return error.MissingMember;
            try merged.add(name);
        };
        std.mem.sort([]const u8, merged.names[0..merged.len], codes, earlier);
        return .{ .members = try arena.dupe([]const u8, merged.items()) };
    }
};

/// A coercion checks the whole type. An explicit cast checks only the
/// active failure. Zero is always the success path, even for error{}.
pub const Conversion = enum {
    implicit,
    explicit,

    pub const Source = enum { bare, payload_or_error };

    pub fn needsGuard(mode: Conversion, src: Set, dest: Set, source: Source) !bool {
        // Disjoint unions still share a success path. Bare errors don't.
        if (mode == .explicit and source == .bare and !src.intersects(dest)) return error.TypeMismatch;
        if (src.subsetOf(dest)) return false;
        if (mode == .implicit) return error.TypeMismatch;
        return true;
    }
};

test "only explicit narrowing needs a membership guard" {
    const a: Set = .{ .members = &.{"A"} };
    const ab: Set = .{ .members = &.{ "B", "A" } };
    const empty: Set = .{ .members = &.{} };
    for ([_]Set{ empty, a, ab, .all }, 0..) |src, i| {
        for ([_]Set{ empty, a, ab, .all }, 0..) |dest, j| {
            try testing.expectEqual(i > j, src.storedMismatch(dest, false) != null);
            try testing.expectEqual(i != j, src.storedMismatch(dest, true) != null);
            try testing.expectEqual(i > j, try Conversion.explicit.needsGuard(src, dest, .payload_or_error));
            if (i > j) try testing.expectError(error.TypeMismatch, Conversion.implicit.needsGuard(src, dest, .payload_or_error)) else try testing.expect(!try Conversion.implicit.needsGuard(src, dest, .payload_or_error));
            if (i == 0 or j == 0) try testing.expectError(error.TypeMismatch, Conversion.explicit.needsGuard(src, dest, .bare)) else try testing.expectEqual(i > j, try Conversion.explicit.needsGuard(src, dest, .bare));
        }
    }
    try testing.expect(try Conversion.explicit.needsGuard(ab, .{ .members = &.{ "A", "C" } }, .bare));
    const c: Set = .{ .members = &.{"C"} };
    try testing.expectError(error.TypeMismatch, Conversion.explicit.needsGuard(ab, c, .bare));
    try testing.expect(try Conversion.explicit.needsGuard(ab, c, .payload_or_error));
}

/// A bare error or a field of anyerror has a singleton type. Delay
/// allocating that list until a type query actually needs it.
pub const Value = struct {
    name: []const u8,
    ty: ?Set = null,

    pub fn field(set: Set, name: []const u8) !Value {
        if (!set.contains(name)) return error.MissingMember;
        return .{ .name = name, .ty = if (set.members == null) null else set };
    }

    pub fn typeOf(v: Value, arena: Allocator) !Set {
        return v.ty orelse .{ .members = try arena.dupe([]const u8, &.{v.name}) };
    }

    pub fn fits(v: Value, dest: Set) bool {
        const src = v.ty orelse return dest.contains(v.name);
        return src.subsetOf(dest);
    }
};

/// Borrow decoded names in first occurrence order. Discard the
/// builder on overflow; a partial set must never reach a signature.
const Members = struct {
    names: [256][]const u8,
    len: usize,

    pub const empty: Members = .{ .names = undefined, .len = 0 };

    pub fn items(m: *const Members) []const []const u8 {
        return m.names[0..m.len];
    }

    pub fn add(m: *Members, name: []const u8) error{UnsupportedSignature}!void {
        for (m.items()) |other| if (std.mem.eql(u8, name, other)) return;
        if (m.len == m.names.len) return error.UnsupportedSignature;
        m.names[m.len] = name;
        m.len += 1;
    }
};

/// Borrow a single nonempty literal regardless of size. With multiple
/// literals the arena owns the combined slice, never the names themselves.
/// Discard the builder if add fails.
pub const Merge = struct {
    literal: ?[]const []const u8 = null,
    members: Members = .empty,

    pub fn add(b: *Merge, fields: []const []const u8) !void {
        if (fields.len == 0) return;
        if (b.literal) |first| {
            for (first) |name| try b.members.add(name);
            b.literal = null;
        } else if (b.members.len == 0) {
            b.literal = fields;
            return;
        }
        for (fields) |name| try b.members.add(name);
    }

    pub fn finish(b: *const Merge, arena: Allocator) ![]const []const u8 {
        return b.literal orelse try arena.dupe([]const u8, b.members.items());
    }
};

test "merging names agrees with bitwise union and never truncates" {
    var bytes: [256]u8 = undefined;
    for (&bytes, 0..) |*v, i| v.* = @intCast(i);
    for (0..16) |a| for (0..16) |b| {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        var lists: [2][4][]const u8 = undefined;
        var sets: [2]Set = undefined;
        for ([_]usize{ a, b }, &lists, &sets, 0..) |mask, *list, *set, side| {
            var len: usize = 0;
            for (0..4) |j| {
                const i = if (side == 0) j else 3 - j;
                if (mask & (@as(usize, 1) << @intCast(i)) == 0) continue;
                list[len] = bytes[i..][0..1];
                len += 1;
            }
            set.* = .{ .members = list[0..len] };
        }
        try testing.expectEqual(a == b, sets[0].eql(sets[1]));
        try testing.expect(!sets[0].eql(.all));
        try testing.expect((try sets[0].merge(.all, arena.allocator())).eql(.all));
        for (0..4) |i| {
            const name = bytes[i..][0..1];
            if (a & (@as(usize, 1) << @intCast(i)) == 0) {
                try testing.expectError(error.MissingMember, Value.field(sets[0], name));
            } else {
                const v = try Value.field(sets[0], name);
                try testing.expectEqual(a & ~b == 0, v.fits(sets[1]));
            }
        }
        const merged = try sets[0].merge(sets[1], arena.allocator());
        // Left in ascending order, then just the right-only bits descending.
        try testing.expectEqual(@popCount(a | b), merged.members.?.len);
        var index: usize = 0;
        for ([_]usize{ a, b & ~a }, 0..) |mask, side| {
            for (0..4) |j| {
                const i = if (side == 0) j else 3 - j;
                if (mask & (@as(usize, 1) << @intCast(i)) == 0) continue;
                try testing.expectEqual(i, merged.members.?[index][0]);
                index += 1;
            }
        }

        var codes: InternOrder = .empty;
        const order = [_]usize{ 2, 0, 3, 1 };
        for (order) |i| try codes.put(arena.allocator(), bytes[i..][0..1], {});
        const resolved = try Set.resolve(&sets, &codes, arena.allocator());
        const reversed = try Set.resolve(&.{ sets[1], sets[0] }, &codes, arena.allocator());
        try testing.expect(resolved.sameNames(reversed));
        try testing.expect((try Set.resolve(&.{ sets[0], .all, sets[1] }, &codes, arena.allocator())).members == null);
        try testing.expectEqual(@popCount(a | b), resolved.members.?.len);
        var pos: usize = 0;
        for (order) |i| {
            if ((a | b) & (@as(usize, 1) << @intCast(i)) == 0) continue;
            try testing.expectEqual(i, resolved.members.?[pos][0]);
            pos += 1;
        }
    };
}

// Private function pointers can cross files with different declaration
// orders. Rank by spelling, reserving zero for success and two for skip.
pub fn status(members: []const []const u8, name: []const u8) !u8 {
    if (std.mem.eql(u8, name, "SkipZigTest")) return 2;
    var rank: usize = 1;
    for (members) |other| {
        if (!std.mem.eql(u8, other, "SkipZigTest") and std.mem.lessThan(u8, other, name)) rank += 1;
    }
    return std.math.cast(u8, if (rank == 1) rank else rank + 1) orelse error.UnsupportedSignature;
}

test "literal borrowing, merge capacity and private status width are distinct" {
    var bytes: [256]u8 = undefined;
    var names: [257][]const u8 = undefined;
    for (&bytes, 0..) |*v, i| {
        v.* = @intCast(i);
        names[255 - i] = bytes[i..][0..1];
    }
    names[256] = "SkipZigTest";
    var merged: Merge = .{};
    try merged.add(&names);
    try merged.add(&.{});
    try testing.expect((try merged.finish(testing.failing_allocator)).ptr == names[0..].ptr);
    try testing.expectError(error.UnsupportedSignature, merged.add(names[0..1]));

    var full: Merge = .{};
    try full.add(names[0..256]);
    try full.add(&.{ &.{255}, &.{0} });
    try testing.expectError(error.UnsupportedSignature, full.add(names[256..]));

    // Assign slots in byte order, independent of the reversed declaration.
    try testing.expectEqual(2, try status(&names, "SkipZigTest"));
    var slot: usize = 1;
    for (0..256) |i| {
        if (slot == 2) slot += 1;
        const result = status(&names, bytes[i..][0..1]);
        if (slot > 255) try testing.expectError(error.UnsupportedSignature, result) else try testing.expectEqual(slot, try result);
        slot += 1;
    }
}
