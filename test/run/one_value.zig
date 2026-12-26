//! exit: 0
//! A value of a type with one possible value is comptime-known wherever it
//! comes from, although what computes it runs: here `Tag`'s one tag names a
//! field (Cubyz: `@field(x, @tagName(capability))`).
const rt = @import("rt.zig");
pub const panic = rt.panic;

pub export fn _start() callconv(.naked) noreturn {
    asm volatile ("call %[main:P]"
        :
        : [main] "X" (&main),
    );
}

const Tag = enum { count };
var state: struct { count: u32 = 0 } = .{};
var yes = true;
var tags: [2]Tag = .{ .count, .count };

/// Counts its calls, to show that they are kept.
fn optional(b: bool) ?Tag {
    state.count += 1;
    return if (b) .count else null;
}
fn failing(b: bool) error{No}!Tag {
    state.count += 1;
    return if (b) .count else error.No;
}
fn add(comptime tag: Tag) void {
    @field(state, @tagName(tag)) += 100;
}

fn run() !void {
    if (optional(yes)) |tag| add(tag);
    if (optional(!yes)) |tag| add(tag);
    const unwrapped = optional(yes).?;
    add(unwrapped);
    const tried = try failing(yes);
    add(tried);
    if (failing(!yes)) |tag| add(tag) else |_| {}
    const chosen: Tag = blk: {
        if (yes) break :blk .count;
        state.count += 1000;
        break :blk .count;
    };
    add(chosen);
    const slice: []Tag = &tags;
    for (slice) |tag| add(tag);
}

fn main() callconv(.c) noreturn {
    run() catch rt.exit(1);
    if (state.count != 605) rt.exit(2);
    rt.exit(0);
}
