//! A `std.Io` whose changes to the disk are counted, one of which kills the
//! process, fails or meets another build's maintenance. Production code runs
//! over it unchanged.

const std = @import("std");
const Io = std.Io;
const Alignment = std.mem.Alignment;
const Allocator = std.mem.Allocator;
const linux = std.os.linux;
const testing = std.testing;

const core = @import("core");

const Faults = @This();

pub const Kind = enum {
    /// The process dies at the operation, a write halfway.
    kill,
    /// The operation fails.
    fail,
    /// The operation waits, up to 200 ms, for what another build does after
    /// the one before it.
    wait,
    /// The operation, which takes a compilation's lock, waits for it while
    /// maintenance of `local` deletes the compilation.
    evict,
};

/// The exit status of a process that `Kind.kill` killed.
pub const killed = 77;

kind: Kind,
/// Which operation, counted from zero.
at: u32,
count: std.atomic.Value(u32),
/// If set, the only operations counted: those of this name on a file of
/// this name.
only: ?struct { op: []const u8, path: []const u8 },
local: ?Io.Dir,
/// Pipes: written when `Kind.wait` starts to wait, and read for its end.
wait: [2]Io.File.Handle,
/// The file of the last write counted: a kill in one of the writes of a
/// file that is not in place yet is as good as one in any other.
written: Io.File.Handle,

pub fn init(kind: Kind, at: u32) Faults {
    return .{ .kind = kind, .at = at, .count = .init(0), .only = null, .local = null, .wait = undefined, .written = -1 };
}

var current: *Faults = undefined;
var real: *const Io.VTable = undefined;

/// `io` with the faults of `f`, for the rest of the process.
pub fn install(f: *Faults, io: Io) Io {
    current = f;
    real = io.vtable;
    const hooked = struct {
        var vtable: Io.VTable = undefined;
    };
    hooked.vtable = io.vtable.*;
    inline for (.{
        "dirCreateDir",     "dirCreateDirPath",  "dirCreateDirPathOpen", "dirCreateFileAtomic", "dirDeleteFile", "dirDeleteDir",
        "dirRename",        "dirRenamePreserve", "dirHardLink",          "fileHardLink",        "fileSetLength", "fileSetTimestamps",
        "dirSetTimestamps",
    }) |name| @field(hooked.vtable, name) = Hook(name).call;
    hooked.vtable.dirCreateFile = createFile;
    hooked.vtable.fileWritePositional = writePositional;
    hooked.vtable.operate = operate;
    return .{ .userdata = io.userdata, .vtable = &hooked.vtable };
}

/// Whether it is the operation at `at`.
fn hit(op: []const u8, path: []const u8) bool {
    const f = current;
    if (f.only) |o| if (!std.mem.eql(u8, o.op, op) or !std.mem.eql(u8, o.path, Io.Dir.path.basename(path))) return false;
    if (!std.mem.eql(u8, op, "write")) @atomicStore(Io.File.Handle, &f.written, -1, .monotonic);
    return f.count.fetchAdd(1, .monotonic) == f.at;
}

/// Whether it is the write at `at`.
fn hitWrite(file: Io.File) bool {
    if (@atomicRmw(Io.File.Handle, &current.written, .Xchg, file.handle, .monotonic) == file.handle) return false;
    return hit("write", "");
}

fn die() noreturn {
    linux.exit_group(killed);
}

fn Hook(comptime name: []const u8) type {
    const F = @typeInfo(@FieldType(Io.VTable, name)).pointer.child;
    const info = @typeInfo(F).@"fn";
    const params = info.param_types;
    const Result = info.return_type.?; // ziglint-ignore: Z006 -- a type
    const ErrorSet = @typeInfo(Result).error_union.error_set; // ziglint-ignore: Z006 -- a type
    // The path the operation changes.
    const path_at: ?usize = comptime path: {
        var found: ?usize = null;
        for (params, 0..) |T, i| if (T.? == []const u8) {
            found = i;
        };
        break :path found;
    };
    return struct {
        fn check(args: anytype) ErrorSet!void {
            if (!hit(name, if (path_at) |i| args[i] else "")) return;
            if (current.kind == .kill) die();
            if (current.kind == .wait) {
                _ = linux.write(current.wait[0], "x", 1);
                var fds = [_]linux.pollfd{.{ .fd = current.wait[1], .events = linux.POLL.IN, .revents = 0 }};
                _ = linux.poll(&fds, 1, 200);
                return;
            }
            const members = @typeInfo(ErrorSet).error_set;
            const has = comptime for (members.error_names.?) |n| {
                if (std.mem.eql(u8, n, "NoSpaceLeft")) break true;
            } else false;
            return if (has) error.NoSpaceLeft else error.Unexpected;
        }

        const call = switch (params.len) {
            3 => call3,
            4 => call4,
            5 => call5,
            6 => call6,
            else => unreachable,
        };

        fn call3(a: params[0].?, b: params[1].?, c: params[2].?) Result {
            try check(.{ a, b, c });
            return @field(real, name)(a, b, c);
        }
        fn call4(a: params[0].?, b: params[1].?, c: params[2].?, d: params[3].?) Result {
            try check(.{ a, b, c, d });
            return @field(real, name)(a, b, c, d);
        }
        fn call5(a: params[0].?, b: params[1].?, c: params[2].?, d: params[3].?, e: params[4].?) Result {
            try check(.{ a, b, c, d, e });
            return @field(real, name)(a, b, c, d, e);
        }
        fn call6(a: params[0].?, b: params[1].?, c: params[2].?, d: params[3].?, e: params[4].?, f: params[5].?) Result {
            try check(.{ a, b, c, d, e, f });
            return @field(real, name)(a, b, c, d, e, f);
        }
    };
}

fn half(bytes: []const u8) []const u8 {
    return bytes[0 .. bytes.len / 2];
}

fn writePositional(u: ?*anyopaque, file: Io.File, header: []const u8, data: []const []const u8, splat: usize, offset: u64) Io.File.WritePositionalError!usize {
    if (hitWrite(file)) {
        if (current.kind != .kill) return error.NoSpaceLeft;
        _ = real.fileWritePositional(u, file, half(if (header.len != 0) header else data[0]), &.{""}, 1, offset) catch {}; // ziglint-ignore: Z026 -- the process dies next
        die();
    }
    return real.fileWritePositional(u, file, header, data, splat, offset);
}

fn operate(u: ?*anyopaque, op: Io.Operation) Io.Cancelable!Io.Operation.Result {
    if (op == .file_write_streaming) {
        const w = op.file_write_streaming;
        // Not what is printed.
        if (w.file.handle > 2 and hitWrite(w.file)) {
            if (current.kind != .kill) return .{ .file_write_streaming = error.NoSpaceLeft };
            _ = real.operate(u, .{ .file_write_streaming = .{ .file = w.file, .data = &.{half(if (w.header.len != 0) w.header else w.data[0])} } }) catch {}; // ziglint-ignore: Z026 -- the process dies next
            die();
        }
    }
    return real.operate(u, op);
}

fn createFile(u: ?*anyopaque, dir: Io.Dir, path: []const u8, options: Io.Dir.CreateFileOptions) Io.File.OpenError!Io.File {
    if (current.kind != .evict) return Hook("dirCreateFile").call(u, dir, path, options);
    if (options.lock != .exclusive or !hit("dirCreateFile", path)) return real.dirCreateFile(u, dir, path, options);
    var unlocked = options;
    unlocked.lock = .none;
    const f = try real.dirCreateFile(u, dir, path, unlocked);
    // Hours later, when the output is no longer kept for the build that made it.
    var later = real.*;
    later.now = hoursLater;
    const io: Io = .{ .userdata = u, .vtable = &later };
    const r = core.cache.maintainCompilations(testing.allocator, io, current.local.?, 0, true) catch return error.Unexpected;
    if (r.?.deleted == 0) return error.Unexpected;
    f.lock(io, options.lock) catch return error.Unexpected;
    return f;
}

fn hoursLater(u: ?*anyopaque, clock: Io.Clock) Io.Timestamp {
    return real.now(u, clock).addDuration(.fromNanoseconds(2 * std.time.ns_per_hour));
}

/// An allocator of which allocation `at`, counted from zero, fails.
pub const Memory = struct {
    at: u32,
    count: std.atomic.Value(u32),

    const real_gpa = std.heap.smp_allocator;

    pub fn init(at: u32) Memory {
        return .{ .at = at, .count = .init(0) };
    }

    pub fn allocator(m: *Memory) Allocator {
        return .{ .ptr = m, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ra: usize) ?[*]u8 {
        const m: *Memory = @ptrCast(@alignCast(ctx));
        return if (m.count.fetchAdd(1, .monotonic) == m.at) null else real_gpa.rawAlloc(len, alignment, ra);
    }

    fn resize(_: *anyopaque, memory: []u8, alignment: Alignment, len: usize, ra: usize) bool {
        return real_gpa.rawResize(memory, alignment, len, ra);
    }

    fn remap(_: *anyopaque, memory: []u8, alignment: Alignment, len: usize, ra: usize) ?[*]u8 {
        return real_gpa.rawRemap(memory, alignment, len, ra);
    }

    fn free(_: *anyopaque, memory: []u8, alignment: Alignment, ra: usize) void {
        real_gpa.rawFree(memory, alignment, ra);
    }
};
