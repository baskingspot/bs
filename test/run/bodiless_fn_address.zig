//! exit: 0
//! The address of an inline or generic function compiles no body: the
//! function's errors are those of its calls (Cubyz: `_ = &@field(T, decl)`
//! for each declaration), and a pointer variable holds an undefined address.
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

const Lod = enum(u5) {
    a,
    b,
    c,
    /// Only for a comptime-known `self`: a run-time shift of `1` has no type.
    inline fn size(self: Lod) u31 {
        return 1 << @backingInt(self);
    }
};
fn generic(x: anytype) @TypeOf(x) {
    return x;
}
const Holder = struct { size: *const @TypeOf(Lod.size), n: u32 };
var holder: Holder = .{ .size = &Lod.size, .n = 5 };

fn main() callconv(.c) noreturn {
    inline for (@typeInfo(Lod).@"enum".decl_names) |name| _ = &@field(Lod, name);
    _ = &Lod.size;
    var inline_ptr = &Lod.size;
    var generic_ptr = &generic;
    if (@intFromPtr(inline_ptr) == 0 or @intFromPtr(generic_ptr) == 0) rt.exit(1);
    _ = .{ &inline_ptr, &generic_ptr };
    holder.n += 1;
    if (holder.n != 6) rt.exit(2);
    const known: Holder = .{ .size = &Lod.size, .n = 0 };
    if (known.size(.c) != 4) rt.exit(3);
    rt.exit(0);
}
