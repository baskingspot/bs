// Locals are at 32-bit offsets in the frame. Neither fits: three that are
// under 2 GiB each, and one that is not.
noinline fn use(p: [*]u8) void {
    p[0] = 1;
}

fn three() void {
    var a: [1 << 30]u8 = undefined;
    var b: [1 << 30]u8 = undefined;
    var c: [1 << 30]u8 = undefined;
    use(&a);
    use(&b);
    use(&c);
}

fn one() void {
    var a: [3 << 30]u8 = undefined;
    use(&a);
}

pub fn main() void {
    three();
    one();
}

// error
// bs-only: upstream reserves the frame, which no stack holds
// locals_over_2gib.zig:7:1: error[unsupported]: bs codegen: a function with more than 2 GiB of locals
//   | fn three() void {
// locals_over_2gib.zig:17:5: error[bad-type]: type '[3221225472]u8' too big to fit into stack frame
//   | var a: [3 << 30]u8 = undefined;
//   ref: main locals_over_2gib.zig:23:8 (+3 std frames)
// 2 errors
