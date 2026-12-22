//! Keep the reduced cases on the ordinary edit loop. Only the full sweep
//! needs the upstream oracle, source files and JSON transport.

const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;

const Family = @import("program_cases.zig").Family;
const check = @import("program_check.zig");
const File = @import("ProgramFamily.zig").File;
const tests = @import("tests.zig");

fn regression(comptime family: Family, comptime mask: usize) !void {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var arena = std.heap.ArenaAllocator.init(heap.allocator());
    defer arena.deinit();
    const program = try family.render(arena.allocator(), mask);
    errdefer print("replay with -Dcase={t}-{d}\n", .{ family, mask });
    if (try check.run(heap.allocator(), program, .propagate)) |mismatch| {
        print("{any}\n", .{mismatch});
        return error.ProgramMismatch;
    }
}

// Shapes outside a family's feature matrix still run through the same check.
fn written(files: []const File, expected: u8) !void {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    if (try check.run(heap.allocator(), .{ .files = files, .expected = expected }, .propagate)) |mismatch| {
        print("{any}\n", .{mismatch});
        return error.ProgramMismatch;
    }
}

test "generated reflection recognizes a returned function" {
    try regression(.returned, 0);
}

test "generated singleton resolves an imported field type" {
    try regression(.singleton, 1);
}

test "generated nullable union preserves error, absent and present states" {
    try regression(.failure, 3);
    try regression(.absent, 3);
    try regression(.present, 3);
}

test "generated error switch ignores impossible single and grouped labels" {
    try regression(.recovery, 1);
    try regression(.recovery, 2);
}

test "generated pop keeps the outer optional of a nullable pointer" {
    try regression(.pop, 2);
}

test "generated bucket can be filled locally and copied before mutation" {
    try regression(.bucket, 34);
    try regression(.bucket, 66);
}

test "generated cleanup unwinds block and loop error defers in order" {
    try regression(.cleanup, 1);
    try regression(.cleanup, 2);
}

test "generated optional transfer snapshots a global before the source changes" {
    try regression(.saved, 1);
}

test "generated nested reflection selects the inner switch prong" {
    try regression(.reflected, 10);
}

test "generated destructuring passes a record from a plain or optional tuple by value" {
    try regression(.destructure, 0);
    try regression(.destructure, 1);
}

test "generated slice guards preserve the enclosing field type" {
    try regression(.guarded, 4);
    try regression(.guarded, 5);
}

test "generated switch breaks join only live values and widen signed peers" {
    try regression(.join, 0);
    try regression(.join, 8);
    try regression(.join, 14);
}

test "generated retry preserves the last successful optional payload" {
    try regression(.retry, 4);
    try regression(.retry, 7);
}

test "generated nested slices reflect the row type through a factory" {
    try regression(.rows, 0);
    try regression(.rows, 1);
}

test "generated callback results refer to the original local or imported field" {
    try regression(.accessor, 0);
    try regression(.accessor, 15);
}

test "generated optional pointer names the global's factory specialization" {
    try regression(.flag, 1);
}

test "generated const parent still permits mutation through a child pointer" {
    try regression(.child, 3);
}

test "generated nested optional enum preserves neighboring fields" {
    try regression(.offset, 13);
}

test "generated callbacks keep slice arguments and results across error set coercions" {
    try regression(.widen, 1);
    try regression(.widen, 2);
}

test "generated generic callback specializes its fallible result at the call" {
    try regression(.specialize, 1);
    try regression(.specialize, 15);
}

test "generated opaque cursor exposes its declaring namespace" {
    try regression(.cursor, 1);
}

test "generated recursive decoder shares a runtime specialization" {
    try regression(.descend, 3);
}

test "generated imported defaults resolve calls and concatenations in both result locations" {
    try regression(.defaults, 1);
    try regression(.defaults, 2);
    try regression(.defaults, 9);
    try regression(.defaults, 10);
}

test "generated recursive decoders distinguish rows from elements in either order" {
    try regression(.levels, 3);
    try regression(.levels, 6);
    try regression(.levels, 7);
}

test "generated array pointer accesses preserve adjacent string descriptors" {
    try regression(.descriptors, 1);
    try regression(.descriptors, 2);
}

test "generated string rows retain computed and imported literal bytes" {
    try regression(.paths, 1);
    try regression(.paths, 2);
    try regression(.paths, 10);
}

test "generated slice defaults borrow the original mutable global buffer" {
    try regression(.buffer, 1);
    try regression(.buffer, 3);
    try regression(.buffer, 9);
    try regression(.buffer, 11);
}

test "generated duration defaults preserve both halves of a signed field" {
    try regression(.duration, 0);
    try regression(.duration, 3);
    try regression(.duration, 5);
    try regression(.duration, 15);
}

test "generated globals copy singleton fields into independent writable storage" {
    try regression(.state, 0);
    try regression(.state, 9);
    try regression(.state, 10);
    try regression(.state, 15);
}

test "generated counters select the widths of both captured field aliases" {
    try regression(.counter, 0);
    try regression(.counter, 15);
}

test "generated enum fills respect declared tags in local and global records" {
    try regression(.parents, 0);
    try regression(.parents, 7);
}

test "generated packed array fills infer the destination type" {
    try regression(.fill, 1);
}

test "generated packed array fills work on global storage" {
    try regression(.fill, 4);
    try regression(.fill, 15);
}

test "generated packed array subranges leave earlier elements unchanged" {
    try regression(.fill, 8);
}

test "generated global variants can switch tags without a payload" {
    try regression(.variant, 1);
    try regression(.variant, 15);
}

test "generated record recovery joins a literal or call and forwards other errors" {
    try regression(.recover, 0);
    try regression(.recover, 8);
    try regression(.recover, 4);
    try regression(.recover, 15);
}

test "generated catch excludes noreturn calls but keeps record-returning methods" {
    try regression(.fatal, 1);
    try regression(.fatal, 2);
    try regression(.fatal, 7);
    try regression(.fatal, 15);
}

test "generated many pointers write the selected optional lane and its tag" {
    try regression(.many, 0);
    try regression(.many, 15);
}

test "generated optional field pointers address a local or an array element" {
    try regression(.lane, 0);
    try regression(.lane, 11);
    try regression(.lane, 14);
    try regression(.lane, 15);
}

test "generated qualified extern unions allow the first field store" {
    try regression(.cell, 0);
    try regression(.cell, 15);
}

test "generated pointer captures evaluate fallible switch subjects once" {
    try regression(.fetched, 1);
    try regression(.fetched, 3);
    try regression(.fetched, 7);
    try regression(.fetched, 11);
}

test "generated optional fills respect slice and array pointer boundaries" {
    try regression(.bulk, 0);
    try regression(.bulk, 10);
    try regression(.bulk, 16);
    try regression(.bulk, 24);
}

test "generated optional copies preserve undefined padding and null tags" {
    try regression(.bulk, 5);
    try regression(.bulk, 31);
}

test "generated frozen arrays distinguish present zero from null in record fields" {
    try regression(.frozen, 0);
    try regression(.frozen, 14);
    try regression(.frozen, 15);
}

test "generated region alignment belongs to the pointee, not its field" {
    try regression(.region, 0);
    try regression(.region, 13);
    try regression(.region, 15);
}

test "generated local views distinguish absent and empty slices of unions" {
    try regression(.view, 2);
    try regression(.view, 15);
}

test "generated local row pointers accept fallible union field initialization" {
    try regression(.converted, 1);
    try regression(.converted, 15);
}

test "generated nested conditionals peer null exits with narrow and wide scalars" {
    try regression(.peer, 0);
    try regression(.peer, 13);
}

test "generated switch arms preserve integer conversions of captured floats" {
    try regression(.amount, 0);
    try regression(.amount, 7);
    try regression(.amount, 15);
}

test "generated reflected factories capture both union and scalar arguments" {
    try regression(.captured, 0);
    try regression(.captured, 2);
    try regression(.captured, 15);
}

test "generated union assignment uses a cached pointer exactly once" {
    try regression(.waiting, 4);
    try regression(.waiting, 15);
}

test "generated nested defaults retain string storage across adjacent tag updates" {
    try regression(.project, 0);
    try regression(.project, 8);
    try regression(.project, 15);
}

test "generated optional slice captures preserve wide payloads and write through" {
    try regression(.slots, 0);
    try regression(.slots, 1);
    try regression(.slots, 5);
    try regression(.slots, 29);
}

test "generated conditional stores through optional pointers retain the destination type" {
    try regression(.replace, 0);
    try regression(.replace, 4);
    try regression(.replace, 8);
    try regression(.replace, 15);
}

test "generated optional records keep pointers to nullable array elements" {
    try regression(.context, 0);
    try regression(.context, 1);
    try regression(.context, 4);
    try regression(.context, 15);
}

test "generated conditional records fill defaults on either edge" {
    try regression(.options, 0);
    try regression(.options, 2);
    try regression(.options, 7);
}

test "generated task slots preserve adjacent tags through payload writes" {
    try regression(.tasks, 0);
    try regression(.tasks, 4);
    try regression(.tasks, 15);
    try regression(.tasks, 31);
}

test "generated dispatch calls union methods that name their receiver with @This" {
    try regression(.dispatch, 1);
    try regression(.dispatch, 3);
}

test "generated dispatch reads a union after a direct payload update" {
    try regression(.dispatch, 5);
    try regression(.dispatch, 21);
}

test "generated dispatch follows a declaration alias to a file function" {
    try regression(.dispatch, 8);
    try regression(.dispatch, 15);
}

test "generated dispatch skips factory members that are not functions" {
    try regression(.dispatch, 24);
    try regression(.dispatch, 31);
}

test "dispatch follows chained, sibling and Self aliases across files" {
    try written(&.{
        .{ .path = "root.zig", .bytes =
        \\const Item = @import("item.zig").Item;
        \\fn hasFn(comptime T: type, comptime name: []const u8) bool {
        \\    if (!@hasDecl(T, name)) return false;
        \\    return @typeInfo(@TypeOf(@field(T, name))) == .@"fn";
        \\}
        \\fn call(v: anytype) u8 {
        \\    const T = @TypeOf(v);
        \\    if (hasFn(T, "data")) return 100;
        \\    if (!hasFn(T, "chained") or !hasFn(T, "sibling") or !hasFn(T, "made")) return 101;
        \\    return v.chained() + v.sibling() + v.made();
        \\}
        \\pub fn main() u8 { return call(Item{ .n = 10 }); }
        },
        .{ .path = "item.zig", .bytes =
        \\fn render(v: Item) u8 { return v.n + 1; }
        \\const again = render;
        \\fn Methods(comptime T: type) type {
        \\    return struct { pub fn draw(v: T) u8 { return v.n + 4; } };
        \\}
        \\const limit: u8 = 7;
        \\pub const Item = union(enum) {
        \\    absent,
        \\    n: u8,
        \\    const Self = @This();
        \\    pub const chained = again;
        \\    pub const sibling = hidden;
        \\    pub const made = Methods(Self).draw;
        \\    pub const data = limit;
        \\    fn hidden(v: Self) u8 { return v.n + 2; }
        \\};
        },
    }, 37);
}

test "union copies keep the payload written before them" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Item = union(enum) { absent, n: u8, pair: struct { x: u8, y: u8 } };
        \\const Row = struct { item: Item };
        \\fn update(c: bool) Item {
        \\    var v: Item = .{ .n = 1 };
        \\    if (c) v.n += 1;
        \\    return v;
        \\}
        \\pub fn main() u8 {
        \\    if (update(true).n != 2 or update(false).n != 1) return 1;
        \\    var v: Item = .{ .n = 1 };
        \\    const first = v;
        \\    v.n = 9;
        \\    const second = v;
        \\    const row: Row = .{ .item = v };
        \\    v.n = 50;
        \\    if (v.n == 50) v = .absent;
        \\    if (v != .absent) return 4;
        \\    v = .{ .n = 50 };
        \\    if (first.n != 1 or second.n != 9 or row.item.n != 9 or v.n != 50) return 2;
        \\    var p: Item = .{ .pair = .{ .x = 1, .y = 2 } };
        \\    p.pair.x = 9;
        \\    const copy = p;
        \\    p.pair.x = 50;
        \\    if (copy.pair.x != 9 or copy.pair.y != 2 or p.pair.x != 50) return 3;
        \\    return 42;
        \\}
    }}, 42);
}

test "a union payload update still checks the active field" {
    const program: []const File = &.{.{ .path = "root.zig", .bytes =
        \\const Item = union(enum) { m: u8, n: u8 };
        \\pub fn main() u8 {
        \\    var v: Item = .{ .m = 1 };
        \\    v.n = 5;
        \\    return v.n;
        \\}
    }};
    const mismatch = try check.run(std.testing.allocator, .{ .files = program, .expected = 5 }, .propagate);
    try std.testing.expectEqual(error.ReachedUnreachable, mismatch.?.trap);
}

test "generated union breaks snapshot the payload before cleanup and later writes" {
    try regression(.snapshot, 0);
    try regression(.snapshot, 1);
    try regression(.snapshot, 3);
    try regression(.snapshot, 15);
}

test "generated local sink methods keep the captured pointer and declaring scope" {
    try regression(.receiver, 1);
    try regression(.receiver, 16);
    try regression(.receiver, 31);
}

test "generated recursive calls follow literal children with explicit and inferred errors" {
    try regression(.recursive, 0);
    try regression(.recursive, 2);
    try regression(.recursive, 8);
    try regression(.recursive, 15);
    try regression(.recursive, 16);
    try regression(.recursive, 31);
}

test "generated optional factory fields retain their captured payload through an alias" {
    try regression(.wrapper, 1);
    try regression(.wrapper, 8);
    try regression(.wrapper, 17);
    try regression(.wrapper, 24);
    try regression(.wrapper, 31);
}

test "generated tag tables preserve enum and union identity on lookup and local copy" {
    try regression(.kinds, 0);
    try regression(.kinds, 1);
    try regression(.kinds, 4);
    try regression(.kinds, 6);
    try regression(.kinds, 31);
}

test "generated union field queries retain optional results across files" {
    try regression(.queried, 0);
    try regression(.queried, 9);
    try regression(.queried, 21);
    try regression(.queried, 24);
    try regression(.queried, 26);
    try regression(.queried, 31);
}

test "generated union array writes reach the original field through a pointer" {
    try regression(.children, 0);
    try regression(.children, 2);
    try regression(.children, 7);
    try regression(.children, 15);
}

test "generated tuple destructuring keeps a zero delimiter distinct from null" {
    try regression(.delimiter, 5);
    try regression(.delimiter, 31);
}

test "generated record switch results propagate errors alongside literal prongs" {
    try regression(.decode, 1);
    try regression(.decode, 15);
}

test "generated callback tables preserve the selected target and adapter captures" {
    try regression(.host, 0);
    try regression(.host, 15);
}

test "generated labeled switch prongs retain writes and break values" {
    try regression(.prong, 4);
    try regression(.prong, 8);
    try regression(.prong, 16);
    try regression(.prong, 28);
    try regression(.prong, 31);
}

test "generated comptime config reads and addresses skip the parent's storage" {
    try regression(.config, 0);
    try regression(.config, 2);
    try regression(.config, 32);
    try regression(.config, 34);
    try regression(.config, 63);
}

test "generated union selection returns only on the arm without a value" {
    try regression(.selection, 3);
    try regression(.selection, 16);
    try regression(.selection, 31);
}

test "generated slice growth updates the descriptor beside a copied record array" {
    try regression(.grow, 3);
    try regression(.grow, 31);
}

test "generated union arguments distinguish declared constants from tags" {
    try regression(.member, 1);
    try regression(.member, 19);
    try regression(.member, 30);
    try regression(.member, 31);
}

test "generated loop errors unwind only the taken path of a slice block" {
    try regression(.rollback, 5);
    try regression(.rollback, 6);
    try regression(.rollback, 15);
}

test "generated early match joins a search loop before the fallback return" {
    try regression(.resolve, 8);
    try regression(.resolve, 31);
}

test "generated union search retains the optional peer of a different arm" {
    try regression(.resolve, 32);
    try regression(.resolve, 40);
    try regression(.resolve, 63);
}

test "generated condition stores survive exhaustion but skip a short-circuited poll" {
    try regression(.condition, 0);
    try regression(.conjoined, 1);
    try regression(.alternative, 8);
}

test "generated condition fallbacks bypass both the assignment and the loop body" {
    try regression(.condition, 16);
    try regression(.alternative, 16);
    try regression(.conjoined, 31);
}

test "generated node indices accept runtime enum conversions through aliases" {
    try regression(.ordinal, 0);
    try regression(.ordinal, 19);
    try regression(.ordinal, 45);
}

test "generated maps retain the caller's pointer and slice types in a returned record" {
    try regression(.registry, 0);
    try regression(.registry, 17);
    try regression(.registry, 28);
    try regression(.registry, 63);
}

test "a managed map forwards a mutable record slice to its inner table" {
    try regression(.managed, 8);
    try regression(.managed, 60);
}

test "generated maps forward scalar pointers and aliases as values after a fixed key type" {
    try regression(.primitive, 1);
    try regression(.primitive, 4);
    try regression(.primitive, 8);
    try regression(.primitive, 63);
}

test "generated catch switches inspect a saved or explicitly coerced error union" {
    try regression(.routing, 2);
    try regression(.routing, 4);
    try regression(.routing, 6);
    try regression(.routing, 69);
}

test "generated catch fallback sees the original error after a narrower capture" {
    try regression(.routing, 112);
    try regression(.routing, 120);
    try regression(.routing, 127);
}

test "generated error arguments preserve a wide payload and the saved error name" {
    try regression(.packet, 1);
    try regression(.packet, 5);
    try regression(.packet, 9);
    try regression(.packet, 17);
}

test "a generated catch reads the error delivered alongside its argument" {
    try regression(.packet, 32);
    try regression(.packet, 63);
}

test "a generated loop recognizes errors assigned after its first read" {
    try regression(.pending, 0);
    try regression(.pending, 13);
    try regression(.pending, 31);
}

test "generated comparisons use a runtime error identity in either operand order" {
    try regression(.compared, 0);
    try regression(.compared, 54);
    try regression(.compared, 126);
}

test "a generated optional argument supplies the contextual record literal type" {
    try regression(.parcel, 0);
    try regression(.parcel, 14);
}

test "generated optional record aliases work as parameters and as type arguments" {
    try regression(.parcel, 32);
    try regression(.parcel, 33);
    try regression(.parcel, 110);
    try regression(.parcel, 119);
}

test "generated union variants preserve a factory's argument through qualified aliases" {
    try regression(.issue, 0);
    try regression(.issue, 3);
    try regression(.issue, 39);
    try regression(.issue, 63);
}

test "a pointer to an explicit union literal keeps its nominal type" {
    const program: []const File = &.{.{ .path = "root.zig", .bytes =
        \\const A = union(enum) { x: u8, y: u8 };
        \\const B = union(enum) { x: u8, y: u8 };
        \\fn read(b: *const B) u8 { return b.x; }
        \\pub fn main() u8 { return read(&A{ .x = 42 }); }
    }};
    try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 42 }, .propagate));
}

test "a comptime config pointer cannot become a runtime return value" {
    const program: []const File = &.{.{ .path = "root.zig", .bytes =
        \\const Options = struct { flag: bool, n: u32 = 311 };
        \\const defaults = Options{ .flag = true };
        \\const System = struct { comptime config: Options = defaults, code: u32 };
        \\fn get(system: System) *const Options { return &system.config; }
        \\pub fn main() u8 {
        \\    const options = get(.{ .code = 44 });
        \\    if (!options.flag or options.n != 311) return 1;
        \\    return 42;
        \\}
    }};
    try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 42 }, .propagate));
}

test "a comptime config default must name the declared record" {
    const program: []const File = &.{.{ .path = "root.zig", .bytes =
        \\const A = struct { n: u8 };
        \\const B = struct { n: u8 };
        \\const options = B{ .n = 8 };
        \\const System = struct { comptime config: A = options, code: u8 };
        \\pub fn main() u8 {
        \\    const s = System{ .code = 2 };
        \\    return s.config.n;
        \\}
    }};
    try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 8 }, .propagate));
}

test "generated union array writes still check the active field" {
    const program: []const File = &.{.{ .path = "root.zig", .bytes =
        \\const Nodes = union(enum) { data: [3]u32, empty };
        \\fn set(nodes: *Nodes) void { nodes.data[1] = 42; }
        \\pub fn main() u8 {
        \\    var nodes: Nodes = .empty;
        \\    set(&nodes);
        \\    return 0;
        \\}
    }};
    const mismatch = try check.run(std.testing.allocator, .{ .files = program, .expected = 0 }, .propagate);
    try std.testing.expectEqual(error.ReachedUnreachable, mismatch.?.trap);
}

test "a computed tag table cannot change enum type at the declaration" {
    const program: []const File = &.{.{ .path = "root.zig", .bytes =
        \\const A = enum { a, b };
        \\const B = enum { a, b };
        \\const kinds: [2]B = blk: {
        \\    var t: [2]A = undefined;
        \\    t[0] = .a;
        \\    t[1] = .b;
        \\    break :blk t;
        \\};
        \\pub fn main() u8 { return @backingInt(kinds[0]); }
    }};
    try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 0 }, .propagate));
}

test "an empty captured child slice still names its original union" {
    const program: []const File = &.{.{ .path = "root.zig", .bytes =
        \\const A = union(enum) { children: []const @This(), leaf };
        \\const B = union(enum) { children: []const @This(), leaf };
        \\pub fn main() u8 {
        \\    const tree = A{ .children = &[0]A{} };
        \\    switch (tree) {
        \\        .children => |items| {
        \\            const other = B{ .children = items };
        \\            return @intCast(other.children.len);
        \\        },
        \\        .leaf => return 1,
        \\    }
        \\}
    }};
    try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 0 }, .propagate));
}
