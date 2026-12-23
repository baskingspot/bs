//! `bs2`, with `bs`'s driver (`cli.zig`) and what `Front.bs2` changes. Its
//! tests build through that driver in this process.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const testing = std.testing;

const core = @import("core");
const options = core.options;

/// As `bs`'s (src/main.zig).
pub const std_options: std.Options = .{
    .signal_stack_size = if (std.debug.default_enable_segfault_handler) 1 << 18 else null,
};

pub fn main(init: std.process.Init) !void {
    return core.cli.run(init, .bs2);
}

const x86_64_linux_host = @import("builtin").target.os.tag == .linux and @import("builtin").target.cpu.arch == .x86_64;

/// Builds as `bs2 <command> <args> --listen=-` in a directory of its own.
const Project = struct {
    tmp: testing.TmpDir,
    pool: std.heap.ArenaAllocator,
    init: std.process.Init,
    dir: []const u8,

    fn open(p: *Project) !void {
        p.tmp = testing.tmpDir(.{});
        errdefer p.tmp.cleanup();
        p.pool = .init(std.heap.smp_allocator);
        const arena = p.pool.allocator();
        p.init = undefined;
        p.init.io = testing.io;
        p.init.gpa = std.heap.smp_allocator;
        p.init.arena = &p.pool;
        p.init.environ_map = try arena.create(std.process.Environ.Map);
        p.init.environ_map.* = try testing.environ.createMap(arena);
        p.dir = try p.tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    }

    fn close(p: *Project) void {
        p.pool.deinit();
        p.tmp.cleanup();
    }

    fn write(p: *Project, name: []const u8, text: []const u8) !void {
        try p.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = text });
    }

    fn path(p: *Project, name: []const u8) ![]const u8 {
        return Dir.path.join(p.pool.allocator(), &.{ p.dir, name });
    }

    fn listen(p: *Project, command: options.Command, args: []const []const u8) !core.protocol.Listener {
        const arena = p.pool.allocator();
        const all = try std.mem.concat(arena, []const u8, &.{ &.{ "bs2", @tagName(command) }, args, &.{ "--listen=-", "--cache-dir", p.dir } });
        const opts = try options.parseOptions(arena, testing.io, p.init.environ_map, .bs2, command, all[2..]);
        try testing.expectEqual(null, opts.unsupported);
        return .open(p.init, all, opts);
    }

    fn run(p: *Project, bin: []const u8) !u8 {
        _ = p;
        var child = try std.process.spawn(testing.io, .{ .argv = &.{bin} });
        return (try child.wait(testing.io)).exited;
    }
};

test "a listener rebuilds after edits, reports what it read and leaves the last output alone" {
    var p: Project = undefined;
    try p.open();
    defer p.close();
    const arena = p.pool.allocator();
    const root = try p.path("app.zig");
    // Compiling std's panic handler takes a Debug bs2 seconds.
    // glibc sets `environ` by another name, which a copy of it in the
    // executable would miss.
    try p.write("app.zig",
        \\pub const panic = @import("std").debug.no_panic;
        \\pub fn main() u8 {
        \\    if (@import("builtin").link_libc and @extern(*?*anyopaque, .{ .name = "environ" }).* == null) return 100;
        \\    return @import("lib.zig").value();
        \\}
    );
    const divide = "pub fn value() u8 { var n: u128 = 84; _ = &n; var d: u128 = 2; _ = &d; return @intCast(n / d); }";
    const Step = struct { lib: ?[]const u8, exit: u8 = 0, hit: bool = false, message: ?[]const u8 = null, at: []const u8 = "lib.zig" };
    for ([_][]const []const u8{ &.{"-fno-emit-bin"}, &.{}, &.{ "-lc", "-target", "x86_64-linux-gnu" } }) |flags| {
        var listener = try p.listen(.build_exe, try std.mem.concat(arena, []const u8, &.{ &.{root}, flags }));
        const check = listener.job.check;
        try testing.expectEqual(flags.len == 1, check);
        var last: ?[16]u8 = null;
        for ([_]Step{
            // Only a check may leave a symbol undefined, and the build after
            // it must not take the check's word for it.
            .{ .lib = "extern fn missing() u8; pub fn value() u8 { return missing(); }", .message = if (check) null else "undefined symbol: missing", .at = "app.zig" },
            // The next edit removes the only use of compiler_rt's __udivti3.
            .{ .lib = divide, .exit = 42 },
            .{ .lib = divide, .exit = 42, .hit = true },
            .{ .lib = "pub fn value() u8 { return 7; }", .exit = 7 },
            .{ .lib = "pub fn value() u8 { return 256; }", .message = "type 'u8' cannot represent integer value '256'" },
            .{ .lib = "pub fn value() u8 { return (; }", .message = "expected expression, found ';'" },
            .{ .lib = null, .message = "unable to load \"lib.zig\": FileNotFound" },
            .{ .lib = "pub fn value() u8 { return 9; }", .exit = 9 },
        }) |step| {
            if (step.lib) |text| try p.write("lib.zig", text) else try p.tmp.dir.deleteFile(testing.io, "lib.zig");
            const reply = try listener.update(.none);
            for ([_][]const u8{ "app.zig", "lib.zig" }) |name| {
                var watched = std.mem.splitScalar(u8, reply.inputs, 0);
                while (watched.next()) |input| {
                    if (std.mem.endsWith(u8, input, name)) break;
                } else return error.TestMissingWatch;
            }
            if (step.message) |message| {
                try testing.expectEqual(1, reply.outcome.errors.len);
                try testing.expectEqualStrings(message, reply.outcome.errors[0].msg);
                try testing.expectEqualStrings(try p.path(step.at), try Dir.path.resolveAlloc(arena, &.{ try std.process.currentPathAlloc(testing.io, arena), reply.outcome.errors[0].loc.?.path }));
                continue;
            }
            if (reply.outcome != .ok) {
                try core.diag.printDiagnostics(testing.io, reply.outcome.errors, .text);
                return error.TestUnexpectedResult;
            }
            try testing.expectEqual(step.hit, reply.outcome.ok.cache_hit);
            const output = reply.output.?;
            if (last) |digest| try testing.expectEqual(step.hit, std.mem.eql(u8, &digest, &output.digest));
            last = output.digest;
            const runs = flags.len < 3 or x86_64_linux_host;
            if (!check and runs) try testing.expectEqual(step.exit, try p.run(output.bin.?));
        }
    }
}

test "a new header that hides an included one is used by the next build" {
    var p: Project = undefined;
    try p.open();
    defer p.close();
    const arena = p.pool.allocator();
    try p.write("app.zig",
        \\pub const panic = @import("std").debug.no_panic;
        \\extern fn sum() u8;
        \\pub fn main() u8 { return sum(); }
    );
    // One line for each way to look for a header.
    try p.write("app.c",
        \\#include <angled.h>
        \\#include "quoted.h"
        \\#if __has_include(<asked.h>)
        \\#define ASKED 100
        \\#else
        \\#define ASKED 0
        \\#endif
        \\unsigned char sum(void) { return ANGLED + QUOTED + ASKED; }
    );
    for ([_][]const u8{ "first", "second" }) |dir| try p.tmp.dir.createDirPath(testing.io, dir);
    // Debug's cache, the record of an output the cache cannot take, and
    // LLVM's each decide by themselves that nothing changed.
    for ([_][]const []const u8{ &.{}, &.{"-fPIE"}, &.{"-Ofast"} }) |flags| {
        // The release modes are for x86_64-linux.
        if (!x86_64_linux_host and flags.len != 0 and std.mem.eql(u8, flags[0], "-Ofast")) continue;
        try p.write("second/angled.h", "#define ANGLED 1");
        try p.write("second/quoted.h", "#define QUOTED 10");
        var listener = try p.listen(.build_exe, try std.mem.concat(arena, []const u8, &.{ flags, &.{
            "-I",                 try p.path("first"), "-I",
            try p.path("second"), try p.path("app.c"), try arena.print("-Mroot={s}", .{try p.path("app.zig")}),
        } }));
        const Step = struct { add: ?[]const u8, text: []const u8 = "", exit: u8 };
        const steps = [_]Step{
            .{ .add = null, .exit = 11 },
            .{ .add = "first/angled.h", .text = "#define ANGLED 2", .exit = 12 },
            // Beside the source.
            .{ .add = "quoted.h", .text = "#define QUOTED 20", .exit = 22 },
            .{ .add = "first/asked.h", .exit = 122 },
        };
        for (steps) |step| {
            if (step.add) |name| try p.write(name, step.text);
            for ([_]bool{ false, true }) |again| {
                const reply = try listener.update(.none);
                if (reply.outcome != .ok) {
                    try core.diag.printDiagnostics(testing.io, reply.outcome.errors, .text);
                    return error.TestUnexpectedResult;
                }
                if (again) try testing.expect(reply.outcome.ok.cache_hit);
                try testing.expectEqual(step.exit, try p.run(reply.output.?.bin.?));
            }
        }
        for (steps[1..]) |step| try p.tmp.dir.deleteFile(testing.io, step.add.?);
    }
}

test "the target decides the code, and a cache keeps each target's apart" {
    var p: Project = undefined;
    try p.open();
    defer p.close();
    // An exported string says what the program saw of its target.
    try p.write("a.zig",
        \\const b = @import("builtin");
        \\pub const panic = @import("std").debug.no_panic;
        \\export const seen = "<" ++ @tagName(b.cpu.arch) ++ "-" ++ @tagName(b.os.tag) ++ " " ++ b.cpu.model.name ++ " " ++ @tagName(b.zig_backend) ++ ">";
        \\
    );
    const root = try p.path("a.zig");
    const Case = struct { args: []const []const u8, magic: []const u8, machine: ?std.elf.EM = null, seen: []const u8 };
    const cases = [_]Case{
        .{ .args = &.{ "-target", "x86_64-linux" }, .magic = "\x7fELF", .machine = .X86_64, .seen = "<x86_64-linux x86_64 stage2_x86_64>" },
        .{ .args = &.{ "-target", "x86_64-linux", "-mcpu", "x86_64_v2" }, .magic = "\x7fELF", .machine = .X86_64, .seen = "<x86_64-linux x86_64_v2 stage2_x86_64>" },
        .{ .args = &.{ "-target", "aarch64-linux" }, .magic = "\x7fELF", .machine = .AARCH64, .seen = "<aarch64-linux generic stage2_llvm>" },
        .{ .args = &.{ "-target", "aarch64-linux", "-mcpu", "neoverse_n1" }, .magic = "\x7fELF", .machine = .AARCH64, .seen = "<aarch64-linux neoverse_n1 stage2_llvm>" },
        .{ .args = &.{ "-target", "aarch64-linux", "-fno-llvm" }, .magic = "\x7fELF", .machine = .AARCH64, .seen = "<aarch64-linux generic stage2_aarch64>" },
        .{ .args = &.{ "-target", "aarch64-macos" }, .magic = "\xcf\xfa\xed\xfe", .seen = "<aarch64-macos apple_m1 stage2_llvm>" },
    };
    for ([_]bool{ false, true }) |again| for (cases) |case| {
        const arena = p.pool.allocator();
        var listener = try p.listen(.build_obj, try std.mem.concat(arena, []const u8, &.{ &.{root}, case.args }));
        const reply = try listener.update(.none);
        try testing.expectEqual(again, reply.outcome.ok.cache_hit);
        const image = try Dir.cwd().readFileAlloc(testing.io, reply.output.?.bin.?, arena, .limited(1 << 24));
        try testing.expectStringStartsWith(image, case.magic);
        if (case.machine) |machine| try testing.expectEqual(@backingInt(machine), std.mem.readInt(u16, image[18..20], .little));
        try testing.expect(std.mem.find(u8, image, case.seen) != null);
    };
}

test "a macOS image names only symbols that something in its link defines" {
    var p: Project = undefined;
    try p.open();
    defer p.close();
    const root = try p.path("a.zig");
    for ([_]struct { command: core.options.Command, extra: []const []const u8 = &.{}, name: []const u8, missing: bool = false }{
        .{ .command = .build_exe, .name = "getpid" },
        .{ .command = .build_exe, .name = "nobody_has_this", .missing = true },
        .{ .command = .build_lib, .extra = &.{"-dynamic"}, .name = "nobody_has_this", .missing = true },
        .{ .command = .build_lib, .extra = &.{ "-dynamic", "-fallow-shlib-undefined" }, .name = "nobody_has_this" },
        .{ .command = .build_obj, .name = "nobody_has_this" },
    }) |case| {
        const arena = p.pool.allocator();
        try p.write("a.zig", try arena.print("extern fn {s}() c_int; pub const panic = @import(\"std\").debug.no_panic; export fn f() c_int {{ return {s}(); }} pub fn main() void {{ _ = f(); }}", .{ case.name, case.name }));
        var listener = try p.listen(case.command, try std.mem.concat(arena, []const u8, &.{ &.{ root, "-target", "aarch64-macos" }, case.extra }));
        const reply = try listener.update(.none);
        try testing.expectEqual(case.missing, reply.outcome != .ok);
        if (case.missing) try testing.expectEqualStrings("undefined symbol: nobody_has_this", reply.outcome.errors[0].msg);
    }
}

test "an edit reuses nothing that earlier edits made out of date while no code reached it" {
    var p: Project = undefined;
    try p.open();
    defer p.close();
    const root = try p.path("a.zig");
    const plain = "";
    const assembly = "comptime { asm (\"\"); }\n";
    // `mid.f` calls `leaf.f`. Each edit has its own way to leave the old
    // `mid.f` in the cache: made inline, or no longer called.
    for ([_]struct { head: []const u8, call: bool, mid: []const u8, leaf: []const u8, k: u8, exit: u8 }{
        .{ .head = plain, .call = true, .mid = "", .leaf = "", .k = 1, .exit = 28 },
        .{ .head = plain, .call = true, .mid = "inline", .leaf = "inline", .k = 2, .exit = 29 },
        .{ .head = plain, .call = true, .mid = "", .leaf = "inline", .k = 2, .exit = 29 },
        .{ .head = plain, .call = false, .mid = "", .leaf = "inline", .k = 3, .exit = 5 },
        // The new assembly makes this build give up on the quick replay.
        .{ .head = assembly, .call = true, .mid = "", .leaf = "inline", .k = 3, .exit = 30 },
    }) |step| {
        try p.write("a.zig", try p.pool.allocator().print(
            \\pub const panic = @import("std").debug.no_panic;
            \\{s}pub fn main() u8 {{
            \\    var x: u8 = 5;
            \\    _ = &x;
            \\    return if ({}) @import("top.zig").f(x) +% @import("leaf.zig").f(x) else x;
            \\}}
        , .{ step.head, step.call }));
        try p.write("top.zig", "const mid = @import(\"mid.zig\"); pub fn f(x: u8) u8 { return mid.f(x +% mid.k); }");
        try p.write("mid.zig", try p.pool.allocator().print("const leaf = @import(\"leaf.zig\"); pub const k: u8 = 7; const n: u8 = leaf.k; pub {s} fn f(x: u8) u8 {{ return leaf.f(x +% n); }}", .{step.mid}));
        try p.write("leaf.zig", try p.pool.allocator().print("pub const k: u8 = {d}; pub {s} fn f(x: u8) u8 {{ return x +% 5; }}", .{ step.k, step.leaf }));
        var listener = try p.listen(.build_exe, &.{root});
        const reply = try listener.update(.none);
        try testing.expectEqual(step.exit, try p.run(reply.output.?.bin.?));
    }
}

test "--unproven names each check that remains, and what a program says removes its check" {
    var p: Project = undefined;
    try p.open();
    defer p.close();
    const arena = p.pool.allocator();
    const path = try p.path("a.zig");
    // `get` is inlined twice, once where its index is known.
    try p.write("a.zig",
        \\const std = @import("std");
        \\pub const panic = std.debug.no_panic;
        \\var table: [8]u8 = @splat(0);
        \\inline fn get(i: u8) u8 {
        \\    return table[i];
        \\}
        \\export fn plain(s: [*]const u8, n: usize, i: usize) u8 {
        \\    return s[0..n][i];
        \\}
        \\export fn asserted(s: [*]const u8, n: usize, i: usize) u8 {
        \\    std.debug.assert(i < n);
        \\    return s[0..n][i];
        \\}
        \\export fn guarded(s: [*]const u8, n: usize, i: usize) u8 {
        \\    return if (i < n) s[0..n][i] else get(@truncate(i & 7));
        \\}
        \\export fn unknown(i: u8) u8 {
        \\    return get(i);
        \\}
        \\pub fn main() void {}
        \\
    );
    const args = &[_][]const u8{ "bs2", "build-exe", path, "--unproven", "--cache-dir", p.dir, "--global-cache-dir", p.dir };
    const job: core.compilation.Job = try .init(p.init, args, try options.parseOptions(arena, testing.io, p.init.environ_map, .bs2, .build_exe, args[2..]));
    const outcome = try core.compilation.compile(p.init, &job, null, try p.path("a"), null, .none, null);
    var out: Io.Writer.Allocating = .init(arena);
    try core.Unproven.write(arena, testing.io, outcome.ok.unproven, &out.writer);
    const cwd = try std.process.currentPathAlloc(testing.io, arena);
    const shown = std.mem.cutPrefix(u8, path, try arena.print("{s}/", .{cwd})) orelse path;
    try testing.expectEqualStrings(try arena.print(
        \\{s}:5:17: unproven: the index may be out of bounds, index u8, length 8, in 1 of 2 copies
        \\    return table[i];
        \\{s}:8:19: unproven: the index may be out of bounds
        \\    return s[0..n][i];
        \\3 of 5 checks proven. 2 remain, at 2 places.
        \\
    , .{ shown, shown }), out.written());
}
