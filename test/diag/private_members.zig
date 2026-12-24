// Another file's declarations that are not `pub` are out of reach however
// they are named: a method, one through a pointer, an address, a store and
// a declaration literal, as in upstream.
const Pcg = @import("std").Random.Pcg;

fn method() void {
    var r: Pcg = .init(0);
    _ = r.next();
}

fn throughPointer(r: *Pcg) void {
    r.seed(1);
}

fn address() void {
    _ = &Pcg.default_multiplier;
}

fn store() void {
    Pcg.default_multiplier = 1;
}

fn literal() Pcg {
    return .next(undefined);
}

pub fn main() void {
    var r: Pcg = .init(0);
    method();
    throughPointer(&r);
    address();
    store();
    _ = literal();
}

// error
// private_members.zig:8:10: error[not-pub]: 'next' is not marked 'pub'
//   | _ = r.next();
//   note std/Random/Pcg.zig:27:1: declared here: fn next(self: *Pcg) u32 {
//   ref: main private_members.zig:29:11 (+3 std frames)
// private_members.zig:12:6: error[not-pub]: 'seed' is not marked 'pub'
//   | r.seed(1);
//   note std/Random/Pcg.zig:37:1: declared here: fn seed(self: *Pcg, init_s: u64) void {
//   ref: main private_members.zig:30:19 (+3 std frames)
// private_members.zig:16:13: error[not-pub]: 'default_multiplier' is not marked 'pub'
//   | _ = &Pcg.default_multiplier;
//   note std/Random/Pcg.zig:8:1: declared here: const default_multiplier = 6364136223846793005;
//   ref: main private_members.zig:31:12 (+3 std frames)
// private_members.zig:20:8: error[not-pub]: 'default_multiplier' is not marked 'pub'
//   | Pcg.default_multiplier = 1;
//   note std/Random/Pcg.zig:8:1: declared here: const default_multiplier = 6364136223846793005;
//   ref: main private_members.zig:32:10 (+3 std frames)
// private_members.zig:24:13: error[not-pub]: 'next' is not marked 'pub'
//   | return .next(undefined);
//   note std/Random/Pcg.zig:27:1: declared here: fn next(self: *Pcg) u32 {
//   ref: main private_members.zig:33:16 (+3 std frames)
// 5 errors
