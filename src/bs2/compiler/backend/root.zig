//! Facts shared by every x86_64-linux Debug compilation. Never use
//! the compiler host's target, or assume a particular Linux ABI.

const std = @import("std");
const testing = std.testing;

const frontend = @import("frontend");
const Zir = frontend.Zir;
const Inst = Zir.Inst;
const names = @import("names");

const arch: std.Target.Cpu.Arch = .x86_64;
const os: std.Target.Os.Tag = .linux;

// Expand feature dependencies once, not on every builtin.cpu query.
pub const baseline = std.Target.x86.cpu.x86_64.toCpu(arch);
pub const v2 = std.Target.x86.cpu.x86_64_v2.toCpu(arch);

pub fn builtinRestriction(cpu_arch: std.Target.Cpu.Arch, opcode: Inst.Extended) ?[]const u8 {
    return switch (opcode) {
        .reify_spirv_type => if (cpu_arch.isSpirv()) null else "builtin @SpirvType is only available when targeting SPIR-V",
        .wasm_memory_size => if (cpu_arch.isWasm()) null else "builtin @wasmMemorySize is available when targeting WebAssembly",
        .wasm_memory_grow => if (cpu_arch.isWasm()) null else "builtin @wasmMemoryGrow is available when targeting WebAssembly",
        else => null,
    };
}

test "target builtin restrictions follow the architecture family" {
    for (std.enums.values(std.Target.Cpu.Arch)) |a| {
        try testing.expectEqual(a == .spirv32 or a == .spirv64, builtinRestriction(a, .reify_spirv_type) == null);
        try testing.expectEqual(a == .wasm32 or a == .wasm64, builtinRestriction(a, .wasm_memory_size) == null);
        try testing.expectEqual(a == .wasm32 or a == .wasm64, builtinRestriction(a, .wasm_memory_grow) == null);
        try testing.expect(builtinRestriction(a, .breakpoint) == null);
    }
}

pub fn target(abi: std.Target.Abi, cpu: *const std.Target.Cpu) std.Target {
    const system = os.defaultVersionRange(arch, abi);
    return .{ .cpu = cpu.*, .os = system, .abi = abi, .ofmt = .default(os, arch) };
}

pub fn cpuFeature(cpu: *const std.Target.Cpu, family: std.Target.Cpu.Arch.Family, name: []const u8) !bool {
    switch (family) {
        inline else => |f| {
            const Feature = @field(std.Target, @tagName(f)).Feature;
            if (@typeInfo(Feature).@"enum".field_names.len == 0) return error.InvalidBackendMember;
            const feature = std.meta.stringToEnum(Feature, name) orelse return error.InvalidBackendMember;
            return cpu.has(f, feature);
        },
    }
}

pub fn linkMode(abi: std.Target.Abi, link_libc: bool, output: std.lang.OutputMode) std.lang.LinkMode {
    return if (link_libc and abi == .gnu and output == .Exe) .dynamic else .static;
}

/// Cached file layouts have no request and may only fold invariant fields.
pub const Platform = struct {
    abi: std.Target.Abi,
    is_test: bool,
    single_threaded: bool = false,
    link_libc: bool = false,
    pie: bool = false,
    output_mode: std.lang.OutputMode,
    reads_output_mode: *bool,
};

const Field = union(enum) {
    output_mode: std.lang.OutputMode,
    link_mode: std.lang.LinkMode,
    unwind_tables: std.lang.UnwindTables,
    zig_backend: std.lang.CompilerBackend,
    optimize: std.lang.Optimize,
    object_format: std.Target.ObjectFormat,
    arch: std.Target.Cpu.Arch,
    family: std.Target.Cpu.Arch.Family,
    abi: std.Target.Abi,
    os: std.Target.Os.Tag,
    endian: std.lang.Endian,
    stack_growth: std.Target.StackGrowth,
};

pub const Comparison = struct {
    namespace: @FieldType(names.Path, "start"),
    kind: union(enum) {
        boolean: bool,
        member: struct { field: Field, name: []const u8, unequal: bool },
    },

    fn boolean(namespace: @FieldType(names.Path, "start"), value: bool) Comparison {
        return .{ .namespace = namespace, .kind = .{ .boolean = value } };
    }

    /// The caller resolves the namespace and records dependencies. Only a
    /// proven builtin import gives the literal its enum type.
    pub fn resolve(c: Comparison, namespace: enum { builtin, other }) error{InvalidBackendMember}!?bool {
        if (namespace == .other) return null;
        return switch (c.kind) {
            .boolean => |value| value,
            .member => |m| switch (m.field) {
                inline else => |value| (try matches(value, m.name)) != m.unequal,
            },
        };
    }
};

fn matches(value: anytype, member: []const u8) !bool {
    return value == (std.meta.stringToEnum(@TypeOf(value), member) orelse return error.InvalidBackendMember);
}

fn pathIs(fields: []const []const u8, expected: []const []const u8) bool {
    if (fields.len != expected.len) return false;
    for (fields, expected) |a, b| if (!std.mem.eql(u8, a, b)) return false;
    return true;
}

fn platformField(fields: []const []const u8, platform: ?Platform) ?Field {
    if (pathIs(fields, &.{"output_mode"})) {
        const request = platform orelse return null;
        request.reads_output_mode.* = true;
        return .{ .output_mode = request.output_mode };
    }
    if (pathIs(fields, &.{"link_mode"})) {
        const request = platform orelse return null;
        if (request.link_libc and request.abi == .gnu) request.reads_output_mode.* = true;
        return .{ .link_mode = linkMode(request.abi, request.link_libc, request.output_mode) };
    }
    if (pathIs(fields, &.{"unwind_tables"})) return .{ .unwind_tables = .async };
    if (pathIs(fields, &.{"zig_backend"})) return .{ .zig_backend = .stage2_x86_64 };
    if (pathIs(fields, &.{"mode"}) or pathIs(fields, &.{"optimize"})) return .{ .optimize = .debug };
    if (pathIs(fields, &.{"object_format"}) or pathIs(fields, &.{ "target", "ofmt" })) return .{ .object_format = .default(os, arch) };
    const rest = if (fields.len > 0 and std.mem.eql(u8, fields[0], "target")) fields[1..] else fields;
    if (pathIs(rest, &.{"abi"})) return .{ .abi = (platform orelse return null).abi };
    if (pathIs(rest, &.{ "cpu", "arch" })) return .{ .arch = arch };
    if (pathIs(rest, &.{ "os", "tag" })) return .{ .os = os };
    return null;
}

// Include the deprecated 0.17 spellings (isRISCV, isAARCH64, etc.) too.
fn predicate(receiver: anytype, method: []const u8) ?bool {
    const T = @TypeOf(receiver);
    inline for (@typeInfo(T).@"enum".decl_names) |name| {
        if (comptime std.mem.startsWith(u8, name, "is") and @TypeOf(@field(T, name)) == fn (T) callconv(.@"inline") bool) {
            if (std.mem.eql(u8, name, method)) return @field(T, name)(receiver);
        }
    }
    return null;
}

pub const Query = struct {
    subject: Inst.Ref,
    kind: union(enum) { flag, method: []const u8, member: []const u8 },
    unequal: bool,

    /// The caller proved that the subject is the target CPU's arch field.
    pub fn cpuArch(q: Query) !?bool {
        return switch (q.kind) {
            .flag => null,
            .method => |method| predicate(arch, method),
            .member => |member| (try matches(arch, member)) != q.unequal,
        };
    }

    /// The caller can substitute a proven const alias for the subject.
    pub fn bind(q: Query, zir: *const Zir, platform: ?Platform) ?Comparison {
        if (q.kind == .flag) {
            var scratch: [1][]const u8 = undefined;
            const path = names.read(zir, q.subject, null, &scratch) catch return null;
            if (pathIs(path.fields, &.{"is_test"})) return Comparison.boolean(path.start, (platform orelse return null).is_test);
            if (pathIs(path.fields, &.{"single_threaded"})) return Comparison.boolean(path.start, (platform orelse return null).single_threaded);
            if (pathIs(path.fields, &.{"link_libc"})) return Comparison.boolean(path.start, (platform orelse return null).link_libc);
            if (pathIs(path.fields, &.{"position_independent_executable"})) return Comparison.boolean(path.start, (platform orelse return null).pie);
            if (pathIs(path.fields, &.{"position_independent_code"})) {
                const request = platform orelse return null;
                return Comparison.boolean(path.start, request.pie or (request.link_libc and request.abi == .gnu));
            }
            if (pathIs(path.fields, &.{"have_error_return_tracing"})) return Comparison.boolean(path.start, true);
            // Zig enables client requests for unstripped Debug on x86_64-linux
            // except for the ILP32 ABIs, independently of CPU extensions.
            if (pathIs(path.fields, &.{"valgrind_support"})) return Comparison.boolean(path.start, switch ((platform orelse return null).abi) {
                .gnux32, .muslx32, .x32 => false,
                else => true,
            });
            for ([_][]const u8{ "fuzz", "strip_debug_info", "omit_frame_pointer" }) |flag| {
                if (pathIs(path.fields, &.{flag})) return Comparison.boolean(path.start, false);
            }
            return null;
        }
        if (q.kind == .method and std.mem.eql(u8, q.kind.method, "isGnuLibC")) {
            var scratch: [1][]const u8 = undefined;
            const path = names.read(zir, q.subject, null, &scratch) catch return null;
            if (!pathIs(path.fields, &.{"target"})) return null;
            const machine = target((platform orelse return null).abi, &baseline);
            return Comparison.boolean(path.start, machine.isGnuLibC());
        }
        const operand = readEnum(zir, q.subject, platform) orelse return null;
        if (q.kind == .method) {
            const result = switch (operand.field) {
                .arch => predicate(arch, q.kind.method),
                .os => predicate(os, q.kind.method),
                .abi => |value| predicate(value, q.kind.method),
                .optimize => |mode| if (std.mem.eql(u8, q.kind.method, "runtimeSafety")) mode.runtimeSafety() else null,
                else => null,
            };
            return Comparison.boolean(operand.namespace, result orelse return null);
        }
        return .{ .namespace = operand.namespace, .kind = .{ .member = .{
            .field = operand.field,
            .name = q.kind.member,
            .unequal = q.unequal,
        } } };
    }
};

/// Read one comparison or predicate from successful AstGen output. Strings borrow zir.
/// Leave `!`, short-circuiting and all surrounding statements to Sema.branch.
/// Never peel blocks or calls to find a constant result.
pub fn query(zir: *const Zir, index: Inst.Index) ?Query {
    const inst = zir.instructions.get(@backingInt(index));
    if (inst.tag == .field_ptr_load) return .{ .subject = index.toRef(), .kind = .flag, .unequal = false };
    if (inst.tag == .field_call) {
        const call = zir.extraData(Inst.FieldCall, inst.data.pl_node.payload_index).data;
        if (call.flags.args_len != 0) return null;
        return .{ .subject = call.obj_ptr, .kind = .{ .method = zir.nullTerminatedString(call.field_name_start) }, .unequal = false };
    }
    if (inst.tag != .cmp_eq and inst.tag != .cmp_neq) return null;
    const bin = zir.extraData(Inst.Bin, inst.data.pl_node.payload_index).data;
    const lhs = zir.instructions.get(@backingInt(bin.lhs.toIndex() orelse return null));
    const rhs = zir.instructions.get(@backingInt(bin.rhs.toIndex() orelse return null));
    const ref, const literal = if (lhs.tag == .enum_literal) .{ bin.rhs, lhs } else .{ bin.lhs, rhs };
    if (literal.tag != .enum_literal) return null;
    return .{
        .subject = ref,
        .kind = .{ .member = literal.data.str_tok.get(zir.*) },
        .unequal = inst.tag == .cmp_neq,
    };
}

fn read(zir: *const Zir, index: Inst.Index, abi: std.Target.Abi) ?Comparison {
    var observed = false;
    return (query(zir, index) orelse return null).bind(zir, .{ .abi = abi, .is_test = false, .output_mode = .Exe, .reads_output_mode = &observed });
}

pub const Operand = struct { namespace: @FieldType(names.Path, "start"), field: Field };

/// The caller must establish that the namespace resolves to builtin.
pub fn readEnum(zir: *const Zir, ref: Inst.Ref, platform: ?Platform) ?Operand {
    const field = zir.instructions.get(@backingInt(ref.toIndex() orelse return null));
    var scratch: [3][]const u8 = undefined;
    const path = switch (field.tag) {
        .field_ptr_load, .field_ptr => names.read(zir, ref, null, &scratch) catch return null,
        .field_call => {
            const call = zir.extraData(Inst.FieldCall, field.data.pl_node.payload_index).data;
            if (call.flags.args_len != 0) return null;
            const receiver = names.read(zir, call.obj_ptr, null, &scratch) catch return null;
            const method = zir.nullTerminatedString(call.field_name_start);
            if (std.mem.eql(u8, method, "stackGrowth") and pathIs(receiver.fields, &.{"target"})) {
                const machine = target(if (platform) |request| request.abi else .none, &baseline);
                return .{ .namespace = receiver.start, .field = .{ .stack_growth = machine.stackGrowth() } };
            }
            if ((platformField(receiver.fields, platform) orelse return null) != .arch) return null;
            if (std.mem.eql(u8, method, "family")) return .{ .namespace = receiver.start, .field = .{ .family = arch.family() } };
            if (std.mem.eql(u8, method, "endian")) return .{ .namespace = receiver.start, .field = .{ .endian = arch.endian() } };
            return null;
        },
        else => return null,
    };
    return .{ .namespace = path.start, .field = platformField(path.fields, platform) orelse return null };
}

test "cached layouts can select invariant fields but not the ABI or output mode" {
    var zir = try lower(
        \\const a = @import("builtin").abi;
        \\const b = @import("builtin").target.abi;
        \\const c = @import("builtin").target.os.tag;
        \\const d = @import("builtin").output_mode;
    );
    defer zir.deinit(testing.allocator);
    for (0..2) |i| {
        const ref = initializer(&zir, i).toRef();
        try testing.expect(readEnum(&zir, ref, null) == null);
        for ([_]std.Target.Abi{ .gnu, .musl }) |abi| {
            var observed = false;
            try testing.expectEqual(abi, readEnum(&zir, ref, .{ .abi = abi, .is_test = false, .output_mode = .Exe, .reads_output_mode = &observed }).?.field.abi);
        }
    }
    try testing.expectEqual(.linux, readEnum(&zir, initializer(&zir, 2).toRef(), null).?.field.os);
    try testing.expect(readEnum(&zir, initializer(&zir, 3).toRef(), null) == null);
}

test "every named CompilerBackend member in both comparison directions" {
    var zir = try lower(
        \\const platform = @import("builtin");
        \\const a = platform.zig_backend == .stage2_x86_64;
        \\const b = .stage2_llvm != @import("builtin").zig_backend;
    );
    defer zir.deinit(testing.allocator);
    const eq = read(&zir, initializer(&zir, 1), .musl).?;
    const ne = read(&zir, initializer(&zir, 2), .musl).?;
    try testing.expectEqualStrings("platform", eq.namespace.decl);
    try testing.expectEqualStrings("builtin", ne.namespace.import);
    try testing.expectEqualStrings("stage2_x86_64", eq.kind.member.name);
    try testing.expectEqualStrings("stage2_llvm", ne.kind.member.name);
    for (@typeInfo(std.lang.CompilerBackend).@"enum".field_names) |name| {
        const expected = std.mem.eql(u8, name, "stage2_x86_64");
        for ([_]Comparison{ eq, ne }, [_]bool{ expected, !expected }) |comparison, result| {
            var c = comparison;
            c.kind.member.name = name;
            try testing.expectEqual(result, (try c.resolve(.builtin)).?);
            try testing.expect(try c.resolve(.other) == null);
        }
    }
}

test "platform fields and methods use their own Zig enum domains" {
    var zir = try lower(
        \\const b = @import("builtin");
        \\const a = .x86_64 == b.cpu.arch;
        \\const c = b.target.os.tag != .linux;
        \\const d = b.object_format == .coff;
        \\const e = @import("builtin").target.ofmt == .elf;
        \\const f = b.optimize == .debug;
        \\const g = b.mode == .safe;
        \\const h = b.target.cpu.arch.endian() == .little;
        \\const i = b.target.cpu.arch.isAARCH64();
        \\const j = b.cpu.arch.isRISCV();
        \\const k = b.cpu.arch.isX86();
        \\const l = b.os.tag.isDarwin();
        \\const m = b.cpu.arch == .linux;
    );
    defer zir.deinit(testing.allocator);
    const expected = [_]bool{ true, false, false, true, true, false, true, false, false, true, false };
    for (expected, 1..) |value, i| {
        const c = read(&zir, initializer(&zir, i), .musl).?;
        try testing.expectEqual(value, (try c.resolve(.builtin)).?);
        try testing.expect(try c.resolve(.other) == null);
    }
    const invalid = read(&zir, initializer(&zir, expected.len + 1), .musl).?;
    try testing.expectError(error.InvalidBackendMember, invalid.resolve(.builtin));
}

test "a declaration named builtin does not establish the type of the literal" {
    var zir = try lower(
        \\const builtin = struct { const zig_backend = enum { custom }.custom; };
        \\const a = builtin.zig_backend != .custom;
    );
    defer zir.deinit(testing.allocator);
    const c = read(&zir, initializer(&zir, 1), .musl).?;
    try testing.expectEqualStrings("builtin", c.namespace.decl);
    try testing.expect(try c.resolve(.other) == null);
    try testing.expectError(error.InvalidBackendMember, c.resolve(.builtin));
}

test "branch owns negation and short circuiting; computed operands are not imports or literals" {
    var zir = try lower(
        \\const b = @import("builtin");
        \\const a = !(b.zig_backend != .stage2_x86_64);
        \\const c = b.zig_backend == .stage2_arm and side.flag();
        \\const d = side.get().zig_backend == .stage2_arm;
        \\const e = b.zig_backend == blk: { side.run(); break :blk .stage2_arm; };
        \\const f = b.target.mode == .debug;
        \\const g = b.zig_backend < .stage2_arm;
        \\const h = b.zig_backend == 0;
        \\const i = b.zig_backend == b.zig_backend;
        \\const j = b.cpu.arch.isX86(side.run());
        \\const k = side.get().cpu.arch.isWasm();
        \\const l = b.os.tag.isX86();
        \\const m = b.target.cpu.arch.endian(side.run()) == .little;
        \\const n = b.@"cpu.arch" == .x86_64;
        \\const side = @import("side.zig");
    );
    defer zir.deinit(testing.allocator);
    for (1..zir.getStructDecl(.main_struct_inst).decls.len) |i| {
        try testing.expect(read(&zir, initializer(&zir, i), .musl) == null);
    }
    const negation = zir.instructions.get(@backingInt(initializer(&zir, 1)));
    try testing.expectEqual(.bool_not, negation.tag);
    const inner = read(&zir, negation.data.un_node.operand.toIndex().?, .musl).?;
    try testing.expectEqual(false, (try inner.resolve(.builtin)).?);
}

fn lower(source: [:0]const u8) !Zir {
    const gpa = testing.allocator;
    var tree = try frontend.Ast.parse(gpa, source, .{ .language = .zig_0_17 });
    defer tree.deinit(gpa);
    try testing.expectEqual(0, tree.errors.len);
    var zir = try frontend.AstGen.generate(gpa, tree);
    errdefer zir.deinit(gpa);
    try testing.expect(!zir.hasCompileErrors());
    return zir;
}

fn initializer(zir: *const Zir, i: usize) Inst.Index {
    const decl = zir.getStructDecl(.main_struct_inst).decls[i];
    const body = zir.getDeclaration(decl).value_body.?;
    return zir.instructions.items(.data)[@backingInt(body[body.len - 1])].@"break".operand.toIndex().?;
}
