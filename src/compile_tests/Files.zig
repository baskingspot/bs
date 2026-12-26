//! An `Io` whose files are a program's in memory, for the compiler
//! (src/Core.zig). Everything but reading files is `Io.Threaded`'s.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const File = Io.File;
const Allocator = std.mem.Allocator;

const Files = @This();

threaded: Io.Threaded,
vtable: Io.VTable,
/// By their paths, without a leading "./" (`find`).
files: std.array_hash_map.String([]const u8),
/// Which of `files` the compiler opened, and how often it opened one again.
opened: []std.atomic.Value(bool),
reopened: std.atomic.Value(usize),

/// Handles from here on are indexes into `files`.
const first_handle = 1 << 30;

/// Takes `files`, whose memory is `arena`'s. `f` must not move.
pub fn init(f: *Files, arena: Allocator, files: std.array_hash_map.String([]const u8)) !void {
    f.* = .{
        // As bs's own threads (src/main.zig).
        .threaded = .init(std.heap.smp_allocator, .{ .stack_size = 60 << 20 }),
        .vtable = undefined,
        .files = files,
        .opened = try arena.alloc(std.atomic.Value(bool), files.count()),
        .reopened = .init(0),
    };
    @memset(f.opened, .init(false));
    f.vtable = f.threaded.io().vtable.*;
    f.vtable.dirOpenFile = openFile;
    f.vtable.dirStatFile = statFile;
    f.vtable.dirRealPathFile = realPathFile;
    f.vtable.processCurrentPath = currentPath;
    f.vtable.fileStat = fileStat;
    f.vtable.fileLength = length;
    f.vtable.fileClose = close;
    f.vtable.fileReadPositional = readPositional;
}

pub fn deinit(f: *Files) void {
    f.threaded.deinit();
    f.* = undefined;
}

pub fn io(f: *Files) Io {
    return .{ .userdata = &f.threaded, .vtable = &f.vtable };
}

fn of(userdata: ?*anyopaque) *Files {
    const threaded: *Io.Threaded = @ptrCast(@alignCast(userdata.?));
    return @fieldParentPtr("threaded", threaded);
}

fn find(f: *const Files, path: []const u8) ?usize {
    return f.files.getIndex(std.mem.cutPrefix(u8, path, "./") orelse path);
}

fn contents(userdata: ?*anyopaque, file: File) []const u8 {
    return of(userdata).files.values()[@intCast(file.handle - first_handle)];
}

fn openFile(userdata: ?*anyopaque, _: Dir, path: []const u8, _: Dir.OpenFileOptions) File.OpenError!File {
    const f = of(userdata);
    const index = f.find(path) orelse return error.FileNotFound;
    if (f.opened[index].swap(true, .monotonic)) _ = f.reopened.fetchAdd(1, .monotonic);
    return .{ .handle = first_handle + @as(i32, @intCast(index)), .flags = .{ .nonblocking = false } };
}

fn statFile(userdata: ?*anyopaque, _: Dir, path: []const u8, _: Dir.StatFileOptions) Dir.StatFileError!File.Stat {
    const f = of(userdata);
    return stat(f.files.values()[f.find(path) orelse return error.FileNotFound]);
}

fn currentPath(_: ?*anyopaque, buffer: []u8) std.process.CurrentPathError!usize {
    buffer[0] = '/';
    return 1;
}

/// There are no symbolic links.
fn realPathFile(_: ?*anyopaque, _: Dir, path: []const u8, buffer: []u8) Dir.RealPathFileError!usize {
    var fixed: std.heap.FixedBufferAllocator = .init(buffer);
    const absolute = Dir.path.resolveAllocPosix(fixed.allocator(), &.{ "/", path }) catch return error.NameTooLong;
    @memmove(buffer[0..absolute.len], absolute);
    return absolute.len;
}

fn fileStat(userdata: ?*anyopaque, file: File) File.StatError!File.Stat {
    return stat(contents(userdata, file));
}

fn stat(bytes: []const u8) File.Stat {
    return .{ .inode = 0, .nlink = 1, .size = bytes.len, .permissions = .default_file, .kind = .file, .atime = null, .mtime = .zero, .ctime = .zero, .block_size = 1 };
}

fn length(userdata: ?*anyopaque, file: File) File.LengthError!u64 {
    return contents(userdata, file).len;
}

fn close(_: ?*anyopaque, _: []const File) void {}

fn readPositional(userdata: ?*anyopaque, file: File, data: []const []u8, offset: u64) File.ReadPositionalError!usize {
    const bytes = contents(userdata, file);
    var at: usize = @intCast(@min(offset, bytes.len));
    const begin = at;
    for (data) |buffer| {
        const n = @min(buffer.len, bytes.len - at);
        @memcpy(buffer[0..n], bytes[at..][0..n]);
        at += n;
    }
    return at - begin;
}
