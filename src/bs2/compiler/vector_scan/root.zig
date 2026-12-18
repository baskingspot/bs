//! When can a mask operation replace a reduction of selected lanes?

const std = @import("std");
const testing = std.testing;

const Int = @import("types").Int;

fn lastIndex(len: usize) !u8 {
    if (len != 8 and len != 16) return error.UnsupportedVectorValue;
    return @intCast(len - 1);
}

pub fn indexLane(len: u8, ty: Int) !Int {
    if (ty.signedness() != .unsigned or ty.bits() > 8 or !ty.fits(try lastIndex(len))) return error.UnsupportedVectorValue;
    return ty;
}

pub const Reduce = enum { Min, Max, Add };
pub const Operation = enum { first, last, count };

pub const Selection = struct {
    last: u8,
    empty: u8,
    indicators: bool,

    pub fn splats(len: u8, ty: Int, yes: u8, no: u8) !Selection {
        // The sum must fit even when every lane is set.
        if (yes != 1 or no != 0 or !ty.fits(len)) return error.UnsupportedVectorValue;
        return .{ .last = try lastIndex(len), .empty = no, .indicators = true };
    }

    pub fn init(indices: []const u8, empty: u8) !Selection {
        const last = try lastIndex(indices.len);
        // With just bit i set the scan returns i, regardless of the other lanes.
        for (indices, 0..) |v, i| if (v != i) return error.UnsupportedVectorValue;
        return .{ .last = last, .empty = empty, .indicators = false };
    }

    pub fn operation(s: Selection, op: Reduce) !Operation {
        if (s.indicators) return if (op == .Add) .count else error.UnsupportedVectorValue;
        // A false lane may tie an endpoint but must never beat a true lane.
        return switch (op) {
            .Min => if (s.empty >= s.last) .first else error.UnsupportedVectorValue,
            .Max => if (s.empty == 0) .last else error.UnsupportedVectorValue,
            .Add => error.UnsupportedVectorValue,
        };
    }
};

test "only additive indicators with room for the full count can use popcount" {
    for ([_]u8{ 8, 16 }, [_]u8{ 4, 5 }) |len, bits| {
        const ty = try Int.init(.unsigned, bits);
        try testing.expectError(error.UnsupportedVectorValue, Selection.splats(len, try Int.init(.unsigned, bits - 1), 1, 0));
        try testing.expectError(error.UnsupportedVectorValue, Selection.splats(len, ty, 2, 0));
        try testing.expectError(error.UnsupportedVectorValue, Selection.splats(len, ty, 1, 1));
        const indicators = try Selection.splats(len, ty, 1, 0);
        try testing.expectEqual(Operation.count, try indicators.operation(.Add));
        try testing.expectError(error.UnsupportedVectorValue, indicators.operation(.Max));
        try testing.expectError(error.UnsupportedVectorValue, indicators.operation(.Min));
        const indices = try Selection.init(identity[0..len], 0);
        try testing.expectError(error.UnsupportedVectorValue, indices.operation(.Add));
    }
}

test "a lane must hold every index in one unsigned byte" {
    for ([_]u8{ 0, 4, 7, 9, 15 }) |len| {
        try testing.expectError(error.UnsupportedVectorValue, indexLane(len, try Int.init(.unsigned, 8)));
        try testing.expectError(error.UnsupportedVectorValue, Selection.init(identity[0..len], 0));
    }
    for ([_]u8{ 8, 16 }, [_]u8{ 3, 4 }) |len, min_bits| for (0..10) |bits| {
        const ty = try Int.init(.unsigned, @intCast(bits));
        if (bits >= min_bits and bits <= 8) {
            try testing.expectEqual(ty, try indexLane(len, ty));
        } else try testing.expectError(error.UnsupportedVectorValue, indexLane(len, ty));
        if (bits != 0) try testing.expectError(error.UnsupportedVectorValue, indexLane(len, try Int.init(.signed, @intCast(bits))));
    };
}

const identity = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };

fn model(indices: []const u8, empty: u8, mask: u16, op: Reduce) u8 {
    var result: u8 = if (op == .Min) 255 else 0;
    for (indices, 0..) |index, i| {
        const value = if (mask & (@as(u16, 1) << @intCast(i)) != 0) index else empty;
        result = if (op == .Min) @min(result, value) else @max(result, value);
    }
    return result;
}

test "singleton masks expose swapped, repeated and out-of-range indices" {
    for ([_]usize{ 8, 16 }) |len| for (0..len) |i| {
        var indices = identity;
        const mask = @as(u16, 1) << @intCast(i);
        const j = (i + 1) % len;
        std.mem.swap(u8, &indices[i], &indices[j]);
        try testing.expect(model(indices[0..len], 255, mask, .Min) != i);
        try testing.expectError(error.UnsupportedVectorValue, Selection.init(indices[0..len], 255));
        indices[j] = identity[j];
        for ([_]u8{ identity[j], 255 }) |bad| {
            indices[i] = bad;
            try testing.expect(model(indices[0..len], 0, mask, .Max) != i);
            try testing.expectError(error.UnsupportedVectorValue, Selection.init(indices[0..len], 0));
        }
    };
}

test "a single true lane witnesses every unsafe false-lane byte" {
    for ([_]usize{ 8, 16 }) |len| {
        const indices = identity[0..len];
        for ([_]Reduce{ .Min, .Max }) |op| for (0..256) |n| {
            const empty: u8 = @intCast(n);
            const selection = try Selection.init(indices, empty);
            const safe = for (0..len) |i| {
                if (model(indices, empty, @as(u16, 1) << @intCast(i), op) != i) break false;
            } else true;
            if (safe) {
                try testing.expectEqual(if (op == .Max) Operation.last else Operation.first, try selection.operation(op));
            } else {
                try testing.expectError(error.UnsupportedVectorValue, selection.operation(op));
            }
        };
    }
}

test "scans agree with lane reductions for every mask including ties and no matches" {
    for ([_]usize{ 8, 16 }) |len| {
        const indices = identity[0..len];
        for ([_]Reduce{ .Max, .Min, .Min }, [_]u8{ 0, @intCast(len - 1), 255 }) |op, empty| {
            const selection = try Selection.init(indices, empty);
            const reverse = try selection.operation(op) == .last;
            for (0..@as(usize, 1) << @intCast(len)) |bits| {
                const mask: u16 = @intCast(bits);
                const scanned = if (mask == 0) selection.empty else if (reverse) 15 - @clz(mask) else @ctz(mask);
                try testing.expectEqual(model(indices, empty, mask, op), scanned);
            }
        }
    }
}
