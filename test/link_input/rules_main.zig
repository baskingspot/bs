//! exit: 0
//! link: rules.S
//! stderr: "ctors 2, set { 1, 2, 4, 0, 30 }, unique true, common 0 0\n"
//! How the link combines what objects share: rules.S says what each has.
const std = @import("std");
extern fn rules_first() void;
extern fn rules_second() void;
extern fn rules_unique1() *c_int;
extern fn rules_unique2() *c_int;
extern var rules_ctors: c_int;
extern const rules_common1: c_int;
extern const rules_common2: c_int;
extern const __start_rules_set: [1]c_int;
extern const __stop_rules_set: c_int;

pub fn main() void {
    rules_first();
    rules_second();
    const start: [*]const c_int = &__start_rules_set;
    const n = @divExact(@intFromPtr(&__stop_rules_set) - @intFromPtr(start), @sizeOf(c_int));
    std.debug.print("ctors {d}, set {any}, unique {}, common {d} {d}\n", .{ rules_ctors, start[0..n], rules_unique1() == rules_unique2(), rules_common1, rules_common2 });
}
