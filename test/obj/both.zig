// lib.zig and tls.zig as one object, for bs2's programs (build.zig,
// `addPrograms`).
// std's default panic handler would be most of its compile time.
pub const panic = @import("std").debug.no_panic;

comptime {
    _ = @import("lib.zig");
    _ = @import("tls.zig");
}
