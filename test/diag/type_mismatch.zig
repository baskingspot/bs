fn len(n: usize) u32 {
    return n;
}

fn take(x: u32) void {
    _ = x;
}

fn first(items: []const u8) u8 {
    const p: []u8 = items;
    return p[0];
}

pub fn main() void {
    _ = len(3);
    var big: u64 = 1;
    _ = &big;
    take(big);
    _ = first("a");
}

fn capture(x: *u8) void {
    switch (x.*) {
        inline 1, 2 => |*p| p.* = 3,
        else => {},
    }
}

comptime {
    _ = &capture;
}

fn missing(n: u8) u8 {
    var t: struct { u8, comptime u8 = 3, u8, u16 } = .{n};
    t[0] = 1;
    return t[0];
}

comptime {
    _ = &missing;
}

// error
// type_mismatch.zig:2:12: error[type-mismatch]: expected type 'u32', found 'usize'
//   | return n;
//   note type_mismatch.zig:2:12: unsigned 32-bit int cannot represent all possible unsigned 64-bit values
//   note type_mismatch.zig:1:18: function return type declared here: fn len(n: usize) u32 {
//   fix? type_mismatch.zig:2:12-2:13: "@intCast(n)"
//   ref: main type_mismatch.zig:15:12 (+3 std frames)
// type_mismatch.zig:18:10: error[type-mismatch]: expected type 'u32', found 'u64'
//   | take(big);
//   note type_mismatch.zig:18:10: unsigned 32-bit int cannot represent all possible unsigned 64-bit values
//   note type_mismatch.zig:5:12: parameter type declared here: fn take(x: u32) void {
//   fix? type_mismatch.zig:18:10-18:13: "@intCast(big)"
// type_mismatch.zig:24:30: error[assign-to-const]: cannot assign to constant
//   | inline 1, 2 => |*p| p.* = 3,
//   ref: comptime type_mismatch.zig:30:10
// type_mismatch.zig:34:55: error[bad-init]: missing tuple field with index 2
//   | var t: struct { u8, comptime u8 = 3, u8, u16 } = .{n};
//   note type_mismatch.zig:34:55: missing tuple field with index 3
//   ref: comptime type_mismatch.zig:40:10
// 4 errors
