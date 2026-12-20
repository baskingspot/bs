const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const Location = @import("source").Location;

pub const ArgumentCount = @import("ArgumentCount.zig");

pub const LookupError = error{ PrivateFunction, UnknownFunction, UnknownNamespace, ExpectedNamespace, ExpectedFunction, MissingMember, NameTooDeep };

/// A namespace block is one declaration per specialization. Reaching it
/// twice reports one failure, even if two other blocks print the same text.
/// The pending revision owns the keys and diagnostics until publication.
pub const NamespaceErrors = struct {
    arena: Allocator,
    entries: std.array_hash_map.String(Entry) = .empty,

    const Entry = struct { err: anyerror, diagnostic: Diagnostic };
    pub const limit = 8192;

    pub fn first(batch: *const NamespaceErrors) ?anyerror {
        return if (batch.entries.count() == 0) null else batch.entries.values()[0].err;
    }

    pub fn decide(batch: *const NamespaceErrors, symbol: []const u8) enum { evaluate, reported, full } {
        if (batch.entries.count() == limit) return .full;
        return if (batch.entries.contains(symbol)) .reported else .evaluate;
    }

    pub fn record(batch: *NamespaceErrors, symbol: []const u8, err: anyerror, d: Diagnostic) !void {
        // A nested check may have filled the batch during evaluation.
        if (batch.decide(symbol) != .evaluate) return;
        try batch.entries.putNoClobber(batch.arena, try batch.arena.dupe(u8, symbol), .{
            .err = err,
            .diagnostic = try d.clone(batch.arena),
        });
    }
};

pub const Reason = union(enum) {
    runtime_alignment,
    non_power_alignment: u29,
    // Numeric names are static primitive names. Unnamed integers use bits and signedness.
    out_of_range: struct { value: i130, bits: u16, signed: bool = false, name: ?[]const u8 = null },
    wide_out_of_range: struct { bits: u16, signed: bool },
    overflow: struct { bits: u16, signed: bool, value: ?i130 = null, name: ?[]const u8 = null },
    untyped_bit_not,
    expected_fixed_integer,
    division_by_zero,
    ambiguous_division: struct { float_first: bool, remainder: f128 },
    unexpected_remainder,
    inexact_shift,
    negative_shift: []const u8,
    unsupported_shift,
    excessive_shift: struct { amount: u16, ty: Integer },
    signed_shift: struct { ty: Integer, len: ?usize = null },
    empty_index,
    pointer_underflow,
    bounds: struct { left: u64, right: u64, strict: bool },
    loop_limit: u8,
    narrowing: Narrowing,
    float_narrowing: struct { from: u16, to: u16 },
    integer_to_float: struct { from: Integer, to: u16 },
    inexact_float: struct { value: f64, to: u16 },
    float_to_integer: struct { value: f64, to: Integer, fractional: bool },
    expected_bool: ?Integer,
    found_bool: Integer,
    found_type: Integer,
    found_string: struct { expected: Integer, len: usize },
    argument_count: ArgumentCount,
    lookup: struct { err: LookupError, name: []const u8 },
    syntax: []const u8,
    lowering: []const u8,
    unsupported_constant,
    constant_type_mismatch,
    constant_depth,
    declaration_failure: anyerror,
    expression_failure: anyerror,
    statement_failure: anyerror,
    comptime_failure: anyerror,
    comptime_error,
    branch_quota: u32,
    unsupported_test,

    pub const Integer = struct {
        bits: u16,
        signed: bool = false,
        name: ?[]const u8 = null,

        pub fn format(t: Integer, w: *Io.Writer) Io.Writer.Error!void {
            if (t.name) |name| return w.writeAll(name);
            try w.print("{s}{d}", .{ if (t.signed) "i" else "u", t.bits });
        }
    };

    pub const Narrowing = struct {
        from: Integer,
        to: Integer,

        pub fn note(r: Narrowing, arena: Allocator) ![]const u8 {
            return arena.print("{s} {d}-bit int cannot represent all possible {s} {d}-bit values", .{
                if (r.to.signed) "signed" else "unsigned", r.to.bits, if (r.from.signed) "signed" else "unsigned", r.from.bits,
            });
        }
    };

    pub fn isTypeMismatch(reason: Reason) bool {
        return switch (reason) {
            .narrowing, .float_narrowing, .integer_to_float, .expected_bool, .found_bool, .found_string, .found_type => true,
            else => false,
        };
    }

    /// Only these reasons belong to the operand being converted.
    pub fn isConversion(reason: Reason) bool {
        return switch (reason) {
            .out_of_range, .wide_out_of_range, .inexact_float, .float_to_integer => true,
            else => reason.isTypeMismatch(),
        };
    }
};

/// Borrows all strings and notes through write. A clone owns them until deinit.
pub const Diagnostic = struct {
    file: []const u8,
    location: Location,
    reason: Reason,
    span: Span,
    notes: []const Note,
    compile_log: []const u8 = "",
    /// File-level errors use 1:1 for display only. A real position can lack a byte span.
    file_only: bool,

    const Span = struct { start: u32, main: u32, end: u32 };
    pub const Note = struct {
        /// Null for notes in the primary error's file.
        file: ?[]const u8,
        location: Location,
        span: Span,
        message: []const u8,

        fn deinit(note: Note, gpa: Allocator) void {
            if (note.file) |file| gpa.free(file);
            gpa.free(note.message);
        }
    };

    pub fn clone(d: Diagnostic, gpa: Allocator) !Diagnostic {
        var owned = d;
        owned.file = try gpa.dupe(u8, d.file);
        errdefer gpa.free(owned.file);
        owned.compile_log = try gpa.dupe(u8, d.compile_log);
        errdefer gpa.free(owned.compile_log);
        const notes = try gpa.alloc(Note, d.notes.len);
        var copied: usize = 0;
        errdefer {
            for (notes[0..copied]) |note| note.deinit(gpa);
            gpa.free(notes);
        }
        for (notes, d.notes) |*dest, note| {
            dest.* = note;
            dest.message = try gpa.dupe(u8, note.message);
            errdefer gpa.free(dest.message);
            if (note.file) |file| dest.file = try gpa.dupe(u8, file);
            copied += 1;
        }
        owned.notes = notes;
        switch (d.reason) {
            .lookup => |r| owned.reason.lookup.name = try gpa.dupe(u8, r.name),
            .syntax => |msg| owned.reason.syntax = try gpa.dupe(u8, msg),
            .lowering => |msg| owned.reason.lowering = try gpa.dupe(u8, msg),
            .negative_shift => |msg| owned.reason.negative_shift = try gpa.dupe(u8, msg),
            else => {},
        }
        return owned;
    }

    pub fn deinit(d: Diagnostic, gpa: Allocator) void {
        gpa.free(d.file);
        gpa.free(d.compile_log);
        for (d.notes) |note| note.deinit(gpa);
        gpa.free(d.notes);
        switch (d.reason) {
            .lookup => |r| gpa.free(r.name),
            .syntax, .lowering, .negative_shift => |message| gpa.free(message),
            else => {},
        }
    }

    pub fn at(file: []const u8, location: Location, reason: Reason) Diagnostic {
        return .{ .file = file, .location = location, .reason = reason, .span = .{ .start = 0, .main = 0, .end = 0 }, .file_only = false, .notes = &.{} };
    }

    pub fn forFile(file: []const u8, reason: Reason) Diagnostic {
        var d = at(file, .{ .line = 1, .column = 1 }, reason);
        d.file_only = true;
        return d;
    }

    fn siteOrder(a_file: []const u8, a: Location, b_file: []const u8, b: Location) std.math.Order {
        return std.mem.order(u8, a_file, b_file).differ() orelse
            std.math.order(a.line, b.line).differ() orelse std.math.order(a.column, b.column);
    }

    /// Specializations can fail at one site with different messages or notes.
    /// The compilation's log is independent of the error that carries it.
    pub fn order(a: Diagnostic, b: Diagnostic, scratch: Allocator) !std.math.Order {
        if (siteOrder(a.file, a.location, b.file, b.location).differ()) |o| return o;
        var text: Io.Writer.Allocating = .init(scratch);
        defer text.deinit();
        const left = try Key.render(a, &text);
        const right = try Key.render(b, &text);
        return left.compare(right, text.written());
    }

    // Offsets survive growth of the shared message buffer.
    const Key = struct {
        diag: Diagnostic,
        start: usize,
        end: usize,

        fn render(d: Diagnostic, text: *Io.Writer.Allocating) !Key {
            const start = text.written().len;
            d.writeMessage(&text.writer) catch return error.OutOfMemory;
            // Exclude only the newline added by writeMessage.
            return .{ .diag = d, .start = start, .end = text.written().len - 1 };
        }

        fn before(bytes: []const u8, a: Key, b: Key) bool {
            return a.compare(b, bytes) == .lt;
        }

        fn compare(left: Key, right: Key, bytes: []const u8) std.math.Order {
            if (std.mem.order(u8, bytes[left.start..left.end], bytes[right.start..right.end]).differ()) |o| return o;
            const a = left.diag;
            const b = right.diag;
            if (std.math.order(a.notes.len, b.notes.len).differ()) |o| return o;
            for (a.notes, b.notes) |x, y| {
                if (siteOrder(x.file orelse a.file, x.location, y.file orelse b.file, y.location).differ()) |o| return o;
                if (std.mem.order(u8, x.message, y.message).differ()) |o| return o;
            }
            return .eq;
        }
    };

    fn earlier(_: void, a: Diagnostic, b: Diagnostic) bool {
        return siteOrder(a.file, a.location, b.file, b.location) == .lt;
    }

    /// Stable by order, keeping the compilation log on the last diagnostic.
    /// Only tied sites need scratch space. On OOM the batch can be partially sorted.
    pub fn sort(items: []Diagnostic, scratch: Allocator) !void {
        if (items.len < 2) return;
        const last = &items[items.len - 1];
        const log = last.compile_log;
        last.compile_log = "";
        defer last.compile_log = log;

        std.mem.sort(Diagnostic, items, {}, earlier);
        var keys: std.ArrayList(Key) = .empty;
        defer keys.deinit(scratch);
        var text: Io.Writer.Allocating = .init(scratch);
        defer text.deinit();
        var start: usize = 0;
        while (start < items.len) {
            var end = start + 1;
            while (end < items.len and !earlier({}, items[start], items[end])) end += 1;
            const group = items[start..end];
            start = end;
            if (group.len == 1) continue;
            keys.clearRetainingCapacity();
            text.clearRetainingCapacity();
            try keys.ensureTotalCapacity(scratch, group.len);
            for (group) |d| keys.appendAssumeCapacity(try Key.render(d, &text));
            std.mem.sort(Key, keys.items, text.written(), Key.before);
            for (group, keys.items) |*d, key| d.* = key.diag;
        }
    }

    pub fn write(d: Diagnostic, w: *Io.Writer) !void {
        try writePrefix(w, d.file, d.location);
        try d.writeMessage(w);
        var notes = d.notes;
        while (notes.len != 0) {
            const note = notes[0];
            var count: usize = 1;
            for (notes[1..]) |next| {
                if (siteOrder(note.file orelse d.file, note.location, next.file orelse d.file, next.location) != .eq or
                    !std.mem.eql(u8, note.message, next.message)) break;
                count += 1;
            }
            try writeLocation(w, note.file orelse d.file, note.location);
            try w.print("note: {s}", .{note.message});
            if (count > 1) try w.print(" ({d} times)", .{count});
            try w.writeByte('\n');
            notes = notes[count..];
        }
        if (d.compile_log.len != 0) try w.print("\nCompile Log Output:\n{s}", .{d.compile_log});
    }

    /// Use Zig string escapes, also escaping the field separator. A failed
    /// write may leave a prefix in the caller's writer. No allocation or flush.
    pub fn writePrefix(w: *Io.Writer, file: []const u8, location: Location) !void {
        try writeLocation(w, file, location);
        try w.writeAll("error: ");
    }

    fn writeLocation(w: *Io.Writer, file: []const u8, location: Location) !void {
        var parts = std.mem.splitScalar(u8, file, ':');
        try std.zig.stringEscape(parts.first(), w);
        while (parts.next()) |part| {
            try w.writeAll("\\x3a");
            try std.zig.stringEscape(part, w);
        }
        try w.print(":{d}:{d}: ", .{ location.line, location.column });
    }

    pub fn writeMessage(d: Diagnostic, w: *Io.Writer) !void {
        switch (d.reason) {
            .runtime_alignment => try w.writeAll("unable to resolve comptime value\n"),
            .non_power_alignment => |n| try w.print("alignment value '{d}' is not a power of two\n", .{n}),
            inline .out_of_range, .overflow => |r, tag| {
                try w.writeAll(if (tag == .overflow) "overflow of integer type '" else "type '");
                if (r.name) |name| try w.writeAll(name) else try w.print("{s}{d}", .{ if (r.signed) "i" else "u", r.bits });
                try w.writeByte('\'');
                if (tag == .out_of_range) {
                    try w.print(" cannot represent integer value '{d}'", .{r.value});
                } else if (r.value) |value| try w.print(" with value '{d}'", .{value});
                try w.writeByte('\n');
            },
            .wide_out_of_range => |r| try w.print("type '{s}{d}' cannot represent this integer value\n", .{ if (r.signed) "i" else "u", r.bits }),
            .untyped_bit_not => try w.writeAll("bitwise not operation on type 'comptime_int'\n"),
            .expected_fixed_integer => try w.writeAll("expected integer or vector, found 'comptime_int'\n"),
            .division_by_zero => try w.writeAll("division by zero here causes illegal behavior\n"),
            .ambiguous_division => |r| try w.print("ambiguous coercion of division operands '{s}' and '{s}'; non-zero remainder '{d}'\n", .{
                if (r.float_first) "comptime_float" else "comptime_int",
                if (r.float_first) "comptime_int" else "comptime_float",
                r.remainder,
            }),
            .unexpected_remainder => try w.writeAll("exact division produced remainder\n"),
            .inexact_shift => try w.writeAll("exact shift shifted out 1 bits\n"),
            .negative_shift => |n| try w.print("shift by negative amount '{s}'\n", .{n}),
            .unsupported_shift => try w.writeAll("this implementation only supports comptime shift amounts of up to 2^64 - 1 bits\n"),
            .excessive_shift => |r| try w.print("shift amount '{d}' is too large for operand type '{f}'\n", .{ r.amount, r.ty }),
            .signed_shift => |r| if (r.len) |len|
                try w.print("shift by signed type '@Vector({d}, {f})'\n", .{ len, r.ty })
            else
                try w.print("shift by signed type '{f}'\n", .{r.ty}),
            .empty_index => try w.writeAll("cannot index into empty array\n"),
            .pointer_underflow => try w.writeAll("pointer computation here causes illegal behavior\n"),
            .bounds => |r| try w.print("{s} {d} {s} {d}\n", .{ if (r.strict) "index" else "slice bound", r.left, if (r.strict) "outside array of length" else "exceeds limit", r.right }),
            .loop_limit => |limit| try w.print("bs2 supports updating at most {d} distinct variables per loop\n", .{limit}),
            .narrowing => |r| try w.print("expected type '{f}', found '{f}'\n", .{ r.to, r.from }),
            .float_narrowing => |r| try w.print("expected type 'f{d}', found 'f{d}'\n", .{ r.to, r.from }),
            .integer_to_float => |r| try w.print("expected type 'f{d}', found '{f}'\n", .{ r.to, r.from }),
            .inexact_float => |r| try w.print("type 'f{d}' cannot represent float value '{d}'\n", .{ r.to, r.value }),
            .float_to_integer => |r| if (r.fractional)
                try w.print("fractional component prevents float value '{d}' from coercion to type '{f}'\n", .{ r.value, r.to })
            else
                try w.print("float value '{d}' cannot be stored in integer type '{f}'\n", .{ r.value, r.to }),
            .expected_bool => |ty| if (ty) |t|
                try w.print("expected type 'bool', found '{f}'\n", .{t})
            else
                try w.writeAll("expected type 'bool', found 'comptime_int'\n"),
            .found_bool => |t| try w.print("expected type '{f}', found 'bool'\n", .{t}),
            .found_type => |t| try w.print("expected type '{f}', found 'type'\n", .{t}),
            .found_string => |v| try w.print("expected type '{f}', found '*const [{d}:0]u8'\n", .{ v.expected, v.len }),
            .argument_count => |n| try w.print("{s}expected {s}{d} argument(s), found {d}\n", .{ if (n.member) "member function " else "", if (n.variadic) "at least " else "", n.expected, n.found }),
            .lookup => |r| switch (r.err) {
                error.PrivateFunction => try w.print("'{s}' is not marked 'pub'\n", .{r.name}),
                error.UnknownFunction => try w.print("unknown function '{s}'\n", .{r.name}),
                error.UnknownNamespace => try w.print("unknown namespace '{s}'\n", .{r.name}),
                error.ExpectedNamespace => try w.print("expected namespace, found '{s}'\n", .{r.name}),
                error.ExpectedFunction => try w.print("expected function, found '{s}'\n", .{r.name}),
                error.MissingMember => try w.print("no member named '{s}'\n", .{r.name}),
                error.NameTooDeep => try w.print("name resolution too deep at '{s}'\n", .{r.name}),
            },
            .syntax, .lowering => |message| try w.print("{s}\n", .{message}),
            .unsupported_constant => try w.writeAll("unsupported root constant expression\n"),
            .constant_type_mismatch => try w.writeAll("cannot convert a root constant between boolean and integer types\n"),
            .constant_depth => try w.writeAll("root constant expression exceeds evaluation limits or contains a cycle\n"),
            .declaration_failure => |err| try w.print("{t} while analyzing declaration\n", .{err}),
            .expression_failure => |err| try w.print("{t} while analyzing expression\n", .{err}),
            .statement_failure => |err| try w.print("{t} while analyzing statement\n", .{err}),
            .comptime_failure => |err| try w.print("unable to evaluate comptime expression: {s}\n", .{@errorName(err)}),
            .comptime_error => try w.writeAll("function called at runtime cannot return value at comptime\n"),
            .branch_quota => |quota| try w.print("evaluation exceeded {d} backwards branches\n", .{quota}),
            .unsupported_test => try w.writeAll("unsupported test body: expected an empty body, a return, or a comparison guarding an error return\n"),
        }
    }
};

test "namespace failures retain the first observation through retries, exhaustion and rollback" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var batch: NamespaceErrors = .{ .arena = arena.allocator() };
    const d: Diagnostic = .forFile("file", .division_by_zero);
    try testing.expect(batch.first() == null);
    var buf: [32]u8 = undefined;
    for (0..NamespaceErrors.limit) |i| {
        const key = try std.mem.print(&buf, "check:{d}", .{i});
        try testing.expectEqual(.evaluate, batch.decide(key));
        try batch.record(key, error.First, d);
        try batch.record(key, error.Repeated, .forFile("other", .comptime_error));
    }
    try testing.expectEqual(.full, batch.decide("late"));
    try batch.record("late", error.Late, d);
    try testing.expectEqual(NamespaceErrors.limit, batch.entries.count());
    try testing.expectEqual(error.First, batch.first().?);
    batch.entries.shrinkRetainingCapacity(1);
    try testing.expectEqual(.reported, batch.decide("check:0"));
    try testing.expectEqual(.evaluate, batch.decide("check:1"));
    try testing.expectEqualDeep(d, batch.entries.values()[0].diagnostic);
    batch.entries.clearRetainingCapacity();
    try testing.expect(batch.first() == null);
    try testing.expectEqual(.evaluate, batch.decide("check:0"));
}

test "errors at one site compare by message then notes, independent of the log" {
    const loc: Location = .{ .line = 1, .column = 2 };
    const a: Diagnostic = .at("a", loc, .division_by_zero);
    var b: Diagnostic = .at("b", loc, .{ .lowering = "division by zero here causes illegal behavior" });
    try testing.expectEqual(.lt, try a.order(b, testing.failing_allocator));
    b.file = a.file;
    b.compile_log = "log";
    try testing.expectEqual(.eq, try a.order(b, testing.allocator));
    b.notes = &.{.{ .file = null, .location = loc, .span = a.span, .message = "here" }};
    try testing.expectEqual(.lt, try a.order(b, testing.allocator));
    var c = b;
    c.notes = &.{.{ .file = "a", .location = loc, .span = a.span, .message = "earlier" }};
    try testing.expectEqual(.gt, try b.order(c, testing.allocator));
    c.reason = .{ .lowering = "division" };
    try testing.expectEqual(.gt, try a.order(c, testing.allocator));
}

test "shuffled errors follow hand-ranked sites, messages and notes, preserving ties and the final log" {
    const loc: Location = .{ .line = 1, .column = 2 };
    const d: Diagnostic = .at("a", loc, .division_by_zero);
    const first: Diagnostic.Note = .{ .file = null, .location = loc, .span = d.span, .message = "a" };
    const second: Diagnostic.Note = .{ .file = "a", .location = loc, .span = d.span, .message = "b" };
    var ranked = [_]Diagnostic{
        .at("a", loc, .{ .lowering = "d" }),
        .at("a", loc, .{ .lowering = "d\x00" }),
        d,
        d,
        d,
        d,
        .at("a", .{ .line = 1, .column = 3 }, .{ .syntax = "" }),
        .at("a", .{ .line = 2, .column = 1 }, .{ .syntax = "" }),
        .forFile("b", .{ .syntax = "" }),
    };
    ranked[3].notes = &.{first};
    ranked[4].notes = &.{second};
    ranked[5].notes = &.{ first, first };
    for (&ranked, 0..) |*item, rank| item.span.main = @intCast(rank);
    var rng: std.Random.DefaultPrng = .init(0xb52);
    for (0..32) |_| {
        var batch = ranked ++ ranked;
        batch[ranked.len + 2].reason = .{ .lowering = "division by zero here causes illegal behavior" };
        rng.random().shuffle(Diagnostic, &batch);
        for (&batch, 0..) |*item, i| item.span.end = @intCast(i + ranked.len);
        const input = batch;
        batch[batch.len - 1].compile_log = "log";
        try Diagnostic.sort(&batch, testing.allocator);
        var i: usize = 0;
        for (0..ranked.len) |rank| for (input) |item| {
            if (item.span.main != rank) continue;
            var expected = item;
            if (i == batch.len - 1) expected.compile_log = "log";
            try testing.expectEqualDeep(expected, batch[i]);
            i += 1;
        };
    }
}

fn checkSortFailure(scratch: Allocator) !void {
    const message: [1024]u8 = @splat('a');
    var items = [_]Diagnostic{ .forFile("b", .division_by_zero), .forFile("a", .division_by_zero), .forFile("a", .{ .syntax = &message }) };
    items[2].compile_log = "log";
    Diagnostic.sort(&items, scratch) catch |err| {
        try testing.expectEqualStrings("log", items[2].compile_log);
        return err;
    };
    try testing.expectEqualStrings("b", items[2].file);
    try testing.expectEqualStrings("log", items[2].compile_log);
}

test "sorting needs scratch only at shared sites and propagates allocation failures" {
    var items = [_]Diagnostic{ .forFile("b", .division_by_zero), .forFile("a", .division_by_zero) };
    try Diagnostic.sort(&items, testing.failing_allocator);
    try testing.expectEqualStrings("a", items[0].file);
    try testing.checkAllAllocationFailures(testing.allocator, checkSortFailure, .{});
}

test "only type mismatches cite the declared return type" {
    const reason: Reason = .{ .narrowing = .{ .from = .{ .bits = 16 }, .to = .{ .bits = 7, .signed = true } } };
    const note = try reason.narrowing.note(testing.allocator);
    defer testing.allocator.free(note);
    try testing.expectEqualStrings("signed 7-bit int cannot represent all possible unsigned 16-bit values", note);
    try testing.expect(reason.isTypeMismatch());
    const range: Reason = .{ .out_of_range = .{ .value = 256, .bits = 8 } };
    try testing.expect(range.isConversion() and !range.isTypeMismatch());
}

test "reasons preserve unsigned values, widths and one-based byte locations" {
    const cases = [_]struct { Reason, []const u8 }{
        .{ .{ .out_of_range = .{ .value = std.math.maxInt(u64), .bits = 32 } }, "type 'u32' cannot represent integer value '18446744073709551615'" },
        .{ .{ .narrowing = .{ .from = .{ .bits = 32 }, .to = .{ .bits = 8 } } }, "expected type 'u8', found 'u32'" },
        .{ .{ .found_type = .{ .bits = 64, .name = "usize" } }, "expected type 'usize', found 'type'" },
        .{ .{ .float_narrowing = .{ .from = 64, .to = 32 } }, "expected type 'f32', found 'f64'" },
        .{ .{ .expected_bool = null }, "expected type 'bool', found 'comptime_int'" },
        .{ .{ .expected_bool = .{ .bits = 16, .signed = true } }, "expected type 'bool', found 'i16'" },
        .{ .{ .found_bool = .{ .bits = 8, .signed = false } }, "expected type 'u8', found 'bool'" },
        .{ .{ .syntax = "expected expression" }, "expected expression" },
        .{ .{ .loop_limit = 16 }, "bs2 supports updating at most 16 distinct variables per loop" },
        .{ .{ .lowering = "unused local variable" }, "unused local variable" },
    };
    for (cases) |case| {
        const d: Diagnostic = .at("src/a.zig", .{ .line = 2, .column = 23 }, case[0]);
        var buf: [128]u8 = undefined;
        var w = Io.Writer.fixed(&buf);
        try d.write(&w);
        try testing.expectFmt(w.buffered(), "src/a.zig:2:23: error: {s}\n", .{case[1]});
    }
}

test "escaped path stays in one field and every short writer fails" {
    var d: Diagnostic = .at("é:\\n\n\r\t\x1b\xff:", .{ .line = 1, .column = 7 }, .{ .syntax = "syntax error" });
    const note: Diagnostic.Note = .{ .file = null, .location = .{ .line = 2, .column = 3 }, .span = d.span, .message = "here" };
    var other = note;
    other.file = "other";
    d.notes = &.{ note, note, other, note };
    const escaped = "é\\x3a\\\\n\\n\\r\\t\\x1b\\xff\\x3a";
    const expected = escaped ++ ":1:7: error: syntax error\n" ++ escaped ++ ":2:3: note: here (2 times)\nother:2:3: note: here\n" ++ escaped ++ ":2:3: note: here\n";
    var buf: [expected.len]u8 = undefined;
    for (0..buf.len) |len| {
        var short = Io.Writer.fixed(buf[0..len]);
        try testing.expectError(error.WriteFailed, d.write(&short));
        try testing.expectEqualStrings(expected[0..short.end], short.buffered());
    }
    var exact = Io.Writer.fixed(&buf);
    try d.write(&exact);
    try testing.expectEqualStrings(expected, exact.buffered());
}
