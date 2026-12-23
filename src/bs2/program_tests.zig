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

test "generated catalogs specialize a call per declared element" {
    try regression(.catalog, 0);
    try regression(.catalog, 1);
    try regression(.catalog, 6);
    try regression(.catalog, 7);
}

test "generated catalogs specialize inside a function with other arguments" {
    try regression(.catalog, 8);
    try regression(.catalog, 11);
    try regression(.catalog, 24);
    try regression(.catalog, 31);
}

test "generated catalogs specialize below a condition" {
    try regression(.catalog, 32);
    try regression(.catalog, 43);
    try regression(.catalog, 59);
    try regression(.catalog, 63);
}

test "generated ledgers specialize a call per element of a fixed row" {
    inline for (.{ 0, 2, 6, 11, 14, 19, 26, 37, 45, 58, 63 }) |mask| try regression(.ledger, mask);
}

test "generated ledgers specialize inside a function with a runtime argument" {
    inline for (.{ 64, 71, 78, 82, 89, 93, 104, 115, 122, 127 }) |mask| try regression(.ledger, mask);
}

test "generated views observe writes to the variable they borrow" {
    inline for (.{ 0, 1, 3, 4, 7, 16, 21, 38, 48 }) |mask| try regression(.overwrite, mask);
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

test "an optional union pointer default supplies an omitted field" {
    try regression(.optional_default, 0);
    try regression(.optional_default, 69);
    try regression(.optional_default, 74);
    try regression(.optional_default, 13);
    try regression(.optional_default, 75);
}

test "null replaces an optional union pointer default" {
    try regression(.optional_default, 80);
    try regression(.optional_default, 21);
    try regression(.optional_default, 90);
    try regression(.optional_default, 93);
}

test "a constant naming a union pointer variable can be copied" {
    try regression(.optional_default, 7);
    try regression(.optional_default, 71);
}

test "an inferred literal reads its union pointer field and defaults" {
    try regression(.inferred, 0);
    try regression(.inferred, 100);
    try regression(.inferred, 24);
    try regression(.inferred, 60);
    try regression(.inferred, 112);
}

test "an inferred literal holds a union pointer in a variable or a container" {
    try regression(.inferred, 1);
    try regression(.inferred, 93);
    try regression(.inferred, 34);
    try regression(.inferred, 114);
    try regression(.inferred, 14);
}

test "optional and inferred records check each union pointer" {
    const head =
        \\const Kind = union(enum) { num: u8, c, const eight: @This() = .{ .num = 8 }; };
        \\const Twin = union(enum) { num: u8, c };
        \\const twin: Twin = .{ .num = 42 };
        \\const kind: Kind = .{ .num = 42 };
        \\const byte: u8 = 42;
        \\fn read(k: ?*const Kind) u8 { return if (k) |p| p.num else 42; }
        \\
    ;
    const values = [_]struct { []const u8, ?anyerror }{
        .{ "null", null },
        .{ "&kind", null },
        .{ "&.{ .num = 42 }", null },
        .{ "&twin", error.TypeMismatch },
        .{ "&Twin{ .num = 42 }", error.TypeMismatch },
        .{ "&byte", error.TypeMismatch },
        .{ "&.{ .num = 300 }", error.OutOfRange },
        .{ "&.{ .nope = 1 }", error.MissingMember },
        .{ "&.nope", error.MissingMember },
        .{ "42", error.TypeMismatch },
        .{ "true", error.TypeMismatch },
        .{ ".c", error.TypeMismatch },
    };
    const defaults = [_][]const u8{
        "pub fn main() u8 { var h: Holder = .{}; h.n += 1; return read(h.k); }",
        "const h: Holder = .{};\npub fn main() u8 { return read(h.k); }",
        "var h: Holder = .{};\npub fn main() u8 { return read(h.k); }",
        "const h = Holder{};\npub fn main() u8 { return read(h.k); }",
        // Zig checks a default that the literal overrides.
        "pub fn main() u8 { var h: Holder = .{ .k = &kind }; h.n += 1; return read(h.k); }",
        "const h: Holder = .{ .k = null };\npub fn main() u8 { return read(h.k); }",
        "var h: Holder = .{ .k = &kind };\npub fn main() u8 { return read(h.k); }",
        "const h = Holder{ .k = null };\npub fn main() u8 { return read(h.k); }",
    };
    inline for (values) |value| {
        const holder = head ++ "const Holder = struct { n: u8 = 1, k: ?*const Kind = " ++ value[0] ++ " };\n";
        inline for (defaults) |use| try expectRun(holder ++ use, value[1]);
        const literal = head ++ "const Holder = struct { n: u8 = 42, k: ?*const Kind = null };\nconst h = Holder{ .k = " ++ value[0] ++ " };\n";
        try expectRun(literal ++ "pub fn main() u8 { return read(h.k); }", value[1]);
        try expectRun(literal ++ "pub fn main() u8 { return h.n; }", value[1]);
    }
    const unset = head ++ "const Holder = struct { n: u8 = 1, k: ?*const Kind = undefined };\n";
    try expectRun(unset ++ "var h: Holder = .{};\nvar g: Holder = .{ .k = null };\npub fn main() u8 { h.k = g.k; return read(h.k); }", null);
    try expectRun(unset ++ "const h = Holder{ .n = q };\nconst q: u8 = 42;\nconst Scope = struct { const q: u8 = 1; const n: u8 = h.n; fn get() u8 { return n; } };\npub fn main() u8 { return Scope.get(); }", null);
    try expectRun(unset ++ "const h = Holder{};\npub fn main() u8 { return if (h.k == null) 42 else 1; }", error.Uninitialized);
    const required = head ++ "const Holder = struct { n: u8, k: *const Kind = &.eight };\n";
    try expectRun(required ++ "const h = Holder{ .n = 42 };\npub fn main() u8 { return h.n; }", null);
    try expectRun(required ++ "const h = Holder{};\npub fn main() u8 { return read(h.k); }", error.MissingMember);
    try expectRun(required ++ "const h = Holder{ .n = 42, .z = 1 };\npub fn main() u8 { return h.n; }", error.MissingMember);
    try expectRun(required ++ "const h = Holder{ .n = 42, .k = null };\npub fn main() u8 { return h.n; }", error.TypeMismatch);
    try expectRun(required ++ "const Other = struct { n: u8, k: *const Kind = &.eight };\nvar h: Holder = Other{ .n = 42 };\npub fn main() u8 { return h.n; }", error.TypeMismatch);
}

test "reading one record field checks the unread fields" {
    const head =
        \\const P = struct { z: u8 = 1 };
        \\const Q = struct { z: u8 = 1 };
        \\const E = enum { x, y, const last: E = .y; const count: u8 = 2; };
        \\const F = enum { x, y };
        \\const K = union(enum) { num: u8, c, const eight: K = .{ .num = 8 }; };
        \\const byte: u8 = 7;
        \\const word: u16 = 300;
        \\const small: u16 = 30;
        \\const pair = [2]u8{ 1, 2 };
        \\const words = [2]u16{ 1, 2 };
        \\const p: P = .{ .z = 2 };
        \\const q = Q{};
        \\const late: P = .{ .z = word };
        \\const maybe: ?u16 = 3;
        \\var cell: u8 = 7;
        \\fn get() u8 { return 1; }
        \\fn take(_: u8) u8 { return 1; }
        \\fn fails() !u8 { return error.Nope; }
        \\
    ;
    // Each field type, then values Zig accepts and values it rejects.
    inline for (.{
        .{ "u8", .{ "small", "'a'", "undefined", "@truncate(word)", "E.count", "p.z", "cell_size" }, .{ "word", "-1", "true", "null", "\"a\"", ".x", ".{}", "E.x", "&byte", "P", "cell", "maybe", "late.z" } },
        .{ "?u8", .{ "null", "byte" }, .{ "word", "true", "maybe", "p" } },
        .{ "bool", .{ "word == 300", "!false" }, .{ "1", "byte" } },
        .{ "f32", .{ "1", "1.5" }, .{ "true", "null" } },
        .{ "E", .{ ".x", ".last", "E.y", "undefined" }, .{ ".z", "E.z", ".count", "F.x", "1", "null" } },
        .{ "P", .{ ".{}", "p", "P{ .z = 3 }", ".{ .z = small }" }, .{ ".{ .z = word }", ".{ .w = 1 }", "Q{}", "q", "late", "&p", "null" } },
        .{ "K", .{ ".c", ".eight", ".{ .num = 3 }", ".{ .c = {} }" }, .{ ".num", ".nope", ".{ .num = word }", ".{ .c = 1 }", ".{}", "p" } },
        .{ "*const u8", .{ "&byte", "&cell", "&3" }, .{ "&word", "&p", "&pair", "byte", "\"a\"", "null" } },
        .{ "*u8", .{"&cell"}, .{"&byte"} },
        .{ "?*const K", .{ "null", "&.c", "&K.eight", "&.{ .num = 3 }" }, .{ "&p", "&.num", "&.{ .num = word }" } },
        .{ "[]const u8", .{ "\"\"", "&pair", "&.{ 1, 2 }" }, .{ "&byte", "pair", "&words", "&.{word}", ".{ 1, 2 }", "null" } },
        .{ "[]const P", .{ "&.{ .{}, p }", "&.{}" }, .{ "&.{.{ .z = word }}", "&.{q}" } },
        .{ "[2]u8", .{ ".{ 1, 2 }", "pair", "\"ab\".*", "@splat(1)" }, .{ ".{1}", ".{ 1, word }", "words", "\"abc\".*", "p" } },
        .{ "*const fn () u8", .{ "&get", "get" }, .{ "&take", "&fails", "&byte", "null" } },
    }) |row| {
        const ty = row[0];
        inline for (.{ "const h: H = .", "const h = H" }) |decl| {
            inline for (.{ row[1], row[2] }, .{ true, false }) |values, valid| inline for (values) |value| {
                errdefer std.debug.print("{s} = {s}\n", .{ ty, value });
                const source = head ++ "const cell_size = @sizeOf(P);\nconst H = struct { a: " ++ ty ++ ", n: u8 = 1 };\n" ++ decl ++ "{ .a = " ++ value ++
                    ", .n = 42 };\nvar bytes: [h.n]u8 = undefined;\npub fn main() u8 { return bytes.len; }\n";
                if (check.run(std.testing.allocator, .{ .files = &.{.{ .path = "root.zig", .bytes = source }}, .expected = 42 }, .propagate)) |failure| {
                    try std.testing.expectEqual(null, failure);
                    try std.testing.expect(valid);
                } else |err| {
                    try std.testing.expect(!valid);
                    switch (err) {
                        error.OutOfRange, error.TypeMismatch, error.MissingMember, error.ArrayLengthMismatch, error.UnsupportedExpression => {},
                        else => return err,
                    }
                }
            };
        }
    }
}

test "record constants that depend on each other through unread fields are a dependency loop" {
    const loop = error.DependencyLoop;
    const h = "const H = struct { a: u8 = 1, b: u8 = 2, n: u8 = 42 };\n";
    const read = "var bytes: [h.n]u8 = undefined;\npub fn main() u8 { return bytes.len; }\n";
    inline for (.{
        .{ "const h: H = .{ .a = g.n };\nconst g: H = .{ .a = h.n };\n", loop },
        .{ "const h = H{ .a = g.n };\nconst g = H{ .a = h.n };\n", loop },
        .{ "const h: H = .{ .a = g.a };\nconst g: H = .{ .a = h.a };\n", loop },
        .{ "const h: H = .{ .a = h.n };\n", loop },
        .{ "const h: H = .{ .a = x };\nconst x: u8 = g.n;\nconst g: H = .{ .b = y };\nconst y = h.n;\n", loop },
        // The loop need not include the constant that is read.
        .{ "const h: H = .{ .a = g.n };\nconst g: H = .{ .a = k.n };\nconst k: H = .{ .a = g.n };\n", loop },
        // Two paths to one constant are not a loop, unless it leads back.
        .{ "const h: H = .{ .a = l.n, .b = r.n };\nconst l: H = .{ .a = s.n };\nconst r: H = .{ .b = s.n };\nconst s: H = .{ .a = 7 };\n", null },
        .{ "const h: H = .{ .a = l.n, .b = r.n };\nconst l: H = .{ .a = s.n };\nconst r: H = .{ .b = s.n };\nconst s: H = .{ .a = r.n };\n", loop },
        // An untaken branch reads nothing.
        .{ "const h: H = .{ .a = if (true) 1 else g.n };\nconst g: H = .{ .a = h.n };\n", null },
    }) |case| try expectRun(h ++ case[0] ++ read, case[1]);
    // A pointer needs only the type of the constant it points to.
    try expectRun("const P = struct { p: *const P, n: u8 = 42 };\nconst h: P = .{ .p = &g };\nconst g: P = .{ .p = &h };\n" ++ read, null);
    const enums = "const E = enum { p, q };\nconst H = struct { e: E, f: E = .q, n: u8 = 42 };\nconst h: H = .{ .e = g.f };\nconst g: H = .{ .e = ";
    try expectRun(enums ++ "h.f };\n" ++ read, loop);
    try expectRun(enums ++ ".p };\n" ++ read, null);
    // Defaults can read a literal that names every field, and no other.
    const self = "const H = struct { a: u8 = h.n, n: u8 = 42 };\nconst h: H = .{ .a = 1";
    try expectRun(self ++ ", .n = 42 };\n" ++ read, null);
    try expectRun(self ++ " };\n" ++ read, loop);
    const late = "const H = struct { a: u8 = g.n, n: u8 = 42 };\nconst G = struct { a: u8, n: u8 = 42 };\nconst h: G = .{ .a = g.n };\nconst g: G = .{ .a = k.a };\nconst k: H = .{ .a = 1";
    try expectRun(late ++ ", .n = 5 };\n" ++ read, null);
    try expectRun(late ++ " };\n" ++ read, loop);
}

test "reading one record field checks every default, but only once demanded" {
    const read = "var bytes: [h.n]u8 = undefined;\npub fn main() u8 { return bytes.len; }\n";
    // An override does not hide its default, nor does a nested literal.
    try expectRun("const H = struct { a: u8 = 300, n: u8 = 42 };\nconst h: H = .{ .a = 1 };\n" ++ read, error.OutOfRange);
    try expectRun("const H = struct { a: u8 = 300, n: u8 = 42 };\nconst h = H{ .a = 1 };\n" ++ read, error.OutOfRange);
    try expectRun("const G = struct { a: u8 = 300 };\nconst H = struct { g: G = .{ .a = 1 }, n: u8 = 42 };\nconst h: H = .{};\n" ++ read, error.OutOfRange);
    // A constant read through an unread field is demanded too.
    const pair = "const H = struct { a: u8, n: u8 = 42 };\nconst g: H = .{ .a = ";
    try expectRun(pair ++ "1 };\nconst h: H = .{ .a = g.n };\n" ++ read, null);
    try expectRun(pair ++ "true };\nconst h: H = .{ .a = g.n };\n" ++ read, error.TypeMismatch);
    try expectRun(pair ++ "null };\nconst x: u8 = g.n;\nconst h = H{ .a = x };\n" ++ read, error.TypeMismatch);
    // Names resolve in the scope that wrote them.
    try expectRun("const S = struct {\n    const E = enum { p };\n    const h: H = .{ .a = .p };\n    const H = struct { const start: E = .p; a: E, b: E = start, n: u8 = 42 };\n};\nconst h = S.h;\n" ++ read, null);
    try expectRun("const S = struct {\n    const E = enum { p };\n    const h: H = .{ .a = .q };\n    const H = struct { a: E, n: u8 = 42 };\n};\nconst h = S.h;\n" ++ read, error.MissingMember);
    // Records can point at each other, and unused ones are never checked.
    try expectRun("const H = struct { next: ?*const H = null, n: u8 = 42 };\nconst h: H = .{ .next = &g };\nconst g: H = .{ .next = &h };\n" ++ read, null);
    try expectRun("const H = struct { a: u8 = 300, const n: u8 = 42; };\nconst g: H = .{ .a = 400 };\nconst h = H;\n" ++ read, null);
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

test "generated arrays of slices from comptime calls point into their source constants" {
    inline for (.{ 0, 8, 17, 26, 35, 44, 46, 53, 63, 73 }) |mask| try regression(.comptime_rows, mask);
}

test "an array of comptime slices links equal constants apart and follows an edit" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\const Named = struct { n: u32, s: []const u8 };
        \\fn two(a: []const u8, b: []const u8) [2]Named { return .{ .{ .n = 1, .s = a[1..] }, .{ .n = 2, .s = b[2..] } }; }
        \\fn views(a: []const u8, b: []const u8) [2][]const u8 { return .{ a[1..], b[2..] }; }
        \\fn known(comptime v: []const u8) usize { return v[0]; }
        \\fn halves(comptime v: []const u8) [2][]const u8 { return .{ v[1..], v }; }
        \\const file = two(&k, &k);
        \\export fn start() u8 {
        \\    const j: [4]u8 = .{ 7, 8, 9, 10 };
        \\    const r = comptime two(&j, &k);
        \\    const v = comptime views(&j, &k);
        \\    if (r[0].s.ptr != j[1..].ptr or r[0].s.ptr == k[1..].ptr) return 1;
        \\    if (v[0].ptr != r[0].s.ptr or v[1].ptr != file[1].s.ptr) return 2;
        \\    inline for (r, v, 0..) |x, y, i| {
        \\        const want = if (i == 0) j[1..].ptr else k[2..].ptr;
        \\        if (x.s.ptr != want or y.ptr != want) return 3;
        \\        if (known(x.s) != 8 + i or known(y) != 8 + i) return 4;
        \\    }
        \\    const h = comptime halves("abcd");
        \\    if (h[1][1..].ptr != h[0].ptr) return 5;
        \\    return @intCast(file[0].s.len + file[1].s[1] + 29);
        \\}
        \\
    ;
    try tests.checkSource(&s, body ++ "const k: [4]u8 = .{ 7, 8, 9, 10 };", "start", 42);
    try tests.checkSource(&s, body ++ "const k: [4]u8 = .{ 7, 8, 9, 20 };", "start", 52);
}

test "generated views of one unnamed array overlap in a comptime result" {
    inline for (.{ 0, 9, 18, 27, 36, 45, 46, 55, 62, 71, 88, 103, 120 }) |mask| try regression(.comptime_overlap, mask);
}

test "generated heading copies preserve a byte field's address in either table order" {
    inline for (.{ 0, 1, 2, 4, 15, 16, 19, 30 }) |mask| try regression(.headings, mask);
}

test "generated indexes keep the nested rows beside a sealed name table" {
    inline for (.{ 0, 1, 2, 13, 22, 31 }) |mask| try regression(.attributes, mask);
}

test "a comptime slice keeps the count of zero-bit rows without freezing storage" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const E = struct {};
        \\fn view(k: []const E) []const E { return k; }
        \\pub fn main() u8 {
        \\    const rows = comptime view(&.{ .{}, .{} });
        \\    const none = comptime view(&.{});
        \\    return if (rows.len == 2 and none.len == 0) 42 else 1;
        \\}
    }}, 42);
}

test "an assigned block keeps the destination behind a pointer or slice field" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const V = struct { x: u32, y: u32 };
        \\const H = struct { q: *V, other: *V, list: []u32, spare: []u32 };
        \\fn turn(h: *H) void {
        \\    h.q = h.other;
        \\    h.list = h.spare;
        \\}
        \\fn field(h: *H, n: u32) void {
        \\    h.q.x = blk: {
        \\        turn(h);
        \\        if (n == 0) break :blk 9;
        \\        break :blk n;
        \\    };
        \\}
        \\fn record(h: *H, n: u32) void {
        \\    h.q.* = blk: {
        \\        turn(h);
        \\        if (n == 0) break :blk .{ .x = 9, .y = h.q.y };
        \\        break :blk .{ .x = n, .y = n };
        \\    };
        \\}
        \\fn element(h: *H, n: u32) void {
        \\    h.list[1] = blk: {
        \\        turn(h);
        \\        if (n == 0) break :blk 9;
        \\        break :blk n;
        \\    };
        \\}
        \\fn run(which: u32, n: u32) u32 {
        \\    var a: V = .{ .x = 1, .y = 2 };
        \\    var b: V = .{ .x = 3, .y = 4 };
        \\    var c = [_]u32{ 5, 6 };
        \\    var d = [_]u32{ 7, 8 };
        \\    var h: H = .{ .q = &a, .other = &b, .list = &c, .spare = &d };
        \\    if (which == 0) field(&h, n) else if (which == 1) record(&h, n) else element(&h, n);
        \\    if (b.x != 3 or b.y != 4 or d[1] != 8) return 0;
        \\    return a.x * 100 + a.y * 10 + c[1];
        \\}
        \\pub fn main() u8 {
        \\    if (run(0, 0) != 926 or run(0, 5) != 526) return 1;
        \\    if (run(1, 0) != 946 or run(1, 5) != 556) return 2;
        \\    if (run(2, 0) != 129 or run(2, 5) != 125) return 3;
        \\    return 42;
        \\}
    }}, 42);
}

test "an assigned block checks its destination's index before it runs" {
    const mismatch = try check.run(std.testing.allocator, .{ .files = &.{.{ .path = "root.zig", .bytes =
        \\fn set(xs: []u32, i: usize) u8 {
        \\    xs[i] = blk: {
        \\        if (i == 2) return 7;
        \\        break :blk 9;
        \\    };
        \\    return 8;
        \\}
        \\pub fn main() u8 {
        \\    var xs = [_]u32{ 1, 2 };
        \\    return set(&xs, 2);
        \\}
    }}, .expected = 7 }, .propagate);
    try std.testing.expectEqual(error.OutOfBounds, mismatch.?.trap);
}

test "an assignment finds its destination before its block runs" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const R = struct { x: u32, y: u64 };
        \\fn element(n: u32) u32 {
        \\    var xs = [_]?u32{ 1, 2, 3 };
        \\    var i: usize = 0;
        \\    xs[i] = blk: {
        \\        i = 2;
        \\        if (n == 0) break :blk null;
        \\        break :blk n;
        \\    };
        \\    return (xs[0] orelse 8) * 16 + xs[1].? * 4 + xs[2].?;
        \\}
        \\fn record(n: u32) u32 {
        \\    var xs = [_]?R{ null, .{ .x = 1, .y = 2 }, null };
        \\    for (0..2) |k| {
        \\        var i: usize = k;
        \\        xs[i] = blk: {
        \\            i = 2;
        \\            if (n == 0) break :blk xs[1];
        \\            break :blk .{ .x = n + @as(u32, @intCast(i + k)), .y = 1 };
        \\        };
        \\    }
        \\    if (xs[2] != null) return 0;
        \\    return xs[0].?.x * 10 + xs[1].?.x;
        \\}
        \\fn pointee(n: u32) u32 {
        \\    var a: u32 = 1;
        \\    var b: u32 = 2;
        \\    var p = &a;
        \\    p.* = blk: {
        \\        p = &b;
        \\        if (n == 0) break :blk 9;
        \\        break :blk n;
        \\    };
        \\    return a * 16 + b + p.*;
        \\}
        \\const List = struct {
        \\    items: []u32,
        \\    other: []u32,
        \\    fn swap(l: *List) void { l.items = l.other; }
        \\};
        \\fn field(n: u32) u32 {
        \\    var a = [_]u32{ 1, 2 };
        \\    var b = [_]u32{ 3, 4 };
        \\    var l: List = .{ .items = &a, .other = &b };
        \\    const list = &l;
        \\    list.items[1] = blk: {
        \\        list.swap();
        \\        if (n == 0) break :blk 9;
        \\        break :blk n + 7;
        \\    };
        \\    return a[1] * 10 + list.items[1];
        \\}
        \\pub fn main() u8 {
        \\    if (element(0) != 139 or element(4) != 75) return 1;
        \\    if (record(0) != 11 or record(3) != 56) return 2;
        \\    if (pointee(0) != 148 or pointee(5) != 84) return 3;
        \\    if (field(0) != 94 or field(3) != 104) return 4;
        \\    return 42;
        \\}
    }}, 42);
}

test "a record literal replaces an optional field by field" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const R = struct { x: u32, y: u64 };
        \\fn whole(n: u32) u64 {
        \\    var r: ?R = .{ .x = 1, .y = 2 };
        \\    r = .{ .x = @intCast(r.?.y + n), .y = r.?.x };
        \\    return r.?.x * 10 + r.?.y;
        \\}
        \\fn block(n: u32) u64 {
        \\    var r: ?R = .{ .x = 1, .y = 2 };
        \\    r = blk: {
        \\        if (n == 0) break :blk null;
        \\        break :blk .{ .x = @intCast(r.?.y), .y = r.?.x };
        \\    };
        \\    const v = r orelse return 3;
        \\    return v.x * 10 + v.y;
        \\}
        \\fn revived(n: u32) u64 {
        \\    var r: ?R = null;
        \\    r = blk: {
        \\        if (n == 0) break :blk null;
        \\        break :blk .{ .x = n, .y = if (r == null) 7 else 8 };
        \\    };
        \\    return r.?.y;
        \\}
        \\pub fn main() u8 {
        \\    if (whole(0) != 22 or whole(3) != 55) return 1;
        \\    if (block(0) != 3 or block(1) != 22) return 2;
        \\    if (revived(1) != 8) return 3;
        \\    return 42;
        \\}
    }}, 42);
}

test "a guarded break stores the record of an annotated block" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const R = struct { x: u32, y: u64 };
        \\fn maybe(n: u32) ?R { return if (n == 3) null else .{ .x = n, .y = n + 5 }; }
        \\fn fail(n: u32) !u32 { return if (n == 1) error.One else n; }
        \\fn missing(n: u32) R {
        \\    const r: R = blk: {
        \\        const v = maybe(n) orelse break :blk .{ .x = 30, .y = 4 };
        \\        if (n == 1) break :blk v;
        \\        break :blk .{ .x = 8, .y = 1 };
        \\    };
        \\    return r;
        \\}
        \\fn failed(n: u32) R {
        \\    const r: R = blk: {
        \\        const v = fail(n) catch break :blk .{ .x = 20, .y = 3 };
        \\        break :blk .{ .x = v, .y = 1 };
        \\    };
        \\    return r;
        \\}
        \\pub fn main() u8 {
        \\    if (missing(3).x != 30 or missing(1).y != 6 or missing(0).x != 8) return 1;
        \\    if (failed(1).x != 20 or failed(1).y != 3 or failed(7).x != 7) return 2;
        \\    return 42;
        \\}
    }}, 42);
}

test "an assigned block stores before its defers for a literal and after them for a value" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const R = struct { x: u32, y: u64 };
        \\const U = union(enum) { some: u32, none };
        \\fn record(n: u32) u64 {
        \\    var r: ?R = .{ .x = 1, .y = 2 };
        \\    r = blk: {
        \\        defer r = null;
        \\        if (n == 0) break :blk .{ .x = 3, .y = 4 };
        \\        break :blk .{ .x = 7, .y = 8 };
        \\    };
        \\    return if (r) |v| v.x + v.y else 3;
        \\}
        \\fn scalar(n: u32) u64 {
        \\    var r: ?u32 = 5;
        \\    r = blk: {
        \\        defer r = 6;
        \\        if (n == 0) break :blk null;
        \\        if (n == 1) break :blk r;
        \\        break :blk n;
        \\    };
        \\    return r orelse 3;
        \\}
        \\fn first() U { return .{ .some = 4 }; }
        \\fn variant(n: u32) ?U {
        \\    var r: ?U = first();
        \\    r = blk: {
        \\        if (n == 0) break :blk .none;
        \\        if (n == 1) break :blk null;
        \\        break :blk r;
        \\    };
        \\    return r;
        \\}
        \\pub fn main() u8 {
        \\    if (record(0) != 3 or record(1) != 3) return 1;
        \\    if (scalar(0) != 3 or scalar(1) != 5 or scalar(9) != 9) return 2;
        \\    if (variant(0).? != .none or variant(1) != null) return 3;
        \\    return switch (variant(2).?) { .some => |x| @intCast(x + 38), .none => 4 };
        \\}
    }}, 42);
}

test "an assigned block in a loop can continue or break the loop" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const R = struct { x: u32, y: u64 };
        \\fn run(n: u32) u32 {
        \\    var r: ?R = null;
        \\    var sum: u32 = 0;
        \\    for (0..5) |k| {
        \\        r = blk: {
        \\            if (k == 1) continue;
        \\            if (k == n + 2) break;
        \\            if (k == 0) break :blk .{ .x = 3, .y = k };
        \\            break :blk .{ .x = r.?.x + 1, .y = 1 };
        \\        };
        \\        sum += r.?.x;
        \\    }
        \\    return sum * 10 + r.?.x;
        \\}
        \\pub fn main() u8 {
        \\    if (run(0) != 33 or run(1) != 74 or run(9) != 186) return 1;
        \\    return 42;
        \\}
    }}, 42);
}

test "views of one backing overlap, equal named constants stay apart, and both follow edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\const P = struct { a: []const u8, b: []const u8, c: ?[]const u8 };
        \\const T = struct { x: u32 };
        \\const Q = struct { a: []const T, b: []const T };
        \\fn split(v: []const u8) P { return .{ .a = v[0..2], .b = v[1..], .c = v[3..] }; }
        \\fn flip(p: P) P { return .{ .a = p.b, .b = p.a[1..], .c = null }; }
        \\fn joined(p: P) bool { return p.a.ptr == p.b.ptr; }
        \\fn three(a: []const u8, b: []const u8, c: []const u8) [3][]const u8 { return .{ a[1..], b[1..], c }; }
        \\fn rows(v: []const T) Q { return .{ .a = v[1..], .b = v }; }
        \\fn known(comptime v: []const u8) usize { return v[0]; }
        \\const j: [3]u8 = .{ 7, 8, 9 };
        \\const k: [3]u8 = .{ 7, 8, 9 };
        \\export fn start() u8 {
        \\    const p = comptime first();
        \\    if (p.b.ptr != p.a.ptr + 1 or p.c.?.ptr != p.a.ptr + 3) return 1;
        \\    const q = comptime flip(p);
        \\    if (!comptime joined(q)) return 2;
        \\    if (!joined(q) or q.a.ptr != p.b.ptr or known(p.c.?) != 100) return 3;
        \\    const r = comptime three(&j, &k, &.{ 7, 8, 9 });
        \\    if (r[0].ptr != j[1..].ptr or r[1].ptr != k[1..].ptr or r[0].ptr == r[1].ptr) return 4;
        \\    if (r[2].ptr + 1 == r[0].ptr or r[2].ptr + 1 == r[1].ptr or r[2][2] != 9) return 5;
        \\    if (@intFromPtr(file.a.ptr) != @intFromPtr(file.b.ptr) + 4 or file.a.ptr != file.a.ptr) return 6;
        \\    return p.b[0] - 'a' + r[2][0] + @as(u8, @intCast(file.a[1].x)) + 25;
        \\}
        \\
    ;
    const text = "fn first() P { return split(\"abcd\"); }\n";
    const file = "const file = rows(&.{ .{ .x = 7 }, .{ .x = 8 }, .{ .x = 9 } });";
    try tests.checkSource(&s, body ++ text ++ file, "start", 42);
    try tests.checkSource(&s, body ++ "fn first() P { return split(\"afcd\"); }\n" ++ file, "start", 46);
    try tests.checkSource(&s, body ++ text ++ "const file = rows(&.{ .{ .x = 7 }, .{ .x = 8 }, .{ .x = 19 } });", "start", 52);
}

test "generated inline for rows keep the addresses of their slices" {
    inline for (.{ 0, 5, 10, 15, 18, 27, 36, 49, 63, 68, 71, 73, 86, 101, 116 }) |mask| try regression(.inline_rows, mask);
}

test "inline for rows agree with their array for named and unnamed bytes, and follow edits" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\const P = struct { a: []const u8, b: ?[]const u8 };
        \\fn row(v: []const u8) P { return .{ .a = v, .b = v[3..] }; }
        \\fn pair(v: []const u8) [2][]const u8 { return .{ v[1..], v }; }
        \\fn known(comptime v: []const u8) usize { return v[0]; }
        \\fn agree() bool { inline for (rows, 0..) |p, i| if (p.a.ptr != rows[i].a.ptr) return false; return true; }
        \\export fn start() u8 {
        \\    var sum: u8 = 0;
        \\    inline for (rows, 0..) |p, i| {
        \\        if (p.a.ptr != rows[i].a.ptr or p.b.?.ptr != p.a.ptr + 3) return 1;
        \\        const want = if (i == 0) k[0..].ptr else j[0..].ptr;
        \\        if (i < 2 and p.a.ptr != want) return 2;
        \\        if (known(p.a) != p.a[0]) return 3;
        \\        sum += p.b.?[0];
        \\    }
        \\    if (!comptime agree()) return 4;
        \\    const first = comptime pair("abcde");
        \\    const other = comptime pair("abcde");
        \\    inline for (first, other, 0..) |x, y, i| if (x.ptr != first[i].ptr or y.ptr != other[i].ptr) return 5;
        \\    if (first[0].ptr != first[1].ptr + 1 or other[0].ptr != other[1].ptr + 1) return 6;
        \\    return sum;
        \\}
        \\const j: [5]u8 = .{ 7, 8, 9, 10, 11 };
        \\
    ;
    const named = "const k: [5]u8 = .{ 7, 8, 9, 10, 11 };\n";
    const rows = "const rows = [_]P{ row(&k), row(&j), row(\"abc\\x16\"), row(\"abc\\x00\") };";
    try tests.checkSource(&s, body ++ named ++ rows, "start", 42);
    try tests.checkSource(&s, body ++ named ++ "const rows = [_]P{ row(&k), row(&j), row(\"abc\\x1a\"), row(\"abc\\x00\") };", "start", 46);
    try tests.checkSource(&s, body ++ "const k: [5]u8 = .{ 7, 8, 9, 20, 11 };\n" ++ rows, "start", 52);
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

test "generated nested recoveries carry their stores past a guarded break" {
    try regression(.recovering, 0);
    try regression(.recovering, 5);
    try regression(.recovering, 30);
    try regression(.recovering, 35);
    try regression(.recovering, 90);
    try regression(.recovering, 106);
    try regression(.recovering, 127);
}

test "a nested recovery stores inside a guarded break's operand" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn read(n: u32) error{Odd}!u32 {
        \\    return if (n % 4 == 1) error.Odd else n;
        \\}
        \\fn run(b: u32) u32 {
        \\    var sum: u32 = 0;
        \\    const got: u32 = read(b) catch outer: {
        \\        if (b % 2 == 1) break :outer read(b + 4) catch inner: {
        \\            sum += 3;
        \\            break :inner sum;
        \\        };
        \\        break :outer 7;
        \\    };
        \\    return got * 2 + sum;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate(run(1) * 3 + run(2));
        \\}
    }}, 31);
}

test "a conditional arm joins stores below its own operand" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn read(n: u32) error{Odd}!u32 {
        \\    return if (n % 4 == 1) error.Odd else n;
        \\}
        \\fn run(b: u32) u32 {
        \\    var sum: u32 = 1;
        \\    const wide: ?u32 = if (b < 8) (read(b) catch store: {
        \\        sum += 3;
        \\        break :store sum;
        \\    }) else null;
        \\    const big: f32 = if (b < 8) 0.5 else if (b == 10) 1.5 else store: {
        \\        sum += 5;
        \\        break :store 2.5;
        \\    };
        \\    const odd: bool = if (b > 4) (if (b == 5) store: {
        \\        sum += 7;
        \\        break :store sum > 9;
        \\    } else false) else true;
        \\    return (wide orelse 20) + @as(u32, @intFromFloat(big * 2)) + sum * 3 + @intFromBool(odd);
        \\}
        \\pub fn main() u8 {
        \\    return @truncate(((run(1) * 3 + run(2)) * 3 + run(5)) * 3 + run(9));
        \\}
    }}, 197);
}

test "consecutive guards break with blocks that store" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn run(b: u32) u32 {
        \\    var sum: u32 = 1;
        \\    const got: u32 = outer: {
        \\        if (b == 1) break :outer inner: {
        \\            sum += 3;
        \\            break :inner sum;
        \\        };
        \\        if (b == 2) break :outer inner: {
        \\            sum += 4;
        \\            break :inner sum * 2;
        \\        };
        \\        break :outer 7;
        \\    };
        \\    return got + sum * 5;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate((run(1) * 3 + run(2)) * 3 + run(3));
        \\}
    }}, 77);
}

test "stores under an arm's arithmetic, condition, or prong reach the join" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn read(n: u32) error{Odd}!u32 {
        \\    return if (n % 4 == 1) error.Odd else n;
        \\}
        \\fn run(b: u32) u32 {
        \\    var sum: u32 = 1;
        \\    const added: u32 = if (b < 8) 1 + sum * 2 + (read(b) catch store: {
        \\        sum += 3;
        \\        break :store sum;
        \\    }) else 7;
        \\    const tested: u32 = if (b != 2) (if (store: {
        \\        sum += 1;
        \\        break :store sum > 3;
        \\    }) 5 else 6) else 9;
        \\    const picked: u32 = if (b > 1) switch (b) {
        \\        2, 9 => read(b) catch store: {
        \\            sum += 5;
        \\            break :store sum * 2;
        \\        },
        \\        else => 3,
        \\    } else 4;
        \\    return added + tested * 2 + picked * 3 + sum * 5;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate((run(1) * 3 + run(2)) * 3 + run(9));
        \\}
    }}, 172);
}

test "a comptime guard reads the variable its operand stores" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn read(n: u32) error{Odd}!u32 {
        \\    return if (n % 4 == 1) error.Odd else n;
        \\}
        \\fn run(b: u32) u32 {
        \\    var sum: u32 = 1;
        \\    const got: u32 = read(b) catch outer: {
        \\        if (b % 8 == sum % 8) break :outer read(b + 4) catch inner: {
        \\            sum += 3;
        \\            break :inner sum;
        \\        };
        \\        break :outer 7;
        \\    };
        \\    return got * 7 + sum * 5;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate(comptime (run(1) * 3 + run(5)));
        \\}
    }}, 198);
}

test "generated enum catch handles both live and eliminated value breaks" {
    inline for (.{ 0, 4, 9, 14, 31, 36, 49, 55, 60 }) |mask| try regression(.enum_catch, mask);
}

test "a live catch break must yield the declared enum, even when its tags match" {
    try expectRun(
        \\const E = enum { a, b };
        \\const Other = enum { a, b };
        \\const S = struct { b: E };
        \\fn get(n: u8) !E { return if (n > 5) error.End else .a; }
        \\fn run(n: u8) !S {
        \\    var s: S = undefined;
        \\    s.b = get(n) catch |err| blk: {
        \\        if (n == 6) break :blk Other.b;
        \\        return err;
        \\    };
        \\    return s;
        \\}
        \\pub fn main() u8 { const s = run(6) catch return 0; return @intFromEnum(s.b); }
    , error.TypeMismatch);
}

test "a write before a guarded catch break survives both exits" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn get(n: u8) !u8 {
        \\    if (n > 5) return error.End;
        \\    return 4;
        \\}
        \\fn run(n: u8) !u8 {
        \\    var w: u8 = 1;
        \\    const e = get(n) catch brk: {
        \\        w = 9;
        \\        if (n == 7) break :brk 3;
        \\        return error.B;
        \\    };
        \\    return w + e;
        \\}
        \\pub fn main() u8 {
        \\    const lost: u8 = run(6) catch |err| if (err == error.B) 2 else 1;
        \\    return (run(2) catch 0) + (run(7) catch 0) * 3 + lost * 50;
        \\}
    }}, 141);
}

test "an enum catch keeps its write past a guarded break" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const E = enum { x, y };
        \\fn get(n: u8) !E {
        \\    if (n > 5) return error.End;
        \\    return .x;
        \\}
        \\fn run(n: u8) !u8 {
        \\    var w: u8 = 1;
        \\    const e: E = get(n) catch |err| brk: {
        \\        w = 9;
        \\        if (n == 7) break :brk .y;
        \\        return err;
        \\    };
        \\    return if (e == .y) w + 20 else w;
        \\}
        \\pub fn main() u8 {
        \\    const lost: u8 = run(6) catch |err| if (err == error.End) 2 else 3;
        \\    return (run(2) catch 0) + (run(7) catch 0) * 3 + lost * 50;
        \\}
    }}, 188);
}

test "generated catch keeps its write past guarded breaks and an early return" {
    inline for (.{ 0, 9, 18, 39, 78, 93, 123 }) |mask| try regression(.written_catch, mask);
}

test "generated inline catch returns past the variable it wrote" {
    inline for (.{ 0, 5, 11, 22, 31 }) |mask| try regression(.expanded_catch, mask);
}

test "an inline enum catch writes between its guards" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const E = enum { x, y, z };
        \\fn get(n: u8) !E {
        \\    if (n > 5) return error.End;
        \\    return .x;
        \\}
        \\inline fn run(n: u8) !u8 {
        \\    var w: u8 = 1;
        \\    const e: E = get(n) catch |err| brk: {
        \\        w = 2;
        \\        if (n == 7) break :brk .y;
        \\        w += 1;
        \\        if (n == 8) break :brk .z;
        \\        w += 5;
        \\        return err;
        \\    };
        \\    return w * 3 + @backingInt(e);
        \\}
        \\fn check(n: u8) u8 {
        \\    return run(n) catch |err| if (err == error.End) 4 else 5;
        \\}
        \\pub fn main() u8 {
        \\    return check(2) + check(6) * 3 + check(7) * 5 + check(8) * 9;
        \\}
    }}, 149);
}

test "generated captured errors convert to a typed destination" {
    try regression(.converting, 0);
    try regression(.converting, 7);
    try regression(.converting, 26);
    try regression(.converting, 45);
    try regression(.converting, 60);
    try regression(.converting, 78);
    try regression(.converting, 127);
}

test "a captured error's expression supplies a typed constant" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Fail = error{ Early, Late };
        \\fn read(n: u32) Fail!u32 {
        \\    return if (n % 4 != 1) n else if (n > 12) error.Late else error.Early;
        \\}
        \\fn run(n: u32) u32 {
        \\    const got: u32 = read(n) catch |err| if (err == error.Early) 3 else 4;
        \\    const late: u32 = read(n) catch |err| @intFromBool(err == error.Late);
        \\    return got * 5 + late;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate((run(1) * 3 + run(2)) * 3 + run(13));
        \\}
    }}, 192);
}

test "typed captures reach variables, assignments, and casts" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Fail = error{ Early, Late };
        \\fn read(n: u32) Fail!u32 {
        \\    return if (n % 4 != 1) n else if (n > 12) error.Late else error.Early;
        \\}
        \\fn run(n: u32) u64 {
        \\    var sum: u32 = 1;
        \\    var got: u64 = read(n) catch |err| if (err == error.Early) 1 << 33 else 4;
        \\    got += 1;
        \\    got = read(n + 4) catch |err| got + @intFromBool(err == error.Late);
        \\    const last = @as(u64, read(n) catch |err| found: {
        \\        sum += 3;
        \\        if (err == error.Late) break :found got;
        \\        break :found sum;
        \\    });
        \\    return (got >> 30) + got % 100 + last * 3 + sum;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate((run(1) *% 3 +% run(2)) *% 3 +% run(13) *% 5 +% run(9));
        \\}
    }}, 70);
}

test "typed captures recover enums and strings" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Fail = error{ Early, Late };
        \\const Kind = enum { first, second, third };
        \\fn read(n: u32) Fail!u32 {
        \\    return if (n % 4 != 1) n else if (n > 12) error.Late else error.Early;
        \\}
        \\fn kind(n: u32) Fail!Kind {
        \\    return if (try read(n) > 5) .second else .first;
        \\}
        \\fn name(n: u32) Fail![]const u8 {
        \\    return if (try read(n) > 5) "seven" else "two";
        \\}
        \\fn run(n: u32) u32 {
        \\    const which: Kind = kind(n) catch |err| if (err == error.Late) .third else .second;
        \\    const text: []const u8 = name(n) catch |err| if (err == error.Late) "late" else "e";
        \\    const size: f32 = @floatFromInt(text.len);
        \\    const half: f32 = if (n == 2) 1 else size / 2;
        \\    return @as(u32, @backingInt(which)) * 40 + @as(u32, @intCast(text.len)) * 5 + text[0] + @as(u32, @intFromFloat(half));
        \\}
        \\pub fn main() u8 {
        \\    return @truncate(((run(1) * 3 + run(2)) * 3 + run(13)) * 3 + run(7));
        \\}
    }}, 54);
}

test "a break out of nested loops keeps its operand's store" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn read(n: u32) error{Odd}!u32 {
        \\    return if (n % 4 == 1) error.Odd else n;
        \\}
        \\fn run(n: u32) u32 {
        \\    var sum: u32 = 1;
        \\    const got: u32 = found: {
        \\        for (0..2) |i| {
        \\            for (0..3) |j| {
        \\                if (i + j == n) break :found read(n) catch inner: {
        \\                    sum += 3;
        \\                    break :inner sum;
        \\                };
        \\            }
        \\        }
        \\        break :found 7;
        \\    };
        \\    return got * 7 + sum * 5;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate((run(1) * 3 + run(2)) * 3 + run(9));
        \\}
    }}, 31);
}

test "a loop's break operand stores in a recovery or prong" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn read(n: u32) error{ Early, Late }!u32 {
        \\    return if (n % 4 != 1) n else if (n > 12) error.Late else error.Early;
        \\}
        \\fn run(n: u32) u32 {
        \\    var sum: u32 = 1;
        \\    var hits: u32 = 0;
        \\    const got: ?u32 = for (0..4) |i| {
        \\        defer hits += 1;
        \\        if (i == n % 8) break 1 + (read(n) catch |err| inner: {
        \\            sum += if (err == error.Late) 5 else 3;
        \\            break :inner sum;
        \\        });
        \\    } else null;
        \\    const last: u32 = for (0..3) |i| {
        \\        if (i + 4 == n % 8) break switch (n) {
        \\            13 => inner: {
        \\                sum *= 2;
        \\                break :inner sum;
        \\            },
        \\            else => n,
        \\        };
        \\    } else 2;
        \\    return (got orelse 50) * 7 + last * 3 + sum * 5 + hits;
        \\}
        \\pub fn main() u8 {
        \\    return @truncate((run(1) * 3 + run(2)) * 3 + run(13) * 5 + run(4));
        \\}
    }}, 77);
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

test "generated noinline bodies take declared pointers and unions as type arguments" {
    // Struct pointers, union pointers and a union, with an inferred set.
    inline for (.{ 0, 1, 2, 16, 17, 18, 19 }) |mask| try regression(.pointed, mask);
    // A second body saves and returns the result, first with an open set.
    inline for (.{ 4, 6, 20, 23 }) |mask| try regression(.pointed, mask + 64);
    inline for (.{ 67, 82, 240 }) |mask| try regression(.pointed, mask);
}

test "a noinline body returns the error its saved call failed with" {
    inline for (.{
        .{ "u32", "7", "p" },
        .{ "*const u32", "&word", "p.*" },
        .{ "*H", "&held", "p.n" },
        .{ "?*H", "&held", "p.?.n" },
        .{ "*U", "&chosen", "p.n" },
        .{ "U", "chosen", "p.n" },
    }) |case| {
        errdefer print("payload {s}\n", .{case[0]});
        const get = "noinline fn get(k: u32) !" ++ case[0] ++ " { if (k == 0) return error.Big; if (k == 1) return error.Mid; return " ++ case[1] ++ "; }\n";
        try written(&.{.{ .path = "root.zig", .bytes =
            \\const H = struct { n: u32 };
            \\const U = union(enum) { n: u32, none };
            \\var word: u32 = 7;
            \\var held: H = .{ .n = 7 };
            \\var chosen: U = .{ .n = 7 };
            \\
        ++ get ++ "noinline fn call(k: u32) !" ++ case[0] ++ " { const out = get(k); return out; }\n" ++
            "fn code(k: u32) u32 { return if (call(k)) |p| " ++ case[2] ++ " else |e| if (e == error.Big) 1 else if (e == error.Mid) 2 else 3; }\n" ++
            "pub fn main() u8 { return @intCast(code(0) * 100 + code(1) * 10 + code(2)); }\n" }}, 127);
    }
}

test "a noinline body reflects on a union argument and recurses with its type" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const U = union(enum) { n: u32, none };
        \\var chosen: U = .{ .n = 40 };
        \\noinline fn same(u: anytype) @TypeOf(u) { return u; }
        \\noinline fn sum(comptime T: type, x: T, k: u32) u32 {
        \\    return if (k == 0) x.n else sum(T, x, k - 1) + 1;
        \\}
        \\pub fn main() u8 {
        \\    if (same(chosen).n != 40) return 1;
        \\    same(&chosen).* = .{ .n = 39 };
        \\    return @intCast(sum(*U, &chosen, 2) + sum(U, .{ .n = 0 }, 1));
        \\}
    }}, 42);
}

test "a comptime call takes the type of a literal with a runtime array" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn n(comptime T: type) usize { return @sizeOf(T); }
        \\pub fn main() u8 {
        \\    var r: [2]u16 = .{ 1, 2 };
        \\    _ = &r;
        \\    const v = .{ .b = r };
        \\    const size = comptime n(@TypeOf(v));
        \\    return @intCast(size + v.b[1] + 36);
        \\}
    }}, 42);
}

test "generated literal types keep runtime fields across comptime calls" {
    inline for (0..8) |field| {
        inline for (.{ 0, 8, 7 << 4, 13 << 4 }) |rest| try regression(.anonymous_arg, field | rest);
    }
}

test "a queried literal keeps the types of its fields" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const E = enum(u8) { a, b, c };
        \\const U = union(enum) { n: u32, none };
        \\const S = struct { x: u16, y: u16 = 3 };
        \\fn is(comptime T: type, comptime name: []const u8, comptime F: type) bool { return @FieldType(T, name) == F; }
        \\pub fn main() u8 {
        \\    var a: [2]u16 = .{ 1, 2 }; _ = &a;
        \\    var e: ?E = .c; _ = &e;
        \\    var u: U = .{ .n = 4 }; _ = &u;
        \\    var s: [2]S = .{ .{ .x = 1 }, .{ .x = 2 } }; _ = &s;
        \\    const v = .{ .a = a, .e = e, .u = u, .s = s };
        \\    const T = @TypeOf(v);
        \\    if (!comptime is(T, "a", [2]u16)) return 1;
        \\    if (comptime is(T, "a", [2]i16)) return 2;
        \\    if (!comptime is(T, "e", ?E)) return 3;
        \\    if (comptime is(T, "e", ?u8)) return 4;
        \\    if (!comptime is(T, "u", U)) return 5;
        \\    if (!comptime is(T, "s", [2]S)) return 6;
        \\    if (comptime is(T, "s", [3]S)) return 7;
        \\    return 42;
        \\}
    }}, 42);
}

test "only a literal's own constants make its array fields comptime" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\fn n(comptime T: type) usize { return @sizeOf(T); }
        \\const table: [2]u16 = .{ 1, 2 };
        \\pub fn main() u8 {
        \\    const typed: [2]u16 = .{ 1, 2 };
        \\    var moved = [2]u16{ 1, 2 }; _ = &moved;
        \\    var q: u16 = 1; _ = &q;
        \\    const mixed = [2]u16{ q, 2 };
        \\    if (comptime n(@TypeOf(.{ .b = table })) != 0) return 1;
        \\    const a = .{ .b = typed, .c = @as(u8, 1) };
        \\    if (comptime n(@TypeOf(a)) != 0) return 2;
        \\    const b = .{ .b = moved };
        \\    if (comptime n(@TypeOf(b)) != 4) return 3;
        \\    const c = .{ .b = mixed };
        \\    if (comptime n(@TypeOf(c)) != 4) return 4;
        \\    return @intCast(a.b[1] + b.b[1] + c.b[1] + 36);
        \\}
    }}, 42);
}

test "a literal that holds a binding's address reads later writes" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const S = struct { x: u16, y: u16 = 3 };
        \\fn n(comptime T: type) usize { return @sizeOf(T); }
        \\pub fn main() u8 {
        \\    var h: S = .{ .x = 5 };
        \\    const named = .{ .b = &h, .c = @as(u8, 1) };
        \\    const r = &h;
        \\    const tuple = .{ r, @as(u8, 1) };
        \\    const copy = .{ .b = h };
        \\    h.x = 9;
        \\    if (comptime n(@TypeOf(named)) != 8) return 1;
        \\    if (comptime n(@TypeOf(copy)) != 4) return 2;
        \\    return @intCast(named.b.x + tuple[0].x + copy.b.x + 19);
        \\}
    }}, 42);
}

test "an edit to a runtime field's type reaches a comptime query of its literal" {
    var s = Session.init(std.testing.allocator);
    defer s.deinit();
    const query = "const E = enum { x, y };\nfn n(comptime T: type) usize { return @sizeOf(T); }\n";
    const head = query ++ "export fn start() u32 {\n    var r: ";
    const tail = " _ = &r;\n    const v = .{ .b = r, .a = @as(u8, 1) };\n    return comptime n(@TypeOf(v));\n}\n";
    try tests.checkSource(&s, head ++ "[2]u16 = .{ 1, 2 };" ++ tail, "start", 4);
    try tests.checkSource(&s, head ++ "[3]u16 = .{ 1, 2, 3 };" ++ tail, "start", 6);
    try tests.checkSource(&s, head ++ "?u32 = 1;" ++ tail, "start", 8);
    try tests.checkSource(&s, head ++ "?E = .y;" ++ tail, "start", 2);
    try tests.checkSource(&s, head ++ "[2]u16 = .{ 1, 2 };" ++ tail, "start", 4);
    // The queried function is not the edited one here.
    const alias = "const E = u8;\nfn n(comptime T: type) usize { return @sizeOf(T) + 1; }\n";
    try tests.checkSource(&s, alias ++ head[query.len..] ++ "[2]u16 = .{ 1, 2 };" ++ tail, "start", 5);
}

test "a declared pointer argument keeps its qualifiers and its declaration" {
    const head =
        \\const H = struct { n: u32 };
        \\const J = struct { n: u32 };
        \\const U = union(enum) { n: u32, none };
        \\const W = union(enum) { n: u32, none };
        \\var h: H = .{ .n = 42 };
        \\var j: J = .{ .n = 42 };
        \\var u: U = .{ .n = 42 };
        \\var w: W = .{ .n = 42 };
        \\const fixed_h: H = .{ .n = 42 };
        \\const fixed_u: U = .{ .n = 42 };
        \\
    ;
    // The first operand of each row is legal and the second is not.
    inline for (.{ "noinline fn", "fn" }) |body| inline for (.{
        .{ "*H", "&h", "&j" },
        .{ "*H", "&h", "&fixed_h" },
        .{ "*const H", "&h", "&j" },
        .{ "*U", "&u", "&w" },
        .{ "*U", "&u", "&fixed_u" },
        .{ "U", "u", "w" },
    }) |case| {
        errdefer print("{s} of {s} from {s}\n", .{ body, case[0], case[2] });
        const get = body ++ " get(comptime T: type, x: T) u32 { return x.n; }\npub fn main() u8 { return @intCast(get(" ++ case[0] ++ ", ";
        const back = body ++ " get(comptime T: type) error{Bad}!T { return ";
        const tail = "; }\npub fn main() u8 { const p = get(" ++ case[0] ++ ") catch return 1; return @intCast(p.n); }\n";
        try written(&.{.{ .path = "root.zig", .bytes = head ++ get ++ case[1] ++ ")); }\n" }}, 42);
        try written(&.{.{ .path = "root.zig", .bytes = head ++ back ++ case[1] ++ tail }}, 42);
        inline for (.{ get ++ case[2] ++ ")); }\n", back ++ case[2] ++ tail }) |source| {
            const files: []const File = &.{.{ .path = "root.zig", .bytes = head ++ source }};
            try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = files, .expected = 42 }, .propagate));
        }
    };
}

test "noinline pointer specializations follow their declarations" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const small = "const H = struct { n: u32 };\nconst J = struct { n: u32 };\nconst U = union(enum) { n: u32, none };\n";
    const moved = "const H = struct { pad: u64 = 9, n: u32 };\nconst J = struct { n: u32 };\nconst U = union(enum) { n: u32, none };\n";
    const wide = "const H = struct { n: u32 };\nconst J = struct { n: u32 };\nconst U = union(enum) { none, wide: [3]u64, n: u32 };\n";
    const tail =
        \\noinline fn get(comptime T: type, x: T) u32 { return x.n; }
        \\export fn start() u32 {
        \\    var h: H = .{ .n = 1 };
        \\    var j: J = .{ .n = 20 };
        \\    var u: U = .{ .n = 300 };
        \\    _ = .{ &h, &j, &u };
        \\    return get(*H, &h) + get(*const H, &h) + get(*J, &j) + get(*U, &u) + get(U, u) + get(*H, &h);
        \\}
    ;
    // One unit for each distinct type argument, and one for start.
    inline for (.{ small, moved, wide, small }) |types| {
        try tests.checkSource(&s, types ++ tail, "start", 623);
        try std.testing.expectEqual(6, s.committed.?.units.count());
    }
}

test "generated nullable pointers to a type argument keep null apart" {
    // Every branch over a struct and a union, noinline.
    inline for (.{ 0, 4, 8, 12, 1, 5, 9, 13 }) |mask| try regression(.nullable_arg, mask);
    // Selected, stored and forwarded arguments, then a returned pointer.
    inline for (.{ 17, 19, 33, 49, 64, 65, 67 }) |mask| try regression(.nullable_arg, mask);
    // A const pointee, and an expanded body.
    inline for (.{ 128, 129, 130, 256, 257, 268, 269 }) |mask| try regression(.nullable_arg, mask);
}

test "a nullable pointer reaches a factory method and an error result" {
    inline for (.{ "struct { n: u32 }", "union(enum) { none, n: u32 }" }) |layout| {
        try written(&.{.{ .path = "root.zig", .bytes = "const H = " ++ layout ++ ";\n" ++
            \\fn Box(comptime T: type) type {
            \\    return struct {
            \\        noinline fn read(p: ?*T) u32 { return if (p) |v| v.n else 1; }
            \\    };
            \\}
            \\noinline fn need(comptime T: type, p: ?*T) error{Nil}!*T { return p orelse error.Nil; }
            \\noinline fn same(comptime T: type, p: ?*T, q: ?*T) bool { return p == q; }
            \\pub fn main() u8 {
            \\    var h: H = .{ .n = 20 };
            \\    _ = &h;
            \\    if (need(H, null)) |_| return 1 else |e| if (e != error.Nil) return 2;
            \\    if (!same(H, null, null) or same(H, &h, null) or !same(H, &h, &h)) return 3;
            \\    const p = need(H, &h) catch return 4;
            \\    return @intCast(p.n + Box(H).read(&h) + Box(H).read(null) + 1);
            \\}
        }}, 42);
    }
}

test "a nullable pointer rejects illegal conversions" {
    const head =
        \\const H = struct { n: u32 };
        \\const J = struct { n: u32 };
        \\const U = union(enum) { n: u32, none };
        \\const W = union(enum) { n: u32, none };
        \\var h: H = .{ .n = 42 };
        \\var j: J = .{ .n = 42 };
        \\var u: U = .{ .n = 42 };
        \\var w: W = .{ .n = 42 };
        \\const fixed_h: H = .{ .n = 42 };
        \\const fixed_u: U = .{ .n = 42 };
        \\
    ;
    const read = "return if (p) |v| v.n else 1;";
    const narrow = "const q: ?*T = p; return if (q) |v| v.n else 1;";
    // Each row names the legal argument, then the illegal ones.
    inline for (.{ "noinline fn", "fn" }) |body| inline for (.{
        .{ "H", "?*T", read, "&h", .{ "&j", "&fixed_h", "h", "@as(?*const H, &h)", "@as(?*J, &j)" } },
        .{ "U", "?*T", read, "&u", .{ "&w", "&fixed_u", "u", "@as(?*const U, &u)", "@as(?*W, &w)" } },
        .{ "H", "?*const T", read, "&h", .{ "&j", "@as(?*const J, &j)" } },
        .{ "U", "?*const T", read, "&u", .{ "&w", "@as(?*const W, &w)" } },
        .{ "H", "*T", "return p.n;", null, .{ "null", "@as(?*H, &h)" } },
        .{ "U", "*T", "return p.n;", null, .{ "null", "@as(?*U, &u)" } },
        .{ "H", "?*align(16) T", read, "null", .{"&h"} },
        .{ "U", "?*align(16) T", read, "null", .{"&u"} },
        .{ "H", "?*const T", narrow, null, .{"&h"} },
        .{ "U", "?*const T", narrow, null, .{"&u"} },
    }) |case| {
        const get = head ++ body ++ " get(comptime T: type, p: " ++ case[1] ++ ") u32 { " ++ case[2] ++ " }\npub fn main() u8 { return @intCast(get(" ++ case[0] ++ ", ";
        if (@TypeOf(case[3]) != @TypeOf(null)) {
            const absent = comptime std.mem.eql(u8, case[3], "null");
            try written(&.{.{ .path = "root.zig", .bytes = get ++ case[3] ++ ")); }\n" }}, if (absent) 1 else 42);
        }
        inline for (case[4]) |arg| {
            errdefer print("{s} of {s} from {s}\n", .{ body, case[1], arg });
            const files: []const File = &.{.{ .path = "root.zig", .bytes = get ++ arg ++ ")); }\n" }};
            try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = files, .expected = 42 }, .propagate));
        }
    };
}

test "a union address keeps its alignment as a pointer argument" {
    const head = "const U = union(enum) { n: u32, none };\nnoinline fn get(p: *align(16) U) u32 { return p.n; }\npub fn main() u8 { return @intCast(get(&u)); }\n";
    try written(&.{.{ .path = "root.zig", .bytes = head ++ "var u: U align(16) = .{ .n = 42 };\n" }}, 42);
    // The declaration's alignment also places the global.
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const U = union(enum) { n: u8, none };
        \\var a: u8 = 1;
        \\var u: U align(64) = .{ .n = 1 };
        \\var b: u8 = 1;
        \\var v: U align(64) = .{ .n = 42 };
        \\pub fn main() u8 {
        \\    _ = .{ &a, &b };
        \\    if (@intFromPtr(&u) % 64 != 0 or @intFromPtr(&v) % 64 != 0) return 1;
        \\    return v.n;
        \\}
    }}, 42);
    const files: []const File = &.{.{ .path = "root.zig", .bytes = head ++ "var u: U = .{ .n = 42 };\n" }};
    try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = files, .expected = 42 }, .propagate));
}

test "nullable pointer specializations follow their declarations" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const small = "const H = struct { n: u32 };\nconst U = union(enum) { n: u32, none };\n";
    const moved = "const H = struct { pad: u64 = 9, n: u32 };\nconst U = union(enum) { n: u32, none };\n";
    const wide = "const H = struct { n: u32 };\nconst U = union(enum) { none, wide: [3]u64, n: u32 };\n";
    const tail =
        \\ }
        \\export fn start() u32 {
        \\    var h: H = .{ .n = 20 };
        \\    var u: U = .{ .n = 300 };
        \\    _ = .{ &h, &u };
        \\    return get(H, &h) + get(H, null) + get(U, &u) + get(U, null);
        \\}
    ;
    const get = "noinline fn get(comptime T: type, p: ?*T) u32 { return if (p) |v| v.n else ";
    // Null and an address share the unit of their type argument.
    inline for (.{ .{ small, "1;", 322 }, .{ moved, "1;", 322 }, .{ wide, "1;", 322 }, .{ wide, "2;", 324 }, .{ small, "1;", 322 } }) |case| {
        try tests.checkSource(&s, case[0] ++ get ++ case[1] ++ tail, "start", case[2]);
        try std.testing.expectEqual(3, s.committed.?.units.count());
    }
}

test "a write through a nullable packed pointer keeps its neighbors" {
    // Each action once on every carrier, across the branches.
    inline for (0..8) |action| inline for (0..4) |shape| {
        const branch = (action + shape) % 4;
        try regression(.packed_write, shape | branch << 2 | action << 4 | (action + shape / 2) % 2 << 7 | shape % 2 << 8);
    };
    // A compound write through p.? checks p, and names it twice.
    const files: []const File = &.{.{ .path = "root.zig", .bytes =
        \\const K = packed struct { a: u4 = 1, n: u12 };
        \\noinline fn add(p: ?*K) void { p.?.n += 1; }
        \\pub fn main() u8 { add(null); return 42; }
    }};
    const mismatch = (try check.run(std.testing.allocator, .{ .files = files, .expected = 42 }, .propagate)).?;
    try std.testing.expectEqual(error.ReachedUnreachable, mismatch.trap);
}

test "a packed literal reads the fields it already stored" {
    const head =
        \\const N = packed struct { lo: u4, hi: u4 = 9 };
        \\const K = packed struct { a: u4 = 1, n: u12, i: N = .{ .lo = 5, .hi = 6 } };
        \\const W = packed struct(u160) { a: u4 = 1, n: u12, i: N = .{ .lo = 5, .hi = 6 }, w: u108 = 77, t: u28 = 8 };
        \\
    ;
    inline for (.{ "K", "W" }) |ty| inline for (.{
        // The literal, then a, n, i.lo and i.hi after it, from 3, 42, 2 and 11.
        .{ ".{ .a = @truncate(v.n), .n = v.a }", "10, 10, 5, 6" },
        .{ ".{ .n = v.a, .a = @truncate(v.n) }", "3, 3, 5, 6" },
        .{ ".{ .n = @as(u12, v.a) + v.i.lo }", "1, 5, 5, 6" },
        .{ ".{ .n = 600, .i = .{ .lo = @truncate(v.n), .hi = v.i.lo }, .a = v.i.hi }", "8, 600, 8, 8" },
        .{ ty ++ "{ .a = @truncate(v.n), .n = v.a }", "10, 3, 5, 6" },
    }) |case| {
        inline for (.{ "v: *" ++ ty ++ ") void { ", "p: ?*" ++ ty ++ ") void { if (p) |v| " }) |open| {
            try written(&.{.{ .path = "root.zig", .bytes = head ++ "noinline fn set(" ++ open ++ "v.* = " ++ case[0] ++ "; }\n" ++
                "pub fn main() u8 {\n    var h: " ++ ty ++ " = .{ .a = 3, .n = 42, .i = .{ .lo = 2, .hi = 11 } };\n    set(&h);\n" ++
                "    const want: [4]u32 = .{ " ++ case[1] ++ " };\n" ++
                "    if (h.a != want[0]) return 1;\n    if (h.n != want[1]) return 2;\n    if (h.i.lo != want[2]) return 3;\n    if (h.i.hi != want[3]) return 4;\n" ++
                (if (comptime std.mem.eql(u8, ty, "W")) "    if (h.w != 77 or h.t != 8) return 5;\n" else "") ++ "    return 42;\n}\n" }}, 42);
        }
        // A nested literal stores into its parent the same way.
        inline for (.{ "v", "x" }) |dest| try written(&.{.{ .path = "root.zig", .bytes = head ++ "noinline fn set(v: *" ++ ty ++ ") void {\n    var x = v.*;\n    _ = &x;\n    " ++
            dest ++ ".i = .{ .lo = " ++ dest ++ ".i.hi, .hi = " ++ dest ++ ".i.lo };\n    " ++ (if (dest[0] == 'x') "v.* = x;" else "") ++ "\n}\n" ++
            "pub fn main() u8 {\n    var h: " ++ ty ++ " = .{ .a = 3, .n = 42, .i = .{ .lo = 2, .hi = 11 } };\n    set(&h);\n" ++
            "    if (h.a != 3 or h.i.lo != 11 or h.i.hi != 11) return 1;\n    return @intCast(h.n);\n}\n" }}, 42);
    };
}

test "a nullable packed pointer rejects illegal writes and copies" {
    const head =
        \\const K = packed struct { a: u4 = 1, n: u12 };
        \\const L = packed struct { a: u4 = 1, n: u12 };
        \\
    ;
    inline for (.{ "noinline fn", "fn" }) |body| inline for (.{
        .{ "?*T", "if (p) |v| v.n = 42;", null },
        .{ "?*const T", "if (p) |v| v.n = 1;", error.TypeMismatch },
        .{ "?*const T", "if (p) |v| v.n += 1;", error.TypeMismatch },
        .{ "?*const T", "if (p) |v| v.* = .{ .n = 1 };", error.TypeMismatch },
        .{ "?*const T", "if (p) |v| { const n = &v.n; n.* = 1; }", error.TypeMismatch },
        .{ "?*T", "if (p) |v| v.* = L{ .n = 1 };", error.TypeMismatch },
        .{ "?*T", "if (p) |v| { const c: L = v.*; _ = c; }", error.TypeMismatch },
        .{ "?*T", "if (p) |v| { const c = v.*; c.n = 1; }", error.TypeMismatch },
        .{ "?*T", "if (p) |v| v.n = 4096;", error.OutOfRange },
        .{ "?*T", "if (p) |v| v.zz = 1;", error.MissingMember },
        .{ "?*T", "if (p) |v| v.* = .{ .a = 1 };", error.MissingMember },
        .{ "?*T", "if (p) |v| v.* = .{ .n = 1, .q = 2 };", error.MissingMember },
        .{ "?*T", "p.n = 1;", error.TypeMismatch },
        .{ "?*T", "const c = p.*; _ = c;", error.TypeMismatch },
    }) |case| {
        errdefer print("{s}: {s}\n", .{ case[0], case[1] });
        const files: []const File = &.{.{ .path = "root.zig", .bytes = head ++ body ++ " set(comptime T: type, p: " ++ case[0] ++ ") void { " ++ case[1] ++ " }\npub fn main() u8 {\n    var h: K = .{ .n = 40 };\n    set(K, @as(" ++ (comptime case[0][0 .. case[0].len - 1]) ++ "K, &h));\n    return @intCast(h.n);\n}\n" }};
        if (@TypeOf(case[2]) == @TypeOf(null))
            try written(files, 42)
        else
            try std.testing.expectError(case[2], check.run(std.testing.allocator, .{ .files = files, .expected = 42 }, .propagate));
    };
}

test "nullable packed writes follow the carrier they change" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const tail =
        \\
        \\noinline fn set(comptime T: type, p: ?*T) void { if (p) |v| { const c = v.*; v.* = .{ .n = c.n + 2 }; } }
        \\export fn start() u32 {
        \\    var k: K = .{ .a = 3, .n = 20 };
        \\    set(K, null);
        \\    set(K, &k);
        \\    return @as(u32, k.a) * 100 + @as(u32, @intCast(k.n));
        \\}
    ;
    inline for (.{
        .{ "const K = packed struct { a: u4 = 1, n: u12 };", 122 },
        .{ "const K = packed struct { n: u12, a: u4 = 1 };", 122 },
        .{ "const K = packed struct { n: u12, a: u4 = 2 };", 222 },
        .{ "const K = packed struct { pad: u30 = 0, n: u40, a: u9 = 2 };", 222 },
        .{ "const K = packed struct { a: u4 = 1, n: u12 };", 122 },
    }) |case| {
        try tests.checkSource(&s, case[0] ++ tail, "start", case[1]);
        try std.testing.expectEqual(2, s.committed.?.units.count());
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

test "a forwarded union keeps the declaring module's captures and methods" {
    try regression(.forwarded_union, 1);
    try regression(.forwarded_union, 7);
    try regression(.forwarded_union, 31);
}

test "a recursive type argument keeps the union's tag width and values in the result frame" {
    try regression(.recursive_tag, 5);
    try regression(.recursive_tag, 18);
    try regression(.recursive_tag, 32);
    try regression(.recursive_tag, 55);
    try regression(.recursive_tag, 70);
    try regression(.recursive_tag, 96);
    try regression(.recursive_tag, 192);
    try regression(.recursive_tag, 230);
    try regression(.recursive_tag, 288);
    try regression(.recursive_tag, 289);
    try regression(.recursive_tag, 318);
    try regression(.recursive_tag, 355);
    try regression(.recursive_tag, 417);
    try regression(.recursive_tag, 486);
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const U = union(enum(u16)) { a: u8 = 1, b: u8 = 513 };
        \\noinline fn make(T: type, n: u8) T { return @unionInit(T, "b", n); }
        \\pub fn main() u8 {
        \\    const v = make(U, 42);
        \\    if (@intFromEnum(v) != 513) return 1;
        \\    return v.b;
        \\}
    }}, 42);
}

test "a signed union discriminant survives a switch with a payload capture" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const U = union(enum(i16)) { low: u8 = -513, high: u8 = 257 };
        \\noinline fn make(T: type, n: u8) T {
        \\    if (n < 5) return .{ .low = n };
        \\    return .{ .high = n };
        \\}
        \\fn read(n: u8) u8 {
        \\    const v = make(U, n);
        \\    return switch (v) { .low => |x| x * 10, .high => |x| x };
        \\}
        \\pub fn main() u8 { return read(3) + read(12); }
    }}, 42);
}

test "a labeled catch in an inlined call recovers an enum or returns its error" {
    inline for (.{ "false", "n == 7" }, .{ 100, 42 }) |guard, expected| {
        try written(&.{.{ .path = "root.zig", .bytes =
            \\const E = enum(i16) { x = -3, y = 900, z = 7 };
            \\const S = struct { a: u8, b: E, c: u8 };
            \\fn get(T: type, n: u8) !T {
            \\    if (n > 5) return error.End;
            \\    return if (n == 2) .y else .x;
            \\}
            \\fn read(T: type, n: u8) !T {
            \\    var r: T = undefined;
            \\    r.a = 11;
            \\    r.c = 22;
            \\    r.b = get(E, n) catch |err| brk: {
        ++ "\n        if (" ++ guard ++ ") break :brk .z;\n" ++
            \\        return err;
            \\    };
            \\    return r;
            \\}
            \\fn check(n: u8, want: E) bool {
            \\    const r = read(S, n) catch return false;
            \\    return r.a == 11 and r.b == want and r.c == 22;
            \\}
            \\pub fn main() u8 {
            \\    if (!check(1, .x) or !check(2, .y) or check(6, .x)) return 1;
            \\    return if (check(7, .z)) 42 else 100;
            \\}
        }}, expected);
    }
}

test "a branch in a type argument does not recursively evaluate the surrounding call" {
    try regression(.type_argument, 0);
    try regression(.type_argument, 13);
    try regression(.type_argument, 30);
    try regression(.type_argument, 32);
    try regression(.type_argument, 34);
    try regression(.type_argument, 41);
    try regression(.type_argument, 63);
    const source =
        \\fn Kind(comptime n: u8) type { return struct { pub const code = n; }; }
        \\pub fn main() u8 { return Kind(blk: { break :blk 256; }).code; }
    ;
    const files: []const File = &.{.{ .path = "root.zig", .bytes = source }};
    try std.testing.expectError(error.ArgumentOutOfRange, check.run(std.testing.allocator, .{ .files = files, .expected = 0 }, .propagate));
}

test "a union initializer still evaluates a type call used directly or through a pointer" {
    try regression(.returned_union, 1);
    try regression(.returned_union, 16);
}

test "an imported record alias can take a recursive union without evaluating the alias as an enum" {
    try written(&.{
        .{ .path = "root.zig", .bytes =
        \\const api = @import("api.zig");
        \\const S = struct {
        \\    const Map = api.Map(U);
        \\    const U = union(enum) { a: u32, l: api.Map(*const U) };
        \\};
        \\const Q = struct { m: S.Map, z: u32 };
        \\pub fn main() u8 { var b: Q = undefined; _ = &b; return 0; }
        },
        .{ .path = "api.zig", .bytes =
        \\fn Wrap(comptime T: type) type { return struct { pub const Value = T; n: u32 }; }
        \\pub fn Map(comptime V: type) type { return Wrap(V); }
        },
    }, 0);
}

test "an enum member alias captures both arguments of its type function" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Step = struct { id: u32, pub const Index = Make(@This(), u32); };
        \\fn Make(comptime T: type, comptime Int: type) type {
        \\    return enum(Int) { _, pub const Child = T; };
        \\}
        \\fn f(x: Step.Index) u32 { return @backingInt(x); }
        \\pub fn main() u8 { return @intCast(f(@fromBackingInt(42))); }
    }}, 42);
}

test "reflection on an anonymous optional record does not require a runtime schema" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const S = struct { x: u32 };
        \\fn count(comptime T: type) usize { return @typeInfo(T).@"struct".field_types.len; }
        \\pub fn main() u8 {
        \\    const v = .{ .b = @as(?S, null) };
        \\    return @intCast(comptime count(@TypeOf(v)));
        \\}
    }}, 1);
}

test "an entry returned by a generic map points at its enum key" {
    try regression(.enum_address, 3);
    try regression(.enum_address, 31);
}

test "a plain pointer field follows a local or imported enum declaration" {
    try regression(.enum_address, 32);
    try regression(.enum_address, 56);
    try regression(.enum_address, 63);
}

test "an enum pointer field still checks its declaration and mutability" {
    const prefix =
        \\const E = enum(u32) { empty, full };
        \\const Other = enum(u32) { empty, full };
        \\fn Entry(K: type) type { return struct { p: *K }; }
        \\const Plain = struct { p: *E };
        \\pub fn main() u8 {
        \\
    ;
    inline for (.{ "Entry(E)", "Plain" }) |entry| inline for (.{ "var key: Other = .empty;", "const key: E = .empty;" }) |decl| {
        const program: []const File = &.{.{ .path = "root.zig", .bytes = prefix ++ decl ++ " const entry: " ++ entry ++ " = .{ .p = &key }; return @intCast(@intFromEnum(entry.p.*)); }" }};
        try std.testing.expectError(error.TypeMismatch, check.run(std.testing.allocator, .{ .files = program, .expected = 0 }, .propagate));
    };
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

test "generated type functions take the length of a constant array" {
    inline for (.{ 0, 9, 18, 29, 38, 74, 111, 127 }) |mask| try regression(.measured, mask);
}

test "a container alias passes its own computed array's length to a type function" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const Cell = struct { n: u8 };
        \\fn Row(comptime len: usize) type { return [len]Cell; }
        \\fn Table(comptime len: usize) type {
        \\    return struct { header: ?Row(len) = null, pad: usize = 0 };
        \\}
        \\const Loc = struct {
        \\    const Self = @This();
        \\    const header = b: {
        \\        var h: [2]Cell = undefined;
        \\        for (0..2) |i| h[i] = .{ .n = i + 1 };
        \\        break :b h;
        \\    };
        \\    const T = Table(Self.header.len);
        \\};
        \\pub fn main() u8 {
        \\    const t = Loc.T{ .header = Loc.header, .pad = 3 };
        \\    return if (t.header.?[1].n == 2 and t.pad == 3) 42 else 1;
        \\}
    }}, 42);
}

test "a type follows edits to the length it was given, and later reads keep the array" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const body =
        \\fn Buf(comptime len: usize) type { return struct { x: [len]u8 = @splat(1), pad: usize = 0 }; }
        \\const B = Buf(h.len);
        \\fn size(b: *const B) usize { return b.x.len; }
        \\noinline fn get(i: usize) u8 {
        \\    const T = Buf(h.len);
        \\    const t = T{ .pad = 4 };
        \\    return h[i] + @as(u8, @intCast(t.pad + t.x.len));
        \\}
        \\export fn start() u8 {
        \\    const b: B = .{};
        \\    return get(1) + @as(u8, @intCast(size(&b)));
        \\}
        \\
    ;
    try tests.checkSource(&s, body ++ "const h = [_]u8{ 7, 20 };", "start", 28);
    try tests.checkSource(&s, body ++ "const h = [_]u8{ 7, 20, 9, 1 };", "start", 32);
    try tests.checkSource(&s, body ++ "const h = [_]u8{ 7, 30, 9, 1 };", "start", 42);
}

test "a type function still rejects a length or an element read at runtime" {
    const head =
        \\fn Buf(comptime len: usize) type { return struct { x: [len]u8 = @splat(1) }; }
        \\const h = [_]u8{ 1, 2 };
        \\var g = [_]u8{ 3, 4, 5 };
        \\
    ;
    const cases = .{
        .{ "Buf(h.len + g.len)", null },
        .{ "Buf((&h).len + 3)", null },
        .{ "Buf(g[2])", error.RuntimeArgument },
        .{ "Buf(h.len + g[0])", error.RuntimeArgument },
        .{ "Buf(h[0..n].len)", error.RuntimeArgument },
    };
    inline for (cases) |c| try expectRun(head ++ "pub fn main() u8 { var n: usize = 2; _ = &n; const b = " ++ c[0] ++ "{}; return if (b.x.len == 5) 42 else 1; }", c[1]);
}

test "a redispatching switch reads a second union whose variant the call makes known" {
    try expectRun(
        \\const Ty = struct { data: Data, val: bool };
        \\const Data = union(enum) {
        \\    ptr: struct { elem: *const Ty, one: bool },
        \\    array: struct { elem: *const Ty, len: ?u64 },
        \\    other: u32,
        \\};
        \\const Access = union(enum) { single: u64, open: u32 };
        \\fn elem(t: Ty, rhs: Access) ?*const Ty {
        \\    const e = sw: switch (t.data) {
        \\        .ptr => |info| switch (info.one) {
        \\            true => switch (info.elem.data) {
        \\                .array => continue :sw info.elem.data,
        \\                else => return null,
        \\            },
        \\            false => break :sw info.elem,
        \\        },
        \\        .array => |info| switch (rhs) {
        \\            .single => return null,
        \\            .open => break :sw info.elem,
        \\        },
        \\        .other => return null,
        \\    };
        \\    return e;
        \\}
        \\pub fn main() u8 {
        \\    const base: Ty = .{ .data = .{ .other = 7 }, .val = true };
        \\    const arr: Ty = .{ .data = .{ .array = .{ .elem = &base, .len = 3 } }, .val = false };
        \\    const one: Ty = .{ .data = .{ .ptr = .{ .elem = &arr, .one = true } }, .val = false };
        \\    if (elem(one, .{ .single = 3 }) != null) return 1;
        \\    return if (elem(one, .{ .open = 2 }).? == &base) 42 else 2;
        \\}
    , null);
}

test "recursive fallible calls take a union by value for every payload kind" {
    inline for (.{
        .{ "u32", "7", "x" },
        .{ "?u32", "7", "x.?" },
        .{ "Pair", ".{ .a = 7 }", "x.a" },
        .{ "?Pair", ".{ .a = 7 }", "x.?.a" },
        .{ "*const u32", "&seven", "x.*" },
        .{ "[]const u8", "\"abcdefg\"", "@as(u32, @intCast(x.len))" },
    }) |c| inline for (.{ "error{Low}", "" }) |set| try expectRun("const Pair = struct { a: u32, b: u64 = 1 };\n" ++
        "const Access = union(enum) { single: u32, open: u64 };\nconst seven: u32 = 7;\n" ++
        "fn f(n: u32, r: Access) " ++ set ++ "!" ++ c[0] ++ " {\n    if (n == 40) return error.Low;\n" ++
        "    if (n == 0 and r == .single) return " ++ c[1] ++ ";\n    return f(if (n == 0) 40 else n - 1, r);\n}\n" ++
        "pub fn main() u8 {\n    const x = f(3, .{ .single = 5 }) catch return 1;\n" ++
        "    if (f(2, .{ .open = 5 })) |_| return 2 else |_| {}\n    return @intCast(" ++ c[2] ++ " * 6);\n}\n", null);
}

test "a redispatching switch joins a pointer with a later optional pointer" {
    try expectRun(
        \\const Node = struct { v: u32, w: u32 };
        \\fn pick(p: *const Node, m: ?*const Node, n: u32, q: u32) u32 {
        \\    const e = sw: switch (n) {
        \\        0 => break :sw p,
        \\        1 => break :sw if (q == 2) p else null,
        \\        2 => break :sw m,
        \\        else => continue :sw n % 3,
        \\    };
        \\    return if (e) |node| node.v else 1;
        \\}
        \\pub fn main() u8 {
        \\    const a: Node = .{ .v = 5, .w = 1 };
        \\    const b: Node = .{ .v = 9, .w = 1 };
        \\    if (pick(&a, null, 2, 1) != 1 or pick(&a, &b, 5, 1) != 9) return 1;
        \\    if (pick(&a, &b, 1, 2) != 5 or pick(&a, &b, 4, 1) != 1) return 2;
        \\    return if (pick(&a, null, 0, 1) == 5) 42 else 3;
        \\}
    , null);
}

test "generated union payloads follow a re-exported generic struct" {
    // One mask per alias form and argument, alternating the other features.
    inline for (.{ 0, 21, 58, 192, 218, 245, 367, 479, 511 }) |mask| try regression(.reexported, mask);
}

test "a union payload resolves a generic alias in the scope that declares it" {
    const head = "const lib = @import(\"root.zig\");\npub fn Diag(comptime K: type) type { return struct { kind: K, text: []const u8, const Self = @This(); pub fn len(s: Self) usize { return s.text.len; } }; }\npub const Kind = enum { bad, worse };\n";
    const entry = "const Entry = struct { version: u32, diag: ?Error = null };\n";
    const tail =
        \\fn make(n: u32) Entry {
        \\    if (n == 0) return .{ .version = 1 };
        \\    return .{ .version = n, .diag = .{ .parse = .{ .kind = .worse, .text = "abc" } } };
        \\}
        \\pub fn main() u8 {
        \\    if (make(0).diag != null) return 1;
        \\    return switch (make(4).diag.?) { .parse => |d| if (d.kind == .worse and d.len() == 3) 42 else 2, .other => 3 };
        \\}
        \\
    ;
    const failure = "pub const Failure = lib.Diag(Kind);\n";
    inline for (.{
        failure ++ "const Error = union(enum) { parse: lib.Failure, other: u32 };\n",
        "const Error = union(enum) { const Failure = lib.Diag(Kind); parse: Failure, other: u32 };\n",
        "const Error = union(enum) { const Failure = lib.Diag(Kind); parse: Error.Failure, other: u32 };\n",
        "const S = struct { const Failure = lib.Diag(Kind); const Error = union(enum) { parse: Failure, other: u32 }; };\nconst Error = S.Error;\n",
        failure ++ "const S = struct { const own = @import(\"root.zig\"); const Error = union(enum) { parse: own.Failure, other: u32 }; };\nconst Error = S.Error;\n",
        "pub const S = struct { pub const Failure = lib.Last; };\npub const Last = lib.Diag(Kind);\nconst Error = union(enum) { parse: lib.S.Failure, other: u32 };\n",
        "pub const S = struct { const Inner = lib.Diag(Kind); pub const Failure = Inner; };\nconst Error = union(enum) { parse: lib.S.Failure, other: u32 };\n",
        "pub const Failure = if (true) lib.Diag(Kind) else u8;\nconst Error = union(enum) { parse: lib.Failure, other: u32 };\n",
        "pub fn Wrap(comptime K: type) type { return lib.Diag(K); }\npub const Failure = lib.Wrap(Kind);\nconst Error = union(enum) { parse: lib.Failure, other: u32 };\n",
        // Two instances of one generic are separate types.
        failure ++ "pub const Other = lib.Diag(u8);\nconst Error = union(enum) { parse: lib.Failure, other: lib.Other };\n",
    }) |decls| try expectRun(head ++ decls ++ entry ++ tail, null);
    try expectRun(head ++ failure ++ "const Error = union(enum) { parse: lib.Missing, other: u32 };\n" ++ entry ++ tail, error.UnknownFunction);
}

test "a file struct's initializer resolves payloads imported from three files" {
    const program: []const File = &.{
        .{ .path = "root.zig", .bytes =
        \\const Workspace = @import("Workspace.zig");
        \\pub fn main() u8 {
        \\    const w = Workspace.init(42) catch return 1;
        \\    return if (w.one.val == null) @intCast(w.one.key) else 2;
        \\}
        },
        .{ .path = "Workspace.zig", .bytes =
        \\const map = @import("map.zig");
        \\const pipeline = @import("pipeline.zig");
        \\pub const Entry = struct { version: u32, diagnostics: ?pipeline.Error = null };
        \\pub const Workspace = @This();
        \\one: map.Map(Entry),
        \\pub fn init(n: u32) !Workspace {
        \\    if (n == 0) return error.Zero;
        \\    return .{ .one = .{ .key = n } };
        \\}
        },
        .{ .path = "map.zig", .bytes = "pub fn Map(comptime V: type) type { return struct { key: u32, val: ?V = null }; }" },
        .{ .path = "pipeline.zig", .bytes =
        \\const Parser = @import("Parser.zig");
        \\const semantic = @import("semantic.zig");
        \\pub const Error = union(enum) { parse: Parser.Failure, semantic: semantic.Failure };
        },
        .{ .path = "Parser.zig", .bytes =
        \\const diagnostic = @import("diagnostic.zig");
        \\tokens: u32 = 0,
        \\pub const Failure = diagnostic.Diagnostic(Kind);
        \\pub const Kind = enum { bad, worse };
        },
        .{ .path = "semantic.zig", .bytes =
        \\const diagnostic = @import("diagnostic.zig");
        \\pub const Kind = enum { a, b, c };
        \\pub const Failure = diagnostic.Diagnostic(Kind);
        },
        .{ .path = "diagnostic.zig", .bytes =
        \\pub const Report = struct { message: []const u8 = "", code: ?[]const u8 = null };
        \\pub fn Diagnostic(comptime Kind: type) type { return struct { kind: Kind, report: Report }; }
        },
    };
    try std.testing.expectEqual(null, try check.run(std.testing.allocator, .{ .files = program, .expected = 42 }, .propagate));
}

test "an inferred var holding a struct's address reads and writes that struct" {
    try regression(.rebound, 0);
    // The same through a generic struct and a `r.*` copy.
    try regression(.rebound, 7);
}

test "reassigning an inferred pointer variable moves only that variable" {
    // Swap two variables while a const keeps the first address.
    try regression(.rebound, 184);
    // One branch reassigns, the other leaves the variable alone.
    try regression(.rebound, 32);
    // The same swap over const structs.
    try regression(.rebound, 248);
}

test "an inferred pointer variable reaches every kind of field" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const S = struct { x: u16 };
        \\const T = struct {
        \\    e: enum { a, b } = .a, o: ?u32 = null, u: union(enum) { n: u32, none } = .none, a: [3]u8 = .{ 1, 2, 3 },
        \\    s: []const u8 = "x", f: f32 = 1, n: S = .{ .x = 1 }, b: bool = false, p: ?*S = null, w: u128 = 1,
        \\};
        \\pub fn main() u8 {
        \\    var k: S = .{ .x = 6 };
        \\    var h: T = .{};
        \\    var r = &h;
        \\    _ = &r;
        \\    if (@TypeOf(r) != *T or @sizeOf(@TypeOf(r)) != 8) return 1;
        \\    r.e = .b; r.o = 4; r.u = .{ .n = 3 }; r.a[1] = 9; r.s = "abc";
        \\    r.f = 2; r.n.x = 7; r.b = true; r.p = &k; r.w = 5;
        \\    k.x = 1;
        \\    if (h.e != .b or h.o.? != 4 or h.u.n != 3 or h.a[1] != 9 or h.s.len != 3) return 2;
        \\    if (h.f != 2 or h.n.x != 7 or !h.b or h.p.?.x != 1 or h.w != 5) return 3;
        \\    h.e = .a; h.o = null; h.a[1] = 5; h.n.x = 8; h.w = 6;
        \\    if (r.e != .a or r.o != null or r.a[1] != 5 or r.n.x != 8 or r.w != 6) return 4;
        \\    return 42;
        \\}
    }}, 42);
}

test "a comptime block can reassign an inferred pointer variable" {
    try written(&.{.{ .path = "root.zig", .bytes =
        \\const S = struct { x: u8 };
        \\pub fn main() u8 {
        \\    return comptime blk: {
        \\        var h: S = .{ .x = 5 };
        \\        var k: S = .{ .x = 6 };
        \\        var r = &h;
        \\        r.x = 4;
        \\        r = &k;
        \\        r.x = 2;
        \\        break :blk h.x * 10 + k.x;
        \\    };
        \\}
    }}, 42);
}

test "an inferred pointer variable keeps its constness and pointee type" {
    const head =
        \\const S = struct { x: u8 };
        \\const X = struct { x: u8 };
        \\pub fn main() u8 { var h: S = .{ .x = 1 }; _ = &h; var k: S = .{ .x = 42 }; _ = &k; const c: S = .{ .x = 42 }; _ = &c; var x: X = .{ .x = 42 }; _ = &x;
        \\
    ;
    const cases = .{
        .{ "var r = &h; r = &k;", null },
        .{ "var r = &c; r = &k;", null },
        .{ "var r = &c; r = &k; r.x = 42;", error.TypeMismatch },
        .{ "var r = &h; r = &c;", error.TypeMismatch },
        .{ "var r = &h; r = &x;", error.TypeMismatch },
        .{ "var r = &h; r = k;", error.TypeMismatch },
        .{ "var r = &h; r = .{ .x = 42 };", error.TypeMismatch },
        .{ "var r = h; r = &k;", error.TypeMismatch },
    };
    inline for (cases) |c| try expectRun(head ++ c[0] ++ " return r.x; }", c[1]);
}

test "an inferred variable follows an edit between a struct and its address" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const head =
        \\const S = struct { x: u32 };
        \\export fn start() u32 {
        \\    var h: S = .{ .x = 5 };
        \\    var r =
    ;
    const tail =
        \\ h;
        \\    r.x += 1;
        \\    h.x += 10;
        \\    return h.x * 100 + r.x;
        \\}
        \\
    ;
    try tests.checkSource(&s, head ++ tail, "start", 1506);
    try tests.checkSource(&s, head ++ " &" ++ tail[1..], "start", 1616);
    try tests.checkSource(&s, head ++ tail, "start", 1506);
}

test "the address of a slice variable reaches a helper through an imported alias" {
    // Revo's shape: the element's own file imports the file that aliases it.
    try regression(.slice_address, 7);
    try regression(.slice_address, 68);
    // An alias of an alias, and a helper beside the slice's owner.
    try regression(.slice_address, 137);
    try regression(.slice_address, 204);
}

test "the address of a slice field reaches a helper through an imported alias" {
    try regression(.slice_address, 39);
    try regression(.slice_address, 236);
}

test "an imported slice element keeps its declaration and constness behind a pointer" {
    const head =
        \\const vm = @import("vm.zig");
        \\const Value = vm.Value;
        \\fn step(p: *[]Value) usize { return p.len; }
        \\fn other(p: *[]vm.Other) usize { return p.len; }
        \\fn view(p: *const []const vm.Other) usize { return p.len; }
        \\fn run(f: *vm.Fiber) usize {
        \\    var regs = f.r[0..f.len];
        \\    _ = &regs;
        \\    var narrow: []const Value = f.r;
        \\    _ = &narrow;
        \\    return
    ;
    const tail =
        \\;
        \\}
        \\pub fn main() u8 {
        \\    var b = [_]Value{ .{ .bits = 1 }, .{ .bits = 2 } };
        \\    var f: vm.Fiber = .{ .r = &b, .len = 2 };
        \\    return @intCast(run(&f) + 40);
        \\}
    ;
    const cases = .{
        .{ "step(&regs)", null },
        .{ "step(&f.r)", null },
        // Equal layouts do not make two declarations one type.
        .{ "other(&regs)", error.TypeMismatch },
        .{ "other(&f.r)", error.TypeMismatch },
        .{ "view(&narrow)", error.TypeMismatch },
        .{ "step(&narrow)", error.TypeMismatch },
    };
    inline for (cases) |c| {
        errdefer print("{s}\n", .{c[0]});
        const result = check.run(std.testing.allocator, .{ .files = &.{
            .{ .path = "root.zig", .bytes = head ++ " " ++ c[0] ++ tail },
            .{ .path = "vm.zig", .bytes =
            \\pub const Value = @import("mem.zig").Value;
            \\pub const Other = @import("mem.zig").Other;
            \\pub const Fiber = struct { r: []Value, len: usize };
            },
            .{ .path = "mem.zig", .bytes =
            \\pub const Value = extern struct { bits: u64 };
            \\pub const Other = extern struct { bits: u64 };
            },
        }, .expected = 42 }, .propagate);
        if (@as(?anyerror, c[1])) |err| try std.testing.expectError(err, result) else try std.testing.expectEqual(null, try result);
    }
}

test "a helper follows edits to the imported element behind a slice's address" {
    var heap = tests.simulationHeap();
    defer assert(heap.deinit() == 0);
    var s = Session.init(heap.allocator());
    defer s.deinit();
    const root: Session.Source = .{ .path = "root.zig", .bytes =
        \\const vm = @import("vm.zig");
        \\const Value = vm.Value;
        \\fn step(p: *[]Value) void { p.* = p.*[1..]; }
        \\fn run(f: *vm.Fiber) u64 {
        \\    var regs = f.r[0..f.len];
        \\    step(&regs);
        \\    step(&f.r);
        \\    return regs[0].bits * 100 + f.r.len * 10 + @sizeOf(Value);
        \\}
        \\export fn start() u64 {
        \\    var b = [_]Value{ .{ .bits = 1 }, .{ .bits = 2 }, .{ .bits = 3 } };
        \\    var f: vm.Fiber = .{ .r = &b, .len = 3 };
        \\    return run(&f);
        \\}
    };
    const vm: Session.Source = .{ .path = "vm.zig", .bytes =
        \\pub const Value = @import("mem.zig").Value;
        \\pub const Fiber = struct { r: []Value, len: usize };
    };
    const small: Session.Source = .{ .path = "mem.zig", .bytes = "pub const Value = extern struct { bits: u64 };" };
    const large: Session.Source = .{ .path = "mem.zig", .bytes = "pub const Value = extern struct { pad: u64 = 0, bits: u64 };" };
    try tests.checkFiles(&s, &.{ root, vm, small }, "start", 228);
    try tests.checkFiles(&s, &.{ root, vm, large }, "start", 236);
    try tests.checkFiles(&s, &.{ root, vm, small }, "start", 228);
}

test "generated allocators return slices of record pointers through two signatures" {
    inline for (.{ 32, 45, 58, 63, 96, 101, 126 }) |mask| try regression(.allocated, mask);
}

test "a list stores a record pointer in memory from a generic allocator" {
    try written(&.{.{ .path = "root.zig", .bytes = allocated_head ++
        \\    fn alloc(m: Mem, comptime T: type, n: usize) Error![]T { return m.inner(T, n); }
        \\
    ++ allocated_tail }}, 42);
}

test "an allocator's slice still rejects another pointer element" {
    // Each result differs from the promised []*Rec in one property of the element.
    const promised = "    fn alloc(m: Mem, comptime T: type, n: usize) Error![]T { return m.inner(";
    inline for (.{ "*const Rec", "?*Rec", "*Twin", "*const Twin" }) |elem|
        try expectRun(allocated_head ++ promised ++ elem ++ ", n + 0 * @sizeOf(T)); }\n" ++ allocated_tail, error.TypeMismatch);
}

test "generic lists default to an empty slice and store values and pointers" {
    // Records, enums and both unions, ordinary and optional, local and imported.
    inline for (.{ 0, 4, 5, 6, 7, 25, 30, 47, 64, 69, 74, 77, 95, 133, 197, 206 }) |mask| try regression(.listed, mask);
}

test "a list hands back an enum pointer that reads, writes and compares" {
    try written(&.{.{ .path = "root.zig", .bytes = pointer_list ++
        \\const P = enum(u8) { low = 1, high = 42 };
        \\fn set(p: *P) void { p.* = .high; }
        \\pub fn main() u8 {
        \\    var a: P = .low;
        \\    var room: [2]?*P = undefined;
        \\    var l: List(?*P) = .{};
        \\    l.items = &room;
        \\    l.add(&a);
        \\    l.add(null);
        \\    if (l.items[0] != &a or l.items[1] != null) return 1;
        \\    set(l.items[0].?);
        \\    if (a != .high) return 2;
        \\    l.items[0].?.* = .low;
        \\    if (a != .low) return 3;
        \\    var plain: [1]*P = undefined;
        \\    var k: List(*P) = .{};
        \\    k.items = &plain;
        \\    k.add(&a);
        \\    set(k.items[0]);
        \\    return @backingInt(a);
        \\}
    }}, 42);
}

test "a pointer list rejects another container, constness or null" {
    inline for (.{ "enum(u8) { a, b }", "union(enum) { a: u8, b: u16 }" }, .{ ".a", ".{ .a = 1 }" }) |ty, value| {
        const head = pointer_list ++ "const P = " ++ ty ++ ";\nconst Q = " ++ ty ++ ";\npub fn main() u8 {\n    ";
        inline for (.{
            "var x: Q = " ++ value ++ "; var l: List(*P) = .{}; l.add(&x);",
            "const x: P = " ++ value ++ "; var l: List(*P) = .{}; l.add(&x);",
            "var x: Q = " ++ value ++ "; var l: List(?*P) = .{}; l.add(&x);",
            "const x: P = " ++ value ++ "; var l: List(?*P) = .{}; l.add(&x);",
            "var l: List(*P) = .{}; l.add(null);",
            "var room: [2]*Q = undefined; var l: List(*P) = .{}; l.items = &room;",
        }) |body| try expectRun(head ++ body ++ " return 42;\n}\n", error.TypeMismatch);
    }
}

const pointer_list =
    \\fn List(comptime T: type) type {
    \\    return struct {
    \\        items: []T = &.{},
    \\        len: usize = 0,
    \\        const Self = @This();
    \\        fn add(l: *Self, x: T) void {
    \\            if (l.len == l.items.len) return;
    \\            l.items[l.len] = x;
    \\            l.len += 1;
    \\        }
    \\    };
    \\}
    \\
;

const allocated_head =
    \\const Rec = struct { v: u8 };
    \\const Twin = struct { v: u8 };
    \\const Error = error{OutOfMemory};
    \\var cells: [16]u8 align(8) = undefined;
    \\const Mem = struct {
    \\    room: usize,
    \\
;
const allocated_tail =
    \\    inline fn inner(m: Mem, comptime T: type, n: usize) Error![]T {
    \\        if (n * @sizeOf(T) > m.room) return error.OutOfMemory;
    \\        const raw: [*]u8 = &cells;
    \\        const ptr: [*]T = @ptrCast(@alignCast(raw));
    \\        return ptr[0..n];
    \\    }
    \\};
    \\fn List(comptime T: type) type {
    \\    return struct {
    \\        const Self = @This();
    \\        items: []T,
    \\        room: usize,
    \\        const empty: Self = .{ .items = &.{}, .room = 0 };
    \\        fn append(l: *Self, m: Mem, item: T) Error!void {
    \\            const new = try m.alloc(T, 2);
    \\            l.items = new;
    \\            l.items[1] = item;
    \\        }
    \\    };
    \\}
    \\pub fn main() u8 {
    \\    var r: Rec = .{ .v = 41 };
    \\    var l: List(*Rec) = .empty;
    \\    const m: Mem = .{ .room = 16 };
    \\    l.append(m, &r) catch return 1;
    \\    r.v += 1;
    \\    return l.items[1].v;
    \\}
;
