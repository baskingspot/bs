//! Logical POSIX paths. The package has no host name or parent, so an
//! absolute path or a walk above the root cannot name a package file.

const std = @import("std");
const print = std.debug.print;
const Io = std.Io;
const path = Io.Dir.path;
const mem = std.mem;
const testing = std.testing;

pub const Error = mem.Allocator.Error || error{ OutsidePackage, NamedModule, ForbiddenSeparator };

// A package-relative name cannot contain ':'. A user file named std.zig
// therefore cannot shadow a file from the standard library.
pub const std_prefix = "std:";
const compiler_prefix = "compiler:";
pub const test_runner = compiler_prefix ++ "test_runner.zig";
// The supplied Zig runner can import siblings in compiler:. Keep embedded
// sources in their own namespace so those imports cannot claim their slots.
const bs2_prefix = "bs2:";
/// Files at the lib directory's top, such as compiler_rt, which the core
/// session reads (src/bs2/CoreSession.zig).
const lib_prefix = "lib:";
pub const builtin = bs2_prefix ++ "builtin.zig";
pub const test_allocator = bs2_prefix ++ "test_allocator.zig";
pub const process_start = bs2_prefix ++ "process_start.zig";

pub fn isMain(name: []const u8) bool {
    return mem.findScalar(u8, name, ':') == null;
}

pub fn stdRelative(name: []const u8) ?[]const u8 {
    return mem.cutPrefix(u8, name, std_prefix);
}

pub fn library(name: []const u8) ?struct { directory: []const u8, relative: []const u8 } {
    if (stdRelative(name)) |file| return .{ .directory = "std", .relative = file };
    if (mem.cutPrefix(u8, name, compiler_prefix)) |file| return .{ .directory = "compiler", .relative = file };
    if (mem.cutPrefix(u8, name, bs2_prefix)) |file| return .{ .directory = "bs2", .relative = file };
    if (mem.cutPrefix(u8, name, lib_prefix)) |file| return .{ .directory = "", .relative = file };
    return null;
}

/// Main files have no prefix. Other modules use their -M identity, never
/// the local --dep alias or a host directory.
pub const Named = struct { module: []const u8, relative: []const u8 };

pub fn named(name: []const u8) ?Named {
    const rest = mem.cutPrefix(u8, name, "mod:") orelse return null;
    const id, const relative = mem.cutScalar(u8, rest, ':') orelse return null;
    if (id.len == 0 or mem.findAny(u8, id, "/\x00") != null) return null;
    return .{ .module = id, .relative = relative };
}

pub const Deps = std.array_hash_map.String([]const u8);
pub const Modules = std.array_hash_map.String(struct {
    root: []const u8,
    deps: Deps,
    single_threaded: ?bool = null,
    /// Shared source tree location. Null for isolated in-memory packages.
    directory: ?[]const u8 = null,
});

pub fn lookup(modules: *const Modules, importer: []const u8, literal: []const u8) ?[]const u8 {
    if (modules.count() == 0 or library(importer) != null) return null;
    const owner = if (named(importer)) |n| modules.get(n.module).? else modules.values()[0];
    const target = owner.deps.get(literal) orelse return null;
    return modules.get(target).?.root;
}

pub fn packageRelative(name: []const u8) []const u8 {
    if (named(name)) |n| return n.relative;
    if (library(name)) |lib| return lib.relative;
    return name;
}

pub fn canonical(name: []const u8) bool {
    const relative = packageRelative(name);
    if (mem.findAny(u8, relative, "\x00:") != null) return false;
    var components = mem.splitScalar(u8, relative, '/');
    while (components.next()) |part| {
        if (part.len == 0 or mem.eql(u8, part, ".") or mem.eql(u8, part, "..")) return false;
    }
    return true;
}

pub fn isZon(name: []const u8) bool {
    return mem.endsWith(u8, name, ".zon");
}

/// `importer` is a canonical package-relative file name. The result borrows
/// `literal` or lives in `arena`; keep both alive and do not free it separately.
pub fn resolve(arena: mem.Allocator, importer: []const u8, literal: []const u8) Error![]const u8 {
    // bs2 separates file and declaration with ':' and ELF strings with NUL.
    if (mem.findAny(u8, literal, ":\x00") != null) return error.ForbiddenSeparator;
    if (!mem.endsWith(u8, literal, ".zig") and !isZon(literal)) return error.NamedModule;
    return packageFile(arena, importer, literal);
}

/// Unlike imports, embedded files have no required extension.
pub fn embed(arena: mem.Allocator, importer: []const u8, literal: []const u8) Error![]const u8 {
    if (mem.findAny(u8, literal, ":\x00") != null) return error.ForbiddenSeparator;
    const leaf = path.basenamePosix(literal);
    if (literal.len == 0 or literal[literal.len - 1] == '/' or mem.eql(u8, leaf, ".") or mem.eql(u8, leaf, "..")) return error.OutsidePackage;
    return packageFile(arena, importer, literal);
}

fn packageFile(arena: mem.Allocator, importer: []const u8, literal: []const u8) Error![]const u8 {
    const relative = packageRelative(importer);
    const resolved = try relativeFile(arena, relative, literal);
    if (relative.len == importer.len) return resolved;
    return mem.concat(arena, u8, &.{ importer[0 .. importer.len - relative.len], resolved });
}

fn relativeFile(arena: mem.Allocator, importer: []const u8, literal: []const u8) Error![]const u8 {
    if (path.isAbsolutePosix(literal)) return error.OutsidePackage;

    const dir = path.dirnamePosix(importer) orelse "";
    if (mem.findScalar(u8, literal, '/') == null) {
        if (dir.len == 0) return literal;
        return mem.concat(arena, u8, &.{ dir, "/", literal });
    }
    const result = try path.resolveAllocPosix(arena, &.{ dir, literal });
    if (mem.startsWith(u8, result, "../")) {
        arena.free(result);
        return error.OutsidePackage;
    }
    return result;
}

test "root siblings borrow the literal, including POSIX backslashes" {
    for ([_][]const u8{ "lib.zig", ".zig", "a\\b.zig", "...zig" }) |literal| {
        const result = try resolve(testing.failing_allocator, "root.zig", literal);
        try testing.expectEqualStrings(literal, result);
        try testing.expect(result.ptr == literal.ptr);
    }
    try testing.expectError(error.OutOfMemory, resolve(testing.failing_allocator, "sub/a.zig", "b.zig"));
    try testing.expectError(error.OutOfMemory, resolve(testing.failing_allocator, "root.zig", "sub/b.zig"));
}

test "classify the literal before normalization" {
    const a = testing.failing_allocator;
    for ([_][]const u8{ "std", "", "lib.ZIG", "lib.zig/", "./lib", "x.ZON", "x.zon/" }) |name| {
        try testing.expectError(error.NamedModule, resolve(a, "root.zig", name));
    }
    try testing.expectEqualStrings("x.zon", try resolve(a, "root.zig", "x.zon"));
    try testing.expectError(error.ForbiddenSeparator, resolve(a, "root.zig", "x\x00.zon"));
    try testing.expectError(error.OutsidePackage, resolve(a, "sub/a.zig", "//x.zig"));
    try testing.expectError(error.ForbiddenSeparator, resolve(a, "root.zig", "a:b/../x.zig"));
    try testing.expectError(error.ForbiddenSeparator, resolve(a, "root.zig", "a\x00b.zig"));
}

test "embedded paths stay within the declaring module" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const source = "mod:left:sub/lib.zig";
    try testing.expectEqualStrings("mod:left:blob", try embed(a, source, "../blob"));
    for ([_][]const u8{ "", ".", "..", "dir/", "sub/..", "/blob", "../../blob" }) |literal|
        try testing.expectError(error.OutsidePackage, embed(a, source, literal));
    try testing.expectError(error.ForbiddenSeparator, embed(a, source, "mod:right:blob"));
    try testing.expectError(error.ForbiddenSeparator, embed(a, source, "x\x00y"));
}

test "all short component walks agree with a directory stack" {
    const choices = [_][]const u8{ "", ".", "..", "...", "x", "y.zig" };
    const count = 1 + choices.len * (1 + choices.len * (1 + choices.len));
    for ([_][]const u8{ "root.zig", "a/root.zig", "a/b/root.zig" }, 0..) |importer, depth| {
        for (0..count) |n| {
            var stack: [5][]const u8 = .{ "a", "b", undefined, undefined, undefined };
            var top = depth;
            var outside = false;
            var buf: [64]u8 = undefined;
            var literal = Io.Writer.fixed(&buf);
            var code = n;
            while (code != 0) : (code /= choices.len) {
                code -= 1; // Zero ends the walk; each other value selects a branch.
                const component = choices[code % choices.len];
                if (literal.end == 0 and component.len == 0) outside = true;
                try literal.print("{s}/", .{component});
                if (component.len == 0 or mem.eql(u8, component, ".")) continue;
                if (mem.eql(u8, component, "..")) {
                    if (top == 0) outside = true else top -= 1;
                } else {
                    stack[top] = component;
                    top += 1;
                }
            }
            try literal.writeAll("z.zig");
            errdefer print("from {s} import {s}\n", .{ importer, literal.buffered() });
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const result = resolve(arena.allocator(), importer, literal.buffered());
            if (outside) {
                try testing.expectError(error.OutsidePackage, result);
            } else {
                var expected_buf: [64]u8 = undefined;
                var expected = Io.Writer.fixed(&expected_buf);
                for (stack[0..top]) |dir| try expected.print("{s}/", .{dir});
                try expected.writeAll("z.zig");
                try testing.expectEqualStrings(expected.buffered(), try result);
            }
        }
    }
}
