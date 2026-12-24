//! std's compiler protocol (`--listen=-`), which `zig build`'s compile
//! steps speak.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const BuildRunner = @import("BuildRunner.zig");
const compilation = @import("compilation.zig");
const diag = @import("diag.zig");
const Frontend = @import("Frontend.zig");
const Incremental = @import("Incremental.zig");
const options = @import("options.zig");
const toolchain = @import("toolchain.zig");
const ToolRecord = @import("ToolRecord.zig");

/// All four servers accept a sequence of updates terminated by exit or
/// EOF. Consume the whole frame before handing control to the compiler.
pub fn nextUpdate(server: *std.zig.Server) !bool {
    const hdr = server.receiveMessage() catch |err| switch (err) {
        error.EndOfStream => return false,
        else => |e| return e,
    };
    switch (hdr.tag) {
        .exit => return false,
        .update => try server.in.discardAll(hdr.bytes_len),
        else => diag.fatal("unrecognized message from client: 0x{x}", .{@backingInt(hdr.tag)}),
    }
    return true;
}

test "listen: only complete updates run, and exit leaves later frames unread" {
    const update = "\x01\x00\x00\x00\x03\x00\x00\x00abc";
    const exit = "\x00\x00\x00\x00\x00\x00\x00\x00";
    const stream = update ++ update ++ exit ++ update;
    for (0..stream.len + 1) |cut| {
        var in: Io.Reader = .fixed(stream[0..cut]);
        var out: Io.Writer = .fixed(&.{});
        var server: std.zig.Server = .{ .in = &in, .out = &out };
        const complete = @min(cut / update.len, 2);
        for (0..complete) |_| try testing.expect(try nextUpdate(&server));
        if (complete < 2 and cut % update.len >= 8) {
            try testing.expectError(error.EndOfStream, nextUpdate(&server));
        } else {
            try testing.expect(!try nextUpdate(&server));
            if (cut >= 2 * update.len + exit.len) try testing.expectEqual(2 * update.len + exit.len, in.seek);
        }
    }
}

/// An update of `serve` that met a source that changed since it read it.
/// `bs build --watch` forgets what a step reads before it asks for an
/// update, so it would never again update one that ended without an answer.
const Restart = struct {
    /// Set for a `serve` that answers an update that another began: the
    /// input that one had read and not used yet, in hexadecimal.
    const variable = "BS_LISTEN_RESTART";

    var io: Io = undefined;
    var argv: []const []const u8 = undefined;
    var environ: std.process.Environ.Map = undefined;

    /// Replaces this process with one that does the update. Like a build
    /// that is killed, this one leaves the cache as it was or done.
    fn startOver() void {
        std.process.replace(io, .{ .argv = argv, .environ_map = &environ }) catch {}; // ziglint-ignore: Z026 -- the caller reports what changed
    }
};

/// Serves std's compiler protocol (std/zig/Server.zig) on stdin and stdout,
/// as upstream's `--listen=-`: `zig build`'s compile steps send `update`
/// and then `exit`. Each update builds into `<local cache>/o/<digest>/`
/// and answers with the inputs it read, then either the errors or the
/// digest; errors travel as an ErrorBundle (`diag.toBundle`).
pub fn serve(init: std.process.Init, args: []const []const u8, opts: options.Options) !void {
    const io = init.io;
    var in_buf: [256]u8 = undefined;
    var out_buf: [4096]u8 = undefined;
    var in = Io.File.stdin().readerStreaming(io, &in_buf);
    var out = Io.File.stdout().writerStreaming(io, &out_buf);
    var server: std.zig.Server = .{ .in = &in.interface, .out = &out.interface };

    var restarted = false;
    if (init.environ_map.get(Restart.variable)) |unread| {
        in.interface.end = (try std.fmt.hexToBytes(&in_buf, unread)).len;
        restarted = true;
        // Not for the processes this one starts.
        _ = init.environ_map.swapRemove(Restart.variable);
    }
    const arena = init.arena.allocator();
    const argv = try arena.dupe([]const u8, args);
    argv[0] = try std.process.executablePathAlloc(io, arena);
    Restart.io = io;
    Restart.argv = argv;
    Restart.environ = try init.environ_map.clone(arena);
    Frontend.start_over = Restart.startOver;

    // The release whose build runner asks: it fails the step on another.
    if (!restarted) try server.serveStringMessage(.zig_version, toolchain.version);
    if (!restarted) try server.serveConfig(.{ .flags = .{
        .output_mode = switch (opts.command) {
            .build_obj, .test_obj => .Obj,
            .build_lib => .Lib,
            else => .Exe,
        },
        .link_mode = if (opts.dynamic or (opts.link_libc and !opts.musl and !opts.command.isObj() and opts.command != .build_lib)) .dynamic else .static,
        .link_libc = opts.link_libc,
        .link_libcpp = opts.link_libcpp,
        .link_libunwind = opts.link_libunwind and opts.bs_target != .aarch64_macos,
        .pie = false,
    } });

    if (opts.unsupported) |msg| {
        while (try nextUpdate(&server)) try serveUnsupported(&server, init.gpa, msg);
        std.process.exit(0);
    }
    var listener: Listener = try .open(init, args, opts);
    const root_node = std.Progress.start(io, .{});
    defer root_node.end();
    while (restarted or try nextUpdate(&server)) {
        restarted = false;
        var unread_buf: [2 * in_buf.len]u8 = undefined;
        try Restart.environ.put(Restart.variable, std.mem.print(&unread_buf, "{x}", .{in.interface.buffered()}) catch unreachable);
        const reply = try listener.update(root_node);
        if (reply.inputs.len != 0) try server.serveStringMessage(.file_system_inputs, reply.inputs);
        switch (reply.outcome) {
            .ok => |r| {
                try server.serveEmitDigest(&reply.output.?.digest, .{ .flags = .{ .cache_hit = r.cache_hit } });
                try server.serveErrorBundle(.error_bundle, .empty);
            },
            .errors => |diags| try serveErrors(&server, init.gpa, diags, opts.reference_trace),
            .failed => try serveErrors(&server, init.gpa, &.{.{ .loc = null, .msg = "the link failed; its error is on bs's stderr" }}, null),
        }
    }
    std.process.exit(0);
}

/// A compilation that is built again for each update.
pub const Listener = struct {
    init: std.process.Init,
    /// What the last update allocated, its reply included: a session under
    /// `--watch` has any number of updates.
    scratch: std.heap.ArenaAllocator,
    job: compilation.Job,
    outs: [2]Output,
    /// Which bs `bs build` last ran with this local cache, an input of
    /// every compilation, so that the runner's caches tell bs binaries
    /// apart (`BuildRunner.compiler_file`).
    compiler_id: ?[]const u8,

    /// Where the build runner looks for an output:
    /// `<local cache>/o/<hex digest>/<binary name>`.
    pub const Output = struct { digest: [16]u8, bin: ?[]const u8, docs: ?[]const u8 };

    pub const Reply = struct {
        outcome: compilation.Outcome,
        /// After a build that succeeded, whether or not it wrote anything:
        /// the runner takes an update without errors and without a digest
        /// for a crash if bs warned of something on stderr, and then waits
        /// for bs to exit.
        output: ?Output,
        /// The body of `file_system_inputs`.
        inputs: []const u8,
    };

    pub fn open(init: std.process.Init, args: []const []const u8, opts: options.Options) !Listener {
        const io = init.io;
        const arena = init.arena.allocator();
        const job: compilation.Job = try .init(init, args, opts);
        // The output goes into one of the compilation's two directories.
        // `zig build --watch` watches the output that run steps execute,
        // also while it builds: a build that wrote into that directory
        // would look like a change once it is done, and run them again. So
        // a build that cannot leave the last output as it is writes into
        // the other directory, as upstream's outputs move to a new
        // digest's directory when they change.
        var outs: [2]Output = undefined;
        _, const key = try Incremental.compilationKey(arena, io, job.compile_args, job.zig_lib_dir, job.cache_target);
        const name = try compilation.outputName(arena, opts.command, opts.dynamic, opts.version, job.stem, opts.bs_target == .aarch64_macos);
        // A step without a binary (`-fno-emit-bin`, such as a `check`
        // step) still writes one there when the cache can take the build:
        // the cache answers a build whose inputs did not change only from
        // an output, and the runner sends such steps an update on every
        // build. The runner does not look at the binary.
        const hidden = opts.emit_bin == .none and job.cacheable();
        for (&outs, Incremental.outputDigests(key)) |*o, digest| {
            const dir = try Io.Dir.path.join(arena, &.{ job.cache_dirs.local, "o", &std.fmt.bytesToHex(digest, .lower) });
            o.* = .{
                .digest = digest,
                .bin = switch (opts.emit_bin) {
                    .none => if (hidden) try Io.Dir.path.join(arena, &.{ dir, name }) else null,
                    .path => |p| p,
                    .default => try Io.Dir.path.join(arena, &.{ dir, name }),
                },
                .docs = switch (opts.emit_docs) {
                    .none => null,
                    .path => |p| p,
                    .default => try arena.print("{s}/{s}-docs", .{ dir, job.stem }),
                },
            };
        }
        // Upstream's compiler creates the local cache's `tmp`, where the
        // build runner then writes the configuration without creating it.
        try Io.Dir.cwd().createDirPath(io, try Io.Dir.path.join(arena, &.{ job.cache_dirs.local, "tmp" }));
        const id = try Io.Dir.path.join(arena, &.{ job.cache_dirs.local, BuildRunner.compiler_file });
        return .{
            .init = init,
            .scratch = .init(init.gpa),
            .job = job,
            .outs = outs,
            .compiler_id = if (Io.Dir.cwd().access(io, id, .{})) |_| id else |_| null,
        };
    }

    /// The reply is valid until the next update.
    pub fn update(l: *Listener, node: std.Progress.Node) !Reply {
        _ = l.scratch.reset(.free_all);
        var init = l.init;
        init.arena = &l.scratch;
        const io = init.io;
        const arena = l.scratch.allocator();
        const job = &l.job;
        const cwd = Io.Dir.cwd();
        // First, for its lock: another build of this compilation may be
        // writing the outputs, or maintenance deleting them.
        var inc = job.openCache(l.outs[0].bin);
        defer if (inc) |*i| i.close();
        // The last output is the newer one: a build that leaves it
        // as it is does not touch it.
        var current: u1 = 0;
        var alt_path: ?[]const u8 = null;
        if (job.opts.emit_bin != .path) if (l.outs[0].bin) |a| {
            const b = l.outs[1].bin.?;
            const ta = if (cwd.statFile(io, a, .{})) |st| st.mtime.toNanoseconds() else |_| null;
            const tb = if (cwd.statFile(io, b, .{})) |st| st.mtime.toNanoseconds() else |_| null;
            if (tb != null and (ta == null or tb.? > ta.?)) current = 1;
            if (ta != null or tb != null) alt_path = l.outs[1 - current].bin;
        };
        const out_path = l.outs[current].bin;
        var inputs: std.ArrayList(u8) = .empty;
        const outcome = try compilation.compile(init, job, if (inc) |*i| i else null, out_path, alt_path, node, &inputs);
        // `finishRecord` ends a verifying child whose nodes are the edit
        // build's, so this one could not build what the edit build did.
        if (inc) |i| if (i.verify == .full) {
            if (outcome == .errors) try diag.printDiagnostics(io, outcome.errors, .text);
            std.process.exit(1);
        };
        if (l.compiler_id) |p| try compilation.appendInput(arena, &inputs, p);
        var output: ?Output = null;
        if (outcome == .ok) {
            if (outcome.ok.at_alt) current = 1 - current;
            const o = l.outs[current];
            if (o.docs) |p| try compilation.emitDocs(init, job, p, outcome.ok.cache_hit);
            output = o;
        }
        return .{
            .outcome = outcome,
            .output = output,
            .inputs = try prefixInputs(arena, io, inputs.items, .{ .zig_lib_dir = job.zig_lib_dir, .cache_dirs = job.cache_dirs, .build_root = job.opts.build_root }),
        };
    }
};

/// Answers every update with `diags`, for a command bs does not
/// implement.
pub fn serveFailure(init: std.process.Init, diags: []const diag.Diagnostic) !void {
    const io = init.io;
    var in_buf: [256]u8 = undefined;
    var out_buf: [4096]u8 = undefined;
    var in = Io.File.stdin().readerStreaming(io, &in_buf);
    var out = Io.File.stdout().writerStreaming(io, &out_buf);
    var server: std.zig.Server = .{ .in = &in.interface, .out = &out.interface };
    try server.serveStringMessage(.zig_version, toolchain.version);
    try server.serveConfig(.{ .flags = .{ .output_mode = .Exe, .link_mode = .static, .link_libc = false, .link_libcpp = false, .link_libunwind = false, .pie = false } });
    while (try nextUpdate(&server)) try serveErrors(&server, init.gpa, diags, null);
    std.process.exit(0);
}

pub fn serveUnsupported(server: *std.zig.Server, gpa: Allocator, msg: []const u8) !void {
    try serveErrors(server, gpa, &.{.{ .code = .unsupported, .loc = null, .msg = msg }}, null);
}

fn serveErrors(server: *std.zig.Server, gpa: Allocator, diags: []const diag.Diagnostic, ref_limit: ?u32) !void {
    var wip: std.zig.ErrorBundle.Wip = try .init(gpa);
    defer wip.deinit();
    try diag.toBundle(&wip, diags, ref_limit);
    var log: std.ArrayList(u8) = .empty;
    defer log.deinit(gpa);
    for (diags) |d| for (d.log) |l| {
        try log.appendSlice(gpa, l);
        try log.append(gpa, '\n');
    };
    var bundle = try wip.toOwnedBundle(log.items);
    defer bundle.deinit(gpa);
    try server.serveErrorBundle(.error_bundle, bundle);
}

/// The `file_system_inputs` message body: each absolute path relative to
/// the first of the build runner's cache prefixes that contains it (zig
/// lib, local cache, global cache, build root; else the working
/// directory), as one prefix byte (`PathPrefix` + 1) and the sub path,
/// separated by zero bytes; empty when there is nothing to report, which
/// is then not sent (the runner cannot parse an empty list).
pub fn prefixInputs(arena: Allocator, io: Io, inputs: []const u8, job: struct { zig_lib_dir: []const u8, cache_dirs: Frontend.CacheDirs, build_root: ?[]const u8 }) ![]const u8 {
    if (inputs.len == 0) return "";
    const cwd = try std.process.currentPathAlloc(io, arena);
    const Prefix = std.zig.Server.Message.PathPrefix;
    const Root = struct { prefix: Prefix, path: []const u8 };
    var roots: std.ArrayList(Root) = .empty;
    try roots.append(arena, .{ .prefix = .zig_lib, .path = try Io.Dir.path.resolveAlloc(arena, &.{ cwd, job.zig_lib_dir }) });
    try roots.append(arena, .{ .prefix = .local_cache, .path = try Io.Dir.path.resolveAlloc(arena, &.{ cwd, job.cache_dirs.local }) });
    try roots.append(arena, .{ .prefix = .global_cache, .path = try Io.Dir.path.resolveAlloc(arena, &.{ cwd, job.cache_dirs.global }) });
    if (job.build_root) |br| try roots.append(arena, .{ .prefix = .build_root, .path = try Io.Dir.path.resolveAlloc(arena, &.{ cwd, br }) });
    try roots.append(arena, .{ .prefix = .cwd, .path = cwd });
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, inputs, 0);
    while (it.next()) |marked| {
        const raw = std.mem.cutPrefix(u8, marked, &.{ToolRecord.missing_mark}) orelse marked;
        const abs = try Io.Dir.path.resolveAlloc(arena, &.{ cwd, raw });
        for (roots.items) |r| {
            if (abs.len > r.path.len and std.mem.startsWith(u8, abs, r.path) and abs[r.path.len] == '/') {
                if (out.items.len != 0) try out.append(arena, 0);
                try out.append(arena, @backingInt(r.prefix) + 1);
                try out.appendSlice(arena, abs[r.path.len + 1 ..]);
                break;
            }
        } else {
            if (out.items.len != 0) try out.append(arena, 0);
            try out.append(arena, @backingInt(Prefix.cwd) + 1);
            try out.appendSlice(arena, abs);
        }
    }
    return out.items;
}

test prefixInputs {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = testing.io;
    const lib = "/z/lib";
    const dirs: Frontend.CacheDirs = .{ .local = "/p/.zig-cache", .global = "/g" };
    const inputs = try std.mem.join(arena, "\x00", &.{ try Io.Dir.path.join(arena, &.{ lib, "std/std.zig" }), "/p/build.zig", "/g/p/dep/build.zig" });
    try testing.expectEqualStrings("\x02std/std.zig\x00\x05build.zig\x00\x04p/dep/build.zig", try prefixInputs(arena, io, inputs, .{ .zig_lib_dir = lib, .cache_dirs = dirs, .build_root = "/p" }));
    // Nothing to report: nothing to send.
    try testing.expectEqualStrings("", try prefixInputs(arena, io, "", .{ .zig_lib_dir = lib, .cache_dirs = dirs, .build_root = "/p" }));
    // A file that must not exist is watched like any other.
    try testing.expectEqualStrings("\x05new.h", try prefixInputs(arena, io, &(.{ToolRecord.missing_mark} ++ "/p/new.h".*), .{ .zig_lib_dir = lib, .cache_dirs = dirs, .build_root = "/p" }));
}
