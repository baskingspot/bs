//! exit: 0
//! stdout: "one\n"
//! rebuild-without: "    rt.print(\"one\");\n"
//! An edit of a file with a `suspend` block that nothing analyzes: std's
//! `Zir.findTrackable`, which matches the declarations of two versions,
//! panics at one.
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

fn main() callconv(.c) noreturn {
    rt.print("one");
    rt.print("\n");
    rt.exit(0);
}

fn unused() void {
    suspend {}
}
