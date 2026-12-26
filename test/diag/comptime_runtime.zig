var cond = true;

fn branch() u32 {
    const x = if (cond) 1 else 2;
    return x;
}

fn loop() void {
    comptime var i = 0;
    while (i < 3) : (i += 1) {}
}

const S = struct { T: type, n: u32 };

fn init(n: u32) void {
    const s: S = .{ .T = u8, .n = n };
    _ = s;
}

fn everyProng() void {
    comptime switch (cond) {
        true, false => {},
    };
}

fn switchLoop() void {
    sw: switch (@as(comptime_int, 3)) {
        0 => {},
        else => |x| continue :sw x - 1,
    }
}

pub fn main() void {
    everyProng();
    switchLoop();
    _ = branch();
    loop();
    init(1);
}

const D = struct {
    a: u32,
    var state: D = .{ .a = 1 };
};

export fn declLiteral() u32 {
    const d: D = .state;
    return d.a;
}

// error
// comptime_runtime.zig:4:15: error[comptime-only]: value with comptime-only type 'comptime_int' depends on runtime control flow
//   | const x = if (cond) 1 else 2;
//   note comptime_runtime.zig:4:19: runtime control flow here
//   ref: main comptime_runtime.zig:36:15 (+3 std frames)
// comptime_runtime.zig:10:24: error[comptime-var-escape]: cannot store to comptime variable in non-inline loop
//   | while (i < 3) : (i += 1) {}
//   note comptime_runtime.zig:10:5: non-inline loop here
//   ref: main comptime_runtime.zig:37:9 (+3 std frames)
// comptime_runtime.zig:16:35: error[comptime-required]: unable to resolve comptime value
//   | const s: S = .{ .T = u8, .n = n };
//   note comptime_runtime.zig:16:35: value stored to a comptime variable must be comptime-known
//   ref: main comptime_runtime.zig:38:9 (+3 std frames)
// comptime_runtime.zig:21:22: error[comptime-required]: unable to resolve comptime value
//   | comptime switch (cond) {
//   note comptime_runtime.zig:21:22: 'comptime' keyword forces comptime evaluation
//   ref: main comptime_runtime.zig:34:15 (+3 std frames)
// comptime_runtime.zig:27:17: error[comptime-only]: operand of switch loop has comptime-only type 'comptime_int'
//   | sw: switch (@as(comptime_int, 3)) {
//   note comptime_runtime.zig:27:17: switch loops are evaluated at runtime outside of comptime scopes
//   ref: main comptime_runtime.zig:35:15 (+3 std frames)
// comptime_runtime.zig:47:19: error[comptime-required]: decl literal must be comptime-known
//   | const d: D = .state;
// 6 errors
