//! Tests of the compiler (src/Core.zig) that compile whole programs in
//! memory: no files, no child processes, and src/compile_tests/stub_lib in place of
//! the real std.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const cases = @import("cases");
const core = @import("core");
const stub = @import("stub_lib");

const pass_programs = @import("compile_tests/pass_programs.zig");
const Session = @import("Session.zig");

/// Where the stub std is. No such directory exists.
const lib_dir = "/bs-stub-lib/";

/// What a build in memory gave: an image, or diagnostics as bs prints them.
const Built = struct {
    image: ?[]const u8,
    errors: []const u8,
    /// How many files' sources were read more than once, to report an error.
    read_again: usize,
};

const Program = struct {
    root: []const u8,
    files: []const stub.File,
    deps: []const []const u8 = &.{},
    modules: []const core.Frontend.ModuleArg = &.{},
    inputs: []const core.Input = &.{},
    target: std.Target.Query = .{ .cpu_arch = .x86_64, .os_tag = .linux, .cpu_model = .baseline },
    format: core.diag.Format = .text,
    /// Another mode's result is LLVM IR.
    optimize: std.lang.Optimize = .debug,
};

fn build(arena: Allocator, program: Program) !Built {
    var s: Session = .init(std.heap.smp_allocator);
    defer s.deinit();
    s.target = try std.zig.system.resolveTargetQuery(testing.io, program.target);
    s.optimize = program.optimize;
    var read_again: usize = 0;
    const image = compile(&s, program, &read_again) catch |err| switch (err) {
        error.AnalysisFailed, error.LinkFailed => {
            var out: Io.Writer.Allocating = .init(arena);
            try core.diag.render(&out.writer, s.diagnostics, program.format);
            return .{ .image = null, .errors = out.written(), .read_again = read_again };
        },
        else => return err,
    };
    defer s.gpa.free(image);
    return .{ .image = try arena.dupe(u8, image), .errors = "", .read_again = read_again };
}

fn compile(s: *Session, program: Program, read_again: *usize) ![]u8 {
    var wanted = try s.start(.{
        .zig_lib_dir = lib_dir[0 .. lib_dir.len - 1],
        .root = program.root,
        .output = .Exe,
        .root_deps = program.deps,
        .modules = program.modules,
        .inputs = program.inputs,
    });
    while (wanted) |path| {
        const files, const name = if (std.mem.cutPrefix(u8, path, lib_dir)) |name| .{ &stub.files, name } else .{ program.files, std.mem.cutPrefix(u8, path, "./") orelse path };
        wanted = for (files) |f| {
            if (std.mem.eql(u8, f.path, name)) break try s.supply(f.bytes);
        } else try s.fail(error.FileNotFound);
    }
    const r = s.run.?;
    read_again.* = r.opened.load(.monotonic) - r.files.count();
    return s.finish();
}

fn run(arena: Allocator, image: []const u8) !std.process.Child.Term {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
    return (try std.process.run(arena, testing.io, .{ .argv = &.{try tmp.dir.realPathFileAlloc(testing.io, "app", arena)} })).term;
}

/// test/diag's programs, by the names they have there.
const diag_files = files: {
    var files: [cases.diag.len]stub.File = undefined;
    for (&files, cases.diag) |*f, case| f.* = .{ .path = case[0], .bytes = case[1] };
    break :files files;
};

// Each test/diag program ends with the errors bs prints for it.
test "compile errors" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    var failed: usize = 0;
    for (cases.diag) |case| {
        _ = pool.reset(.retain_capacity);
        const arena = pool.allocator();
        const name, const source = case;
        // A file that programs import.
        const block = std.mem.findLast(u8, source, "\n// error\n") orelse continue;
        var want: std.ArrayList(u8) = .empty;
        var program: Program = .{ .root = name, .files = &diag_files };
        var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, source[block + "\n// error\n".len ..], "\n"), '\n');
        while (lines.next()) |line| {
            const text = if (line.len > 2) line[3..] else "";
            if (want.items.len == 0) {
                if (std.mem.startsWith(u8, text, "bs-only: ") or std.mem.startsWith(u8, text, "edit-from: ")) continue;
                if (std.mem.cutPrefix(u8, text, "args: ")) |args| {
                    if (std.mem.eql(u8, args, "--error-format=json")) program.format = .json else if (std.mem.cutPrefix(u8, args, "-target ")) |triple| {
                        program.target = try .parse(.{ .arch_os_abi = triple, .cpu_features = "baseline" });
                    } else if (std.mem.eql(u8, args, "--dep foo -Mroot=module_overlap.zig -Mfoo=module_overlap/foo.zig")) {
                        program.deps = &.{"foo"};
                        program.modules = &.{.{ .name = "foo", .path = "module_overlap/foo.zig", .deps = &.{} }};
                    } else if (!std.mem.eql(u8, args, "-mcpu=baseline") and !std.mem.startsWith(u8, args, "-femit-bin=")) return error.UnknownArgs;
                    continue;
                }
            }
            try want.print(arena, "{s}\n", .{text});
        }
        const got = try build(arena, program);
        testing.expectEqualStrings(want.items, got.errors) catch {
            print("in {s}\n", .{name});
            failed += 1;
        };
    }
    try testing.expectEqual(0, failed);
}

test "a program compiled from memory runs, and a file nobody supplies is an error at its import" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const files = [_]stub.File{
        .{ .path = "none/app.zig", .bytes = "pub fn main() u8 { return @import(\"lib.zig\").f() + @embedFile(\"data\")[0]; }" },
        .{ .path = "none/lib.zig", .bytes = "pub fn f() u8 { return 7; }" },
        .{ .path = "none/data", .bytes = "A" },
    };
    const built = try build(arena, .{ .root = files[0].path, .files = &files });
    try testing.expectEqualStrings("", built.errors);
    try testing.expectEqual(std.process.Child.Term{ .exited = 7 + 'A' }, try run(arena, built.image.?));

    const missing = try build(arena, .{ .root = files[0].path, .files = files[0..2] });
    try testing.expectStringStartsWith(missing.errors, "none/app.zig:1:63: error[bad-import]: failed opening \"data\": FileNotFound\n");
}

// The signatures are those that Zig 0.17.1's Clang gives the same C functions.
test "the release modes pass C vectors of over 16 bytes as Clang does, or refuse them" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const Case = struct {
        type: []const u8,
        /// What a function that takes and returns the type has: with neither
        /// AVX nor AVX-512, with AVX, and with both.
        params: [3][]const u8,
        result: []const u8,
    };
    const models = [_]*const std.Target.Cpu.Model{ &std.Target.x86.cpu.x86_64, &std.Target.x86.cpu.x86_64_v3, &std.Target.x86.cpu.x86_64_v4 };
    for (models, 0..) |model, level| {
        const target: std.Target.Query = .{ .cpu_arch = .x86_64, .os_tag = .linux, .cpu_model = .{ .explicit = model } };
        for ([_]Case{
            .{ .type = "@Vector(8, i32)", .params = .{ "ptr byval([32 x i8]) align 32", "<8 x i32>", "<8 x i32>" }, .result = "<8 x i32>" },
            .{ .type = "@Vector(3, f64)", .params = .{ "ptr byval([32 x i8]) align 32", "<3 x double>", "<3 x double>" }, .result = "<3 x double>" },
            .{ .type = "@Vector(33, u8)", .params = .{ "ptr byval([64 x i8]) align 64", "ptr byval([64 x i8]) align 64", "<33 x i8>" }, .result = "<33 x i8>" },
            .{ .type = "@Vector(2, f128)", .params = .{ "ptr byval([32 x i8]) align 32", "<2 x fp128>", "<2 x fp128>" }, .result = "<2 x fp128>" },
            .{ .type = "@Vector(256, bool)", .params = .{ "ptr byval([32 x i8]) align 32", "<256 x i1>", "<256 x i1>" }, .result = "<256 x i1>" },
            .{ .type = "@Vector(385, bool)", .params = .{ "ptr byval([64 x i8]) align 64", "ptr byval([64 x i8]) align 64", "<385 x i1>" }, .result = "<385 x i1>" },
            // In memory with AVX too.
            .{ .type = "@Vector(2, u128)", .params = @splat("ptr byval([32 x i8]) align 32"), .result = "<2 x i128>" },
        }) |case| {
            // Vectors that go in registers leave none for the struct.
            const built = try build(arena, .{
                .root = main_file,
                .files = &.{.{ .path = main_file, .bytes = try arena.print(
                    \\const V = {s};
                    \\const D = extern struct {{ a: f64, b: f64 }};
                    \\pub const panic = @import("std").debug.no_panic;
                    \\extern fn c(V, V, V, V, V, V, V, D, V) V;
                    \\export fn z(a: V, b: V, e: V, f: V, g: V, h: V, i: V, d: D, j: V) V {{ return c(a, b, e, f, g, h, i, d, j); }}
                    \\pub fn main() void {{}}
                , .{case.type}) }},
                .target = target,
                .optimize = .fast,
            });
            try testing.expectEqualStrings("", built.errors);
            const param = case.params[level];
            const in_memory = param[0] == 'p';
            for ([_][]const u8{ "define internal ", " = call " }) |start| {
                const text = line: {
                    var lines = std.mem.splitScalar(u8, built.image.?, '\n');
                    while (lines.next()) |line| if (std.mem.cut(u8, line, start)) |parts| if (std.mem.startsWith(u8, parts[1], case.result)) break :line parts[1];
                    print("{s} on {s}: no '{s}{s}'\n", .{ case.type, model.name, start, case.result });
                    return error.TestUnexpectedResult;
                };
                try testing.expectEqual(8, std.mem.count(u8, std.mem.cutScalar(u8, text, '(').?[1], param));
                try testing.expectEqual(!in_memory, std.mem.find(u8, text, "ptr byval([16 x i8]) align 8") != null);
                try testing.expectEqual(null, std.mem.find(u8, text, "sret"));
            }
        }

        for ([_]struct { []const u8, []const u8 }{
            .{ "extern fn c(c_int, ...) void; export fn z(p: *@Vector(65, bool)) void { c(1, p.*); }", "as a variadic argument as C does ('@Vector(65, bool)')" },
            .{ "extern fn c(c_int, ...) void; export fn z(p: *@Vector(1, f80)) void { c(1, p.*); }", "as a variadic argument as C does ('@Vector(1, f80)')" },
            .{ "extern fn c(@Vector(2, f80)) void; export fn z(p: *@Vector(2, f80)) void { c(p.*); }", "of f80 as C does ('@Vector(2, f80)')" },
            .{ "export fn z(p: *@Vector(3, f80)) @Vector(3, f80) { return p.*; }", "of f80 as C does ('@Vector(3, f80)')" },
            .{ "export fn z(_: @Vector(257, bool)) void {}", "of this many bools as C does ('@Vector(257, bool)')" },
            .{ "extern fn c() @Vector(384, bool); export fn z() void { _ = c(); }", "of this many bools as C does ('@Vector(384, bool)')" },
            .{ "export fn z(_: @Vector(65, bool)) callconv(.{ .x86_64_preserve_none = .{} }) void {}", "of over 64 bools with preserve_none as C does ('@Vector(65, bool)')" },
            .{ "export fn z(_: i128, _: i128, _: i128, _: i128, _: i128, _: i64, _: i128) callconv(.{ .x86_64_preserve_none = .{} }) void {}", "a 128-bit integer after 11 others with preserve_none" },
            .{ "export fn z(_: i128, _: i128, _: i128, _: i128, _: i128, _: i64, _: extern struct { a: [3]i64 }) callconv(.{ .x86_64_preserve_none = .{} }) @Vector(2, u128) { return undefined; }", "a value in memory as C does after 11 integers with preserve_none" },
            .{ "export fn z(_: @Vector(2, f80)) callconv(.{ .x86_64_win = .{} }) void {}", "of f80 as C does ('@Vector(2, f80)')" },
            .{ "extern fn c() callconv(.{ .x86_64_win = .{} }) @Vector(2, f128); export fn z() void { _ = c(); }", "of f128 in the Windows calling convention as C does ('@Vector(2, f128)')" },
            .{ "extern fn c(c_int, ...) void; export fn z(p: *@Vector(2, f128)) void { c(1, p.*); }", "as a variadic argument as C does ('@Vector(2, f128)')" },
            .{ "extern fn c(c_int, ...) void; export fn z(p: *@Vector(129, bool)) void { c(1, p.*); }", "as a variadic argument as C does ('@Vector(129, bool)')" },
        }) |case| {
            // Debug refuses preserve_none, and has its own rule for Win64.
            const modes: []const std.lang.Optimize = if (std.mem.find(u8, case[0], "callconv") != null) &.{.fast} else &.{ .fast, .debug };
            for (modes) |mode| {
                const built = try build(arena, .{
                    .root = main_file,
                    .files = &.{.{ .path = main_file, .bytes = try arena.print("{s} pub fn main() void {{}} pub const panic = @import(\"std\").debug.no_panic;", .{case[0]}) }},
                    .target = target,
                    .optimize = mode,
                });
                testing.expect(std.mem.find(u8, built.errors, case[1]) != null) catch |err| {
                    print("want '{s}' in '{s}' ({t})\n", .{ case[1], built.errors, mode });
                    return err;
                };
            }
        }
    }
}

// The signatures are those that Zig 0.17.1's Clang gives the same C functions,
// with `double` for its `<1 x double>` and `<2 x double>` for its `<2 x i64>`.
// A preserve_none argument in memory is `ptr`, which its LLVM 22 makes of
// `byval` while a register is left and LLVM 23 does not.
test "the release modes give C functions Clang's signatures" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    for ([_][2][]const u8{
        .{ "(_: V(65, bool), _: L) V(65, bool)", "<65 x i1> (<65 x i1>, i64, i64)" },
        // Clang counts a register for a vector of bools or an f80, and none
        // for the pointer to a vector result.
        .{ "(_: V(65, bool), _: V(1, f80), _: f64, _: f64, _: f64, _: f64, _: f64, _: D) void", "void (<65 x i1>, <1 x x86_fp80>, double, double, double, double, double, ptr byval([16 x i8]) align 8)" },
        .{ "(_: i64, _: i64, _: i64, _: i64, _: L) V(128, bool)", "<128 x i1> (i64, i64, i64, i64, i64, i64)" },
        .{ "(_: i64, _: i64, _: i64, _: L) B", "void (ptr sret([24 x i8]) align 8, i64, i64, i64, i64, i64)" },
        .{ "(_: i64, _: i64, _: i64, _: i64, _: L) B", "void (ptr sret([24 x i8]) align 8, i64, i64, i64, i64, ptr byval([16 x i8]) align 8)" },
        .{ "(_: V(1, u128)) V(1, u128)", "<2 x double> (<2 x double>)" },
        .{ "(_: V(1, f64)) V(1, f64)", "double (ptr byval([8 x i8]) align 8)" },
        .{ "(_: L, _: L, _: L, _: V(1, f64), _: L) void", "void (i64, i64, i64, i64, i64, i64, i64, ptr byval([16 x i8]) align 8)" },
        .{ "(_: L, _: L, _: L, _: L, _: V(1, f64), _: i64) callconv(.{ .x86_64_preserve_none = .{} }) void", "void (i64, i64, i64, i64, i64, i64, ptr, i64, i64)" },
        .{ "(_: B) callconv(.{ .x86_64_preserve_none = .{} }) void", "void (ptr)" },
        // That LLVM has twelve registers for it, but six for narrow integers.
        .{ "(_: L, _: i128, _: i64, _: i64, _: i64, _: i64, _: i64, _: i32, _: B, _: B) callconv(.{ .x86_64_preserve_none = .{} }) B", "void (ptr sret([24 x i8]) align 8, i64, i64, i128, i64, i64, i64, i64, i64, i32, ptr, ptr byval([24 x i8]) align 8)" },
        .{ "(_: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: bool, _: i64, _: i64, _: i64, _: i64, _: i64, _: B, _: B) callconv(.{ .x86_64_preserve_none = .{} }) void", "void (i8 zeroext, i8 zeroext, i8 zeroext, i8 zeroext, i8 zeroext, i8 zeroext, i1 zeroext, i64, i64, i64, i64, i64, ptr, ptr byval([24 x i8]) align 8)" },
        // As a `__fp16` field.
        .{ "(_: extern struct { a: f32, b: f32, c: f16 }) void", "void (ptr byval([12 x i8]) align 8)" },
        // An unaligned field puts a struct in memory.
        .{ "(_: extern struct { a: u8, b: f64 align(1) }) void", "void (ptr byval([9 x i8]) align 8)" },
        // An i128 is never half on the stack.
        .{ "(_: extern struct { a: [1]i128 }, _: extern union { a: i64, b: i128 }, _: extern union { a: f128, b: i128 }) void", "void (i128, i128, i64, i64)" },
        // Clang leaves out the padding, and preserve_none has other
        // registers for an i32 than for an i64.
        .{ "(_: extern struct { a: i64, b: i32 }, _: extern struct { a: i64, b: u8, c: u8 }, _: extern union { a: u8 align(8), b: u16 }) callconv(.{ .x86_64_preserve_none = .{} }) void", "void (i64, i32, i64, i64, i16)" },
        // With AVX, Clang overlooks a union's arrays of over 16 bytes.
        .{ "(_: extern union { a: f128, b: [3]f64 }, _: extern union { a: f64, b: [3]f64 }) void", "void (<4 x double>, ptr byval([24 x i8]) align 8)" },
        .{ "(_: V(2, f32), _: V(1, u128), _: V(8, bool), _: V(1, f128)) callconv(.{ .x86_64_win = .{} }) f80", "x86_fp80 (<2 x float>, <1 x i128>, <8 x i1>, <1 x fp128>)" },
        .{ "() callconv(.{ .x86_64_win = .{} }) V(1, f128)", "<2 x i64> ()" },
    }) |case| {
        const built = try build(arena, .{
            .root = main_file,
            .files = &.{.{ .path = main_file, .bytes = try arena.print(
                \\fn V(n: comptime_int, T: type) type {{ return @Vector(n, T); }}
                \\const L = extern struct {{ a: i64, b: i64 }};
                \\const D = extern struct {{ a: f64, b: f64 }};
                \\const B = extern struct {{ a: i64, b: i64, c: i64 }};
                \\pub const panic = @import("std").debug.no_panic;
                \\export fn z{s} {{ return undefined; }}
                \\pub fn main() void {{}}
            , .{case[0]}) }},
            .target = .{ .cpu_arch = .x86_64, .os_tag = .linux, .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v3 } },
            .optimize = .fast,
        });
        try testing.expectEqualStrings("", built.errors);
        // The line that defines what `z` is an alias of, without names and
        // attributes that say nothing of registers.
        const image = built.image.?;
        const name = std.mem.cutScalar(u8, std.mem.cut(u8, image, "@\"z\" = alias i8, ptr ").?[1], '\n').?[0];
        const line = std.mem.cut(u8, std.mem.cut(u8, image, try arena.print("{s}(", .{name})).?[1], ") unnamed_addr").?[0];
        const start = std.mem.cutLast(u8, image[0 .. @intFromPtr(line.ptr) - @intFromPtr(image.ptr)], "define internal ").?[1];
        var got: std.ArrayList(u8) = .empty;
        const result = start[0 .. start.len - name.len - 1];
        try got.print(arena, "{s}(", .{std.mem.cutPrefix(u8, result, "preserve_nonecc ") orelse std.mem.cutPrefix(u8, result, "win64cc ") orelse result});
        var words = std.mem.splitScalar(u8, line, ' ');
        while (words.next()) |word| {
            for ([_][]const u8{ "dead_on_unwind", "noalias", "nonnull", "writable" }) |attribute| {
                if (std.mem.eql(u8, word, attribute)) break;
            } else if (word.len != 0 and word[0] == '%') {
                if (std.mem.endsWith(u8, word, ",")) try got.append(arena, ',');
            } else try got.print(arena, "{s}{s}", .{ if (got.items[got.items.len - 1] == '(') "" else " ", word });
        }
        try got.append(arena, ')');
        try testing.expectEqualStrings(case[1], got.items);
    }
}

fn repeat(comptime text: []const u8, comptime n: usize) [text.len * n]u8 {
    const all: [n][text.len]u8 = @splat(text[0..text.len].*);
    return @bitCast(all);
}

// Each function is called through the type LLVM makes of its C signature,
// with a parameter per register or 8 bytes of stack, and one of that type
// through the C signature. A caller and a callee that agree on another place
// for an argument fail.
test "Debug puts the arguments of C functions where Clang does" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const source = try arena.print(
        \\const Bools = fn ({0s} i64, i64, i64, f64, i64) callconv(.c) i64;
        \\const L = extern struct {{ a: i64, b: i64 }};
        \\const M = extern struct {{ a: i64, b: f64 }};
        \\const B65 = @Vector(65, bool);
        \\const F1 = @Vector(1, f64);
        \\const F2 = @Vector(2, f32);
        \\const Q2 = @Vector(2, u128);
        \\const Q4 = @Vector(4, f128);
        \\const B4 = @Vector(4, bool);
        \\const I = extern struct {{ a: i128 }};
        \\const U = extern struct {{ a: u8, b: f64 align(1) }};
        \\const win: @import("std").lang.CallingConvention = .{{ .x86_64_win = .{{}} }};
        \\pub const panic = @import("std").debug.no_panic;
        \\fn check(ok: bool) void {{ if (!ok) @trap(); }}
        \\
        \\// Clang counts no general register for the bools, so it splits L and
        \\// M, and LLVM has only vector registers left.
        \\fn afterBools(v: B65, l: L, m: M, last: i64) callconv(.c) i64 {{
        \\    check(v[0] and !v[1] and !v[63] and v[64] and @reduce(.And, @as(B65, @splat(true)) == v) == false);
        \\    check(l.a == 1 and l.b == 2 and m.a == 3 and m.b == 4 and last == 5);
        \\    return 6;
        \\}}
        \\// Clang does not count the pointer to a vector result, so l.b is
        \\// alone on the stack.
        \\fn splitStruct(a: i64, b: i64, c: i64, d: i64, l: L, last: i64) callconv(.c) B65 {{
        \\    check(a == 1 and b == 2 and c == 3 and d == 4 and l.a == 5 and l.b == 6 and last == 7);
        \\    var r: B65 = @splat(false);
        \\    r[64] = true;
        \\    return r;
        \\}}
        \\fn splitLowered(r: *[2]u64, a: i64, b: i64, c: i64, d: i64, e: i64, f: i64, g: i64) callconv(.c) *[2]u64 {{
        \\    check(a == 1 and b == 2 and c == 3 and d == 4 and e == 5 and f == 6 and g == 7);
        \\    r.* = .{{ 0, 1 }};
        \\    return r;
        \\}}
        \\// 8 bytes each on the stack, where Zig has 16.
        \\fn small(_: L, _: L, _: L, a: F1, b: F1, c: i64) callconv(.c) void {{
        \\    check(a[0] == 1 and b[0] == 2 and c == 3);
        \\}}
        \\fn smallLowered(_: i64, _: i64, _: i64, _: i64, _: i64, _: i64, a: i64, b: i64, c: i64) callconv(.c) void {{
        \\    check(a == @as(i64, @bitCast(@as(f64, 1))) and b == @as(i64, @bitCast(@as(f64, 2))) and c == 3);
        \\}}
        \\fn pairs(_: f64, _: f64, _: f64, _: f64, _: f64, _: f64, _: f64, _: f64, a: F2, b: F2, c: f64) callconv(.c) void {{
        \\    check(a[0] == 1 and a[1] == 2 and b[0] == 3 and b[1] == 4 and c == 5);
        \\}}
        \\fn pairsLowered(_: f64, _: f64, _: f64, _: f64, _: f64, _: f64, _: f64, _: f64, a: f64, b: f64, c: f64) callconv(.c) void {{
        \\    check(@as([2]f32, @bitCast(a))[1] == 2 and @as([2]f32, @bitCast(b))[0] == 3 and c == 5);
        \\}}
        \\fn wide(a: i64) callconv(.c) Q2 {{
        \\    return .{{ @intCast(a), 9 }};
        \\}}
        \\fn wideLowered(r: *[2]u128, a: i64) callconv(.c) *[2]u128 {{
        \\    r.* = .{{ @intCast(a), 9 }};
        \\    return r;
        \\}}
        \\fn same(a: f16, comptime b: f16) bool {{
        \\    return @as(u16, @bitCast(a)) == @as(u16, @bitCast(b));
        \\}}
        \\fn wideFloats(a: i64) callconv(.c) Q4 {{
        \\    return .{{ 0, 0, 0, @bitCast(@as(i128, a)) }};
        \\}}
        \\fn wideFloatsLowered(r: *[4]f128, a: i64) callconv(.c) *[4]f128 {{
        \\    r[3] = @bitCast(@as(i128, a));
        \\    return r;
        \\}}
        \\// An unaligned field puts a struct in memory.
        \\fn unaligned(u: U, c: i64) callconv(.c) void {{
        \\    check(u.a == 4 and u.b == 5 and c == 6);
        \\}}
        \\fn unalignedLowered(c: i64, _: i64, _: i64, _: i64, _: i64, _: i64, lo: u64, hi: u64) callconv(.c) void {{
        \\    check(c == 6 and lo & 0xff == 4 and lo >> 8 | hi << 56 == @as(u64, @bitCast(@as(f64, 5))));
        \\}}
        \\// The struct finds one register, which LLVM leaves to the bools, the
        \\// first of what follows it that Clang counts no register for.
        \\fn whole(a: i64, b: i64, c: i64, d: i64, i: I, v: B4, last: i64) callconv(.c) B65 {{
        \\    check(a == 1 and b == 2 and c == 3 and d == 4 and i.a == 6 << 64 | 5 and !v[0] and v[3] and last == 7);
        \\    return @splat(true);
        \\}}
        \\fn wholeLowered(r: *[2]u64, a: i64, b: i64, c: i64, d: i64, v: i64, lo: i64, hi: i64, last: i64) callconv(.c) *[2]u64 {{
        \\    check(a == 1 and b == 2 and c == 3 and d == 4 and v & 15 == 8 and lo == 5 and hi == 6 and last == 7);
        \\    r.* = .{{ 0, 1 }};
        \\    return r;
        \\}}
        \\// Clang leaves vectors to LLVM: a u128 has two positions, and others
        \\// but those of one element go by reference.
        \\fn windows(a: @Vector(1, i32), b: F2, q: @Vector(1, u128), d: @Vector(1, f32), h: @Vector(1, f16)) callconv(win) @Vector(1, u8) {{
        \\    check(a[0] == 1 and b[1] == 2 and q[0] == 4 << 64 | 3 and d[0] == 5 and same(h[0], 6));
        \\    return .{{7}};
        \\}}
        \\fn windowsLowered(a: i32, b: *const [4]f32, lo: i64, hi: i64, d: f32, h: *const [8]f16) callconv(win) u8 {{
        \\    check(a == 1 and b[1] == 2 and lo == 3 and hi == 4 and d == 5 and same(h[0], 6));
        \\    return 7;
        \\}}
        \\
        \\fn as(T: type, f: anytype) *const T {{
        \\    var p: *const anyopaque = @ptrCast(f);
        \\    _ = &p;
        \\    return @ptrCast(@alignCast(p));
        \\}}
        \\
        \\pub fn main() void {{
        \\    var v: B65 = @splat(false);
        \\    v[0] = true;
        \\    v[64] = true;
        \\    check(as(Bools, &afterBools)(1, {1s} 1, 1, 2, 3, 4, 5) == 6);
        \\    check(as(@TypeOf(afterBools), &boolsLowered)(v, .{{ .a = 1, .b = 2 }}, .{{ .a = 3, .b = 4 }}, 5) == 6);
        \\    var r: [2]u64 align(16) = undefined;
        \\    check(as(@TypeOf(splitLowered), &splitStruct)(&r, 1, 2, 3, 4, 5, 6, 7) == &r);
        \\    check(r[0] == 0 and r[1] & 1 == 1);
        \\    const b = as(@TypeOf(splitStruct), &splitLowered)(1, 2, 3, 4, .{{ .a = 5, .b = 6 }}, 7);
        \\    check(!b[0] and b[64]);
        \\    as(@TypeOf(smallLowered), &small)(0, 0, 0, 0, 0, 0, @bitCast(@as(f64, 1)), @bitCast(@as(f64, 2)), 3);
        \\    const l: L = .{{ .a = 0, .b = 0 }};
        \\    as(@TypeOf(small), &smallLowered)(l, l, l, .{{1}}, .{{2}}, 3);
        \\    as(@TypeOf(pairsLowered), &pairs)(0, 0, 0, 0, 0, 0, 0, 0, @bitCast([2]f32{{ 1, 2 }}), @bitCast([2]f32{{ 3, 4 }}), 5);
        \\    as(@TypeOf(pairs), &pairsLowered)(0, 0, 0, 0, 0, 0, 0, 0, .{{ 1, 2 }}, .{{ 3, 4 }}, 5);
        \\    var q: [2]u128 align(32) = undefined;
        \\    check(as(@TypeOf(wideLowered), &wide)(&q, 8) == &q and q[0] == 8 and q[1] == 9);
        \\    const w = as(@TypeOf(wide), &wideLowered)(8);
        \\    check(w[0] == 8 and w[1] == 9);
        \\    var o: [4]f128 = undefined;
        \\    check(as(@TypeOf(wideFloatsLowered), &wideFloats)(&o, 8) == &o and @as(i128, @bitCast(o[3])) == 8);
        \\    check(@as(i128, @bitCast(as(@TypeOf(wideFloats), &wideFloatsLowered)(8)[3])) == 8);
        \\    const five: [2]u64 = .{{ @as(u64, @bitCast(@as(f64, 5))) << 8 | 4, @as(u64, @bitCast(@as(f64, 5))) >> 56 }};
        \\    as(@TypeOf(unalignedLowered), &unaligned)(6, 0, 0, 0, 0, 0, five[0], five[1]);
        \\    as(@TypeOf(unaligned), &unalignedLowered)(.{{ .a = 4, .b = 5 }}, 6);
        \\    check(as(@TypeOf(wholeLowered), &whole)(&r, 1, 2, 3, 4, 8, 5, 6, 7) == &r);
        \\    _ = as(@TypeOf(whole), &wholeLowered)(1, 2, 3, 4, .{{ .a = 6 << 64 | 5 }}, .{{ false, false, false, true }}, 7);
        \\    check(as(@TypeOf(windowsLowered), &windows)(1, &.{{ 0, 2, 0, 0 }}, 3, 4, 5, &@splat(6)) == 7);
        \\    check(as(@TypeOf(windows), &windowsLowered)(.{{1}}, .{{ 0, 2 }}, .{{4 << 64 | 3}}, .{{5}}, .{{6}})[0] == 7);
        \\}}
        \\fn boolsLowered(first: i64, second: i64, {2s} last: i64, a: i64, b: i64, c: i64, d: f64, e: i64) callconv(.c) i64 {{
        \\    check(first & 1 == 1 and second & 1 == 0 and last & 1 == 1 and a == 1 and b == 2 and c == 3 and d == 4 and e == 5);
        \\    return 6;
        \\}}
    , .{ &comptime repeat("i64, ", 65), &comptime repeat("0, ", 63), &comptime repeat("_: i64, ", 62) });
    const built = try build(arena, .{ .root = main_file, .files = &.{.{ .path = main_file, .bytes = source }} });
    try testing.expectEqualStrings("", built.errors);
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try run(arena, built.image.?));
}

const main_file = "main.zig";

// A location is found in the syntax tree only when an error is reported:
// parsing std's large files again costs more than analyzing what a program
// uses of them.
test "a program without errors is parsed once" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const source =
        \\const S = extern struct { a: u32, b: u32 };
        \\export const exported: u32 = 1;
        \\// Lowered for the comptime evaluator, which drops the lowering's errors.
        \\const Entry = struct { T: type };
        \\const entries = [_]Entry{ .{ .T = u8 }, .{ .T = u16 }, .{ .T = u32 } };
        \\fn sizes(list: []const Entry) usize {
        \\    var n: usize = 0;
        \\    for (list) |*e| {
        \\        const T = e.T;
        \\        n += @sizeOf(T);
        \\    }
        \\    return n;
        \\}
        \\const total = sizes(&entries) + sizes(entries[0..2]) + sizes(entries[1..2]) + sizes(entries[1..3]) + sizes(entries[2..3]);
        \\// Long enough for the evaluator to take the loop over.
        \\const table = blk: {
        \\    @setEvalBranchQuota(10_000);
        \\    var t: [2000]u8 = @splat(1);
        \\    var i: usize = 1;
        \\    while (i < t.len) : (i += 1) t[i] +%= t[i - 1];
        \\    break :blk t;
        \\};
        \\noinline fn cast(p: *u32) u32 {
        \\    const s: *S = @alignCast(@fieldParentPtr("b", p));
        \\    return s.a;
        \\}
        \\noinline fn vector(x: @Vector(4, u32)) u32 {
        \\    return @intFromBool(@reduce(.And, x +% x == x));
        \\}
        \\noinline fn barrier() void {
        \\    asm volatile ("" ::: .{ .memory = true });
        \\}
        \\pub fn main() u8 {
        \\    var s: S = .{ .a = 1, .b = 2 };
        \\    barrier();
        \\    return @truncate(cast(&s.b) + vector(@splat(0)) + total + table[s.b] + exported);
        \\}
    ;
    const built = try build(pool.allocator(), .{ .root = main_file, .files = &.{.{ .path = main_file, .bytes = source }} });
    try testing.expectEqualStrings("", built.errors);
    try testing.expectEqual(0, built.read_again);
    try testing.expectEqual(std.process.Child.Term{ .exited = 1 + 1 + (7 + 3 + 2 + 6 + 4) + 3 + 1 }, try run(pool.allocator(), built.image.?));
}

fn link(arena: Allocator, source: []const u8, inputs: []const core.Input) !Built {
    return build(arena, .{ .root = main_file, .files = &.{.{ .path = main_file, .bytes = source }}, .inputs = inputs });
}

fn object(name: []const u8, bytes: []const u8) core.Input {
    return .{ .name = name, .bytes = bytes, .archive = false };
}

/// An image's symbol, and its bytes in the image.
fn findSymbol(image: []const u8, wanted: []const u8) ?[]const u8 {
    const elf = std.elf;
    const header: *align(1) const elf.Elf64_Ehdr = @ptrCast(image.ptr);
    const sections: []align(1) const elf.Elf64_Shdr = @ptrCast(image[@intCast(header.e_shoff)..][0 .. header.e_shnum * @sizeOf(elf.Elf64_Shdr)]);
    for (sections) |s| if (s.sh_type == elf.SHT_SYMTAB) {
        const symbols: []align(1) const elf.Elf64_Sym = @ptrCast(image[@intCast(s.sh_offset)..][0..@intCast(s.sh_size)]);
        const names = image[@intCast(sections[s.sh_link].sh_offset)..];
        for (symbols) |sym| if (std.mem.eql(u8, std.mem.sliceTo(names[sym.st_name..], 0), wanted)) {
            const in = sections[sym.st_shndx];
            return image[@intCast(sym.st_value - in.sh_addr + in.sh_offset)..][0..@intCast(sym.st_size)];
        };
    };
    return null;
}

/// The bytes that aarch64 function `code` takes off sp in one step.
fn frameSize(code: []const u8) u32 {
    var size: u32 = 0;
    for (std.mem.bytesAsSlice(u32, code)) |word| {
        // `sub sp, sp, #imm{, lsl #12}`
        if (word & 0xff80_03ff == 0xd100_03ff) size += (word >> 10 & 0xfff) << @intCast(12 * (word >> 22 & 1));
    }
    return size;
}

// A stack overflows sooner with each copy of a large result in a frame.
test "aarch64 frames hold no copies of large results" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const source =
        \\const Big = struct { a: [3000]u32, n: u32 };
        \\noinline fn local(n: u32) Big {
        \\    var b: Big = undefined;
        \\    b.a = @splat(n);
        \\    b.n = n;
        \\    return b;
        \\}
        \\noinline fn fallible(n: u32) error{Never}!Big {
        \\    return .{ .a = @splat(n), .n = n };
        \\}
        \\noinline fn both(n: u32) u32 {
        \\    var b = fallible(n) catch unreachable;
        \\    b.n += 1;
        \\    const c = local(b.n);
        \\    b = c;
        \\    return b.a[n] + (&c).a[b.n];
        \\}
        \\pub fn main() u8 {
        \\    return @truncate(both(1));
        \\}
    ;
    const built = try build(pool.allocator(), .{
        .root = main_file,
        .files = &.{.{ .path = main_file, .bytes = source }},
        .target = .{ .cpu_arch = .aarch64, .os_tag = .linux, .cpu_model = .baseline },
    });
    try testing.expectEqualStrings("", built.errors);
    const size = 3001 * @sizeOf(u32);
    inline for (.{ .{ "local", 0 }, .{ "fallible", 0 }, .{ "both", 2 } }) |case| {
        const name, const copies = case;
        const frame = frameSize(findSymbol(built.image.?, "main." ++ name).?);
        errdefer print("{s} takes {d} bytes for {d} values of {d}\n", .{ name, frame, copies, size });
        try testing.expectEqual(copies, frame / size);
    }
}

// As Clang: 65 bools are the bits in a vector register, a pointer to an
// argument takes 8 bytes of stack whatever it points to, and the one u128 of a
// vector is returned in x0 and x1.
test "aarch64 passes C vectors where Clang does" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const source =
        \\export fn bools(_: @Vector(65, bool), x: i64) i64 {
        \\    return x;
        \\}
        \\export fn pointer(_: i64, _: i64, _: i64, _: i64, _: i64, _: i64, _: i64, _: i64, a: i64, v: @Vector(8, i32)) i64 {
        \\    return a + v[7];
        \\}
        \\export fn result(p: *const @Vector(1, u128)) @Vector(1, u128) {
        \\    return p.*;
        \\}
        \\pub fn main() void {}
    ;
    const built = try build(pool.allocator(), .{
        .root = main_file,
        .files = &.{.{ .path = main_file, .bytes = source }},
        .target = .{ .cpu_arch = .aarch64, .os_tag = .linux, .cpu_model = .baseline },
    });
    try testing.expectEqualStrings("", built.errors);
    // The last stack argument each reads, as an offset from the first.
    for ([_][]const u8{ "bools", "pointer" }, [_]?u32{ null, 8 }) |name, want| {
        var last: ?u32 = null;
        for (std.mem.bytesAsSlice(u32, findSymbol(built.image.?, name).?)) |word| {
            const offset = word >> 10 & 0xfff;
            // `ldr xT, [x29, #imm]`, `ldrb wT, [x29, #imm]`
            const from_frame = switch (word & 0xffc0_03e0) {
                0xf940_03a0 => offset * 8,
                0x3940_03a0 => offset,
                else => continue,
            };
            if (from_frame >= 16) last = @max(last orelse 0, from_frame - 16);
        }
        testing.expectEqual(want, last) catch |err| {
            print("in {s}\n", .{name});
            return err;
        };
    }
    for (std.mem.bytesAsSlice(u32, findSymbol(built.image.?, "result").?)) |word| {
        // `ldr x1, [xN, #imm]`, `ldp xT, x1, [xN, #imm]`
        if (word & 0xffc0_001f == 0xf940_0001 or word & 0xffc0_7c00 == 0xa940_0400) break;
    } else return error.TestUnexpectedResult;
}

/// How many times x86_64 function `code` moves an f32 between memory and
/// xmm8-xmm15 (`movss`), where values live.
fn floatSpills(code: []const u8) u32 {
    var n: u32 = 0;
    for (0..code.len -| 4) |i| {
        // f3 REX.R 0f 10/11 with a memory operand.
        if (code[i] == 0xf3 and code[i + 1] & 0xf4 == 0x44 and code[i + 2] == 0x0f and code[i + 3] & 0xfe == 0x10 and code[i + 4] < 0xc0) n += 1;
    }
    return n;
}

// Every register that holds a float is saved around a call.
test "x86_64 floats stay in registers across instructions that call nothing" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const source =
        \\const Three = struct { a: u32, b: u32, c: u32 };
        \\var three: Three = .{ .a = 1, .b = 2, .c = 3 };
        \\var threes: [4]Three = undefined;
        \\var word: u32 = 1;
        \\noinline fn convert(x: f32, n: u32) f32 {
        \\    var y = x * x;
        \\    for (0..n) |_| y += @floatFromInt(@as(i32, @trunc(y)));
        \\    return y;
        \\}
        \\noinline fn element(x: f32, n: u32) f32 {
        \\    var y = x * x;
        \\    for (0..n) |i| {
        \\        three = threes[i];
        \\        y += x;
        \\    }
        \\    return y;
        \\}
        \\noinline fn copy(x: f32, n: u32, to: *[40]u8, from: *const [40]u8) f32 {
        \\    var y = x * x;
        \\    for (0..n) |_| {
        \\        @memcpy(to, from);
        \\        y += x;
        \\    }
        \\    return y;
        \\}
        \\noinline fn exchange(x: f32, n: u32) f32 {
        \\    var y = x * x;
        \\    for (0..n) |_| {
        \\        if (@cmpxchgStrong(u32, &word, 1, 2, .seq_cst, .seq_cst) != null) y += x;
        \\        @atomicStore(u32, &word, 1, .seq_cst);
        \\    }
        \\    return y;
        \\}
        \\noinline fn call(x: f32, n: u32) f32 {
        \\    var y = x * x;
        \\    for (0..n) |_| y += convert(y, 1);
        \\    return y;
        \\}
        \\pub fn main() u8 {
        \\    var a: [40]u8 = @splat(1);
        \\    const b: [40]u8 = @splat(2);
        \\    const sum = convert(1, 2) + element(1, 3) + copy(1, 1, &a, &b) + exchange(1, 2) + call(1, 1);
        \\    return @trunc(sum);
        \\}
    ;
    const built = try build(pool.allocator(), .{ .root = main_file, .files = &.{.{ .path = main_file, .bytes = source }} });
    try testing.expectEqualStrings("", built.errors);
    inline for (.{ "convert", "element", "copy", "exchange" }) |name| {
        errdefer print("in {s}\n", .{name});
        try testing.expectEqual(0, floatSpills(findSymbol(built.image.?, "main." ++ name).?));
    }
    // What the count is of.
    try testing.expect(floatSpills(findSymbol(built.image.?, "main.call").?) != 0);
}

// What two objects define in one COMDAT group is the first one's.
test "COMDAT groups" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const objects = [_]core.Input{ object("1.o", cases.comdat1), object("2.o", cases.comdat2) };
    for ([_][2]usize{ .{ 0, 1 }, .{ 1, 0 } }) |order| {
        const built = try link(pool.allocator(),
            \\extern fn comdat_call1() c_int;
            \\extern fn comdat_call2() c_int;
            \\pub fn main() u8 {
            \\    return @intCast(comdat_call1() + comdat_call2());
            \\}
            \\
        , &.{ objects[order[0]], objects[order[1]] });
        try testing.expectEqualStrings("", built.errors);
        // The image's symbol for `movl $1, %eax` or `movl $2, %eax`.
        const code = findSymbol(built.image.?, "comdat_value") orelse return error.NoSymbol;
        try testing.expectEqual(@as(u8, @intCast(order[0] + 1)), code.ptr[1]);
    }
}

// A weak reference to what only an archive's member defines is 0.
test "a weak reference pulls no archive member" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const built = try link(pool.allocator(), "extern fn c_has_member() c_int;\npub fn main() u8 {\n    return @intCast(c_has_member());\n}\n", &.{ object("weak_ref.o", cases.weak_ref), .{ .name = "liba2.a", .bytes = cases.a2, .archive = true } });
    try testing.expectEqualStrings("", built.errors);
    try testing.expect(findSymbol(built.image.?, "c_has_member") != null);
    try testing.expectEqual(null, findSymbol(built.image.?, "unused_member_fn"));
}

// Who defines what an archive's weak and strong members both do, as GNU ld
// and upstream choose.
test "weak and strong definitions, by the order of the inputs" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const optional = object("optional.o", cases.optional);
    const required = object("required.o", cases.required);
    const weak = object("weak.o", cases.weak_def);
    const strong = object("strong.o", cases.strong_def);
    const hooks: core.Input = .{ .name = "libhooks.a", .bytes = cases.hooks, .archive = true };
    for ([_]struct { []const core.Input, u8 }{
        // A weak reference takes no member, and a strong one the first.
        .{ &.{ optional, hooks }, 7 },
        .{ &.{ required, hooks }, 11 },
        .{ &.{ optional, weak, strong }, 31 },
        .{ &.{ optional, strong, weak }, 31 },
        .{ &.{ optional, weak }, 11 },
    }) |case| {
        const built = try link(pool.allocator(), "extern fn probe() u8;\npub fn main() u8 {\n    return probe();\n}\n", case[0]);
        try testing.expectEqualStrings("", built.errors);
        try testing.expectEqual(std.process.Child.Term{ .exited = case[1] }, try run(pool.allocator(), built.image.?));
    }
}

// Address 0 is out of a branch's range in an image whose code starts more
// than 128 MiB up.
test "an aarch64 call of an undefined weak function goes to the next instruction" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const built = try build(pool.allocator(), .{
        .root = main_file,
        .files = &.{.{ .path = main_file, .bytes = "extern fn probe() u8;\npub fn main() u8 {\n    return probe();\n}\n" }},
        .inputs = &.{object("optional.o", cases.optional_aarch64)},
        .target = .{ .cpu_arch = .aarch64, .os_tag = .linux, .cpu_model = .baseline },
    });
    try testing.expectEqualStrings("", built.errors);
    var calls: usize = 0;
    for (std.mem.bytesAsSlice(u32, findSymbol(built.image.?, "probe").?)) |word| if (word >> 26 == 0b100101) {
        try testing.expectEqual(0x9400_0001, word);
        calls += 1;
    };
    try testing.expectEqual(1, calls);
}

/// What each input's run of each of `list` observes, up to one that crashes.
fn observe(arena: Allocator, list: []const pass_programs.Case, quiet: bool) ![]const [pass_programs.n_inputs]u64 {
    var source: Io.Writer.Allocating = .init(arena);
    try pass_programs.render(list, &source.writer);
    const built = try link(arena, source.written(), &.{});
    const image = built.image orelse {
        if (!quiet) print("{s}\n", .{built.errors});
        return error.CompileErrors;
    };
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "app", .data = image, .flags = .{ .permissions = .executable_file } });
    const ran = try std.process.run(arena, testing.io, .{ .argv = &.{try tmp.dir.realPathFileAlloc(testing.io, "app", arena)} });
    const seen = try arena.alloc([pass_programs.n_inputs]u64, ran.stdout.len / @sizeOf([pass_programs.n_inputs]u64));
    @memcpy(std.mem.sliceAsBytes(seen), ran.stdout);
    return seen;
}

/// For `pass_programs.reduce`.
const StillWrong = struct {
    pub fn fails(_: StillWrong, c: *const pass_programs.Case) !bool {
        var pool: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
        defer pool.deinit();
        const seen = observe(pool.allocator(), c[0..1], true) catch |err| return if (err == error.CompileErrors) false else err;
        return seen.len == 0 or !std.mem.eql(u64, &seen[0], &c.want);
    }
};

test "random programs do what their source says" {
    const first_seed = 0;
    const n_seeds = 600;
    var pool: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const list = try arena.alloc(pass_programs.Case, n_seeds);
    for (list, 0..) |*c, i| c.* = try pass_programs.generate(arena, first_seed + i);
    const seen = try observe(arena, list, false);
    var smallest: ?*pass_programs.Case = null;
    var len: usize = std.math.maxInt(usize);
    for (list, 0..) |*c, i| {
        if (i < seen.len and std.mem.eql(u64, &seen[i], &c.want)) continue;
        print("seed {d} {s}\n", .{ first_seed + i, if (i < seen.len) "differs" else "crashes" });
        var source: Io.Writer.Allocating = .init(arena);
        try pass_programs.renderCase(c, 0, &source.writer);
        if (source.written().len < len) {
            smallest = c;
            len = source.written().len;
        }
        // The rest did not run.
        if (i >= seen.len) break;
    }
    const c = smallest orelse return;
    try pass_programs.reduce(arena, c, StillWrong{});
    var source: Io.Writer.Allocating = .init(arena);
    try pass_programs.renderCase(c, 0, &source.writer);
    print("expected {any}, got {any}, of:\n{s}\n", .{ c.want, observe(arena, c[0..1], true) catch &.{}, source.written() });
    return error.WrongProgram;
}

test "link errors" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    // One error names every object that refers to a symbol.
    const undefined_in_objects = try link(arena, "extern fn undef1(c_int) c_int;\nextern fn undef2(c_int) c_int;\npub fn main() u8 {\n    return @intCast(undef1(1) + undef2(2));\n}\n", &.{ object("undef1.o", cases.undef1), object("undef2.o", cases.undef2) });
    try testing.expectStringStartsWith(undefined_in_objects.errors, "main.zig:1:1: error[compile-error]: undefined symbol: nope (referenced by undef1.o, undef2.o)\n");
    // A static image has no loader to call the resolver.
    const ifunc = try link(arena, "extern fn c_pick(c_int) c_int;\npub fn main() u8 {\n    return @intCast(c_pick(1));\n}\n", &.{object("ifunc.o", cases.ifunc)});
    try testing.expectStringStartsWith(ifunc.errors, "main.zig:1:1: error[compile-error]: ifunc.o: bs links GNU indirect functions ");
    // A discarded load still links what it reads, as upstream's Debug code.
    const dead_load = try link(arena, "extern var nope: u8;\nvar p: *u8 = &nope;\npub fn main() void {\n    _ = p.*;\n}\n", &.{});
    try testing.expect(std.mem.find(u8, dead_load.errors, "undefined symbol: nope") != null);
}

test {
    _ = @import("compile_tests/driver.zig");
    _ = @import("compile_tests/edit_model.zig");
    _ = @import("compile_tests/edits.zig");
}
