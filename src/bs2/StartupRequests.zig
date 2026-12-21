//! A failed start() analysis can read dozens of library files one by one.
//! Remember only the next demand, never a partial body. The enclosing manifest
//! fixes the compiler and invocation. Each step additionally binds the ordered
//! library prefix (including the generated wrapper) and the requested path.

const std = @import("std");
const Cache = std.Build.Cache;

const import_path = @import("import_path");

const Files = @import("Files.zig");

const StartupRequests = @This();

hash: Cache.HashHelper = .{},
count: usize = 0,
saved: std.ArrayList(u8) = .empty,

fn eligible(files: *const Files) bool {
    const observations = files.observations;
    return !observations.root and !observations.error_codes and
        files.embeds.count() == 0 and files.zon.count() == 0 and files.overlap == null;
}

fn key(r: *StartupRequests, files: *const Files, path: []const u8) Cache.BinDigest {
    if (r.count == 0) {
        // A narrowed @hasDecl(root, name) depends only on public membership.
        // Any wider root observation stops recording at that attempt.
        const decls = &files.by_path.values()[0].program.decls;
        r.hash.add(decls.count());
        for (decls.keys(), decls.values()) |name, decl| {
            r.hash.addBytes(name);
            r.hash.add(decl.is_pub);
        }
    }
    for (files.by_path.values()[r.count..files.observed]) |file| {
        if (import_path.isMain(file.path)) continue;
        r.hash.addBytes(file.path);
        r.hash.addBytes(file.program.tree.source);
    }
    r.count = files.observed;
    var h = r.hash;
    h.addBytes(path);
    return h.peekBin();
}

pub fn next(r: *StartupRequests, files: *const Files, seed: *[]const u8) ?[]const u8 {
    const bytes = seed.*;
    seed.* = &.{};
    const header = 2 + Cache.bin_digest_len;
    if (bytes.len < header or !eligible(files)) return null;
    const n = std.mem.readInt(u16, bytes[0..2], .little);
    if (n > bytes.len - header) return null;
    const path = bytes[header..][0..n];
    if (import_path.stdRelative(path) == null or !import_path.canonical(path) or
        !std.mem.endsWith(u8, path, ".zig") or files.by_path.contains(path)) return null;
    if (!std.mem.eql(u8, bytes[2..header], &r.key(files, path))) return null;
    seed.* = bytes[header + @as(usize, n) ..];
    return path;
}

pub fn record(r: *StartupRequests, arena: std.mem.Allocator, files: *const Files) !void {
    const need = files.missing.?;
    if (!eligible(files) or need.kind != .source or import_path.stdRelative(need.path) == null or
        need.path.len > 4096 or 2 + Cache.bin_digest_len + need.path.len > 16384 - r.saved.items.len) return;
    const digest = r.key(files, need.path);
    try r.saved.ensureUnusedCapacity(arena, 2 + digest.len + need.path.len);
    var size: [2]u8 = undefined;
    std.mem.writeInt(u16, &size, @intCast(need.path.len), .little);
    r.saved.appendSliceAssumeCapacity(&size);
    r.saved.appendSliceAssumeCapacity(&digest);
    r.saved.appendSliceAssumeCapacity(need.path);
}
