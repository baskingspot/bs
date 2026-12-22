//! One length-delimited instance in a checksummed, compiler-specific manifest.
//! Union tags are local to that compiler. Never serialize an instruction index.

const std = @import("std");
const Reader = std.Io.Reader;
const Writer = std.Io.Writer;
const testing = std.testing;

const Diagnostic = @import("diagnostic").Diagnostic;
const import_path = @import("import_path");
const ir = @import("ir");
const Memory = @import("memory").Memory;
const pointer = @import("pointer_type");
const Int = @import("types").Int;

const Comptime = @import("Comptime.zig");
const Files = @import("Files.zig");
const Program = @import("Program.zig");
const Argument = Program.Argument;
const Sema = @import("Sema.zig");

pub const max_bytes = 4096;

// The first byte of an ordinary instance is its argument count. Reserve
// values above that range for the layout owner of a factory method.
pub const Receiver = enum(u8) {
    direct = ir.max_arguments + 1,
    checked_copy,
    local_copy,

    pub fn encodeArgs(kind: Receiver, buffer: *[max_bytes]u8, args: []const Argument, files: *const Files) ?[]const u8 {
        if (!closed(args)) return null;
        buffer[0] = @backingInt(kind);
        const bytes = encode(buffer[1..], args, files) orelse return null;
        return buffer[0 .. 1 + bytes.len];
    }

    pub fn closed(args: []const Argument) bool {
        for (args) |arg| switch (arg) {
            .type_arg => |ty| if (ty != .ref and ty != .small) return false,
            .enum_arg, .literal => {},
            else => return false,
        };
        return args.len != 0;
    }
};

/// Returns a view of buffer, or null for a cache miss (including no space).
pub fn encode(buffer: []u8, args: []const Argument, files: *const Files) ?[]const u8 {
    var w = Writer.fixed(buffer[0..@min(buffer.len, max_bytes)]);
    write(&w, args, files) catch return null;
    return w.buffered();
}

fn write(w: *Writer, args: []const Argument, files: *const Files) !void {
    if (args.len > ir.max_arguments) return error.Unsupported;
    try w.writeByte(@intCast(args.len));
    var fields_left: usize = ir.max_arguments;
    var names_left: usize = 64;
    for (args) |arg| {
        try w.writeByte(@backingInt(std.meta.activeTag(arg)));
        switch (arg) {
            .fixed, .void_value, .null_enum => {},
            .literal => |n| try w.writeInt(i136, n, .little),
            .enum_arg => |name| try writeBytes(w, name),
            .string => |s| {
                if (s.start > s.base.len or s.len > s.base.len - s.start) return error.Unsupported;
                try writeBytes(w, s.base);
                try w.writeInt(u16, @intCast(s.start), .little);
                try w.writeInt(u16, @intCast(s.len), .little);
            },
            .type_arg => |ty| try writeTypeValue(w, ty),
            .record_type => |ty| try writeRecord(w, files, ty),
            .inferred_record => |v| {
                if (v.optional or v.alignment != null or v.passing != .value) return error.Unsupported;
                try writeRecord(w, files, v.ty);
            },
            .inferred => |ty| try writeScalar(w, ty),
            .inferred_pointer => |ptr| try writePointer(w, ptr),
            .inferred_array => |array| try writeByteArray(w, array),
            .value_arg => |v| {
                if (v.value != .bits) return error.Unsupported;
                try writeScalar(w, v.ty);
                try w.writeInt(u64, v.value.bits, .little);
            },
            .tuple => |fields| {
                if (fields.len > fields_left) return error.Unsupported;
                fields_left -= fields.len;
                try w.writeByte(@intCast(fields.len));
                for (fields) |field| {
                    try w.writeByte(@backingInt(std.meta.activeTag(field)));
                    switch (field) {
                        .void_value => {},
                        .literal => |n| try w.writeInt(i136, n, .little),
                        .constant => |v| {
                            try writeTypeValue(w, v.ty);
                            try w.writeInt(i136, v.bits, .little);
                        },
                        .runtime => |ty| try writeScalar(w, ty),
                        .array_ptr => |array| try writeByteArray(w, array),
                        .slice => |ptr| {
                            if (ptr.size != .slice) return error.Unsupported;
                            try writePointer(w, ptr);
                        },
                        .captured_error => |set| {
                            if (set.owners.len != 0 or set.members.len > names_left) return error.Unsupported;
                            names_left -= set.members.len;
                            try w.writeByte(@intCast(set.members.len));
                            for (set.members) |name| try writeBytes(w, name);
                        },
                        else => return error.Unsupported,
                    }
                }
            },
            else => return error.Unsupported,
        }
    }
}

fn writeTypeValue(w: *Writer, ty: Program.TypeValue) !void {
    try w.writeByte(@backingInt(std.meta.activeTag(ty)));
    switch (ty) {
        .ref => |ref| try w.writeByte(try builtinType(@backingInt(ref))),
        .small => |int| try writeInt(w, int),
        else => return error.Unsupported,
    }
}

// Program indexes these layouts without a resolver. The replay prefix covers
// the complete source, including aliases outside the struct declaration.
fn namedRecord(files: *const Files, symbol: []const u8) !Argument.RecordType {
    const path, const name = std.mem.cutScalarLast(u8, symbol, ':') orelse return error.Unsupported;
    if (import_path.stdRelative(path) == null) return error.Unsupported;
    const index = files.by_path.getIndex(path) orelse return error.Unsupported;
    if (index >= files.observed) return error.Unsupported;
    const file = files.by_path.values()[index];
    const record = file.program.records.get(name) orelse return error.Unsupported;
    if (record.factory != null or record.inst == .main_struct_inst or !std.mem.eql(u8, record.name, name)) return error.Unsupported;
    const slot = file.program.decls.getIndex(name) orelse return error.Unsupported;
    if (!std.mem.eql(u8, file.symbols[slot], symbol)) return error.Unsupported;
    return .{ .record = record, .symbol = file.symbols[slot] };
}

fn writeRecord(w: *Writer, files: *const Files, ty: Argument.RecordType) !void {
    if ((try namedRecord(files, ty.symbol)).record != ty.record) return error.Unsupported;
    try writeBytes(w, ty.symbol);
}

fn readRecord(r: *Reader, files: *const Files) !Argument.RecordType {
    return namedRecord(files, try r.take(try r.takeInt(u16, .little)));
}

fn writeBytes(w: *Writer, bytes: []const u8) !void {
    if (bytes.len > max_bytes) return error.Unsupported;
    try w.writeInt(u16, @intCast(bytes.len), .little);
    try w.writeAll(bytes);
}

fn builtinType(n: u32) !u8 {
    const Ref = @FieldType(Program.TypeValue, "ref");
    if (n > @backingInt(Ref.void_type)) return error.Unsupported;
    return @intCast(n);
}

fn integer(n: i32) !Int {
    if (n < @backingInt(Int.c_char) or n > @backingInt(Int.c_ulonglong)) return error.Unsupported;
    const int: Int = @fromBackingInt(@intCast(n));
    if (int.bits() > 128) return error.Unsupported;
    return int;
}

fn writeInt(w: *Writer, int: Int) !void {
    _ = try integer(@backingInt(int));
    try w.writeInt(i32, @backingInt(int), .little);
}

fn writeScalar(w: *Writer, ty: Program.Scalar) !void {
    try w.writeByte(@backingInt(std.meta.activeTag(ty)));
    switch (ty) {
        .boolean => {},
        .integer => |int| try writeInt(w, int),
        .float => |width| if (width != .byte) try w.writeByte(@backingInt(width)) else return error.Unsupported,
        else => return error.Unsupported,
    }
}

// A string literal passed in a tuple becomes a separate anytype argument
// when the formatter dispatches the field. Both carry the type, not bytes.
fn writeByteArray(w: *Writer, array: Program.ArrayInfo) !void {
    if (array.mode != .read_only or array.alignment != null or array.allow_zero or
        array.ty.elem != .integer or array.ty.elem.integer != ir.Width.byte.integer() or
        (array.sentinel orelse 0) != 0) return error.Unsupported;
    try w.writeInt(u32, array.ty.len, .little);
    try w.writeByte(@intFromBool(array.sentinel != null));
}

fn readByteArray(r: *Reader) !Program.ArrayInfo {
    return .{
        .ty = try Program.FixedArray.init(ir.Width.byte.integer(), try r.takeInt(u32, .little)),
        .mode = .read_only,
        .sentinel = switch (try r.takeByte()) {
            0 => null,
            1 => 0,
            else => return error.InvalidRecord,
        },
        .alignment = null,
        .allow_zero = false,
    };
}

fn writePointer(w: *Writer, ptr: pointer.Info) !void {
    try writeInt(w, ptr.child);
    if (ptr.size == .slice and ptr.attrs.allow_zero and ptr.sentinel != null) return error.Unsupported;
    const mode = ptr.passing();
    const alignment: u8 = if (ptr.attrs.alignment) |a| @backingInt(a) else 255;
    if (!std.meta.eql(ptr, try makePointer(ptr.child, mode, alignment))) return error.Unsupported;
    try w.writeByte(@backingInt(mode));
    try w.writeByte(alignment);
}

fn makePointer(child: Int, mode: pointer.Passing, alignment: u8) !pointer.Info {
    if (alignment != 255 and alignment >= 29) return error.Unsupported;
    return pointer.Info.fromPassing(child, mode, if (alignment == 255) null else @fromBackingInt(@intCast(alignment)));
}

/// Records borrow current files; other slices live in arena. Discard the attempt arena on
/// failure. A malformed record is a miss; allocation failure propagates.
pub fn decode(arena: std.mem.Allocator, bytes: []const u8, files: *const Files) error{ OutOfMemory, InvalidRecord }![]const Argument {
    if (bytes.len > max_bytes) return error.InvalidRecord;
    var r = Reader.fixed(bytes);
    return read(arena, &r, files) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidRecord,
    };
}

fn read(arena: std.mem.Allocator, r: *Reader, files: *const Files) ![]const Argument {
    var args_left: usize = ir.max_arguments;
    var fields_left: usize = ir.max_arguments;
    var names_left: usize = 64;
    const args = try arena.alloc(Argument, try count(r, &args_left));
    for (args) |*arg| arg.* = switch (try tag(r, std.meta.Tag(Argument))) {
        .fixed => .fixed,
        .void_value => .void_value,
        .null_enum => .null_enum,
        .literal => .{ .literal = try literal(r) },
        .enum_arg => .{ .enum_arg = try readBytes(arena, r) },
        .string => blk: {
            const base = try readBytes(arena, r);
            const start = try r.takeInt(u16, .little);
            const len = try r.takeInt(u16, .little);
            if (start > base.len or len > base.len - start) return error.InvalidRecord;
            break :blk .{ .string = .{ .base = base, .start = start, .len = len } };
        },
        .type_arg => .{ .type_arg = try readTypeValue(r) },
        .record_type => .{ .record_type = try readRecord(r, files) },
        .inferred_record => .{ .inferred_record = .{ .ty = try readRecord(r, files), .passing = .value, .optional = false } },
        .inferred => .{ .inferred = try readScalar(r) },
        .inferred_pointer => .{ .inferred_pointer = try readPointer(r) },
        .inferred_array => .{ .inferred_array = try readByteArray(r) },
        .value_arg => .{ .value_arg = .{ .ty = try readScalar(r), .value = .{ .bits = try r.takeInt(u64, .little) } } },
        .tuple => blk: {
            const fields = try arena.alloc(Argument.Field, try count(r, &fields_left));
            for (fields) |*field| field.* = switch (try tag(r, std.meta.Tag(Argument.Field))) {
                .void_value => .void_value,
                .literal => .{ .literal = try literal(r) },
                .constant => .{ .constant = .{ .ty = try readTypeValue(r), .bits = try literal(r) } },
                .runtime => .{ .runtime = try readScalar(r) },
                .array_ptr => .{ .array_ptr = try readByteArray(r) },
                .slice => slice: {
                    const ptr = try readPointer(r);
                    if (ptr.size != .slice) return error.InvalidRecord;
                    break :slice .{ .slice = ptr };
                },
                .captured_error => names: {
                    const members = try arena.alloc([]const u8, try count(r, &names_left));
                    for (members) |*name| name.* = try readBytes(arena, r);
                    break :names .{ .captured_error = .{ .members = members, .owners = &.{} } };
                },
                else => return error.InvalidRecord,
            };
            break :blk .{ .tuple = fields };
        },
        else => return error.InvalidRecord,
    };
    if (r.bufferedLen() != 0) return error.InvalidRecord;
    return args;
}

fn count(r: *Reader, left: *usize) !usize {
    const n = try r.takeByte();
    if (n > left.* or n > r.bufferedLen()) return error.InvalidRecord;
    left.* -= n;
    return n;
}

fn tag(r: *Reader, comptime T: type) !T {
    return std.enums.fromInt(T, try r.takeByte()) orelse error.InvalidRecord;
}

fn literal(r: *Reader) !Int.Literal {
    return std.math.cast(Int.Literal, try r.takeInt(i136, .little)) orelse error.InvalidRecord;
}

fn readBytes(arena: std.mem.Allocator, r: *Reader) ![]const u8 {
    return arena.dupe(u8, try r.take(try r.takeInt(u16, .little)));
}

fn readTypeValue(r: *Reader) !Program.TypeValue {
    return switch (try tag(r, std.meta.Tag(Program.TypeValue))) {
        .ref => .{ .ref = @fromBackingInt(try builtinType(try r.takeByte())) },
        .small => .{ .small = try integer(try r.takeInt(i32, .little)) },
        else => error.InvalidRecord,
    };
}

fn readScalar(r: *Reader) !Program.Scalar {
    return switch (try tag(r, std.meta.Tag(Program.Scalar))) {
        .boolean => .boolean,
        .integer => .{ .integer = try integer(try r.takeInt(i32, .little)) },
        .float => switch (try tag(r, ir.Width)) {
            .byte => error.InvalidRecord,
            else => |width| .{ .float = width },
        },
        else => error.InvalidRecord,
    };
}

fn readPointer(r: *Reader) !pointer.Info {
    const child = try integer(try r.takeInt(i32, .little));
    const mode = try tag(r, pointer.Passing);
    return makePointer(child, mode, try r.takeByte());
}

test "instance codec owns sliced strings, error codes and tuple fields" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ptr = try pointer.Info.fromPassing(ir.Width.byte.integer(), .mutable_slice_z, .@"8");
    const args = [_]Argument{
        .{ .enum_arg = "default" },
        .{ .string = .{ .base = "x{t}\x00", .start = 1, .len = 3 } },
        .{ .tuple = &.{
            .{ .captured_error = .{ .members = &.{ "Unexpected", "OutOfMemory" }, .owners = &.{} } },
            .{ .slice = ptr },
            .{ .array_ptr = .{ .ty = try Program.FixedArray.init(ir.Width.byte.integer(), 875), .mode = .read_only, .sentinel = 0, .alignment = null, .allow_zero = false } },
            .{ .runtime = .{ .float = .dword } },
            .{ .literal = std.math.minInt(Int.Literal) },
            .{ .constant = .{ .ty = .{ .small = try Int.init(.signed, 7) }, .bits = 127 } },
        } },
        .{ .inferred_pointer = ptr },
        .{ .inferred_array = .{ .ty = try Program.FixedArray.init(ir.Width.byte.integer(), 1), .mode = .read_only, .sentinel = null, .alignment = null, .allow_zero = false } },
        .{ .inferred = .{ .integer = .isize } },
        .{ .type_arg = .{ .small = try Int.init(.unsigned, 31) } },
    };
    var buf: [max_bytes]u8 = undefined;
    const bytes = encode(&buf, &args, &.empty).?;
    for (0..bytes.len) |n| try testing.expectError(error.InvalidRecord, decode(arena.allocator(), bytes[0..n], &.empty));
    try testing.expectError(error.InvalidRecord, decode(arena.allocator(), buf[0 .. bytes.len + 1], &.empty));
    const got = try decode(arena.allocator(), bytes, &.empty);
    @memset(&buf, 0);
    try testing.expectEqualStrings("default", got[0].enum_arg);
    try testing.expectEqualDeep(args[1].string, got[1].string);
    try testing.expectEqualDeep(args[2].tuple[0].captured_error, got[2].tuple[0].captured_error);
    for (args[2].tuple[1..], got[2].tuple[1..]) |want, actual| try testing.expectEqual(want, actual);
    for (args[3..], got[3..]) |want, actual| try testing.expectEqual(want, actual);
}

test "instance codec refuses program references and invalid or excessive records" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var buf: [max_bytes]u8 = undefined;
    try testing.expect(encode(&buf, &.{.{ .type_arg = .{ .ref = @fromBackingInt(5000) } }}, &.empty) == null);
    try testing.expect(encode(&buf, &.{.{ .tuple = &.{.{ .captured_error = .{ .members = &.{"E"}, .owners = &.{1} } }} }}, &.empty) == null);
    try testing.expect(encode(&buf, &.{.{ .tuple = &.{.{ .indirect = .{ .ref = .none } }} }}, &.empty) == null);
    try testing.expect(encode(buf[0..1], &.{.fixed}, &.empty) == null);
    try testing.expectError(error.InvalidRecord, decode(a, &.{ 1, 255 }, &.empty));
    const full: [ir.max_arguments]Argument = @splat(.fixed);
    const valid = encode(&buf, &full, &.empty).?;
    try testing.expectEqual(full.len, (try decode(a, valid, &.empty)).len);
    buf[0] += 1;
    buf[valid.len] = buf[1];
    try testing.expectError(error.InvalidRecord, decode(a, buf[0 .. valid.len + 1], &.empty));
    const bytes = encode(&buf, &.{.{ .string = .whole("abc") }}, &.empty).?;
    buf[bytes.len - 2] = 4;
    try testing.expectError(error.InvalidRecord, decode(a, bytes, &.empty));
}

test "instance codec reconstructs generic calls for fresh analysis" {
    const source =
        \\fn plus(comptime T: type, comptime bias: T, x: T) T { return bias + x; }
        \\fn format(comptime fmt: []const u8, args: anytype) u8 { return @intCast(fmt.len + args[0]); }
        \\export fn start(x: u8) u8 { return plus(u8, 17, x) + format("abc", .{x}); }
    ;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var files = Files.empty;
    defer files.releaseExcept(testing.allocator, &.empty);
    try files.enqueue(a, Files.root);
    var diagnostic: ?Diagnostic = null;
    try files.observe(testing.allocator, a, .{ .bytes = source }, &.empty, .{ .first = &diagnostic });
    const file = files.by_path.get(Files.root).?;
    const start = file.declaration(file.program.decls.getIndex("start").?);
    var evaluation = Comptime.init(testing.allocator, a, a);
    var caller = Sema.init(a, a, &files, start, &evaluation);
    _ = try caller.analyze(null);
    try testing.expectEqual(2, caller.bindings.items.len);
    for (caller.bindings.items, [_][]const u8{ "plus", "format" }, [_]u64{ 42, 28 }) |binding, name, expected| {
        var buf: [max_bytes]u8 = undefined;
        const args = try decode(a, encode(&buf, binding.decl.instance, &files).?, &files);
        var decl = file.declaration(file.program.decls.getIndex(name).?);
        try decl.instantiate(a, args);
        try testing.expectEqualStrings(binding.decl.symbol, decl.symbol);
        var fresh = Comptime.init(testing.allocator, a, a);
        var callee = Sema.init(a, a, &files, decl, &fresh);
        const body = try callee.analyze(null);
        var mem = Memory.initArena(a);
        const data: []const u64 = if (args[0] == .string) &.{try mem.input(args[0].string.base, 1)} else &.{};
        try testing.expectEqual(expected, try body.executeMemory(&.{25}, &.{}, try a.alloc(u64, body.values.len), 100, &mem, data));
    }
}
