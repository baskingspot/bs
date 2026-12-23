//! The note a failed build gets when its project's `build.zig.zon` names a
//! `minimum_zig_version` of a release bs does not compile. Upstream zig
//! does not check the field and bs does not refuse on it, since it is a
//! lower bound: older projects often build with the newest release. But
//! when such a build fails, the version is the likeliest reason.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const diag = @import("diag.zig");
const toolchain = @import("toolchain.zig");

/// The note for the project of `root_file`, the nearest directory with a
/// build.zig, or null for none.
pub fn note(arena: Allocator, io: Io, paths: diag.Paths, root_file: []const u8) !?diag.Note {
    const cwd = Io.Dir.cwd();
    var dir: []const u8 = cwd.realPathFileAlloc(io, Io.Dir.path.dirname(root_file) orelse ".", arena) catch return null;
    while (true) {
        if (cwd.access(io, try Io.Dir.path.join(arena, &.{ dir, "build.zig" }), .{})) |_| break else |_| {}
        dir = Io.Dir.path.dirname(dir) orelse return null;
    }
    const zon = try Io.Dir.path.join(arena, &.{ dir, "build.zig.zon" });
    const source = cwd.readFileAllocOptions(io, zon, arena, .limited(16 << 20), .of(u8), 0) catch return null;
    const found = topField(source, "minimum_zig_version") orelse return null;
    if (compiled(found.value)) return null;
    const start: u32 = @intCast(found.offset);
    return .{
        .loc = try paths.loc(arena, zon, source, start, start, start + @as(u32, @intCast(found.value.len)) + 2, false),
        .msg = try arena.print("bs compiles only Zig {s}, and this project's minimum_zig_version is '{s}'", .{ toolchain.version, found.value }),
    };
}

/// Whether `minimum` is of the release bs compiles, or not a version.
fn compiled(minimum: []const u8) bool {
    const v = std.SemanticVersion.parse(minimum) catch return true;
    const ours = comptime std.SemanticVersion.parse(toolchain.version) catch unreachable;
    return v.major == ours.major and v.minor == ours.minor;
}

/// The value of a ZON source's top-level string field `name` and its byte
/// offset, or null when it has none. Only the root struct's own field
/// counts: a dependency's table may not shadow it.
fn topField(source: [:0]const u8, name: []const u8) ?struct { value: []const u8, offset: usize } {
    // A tokenizer pass, nesting by braces, so that the field is read from
    // the root struct only.
    const buf = source;
    var tok: std.zig.Tokenizer = .init(buf);
    var depth: u32 = 0;
    var prev: [2]std.zig.Token.Tag = .{ .invalid, .invalid };
    var prev_name: []const u8 = "";
    while (true) {
        const tk = tok.next();
        switch (tk.tag) {
            .eof => return null,
            .l_brace => depth += 1,
            .r_brace => depth -|= 1,
            .string_literal => if (depth == 1 and prev[1] == .equal and prev[0] == .identifier and std.mem.eql(u8, prev_name, name)) {
                const lit = buf[tk.loc.start..tk.loc.end];
                return .{ .value = source[tk.loc.start + 1 .. tk.loc.start + lit.len - 1], .offset = tk.loc.start };
            },
            else => {},
        }
        if (tk.tag == .identifier) prev_name = buf[tk.loc.start..tk.loc.end];
        prev = .{ prev[1], tk.tag };
    }
}

test topField {
    const src =
        \\.{
        \\    .name = .x,
        \\    .dependencies = .{ .d = .{ .minimum_zig_version = "0.15.1" } },
        \\    .minimum_zig_version = "0.16.0",
        \\}
    ;
    const got = topField(src, "minimum_zig_version").?;
    try testing.expectEqualStrings("0.16.0", got.value);
    try testing.expectEqual(std.mem.find(u8, src, "\"0.16.0\"").?, got.offset);
    try testing.expect(topField(".{ .name = .x }", "minimum_zig_version") == null);
}
