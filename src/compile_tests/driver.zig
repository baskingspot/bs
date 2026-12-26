//! Tests of the driver: what a build step that listens gets, and targets.

const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const testing = std.testing;

const core = @import("core");
const stub = @import("stub_lib");

const Project = @import("Project.zig");
const with = Project.with;

/// Answers updates of `bs <command> <args> --listen=-`.
pub fn listen(p: *Project, command: core.options.Command, args: []const []const u8) !core.protocol.Listener {
    const start = try p.process();
    const line = try p.commandLine(command, "local", try std.mem.concat(p.arena, []const u8, &.{ args, &.{"--listen=-"} }));
    return .open(start, line, try Project.parse(&start, command, line));
}

pub fn expectNoErrors(reply: core.protocol.Listener.Reply) !void {
    if (reply.outcome != .errors) return;
    try core.diag.printDiagnostics(testing.io, reply.outcome.errors, .text);
    return error.CompileErrors;
}

pub fn exitCode(p: *Project, bin: []const u8) !u8 {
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
            // executable would miss. `@memmove` calls compiler_rt's, which the
            // check must ask for too: the executable replays the check's code.
            try p.write("app.zig",
                \\pub const panic = @import("std").debug.no_panic;
                \\pub fn main() u8 {
                \\    var moved = [_]u8{ 1, 2, 3, 4 };
                \\    var n: usize = 3;
                \\    _ = &n;
                \\    @memmove(moved[1..][0..n], moved[0..n]);
                \\    if (moved[3] != 3) return 101;
                \\    if (@import("builtin").link_libc and @extern(*?*anyopaque, .{ .name = "environ" }).* == null) return 100;
                \\    return @import("lib.zig").value();
                \\}
            );
            const divide = "pub fn value() u8 { var n: f64 = 90; _ = &n; var d: f64 = 48; _ = &d; return @trunc(@rem(n, d)); }";
            const Step = struct { lib: ?[]const u8, exit: u8 = 0, hit: bool = false, message: ?[]const u8 = null, at: []const u8 = "lib.zig" };
            try p.write("prebuilt.a", "!<arch>\n");
            for ([_][]const []const u8{ &.{"-fno-emit-bin"}, &.{}, &.{ "-lc", "-target", "x86_64-linux-gnu", "-fno-sanitize-c", try p.at("prebuilt.a") } }) |flags| {
                var listener = try listen(p, .build_exe, try std.mem.concat(arena, []const u8, &.{ &.{root}, flags }));
                const only_check = listener.job.check;
                try testing.expectEqual(flags.len == 1, only_check);
                var last: ?[16]u8 = null;
                for ([_]Step{
                    // Only a check may leave a symbol undefined, and the build after
                    // it must not take the check's word for it.
                    .{ .lib = "extern fn missing() u8; pub fn value() u8 { return missing(); }", .message = if (only_check) null else "undefined symbol: missing" },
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
                    for ([_][]const u8{ "app.zig", "lib.zig", "bs/compiler", "prebuilt.a" }) |name| {
                        if (flags.len < 5 and std.mem.eql(u8, name, "prebuilt.a")) continue;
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
            // The root file too is an error of the update, not of the process,
            // so that `--watch` builds the step when the file is there.
            var missing = try listen(p, .build_exe, &.{try p.at("later.zig")});
            const no_root = try missing.update(.none);
            try testing.expectEqualStrings("unable to load \"later.zig\": FileNotFound", no_root.outcome.errors[0].msg);
            try testing.expect(std.mem.find(u8, no_root.inputs, "later.zig") != null);
            // Neither cached nor written, so there is no file to name, but a
            // digest all the same.
            var listener = try listen(p, .build_obj, &.{ root, "-fno-emit-bin", "-fPIC" });
            const reply = try listener.update(.none);
            try expectNoErrors(reply);
            try testing.expect(reply.output.?.bin == null);
        }
    }.check);
}

// `bs build --watch` watches the files of the last reply alone.
test "a listener reports the embedded files that an edit build did not read again" {
    try with(struct {
        fn check(p: *Project) !void {
            const main = "const data = @embedFile(\"data.txt\");\nfn len() u8 { return data.len; }\n";
            try p.write("data.txt", "hello");
            try p.write("m.zig", main ++ "pub fn main() u8 { return len(); }\n");
            var listener = try listen(p, .build_exe, &.{try p.at("m.zig")});
            for ([_][]const u8{
                "pub fn main() u8 { return len(); }\n",
                "pub fn main() u8 { return len(); }\nfn unused() void {}\n",
                "pub fn main() u8 { return len() + 1; }\n",
                "pub fn main() u8 { if (len() == 0) return 300; return len(); }\n",
                "pub fn main() u8 { return 0; }\n",
            }, [_]?bool{ true, true, true, null, false }) |rest, reads| {
                try p.write("m.zig", try std.mem.concat(p.arena, u8, &.{ main, rest }));
                const reply = try listener.update(.none);
                try testing.expectEqual(reads == null, reply.outcome == .errors);
                try testing.expectEqual(reads orelse true, std.mem.find(u8, reply.inputs, "data.txt") != null);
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
                var listener = try listen(p, .build_exe, try std.mem.concat(p.arena, []const u8, &.{ flags, &.{
                    "-fno-sanitize-c",  "-I",              try p.at("first"),                                       "-I",
                    try p.at("second"), try p.at("app.c"), try p.arena.print("-Mroot={s}", .{try p.at("app.zig")}),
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

test "a module named std is the std of the whole compilation" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("app.zig",
                \\pub fn main() u8 {
                \\    return @import("std").mine + @import("dep").code();
                \\}
                \\
            );
            // It does not name std among its own dependencies.
            try p.write("dep.zig",
                \\pub fn code() u8 {
                \\    return @import("std").mine;
                \\}
                \\
            );
            for ([_]u8{ 3, 5 }) |mine| {
                for (stub.files) |f| if (std.mem.startsWith(u8, f.path, "std/")) {
                    const root = std.mem.eql(u8, f.path, "std/std.zig");
                    try p.write(f.path, if (root) try p.arena.print("{s}\npub const mine = {d};\n", .{ f.bytes, mine }) else f.bytes);
                };
                try p.expectExit("app.zig", .{
                    .deps = &.{ "dep", "std" },
                    .modules = &.{ .{ .name = "dep", .path = "dep.zig", .deps = &.{} }, .{ .name = "std", .path = "std/std.zig", .deps = &.{} } },
                }, 2 * mine);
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

// `builtin.cpu` is the host's CPU clamped to x86-64-v2, but a program may ask
// CPUID before it runs an instruction past that.
test "native inline assembly and C use the host's instructions" {
    const host = try std.zig.system.resolveTargetQuery(testing.io, .{});
    if (host.cpu.arch != .x86_64 or host.os.tag != .linux or !host.cpu.has(.x86, .sha)) return error.SkipZigTest;
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("a.zig",
                \\pub const panic = @import("std").debug.no_panic;
                \\export fn rounds() void {
                \\    asm volatile ("sha256msg1 %%xmm1, %%xmm2");
                \\}
                \\
            );
            try p.write("c.c", "#ifndef __SHA__\n#error not the host\n#endif\n");
            var listener = try listen(p, .build_obj, &.{ try p.at("a.zig"), try p.at("c.c") });
            const reply = try listener.update(.none);
            try expectNoErrors(reply);
            const image = try Dir.cwd().readFileAlloc(p.threaded.io(), reply.output.?.bin.?, p.arena, .limited(1 << 24));
            try testing.expect(std.mem.find(u8, image, "\x0f\x38\xcc\xd1") != null);
        }
    }.check);
}

// What upstream's fuzzer reads: a counter for each point, and its address.
test "-ffuzz counts the arms that run, in the modules that fuzz" {
    try with(struct {
        fn check(p: *Project) !void {
            // Upstream's, which a program without tests calls nothing of.
            try p.write("lib/fuzzer.zig", "");
            try p.write("plain.zig", "pub noinline fn pick(x: u8) u8 { return if (x == 1) 5 else 6; }");
            try p.write("app.zig",
                \\const plain = @import("plain");
                \\pub const panic = @import("std").debug.no_panic;
                \\noinline fn pick(x: u8) u8 {
                \\    if (x == 1) return plain.pick(x);
                \\    return 9;
                \\}
                \\fn bound(T: type, comptime name: []const u8) [*]T {
                \\    return @extern([*]T, .{ .name = name });
                \\}
                \\pub fn main() u8 {
                \\    const counters = bound(u8, "__start___sancov_cntrs");
                \\    const n = @intFromPtr(bound(u8, "__stop___sancov_cntrs")) - @intFromPtr(counters);
                \\    const pcs = bound(usize, "__start___sancov_pcs1");
                \\    if (n < 3 or @intFromPtr(bound(usize, "__stop___sancov_pcs1")) - @intFromPtr(pcs) != n * 8) return 1;
                \\    var at: usize = n;
                \\    for (0..n) |i| {
                \\        counters[i] = 0;
                \\        if (pcs[i] == @intFromPtr(&plain.pick)) return 2;
                \\        if (pcs[i] == @intFromPtr(&pick)) at = i;
                \\    }
                \\    if (at + 2 >= n) return 3;
                \\    // The entry, `x == 1`, and the rest.
                \\    if (pick(0) != 9 or counters[at] != 1 or counters[at + 1] != 0 or counters[at + 2] != 1) return 4;
                \\    counters[at + 2] = 0;
                \\    if (pick(1) != 5 or counters[at + 1] != 1 or counters[at + 2] != 0) return 5;
                \\    if (pcs[at + 1] <= pcs[at] or pcs[at + 2] <= pcs[at]) return 6;
                \\    return 42;
                \\}
                \\
            );
            try p.expectExit("app.zig", .{ .flags = &.{"-ffuzz"}, .module_flags = &.{"-fno-fuzz"}, .deps = &.{"plain"}, .modules = &.{.{ .name = "plain", .path = "plain.zig", .deps = &.{} }} }, 42);
        }
    }.check);
}

test "a failed build of a project for a newer Zig names the version" {
    try with(struct {
        fn check(p: *Project) !void {
            try p.write("build.zig", "");
            try p.write("build.zig.zon", ".{\n    .name = .newer,\n    .minimum_zig_version = \"0.18.0\",\n}\n");
            try p.write("app.zig", "pub fn main() void { @compileError(\"no\"); }");
            try p.expectErrors("app.zig", .{}, "app.zig:1:22: error[compile-error]: no\n");
            try Project.expectContains(p.errors, "build.zig.zon:3:28: bs compiles only Zig 0.17.1, and this project's minimum_zig_version is '0.18.0'");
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

test "objects alone link ubsan_rt when one calls it, also after an edit" {
    try with(struct {
        fn check(p: *Project) !void {
            // The handler names itself, so that the image shows it.
            try p.write("lib/ubsan_rt.zig",
                \\export fn __ubsan_handle_builtin_unreachable(at: *volatile []const u8) void {
                \\    at.* = "the handler";
                \\}
            );
            const object = try p.at("a.o");
            const archive = try p.at("liba.a");
            for ([_]struct { core.options.Command, []const []const u8 }{
                .{ .build_exe, &.{object} },
                .{ .build_exe, &.{ archive, "--force_undefined", "_start" } },
                .{ .build_lib, &.{ object, "-dynamic" } },
            }) |case| {
                const command, const args = case;
                const flags = [_][]const u8{ "-target", "x86_64-linux" };
                var linker = try listen(p, command, try std.mem.concat(p.arena, []const u8, &.{ args, &flags }));
                for ([_]bool{ false, true }) |calls| {
                    try p.write("a.zig", try p.arena.print(
                        \\pub const panic = @import("std").debug.no_panic;
                        \\extern fn __ubsan_handle_builtin_unreachable(*volatile []const u8) void;
                        \\var at: []const u8 = "";
                        \\export fn _start() void {{ {s} }}
                    , .{if (calls) "__ubsan_handle_builtin_unreachable(&at);" else ""}));
                    for ([_]core.options.Command{ .build_obj, .build_lib }, [_][]const u8{ object, archive }) |make, out| {
                        var compiler = try listen(p, make, &(.{ try p.at("a.zig"), try p.arena.print("-femit-bin={s}", .{out}) } ++ flags));
                        try expectNoErrors(try compiler.update(.none));
                    }
                    const reply = try linker.update(.none);
                    try expectNoErrors(reply);
                    const image = try Dir.cwd().readFileAlloc(p.threaded.io(), reply.output.?.bin.?, p.arena, .limited(1 << 24));
                    try testing.expectEqual(calls, std.mem.find(u8, image, "the handler") != null);
                }
            }
        }
    }.check);
}
