//! One Debug translation unit. The driver supplies paths and runs Zig.

const std = @import("std");
const testing = std.testing;

const target = @import("target");

pub const shadows = @import("shadows.zig").candidates;

test "explicit roots in search order, including every nested spelling but no siblings" {
    var pool = std.heap.ArenaAllocator.init(testing.allocator);
    defer pool.deinit();
    const argv = &.{ "-idirafter", "inc/sub", "-Iinc", "-isystem", "inc/", "-I", "first", "-I./first", "-Inext" };
    const headers = &.{ "first/a.h", "incident/b.h", "./inc/sub/c d.h", "next/e.h", "next/e.h" };
    const want: []const []const u8 = &.{ "first/sub/c d.h", "next/sub/c d.h", "first/c d.h", "next/c d.h", "inc/c d.h", "first/e.h" };
    try testing.expectEqualDeep(want, try shadows(pool.allocator(), argv, headers));
}

pub const Language = enum { c, cpp };

pub fn language(path: []const u8) ?Language {
    if (std.mem.endsWith(u8, path, ".c")) return .c;
    for ([_][]const u8{ ".C", ".cc", ".cp", ".CPP", ".cpp", ".cxx", ".c++" }) |ext| {
        if (std.mem.endsWith(u8, path, ext)) return .cpp;
    }
    return null;
}

const cpp_flags = [_][]const u8{ "-ffreestanding", "-fno-exceptions", "-fno-rtti", "-nostdinc++" };
pub const max_fixed_args = 20 + cpp_flags.len;

pub const Option = union(enum) {
    include: []const u8,
    system: []const u8,
    after: []const u8,
    /// NAME or NAME=value, without the -D prefix or shell quoting.
    define: []const u8,

    pub fn flag(option: Option) []const u8 {
        return switch (option) {
            .include => "-I",
            .system => "-isystem",
            .after => "-idirafter",
            .define => "-D",
        };
    }
};

pub const Source = struct {
    path: []const u8,
    flags: []const []const u8,
};

/// Keep the target, Debug mode, inputs, output and depfile under driver control.
pub fn validateFlags(flags: []const []const u8) !void {
    var i: usize = 0;
    while (i < flags.len) : (i += 1) {
        const arg = flags[i];
        if (std.mem.findScalar(u8, arg, 0) != null) return error.InvalidArgument;
        if (std.mem.startsWith(u8, arg, "-std=") or
            (std.mem.startsWith(u8, arg, "-W") and std.mem.findScalar(u8, arg, ',') == null)) continue;
        if (arg.len >= 2 and arg[0] == '-' and std.mem.findScalar(u8, "IDU", arg[1]) != null) {
            if (arg.len > 2) continue;
        } else if (!std.mem.eql(u8, arg, "-isystem") and !std.mem.eql(u8, arg, "-idirafter") and !std.mem.eql(u8, arg, "-include")) {
            return error.UnsupportedOption;
        }
        i += 1;
        if (i == flags.len) return error.MissingArgument;
        try validate(flags[i]);
    }
}

pub const Target = struct {
    triple: []const u8,
    cpu: ?*const std.Target.Cpu.Model,
    host: ?*const std.Target = null,
};

pub const Request = struct {
    zig: []const u8,
    target: Target,
    language: Language,
    source: []const u8,
    object: []const u8,
    depfile: []const u8,
    options: []const Option,
    extra_flags: []const []const u8,
};

/// Returns a view into caller storage borrowing the request's strings, not
/// its options array. Keep both storage and strings intact through spawn.
/// Reserve max_fixed_args slots plus two per option and one per extra flag.
/// Failure leaves storage unchanged. Prefix ambiguous paths with `./`.
pub fn plan(storage: [][]const u8, request: Request) error{ UnsupportedTarget, InvalidArgument, NoSpaceLeft }![]const []const u8 {
    const platform = target.resolve(request.target.triple, request.target.host) catch return error.UnsupportedTarget;
    const cpu = request.target.cpu orelse platform.cpu.model;
    const model = if (cpu == platform.cpu.model) "-mcpu=baseline" else if (platform.cpu.arch == .x86_64 and cpu == &std.Target.x86.cpu.x86_64_v2) "-mcpu=x86_64_v2" else return error.UnsupportedTarget;
    try validate(request.zig);
    for ([_][]const u8{ request.source, request.object, request.depfile }) |path| try validate(path);
    for (request.options) |option| switch (option) {
        inline else => |value| try validate(value),
    };

    const cpp = request.language == .cpp;
    // Keep Debug checks without depending on a UBSan handler runtime.
    const prefix = [_][]const u8{ request.zig, if (cpp) "c++" else "cc", "-target", request.target.triple, model, "-O0", "-g", "-fno-omit-frame-pointer", "-fPIC", "-fsanitize-trap=undefined" };
    const suffix = [_][]const u8{ "-MD", "-MV", "-MF", request.depfile, "-x", if (cpp) "c++" else "c", "-c", request.source, "-o", request.object };
    const flags: []const []const u8 = if (cpp) &cpp_flags else &.{};
    const fixed = prefix.len + flags.len + suffix.len + request.extra_flags.len;
    if (storage.len < fixed or request.options.len > (storage.len - fixed) / 2) return error.NoSpaceLeft;

    @memcpy(storage[0..prefix.len], &prefix);
    @memcpy(storage[prefix.len..][0..flags.len], flags);
    var i: usize = prefix.len + flags.len;
    for (request.options) |option| {
        storage[i] = option.flag();
        storage[i + 1] = switch (option) {
            inline else => |value| value,
        };
        i += 2;
    }
    @memcpy(storage[i..][0..request.extra_flags.len], request.extra_flags);
    i += request.extra_flags.len;
    @memcpy(storage[i..][0..suffix.len], &suffix);
    return storage[0 .. i + suffix.len];
}

// Zig expands response files before parsing option operands.
fn validate(arg: []const u8) error{InvalidArgument}!void {
    if (arg.len == 0 or arg[0] == '@' or arg[0] == '-' or std.mem.findScalar(u8, arg, 0) != null) return error.InvalidArgument;
}

test "source suffixes match Zig's case-sensitive C++ extensions" {
    try testing.expectEqual(Language.c, language("dir.cpp/a.c"));
    for ([_][]const u8{ "a.cc", "a.cpp", "a.cxx", "a.C", "a.cp", "a.CPP", "a.c++" }) |path|
        try testing.expectEqual(Language.cpp, language(path));
    for ([_][]const u8{ "a.hpp", "a.Cpp", "a.cpp.o", "cpp" }) |path|
        try testing.expectEqual(null, language(path));
}

test "Debug argv preserves option order, duplicates and argument boundaries" {
    const request: Request = .{
        .zig = "my tools/zig",
        .target = .{ .triple = "aarch64-linux-gnu", .cpu = null },
        .language = .cpp,
        .source = "src/a file.cpp",
        .object = "out/a.o",
        .depfile = "deps/a.d",
        .options = &.{ .{ .include = "first dir" }, .{ .define = "N=1 + 2" }, .{ .after = "late dir" }, .{ .system = "second" }, .{ .define = "N=1 + 2" } },
        .extra_flags = &.{ "-UN", "-D", "N=3 + 4" },
    };
    const expected = [_][]const u8{
        "my tools/zig", "c++",                       "-target",        "aarch64-linux-gnu", "-mcpu=baseline", "-O0",         "-g",       "-fno-omit-frame-pointer",
        "-fPIC",        "-fsanitize-trap=undefined", "-ffreestanding", "-fno-exceptions",   "-fno-rtti",      "-nostdinc++", "-I",       "first dir",
        "-D",           "N=1 + 2",                   "-idirafter",     "late dir",          "-isystem",       "second",      "-D",       "N=1 + 2",
        "-UN",          "-D",                        "N=3 + 4",        "-MD",               "-MV",            "-MF",         "deps/a.d", "-x",
        "c++",          "-c",                        "src/a file.cpp", "-o",                "out/a.o",
    };
    var storage: [expected.len][]const u8 = undefined;
    @memset(&storage, "unused");
    try testing.expectError(error.NoSpaceLeft, plan(storage[0 .. expected.len - 1], request));
    for (storage) |arg| try testing.expectEqualStrings("unused", arg);
    const argv = try plan(&storage, request);
    try testing.expectEqual(expected.len, argv.len);
    for (expected, argv) |want, got| try testing.expectEqualStrings(want, got);
}

test "C uses an explicit platform and no implicit options" {
    var storage: [32][]const u8 = undefined;
    var request: Request = .{ .zig = "zig", .target = .{ .triple = "native", .cpu = null }, .language = .c, .source = "x.c", .object = "x.o", .depfile = "x.d", .options = &.{}, .extra_flags = &.{} };
    for ([_][]const u8{ "native", "x86_64-macos", "aarch64-windows" }) |name| {
        request.target.triple = name;
        try testing.expectError(error.UnsupportedTarget, plan(&storage, request));
    }
    for ([_][]const u8{ "x86_64-linux", "aarch64-linux", "aarch64-macos" }) |name| {
        request.target.triple = name;
        const argv = try plan(&storage, request);
        try testing.expectEqual(20, argv.len);
        try testing.expectEqualStrings("cc", argv[1]);
        try testing.expectEqualStrings(name, argv[3]);
        try testing.expectEqualStrings("-mcpu=baseline", argv[4]);
        try testing.expectEqualStrings("c", argv[15]);
    }
    request.target.cpu = &std.Target.x86.cpu.x86_64_v2;
    try testing.expectError(error.UnsupportedTarget, plan(&storage, request));
    const host = try target.resolve("x86_64-linux-musl", null);
    request.target = .{ .triple = "x86_64-native-gnu", .cpu = null, .host = &host };
    const native = try plan(&storage, request);
    try testing.expectEqualStrings("x86_64-native-gnu", native[3]);
    try testing.expectEqualStrings("-mcpu=baseline", native[4]);
    request.target = .{ .triple = "x86_64-linux", .cpu = &std.Target.x86.cpu.x86_64_v2 };
    for ([_]Language{ .c, .cpp }) |language_tag| {
        request.language = language_tag;
        const argv = try plan(&storage, request);
        try testing.expectEqualStrings("-mcpu=x86_64_v2", argv[4]);
        try testing.expectEqualStrings("-O0", argv[5]);
    }
    try testing.expectError(error.NoSpaceLeft, plan(&.{}, request));
    for ([_][]const u8{ "", "@args", "-E", "a\x00b" }) |bad| {
        request.options = &.{.{ .include = bad }};
        try testing.expectError(error.InvalidArgument, plan(&storage, request));
    }
}
