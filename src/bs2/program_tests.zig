//! Keep the reduced cases on the ordinary edit loop. Only the full sweep
//! needs the upstream oracle, source files and JSON transport.

const std = @import("std");
const assert = std.debug.assert;
const print = std.debug.print;

const Family = @import("program_cases.zig").Family;
const check = @import("program_check.zig");
const File = @import("ProgramFamily.zig").File;
const Session = @import("Session.zig");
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

test "a generated callback constant accepts an inline prototype with or without an optional" {
    try regression(.reply, 16);
    try regression(.reply, 17);
}

test "a generated callback returns a record whose default slice needs the declaring file" {
    try regression(.reply, 64);
    try regression(.reply, 87);
}

test "callback constants keep the identity of records with identical defaults" {
    const program: []const File = &.{.{ .path = "root.zig", .bytes =
        \\const A = struct { scratch: []const u16 = &.{}, n: u8 };
        \\const B = struct { scratch: []const u16 = &.{}, n: u8 };
        \\fn make() A { return .{ .n = 42 }; }
        \\const cb: ?*const fn () A = &make;
        \\fn use(f: ?*const fn () B) u8 { const g = f orelse return 1; return g().n; }
        \\pub fn main() u8 { return use(cb); }
    }};
    try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 42 }, .propagate));
}

test "a generated tag literal supplies a const union pointer" {
    try regression(.addressed, 0);
    try regression(.addressed, 1);
    try regression(.addressed, 20);
    try regression(.addressed, 37);
}

test "generated union literals share one address outside the frame naming them" {
    try regression(.addressed, 2);
    try regression(.addressed, 10);
    try regression(.addressed, 63);
}

test "a generated union field switch supplies an optional pointer" {
    try regression(.unwrapped, 0);
    try regression(.unwrapped, 3);
    try regression(.unwrapped, 25);
    try regression(.unwrapped, 32);
    try regression(.unwrapped, 127);
}

test "a generated literal union selects its optional pointer prong" {
    try regression(.unwrapped, 128);
    try regression(.unwrapped, 164);
    try regression(.unwrapped, 255);
}

test "generated comptime calls specialize on the current row's slice" {
    try regression(.columns, 0);
    try regression(.columns, 7);
    try regression(.columns, 32);
    try regression(.columns, 63);
}

test "a nested comptime call can read the copy of a format fragment" {
    try regression(.fragment, 1);
    try regression(.fragment, 21);
    try regression(.fragment, 31);
}

test "generated fallible lookups distinguish missing and invalid nodes" {
    try regression(.lookup, 0);
    try regression(.lookup, 1);
    try regression(.lookup, 2);
    try regression(.lookup, 8);
}

test "generated fallible lookups keep the status of a bound switch" {
    try regression(.lookup, 4);
    try regression(.lookup, 5);
    try regression(.lookup, 61);
}

test "fallible lookups check pointer qualifiers and the error set at each arm" {
    const prefix =
        \\const Node = struct { n: u8 };
        \\fn lookup(n: *const Node) error{Bad}!?*Node {
        \\    const value: error{Bad}!?*Node = switch (n.n) {
        \\
    ;
    const suffix =
        \\        else => null,
        \\    };
        \\    return value;
        \\}
        \\pub fn main() u8 { const n: Node = .{ .n = 1 }; _ = lookup(&n) catch return 1; return 42; }
    ;
    inline for (.{ "1 => n,", "1 => error.Other," }) |arm| {
        const program: []const File = &.{.{ .path = "root.zig", .bytes = prefix ++ arm ++ suffix }};
        try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 42 }, .propagate));
    }
}

test "a pointer to a coerced tag literal keeps its nominal type" {
    const program: []const File = &.{.{ .path = "root.zig", .bytes =
        \\const A = union(enum) { c, x: u8 };
        \\const B = union(enum) { c, x: u8 };
        \\fn read(b: *const B) u8 { return if (b.* == .c) 42 else 1; }
        \\pub fn main() u8 { return read(&@as(A, .c)); }
    }};
    try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 42 }, .propagate));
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

test "generated comptime tuple arguments narrow after forwarding" {
    try regression(.arguments, 1);
    try regression(.arguments, 65);
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn target(x: u32) u8 { return @intCast(x); }
        \\fn call(args: anytype) u8 { return @call(.auto, target, args); }
        \\pub fn main() u8 { return call(.{@as(u128, 40)}) + call(.{@as(u64, 2)}); }
    }}, 42);
}

test "a forwarded tuple keeps runtime arguments and oversized constants strict" {
    const prefix =
        \\fn target(x: u32) u8 { return @truncate(x); }
        \\fn call(args: anytype) u8 { return @call(.auto, target, args); }
        \\
    ;
    try std.testing.expectError(error.NarrowingReturn, check.run(std.testing.allocator, .{ .files = &.{.{ .path = "root.zig", .bytes = prefix ++
        \\fn value() u64 { return 42; }
        \\pub fn main() u8 { return call(.{value()}); }
    }}, .expected = 42 }, .propagate));
    try std.testing.expectError(error.ArgumentOutOfRange, check.run(std.testing.allocator, .{ .files = &.{.{ .path = "root.zig", .bytes = prefix ++
        \\pub fn main() u8 { return call(.{@as(u64, 1 << 32)}); }
    }}, .expected = 0 }, .propagate));
}

test "generated receiver values join a forwarded tuple inside a switch" {
    try regression(.arguments, 4);
}

test "generated constants reflect and call their function pointer" {
    try regression(.arguments, 16);
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const H = struct {
        \\    n: u8,
        \\    fn add(h: *H, k: u8) u8 { return h.n + k; }
        \\    pub const run: *const fn (*H, u8) u8 = &add;
        \\};
        \\fn double(k: u8) u8 { return k * 2; }
        \\const direct = &double;
        \\pub fn main() u8 {
        \\    var h: H = .{ .n = 5 };
        \\    return direct(16) + H.run(&h, 5);
        \\}
    }}, 42);
}

test "a type switch selects reflected record and scalar pointers" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const H = struct {
        \\    n: u32,
        \\    fn impl(h: *H, out: *const u32) void { h.n = out.*; }
        \\    pub const run = &impl;
        \\};
        \\fn pick(comptime T: type) u8 {
        \\    return switch (T) {
        \\        H => 1,
        \\        *const H => 2,
        \\        *H => 3,
        \\        *u32 => 4,
        \\        *const u32 => 5,
        \\        ?*u32 => 6,
        \\        else => 9,
        \\    };
        \\}
        \\pub fn main() u8 {
        \\    const types = @typeInfo(@typeInfo(@TypeOf(H.run)).pointer.child).@"fn".param_types;
        \\    if (pick(types[0].?) != 3) return 1;
        \\    if (pick(types[1].?) != 5) return 2;
        \\    if (pick(*u32) != 4 or pick(?*u32) != 6) return 3;
        \\    if (pick(*i32) != 9 or pick(*volatile u32) != 9) return 4;
        \\    return 42;
        \\}
    }}, 42);
}

test "generated computed anyerror results keep their failure" {
    try regression(.results, 8);
    try regression(.results, 40);
}

test "generated computed error unions carry every payload kind" {
    // Tag, union, open record, array, receiver, scalar pointer and optional.
    inline for (.{ 1, 2, 11, 4, 5, 6, 7 }) |mask| try regression(.results, mask);
    // Pointers whose payload type belongs to the reflected signature.
    inline for (.{ 21, 22, 23 }) |mask| try regression(.results, mask);
}

test "a type switch returns forwarded pointers and arrays as error unions" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const H = struct { n: u8 };
        \\fn self(h: *H) *H { return h; }
        \\fn maybe(h: *H) ?*H { return h; }
        \\fn bytes(h: *H) [2]u8 { return .{ h.n, 2 }; }
        \\fn Result(comptime f: anytype) type { return error{}!@typeInfo(@TypeOf(f)).@"fn".return_type.?; }
        \\fn call(comptime f: anytype, ptr: anytype) Result(f) {
        \\    return switch (@TypeOf(ptr)) {
        \\        *H => @call(.auto, f, .{ptr}),
        \\        else => comptime unreachable,
        \\    };
        \\}
        \\pub fn main() u8 {
        \\    var h: H = .{ .n = 14 };
        \\    const a = call(self, &h) catch return 1;
        \\    const b = call(maybe, &h) catch return 2;
        \\    const c = call(bytes, &h) catch return 3;
        \\    return a.n + b.?.n + c[0];
        \\}
    }}, 42);
}

test "edits to a forwarded constant or function pointer reach the reflected call" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\const H = struct {
        \\    fn once(x: u32) u32 { return x; }
        \\    fn twice(x: u32) u32 { return x * 2; }
        \\    const run = &
    ;
    const middle =
        \\;
        \\};
        \\fn call(args: anytype) u32 { return @call(.auto, @field(H, "run"), args); }
        \\export fn start() u32 { return call(.{@as(u64,
    ;
    try tests.checkSource(&s, head ++ "once" ++ middle ++ " 5)}); }", "start", 5);
    try tests.checkSource(&s, head ++ "twice" ++ middle ++ " 5)}); }", "start", 10);
    try tests.checkSource(&s, head ++ "twice" ++ middle ++ " 7)}); }", "start", 14);
    try std.testing.expectError(error.ArgumentOutOfRange, s.begin(head ++ "twice" ++ middle ++ " 1 << 32)}); }", "start"));
    try tests.checkSource(&s, head ++ "once" ++ middle ++ " 7)}); }", "start", 7);
}

test "generated enum tag aliases agree in signatures, conversions and type comparisons" {
    try regression(.backing, 0);
    try regression(.backing, 9);
    try regression(.backing, 32);
    try regression(.backing, 62);
}

test "a reflected tag alias follows edits to its enum's backing integer" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\const Tag = @typeInfo(E).@"enum".tag_type;
        \\fn decode(x: Tag) E { return @fromBackingInt(x); }
        \\export fn start() u8 {
        \\    if (decode(1) != .b) return 0;
        \\    return @bitSizeOf(Tag);
        \\}
    ;
    try tests.checkSource(&s, "const E = enum { a, b, c };\n" ++ body, "start", 2);
    try tests.checkSource(&s, "const E = enum(u12) { a, b, c };\n" ++ body, "start", 12);
    try tests.checkSource(&s, "const E = enum(i8) { a, b, c };\n" ++ body, "start", 8);
}

test "generated optional record defaults preserve updates and reset through a pointer" {
    try regression(.accumulator, 8);
    try regression(.accumulator, 10);
    try regression(.accumulator, 63);
}

test "optional record defaults check fields even when overridden and follow edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\const P = struct { a: [2]u8, n: u8 = 3 };
        \\const Other = struct { a: [2]u8, n: u8 = 3 };
        \\const State = struct { p: ?P =
    ;
    const body =
        \\};
        \\export fn start() u8 {
        \\    const skip: State = .{ .p = null };
        \\    if (skip.p != null) return 1;
        \\    const value: State = .{};
        \\    return value.p.?.a[1] + value.p.?.n;
        \\}
    ;
    const override = " }; export fn start() u8 { const s: State = .{ .p = null }; return @intFromBool(s.p == null); }";
    try tests.checkSource(&s, head ++ ".{ .a = .{ 5, 39 } }" ++ body, "start", 42);
    try tests.checkSource(&s, head ++ "P{ .a = .{ 5, 6 } }" ++ body, "start", 9);
    try std.testing.expectError(error.TypeMismatch, s.begin(head ++ "Other{ .a = .{ 5, 6 } }" ++ override, "start"));
    try std.testing.expectError(error.ArrayLengthMismatch, s.begin(head ++ ".{ .a = .{ 5 } }" ++ override, "start"));
    try std.testing.expectError(error.MissingMember, s.begin(head ++ ".{ .n = 7 }" ++ override, "start"));
    try tests.checkSource(&s, head ++ ".{ .a = .{ 5, 16 } }" ++ body, "start", 19);
}
