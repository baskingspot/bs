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

const Session = @import("Session.zig");

/// Where the stub std is. No such directory exists.
const lib_dir = "/bs-stub-lib/";

/// What a build in memory gave: an image, or diagnostics as bs prints them.
const Built = struct {
    image: ?[]const u8,
    errors: []const u8,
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
    const image = compile(&s, program) catch |err| switch (err) {
        error.AnalysisFailed, error.LinkFailed => {
            var out: Io.Writer.Allocating = .init(arena);
            try core.diag.render(&out.writer, s.diagnostics, program.format);
            return .{ .image = null, .errors = out.written() };
        },
        else => return err,
    };
    defer s.gpa.free(image);
    return .{ .image = try arena.dupe(u8, image), .errors = "" };
}

fn compile(s: *Session, program: Program) ![]u8 {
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

// The upper half of a YMM register in use slows SSE instructions without VEX
// encoding a hundredfold, as LLVM vectorizing around std's SHA-256 does.
test "LLVM does not vectorize a function whose assembly is mostly SSE instructions, on a CPU with AVX" {
    var pool: std.heap.ArenaAllocator = .init(testing.allocator);
    defer pool.deinit();
    const arena = pool.allocator();
    const source =
        \\const V = @Vector(4, u32);
        \\fn rounds(comptime n: usize, comptime name: []const u8, p: *V) void {
        \\    var x = p.*;
        \\    inline for (0..n) |_| x = asm (name ++ " %[x], %[y]" : [y] "=x" (-> V) : [x] "x" (x), [_] "0" (x));
        \\    p.* = x;
        \\}
        \\pub const panic = @import("std").debug.no_panic;
        \\export fn f(p: *V) void { rounds(N, "NAME", p); }
        \\pub fn main() void {}
    ;
    for ([_]struct { cpu: *const std.Target.Cpu.Model, n: []const u8, name: []const u8, sse_only: bool }{
        .{ .cpu = &std.Target.x86.cpu.x86_64_v3, .n = "16", .name = "paddd", .sse_only = true },
        // A call would cost too much beside these.
        .{ .cpu = &std.Target.x86.cpu.x86_64_v3, .n = "15", .name = "paddd", .sse_only = false },
        .{ .cpu = &std.Target.x86.cpu.x86_64_v3, .n = "16", .name = "vpabsd", .sse_only = false },
        // No YMM registers.
        .{ .cpu = &std.Target.x86.cpu.x86_64_v2, .n = "16", .name = "paddd", .sse_only = false },
    }) |case| {
        const named = try std.mem.replaceOwned(u8, arena, source, "NAME", case.name);
        const built = try build(arena, .{
            .root = main_file,
            .files = &.{.{ .path = main_file, .bytes = try std.mem.replaceOwned(u8, arena, named, "rounds(N,", try arena.print("rounds({s},", .{case.n})) }},
            .target = .{ .cpu_arch = .x86_64, .os_tag = .linux, .cpu_model = .{ .explicit = case.cpu } },
            .optimize = .fast,
        });
        try testing.expectEqualStrings("", built.errors);
        const ir = built.image.?;
        try testing.expect(std.mem.find(u8, ir, case.name) != null);
        try testing.expectEqual(case.sse_only, std.mem.find(u8, ir, " noinline noimplicitfloat") != null);
    }
}

const main_file = "main.zig";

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
    _ = @import("compile_tests/edits.zig");
}
