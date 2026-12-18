//! A depfile records what Clang opened, not the earlier paths it skipped.

const std = @import("std");
const Io = std.Io;
const path = Io.Dir.path;
const Allocator = std.mem.Allocator;

const Paths = std.array_hash_map.String(void);

/// Given plan's argv and one translation unit's actual headers, return
/// possible earlier matches in header then search order. Arena owns all paths.
pub fn candidates(arena: Allocator, argv: []const []const u8, headers: []const []const u8) ![]const []const u8 {
    if (headers.len == 0) return &.{};
    // Clang ignores -I for a directory also specified as a system directory.
    var system: Paths = .empty;
    for ([_][]const u8{ "-isystem", "-idirafter" }) |flag| {
        for (argv, 0..) |arg, i| {
            if (std.mem.eql(u8, arg, flag)) try system.put(arena, try path.resolveAlloc(arena, &.{argv[i + 1]}), {});
        }
    }
    var search: Paths = .empty;
    for (argv, 0..) |arg, i| {
        const suffix = std.mem.cutPrefix(u8, arg, "-I") orelse continue;
        const dir = try path.resolveAlloc(arena, &.{if (suffix.len == 0) argv[i + 1] else suffix});
        if (!system.contains(dir)) try search.put(arena, dir, {});
    }
    for (system.keys()) |dir| try search.put(arena, dir, {});
    const dirs = search.keys();
    if (dirs.len < 2) return &.{};

    var result: Paths = .empty;
    for (headers) |header| {
        const file = try path.resolveAlloc(arena, &.{header});
        // Nested roots allow several include spellings for one file.
        for (dirs[1..], 1..) |dir, i| {
            const name = if (std.mem.eql(u8, dir, ".") and !path.isAbsolute(file)) file else blk: {
                const rest = std.mem.cutPrefix(u8, file, std.mem.trimEnd(u8, dir, "/")) orelse continue;
                break :blk std.mem.cutPrefix(u8, rest, "/") orelse continue;
            };
            for (dirs[0..i]) |earlier| try result.put(arena, try path.join(arena, &.{ earlier, name }), {});
        }
    }
    return result.keys();
}
