//! x86-64 Linux backend for the closed set of Session jobs.

const std = @import("std");
const Writer = std.Io.Writer;
const builtin = @import("builtin");

const byte_loop = @import("byte_loop");
const cli = @import("cli");
const cursor_window = @import("cursor_window");
const paths = @import("import_path");
const IntegerFacts = @import("integer_facts");
const ir = @import("ir");
const bounded_sums = @import("reduction");
const reduction = @import("reduction_emitter");
const Session = @import("session");
const sysv = @import("sysv_amd64");

const atomics = @import("atomics.zig");
const floats = @import("floats.zig");
const integers = @import("integers.zig");
const naked = @import("naked.zig");
const Prefix = @import("Prefix.zig");
const trace = @import("trace.zig");
const vectors = @import("vectors.zig");

pub fn main(init: std.process.Init.Minimal) !void {
    var storage = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer storage.deinit();
    const arena = storage.allocator();
    const argv = try init.args.toSlice(arena);
    const executable = argv.len > 1 and std.mem.eql(u8, argv[1], "--main");
    const graph = executable and argv.len > 5 and std.mem.eql(u8, argv[5], "build-exe");
    const args = if (graph) argv else argv[@intFromBool(executable)..];
    if (args.len < 4 or (!graph and args.len > 6)) return error.ExpectedSourceModeOutputAndOptionalImports;
    const mode = std.meta.stringToEnum(reduction.Mode, args[2]) orelse return error.UnknownMode;
    var threaded: std.Io.Threaded = .init_single_threaded;
    const io = threaded.io();
    const cwd = std.Io.Dir.cwd();
    const dep = if (!graph and args.len >= 5) std.mem.cutPrefix(u8, args[args.len - 1], "--dep=") else null;
    if (!graph and args.len == 6 and dep == null) return error.InvalidDependency;
    const lib = if (args.len > 5 or (args.len == 5 and dep == null)) args[4] else null;
    const build = if (graph) try parseModules(arena, args[5..]) else try singleSource(arena, args[1], dep);
    try build.graph.locate(arena, try std.process.currentPathAlloc(io, arena));
    var s = Session.init(std.heap.page_allocator);
    defer s.deinit();
    // Growing the module must not strand old buffers among function scratch.
    var out = Writer.Allocating.init(std.heap.page_allocator);
    defer out.deinit();
    compileFiles(&s, arena, io, lib, &build, executable, mode, &out.writer) catch |err| {
        if (s.diagnostic) |d| std.debug.print("{s}: {t}: ", .{ d.file, d.reason });
        std.debug.print("{s}: cannot emit LLVM: {t}\n", .{ build.root, err });
        std.process.exit(1);
    };
    try cwd.writeFile(io, .{ .sub_path = args[3], .data = out.written() });
}

fn parseModules(arena: std.mem.Allocator, args: []const []const u8) !cli.Build {
    // Delegate graph validation and import aliases to bs2. Don't silently
    // accept other driver options such as C inputs or target overrides.
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        // Zig build spells out these defaults in Debug module graphs.
        if (std.mem.eql(u8, arg, "-fno-single-threaded") or std.mem.eql(u8, arg, "-fno-strip")) continue;
        if (std.mem.eql(u8, arg, "--dep") or std.mem.eql(u8, arg, "-O")) {
            i += 1;
        } else if (!std.mem.startsWith(u8, arg, "-M") and !std.mem.startsWith(u8, arg, "-O")) return error.UnsupportedOption;
    }
    return (try cli.parse(arena, args)).build_exe;
}

test "module graphs accept split Debug but reject release modes" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    _ = try parseModules(a, &.{ "build-exe", "-O", "Debug", "-Mroot=root.zig" });
    _ = try parseModules(a, &.{ "build-exe", "-fno-single-threaded", "-Odebug", "--dep", "lib", "-Mroot=root.zig", "-fno-strip", "-Mlib=lib.zig" });
    try std.testing.expectError(error.UnsupportedOption, parseModules(a, &.{ "build-exe", "-fsingle-threaded", "-Mroot=root.zig" }));
    try std.testing.expectError(error.ExpectedDebug, parseModules(a, &.{ "build-exe", "-O", "ReleaseFast", "-Mroot=root.zig" }));
    try std.testing.expectError(error.UnsupportedOption, parseModules(a, &.{ "build-exe", "-OReleaseFast", "-Mroot=root.zig" }));
}

fn singleSource(arena: std.mem.Allocator, root: []const u8, dep: ?[]const u8) !cli.Build {
    if (dep) |spec| {
        const parts = std.mem.cutScalar(u8, spec, '=');
        const name = if (parts) |p| p[0] else spec;
        if (!std.zig.isValidId(name) or std.mem.eql(u8, name, "root")) return error.InvalidDependency;
        const file = if (parts) |p| p[1] else try arena.print("{s}.zig", .{name});
        if (!paths.canonical(file) or std.mem.findScalar(u8, file, ':') != null) return error.InvalidDependency;
        const sibling = try std.Io.Dir.path.join(arena, &.{ std.Io.Dir.path.dirname(root) orelse ".", file });
        return parseModules(arena, &.{ "build-exe", "--dep", name, try arena.print("-Mroot={s}", .{root}), try arena.print("-M{s}={s}", .{ name, sibling }) });
    }
    return parseModules(arena, &.{ "build-exe", try arena.print("-Mroot={s}", .{root}) });
}

fn sourcePath(arena: std.mem.Allocator, lib: ?[]const u8, build: *const cli.Build, path: []const u8) ![]const u8 {
    const std_path = paths.stdRelative(path);
    const module, const file = build.graph.source(build.root, path);
    const base = if (std_path != null) lib orelse return error.UnsupportedImport else std.Io.Dir.path.dirname(module) orelse ".";
    const relative = std_path orelse file;
    if (std.mem.findScalar(u8, relative, ':') != null) return error.UnsupportedImport;
    return std.Io.Dir.path.join(arena, &.{ base, relative });
}

// Match the native driver's cold import window. A missing library file
// restarts the current body, which can include a large comptime expansion.
// Session consumes a prediction only when the body asks for that exact path.
const ColdImports = struct {
    batch: Session.Candidates = .{},
    seen: std.array_hash_map.String(void) = .empty,
    cursor: usize = 0,
    skip: usize = 2,
    remaining: usize = 3 << 20,

    fn fill(c: *ColdImports, s: *Session, arena: std.mem.Allocator, io: std.Io, lib: ?[]const u8, build: *const cli.Build) !void {
        if (c.skip != 0) {
            c.skip -= 1;
            return;
        }
        const first = c.seen.count();
        if (first == c.batch.items.len or c.remaining == 0) return;
        try s.candidateImports(&c.cursor, &c.seen, arena, c.batch.items.len);
        const cwd = std.Io.Dir.cwd();
        for (c.seen.keys()[first..]) |name| {
            const filename = sourcePath(arena, lib, build, name) catch continue;
            const stat = cwd.statFile(io, filename, .{ .follow_symlinks = false }) catch continue;
            if (stat.kind != .file or stat.size >= @min(c.remaining, 128 << 10)) continue;
            const n: usize = @intCast(stat.size);
            c.remaining -= n + 1;
            const buf = try arena.alloc(u8, n + 1);
            const bytes = cwd.readFile(io, filename, buf) catch continue;
            if (bytes.len != n) continue;
            buf[n] = 0;
            c.batch.items[c.batch.len] = .{ .path = name, .input = .{ .bytes = buf[0..n :0] } };
            c.batch.len += 1;
        }
        s.candidates = &c.batch;
    }
};

fn compileFiles(s: *Session, arena: std.mem.Allocator, io: std.Io, lib: ?[]const u8, build: *const cli.Build, executable: bool, mode: reduction.Mode, w: *Writer) !void {
    const root = std.Io.Dir.path.basename(build.root);
    var next: ?[]const u8 = if (executable) try s.requestMain(root) else try s.request(root, null);
    s.setModules(build.graph.modules);
    // Enable cold prefix tracking without reusing any native code.
    if (executable) s.restoreDeclarations("");
    var cold: ColdImports = .{};
    defer s.candidates = null;
    var files: usize = 0;
    while (next) |path| {
        if (files + cold.batch.consumed == 4096) return error.TooManyFiles;
        files += 1;
        const filename = try sourcePath(arena, lib, build, path);
        const source = try std.Io.Dir.cwd().readFileAllocOptions(io, filename, arena, .limited(16 * 1024 * 1024), .of(u8), 0);
        if (executable and s.wantsCandidates()) try cold.fill(s, arena, io, lib, build);
        if (files + cold.batch.len > 4096) s.candidates = null;
        next = try s.supply(source);
    }
    try emit(s, arena, mode, w);
}

const Binding = union(enum) {
    call: usize,
    code: usize,
    divmod,
    math: []const u8,
    weak: i64,
    data: struct { index: usize, offset: u32, tls: bool },
};

const Function = struct {
    name: []const u8,
    body: ir.Function,
    bindings: []const Binding,
    /// Parameters passed in vector registers. Both sides convert the bits.
    floats: floats.Parameters = .empty,

    fn parameters(self: Function) []const ir.Value {
        for (self.body.values, 0..) |v, i| if (v.kind != .parameter) return self.body.values[0..i];
        return self.body.values;
    }

    fn signature(self: Function, w: *Writer) !void {
        const ext: []const u8 = if (self.body.result_extension) |sign| (if (sign == .signed) "signext " else "zeroext ") else "";
        try w.print("{s}i{d} @\"{s}\"(", .{ ext, @backingInt(self.body.result), self.name });
    }
};

/// A float operand kept in an integer register crosses register files on
/// both sides of a call. Mark parameters read by float operations, then
/// those only passed on as marked ones.
fn floatParameters(arena: std.mem.Allocator, functions: []Function, direct: []const bool) !void {
    const Edge = struct { caller: usize, param: usize, callee: usize, arg: usize };
    var edges: std.ArrayList(Edge) = .empty;
    for (functions, direct, 0..) |*func, private, caller| {
        if (!private) continue;
        const params = func.parameters().len;
        func.floats = floats.parameters(func.body, params);
        var site: usize = 0;
        for (func.body.values) |v| {
            if (v.kind != .call or v.kind.call.target != null) continue;
            while (site < func.bindings.len and func.bindings[site] != .call) site += 1;
            if (site == func.bindings.len) return error.MissingBinding;
            const callee = func.bindings[site].call;
            site += 1;
            // Only a C call passes records, which shift later arguments.
            if (!direct[callee]) continue;
            const c = v.kind.call;
            for (func.body.arguments[c.start..][0..c.len], 0..) |ref, arg| {
                if (ref < params) try edges.append(arena, .{ .caller = caller, .param = ref, .callee = callee, .arg = arg });
            }
        }
    }
    var changed = true;
    while (changed) {
        changed = false;
        for (edges.items) |e| {
            if (!functions[e.callee].floats.isSet(e.arg) or functions[e.caller].floats.isSet(e.param)) continue;
            functions[e.caller].floats.set(e.param);
            changed = true;
        }
    }
}

fn compile(arena: std.mem.Allocator, source: [:0]const u8, mode: reduction.Mode, w: *Writer) !void {
    var s = Session.init(std.heap.page_allocator);
    defer s.deinit();
    _ = try s.request("root.zig", null);
    if (try s.supply(source) != null) return error.UnsupportedImport;
    try emit(&s, arena, mode, w);
}

fn emit(s: *Session, arena: std.mem.Allocator, mode: reduction.Mode, w: *Writer) !void {
    if (s.state != .building) return error.NoProgram;
    const data = s.state.building.data;
    const units = s.state.building.units;
    if (units.count() == 0) return error.NoFunctions;
    const functions = try arena.alloc(Function, units.count());
    var symbols: std.StringHashMapUnmanaged(usize) = .empty;
    for (units.keys(), 0..) |name, index| try symbols.put(arena, name, index);
    for ([_][]const u8{ "bs2:trace", "bs2:trace:push", "__bs_main", "__bs_tls_desc", "__udivmodti4" }) |reserved| {
        if (symbols.contains(reserved)) return error.UnsupportedSymbolName;
    }
    for (units.values(), 0..) |unit, index| for (unit.aliases.items) |alias| {
        const slot = try symbols.getOrPut(arena, alias.name);
        if (!slot.found_existing) slot.value_ptr.* = index else if (!alias.weak) return error.DuplicateSymbol;
    };
    var count: usize = 0;
    var extended: std.StringHashMapUnmanaged(u8) = .empty;
    // Keep jobs indexed by their issuing revision, not scheduler order.
    // Forward calls and recursive cycles have signatures before emission.
    while (try s.next(arena)) |job| {
        const index = job.ticket.index;
        const name = units.keys()[index];
        errdefer if (!builtin.is_test) std.debug.print("function {s}: ", .{name});
        const unit = units.values()[index];
        if (unit.alignment != null) return error.UnsupportedSymbolAttributes;
        const f = job.input;
        if (!std.meta.eql(f.floats orelse ir.FloatAbi.empty, ir.FloatAbi.empty)) return error.UnsupportedFloatAbi;
        try f.validate();
        const targets = try arena.alloc(Binding, unit.relocations.len);
        for (unit.relocations, targets) |r, *target| {
            if (r.weak_addend) |addend| if (!symbols.contains(r.target) and !data.contains(r.target)) {
                if (r.kind != .data and r.kind != .code_address) return error.UnsupportedRelocation;
                target.* = .{ .weak = addend };
                continue;
            };
            switch (r.kind) {
                .call, .code_address => {
                    if (r.target_offset != 0) return error.UnsupportedRelocation;
                    if (symbols.get(r.target)) |id| {
                        target.* = if (r.kind == .call) .{ .call = id } else .{ .code = id };
                    } else if (r.kind == .call and std.mem.eql(u8, r.target, "__udivmodti4")) {
                        target.* = .divmod;
                    } else if (r.kind == .call and floats.isLibcall(r.target)) {
                        target.* = .{ .math = r.target };
                    } else if (r.kind == .call and std.mem.startsWith(u8, r.target, "__bs2_")) {
                        const arity = floats.extendedArity(r.target) orelse return error.UnresolvedCall;
                        try extended.put(arena, r.target, arity);
                        target.* = .{ .math = r.target };
                    } else {
                        if (!builtin.is_test) std.debug.print("unresolved {s}: ", .{r.target});
                        return error.UnresolvedCall;
                    }
                },
                .data, .tpoff32 => {
                    const id = data.getIndex(r.target) orelse return error.UnresolvedData;
                    const cell = data.values()[id];
                    if ((r.kind == .tpoff32) != cell.is_tls or r.target_offset > cell.size()) return error.UnsupportedRelocation;
                    target.* = .{ .data = .{ .index = id, .offset = r.target_offset, .tls = cell.is_tls } };
                },
                else => return error.UnsupportedRelocation,
            }
        }
        if (std.mem.startsWith(u8, name, "llvm.") or std.mem.findAny(u8, name, "\"\\\x00\n\r") != null) return error.UnsupportedSymbolName;
        functions[index] = .{ .body = f, .name = name, .bindings = targets };
        count += 1;
    }
    if (count != functions.len) return error.MissingBody;
    if (mode == .proved) {
        // An indirect call knows only integer widths.
        const direct = try arena.alloc(bool, functions.len);
        for (functions, direct) |func, *d| d.* = func.body.floats == null;
        for (functions) |func| for (func.bindings) |binding| if (binding == .code) {
            direct[binding.code] = false;
        };
        for (data.values()) |cell| for (cell.pointers) |ptr| if (symbols.get(ptr.target)) |id| {
            direct[id] = false;
        };
        if (s.state.building.entry) |name| direct[symbols.get(name) orelse return error.MissingEntry] = false;
        try floatParameters(arena, functions, direct);
    }
    try w.writeAll("target triple = \"x86_64-pc-linux-gnu\"\ndeclare void @llvm.trap()\n");
    try w.writeAll("declare void @llvm.debugtrap()\n");
    try w.writeAll("declare void @llvm.memcpy.inline.p0.p0.i64(ptr, ptr, i64 immarg, i1 immarg)\n");
    try trace.declarations(w, s.state.building.entry != null);
    try vectors.declarations(w);
    try floats.declarations(w);
    try integers.declarations(w);
    var calls = extended.iterator();
    while (calls.next()) |call| {
        try w.print("declare i128 @{s}({s})\n", .{ call.key_ptr.*, if (call.value_ptr.* == 1) "i128" else "i128, i128" });
    }
    if (mode == .proved) {
        try w.writeAll("declare void @llvm.assume(i1)\n");
        try w.writeAll("declare i64 @llvm.umax.i64(i64, i64)\n");
        try w.writeAll("declare i64 @llvm.umin.i64(i64, i64)\ndeclare i64 @llvm.uadd.sat.i64(i64, i64)\n");
        try w.writeAll("declare void @llvm.memset.inline.p0.i64(ptr, i8, i64 immarg, i1 immarg)\n");
    }
    // Preserve Session's literal identity and suffix sharing. Numbered
    // globals cannot collide with the quoted function symbols.
    for (data.values(), 0..) |cell, id| {
        try cell.validate();
        if (cell.public != null or cell.aliases.len != 0 or cell.alignment > 1 << 32) return error.UnsupportedGlobalData;
        if (cell.is_tls and s.state.building.entry == null) return error.UnsupportedGlobalData;
        try w.print("@{d} = private ", .{id});
        if (cell.is_tls) try w.writeAll("thread_local(localexec) ");
        if (cell.kind == .bss) {
            try w.print("global [{d} x i8] zeroinitializer, align {d}\n", .{ cell.size(), cell.alignment });
            continue;
        }
        const storage: []const u8 = if (cell.kind == .rodata) "constant" else "global";
        if (cell.pointers.len != 0) {
            // Packed fields leave every relocation at its exact byte offset,
            // including adjacent and unaligned pointers. Data.validate checks order.
            try w.print("{s} ", .{storage});
            for ([_]bool{ false, true }) |initializer| {
                try w.writeAll("<{");
                var pos: usize = 0;
                for (cell.pointers) |ptr| {
                    if (ptr.encoding == .pc32 or ptr.weak_addend != null) return error.UnsupportedRelocation;
                    try byteField(w, cell.bytes[pos..ptr.offset], initializer);
                    try w.writeAll(", ptr");
                    if (initializer) {
                        if (data.getIndex(ptr.target)) |target| {
                            if (ptr.encoding == .callback64 or data.values()[target].is_tls or ptr.target_offset > data.values()[target].size()) return error.UnsupportedRelocation;
                            try w.print(" getelementptr (i8, ptr @{d}, i64 {d})", .{ target, ptr.target_offset });
                        } else if (symbols.get(ptr.target)) |target| {
                            if (ptr.target_offset != 0) return error.UnsupportedRelocation;
                            try w.print(" @\"{s}\"", .{functions[target].name});
                        } else return error.UnresolvedData;
                    }
                    try w.writeAll(", ");
                    pos = ptr.offset + 8;
                }
                try byteField(w, cell.bytes[pos..], initializer);
                try w.writeAll("}>");
                if (!initializer) try w.writeByte(' ');
            }
            try w.print(", align {d}\n", .{cell.alignment});
            continue;
        }
        try w.print("{s} ", .{storage});
        try byteField(w, cell.bytes, true);
        try w.print(", align {d}\n", .{cell.alignment});
    }
    for ([_]u8{ 8, 16, 32, 64 }) |bits| {
        for ([_][]const u8{ "usub", "ssub", "sadd" }) |op| {
            try w.print("declare i{0d} @llvm.{1s}.sat.i{0d}(i{0d}, i{0d})\n", .{ bits, op });
        }
        for ([_][]const u8{ "uadd", "usub", "umul", "sadd", "ssub", "smul" }) |op| {
            try w.print("declare {{i{0d}, i1}} @llvm.{1s}.with.overflow.i{0d}(i{0d}, i{0d})\n", .{ bits, op });
        }
    }
    if (s.state.building.entry) |name| {
        const entry = functions[units.getIndex(name) orelse return error.MissingEntry];
        const startup = s.state.building.startup;
        if (symbols.contains("_start") or entry.parameters().len != @as(usize, if (startup.args) 4 else 0)) return error.UnsupportedEntry;
        for (entry.parameters()) |v| if (v.width != .qword) return error.UnsupportedEntry;
        try w.writeAll("@__bs_tls_desc = constant ptr ");
        // As in bs2's static ELF linker, std.Thread needs prepareArea's
        // descriptor for the very same PT_TLS image used by the first thread.
        if (data.getIndex("std:os/linux/tls.zig:area_desc")) |id| {
            const cell = data.values()[id];
            if (cell.kind != .data or cell.is_tls or cell.size() != 72 or cell.pointers.len != 0) return error.UnsupportedTlsDescriptor;
            try w.print("@{d}\n", .{id});
        } else try w.writeAll("null\n");
        try w.writeAll("define i8 @__bs_main(i64 %argv, i64 %argc, i64 %envp, i64 %envc, ptr %auxv) {\n");
        var owner = entry.body;
        owner.trace = .owner;
        try trace.enter(owner, w);
        if (startup.auxv) |symbol| {
            const id = data.getIndex(symbol) orelse return error.UnresolvedData;
            const cell = data.values()[id];
            if (cell.kind == .rodata or cell.is_tls or cell.size() != 8) return error.UnsupportedAuxv;
            try w.print("  store ptr %auxv, ptr @{d}, align 1\n", .{id});
        }
        try w.writeAll("  %result = call ");
        try entry.signature(w);
        if (startup.args) try w.writeAll("i64 %argv, i64 %argc, i64 %envp, i64 %envc");
        try w.writeAll(")\n");
        try trace.leave(owner, w);
        const width = @backingInt(entry.body.result);
        if (width == 8) try w.writeAll("  %lo = add i8 %result, 0\n") else try w.print("  %lo = trunc i{d} %result to i8\n", .{width});
        switch (startup.result) {
            .status => try w.writeAll("  ret i8 %lo\n"),
            .error_void => try w.writeAll("  %failed = icmp ne i8 %lo, 0\n  %status = zext i1 %failed to i8\n  ret i8 %status\n"),
            .error_status => {
                if (width < 16) return error.UnsupportedEntry;
                try w.print("  %hi = lshr i{0d} %result, 8\n  %payload = trunc i{0d} %hi to i8\n", .{width});
                try w.writeAll("  %ok = icmp eq i8 %lo, 0\n  %status = select i1 %ok, i8 %payload, i8 1\n  ret i8 %status\n");
            },
        }
        try w.writeAll("}\n");
    }
    var helpers: Helpers = .{};
    for (functions) |func| {
        errdefer if (!builtin.is_test) std.debug.print("function {s}: ", .{func.name});
        try emitFunction(arena, func, functions, mode, &helpers, w);
    }
    const prefixes = helpers.prefixes;
    if ((prefixes.scan and symbols.contains("bs2:prefix")) or (prefixes.order and symbols.contains("bs2:order"))) return error.UnsupportedSymbolName;
    try prefixes.emit(w);
    if (helpers.copy) {
        if (symbols.contains("bs2:copy")) return error.UnsupportedSymbolName;
        try w.writeAll(forward_copy);
    }
}

const Helpers = struct { prefixes: Prefix = .{}, copy: bool = false };

// Each transfer has one target, so its source block can hold the link
// to the next predecessor. Prepend in reverse to keep block order.
const PhiEdges = struct {
    first: usize,
    next: usize,

    fn build(arena: std.mem.Allocator, f: ir.Function) ![]const PhiEdges {
        const edges = try arena.alloc(PhiEdges, f.blocks.len);
        @memset(edges, .{ .first = edges.len, .next = edges.len });
        var i = edges.len;
        while (i != 0) {
            i -= 1;
            const target = switch (f.blocks[i].exit) {
                .enter, .repeat => |edge| edge.target,
                .jump => |edge| edge.target,
                else => continue,
            };
            edges[i].next = edges[target].first;
            edges[target].first = i;
        }
        return edges;
    }
};

// Edges carrying values have a stable exit label, even when a checked
// operation splits the block. Phi operands name that exit as predecessor.
fn phi(f: ir.Function, w: *Writer, edges: []const PhiEdges, block: usize, slot: usize, loop: bool) !void {
    const first = edges[block].first;
    if (first == edges.len) return error.UnsupportedPhi;
    var index = first;
    while (index != edges.len) : (index = edges[index].next) {
        const pred = f.blocks[index];
        const ref = switch (pred.exit) {
            .enter, .repeat => |edge| blk: {
                if (!loop or slot >= edge.len) return error.UnsupportedPhi;
                break :blk f.arguments[edge.start + slot];
            },
            .jump => |edge| blk: {
                if (loop or slot >= edge.len) return error.UnsupportedPhi;
                break :blk if (edge.len == 1) edge.value else f.arguments[edge.value + slot];
            },
            else => unreachable,
        };
        if (index != first) try w.writeAll(", ");
        if (pred.exit == .jump and needsExtension(f, index)) {
            try w.print("[ %extended{0d}, %exit{0d} ]", .{index});
        } else try w.print("[ %v{d}, %exit{d} ]", .{ ref, index });
    }
    try w.writeByte('\n');
}

// Only a single-value jump can change widths. LLVM needs the cast on
// that incoming edge, before the merge, not in the block of the phi.
fn needsExtension(f: ir.Function, index: usize) bool {
    const edge = f.blocks[index].exit.jump;
    return edge.len == 1 and f.values[edge.value].width != f.values[f.blocks[edge.target - 1].end].width;
}

fn byteField(w: *Writer, bytes: []const u8, initializer: bool) !void {
    try w.print("[{d} x i8]", .{bytes.len});
    if (!initializer) return;
    try w.writeAll(" c\"");
    for (bytes) |byte| try w.print("\\{X:0>2}", .{byte});
    try w.writeByte('"');
}

fn trapIf(w: *Writer, i: usize) !void {
    try w.print("  br i1 %bad{0d}, label %trap, label %ok{0d}\nok{0d}:\n", .{i});
}

fn binary(w: *Writer, i: usize, bits: u8, op: anytype, f: ir.Function, mode: reduction.Mode, fits: bool) !void {
    if (op.pointer_check == .distance) return integers.emit(f, i, w);
    if (op.pointer_check == .offset and (bits != 64 or op.bits != 0 or (op.op != .add and op.op != .sub))) return error.UnsupportedPointerArithmetic;
    if (mode == .proved and op.op == .mul and op.bits == 0) {
        const stride = f.values[op.rhs].kind;
        if (stride == .constant and stride.constant == 1)
            return w.print("  %v{d} = add i{d} %v{d}, 0\n", .{ i, bits, op.lhs });
    }
    if (mode == .proved and op.op == .add and bits == 64 and op.bits == 0) {
        const base = f.values[op.lhs].kind;
        const offset = f.values[op.rhs].kind;
        // A byte strictly inside a live stack slot cannot wrap its address.
        // Keep the allocation visible to LLVM's scalar replacement pass.
        if (base == .alloc and offset == .constant and offset.constant < base.alloc.size) {
            try w.print("  %field{0d} = getelementptr inbounds i8, ptr %p{1d}, i64 %v{2d}\n  %v{0d} = ptrtoint ptr %field{0d} to i64\n", .{ i, op.lhs, op.rhs });
            return;
        }
    }
    if (fits) {
        const instruction: []const u8 = switch (op.op) {
            .add => "add nuw",
            .sub => "sub nuw",
            .mul => "mul nuw",
            .add_signed => "add nsw",
            .sub_signed => "sub nsw",
            .mul_signed => "mul nsw",
            else => unreachable,
        };
        return w.print("  %v{d} = {s} i{d} %v{d}, %v{d}\n", .{ i, instruction, bits, op.lhs, op.rhs });
    }
    if (op.bits != 0) return integers.emit(f, i, w);
    // Expose the comparison and the non-wrapping induction step separately.
    if (mode == .proved and op.op == .sub and bits == 64) {
        try w.print("  %bad{d} = icmp ult i64 %v{d}, %v{d}\n", .{ i, op.lhs, op.rhs });
        try trapIf(w, i);
        return w.print("  %v{d} = sub nuw i64 %v{d}, %v{d}\n", .{ i, op.lhs, op.rhs });
    }
    const instruction: []const u8 = switch (op.op) {
        .add_wrap => "add",
        .sub_wrap => "sub",
        .sub_sat, .sub_sat_signed, .add_sat_signed => {
            const name: []const u8 = switch (op.op) {
                .sub_sat => "usub",
                .sub_sat_signed => "ssub",
                .add_sat_signed => "sadd",
                else => unreachable,
            };
            return w.print("  %v{0d} = call i{1d} @llvm.{4s}.sat.i{1d}(i{1d} %v{2d}, i{1d} %v{3d})\n", .{ i, bits, op.lhs, op.rhs, name });
        },
        .mul_wrap => "mul",
        .bit_and => "and",
        .bit_or => "or",
        .xor => "xor",
        .div_trunc_signed => blk: {
            try w.print(
                \\  %zero{0d} = icmp eq i{1d} %v{3d}, 0
                \\  %min{0d} = icmp eq i{1d} %v{2d}, {4d}
                \\  %negone{0d} = icmp eq i{1d} %v{3d}, -1
                \\  %ov{0d} = and i1 %min{0d}, %negone{0d}
                \\  %bad{0d} = or i1 %zero{0d}, %ov{0d}
                \\
            , .{ i, bits, op.lhs, op.rhs, @as(u64, 1) << @intCast(bits - 1) });
            try trapIf(w, i);
            break :blk "sdiv";
        },
        .div, .mod => blk: {
            try w.print("  %bad{d} = icmp eq i{d} %v{d}, 0\n", .{ i, bits, op.rhs });
            try trapIf(w, i);
            break :blk if (op.op == .div) "udiv" else "urem";
        },
        .add, .sub, .mul, .add_signed, .sub_signed, .mul_signed => {
            const checked: []const u8 = switch (op.op) {
                .add => "uadd",
                .sub => "usub",
                .mul => "umul",
                .add_signed => "sadd",
                .sub_signed => "ssub",
                .mul_signed => "smul",
                else => unreachable,
            };
            try w.print(
                \\  %pair{0d} = call {{i{4d}, i1}} @llvm.{1s}.with.overflow.i{4d}(i{4d} %v{2d}, i{4d} %v{3d})
                \\  %v{0d} = extractvalue {{i{4d}, i1}} %pair{0d}, 0
                \\  %bad{0d} = extractvalue {{i{4d}, i1}} %pair{0d}, 1
                \\
            , .{ i, checked, op.lhs, op.rhs, bits });
            return trapIf(w, i);
        },
        else => return integers.emit(f, i, w),
    };
    try w.print("  %v{d} = {s} i{d} %v{d}, %v{d}\n", .{ i, instruction, bits, op.lhs, op.rhs });
}

// Check the furthest byte actually addressed, not the whole slice.
// Only cross pure operations and ordinary reads: every intervening
// trap has the same destination, and no effect may move past it.
fn checkAddresses(win: cursor_window.Window, f: ir.Function, first: usize, end: usize, w: *Writer) !usize {
    const base = f.values[first].kind.binary.lhs;
    var last = first;
    var max: u64 = 0;
    for (f.values[first..end], first..) |v, i| switch (v.kind) {
        .constant, .widen, .bounds, .copy => {},
        .load => |load| if (load.is_volatile) break,
        .binary => |op| {
            if (op.pointer_check == .none) continue;
            if (op.pointer_check != .offset or op.op != .add or op.bits != 0 or v.width != .qword or op.lhs != base) break;
            const scale = f.values[op.rhs].kind;
            if (scale != .binary or scale.binary.op != .mul or scale.binary.bits != 0) break;
            const size = f.values[scale.binary.rhs].kind;
            if (size != .constant or size.constant != 1) break;
            const index = scale.binary.lhs;
            const delta = if (index == win.cursor) 0 else cursor_window.offset(f.values, index, win.cursor) orelse break;
            if (delta >= win.span) break;
            max = @max(max, delta);
            last = i;
        },
        else => break,
    };
    if (last == first) return first;
    try w.print(
        \\  %last{0d} = add nuw i64 %v{1d}, {2d}
        \\  %room{0d} = xor i64 %v{3d}, -1
        \\  %bad{0d} = icmp ugt i64 %last{0d}, %room{0d}
        \\
    , .{ first, win.cursor, max, base });
    try trapIf(w, first);
    return last + 1;
}

// Expose the stride only on the success path of the checked address calculation.
fn address(w: *Writer, f: ir.Function, mode: reduction.Mode, i: usize, name: []const u8, ref: ir.Ref) !void {
    const addr = f.values[ref].kind;
    if (mode == .proved and addr == .binary and addr.binary.pointer_check == .offset and addr.binary.op == .add) {
        try w.print(
            \\  %base{0s}{1d} = inttoptr i64 %v{2d} to ptr
            \\  %{0s}{1d} = getelementptr i8, ptr %base{0s}{1d}, i64 %v{3d}
            \\
        , .{ name, i, addr.binary.lhs, addr.binary.rhs });
    } else try w.print("  %{s}{d} = inttoptr i64 %v{d} to ptr\n", .{ name, i, ref });
}

// The proof bounds every offset, so only the bases remain to be compared.
// Compare pointers: LLVM folds this for a stack slot, even one it finds only
// after inlining. An integer comparison would keep that slot in memory.
fn addressGuard(w: *Writer, guard: bounded_sums.Guard, entry: usize) !void {
    try w.print("  %any{d}_0 = add i1 0, 0\n", .{entry});
    var count: usize = 0;
    for (guard.bases) |slot| {
        const base = slot orelse break;
        try w.print(
            \\  %low{0d}_{1d} = inttoptr i64 %v{3d} to ptr
            \\  %high{0d}_{1d} = getelementptr i8, ptr %low{0d}_{1d}, i64 {4d}
            \\  %above{0d}_{1d} = icmp ult ptr %high{0d}_{1d}, %low{0d}_{1d}
            \\  %any{0d}_{2d} = or i1 %any{0d}_{1d}, %above{0d}_{1d}
            \\
        , .{ entry, count, count + 1, base.ref, base.last });
        count += 1;
    }
    try w.print("  %far{0d} = or i1 %any{0d}_{1d}, 0\n", .{ entry, count });
}

// Any base below 2^63 and any length below 2^32 pass, so this rejects no
// pointer a Linux process can own.
fn loopGuard(w: *Writer, guard: IntegerFacts.LoopGuard, entry: usize) !void {
    try w.print("  %any{0d}_0 = lshr i64 %v{1d}, 32\n", .{ entry, guard.len });
    var count: usize = 0;
    for (guard.bases) |slot| {
        try w.print(
            \\  %high{0d}_{1d} = lshr i64 %v{3d}, 63
            \\  %any{0d}_{2d} = or i64 %any{0d}_{1d}, %high{0d}_{1d}
            \\
        , .{ entry, count, count + 1, slot orelse break });
        count += 1;
    }
    try w.print("  %far{0d} = icmp ne i64 %any{0d}_{1d}, 0\n", .{ entry, count });
}

const ByteGuard = struct { base: ir.Ref, second: ?ir.Ref = null };

// For stride > 1 the exclusive address limit fits even at base zero.
// Fuse only adjacent checks, so no intervening effect can move past a trap.
fn scaledIndex(f: ir.Function, i: usize, end: usize, w: *Writer) !bool {
    const check = f.values[i].kind.bounds;
    if (end - i < 4) return false;
    const scale = f.values[i + 1].kind;
    if (scale != .constant or scale.constant < 2) return false;
    const base = indexBase(f, i, end, check.index, check.len, scale.constant) orelse return false;
    try w.print(
        \\  %room{0d} = xor i64 %v{1d}, -1
        \\  %last{0d} = udiv i64 %room{0d}, {2d}
        \\  %capidx{0d} = add nuw i64 %last{0d}, 1
        \\  %bound{0d} = call i64 @llvm.umin.i64(i64 %v{3d}, i64 %capidx{0d})
        \\  %bad{0d} = icmp uge i64 %v{4d}, %bound{0d}
        \\
    , .{ i, base, scale.constant, check.len, check.index });
    try trapIf(w, i);
    return true;
}

fn guardedByte(f: ir.Function, b: usize) ?ByteGuard {
    const br = f.blocks[b].exit.branch;
    if (br.signed or br.op != .lt or br.yes != b + 1 or f.values[br.lhs].width != .qword) return null;
    const start = f.blocks[b].end;
    const body = f.blocks[br.yes];
    if (start == body.end) return null;
    // Leave fixed trips to byteLoop: LLVM otherwise expands the scalar
    // fallback too. Both adds must precede any effects and use bases
    // available in the header, where we compute their common limit.
    if (body.end - start >= 6 and body.exit == .repeat and f.values[br.rhs].kind != .constant) pair: {
        const first = byte_loop.byteBase(f.values, start, br.lhs) orelse break :pair;
        const second = byte_loop.byteBase(f.values, start + 3, br.lhs) orelse break :pair;
        if (first < start and second < start) return .{ .base = first, .second = second };
    }
    if (f.values[start].kind != .bounds and body.exit != .branch) return null;
    return .{ .base = indexBase(f, start, body.end, br.lhs, br.rhs, 1) orelse return null };
}

fn indexBase(f: ir.Function, start: usize, end: usize, index: ir.Ref, len: ir.Ref, scale: u64) ?ir.Ref {
    var stride = start;
    if (f.values[start].kind == .bounds) {
        const check = f.values[start].kind.bounds;
        if (check.index != index or check.len != len or check.inclusive) return null;
        stride += 1;
    }
    if (end - stride < 3) return null;
    const base = byte_loop.elementBase(f.values, @intCast(stride), index, scale) orelse return null;
    return if (base < start) base else null;
}

// Transfer whole vectors if the shared guard holds. Otherwise retain the
// original loop, including any stores before an address overflow.
fn byteLoop(w: *Writer, loop: byte_loop.Loop, entry: usize, header: usize) !void {
    const n = loop.bytes;
    const guard = loop.guard();
    try w.print(
        \\  %fits_a{0d} = icmp ule i64 %v{1d}, {5d}
        \\  %fits_b{0d} = icmp ule i64 %v{2d}, {5d}
        \\  %fits{0d} = and i1 %fits_a{0d}, %fits_b{0d}
        \\  %delta{0d} = sub i64 %v{1d}, %v{2d}
        \\  %shifted{0d} = add i64 %delta{0d}, {3d}
        \\  %apart{0d} = icmp uge i64 %shifted{0d}, {4d}
        \\  %wide{0d} = and i1 %fits{0d}, %apart{0d}
        \\
    , .{ header, loop.src, loop.dst, guard.bias, guard.apart, @as(i64, @bitCast(guard.last_base)) });
    // Test equality only once the ranges are close. Without the weights LLVM
    // folds both tests into every transfer.
    if (guard.same) try w.print(
        \\  br i1 %wide{0d}, label %fast{0d}, label %close{0d}, !prof !{{!"branch_weights", i32 2000, i32 1}}
        \\close{0d}:
        \\  %same{0d} = icmp eq i64 %v{1d}, %v{2d}
        \\  %whole{0d} = and i1 %fits{0d}, %same{0d}
        \\  br i1 %whole{0d}, label %fast{0d}, label %exit{3d}
        \\
    , .{ header, loop.src, loop.dst, entry }) else try w.print("  br i1 %wide{0d}, label %fast{0d}, label %exit{1d}\n", .{ header, entry });
    try w.print(
        \\fast{0d}:
        \\  %swap_a{0d} = inttoptr i64 %v{1d} to ptr
        \\  %swap_b{0d} = inttoptr i64 %v{2d} to ptr
        \\  %left{0d} = load <{3d} x i8>, ptr %swap_a{0d}, align 1
        \\
    , .{ header, loop.src, loop.dst, n });
    if (loop.swap) try w.print(
        \\  %right{0d} = load <{1d} x i8>, ptr %swap_b{0d}, align 1
        \\  store <{1d} x i8> %right{0d}, ptr %swap_a{0d}, align 1
        \\
    , .{ header, n });
    try w.print("  store <{1d} x i8> %left{0d}, ptr %swap_b{0d}, align 1\n  %skip{0d} = add i64 0, {1d}\n  br label %b{0d}\n", .{ header, n });
}

// Inline a tiny guard before LLVM grows it by inlining the slow path.
// The caller can then take the constant return without spilling across a call.
fn guardedCall(f: ir.Function) bool {
    if (f.floats != null or f.blocks.len != 3 or f.values.len > 8) return false;
    const entry, const fast, const slow = f.blocks[0..3].*;
    if (entry.exit != .branch or fast.exit != .ret or slow.exit != .ret) return false;
    if (f.values[fast.exit.ret].kind != .constant or f.values[slow.exit.ret].kind != .call) return false;
    for (f.values[0..fast.end]) |v| if (v.kind == .call) return false;
    return true;
}

// Let LLVM version and vectorize one loop per module. No noalias: for
// overlapping views a store can change the next byte read. Copy exactly
// the prefix that fits both addresses before trapping on the next byte.
const forward_copy =
    \\define private i64 @"bs2:copy"(i64 %a, i64 %b, i64 %n) noinline {
    \\entry:
    \\  %higher = call i64 @llvm.umax.i64(i64 %a, i64 %b)
    \\  %inv = xor i64 %higher, -1
    \\  %cap = call i64 @llvm.uadd.sat.i64(i64 %inv, i64 1)
    \\  %limit = call i64 @llvm.umin.i64(i64 %n, i64 %cap)
    \\  %src = inttoptr i64 %a to ptr
    \\  %dst = inttoptr i64 %b to ptr
    \\  br label %loop
    \\loop:
    \\  %i = phi i64 [ 0, %entry ], [ %next, %body ]
    \\  %more = icmp ult i64 %i, %limit
    \\  br i1 %more, label %body, label %exit
    \\body:
    \\  %x = getelementptr i8, ptr %src, i64 %i
    \\  %y = getelementptr i8, ptr %dst, i64 %i
    \\  %byte = load i8, ptr %x, align 1
    \\  store i8 %byte, ptr %y, align 1
    \\  %next = add nuw i64 %i, 1
    \\  br label %loop
    \\exit:
    \\  %bad = icmp ult i64 %i, %n
    \\  br i1 %bad, label %trap, label %done
    \\trap:
    \\  call void @llvm.trap()
    \\  unreachable
    \\done:
    \\  ret i64 %i
    \\}
    \\
;

fn emitFunction(arena: std.mem.Allocator, func: Function, functions: []const Function, mode: reduction.Mode, helpers: *Helpers, w: *Writer) !void {
    const f = func.body;
    if (f.naked) |ops| {
        if (func.bindings.len != 0) return error.UnusedBinding;
        return naked.emit(func.name, ops, w);
    }
    try w.writeAll(if (f.floats == null) "define internal " else "define ");
    try func.signature(w);
    for (func.parameters(), 0..) |v, i| {
        if (i != 0) try w.writeAll(", ");
        if (func.floats.isSet(i)) try w.print("{s} %float{d}", .{ try floats.scalar(v.width), i }) else try w.print("i{d} %v{d}", .{ @backingInt(v.width), i });
    }
    try w.writeByte(')');
    for (f.values) |v| {
        if (v.kind == .return_address) {
            try w.writeAll(" noinline");
            break;
        }
    } else if (guardedCall(f)) {
        // Don't force expansion through chains of guards or recursion.
        for (func.bindings) |binding| {
            if (binding == .call and guardedCall(functions[binding.call].body)) break;
        } else try w.writeAll(" alwaysinline");
    }
    try w.writeAll(" {\n");
    var carried = func.floats.iterator(.{});
    while (carried.next()) |i| {
        const width = f.values[i].width;
        try w.print("  %v{0d} = bitcast {1s} %float{0d} to i{2d}\n", .{ i, try floats.scalar(width), @backingInt(width) });
    }
    if (mode != .checked and func.bindings.len == 0) {
        const loop = reduction.recognize(f) catch |err| switch (err) {
            error.UnsupportedReduction => null,
            else => return err,
        };
        if (loop) |l| if (try l.emitBounded(w, mode)) return;
    }
    try trace.enter(f, w);
    // Materializing a ptrtoint for an assumption can block scalar replacement.
    // Restrict it to bases already needed by dynamic address checks.
    var indexed = try std.bit_set.Dynamic.initEmpty(arena, if (mode == .proved) f.values.len else 0);
    if (mode == .proved) for (f.values) |v| {
        if (v.kind != .binary) continue;
        const op = v.kind.binary;
        if (op.pointer_check == .offset and f.values[op.rhs].kind != .constant) indexed.set(op.lhs);
    };
    // Each IR allocation has a frame slot, even in a loop.
    for (f.values, 0..) |v, i| if (v.kind == .alloc) {
        const a = v.kind.alloc;
        if (a.size > 65536 or a.alignment > 4096 or v.width != .qword) return error.UnsupportedStackSlot;
        try w.print("  %p{d} = alloca i8, i64 {d}, align {d}\n", .{ i, a.size, a.alignment });
    };
    const incoming = try arena.alloc(u8, if (mode == .proved) f.blocks.len else 0);
    @memset(incoming, 0);
    if (mode == .proved) for (f.blocks) |pred| switch (pred.exit) {
        .branch => |br| {
            incoming[br.yes] +|= 1;
            incoming[br.no] +|= 1;
        },
        .enter, .repeat => |edge| incoming[edge.target] +|= 1,
        .jump => |edge| incoming[edge.target] +|= 1,
        else => {},
    };
    const edges = try PhiEdges.build(arena, f);
    defer arena.free(edges);
    var start: usize = 0;
    var site: usize = 0;
    var guarded_address: ?usize = null;
    var paired_address: ?usize = null;
    var scan: ?struct { header: usize, base: ir.Ref } = null;
    var fast_edge = false;
    var copied_body: ?usize = null;
    var sums: ?bounded_sums.Loop = null;
    var indexed_loop: ?IntegerFacts.LoopGuard = null;
    var guarded_entry: usize = 0;
    for (f.blocks, 0..) |block, b| {
        if (copied_body == b) continue;
        // Leave swaps and constant lengths to the guarded loop below.
        if (mode == .proved and !fast_edge and b != 0) if (byte_loop.Transfer.match(f, f.blocks[b - 1])) |copy| if (!copy.swap and f.values[copy.len].kind != .constant) {
            const br = block.exit.branch;
            try w.print(
                \\b{0d}:
                \\  %v{1d} = call i64 @"bs2:copy"(i64 %v{2d}, i64 %v{3d}, i64 %v{4d})
                \\  br label %b{5d}
                \\
            , .{ b, br.lhs, copy.src, copy.dst, copy.len, br.no });
            helpers.copy = true;
            copied_body = br.yes;
            start = f.blocks[br.yes].end;
            continue;
        };
        const facts = if (mode == .proved) IntegerFacts.forBlock(&f, b) else null;
        const window = if (facts) |proof| proof.window else null;
        var checked_until: usize = 0;
        var scaled_product: ?usize = null;
        // Block zero has no predecessors. Keep it with the prologue so
        // llc -O0 need not spill parameters across an artificial edge.
        if (b != 0) try w.print("b{d}:\n", .{b});
        for (f.values[start..block.end], start..) |v, i| {
            const bits = @backingInt(v.width);
            errdefer if (!builtin.is_test) std.debug.print("value {d} ({s}): ", .{ i, @tagName(v.kind) });
            switch (v.kind) {
                .constant => |n| try w.print("  %v{d} = add i{d} 0, {d}\n", .{ i, bits, n }),
                .merge, .loop_param => {
                    try w.print("  %v{d} = phi i{d} ", .{ i, bits });
                    if (fast_edge) {
                        try w.print("[ %skip{0d}, %fast{0d} ], ", .{b});
                        fast_edge = false;
                    }
                    try phi(f, w, edges, b, i - start, v.kind == .loop_param);
                },
                .alloc => {
                    try w.print("  %v{0d} = ptrtoint ptr %p{0d} to i64\n", .{i});
                    // Linux x86-64 user stacks lie in the lower canonical half.
                    // This says nothing about incoming pointers or index bounds.
                    if (mode == .proved and indexed.isSet(i)) try w.print(
                        \\  %lowptr{0d} = icmp sge i64 %v{0d}, 0
                        \\  call void @llvm.assume(i1 %lowptr{0d})
                        \\
                    , .{i});
                },
                .thread_pointer => try w.print("  %v{d} = load i64, ptr addrspace(257) null, align 8\n", .{i}),
                .data, .tls_address => |slot| {
                    if (site != slot or site >= func.bindings.len) return error.MissingBinding;
                    const binding = func.bindings[site];
                    if ((v.kind == .tls_address) != (binding == .data and binding.data.tls)) return error.MissingBinding;
                    switch (binding) {
                        .data => |d| try w.print("  %v{d} = ptrtoint ptr getelementptr (i8, ptr @{d}, i64 {d}) to i64\n", .{ i, d.index, d.offset }),
                        .code => |id| try w.print("  %v{d} = ptrtoint ptr @\"{s}\" to i64\n", .{ i, functions[id].name }),
                        .weak => |n| try w.print("  %v{d} = add i64 0, {d}\n", .{ i, n }),
                        else => return error.MissingBinding,
                    }
                    site += 1;
                },
                .snapshot_bytes => |c| {
                    try w.print(
                        \\  %src{0d} = inttoptr i64 %v{1d} to ptr
                        \\  %chunk{0d} = load <{3d} x i8>, ptr %src{0d}, align 1
                        \\  %dst{0d} = inttoptr i64 %v{2d} to ptr
                        \\  store <{3d} x i8> %chunk{0d}, ptr %dst{0d}, align 1
                        \\  %v{0d} = add i64 0, %v{2d}
                        \\
                    , .{ i, c.src, c.dst, @backingInt(c.mask_width) });
                },
                .binary_dwords, .register_stores, .eq_bytes, .and_bytes, .reduce_mask, .scan_mask => try vectors.emit(f, i, w),
                .float_unary => |u| {
                    if (u.op.libcall(v.width)) |name| {
                        if (site >= func.bindings.len or func.bindings[site] != .math or !std.mem.eql(u8, func.bindings[site].math, name)) return error.MissingBinding;
                        site += 1;
                    }
                    try floats.emit(f, i, w);
                },
                .float_cast, .float_binary, .float_compare, .float_from_int, .int_from_float => try floats.emit(f, i, w),
                .atomic_load, .atomic_store, .atomic_rmw, .cmpxchg => try atomics.emit(f, i, w),
                .copy_bytes => |c| {
                    if (c.bytes > 65536) return error.CopyTooLarge;
                    try address(w, f, mode, i, "src", c.src);
                    try address(w, f, mode, i, "dst", c.dst);
                    try w.print(
                        \\  call void @llvm.memcpy.inline.p0.p0.i64(ptr %dst{0d}, ptr %src{0d}, i64 {2d}, i1 false)
                        \\  %v{0d} = add i64 0, %v{1d}
                        \\
                    , .{ i, c.dst, c.bytes });
                },
                .poison => |p| {
                    // Expose the exact write, including partial initializers. Bound
                    // inline expansion to 32 vector widths and never require libc.
                    const dst = f.values[p.dst].kind;
                    const len = f.values[p.bytes].kind;
                    if (mode == .proved and dst == .alloc and len == .constant and len.constant <= @min(512, dst.alloc.size)) {
                        try w.print(
                            \\  call void @llvm.memset.inline.p0.i64(ptr %p{0d}, i8 170, i64 {1d}, i1 false)
                            \\  %v{2d} = add i64 0, %v{0d}
                            \\
                        , .{ p.dst, len.constant, i });
                        continue;
                    }
                    try w.print(
                        \\  call {{i64, i64}} asm sideeffect "rep stosb", "={{rdi}},={{rcx}},0,1,{{al}},~{{memory}}"(i64 %v{0d}, i64 %v{1d}, i8 170)
                        \\  %v{2d} = add i64 0, %v{0d}
                        \\
                    , .{ p.dst, p.bytes, i });
                },
                .parameter => {},
                .unary, .bit_count, .narrow_signed, .check_overflow, .check_exact, .pair_high => try integers.emit(f, i, w),
                inline .extended_unary, .extended_binary => |op| {
                    if (site >= func.bindings.len or func.bindings[site] != .math or !std.mem.eql(u8, func.bindings[site].math, op.libcall())) return error.MissingBinding;
                    site += 1;
                    try integers.emit(f, i, w);
                },
                .divmod => {
                    if (site >= func.bindings.len or func.bindings[site] != .divmod) return error.MissingBinding;
                    site += 1;
                    try integers.emit(f, i, w);
                },
                .shift => |shift| {
                    const op: []const u8 = switch (shift.op) {
                        .left => "shl",
                        .right => "lshr",
                        .right_signed => "ashr",
                        else => {
                            try integers.emit(f, i, w);
                            continue;
                        },
                    };
                    // IR validation guarantees an i8 count. An out-of-range
                    // dynamic count must trap before LLVM can produce poison.
                    try w.print("  %bad{d} = icmp uge i8 %v{d}, {d}\n", .{ i, shift.count, bits });
                    try trapIf(w, i);
                    if (bits == 8) {
                        try w.print("  %v{d} = {s} i8 %v{d}, %v{d}\n", .{ i, op, shift.operand, shift.count });
                    } else {
                        try w.print("  %count{d} = zext i8 %v{d} to i{d}\n", .{ i, shift.count, bits });
                        try w.print("  %v{0d} = {1s} i{2d} %v{3d}, %count{0d}\n", .{ i, op, bits, shift.operand });
                    }
                },
                .overflow => {
                    const width = @backingInt(f.values[i - 1].width);
                    try w.print("  %flag{d} = extractvalue {{i{d}, i1}} %pair{d}, 1\n", .{ i, width, i - 1 });
                    try w.print("  %v{0d} = zext i1 %flag{0d} to i8\n", .{i});
                },
                .binary => |op| {
                    if (scaled_product == i) {
                        try w.print("  %v{d} = mul nuw i64 %v{d}, %v{d}\n", .{ i, op.lhs, op.rhs });
                        continue;
                    }
                    if (window) |win| if (op.pointer_check == .offset) {
                        if (i >= checked_until) checked_until = try checkAddresses(win, f, i, block.end, w);
                        if (i < checked_until) {
                            try w.print("  %v{d} = add nuw i64 %v{d}, %v{d}\n", .{ i, op.lhs, op.rhs });
                            continue;
                        }
                    };
                    if (i + 1 < block.end and f.values[i + 1].kind == .overflow) {
                        const sign: u8 = if (f.values[i + 1].kind.overflow == .signed) 's' else 'u';
                        const operation: []const u8 = switch (op.op) {
                            .add_wrap => "add",
                            .sub_wrap => "sub",
                            .mul_wrap => "mul",
                            else => unreachable,
                        };
                        try w.print("  %pair{0d} = call {{i{1d}, i1}} @llvm.{2c}{3s}.with.overflow.i{1d}(i{1d} %v{4d}, i{1d} %v{5d})\n", .{ i, bits, sign, operation, op.lhs, op.rhs });
                        try w.print("  %v{0d} = extractvalue {{i{1d}, i1}} %pair{0d}, 0\n", .{ i, bits });
                        continue;
                    }
                    const fits = bounded_sums.fits(sums, i) or if (facts) |proof|
                        guarded_address == i or paired_address == i or proof.arithmetic(i)
                    else
                        mode == .flags and IntegerFacts.boundedIncrement(f, i, .zero_only);
                    if (!fits and (bounded_sums.guarded(sums, i) or indexed_loop != null and indexed_loop.?.covers(i))) {
                        // The guard is the same on every trip, so LLVM can split the
                        // loop on it. This check still decides if the guard fails.
                        try w.print(
                            \\  %pair{0d} = call {{i64, i1}} @llvm.u{4s}.with.overflow.i64(i64 %v{1d}, i64 %v{2d})
                            \\  %v{0d} = extractvalue {{i64, i1}} %pair{0d}, 0
                            \\  %wraps{0d} = extractvalue {{i64, i1}} %pair{0d}, 1
                            \\  %bad{0d} = and i1 %far{3d}, %wraps{0d}
                            \\
                        , .{ i, op.lhs, op.rhs, guarded_entry, @tagName(op.op) });
                        try trapIf(w, i);
                        continue;
                    }
                    try binary(w, i, bits, op, f, mode, fits);
                },
                .widen, .widen_signed => |ref| try w.print("  %v{d} = {s} i{d} %v{d} to i{d}\n", .{ i, if (v.kind == .widen) "zext" else "sext", @backingInt(f.values[ref].width), ref, bits }),
                .narrow => |n| {
                    const from = @backingInt(f.values[n.operand].width);
                    const mask = ir.lowMask(n.bits);
                    if (n.checked) {
                        try w.print("  %bad{d} = icmp ugt i{d} %v{d}, {d}\n", .{ i, from, n.operand, mask });
                        try trapIf(w, i);
                    }
                    if (from == bits) {
                        try w.print("  %v{d} = and i{d} %v{d}, {d}\n", .{ i, bits, n.operand, mask });
                    } else if (!n.checked and n.bits < bits) {
                        try w.print("  %low{d} = trunc i{d} %v{d} to i{d}\n", .{ i, from, n.operand, bits });
                        try w.print("  %v{d} = and i{d} %low{d}, {d}\n", .{ i, bits, i, mask });
                    } else try w.print("  %v{d} = trunc i{d} %v{d} to i{d}\n", .{ i, from, n.operand, bits });
                },
                .copy, .nonnegative => |ref| {
                    if (v.kind == .nonnegative and !bounded_sums.fits(sums, i)) {
                        try w.print("  %bad{d} = icmp slt i{d} %v{d}, 0\n", .{ i, bits, ref });
                        try trapIf(w, i);
                    }
                    try w.print("  %v{d} = add i{d} 0, %v{d}\n", .{ i, bits, ref });
                },
                .bounds => |check| {
                    const guarded = indexed_loop != null and indexed_loop.?.covers(i + 2);
                    if (mode == .proved and bits == 64 and !guarded and try scaledIndex(f, i, block.end, w)) {
                        scaled_product = i + 2;
                        guarded_address = i + 3;
                    }
                    // A repeated access can also be reached from the false
                    // edge. Retest the header predicate here, not at a join.
                    if (scan) |s| {
                        const br = f.blocks[s.header].exit.branch;
                        if (indexBase(f, i, block.end, br.lhs, br.rhs, 1) == s.base) {
                            if (guarded_address != i + 3) try w.print("  br i1 %address_fits{0d}, label %ok{1d}, label %trap\nok{1d}:\n", .{ s.header, i });
                            guarded_address = i + 3;
                        }
                    }
                    if (guarded_address != i + 3 and !(facts != null and facts.?.bounds(i))) {
                        try w.print("  %bad{d} = icmp {s} i{d} %v{d}, %v{d}\n", .{ i, if (check.inclusive) "ugt" else "uge", bits, check.index, check.len });
                        try trapIf(w, i);
                    }
                    try w.print("  %v{d} = add i{d} 0, %v{d}\n", .{ i, bits, check.index });
                },
                inline .store, .load => |mem, tag| {
                    try address(w, f, mode, i, "ptr", mem.ptr);
                    try w.print("  %addr{0d} = getelementptr i8, ptr %ptr{0d}, i64 {1d}\n", .{ i, mem.offset });
                    const vol: []const u8 = if (mem.is_volatile) "volatile " else "";
                    if (tag == .store) {
                        try w.print("  store {0s}i{1d} %v{2d}, ptr %addr{3d}, align 1\n  %v{3d} = add i{1d} 0, %v{2d}\n", .{ vol, bits, mem.value, i });
                    } else try w.print("  %v{0d} = load {1s}i{2d}, ptr %addr{0d}, align 1\n", .{ i, vol, bits });
                },
                .error_trace, .trace_save, .trace_restore, .trace_push, .return_address, .client_request => try trace.emit(f, i, w),
                // A debugger can resume after int3, unlike a safety trap.
                .breakpoint => try w.print("  call void @llvm.debugtrap()\n  %v{d} = add i8 0, 0\n", .{i}),
                .syscall => |sc| {
                    const regs = [_][]const u8{ "{rdi}", "{rsi}", "{rdx}", "{r10}", "{r8}", "{r9}" };
                    if (bits != 64 or sc.len == 0 or sc.len > 7) return error.UnsupportedSyscall;
                    if (sc.pair) |numbers| {
                        // The first call may unmap this stack. Never return to LLVM
                        // between the two syscalls, even for a register spill.
                        const refs = f.arguments[sc.start..][0..sc.len];
                        if (refs.len != 2) return error.UnsupportedSyscall;
                        try w.print("  %pair{d} = call {{i64,i64}} asm sideeffect \"movl $${d}, %eax; syscall; movl $${d}, %eax; xorl %edi, %edi; syscall\", \"={{rax}},={{rdi}},1,{{rsi}},~{{rcx}},~{{r11}},~{{memory}},~{{flags}}\"(i64 %v{d}, i64 %v{d})\n", .{ i, numbers[0], numbers[1], refs[0], refs[1] });
                        try w.print("  %v{0d} = extractvalue {{i64,i64}} %pair{0d}, 0\n", .{i});
                        continue;
                    }
                    try w.print("  %v{d} = call i64 asm sideeffect \"syscall\", \"={{rax}},0", .{i});
                    for (regs[0 .. sc.len - 1]) |reg| try w.print(",{s}", .{reg});
                    try w.writeAll(",~{rcx},~{r11},~{memory},~{flags}\"(");
                    for (f.arguments[sc.start..][0..sc.len], 0..) |ref, j| {
                        if (f.values[ref].width != .qword) return error.UnsupportedSyscallWidth;
                        if (j != 0) try w.writeAll(", ");
                        try w.print("i64 %v{d}", .{ref});
                    }
                    try w.writeAll(")\n");
                },
                .call => |c| {
                    // No emitted function returns a second word in RDX.
                    if (c.variadic or c.abi.extended_result != null or c.abi.high_result != null or !std.meta.eql(c.abi.floats, ir.FloatAbi.empty)) return error.UnsupportedCallAbi;
                    // Once all six registers are taken, LLVM gives each further
                    // integer the next stack slot. Listing register words before
                    // stack words then needs no byval record.
                    const Slot = struct { width: ir.Width, id: usize, loaded: bool };
                    var words: [ir.max_arguments]Slot = undefined;
                    const registers = words[0..sysv.gp_count];
                    const stack = words[sysv.gp_count..];
                    var cursor: sysv.Arguments = .empty;
                    var loads: usize = 0;
                    for (f.arguments[c.start..][0..c.len], 0..) |ref, j| {
                        const bytes = if (c.abi.memory.len == 0) 0 else c.abi.memory[j];
                        const loc = if (bytes == 0) cursor.next(false) else cursor.record(bytes);
                        if (cursor.stack > stack.len) return error.UnsupportedCallAbi;
                        const slots = switch (loc) {
                            .gp => |first| registers[first..cursor.gp],
                            .stack => |first| stack[first..cursor.stack],
                            .xmm => unreachable,
                        };
                        if (bytes == 0) {
                            slots[0] = .{ .width = f.values[ref].width, .id = ref, .loaded = false };
                            continue;
                        }
                        // The operand is the record's address. Never read past its end.
                        for (slots, 0..) |*slot, k| {
                            slot.* = .{ .id = loads, .loaded = true, .width = switch (bytes - 8 * k) {
                                1 => .byte,
                                2 => .word,
                                4 => .dword,
                                3, 5, 6, 7 => return error.UnsupportedCallAbi,
                                else => .qword,
                            } };
                            try w.print(
                                \\  %record{0d}_{1d} = inttoptr i64 %v{2d} to ptr
                                \\  %at{0d}_{1d} = getelementptr i8, ptr %record{0d}_{1d}, i64 {3d}
                                \\  %word{0d}_{1d} = load i{4d}, ptr %at{0d}_{1d}, align 1
                                \\
                            , .{ i, loads, ref, 8 * k, @backingInt(slot.width) });
                            loads += 1;
                        }
                    }
                    // A free register would swallow a stack word.
                    if (cursor.stack != 0 and cursor.gp != registers.len) return error.UnsupportedCallAbi;
                    const args = words[0 .. cursor.gp + cursor.stack];
                    var carried_args: floats.Parameters = .empty;
                    if (c.target) |ref| {
                        try w.print("  %fn{0d} = inttoptr i64 %v{1d} to ptr\n  %v{0d} = call i{2d} %fn{0d}(", .{ i, ref, bits });
                    } else {
                        if (site >= func.bindings.len or func.bindings[site] != .call) return error.MissingBinding;
                        const callee = functions[func.bindings[site].call];
                        site += 1;
                        const params = callee.parameters();
                        if (v.width != callee.body.result or params.len != args.len) return error.CallSignatureMismatch;
                        for (args, params) |arg, param| if (arg.width != param.width) return error.CallSignatureMismatch;
                        carried_args = callee.floats;
                        var carried_arg = carried_args.iterator(.{});
                        while (carried_arg.next()) |j| try w.print("  %float{d}_{d} = bitcast i{d} %v{d} to {s}\n", .{ i, j, @backingInt(args[j].width), args[j].id, try floats.scalar(args[j].width) });
                        try w.print("  %v{d} = call ", .{i});
                        try callee.signature(w);
                    }
                    for (args, 0..) |arg, j| {
                        if (j != 0) try w.writeAll(", ");
                        if (carried_args.isSet(j)) {
                            try w.print("{s} %float{d}_{d}", .{ try floats.scalar(arg.width), i, j });
                            continue;
                        }
                        try w.print("i{d} ", .{@backingInt(arg.width)});
                        if (arg.loaded) try w.print("%word{d}_{d}", .{ i, arg.id }) else try w.print("%v{d}", .{arg.id});
                    }
                    try w.writeAll(")\n");
                },
                else => return error.UnsupportedInstruction,
            }
        }
        start = block.end;
        const carries = switch (block.exit) {
            inline .jump, .enter, .repeat => |edge| edge.len != 0,
            else => false,
        };
        const transfer = if (mode == .proved and block.exit == .enter) byte_loop.match(f, block) else null;
        if (transfer) |loop| {
            try byteLoop(w, loop, b, block.exit.enter.target);
            fast_edge = true;
            try w.print("exit{d}:\n", .{b});
        } else if (carries) try w.print("  br label %exit{0d}\nexit{0d}:\n", .{b});
        switch (block.exit) {
            .ret => |ref| {
                try trace.leave(f, w);
                try w.print("  ret i{d} %v{d}\n", .{ @backingInt(f.result), ref });
            },
            .trap => try w.writeAll("  br label %trap\n"),
            .branch => |br| {
                const specialized = sums != null and sums.?.first == block.end and sums.?.guard.checks != 0;
                if (mode == .proved and incoming[br.yes] == 1 and !specialized) if (guardedByte(f, b)) |guard| {
                    // min(n, 2^64 - base) fits even when base is zero. On
                    // failure distinguish normal termination from overflow.
                    guarded_address = if (f.values[start].kind == .bounds) start + 3 else start + 2;
                    if (guard.second) |second| {
                        // max(a,b) + i fits iff both sums fit. Keep the slow
                        // exit at this iteration, after all earlier stores.
                        paired_address = start + 5;
                        try w.print("  %higher{0d} = call i64 @llvm.umax.i64(i64 %v{1d}, i64 %v{2d})\n  %inv{0d} = xor i64 %higher{0d}, -1\n", .{ b, guard.base, second });
                    } else {
                        // A repeated access to just one base cannot reuse a paired limit.
                        if (b != 0 and br.lhs >= f.blocks[b - 1].end and f.values[br.lhs].kind == .loop_param) scan = .{ .header = b, .base = guard.base };
                        try w.print("  %inv{0d} = xor i64 %v{1d}, -1\n", .{ b, guard.base });
                    }
                    try w.print(
                        \\  %cap{0d} = call i64 @llvm.uadd.sat.i64(i64 %inv{0d}, i64 1)
                        \\  %limit{0d} = call i64 @llvm.umin.i64(i64 %v{1d}, i64 %cap{0d})
                        \\  %address_fits{0d} = icmp ult i64 %v{2d}, %limit{0d}
                        \\  br i1 %address_fits{0d}, label %b{3d}, label %slow{0d}
                        \\slow{0d}:
                        \\  %cond{0d} = icmp ult i64 %v{2d}, %v{1d}
                        \\  br i1 %cond{0d}, label %trap, label %b{4d}
                        \\
                    , .{ b, br.rhs, br.lhs, br.yes, br.no });
                    continue;
                };
                const op: []const u8 = switch (br.op) {
                    .eq => "eq",
                    .neq => "ne",
                    .lt => if (br.signed) "slt" else "ult",
                    .gt => if (br.signed) "sgt" else "ugt",
                    .lte => if (br.signed) "sle" else "ule",
                    .gte => if (br.signed) "sge" else "uge",
                };
                try w.print("  %cond{0d} = icmp {1s} i{2d} %v{3d}, %v{4d}\n  br i1 %cond{0d}, label %b{5d}, label %b{6d}\n", .{ b, op, @backingInt(f.values[br.lhs].width), br.lhs, br.rhs, br.yes, br.no });
            },
            .jump => |edge| {
                if (needsExtension(f, b)) {
                    const to = f.values[f.blocks[edge.target - 1].end].width;
                    try w.print("  %extended{d} = {s} i{d} %v{d} to i{d}\n", .{ b, if (edge.sign_extend) "sext" else "zext", @backingInt(f.values[edge.value].width), edge.value, @backingInt(to) });
                }
                try w.print("  br label %b{d}\n", .{edge.target});
            },
            .enter, .repeat => |edge| {
                if (mode == .proved and block.exit == .enter and transfer == null) if (byte_loop.Prefix.match(f, block)) |loop| {
                    fast_edge = try helpers.prefixes.call(w, f, loop, edge.target);
                    continue;
                };
                if (block.exit == .enter and (mode == .flags or mode == .proved)) {
                    sums = if (mode == .proved and !fast_edge) bounded_sums.guardedBody(f, b + 2) else bounded_sums.body(f, b + 2);
                    guarded_entry = b;
                    indexed_loop = null;
                    if (sums != null and sums.?.guard.checks != 0) {
                        try addressGuard(w, sums.?.guard, b);
                    } else if (mode == .proved and !fast_edge) if (IntegerFacts.loopGuard(&f, b)) |guard| {
                        // A single byte access already fuses with the header.
                        if (guardedByte(f, edge.target) == null) {
                            indexed_loop = guard;
                            try loopGuard(w, guard, b);
                        }
                    };
                }
                if (transfer != null or !fast_edge) try w.print("  br label %b{d}\n", .{edge.target});
            },
        }
    }
    if (site != func.bindings.len) return error.UnusedBinding;
    try w.writeAll("trap:\n  call void @llvm.trap()\n  unreachable\n}\n");
}

test "additional exports must all lower, even when uncalled" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var out = Writer.Allocating.init(a);
    const one = "export fn first() usize { return 11; }\n";
    try compile(a, one, .proved, &out.writer);
    try compile(a, one ++ "export fn flip(n:u64) u64 {return @bitReverse(n);}", .proved, &out.writer);
    try std.testing.expect(std.mem.containsAtLeast(u8, out.written(), 1, "call i64 @llvm.bitreverse.i64"));
    try std.testing.expectError(error.UnresolvedCall, compile(a, "extern fn missing(n:usize) usize; export fn f(n:usize) usize {return missing(n);}", .proved, &out.writer));
}

test "each loop phi includes entry, continue and fallthrough" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var out = Writer.Allocating.init(a);
    try compile(a,
        \\export fn count(n: u32) u32 {
        \\    var i: u32 = 0;
        \\    var total: u32 = 0;
        \\    while (i < n) : (i += 1) {
        \\        if (i == 2) { total = 0; continue; }
        \\        total += i;
        \\    }
        \\    return total;
        \\}
    , .checked, &out.writer);
    var lines = std.mem.splitScalar(u8, out.written(), '\n');
    var count: usize = 0;
    while (lines.next()) |line| {
        if (std.mem.find(u8, line, " = phi i32 ") == null) continue;
        try std.testing.expectEqual(3, std.mem.count(u8, line, "%exit"));
        count += 1;
    }
    try std.testing.expectEqual(2, count);
}

test "pass extern records as register and stack words but reject free registers" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const pair = "const R = extern struct { a: u64, b: u64 };";
    const triple = "const R = extern struct { a: u32, b: u32, c: u32 };";
    const big = "const R = extern struct { a: u64, b: u64, c: u64 };";
    // Each export has the register and stack layout of the extern it defines.
    inline for (.{
        .{ pair, "R", "r.*", "x: u64, y: u64", "i64" },
        .{ triple, "R", "r.*", "x: u64, y: u32", "i32" },
        .{ pair, "u64, u64, u64, u64, R", "1, 2, 3, 4, r.*", "_: u64, _: u64, _: u64, _: u64, x: u64, y: u64", "i64" },
        .{ pair, "u64, u64, u64, u64, u64, u64, R", "1, 2, 3, 4, 5, 6, r.*", "_: u64, _: u64, _: u64, _: u64, _: u64, _: u64, x: u64, y: u64", "i64" },
        // A trailing scalar takes R9 when a pair does not fit. Its width
        // differs, so a callee in source order would not match.
        .{ triple, "u64, u64, u64, u64, u64, R, u8", "1, 2, 3, 4, 5, r.*, 6", "_: u64, _: u64, _: u64, _: u64, _: u64, _: u8, x: u64, y: u32", "i32" },
        .{ big, "R, u8, u64, u64, u64, u64, u64", "r.*, 1, 2, 3, 4, 5, 6", "_: u8, _: u64, _: u64, _: u64, _: u64, _: u64, x: u64, y: u64, _: u64", "i64" },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, case[0] ++ "extern fn probe(" ++ case[1] ++ ") u64; export fn wrap(r: *const R) u64 { return probe(" ++ case[2] ++ "); }" ++
            "const callee = struct { export fn probe(" ++ case[3] ++ ") u64 { return x ^ y; } }; comptime { _ = callee; }", .checked, &out.writer);
        try std.testing.expect(std.mem.containsAtLeast(u8, out.written(), 1, ", i64 8\n  %word"));
        try std.testing.expect(std.mem.containsAtLeast(u8, out.written(), 1, " = load " ++ case[4] ++ ", ptr %at"));
    }
    inline for (.{
        // Words on the stack must not move into free registers, a three-byte
        // tail has no integer slot, and the callee must not expect the address.
        .{ pair, "u64, u64, u64, u64, u64, R", "1, 2, 3, 4, 5, r.*", "_: u64, _: u64, _: u64, _: u64, _: u64, x: u64, _: u64", error.UnsupportedCallAbi },
        .{ big, "R", "r.*", "x: u64, _: u64, _: u64", error.UnsupportedCallAbi },
        .{ "const R = extern struct { a: [19]u8 };", "u64, u64, u64, u64, u64, u64, R", "1, 2, 3, 4, 5, 6, r.*", "_: u64, _: u64, _: u64, _: u64, _: u64, _: u64, x: u64, _: u64, _: u32", error.UnsupportedCallAbi },
        .{ pair, "R", "r.*", "x: u64", error.CallSignatureMismatch },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try std.testing.expectError(case[4], compile(a, case[0] ++ "extern fn probe(" ++ case[1] ++ ") u64; export fn wrap(r: *const R) u64 { return probe(" ++ case[2] ++ "); }" ++
            "const callee = struct { export fn probe(" ++ case[3] ++ ") u64 { return x; } }; comptime { _ = callee; }", .checked, &out.writer));
    }
    var out = Writer.Allocating.init(a);
    try std.testing.expectError(error.UnsupportedCallAbi, compile(a, pair ++ "extern fn probe(u64) R; export fn wrap(n: u64) u64 { return probe(n).b; }" ++
        "const callee = struct { export fn probe(x: u64) u64 { return x; } }; comptime { _ = callee; }", .checked, &out.writer));
}

test "only the innermost small guard forces early inlining" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var out = Writer.Allocating.init(a);
    try compile(a,
        \\fn slow(x: usize) usize { return x + 7; }
        \\fn guarded(x: usize) usize { if (x < 4) return 0; return slow(x); }
        \\fn outer(x: usize) usize { if (x == 10) return 1; return guarded(x); }
        \\export fn evaluate(x: usize) usize { return outer(x); }
    , .checked, &out.writer);
    try std.testing.expect(std.mem.containsAtLeast(u8, out.written(), 1, ":guarded\"(i64 %v0) alwaysinline"));
    try std.testing.expectEqual(1, std.mem.count(u8, out.written(), " alwaysinline"));
}

test "scalar math consumes only its own runtime calls and preserves float widths" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var out = Writer.Allocating.init(a);
    try compile(a,
        \\export fn evaluate(bits: u32) u32 {
        \\    const x: f32 = @bitCast(bits);
        \\    const sine: f32 = @sin(x);
        \\    const y: f64 = sine;
        \\    const z: f32 = @floatCast(@trunc(@sqrt(@exp(@log(y)))));
        \\    return @bitCast(z);
        \\}
    , .checked, &out.writer);
    for ([_][]const u8{ "call float @llvm.sin.f32", "fpext float", "call double @llvm.log.f64", "call double @llvm.exp.f64", "call double @llvm.sqrt.f64", "call double @llvm.trunc.f64", "fptrunc double" }) |instruction| {
        try std.testing.expect(std.mem.containsAtLeast(u8, out.written(), 1, instruction));
    }
    try std.testing.expectError(error.MissingBinding, compile(a, "extern fn sinf(x:u32) u32; export fn f(x:u32) u32 {return sinf(x);}", .checked, &out.writer));
}

test "floats cross direct calls in vector registers but indirect and C calls in integers" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const source =
        \\fn leaf(n: u32, x: f32) f32 { return if (n == 0) x else x * 0.5; }
        \\fn forward(x: f32, n: u32) f32 { return leaf(n, x); }
        \\fn again(y: f64, x: f32, n: u32) f32 { return if (1 > y) 0 else forward(x, n); }
        \\fn passed(x: f32) f32 { return x + 1; }
        \\fn stored(x: f32) f32 { return x + 2; }
        \\fn invoke(g: *const fn (f32) f32, x: f32) f32 { return g(x); }
        \\const Table = struct { apply: *const fn (f32) f32 };
        \\const table = Table{ .apply = stored };
        \\fn bits(x: f32) u32 { return @bitCast(x); }
        \\export fn f(a: u32, b: u64, n: u32) u32 {
        \\    const x: f32 = @bitCast(a);
        \\    const y: f64 = @bitCast(b);
        \\    const z = again(y, x, n);
        \\    const p = invoke(passed, z);
        \\    const w = table.apply(p);
        \\    return bits(w);
        \\}
    ;
    var proved = Writer.Allocating.init(a);
    try compile(a, source, .proved, &proved.writer);
    for ([_][]const u8{
        "leaf\"(i32 %v0, float %float1)",
        "forward\"(float %float0, i32 %v1)",
        "again\"(double %float0, float %float1, i32 %v2)",
        "passed\"(i32 %v0)",
        "stored\"(i32 %v0)",
        "bits\"(i32 %v0)",
        "@\"f\"(i32 %v0, i64 %v1, i32 %v2)",
    }) |signature| {
        errdefer std.debug.print("{s}\n", .{signature});
        try std.testing.expectEqual(1, std.mem.count(u8, proved.written(), signature));
    }
    var checked = Writer.Allocating.init(a);
    try compile(a, source, .checked, &checked.writer);
    try std.testing.expect(std.mem.find(u8, checked.written(), "%float") == null);
}

test "private bytes retain escapes and the sentinel, mutable state has writable storage" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var out = Writer.Allocating.init(a);
    try compile(a,
        \\export fn byte(i:usize) u8 {return "\"\\\x00\xff"[i];}
    , .checked, &out.writer);
    try std.testing.expect(std.mem.containsAtLeast(u8, out.written(), 1, "\\22\\5C\\00\\FF\\00"));
    try compile(a, "var cell:u64=1; export fn bump() usize {cell += 1;return cell;}", .checked, &out.writer);
    try std.testing.expect(std.mem.containsAtLeast(u8, out.written(), 1, "private global [8 x i8] c\"\\01"));
}

test "only widen complete streaming byte copies and exchanges in proved mode" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const swap = "const tmp = x.*; x.* = y.*; y.* = tmp;";
    inline for (.{
        .{ .proved, "y.* = x.*;", 1 },
        .{ .proved, "x.* = y.*;", 1 },
        .{ .proved, swap, 2 },
        .{ .proved, "const tmp = y.*; y.* = x.*; x.* = tmp;", 2 },
        .{ .checked, swap, 0 },
        .{ .proved, "const tmp = x.*; x.* = y.*; x.* = tmp;", 0 },
        .{ .proved, "const tmp = x.*; x.* = y.*; y.* = tmp + 1;", 0 },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, "export fn stream(a: *[24]u8, b: *[24]u8) void {for (a,b) |*x,*y| {" ++ case[1] ++ "}}", case[0], &out.writer);
        try std.testing.expectEqual(case[2], std.mem.count(u8, out.written(), "load <24 x i8>"));
        try std.testing.expectEqual(case[2], std.mem.count(u8, out.written(), "store <24 x i8>"));
        try std.testing.expectEqual(0, std.mem.count(u8, out.written(), "call i64 @llvm.umax.i64"));
    }
}

test "unit stride cannot overflow but adding the base still can" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    inline for (.{
        .{ .proved, "u8", 0 },
        .{ .proved, "u16", 1 },
        .{ .checked, "u8", 1 },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, "export fn at(p:[*]const " ++ case[1] ++ ",i:usize) " ++ case[1] ++ " {return p[i];}", case[0], &out.writer);
        try std.testing.expectEqual(case[2], std.mem.count(u8, out.written(), "call {i64, i1} @llvm.umul.with.overflow.i64"));
        try std.testing.expectEqual(1, std.mem.count(u8, out.written(), "call {i64, i1} @llvm.uadd.with.overflow.i64"));
    }
}

test "share a checked byte offset only for adjacent unit-stride addresses" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    inline for (.{
        .{ .proved, "u8", 1, 0 },
        .{ .checked, "u8", 0, 5 },
        .{ .proved, "u16", 0, 2 },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, "export fn transfer(p:[*]" ++ case[1] ++ ",q:[*]" ++ case[1] ++ ",n:usize) void {" ++
            "for(p[0..n],q[0..n]) |*x,*y| {y.* = x.*;}}", case[0], &out.writer);
        try std.testing.expectEqual(case[2], std.mem.count(u8, out.written(), "call i64 @llvm.umax.i64"));
        // Adding zero to either base always fits. Non-unit strides still
        // require independent checks for both dynamic addresses.
        try std.testing.expectEqual(case[3], std.mem.count(u8, out.written(), "call {i64, i1} @llvm.uadd.with.overflow.i64"));
    }
}

test "outline both copy directions once but not a transform or a swap" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var out = Writer.Allocating.init(a);
    const loop = "(p:[*]u8,q:[*]u8,n:usize) void {for(p[0..n],q[0..n]) |*x,*y| {";
    try compile(a, "export fn left" ++ loop ++ "x.*=y.*;}}" ++
        "export fn right" ++ loop ++ "y.*=x.*;}}" ++
        "export fn invert" ++ loop ++ "y.*=~x.*;}}" ++
        "export fn swap" ++ loop ++ "const t=x.*;x.*=y.*;y.*=t;}}", .proved, &out.writer);
    try std.testing.expectEqual(2, std.mem.count(u8, out.written(), "call i64 @\"bs2:copy\""));
    try std.testing.expectEqual(1, std.mem.count(u8, out.written(), "define private i64 @\"bs2:copy\""));
    try std.testing.expectEqual(3, std.mem.count(u8, out.written(), "call i64 @llvm.umax.i64"));
}

test "skip only effect-free equal prefixes with matching comparisons" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    inline for (.{
        .{ "if(x != b[i])return i;", 1 },
        .{ "if(x < b[i])return i; if(x > b[i])return i+1;", 1 },
        .{ "if(x < b[i])return i; if(x > b[0])return i+1;", 0 },
        .{ "if(x != b[i])return i; b[i]=0;", 0 },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, "export fn probe(p:[*]u8,q:[*]u8,n:usize,m:usize) usize {const b=q[0..m];" ++
            "for(p[0..n],0..) |x,i| {" ++ case[0] ++ "} return n;}", .proved, &out.writer);
        try std.testing.expectEqual(case[1], std.mem.count(u8, out.written(), "icmp ne <16 x i8>"));
    }
}

test "outline only complete unsigned byte orders with independent constant returns" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    inline for (.{
        .{ "if(x < b[i])return 7; if(x > b[i])return 2;", 1 },
        .{ "if(x > b[i])return 7; if(x < b[i])return 2;", 1 },
        .{ "if(x > b[i])return i; if(x < b[i])return 2;", 0 },
        .{ "if(x > b[i])return 7; if(x < b[i]){b[i]=0;return 2;}", 0 },
        .{ "if(x > b[i])return 7; if(x > b[i])return 2;", 0 },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, "export fn probe(p:[*]u8,q:[*]u8,n:usize,m:usize) usize {const b=q[0..m];" ++
            "for(p[0..n],0..) |x,i| {" ++ case[0] ++ "} return 3;}", .proved, &out.writer);
        try std.testing.expectEqual(case[1], std.mem.count(u8, out.written(), "call i32 @\"bs2:order\""));
    }
}

test "only fuse an immediate byte index guarded by its own length" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    inline for (.{
        .{ "u8", "i < s.len", "", 1 },
        .{ "u16", "i < s.len", "", 0 },
        .{ "u8", "i < m", "", 0 },
        .{ "u8", "i <= s.len", "", 0 },
        .{ "u8", "i < s.len", "p[0] = 7;", 0 },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, "export fn at(p:[*]" ++ case[0] ++ ",n:usize,i:usize,m:usize) usize {" ++
            "const s=p[0..n];if(" ++ case[1] ++ "){" ++ case[2] ++ "return @intFromPtr(&s[i]);}return m;}", .proved, &out.writer);
        try std.testing.expectEqual(case[3], std.mem.count(u8, out.written(), " = call i64 @llvm.uadd.sat.i64"));
        try std.testing.expectEqual(@intFromBool(std.mem.eql(u8, case[0], "u16")), std.mem.count(u8, out.written(), " = udiv i64 %room"));
    }
}

test "only checked suffix lengths bound the matching parallel index" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    inline for (.{ "n-start", "n-%start", "n-other" }, 0..) |len, k| {
        var out = Writer.Allocating.init(a);
        try compile(a, "export fn at(n:usize,start:usize,i:usize,other:usize) usize {if(i<" ++ len ++ ")return start+i;return other;}", .proved, &out.writer);
        try std.testing.expectEqual(if (k == 0) 0 else 1, std.mem.count(u8, out.written(), "call {i64, i1} @llvm.uadd.with.overflow.i64"));
    }
    var out = Writer.Allocating.init(a);
    try compile(a,
        \\export fn find(p:[*]const u8,n:usize,start:usize) usize {
        \\    const s=p[0..n];
        \\    for(s[start..],start..) |v,i| {if(v==42)return i;}
        \\    return n;
        \\}
    , .proved, &out.writer);
    try std.testing.expectEqual(1, std.mem.count(u8, out.written(), "br i1 %address_fits"));
    // Only p + start can overflow. Neither p + 0 nor start + i can.
    try std.testing.expectEqual(1, std.mem.count(u8, out.written(), "call {i64, i1} @llvm.uadd.with.overflow.i64"));
}

test "reuse a scan guard only for the same slice and cursor" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    inline for (.{ "s[i]", "s[i+1]", "other[i]", "short[i]" }, 0..) |access, k| {
        var out = Writer.Allocating.init(a);
        try compile(a,
            \\export fn digits(p:[*]const u8,q:[*]const u8,n:usize,m:usize) usize {
            \\    const s=p[0..n]; const other=q[0..n]; const short=p[0..m];
            \\    var i:usize=0;
            \\    while(i<s.len and s[i]>='0' and
        ++ " " ++ access ++ "<='9') i+=1; return i+%other.len+%short.len;}", .proved, &out.writer);
        try std.testing.expectEqual(if (k == 0) 2 else 1, std.mem.count(u8, out.written(), "br i1 %address_fits"));
    }
}

test "indexed aggregate copies keep checked strides on both addresses" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var out = Writer.Allocating.init(a);
    try compile(a,
        \\const Pair = struct { x: u32, y: u32 };
        \\export fn move(dst: [*]Pair, src: [*]const Pair, i: usize, j: usize) void {
        \\    @memcpy(dst[i..][0..1], src[j..][0..1]);
        \\}
    , .proved, &out.writer);
    try std.testing.expectEqual(1, std.mem.count(u8, out.written(), "call void @llvm.memcpy.inline"));
    try std.testing.expectEqual(6, std.mem.count(u8, out.written(), "call {i64, i1} @llvm.uadd.with.overflow.i64"));
    try std.testing.expectEqual(2, std.mem.count(u8, out.written(), "getelementptr i8, ptr %base"));
}

test "exact shifts check discarded bits" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var out = Writer.Allocating.init(a);
    try compile(a, "export fn high(x:u16) u16 {return x >> 15;}", .checked, &out.writer);
    try compile(a, "export fn high(x:u16) u16 {return @shrExact(x,15);}", .checked, &out.writer);
    try std.testing.expectEqual(1, std.mem.count(u8, out.written(), "icmp ne i16 %back"));
}

test "two renamed reductions in one module" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const leaf = "(a:[*]const u8,b:[*]const u8,n:u16) u64 { var i:u16=0; var sum:u64=0; while(i<n):(i+=1){sum+=@as(u64,a[i])*b[i];} return sum; }\n";
    var out = Writer.Allocating.init(a);
    try compile(a, "export fn left" ++ leaf ++ "export fn right" ++ leaf, .proved, &out.writer);
    try std.testing.expectEqual(2, std.mem.count(u8, out.written(), "%sum = phi i32"));
}

test "a bounded sum inside a larger function keeps no overflow or sign check" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    // 65535 trips of at most 255 * 255 leave room for a seed of 33553920.
    const rows = "fn row(a:[*]const u8,b:[*]const u8,n:LEN) u32 {var i:LEN=0;var s:u32=SEED;while(i<n):(i+=1){" ++
        "const d=@as(i32,a[i])-@as(i32,b[i]);s+=@intCast(d*d);}return s;}\n" ++
        "export fn best(a:[*]const u8,b:[*]const u8,n:LEN) u32 {return @min(row(a,b,n),row(b,a,n));}";
    inline for (.{
        .{ .checked, "u16", "0", false },
        .{ .unchecked, "u16", "0", false },
        .{ .flags, "u16", "0", true },
        .{ .proved, "u16", "0", true },
        .{ .proved, "u16", "33553920", true }, // 2^32 - 1 - 65535 * 65025
        .{ .proved, "u16", "33553921", false },
        .{ .proved, "usize", "0", false },
    }) |case| {
        const mode, const len, const seed, const proven = case;
        const source = try std.mem.replaceOwned(u8, a, rows, "LEN", len);
        var out = Writer.Allocating.init(a);
        try compile(a, try a.dupeSentinel(u8, try std.mem.replaceOwned(u8, a, source, "SEED", seed), 0), mode, &out.writer);
        const text = out.written();
        try std.testing.expectEqual(@intFromBool(proven), std.mem.count(u8, text, "add nuw i32"));
        try std.testing.expectEqual(@intFromBool(!proven), std.mem.count(u8, text, "call {i32, i1} @llvm.uadd.with.overflow.i32"));
        // The square is bounded with or without the sum.
        const signs = @intFromBool(mode == .checked or mode == .unchecked);
        try std.testing.expectEqual(signs, std.mem.count(u8, text, "call {i32, i1} @llvm.smul.with.overflow.i32"));
        try std.testing.expectEqual(signs, std.mem.count(u8, text, "icmp slt i32"));
    }
}

test "one guard before a loop decides its address checks without moving them" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const head = "export fn f(a:[*]const u8,b:[*]u8,n:u16,m:usize) u32 {var s:u32=0; ";
    const short = "var i:u16=0; while(i<n):(i+=1) ";
    inline for (.{
        .{ "for(a[0..300],b[0..300])|x,y| s+=@as(u32,x)*y;", 2, 2, ", i64 299\n" },
        .{ short ++ "s+=a[i];", 1, 1, ", i64 65534\n" },
        .{ short ++ "{b[i]=a[i];s+=1;}", 2, 2, ", i64 65534\n" },
        // Any other trap or an early exit leaves nothing for LLVM to split.
        .{ short ++ "s+=a[i]/a[n];", 0, 0, "" },
        .{ short ++ "{if(a[i]==0)break;s+=1;}", 0, 0, "" },
        .{ "var i:u16=0; while(i<n and a[i]!=0):(i+=1) s+=1;", 0, 0, "" },
        .{ "for(a[0..m])|x| s+=x;", 0, 0, "" },
    }) |case| {
        const source = head ++ case[0] ++ "return s+a[0]+b[0]+n+@as(u32,@truncate(m));}";
        for ([_]reduction.Mode{ .checked, .flags, .proved }) |mode| {
            errdefer std.debug.print("{s}\n", .{source});
            var out = Writer.Allocating.init(a);
            try compile(a, source, mode, &out.writer);
            const text = out.written();
            const on = mode == .proved;
            try std.testing.expectEqual(if (on) @as(usize, case[1]) else 0, std.mem.count(u8, text, " = icmp ult ptr %high"));
            try std.testing.expectEqual(if (on) @as(usize, case[2]) else 0, std.mem.count(u8, text, ", %wraps"));
            if (on and case[1] != 0) try std.testing.expectEqual(case[1], std.mem.count(u8, text, case[3]));
        }
    }
    // Fixed copies keep their overlap check and its original fallback loop.
    var out = Writer.Allocating.init(a);
    try compile(a, "export fn f(a:*[16]u8,b:*[16]u8) void {for(a,b)|*x,*y| y.*=x.*;}", .proved, &out.writer);
    try std.testing.expect(std.mem.containsAtLeast(u8, out.written(), 1, "%apart") and !std.mem.containsAtLeast(u8, out.written(), 1, "%far"));
}

test "one test before a loop decides its scaled addresses only if no other check is left" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const head =
        \\const P=extern struct{x:u16,y:u16};
        \\export fn f(p:[*]const P,q:[*]const P,n:usize,k:u8) u32 {
        \\if(n==0 or p==q)return k; const t=p[0..n]; var s:u32=0; var j=n-1;
        \\for(t,0..)|c,i|{const prev=t[j]; j=i;
    ;
    const wide = "const r:[*]const [{s}]u8=@ptrCast(q); if(r[i][0]>k)s^=c.x^prev.x;";
    inline for (.{
        // Source, bases and the multiplies and adds they decide.
        .{ "if(c.x>prev.x)s^=c.y;", 1, 4 },
        .{ "if(c.x>prev.x)break;s^=c.y;", 1, 4 },
        .{ "if(c.x>q[i].x)s^=prev.y;", 2, 6 },
        // A field at a known offset inside an element is one more addition.
        .{ "const r:[*]const [2]u8=@ptrCast(q); if(c.x>r[i][1])s^=prev.y;", 2, 7 },
        .{ std.fmt.comptimePrint(wide, .{"1<<30"}), 2, 6 },
        .{ std.fmt.comptimePrint(wide, .{"(1<<30)+1"}), 0, 0 },
        .{ "s^=c.y^prev.y;", 1, 4 },
        // An unproved bound, sum, call or inner loop keeps the trips in order.
        .{ "if(c.x>t[k].x)s^=prev.y;", 0, 0 },
        .{ "if(c.x>prev.x)s+=c.y;", 0, 0 },
        .{ "if(c.x>prev.x)s^=f(p,q,k,k);", 0, 0 },
        .{ "if(c.x>prev.x){for(0..k)|x|s^=@truncate(x);}", 0, 0 },
    }) |case| {
        const source = head ++ case[0] ++ "} return s;}";
        for ([_]reduction.Mode{ .checked, .flags, .proved }) |mode| {
            errdefer std.debug.print("{t}: {s}\n", .{ mode, source });
            var out = Writer.Allocating.init(a);
            try compile(a, source, mode, &out.writer);
            const on = mode == .proved;
            try std.testing.expectEqual(if (on) @as(usize, case[1]) else 0, std.mem.count(u8, out.written(), ", 63\n"));
            try std.testing.expectEqual(if (on) @as(usize, case[2]) else 0, std.mem.count(u8, out.written(), ", %wraps"));
        }
    }
}

test "proved exposes only dynamically indexed stack bases and bounded poison ranges" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    inline for (.{ .proved, .checked }) |mode| {
        var out = Writer.Allocating.init(a);
        try compile(a,
            \\const Cell = struct { a: usize };
            \\const S = struct { cells: [64]Cell = undefined, tag: u8 = 7 };
            \\export fn read(i:usize, p:[*]const u8) u8 {
            \\    var s = S{};
            \\    var big: [513]u8 = undefined;
            \\    big[i] = p[i];
            \\    s.cells[0].a = big[i];
            \\    return @as(u8,@intCast(s.cells[0].a)) ^ s.tag;
            \\}
        , mode, &out.writer);
        const n: usize = if (mode == .proved) 1 else 0;
        try std.testing.expectEqual(n, std.mem.count(u8, out.written(), "call void @llvm.assume"));
        try std.testing.expectEqual(n, std.mem.count(u8, out.written(), "i8 170, i64 512, i1 false"));
        try std.testing.expectEqual(2 - n, std.mem.count(u8, out.written(), "rep stosb"));
    }
}

test "only constant offsets inside the stack slot avoid checked addition" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const prefix = "export fn address(n:usize) usize {var buf:[16]u8=undefined; return @intFromPtr(&buf)+";
    inline for (.{ "15", "16" }, 0..) |offset, i| {
        var out = Writer.Allocating.init(a);
        try compile(a, prefix ++ offset ++ "+n;}", .proved, &out.writer);
        try std.testing.expectEqual(1 + i, std.mem.count(u8, out.written(), "call {i64, i1} @llvm.uadd.with.overflow.i64"));
    }
}

test "cursor windows require the same length, a checked guard and a bounded recurrence" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const prefix = "export fn read(p:[*]const u8,n:usize,i:usize) u8 {const s=p[0..n];var x:u8=0;";
    const inner = "var j=i;var k:usize=0;while(k<3):(k+=1){x^=s[j+3];";
    const guard = "if(i+12<=s.len){";
    const tail = "}}return x;}";
    inline for (.{
        .{ guard ++ inner ++ "j+=4;", 0 },
        .{ guard ++ inner ++ "j+=5;", 1 },
        .{ "if(i+11<=s.len){" ++ inner ++ "j+=4;", 1 },
        .{ "if(i+%12<=s.len){" ++ inner ++ "j+=4;", 1 },
        .{ guard ++ "var j=i;var k:usize=0;while(k<3):(k+=1){x^=s[j+4];j+=4;", 1 },
        .{ guard ++ "var j=i;var k:usize=0;while(k<3):(k+=1){if(k==1){j+=8;continue;}x^=s[j+3];j+=4;", 1 },
        .{ "if(i+12<=n+1){" ++ inner ++ "j+=4;", 1 },
        .{ guard ++ "{x^=s[i];x^=s[i+11];x^=s[i+12];", 1 },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, prefix ++ case[0] ++ tail, .proved, &out.writer);
        try std.testing.expectEqual(case[1], std.mem.count(u8, out.written(), "icmp uge i64"));
    }
}

test "byte address checks use the largest accessed offset and stop at effects" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const prefix = "export fn read(p:[*]u8,q:[*]u8,n:usize,i:usize) u8 {var x=q[0];if(i+12<=n){x^=p[i+7];";
    inline for (.{
        .{ "x^=p[i+2];", 1 },
        .{ "x^=q[i+2];", 0 },
        .{ "x^=p[i+12];", 0 },
        .{ "q[0]=x;x^=p[i+2];", 0 },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, prefix ++ case[0] ++ "}return x;}", .proved, &out.writer);
        try std.testing.expectEqual(case[1], std.mem.count(u8, out.written(), "icmp ugt i64 %last"));
        if (case[1] != 0) try std.testing.expect(std.mem.find(u8, out.written(), ", 7\n  %room") != null);
    }
}

test "only a checked batch total covering every increment bounds a carried counter" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const prefix = "export fn tally(n:u8,m:u8) u8 {var total:u8=0;var hits:u8=";
    const outer = ";var left=m;while(left!=0){left-=1;";
    const inner = "var i:u8=0;while(i<n):(i+=1){if(i!=m) hits+=1;}}return hits^total;}";
    inline for (.{
        .{ "0" ++ outer ++ "total+=n;", 2 },
        .{ "1" ++ outer ++ "total+=n;", 1 },
        .{ "0" ++ outer ++ "total+%=n;", 1 },
        .{ "0" ++ outer ++ "total+=m;", 1 },
        .{ "0" ++ outer ++ "if(left==2){hits=255;continue;}total+=n;", 1 },
        .{ "0" ++ outer ++ "if(left==2){total=0;continue;}total+=n;", 1 },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, prefix ++ case[0] ++ inner, .proved, &out.writer);
        try std.testing.expectEqual(case[1], std.mem.count(u8, out.written(), "add nuw i8"));
    }
}

test "stack element proof keeps the prefix check and excludes shifted bases" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const prefix = "export fn scan(n:usize) u16 {var buf:[23]u16=undefined;var x:u16=0;for(buf[";
    inline for (.{ "0", "1" }, 0..) |start, i| {
        var out = Writer.Allocating.init(a);
        try compile(a, prefix ++ start ++ "..n])|v|{x^=v;}return x;}", .proved, &out.writer);
        try std.testing.expectEqual(1 + i, std.mem.count(u8, out.written(), "icmp ugt i64"));
        try std.testing.expectEqual(i, std.mem.count(u8, out.written(), "call {i64, i1} @llvm.uadd.with.overflow.i64"));
    }
}

test "prove conditional increments independent of the predicate but check every back edge" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const prefix = "export fn tally(n:u32, threshold:u32) ";
    const loop = "u32 {var i:u32=0;var hits:u32=0;while(i<n):(i+=1){";
    const tail = "if(i>threshold) hits+=1;}return hits;}";
    inline for (.{
        .{ prefix ++ loop ++ tail, 2, 0 },
        .{ prefix ++ "u8 {var i:u32=0;var hits:u8=0;while(i<n):(i+=1){" ++ tail, 1, 1 },
        .{ prefix ++ loop ++ "if(i>threshold) hits+=1 else hits+=2;}return hits;}", 1, 2 },
        // i < n dominates both copies of i+1. The continue resets hits
        // to its maximum, so the next increment must still trap.
        .{ prefix ++ loop ++ "if(i==2){hits=0xffffffff;continue;}" ++ tail, 2, 1 },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, case[0], .proved, &out.writer);
        try std.testing.expectEqual(case[1], std.mem.count(u8, out.written(), "add nuw i"));
        const checked = std.mem.count(u8, out.written(), "call {i8, i1} @llvm.uadd.with.overflow.i8") +
            std.mem.count(u8, out.written(), "call {i32, i1} @llvm.uadd.with.overflow.i32");
        try std.testing.expectEqual(case[2], checked);
    }
}

test "shared range facts annotate fitting operations and preserve observable overflow" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const source =
        \\export fn product(x:i8,y:i8) i16 {return @as(i16,x)*y;}
        \\export fn narrow(x:i8,y:i8) i8 {return x*y;}
        \\export fn guarded(x:u32,y:u32) u32 {if(x<y)return x+1;return y;}
        \\export fn maybe(x:u32,y:u32) u32 {if(x<=y)return x+1;return y;}
        \\export fn joined(x:i32,y:i32) i32 {
        \\    if(x>=y)return y;
        \\    const a:i32=if(y==0) 1 else 3;
        \\    const b:i32=if(a==1) y else a;
        \\    return (x+1) ^ b;
        \\}
        \\export fn wrapped(x:u32) u32 {return x+%1;}
        \\export fn flag(x:u32) u8 {return @addWithOverflow(x,1)[1];}
    ;
    inline for (.{ .checked, .proved }) |mode| {
        var out = Writer.Allocating.init(a);
        try compile(a, source, mode, &out.writer);
        const proofs: usize = @intFromBool(mode == .proved);
        try std.testing.expectEqual(proofs, std.mem.count(u8, out.written(), "mul nsw i16"));
        try std.testing.expectEqual(proofs, std.mem.count(u8, out.written(), "add nuw i32"));
        try std.testing.expectEqual(proofs, std.mem.count(u8, out.written(), "add nsw i32"));
        try std.testing.expectEqual(1 - proofs, std.mem.count(u8, out.written(), "call {i32, i1} @llvm.sadd.with.overflow.i32"));
        try std.testing.expectEqual(1, std.mem.count(u8, out.written(), "call {i8, i1} @llvm.smul.with.overflow.i8"));
        try std.testing.expectEqual(3 - proofs, std.mem.count(u8, out.written(), "call {i32, i1} @llvm.uadd.with.overflow.i32"));
    }
}
