//! Linux sys module for Livia tail on stdin. Option arguments come from
//! process; the file operand list after argv[0] is always empty.
const process = @import("process.zig");

pub const Fd = usize;
pub const stdin: Fd = 0;
pub const stdout: Fd = 1;
pub const stderr: Fd = 2;

const Arg = struct {
    text: []const u8,

    pub fn slice(a: Arg) []const u8 {
        return a.text;
    }
};

pub var argv: [1]Arg = undefined;

pub fn init(n: usize, ptr: [*]const [*:0]const u8) bool {
    process.init(n, ptr);
    const args = process.args() catch return false;
    if (args.len == 0 or args.len > 3) return false;
    argv[0] = .{ .text = args[0] };
    return args.len == 1 or @import("std").mem.eql(u8, args[1], "-n");
}

pub fn arg(i: usize) ?[]const u8 {
    const args = process.args() catch return null;
    return if (i < args.len) args[i] else null;
}

pub fn open(_: []const u8, _: struct {}) error{Open}!Fd {
    return error.Open;
}

pub fn close(_: Fd) error{Close}!void {
    unreachable;
}

pub fn print(comptime _: []const u8, _: anytype) void {
    unreachable;
}

fn syscall(nr: usize, a: usize, b: usize, c: usize) usize {
    return asm volatile ("syscall"
        : [r] "={rax}" (-> u64),
        : [nr] "{rax}" (nr),
          [a] "{rdi}" (a),
          [b] "{rsi}" (b),
          [c] "{rdx}" (c),
        : .{ .rcx = true, .r11 = true, .memory = true });
}

pub fn sbrk(delta: isize) error{Memory}!usize {
    const base = syscall(12, 0, 0, 0);
    const next = base +% @as(usize, @bitCast(delta));
    if (delta != 0 and syscall(12, next, 0, 0) != next) return error.Memory;
    return base;
}

pub fn read(fd: Fd, buf: []u8) error{Read}!usize {
    const n = syscall(0, fd, @intFromPtr(buf.ptr), buf.len);
    if (n > buf.len) return error.Read;
    return n;
}

pub fn writeAll(fd: Fd, data: []const u8) error{Write}!void {
    var sent: usize = 0;
    while (sent < data.len) {
        const n = syscall(1, fd, @intFromPtr(data.ptr) + sent, data.len - sent);
        if (n == 0 or n > data.len - sent) return error.Write;
        sent += n;
    }
}

// The pinned application's diagnostics use only {s} substitutions.
pub fn fprint(fd: Fd, comptime fmt: []const u8, args: anytype) void {
    var start: usize = 0;
    inline for (args) |s| {
        var end = start;
        while (fmt[end] != '{') end += 1;
        writeAll(fd, fmt[start..end]) catch return;
        writeAll(fd, s) catch return;
        start = end + 3;
    }
    writeAll(fd, fmt[start..]) catch {};
}
