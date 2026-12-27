//! `bs new <path>`: writes a small project that is set up for tests. The
//! files are those of `src/new`, itself a project named hello, and the
//! baskingspot/skills that build.zig lists.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const skills = @import("skills");

const diag = @import("diag.zig");

const usage =
    \\Usage: bs new <path>
    \\
    \\Creates the directory <path> with a small project in it: a module, a
    \\program that uses it, tests, and instructions for coding agents. The last
    \\part of <path> names the project.
    \\
    \\Options:
    \\  -h, --help       Print this help and exit
    \\
;

const File = struct { path: []const u8, text: []const u8 };

/// What `render` replaces; the template says neither for another reason.
const template_name = "hello";
const template_fingerprint = "0x3610a686a90e6ea9";
const template = [_]File{
    .{ .path = "build.zig", .text = @embedFile("new/build.zig") },
    .{ .path = "build.zig.zon", .text = @embedFile("new/build.zig.zon") },
    .{ .path = "src/main.zig", .text = @embedFile("new/src/main.zig") },
    .{ .path = "src/root.zig", .text = @embedFile("new/src/root.zig") },
    // Not under its own name in bs, whose agents would follow it.
    .{ .path = "AGENTS.md", .text = @embedFile("new/agents.md") },
    .{ .path = ".gitignore", .text = ".zig-cache/\nzig-out/\nzig-pkg/\n" },
};

pub fn run(init: std.process.Init, args: []const []const u8) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    var target: ?[]const u8 = null;
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            try Io.File.stdout().writeStreamingAll(io, usage);
            return;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            diag.fatal("unrecognized parameter: '{s}'", .{arg});
        } else if (target != null) {
            diag.fatal("expected one path, found '{s}' and '{s}'", .{ target.?, arg });
        } else target = arg;
    }
    const path = target orelse {
        try Io.File.stderr().writeStreamingAll(io, usage);
        std.process.exit(1);
    };
    const base = Io.Dir.path.basename(path);
    const name = try packageName(arena, base) orelse
        diag.fatal("'{s}' cannot name a Zig package: use at most 32 letters, digits, '-' and '_', no digit first, and no Zig keyword, 'std', 'root' or 'builtin'", .{base});

    const cwd = Io.Dir.cwd();
    cwd.createDir(io, path, .default_dir) catch |err| switch (err) {
        error.PathAlreadyExists => diag.fatal("'{s}' already exists", .{path}),
        else => diag.fatal("unable to create '{s}': {t}", .{ path, err }),
    };
    var dir = try cwd.openDir(io, path, .{});
    defer dir.close(io);

    const rng: std.Random.IoSource = .{ .io = io };
    const print = fingerprint(rng.interface().intRangeLessThan(u32, 1, 0xffffffff), name);
    for (template) |file| try write(io, dir, .{ .path = file.path, .text = try render(arena, file.text, name, print) });
    for (skills.files) |file| try write(io, dir, .{ .path = try arena.print(".agents/skills/{s}", .{file[0]}), .text = file[1] });

    try Io.File.stdout().writeStreamingAll(io, try arena.print(
        \\Created {s}. Next:
        \\  cd {s}
        \\  bs build test
        \\
    , .{ name, path }));
}

fn write(io: Io, dir: Io.Dir, file: File) !void {
    if (Io.Dir.path.dirname(file.path)) |parent| try dir.createDirPath(io, parent);
    try dir.writeFile(io, .{ .sub_path = file.path, .data = file.text });
}

/// The package name for a directory name, with `-` as `_`. Null when that is
/// not a name that build.zig.zon and `@import` take.
fn packageName(arena: Allocator, base: []const u8) !?[]const u8 {
    const name = try arena.dupe(u8, base);
    std.mem.replaceScalar(u8, name, '-', '_');
    if (name.len > 32 or !std.zig.isValidId(name)) return null;
    for ([_][]const u8{ "std", "root", "builtin", "_" }) |taken| if (std.mem.eql(u8, name, taken)) return null;
    return name;
}

/// Upstream's (lib/compiler/Maker/Package.zig, `Fingerprint`): a random id
/// that is the package's for good, below a checksum of its name.
fn fingerprint(id: u32, name: []const u8) u64 {
    return @as(u64, std.hash.Crc32.hash(name)) << 32 | id;
}

fn render(arena: Allocator, text: []const u8, name: []const u8, print: u64) ![]const u8 {
    const numbered = try std.mem.replaceOwned(u8, arena, text, template_fingerprint, try arena.print("0x{x:0>16}", .{print}));
    return std.mem.replaceOwned(u8, arena, numbered, template_name, name);
}

test "package names" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("my_app2", (try packageName(arena, "my-app2")).?);
    try testing.expect(try packageName(arena, &@as([32]u8, @splat('a'))) != null);
    for ([_][]const u8{ "", ".", "..", "2048", "a.b", "error", "test", "std", "root", "-", &@as([33]u8, @splat('a')) }) |bad| try testing.expectEqual(null, try packageName(arena, bad));
}
