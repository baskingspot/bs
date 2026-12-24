//! Tests of the driver: what a build step that listens gets, targets, and
//! `--unproven`.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const testing = std.testing;

const core = @import("core");

const Project = @import("Project.zig");
const with = Project.with;

/// Answers updates of `bs <command> <args> --listen=-`.
fn listen(p: *Project, command: core.options.Command, args: []const []const u8) !core.protocol.Listener {
    const start = try p.process();
    const line = try p.commandLine(command, "local", try std.mem.concat(p.arena, []const u8, &.{ args, &.{"--listen=-"} }));
    return .open(start, line, try Project.parse(&start, command, line));
}

fn expectNoErrors(reply: core.protocol.Listener.Reply) !void {
    if (reply.outcome != .errors) return;
    try core.diag.printDiagnostics(testing.io, reply.outcome.errors, .text);
    return error.CompileErrors;
}

fn exitCode(p: *Project, bin: []const u8) !u8 {
    return (try std.process.run(p.arena, p.threaded.io(), .{ .argv = &.{bin} })).term.exited;
}

test "a listener rebuilds after edits, reports what it read and leaves the last output alone" {
    try with(struct {
        fn check(p: *Project) !void {
            const arena = p.arena;
            const io = p.threaded.io();
            try p.addLibc();
            const root = try p.at("app.zig");
            // `bs build` names the bs that runs it here.
            try p.write("local/bs/compiler", "this one");
            // glibc sets `environ` by another name, which a copy of it in the
            // executable would miss.
            try p.write("app.zig",
                \\pub const panic = @import("std").debug.no_panic;
                \\pub fn main() u8 {
                \\    if (@import("builtin").link_libc and @extern(*?*anyopaque, .{ .name = "environ" }).* == null) return 100;
                \\    return @import("lib.zig").value();
                \\}
            );
            const divide = "pub fn value() u8 { var n: f64 = 90; _ = &n; var d: f64 = 48; _ = &d; return @trunc(@rem(n, d)); }";
            const Step = struct { lib: ?[]const u8, exit: u8 = 0, hit: bool = false, message: ?[]const u8 = null, at: []const u8 = "lib.zig" };
            for ([_][]const []const u8{ &.{"-fno-emit-bin"}, &.{}, &.{ "-lc", "-target", "x86_64-linux-gnu" } }) |flags| {
                var listener = try listen(p, .build_exe, try std.mem.concat(arena, []const u8, &.{ &.{root}, flags }));
                const only_check = listener.job.check;
                try testing.expectEqual(flags.len == 1, only_check);
                var last: ?[16]u8 = null;
                for ([_]Step{
                    // Only a check may leave a symbol undefined, and the build after
                    // it must not take the check's word for it.
                    .{ .lib = "extern fn missing() u8; pub fn value() u8 { return missing(); }", .message = if (only_check) null else "undefined symbol: missing", .at = "app.zig" },
                    // The next edit removes the only use of compiler_rt's fmod.
                    .{ .lib = divide, .exit = 42 },
                    .{ .lib = divide, .exit = 42, .hit = true },
                    .{ .lib = "pub fn value() u8 { return 7; }", .exit = 7 },
                    .{ .lib = "pub fn value() u8 { return 256; }", .message = "type 'u8' cannot represent integer value '256'" },
                    .{ .lib = "pub fn value() u8 { return (; }", .message = "expected expression, found ';'" },
                    .{ .lib = null, .message = "unable to load \"lib.zig\": FileNotFound" },
                    .{ .lib = "pub fn value() u8 { return 9; }", .exit = 9 },
                }) |step| {
                    if (step.lib) |text| try p.write("lib.zig", text) else try p.delete("lib.zig");
                    const reply = try listener.update(.none);
                    for ([_][]const u8{ "app.zig", "lib.zig", "bs/compiler" }) |name| {
                        var watched = std.mem.splitScalar(u8, reply.inputs, 0);
                        while (watched.next()) |input| {
                            if (std.mem.endsWith(u8, input, name)) break;
                        } else return error.TestMissingWatch;
                    }
                    if (step.message) |message| {
                        try testing.expectEqual(1, reply.outcome.errors.len);
                        try testing.expectEqualStrings(message, reply.outcome.errors[0].msg);
                        try testing.expectEqualStrings(try p.at(step.at), try Dir.path.resolveAlloc(arena, &.{ try std.process.currentPathAlloc(io, arena), reply.outcome.errors[0].loc.?.path }));
                        continue;
                    }
                    try expectNoErrors(reply);
                    try testing.expectEqual(step.hit, reply.outcome.ok.cache_hit);
                    const output = reply.output.?;
                    if (last) |digest| try testing.expectEqual(step.hit, std.mem.eql(u8, &digest, &output.digest));
                    last = output.digest;
                    if (!only_check) try testing.expectEqual(step.exit, try exitCode(p, output.bin.?));
                }
            }
        }
    }.check);
}

test "a new header that hides an included one is used by the next build" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("app.zig",
                \\extern fn sum() u8;
                \\pub fn main() u8 {
                \\    return sum();
                \\}
                \\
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
            for ([_][]const u8{ "first", "second" }) |dir| try p.tmp.dir.createDirPath(p.threaded.io(), dir);
            // Debug's cache, the record of an output the cache cannot take, and
            // LLVM's each decide by themselves that nothing changed.
            for ([_][]const []const u8{ &.{}, &.{"-fPIE"}, &.{"-Ofast"} }) |flags| {
                try p.write("second/angled.h", "#define ANGLED 1");
                try p.write("second/quoted.h", "#define QUOTED 10");
                var listener = try listen(p, .build_exe, try std.mem.concat(p.arena, []const u8, &.{
                    flags,
                    &.{
                        // The stub std has no model for the host's CPU.
                        "-mcpu=baseline",
                        "-fno-sanitize-c",
                        "-I",
                        try p.at("first"),
                        "-I",
                        try p.at("second"),
                        try p.at("app.c"),
                        try p.arena.print("-Mroot={s}", .{try p.at("app.zig")}),
                    },
                }));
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
                        try expectNoErrors(reply);
                        if (again) try testing.expect(reply.outcome.ok.cache_hit);
                        try testing.expectEqual(step.exit, try exitCode(p, reply.output.?.bin.?));
                    }
                }
                for (steps[1..]) |step| try p.delete(step.add.?);
            }
        }
    }.check);
}

test "the target decides the code, and a cache keeps each target's apart" {
    try with(struct {
        fn check(p: *Project) !void {
            // An exported string says what the program saw of its target.
            try p.write("a.zig",
                \\const b = @import("builtin");
                \\pub const panic = @import("std").debug.no_panic;
                \\export const seen = "<" ++ @tagName(b.cpu.arch) ++ "-" ++ @tagName(b.os.tag) ++ " " ++ b.cpu.model.name ++ " " ++ @tagName(b.zig_backend) ++ ">";
                \\// What compiler_rt's __clear_cache ends with.
                \\export fn sync() void { if (b.cpu.arch == .aarch64) asm volatile ("isb sy"); }
                \\
            );
            const root = try p.at("a.zig");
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
                const arena = p.arena;
                var listener = try listen(p, .build_obj, try std.mem.concat(arena, []const u8, &.{ &.{root}, case.args }));
                const reply = try listener.update(.none);
                try expectNoErrors(reply);
                try testing.expectEqual(again, reply.outcome.ok.cache_hit);
                const image = try Dir.cwd().readFileAlloc(p.threaded.io(), reply.output.?.bin.?, arena, .limited(1 << 24));
                try testing.expectStringStartsWith(image, case.magic);
                if (case.machine) |machine| try testing.expectEqual(@backingInt(machine), std.mem.readInt(u16, image[18..20], .little));
                try testing.expect(std.mem.find(u8, image, case.seen) != null);
                try testing.expectEqual(case.machine != .X86_64, std.mem.find(u8, image, "\xdf\x3f\x03\xd5") != null);
            };
        }
    }.check);
}

test "a macOS image names only symbols that something in its link defines" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.addLibc();
            const root = try p.at("a.zig");
            for ([_]struct { command: core.options.Command, extra: []const []const u8 = &.{}, name: []const u8, missing: bool = false }{
                .{ .command = .build_exe, .name = "getpid" },
                .{ .command = .build_exe, .name = "nobody_has_this", .missing = true },
                .{ .command = .build_lib, .extra = &.{"-dynamic"}, .name = "nobody_has_this", .missing = true },
                .{ .command = .build_lib, .extra = &.{ "-dynamic", "-fallow-shlib-undefined" }, .name = "nobody_has_this" },
                .{ .command = .build_obj, .name = "nobody_has_this" },
            }) |case| {
                try p.write("a.zig", try p.arena.print("extern fn {s}() c_int; pub const panic = @import(\"std\").debug.no_panic; export fn f() c_int {{ return {s}(); }} pub fn main() void {{ _ = f(); }}", .{ case.name, case.name }));
                var listener = try listen(p, case.command, try std.mem.concat(p.arena, []const u8, &.{ &.{ root, "-target", "aarch64-macos" }, case.extra }));
                const reply = try listener.update(.none);
                if (case.missing) {
                    try testing.expectEqualStrings("undefined symbol: nobody_has_this", reply.outcome.errors[0].msg);
                } else try expectNoErrors(reply);
            }
        }
    }.check);
}

test "--unproven names each check that remains, and what a program says removes its check" {
    try with(struct {
        fn check(p: *Project) !void {
            const arena = p.arena;
            const path = try p.at("a.zig");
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
            const start = try p.process();
            const line = try p.commandLine(.build_exe, "local", &.{ path, "--unproven" });
            const job: core.compilation.Job = try .init(start, line, try Project.parse(&start, .build_exe, line));
            const outcome = try core.compilation.compile(start, &job, null, try p.at("a"), null, .none, null);
            var out: Io.Writer.Allocating = .init(arena);
            try core.Unproven.write(arena, start.io, outcome.ok.unproven, &out.writer);
            const cwd = try std.process.currentPathAlloc(start.io, arena);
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
    }.check);
}
