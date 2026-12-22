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

test "a generated union pointer survives in a local or field after its setter returns" {
    try regression(.stored, 0);
    try regression(.stored, 20);
    try regression(.stored, 112);
    try regression(.stored, 1);
    try regression(.stored, 25);
    try regression(.stored, 101);
}

test "a generated union pointer global follows its initializer and later stores" {
    try regression(.stored, 2);
    try regression(.stored, 22);
    try regression(.stored, 58);
    try regression(.stored, 94);
}

test "a generated union pointer constant keeps one address" {
    try regression(.stored, 3);
    try regression(.stored, 31);
    try regression(.stored, 35);
    try regression(.stored, 71);
    try regression(.stored, 127);
}

test "stored union pointers reject a union with the same members" {
    const unions = "const A = union(enum) { c, x: u8 };\nconst B = union(enum) { c, x: u8 };\nconst a: A = .c;\nfn read(b: *const B) u8 { return if (b.* == .c) 42 else 1; }\n";
    const storage = [_][2][]const u8{
        .{ "pub fn main() u8 { const p: *const B = ", "; return read(p); }" },
        .{ "pub fn main() u8 { var p: *const B = &.c; p = ", "; return read(p); }" },
        .{ "const H = struct { p: *const B };\npub fn main() u8 { const h: H = .{ .p = ", " }; return read(h.p); }" },
        .{ "const H = struct { p: *const B = ", " };\npub fn main() u8 { const h: H = .{}; return read(h.p); }" },
        .{ "var p: *const B = ", ";\npub fn main() u8 { return read(p); }" },
        .{ "const p: *const B = ", ";\npub fn main() u8 { return read(p); }" },
    };
    inline for (storage) |s| inline for (.{ "&a", "&A{ .x = 1 }", "&@as(A, .c)" }) |value| {
        const program: []const File = &.{.{ .path = "root.zig", .bytes = unions ++ s[0] ++ value ++ s[1] }};
        errdefer print("{s}\n", .{program[0].bytes});
        try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 42 }, .propagate));
    };
}

test "only optional union pointer globals can start null" {
    const head = "const T = union(enum) { a, b: u32 };\nvar p: ";
    try written(&.{.{ .path = "root.zig", .bytes = head ++ "?*const T = null;\npub fn main() u8 { return if (p == null) 42 else 1; }" }}, 42);
    inline for (.{ "*const T = null;", "*T = &.a;" }) |bad| {
        const program: []const File = &.{.{ .path = "root.zig", .bytes = head ++ bad ++ "\npub fn main() u8 { return if (p.* == .a) 42 else 1; }" }};
        try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 42 }, .propagate));
    }
}

test "an overridden union pointer default is still checked" {
    const head =
        \\const Kind = union(enum) { num: u8, c, const eight: @This() = .{ .num = 8 }; };
        \\const Twin = union(enum) { num: u8, c };
        \\const twin: Twin = .c;
        \\fn read(k: *const Kind) u8 { return if (k.* == .num) k.num else 1; }
        \\const Holder = struct { k: *const Kind =
        \\
    ;
    const storage = [_][]const u8{
        "pub fn main() u8 { const h: Holder = .{ .k = &.{ .num = 42 } }; return read(h.k); }",
        "const h: Holder = .{ .k = &.{ .num = 42 } };\npub fn main() u8 { return read(h.k); }",
        "var h: Holder = .{ .k = &.{ .num = 42 } };\npub fn main() u8 { return read(h.k); }",
        "const Outer = struct { h: Holder };\nvar o: Outer = .{ .h = .{ .k = &.{ .num = 42 } } };\npub fn main() u8 { return read(o.h.k); }",
    };
    const defaults = [_]struct { []const u8, ?anyerror }{
        // The same program compiles when the unused default is valid.
        .{ "&.{ .num = 4 }", null },
        .{ "&.eight", null },
        .{ "&.{ .other = 4 }", error.MissingMember },
        .{ "&.other", error.MissingMember },
        .{ "&.{ .num = 300 }", error.OutOfRange },
        .{ "&Twin{ .num = 4 }", error.TypeMismatch },
        .{ "&twin", error.TypeMismatch },
    };
    inline for (storage) |use| inline for (defaults) |default| {
        const program: []const File = &.{.{ .path = "root.zig", .bytes = head ++ default[0] ++ " };\n" ++ use }};
        errdefer print("{s}\n", .{program[0].bytes});
        const result = check.run(std.testing.allocator, .{ .files = program, .expected = 42 }, .propagate);
        if (default[1]) |err| try std.testing.expectError(err, result) else try std.testing.expectEqual(null, try result);
    };
}

test "a union pointer constant read from a defaulted record keeps its target" {
    try regression(.shaped, 0);
    try regression(.shaped, 48);
    try regression(.shaped, 88);
}

test "each branch arm supplies a union pointer literal" {
    try regression(.shaped, 33);
    try regression(.shaped, 105);
    try regression(.shaped, 50);
    try regression(.shaped, 98);
}

test "a union pointer literal holds a record, array or union payload" {
    try regression(.shaped, 35);
    try regression(.shaped, 91);
    try regression(.shaped, 52);
    try regression(.shaped, 108);
    try regression(.shaped, 37);
    try regression(.shaped, 125);
}

test "an untagged union pointer takes a literal" {
    try regression(.shaped, 38);
    try regression(.shaped, 110);
    try regression(.shaped, 22);
    try regression(.shaped, 30);
}

test "an untyped alias of a union pointer constant keeps its type" {
    try regression(.shaped, 39);
    try regression(.shaped, 119);
    try regression(.shaped, 31);
}

test "each accepted union pointer shape checks its type and payload" {
    const head =
        \\const Pair = struct { a: u8, b: u8 };
        \\const Kind = union(enum) { num: u8, c, pair: Pair };
        \\const Twin = union(enum) { num: u8, c, pair: Pair };
        \\const Bare = union { num: u8, pair: Pair };
        \\const Other = union { num: u8, pair: Pair };
        \\const twin: Twin = .{ .num = 42 };
        \\const kind: Kind = .{ .num = 42 };
        \\const bare: Bare = .{ .num = 42 };
        \\const other: Other = .{ .num = 42 };
        \\const kinds: *const Kind = &kind;
        \\const twins: *const Twin = &twin;
        \\const kind_alias = kinds;
        \\const twin_alias = twins;
        \\var n: u8 = 1;
        \\fn read(k: *const Kind) u8 { return if (k.* == .pair) k.pair.a + k.pair.b else k.num; }
        \\
    ;
    const cases = [_][2][]const u8{
        .{ "var p: *const Kind = &.c;\npub fn main() u8 { p = if (n == 1) ", " else &.c; return read(p); }" },
        .{ "pub fn main() u8 { var p: *const Kind = &.c; p = switch (n) { 0 => &.c, else => ", " }; return read(p); }" },
        .{ "var p: *const Kind = ", ";\npub fn main() u8 { return read(p); }" },
        .{ "const H = struct { k: *const Kind = ", ", n: u8 = 1 };\nconst h: H = .{ .n = 2 };\npub fn main() u8 { return read(h.k); }" },
    };
    const values = [_]struct { []const u8, ?anyerror }{
        .{ "&.{ .pair = .{ .a = 40, .b = 2 } }", null },
        .{ "&kind", null },
        .{ "&twin", error.TypeMismatch },
        .{ "&Twin{ .num = 42 }", error.TypeMismatch },
        .{ "&.{ .pair = .{ .a = 40 } }", error.MissingMember },
        .{ "&.{ .pair = .{ .a = 40, .b = 300 } }", error.OutOfRange },
        .{ "&.{ .nope = 1 }", error.MissingMember },
    };
    inline for (cases) |c| inline for (values) |value| try expectRun(head ++ c[0] ++ value[0] ++ c[1], value[1]);
    try expectRun(head ++ "pub fn main() u8 { return read(kind_alias); }", null);
    try expectRun(head ++ "pub fn main() u8 { return read(twin_alias); }", error.TypeMismatch);
    try expectRun(head ++ "pub fn main() u8 { const p: *const Bare = &bare; return p.num; }", null);
    try expectRun(head ++ "pub fn main() u8 { const p: *const Bare = &other; return p.num; }", error.TypeMismatch);
}

fn expectRun(comptime source: [:0]const u8, expected: ?anyerror) !void {
    errdefer print("{s}\n", .{source});
    const result = check.run(std.testing.allocator, .{ .files = &.{.{ .path = "root.zig", .bytes = source }}, .expected = 42 }, .propagate);
    if (expected) |err| try std.testing.expectError(err, result) else try std.testing.expectEqual(null, try result);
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

test "generated switch values carry outer writes to the rest of the loop" {
    try regression(.carried, 1);
    try regression(.carried, 2);
    try regression(.carried, 69);
    try regression(.carried, 127);
}

test "generated loop tests keep the writes of an if arm or a catch" {
    // One mask per shape, alternating the condition and the width.
    try regression(.tested, 0);
    try regression(.tested, 5);
    try regression(.tested, 10);
    try regression(.tested, 15);
    try regression(.tested, 16);
    try regression(.tested, 21);
    try regression(.tested, 25);
    try regression(.tested, 29);
}

test "generated conditions return from the right operand of and and or" {
    // One mask per place, each with another result type.
    try regression(.operand, 0);
    try regression(.operand, 75);
    try regression(.operand, 150);
    try regression(.operand, 223);
    try regression(.operand, 290);
    try regression(.operand, 367);
    try regression(.operand, 435);
    try regression(.operand, 510);
}

test "generated conditions carry writes through a prong that leaves the loop" {
    try regression(.leaving, 4);
    try regression(.leaving, 8);
    try regression(.leaving, 21);
    try regression(.leaving, 22);
    try regression(.leaving, 33);
    try regression(.leaving, 34);
    try regression(.leaving, 127);
}

test "generated conditions leave with a loop's value or past its enclosing block" {
    try regression(.yielding, 0);
    try regression(.yielding, 6);
    try regression(.yielding, 11);
    try regression(.yielding, 12);
    try regression(.yielding, 37);
    try regression(.yielding, 127);
}

test "a prong's break supplies the loop's value, not the condition's" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Step = enum { idle, check, stop };
        \\fn run(steps: []const Step) u8 {
        \\    var total: u8 = 0;
        \\    var hits: u8 = 0;
        \\    const high = for (steps) |step| {
        \\        if (switch (step) {
        \\            .idle => false,
        \\            .check => total > 2,
        \\            .stop => break total > 9,
        \\        }) hits += 1;
        \\        total += 3;
        \\    } else true;
        \\    return total * 4 + hits * 2 + @intFromBool(high);
        \\}
        \\pub fn main() u8 {
        \\    return run(&.{ .check, .idle, .check, .stop, .check }) + run(&.{ .stop, .check }) * 3 + run(&.{ .check, .check }) * 5;
        \\}
    }}, 173);
}

test "an error recovery in a condition breaks with the loop's value" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn even(n: usize) error{ Odd, Last }!bool {
        \\    if (n % 2 == 1) return error.Odd;
        \\    if (n == 4) return error.Last;
        \\    return true;
        \\}
        \\fn run(from: usize, to: usize) u8 {
        \\    var sum: u8 = 0;
        \\    var hits: u8 = 0;
        \\    const last: u8 = for (from..to) |i| {
        \\        if (i > 0 and (even(i) catch |err| switch (err) {
        \\            error.Odd => arm: {
        \\                sum += 4;
        \\                break :arm sum > 4;
        \\            },
        \\            error.Last => break sum + 50,
        \\        })) hits += 1;
        \\        sum += 1;
        \\    } else 7;
        \\    return last * 2 + sum + hits;
        \\}
        \\pub fn main() u8 {
        \\    return run(0, 6) ^ run(1, 3) ^ run(3, 9);
        \\}
    }}, 237);
}

test "a condition leaves the block around a loop that also breaks" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn find(n: usize) ?u8 {
        \\    return if (n == 4) null else @intCast(n);
        \\}
        \\fn run(from: usize, last: u8) u8 {
        \\    var sum: u8 = 0;
        \\    out: {
        \\        for (from..7) |i| {
        \\            const big = look: {
        \\                const n = find(i) orelse {
        \\                    sum += 40;
        \\                    break :out;
        \\                };
        \\                if (n == last) break :look true;
        \\                sum += n;
        \\                break :look sum > 5;
        \\            };
        \\            if (big) break;
        \\            sum += 1;
        \\        }
        \\        sum += 100;
        \\    }
        \\    return sum;
        \\}
        \\pub fn main() u8 {
        \\    return run(0, 9) ^ (run(3, 9) *% 3) ^ (run(1, 2) *% 5) ^ (run(4, 0) *% 7);
        \\}
    }}, 15);
}

test "an orelse in a value block leaves or continues an outer loop" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn find(n: usize) ?u8 {
        \\    return if (n == 5) null else @intCast(n);
        \\}
        \\pub fn main() u8 {
        \\    var sum: u8 = 0;
        \\    var hits: u8 = 0;
        \\    rounds: for (0..3) |round| {
        \\        for (round..6) |i| {
        \\            if (i > 0 and look: {
        \\                sum += 3;
        \\                const n = find(i) orelse break :rounds;
        \\                break :look n > 1;
        \\            }) hits += 1;
        \\            const odd = look: {
        \\                const n = find(i + 1) orelse continue;
        \\                break :look n % 2 == 1;
        \\            };
        \\            if (odd) sum += 5;
        \\        }
        \\        sum += 20;
        \\    }
        \\    return sum * 2 + hits;
        \\}
    }}, 53);
}

test "an optional if in a value block continues its loop" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn find(n: usize) ?u8 {
        \\    return if (n == 2) null else @intCast(n);
        \\}
        \\pub fn main() u8 {
        \\    var sum: u8 = 0;
        \\    var hits: u8 = 0;
        \\    for (0..5) |i| {
        \\        if (look: {
        \\            sum += 3;
        \\            if (find(i)) |n| {
        \\                sum += n;
        \\            } else continue;
        \\            break :look sum % 2 == 0;
        \\        }) hits += 1;
        \\        sum += 10;
        \\    }
        \\    return sum * 2 + hits;
        \\}
    }}, 127);
}

test "an error recovery in a condition can leave an outer loop after a write" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn even(n: usize) error{ Odd, Last }!bool {
        \\    if (n == 1) return error.Odd;
        \\    if (n == 4) return error.Last;
        \\    return n % 2 == 0;
        \\}
        \\pub fn main() u8 {
        \\    var sum: u8 = 0;
        \\    var hits: u8 = 0;
        \\    rounds: for (0..3) |round| {
        \\        for (round..6) |i| {
        \\            if (even(i) catch |err| switch (err) {
        \\                error.Odd => arm: {
        \\                    sum += 7;
        \\                    break :arm round == 1;
        \\                },
        \\                error.Last => {
        \\                    sum += 20;
        \\                    if (round == 0) continue :rounds;
        \\                    break :rounds;
        \\                },
        \\            }) hits += 1;
        \\        }
        \\    }
        \\    return sum * 3 + hits;
        \\}
    }}, 166);
}

test "a recovery is the only write to a variable that its loop carries" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn read(n: usize) error{ Low, High }!u32 {
        \\    return if (n == 1) error.Low else if (n == 4) error.High else 1;
        \\}
        \\pub fn main() u8 {
        \\    var low: u32 = 0;
        \\    var sum: u32 = 0;
        \\    for (0..6) |i| {
        \\        const n: u32 = read(i) catch |err| switch (err) {
        \\            error.Low => arm: {
        \\                low += 6;
        \\                break :arm 3;
        \\            },
        \\            error.High => 1,
        \\        };
        \\        sum += n;
        \\    }
        \\    return @intCast(low * 10 + sum);
        \\}
    }}, 68);
}

test "a guard inside a condition's prong transfers past the innermost loop" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Op = union(enum) { skip, add: u32, stop };
        \\fn run(ops: []const Op, last: u32) u32 {
        \\    var sum: u32 = 0;
        \\    var hits: u32 = 0;
        \\    rounds: for (0..3) |round| {
        \\        for (ops, 0..) |op, i| {
        \\            if (i != 1 and switch (op) {
        \\                .skip => false,
        \\                .add => |n| arm: {
        \\                    sum += n;
        \\                    if (n == last) continue :rounds;
        \\                    break :arm sum % 2 == 0;
        \\                },
        \\                .stop => break :rounds,
        \\            }) hits += 1;
        \\            sum += 1;
        \\        }
        \\        sum += @intCast(round);
        \\    }
        \\    return sum * 2 + hits;
        \\}
        \\pub fn main() u8 {
        \\    const ops: []const Op = &.{ .{ .add = 2 }, .stop, .{ .add = 3 }, .{ .add = 4 }, .stop };
        \\    return @intCast(run(ops, 4) + run(ops, 9));
        \\}
    }}, 103);
}

test "an error recovery joins its writes with the success payload" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn read(n: usize) error{ Low, High }!u32 {
        \\    if (n == 1) return error.Low;
        \\    if (n == 3) return error.High;
        \\    return 4;
        \\}
        \\pub fn main() u8 {
        \\    var low: u32 = 0;
        \\    var high: u32 = 0;
        \\    var sum: u32 = 0;
        \\    for (0..5) |i| {
        \\        const n: u32 = read(i) catch |err| switch (err) {
        \\            error.Low => arm: {
        \\                low += 7;
        \\                break :arm 1;
        \\            },
        \\            error.High => arm: {
        \\                high += low + 3;
        \\                break :arm 2;
        \\            },
        \\        };
        \\        sum += n;
        \\    }
        \\    return @intCast(sum * 10 + low + high);
        \\}
    }}, 167);
}

test "a switch in a condition carries its writes into the next iteration" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Op = union(enum) { skip, add: u32 };
        \\fn run(ops: []const Op) u32 {
        \\    var sum: u32 = 0;
        \\    var hits: u32 = 0;
        \\    for (ops, 0..) |op, i| {
        \\        if (i != 1 and switch (op) {
        \\            .skip => false,
        \\            .add => |n| arm: {
        \\                sum += n;
        \\                break :arm sum > 5;
        \\            },
        \\        }) hits += 1;
        \\        while (switch (op) {
        \\            .skip => false,
        \\            .add => |n| arm: {
        \\                sum += 1;
        \\                break :arm sum < n * 3;
        \\            },
        \\        }) hits += 10;
        \\    }
        \\    return sum * 3 + hits;
        \\}
        \\pub fn main() u8 {
        \\    return @intCast(run(&.{ .{ .add = 3 }, .{ .add = 4 }, .skip, .{ .add = 5 } }));
        \\}
    }}, 125);
}

test "a value switch joins its writes beside a bare continue or break" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Op = union(enum) { skip, add: u32, stop };
        \\fn run(ops: []const Op, last: bool) u32 {
        \\    var sum: u32 = 0;
        \\    var count: u32 = 0;
        \\    for (ops) |op| {
        \\        const n: u32 = switch (op) {
        \\            .skip => continue,
        \\            .add => |n| arm: {
        \\                sum += n;
        \\                break :arm n + 1;
        \\            },
        \\            .stop => if (last) break else 9,
        \\        };
        \\        count += n;
        \\    }
        \\    return sum * 10 + count;
        \\}
        \\pub fn main() u8 {
        \\    const ops = [_]Op{ .{ .add = 2 }, .skip, .stop, .{ .add = 4 } };
        \\    return @intCast(run(&ops, false) + run(&ops, true));
        \\}
    }}, 100);
}

test "a value prong writes packed fields and nested scopes before widening its result" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Bits = packed struct(u16) { low: u8 = 0, high: u8 = 0 };
        \\const Op = union(enum) { skip, add: u32, pair: u8 };
        \\fn run(ops: []const Op) u32 {
        \\    var bits: Bits = .{};
        \\    var sum: u32 = 0;
        \\    for (ops) |op| {
        \\        const n = switch (op) {
        \\            .skip => @as(u8, 1),
        \\            .add => |n| arm: {
        \\                {
        \\                    bits.high += 2;
        \\                    sum += n;
        \\                }
        \\                break :arm n;
        \\            },
        \\            .pair => |n| arm: {
        \\                bits.low += n;
        \\                break :arm n;
        \\            },
        \\        };
        \\        sum += n;
        \\    }
        \\    return sum + bits.low + @as(u32, bits.high) * 16;
        \\}
        \\pub fn main() u8 {
        \\    return @intCast(run(&.{ .skip, .{ .add = 11 }, .{ .pair = 6 }, .{ .add = 3 } }));
        \\}
    }}, 105);
}

test "an early break passes over a later write in a typed argument" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Op = enum { skip, add };
        \\fn half(n: u32) u32 {
        \\    return n / 2;
        \\}
        \\fn run(ops: []const Op) u32 {
        \\    var sum: u32 = 0;
        \\    var total: u32 = 0;
        \\    for (ops, 0..) |op, i| {
        \\        total += half(switch (op) {
        \\            .skip => 6,
        \\            .add => arm: {
        \\                const n: u32 = @intCast(i);
        \\                if (n == 1) break :arm n + 20;
        \\                sum += n;
        \\                break :arm n * 4;
        \\            },
        \\        });
        \\    }
        \\    return total * 5 + sum;
        \\}
        \\pub fn main() u8 {
        \\    return @intCast(run(&.{ .skip, .add, .add, .add }));
        \\}
    }}, 120);
}

test "nested value switches carry the writes from every level" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Op = union(enum) { skip, add: u32, stop: u32 };
        \\fn run(ops: []const Op, kinds: [4]u32) u32 {
        \\    var outer: u32 = 0;
        \\    var inner: u32 = 0;
        \\    for (ops, 0..) |op, i| {
        \\        const n: u32 = switch (op) {
        \\            .skip => 1,
        \\            .add => |n| arm: {
        \\                outer += n;
        \\                const m: u32 = switch (kinds[i]) {
        \\                    0 => 2,
        \\                    else => |k| arm2: {
        \\                        inner += outer;
        \\                        break :arm2 k;
        \\                    },
        \\                };
        \\                break :arm m + inner;
        \\            },
        \\            .stop => |n| switch (kinds[i]) {
        \\                0 => n,
        \\                else => arm: {
        \\                    inner += 3;
        \\                    break :arm outer;
        \\                },
        \\            },
        \\        };
        \\        outer += n;
        \\    }
        \\    return outer + inner * 2;
        \\}
        \\pub fn main() u8 {
        \\    return @intCast(run(&.{ .{ .add = 3 }, .{ .add = 2 }, .{ .stop = 9 }, .{ .stop = 1 } }, .{ 5, 0, 1, 0 }));
        \\}
    }}, 49);
}

test "generated constant arrays outlive the frame that returns a slice" {
    inline for (0..9) |option| try regression(.static_array, 1 << option);
    try regression(.static_array, 0);
    // Joined file constants, typed copies and aligned linked rows.
    try regression(.static_array, 259);
    try regression(.static_array, 261);
    try regression(.static_array, 201);
}

test "generated literals that contain a constant array outlive the frame" {
    // Records and unions, each with short lists and long splats.
    inline for (.{ 0, 1, 3, 12, 13, 15, 28, 44, 45 }) |mask| try regression(.static_field, mask);
}

test "generated slices from comptime calls point into their source constant" {
    inline for (.{ 0, 21, 42, 63, 69, 85, 101, 121 }) |mask| try regression(.comptime_view, mask);
}

test "a comptime slice keeps its source address, alone, in a record and after an edit" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\const Named = struct { n: u32, s: []const u8 };
        \\fn tail(v: []const u8) []const u8 { return v[1..]; }
        \\fn name(v: []const u8) Named { return .{ .n = 2, .s = v[1..] }; }
        \\fn rest(v: Named) []const u8 { return tail(v.s); }
        \\fn known(comptime v: []const u8) usize { return v.len; }
        \\export fn start() u8 {
        \\    const a: [4]u8 = .{ 7, 8, 9, 10 };
        \\    const b: [4]u8 = .{ 7, 8, 9, 10 };
        \\    const p = comptime tail(&a);
        \\    const q = comptime tail(&b);
        \\    if (p.ptr != a[1..].ptr or q.ptr != b[1..].ptr) return 1;
        \\    const f = comptime tail(&file);
        \\    if (f.ptr != file[1..].ptr) return 2;
        \\    const r = comptime name(&b);
        \\    if (r.s.ptr != q.ptr or known(r.s) != 3) return 3;
        \\    const t = comptime rest(r);
        \\    if (t.ptr != b[2..].ptr or t.len != 2) return 4;
        \\    const g = comptime name(&file);
        \\    if (g.s.ptr != f.ptr) return 5;
        \\    return f[0] + g.s[1];
        \\}
        \\
    ;
    try tests.checkSource(&s, body ++ "const file: [4]u8 = .{ 7, 8, 9, 10 };", "start", 17);
    try tests.checkSource(&s, body ++ "const file: [4]u8 = .{ 7, 20, 22, 10 };", "start", 42);
    try tests.checkSource(&s, body ++ "const file: [3]u8 = .{ 7, 30, 3 };", "start", 33);
}

test "generated runtime arrays and mutable copies keep private storage" {
    inline for (0..16) |mask| try regression(.private, mask);
}

test "a constant record, union, float or bool outlives the frame that returns its address" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const P = struct { x: u32, y: u8 = 1, xs: [2]u32 = .{ 5, 6 } };
        \\const U = union(enum) { n: u32, s: []const u8 };
        \\fn clobber(n: u32) u32 { var a: [64]u32 = @splat(n); a[n] += 1; return a[n]; }
        \\fn record(n: u32) ?*const P { if (n == 0) return null; const p: P = .{ .x = 9 }; return &p; }
        \\fn field(n: u32) []const u32 { const p = P{ .x = 9 }; return p.xs[n..]; }
        \\fn tagged() *const U { const u: U = .{ .n = 11 }; return &u; }
        \\fn many(n: u32) []const U { const r = [_]U{ .{ .s = "ab" }, .{ .n = 16 } }; return r[n..]; }
        \\fn float() *const f64 { const f: f64 = 1.5; return &f; }
        \\fn flag() *const bool { const b = true; return &b; }
        \\pub fn main() u8 {
        \\    const e = float();
        \\    const f = flag();
        \\    const a = record(1).?;
        \\    const b = field(1);
        \\    const c = tagged();
        \\    const d = many(1);
        \\    if (clobber(3) != 4 or e.* != 1.5 or !f.*) return 1;
        \\    return @intCast(a.x + b[0] + c.n + d[0].n);
        \\}
    }}, 42);
}

test "constants that point to other constants keep one address" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const S = struct { p: *const u32, q: []const u32 };
        \\const N = struct { r: *const S, t: []const u32 };
        \\const Pair = struct { a: []const u32, b: []const u32 };
        \\fn clobber(n: u32) u32 { var a: [64]u32 = @splat(n); a[n] += 1; return a[n]; }
        \\fn chain(n: u32) ?*const N {
        \\    const a = [_]u32{ 7, 20, 2 };
        \\    const s = S{ .p = &a[1], .q = a[1..] };
        \\    const v: N = .{ .r = &s, .t = &a };
        \\    if (v.r != &s or v.r.p != &a[1] or &v.t[n] != s.p or s.q.ptr != a[1..].ptr) return null;
        \\    return &v;
        \\}
        \\fn pairs(n: u32) []const Pair {
        \\    const r = [_]Pair{blk: {
        \\        const m = [_]u32{ 1, 20 };
        \\        break :blk .{ .a = &m, .b = m[1..] };
        \\    }};
        \\    return r[n..];
        \\}
        \\pub fn main() u8 {
        \\    const v = chain(1) orelse return 1;
        \\    const w = pairs(0)[0];
        \\    if (clobber(3) != 4 or v.r.p != &v.t[1] or w.b.ptr != w.a.ptr + 1) return 2;
        \\    return @intCast(v.r.p.* + v.r.q[1] + w.b[0]);
        \\}
    }}, 42);
}

test "a constant copied from strings and union arrays outlives the frame" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const name = "defg";
        \\const S = struct { a: [3]u8, b: [4]u8 };
        \\const U = union(enum) { a: [9]u8, s: []const u8 };
        \\fn clobber(n: u32) u32 { var a: [64]u32 = @splat(n); a[n] += 1; return a[n]; }
        \\fn text() *const S { return &.{ .a = "abc".*, .b = name.* }; }
        \\fn many(n: usize) []const U {
        \\    const r = [_]U{ .{ .a = @splat(5) }, .{ .s = "xyz" }, .{ .a = "123456789".* } };
        \\    return r[n..];
        \\}
        \\pub fn main() u8 {
        \\    const p = text();
        \\    const q = many(0);
        \\    if (clobber(3) != 4 or p.a[2] != 'c' or p.b[3] != 'g') return 1;
        \\    if (q[0].a[8] != 5 or q[1].s[2] != 'z' or q[2].a[8] != '9') return 2;
        \\    return 42;
        \\}
    }}, 42);
}

test "a joined splat is static for a constant and private for a variable" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const S = struct { a: [12]u8 };
        \\fn clobber(n: u32) u32 { var a: [64]u32 = @splat(n); a[n] += 1; return a[n]; }
        \\fn bytes() []const u8 { return &(@as([11]u8, @splat(7)) ++ [1]u8{8}); }
        \\fn field() *const S { return &.{ .a = @as([11]u8, @splat(7)) ++ [1]u8{9} }; }
        \\fn count(n: u8) u32 {
        \\    var x = @as([12]u8, @splat(1));
        \\    var y: S = .{ .a = @as([11]u8, @splat(1)) ++ [1]u8{2} };
        \\    x[n] += 1;
        \\    y.a[n] += 1;
        \\    const inner = if (n == 0) 0 else count(n - 1);
        \\    return inner + x[0] + x[1] + y.a[0] + y.a[1];
        \\}
        \\pub fn main() u8 {
        \\    const p = bytes();
        \\    const q = field();
        \\    if (clobber(3) != 4 or p[0] != 7 or p[11] != 8) return 1;
        \\    if (q.a[0] != 7 or q.a[11] != 9) return 2;
        \\    return @intCast(count(1) + 30);
        \\}
    }}, 42);
}

test "equal union literals share an address and different ones do not" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const U = union(enum) { a: [256]u8, s: []const u8, b: u32 };
        \\fn full() *const U { return &.{ .a = @splat(7) }; }
        \\fn same() *const U { return &.{ .a = @splat(7) }; }
        \\fn last() *const U { return &.{ .a = @as([255]u8, @splat(7)) ++ [1]u8{8} }; }
        \\fn text() *const U { return &.{ .s = "abc" }; }
        \\fn copy() *const U { return &.{ .s = "abc" }; }
        \\fn other() *const U { return &.{ .s = "abd" }; }
        \\pub fn main() u8 {
        \\    if (full() != same() or full() == last()) return 1;
        \\    if (full().a[255] != 7 or last().a[255] != 8) return 2;
        \\    if (text() != copy() or text() == other()) return 3;
        \\    return if (other().s[2] == 'd') 42 else 4;
        \\}
    }}, 42);
}

test "a comptime table keeps the address of the constant it points to" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const S = struct { q: []const u32 };
        \\pub fn main() u8 {
        \\    const k = [_]u32{ 1, 42 };
        \\    const v = [_]S{ .{ .q = &k }, .{ .q = k[1..] } };
        \\    var i: usize = 0;
        \\    _ = &i;
        \\    inline for (v, 0..) |x, n| if (x.q[i..].ptr != k[n..].ptr) return 1;
        \\    return @intCast(v[i + 1].q[0]);
        \\}
    }}, 42);
}

test "a joined file constant follows edits without rebuilding other functions" {
    var s = Session.init(std.testing.allocator);
    defer s.deinit();
    const code =
        \\fn clobber(n: u32) u32 { var a: [4]u32 = @splat(n); a[n] += 1; return a[n]; }
        \\fn make(n: u32) []const u32 { const r = [_]u32{1} ++ tail; return r[n..]; }
        \\export fn start() u32 { const s = make(2); return clobber(3) * s[0]; }
        \\const tail = [_]u32{ 7,
    ;
    try tests.checkSource(&s, code ++ " 10 };", "start", 40);
    try tests.checkSource(&s, code ++ " 11 };", "start", 44);
    // Only make copied the bytes.
    try std.testing.expectEqual(2, s.committed.?.reused);
    try tests.checkSource(&s, code ++ " 11 }; const extra = 2;", "start", 44);
}

test "generated loops stop themselves or leave the block around them" {
    try regression(.escaping, 4);
    try regression(.escaping, 9);
    try regression(.escaping, 14);
    try regression(.escaping, 33);
    try regression(.escaping, 63);
    try regression(.escaping, 127);
}

test "a block's defer keeps its write after a loop leaves the block" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn run(n: u32) u32 {
        \\    var hits: u32 = 0;
        \\    var sum: u32 = 0;
        \\    const got: u32 = out: {
        \\        defer hits += 1;
        \\        for (0..3) |i| {
        \\            if (i == n) break :out 7;
        \\            sum += 1;
        \\        }
        \\        break :out 4;
        \\    };
        \\    return got * 10 + hits + sum;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate(run(1) + run(5));
        \\}
    }}, 116);
}

test "a record leaves its block from two loops deep" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Pair = struct { a: u32, b: u32 };
        \\fn run(n: u32) u32 {
        \\    var sum: u32 = 0;
        \\    const got: Pair = out: {
        \\        for (0..2) |_| {
        \\            for (0..3) |i| {
        \\                if (i == n) break :out .{ .a = sum, .b = 1 };
        \\                sum += 4;
        \\            }
        \\        }
        \\        break :out .{ .a = 3, .b = sum };
        \\    };
        \\    return got.a * 10 + got.b;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate(run(1) * 3 + run(5));
        \\}
    }}, 177);
}

test "a void block ends from two loops deep" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn run(limit: usize) u32 {
        \\    var sum: u32 = 0;
        \\    out: {
        \\        for (0..3) |i| {
        \\            for (0..3) |j| {
        \\                if (i * 3 + j == limit) break :out;
        \\                sum += 2;
        \\            }
        \\            sum += 1;
        \\        }
        \\        sum += 50;
        \\    }
        \\    return sum;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate(run(4) * 3 + run(20));
        \\}
    }}, 98);
}

test "a loop can stop itself or leave its value block" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn run(start: u32, limit: u32) u32 {
        \\    var n = start;
        \\    var steps: u32 = 0;
        \\    const got: u32 = out: {
        \\        while (true) : (steps += 1) {
        \\            if (n == 0) break;
        \\            if (n > limit) break :out n + steps;
        \\            n = if (n % 2 == 1) n * 3 + 1 else n - 2;
        \\        }
        \\        n += 5;
        \\        break :out n * 2;
        \\    };
        \\    return got + n * 3 + steps;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate(run(3, 20) * 3 + run(2, 20) + run(7, 11));
        \\}
    }}, 209);
}

test "a loop's else can leave the block around it" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn run(items: []const u32) u32 {
        \\    var sum: u32 = 0;
        \\    const got: u32 = out: {
        \\        for (items) |n| {
        \\            if (n == 9) break;
        \\            sum += n;
        \\        } else {
        \\            sum += 20;
        \\            break :out sum;
        \\        }
        \\        break :out 3;
        \\    };
        \\    return got * 2 + sum;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate(run(&.{ 1, 2 }) * 3 + run(&.{ 4, 9, 1 }));
        \\}
    }}, 217);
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

test "generated noinline anyerror results name their error" {
    // Every payload directly, then two saved results through another body.
    inline for (.{ 0, 1, 2, 3 }) |mask| try regression(.opened, mask);
    inline for (.{ 16, 17, 18, 19 }) |mask| try regression(.opened, mask + 32);
}

test "saved open results separate errors from success" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn Result(comptime T: type) type { return anyerror!T; }
        \\noinline fn get(comptime T: type, k: u32) Result(T) {
        \\    if (k == 0) return error.Big;
        \\    if (k == 1) return error.Mid;
        \\    return @intCast(k);
        \\}
        \\noinline fn text(comptime T: type, k: u32) Result(T) {
        \\    if (k == 0) return error.Big;
        \\    return "abc";
        \\}
        \\pub fn main() u8 {
        \\    var sum: u32 = 0;
        \\    var i: u32 = 0;
        \\    while (i < 4) : (i += 1) {
        \\        const saved = get(u8, i);
        \\        sum += if (saved) |x| x else |e| if (e == error.Big) 10 else 20;
        \\    }
        \\    if (sum != 35) return 1;
        \\    const bad = text([]const u8, 0);
        \\    const good = text([]const u8, 1);
        \\    if (good) |xs| if (xs.len != 3) return 2 else {} else |_| return 3;
        \\    if (bad) |_| return 4 else |e| if (e != error.Big) return 5;
        \\    const name = @errorName(if (get(u8, 1)) |_| return 6 else |e| e);
        \\    return if (name[0] == 'M') 42 else 7;
        \\}
    }}, 42);
}

test "edits to a noinline open result reach its saved error" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const tail =
        \\(comptime T: type, k: u32) Result(T) {
        \\    if (k > 9) return error.Big;
        \\    return 7;
        \\}
        \\export fn start() u8 {
        \\    const saved = get(u8, 10);
        \\    return if (saved) |x| x else |e| if (e == error.Big) 42 else 3;
        \\}
    ;
    const open = "fn Result(comptime T: type) type { return anyerror!T; }\n";
    const closed = "fn Result(comptime T: type) type { return error{ Mid, Big }!T; }\n";
    const renamed = comptime blk: {
        const at = std.mem.find(u8, tail, "error.Big").?;
        break :blk tail[0..at] ++ "error.Mid" ++ tail[at + "error.Big".len ..];
    };
    try tests.checkSource(&s, open ++ "noinline fn get" ++ tail, "start", 42);
    try tests.checkSource(&s, open ++ "noinline fn get" ++ renamed, "start", 3);
    try tests.checkSource(&s, open ++ "fn get" ++ tail, "start", 42);
    try tests.checkSource(&s, closed ++ "noinline fn get" ++ tail, "start", 42);
    try tests.checkSource(&s, open ++ "noinline fn get" ++ tail, "start", 42);
}

test "a tuple's runtime values share one specialization" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\noinline fn target(x: u32, y: u32) u32 { return x * 10 + y; }
        \\fn call(args: anytype) u32 { return @call(.auto, target, args); }
        \\fn run(n: u32) u32 { return
    ;
    const tail = "; }\nexport fn start() u32 { return run(1); }";
    // start, run and target, then one unit per distinct tuple type.
    for ([_]struct { [:0]const u8, u64, usize, usize }{
        .{ head ++ " call(.{ n + 1, n }) + call(.{ n + 2, n + 5 })" ++ tail, 57, 4, 0 },
        .{ head ++ " call(.{ n + 3, n }) + call(.{ n + 2, n + 5 })" ++ tail, 77, 4, 3 },
        .{ head ++ " call(.{ n + 1, @as(u32, 1) }) + call(.{ n + 2, @as(u32, 1) })" ++ tail, 52, 4, 2 },
        .{ head ++ " call(.{ n + 1, @as(u32, 1) }) + call(.{ n + 2, @as(u32, 6) })" ++ tail, 57, 5, 3 },
    }) |case| {
        try tests.checkSource(&s, case[0], "start", case[1]);
        try std.testing.expectEqual(case[2], s.committed.?.units.count());
        try std.testing.expectEqual(case[3], s.committed.?.reused);
    }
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

test "an optional pointer to a local record can be written through a generic result" {
    try regression(.zon_pointer, 1);
    try regression(.zon_pointer, 3);
    try regression(.zon_pointer, 30);
}

test "an entry returned by a generic map points at its enum key" {
    try regression(.enum_address, 3);
    try regression(.enum_address, 31);
}

test "an enum pointer field still checks its declaration and mutability" {
    const prefix =
        \\const E = enum(u32) { empty, full };
        \\const Other = enum(u32) { empty, full };
        \\fn Entry(K: type) type { return struct { p: *K }; }
        \\pub fn main() u8 {
        \\
    ;
    inline for (.{ "var key: Other = .empty;", "const key: E = .empty;" }) |decl| {
        const program: []const File = &.{.{ .path = "root.zig", .bytes = prefix ++ decl ++ " const entry: Entry(E) = .{ .p = &key }; return @intCast(@intFromEnum(entry.p.*)); }" }};
        try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 0 }, .propagate));
    }
}

test "a fallback break in a loop fills the record before running defers" {
    try regression(.fallback, 32);
    try regression(.fallback, 33);
    try regression(.fallback, 63);
}

test "generated union splats copy the active tag and evaluate a payload producer once" {
    try regression(.splat, 0);
    try regression(.splat, 2);
    try regression(.splat, 4);
    try regression(.splat, 57);
    try regression(.splat, 63);
}

test "an empty union splat still checks and evaluates its operand" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\const Item = union(enum) { skip, n: u32 };
        \\const Other = union(enum) { skip, n: u32 };
        \\var count: u8 = 0;
        \\fn seed() Item { count += 1; return .skip; }
        \\export fn start() u8 {
        \\    const items: [0]Item = @splat(
    ;
    const tail = "); _ = &items; return count; }";
    try tests.checkSource(&s, head ++ "seed()" ++ tail, "start", 1);
    try std.testing.expectError(error.TypeMismatch, s.begin(head ++ "Other{ .n = 1 }" ++ tail, "start"));
    try std.testing.expectError(error.TypeMismatch, s.begin(head ++ ".n" ++ tail, "start"));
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

test "generated named errors retain their identity across returns and comparisons" {
    inline for (.{ 0, 2, 16, 23, 43, 62 }) |mask| try regression(.named_error, mask);
}

test "named error edits invalidate the alias reader and enforce its declared set" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\const Short = Long;
        \\fn read(n: u8) error{Bad,End}!u8 { if (n == 0) return Short; return n; }
        \\noinline fn other() u8 { return 9; }
        \\export fn start() u8 {
        \\    const n = read(0) catch |e| return if (e == error.Bad) other() else 23;
        \\    return n;
        \\}
    ;
    try tests.checkSource(&s, "const Long = error.Bad;\n" ++ body, "start", 9);
    try tests.checkSource(&s, "const Long = error.End;\n" ++ body, "start", 23);
    try std.testing.expect(s.committed.?.reused != 0);
    try std.testing.expectError(error.TypeMismatch, s.begin("const Long = error.Other;\n" ++ body, "start"));
    try tests.checkSource(&s, "const Long = error.Bad;\n" ++ body, "start", 9);
}

test "generated mutable global records keep the address of the original global" {
    try regression(.anchored, 3);
}

test "generated returned blocks join null with a value, a call or a literal" {
    try regression(.nullable, 0);
    try regression(.nullable, 41);
    try regression(.nullable, 48);
    try regression(.nullable, 111);
}

test "generated optional blocks initialize a record or slice from each exit" {
    try regression(.nullable, 29);
    try regression(.nullable, 86);
    try regression(.nullable, 158);
    try regression(.nullable, 229);
}

test "generated labels join a record's address with an optional pointer" {
    try regression(.address, 2);
    try regression(.address, 34);
    try regression(.address, 38);
}

test "a call that folds to null joins the exits of a block with a defer" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const U = union(enum) { a: u32, b };
        \\var gate: u8 = 0;
        \\fn maybe(n: u32) ?u32 { return if (n == 3) null else n + 7; }
        \\fn either(n: u32) ?U { return if (n == 3) null else .{ .a = n + 9 }; }
        \\fn number(n: u32) ?u32 {
        \\    var r: ?u32 = blk: {
        \\        defer gate += 1;
        \\        if (n == 2) break :blk null;
        \\        if (n == 1) break :blk maybe(3);
        \\        break :blk n + 7;
        \\    };
        \\    if (n == 4) r = null;
        \\    return r;
        \\}
        \\fn variant(n: u32) ?U {
        \\    const r: ?U = blk: {
        \\        defer gate += 1;
        \\        if (n == 2) break :blk null;
        \\        if (n == 1) break :blk either(3);
        \\        break :blk either(n);
        \\    };
        \\    return r;
        \\}
        \\pub fn main() u8 {
        \\    gate = 0;
        \\    if (number(2) != null or number(1) != null or number(4) != null) return 1;
        \\    if (variant(1) != null or variant(2) != null or variant(3) != null) return 2;
        \\    const v = variant(5) orelse return 3;
        \\    if (gate != 7) return 4;
        \\    return switch (v) { .a => |x| @intCast(x + number(14).? + gate - 1), .b => 5 };
        \\}
    }}, 42);
}

test "a store inside one arm of an optional record's last break stays in that arm" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const R = struct { x: u32, y: u64 };
        \\fn make(n: u32) R { return .{ .x = n, .y = n + 5 }; }
        \\fn pick(n: u32, out: *u32) ?R {
        \\    var k: u32 = 10;
        \\    const r: ?R = blk: {
        \\        if (n == 0) break :blk null;
        \\        break :blk if (n > 2) inner: { k += n; break :inner make(k); } else .{ .x = k, .y = 6 };
        \\    };
        \\    out.* = k;
        \\    return r;
        \\}
        \\pub fn main() u8 {
        \\    var a: u32 = 0; var b: u32 = 0; var c: u32 = 0;
        \\    const x = pick(1, &a).?; const y = pick(4, &b).?;
        \\    if (pick(0, &c) != null) return 1;
        \\    if (a != 10 or b != 14 or c != 10) return 2;
        \\    if (x.x != 10 or y.x != 14) return 3;
        \\    return 42;
        \\}
    }}, 42);
}
