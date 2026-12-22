//! x86-64 Linux backend for the closed set of Session jobs.
const std = @import("std");
const Session = @import("session");
const ir = @import("ir");
const paths = @import("import_path");
const reduction = @import("reduction");
const Writer = std.Io.Writer;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 4 and args.len != 5) return error.ExpectedSourceModeOutputAndOptionalStdDir;
    const mode = std.meta.stringToEnum(reduction.Mode, args[2]) orelse return error.UnknownMode;
    const cwd = std.Io.Dir.cwd();
    const dir = try cwd.openDir(init.io, std.Io.Dir.path.dirname(args[1]) orelse ".", .{});
    defer dir.close(init.io);
    const dep = if (args.len == 5) std.mem.cutPrefix(u8, args[4], "--dep=") else null;
    const lib = if (args.len == 5 and dep == null) try cwd.openDir(init.io, args[4], .{}) else null;
    defer if (lib) |d| d.close(init.io);
    var s = Session.init(std.heap.page_allocator);
    defer s.deinit();
    var out = Writer.Allocating.init(arena);
    compileFiles(&s, arena, init.io, dir, lib, dep, std.Io.Dir.path.basename(args[1]), mode, &out.writer) catch |err| {
        if (s.diagnostic) |d| std.debug.print("{s}: {t}: ", .{ d.file, d.reason });
        std.debug.print("{s}: cannot emit LLVM: {t}\n", .{ args[1], err });
        std.process.exit(1);
    };
    try cwd.writeFile(init.io, .{ .sub_path = args[3], .data = out.written() });
}

fn compileFiles(s: *Session, arena: std.mem.Allocator, io: std.Io, dir: std.Io.Dir, lib: ?std.Io.Dir, dep: ?[]const u8, root: []const u8, mode: reduction.Mode, w: *Writer) !void {
    var next: ?[]const u8 = try s.request(root, null);
    if (dep) |name| {
        if (!std.zig.isValidId(name) or std.mem.eql(u8, name, "root")) return error.InvalidDependency;
        var modules: paths.Modules = .empty;
        try modules.put(arena, "root", .{ .root = root, .deps = .empty });
        try modules.put(arena, name, .{ .root = try arena.print("mod:{s}:{s}.zig", .{ name, name }), .deps = .empty });
        try modules.getPtr("root").?.deps.put(arena, name, name);
        s.setModules(modules);
    }
    var files: usize = 0;
    while (next) |path| {
        // Session resolves relative paths within the package. A colon
        // denotes a different module namespace, never a local file.
        const std_path = std.mem.cutPrefix(u8, path, "std:");
        const base = if (std_path != null) lib orelse return error.UnsupportedImport else dir;
        const relative = std_path orelse if (paths.named(path)) |n| n.relative else path;
        if (std.mem.findScalar(u8, relative, ':') != null) return error.UnsupportedImport;
        if (files == 64) return error.TooManyFiles;
        files += 1;
        const source = try base.readFileAllocOptions(io, relative, arena, .limited(512 * 1024), .of(u8), 0);
        next = try s.supply(source);
    }
    try emit(s, arena, mode, w);
}

const Binding = union(enum) {
    call: usize,
    data: struct { index: usize, offset: u32 },
};

const Function = struct {
    name: []const u8,
    body: ir.Function,
    bindings: []const Binding,

    fn parameters(self: Function) []const ir.Value {
        for (self.body.values, 0..) |v, i| if (v.kind != .parameter) return self.body.values[0..i];
        return self.body.values;
    }

    fn signature(self: Function, w: *Writer) !void {
        const ext: []const u8 = if (self.body.result_extension) |sign| (if (sign == .signed) "signext " else "zeroext ") else "";
        try w.print("{s}i{d} @\"{s}\"(", .{ ext, @backingInt(self.body.result), self.name });
    }
};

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
    var count: usize = 0;
    // Keep jobs indexed by their issuing revision, not scheduler order.
    // Forward calls and recursive cycles have signatures before emission.
    while (try s.next(arena)) |job| {
        const index = job.ticket.index;
        const name = units.keys()[index];
        errdefer if (!@import("builtin").is_test) std.debug.print("function {s}: ", .{name});
        const unit = units.values()[index];
        if (unit.aliases.items.len != 0 or unit.alignment != null) return error.UnsupportedSymbolAttributes;
        const f = job.input;
        if (f.naked != null) return error.UnsupportedNakedBody;
        if (f.blocks.len > 1024 or f.values.len > 8192) return error.FunctionTooLarge;
        if (!std.meta.eql(f.floats orelse ir.FloatAbi.empty, ir.FloatAbi.empty)) return error.UnsupportedFloatAbi;
        try f.validate();
        const targets = try arena.alloc(Binding, unit.relocations.len);
        for (unit.relocations, targets) |r, *target| {
            if (r.weak_addend != null) return error.UnsupportedRelocation;
            switch (r.kind) {
                .call => {
                    if (r.target_offset != 0) return error.UnsupportedRelocation;
                    target.* = .{ .call = units.getIndex(r.target) orelse return error.UnresolvedCall };
                },
                .data => {
                    const id = data.getIndex(r.target) orelse return error.UnresolvedData;
                    if (r.target_offset > data.values()[id].bytes.len) return error.UnsupportedRelocation;
                    target.* = .{ .data = .{ .index = id, .offset = r.target_offset } };
                },
                else => return error.UnsupportedRelocation,
            }
        }
        if (std.mem.startsWith(u8, name, "llvm.") or std.mem.findAny(u8, name, "\"\\\x00\n\r") != null) return error.UnsupportedSymbolName;
        functions[index] = .{ .body = f, .name = name, .bindings = targets };
        count += 1;
    }
    if (count != functions.len) return error.MissingBody;
    try w.writeAll("target triple = \"x86_64-pc-linux-gnu\"\ndeclare void @llvm.trap()\n");
    try w.writeAll("declare void @llvm.memcpy.inline.p0.p0.i64(ptr, ptr, i64 immarg, i1 immarg)\n");
    // Preserve Session's literal identity and suffix sharing. Numbered
    // globals cannot collide with the quoted function symbols.
    for (data.values(), 0..) |cell, id| {
        try cell.validate();
        if (cell.kind != .rodata or cell.public != null or cell.aliases.len != 0 or cell.pointers.len != 0 or cell.alignment > 1 << 32) return error.UnsupportedGlobalData;
        try w.print("@{d} = private constant [{d} x i8] c\"", .{ id, cell.bytes.len });
        for (cell.bytes) |byte| try w.print("\\{X:0>2}", .{byte});
        try w.print("\", align {d}\n", .{cell.alignment});
    }
    for ([_]u8{ 8, 16, 32, 64 }) |bits| {
        for ([_][]const u8{ "uadd", "usub", "umul", "sadd", "ssub", "smul" }) |op| {
            try w.print("declare {{i{0d}, i1}} @llvm.{1s}.with.overflow.i{0d}(i{0d}, i{0d})\n", .{ bits, op });
        }
    }
    for (functions) |func| {
        errdefer if (!@import("builtin").is_test) std.debug.print("function {s}: ", .{func.name});
        try emitFunction(func, functions, mode, w);
    }
}

// Every original block has a stable exit label, even when a checked
// operation splits it. Phi operands always name that exit as predecessor.
fn phi(f: ir.Function, w: *Writer, block: usize, slot: usize, loop: bool) !void {
    var count: usize = 0;
    for (f.blocks, 0..) |pred, index| {
        const ref = switch (pred.exit) {
            .enter, .repeat => |edge| blk: {
                if (edge.target != block) continue;
                if (!loop or slot >= edge.len) return error.UnsupportedPhi;
                break :blk f.arguments[edge.start + slot];
            },
            .jump => |edge| blk: {
                if (edge.target != block) continue;
                if (loop or slot >= edge.len) return error.UnsupportedPhi;
                break :blk if (edge.len == 1) edge.value else f.arguments[edge.value + slot];
            },
            else => continue,
        };
        if (count != 0) try w.writeAll(", ");
        if (pred.exit == .jump and needsExtension(f, index)) {
            try w.print("[ %extended{0d}, %exit{0d} ]", .{index});
        } else try w.print("[ %v{d}, %exit{d} ]", .{ ref, index });
        count += 1;
    }
    if (count == 0) return error.UnsupportedPhi;
    try w.writeByte('\n');
}

// Only a single-value jump can change widths. LLVM needs the cast on
// that incoming edge, before the merge, not in the block of the phi.
fn needsExtension(f: ir.Function, index: usize) bool {
    const edge = f.blocks[index].exit.jump;
    return edge.len == 1 and f.values[edge.value].width != f.values[f.blocks[edge.target - 1].end].width;
}

fn trapIf(w: *Writer, i: usize) !void {
    try w.print("  br i1 %bad{0d}, label %trap, label %ok{0d}\nok{0d}:\n", .{i});
}

fn increment(f: ir.Function, ref: ir.Ref, base: ir.Ref) bool {
    const kind = f.values[ref].kind;
    if (kind != .binary) return false;
    const op = kind.binary;
    const step = f.values[op.rhs].kind;
    return op.op == .add and op.lhs == base and op.bits == 0 and op.pointer_check == .none and step == .constant and step.constant == 1;
}

// At the header 0 <= count <= index. The sole back edge advances index
// once and selects either count or count+1. Inside the unsigned index < n
// arm even the larger choice fits. The predicate need not be a byte test.
fn boundedIncrement(f: ir.Function, site: usize, count: ir.Ref) bool {
    const value = f.values[count];
    if (value.kind != .loop_param or !increment(f, @intCast(site), count)) return false;
    const loop = value.kind.loop_param;
    const entry = f.blocks[loop.entry];
    const header = f.blocks[loop.guard];
    const latch = f.blocks[loop.back];
    if (loop.guard != loop.entry + 1 or site < header.end or site >= latch.end) return false;
    const guard = header.exit.branch;
    const index = guard.lhs;
    const enter = entry.exit.enter;
    if (guard.signed or guard.op != .lt or guard.yes != loop.guard + 1 or index < entry.end or index - entry.end >= enter.len) return false;
    if (f.values[index].width != value.width) return false;
    const seed = f.values[f.arguments[enter.start + (count - entry.end)]].kind;
    if (seed != .constant or seed.constant != 0) return false;
    const back = latch.exit.repeat;
    if (back.target != loop.guard or back.exits) return false;
    for (f.blocks[loop.guard + 1 .. loop.back]) |block| {
        if (block.exit == .repeat and block.exit.repeat.target == loop.guard) return false;
    }
    const args = f.arguments[back.start..][0..back.len];
    if (!increment(f, args[index - entry.end], index)) return false;
    const next = args[count - entry.end];
    if (next == site) return true;
    if (f.values[next].kind != .merge) return false;
    const m = f.values[next].kind.merge;
    const yes = f.blocks[m.yes].exit.jump;
    const no = f.blocks[m.no].exit.jump;
    if (yes.len != 1 or no.len != 1) return false;
    return (yes.value == count and no.value == site) or (no.value == count and yes.value == site);
}

fn binary(w: *Writer, i: usize, bits: u8, op: anytype, f: ir.Function, mode: reduction.Mode) !void {
    if (op.bits != 0) return error.UnsupportedPaddedArithmetic;
    if (op.pointer_check != .none and !(op.pointer_check == .offset and op.op == .add and bits == 64)) return error.UnsupportedPointerArithmetic;
    if (mode == .proved and op.op == .add and bits == 64) {
        const base = f.values[op.lhs].kind;
        const offset = f.values[op.rhs].kind;
        // A byte strictly inside a live stack slot cannot wrap its address.
        // Keep the allocation visible to LLVM's scalar replacement pass.
        if (base == .alloc and offset == .constant and offset.constant < base.alloc.size) {
            try w.print("  %field{0d} = getelementptr inbounds i8, ptr %p{1d}, i64 %v{2d}\n  %v{0d} = ptrtoint ptr %field{0d} to i64\n", .{ i, op.lhs, op.rhs });
            return;
        }
    }
    const instruction: []const u8 = switch (op.op) {
        .add_wrap => "add",
        .sub_wrap => "sub",
        .mul_wrap => "mul",
        .bit_and => "and",
        .bit_or => "or",
        .xor => "xor",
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
        else => return error.UnsupportedBinaryOperation,
    };
    try w.print("  %v{d} = {s} i{d} %v{d}, %v{d}\n", .{ i, instruction, bits, op.lhs, op.rhs });
}

const Window = struct {
    cursor: ir.Ref,
    len: ir.Ref,
    span: u64,

    fn contains(win: Window, f: ir.Function, index: ir.Ref) bool {
        if (index == win.cursor) return win.span != 0;
        const delta = offset(f, index, win.cursor) orelse return false;
        return delta < win.span;
    }

    fn offset(f: ir.Function, ref: ir.Ref, cursor: ir.Ref) ?u64 {
        const v = f.values[ref];
        if (v.width != .qword or v.kind != .binary) return null;
        const op = v.kind.binary;
        if (op.op != .add or op.lhs != cursor or op.bits != 0 or op.pointer_check != .none) return null;
        const rhs = f.values[op.rhs].kind;
        return if (rhs == .constant) rhs.constant else null;
    }

    // The checked sum in the guard has already succeeded on this edge.
    fn guarded(f: ir.Function, b: usize, incoming: []const u8) ?Window {
        if (b == 0 or incoming[b] != 1 or f.blocks[b - 1].exit != .branch) return null;
        const br = f.blocks[b - 1].exit.branch;
        if (br.signed or br.yes != b or br.op != .lte or f.values[br.lhs].kind != .binary) return null;
        const cursor = f.values[br.lhs].kind.binary.lhs;
        return .{ .cursor = cursor, .len = br.rhs, .span = offset(f, br.lhs, cursor) orelse return null };
    }

    fn body(f: ir.Function, b: usize, incoming: []const u8) ?Window {
        if (guarded(f, b, incoming)) |window| return window;
        if (b < 3 or incoming[b] != 1 or incoming[b - 1] != 2) return null;
        const entry = f.blocks[b - 2];
        const header = f.blocks[b - 1];
        const latch = f.blocks[b];
        if (entry.exit != .enter or header.exit != .branch or latch.exit != .repeat) return null;
        const enter = entry.exit.enter;
        const back = latch.exit.repeat;
        const br = header.exit.branch;
        if (enter.target != b - 1 or back.target != b - 1 or back.exits or br.yes != b or br.signed or br.op != .lt) return null;
        if (br.lhs < entry.end or br.lhs - entry.end >= enter.len) return null;
        const slot = br.lhs - entry.end;
        const seed = f.values[f.arguments[enter.start + slot]].kind;
        const trips = f.values[br.rhs].kind;
        if (seed != .constant or seed.constant != 0 or trips != .constant or trips.constant == 0) return null;
        if (!increment(f, f.arguments[back.start + slot], br.lhs)) return null;
        const outer = guarded(f, b - 2, incoming) orelse return null;
        // At iteration k the cursor is outer.cursor + k * stride. Division
        // proves the entire last window fits without overflowing the proof.
        for (0..enter.len) |i| {
            if (f.arguments[enter.start + i] != outer.cursor) continue;
            const cursor = entry.end + @as(ir.Ref, @intCast(i));
            const stride = offset(f, f.arguments[back.start + i], cursor) orelse continue;
            if (stride <= outer.span / trips.constant) return .{ .cursor = cursor, .len = outer.len, .span = stride };
        }
        return null;
    }
};

fn emitFunction(func: Function, functions: []const Function, mode: reduction.Mode, w: *Writer) !void {
    const f = func.body;
    try w.writeAll(if (f.floats == null) "define internal " else "define ");
    try func.signature(w);
    for (func.parameters(), 0..) |v, i| {
        if (i != 0) try w.writeAll(", ");
        try w.print("i{d} %v{d}", .{ @backingInt(v.width), i });
    }
    try w.writeAll(") {\n");
    if (mode != .checked and func.bindings.len == 0) {
        const loop = reduction.recognize(f) catch |err| switch (err) {
            error.UnsupportedReduction => null,
            else => return err,
        };
        if (loop) |l| if (try l.emitBounded(w, mode)) return;
    }
    // Each IR allocation has a frame slot, even in a loop.
    for (f.values, 0..) |v, i| if (v.kind == .alloc) {
        const a = v.kind.alloc;
        if (a.size > 65536 or a.alignment > 16 or v.width != .qword) return error.UnsupportedStackSlot;
        try w.print("  %p{d} = alloca i8, i64 {d}, align {d}\n", .{ i, a.size, a.alignment });
    };
    try w.writeAll("  br label %b0\n");
    var incoming: [1024]u8 = @splat(0);
    if (mode == .proved) for (f.blocks) |pred| switch (pred.exit) {
        .branch => |br| {
            incoming[br.yes] +|= 1;
            incoming[br.no] +|= 1;
        },
        .enter, .repeat => |edge| incoming[edge.target] +|= 1,
        .jump => |edge| incoming[edge.target] +|= 1,
        else => {},
    };
    var start: usize = 0;
    var site: usize = 0;
    for (f.blocks, 0..) |block, b| {
        const window = if (mode == .proved) Window.body(f, b, &incoming) else null;
        // Error status already travels in the ordinary .ret operand.
        try w.print("b{d}:\n", .{b});
        for (f.values[start..block.end], start..) |v, i| {
            const bits = @backingInt(v.width);
            errdefer if (!@import("builtin").is_test) std.debug.print("value {d} ({s}): ", .{ i, @tagName(v.kind) });
            switch (v.kind) {
                .constant => |n| try w.print("  %v{d} = add i{d} 0, {d}\n", .{ i, bits, n }),
                .merge, .loop_param => {
                    try w.print("  %v{d} = phi i{d} ", .{ i, bits });
                    try phi(f, w, b, i - start, v.kind == .loop_param);
                },
                .alloc => try w.print("  %v{0d} = ptrtoint ptr %p{0d} to i64\n", .{i}),
                .data => |slot| {
                    if (site != slot or site >= func.bindings.len or func.bindings[site] != .data) return error.MissingBinding;
                    const d = func.bindings[site].data;
                    site += 1;
                    try w.print("  %v{d} = ptrtoint ptr getelementptr (i8, ptr @{d}, i64 {d}) to i64\n", .{ i, d.index, d.offset });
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
                .eq_bytes => |c| {
                    if (c.lhs.kind != .address or c.rhs.kind != .address) return error.UnsupportedSplat;
                    try w.print(
                        \\  %left{0d} = inttoptr i64 %v{1d} to ptr
                        \\  %right{0d} = inttoptr i64 %v{2d} to ptr
                        \\  %a{0d} = load <{3d} x i8>, ptr %left{0d}, align 1
                        \\  %bvec{0d} = load <{3d} x i8>, ptr %right{0d}, align 1
                        \\  %eq{0d} = icmp eq <{3d} x i8> %a{0d}, %bvec{0d}
                        \\  %v{0d} = bitcast <{3d} x i1> %eq{0d} to i{3d}
                        \\
                    , .{ i, c.lhs.ref, c.rhs.ref, bits });
                },
                .reduce_mask => |r| {
                    const width = f.values[r.mask].width;
                    try w.print("  %test{d} = icmp {s} i{d} %v{d}, {d}\n", .{ i, if (r.op == .And) "eq" else "ne", @backingInt(width), r.mask, if (r.op == .And) width.mask() else 0 });
                    try w.print("  %v{0d} = zext i1 %test{0d} to i8\n", .{i});
                },
                .copy_bytes => |c| {
                    if (c.bytes > 65536) return error.CopyTooLarge;
                    try w.print(
                        \\  %src{0d} = inttoptr i64 %v{1d} to ptr
                        \\  %dst{0d} = inttoptr i64 %v{2d} to ptr
                        \\  call void @llvm.memcpy.inline.p0.p0.i64(ptr %dst{0d}, ptr %src{0d}, i64 {3d}, i1 false)
                        \\  %v{0d} = add i64 0, %v{2d}
                        \\
                    , .{ i, c.src, c.dst, c.bytes });
                },
                .poison => |p| {
                    // The range may be a field inside a larger allocation.
                    try w.print(
                        \\  call {{i64, i64}} asm sideeffect "rep stosb", "={{rdi}},={{rcx}},0,1,{{al}},~{{memory}}"(i64 %v{0d}, i64 %v{1d}, i8 170)
                        \\  %v{2d} = add i64 0, %v{0d}
                        \\
                    , .{ p.dst, p.bytes, i });
                },
                .parameter => {},
                .shift => |shift| {
                    const op: []const u8 = switch (shift.op) {
                        .left => "shl",
                        .right => "lshr",
                        .right_signed => "ashr",
                        else => return error.UnsupportedShift,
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
                .binary => |op| {
                    if (window) |win| if (Window.offset(f, @intCast(i), win.cursor)) |delta| {
                        if (delta <= win.span) {
                            try w.print("  %v{d} = add nuw i64 %v{d}, {d}\n", .{ i, win.cursor, delta });
                            continue;
                        }
                    };
                    if ((mode == .flags or mode == .proved) and boundedIncrement(f, i, op.lhs)) {
                        try w.print("  %v{d} = add nuw i{d} %v{d}, 1\n", .{ i, bits, op.lhs });
                    } else try binary(w, i, bits, op, f, mode);
                },
                .widen, .widen_signed => |ref| try w.print("  %v{d} = {s} i{d} %v{d} to i{d}\n", .{ i, if (v.kind == .widen) "zext" else "sext", @backingInt(f.values[ref].width), ref, bits }),
                .narrow => |n| {
                    const from = @backingInt(f.values[n.operand].width);
                    if (n.bits != bits or from <= bits) return error.UnsupportedNarrowing;
                    if (n.checked) {
                        try w.print("  %bad{d} = icmp ugt i{d} %v{d}, {d}\n", .{ i, from, n.operand, v.width.mask() });
                        try trapIf(w, i);
                    }
                    try w.print("  %v{d} = trunc i{d} %v{d} to i{d}\n", .{ i, from, n.operand, bits });
                },
                .copy, .nonnegative => |ref| {
                    if (v.kind == .nonnegative) {
                        try w.print("  %bad{d} = icmp slt i{d} %v{d}, 0\n", .{ i, bits, ref });
                        try trapIf(w, i);
                    }
                    try w.print("  %v{d} = add i{d} 0, %v{d}\n", .{ i, bits, ref });
                },
                .bounds => |check| {
                    const safe = if (window) |win| check.len == win.len and win.contains(f, check.index) else false;
                    if (!safe) {
                        try w.print("  %bad{d} = icmp {s} i{d} %v{d}, %v{d}\n", .{ i, if (check.inclusive) "ugt" else "uge", bits, check.index, check.len });
                        try trapIf(w, i);
                    }
                    try w.print("  %v{d} = add i{d} 0, %v{d}\n", .{ i, bits, check.index });
                },
                inline .store, .load => |mem, tag| {
                    // Keep the checked integer add at its original site. Expose
                    // the same address as a stride to LLVM on the success path.
                    const addr = f.values[mem.ptr].kind;
                    if (mode == .proved and addr == .binary and addr.binary.pointer_check == .offset) {
                        try w.print("  %base{0d} = inttoptr i64 %v{1d} to ptr\n  %ptr{0d} = getelementptr i8, ptr %base{0d}, i64 %v{2d}\n", .{ i, addr.binary.lhs, addr.binary.rhs });
                    } else try w.print("  %ptr{d} = inttoptr i64 %v{d} to ptr\n", .{ i, mem.ptr });
                    try w.print("  %addr{0d} = getelementptr i8, ptr %ptr{0d}, i64 {1d}\n", .{ i, mem.offset });
                    const vol: []const u8 = if (mem.is_volatile) "volatile " else "";
                    if (tag == .store) {
                        try w.print("  store {0s}i{1d} %v{2d}, ptr %addr{3d}, align 1\n  %v{3d} = add i{1d} 0, %v{2d}\n", .{ vol, bits, mem.value, i });
                    } else try w.print("  %v{0d} = load {1s}i{2d}, ptr %addr{0d}, align 1\n", .{ i, vol, bits });
                },
                // The closed module cannot observe trace bookkeeping: an
                // actual .error_trace read still rejects the whole program.
                .trace_save, .trace_push, .trace_restore => try w.print("  %v{d} = add i64 0, 0\n", .{i}),
                .syscall => |sc| {
                    const regs = [_][]const u8{ "{rdi}", "{rsi}", "{rdx}", "{r10}", "{r8}", "{r9}" };
                    if (bits != 64 or sc.len == 0 or sc.len > 7 or sc.pair != null) return error.UnsupportedSyscall;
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
                    if (c.target != null or c.variadic or c.abi.extended_result != null or !std.meta.eql(c.abi.floats, ir.FloatAbi.empty)) return error.UnsupportedCallAbi;
                    if (site >= func.bindings.len or func.bindings[site] != .call) return error.MissingBinding;
                    const callee = functions[func.bindings[site].call];
                    site += 1;
                    const params = callee.parameters();
                    if (v.width != callee.body.result or params.len != c.len) return error.CallSignatureMismatch;
                    try w.print("  %v{d} = call ", .{i});
                    try callee.signature(w);
                    for (f.arguments[c.start..][0..c.len], params, 0..) |ref, param, j| {
                        if (f.values[ref].width != param.width) return error.CallSignatureMismatch;
                        if (j != 0) try w.writeAll(", ");
                        try w.print("i{d} %v{d}", .{ @backingInt(param.width), ref });
                    }
                    try w.writeAll(")\n");
                },
                else => return error.UnsupportedInstruction,
            }
        }
        start = block.end;
        try w.print("  br label %exit{0d}\nexit{0d}:\n", .{b});
        switch (block.exit) {
            .ret => |ref| try w.print("  ret i{d} %v{d}\n", .{ @backingInt(f.result), ref }),
            .trap => try w.writeAll("  br label %trap\n"),
            .branch => |br| {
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
            .enter, .repeat => |edge| try w.print("  br label %b{d}\n", .{edge.target}),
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
    try std.testing.expectError(error.UnsupportedInstruction, compile(a, one ++ "export fn flip(n:u64) u64 {return @bitReverse(n);}", .proved, &out.writer));
    try std.testing.expectError(error.UnresolvedCall, compile(a, "extern fn missing(n:usize) usize; export fn f(n:usize) usize {return missing(n);}", .proved, &out.writer));
}

test "private bytes retain escapes and the sentinel, mutable state is rejected" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var out = Writer.Allocating.init(a);
    try compile(a,
        \\export fn byte(i:usize) u8 {return "\"\\\x00\xff"[i];}
    , .checked, &out.writer);
    try std.testing.expect(std.mem.containsAtLeast(u8, out.written(), 1, "\\22\\5C\\00\\FF\\00"));
    try std.testing.expectError(error.UnsupportedGlobalData, compile(a, "var cell:u64=1; export fn bump() usize {cell += 1;return cell;}", .checked, &out.writer));
}

test "ordinary shifts do not silently accept exact shifts" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    var out = Writer.Allocating.init(a);
    try compile(a, "export fn high(x:u16) u16 {return x >> 15;}", .checked, &out.writer);
    try std.testing.expectError(error.UnsupportedShift, compile(a, "export fn high(x:u16) u16 {return @shrExact(x,15);}", .checked, &out.writer));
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

test "prove conditional increments independent of the predicate but check every back edge" {
    var storage = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer storage.deinit();
    const a = storage.allocator();
    const prefix = "export fn tally(n:u32, threshold:u32) ";
    const loop = "u32 {var i:u32=0;var hits:u32=0;while(i<n):(i+=1){";
    const tail = "if(i>threshold) hits+=1;}return hits;}";
    inline for (.{
        .{ prefix ++ loop ++ tail, 2 },
        .{ prefix ++ "u8 {var i:u32=0;var hits:u8=0;while(i<n):(i+=1){" ++ tail, 1 },
        .{ prefix ++ loop ++ "if(i>threshold) hits+=1 else hits+=2;}return hits;}", 1 },
        .{ prefix ++ loop ++ "if(i==2){hits=0xffffffff;continue;}" ++ tail, 0 },
    }) |case| {
        var out = Writer.Allocating.init(a);
        try compile(a, case[0], .proved, &out.writer);
        try std.testing.expectEqual(case[1], std.mem.count(u8, out.written(), "add nuw i"));
    }
}
