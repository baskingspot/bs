//! Relocate one local byte without changing its contents. For these programs
//! the frame is private exactly when the caller observes the same byte.

const std = @import("std");
const testing = std.testing;

const ir = @import("ir");

const Frame = @import("Frame.zig");

const Case = enum {
    sum,
    rhs,
    mask,
    read,
    private_sum,

    fn observed(case: Case, address: usize, index: usize) u8 {
        var byte: u8 = 31;
        var out: u8 = 0;
        switch (case) {
            .sum => out = @truncate(address + index),
            .rhs => out = @truncate(index -% address),
            .mask => out = @intCast(address & 255),
            .read => out = @truncate(byte + index),
            .private_sum => byte = @truncate(address + index),
        }
        return out;
    }
};

fn check(case: Case) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .qword, .kind = .{ .parameter = 1 } },
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 1, .alignment = 1 } } },
        .{ .width = .byte, .kind = .{ .constant = 31 } },
        .{ .width = .byte, .kind = .{ .store = .{ .ptr = 2, .offset = 0, .value = 3 } } },
        .{ .width = .byte, .kind = .{ .load = .{ .ptr = 2, .offset = 0 } } },
        .{ .width = .qword, .kind = .{ .widen = 5 } },
        .{ .width = .qword, .kind = .{ .constant = 255 } },
        .{ .width = .qword, .kind = .{ .binary = switch (case) {
            .sum, .private_sum => .{ .op = .add, .lhs = 2, .rhs = 1 },
            .rhs => .{ .op = .sub_wrap, .lhs = 1, .rhs = 2 },
            .mask => .{ .op = .bit_and, .lhs = 2, .rhs = 7 },
            .read => .{ .op = .add, .lhs = 6, .rhs = 1 },
        } } },
        .{ .width = .byte, .kind = .{ .narrow = .{ .operand = 8, .bits = 8, .checked = case == .mask } } },
        .{ .width = .byte, .kind = .{ .store = .{ .ptr = if (case == .private_sum) 2 else 0, .offset = 0, .value = 9 } } },
    };
    const f: ir.Function = .{
        .values = &values,
        .arguments = &.{},
        .blocks = &.{.{ .end = values.len, .exit = .{ .ret = 3 } }},
        .result = .byte,
    };
    try f.validate();
    const bindings: []const struct { call_ref: ?ir.Ref } = &.{};
    const body = try Frame.analyze(a, a, f, bindings, &.{}) orelse return error.MissingFrame;
    const actual = try Frame.solve(a, testing.allocator, &.{.init(body, &.{})});
    try testing.expectEqual(case.observed(0x1010, 7) == case.observed(0x1040, 7), actual[0].closed());
}

test "frame arithmetic: publish truncated address plus runtime index" {
    try check(.sum);
}

test "frame arithmetic: subtract address on the rhs" {
    try check(.rhs);
}

test "frame arithmetic: publish masked address" {
    try check(.mask);
}

test "frame arithmetic: publish indexed number from a byte read" {
    try check(.read);
}

test "frame arithmetic: keep the truncated sum local" {
    try check(.private_sum);
}

// The last decimal digit in Writer.printIntAny, on the a < 10 path.
const digit: ir.Function = .{
    .values = &.{
        .{ .width = .qword, .kind = .{ .parameter = 0 } },
        .{ .width = .byte, .kind = .{ .narrow = .{ .operand = 0, .bits = 8, .checked = true } } },
        .{ .width = .byte, .kind = .{ .constant = '0' } },
        .{ .width = .byte, .kind = .{ .binary = .{ .op = .add, .lhs = 2, .rhs = 1 } } },
    },
    .arguments = &.{},
    .blocks = &.{.{ .end = 4, .exit = .{ .ret = 3 } }},
    .result = .byte,
};

const Input = enum { whole, indexed, masked, truncated };

fn checkDigit(input: Input) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const writer: ir.Function = .{
        .values = &.{
            .{ .width = .byte, .kind = .{ .parameter = 0 } },
            .{ .width = .qword, .kind = .{ .data = 0 } },
            .{ .width = .byte, .kind = .{ .store = .{ .ptr = 1, .offset = 0, .value = 0 } } },
        },
        .arguments = &.{},
        .blocks = &.{.{ .end = 3, .exit = .{ .ret = 0 } }},
        .result = .byte,
    };
    try writer.validate();
    var values = [_]ir.Value{
        .{ .width = .qword, .kind = .{ .alloc = .{ .size = 1, .alignment = 1 } } },
        .{ .width = .qword, .kind = .{ .constant = 7 } },
        .{ .width = .qword, .kind = .{ .binary = .{ .op = .bit_and, .lhs = 0, .rhs = 1 } } },
        .{ .width = .byte, .kind = .{ .narrow = .{ .operand = 0, .bits = 3, .checked = false } } },
        .{ .width = .qword, .kind = .{ .widen = 3 } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 0, .len = 1 } } },
        .{ .width = .byte, .kind = .{ .call = .{ .start = 1, .len = 1 } } },
    };
    if (input == .indexed) {
        values[0].kind.alloc.size = 8;
        values[3] = .{ .width = .qword, .kind = .{ .copy = 1 } };
        values[4].kind = .{ .binary = .{ .op = .add, .lhs = 0, .rhs = 3, .pointer_check = .offset } };
    }
    const caller: ir.Function = .{
        .values = &values,
        .arguments = &.{ switch (input) {
            .whole => 0,
            .masked => 2,
            .truncated, .indexed => 4,
        }, 5 },
        .blocks = &.{.{ .end = 7, .exit = .{ .ret = 1 } }},
        .result = .qword,
    };
    try caller.validate();
    const Binding = struct { call_ref: ?ir.Ref };
    const none: []const Binding = &.{};
    const bindings: []const Binding = &.{ .{ .call_ref = 5 }, .{ .call_ref = 6 } };
    const local = try Frame.analyze(a, a, caller, bindings, &.{});
    values[0].kind = .{ .parameter = 0 };
    try caller.validate();
    const targets: []const []const usize = &.{ &.{0}, &.{1} };
    const summaries = try Frame.solve(a, testing.allocator, &.{
        .init(try Frame.analyze(a, a, digit, none, &.{}), &.{}),
        .init(try Frame.analyze(a, a, writer, none, &.{}), &.{}),
        .init(local, targets),
        .init(try Frame.analyze(a, a, caller, bindings, &.{}), targets),
    });
    for (summaries) |summary| try testing.expect(!summary.unknown);
    const whole = input == .whole or input == .indexed;
    try testing.expectEqual(whole, summaries[2].closed());
    try testing.expectEqual(whole, summaries[2].consumes(false));
    try testing.expectEqual(!whole, summaries[3].published(null).isSet(0));
}

test "frame arithmetic: checked digit cannot return a whole address" {
    var scratch: [4]u64 = undefined;
    try testing.expectError(error.OutOfRange, digit.execute(&.{0x100}, &.{}, &scratch, 1));
    try checkDigit(.whole);
    try checkDigit(.indexed);
}

test "frame arithmetic: checked digit returns bits extracted by its caller" {
    var scratch: [4]u64 = undefined;
    for ([_]usize{ 0x1001, 0x1007 }) |address| {
        try testing.expectEqual('0' + (address & 7), try digit.execute(&.{@as(u3, @truncate(address))}, &.{}, &scratch, 1));
    }
    try checkDigit(.masked);
    try checkDigit(.truncated);
}
