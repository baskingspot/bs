const std = @import("std");
const Io = std.Io;

pub const Input = union(enum) { literal: u8, call: ?u8 };
pub const Code = struct { bytes: [17]u8, len: usize, rel32: ?usize };

pub fn emit(input: Input) Code {
    var code: Code = .{ .bytes = @splat(0), .len = 0, .rel32 = null };
    var out = Io.Writer.fixed(&code.bytes);
    out.writeAll("\x55\x48\x89\xe5") catch unreachable; // push rbp; mov rbp,rsp
    switch (input) {
        .literal => |n| out.writeAll(&.{ 0xb0, n }) catch unreachable,
        .call => |add| {
            out.writeByte(0xe8) catch unreachable;
            code.rel32 = out.end;
            out.splatByteAll(0, 4) catch unreachable;
            // add al,imm8; jnc ok; ud2. A Debug overflow cannot wrap.
            if (add) |n| out.writeAll(&.{ 0x04, n, 0x73, 2, 0x0f, 0x0b }) catch unreachable;
        },
    }
    out.writeAll("\x5d\xc3") catch unreachable;
    code.len = out.end;
    return code;
}
