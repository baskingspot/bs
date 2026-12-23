//! The import closure of the requested root, in discovery order. A file arena can be
//! shared by the committed revision and its one in-flight successor.

const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");

const atom_cache = @import("atom_cache");
const backend = @import("backend");
const builtin_source = @import("builtin_source");
const Diagnostic = @import("diagnostic").Diagnostic;
const error_flow = @import("error_flow");
const Ast = @import("frontend").Ast;
const Inst = @import("frontend").Zir.Inst;
const Zoir = @import("frontend").Zoir;
const import_path = @import("import_path");
const namespace = @import("local_namespace");
const names = @import("names");
const switch_cases = @import("switch_cases");
const Int = @import("types").Int;

const Enum = @import("Enum.zig");
const Program = @import("Program.zig");
const DiscoveryTables = @import("Sema.zig").DiscoveryTables;
const RecordProofs = @import("Sema.zig").RecordProofs;
const TypeCalls = @import("Sema.zig").TypeCalls;

pub const Source = @import("source").Source;

const Files = @This();
pub const Inputs = std.StringHashMapUnmanaged([:0]const u8);
pub const root = "root.zig";

/// Discovery queues paths in this same index. Only the observed prefix
/// has file pointers; binding starts once the queue is drained.
by_path: std.array_hash_map.String(*File),
retry: ?*Retry = null,
abi: std.Target.Abi,
linux_range: std.SemanticVersion.Range,
glibc: std.SemanticVersion,
active_selector: ?*Selector,
cpu: *const std.Target.Cpu,
is_test: bool,
single_threaded: bool = false,
link_libc: bool = false,
pie: bool = false,
/// Snapshot-owned names of modules whose mode differs from the root's.
thread_overrides: std.array_hash_map.String(void) = .empty,
/// Snapshot-owned source, indexed by the importing module's single_threaded flag.
builtin_text: [2]?[:0]const u8 = @splat(null),
output_mode: std.lang.OutputMode,
reads_output_mode: bool = false,
observations: Observations = .{},
observed: usize,
/// Module index, or null for the implicit std module.
owners: std.array_hash_map.String(?usize),
parsed: usize,
root_module: []const u8,
/// Borrowed only during discovery.
modules: import_path.Modules,
overlap: ?struct { main: []const u8, standard: []const u8 } = null,
/// Snapshot-owned, indexed by logical path independently of source parsing.
embeds: Inputs,
/// Like by_path, only the observed prefix is initialized. ZON contributes
/// values, never Zig namespaces, exports or tests.
zon: std.array_hash_map.String(Zoir),
zon_observed: usize,
missing: ?Need,
candidates: ?struct { batch: *Candidates, gpa: Allocator, arena: Allocator } = null,
codes: error_flow.Codes,
coded_files: usize,
factory_pointees: std.AutoHashMapUnmanaged(FactoryKey, *const Inst.Data),
self_pointees: std.StringHashMapUnmanaged(*const Inst.Data) = .empty,
discovery: ?struct {
    arena: Allocator,
    type_calls: TypeCalls = .empty,
    record_proofs: RecordProofs = .{},
    tables: DiscoveryTables = .{},
    literal_tables: std.AutoHashMapUnmanaged(struct { *const Program, Inst.Index }, []const u8) = .empty,
    missing_module: ?struct { file: *const File, literal: []const u8 } = null,
    frame_errors: std.StringHashMapUnmanaged(FrameErrors) = .empty,
    enum_bodies: std.AutoHashMapUnmanaged(struct { *const File, Inst.Index, usize }, struct {
        observations: Observations,
        value: union(enum) { backing: Int, tag: Int.Literal },
        branches: u32,
        reached: []const Namespace,
    }) = .empty,
    bindings: std.StringHashMapUnmanaged(*const Binding) = .empty,
    arms: std.AutoHashMapUnmanaged(struct { *const Program, Inst.Index }, struct {
        observations: Observations,
        body: []const Inst.Index,
        reached: []const Namespace,
    }) = .empty,
} = null,

/// A null set is open. Its callers read each error's identity instead.
pub const FrameErrors = struct { set: ?Program.ErrorSet, observations: Observations };

pub const Observations = struct {
    root: bool = false,
    sibling: bool = false,
    // Keep the edge on every reader, even if another body filled the memo.
    values: u64 = 0,
    /// Immutable discovery slices shared with memos. Names borrow std ZIR or saved transcripts.
    membership: ?[]const Membership = null,
    error_codes: bool = false,

    const Membership = atom_cache.Membership;
    // The Debug startup and reporting paths together ask about more than
    // eight root declarations. Bound the merge scratch, not the number of calls.
    pub const limit = 16;

    // A memo must record even reads already made by its first caller.
    pub fn take(o: *Observations) Observations {
        const outer = o.*;
        o.* = .{};
        return outer;
    }

    fn combine(arena: Allocator, a: []const Membership, b: []const Membership) ?[]const Membership {
        const longer, const shorter = if (a.len >= b.len) .{ a, b } else .{ b, a };
        var buf: [limit]Membership = undefined;
        var n = longer.len;
        for (shorter) |read| {
            for (longer) |prior| {
                if (!std.mem.eql(u8, read.name, prior.name)) continue;
                if (read.present != prior.present) return null;
                break;
            } else {
                if (n == limit) return null;
                buf[n] = read;
                n += 1;
            }
        }
        if (n == longer.len) return longer;
        @memcpy(buf[0..longer.len], longer);
        return arena.dupe(Membership, buf[0..n]) catch null;
    }

    /// Check only the root dependency. The caller validates the other inputs.
    pub fn validRoot(o: Observations, files: *const Files) bool {
        if (o.root) return false;
        const reads = o.membership orelse return true;
        if (reads.len == 0 or reads.len > limit or files.is_test or files.observed == 0) return false;
        const p = &files.by_path.values()[0].program;
        for (reads) |read| {
            const present = names.hasDecl(&p.zir, &p.decls, .main_struct_inst, read.name) catch return false;
            if (present != read.present) return false;
        }
        return true;
    }
};

pub fn mergeObservations(files: *Files, other: Observations) void {
    const o = &files.observations;
    o.sibling = o.sibling or other.sibling;
    o.error_codes = o.error_codes or other.error_codes;
    o.values |= other.values;
    if (o.root or other.root) {
        o.root = true;
        o.membership = null;
    } else if (other.membership) |incoming| {
        if (o.membership) |prior| {
            o.membership = Observations.combine(files.discovery.?.arena, prior, incoming);
            o.root = o.membership == null;
        } else o.membership = incoming;
    }
}

/// Narrow only the isolated owner lookup after @hasDecl succeeds. A visit to
/// file zero alone is insufficient: root.Self could currently be @This().
pub fn rootMembership(files: *Files, p: *const Program, scope: ?names.Container, ref: Inst.Ref, visits: []const Namespace, name: []const u8, present: bool) void {
    if (!files.observations.root or files.is_test or import_path.stdRelative(p.file_path) == null) return;
    if (visits.len != 1 or visits[0].file != 0 or visits[0].container != .main_struct_inst) return;
    // No field selectors, including @This().name. After the first file
    // binding the remaining aliases all resolve at file scope.
    const path = names.read(&p.zir, ref, null, &.{}) catch return;
    switch (path.start) {
        .import => |literal| if (!std.mem.eql(u8, literal, "root")) return,
        .decl => |alias| {
            if (scope != null and (names.lookup(&p.zir, &p.decls, scope, alias) catch return) != .file) return;
            if (!p.isImport(alias, "root")) return;
        },
    }
    const cache = files.discovery orelse return;
    const reads = cache.arena.alloc(Observations.Membership, 1) catch return;
    reads[0] = .{ .name = name, .present = present };
    files.observations.root = false;
    files.observations.membership = reads;
}

const FactoryKey = struct { *const Inst.Data, ?*const File, Inst.Ref };

// Builtin refs are global; instruction refs are file-local.
fn factoryKey(factory: *const Inst.Data, arg: MemberType) FactoryKey {
    return .{ factory, if (arg.ref.toIndex() != null) arg.file else null, arg.ref };
}

pub fn identifiesFactoryPointee(files: *const Files, identity: *const Inst.Data, factory: *const Inst.Data, arg: MemberType) bool {
    return files.factory_pointees.get(factoryKey(factory, arg)) == identity;
}

/// Intern an incomplete identity in the snapshot, never in either file's
/// reusable arena.
pub fn factoryPointee(files: *Files, arena: Allocator, factory: *const Inst.Data, arg: MemberType) !Program.Element {
    const key = factoryKey(factory, arg);
    if (files.factory_pointees.get(key)) |id| return .{ .incomplete = id };
    const id = try arena.create(Inst.Data);
    id.* = factory.*;
    try files.factory_pointees.put(arena, key, id);
    return .{ .incomplete = id };
}

pub fn errorCodes(files: *Files, arena: Allocator) !*const error_flow.Codes {
    // A folded query can depend on the entire table. Restart this body
    // if a later import could add names that the query has not seen.
    files.candidates = null;
    files.observations.error_codes = true;
    return files.relocationCodes(arena);
}

/// Relocations retain names, so assigning offsets observes no integer in
/// the body. Append lazy imports in order so earlier codes never move.
pub fn relocationCodes(files: *Files, arena: Allocator) !*const error_flow.Codes {
    for (files.by_path.values()[files.coded_files..files.observed]) |file| {
        try addErrorCodes(&files.codes, arena, file);
    }
    files.coded_files = files.observed;
    return &files.codes;
}

pub fn addErrorCodes(codes: *error_flow.Codes, arena: Allocator, file: *const File) !void {
    const p = &file.program;
    // Partial ZIR is safe to follow from declarations, not to scan.
    if (p.zir.hasCompileErrors()) return error.UnsupportedExpression;
    for (p.zir.instructions.items(.tag), 0..) |tag, index| {
        const i: Inst.Index = @fromBackingInt(@as(u32, @intCast(index)));
        switch (tag) {
            .error_value, .ret_err_value => try codes.add(arena, p.data(i).str_tok.get(p.zir)),
            .error_set_decl => for ((try Program.ErrorSet.literal(p, i)).members) |name| try codes.add(arena, name),
            .switch_block, .switch_block_ref, .switch_block_err_union => {
                // A switch label can be the only occurrence of an error.
                // ZIR embeds it in the prong instead of emitting error_value.
                var cases = p.zir.getSwitchBlock(i).iterateCases();
                while (cases.next()) |case| for (case.item_infos) |item| {
                    if (item.kind == .error_value) try codes.add(arena, p.zir.nullTerminatedString(item.unwrap().error_value));
                };
            },
            inline .field_ptr_load, .field_ptr_named_load => |kind| {
                // anyerror.X and @field(anyerror, "X") can introduce
                // a name without a corresponding error set declaration.
                const Field = if (kind == .field_ptr_load) Inst.Field else Inst.FieldNamed;
                const field = p.zir.extraData(Field, p.data(i).pl_node.payload_index).data;
                const lhs = field.lhs.toIndex() orelse continue;
                if (p.tag(lhs) != .ref or p.data(lhs).un_tok.operand != .anyerror_type) continue;
                if (kind == .field_ptr_load) {
                    try codes.add(arena, p.zir.nullTerminatedString(field.field_name_start));
                } else {
                    const named = p.namedField(i) catch continue;
                    if (p.tag(named.name) == .str) try codes.add(arena, p.data(named.name).str.get(p.zir));
                }
            },
            else => {},
        }
    }
}

pub const Need = struct {
    path: []const u8,
    kind: enum { source, bytes },
    embed_site: ?struct { file: *const File, span: Ast.Span, literal: []const u8 } = null,
};

pub fn sameTarget(files: *const Files, other: *const Files) bool {
    if (files.single_threaded != other.single_threaded or files.thread_overrides.count() != other.thread_overrides.count()) return false;
    for (files.thread_overrides.keys()) |name| if (!other.thread_overrides.contains(name)) return false;
    return files.abi == other.abi and files.cpu == other.cpu and files.is_test == other.is_test and files.pie == other.pie and
        files.link_libc == other.link_libc and files.glibc.order(other.glibc) == .eq and
        files.linux_range.min.order(other.linux_range.min) == .eq and files.linux_range.max.order(other.linux_range.max) == .eq;
}

const default_linux = std.Target.Os.Tag.linux.defaultVersionRange(.x86_64, .default(.x86_64, .linux)).version_range.linux;

pub const empty: Files = .{
    .by_path = .empty,
    .abi = .default(.x86_64, .linux),
    .linux_range = default_linux.range,
    .glibc = default_linux.glibc,
    .active_selector = null,
    .cpu = &backend.baseline,
    .is_test = false,
    .output_mode = .Exe,
    .observed = 0,
    .owners = .empty,
    .parsed = 0,
    .root_module = "root",
    .modules = .empty,
    .embeds = .empty,
    .zon = .empty,
    .zon_observed = 0,
    .missing = null,
    .codes = .empty,
    .coded_files = 0,
    .factory_pointees = .empty,
};

pub const Input = union(enum) { bytes: [:0]const u8, syntax: *const Program.Syntax };

pub const File = struct {
    arena: std.heap.ArenaAllocator,
    path: []const u8,
    program: Program,
    // A reused importer can outlive any of its targets. Cache paths, never files.
    imports: std.array_hash_map.String([]const u8),
    named: import_path.Deps,
    symbols: []const []const u8,
    export_count: usize,

    pub fn declaration(file: *const File, index: usize) Decl {
        return .init(file, file.program.decls.values()[index], file.symbols[index]);
    }

    pub fn typePrefix(file: *const File, arena: Allocator) ![]const u8 {
        const path = import_path.packageRelative(file.path);
        const prefix = path[0 .. path.len - Io.Dir.path.extension(path).len];
        if (std.mem.findScalar(u8, prefix, '/') == null) return prefix;
        const dotted = try arena.dupe(u8, prefix);
        for (dotted) |*c| {
            if (c.* == '/') c.* = '.';
        }
        return dotted;
    }

    pub fn recordTypeArgument(file: *const File, name: []const u8) !?Program.Argument.RecordType {
        const record = try file.program.argumentRecord(name) orelse return file.program.local_records.nested.get(name);
        const index = file.program.decls.getIndex(record.name) orelse return null;
        return .{ .record = record, .symbol = file.symbols[index] };
    }

    fn destroy(file: *File) void {
        const arena = file.arena;
        file.program.deinit();
        arena.deinit();
    }

    fn sameImports(file: *const File, modules: *const import_path.Modules) bool {
        if (modules.count() == 0) return file.named.count() == 0;
        for (file.program.imports) |literal| {
            const cached = file.named.get(literal);
            if (import_path.lookup(modules, file.path, literal)) |target| {
                if (!std.mem.eql(u8, cached orelse return false, target)) return false;
            } else if (cached != null) return false;
        }
        return true;
    }

    fn parse(gpa: Allocator, path: []const u8, input: Input, files: *const Files, failure: Program.Diagnostics) !*File {
        const modules = &files.modules;
        var arena = std.heap.ArenaAllocator.init(gpa);
        const file = arena.allocator().create(File) catch |err| {
            arena.deinit();
            return err;
        };
        // Lazy record lookups retain this allocator, so give it a stable address.
        file.arena = arena;
        errdefer file.arena.deinit();
        const a = file.arena.allocator();
        file.path = try a.dupe(u8, path);
        file.program = switch (input) {
            .bytes => |source| try Program.parse(gpa, a, file.path, try a.dupeSentinel(u8, source, 0), failure),
            .syntax => |parsed| try Program.borrow(gpa, a, file.path, parsed, failure),
        };
        errdefer file.program.deinit();
        file.program.libc_abi = if (files.link_libc) files.abi else null;
        file.imports = .empty;
        file.named = .empty;
        try file.imports.ensureTotalCapacity(a, file.program.imports.len);
        for (file.program.imports) |literal| {
            if (specialModule(literal)) continue;
            if (import_path.lookup(modules, path, literal)) |target| {
                try file.named.put(a, literal, try a.dupe(u8, target));
                continue;
            }
            const resolved = import_path.resolve(a, path, literal) catch |err| {
                switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    // Only binding a named import requires the dependency to exist.
                    error.NamedModule => continue,
                    error.OutsidePackage, error.ForbiddenSeparator => {},
                }
                if (failure.first.* != null) return error.Lowering;
                if (err == error.ForbiddenSeparator) return error.UnsupportedImport;
                const span = file.program.importSite(literal);
                var d = Diagnostic.at(path, file.program.lines.location(span.main).?, .{ .lowering = "import of file outside module path" });
                d.span = .{ .start = span.start, .main = span.main, .end = span.end };
                failure.first.* = try d.clone(gpa);
                return error.UnsupportedImport;
            };
            file.imports.putAssumeCapacity(literal, resolved);
        }
        const decls = &file.program.decls;
        const symbols = try a.alloc([]const u8, decls.count());
        file.export_count = 0;
        for (symbols, decls.keys(), decls.values()) |*symbol, name, decl| {
            file.export_count += @intFromBool(decl.linkage == .@"export");
            symbol.* = if (decl.linkage == .normal) try a.print("{s}:{s}", .{ path, name }) else name;
        }
        file.symbols = symbols;
        return file;
    }
};

pub const Decl = struct {
    file: *const File,
    decl: Program.Decl,
    symbol: []const u8,
    enclosing: ?Enclosing,
    instance: []const Program.Argument,
    callback_entry: bool = false,

    const callback_prefix = ":callback:";

    // Every compatible prototype takes the same address. A direct call
    // still targets the ordinary entry with its compact local statuses.
    pub fn callbackEntry(d: Decl, arena: Allocator, sig: *const Program.Signature) !Decl {
        if (d.callback_entry or d.decl.linkage != .normal or !sig.sharedCallbackErrors()) return d;
        var entry = d;
        entry.symbol = try arena.print(callback_prefix ++ "{s}", .{d.symbol});
        entry.callback_entry = true;
        return entry;
    }

    // Both entries share the declaration's recursion and local storage.
    pub fn sourceDecl(d: Decl) Decl {
        if (!d.callback_entry) return d;
        var body = d;
        body.symbol = d.symbol[callback_prefix.len..];
        body.callback_entry = false;
        return body;
    }

    pub const Enclosing = Program.Enclosing;

    pub fn context(d: Decl, arena: Allocator) ?Program.Context {
        const e = d.enclosing orelse return null;
        return .{ .arena = arena, .factory = e.factory orelse return null };
    }

    pub fn lookup(d: *const Decl, name: []const u8) !names.Binding {
        const p = &d.file.program;
        return names.lookup(&p.zir, &p.decls, if (d.enclosing) |e| e.container() else null, name);
    }

    pub fn source(d: Decl) []const u8 {
        if (d.enclosing) |e| if (e.source) |body| return body;
        return d.file.program.tree.getNodeSource(d.decl.src_node);
    }

    pub fn init(file: *const File, decl: Program.Decl, symbol: []const u8) Decl {
        return .{ .file = file, .decl = decl, .symbol = symbol, .enclosing = null, .instance = &.{} };
    }

    pub fn instantiate(d: *Decl, arena: Allocator, args: []const Program.Argument) !void {
        var name: Io.Writer.Allocating = .init(arena);
        try name.writer.print(":generic:{d}:{s}", .{ d.symbol.len, d.symbol });
        for (args) |arg| switch (arg) {
            .fixed => try name.writer.writeByte('f'),
            .target_cpu => try name.writer.writeByte('P'),
            .source_location => |loc| try name.writer.print("@{d}:{d}:{d}:{s}{d}:{s}{d}:{s}", .{
                loc.line, loc.column, loc.module.len, loc.module, loc.file.len, loc.file, loc.fn_name.len, loc.fn_name,
            }),
            .void_value => try name.writer.writeByte('z'),
            .singleton => |kind| try name.writer.writeByte(if (kind == .null) 'n' else 'u'),
            .optional_bytes => |v| if (v) |bytes| try name.writer.print("?b{x}:", .{bytes}) else try name.writer.writeAll("?n"),
            .many_payload => |ptr| switch (ptr) {
                .literal => |str| try name.writer.print("?s{x}:", .{str}),
                .address => |addr| try name.writer.print("?p{x}:", .{addr}),
            },
            .null_enum => try name.writer.writeByte('N'),
            .inline_struct => |fields| {
                if (fields != .declared) return error.UnsupportedSignature;
                const dcl = fields.declared;
                try name.writer.print("D{d}:{s}:{d};", .{ dcl.file.path.len, dcl.file.path, @backingInt(dcl.inst) });
            },
            .inline_union => |u| try name.writer.print("U{d}:{s}:{d};", .{ u.file.path.len, u.file.path, @backingInt(u.index) }),
            .union_slice_type => |u| try name.writer.print("SU{d}:{d}:{d}:{s}:{d};", .{ @intFromBool(u.optional), if (u.alignment) |a| a.toByteUnits() else 0, u.file.path.len, u.file.path, @backingInt(u.index) }),
            .frozen_union => |u| try name.writer.print("R{d}:{s};", .{ u.symbol.len, u.symbol }),
            .frozen_prototype => |f| try name.writer.print("!F{d}:{s};", .{ f.symbol.len, f.symbol }),
            .factory_type => |e| try name.writer.print("U{d}:{s};", .{ e.prefix.len, e.prefix }),
            .inferred_error_void => |u| try name.writer.print("!{d}:{s}:{d};", .{ u.file.path.len, u.file.path, @backingInt(u.func) }),
            .explicit_error_void => |set| {
                try name.writer.writeAll("!e");
                try writeErrors(&name.writer, set);
            },
            .explicit_error_integer => |i| {
                try name.writer.print("!i{d};", .{@backingInt(i.payload)});
                try writeErrors(&name.writer, i.errors);
            },
            .explicit_error_record => |r| {
                try name.writer.print("!r{d}:{s}", .{ r.symbol.len, r.symbol });
                try writeErrors(&name.writer, r.elem.errors);
            },
            .union_arg => |outer| {
                var u = outer;
                while (true) {
                    try name.writer.print("J{d}:{s}", .{ u.member.len, u.member });
                    if (u.payload != .nested) break;
                    u = u.payload.nested.*;
                }
                switch (u.payload) {
                    .nested => unreachable,
                    .empty => try name.writer.writeByte('z'),
                    .enum_arg => |member| try name.writer.print("e{d}:{s}", .{ member.len, member }),
                    .scalar => |v| try writeValue(&name.writer, v),
                    .string => |str| try name.writer.print("s{d}:{d}:{x}:", .{ str.start, str.len, str.base }),
                    .type_value => |ty| {
                        try name.writer.writeByte('T');
                        try writeType(&name.writer, ty);
                    },
                }
            },
            .inline_enum => |e| try writeEnum(&name.writer, e),
            .inline_callback_type => |cb| {
                const symbol = cb.symbol orelse return error.UnsupportedSignature;
                try name.writer.print("Cb{d}:{s}", .{ symbol.len, symbol });
            },
            .inline_tuple, .inline_local, .inline_error, .inline_mask, .inline_optional, .inline_vector => unreachable,
            .enum_arg => |member| try name.writer.print("e{d}:{s}", .{ member.len, member }),
            .unnamed_enum => |n| try name.writer.print("e#{d};", .{n}),
            .captured_enum => |t| if (t.unnamed) |n|
                try name.writer.print("E{d}:{s}#{d};", .{ t.owner.len, t.owner, n })
            else
                try name.writer.print("E{d}:{s}{d}:{s}", .{ t.owner.len, t.owner, t.member.len, t.member }),
            .frozen_records => |r| {
                try name.writer.print("Q{d}:{s}{d}:{x}:", .{ r.ty.symbol.len, r.ty.symbol, r.len, r.table.bytes });
                for (r.table.slots) |slot| switch (slot.target) {
                    .interior => |offset| try name.writer.print("{d}:{d}:{d};", .{ slot.offset, offset, @intFromBool(slot.string_descriptor) }),
                    .evaluated => |symbol| try name.writer.print("{d}:F{d}:{s};", .{ slot.offset, symbol.len, symbol }),
                    .callback, .named, .data, .sibling => return error.UnsupportedSignature,
                };
                try name.writer.writeByte(']');
            },
            .function => |key| try writeCallback(&name.writer, key),
            .function_proto => |proto| try name.writer.print("Fp{d}:{s}:{d};", .{ proto.file.path.len, proto.file.path, @backingInt(proto.block) }),
            .function_table => |fields| {
                try name.writer.print("K{d}:", .{fields.len});
                for (fields) |field| {
                    try name.writer.print("{d}:{s}", .{ field.name.len, field.name });
                    try writeCallback(&name.writer, field.key);
                }
            },
            .tuple => |fields| {
                try name.writer.writeByte('(');
                for (fields) |field| switch (field) {
                    .void_value => try name.writer.writeByte('z'),
                    .literal => |n| try name.writer.print("l{d}", .{n}),
                    .constant => |v| {
                        try name.writer.writeByte('=');
                        try writeType(&name.writer, v.ty);
                        try name.writer.print(":{d};", .{v.bits});
                    },
                    .runtime => |ty| try writeScalar(&name.writer, ty),
                    .captured_error => |set| {
                        try name.writer.writeByte('E');
                        try writeErrors(&name.writer, set);
                    },
                    .indirect => |ty| try writeType(&name.writer, ty),
                    .slice => |slice| try writeType(&name.writer, .{ .pointer = slice }),
                    .array_ptr => |array| try writeArray(&name.writer, array),
                };
                try name.writer.writeByte(')');
            },
            .type_arg => |ty| try writeType(&name.writer, ty),
            .record_type => |ty| try name.writer.print("C{d}:{s}", .{ ty.symbol.len, ty.symbol }),
            .type_address => |ty| try name.writer.print("&C{d}:{s}", .{ ty.symbol.len, ty.symbol }),
            .literal => |n| try name.writer.print("l{d}", .{n}),
            .float_literal => |bits| try name.writer.print("F{x:0>32}", .{bits}),
            .extended_float => |v| try name.writer.print("vr{s}:{d}", .{ @tagName(v.ref()), v.bits() }),
            .wide_int => |v| try name.writer.print("w{d}:{d}", .{ @backingInt(v.ty), v.number }),
            inline .vector_arg, .partial_vector => |v, tag| {
                try name.writer.writeByte('[');
                try writeType(&name.writer, .{ .vector = v.ty });
                for (v.lanes) |lane| {
                    const number = if (tag == .vector_arg) lane else lane orelse {
                        try name.writer.writeAll("?;");
                        continue;
                    };
                    switch (number) {
                        .small => |n| try name.writer.print("{d};", .{n}),
                        .spill => |n| try n.writeKey(&name.writer),
                    }
                }
                try name.writer.writeByte(']');
            },
            .spill => |v| {
                if (v.ty) |ty| try name.writer.print("W{d}:", .{@backingInt(ty)}) else try name.writer.writeByte('L');
                try v.number.writeKey(&name.writer);
            },
            .string => |str| try name.writer.print("{s}{d}:{d}:{x}:", .{ switch (str.captured_slice) {
                .none => "s",
                .plain => "sp",
                .sentinel => "sz",
            }, str.start, str.len, str.base }),
            .record_slice => |r| try name.writer.print("R{d}:{s}{d}:{s}{d}:", .{ r.ty.symbol.len, r.ty.symbol, r.symbol.len, r.symbol, r.len }),
            .tuple_layout => |tuple| {
                try name.writer.print("T{d}:{d};", .{ tuple.layout.size, tuple.layout.alignment });
                if (tuple.record) |record| for (record.tuple_schema.?) |field| {
                    if (field.ty == .tuple_pointer) {
                        const ptr = field.ty.tuple_pointer;
                        try name.writer.print("*{d}:{d}:{d}:{s}:{d}", .{ @intFromBool(ptr.mutable), if (ptr.alignment) |a| a.toByteUnits() else 0, ptr.file.len, ptr.file, @backingInt(ptr.inst) });
                        if (ptr.specialization) |r| try name.writer.print(":{d}:{s}", .{ r.symbol.len, r.symbol });
                    } else if (field.ty == .tuple_optional_record) {
                        const r = field.ty.tuple_optional_record;
                        if (!r.fileOwned() or r.reified != null) return error.UnsupportedSignature;
                        try name.writer.print("?R{d}:{s}:{d}", .{ r.file.len, r.file, @backingInt(r.inst) });
                    } else try writeTupleField(&name.writer, field.ty);
                    if (field.fixed) |fixed| {
                        if (fixed == .spill) {
                            try name.writer.writeAll("=L");
                            try fixed.spill.writeKey(&name.writer);
                        } else try name.writer.print("={d}", .{fixed.bits});
                    }
                    try name.writer.writeByte(';');
                };
            },
            inline .array_arg, .vector_array_arg => |a, tag| {
                try writeType(&name.writer, if (tag == .array_arg) .{ .array = .{ .ty = a.ty, .sentinel = null } } else .{ .vector_array = a.ty });
                try name.writer.print("={x}:", .{a.bytes});
            },
            .enum_table => |a| try name.writer.print("e{d}:{d}:{x}:", .{ a.param, a.len, a.bytes }),
            .options => |options| {
                try name.writer.writeByte('{');
                for (options.fields) |field| {
                    try name.writer.print("{d}:{s}=", .{ field.name.len, field.name });
                    switch (field.value) {
                        .declared => |dcl| try name.writer.print("D{d}:{s}:{d};", .{ dcl.file.path.len, dcl.file.path, @backingInt(dcl.inst) }),
                        .factory_type => |e| try name.writer.print("U{d}:{s};", .{ e.prefix.len, e.prefix }),
                        .null_type => try name.writer.writeAll("?T"),
                        .boolean => |v| try name.writer.writeByte(if (v) 't' else 'f'),
                        .literal => |v| switch (v) {
                            .small => |n| try name.writer.print("L{d};", .{n}),
                            .spill => |n| try n.writeKey(&name.writer),
                        },
                        .integer => |v| try name.writer.print("i{d}:{d};", .{ @backingInt(v.ty), v.number }),
                        .tag => |t| try name.writer.print("e{d}:{s}{d}:{s}{d}:{s}", .{ t.file.len, t.file, t.owner.len, t.owner, t.member.len, t.member }),
                        .optional_tag => |t| try name.writer.print("?e{d}:{s}{d}:{s}={?d};", .{ t.file.len, t.file, t.owner.len, t.owner, t.bits }),
                        .bytes => |v| try name.writer.print("b{x}:", .{v}),
                        .byte_array => |v| try name.writer.print("a{x}:", .{v}),
                        .optional_bytes => |v| if (v) |bytes| try name.writer.print("s{x}:", .{bytes}) else try name.writer.writeByte('n'),
                    }
                }
                try name.writer.writeByte('}');
            },
            .value_arg => |v| try writeValue(&name.writer, v),
            .undef_arg => |ty| {
                try name.writer.writeByte('U');
                try writeType(&name.writer, ty);
            },
            .inferred => |ty| try writeScalar(&name.writer, ty),
            .inferred_extended => |ref| try name.writer.print("e{s}", .{@tagName(ref)}),
            .inferred_vector => |v| {
                try name.writer.writeByte('v');
                try writeType(&name.writer, .{ .vector = v });
            },
            .inferred_array => |array| try writeArray(&name.writer, array),
            .inferred_union => |u| {
                if (u.passing != .value) try name.writer.print("P{s}:{d}:", .{ @tagName(u.passing), if (u.alignment) |a| a.toByteUnits() else 0 });
                try name.writer.print("U{d}:{s}:{d};", .{ u.file.path.len, u.file.path, @backingInt(u.index) });
            },
            .inferred_record, .record_pointer_type => |r| try name.writer.print("{s}R{s}{s}{s}:{d}:{d}:{s}", .{ if (arg == .record_pointer_type) "T" else "", if (r.optional) "?" else "", if (r.slice_rows) "[]" else "", @tagName(r.passing), if (r.alignment) |a| a.toByteUnits() else 0, r.ty.symbol.len, r.ty.symbol }),
            .inferred_pointer => |ptr| try writeType(&name.writer, .{ .pointer = ptr }),
            .inferred_single => |ptr| try writeType(&name.writer, ptr.typeValue()),
            .inferred_packed_pointer => |ptr| try name.writer.print("B{d}:{d}:{d}:{d}:{d};", .{ @backingInt(ptr.carrier), @intFromBool(ptr.in_host), ptr.offset, @backingInt(ptr.child), if (ptr.alignment) |a| a.toByteUnits() else 0 }),
        };
        d.symbol = try name.toOwnedSlice();
        d.instance = args;
    }

    fn writeCallback(writer: *Io.Writer, key: *const Program.Argument.Callback) !void {
        if (key.view) |view| {
            try writer.writeByte('[');
            for (view.params) |param| if (param) |ty| try writeType(writer, ty) else try writer.writeByte('_');
            try writer.writeByte(']');
            if (view.errors) |set| {
                try writer.writeByte('!');
                if (set.members) |members| {
                    for (members) |member| try writer.print("{d}:{s}", .{ member.len, member });
                } else try writer.writeByte('*');
            }
            if (view.result) |ty| try writeType(writer, ty) else try writer.writeByte('_');
        }
        if (key.local) |e| try writer.print("L{d}:{s}", .{ e.prefix.len, e.prefix });
        if (key.factory_args) |bindings| try writer.print("G{d}:", .{bindings.len}) else try writer.writeByte('F');
        try writer.print("{d}:{s}{d}:{s}", .{ key.file.len, key.file, key.name.len, key.name });
        for (key.factory_args orelse &.{}) |binding| switch (binding) {
            .type_arg => |ty| try writeType(writer, ty),
            .inline_enum => |e| try writeEnum(writer, e),
            .enum_arg => |member| try writer.print("e{d}:{s}", .{ member.len, member }),
            .string => |str| try writer.print("s{d}:{d}:{x}:", .{ str.start, str.len, str.base }),
            .value_arg => |v| try writeValue(writer, v),
            else => unreachable,
        };
    }

    fn writeValue(writer: *Io.Writer, value: Program.ScalarArgument) !void {
        if (value.ty == .void_value) return error.UnsupportedSignature;
        try writer.writeByte('v');
        try writeScalar(writer, value.ty);
        switch (value.value) {
            .undef => try writer.writeAll(":undef"),
            .null_value => try writer.writeAll(":null"),
            .bits => |bits| try writer.print(":{d}", .{bits}),
        }
    }

    fn writeArray(writer: *Io.Writer, array: Program.ArrayInfo) !void {
        try writer.print("A{d}:{d}:{?d}:{d}:{d}:", .{ @backingInt(array.mode), array.ty.len, array.sentinel, if (array.alignment) |a| a.toByteUnits() else 0, @intFromBool(array.allow_zero) });
        try writeScalar(writer, array.ty.elem);
    }

    fn writeTupleField(writer: *Io.Writer, ty: Program.TypeValue) !void {
        switch (ty) {
            .tuple_record => |r| try writer.print("R{d}:{s}:{d}", .{ r.file.len, r.file, @backingInt(r.inst) }),
            .tuple_enum => |e| try writer.print("E{d}:{s}:{d}", .{ e.key.file.path.len, e.key.file.path, @backingInt(e.key.index) }),
            .tuple_error_set => |set| {
                const members = set.members orelse return error.UnsupportedSignature;
                try writer.print("Err{d}:", .{members.len});
                for (members) |member| try writer.print("{d}:{s}", .{ member.len, member });
            },
            .tuple_callback => |cb| {
                const symbol = cb.symbol orelse return error.UnsupportedSignature;
                try writer.print("Fn{d}:{s}", .{ symbol.len, symbol });
            },
            else => try writeType(writer, ty),
        }
    }

    pub fn tupleArgument(arena: Allocator, record: *const Program.Record, fields: []const Program.TupleField) !Program.Argument.RecordType {
        var name: Io.Writer.Allocating = .init(arena);
        try name.writer.writeAll(":tuple:");
        for (fields) |field| {
            try writeTupleField(&name.writer, field.ty);
            try name.writer.writeByte(';');
        }
        return .{ .record = record, .symbol = try name.toOwnedSlice() };
    }

    pub fn reifiedArgument(arena: Allocator, info: *const Program.StructFields.Reified) !Program.Argument.RecordType {
        if (info.storage != .record) return error.UnsupportedSignature;
        const site = info.site;
        var name: Io.Writer.Allocating = .init(arena);
        try name.writer.print(":reified:{d}:{s}:{d}:", .{ site.file.path.len, site.file.path, @backingInt(site.inst) });
        for (info.fields) |field| {
            try name.writer.print("{d}:{s}=", .{ field.name.len, field.name });
            if (field.alignment) |a| try name.writer.print("a{d}:", .{a.toByteUnits()});
            if (field.ty == .slice or field.ty == .optional_slice) {
                const ptr = if (field.ty == .slice) field.ty.slice else field.ty.optional_slice;
                if (ptr.size != .slice or ptr.attrs.is_volatile or ptr.attrs.allow_zero or ptr.sentinel != null) return error.UnsupportedSignature;
                try name.writer.print("L{d}{d}:{d}:", .{ @intFromBool(field.ty == .optional_slice), @intFromBool(ptr.attrs.is_const), if (ptr.attrs.alignment) |a| a.toByteUnits() else 0 });
                try writeType(&name.writer, ptr.child);
            } else if (field.ty == .record) {
                // Without a factory, the declaration alone identifies the record.
                const r = field.ty.record;
                if (r.factory != null or r.kind == .tuple or r.reified != null) return error.UnsupportedSignature;
                try name.writer.print("R{d}:{s}:{d}", .{ r.file.len, r.file, @backingInt(r.inst) });
            } else if (field.ty != .scalar) return error.UnsupportedSignature else if (field.ty.scalar == .tuple_enum) {
                const key = field.ty.scalar.tuple_enum.key;
                if (key.capture != null or key.file.program.tag(key.index) != .extended or key.file.program.data(key.index).extended.opcode != .enum_decl) return error.UnsupportedSignature;
                try name.writer.print("E{d}:{s}:{d}", .{ key.file.path.len, key.file.path, @backingInt(key.index) });
            } else try writeType(&name.writer, field.ty.scalar);
            if (field.fixed) try name.writer.writeByte('C');
            if (field.default) |bits| try name.writer.print("={d}", .{bits});
            if (field.bytes_default) |bytes| try name.writer.print("B{x}", .{bytes});
            try name.writer.writeByte(';');
        }
        return .{ .record = info.storage.record, .symbol = try name.toOwnedSlice() };
    }

    fn writeAddress(writer: *Io.Writer, a: Program.Element.Address) !void {
        if (a.identity != null) return error.UnsupportedSignature;
        if (a.sequence != .vector) try writer.print("Q{d}:", .{@backingInt(a.sequence)});
        if (a.sentinel) |n| try writer.print("Z{d}:", .{n});
        try writer.print("A{d}:{d}:{d}:{?d}", .{ @backingInt(a.passing), @intFromBool(a.optional), a.layers, if (a.child) |int| @backingInt(int) else null });
        if (a.len != 0) try writer.print(":{d}", .{a.len});
    }

    // One declaration gives a type per captured argument.
    fn writeEnum(writer: *Io.Writer, e: *const Enum) !void {
        try writer.print("E{d}:{s}:{d};", .{ e.key.file.path.len, e.key.file.path, @backingInt(e.key.index) });
        if (e.key.capture) |capture| switch (capture) {
            .integer => |int| try writer.print("i{d};", .{@backingInt(int)}),
            .scope => |scope| try writer.print("s{d}:{s};", .{ scope.prefix.len, scope.prefix }),
        };
    }

    fn writeType(writer: *Io.Writer, ty: Program.TypeValue) !void {
        if (ty == .vector) try writer.print("V{d}:", .{ty.vector.len});
        switch (if (ty == .vector) ty.vector.lane.child() else ty) {
            .nested_struct, .tuple_enum, .tuple_error_set, .tuple_callback, .tuple_prototype, .tuple_record, .tuple_pointer, .enum_row, .packed_pointer, .many_address => return error.UnsupportedSignature,
            .tuple_optional_record => |r| {
                if (!r.fileOwned() or r.reified != null) return error.UnsupportedSignature;
                try writer.print("?R{d}:{s}:{d};", .{ r.file.len, r.file, @backingInt(r.inst) });
            },
            .record_array => |a| try writer.print("AR{d}:{d}:{s}:{d};", .{ a.len, a.file.len, a.file, @backingInt(a.inst) }),
            .optional_schema => |schema| {
                const zir = &schema.file.program.zir;
                const child = namespace.ownerIndex(zir, schema.child) orelse return error.UnsupportedSignature;
                if (schema.owner != null or namespace.captures(zir, child).len != 0) return error.UnsupportedSignature;
                const kind: u8 = if (namespace.structIndex(zir, schema.child) != null) 'S' else 'U';
                try writer.print("?{c}{d}:{s}:{d};", .{ kind, schema.file.path.len, schema.file.path, @backingInt(child) });
            },
            .ref => |ref| try writer.print("t{d}", .{@backingInt(ref)}),
            .small => |int| try writer.print("p{d}", .{@backingInt(int)}),
            .layout_int => |int| try writer.print("I{d}", .{@backingInt(int)}),
            .const_slice_table => |child| switch (child) {
                .nested => |int| try writer.print("SS{d};", .{@backingInt(int)}),
                .enumeration => |e| {
                    if (e.key.capture != null) return error.UnsupportedSignature;
                    try writer.print("SE{d}:{s}:{d};", .{ e.key.file.path.len, e.key.file.path, @backingInt(e.key.index) });
                },
                .packed_record => |r| try writer.print("SP{d}:{s}:{d};", .{ r.decl.file.path.len, r.decl.file.path, @backingInt(r.decl.inst) }),
                .incomplete => return error.UnsupportedSignature,
                .record => |r| {
                    if (r.factory != null) return error.UnsupportedSignature;
                    try writer.print("SR{d}:{s}:{d};", .{ r.file.len, r.file, @backingInt(r.inst) });
                },
                .union_storage => return error.UnsupportedSignature,
                .integer => unreachable,
            },
            .tuple_record_slice => |v| {
                const r = v.record;
                if (!r.fileOwned() or r.reified != null) return error.UnsupportedSignature;
                try writer.print("[{d}R{d}:{s}:{d};", .{ @intFromBool(v.mutable), r.file.len, r.file, @backingInt(r.inst) });
            },
            .array => |a| try writeArray(writer, .{ .ty = a.ty, .mode = .value, .sentinel = a.sentinel, .alignment = null, .allow_zero = false }),
            .array_pointer => |array| try writeArray(writer, array),
            .address_array => |a| {
                try writer.print("AP{d}:", .{a.len});
                try writeAddress(writer, a.elem);
            },
            .vector_array => |a| {
                try writer.print("AV{d}:{?d}:", .{ a.len, a.inner });
                try writeType(writer, .{ .vector = a.vector });
            },
            .single_pointer => |ptr| {
                try writer.print("S{d}{d}{d}{d}:{d}:", .{ @intFromBool(ptr.optional), @intFromBool(ptr.writable), @intFromBool(ptr.is_volatile), @intFromBool(ptr.allow_zero), if (ptr.alignment) |a| a.toByteUnits() else 0 });
                switch (ptr.child) {
                    .scalar => |child| try writeScalar(writer, child),
                    .vector => |child| try writeType(writer, .{ .vector = child.expand() }),
                    .array => |a| try writeType(writer, .{ .array = a }),
                    .pointer => |child| try writeType(writer, .{ .pointer = child }),
                    .address => |a| try writeAddress(writer, a),
                    .empty_tuple => try writer.writeAll("()"),
                    .declared => |d| try writer.print("D{d}:{s}:{d};", .{ d.file.path.len, d.file.path, @backingInt(d.inst) }),
                    .factory => |f| try writer.print("F{d}:{s};", .{ f.scope.prefix.len, f.scope.prefix }),
                    .incomplete => |identity| if (identity == null) try writer.writeAll("anyopaque") else return error.UnsupportedSignature,
                    .type_value => try writer.writeAll("type"),
                }
            },
            .pointer => |ptr| {
                try writer.print("P{d}:{d}:{d}", .{ @backingInt(ptr.passing()), if (ptr.attrs.alignment) |a| a.toByteUnits() else 0, @backingInt(ptr.child) });
                if (ptr.sentinel) |bits| try writer.print(":{d}", .{bits});
            },
            .optional => |payload| try writeScalar(writer, .{ .optional = payload }),
            .optional_many, .optional_slice => |ptr| {
                try writer.writeByte('O');
                try writeType(writer, .{ .pointer = ptr });
            },
            .optional_wide => |wide| {
                try writer.writeByte('O');
                try writeType(writer, wide.child());
            },
            .optional_comptime_int => try writer.writeByte('?'),
            .vector => unreachable,
        }
    }

    pub fn writeErrors(writer: *Io.Writer, set: Program.ErrorSet) !void {
        try writer.print("{d}:", .{set.members.len});
        for (set.members) |member| try writer.print("{d}:{s}", .{ member.len, member });
    }

    pub fn writeScalar(writer: *Io.Writer, ty: Program.Scalar) !void {
        if (ty == .optional and ty.optional == .zero_enum) return error.UnsupportedSignature;
        if (ty == .optional and ty.optional == .never) return writer.writeAll("On");
        if (ty == .optional and ty.optional == .void_value) return writer.writeAll("Ov");
        if (ty == .optional) try writer.writeByte('O');
        switch (if (ty == .optional) ty.optional.scalar() else ty) {
            .optional => unreachable,
            .optional_context => |writable| try writer.writeAll(if (writable) "Op" else "Oc"),
            .void_value => try writer.writeByte('v'),
            .float => |width| try writer.print("r{d}", .{@backingInt(width)}),
            .boolean => try writer.writeByte('b'),
            .integer => |int| try writer.print("i{d}", .{@backingInt(int)}),
        }
    }
};

/// The failing segment belongs to the call or an alias initializer. Count
/// fields to its right in that expression, before any alias expansion.
pub const Origin = struct {
    alias: ?Alias,
    trailing: usize,
    missing_builtin: ?[]const u8 = null,
    failed_decl: ?struct { file: *const File, index: usize } = null,

    pub const empty: Origin = .{ .alias = null, .trailing = 0 };
    const Alias = struct { file: *const File, node: Ast.Node.Index };

    // Only selectors written in the alias get its file's private access.
    fn user(origin: Origin, caller: *const File) *const File {
        return if (origin.alias) |a| a.file else caller;
    }

    fn path(alias: ?Alias, fields: []Origin) Origin {
        for (fields, 0..) |*field, i| field.* = .{ .alias = alias, .trailing = fields.len - i - 1 };
        return .{ .alias = alias, .trailing = fields.len };
    }
};

const Receiver = struct { initializer: Inst.Index, path: []const []const u8 };

pub const ScalarDecl = struct {
    file: *const File,
    decl: Program.Decl,
    index: ?usize,
    factory: ?*const Program.Factory = null,
    owner: ?Inst.Index = null,
    field: ?[]const u8 = null,
    receiver: ?Receiver = null,

    pub fn checkOptionalType(bound: ScalarDecl) !void {
        const p = &bound.file.program;
        const ty = bound.decl.type_body orelse return error.UnsupportedExpression;
        if (bound.decl.kind != .@"const" or bound.decl.linkage != .normal or ty.len != 2 or
            try p.result(ty) != ty[0].toRef() or p.tag(ty[0]) != .optional_type or p.data(ty[0]).un_node.operand != .type_type) return error.UnsupportedExpression;
    }

    pub fn intInfoOperand(bound: ScalarDecl) ?Inst.Ref {
        if (bound.decl.type_body != null or bound.decl.linkage != .normal) return null;
        const p = &bound.file.program;
        const ref = p.scalarBody(bound.decl.value_body orelse return null) catch return null;
        const i = ref.toIndex() orelse return null;
        if (p.tag(i) != .field_ptr_load) return null;
        const field = p.zir.extraData(Inst.Field, p.data(i).pl_node.payload_index).data;
        if (!std.mem.eql(u8, p.zir.nullTerminatedString(field.field_name_start), "int")) return null;
        return Program.generic.typeInfoOperand(p.zir, field);
    }

    pub fn isTypeId(bound: ScalarDecl) bool {
        const name = bound.file.program.decls.keys()[bound.index orelse return false];
        return std.mem.eql(u8, name, "TypeId") and std.mem.eql(u8, import_path.stdRelative(bound.file.path) orelse return false, "lang.zig");
    }

    // Match the compiler's nominal reflection type after resolving aliases.
    pub fn isTypeInfo(bound: ScalarDecl) bool {
        const path = import_path.stdRelative(bound.file.path) orelse return false;
        const qualified = @typeName(@TypeOf(@typeInfo(u8)));
        const dot = comptime std.mem.findScalar(u8, qualified, '.').?;
        if (!std.mem.eql(u8, path, qualified[0..dot] ++ ".zig")) return false;
        const p = &bound.file.program;
        const name = p.decls.keys()[bound.index orelse return false];
        if (!std.mem.eql(u8, name, qualified[dot + 1 ..])) return false;
        const value = p.result(bound.decl.value_body orelse return false) catch return false;
        const i = value.toIndex() orelse return false;
        return p.tag(i) == .extended and p.data(i).extended.opcode == .union_decl;
    }
};

const Function = struct {
    file: *const File,
    index: usize,
    member: ?struct { owner: Inst.Index, parent: ?Inst.Index = null, index: Inst.Index, nested: ?[]const u8 },
    factory_method: ?struct { factory: Program.Factory, name: []const u8 } = null,
    receiver: ?Receiver = null,
};

/// One step in evaluation order. Names borrow the current file's ZIR.
pub const Namespace = struct {
    file: usize,
    container: Inst.Index,
    parent: Inst.Index,
    name: ?[]const u8,
    test_scope: ?*const Decl.Enclosing = null,

    pub fn init(file: usize, container: Inst.Index, name: ?[]const u8) Namespace {
        return .{ .file = file, .container = container, .parent = .main_struct_inst, .name = name };
    }

    fn clone(ns: Namespace, arena: Allocator) !Namespace {
        var copy = ns;
        if (ns.name) |name| copy.name = try arena.dupe(u8, name);
        return copy;
    }

    pub fn saveVisits(arena: Allocator, visits: []const Namespace) ![]const Namespace {
        const copy = try arena.alloc(Namespace, visits.len);
        for (copy, visits) |*out, ns| out.* = try ns.clone(arena);
        return copy;
    }

    // Only a non-generic declaration identifies a type without its captures.
    pub fn identifies(ns: Namespace, files: *const Files, record: *const Program.Record) bool {
        return record.factory == null and record.inst == ns.container and std.mem.eql(u8, record.file, files.by_path.keys()[ns.file]);
    }
};

/// The ELF storage class is shared across modules. Keep threadlocal's
/// comptime address restrictions even when no runtime TLS is needed.
pub fn usesTls(files: *const Files, is_threadlocal: bool) bool {
    return is_threadlocal and (!files.single_threaded or files.thread_overrides.count() != 0);
}

pub fn platform(files: *Files) backend.Platform {
    return .{ .abi = files.abi, .is_test = files.is_test, .single_threaded = files.single_threaded, .link_libc = files.link_libc, .pie = files.pie, .output_mode = files.output_mode, .reads_output_mode = &files.reads_output_mode };
}

fn modulePlatform(files: *Files, importer: []const u8) backend.Platform {
    var target = files.platform();
    if (import_path.named(importer)) |n| {
        if (files.thread_overrides.contains(n.module)) target.single_threaded = !target.single_threaded;
    }
    return target;
}

pub fn platformComparison(files: *Files, p: *const Program, i: Inst.Index, aliases: ?*std.ArrayList(usize)) ?backend.Comparison {
    const target = files.modulePlatform(p.file_path);
    var query = backend.query(&p.zir, i) orelse {
        if (p.tag(i) != .cmp_eq and p.tag(i) != .cmp_neq) return null;
        const bin = p.zir.extraData(Inst.Bin, p.data(i).pl_node.payload_index).data;
        for ([_]Inst.Ref{ bin.lhs, bin.rhs }, [_]Inst.Ref{ bin.rhs, bin.lhs }) |member, subject| {
            var fields: [3][]const u8 = undefined;
            const path = names.read(&p.zir, member, null, &fields) catch continue;
            if (path.fields.len != 3 or !p.stdNamespace(path.start)) continue;
            if (!std.mem.eql(u8, fields[0], "lang") and !std.mem.eql(u8, fields[0], "builtin")) continue;
            if (!std.mem.eql(u8, fields[1], "Optimize") and !std.mem.eql(u8, fields[1], "OptimizeMode")) continue;
            const mode = std.meta.stringToEnum(std.lang.Optimize, fields[2]) orelse switch_cases.optimizeAlias(fields[2]) orelse return null;
            const operand = (p.platformOperand(target, subject, aliases) catch return null) orelse return null;
            if (operand.field != .optimize) return null;
            if (aliases) |list| if (path.start == .decl) list.appendBounded(p.decls.getIndex(path.start.decl).?) catch return null;
            return .{ .namespace = operand.namespace, .kind = .{ .boolean = (operand.field.optimize == mode) != (p.tag(i) == .cmp_neq) } };
        }
        return null;
    };
    query.subject = p.unalias(query.subject, aliases) catch return null;
    const comparison = query.bind(&p.zir, target) orelse return null;
    if (!p.builtinNamespace(comparison.namespace)) return null;
    return comparison;
}

const Selector = struct {
    scratch: Allocator,
    reached: *std.ArrayList(Namespace),
    remaining: usize = Program.alias_limit,
};

fn predicateDecl(files: *Files, comptime kind: enum { scalar, member_type }, p: *const Program, value: Inst.Ref, budget: *Selector) !if (kind == .scalar) ScalarDecl else MemberType {
    var fields: [names.max_fields][]const u8 = undefined;
    const path = try names.read(&p.zir, value, null, &fields);
    var origin: Origin = .empty;
    const file = files.by_path.get(p.file_path).?;
    return switch (kind) {
        .scalar => files.bind(.scalar, budget.scratch, file, path, budget.reached, &origin),
        .member_type => files.memberType(budget.scratch, file, null, path, budget.reached, &origin),
    };
}

/// Platform APIs can select a function or a void placeholder. Follow only
/// inferred, effect-free aliases. Other initializers need scalar evaluation.
pub fn voidPlaceholder(files: *Files, scratch: Allocator, start: ScalarDecl, reached: *std.ArrayList(Namespace)) !?bool {
    var bound = start;
    for (0..Program.alias_limit) |_| {
        const p = &bound.file.program;
        if (bound.receiver != null or bound.field != null or bound.factory != null) return null;
        if (p.isFunctionDecl(bound.decl)) return false;
        if (bound.decl.kind != .@"const" or bound.decl.linkage != .normal or bound.decl.type_body != null) return null;
        const body = try files.selectedBody(scratch, p, bound.decl.value_body orelse return null, reached);
        const ref = try p.scalarBody(body);
        if (ref == .void_value) return true;
        const i = ref.toIndex() orelse return null;
        if (p.tag(i) != .decl_val and p.tag(i) != .field_ptr_load) return null;
        var fields: [names.max_fields][]const u8 = undefined;
        const path = try names.read(&p.zir, ref, null, &fields);
        const scope: ?names.Container = if (bound.owner) |owner| .{ .owner = owner, .scope = .file } else null;
        var origin: Origin = .empty;
        bound = try files.bindScoped(.scalar, scratch, bound.file, scope, path, reached, &origin);
    }
    return error.NameTooDeep;
}

fn predicateType(files: *Files, p: *const Program, ref: Inst.Ref, budget: *Selector) !MemberType {
    const ty = if (ref.toIndex()) |i| switch (p.tag(i)) {
        .decl_val, .field_ptr_load, .import => try files.predicateDecl(.member_type, p, ref, budget),
        else => return error.UnsupportedExpression,
    } else MemberType.direct(files.by_path.get(p.file_path).?, ref);
    // Only primitive refs and nominal containers identify types without
    // structural comparison. Instruction indices are local to their file.
    if (@backingInt(ty.ref) > @backingInt(Inst.Ref.enum_literal_type) and namespace.containerIndex(&ty.file.program.zir, ty.ref) == null)
        return error.UnsupportedExpression;
    return ty;
}

pub fn predicate(files: *Files, scratch: Allocator, p: *const Program, operand: Inst.Ref, reached: *std.ArrayList(Namespace)) !bool {
    var budget: Selector = .{ .scratch = scratch, .reached = reached };
    return files.condition(p, operand, &budget) catch |err| switch (err) {
        error.UnsupportedSignature => error.UnsupportedExpression,
        else => err,
    };
}

// Binding a switch or condition can select another alias. Charge every
// nested predicate to the outer selection, including both sides of a cycle.
fn enterSelector(files: *Files, selector: *Selector) !*Selector {
    const budget = files.active_selector orelse selector;
    if (budget.remaining == 0) return error.NameTooDeep;
    budget.remaining -= 1;
    files.active_selector = budget;
    return budget;
}

fn condition(files: *Files, p: *const Program, operand: Inst.Ref, selector: *Selector) anyerror!bool {
    const previous = files.active_selector;
    const budget = try files.enterSelector(selector);
    defer files.active_selector = previous;
    const ref = try p.unalias(operand, null);
    if (ref == .bool_true or ref == .bool_false) return ref == .bool_true;
    const i = ref.toIndex() orelse return error.UnsupportedExpression;
    switch (p.tag(i)) {
        .has_decl => {
            const args = try p.memberArgs(i);
            const outer = files.observations.take();
            defer files.mergeObservations(outer);
            const start = budget.reached.items.len;
            const ty = try files.predicateDecl(.member_type, p, args.owner, budget);
            const owner = &ty.file.program;
            const container = namespace.containerIndex(&owner.zir, ty.ref) orelse return error.ExpectedNamespace;
            const name = args.literal orelse return error.UnsupportedExpression;
            const present = try names.hasDecl(&owner.zir, &owner.decls, container, name);
            files.rootMembership(p, null, args.owner, budget.reached.items[start..], name, present);
            return present;
        },
        .bool_not => return !try files.condition(p, p.data(i).un_node.operand, budget),
        .bool_br_and, .bool_br_or => |tag| {
            const branch = p.zir.extraData(Inst.BoolBr, p.data(i).pl_node.payload_index);
            const lhs = try files.condition(p, branch.data.lhs, budget);
            if (lhs != (tag == .bool_br_and)) return lhs;
            const rhs = p.zir.bodySlice(branch.end, branch.data.body_len);
            return files.condition(p, try p.scalarBody(rhs), budget);
        },
        .block, .block_inline, .switch_block => {
            const arm = try files.selectedArm(p, i, budget);
            const body = if (arm.len > 1 and p.tag(arm[0]) == .optional_payload_unsafe) arm[1..] else arm;
            return files.condition(p, try p.scalarBody(body), budget);
        },
        .as_node => {
            const cast = p.zir.extraData(Inst.As, p.data(i).pl_node.payload_index).data;
            if (cast.dest_type != .bool_type) return error.TypeMismatch;
            return files.condition(p, cast.operand, budget);
        },
        .optional_payload_unsafe => return try p.osVersion(p.data(i).un_node.operand, files.linux_range) orelse error.UnsupportedExpression,
        .is_non_null => {
            const source = p.data(i).un_node.operand;
            switch (p.tag(source.toIndex() orelse return error.UnsupportedExpression)) {
                .field_call => return try p.osVersion(source, files.linux_range) != null,
                .decl_val, .field_ptr_load => {},
                else => return error.UnsupportedExpression,
            }
            // A namespace fallback is valid only when its declared ?type
            // initializer selects null in the defining file.
            const bound = files.predicateDecl(.scalar, p, source, budget) catch |err| switch (err) {
                // A field of a value needs Sema, not namespace lookup.
                error.ExpectedNamespace => return error.UnsupportedExpression,
                else => return err,
            };
            try bound.checkOptionalType();
            const owner = &bound.file.program;
            const body = try files.selectedBody(budget.scratch, owner, bound.decl.value_body orelse return error.UnsupportedExpression, budget.reached);
            if (try owner.scalarBody(body) != .null_value) return error.UnsupportedExpression;
            return false;
        },
        else => {},
    }
    if (try p.fileCpuQuery(i, null)) |query| return query.resolve(p, files.cpu);
    if (files.platformComparison(p, i, null)) |cmp| return (try cmp.resolve(.builtin)).?;
    if (p.tag(i) == .field_ptr_load) {
        const bound = try files.predicateDecl(.scalar, p, ref, budget);
        const owner = &bound.file.program;
        const init_value = try owner.scalarInit(bound.decl, null);
        if (init_value.ty) |ty| if (!ty.is(.bool_type)) return error.TypeMismatch;
        return files.condition(owner, init_value.operand, budget);
    }
    if (Program.comparisonOp(p.tag(i))) |op| {
        const bin = p.storeOperands(i);
        if (bin.lhs.toIndex()) |left| if (p.tag(left) == .bit_size_of) {
            const lhs = try Program.intType(p.data(left).un_node.operand);
            if (bin.rhs.toIndex()) |right| if (p.tag(right) == .bit_size_of) {
                const rhs = try Program.intType(p.data(right).un_node.operand);
                return std.math.compare(lhs.bits(), op, rhs.bits());
            };
            return std.math.compare(@as(i128, lhs.bits()), op, try p.integer(bin.rhs));
        };
        if (op != .eq and op != .neq) return error.UnsupportedExpression;
        const ty = if (bin.lhs == .void_type or bin.lhs == .type_type) bin.lhs else bin.rhs;
        const other = if (bin.lhs == ty) bin.rhs else bin.lhs;
        if (other.toIndex()) |query| if ((ty == .void_type or ty == .type_type) and p.tag(query) == .typeof_builtin) {
            // A platform can export a function, a namespace or a void placeholder.
            // Inspect the declaration without analyzing the function body.
            const value = try p.scalarBody(p.blockBody(query));
            switch (p.tag(value.toIndex() orelse return error.UnsupportedExpression)) {
                .decl_val, .field_ptr_load => {},
                else => return error.UnsupportedExpression,
            }
            const bound = try files.predicateDecl(.scalar, p, value, budget);
            const owner = &bound.file.program;
            if (owner.isFunctionDecl(bound.decl)) return op == .neq;
            if (ty == .type_type) {
                const def = files.predicateDecl(.member_type, p, value, budget) catch |err| {
                    if (err != error.ExpectedNamespace) return err;
                    var fields: [names.max_fields][]const u8 = undefined;
                    const path = try names.read(&p.zir, value, null, &fields);
                    var origin: Origin = .empty;
                    const alias = try files.bind(.alias, budget.scratch, files.by_path.get(p.file_path).?, path, budget.reached, &origin);
                    if (alias == null) return op == .neq;
                    return err;
                };
                if (namespace.containerIndex(&def.file.program.zir, def.ref) == null) return error.UnsupportedExpression;
                return op == .eq;
            }
            const is_void = try files.voidPlaceholder(budget.scratch, bound, budget.reached) orelse return error.UnsupportedExpression;
            return is_void == (op == .eq);
        };
        const lhs = try files.predicateType(p, bin.lhs, budget);
        const rhs = try files.predicateType(p, bin.rhs, budget);
        const equal = lhs.ref == rhs.ref and (lhs.ref.toIndex() == null or lhs.file == rhs.file);
        return equal == (op == .eq);
    }
    if (p.tag(i) == .field_call or p.tag(i) == .call) return files.versionPredicate(p, i, budget);
    return error.UnsupportedExpression;
}

// Follow the selected guards in source order. Only a void exit from the
// current if can continue to the next guard; no other statement is skipped.
fn versionPredicate(files: *Files, p: *const Program, i: Inst.Index, budget: *Selector) !bool {
    const call = try names.setCall(&p.zir, i);
    const argument = try files.selectedBody(budget.scratch, p, call.argument, budget.reached);
    const version = try p.versionArgument(i, argument, null);
    var fields: [names.max_fields][]const u8 = undefined;
    const path = try names.read(&p.zir, call.callee, call.field, &fields);
    const file = files.by_path.get(p.file_path).?;
    var origin: Origin = .empty;
    const bound = try files.bind(.call, budget.scratch, file, path, budget.reached, &origin);
    if (bound.member != null or bound.receiver != null or bound.factory_method != null) return error.UnsupportedExpression;
    const callee = &bound.file.program;
    const predicate_fn = try callee.versionPredicate(callee.decls.values()[bound.index]);
    var body = predicate_fn.body;
    while (body.len >= 2 and callee.tag(body[0]) == .block) : (body = body[2..]) {
        const guard = try callee.conditional(body[0]);
        try callee.checkSelector(callee.blockBody(body[0]), guard.condition.toIndex() orelse body[0]);
        const arm = if (try files.condition(callee, guard.condition, budget)) guard.yes else guard.no;
        const exit = arm[arm.len - 1];
        if (callee.tag(exit) == .break_inline) {
            if (try callee.exitTarget(exit, .break_inline) != predicate_fn.block) return error.UnsupportedExpression;
            const value = try callee.versionResult(arm, predicate_fn.param, files.glibc, version);
            return files.condition(callee, value, budget);
        }
        if (arm.len != 1 or try callee.voidTarget(exit) != body[0] or callee.tag(body[1]) != .ensure_result_used or
            callee.data(body[1]).un_node.operand != body[0].toRef()) return error.UnsupportedExpression;
    }
    return error.UnsupportedExpression;
}

pub fn switchArm(files: *Files, scratch: Allocator, p: *const Program, i: Inst.Index, reached: *std.ArrayList(Namespace)) anyerror![]const Inst.Index {
    return p.targetArm(files.platform(), i) catch |err| {
        if (err != error.UnsupportedExpression) return err;
        const operand = p.zir.getSwitchBlock(i).main_operand;
        const subject = operand.toIndex() orelse return err;
        if (p.tag(subject) != .decl_val and p.tag(subject) != .field_ptr_load) return err;
        var selector: Selector = .{ .scratch = scratch, .reached = reached };
        const previous = files.active_selector;
        const budget = try files.enterSelector(&selector);
        defer files.active_selector = previous;
        // A rejected platform query need not denote a source declaration.
        const bound = files.predicateDecl(.scalar, p, operand, budget) catch |failure| switch (failure) {
            error.MissingMember, error.UnsupportedImport, error.ExpectedNamespace => return err,
            else => return failure,
        };
        if (bound.index == null) return err;
        return try p.constantEnumArm(scratch, files.platform(), i, &bound.file.program, bound.decl) orelse err;
    };
}

fn selectedArm(files: *Files, p: *const Program, i: Inst.Index, budget: *Selector) anyerror![]const Inst.Index {
    if (p.tag(i) == .switch_block) return files.switchArm(budget.scratch, p, i, budget.reached);
    const branch = try p.conditional(i);
    try p.checkSelector(p.blockBody(i), branch.condition.toIndex() orelse i);
    const arm = if (try files.condition(p, branch.condition, budget)) branch.yes else branch.no;
    const exit: Inst.Tag = if (p.tag(i) == .block_inline) .break_inline else .@"break";
    if (try p.exitTarget(arm[arm.len - 1], exit) != i) return error.UnsupportedExpression;
    return arm;
}

/// Select a conditional type that an extern prototype names outside any body.
pub fn selectedExpression(files: *Files, scratch: Allocator, p: *const Program, i: Inst.Index, reached: *std.ArrayList(Namespace)) ![]const Inst.Index {
    var budget: Selector = .{ .scratch = scratch, .reached = reached };
    return files.selectedBody(scratch, p, try files.selectedArm(p, i, &budget), reached);
}

/// Keep the selected body's instructions so consumers still check effects.
pub fn selectedBody(files: *Files, scratch: Allocator, p: *const Program, init_body: []const Inst.Index, reached: *std.ArrayList(Namespace)) ![]const Inst.Index {
    var body = init_body;
    for (0..64) |_| {
        const ref = try p.result(body);
        const i = ref.toIndex() orelse return body;
        switch (p.tag(i)) {
            .block => {
                const inner = p.blockBody(i);
                if (inner.len != 0 and p.tag(inner[inner.len - 1]) == .@"break") {
                    // Only a direct import exit is transparent. Leave blocks
                    // with statements intact for evaluation.
                    if (body.len == 2 and body[0] == i and inner.len == 2 and p.tag(inner[0]) == .import and
                        try p.result(inner) == inner[0].toRef() and try p.breakTarget(inner[1]) == i) return inner;
                    return body;
                }
                // An undefined condition cannot select a namespace. Leave
                // the expression intact for Sema to diagnose at its use.
                const cond = try p.conditional(i);
                if (cond.condition == .undef or cond.condition == .undef_bool) return body;
            },
            .block_inline, .switch_block => {},
            else => return body,
        }
        try p.checkSelector(body, i);
        var budget: Selector = .{ .scratch = scratch, .reached = reached };
        // Nested selectors must still charge the outer predicate budget.
        // Within discovery, observed files and the target never change.
        if (files.active_selector != null or files.discovery == null) {
            body = try files.selectedArm(p, i, &budget);
            continue;
        }
        const cache = &files.discovery.?;
        const key = .{ p, i };
        if (cache.arms.get(key)) |arm| {
            files.mergeObservations(arm.observations);
            try reached.appendSlice(scratch, arm.reached);
            body = arm.body;
            continue;
        }
        const start = reached.items.len;
        const outer = files.observations.take();
        defer files.mergeObservations(outer);
        body = try files.selectedArm(p, i, &budget);
        // Output mode is tracked per unit, outside Observations. Every
        // consumer of a mode-dependent arm must observe that read itself.
        if (files.reads_output_mode) continue;
        const visits = try Namespace.saveVisits(cache.arena, reached.items[start..]);
        try cache.arms.put(cache.arena, key, .{ .body = body, .reached = visits, .observations = files.observations });
    }
    return error.NameTooDeep;
}

pub const BoundFactory = struct {
    file: *const File,
    value: Program.Factory,
    member: ?struct { decl: Inst.Index, owner: Inst.Index } = null,
};

pub fn bindFactoryAlias(files: *Files, scratch: Allocator, caller: *const File, body: []const Inst.Index, reached: *std.ArrayList(Namespace)) !?BoundFactory {
    const alias = try files.factoryAliasTarget(scratch, caller, null, body, reached) orelse return null;
    return if (alias == .bound) alias.bound else null;
}

pub const FactoryAliasTarget = union(enum) {
    bound: BoundFactory,
    unresolved: struct { file: *const File, inst: Inst.Index, source: ?ScalarDecl = null },

    fn direct(files: *Files, scratch: Allocator, file: *const File, body: []const Inst.Index, reached: *std.ArrayList(Namespace)) !?FactoryAliasTarget {
        if (body.len != 4) return null;
        const p = &file.program;
        const call = Program.generic.directCall(p.zir, body[0..3], try p.result(body), &.{}) catch return null;
        if (try files.resolveFactory(scratch, file, .decl(call.name), call, reached)) |bound| return .{ .bound = bound };
        return .{ .unresolved = .{ .file = file, .inst = call.inst } };
    }
};

pub fn factoryAliasTarget(files: *Files, scratch: Allocator, caller: *const File, scope: ?names.Container, body: []const Inst.Index, reached: *std.ArrayList(Namespace)) !?FactoryAliasTarget {
    const p = &caller.program;
    const ref = try p.result(body);
    const i = ref.toIndex() orelse return null;
    if (p.tag(i) != .field_ptr_load and p.tag(i) != .decl_val) return FactoryAliasTarget.direct(files, scratch, caller, body, reached);
    checkAlias(p, body[0 .. body.len - 1], ref) catch return null;
    var fields: [names.max_fields][]const u8 = undefined;
    const path = names.read(&p.zir, ref, null, &fields) catch return null;
    return files.factoryAtPath(scratch, caller, scope, path, reached);
}

pub fn factoryAtPath(files: *Files, scratch: Allocator, caller: *const File, scope: ?names.Container, path: names.Path, reached: *std.ArrayList(Namespace)) !?FactoryAliasTarget {
    var origin: Origin = .empty;
    const target = files.bindScoped(.scalar, scratch, caller, scope, path, reached, &origin) catch |err| switch (err) {
        error.MissingFile, error.OutOfMemory => return err,
        error.ExpectedNamespace => return .{ .bound = try files.factoryMember(scratch, caller, path, reached) orelse return null },
        else => return null,
    };
    // Ordinary namespace members have no file index. Only a specialized
    // owner needs captures that a file-level call cannot supply.
    if (target.factory != null or target.field != null or target.receiver != null) return null;
    const decl = target.decl;
    if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return null;
    const selected = try files.selectedBody(scratch, &target.file.program, decl.value_body orelse return null, reached);
    var alias = try FactoryAliasTarget.direct(files, scratch, target.file, selected, reached) orelse return null;
    if (alias == .unresolved) alias.unresolved.source = target;
    return alias;
}

pub fn factoryMember(files: *Files, scratch: Allocator, caller: *const File, path: names.Path, reached: *std.ArrayList(Namespace)) !?BoundFactory {
    if (path.start != .decl or path.fields.len != 1) return null;
    const decl = caller.program.decls.get(path.start.decl) orelse return null;
    if (decl.kind != .@"const" or decl.type_body != null or decl.linkage != .normal) return null;
    var bound = try files.bindFactory(scratch, caller, decl.value_body orelse return null, reached) orelse return null;
    const p = &bound.file.program;
    const f = &bound.value;
    const index = try names.findMember(&p.zir, f.scope, p.zir.typeDecls(f.owner), path.fields[0]) orelse return null;
    const child = p.zir.getDeclaration(index);
    if (bound.file != caller and !child.is_pub) return error.PrivateFunction;
    const owner = try Program.Factory.structDecl(p, child, .probe) orelse return null;
    try caller.program.checkDecl(decl);
    bound.member = .{ .decl = index, .owner = owner };
    return bound;
}

pub fn bindFactory(files: *Files, scratch: Allocator, caller: *const File, body: []const Inst.Index, reached: *std.ArrayList(Namespace)) !?BoundFactory {
    const target = try FactoryAliasTarget.direct(files, scratch, caller, body, reached) orelse return null;
    return if (target == .bound) target.bound else null;
}

fn resolveFactory(files: *Files, scratch: Allocator, caller: *const File, path: names.Path, call: Program.generic.Call, reached: *std.ArrayList(Namespace)) !?BoundFactory {
    var origin: Origin = .empty;
    const target = try files.bind(.factory, scratch, caller, path, reached, &origin);
    const value = try target.file.program.factory(target.index, caller, scratch, call, files, reached) orelse return null;
    return .{ .file = target.file, .value = value };
}

pub fn factoryType(files: *Files, scratch: Allocator, caller: *const File, expr: []const Inst.Index, ref: Inst.Ref, reached: *std.ArrayList(Namespace)) !?Program.Argument {
    const p = &caller.program;
    switch (p.tag(ref.toIndex() orelse return null)) {
        .decl_val => {
            if (expr.len != 2 or ref != expr[0].toRef()) return null;
            if (try caller.recordTypeArgument(try p.declName(ref))) |ty| return .{ .record_type = ty };
        },
        .field_ptr_load, .import => {},
        else => return null,
    }
    try checkAlias(p, expr[0 .. expr.len - 1], ref);
    var fields: [names.max_fields][]const u8 = undefined;
    const path = try names.read(&p.zir, ref, null, &fields);
    var origin: Origin = .empty;
    const ty = files.memberType(scratch, caller, null, path, reached, &origin) catch |err| switch (err) {
        // A call in the alias needs Sema to preserve its specialization.
        error.ExpectedNamespace => return null,
        else => return err,
    };
    // A factory can read T's declarations without ever needing its layout.
    const inst = namespace.structIndex(&ty.file.program.zir, ty.ref) orelse return null;
    return .{ .inline_struct = .{ .declared = .{ .file = ty.file, .inst = inst } } };
}

pub fn factoryCallback(files: *Files, scratch: Allocator, caller: *const File, expr: []const Inst.Index, reached: *std.ArrayList(Namespace)) !*const Program.Argument.Callback {
    const p = &caller.program;
    const ref = try p.result(expr);
    if (namespace.projection(&p.zir, ref)) |field| {
        if (expr.len != 4 or expr[0] != field.owner or expr[1].toRef() != field.ptr or expr[2].toRef() != ref) return error.UnsupportedExpression;
        if (namespace.captures(&p.zir, field.owner).len != 0) return error.UnsupportedCapture;
        const member = try names.findMember(&p.zir, .file, p.zir.typeDecls(field.owner), field.name) orelse return error.UnknownFunction;
        const method = p.zir.getDeclaration(member);
        try p.checkDecl(method);
        if (method.linkage != .normal or !p.isFunctionDecl(method)) return error.UnsupportedSignature;
        const prefix = try scratch.print(":anonymous:{d}:{s}:{d}", .{ caller.path.len, caller.path, @backingInt(field.owner) });
        try reached.append(scratch, .init(files.by_path.getIndex(caller.path).?, field.owner, prefix));
        const scope = try scratch.create(Program.Enclosing);
        scope.* = .{ .owner = field.owner, .prefix = prefix, .source = null, .factory = null };
        const key = try scratch.create(Program.Argument.Callback);
        key.* = .{ .file = caller.path, .name = field.name, .factory_args = null, .local = scope };
        return key;
    }
    try checkAlias(p, expr[0 .. expr.len - 1], ref);
    var fields: [names.max_fields][]const u8 = undefined;
    const path = try names.read(&p.zir, ref, null, &fields);
    var origin: Origin = .empty;
    const target = try files.bind(.factory, scratch, caller, path, reached, &origin);
    const owner = &target.file.program;
    if (owner.decls.values()[target.index].linkage != .normal) return error.UnsupportedSignature;
    const key = try scratch.create(Program.Argument.Callback);
    key.* = .{ .file = target.file.path, .name = owner.decls.keys()[target.index], .factory_args = null, .local = null };
    return key;
}

fn explicitType(p: *const Program, decl: Program.Decl) !bool {
    const ty = decl.type_body orelse return false;
    return decl.linkage == .normal and ty.len == 1 and try p.result(ty) == .type_type;
}

const AliasValue = struct {
    body: []const Inst.Index,
    steps: []const Inst.Index,
    ref: Inst.Ref,

    fn factory(value: AliasValue, files: *Files, scratch: Allocator, file: *const File, reached: *std.ArrayList(Namespace)) !?BoundFactory {
        const p = &file.program;
        const i = value.ref.toIndex() orelse return null;
        if (p.tag(i) == .call) {
            const call = try Program.generic.directCall(p.zir, value.steps, value.ref, &.{});
            return files.resolveFactory(scratch, file, .decl(call.name), call, reached);
        }
        if (p.tag(i) != .field_call) return null;
        if ((try names.setPrefix(&p.zir, value.steps, value.ref)).len != 0) return error.UnsupportedSignature;
        const call = p.zir.extraData(Inst.FieldCall, p.data(i).pl_node.payload_index);
        const name = p.zir.nullTerminatedString(call.data.field_name_start);
        var fields: [names.max_fields][]const u8 = undefined;
        const path = try names.read(&p.zir, call.data.obj_ptr, name, &fields);
        return try files.resolveFactory(scratch, file, path, .{ .inst = i, .name = name, .start = call.end, .count = call.data.flags.args_len, .params = &.{} }, reached) orelse error.UnsupportedSignature;
    }
};

fn aliasValue(files: *Files, scratch: Allocator, p: *const Program, decl: Program.Decl, typed: bool, reached: *std.ArrayList(Namespace)) !AliasValue {
    const init = decl.value_body orelse return error.ExpectedNamespace;
    const body = if (typed) try files.typeBody(scratch, p, init, reached) else try files.selectedBody(scratch, p, init, reached);
    if (body.len == 4 and p.tag(body[2]) == .call) target: {
        const top = p.decls.get(p.zir.nullTerminatedString(decl.name)) orelse break :target;
        if (top.src_node != decl.src_node) break :target;
        if (try p.targetTypeCall(files.platform(), body)) |selected| return .{
            .body = selected.body,
            .steps = selected.body[0..@intFromBool(selected.ref != .void_type)],
            .ref = selected.ref,
        };
    }
    const raw = try p.result(body);
    const steps = body[0 .. body.len - 1];
    if (p.targetTypeBody(files.platform(), steps, raw)) |arm| {
        const path = arm.body[0 .. arm.body.len - 2];
        try checkAlias(p, path, arm.ref);
        return .{ .body = arm.body, .steps = path, .ref = arm.ref };
    }
    // AstGen pushes the declaration coercion into each value exit.
    if (typed and steps.len != 0 and raw == steps[steps.len - 1].toRef() and p.tag(steps[steps.len - 1]) == .as_node) {
        const ref = try p.scalarBody(body);
        if (ref != raw) return .{ .body = body, .steps = steps[0 .. steps.len - 1], .ref = ref };
    }
    return .{ .body = body, .steps = steps, .ref = raw };
}

// A labeled type initializer can have early exits. Only consume a guard
// when its false edge rejoins and its true edge exits the same label.
fn typeBody(files: *Files, scratch: Allocator, p: *const Program, init: []const Inst.Index, reached: *std.ArrayList(Namespace)) ![]const Inst.Index {
    const body = try files.selectedBody(scratch, p, init, reached);
    const label = (try p.result(body)).toIndex() orelse return body;
    if (p.tag(label) != .block) return body;
    if (body.len != 2 or body[0] != label) return error.UnsupportedExpression;
    var arm = p.blockBody(label);
    var budget: Selector = .{ .scratch = scratch, .reached = reached };
    while (arm.len >= 3 and p.tag(arm[0]) == .block and p.tag(arm[1]) == .ensure_result_used) {
        const guard = arm[0];
        if (p.data(arm[1]).un_node.operand != guard.toRef()) return error.UnsupportedExpression;
        const branch = try p.conditional(guard);
        if (branch.no.len != 1 or try p.voidTarget(branch.no[0]) != guard or try p.breakTarget(branch.yes[branch.yes.len - 1]) != label) return error.UnsupportedExpression;
        const cond = try p.scalarResult(p.blockBody(guard), branch.condition);
        arm = if (try files.condition(p, cond, &budget)) branch.yes else arm[2..];
    }
    if (try p.breakTarget(arm[arm.len - 1]) != label) return error.UnsupportedExpression;
    return files.selectedBody(scratch, p, arm, reached);
}

// A member such as `const mulShift = mulShift64` can forward a call to
// file scope only if the name does not refer to a sibling instead.
fn fileAlias(p: *const Program, owner: Inst.Index, decl: Program.Decl, fields: [][]const u8) !?names.Path {
    if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return null;
    const body = decl.value_body orelse return null;
    if (body.len > 2 and p.tag(body[0]) == .import) {
        const ref = try p.result(body);
        try checkAlias(p, body[0 .. body.len - 1], ref);
        const path = try names.read(&p.zir, ref, null, fields);
        return path;
    }
    if (body.len != 2 or p.tag(body[0]) != .decl_val or try p.result(body) != body[0].toRef()) return null;
    const name = try p.declName(body[0].toRef());
    if (try names.findMember(&p.zir, .file, p.zir.typeDecls(owner), name) != null) return null;
    return .decl(name);
}

pub fn checkAlias(p: *const Program, steps: []const Inst.Index, ref: Inst.Ref) !void {
    for (steps) |i| switch (p.tag(i)) {
        .import, .decl_val, .decl_ref, .ref, .field_ptr, .field_ptr_load => {},
        else => return error.ExpectedNamespace,
    };
    switch (p.tag(ref.toIndex() orelse return error.ExpectedNamespace)) {
        .import, .decl_val, .field_ptr_load => {},
        else => return error.ExpectedNamespace,
    }
}

pub const MemberType = struct {
    file: *const File,
    ref: Inst.Ref,
    prefix: ?[]const u8,
    parent: Inst.Index,
    baseline: Ast.Node.Index = .root,

    pub fn direct(file: *const File, ref: Inst.Ref) MemberType {
        return .{ .file = file, .ref = ref, .prefix = null, .parent = .main_struct_inst };
    }

    pub fn container(ty: MemberType, files: *const Files, index: Inst.Index) Namespace {
        return .{ .file = files.by_path.getIndex(ty.file.path).?, .container = index, .name = ty.prefix, .parent = ty.parent };
    }
};

/// The compiler uses the same pinned Zig release. Only the public names
/// are shared, never host values. Test builds add a declaration; Linux
/// never gets the WASI execution model.
pub fn builtinDecl(files: *const Files, name: []const u8) bool {
    if (std.mem.eql(u8, name, "test_functions")) return files.is_test;
    if (std.mem.eql(u8, name, "wasi_exec_model")) return false;
    for (@typeInfo(builtin).@"struct".decl_names) |decl| {
        if (std.mem.eql(u8, name, decl)) return true;
    }
    return false;
}

/// Follow a reflected type without demanding its layout. An alias starts
/// in its declaring scope. A qualified name cannot fall back to the file.
pub fn memberType(files: *Files, scratch: Allocator, caller: *const File, enclosing: ?names.Container, target: names.Path, reached: *std.ArrayList(Namespace), origin: *Origin) !MemberType {
    return switch (try files.memberTypeOrCall(scratch, caller, enclosing, target, reached, origin)) {
        .ty => |ty| ty,
        .call => error.ExpectedNamespace,
    };
}

pub const MemberTypeOrCall = union(enum) {
    ty: MemberType,
    call: struct { file: *const File, index: usize },
};

pub fn memberTypeOrCall(files: *Files, scratch: Allocator, caller: *const File, enclosing: ?names.Container, target: names.Path, reached: *std.ArrayList(Namespace), origin: *Origin) !MemberTypeOrCall {
    var file = caller;
    var scope = enclosing;
    var prefix: ?[]const u8 = null;
    var parent: Inst.Index = .main_struct_inst;
    var qualified = target.explicit_container;
    var start = target.start;
    var fields: [names.max_fields][]const u8 = undefined;
    var rest = fields.len - target.fields.len;
    @memcpy(fields[rest..], target.fields);
    var origins: [names.max_fields]Origin = undefined;
    origin.* = Origin.path(null, origins[rest..]);
    for (0..64) |step| {
        const p = &file.program;
        var baseline: Ast.Node.Index = .root;
        const ref = switch (start) {
            .import => |literal| blk: {
                // Generated builtin values have no nominal source container.
                if (std.mem.eql(u8, literal, "builtin")) return error.ExpectedNamespace;
                var imported: Origin = .empty;
                const ns = (try files.bind(.alias, scratch, file, .init(start, &.{}), reached, &imported)).?;
                file = files.by_path.values()[ns.file];
                scope = null;
                prefix = null;
                parent = .main_struct_inst;
                break :blk ns.container.toRef();
            },
            .decl => |name| blk: {
                var binding = try names.lookup(&p.zir, &p.decls, scope, name);
                // An alias in a nested container can name a declaration of any
                // container around it.
                if (binding == .missing and !qualified and step != 0) if (scope) |inner| if (inner.scope == .file) {
                    if (try namespace.lexicalScope(&p.zir, &p.decls, inner.owner, .decl(name))) |outer| {
                        var parts: [64][]const u8 = undefined;
                        prefix = if (outer.owner == .main_struct_inst) null else try std.mem.join(scratch, ".", (try namespace.containerPath(&p.zir, outer.owner, &parts)).names);
                        scope = outer;
                        binding = try names.lookup(&p.zir, &p.decls, scope, name);
                    }
                };
                if (qualified and scope != null and binding != .sibling) return error.MissingMember;
                const decl = switch (binding) {
                    .sibling => |idx| p.zir.getDeclaration(idx),
                    .file => |idx| root: {
                        scope = null;
                        prefix = null;
                        parent = .main_struct_inst;
                        break :root p.decls.values()[idx];
                    },
                    .missing => return if (rest == fields.len) error.UnknownFunction else error.UnknownNamespace,
                };
                if (qualified and file != origin.user(caller) and !decl.is_pub) return error.PrivateFunction;
                p.checkDecl(decl) catch |err| {
                    if (binding == .file) origin.failed_decl = .{ .file = file, .index = binding.file };
                    return err;
                };
                if (decl.kind != .@"const" or decl.linkage != .normal) return error.ExpectedNamespace;
                if (decl.type_body != null and !try explicitType(p, decl)) return error.ExpectedNamespace;
                const value = try files.aliasValue(scratch, p, decl, decl.type_body != null, reached);
                const ty = value.ref;
                if (!(ty == .void_type and value.steps.len == 0) and !try p.membershipType(value.body, ty)) {
                    // Only Sema can specialize a call. Keep its declaring file after re-exports.
                    if (binding == .file and rest == fields.len and decl.type_body == null) {
                        if (ty.toIndex()) |i| if (p.tag(i) == .call or p.tag(i) == .field_call)
                            return .{ .call = .{ .file = file, .index = binding.file } };
                    }
                    try checkAlias(p, value.steps, ty);
                    const alias = try names.read(&p.zir, ty, null, fields[0..rest]);
                    start = alias.start;
                    rest -= alias.fields.len;
                    origin.* = Origin.path(.{ .file = file, .node = decl.src_node }, origins[rest..][0..alias.fields.len]);
                    qualified = false;
                    continue;
                }
                if (names.isThis(&p.zir, ty)) break :blk if (scope) |ns| ns.owner.toRef() else Inst.Index.main_struct_inst.toRef();
                baseline = decl.src_node;
                parent = if (scope) |ns| ns.owner else .main_struct_inst;
                if (namespace.containerIndex(&p.zir, ty)) |idx| {
                    prefix = if (prefix) |outer| try scratch.print("{s}.{s}", .{ outer, name }) else name;
                    try reached.append(scratch, .{ .file = files.by_path.getIndex(file.path).?, .container = idx, .name = prefix, .parent = parent });
                    scope = .{ .owner = idx, .scope = .file };
                } else if (rest != fields.len) return error.ExpectedNamespace;
                break :blk ty;
            },
        };
        if (rest == fields.len) return .{ .ty = .{ .file = file, .ref = ref, .prefix = prefix, .parent = parent, .baseline = baseline } };
        start = .{ .decl = fields[rest] };
        origin.* = origins[rest];
        rest += 1;
        qualified = true;
    }
    return error.NameTooDeep;
}

pub const BindKind = enum { call, factory, scalar, projection, alias, reflection };

fn Bound(comptime kind: BindKind) type {
    return switch (kind) {
        .call, .factory => Function,
        .scalar, .projection => ScalarDecl,
        .alias => ?Namespace,
        .reflection => AliasTarget,
    };
}

/// A scalar stops at its declaration so Sema checks each alias initializer.
/// An alias returns its final namespace, or null for a function alias.
pub fn bind(files: *Files, comptime kind: BindKind, scratch: Allocator, caller: *const File, target: names.Path, reached: *std.ArrayList(Namespace), origin: *Origin) !Bound(kind) {
    return files.bindScoped(kind, scratch, caller, null, target, reached, origin);
}

const Binding = struct {
    observations: Observations,
    result: union(enum) { scalar: ScalarDecl, projection: ScalarDecl, alias: ?Namespace, call: Function },
    reached: []const Namespace,
    origin: Origin,
};

// File identity lasts through discovery. Lengths distinguish quoted names
// containing dots from separate selectors. Long paths take the ordinary walk.
fn bindingKey(buf: *[128]u8, kind: BindKind, caller: *const File, enclosing: ?names.Container, target: names.Path) ?[]const u8 {
    const id = std.mem.asBytes(&caller);
    @memcpy(buf[0..id.len], id);
    buf[id.len] = @backingInt(kind);
    buf[id.len + 1] = if (enclosing) |ns| 1 + @as(u8, @backingInt(ns.scope)) else 0;
    var n: usize = id.len + 2;
    if (enclosing) |ns| {
        const owner = std.mem.asBytes(&ns.owner);
        @memcpy(buf[n..][0..owner.len], owner);
        n += owner.len;
    }
    for (0..target.fields.len + 1) |i| {
        const part = if (i == 0) target.start.decl else target.fields[i - 1];
        if (part.len >= buf.len - n) return null;
        buf[n] = @intCast(part.len);
        n += 1;
        @memcpy(buf[n..][0..part.len], part);
        n += part.len;
    }
    return buf[0..n];
}

pub fn bindScoped(files: *Files, comptime kind: BindKind, scratch: Allocator, caller: *const File, enclosing: ?names.Container, target: names.Path, reached: *std.ArrayList(Namespace), origin: *Origin) !Bound(kind) {
    // Share the lexical lookup, never a specialization or a selector's work.
    // Each consumer still records the ordered reads and checks the declaration.
    if ((kind == .alias or kind == .scalar or kind == .call or kind == .projection) and !target.explicit_container and target.start == .decl and
        (kind == .alias or target.fields.len != 0) and files.active_selector == null and files.discovery != null)
    cacheable: {
        const cache = &files.discovery.?;
        var buf: [128]u8 = undefined;
        const key = bindingKey(&buf, kind, caller, enclosing, target) orelse break :cacheable;
        if (cache.bindings.get(key)) |hit| {
            files.mergeObservations(hit.observations);
            try reached.appendSlice(scratch, hit.reached);
            origin.* = hit.origin;
            return @field(hit.result, @tagName(kind));
        }
        if (files.reads_output_mode or cache.bindings.count() >= 4096) break :cacheable;
        const start = reached.items.len;
        const outer = files.observations.take();
        defer files.mergeObservations(outer);
        const result = try files.bindTarget(kind, scratch, caller, enclosing, target, reached, origin);
        // Factory captures, receiver paths and synthesized names borrow scratch.
        switch (kind) {
            .call => if (result.factory_method != null or result.receiver != null or
                (result.member != null and result.member.?.nested != null)) return result,
            .projection => if (result.factory != null or result.receiver != null or result.field != null) return result,
            else => {},
        }
        const value = if (kind != .alias) result else if (result == .ns) result.ns else null;
        if (files.reads_output_mode) return value;
        const saved = try cache.arena.create(Binding);
        saved.* = .{
            .observations = files.observations,
            .result = if (kind == .alias)
                .{ .alias = if (value) |ns| try ns.clone(cache.arena) else null }
            else
                @unionInit(@FieldType(Binding, "result"), @tagName(kind), value),
            .reached = try Namespace.saveVisits(cache.arena, reached.items[start..]),
            .origin = origin.*,
        };
        try cache.bindings.put(cache.arena, try cache.arena.dupe(u8, key), saved);
        return value;
    }
    const result = try files.bindTarget(kind, scratch, caller, enclosing, target, reached, origin);
    if (kind != .alias) return result;
    return if (result == .ns) result.ns else null;
}

const AliasTarget = union(enum) { ns: Namespace, function: struct { file: *const File, index: usize } };

pub fn bindTarget(files: *Files, comptime request: BindKind, scratch: Allocator, caller: *const File, enclosing: ?names.Container, target: names.Path, reached: *std.ArrayList(Namespace), origin: *Origin) !(if (request == .alias) AliasTarget else Bound(request)) {
    const kind = if (request == .reflection) BindKind.alias else request;
    var file = caller;
    var start = target.start;
    var fields: [names.max_fields][]const u8 = undefined;
    var rest = fields.len - target.fields.len;
    @memcpy(fields[rest..], target.fields);
    var origins: [names.max_fields]Origin = undefined;
    origin.* = Origin.path(null, origins[rest..]);
    var scope = enclosing;
    var public = false;
    // An explicit type alias must resolve to a namespace before any of
    // the caller's remaining selectors can use a value as a receiver.
    var type_end: ?usize = null;
    aliases: for (0..64) |_| switch (start) {
        .import => |literal| {
            if (kind == .projection and rest < fields.len and std.mem.eql(u8, literal, "builtin") and !files.builtinDecl(fields[rest])) {
                origin.* = origins[rest];
                origin.missing_builtin = fields[rest];
                return error.MissingMember;
            }
            scope = null;
            const path = if (std.mem.eql(u8, literal, "std"))
                import_path.std_prefix ++ "std.zig"
            else if (std.mem.eql(u8, literal, "builtin") and rest < fields.len and
                (std.mem.eql(u8, fields[rest], "zig_version") or std.mem.eql(u8, fields[rest], "zig_version_string") or
                    (fields.len - rest == 2 and std.mem.eql(u8, fields[rest], "target") and std.mem.eql(u8, fields[rest + 1], "linuxTriple"))))
                import_path.builtin
            else if (std.mem.eql(u8, literal, "root")) blk: {
                // File zero owns test discovery, but the runner owns the root namespace.
                files.observations.root = true;
                break :blk if (files.is_test) import_path.test_runner else files.by_path.keys()[0];
            } else file.named.get(literal) orelse file.imports.get(literal) orelse {
                if (files.discovery) |*d| d.missing_module = if (specialModule(literal)) null else .{ .file = file, .literal = literal };
                return error.UnsupportedImport;
            };
            if (import_path.isMain(path)) {
                files.observations.root = true;
                if (!std.mem.eql(u8, path, files.by_path.keys()[0])) files.observations.sibling = true;
            }
            if (import_path.isZon(path)) return error.ExpectedNamespace;
            const index = files.by_path.getIndex(path) orelse missing: {
                if (files.candidates) |c| if ((import_path.stdRelative(path) != null or import_path.named(path) != null) and
                    files.missing == null and !files.embeds.contains(path) and c.batch.take(files, path))
                    break :missing files.observed - 1;
                files.missing = .{ .path = path, .kind = .source };
                return error.MissingFile;
            };
            const imported = files.by_path.values()[index];
            public = imported != file;
            const ns: Namespace = .init(index, .main_struct_inst, null);
            if (public) try reached.append(scratch, ns);
            file = imported;
            if (kind == .alias and rest == fields.len) return .{ .ns = ns };
            if (rest == fields.len) return error.ExpectedFunction;
            start = .{ .decl = fields[rest] };
            origin.* = origins[rest];
            rest += 1;
        },
        .decl => |name| {
            const p = &file.program;
            // Sibling aliases keep their declaring scope only until the path
            // reaches an import or file declaration. Preserve the use's suffix.
            if (scope) |ns| if (try names.findMember(&p.zir, ns.scope, p.zir.typeDecls(ns.owner), name)) |member| {
                const decl = p.zir.getDeclaration(member);
                try p.checkDecl(decl);
                if (rest == fields.len and (kind == .scalar or (kind == .projection and decl.kind == .@"const" and decl.linkage == .normal)))
                    return .{ .file = file, .decl = decl, .index = null, .owner = ns.owner };
                if (kind == .projection and decl.type_body != null and rest + 1 == fields.len)
                    return .{ .file = file, .decl = decl, .index = null, .owner = ns.owner, .field = fields[rest] };
                if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return error.ExpectedNamespace;
                if ((kind == .projection or kind == .scalar) and rest < fields.len and namespace.container(&p.zir, decl) != null) {
                    const last = fields.len - 1;
                    const parent = try files.memberType(scratch, file, ns, .init(start, fields[rest..last]), reached, origin);
                    const owner = &parent.file.program;
                    const container = namespace.containerIndex(&owner.zir, parent.ref) orelse return error.ExpectedNamespace;
                    origin.* = origins[last];
                    const index = try names.findMember(&owner.zir, .file, owner.zir.typeDecls(container), fields[last]) orelse return error.MissingMember;
                    const found = owner.zir.getDeclaration(index);
                    if (parent.file != origin.user(caller) and !found.is_pub) return error.PrivateFunction;
                    try owner.checkDecl(found);
                    return .{ .file = parent.file, .decl = found, .index = null, .owner = container };
                }
                if (kind == .alias and rest < fields.len and ns.scope == .file) if (namespace.container(&p.zir, decl)) |first| {
                    var child: Namespace = .{ .file = files.by_path.getIndex(file.path).?, .container = first, .parent = ns.owner, .name = null };
                    for (fields[rest..], origins[rest..]) |field, site| {
                        origin.* = site;
                        const index = try names.findMember(&p.zir, .file, p.zir.typeDecls(child.container), field) orelse return error.MissingMember;
                        const found = p.zir.getDeclaration(index);
                        if (file != origin.user(caller) and !found.is_pub) return error.PrivateFunction;
                        try p.checkDecl(found);
                        child.parent = child.container;
                        child.container = namespace.container(&p.zir, found) orelse return error.ExpectedNamespace;
                    }
                    var parts: [64][]const u8 = undefined;
                    child.name = try std.mem.join(scratch, ".", (try namespace.containerPath(&p.zir, child.container, &parts)).names);
                    try reached.append(scratch, child);
                    return .{ .ns = child };
                };
                const body = try files.selectedBody(scratch, p, decl.value_body orelse return error.ExpectedNamespace, reached);
                const ref = try p.result(body);
                // Inside Outer, Inner.f and Outer.Inner.f must reach the same
                // namespaces and use the same method symbol on replay.
                if (kind == .call and ns.scope == .file and rest < fields.len and body.len == 2 and ref == body[0].toRef() and namespace.containerIndex(&p.zir, ref) != null) {
                    const outer = namespace.declaringName(&p.zir, p.zir.typeDecls(.main_struct_inst), ns.owner) orelse return error.ExpectedNamespace;
                    if (rest == 0) return error.NameTooDeep;
                    rest -= 1;
                    fields[rest] = name;
                    origins[rest] = origin.*;
                    start = .{ .decl = p.zir.nullTerminatedString(outer) };
                    scope = null;
                    continue;
                }
                if (kind == .projection and rest < fields.len and try p.isThisBody(body)) {
                    start = .{ .decl = fields[rest] };
                    origin.* = origins[rest];
                    rest += 1;
                    if (try names.findMember(&p.zir, ns.scope, p.zir.typeDecls(ns.owner), start.decl) == null) return error.MissingMember;
                    continue;
                }
                if (kind == .projection and rest + 1 == fields.len) {
                    if (std.mem.eql(u8, fields[rest], "len") or (ref.toIndex() != null and p.tag(ref.toIndex().?) == .struct_init))
                        return .{ .file = file, .decl = decl, .index = null, .owner = ns.owner, .field = fields[rest] };
                }
                try checkAlias(p, body[0 .. body.len - 1], ref);
                const alias = try names.read(&p.zir, ref, null, fields[0..rest]);
                start = alias.start;
                rest -= alias.fields.len;
                origin.* = Origin.path(.{ .file = file, .node = decl.src_node }, origins[rest..][0..alias.fields.len]);
                // The alias can name a declaration of any enclosing container.
                if (ns.scope == .file and !alias.explicit_container) scope = try namespace.lexicalScope(&p.zir, &p.decls, ns.owner, alias) orelse ns;
                continue;
            };
            scope = null;
            const index = p.decls.getIndex(name) orelse return if (rest != fields.len) error.UnknownNamespace else if (kind == .scalar or kind == .projection) error.MissingMember else error.UnknownFunction;
            const decl = p.decls.values()[index];
            if (public and !decl.is_pub) return error.PrivateFunction;
            p.checkDecl(decl) catch |err| {
                origin.failed_decl = .{ .file = file, .index = index };
                return err;
            };
            public = false;
            if (type_end) |end| if (rest > end) {
                type_end = null;
            };
            if (rest == fields.len) {
                if (kind == .scalar or kind == .projection) return .{ .file = file, .decl = decl, .index = index };
                if (decl.linkage == .@"extern" or p.tree.nodeTag(decl.src_node) == .fn_decl) {
                    if (type_end != null) return error.ExpectedNamespace;
                    if (kind == .alias) return .{ .function = .{ .file = file, .index = index } };
                    return .{ .file = file, .index = index, .member = null };
                }
            }
            if (decl.kind != .@"const") return error.ExpectedNamespace;
            const direct_method = kind == .call and rest + 1 == fields.len and decl.linkage == .normal;
            const typed = try explicitType(p, decl);
            if (typed and type_end == null) type_end = rest;
            if (decl.type_body != null and !typed and type_end != null) return error.ExpectedNamespace;
            if (decl.type_body != null and !typed and !direct_method) {
                if (kind == .projection and rest + 1 == fields.len and decl.linkage == .normal)
                    return .{ .file = file, .decl = decl, .index = null, .field = fields[rest] };
                return error.ExpectedNamespace;
            }
            const selected = try files.aliasValue(scratch, p, decl, typed, reached);
            const body = selected.body;
            const ref = selected.ref;
            // A selected `struct { ... }.f` has no file-level name to follow.
            // The alias initializer can see private members in its own file.
            if (kind == .call and rest == fields.len) {
                if (namespace.projection(&p.zir, ref)) |field| {
                    if (body.len != 4 or body[0] != field.owner or body[1].toRef() != field.ptr or body[2].toRef() != ref) return error.UnsupportedExpression;
                    const member = try names.findMember(&p.zir, .file, p.zir.typeDecls(field.owner), field.name) orelse return error.UnknownFunction;
                    try reached.append(scratch, .init(files.by_path.getIndex(file.path).?, field.owner, name));
                    return .{ .file = file, .index = index, .member = .{ .owner = field.owner, .index = member, .nested = null } };
                }
            }
            if (kind == .projection and rest + 1 == fields.len) {
                const bound: ScalarDecl = .{ .file = file, .decl = decl, .index = index, .field = fields[rest] };
                if (bound.isTypeId() or bound.intInfoOperand() != null) return bound;
            }
            if (kind == .projection and rest + 1 == fields.len and decl.linkage == .normal and body.len == 4 and ref.toIndex() != null and p.tag(ref.toIndex().?) == .call) {
                const call = try Program.generic.directCall(p.zir, body[0..3], ref, &.{});
                var site: Origin = .empty;
                const bound = try files.bind(.factory, scratch, file, .decl(call.name), reached, &site);
                const callee = &bound.file.program;
                if (try callee.scalarFactory(bound.index, file, scratch, call, files, reached)) |factory| {
                    const member = try names.findMember(&callee.zir, .local, callee.zir.typeDecls(factory.owner), fields[rest]) orelse return error.MissingMember;
                    const found = callee.zir.getDeclaration(member);
                    if (bound.file != origins[rest].user(caller) and !found.is_pub) return error.PrivateFunction;
                    try callee.checkDecl(found);
                    if (found.kind != .@"const" or found.linkage != .normal) return error.ExpectedNamespace;
                    const captures = try scratch.create(Program.Factory);
                    captures.* = factory;
                    return .{ .file = bound.file, .decl = found, .index = null, .owner = factory.owner, .factory = captures };
                }
            }
            if (direct_method and (decl.type_body == null or typed)) {
                const factory = if (typed) try selected.factory(files, scratch, file, reached) else inferred: {
                    if (ref.toIndex() == null or p.tag(ref.toIndex().?) != .field_call) break :inferred try files.bindFactory(scratch, file, body, reached);
                    // An inferred call may construct a value rather than a type.
                    // Leave its dependencies and diagnostics to the receiver path.
                    const before = reached.items.len;
                    break :inferred selected.factory(files, scratch, file, reached) catch |err| switch (err) {
                        error.MissingFile, error.OutOfMemory => return err,
                        else => {
                            reached.shrinkRetainingCapacity(before);
                            break :inferred null;
                        },
                    };
                };
                if (factory) |bound| {
                    // Sema must validate the specialization before looking up its method.
                    origin.* = origins[rest];
                    return .{ .file = bound.file, .index = bound.value.origin.file, .member = null, .factory_method = .{ .factory = bound.value, .name = fields[rest] } };
                }
            }
            // With no trailing fields the call produces the callable itself.
            if (kind == .call and type_end == null and rest == fields.len and decl.linkage == .normal and decl.type_body == null) {
                if (ref.toIndex()) |i| if (p.tag(i) == .call)
                    return .{ .file = file, .index = index, .member = null, .receiver = .{ .initializer = i, .path = &.{} } };
            }
            if (type_end == null and (kind == .call or kind == .projection) and rest < fields.len and decl.linkage == .normal) {
                const value = if (decl.type_body != null) try p.scalarResult(body, ref) else ref;
                if (value.toIndex()) |i| if ((decl.type_body == null and (p.tag(i) == .struct_init or p.tag(i) == .struct_init_empty)) or
                    (direct_method and (p.tag(i) == .call or p.tag(i) == .field_call)))
                {
                    if (decl.type_body == null) _ = try p.scalarResult(body, ref);
                    const receiver: Receiver = .{ .initializer = i, .path = try scratch.dupe([]const u8, fields[rest..]) };
                    if (kind == .projection) return .{ .file = file, .decl = decl, .index = index, .receiver = receiver };
                    return .{ .file = file, .index = index, .member = null, .receiver = receiver };
                };
            }
            if (decl.type_body != null and !typed) return error.ExpectedNamespace;
            if (decl.linkage == .normal and body.len == 2 and ref == body[0].toRef() and
                p.tag(body[0]) == .extended and p.data(body[0]).extended.opcode == .this)
            {
                // A file-level @This() denotes the declaring file, even through a re-export.
                if (rest == fields.len) {
                    if (kind == .alias) return .{ .ns = Namespace.init(files.by_path.getIndex(file.path).?, .main_struct_inst, null) };
                    return error.ExpectedFunction;
                }
                start = .{ .decl = fields[rest] };
                origin.* = origins[rest];
                public = file != origin.user(caller);
                rest += 1;
                continue;
            }
            if ((kind == .alias or kind == .factory) and decl.linkage != .normal) return error.ExpectedNamespace;
            if (kind == .alias or kind == .scalar or kind == .projection or rest < fields.len) {
                const first = rest;
                const owner = if (body.len == 2 and ref == body[0].toRef()) blk: {
                    if (request == .alias and rest == fields.len) break :blk namespace.structIndex(&p.zir, ref);
                    // Looking up a declaration does not require a record layout.
                    break :blk namespace.containerIndex(&p.zir, ref);
                } else null;
                var container = owner;
                var parent: Inst.Index = .main_struct_inst;
                var prefix = p.decls.keys()[index];
                while (container) |i| {
                    const ns: Namespace = .{ .file = files.by_path.getIndex(file.path).?, .container = i, .parent = parent, .name = prefix };
                    try reached.append(scratch, ns);
                    if (kind == .alias and rest == fields.len) return .{ .ns = ns };
                    origin.* = origins[rest];
                    const member = try names.findMember(&p.zir, .file, p.zir.typeDecls(i), fields[rest]) orelse
                        return if (kind == .call) error.UnknownFunction else error.MissingMember;
                    const found = p.zir.getDeclaration(member);
                    if (file != origin.user(caller) and !found.is_pub) return error.PrivateFunction;
                    try p.checkDecl(found);
                    if (kind != .alias and rest + 1 == fields.len) {
                        // A factory may follow a re-exported import, but its
                        // final index must belong to the defining file.
                        if (kind == .call or kind == .factory) if (try fileAlias(p, i, found, &fields)) |alias| {
                            start = alias.start;
                            rest = fields.len - alias.fields.len;
                            origin.* = Origin.path(.{ .file = file, .node = found.src_node }, origins[rest..]);
                            continue :aliases;
                        };
                        if (kind == .factory) return error.ExpectedNamespace;
                        if (kind == .call) return .{ .file = file, .index = index, .member = .{
                            .owner = i,
                            .parent = if (parent == .main_struct_inst) null else parent,
                            .index = member,
                            .nested = if (rest == first) null else try std.mem.join(scratch, ":", fields[first..rest]),
                        } };
                        return .{ .file = file, .decl = found, .index = null, .owner = i };
                    }
                    if (found.kind != .@"const" or found.linkage != .normal) return error.ExpectedNamespace;
                    if (kind == .call and std.mem.findScalar(u8, fields[rest], ':') != null) return error.UnsupportedName;
                    if (found.type_body != null) {
                        if (kind == .projection and rest + 2 == fields.len)
                            return .{ .file = file, .decl = found, .index = null, .owner = i, .field = fields[rest + 1] };
                        return error.ExpectedNamespace;
                    }
                    const nested = try files.selectedBody(scratch, p, found.value_body orelse return error.ExpectedNamespace, reached);
                    if (kind == .projection and rest + 2 == fields.len) {
                        if ((try p.result(nested)).toIndex()) |value| if (switch (p.tag(value)) {
                            .struct_init, .struct_init_empty, .struct_init_anon, .call, .field_call => true,
                            .array_init, .array_init_ref, .array_cat, .str => std.mem.eql(u8, fields[rest + 1], "len"),
                            else => false,
                        }) return .{ .file = file, .decl = found, .index = null, .owner = i, .field = fields[rest + 1] };
                    }
                    // Resolve a qualified alias in the member's own scope:
                    // its first name may be a private sibling import.
                    if (nested.len > 2 or (nested.len == 2 and p.tag(nested[0]) == .import)) {
                        const value = try p.result(nested);
                        try checkAlias(p, nested[0 .. nested.len - 1], value);
                        const alias = try names.read(&p.zir, value, null, fields[0 .. rest + 1]);
                        scope = .{ .owner = i, .scope = .file };
                        start = alias.start;
                        rest = rest + 1 - alias.fields.len;
                        origin.* = Origin.path(.{ .file = file, .node = found.src_node }, origins[rest..][0..alias.fields.len]);
                        continue :aliases;
                    }
                    if (nested.len != 2 or try p.result(nested) != nested[0].toRef()) return error.ExpectedNamespace;
                    parent = i;
                    container = if (request != .reflection and rest + 1 == fields.len)
                        namespace.structIndex(&p.zir, nested[0].toRef()) orelse return error.ExpectedNamespace
                    else
                        namespace.containerIndex(&p.zir, nested[0].toRef()) orelse return error.ExpectedNamespace;
                    prefix = try scratch.print("{s}.{s}", .{ prefix, fields[rest] });
                    rest += 1;
                }
            }
            // A final name alone cannot prove that discarding the initializer preserves its effects.
            if (type_end != null or kind == .alias or kind == .factory) try checkAlias(p, selected.steps, ref);
            const alias = names.read(&p.zir, ref, null, fields[0..rest]) catch {
                // Sema can evaluate Factory(T).method in the alias's own file.
                if (kind == .call and rest == fields.len) origin.failed_decl = .{ .file = file, .index = index };
                return error.ExpectedNamespace;
            };
            start = alias.start;
            // Calling a file alias as a function fails at the alias use,
            // not at the @import that successfully initialized it.
            if (start == .import and alias.fields.len == 0) continue;
            rest -= alias.fields.len;
            origin.* = Origin.path(.{ .file = file, .node = decl.src_node }, origins[rest..][0..alias.fields.len]);
        },
    };
    return error.NameTooDeep;
}

pub fn checkMainParameter(files: *Files, scratch: Allocator, owner: *const File, ref: Inst.Ref, reached: *std.ArrayList(Namespace)) !enum { minimal, full } {
    files.observations.root = true;
    const root_file = files.by_path.values()[0];
    var file = owner;
    var fields: [names.max_fields][]const u8 = undefined;
    var path = names.read(&file.program.zir, ref, null, &fields) catch return error.UnsupportedEntry;
    var origin: Origin = .empty;
    for (0..64) |_| {
        const actual = try files.bind(.scalar, scratch, file, path, reached, &origin);
        file = actual.file;
        const decl = actual.decl;
        if (decl.kind != .@"const" or decl.linkage != .normal or decl.type_body != null) return error.UnsupportedEntry;
        const body = decl.value_body orelse return error.UnsupportedEntry;
        const value = try file.program.result(body);
        if (namespace.structIndex(&file.program.zir, value) != null) {
            if (import_path.stdRelative(file.path) == null) return error.UnsupportedEntry;
            const init = try files.bind(.scalar, scratch, root_file, .init(.{ .import = "std" }, &.{ "process", "Init" }), reached, &origin);
            if (file == init.file and value == try file.program.result(init.decl.value_body orelse return error.UnsupportedEntry)) return .full;
            try files.checkMinimal(scratch, file, value, reached);
            return .minimal;
        }
        path = names.read(&file.program.zir, value, null, &fields) catch return error.UnsupportedEntry;
    }
    return error.NameTooDeep;
}

pub fn minimalDecl(files: *Files, scratch: Allocator, reached: *std.ArrayList(Namespace)) !ScalarDecl {
    var origin: Origin = .empty;
    const path: names.Path = .init(.{ .import = "std" }, &.{ "process", "Init", "Minimal" });
    return files.bind(.scalar, scratch, files.by_path.values()[0], path, reached, &origin);
}

/// Compare the resolved struct instruction with the one Zig startup uses.
pub fn checkMinimal(files: *Files, scratch: Allocator, file: *const File, value: Inst.Ref, reached: *std.ArrayList(Namespace)) !void {
    if (import_path.stdRelative(file.path) == null) return error.UnsupportedEntry;
    const expected = try files.minimalDecl(scratch, reached);
    if (file != expected.file or value != try file.program.result(expected.decl.value_body orelse return error.UnsupportedEntry)) return error.UnsupportedEntry;
}

fn specialModule(name: []const u8) bool {
    return std.mem.eql(u8, name, "builtin") or std.mem.eql(u8, name, "std") or std.mem.eql(u8, name, "root");
}

/// Even unused imports must be valid ZON. An earlier @embedFile can have
/// supplied the bytes before discovery reached this importer.
pub fn nextZon(files: *Files, gpa: Allocator, failure: *?Diagnostic) !?[]const u8 {
    while (files.zon_observed < files.zon.count()) : (files.zon_observed += 1) {
        const path = files.zon.keys()[files.zon_observed];
        const bytes = files.embeds.get(path) orelse {
            files.missing = .{ .path = path, .kind = .bytes };
            return path;
        };
        files.zon.values()[files.zon_observed] = try Program.parseZon(gpa, path, bytes, failure);
    }
    return null;
}

pub fn zonInput(files: *Files, file: *const File, literal: []const u8) !struct { zoir: *const Zoir, bytes: [:0]const u8, path: []const u8 } {
    const path = file.named.get(literal) orelse file.imports.get(literal) orelse return error.UnsupportedExpression;
    const zoir = files.zon.getPtr(path) orelse return error.UnsupportedExpression;
    if (import_path.isMain(path)) files.observations.root = true;
    return .{ .zoir = zoir, .bytes = files.embeds.get(path).?, .path = path };
}

pub fn embed(files: *Files, arena: Allocator, importer: []const u8, literal: []const u8) ![:0]const u8 {
    // A module name denotes its root file, never a same-named sibling.
    if (std.mem.eql(u8, literal, "builtin")) {
        files.reads_output_mode = true;
        const request = files.modulePlatform(importer);
        const cached = &files.builtin_text[@intFromBool(request.single_threaded)];
        if (cached.*) |bytes| return bytes;
        var target = backend.target(request.abi, files.cpu);
        target.os.version_range.linux.range = files.linux_range;
        target.os.version_range.linux.glibc = files.glibc;
        target.dynamic_linker = target.standardDynamicLinkerPath();
        const text = try builtin_source.generateNewest(arena, .{
            .output_mode = switch (request.output_mode) {
                inline else => |mode| @field(builtin_source.OutputMode, @tagName(mode)),
            },
            .is_test = request.is_test,
            .single_threaded = request.single_threaded,
            .cpu = target.cpu,
            .linux = target,
            .glibc = if (request.link_libc and request.abi == .gnu) files.glibc else null,
            .musl = request.link_libc and request.abi == .musl,
            .start_code = false,
            .pie = request.pie,
            .pic = request.pie,
        }, request.is_test);
        defer arena.free(text);
        cached.* = try arena.dupeSentinel(u8, text, 0);
        return cached.*.?;
    }
    if (specialModule(literal)) return error.UnsupportedImport;
    const named = import_path.lookup(&files.modules, importer, literal);
    const path = named orelse try import_path.embed(arena, importer, literal);
    if (import_path.isMain(path)) files.observations.root = true;
    if (files.embeds.get(path)) |bytes| return bytes;
    if (files.by_path.get(path)) |file| {
        try files.embeds.put(arena, file.path, file.program.tree.source);
        return file.program.tree.source;
    }
    // The snapshot keeps this key after discovery releases the module graph.
    files.missing = .{ .path = if (named != null) try arena.dupe(u8, path) else path, .kind = .bytes };
    return error.MissingFile;
}

pub fn checkPath(path: []const u8) !void {
    if (std.mem.findAny(u8, path, "/\\:\x00") != null or !std.mem.endsWith(u8, path, ".zig")) return error.UnsupportedImport;
}

fn ownerName(files: *const Files, owner: ?usize) []const u8 {
    const index = owner orelse return "std";
    return if (index == 0) files.root_module else files.modules.keys()[index];
}

fn claim(files: *Files, gpa: Allocator, arena: Allocator, path: []const u8, failure: *?Diagnostic) !void {
    const owner: ?usize = if (import_path.stdRelative(path) != null) null else if (import_path.named(path)) |n| files.modules.getIndex(n.module).? else 0;
    const dir = if (owner) |index| switch (index) {
        0 => if (files.overlap) |dirs| dirs.main else files.modules.values()[0].directory orelse return,
        else => files.modules.values()[index].directory orelse return,
    } else files.overlap.?.standard;
    const source = try Io.Dir.path.join(arena, &.{ dir, import_path.packageRelative(path) });
    const entry = try files.owners.getOrPut(arena, source);
    if (!entry.found_existing) {
        entry.value_ptr.* = owner;
        return;
    }
    if (entry.value_ptr.* == owner) return;
    const message = try gpa.print("file exists in modules '{s}' and '{s}'", .{ files.ownerName(entry.value_ptr.*), files.ownerName(owner) });
    const file = gpa.dupe(u8, path) catch |err| {
        gpa.free(message);
        return err;
    };
    failure.* = .forFile(file, .{ .lowering = message });
    return error.ModuleConflict;
}

pub fn enqueue(files: *Files, arena: Allocator, path: []const u8) !void {
    _ = try files.by_path.getOrPut(arena, path);
}

/// The driver owns the batch. Only the consumed prefix is observable, in
/// actual demand order, including on a failed supply or cancellation.
pub const Candidates = struct {
    pub const Item = struct { path: []const u8, input: Input };
    items: [128]Item = undefined,
    len: usize = 0,
    consumed: usize = 0,

    fn take(batch: *Candidates, files: *Files, path: []const u8) bool {
        for (batch.items[batch.consumed..batch.len]) |*item| {
            if (!std.mem.eql(u8, path, item.path)) continue;
            files.supplyLibrary(path, item.input) catch return false;
            const next = &batch.items[batch.consumed];
            if (item != next) std.mem.swap(Item, item, next);
            batch.consumed += 1;
            return true;
        }
        return false;
    }
};

/// A lazy library import can join the observed prefix without unwinding the
/// caller. Leave diagnostics and any additional ZON demands to observe.
fn supplyLibrary(files: *Files, path: []const u8, input: Input) !void {
    const gpa = files.candidates.?.gpa;
    assert(files.overlap == null);
    assert(files.observed == files.by_path.count());
    assert(import_path.stdRelative(path) != null or import_path.named(path) != null);
    assert(!files.by_path.contains(path));
    var failure: ?Diagnostic = null;
    defer if (failure) |d| d.deinit(gpa);
    const file = try File.parse(gpa, path, input, files, .{ .first = &failure });
    errdefer file.destroy();
    if (failure != null) return error.Lowering;
    for (file.imports.values()) |dep| if (import_path.isZon(dep)) return error.MissingFile;
    for (file.named.values()) |dep| if (import_path.isZon(dep)) return error.MissingFile;
    const arena = files.candidates.?.arena;
    try files.by_path.ensureUnusedCapacity(arena, 1);
    // Named modules claim even unused imports. Without ZON or overlap
    // following these imports claims ownership but enqueues no files.
    // A failed candidate's real read may have different imports.
    const claimed = files.owners.count();
    errdefer files.owners.shrinkRetainingCapacity(claimed);
    try files.followImports(gpa, arena, file, .{ .first = &failure });
    files.by_path.putAssumeCapacityNoClobber(file.path, file);
    files.observed += 1;
    files.parsed += 1;
}

/// Body edits usually preserve discovery order. A changed import can
/// move a shared file, so the position is only a hint.
fn lookup(files: *const Files, path: []const u8, index: usize) ?*File {
    assert(files.observed == files.by_path.count());
    if (index < files.observed and std.mem.eql(u8, files.by_path.keys()[index], path)) return files.by_path.values()[index];
    return files.by_path.get(path);
}

/// Own only the last rejected selection's uncommitted files. Taking a file
/// transfers its arena to the new attempt, never its reachability or units.
pub const Retry = struct {
    spare: std.StringHashMapUnmanaged(*File) = .empty,

    pub fn clear(r: *Retry, gpa: Allocator) void {
        var it = r.spare.valueIterator();
        while (it.next()) |file| file.*.destroy();
        r.spare.clearAndFree(gpa);
    }
};

pub fn observe(files: *Files, gpa: Allocator, arena: Allocator, input: Input, previous: *const Files, failure: Program.Diagnostics) !void {
    if (files.missing) |need| {
        files.missing = null;
        if (need.kind == .bytes) {
            if (input != .bytes) return error.ExpectedBytes;
            try files.embeds.put(arena, need.path, try arena.dupeSentinel(u8, input.bytes, 0));
            return;
        }
    }
    const modules = &files.modules;
    const path = files.by_path.keys()[files.observed];
    const file = reuse: {
        const libc_abi: ?std.Target.Abi = if (files.link_libc) files.abi else null;
        const bytes = switch (input) {
            .bytes => |source| source,
            .syntax => |parsed| parsed.tree.source,
        };
        if (previous.lookup(path, files.observed)) |prev| {
            if (prev.program.libc_abi == libc_abi and std.mem.eql(u8, bytes, prev.program.tree.source) and prev.sameImports(modules)) break :reuse prev;
        }
        if (files.retry) |r| if (r.spare.fetchRemove(path)) |entry| {
            const file = entry.value;
            if (file.program.libc_abi == libc_abi and std.mem.eql(u8, bytes, file.program.tree.source) and file.sameImports(modules)) break :reuse file;
            file.destroy();
        };
        files.parsed += 1;
        break :reuse try File.parse(gpa, path, input, files, failure);
    };
    files.by_path.keys()[files.observed] = file.path;
    files.by_path.values()[files.observed] = file;
    files.observed += 1;
    if (failure.first.* != null) return;
    // The main file must keep index zero. Zig claims both roots before
    // following imports breadth-first, std first, so the first conflict
    // identifies the same source even when its dependencies also collide.
    if (files.observed == 1) {
        if ((modules.count() > 1 or files.overlap != null) and import_path.isMain(path)) try files.claim(gpa, arena, path, failure.first);
        if (files.overlap != null) return;
    }
    if (files.overlap != null and files.observed == 2) {
        try files.claim(gpa, arena, path, failure.first);
        try files.followImports(gpa, arena, file, failure);
        return files.followImports(gpa, arena, files.by_path.values()[0], failure);
    }
    try files.followImports(gpa, arena, file, failure);
}

fn followImports(files: *Files, gpa: Allocator, arena: Allocator, file: *const File, failure: Program.Diagnostics) !void {
    // Ownership follows syntactic imports, even unused ones. A new graph can
    // move a module without changing any cached logical import targets.
    const path = file.path;
    const walk_std = files.overlap != null and import_path.stdRelative(path) != null;
    if (walk_std or ((files.modules.count() > 1 or files.overlap != null) and import_path.library(path) == null)) {
        for (file.program.imports) |literal| {
            const target = file.named.get(literal) orelse file.imports.get(literal) orelse continue;
            try files.claim(gpa, arena, target, failure.first);
        }
    }
    // Outside the overlapping directory case, library imports stay lazy.
    for (file.imports.values()) |dep| {
        if (import_path.isZon(dep)) {
            _ = try files.zon.getOrPut(arena, dep);
        } else if (walk_std or import_path.isMain(path)) try files.enqueue(arena, dep);
    }
    for (file.named.values()) |dep| {
        if (import_path.isZon(dep)) _ = try files.zon.getOrPut(arena, dep);
    }
}

pub fn releaseExcept(files: *const Files, gpa: Allocator, keep: *const Files) void {
    for (files.zon.values()[0..files.zon_observed]) |*zoir| zoir.deinit(gpa);
    if (files.retry) |r| r.clear(gpa);
    for (files.by_path.values()[0..files.observed], 0..) |file, index| {
        if (keep.lookup(file.path, index) == file) continue;
        if (files.retry) |r| {
            r.spare.put(gpa, file.path, file) catch file.destroy();
        } else file.destroy();
    }
}
