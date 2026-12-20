//! One unit per analysis, including all iterations of an inline loop. The
//! session already schedules each distinct generic instantiation once.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Diagnostic = @import("diagnostic").Diagnostic;

pub const Unit = struct {
    first: ?Diagnostic = null,
    text: std.ArrayList(u8) = .empty,
    previous: ?*const Logs = null,
    calls: std.StringHashMapUnmanaged(void) = .empty,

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
        var keys = unit.calls.keyIterator();
        while (keys.next()) |key| try logs.calls.put(arena, try arena.dupe(u8, key.*), {});
        try logs.units.append(arena, .{ .first = unit.first, .text = .fromOwnedSlice(try arena.dupe(u8, unit.text.items)) });
    }

    pub fn finish(logs: Logs, arena: Allocator) !?Diagnostic {
        const units = logs.units.items;
        if (units.len == 0) return null;
        // Stable ties preserve analysis order for instances at one site.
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
