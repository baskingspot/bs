//! Parse argv without the executable name. Target resolution and file
//! access belong to the host, not the argument parser.

const std = @import("std");
const print = std.debug.print;
const testing = std.testing;

pub const usage =
    \\Usage: bs2 build-exe <root.zig> [options] [-femit-bin=<path>]
    \\       bs2 run <root.zig> [options]
    \\       bs2 help | version
    \\Options: -fentry=<name> (default main), -target <triple> (default native), -O Debug
    \\Currently supports static x86_64-linux Debug executables with an
    \\export fn main() u8 entry point and imports of sibling Zig files.
    \\
;

pub const Command = union(enum) {
    help,
    version,
    build_exe: Build,
    run: Build,
};

pub const Build = struct {
    root: []const u8,
    entry: []const u8,
    output: ?[]const u8,
    target: []const u8,
};

/// The result borrows argument bytes. Keep them unchanged until done.
pub fn parse(args: []const []const u8) !Command {
    if (args.len == 0) return error.MissingCommand;
    const cmd = args[0];
    if (std.mem.eql(u8, cmd, "help") or std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h")) {
        if (args.len != 1) return error.UnexpectedArgument;
        return .help;
    }
    if (std.mem.eql(u8, cmd, "version") or std.mem.eql(u8, cmd, "--version")) {
        if (args.len != 1) return error.UnexpectedArgument;
        return .version;
    }
    const run = std.mem.eql(u8, cmd, "run");
    if (!run and !std.mem.eql(u8, cmd, "build-exe")) return error.UnknownCommand;

    var root: ?[]const u8 = null;
    var entry: ?[]const u8 = null;
    var output: ?[]const u8 = null;
    var target: ?[]const u8 = null;
    var debug = false;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.cutPrefix(u8, arg, "-fentry=")) |name| {
            if (entry != null) return error.DuplicateOption;
            if (!std.zig.isValidId(name)) return error.InvalidEntry;
            entry = name;
        } else if (std.mem.cutPrefix(u8, arg, "-femit-bin=")) |path| {
            if (run) return error.UnsupportedOption;
            if (output != null) return error.DuplicateOption;
            if (path.len == 0) return error.InvalidOutput;
            output = path;
        } else if (std.mem.eql(u8, arg, "-target")) {
            if (target != null) return error.DuplicateOption;
            i += 1;
            if (i == args.len or args[i].len == 0 or args[i][0] == '-') return error.MissingTarget;
            target = args[i];
        } else if (std.mem.eql(u8, arg, "-O")) {
            if (debug) return error.DuplicateOption;
            i += 1;
            if (i == args.len or !std.mem.eql(u8, args[i], "Debug")) return error.ExpectedDebug;
            debug = true;
        } else {
            if (std.mem.startsWith(u8, arg, "-")) return error.UnsupportedOption;
            if (root != null) return error.UnexpectedArgument;
            if (!std.mem.endsWith(u8, arg, ".zig")) return error.InvalidRoot;
            root = arg;
        }
    }
    const build: Build = .{
        .root = root orelse return error.MissingRoot,
        .output = output,
        .entry = entry orelse "main",
        .target = target orelse "native",
    };
    return if (run) .{ .run = build } else .{ .build_exe = build };
}

test "standalone commands take no operands" {
    for ([_][]const u8{ "help", "-h", "--help" }) |cmd| try testing.expect(try parse(&.{cmd}) == .help);
    for ([_][]const u8{ "version", "--version" }) |cmd| try testing.expect(try parse(&.{cmd}) == .version);
    try testing.expectError(error.MissingCommand, parse(&.{}));
    try testing.expectError(error.UnknownCommand, parse(&.{"build"}));
    try testing.expectError(error.UnexpectedArgument, parse(&.{ "help", "run" }));
    try testing.expectError(error.UnexpectedArgument, parse(&.{ "version", "-h" }));
}

test "generated option subsets and orderings preserve values and reject repeats" {
    const seed = 0xb52;
    var rng: std.Random.DefaultPrng = .init(seed);
    const groups = [_][]const []const u8{
        &.{"src/a b.zig"},   &.{"-fentry=start_2"},  &.{ "-target", "x86_64-linux" },
        &.{ "-O", "Debug" }, &.{"-femit-bin=out=a"},
    };
    for ([_][]const u8{ "run", "build-exe" }, 0..) |cmd, kind| {
        for (0..16) |mask| {
            var order = [_]usize{ 0, 1, 2, 3, 4 };
            for (0..16) |trial| {
                rng.random().shuffle(usize, &order);
                var args: [10][]const u8 = undefined;
                args[0] = cmd;
                var n: usize = 1;
                for (order) |index| {
                    if (index != 0 and (mask >> @intCast(index - 1)) & 1 == 0) continue;
                    const group = groups[index];
                    @memcpy(args[n..][0..group.len], group);
                    n += group.len;
                }
                errdefer print("seed {x}, {s}, mask {x}, trial {d}\n", .{ seed, cmd, mask, trial });
                if (kind == 0 and mask & 8 != 0) {
                    try testing.expectError(error.UnsupportedOption, parse(args[0..n]));
                    continue;
                }
                const result = try parse(args[0..n]);
                try testing.expect(if (kind == 0) result == .run else result == .build_exe);
                const build = if (kind == 0) result.run else result.build_exe;
                try testing.expectEqualStrings("src/a b.zig", build.root);
                try testing.expectEqualStrings(if (mask & 1 != 0) "start_2" else "main", build.entry);
                try testing.expectEqualStrings(if (mask & 2 != 0) "x86_64-linux" else "native", build.target);
                try testing.expectEqualDeep(@as(?[]const u8, if (mask & 8 != 0) "out=a" else null), build.output);
                for (groups[1..], 0..) |group, bit| {
                    if ((mask >> @intCast(bit)) & 1 == 0) continue;
                    @memcpy(args[n..][0..group.len], group);
                    try testing.expectError(error.DuplicateOption, parse(args[0 .. n + group.len]));
                }
            }
        }
    }
}

test "malformed builds fail before reaching the host" {
    try testing.expectError(error.MissingRoot, parse(&.{ "run", "-O", "Debug" }));
    try testing.expectError(error.InvalidRoot, parse(&.{ "build-exe", "a.o" }));
    try testing.expectError(error.UnexpectedArgument, parse(&.{ "run", "a.zig", "b.zig" }));
    for ([_][]const u8{ "--", "-OReleaseFast", "-fentry", "-femit-bin", "-lc" }) |arg| {
        try testing.expectError(error.UnsupportedOption, parse(&.{ "build-exe", "a.zig", arg }));
    }
    try testing.expectError(error.InvalidEntry, parse(&.{ "run", "a.zig", "-fentry=" }));
    try testing.expectError(error.InvalidEntry, parse(&.{ "run", "a.zig", "-fentry=2bad" }));
    try testing.expectError(error.InvalidOutput, parse(&.{ "build-exe", "a.zig", "-femit-bin=" }));
    try testing.expectError(error.MissingTarget, parse(&.{ "run", "a.zig", "-target" }));
    try testing.expectError(error.MissingTarget, parse(&.{ "run", "a.zig", "-target", "-O" }));
    try testing.expectError(error.ExpectedDebug, parse(&.{ "run", "a.zig", "-O" }));
    try testing.expectError(error.ExpectedDebug, parse(&.{ "run", "a.zig", "-O", "ReleaseSafe" }));
}
