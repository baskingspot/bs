//! One unit per analysis, including all iterations of an inline loop. The
//! session already schedules each distinct generic instantiation once.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Diagnostic = @import("diagnostic").Diagnostic;

// Borrowed for one log statement. Only the outer value gets a type wrapper.
pub const Value = struct {
    ty: []const u8,
    payload: Payload,

    pub const Payload = union(enum) {
        runtime,
        undef,
        integer: i130,
        number_text: []const u8,
        boolean: bool,
        type_name: []const u8,
        string: []const u8,
        slice: struct { base: []const u8, len: usize },
        tag: []const u8,
        unnamed_tag: i130,
        variant: struct { name: []const u8, value: *const Payload },
        elements: []const Payload,
        erased_function: struct { owner: []const u8, name: []const u8 },

        /// A runtime lane makes the entire value runtime. Mixed known and
        /// undefined lanes still have individually printable values.
        pub fn aggregate(items: []const Payload) Payload {
            var all_undefined = items.len != 0;
            for (items) |item| switch (item) {
                .runtime => return .runtime,
                .undef => {},
                else => all_undefined = false,
            };
            return if (all_undefined) .undef else .{ .elements = items };
        }

        pub fn format(value: Payload, w: *std.Io.Writer) std.Io.Writer.Error!void {
            switch (value) {
                .runtime => try w.writeAll("[runtime value]"),
                .undef => try w.writeAll("undefined"),
                .integer => |n| try w.print("{d}", .{n}),
                .boolean => |b| try w.print("{}", .{b}),
                .type_name, .number_text => |text| try w.writeAll(text),
                .string => |bytes| try w.print("\"{f}\"", .{std.zig.fmtString(bytes)}),
                .slice => |v| try w.print("\"{f}\"[0..{d}]", .{ std.zig.fmtString(v.base), v.len }),
                .tag => |name| try w.print(".{s}", .{name}),
                .unnamed_tag => |n| try w.print("@fromBackingInt({d})", .{n}),
                .variant => |v| try w.print(".{{ .{s} = {f} }}", .{ v.name, v.value.* }),
                .elements => |items| {
                    if (items.len == 0) return w.writeAll(".{}");
                    try w.writeAll(".{ ");
                    for (items, 0..) |item, i| {
                        if (i != 0) try w.writeAll(", ");
                        try item.format(w);
                    }
                    try w.writeAll(" }");
                },
                .erased_function => |f| try w.print("@as(*const anyopaque, @ptrCast(&{s}.{s}))", .{ f.owner, f.name }),
            }
        }
    };

    pub fn format(value: Value, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("@as({s}, {f})", .{ value.ty, value.payload });
    }
};

test "a variant uses the bare payload and a slice keeps its backing bytes" {
    const tag: Value.Payload = .{ .tag = "green" };
    const variant: Value = .{ .ty = "pkg.Item", .payload = .{ .variant = .{ .name = "color", .value = &tag } } };
    const slice: Value = .{ .ty = "[]const u8", .payload = .{ .slice = .{ .base = "a\nb", .len = 2 } } };
    try std.testing.expectFmt("@as(pkg.Item, .{ .color = .green }), @as([]const u8, \"a\\nb\"[0..2])", "{f}, {f}", .{ variant, slice });
}

pub const Unit = struct {
    first: ?Diagnostic = null,
    text: std.ArrayList(u8) = .empty,
    previous: ?*const Logs = null,
    calls: std.array_hash_map.String(void) = .empty,

    // Re-evaluating a memoizable call must still resolve its result, but
    // only its first invocation contributes output. Keep the entire run,
    // even when the same instruction emitted identical lines repeatedly.
    pub fn folded(unit: *Unit, arena: Allocator, key: []const u8, start: usize) !void {
        if (unit.previous == null or !unit.previous.?.calls.contains(key)) {
            if (!(try unit.calls.getOrPut(arena, key)).found_existing) return;
        }
        unit.text.shrinkRetainingCapacity(start);
        if (start == 0) unit.first = null;
    }

    pub const Mark = struct { first: ?Diagnostic, text: usize, calls: usize };

    pub fn mark(unit: *const Unit) Mark {
        return .{ .first = unit.first, .text = unit.text.items.len, .calls = unit.calls.count() };
    }

    /// Forget what a run logged before evaluating the same expression again.
    pub fn rewind(unit: *Unit, to: Mark) void {
        unit.first = to.first;
        unit.text.shrinkRetainingCapacity(to.text);
        unit.calls.shrinkRetainingCapacity(to.calls);
    }

    pub fn record(unit: *Unit, arena: Allocator, site: Diagnostic, line: []const u8) !void {
        if (unit.first == null) unit.first = site;
        try unit.text.appendSlice(arena, line);
        try unit.text.append(arena, '\n');
    }

    fn before(_: void, a: Unit, b: Unit) bool {
        const x = a.first.?;
        const y = b.first.?;
        return switch (std.mem.order(u8, x.file, y.file)) {
            .lt => true,
            .eq => x.span.start < y.span.start,
            .gt => false,
        };
    }
};

pub const Logs = struct {
    units: std.ArrayList(Unit) = .empty,
    calls: std.StringHashMapUnmanaged(void) = .empty,

    pub fn collect(logs: *Logs, arena: Allocator, unit: Unit) !void {
        if (unit.first == null) return;
        for (unit.calls.keys()) |key| try logs.calls.put(arena, try arena.dupe(u8, key), {});
        try logs.units.append(arena, .{ .first = unit.first, .text = .fromOwnedSlice(try arena.dupe(u8, unit.text.items)) });
    }

    pub fn finish(logs: Logs, arena: Allocator) !?Diagnostic {
        const units = logs.units.items;
        if (units.len == 0) return null;
        // Zig processes the first queued unit, then pops pending work
        // from the back. A stable source sort exposes this only at ties.
        std.mem.reverse(Unit, units[1..]);
        std.mem.sort(Unit, units, {}, Unit.before);
        var d = units[0].first.?;
        var text: std.ArrayList(u8) = .empty;
        for (units) |unit| try text.appendSlice(arena, unit.text.items);
        const notes = try arena.alloc(Diagnostic.Note, units.len - 1);
        var count: usize = 0;
        var i: usize = 1;
        while (i < units.len) {
            const site = units[i].first.?;
            const start = i;
            i += 1;
            while (i < units.len and !Unit.before({}, units[start], units[i])) i += 1;
            notes[count] = .{
                .file = site.file,
                .location = site.location,
                .span = site.span,
                .message = if (i == start + 1) "also here" else try arena.print("also here ({d} times)", .{i - start}),
            };
            count += 1;
        }
        d.notes = notes[0..count];
        d.compile_log = text.items;
        return d;
    }
};

test "source order between units, execution order within each unit" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var logs: Logs = .{};
    const x = Diagnostic.at("x", .{ .line = 2, .column = 1 }, .comptime_error);
    const y = Diagnostic.at("y", .{ .line = 1, .column = 1 }, .comptime_error);
    var unit: Unit = .{};
    try unit.record(a, y, "a");
    try unit.record(a, x, "b");
    try logs.collect(a, unit);
    try logs.collect(a, unit);
    unit = .{};
    try unit.record(a, x, "c");
    try logs.collect(a, unit);
    const d = (try logs.finish(a)).?;
    try std.testing.expectEqualStrings("c\na\nb\na\nb\n", d.compile_log);
    try std.testing.expectEqual(1, d.notes.len);
    try std.testing.expectEqualStrings("also here (2 times)", d.notes[0].message);
    try std.testing.expectEqualStrings("y", d.notes[0].file.?);
}

test "instances sharing a log site follow Zig's work queue" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var logs: Logs = .{};
    const x = Diagnostic.at("x", .{ .line = 2, .column = 1 }, .comptime_error);
    const y = Diagnostic.at("a", .{ .line = 1, .column = 1 }, .comptime_error);
    for ([_]Diagnostic{ x, y, x, y, x }, [_][]const u8{ "a", "b", "c", "d", "e" }) |site, line| {
        var unit: Unit = .{};
        try unit.record(a, site, line);
        try logs.collect(a, unit);
    }
    const d = (try logs.finish(a)).?;
    try std.testing.expectEqualStrings("d\nb\na\ne\nc\n", d.compile_log);
}
