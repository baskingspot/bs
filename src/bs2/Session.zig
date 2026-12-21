//! One writer, one committed generation. No caller source or scratch borrow
//! escapes begin. Jobs and completions live in worker arenas, so cancellation needs no
//! worker drain. Only finish can replace the last successful generation.

const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;
const builtin = @import("builtin");

const Atom = @import("atom").Atom;
const Data = @import("atom").Data;
const Pointer = @import("atom").Pointer;
const TextReloc = @import("atom").TextReloc;
const backend = @import("backend");
const call_borrow = @import("call_borrow");
const compile_log = @import("compile_log");
const Diagnostic = @import("diagnostic").Diagnostic;
const NamespaceErrors = @import("diagnostic").NamespaceErrors;
const elf = @import("elf");
const elf_relocatable = @import("elf_relocatable");
const error_flow = @import("error_flow");
const frontend = @import("frontend");
const import_path = @import("import_path");
const ir = @import("ir");
const namespace = @import("local_namespace");
const module_asm = @import("module_asm");
const objects = @import("objects");
const scheduler = @import("scheduler");
const Location = @import("source").Location;
const runner = @import("test_runner");

const Comptime = @import("Comptime.zig");
const comptime_reference = @import("comptime_reference.zig");
const constant_data = @import("constant_data.zig");
const Files = @import("Files.zig");
const math_symbols = @import("math_symbols.zig");
const Program = @import("Program.zig");
const Sema = @import("Sema.zig");
const test_start = @import("test_start.zig");
const session_tests = @import("tests.zig");
const TypeFailure = @import("TypeFailure.zig");
const x86 = @import("x86.zig");

pub const Session = @This();
const Scheduler = scheduler.Scheduler(*const ir.Function, []const u8);
const Allocator = std.mem.Allocator;
pub const Source = Files.Source;
pub const library = import_path.library;

// Bind the pinned release through the program's std so its type and
// methods have the same identity as in an ordinary imported declaration.
const builtin_source = blk: {
    const v = builtin.zig_version;
    break :blk std.fmt.comptimePrint(
        \\pub const zig_version: @import("std").SemanticVersion = .{{ .major = {d}, .minor = {d}, .patch = {d} }};
        \\pub const zig_version_string = "{s}";
    , .{ v.major, v.minor, v.patch, builtin.zig_version_string });
};

pub const TestSelection = union(enum) {
    filters: []const []const u8,
    /// Valid only for the same root source and language that produced this ZIR.
    root_decl: frontend.Zir.Inst.Index,
    /// Exact namespace and test name within file zero, without the file stem.
    nested_name: []const u8,
};

gpa: Allocator,
abi: std.Target.Abi,
linux_range: std.SemanticVersion.Range,
cpu: *const std.Target.Cpu.Model,
jobs: Scheduler,
committed: ?Snapshot,
retry: Files.Retry,
state: union(enum) {
    idle,
    discovering: struct {
        snapshot: Snapshot,
        selection: ?TestSelection = null,
        queue: ?Snapshot.Queue = null,
    },
    relink,
    building: Snapshot,
},
/// Owned until the next request, explicit cancel or deinit.
diagnostic: ?Diagnostic,
/// Object drivers can collect ordinary errors and independent specialized
/// namespace failures, bounded by Program.Diagnostics.limit and NamespaceErrors.limit.
collect_object_errors: bool = false,
extra_diagnostics: std.ArrayList(Diagnostic) = .empty,
/// Leading diagnostics in frontend order, before Sema demand order.
frontend_count: usize = 0,
/// Optional caller storage for the declaration under analysis when no
/// precise span exists. An empty or short buffer leaves failed_decl null.
/// The result borrows this buffer until the next request or cancellation.
failure_path: []u8,
failed_decl: ?struct { file: []const u8, location: Location },

pub fn init(gpa: Allocator) Session {
    return .{
        .gpa = gpa,
        .abi = Files.empty.abi,
        .linux_range = Files.empty.linux_range,
        .cpu = Files.empty.cpu.model,
        .jobs = .empty,
        .committed = null,
        .retry = .{},
        .state = .idle,
        .diagnostic = null,
        .failure_path = &.{},
        .failed_decl = null,
    };
}

const Unit = struct {
    file: []const u8,
    alignment: ?u32,
    source: []const u8,
    instance_quota: u32,
    reads: []const Program.Read,
    scalars: []const Sema.ScalarRead,
    imports: []const Sema.ImportRead,
    line: u32,
    // Only @src bakes the declaration's absolute position into the code.
    observed_column: ?u32,
    rows: []const Atom.Row,
    undefined_rip: ?usize,
    // One runtime binding per relocation, followed by query-only dependencies.
    // For evaluated units these and the frame are valid only until finish.
    dependencies: []const Sema.Dependency,
    relocations: []TextReloc,
    aliases: std.ArrayList(Atom.Alias) = .empty,
    retention: Sema.Retention,
    frame: ?*const call_borrow.Frame,
    evaluated: bool,
    reads_error_codes: bool,
    reads_output_mode: bool,
    panic_use: Sema.PanicUse,
    state: Scheduler.State,
    may_io: bool = true,

    fn saveCode(u: *Unit, arena: Allocator, code: x86.Code) !void {
        u.state = .{ .done = try arena.dupe(u8, code.bytes) };
        u.rows = try arena.dupe(Atom.Row, code.rows);
        u.undefined_rip = code.undefined_rip;
        for (u.relocations, code.rel32) |*r, offset| r.offset = offset;
    }

    pub fn bindings(u: *const Unit) []const Sema.Dependency {
        return u.dependencies[0..u.relocations.len];
    }

    // A different call can trigger the whole-frame check. Prefer the call
    // that may have published a stack address when it has a source site.
    fn escapeSite(u: *const Unit, frame: call_borrow.Frame.Summary, fallback: Location) Location {
        const call = frame.guarded_call orelse return fallback;
        const binding = u.frame.?.calls[call].binding orelse return fallback;
        const dep = &u.bindings()[binding];
        return dep.check_expanded orelse dep.check_retention orelse fallback;
    }

    pub fn queries(u: *const Unit) []const Sema.Dependency {
        return u.dependencies[u.relocations.len..];
    }

    fn valid(u: Unit, source: []const u8, decl: Program.Decl) bool {
        if (u.observed_column) |column| {
            if (u.line != decl.src_line + 1 or column != decl.src_column) return false;
        }
        // Runtime bindings record signatures, not the bodies read by comptime.
        return !u.evaluated and std.mem.eql(u8, u.source, source);
    }
};

const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    pending: std.heap.ArenaAllocator,
    files: Files = .empty,
    units: std.array_hash_map.String(Unit) = .empty,
    data: std.array_hash_map.String(Data) = .empty,
    output: enum { object, library, explicit, implicit },
    entry: ?[]const u8,
    startup: elf.Startup = .plain,
    tests: ?[]const runner.Test = null,
    test_symbols: []const []const u8 = &.{},
    test_allocator: ?test_start.Hooks = null,
    math: math_symbols.Runtime = .none,
    data_exports: bool = false,
    deferred_retention: std.array_hash_map.String(Location) = .empty,
    reused: usize = 0,

    // Both arenas start with short strings or small lists. Give them room
    // for the first declarations without a series of tiny GPA allocations.
    // Freeing the last allocation rewinds the cursor but keeps the chunk.
    fn reserve(arena: *std.heap.ArenaAllocator) !Allocator {
        const a = arena.allocator();
        a.free(try a.alloc(u8, 4096));
        return a;
    }

    fn demandExtern(s: *Snapshot, name: []const u8) void {
        const names = std.StaticStringMap(math_symbols.Runtime).initComptime(math_symbols.symbols(ir.FloatUnary));
        const required = names.get(name) orelse return;
        if (!s.math.includes(required)) s.math = required;
    }

    fn release(s: *Snapshot, keep: *const Files) void {
        s.files.releaseExcept(s.arena.child_allocator, keep);
        s.units.deinit(s.arena.child_allocator);
        s.pending.deinit();
        s.arena.deinit();
    }

    const Work = union(enum) {
        function: struct { decl: Files.Decl, quota: u32 = 0 },
        test_root: struct { decl: Files.Decl, name: []const u8 },
    };
    const Queue = struct {
        // The two per-function maps grow throughout discovery. Return their
        // old backing arrays instead of keeping every capacity in an arena.
        gpa: Allocator,
        scratch: Allocator,
        failure: Program.Diagnostics,
        selection: ?TestSelection,
        main: ?Program.Main = null,
        work: std.array_hash_map.String(Work) = .empty,
        literals: std.StringHashMapUnmanaged(struct { symbol: []const u8, offset: u32 = 0 }) = .empty,
        roots: std.ArrayList(usize) = .empty,
        ready_root: ?usize = null,
        retry: ?usize = null,
        initializers: Sema.Initializers = .{},
        functions: std.ArrayList(usize) = .empty,
        tests: std.ArrayList(runner.Test) = .empty,
        symbols: std.ArrayList([]const u8) = .empty,
        seen_files: std.ArrayList(bool) = .empty,
        seen_nested: std.AutoHashMapUnmanaged(struct { usize, frontend.Zir.Inst.Index }, void) = .empty,
        seen_factories: std.StringHashMapUnmanaged(void) = .empty,
        checks: std.ArrayList(struct { file: *const Files.File, index: frontend.Zir.Inst.Index, enclosing: ?Files.Decl.Enclosing = null }) = .empty,
        checked: usize = 0,
        tables: std.ArrayList(constant_data.GlobalTable) = .empty,
        assembly: module_asm.Symbols = .empty,
        data_aliases: std.StringHashMapUnmanaged(std.ArrayList([]const u8)) = .empty,
        weak_exports: std.array_hash_map.String([]const u8) = .empty,
        logs: compile_log.Logs = .{},
        namespace_errors: NamespaceErrors,
        needs_error_table: bool = false,
        needs_error_names: bool = false,
        panic_use: Sema.PanicUse = .{},

        fn startEvaluation(q: *Queue, scratch: Allocator, symbols: Allocator) Comptime {
            var evaluation = Comptime.init(q.gpa, scratch, symbols);
            evaluation.log.previous = &q.logs;
            if (q.failure.extra != null) evaluation.namespace_errors = &q.namespace_errors;
            return evaluation;
        }

        fn addUnit(q: *Queue, s: *Snapshot, key: []const u8, unit: Unit) !void {
            try s.units.put(q.gpa, key, unit);
            // A replayed leaf still demands this revision's root handler.
            q.panic_use.safety = q.panic_use.safety or unit.panic_use.safety;
            q.panic_use.call = q.panic_use.call or unit.panic_use.call;
            q.panic_use.sentinel = q.panic_use.sentinel or unit.panic_use.sentinel;
        }

        fn demandPanic(q: *Queue, s: *Snapshot, session: *Session, scratch: Allocator) !bool {
            if (q.panic_use == Sema.PanicUse{} or s.files.is_test) return false;
            const root = s.files.by_path.values()[0];
            const decl = root.declaration(root.program.decls.getIndex("panic") orelse return false);
            if (!decl.decl.is_pub) return false;
            const a = s.arena.allocator();
            var evaluation = Comptime.init(session.gpa, scratch, a);
            var sema = Sema.init(scratch, a, &s.files, decl, &evaluation);
            const handler = sema.panicHandler(q.panic_use) catch |err| {
                if (err != error.MissingFile) try session.saveFailure(&sema, err);
                return err;
            };
            try q.demand(handler orelse return false, 0);
            q.panic_use = .{};
            return true;
        }

        // A declaration and its @export aliases share one defining cell.
        fn exportData(q: *Queue, s: *Snapshot, root: Files.Decl) !void {
            const p = &root.file.program;
            const a = s.arena.allocator();
            var evaluation = Comptime.init(s.arena.child_allocator, q.scratch, a);
            var sema = Sema.init(q.scratch, a, &s.files, root, &evaluation);
            // Aliases already checked the type at the builtin call site.
            if (root.decl.linkage == .@"export") {
                sema.checkDataType(root.decl, root.decl.src_node) catch |err| {
                    if (sema.diagnostic) |d| q.failure.first.* = try d.clone(q.gpa);
                    return err;
                };
            }
            if (root.decl.type_body) |body| if (body.len == 2 and p.tag(body[0]) == .decl_val) {
                return s.data.put(a, root.symbol, try sema.enumExport());
            };
            return constant_data.globals(a, q.scratch, &s.files, &s.data, &q.tables, .{
                .decl = root,
                .global = p.global(root.decl, null, null) catch |err| {
                    if (err == error.UnsupportedDeclaration) {
                        const failure: TypeFailure = .{ .file = root.file, .arena = q.scratch };
                        if (try failure.call(root.decl)) |d| q.failure.first.* = try d.clone(q.gpa);
                    }
                    return err;
                },
            });
        }

        fn addExport(q: *Queue, s: *Snapshot, root: Files.Decl) !void {
            if (s.data.contains(root.symbol)) return error.DuplicateSymbol;
            if (root.file.program.exportedData(root.decl)) {
                if (root.enclosing != null) return error.UnsupportedDeclaration;
                if (q.work.contains(root.symbol)) return error.DuplicateSymbol;
                return q.exportData(s, root);
            }
            const slot = try q.work.getOrPut(q.gpa, root.symbol);
            if (slot.found_existing) return error.DuplicateSymbol;
            if (q.selection != null) try q.roots.append(q.scratch, slot.index);
            slot.value_ptr.* = .{ .function = .{ .decl = root } };
        }

        fn checkDecl(q: *Queue, file: *const Files.File, decl: Program.Decl) !void {
            file.program.checkDecl(decl) catch |err| {
                if (err == error.OutOfMemory) return err;
                const issue = try file.program.alignmentIssue(decl);
                const span = file.program.tree.nodeToSpan(if (issue) |a| a.node else decl.src_node);
                const d = Sema.sourceDiagnostic(file, span, if (issue) |a| a.reason else .{ .declaration_failure = err });
                q.failure.first.* = try d.clone(q.gpa);
                return err;
            };
        }

        fn exports(q: *Queue, s: *Snapshot, file: *const Files.File) !void {
            if (file.export_count == 0) return;
            if (q.selection != null) try q.work.ensureUnusedCapacity(q.gpa, file.export_count);
            for (file.program.decls.values(), 0..) |decl, index| {
                if (decl.linkage != .@"export") continue;
                // After a bad initializer, check the remaining independent
                // exports without emitting any more data or demanding code.
                if (file.program.exportedData(decl)) if (try comptime_reference.diagnose(q.scratch, file, decl)) |d| {
                    if (q.failure.first.* == null) {
                        q.failure.first.* = try d.clone(q.gpa);
                        if (q.failure.extra == null) return error.TypeMismatch;
                    } else {
                        const extra = q.failure.extra.?;
                        try extra.ensureUnusedCapacity(q.gpa, 1);
                        extra.appendAssumeCapacity(try d.clone(q.gpa));
                        if (extra.items.len + 1 == Program.Diagnostics.limit) return error.TypeMismatch;
                    }
                };
                if (q.failure.first.* != null) continue;
                // Diagnose function alignment with its body, in export order.
                // Failing discovery here would hide all other object errors.
                if (s.output != .object or !file.program.isFunctionDecl(decl) or try file.program.alignmentIssue(decl) == null)
                    try q.checkDecl(file, decl);
                try q.addExport(s, file.declaration(index));
            }
            if (q.failure.first.* != null) return error.TypeMismatch;
        }

        fn reach(q: *Queue, s: *Snapshot, index: usize, container: frontend.Zir.Inst.Index, name: ?[]const u8) !void {
            // File indices stay dense as discovery resumes. Only nested
            // namespaces need a lookup by both file and ZIR instruction.
            if (container == .main_struct_inst) {
                if (index >= q.seen_files.items.len) {
                    try q.seen_files.appendNTimes(q.scratch, false, s.files.by_path.count() - q.seen_files.items.len);
                }
                if (q.seen_files.items[index]) return;
                q.seen_files.items[index] = true;
            } else if ((try q.seen_nested.getOrPut(q.scratch, .{ index, container })).found_existing) return;
            const file = s.files.by_path.values()[index];
            const zir = &file.program.zir;
            // A type pointer can retain only the container identity. Null
            // means file scope to discovery, so recover the path if the
            // container has work to schedule. Anonymous types need no path
            // just to read a member.
            const owner: ?[]const u8 = if (container == .main_struct_inst) null else name orelse blk: {
                for (zir.typeDecls(container)) |i| {
                    const decl = zir.getDeclaration(i);
                    if (decl.linkage == .@"export" or decl.kind == .@"comptime") break;
                    if (q.selection != null and (decl.kind == .@"test" or decl.kind == .decltest or decl.kind == .unnamed_test)) break;
                } else return;
                var parts: [64][]const u8 = undefined;
                const path = try namespace.containerPath(zir, container, &parts);
                break :blk try std.mem.join(q.scratch, ".", path.names);
            };
            if (owner == null) {
                // Importing std as a dependency does not start a second runtime.
                // When std itself is under test, its file checks are roots too.
                if (index == 0 or !std.mem.eql(u8, file.path, import_path.std_prefix ++ "std.zig")) {
                    for (file.program.checks) |i| try q.checks.append(q.scratch, .{ .file = file, .index = i });
                }
            } else {
                for (zir.typeDecls(container)) |i| {
                    const decl = zir.getDeclaration(i);
                    if (decl.linkage != .@"export" and decl.kind != .@"comptime") continue;
                    const enclosing: Files.Decl.Enclosing = .{ .owner = container, .prefix = try q.scratch.print("{s}:{s}", .{ file.path, owner.? }), .source = null, .factory = null };
                    if (decl.kind == .@"comptime") {
                        try q.checks.append(q.scratch, .{ .file = file, .index = i, .enclosing = enclosing });
                    } else {
                        try q.checkDecl(file, decl);
                        const method = namespace.method(zir, i) orelse return error.UnsupportedDeclaration;
                        if (std.mem.findScalar(u8, method.name, ':') != null) return error.UnsupportedName;
                        var function: Files.Decl = .init(file, method.decl, method.name);
                        function.enclosing = enclosing;
                        try q.addExport(s, function);
                    }
                }
            }
            try q.discover(s, .init(index, container, owner));
        }

        fn discover(q: *Queue, s: *Snapshot, ns: Files.Namespace) !void {
            const selection = q.selection orelse return;
            const index = ns.file;
            const container = ns.container;
            const owner = ns.name;
            const file = s.files.by_path.values()[index];
            const zir = &file.program.zir;
            // The module under test can be std itself. Keep one file identity
            // for imports and symbols, but report module-relative test names.
            const path = if (import_path.stdRelative(s.files.by_path.keys()[0]) != null)
                import_path.stdRelative(file.path) orelse return
            else if (import_path.isMain(file.path)) file.path else return;
            if (owner == null) try q.exports(s, file);
            const a = s.arena.allocator();
            const tests = switch (selection) {
                .filters => |filters| try runner.discoverNamespace(a, zir, index, path, container, owner, filters),
                .nested_name => |name| blk: {
                    if (index != 0 or owner == null) return;
                    const offset = path.len - Io.Dir.path.extension(path).len + 1;
                    const candidates = try runner.discoverNamespace(a, zir, index, path, container, owner, &.{});
                    for (candidates, 0..) |t, i| {
                        if (std.mem.eql(u8, t.name[offset..], name)) break :blk candidates[i..][0..1];
                    }
                    return;
                },
                .root_decl => |decl| blk: {
                    if (index != 0 or owner != null) return;
                    break :blk try runner.discoverRoot(a, zir, path, decl);
                },
            };
            for (tests) |t| {
                // Dots in quoted identifiers and test strings can give two
                // different namespace boundaries the same display name.
                const symbol = if (ns.test_scope) |scope|
                    try a.print(":factory-test:{d}:{s}:{s}", .{ scope.prefix.len, scope.prefix, t.name[t.function_start..] })
                else if (owner) |name|
                    try a.print(":nested:{s}:{d}:{s}", .{ file.path, name.len, t.name })
                else
                    try a.print(":test:{s}:{s}", .{ file.path, t.name });
                try q.symbols.append(a, symbol);
                try q.roots.append(q.scratch, q.work.count());
                var target: Files.Decl = .init(file, zir.getDeclaration(t.decl), symbol);
                if (ns.test_scope) |scope| {
                    target.enclosing = scope.*;
                } else if (owner) |name| {
                    target.enclosing = .{ .owner = container, .prefix = try q.scratch.print("{s}:{s}", .{ file.path, name }), .source = null, .factory = null };
                }
                try q.work.put(q.gpa, symbol, .{ .test_root = .{ .decl = target, .name = t.name[t.function_start..] } });
            }
            try q.tests.appendSlice(a, tests);
        }

        fn follow(q: *Queue, s: *Snapshot, sema: *const Sema, targets: *std.ArrayList(Sema.Target)) !void {
            // An analysis that still needs input will restart from scratch.
            // Publish its output only when we also follow its dependencies.
            try q.logs.collect(q.scratch, sema.evaluation.log);
            if (q.namespace_errors.first()) |err| return err;
            for (sema.export_aliases.keys(), sema.export_aliases.values()) |name, target| {
                if (!target.file.program.isFunctionDecl(target.decl)) {
                    const a = s.arena.allocator();
                    if (!s.data.contains(target.symbol)) try q.exportData(s, target);
                    const aliases = try q.data_aliases.getOrPut(q.scratch, target.symbol);
                    if (!aliases.found_existing) aliases.value_ptr.* = .empty;
                    try aliases.value_ptr.append(a, try a.dupe(u8, name));
                    continue;
                }
                if (q.assembly.contains(name)) return error.DuplicateSymbol;
                try q.assembly.put(q.scratch, name, .{ .global = true, .function = true, .target = target.symbol });
                try q.demand(target, 0);
            }
            try sema.orderedTargets(targets);
            for (targets.items) |target| for (target) |ns| {
                // Sema already ran the specialized namespace's checks.
                if (ns.test_scope) |scope| {
                    if (!(try q.seen_factories.getOrPut(q.scratch, scope.prefix)).found_existing) try q.discover(s, ns);
                } else try q.reach(s, ns.file, ns.container, ns.name);
            };
            // Rebinding a layout may reuse the caller even when a new export
            // or comptime block appeared in the record's namespace.
            for (sema.reads.items) |read| {
                if (read.fact != .record) continue;
                const r = read.fact.record;
                if (!r.fileOwned() or r.inst == .main_struct_inst) continue;
                const file = s.files.by_path.getIndex(r.file).?;
                if (s.files.by_path.values()[file].program.zir.typeDecls(r.inst).len != 0)
                    try q.reach(s, file, r.inst, r.name);
            }
            for (sema.evaluation.queries.items) |decl| try q.demand(decl, 0);
        }

        fn demand(q: *Queue, decl: Files.Decl, quota: u32) !void {
            if (decl.decl.linkage == .@"extern") return;
            // Consecutive callers often demand the same callee.
            const keys = q.work.keys();
            if (quota == 0 and keys.len != 0 and std.mem.eql(u8, keys[keys.len - 1], decl.symbol)) return;
            const slot = try q.work.getOrPut(q.gpa, decl.symbol);
            if (slot.found_existing) {
                const pending = &slot.value_ptr.function;
                pending.quota = @max(pending.quota, quota);
                return;
            }
            slot.value_ptr.* = .{ .function = .{ .decl = decl, .quota = quota } };
            if (q.selection != null) try q.functions.append(q.scratch, slot.index);
        }

        // A row can point at a table with relocations of its own. Materialize
        // those targets before publishing the array, even on a text hit.
        fn linkedArray(q: *Queue, s: *Snapshot, writer: *Sema, array: Program.Array) !void {
            const a = s.arena.allocator();
            var addresses: std.ArrayList(constant_data.Address) = .empty;
            var data = try constant_data.linkedArray(writer, &addresses, &q.tables, array);
            if (addresses.items.len == 0) {
                try data.validate();
                return s.data.put(a, writer.caller.symbol, data);
            }
            const pointers = try a.alloc(Pointer, data.pointers.len + addresses.items.len);
            @memcpy(pointers[0..data.pointers.len], data.pointers);
            for (addresses.items, pointers[data.pointers.len..]) |address, *ptr| {
                if (address != .evaluated) return error.UnsupportedSignature;
                const binding = address.evaluated.binding;
                const target = switch (binding.dependency.kind) {
                    .global => |g| blk: {
                        if (binding.decl.decl.is_threadlocal) return error.RuntimeArgument;
                        try constant_data.globals(a, q.scratch, &s.files, &s.data, &q.tables, .{ .decl = binding.decl, .global = g, .sema = writer });
                        break :blk binding.decl.symbol;
                    },
                    .literal_aggregate => |literal| blk: {
                        const name = if (binding.dependency.target != null) binding.decl.symbol else literal.symbol orelse return error.UnsupportedSignature;
                        try q.table(s, name, literal, writer.queries.items);
                        break :blk name;
                    },
                    else => return error.UnsupportedSignature,
                };
                ptr.* = .{ .offset = address.evaluated.offset, .target = target, .target_offset = address.evaluated.target_offset, .encoding = .abs64 };
            }
            std.mem.sort(Pointer, pointers, {}, constant_data.Table.lessThan);
            data.pointers = pointers;
            try data.validate();
            try s.data.put(a, writer.caller.symbol, data);
        }

        // Like an array binding, replay reuses the caller's displacement
        // but materializes this revision's bytes and targets exactly once.
        fn table(q: *Queue, s: *Snapshot, symbol: []const u8, init_data: constant_data.Table, queries: []const Sema.Binding) anyerror!void {
            const a = s.arena.allocator();
            // Insert children before taking a slot that growth could invalidate.
            for (init_data.slots) |field| if (field.target == .named) {
                const child = field.target.named;
                try q.table(s, child.symbol.?, child.*, &.{});
            };
            const slot = try s.data.getOrPut(a, symbol);
            if (slot.found_existing) return;
            const pointers = try a.alloc(Pointer, init_data.slots.len);
            for (pointers, init_data.slots) |*ptr, field| {
                ptr.* = switch (field.target) {
                    .callback => |query| blk: {
                        const decl = queries[query].decl;
                        try q.demand(decl, 0);
                        break :blk .{ .offset = field.offset, .target = decl.symbol, .target_offset = 0, .encoding = .callback64 };
                    },
                    .evaluated => |target| .{ .offset = field.offset, .target = target, .target_offset = 0, .encoding = .callback64 },
                    .named => |child| .{ .offset = field.offset, .target = child.symbol.?, .target_offset = 0, .encoding = .abs64 },
                    .interior => |offset| blk: {
                        if (field.string_descriptor) {
                            const len = std.mem.readInt(u64, init_data.bytes[field.offset + 8 ..][0..8], .little);
                            const bytes = init_data.bytes[offset..][0..len];
                            const entry = try q.literals.getOrPut(q.scratch, bytes);
                            if (!entry.found_existing) {
                                // The table may belong to a temporary lowering arena.
                                entry.key_ptr.* = try q.scratch.dupe(u8, bytes);
                                entry.value_ptr.* = .{ .symbol = symbol, .offset = offset };
                            }
                            break :blk .{ .offset = field.offset, .target = entry.value_ptr.symbol, .target_offset = entry.value_ptr.offset, .encoding = .abs64 };
                        }
                        break :blk .{ .offset = field.offset, .target = symbol, .target_offset = offset, .encoding = .abs64 };
                    },
                };
            }
            slot.value_ptr.* = try init_data.encodeTable(a, symbol, pointers);
        }

        fn next(q: *Queue, i: usize) ?usize {
            if (q.retry) |index| {
                q.retry = null;
                return index;
            }
            if (q.selection == null) return if (i < q.work.count()) i else null;
            // Zig 0.17 swap-removes the first ready function. The next
            // declaration is already at the head when this body adds roots.
            if (q.functions.items.len != 0) return q.functions.swapRemove(0);
            const root = q.ready_root orelse q.roots.pop() orelse return null;
            q.ready_root = q.roots.pop();
            return root;
        }
    };

    fn roots(s: *Snapshot, selection: ?TestSelection, failure: Program.Diagnostics) !Queue {
        const scratch = try reserve(&s.pending);
        s.files.discovery = .{ .arena = scratch };
        var queue: Queue = .{
            .gpa = s.arena.child_allocator,
            .scratch = scratch,
            .selection = selection,
            .failure = failure,
            .namespace_errors = .{ .arena = scratch },
        };
        errdefer queue.work.deinit(queue.gpa);
        try queue.reach(s, 0, .main_struct_inst, null);
        if (failure.first.* != null) {
            // Partial ZIR: diagnose bodies with the files in hand, without
            // emitting data or replacing the frontend's primary error.
            for (s.files.by_path.values()) |file| {
                for (file.program.decls.values(), 0..) |decl, i| {
                    if (decl.linkage == .@"export" and file.program.isFunctionDecl(decl))
                        try queue.demand(file.declaration(i), 0);
                }
            }
            return queue;
        }
        // An isolated file lacks the suite's references to its named types.
        // Reach direct containers along the requested path. Computed types
        // still require actual evaluation of the file's comptime code.
        if (selection != null and selection.? == .nested_name) {
            const name = selection.?.nested_name;
            const zir = &s.files.by_path.values()[0].program.zir;
            var parent: frontend.Zir.Inst.Index = .main_struct_inst;
            var rest = name;
            while (queue.tests.items.len == 0) {
                for (zir.typeDecls(parent)) |i| {
                    const decl = zir.getDeclaration(i);
                    const child = namespace.container(zir, decl) orelse continue;
                    const tail = std.mem.cutPrefix(u8, rest, zir.nullTerminatedString(decl.name)) orelse continue;
                    rest = std.mem.cutPrefix(u8, tail, ".") orelse continue;
                    parent = child;
                    try queue.reach(s, 0, child, name[0 .. name.len - rest.len - 1]);
                    break;
                } else break;
            }
        }
        if (selection == null) {
            // Reserve all known roots together. Test discovery instead adds
            // exports one namespace at a time as it reaches files.
            var count: usize = 0;
            for (s.files.by_path.values()) |file| count += file.export_count;
            try queue.work.ensureTotalCapacity(queue.gpa, count);
            for (s.files.by_path.values()) |file| try queue.exports(s, file);
            const exported = if (s.entry) |name| queue.work.get(name) else null;
            if (exported) |entry| {
                const function = entry.function.decl;
                const signature = (try function.file.program.function(function.decl, &.{})).signature;
                if (signature.variadic or signature.count != 0 or signature.result != .scalar or signature.result.scalar != .integer) return error.UnsupportedEntry;
            } else switch (s.output) {
                .explicit => return error.MissingEntry,
                .implicit => if (!try s.demandMain(&queue)) return error.MissingEntry,
                .object, .library => _ = try s.demandMain(&queue),
            }
        }
        try s.units.ensureTotalCapacity(queue.gpa, queue.work.count());
        return queue;
    }

    // The specialized Linux startup bypasses analysis of std.start. Recover
    // its lookup and inline sites from the pinned library at compiler build time.
    fn startupSite(comptime prefix: []const u8, comptime expr: []const u8, comptime token: u8) Diagnostic.Note {
        return comptime blk: {
            @setEvalBranchQuota(500000);
            const source = @embedFile("std_start");
            const start = std.mem.find(u8, source, prefix ++ expr).? + prefix.len;
            const main = start + std.mem.findScalar(u8, expr, token).?;
            const loc = std.zig.findLineColumn(source, main);
            break :blk .{
                .file = null,
                .location = .{ .line = loc.line + 1, .column = loc.column + 1 },
                .span = .{ .start = start, .main = main, .end = start + expr.len },
                .message = "called inline here",
            };
        };
    }

    fn unavailableMain(s: *Snapshot, queue: *Queue, main: ?Program.Decl) !bool {
        if (s.output != .implicit) return false;
        const root = s.files.by_path.values()[0];
        const tree = root.program.tree;
        const span = if (main) |decl| tree.nodeToSpan(switch (tree.nodeTag(decl.src_node)) {
            .fn_decl => tree.nodeData(decl.src_node).node_and_node[0],
            else => decl.src_node,
        }) else tree.tokenToSpan(0);
        const lookup = startupSite("const fn_info = @typeInfo(@TypeOf(", "root.main", '.');
        const d: Diagnostic = .{
            .file = import_path.std_prefix ++ "start.zig",
            .location = lookup.location,
            .span = lookup.span,
            .file_only = false,
            .reason = if (main != null) .{ .lookup = .{ .err = error.PrivateFunction, .name = "main" } } else .{
                .lowering = try queue.scratch.print("root source file struct '{s}' has no member named 'main'", .{Io.Dir.path.stem(root.path)}),
            },
            .notes = &.{
                .{
                    .file = root.path,
                    .location = root.program.lines.location(span.main).?,
                    .span = .{ .start = span.start, .main = span.main, .end = span.end },
                    .message = if (main != null) "declared here" else "struct declared here",
                },
                startupSite("return ", "callMain(argv[0..argc], env_block)", '('),
                startupSite("std.process.exit(", "callMainWithArgs(argc, argv, envp)", '('),
            },
        };
        queue.failure.first.* = try d.clone(queue.gpa);
        return false;
    }

    // Zig's startup also reaches a public root main in objects and static
    // libraries. Only a default executable requires it.
    fn demandMain(s: *Snapshot, queue: *Queue) !bool {
        const root = s.files.by_path.values()[0];
        if (root.program.decls.get("_start")) |start| if (start.is_pub) return false;
        const main = root.declaration(root.program.decls.getIndex("main") orelse return s.unavailableMain(queue, null));
        if (!main.decl.is_pub) return s.unavailableMain(queue, main.decl);
        if (main.decl.linkage != .normal) return false;
        if (queue.work.contains("_start")) return error.DuplicateSymbol;
        try queue.checkDecl(root, main.decl);
        queue.main = try root.program.mainParameter(main.decl);
        const result = if (queue.main) |m| m.result else (try root.program.function(main.decl, &.{})).signature.result;
        switch (result) {
            .wide, .extended, .optional_wide, .record, .tagged, .optional_tagged, .optional_record, .const_record_ptr, .array, .slice, .optional_slice, .single, .optional_single, .callback, .optional_callback, .descriptor_ptr, .bare_error, .optional_error, .optional_union, .error_wide, .error_vector, .error_single, .error_optional_single, .error_slice, .error_record, .error_array, .error_tagged => return error.UnsupportedEntry,
            .error_comptime => return error.UnsupportedEntry,
            .bare_status => unreachable,
            .never, .plain_void => {}, // Only void reaches startup again, with zero.
            .error_void, .error_never => s.startup.result = .error_void,
            .scalar, .error_scalar => {
                const ty = if (result == .scalar) result.scalar else result.error_scalar.payload;
                if (ty != .integer or ty.integer != ir.Width.byte.integer()) return error.UnsupportedEntry;
                if (result == .error_scalar) s.startup.result = .error_status;
            },
        }
        s.entry = main.symbol;
        // A parameter can name either the stack ABI or a normal Zig record.
        // Resolve aliases before scheduling the first function.
        if (queue.main == null) try queue.demand(main, 0);
        return true;
    }

    fn processStart(s: *Snapshot, session: *Session, queue: *Queue, result: Program.Result) !Files.Decl {
        const source = @embedFile("process_start.zig");
        const bytes: [:0]const u8 = switch (result) {
            .plain_void, .never => source ++ "const fallible = false; const status = false;",
            .scalar => source ++ "const fallible = false; const status = true;",
            .error_void, .error_never => source ++ "const fallible = true; const status = false;",
            .error_scalar => source ++ "const fallible = true; const status = true;",
            else => unreachable, // checked by demandMain
        };
        const path = import_path.process_start;
        if (!s.files.by_path.contains(path)) {
            const a = s.arena.allocator();
            try s.files.enqueue(a, path);
            const previous = if (session.committed) |*prev| &prev.files else &Files.empty;
            try s.files.observe(session.gpa, a, .{ .bytes = bytes }, previous, .{ .first = &session.diagnostic });
        }
        const index = s.files.by_path.getIndex(path).?;
        try queue.reach(s, index, .main_struct_inst, null);
        const file = s.files.by_path.values()[index];
        // The wrapper receives Minimal and returns a plain exit status. Its
        // call to the application uses the ordinary Zig record convention.
        s.startup.result = .status;
        queue.main = null;
        return file.declaration(file.program.decls.getIndex("start").?);
    }

    // Check pending functions against the files in hand without publishing
    // units. A successful caller can still expose an error in a specialization.
    // Bound additional work even if every specialization creates another.
    fn remainingFunctions(s: *Snapshot, session: *Session, queue: *Queue, start: usize, temporary: *std.heap.ArenaAllocator) !void {
        errdefer session.clearDiagnostic();
        const a = s.arena.allocator();
        const scratch = temporary.allocator();
        const limit = queue.work.count() + Program.Diagnostics.limit;
        var i = start;
        while (i < queue.work.count()) : (i += 1) {
            const f = queue.work.values()[i].function;
            _ = temporary.reset(.retain_capacity);
            s.files.reads_output_mode = false;
            var evaluation = queue.startEvaluation(scratch, a);
            evaluation.budget.branches.raise(f.quota);
            var sema = Sema.init(scratch, a, &s.files, f.decl, &evaluation);
            _ = sema.analyze(null) catch |err| {
                if (try session.collectFailure(queue, &sema, err)) break;
                continue;
            };
            try queue.logs.collect(queue.scratch, evaluation.log);
            for (sema.bindings.items) |binding| {
                if (queue.work.count() >= limit) break;
                if (binding.dependency.kind == .call) try queue.demand(binding.decl, binding.dependency.instance_quota);
            }
        }
    }

    fn prepare(s: *Snapshot, session: *Session, queue: *Queue, temporary: *std.heap.ArenaAllocator, emission: Emission) !?Files.Need {
        const a = s.arena.allocator();
        const scratch = temporary.allocator();
        const collect_errors = session.collect_object_errors and s.output == .object and queue.selection == null;
        // Reuse storage for a wrapper and its nested evaluation. Deeper
        // calls free their graphs instead of retaining every high-water mark.
        var graphs: [2]std.heap.ArenaAllocator = @splat(.init(session.gpa));
        defer for (&graphs) |*graph| graph.deinit();
        if (queue.main != null and !s.startup.args) {
            const m = queue.main.?;
            var reached: std.ArrayList(Files.Namespace) = .empty;
            const parameter = s.files.checkMainParameter(scratch, m.ty, &reached) catch |err| {
                if (err == error.MissingFile) return s.files.missing.?;
                return err;
            };
            for (reached.items) |ns| try queue.reach(s, ns.file, ns.container, ns.name);
            const root = s.files.by_path.values()[0];
            const entry = switch (parameter) {
                .minimal => root.declaration(root.program.decls.getIndex("main").?),
                .full => try s.processStart(session, queue, m.result),
            };
            s.startup.args = true;
            s.entry = entry.symbol;
            try queue.demand(entry, 0);
        }
        while (true) {
            // The queue and copied IR live in pending. Reuse Sema's scratch
            // between units instead of retaining every expanded body.
            var targets: std.ArrayList(Sema.Target) = .empty;
            defer _ = temporary.reset(.retain_capacity);
            // A file check may reach more files, but never emits a unit.
            // Advance only after success so a missing file retries this check.
            var failed_check: ?anyerror = if (session.frontend_count != 0) error.Lowering else null;
            while (queue.checked < queue.checks.items.len) : (queue.checked += 1) {
                errdefer if (failed_check != null) session.clearDiagnostic();
                const check = queue.checks.items[queue.checked];
                // Local method ordinals restart at zero in every comptime block.
                const symbol = try scratch.print(":check:{d}:{s}:{d}", .{ check.file.path.len, check.file.path, @backingInt(check.index) });
                var caller: Files.Decl = .init(check.file, check.file.program.zir.getDeclaration(check.index), symbol);
                caller.enclosing = check.enclosing;
                var evaluation = queue.startEvaluation(scratch, a);
                evaluation.function_exports = .empty;
                var sema = Sema.init(scratch, a, &s.files, caller, &evaluation);
                sema.checkDeclaration(check.index) catch |err| {
                    if (failed_check != null) {
                        if (try session.collectFailure(queue, &sema, err)) break;
                        continue;
                    }
                    if (err == error.OutOfMemory) return err;
                    if (err == error.MissingFile) return s.files.missing.?;
                    try queue.logs.collect(queue.scratch, evaluation.log);
                    try session.saveFailure(&sema, err);
                    if (!collect_errors or session.diagnostic == null) return err;
                    failed_check = err;
                    continue;
                };
                // After failure only diagnose the remaining independent blocks.
                if (failed_check == null) failed_check = queue.namespace_errors.first();
                if (failed_check != null) {
                    try queue.logs.collect(queue.scratch, evaluation.log);
                    continue;
                }
                for (evaluation.templates.items) |template| {
                    try module_asm.parse(queue.scratch, &queue.assembly, try queue.scratch.dupe(u8, template));
                }
                for (evaluation.function_exports.?.items) |exp| {
                    if (exp.weak) {
                        if (s.output == .object or s.output == .library) return error.UnsupportedLinkage;
                        _ = try queue.weak_exports.getOrPutValue(queue.scratch, exp.name, exp.target);
                        continue;
                    }
                    const slot = try queue.assembly.getOrPut(queue.scratch, exp.name);
                    if (slot.found_existing) return error.DuplicateSymbol;
                    slot.value_ptr.* = .{ .global = true, .function = true, .target = exp.target };
                }
                try queue.follow(s, &sema, &targets);
            }
            if (failed_check) |err| {
                if (session.diagnosticAt(Program.Diagnostics.limit - 1) == null)
                    try s.remainingFunctions(session, queue, s.units.count(), temporary);
                return err;
            }
            // Global initializers own their callback queries, independently
            // of whichever function first reached the data this revision.
            if (queue.tables.items.len != 0) {
                const table = queue.tables.items[queue.tables.items.len - 1];
                if (table.symbol != null and s.data.contains(table.symbol.?)) {
                    _ = queue.tables.pop();
                    continue;
                }
                var evaluation = queue.startEvaluation(scratch, a);
                var sema = Sema.init(scratch, a, &s.files, table.owner, &evaluation);
                const literal = sema.globalTable(table) catch |err| {
                    if (err == error.MissingFile) return s.files.missing.?;
                    if (err == error.OutOfMemory) return err;
                    try queue.logs.collect(queue.scratch, evaluation.log);
                    try session.saveFailure(&sema, err);
                    return err;
                };
                _ = queue.tables.pop();
                try queue.follow(s, &sema, &targets);
                if (table.symbol) |symbol| try queue.table(s, symbol, literal, sema.queries.items);
                continue;
            }
            const i = queue.next(s.units.count()) orelse {
                if (queue.demandPanic(s, session, scratch) catch |err| {
                    if (err == error.MissingFile) return s.files.missing.?;
                    return err;
                }) continue;
                // Wait for the full data closure, including replayed globals.
                if (queue.tests.items.len == 0 or s.test_allocator != null) break;
                const io = s.data.contains(import_path.std_prefix ++ "testing.zig:io_instance");
                const allocator = io or s.data.contains(import_path.std_prefix ++ "testing.zig:allocator_instance");
                const env = s.data.contains(import_path.std_prefix ++ "testing.zig:environ");
                if (!allocator and !env) break;
                const path = import_path.test_allocator;
                try s.files.enqueue(a, path);
                const previous = if (session.committed) |*prev| &prev.files else &Files.empty;
                try s.files.observe(session.gpa, a, .{ .bytes = @embedFile("test_allocator.zig") }, previous, .{ .first = &session.diagnostic });
                const file = s.files.by_path.get(path).?;
                const name: []const u8 = if (io)
                    (if (env) "setupIoEnv" else "setupIo")
                else if (allocator)
                    (if (env) "setupAllocatorEnv" else "setup")
                else
                    "setupEnv";
                const setup = file.declaration(file.program.decls.getIndex(name).?);
                s.test_allocator = .{ .setup = setup.symbol, .teardown = null };
                try queue.demand(setup, 0);
                if (allocator) {
                    const teardown = file.declaration(file.program.decls.getIndex(if (io) "teardownIo" else "teardown").?);
                    s.test_allocator.?.teardown = teardown.symbol;
                    try queue.demand(teardown, 0);
                }
                continue;
            };
            s.files.reads_output_mode = false;
            const key = queue.work.keys()[i];
            const work = queue.work.values()[i];
            const quota = if (work == .function) work.function.quota else 0;
            const caller: Files.Decl = switch (work) {
                inline else => |item| item.decl,
            };
            const file = caller.file;
            const decl = caller.decl;
            // AstGen can fold a captured constant directly into a local body.
            const source = caller.source();
            const old = if (session.committed) |*prev| blk: {
                // Changing just a type alias can move main between the four
                // startup words and an ordinary record parameter.
                if (file == s.files.by_path.values()[0] and
                    (prev.startup.args and std.mem.eql(u8, key, prev.entry.?)) !=
                        (s.startup.args and std.mem.eql(u8, key, s.entry.?))) break :blk null;
                const index = s.units.count();
                if (index < prev.units.count() and std.mem.eql(u8, prev.units.keys()[index], key)) break :blk &prev.units.values()[index];
                break :blk prev.units.getPtr(key);
            } else null;
            const valid = old != null and old.?.instance_quota == quota and session.committed.?.files.sameTarget(&s.files) and
                (!old.?.reads_output_mode or session.committed.?.files.output_mode == s.files.output_mode) and
                (old.?.observed_column == null or std.mem.eql(u8, session.committed.?.files.root_module, s.files.root_module)) and
                std.mem.eql(u8, old.?.file, file.path) and old.?.valid(source, decl) and
                (!old.?.reads_error_codes or session.committed.?.files.codes.sameMapping(try s.files.errorCodes(a)));
            if (valid and old.?.dependencies.len == 0 and old.?.scalars.len == 0 and old.?.imports.len == 0 and old.?.reads.len == 0) {
                // A leaf has no demands to replay, but can still call a
                // callback. Its proofs must outlive the previous snapshot.
                var unit = old.?.*;
                unit.aliases = .empty; // Rebind from this revision's file checks.
                unit.may_io = true;
                unit.file = file.path;
                unit.source = source;
                unit.line = decl.src_line + 1;
                unit.state = .{ .done = try a.dupe(u8, unit.state.done) };
                unit.rows = try a.dupe(Atom.Row, unit.rows);
                unit.retention = try old.?.retention.clone(a);
                if (unit.frame) |frame| unit.frame = try frame.clone(a);
                try queue.addUnit(s, key, unit);
                s.reused += 1;
                continue;
            }
            var evaluation = queue.startEvaluation(scratch, a);
            evaluation.spares = &graphs;
            evaluation.budget.branches.raise(quota);
            var sema = Sema.init(scratch, a, &s.files, caller, &evaluation);
            const reuse = valid and try sema.replay(old.?.bindings(), old.?.queries(), old.?.scalars, old.?.imports, old.?.reads);
            var lowered: ir.Function = undefined;
            if (!reuse) {
                if (valid) sema = Sema.init(scratch, a, &s.files, caller, &evaluation);
                queue.initializers.arena = queue.scratch;
                evaluation.retry = &queue.initializers;
                lowered = (switch (work) {
                    .function => if (queue.main != null and std.mem.eql(u8, key, s.entry.?)) sema.analyzeMain(queue.main.?) else sema.analyze(null),
                    .test_root => |root| sema.analyzeTest(decl, root.name),
                }) catch |err| {
                    if (err == error.MissingFile) {
                        // Commit work only at a declaration boundary. Supply
                        // resumes this one without repeating earlier units.
                        queue.initializers.ready = queue.initializers.entries.count();
                        queue.retry = i;
                        return s.files.missing.?;
                    }
                    if (err == error.UnsupportedTest) sema.reason = .unsupported_test;
                    if (err == error.OutOfMemory) return err;
                    try queue.logs.collect(queue.scratch, evaluation.log);
                    try session.saveFailure(&sema, err);
                    if (collect_errors and session.diagnostic != null)
                        try s.remainingFunctions(session, queue, i + 1, temporary);
                    return err;
                };
                queue.initializers = .{};
                evaluation.retry = null;
                if (queue.namespace_errors.first()) |err| {
                    try queue.logs.collect(queue.scratch, evaluation.log);
                    try s.remainingFunctions(session, queue, i + 1, temporary);
                    return err;
                }
            }
            // Data is rebuilt even on a text hit. Its calls can demand lazy
            // imports, so publish neither partial cells nor tables on retry.
            for (sema.bindings.items) |binding| {
                const kind = binding.dependency.kind;
                switch (kind) {
                    .global => {},
                    .data => |array| {
                        if (binding.dependency.target == null or array.elem != .record or array.storage != .operands) continue;
                        for (array.elem.record.fields) |field| {
                            if (field.ty == .record_pointer or field.ty == .tag) break;
                        } else continue;
                    },
                    else => continue,
                }
                if (s.data.contains(binding.decl.symbol)) continue;
                const cells = s.data.count();
                const tables = queue.tables.items.len;
                var context = queue.startEvaluation(scratch, a);
                var writer = Sema.init(scratch, a, &s.files, binding.decl, &context);
                const written = if (kind == .data)
                    queue.linkedArray(s, &writer, kind.data)
                else
                    constant_data.globals(a, queue.scratch, &s.files, &s.data, &queue.tables, .{ .decl = binding.decl, .global = kind.global, .sema = &writer });
                written catch |err| {
                    if (err != error.MissingFile) return err;
                    s.data.shrinkRetainingCapacity(cells);
                    queue.tables.shrinkRetainingCapacity(tables);
                    queue.retry = i;
                    return s.files.missing.?;
                };
                try queue.follow(s, &writer, &targets);
            }
            if (reuse) s.reused += 1;
            try queue.follow(s, &sema, &targets);
            // Unit.valid never replays a body that evaluated another body.
            // Follow its demands now, but keep only the link inputs once
            // this revision has checked the calls against their callees.
            const evaluated = sema.evaluations.items.len != 0;
            const proofs = if (evaluated) queue.scratch else a;
            const seen_imports = if (evaluated) &.{} else sema.imports.items;
            const imports = try a.alloc(Sema.ImportRead, seen_imports.len);
            for (seen_imports, imports) |imp, *read| {
                read.* = imp.read;
                read.target = try imp.read.target.clone(a);
                read.query = switch (imp.read.query) {
                    .bind, .equal_file, .layout, .enum_constant, .zon => imp.read.query,
                    .type_name => |name| .{ .type_name = try a.dupe(u8, name) },
                    .error_set => |q| .{ .error_set = .{ .set = q.set, .ordered = q.ordered, .argument = if (q.argument) |arg| try arg.clone(a) else null } },
                    .equal => |other| .{ .equal = try other.clone(a) },
                };
            }
            const seen_scalars = if (evaluated) &.{} else sema.scalars.items;
            const scalars = try a.alloc(Sema.ScalarRead, seen_scalars.len);
            for (seen_scalars, scalars) |scalar, *read| {
                read.* = scalar.read;
                read.target = try scalar.read.target.clone(a);
                if (read.value == .enum_literal) read.value.enum_literal = try a.dupe(u8, read.value.enum_literal);
                if (read.source == .member) read.source.member.name = try a.dupe(u8, read.source.member.name);
            }
            const deps = try proofs.alloc(Sema.Dependency, sema.bindings.items.len + sema.queries.items.len);
            const bindings = deps[0..sema.bindings.items.len];
            const queries = deps[bindings.len..];
            const relocations = try a.alloc(TextReloc, bindings.len);
            const data_base = s.data.count();
            for (sema.bindings.items, 0..) |binding, index| {
                bindings[index] = binding.dependency;
                bindings[index].require_outputs = try proofs.dupe(Sema.Dependency.Output, binding.dependency.require_outputs);
                if (reuse) if (binding.dependency.receiver_loan) |loan| {
                    const saved = try a.create(call_borrow.Receiver.Loan);
                    saved.* = .{ .factory = loan.factory, .edges = try a.dupe(call_borrow.Receiver.Edge, loan.edges) };
                    bindings[index].receiver_loan = saved;
                };
                if (binding.dependency.target) |target| bindings[index].target = try target.clone(proofs);
                var literal_offset: u32 = 0;
                const named: ?[]const u8 = if (binding.dependency.target != null) binding.decl.symbol else switch (binding.dependency.kind) {
                    .extern_address => |ext| try a.dupe(u8, ext.name),
                    .math => |name| name,
                    .error_name, .error_base => error_flow.Codes.symbol,
                    .error_strings => error_flow.Codes.names_symbol,
                    .literal_aggregate => |t| t.symbol,
                    .data => binding.decl.symbol,
                    .string => |str| blk: {
                        if (str != .literal) break :blk null;
                        const location = queue.literals.get(str.literal) orelse break :blk null;
                        literal_offset = location.offset;
                        break :blk location.symbol;
                    },
                    else => null,
                };
                const symbol = named orelse try a.print(":str:{d}:{s}:{d}", .{ key.len, key, index });
                relocations[index] = .{
                    .target = symbol,
                    .kind = if (binding.dependency.function_address) .code_address else switch (binding.dependency.kind) {
                        .call, .math => .call,
                        else => if (binding.dependency.is_tls) .tpoff32 else .data,
                    },
                    .offset = if (reuse) old.?.relocations[index].offset else undefined,
                    .trailing = 0,
                    .target_offset = literal_offset,
                };
                switch (binding.dependency.kind) {
                    .call => {
                        if (binding.decl.decl.linkage == .@"extern") s.demandExtern(symbol);
                        try queue.demand(binding.decl, binding.dependency.instance_quota);
                    },
                    .extern_address => |ext| {
                        bindings[index].kind.extern_address.name = symbol;
                        if (ext.weak) relocations[index].weak_addend = 0;
                        if (binding.dependency.function_address) s.demandExtern(symbol);
                    },
                    .math => |name| {
                        if (std.mem.startsWith(u8, name, ir.FloatUnary.prefix)) {
                            s.math = .unary;
                        } else if (s.math != .unary and std.mem.startsWith(u8, name, "__bs")) {
                            s.math = .wide;
                        } else if (s.math == .none) s.math = .scalar;
                    },
                    .error_base => queue.needs_error_table = true,
                    .error_strings => queue.needs_error_names = true,
                    .error_name => |name| {
                        queue.needs_error_table = true;
                        bindings[index].kind.error_name = try proofs.dupe(u8, name);
                        relocations[index].target_offset = try (try s.files.errorCodes(a)).encode(name);
                    },
                    .literal_aggregate => |literal| {
                        try queue.table(s, symbol, literal, sema.queries.items);
                        const cell = s.data.getPtr(symbol).?;
                        if (literal.public) |def| {
                            s.data_exports = true;
                            const name = try a.dupe(u8, def.name);
                            bindings[index].kind.literal_aggregate.public.?.name = name;
                            cell.public = .{ .name = name, .weak = def.weak, .order = data_base + def.order };
                        }
                        bindings[index].kind.literal_aggregate.bytes = cell.bytes;
                        bindings[index].kind.literal_aggregate.slots = try proofs.dupe(constant_data.Table.Slot, literal.slots);
                    },
                    .string => |str| {
                        // Inline replay borrows the previous snapshot only until
                        // publication. Keep the new dependency on our own bytes.
                        const slot = try s.data.getOrPut(a, symbol);
                        if (!slot.found_existing) {
                            const storage = try str.terminated(a);
                            slot.value_ptr.* = .rodata(symbol, storage[0 .. storage.len + 1], 1);
                            // Equal literals share an address. Index only snapshot-owned
                            // bytes, never the previous revision's replay input.
                            if (str == .literal and binding.dependency.target == null)
                                try queue.literals.put(queue.scratch, storage, .{ .symbol = symbol });
                        }
                        if (str == .literal) bindings[index].kind.string.literal = slot.value_ptr.bytes[literal_offset..][0..str.literal.len];
                    },
                    .global => {},
                    .data => |array| {
                        // Code depends on shape alone. Always link this revision's bytes.
                        const slot = try s.data.getOrPut(a, symbol);
                        if (!slot.found_existing) {
                            const program = &binding.decl.file.program;
                            slot.value_ptr.* = try constant_data.encode(a, scratch, program, symbol, if (binding.decl.decl.kind == .@"var") .data else .rodata, array);
                            slot.value_ptr.is_tls = binding.dependency.is_tls;
                        }
                    },
                }
            }
            // Queries demand callees but contribute no text relocations.
            // Literals used only in type queries have no data slot to own them.
            for (sema.queries.items, queries) |binding, *query| {
                query.* = binding.dependency;
                if (query.target) |target| query.target = try target.clone(proofs);
                if (query.export_name) |name| {
                    var root = binding.decl;
                    root.symbol = try a.dupe(u8, name);
                    query.export_name = root.symbol;
                    try queue.addExport(s, root);
                } else if (query.kind == .call) try queue.demand(binding.decl, query.instance_quota);
                if (query.kind == .error_name) query.kind.error_name = try proofs.dupe(u8, query.kind.error_name);
                if (query.kind == .literal_aggregate) {
                    query.kind.literal_aggregate.bytes = try proofs.dupe(u8, query.kind.literal_aggregate.bytes);
                    query.kind.literal_aggregate.slots = &.{};
                }
                if (query.kind == .string and query.kind.string == .literal) {
                    const bytes = &query.kind.string.literal;
                    bytes.* = try proofs.dupe(u8, bytes.*);
                }
            }
            const reads = try proofs.dupe(Program.Read, sema.reads.items);
            for (reads) |*read| {
                if (read.fact != .builtin) continue;
                read.owner = try proofs.dupe(u8, read.owner);
                read.name = try proofs.dupe(u8, read.name);
            }
            var unit: Unit = .{
                .file = file.path,
                .source = source,
                .instance_quota = quota,
                .alignment = if (try file.program.declAlignment(decl)) |alignment| @intCast(alignment.toByteUnits()) else null,
                .line = decl.src_line + 1,
                .observed_column = if (reuse) old.?.observed_column else if (sema.observed_position) decl.src_column else null,
                .rows = if (reuse) try a.dupe(Atom.Row, old.?.rows) else &.{},
                .undefined_rip = if (reuse) old.?.undefined_rip else null,
                .reads = reads,
                .scalars = scalars,
                .imports = imports,
                .dependencies = deps,
                .relocations = relocations,
                .retention = if (reuse) try old.?.retention.clone(a) else sema.retention,
                .frame = if (reuse)
                    if (old.?.frame) |frame| try frame.clone(a) else null
                else
                    try call_borrow.Frame.analyze(scratch, proofs, lowered, sema.bindings.items, sema.retention.calls_indirect.items),
                .evaluated = evaluated,
                .reads_error_codes = if (reuse) old.?.reads_error_codes else evaluation.reads_error_codes,
                .reads_output_mode = s.files.reads_output_mode or (reuse and old.?.reads_output_mode),
                .panic_use = if (reuse) old.?.panic_use else sema.panic_use,
                .state = undefined,
            };
            if (reuse) {
                unit.state = .{ .done = try a.dupe(u8, old.?.state.done) };
            } else switch (emission) {
                .scheduled => {
                    const input = try s.pending.allocator().create(ir.Function);
                    input.* = try copyInput(s.pending.allocator(), lowered);
                    unit.state = .{ .ready = input };
                },
                .synchronous => {
                    // No worker can outlive this declaration. Retain only the
                    // emitted atom in the candidate snapshot until finish.
                    unit.may_io = hasSyscall(lowered);
                    try unit.saveCode(a, try x86.emit(scratch, lowered));
                },
            }
            try queue.addUnit(s, key, unit);
        }
        if (queue.needs_error_table) {
            const codes = try s.files.errorCodes(a);
            const name = error_flow.Codes.symbol;
            try s.data.put(a, name, .rodata(name, try codes.table(a), 2));
        }
        if (queue.needs_error_names) {
            const codes = try s.files.errorCodes(a);
            const name = error_flow.Codes.names_symbol;
            try s.data.put(a, name, .rodata(name, try codes.nameTable(a), 8));
        }
        var aliases = queue.data_aliases.iterator();
        while (aliases.next()) |entry| s.data.getPtr(entry.key_ptr.*).?.aliases = entry.value_ptr.items;
        for (queue.assembly.keys(), queue.assembly.values()) |name, symbol| {
            const target = try symbol.resolve(s.units.contains(name) or s.data.contains(name));
            const unit = s.units.getPtr(target) orelse return error.MissingSymbol;
            try unit.aliases.append(a, .{ .name = try a.dupe(u8, name), .weak = false });
        }
        for (queue.weak_exports.keys(), queue.weak_exports.values()) |name, target| {
            if (s.units.contains(name) or queue.assembly.contains(name)) continue;
            if (s.data.contains(name)) return error.DuplicateSymbol;
            const unit = s.units.getPtr(target) orelse return error.MissingSymbol;
            try unit.aliases.append(a, .{ .name = name, .weak = true });
        }
        try s.checkRetention(session, scratch, queue);
        // Use this revision's reachable storage, including globals recovered
        // by replay. A user module named os/linux.zig has a different owner.
        s.startup.auxv = auxv: {
            if (s.output == .object or s.output == .library) break :auxv null;
            const linux = s.files.by_path.get(import_path.std_prefix ++ "os/linux.zig") orelse break :auxv null;
            const index = linux.program.decls.getIndex("elf_aux_maybe") orelse break :auxv null;
            const cell = linux.declaration(index);
            if (cell.decl.linkage != .normal or cell.decl.kind != .@"var") break :auxv null;
            break :auxv if (s.data.contains(cell.symbol)) cell.symbol else null;
        };
        if (queue.selection != null) {
            s.tests = queue.tests.items;
            s.test_symbols = queue.symbols.items;
        }
        return null;
    }

    // Resolve each forwarding step against this revision, not the callee
    // seen when the caller was compiled. A chain longer than the unit count
    // repeats a body; leave cycles to the conservative retention check.
    fn consumesBytes(s: *const Snapshot, first: usize, inputs: call_borrow.Inputs, callbacks: call_borrow.Inputs) bool {
        var sources = inputs;
        var index = first;
        for (0..s.units.count()) |_| {
            const unit = &s.units.values()[index];
            sources = unit.retention.byte_uses.forwarded(sources) orelse return false;
            if (sources.count() == 0) return true;
            if (unit.retention.byte_uses.indirect) return sources.subsetOf(callbacks);
            if (unit.relocations.len != 1 or unit.relocations[0].kind != .call) return false;
            index = s.units.getIndex(unit.relocations[0].target) orelse return false;
        }
        return false;
    }

    const LoanWork = std.array_hash_map.Auto(struct { unit: usize, slot: u8 }, void);

    fn consumesAddress(s: *const Snapshot, scratch: Allocator, target: usize, slot: u8) !bool {
        var work: LoanWork = .empty;
        try work.put(scratch, .{ .unit = target, .slot = slot }, {});
        return s.consumesLoans(scratch, &work, .addresses);
    }

    fn consumesLoans(s: *const Snapshot, scratch: Allocator, work: *LoanWork, kind: enum { addresses, exact }) !bool {
        var i: usize = 0;
        while (i < work.count()) : (i += 1) {
            const current = work.keys()[i];
            const unit = &s.units.values()[current.unit];
            const loans = unit.retention.loans;
            const safe = if (kind == .addresses) loans.addresses else loans.exact;
            if (!safe.isSet(current.slot)) return false;
            for (loans.edges) |edge| {
                if (edge.from != current.slot) continue;
                const r = unit.relocations[edge.binding];
                if (r.kind != .call) return false;
                const callee = s.units.getIndex(r.target) orelse return false;
                try work.put(scratch, .{ .unit = callee, .slot = edge.to }, {});
            }
        }
        return true;
    }

    const ReceiverUse = union(enum) {
        address: *const call_borrow.Receiver.Loan,
        expanded: struct { factory: u32, graph: call_borrow.Retention },
    };

    fn consumesReceiver(s: *const Snapshot, scratch: Allocator, caller: *const Unit, use: ReceiverUse) !bool {
        const index = switch (use) {
            .address => |loan| loan.factory,
            .expanded => |e| e.factory,
        };
        const factory = caller.relocations[index];
        if (factory.kind != .call) return false;
        const maker = s.units.getPtr(factory.target) orelse return false;
        const table = maker.relocations[maker.retention.receiver_table orelse return false];
        var work: std.array_hash_map.Auto(*const Unit, void) = .empty;
        // Even a non-publishing sibling can replace the table before the
        // next call. Start with every call in the checked expansion.
        if (use == .expanded) for (caller.bindings(), caller.relocations) |*dep, r| {
            if (dep.receiver_factory != index) continue;
            if (r.kind != .call) return false;
            try work.put(scratch, s.units.getPtr(r.target) orelse return false, {});
        };
        var i: usize = @intFromBool(use == .expanded);
        while (i <= work.count()) : (i += 1) {
            const unit = if (i == 0) caller else work.keys()[i - 1];
            if (use == .expanded and (unit.retention.stores_descriptor or unit.retention.forwards_descriptor)) return false;
            const edges = if (i == 0) use.address.edges else unit.retention.receiver_edges orelse return false;
            for (edges) |edge| {
                const target = switch (edge) {
                    .other => |binding| {
                        if (use == .address) continue;
                        const r = unit.relocations[binding orelse return false];
                        if (r.kind != .call or use.expanded.graph.retains(s.units.getIndex(r.target) orelse return false)) return false;
                        continue;
                    },
                    .direct => |binding| blk: {
                        const r = unit.relocations[binding];
                        if (r.kind != .call) return false;
                        break :blk r.target;
                    },
                    .method => |offset| s.tableMethod(table, offset) orelse return false,
                };
                try work.put(scratch, s.units.getPtr(target) orelse return false, {});
            }
        }
        return true;
    }

    fn handleMethod(s: *const Snapshot, caller: *const Unit, factory: u32, offset: u32) ?[]const u8 {
        const call = caller.relocations[factory];
        if (call.kind != .call) return null;
        const maker = s.units.getPtr(call.target) orelse return null;
        return s.tableMethod(maker.relocations[maker.retention.handle_table orelse return null], offset);
    }

    fn tableMethod(s: *const Snapshot, table: TextReloc, offset: u32) ?[]const u8 {
        if (table.kind != .data or table.target_offset != 0) return null;
        const data = s.data.getPtr(table.target) orelse return null;
        if (data.kind != .rodata) return null;
        for (data.pointers) |p| {
            if (p.offset == offset and p.encoding == .callback64) return p.target;
        }
        return null;
    }

    const HandleWork = std.array_hash_map.Auto(struct { unit: *const Unit, slot: ?u8 }, void);

    // A constructor may copy the handle into its output only for this
    // particular private destination. Resolve both method tables again on
    // replay, even if only a callback or a receiver's helper changed.
    fn consumesCopy(s: *const Snapshot, scratch: Allocator, work: *HandleWork, caller: *const Unit, factory: u32, user: *const Unit, binding: u32, maker: *const Unit) !bool {
        const use = user.retention.handles.private_copy orelse return false;
        const output = maker.retention.handles.private_copy orelse return false;
        if (use.role != .caller or use.role.caller != binding or output.role != .constructor) return false;
        const table = maker.relocations[output.role.constructor];
        var local: std.array_hash_map.Auto(*const Unit, void) = .empty;
        try local.put(scratch, user, {});
        try local.put(scratch, maker, {});
        var i: usize = 0;
        while (i < local.count()) : (i += 1) {
            const unit = local.keys()[i];
            for (unit.retention.handles.private_copy.?.edges) |edge| {
                const target = switch (edge) {
                    .owner, .child => |index| blk: {
                        const r = unit.relocations[index];
                        if (r.kind != .call) return false;
                        break :blk r.target;
                    },
                    .method => |offset| s.tableMethod(table, offset) orelse return false,
                    .callback => |offset| s.handleMethod(caller, factory, offset) orelse return false,
                };
                const callee = s.units.getPtr(target) orelse return false;
                if (edge == .callback) {
                    if (!callee.retention.handles.context) return false;
                    try work.put(scratch, .{ .unit = callee, .slot = null }, {});
                    continue;
                }
                const body = callee.retention.handles.private_copy orelse return false;
                if (edge == .owner) {
                    if (body.role != .owner) return false;
                } else if (body.role != .child) return false;
                try local.put(scratch, callee, {});
            }
        }
        return true;
    }

    // Follow the handle, not every call reachable from the unit. A cycle
    // is safe only if every use of each participating slot is safe.
    fn consumesHandles(s: *const Snapshot, scratch: Allocator, first: *const Unit, caller: *const Unit, proof: Sema.Dependency.Reads) !bool {
        const inputs = proof.handles;
        if (!inputs.subsetOf(first.retention.handles.safe)) return false;
        if (inputs.count() == 0 or first.retention.handles.edges.len == 0) return true;
        var work: HandleWork = .empty;
        var slots = inputs.iterator(.{});
        while (slots.next()) |slot| try work.put(scratch, .{ .unit = first, .slot = @intCast(slot) }, {});
        var i: usize = 0;
        while (i < work.count()) : (i += 1) {
            const current = work.keys()[i];
            for (current.unit.retention.handles.edges) |edge| {
                if (edge.from != current.slot) continue;
                const target = switch (edge.target) {
                    .direct => |binding| blk: {
                        const r = current.unit.relocations[binding];
                        if (r.kind != .call) return false;
                        break :blk r.target;
                    },
                    .callback => |offset| s.handleMethod(caller, proof.factory orelse return false, offset) orelse return false,
                };
                const callee = s.units.getPtr(target) orelse return false;
                const handles = callee.retention.handles;
                if (edge.to) |slot| {
                    if (!handles.safe.isSet(slot)) {
                        if (current.slot != 0 or slot != 0 or edge.target != .direct) return false;
                        if (!try s.consumesCopy(scratch, &work, caller, proof.factory orelse return false, current.unit, edge.target.direct, callee)) return false;
                        continue;
                    }
                } else if (!handles.context) return false;
                try work.put(scratch, .{ .unit = callee, .slot = edge.to }, {});
            }
        }
        return true;
    }

    fn scratchWriter(s: *const Snapshot, caller: *const Unit, binding: u32) ?*const Unit {
        const r = caller.relocations[binding];
        if (r.kind != .call) return null;
        const writer = s.units.getPtr(r.target) orelse return null;
        const output = writer.retention.scratch_output orelse return null;
        if (caller.bindings()[binding].scratch_input != output.slot) return null;
        return writer;
    }

    fn consumesDispatch(s: *const Snapshot, scratch: Allocator, caller: *const Unit, dep: *const Sema.Dependency, target: usize, copies_only: *bool) !bool {
        if (!dep.dispatch_loan or dep.require_view or dep.require_control or dep.require_unused.count() != 1) return false;
        const units = s.units.values();
        const offset = units[target].retention.receiver_dispatch orelse return false;
        copies_only.* = dep.copied_receiver;
        var origins: LoanWork = .empty;
        var reads: LoanWork = .empty;
        // Walk back from the handle to every constructor, then forward
        // from each selected method on this revision. An externally
        // callable body can have inputs absent from the direct call graph.
        try origins.put(scratch, .{ .unit = target, .slot = 1 }, {});
        var i: usize = 0;
        while (i < origins.count()) : (i += 1) {
            const current = origins.keys()[i];
            const name = s.units.keys()[current.unit];
            if (i != 0) {
                if (units[current.unit].aliases.items.len != 0 or std.mem.findScalar(u8, name, ':') == null) return false;
                if (s.entry) |entry| if (std.mem.eql(u8, name, entry)) return false;
                for (s.data.values()) |data| for (data.pointers) |p| {
                    if (p.encoding == .callback64 and std.mem.eql(u8, p.target, name)) return false;
                };
            }
            var found = false;
            for (units, 0..) |*u, index| {
                if (i == 0 and u != caller) continue;
                for (u.bindings(), u.relocations, 0..) |*d, r, binding| {
                    if (i == 0 and d != dep) continue;
                    if (!r.targetsCode() or !std.mem.eql(u8, r.target, name)) continue;
                    if (r.kind != .call) return false;
                    found = true;
                    if (d.factory_slot == current.slot) {
                        const method = s.handleMethod(u, d.factory_binding orelse return false, offset) orelse return false;
                        const callback = s.units.getIndex(method) orelse return false;
                        if (!units[callback].retention.ignores_context) copies_only.* = false;
                        // The context predates this frame. Check the receiver
                        // and every by-value address, excluding the result.
                        for (1..dep.kind.call.count) |slot| try reads.put(scratch, .{ .unit = callback, .slot = @intCast(slot) }, {});
                        // No other use may replace the factory's table.
                        try reads.put(scratch, current, {});
                        continue;
                    }
                    for (u.retention.handles.edges) |edge| {
                        if (edge.target != .direct or edge.target.direct != binding or edge.to != current.slot) continue;
                        try origins.put(scratch, .{ .unit = index, .slot = edge.from.? }, {});
                        break;
                    } else return false;
                }
            }
            if (!found) return false;
        }
        if (reads.count() == 0) return false;
        return s.consumesLoans(scratch, &reads, .exact);
    }

    fn consumesTable(s: *const Snapshot, dep: *const Sema.Dependency, callee: *const Unit) bool {
        const loan = dep.table_loan orelse return false;
        if (dep.require_view or dep.require_control or dep.require_unused.count() != 1) return false;
        if (loan.writer != null) return callee.retention.dispatch_table == loan.slot;
        const edge = callee.retention.gather orelse return false;
        if (edge.from != loan.slot) return false;
        const writer = s.scratchWriter(callee, edge.binding) orelse return false;
        return writer.retention.read_addresses.isSet(edge.to);
    }

    fn externalResult(s: *const Snapshot, first: TextReloc, args: call_borrow.Words, local_source: ?u8) bool {
        var edge = first;
        var inputs = call_borrow.Origin.resolve(args, call_borrow.unknown);
        for (0..s.units.count()) |depth| {
            if (edge.kind != .call) return false;
            const unit = s.units.getPtr(edge.target) orelse return false;
            // Only the first edge has the caller's argument layout. Reading
            // the sole local address without exposing it rules out a loan.
            if (depth == 0) if (local_source) |slot| if (unit.retention.read_addresses.isSet(slot)) return true;
            switch (unit.retention.origin) {
                .unknown => return false,
                .static => return true,
                .call => |call| {
                    edge = unit.relocations[call.binding];
                    inputs = call_borrow.Origin.resolve(call.args, inputs);
                },
                .syscall => |words| return call_borrow.Origin.mapping(call_borrow.Origin.resolve(words, inputs)),
            }
        }
        return false;
    }

    fn resultStorage(s: *const Snapshot, first: TextReloc) call_borrow.Storage.Source {
        var edge = first;
        for (0..s.units.count()) |_| {
            if (edge.kind != .call) return .unknown;
            const unit = s.units.getPtr(edge.target) orelse return .unknown;
            switch (unit.retention.storage) {
                .forward => |binding| edge = unit.relocations[binding],
                .nested => |handles| {
                    for (unit.relocations) |call| {
                        if (call.kind != .call) return .unknown;
                        const child = s.units.getPtr(call.target) orelse return .unknown;
                        if (child.retention.hidden_result != 1 or child.retention.storage != .constructor or
                            !child.retention.storage.constructor.isSet(0)) return .unknown;
                    }
                    return .{ .constructor = handles };
                },
                else => return unit.retention.storage,
            }
        }
        return .unknown;
    }

    // Both the direct check and the source proof's fallback ask whether
    // these inputs can receive a borrow. Copying them into the result is
    // allowed: Sema keeps the result local. They are not unused sources.
    fn excludesDestinations(s: *const Snapshot, edge: TextReloc, unused: call_borrow.Inputs, required: call_borrow.Inputs) bool {
        if (required.subsetOf(unused)) return true;
        return switch (s.resultStorage(edge)) {
            .constructor => |handles| required.subsetOf(unused.unionWith(handles)),
            else => false,
        };
    }

    fn rejectOutput(session: *Session, callee: *const Unit) !void {
        const site = callee.retention.privateOutput().?;
        try session.saveDiagnostic(.at(callee.file, .{ .line = callee.line + site.line, .column = site.column }, .{ .expression_failure = error.UnsupportedBody }));
        return error.UnsupportedBody;
    }

    // Check the current bodies, even when a caller reused its lowering.
    // Bound the walk on recursive helpers and shared subgraphs.
    fn arithmeticOnly(s: *const Snapshot, edge: TextReloc, remaining: *u8) bool {
        if (remaining.* == 0 or edge.kind != .call) return false;
        remaining.* -= 1;
        const unit = s.units.getPtr(edge.target) orelse return false;
        if (!unit.retention.arithmetic_only) return false;
        for (unit.relocations) |child| if (!s.arithmeticOnly(child, remaining)) return false;
        return true;
    }

    // A private output is a promise by every direct caller. An exported
    // alias or an address-taken function has callers we cannot check.
    fn checkOutputs(s: *const Snapshot, session: *Session) !void {
        for (s.units.values()) |*u| {
            if (u.retention.privateOutput() != null and u.aliases.items.len != 0) return rejectOutput(session, u);
            for (u.bindings(), u.relocations) |*dep, r| {
                if (dep.require_arithmetic) {
                    var remaining: u8 = 64;
                    if (!s.arithmeticOnly(r, &remaining)) return rejectOutput(session, u);
                }
                if (!r.targetsCode()) continue;
                const callee = s.units.getPtr(r.target) orelse continue;
                if (callee.retention.packed_link) |link| {
                    if (r.kind != .call or dep.packed_receiver_shift != link.shift) return rejectOutput(session, callee);
                }
                if (callee.retention.aligned_output != null) {
                    if (r.kind != .call or dep.displacement == .unknown) return rejectOutput(session, callee);
                    if (dep.displacement == .table) {
                        const input = dep.displacement.table;
                        const table = s.data.getPtr(u.relocations[input.binding].target) orelse return rejectOutput(session, callee);
                        if (table.kind != .rodata or table.pointers.len != 0 or table.bytes.len < input.bytes) return rejectOutput(session, callee);
                    }
                }
                const output = callee.retention.scratch_output orelse continue;
                if (r.kind != .call or dep.scratch_input != output.slot) return rejectOutput(session, callee);
            }
        }
        for (s.data.values()) |data| for (data.pointers) |ptr| {
            if (ptr.encoding != .callback64) continue;
            const callee = s.units.getPtr(ptr.target) orelse continue;
            if (callee.retention.privateOutput() != null) return rejectOutput(session, callee);
        };
    }

    // A narrow-result frame can lend loaded pointers to read-only leaves.
    // Helpers that can write their arguments still need actual stack slots.
    fn closedFrame(s: *const Snapshot, u: *const Unit) bool {
        if (u.retention.writes != .frame) return false;
        for (u.bindings(), u.relocations) |*dep, r| {
            if (r.kind != .call) return false;
            const helper = s.units.getPtr(r.target) orelse return false;
            if (helper.retention.writes == .reader) continue;
            if (dep.record_arguments != .stack_slots or helper.retention.writes != .forwarding) return false;
            for (helper.relocations) |method| {
                if (method.kind != .call) return false;
                const leaf = s.units.getPtr(method.target) orelse return false;
                if (leaf.retention.writes != .reader) return false;
            }
        }
        return true;
    }

    fn writesOutput(s: *const Snapshot, first: TextReloc, slot: u8, width: ir.Width, all_returns: bool) bool {
        var edge = first;
        var input = slot;
        for (0..s.units.count()) |_| {
            if (edge.kind != .call) return false;
            const callee = s.units.getPtr(edge.target) orelse return false;
            for (callee.retention.outputs) |output| {
                if (output.slot != input) continue;
                if (all_returns and !output.all_returns) return false;
                switch (output.source) {
                    .store => |size| return size == width,
                    .forward => |forward| {
                        edge = callee.relocations[forward.binding];
                        input = forward.slot;
                    },
                }
                break;
            } else return false;
        }
        return false;
    }

    fn blockingWait(s: *const Snapshot, caller: *const Unit, wait: u32, decoder: u32) bool {
        const decode = s.units.getPtr(caller.relocations[decoder].target) orelse return false;
        const wrapper = s.units.getPtr(caller.relocations[wait].target) orelse return false;
        if (decode.retention.linux_body != .decoder or wrapper.retention.linux_body != .wait4) return false;
        const syscall = s.units.getPtr(wrapper.relocations[wrapper.retention.linux_body.wait4].target) orelse return false;
        return syscall.retention.linux_body == .syscall4;
    }

    // These calls don't publish the descriptor address, even on failure
    // or a partial send. This says nothing about output initialization,
    // futex word updates or the lifetime of MSG_ZEROCOPY payload pages.
    fn borrowsDescriptor(s: *const Snapshot, wrapper: *const Unit) bool {
        const body = wrapper.retention.linux_body;
        const binding = switch (body) {
            .recvmsg, .sendmsg, .sendmmsg, .futex => |index| index,
            else => return false,
        };
        const edge = wrapper.relocations[binding];
        if (edge.kind != .call) return false;
        const syscall = s.units.getPtr(edge.target) orelse return false;
        if (body == .recvmsg or body == .sendmsg) return syscall.retention.linux_body == .syscall3;
        return syscall.retention.linux_body == .syscall4;
    }

    const Symbols = std.array_hash_map.String(void);

    // Checking an overridden callback default demands its body, but only
    // the installed function has a relocation. Follow addresses as well as
    // calls, including tables reached through other tables.
    fn runtimeSymbols(s: *const Snapshot, scratch: Allocator, queue: *const Queue) !Symbols {
        var live: Symbols = .empty;
        // An in-body @export queues a global name for a normal declaration.
        // Use the object writer's symbol boundary for both code and data.
        for (s.units.keys(), s.units.values()) |name, *unit| {
            if (unit.aliases.items.len != 0 or (std.mem.findScalar(u8, name, ':') == null and
                (s.entry == null or !std.mem.eql(u8, name, s.entry.?)))) try live.put(scratch, name, {});
        }
        for (s.data.keys(), s.data.values()) |name, *cell| {
            if (cell.public != null or cell.aliases.len != 0 or std.mem.findScalar(u8, name, ':') == null) try live.put(scratch, name, {});
        }
        try s.followSymbols(scratch, &live);
        if (s.entry) |entry| try live.put(scratch, entry, {});
        for (queue.symbols.items) |test_symbol| try live.put(scratch, test_symbol, {});
        if (s.test_allocator) |hooks| {
            try live.put(scratch, hooks.setup, {});
            if (hooks.teardown) |teardown| try live.put(scratch, teardown, {});
        }
        if (s.output == .object or s.output == .library) {
            try s.followSymbols(scratch, &live);
            return live;
        }
        // A private Zig table can hold many methods while its users call
        // only one. Keep both halves of each edge until the reachable code
        // and its reachable tables agree on which methods may be invoked.
        var calls = call_borrow.Callbacks.init(0);
        for (s.units.values()) |*unit| for (unit.retention.callback_casts.items) |cast| {
            if (!cast.direct) try calls.casts.append(scratch, cast);
        };
        var pending: std.array_hash_map.String(call_borrow.Callbacks.Shape) = .empty;
        var any = false;
        var i: usize = 0;
        while (i < live.count()) {
            while (i < live.count()) : (i += 1) {
                const name = live.keys()[i];
                if (s.units.getPtr(name)) |unit| {
                    for (unit.relocations) |r| try live.put(scratch, r.target, {});
                    for (unit.retention.calls_indirect.items) |call| {
                        if (!call.auto) continue;
                        if (call.method) |method| {
                            if (s.tableMethod(unit.relocations[method.binding], method.offset)) |target| {
                                try live.put(scratch, target, {});
                                continue;
                            }
                        }
                        if (calls.erased(call.shape)) {
                            any = true;
                        } else try calls.matched.put(scratch, call.shape.?, true);
                    }
                } else if (s.data.getPtr(name)) |cell| {
                    for (cell.pointers) |ptr| {
                        if (cell.kind == .rodata and ptr.encoding == .callback64) {
                            if (s.units.getPtr(ptr.target)) |u| if (u.retention.callback_shape) |shape| {
                                try pending.put(scratch, ptr.target, shape);
                                continue;
                            };
                        }
                        try live.put(scratch, ptr.target, {});
                    }
                }
            }
            for (pending.keys(), pending.values()) |name, shape| {
                if (any or calls.matched.contains(shape)) try live.put(scratch, name, {});
            }
        }
        return live;
    }

    fn followSymbols(s: *const Snapshot, scratch: Allocator, live: *Symbols) !void {
        var i: usize = 0;
        while (i < live.count()) : (i += 1) {
            const name = live.keys()[i];
            if (s.units.getPtr(name)) |unit| {
                for (unit.relocations) |r| try live.put(scratch, r.target, {});
            } else if (s.data.getPtr(name)) |cell| {
                for (cell.pointers) |ptr| try live.put(scratch, ptr.target, {});
            }
        }
    }

    fn rejectRetention(s: *const Snapshot, session: *Session, name: []const u8, site: Location) !void {
        const u = s.units.getPtr(name).?;
        try session.saveDiagnostic(.at(u.file, .{ .line = u.line + site.line, .column = site.column }, .{ .expression_failure = error.UnsupportedBody }));
        return error.UnsupportedBody;
    }

    fn rejectFrame(s: *const Snapshot, session: *Session, name: []const u8, site: Location, frame: call_borrow.Frame.Summary) !void {
        const store = frame.retaining_store orelse return s.rejectRetention(session, name, site);
        const u = s.units.getPtr(name).?;
        const dep = &u.bindings()[store.binding];
        const origin = dep.check_expanded orelse dep.check_retention orelse return s.rejectRetention(session, name, site);
        if (!std.meta.eql(origin, site)) return s.rejectRetention(session, name, site);
        const callee = s.units.getPtr(u.relocations[store.binding].target).?;
        var d = Diagnostic.at(u.file, .{ .line = u.line + site.line, .column = site.column }, .{ .expression_failure = error.UnsupportedBody });
        d.notes = &.{.{
            .file = if (std.mem.eql(u8, u.file, callee.file)) null else callee.file,
            .location = .{ .line = callee.line + store.line, .column = 1 },
            .span = d.span,
            .message = "this store may retain a pointer to local storage after the caller returns",
        }};
        try session.saveDiagnostic(d);
        return error.UnsupportedBody;
    }

    // External relocations can name even file-qualified Zig functions. The
    // resolver appends input atoms and extracted archive members after Zig's
    // atoms. Their references belong to this link, never to the cached build.
    fn checkLinkedRetention(s: *const Snapshot, session: *Session, scratch: Allocator, text: []const Atom, data: []const Data) !void {
        if (s.deferred_retention.count() == 0) return;
        var live: Symbols = .empty;
        for (text) |a| for (a.calls) |r| try live.put(scratch, r.target, {});
        for (data) |cell| for (cell.pointers) |ptr| try live.put(scratch, ptr.target, {});
        try s.followSymbols(scratch, &live);
        for (s.deferred_retention.keys(), s.deferred_retention.values()) |name, site| {
            if (live.contains(name)) return s.rejectRetention(session, name, site);
        }
    }

    fn frameProofs(s: *const Snapshot, scratch: Allocator, indirect: union(enum) { resolved, methods_only: ?[]const call_borrow.Frame.Summary }) ![]const call_borrow.Frame.Summary {
        const Frame = call_borrow.Frame;
        const units = s.units.values();
        const nodes = try scratch.alloc(Frame.Node, units.len);
        var reuse = if (indirect == .methods_only) indirect.methods_only else null;
        var erased_callers: std.ArrayList(usize) = .empty;
        var taken: std.array_hash_map.Auto(usize, void) = .empty;
        var aliases: std.StringHashMapUnmanaged(usize) = .empty;
        var uncertain = false;
        var callbacks = call_borrow.Callbacks.init(units.len);
        for (units, 0..) |*u, i| {
            // Only the resolved pass rewrites task calls and their guards.
            if (u.retention.futures.len != 0 or u.retention.group.len != 0) reuse = null;
            try callbacks.casts.appendSlice(scratch, u.retention.callback_casts.items);
            for (u.aliases.items) |alias| try aliases.put(scratch, alias.name, i);
        }
        for (units) |*u| for (u.bindings(), u.relocations) |*dep, r| {
            if (r.kind != .code_address) continue;
            // Only Zig calls have a shape. An extern uses the C ABI and
            // needs a cast to reach one; erased calls stay unresolved below.
            if (dep.kind == .extern_address or dep.kind.call.c_abi) continue;
            const target = s.units.getIndex(r.target) orelse aliases.get(r.target) orelse {
                uncertain = true;
                continue;
            };
            try taken.put(scratch, target, {});
        };
        for (s.data.values()) |data| for (data.pointers) |ptr| {
            if (ptr.encoding != .callback64) continue;
            const target = s.units.getIndex(ptr.target) orelse aliases.get(ptr.target) orelse {
                uncertain = true;
                continue;
            };
            try taken.put(scratch, target, {});
        };
        for (units, nodes, s.units.keys(), 0..) |*u, *node, key, i| {
            node.* = .{
                .body = u.frame,
                .hidden_result = u.retention.hidden_result,
                .unused_inputs = u.retention.unused_inputs,
                .address_loans = u.retention.loans.addresses,
                // Only expanded borrows consult the erased callback proof.
                .root = indirect == .resolved or for (u.bindings()) |*dep| {
                    if (dep.expanded_borrow != null) break true;
                } else false,
                .allocator_factory = if (std.mem.eql(u8, key, import_path.std_prefix ++ "heap/ArenaAllocator.zig:allocator"))
                    .arena
                else if (std.mem.eql(u8, key, import_path.std_prefix ++ "heap/BufferFirstAllocator.zig:allocator"))
                    .buffer_first
                else
                    .none,
                .allocator_wrapper = u.retention.allocator_wrapper,
                .allocator_input = u.retention.allocator_input,
                .loan_roots = u.retention.loan_roots.items,
                .targets = &.{},
                .library = std.mem.startsWith(u8, u.file, import_path.std_prefix ++ "heap/") or
                    std.mem.eql(u8, u.file, import_path.std_prefix ++ "testing/FailingAllocator.zig") or
                    std.mem.eql(u8, u.file, import_path.std_prefix ++ "mem/Allocator.zig"),
            };
            const frame = u.frame orelse continue;
            const calls = try scratch.alloc([]const usize, frame.calls.len);
            for (frame.calls, calls) |call, *targets| {
                targets.* = &.{};
                if (call.binding) |binding| {
                    const reloc = u.relocations[binding];
                    const target = s.units.getIndex(reloc.target) orelse continue;
                    targets.* = try scratch.dupe(usize, &.{target});
                } else if (!uncertain and !callbacks.erased(call.shape)) {
                    const erase = indirect == .methods_only and call.allocator == null and !call.receiver_method;
                    if (erase and reuse == null) continue;
                    var choices: std.ArrayList(usize) = .empty;
                    for (taken.keys()) |target| {
                        if (!units[target].retention.auto_callback) continue;
                        if (units[target].retention.callback_shape == null) {
                            choices.clearRetainingCapacity();
                            break;
                        }
                        if (std.meta.eql(call.shape, units[target].retention.callback_shape)) try choices.append(scratch, target);
                    }
                    if (!erase) {
                        targets.* = choices.items;
                    } else if (choices.items.len != 0) {
                        // Even an unreachable caller contributes guard slots.
                        if (call.known != null) {
                            reuse = null;
                            continue;
                        }
                        try erased_callers.append(scratch, i);
                    }
                }
            }
            node.targets = calls;
        }
        if (reuse) |resolved| if (try Frame.canReuse(scratch, nodes, erased_callers.items)) return resolved;
        if (indirect == .resolved) for (units, nodes) |*u, *node| {
            if (u.retention.futures.len != 0) try s.scopeFuture(scratch, nodes, node, u, u.retention.futures);
            if (u.retention.group.len != 0) try s.scopeFuture(scratch, nodes, node, u, u.retention.group);
        };
        const frames = try Frame.solve(scratch, s.arena.child_allocator, nodes);
        if (indirect == .resolved) for (frames, s.units.keys()) |*frame, name| {
            const field = frame.privateField() orelse continue;
            if (!s.privateSymbol(name)) continue;
            var found = false;
            frame.scoped = for (units, 0..) |*u, caller| {
                for (u.relocations, 0..) |r, binding| {
                    if (!std.mem.eql(u8, r.target, name)) continue;
                    if (r.kind != .call or !field.contained(nodes, frames, caller, binding)) break;
                    found = true;
                } else continue;
                break false;
            } else found;
        };
        return frames;
    }

    fn nestedGroup(s: *const Snapshot, nodes: []const call_borrow.Frame.Node, entry: usize) bool {
        const wrapper = nodes[entry];
        const body = wrapper.body orelse return false;
        if (!body.forwardsGroup() or wrapper.targets[0].len != 1) return false;
        const task = wrapper.targets[0][0];
        const count = s.units.values()[task].retention.nested_submissions;
        if (count == 0) return false;
        const nested = nodes[task].body orelse return false;
        var found: usize = 0;
        for (nested.calls, nodes[task].targets) |call, targets| {
            if (call.len != 6 or nested.args[call.start + 1] != 1) continue;
            if (targets.len != 1) return false;
            const name = s.units.keys()[targets[0]];
            if (!std.mem.eql(u8, name, "std:Io/Threaded.zig:groupConcurrent") and !std.mem.eql(u8, name, "std:Io/Threaded.zig:groupAsync")) return false;
            found += 1;
        }
        return count == found;
    }

    fn scopeFuture(s: *const Snapshot, scratch: Allocator, nodes: []const call_borrow.Frame.Node, node: *call_borrow.Frame.Node, u: *const Unit, futures: []const call_borrow.Frame.Future) !void {
        const body = node.body orelse return;
        const names = s.units.keys();
        const pool = "std:Io/Threaded.zig:";
        const group = futures[0].method.isGroup();
        const wait = if (group) pool ++ "groupAwait" else pool ++ "await";
        const cancel_task = if (group) pool ++ "groupCancel" else pool ++ "cancel";
        // Group submissions share a receiver. Each standalone future must
        // independently match its own proven completion sites on replay.
        const receivers = if (group) futures[0..1] else futures;
        for (receivers) |future| {
            var count: usize = 0;
            for (body.calls, node.targets) |call, choices| {
                if (call.len == 0 or body.args[call.start] != future.slot) continue;
                if (choices.len != 1) return;
                const dep = u.bindings()[call.binding orelse return];
                if (dep.kind != .call) return;
                const name = names[choices[0]];
                if (future.select) {
                    if (!std.mem.startsWith(u8, name, call_borrow.Frame.Future.select_prefix)) return;
                    if (std.mem.endsWith(u8, name, ":await") or std.mem.endsWith(u8, name, ":awaitMany")) continue;
                    const discard = std.mem.endsWith(u8, name, ":cancelDiscard");
                    if (!discard and !std.mem.endsWith(u8, name, ":cancel")) return;
                    var canceled = false;
                    for (nodes[choices[0]].targets) |targets| {
                        if (targets.len != 1) return;
                        const callee = names[targets[0]];
                        if (std.mem.eql(u8, callee, "std:debug.zig:assert")) continue;
                        if (std.mem.startsWith(u8, callee, ":generic:16:std:Io.zig:Queue") and
                            (std.mem.endsWith(u8, callee, ":close") or std.mem.endsWith(u8, callee, ":getOneUncancelable"))) continue;
                        if (canceled) return;
                        if (discard) {
                            if (!std.mem.eql(u8, callee, cancel_task)) return;
                        } else {
                            if (!std.mem.eql(u8, callee, "std:Io.zig:Group:cancel")) return;
                            const wrapper = nodes[targets[0]].targets;
                            if (wrapper.len == 0 or wrapper[0].len != 1 or !std.mem.eql(u8, names[wrapper[0][0]], cancel_task)) return;
                            for (wrapper[1..]) |other| if (other.len != 1 or !std.mem.eql(u8, names[other[0]], "std:debug.zig:assert")) return;
                        }
                        canceled = true;
                    }
                    if (!canceled) return;
                    count += 1;
                    continue;
                }
                const prefix = ":generic:17:std:Io.zig:Future";
                switch (dep.kind.call.result) {
                    .error_scalar => |result| {
                        if (future.method != .concurrent or call.len != 2 or result.payload != .integer or dep.kind.call.result.indirectLayout() != null) return;
                        if (!std.mem.startsWith(u8, name, prefix ++ "!")) return;
                    },
                    .plain_void => {
                        const void_prefix = prefix ++ std.fmt.comptimePrint("t{d}:", .{@backingInt(frontend.Zir.Inst.Ref.void_type)});
                        if (call.len != 2 or (!group and (future.method != .concurrent or !std.mem.startsWith(u8, name, void_prefix)))) return;
                    },
                    .error_void => {
                        if (call.len != 2 or (!group and !std.mem.startsWith(u8, name, prefix ++ "!"))) return;
                    },
                    .error_record => |result| {
                        if (future.method != .concurrent or call.len != 3 or s.units.values()[choices[0]].retention.hidden_result != 2) return;
                        if (!std.mem.startsWith(u8, name, prefix ++ "!r") or result.payload.publishesBorrow()) return;
                    },
                    .array, .record => {
                        if (group or call.len != 3 or s.units.values()[choices[0]].retention.hidden_result != 2) return;
                        if (dep.kind.call.result == .record) {
                            if (!std.mem.startsWith(u8, name, prefix ++ "D") or dep.kind.call.result.record.publishesBorrow()) return;
                        } else if (!std.mem.startsWith(u8, name, prefix ++ "A0:")) return;
                    },
                    else => return,
                }
                if (group) {
                    if (!std.mem.eql(u8, name, "std:Io.zig:Group:await") and !std.mem.eql(u8, name, "std:Io.zig:Group:cancel")) return;
                } else if (!(std.mem.endsWith(u8, name, ":await") or std.mem.endsWith(u8, name, ":cancel"))) return;
                const wrapper = nodes[choices[0]];
                if (wrapper.targets.len == 0 or wrapper.targets[0].len == 0) return;
                // Await and cancel have the same ABI. Both complete the task;
                // any other compatible target defeats the contract.
                for (wrapper.targets[0]) |target| {
                    if (!std.mem.eql(u8, names[target], wait) and !std.mem.eql(u8, names[target], cancel_task)) return;
                }
                for (wrapper.targets[1..]) |other| if (other.len != 1 or !std.mem.eql(u8, names[other[0]], "std:debug.zig:assert")) return;
                count += 1;
            }
            if (count != future.completions) return;
        }
        // The scheduler's private context copy expires on completion. Apply
        // the actual task's effects to the tuple and result instead, keeping
        // stores through the context visible to the normal frame solver.
        const copy = try scratch.create(call_borrow.Frame);
        copy.* = body.*;
        const calls = try scratch.dupe(@TypeOf(body.calls[0]), body.calls);
        const args = try scratch.dupe(ir.Ref, body.args);
        const edges = try scratch.dupe([]const usize, node.targets);
        const tuples = try scratch.alloc(ir.Ref, if (group) futures.len else 0);
        var capture: ?ir.Ref = null;
        for (futures, 0..) |submission, i| {
            const entry = u.relocations[submission.entry];
            if (entry.kind != .code_address or !std.mem.endsWith(u8, entry.target, ":start")) return;
            const task = s.units.getIndex(entry.target) orelse return;
            const producer = for (body.steps) |step| {
                if (step.op == .call and step.dst == submission.producer) break step.src;
            } else return;
            const targets = node.targets[producer];
            const submit = switch (submission.method) {
                inline else => |method| pool ++ @tagName(method),
            };
            if (targets.len != 1 or !std.mem.eql(u8, names[targets[0]], submit)) return;
            const launch = &calls[producer];
            if (submission.method == .concurrent) {
                // Unlike async, concurrent takes a length instead of an
                // eager result slice. Use its private output for the task's
                // pointer-free result, never the scheduler's userdata.
                args[launch.start] = args[launch.start + 3];
                args[launch.start + 1] = args[launch.start + 7];
            } else args[launch.start] = args[launch.start + @as(u32, if (group) 2 else 4)];
            if (group) tuples[i] = args[launch.start];
            if (submission.capture == args[launch.start]) {
                if (!s.nestedGroup(nodes, task)) return;
                capture = submission.capture;
            }
            launch.len = if (group) 1 else 2;
            launch.known = null;
            edges[producer] = try scratch.dupe(usize, &.{task});
        }
        if (group) {
            // Substitution removes the group argument. Completion must not
            // publish that storage even if the task only borrows the tuple.
            const future = futures[0];
            if (future.capture != capture) return;
            const storage = if (future.select) future.slot - 1 else future.slot;
            node.loan_roots = try std.mem.concat(scratch, call_borrow.Frame.Loan, &.{ node.loan_roots, &.{.{ .storage = storage }} });
            node.group_context = .{ .tuples = tuples, .slot = future.slot, .stable_end = future.stable_end, .capture = capture };
        }
        copy.calls = calls;
        copy.args = args;
        node.body = copy;
        node.targets = edges;
    }

    fn privateSymbol(s: *const Snapshot, name: []const u8) bool {
        if (std.mem.findScalar(u8, name, ':') == null or s.units.getPtr(name).?.aliases.items.len != 0) return false;
        if (s.entry) |entry| if (std.mem.eql(u8, entry, name)) return false;
        for (s.data.values()) |data| for (data.pointers) |ptr| {
            if (std.mem.eql(u8, ptr.target, name)) return false;
        };
        return true;
    }

    // Recheck all call sites, including reused ones. A private function
    // can publish static storage even when its signature accepts stack data.
    fn staticCallers(s: *const Snapshot, scratch: Allocator, name: []const u8, slots: call_borrow.Inputs, words: call_borrow.Inputs, frames: []const call_borrow.Frame.Summary) !bool {
        var work: LoanWork = .empty;
        var target = name;
        var required = slots;
        var i: usize = 0;
        while (true) : (i += 1) {
            if (!s.privateSymbol(target)) return false;
            var called = false;
            for (s.units.values(), frames, 0..) |*u, summary, index| for (u.bindings(), u.relocations, 0..) |*dep, r, binding| {
                if (!std.mem.eql(u8, r.target, target)) continue;
                if (r.kind != .call) return false;
                called = true;
                // A caller can close a loan and still return the address as an integer.
                if (i == 0 and !words.subsetOf(dep.static_inputs)) return false;
                if (required.subsetOf(dep.static_inputs) or (i == 0 and summary.closesCall(u.frame, binding))) continue;
                // Through private wrappers follow only unchanged parameters,
                // requiring static storage at every source.
                const frame = u.frame orelse return false;
                var missing = required.differenceWith(dep.static_inputs).iterator(.{});
                while (missing.next()) |slot| {
                    const param = frame.forwardedParameter(binding, slot) orelse return false;
                    try work.put(scratch, .{ .unit = index, .slot = param }, {});
                }
            };
            if (!called) return false;
            if (i == work.count()) return true;
            const caller = work.keys()[i];
            target = s.units.keys()[caller.unit];
            required = .empty;
            required.set(caller.slot);
        }
    }

    fn joinedThread(s: *const Snapshot, u: *const Unit, frame: call_borrow.Frame.Summary, frames: []const call_borrow.Frame.Summary) bool {
        const proof = u.retention.joined orelse return false;
        if (frame.unknown or frame.guarded_escape or frame.escape_destination != proof.packet) return false;
        if (proof.storage) |storage| {
            if (frame.sole_escape != storage) return false;
        } else if (frame.loan_escapes) return false;
        const clone = u.relocations[proof.clone];
        const join = u.relocations[proof.join];
        const entry = u.relocations[proof.entry];
        if (clone.kind != .call or !std.mem.eql(u8, clone.target, "std:os/linux.zig:clone") or
            join.kind != .call or !std.mem.eql(u8, join.target, "std:Thread.zig:join") or entry.kind != .code_address) return false;
        if (proof.alternate_join) |binding| {
            const alternate = u.relocations[binding];
            if (alternate.kind != .call or !std.mem.eql(u8, alternate.target, join.target)) return false;
        }
        const target = s.units.getIndex(entry.target) orelse return false;
        if (!frames[target].consumesPacket()) return false;
        if (proof.output == null) return true;
        const wrapper = &s.units.values()[target];
        const body = wrapper.retention.linux_body;
        if (body != .packet_call) return false;
        const callback = wrapper.bindings()[body.packet_call];
        // A fallible callback's output is only guaranteed on success. The
        // join returns no status, so it cannot discharge that requirement.
        return callback.kind == .call and callback.kind.call.result == .plain_void and
            s.writesOutput(wrapper.relocations[body.packet_call], 0, .dword, false);
    }

    // Recheck the resolved graph, including reused callers. A body edit
    // can turn a consumer into a setter without changing its signature.
    fn checkRetention(s: *Snapshot, session: *Session, scratch: Allocator, queue: *const Queue) !void {
        const units = s.units.values();
        // Even without a known descriptor store, a used opaque input can
        // expose an untracked destination. Require the current direct body.
        var guarded = false;
        var expanded_calls = false;
        var outputs = false;
        var live: ?Symbols = null;
        var frames: ?[]const call_borrow.Frame.Summary = null;
        var receivers: std.AutoHashMapUnmanaged(*const Sema.Dependency, bool) = .empty;
        for (units, s.units.keys(), 0..) |*u, name, index| {
            if (u.retention.require_wait) |proof| if (!s.blockingWait(u, proof.wait, proof.decoder)) {
                try session.saveDiagnostic(.at(u.file, .{ .line = u.line + proof.site.line, .column = proof.site.column }, .{ .lowering = "use of undefined value here causes illegal behavior" }));
                return error.Uninitialized;
            };
            if (u.retention.privateOutput() != null) outputs = true;
            if (u.retention.check_frame orelse u.retention.check_loans) |site| {
                if (frames == null) frames = try s.frameProofs(scratch, .resolved);
                const frame = frames.?[index];
                if (u.retention.check_packet and !frame.consumesPacket()) return s.rejectRetention(session, name, site);
                const lent = u.retention.lent_inputs;
                const joined = s.joinedThread(u, frame, frames.?);
                if (!joined) if (u.retention.joined) |proof| if (proof.output) |read| {
                    try session.saveDiagnostic(.at(u.file, .{ .line = u.line + read.line, .column = read.column }, .{ .lowering = "use of undefined value here causes illegal behavior" }));
                    return error.Uninitialized;
                };
                const words: call_borrow.Inputs = if (u.retention.check_input_words) frame.publishedInputWords() else .empty;
                const closed = if (u.retention.check_input_words)
                    frame.containsLoans()
                else if (u.retention.check_frame != null)
                    frame.containsLoans() or joined
                else
                    !frame.unknown and !frame.loan_escapes;
                // Sema tracks returned borrows, including indirect returns.
                const published = if (lent.count() == 0) lent else frame.publishedLoans(u.retention.hidden_result, u.retention.byte_slice_starts, u.retention.leading_slices).intersectWith(lent);
                if (!closed or published.count() != 0 or words.count() != 0) {
                    if (!closed or !try s.staticCallers(scratch, name, published, words, frames.?)) {
                        if (live == null) live = try s.runtimeSymbols(scratch, queue);
                        if (live.?.contains(name)) return s.rejectRetention(session, name, site);
                    }
                    // A linked object can introduce callers outside the Zig graph.
                    _ = try s.deferred_retention.getOrPutValue(s.arena.allocator(), name, site);
                }
            }
            if (u.retention.check_indirect != null or u.retention.check_expanded != null) guarded = true;
            // A gather can feed a local read without a subsequent table loan.
            if (u.retention.gather) |edge| if (u.bindings()[edge.binding].check_retention) |site| {
                if (s.scratchWriter(u, edge.binding) == null) return s.rejectRetention(session, name, site);
            };
            for (u.bindings(), u.relocations) |*dep, r| {
                if (dep.expanded_borrow != null) expanded_calls = true;
                if (dep.check_expanded != null) guarded = true;
                if (dep.require_managed) |site| if (s.resultStorage(r) != .managed) return s.rejectRetention(session, name, site);
                for (dep.require_outputs) |proof| if (!s.writesOutput(r, proof.slot, proof.width, proof.all_returns)) {
                    try session.saveDiagnostic(.at(u.file, .{ .line = u.line + proof.site.line, .column = proof.site.column }, .{ .lowering = "use of undefined value here causes illegal behavior" }));
                    return error.Uninitialized;
                };
                if (dep.require_external) |proof| if (!s.externalResult(r, proof.args, dep.local_source)) {
                    if (proof.allow_frame and frames == null) frames = try s.frameProofs(scratch, .resolved);
                    if (!proof.allow_frame or !frames.?[index].closed()) return s.rejectRetention(session, name, proof.site);
                };
                if (dep.require_slot) |site| {
                    const callee = if (r.kind == .call) s.units.getPtr(r.target) else null;
                    if (callee == null or !callee.?.retention.returns_slot) {
                        try session.saveDiagnostic(.at(u.file, .{ .line = u.line + site.line, .column = site.column }, .{ .expression_failure = error.UnsupportedBody }));
                        return error.UnsupportedBody;
                    }
                }
                if (dep.require_storage) |site| {
                    const callee = if (r.kind == .call) s.units.getPtr(r.target) else null;
                    if (callee == null or !callee.?.retention.returns_storage) {
                        try session.saveDiagnostic(.at(u.file, .{ .line = u.line + site.line, .column = site.column }, .{ .expression_failure = error.UnsupportedBody }));
                        return error.UnsupportedBody;
                    }
                }
                if (dep.require_reads) |proof| reads: {
                    const target = if (r.kind == .call) s.units.getIndex(r.target) else null;
                    if (target == null or !proof.slots.subsetOf(units[target.?].retention.read_addresses) or
                        (proof.writer != null and !try s.consumesAddress(scratch, target.?, proof.writer.?)) or
                        !try s.consumesHandles(scratch, &units[target.?], u, proof))
                    {
                        // A callee can copy a handle into private state instead
                        // of forwarding its parameter. Follow those copies and
                        // the result through the caller's entire frame.
                        if (target != null and proof.handles.count() != 0 and proof.slots.count() == 0 and proof.writer == null) {
                            if (frames == null) frames = try s.frameProofs(scratch, .resolved);
                            if (frames.?[index].closed()) break :reads;
                        }
                        try session.saveDiagnostic(.at(u.file, .{ .line = u.line + proof.site.line, .column = proof.site.column }, .{ .expression_failure = error.UnsupportedBody }));
                        return error.UnsupportedBody;
                    }
                }
                const site = dep.check_retention orelse continue;
                guarded = true;
                // An incoming parent predates this frame. Closing the caller's
                // stack cannot discharge the callee's obligation to its owner.
                if (dep.recovered_inputs.count() != 0) {
                    if (frames == null) frames = try s.frameProofs(scratch, .resolved);
                    const target = if (r.kind == .call) s.units.getIndex(r.target) else null;
                    const published = if (target) |j| frames.?[j].published(units[j].retention.hidden_result) else call_borrow.Inputs.full;
                    if (published.intersectWith(dep.recovered_inputs).count() != 0) {
                        if (live == null) live = try s.runtimeSymbols(scratch, queue);
                        if (live.?.contains(name)) return s.rejectRetention(session, name, site);
                        _ = try s.deferred_retention.getOrPutValue(s.arena.allocator(), name, site);
                        continue;
                    }
                }
                // A private frame can discard a leaked address. A Linux
                // descriptor loan still requires the exact syscall helper.
                if (r.kind == .call) if (s.units.getPtr(r.target)) |callee| switch (callee.retention.linux_body) {
                    .recvmsg, .sendmsg, .sendmmsg, .futex => if (!s.borrowsDescriptor(callee)) return s.rejectRetention(session, name, site),
                    else => {},
                };
                // Even a closed frame needs its scratch writer on every revision.
                if (dep.table_loan) |loan| if (loan.writer) |binding| {
                    if (s.scratchWriter(u, binding) == null) return s.rejectRetention(session, name, site);
                };
                if (!dep.require_view and !dep.require_control and dep.require_unused.count() == 0) continue;
                if (r.kind == .call) if (s.units.getIndex(r.target)) |target| {
                    const callee = &units[target];
                    var copies_only: bool = undefined;
                    if (try s.consumesDispatch(scratch, u, dep, target, &copies_only)) {
                        try receivers.put(scratch, dep, copies_only);
                        continue;
                    }
                    if (s.consumesTable(dep, callee)) continue;
                    if ((!dep.require_view or callee.retention.returns_view) and
                        (!dep.require_control or callee.retention.unused_inputs.isSet(1) or (callee.retention.linux_body == .recvmsg and s.borrowsDescriptor(callee))) and
                        s.excludesDestinations(r, callee.retention.unused_inputs, dep.require_unused)) continue;
                };
                const check_frame = !dep.require_view and !dep.require_control;
                var failure = site;
                if (check_frame) {
                    if (frames == null) frames = try s.frameProofs(scratch, .resolved);
                    if (frames.?[index].consumes(u.retention.check_expanded != null)) continue;
                    failure = u.escapeSite(frames.?[index], site);
                }
                if (live == null) live = try s.runtimeSymbols(scratch, queue);
                if (live.?.contains(name)) {
                    if (check_frame) return s.rejectFrame(session, name, failure, frames.?[index]);
                    return s.rejectRetention(session, name, site);
                }
                _ = try s.deferred_retention.getOrPutValue(s.arena.allocator(), name, failure);
            }
        }
        if (outputs) try s.checkOutputs(session);
        if (!guarded and !expanded_calls) return;

        // Taking an address only makes a target possible. Only actual
        // calls connect the caller to compatible address-taken bodies.
        var callbacks = call_borrow.Callbacks.init(units.len);
        for (units) |*u| {
            // A cast can feed a reused caller through a different unit.
            try callbacks.casts.appendSlice(scratch, u.retention.callback_casts.items);
            for (u.retention.calls_indirect.items) |call| if (call.shape) |key| try callbacks.matched.put(scratch, key, false);
        }
        var graph = try call_borrow.Retention.init(scratch, callbacks.end());
        // Integer addresses still need the byte-use proof for all targets.
        var callback_bytes: call_borrow.Inputs = .full;
        for (units, 0..) |*u, i| {
            if (u.retention.stores_descriptor and !s.borrowsDescriptor(u)) graph.publish(i);
            if (u.retention.forwards_descriptor) graph.forward(i);
            for (u.retention.calls_indirect.items) |call| try graph.call(scratch, i, callbacks.node(call.shape));
            for (u.bindings(), u.relocations) |*dep, r| {
                if (!r.targetsCode()) continue;
                if (r.kind != .call) {
                    const target = s.units.getIndex(r.target);
                    if (target) |j| callback_bytes.setIntersection(units[j].retention.byte_uses.consumed());
                    try callbacks.add(&graph, scratch, if (target) |j| units[j].retention.callback_shape else null, target);
                    continue;
                }
                // An unresolved body can retain its inputs even when no
                // lowered body in the snapshot stores a descriptor.
                const callee = s.units.getIndex(r.target) orelse {
                    graph.publish(i);
                    continue;
                };
                // Only this checked edge sees a private copy and an unused
                // context. Other callers still reach the indirect node.
                if (dep.dispatch_loan and (receivers.get(dep) orelse false)) continue;
                // A helper linking only this frame's records cannot publish
                // them. Recheck its writes even when the caller was reused.
                if (dep.record_arguments != .other and u.retention.writes == .frame and units[callee].retention.writes == .inputs) continue;
                try graph.call(scratch, i, callee);
            }
        }
        for (s.data.values()) |data| for (data.pointers) |ptr| {
            if (ptr.encoding != .callback64) continue;
            const target = s.units.getIndex(ptr.target);
            if (target) |j| callback_bytes.setIntersection(units[j].retention.byte_uses.consumed());
            try callbacks.add(&graph, scratch, if (target) |j| units[j].retention.callback_shape else null, target);
        };
        try callbacks.connect(&graph, scratch);
        graph.propagate();
        if (graph.retains(callbacks.all)) callback_bytes = .empty;

        for (units, 0..) |*u, i| {
            const candidate: Location = blk: {
                if (u.retention.check_expanded) |site| if (graph.retainsLocal(i)) break :blk site;
                if (u.retention.check_indirect) |site| if (callbacks.retains(graph, u.retention.calls_indirect.items)) break :blk site;
                const closed = s.closedFrame(u);
                var checked_factory: ?u32 = null;
                for (u.bindings(), u.relocations) |*dep, r| {
                    const origin = dep.check_expanded orelse dep.check_retention orelse continue;
                    const target = s.units.getIndex(r.target) orelse break :blk origin;
                    const private = dep.record_arguments != .other and u.retention.writes == .frame and units[target].retention.writes == .inputs;
                    if (dep.check_expanded) |site| {
                        if (r.kind != .call) break :blk site;
                        if (!private and graph.retains(target)) {
                            const factory = dep.receiver_factory orelse break :blk site;
                            if (factory != checked_factory and !try s.consumesReceiver(scratch, u, .{ .expanded = .{ .factory = factory, .graph = graph } })) break :blk site;
                            checked_factory = factory;
                        }
                    }
                    const site = dep.check_retention orelse continue;
                    if (receivers.contains(dep)) continue;
                    // The dispatcher can keep its own frame private while a
                    // callback publishes the caller's scratch table.
                    if (r.kind == .call and s.consumesTable(dep, &units[target])) {
                        if (dep.table_loan.?.writer == null or !graph.retains(target)) continue;
                    }
                    if (dep.receiver_loan) |loan| if (try s.consumesReceiver(scratch, u, .{ .address = loan })) continue;
                    // An opaque write need not be a typed descriptor store.
                    // Check even graphs without publishers on every replay.
                    const proof = dep.sources;
                    const unused = units[target].retention.unused_inputs;
                    if (private or closed or !graph.retains(target)) if (proof.fallback) |slots| {
                        if (s.excludesDestinations(r, unused, slots)) continue;
                    };
                    if (dep.loan) |slot| if (r.kind == .call and try s.consumesAddress(scratch, target, slot)) continue;
                    if (r.kind != .call or !proof.unused.subsetOf(unused)) break :blk site;
                    if (!proof.records.subsetOf(units[target].retention.record_inputs)) break :blk site;
                    if (proof.bytes.count() != 0) {
                        if (s.consumesBytes(target, proof.bytes, callback_bytes)) continue;
                    } else if (proof.records.count() != 0) continue;
                    break :blk site;
                }
                continue;
            };
            const name = s.units.keys()[i];
            if (frames == null) frames = try s.frameProofs(scratch, .resolved);
            const frame = frames.?[i];
            if (frame.consumes(u.retention.check_expanded != null)) continue;
            if (frame.scoped and u.retention.check_expanded == null) {
                _ = try s.deferred_retention.getOrPutValue(s.arena.allocator(), name, candidate);
                continue;
            }
            const site = u.escapeSite(frame, candidate);
            if (live == null) live = try s.runtimeSymbols(scratch, queue);
            if (live.?.contains(name)) return s.rejectFrame(session, name, site, frames.?[i]);
            _ = try s.deferred_retention.getOrPutValue(s.arena.allocator(), name, site);
        }
        // An erased destination requires a closed proof. Seeing no typed
        // stores among address-taken functions does not prove a callback
        // cannot retain a local descriptor through opaque storage.
        if (!expanded_calls) return;
        for (callbacks.all..callbacks.end()) |slot| graph.publish(slot);
        graph.propagate();
        var erased: ?[]const call_borrow.Frame.Summary = null;
        for (units, 0..) |*u, i| for (u.bindings(), u.relocations) |*dep, r| {
            const expanded = dep.expanded_borrow orelse continue;
            const site = expanded.site;
            if (r.kind == .call) if (s.units.getIndex(r.target)) |target| {
                if (!graph.retains(target)) continue;
                // Recheck every compatible target of a typed receiver or a
                // verified allocator method. Assume arbitrary callbacks save
                // every reachable argument.
                if (erased == null) erased = try s.frameProofs(scratch, .{ .methods_only = frames });
                const frame = erased.?[i];
                const loans_closed = !frame.unknown and !frame.loan_escapes;
                if (expanded.scope == .receiver and loans_closed) continue;
                const closed = if (expanded.scope == .records) loans_closed else frame.containsLoans();
                if (closed and frame.publishedLoans(u.retention.hidden_result, u.retention.byte_slice_starts, u.retention.leading_slices).intersectWith(u.retention.lent_inputs).count() == 0) continue;
            };
            if (live == null) live = try s.runtimeSymbols(scratch, queue);
            const name = s.units.keys()[i];
            if (live.?.contains(name)) return s.rejectRetention(session, name, site);
            _ = try s.deferred_retention.getOrPutValue(s.arena.allocator(), name, site);
        };
    }
};

const Ticket = scheduler.Ticket;
pub const Completion = struct { ticket: Ticket, code: x86.Code };
pub const Job = struct {
    ticket: Ticket,
    input: ir.Function,
    arena: Allocator,

    pub fn run(job: Job) !Completion {
        return .{ .ticket = job.ticket, .code = try x86.emit(job.arena, job.input) };
    }
};

pub fn deinit(s: *Session) void {
    s.cancel();
    s.retry.clear(s.gpa);
    if (s.committed) |*prev| prev.release(&.empty);
    s.* = undefined;
}

pub fn begin(s: *Session, source: [:0]const u8, entry: []const u8) !void {
    return s.beginFiles(&.{.{ .path = Files.root, .bytes = source }}, entry);
}

pub fn beginFiles(s: *Session, sources: []const Source, entry: []const u8) !void {
    var requested: ?[]const u8 = try s.request(Files.root, entry);
    errdefer s.rollback();
    var buffer: [512]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, s.gpa);
    var inputs: Files.Inputs = .empty;
    defer inputs.deinit(backing.allocator());
    for (sources) |src| {
        const slot = try inputs.getOrPut(backing.allocator(), src.path);
        if (slot.found_existing) return error.DuplicateFile;
        slot.value_ptr.* = src.bytes;
    }
    while (requested) |path| {
        requested = try s.supply(inputs.get(path) orelse return error.MissingFile);
    }
}

/// One synchronous source request at a time. A path is valid until supply
/// or cancel. The driver can release the bytes as soon as supply returns.
/// A null entry requests a relocatable object rooted at exports and public main.
pub fn request(s: *Session, root: []const u8, entry: ?[]const u8) ![]const u8 {
    try Files.checkPath(root);
    return s.startRequest(root, entry);
}

fn startRequest(s: *Session, root: []const u8, entry: ?[]const u8) ![]const u8 {
    if (s.state != .idle) return error.Busy;
    s.clearDiagnostic();
    // Snapshots retain static model identities. Wider CPUs also need AVX layouts.
    const cpu = if (s.cpu == backend.baseline.model) &backend.baseline else if (s.cpu == backend.v2.model) &backend.v2 else return error.UnsupportedCpu;
    s.state = .{ .discovering = .{ .snapshot = .{
        .arena = .init(s.gpa),
        .pending = .init(s.gpa),
        .output = if (entry == null) .object else .explicit,
        .entry = entry,
    } } };
    errdefer s.cancel();
    const d = &s.state.discovering;
    d.snapshot.files.abi = s.abi;
    d.snapshot.files.linux_range = s.linux_range;
    d.snapshot.files.cpu = cpu;
    const arena = try Snapshot.reserve(&d.snapshot.arena);
    if (entry) |name| d.snapshot.entry = try arena.dupe(u8, name);
    const first = try arena.dupe(u8, root);
    try d.snapshot.files.enqueue(arena, first);
    return first;
}

pub fn requestLibrary(s: *Session, root: []const u8) ![]const u8 {
    const path = try s.request(root, null);
    s.state.discovering.snapshot.output = .library;
    return path;
}

/// The default executable entry may resolve to a file-local Zig main.
pub fn requestMain(s: *Session, root: []const u8) ![]const u8 {
    const path = try s.request(root, "main");
    s.state.discovering.snapshot.output = .implicit;
    return path;
}

pub fn requestTests(s: *Session, root: []const u8, filters: []const []const u8) ![]const u8 {
    try Files.checkPath(root);
    return s.requestSelectedTests(root, .{ .filters = filters });
}

/// Test discovery can start inside the main module or std. Its ZIR still
/// owns file zero, but imports and names use its module-relative path.
pub fn requestSelectedTests(s: *Session, root: []const u8, selection: TestSelection) ![]const u8 {
    const relative = import_path.stdRelative(root) orelse root;
    if (!import_path.isMain(relative) or !import_path.canonical(relative)) return error.UnsupportedImport;
    try Files.checkPath(Io.Dir.path.basename(relative));
    const path = try s.startRequest(root, ":tests");
    errdefer s.cancel();
    const d = &s.state.discovering;
    d.snapshot.startup = .with_args;
    d.snapshot.files.is_test = true;
    d.snapshot.files.retry = &s.retry;
    d.selection = selection;
    if (selection == .filters) {
        const arena = d.snapshot.pending.allocator();
        const owned = try arena.alloc([]const u8, selection.filters.len);
        for (owned, selection.filters) |*dest, filter| dest.* = try arena.dupe(u8, filter);
        d.selection = .{ .filters = owned };
    } else if (selection == .nested_name) {
        d.selection = .{ .nested_name = try d.snapshot.pending.allocator().dupe(u8, selection.nested_name) };
    }
    return path;
}

/// Attach the validated graph before the first supply. Discovery borrows
/// it until the final supply or cancellation. Files own resolved edges.
pub fn setModules(s: *Session, modules: import_path.Modules) void {
    const d = &s.state.discovering;
    assert(d.snapshot.files.observed == 0);
    d.snapshot.files.modules = modules;
}

/// When the main module is inside std, check both import closures for
/// ownership. Reading std for that check does not select its tests.
pub fn setOverlappingRoots(s: *Session, main_dir: []const u8, std_dir: []const u8) !void {
    const snapshot = &s.state.discovering.snapshot;
    assert(snapshot.files.observed == 0);
    snapshot.files.overlap = .{ .main = main_dir, .standard = std_dir };
    try snapshot.files.enqueue(snapshot.arena.allocator(), import_path.std_prefix ++ "std.zig");
}

/// Syntax caches must skip byte demands, even for a file named *.zig.
pub fn wantsBytes(s: *const Session) bool {
    const need = s.state.discovering.snapshot.files.missing orelse return false;
    return need.kind == .bytes;
}

/// End discovery at the failed read. Only the observed prefix has source sites.
pub fn failRead(s: *Session, path: []const u8, err: anyerror) !void {
    defer s.rollback();
    const snapshot = &s.state.discovering.snapshot;
    const arena = snapshot.arena.allocator();
    const files = &snapshot.files;
    if (files.missing) |need| if (need.embed_site) |site| {
        const message = try arena.print("failed opening {q}: {t}", .{ site.literal, err });
        return s.saveDiagnostic(Sema.sourceDiagnostic(site.file, site.span, .{ .lowering = message }));
    };
    const message = try arena.print("unable to load {q}: {t}", .{ Io.Dir.path.basenamePosix(import_path.packageRelative(path)), err });
    var d = Diagnostic.forFile(path, .{ .lowering = message });
    for (files.by_path.values()[0..files.observed]) |file| {
        for (file.program.imports) |literal| {
            const target = file.named.get(literal) orelse file.imports.get(literal) orelse continue;
            if (!std.mem.eql(u8, target, path)) continue;
            d.notes = &.{Sema.sourceNote(&d, file, file.program.importSite(literal), "file imported here")};
            return s.saveDiagnostic(d);
        }
    }
    try s.saveDiagnostic(d);
}

/// Null means discovery is complete and lowering can start.
pub fn supply(s: *Session, bytes: [:0]const u8) !?[]const u8 {
    return s.supplyInput(.{ .bytes = bytes }, .scheduled);
}

/// Emit completed bodies before returning their scratch storage. Like
/// supply, this never publishes a revision or skips the final graph checks.
pub fn supplyAndGenerate(s: *Session, bytes: [:0]const u8) !?[]const u8 {
    return s.supplyInput(.{ .bytes = bytes }, .synchronous);
}

pub const Syntax = Program.Syntax;

/// The caller keeps the newest-language AST, its source and the ZIR generated
/// from that AST immutable until session deinit, including across rollback.
pub fn supplySyntax(s: *Session, parsed: *const Syntax) !?[]const u8 {
    return s.supplyInput(.{ .syntax = parsed }, .scheduled);
}

const Emission = enum { scheduled, synchronous };

fn supplyInput(s: *Session, input: Files.Input, emission: Emission) !?[]const u8 {
    if (s.state != .discovering) return error.NotRequested;
    errdefer s.rollback();
    const d = &s.state.discovering;
    const arena = d.snapshot.arena.allocator();
    const files = &d.snapshot.files;
    const previous = if (s.committed) |*prev| &prev.files else &Files.empty;
    if (files.observed == 0) {
        files.output_mode = switch (d.snapshot.output) {
            .object => .Obj,
            .library => .Lib,
            .implicit, .explicit => .Exe,
        };
        if (files.modules.count() != 0) {
            files.root_module = try arena.dupe(u8, files.modules.keys()[0]);
        } else if (files.is_test) files.root_module = "test";
    }
    const failure: Program.Diagnostics = .{
        .first = &s.diagnostic,
        .extra = if (s.collect_object_errors and d.snapshot.output == .object and d.selection == null) &s.extra_diagnostics else null,
    };
    const observed = files.observe(s.gpa, arena, input, previous, failure);
    if (s.diagnostic != null) s.frontend_count = 1 + s.extra_diagnostics.items.len;
    observed catch |err| {
        if (err == error.OutOfMemory) s.clearDiagnostic();
        return err;
    };
    if (s.frontend_count != 0) {
        if (files.observed != files.by_path.count() or d.queue != null) return error.Lowering;
        errdefer s.clearDiagnostic();
        d.queue = try d.snapshot.roots(null, failure);
    } else {
        if (files.observed < files.by_path.count()) return files.by_path.keys()[files.observed];
        if (try files.nextZon(s.gpa, &s.diagnostic)) |path| return path;
    }
    // Unchanged Zig sources say nothing about this revision's embedded or ZON bytes.
    if (d.selection == null and previous.sameTarget(files) and previous.embeds.count() == 0 and files.parsed == 0 and
        std.mem.eql(u8, files.root_module, previous.root_module) and
        s.committed.?.tests == null and std.mem.eql(u8, files.by_path.keys()[0], previous.by_path.keys()[0]) and
        sameEntry(&d.snapshot, &s.committed.?))
    {
        // An identical prefix makes the same next demand. Freeze the eager
        // exports before observing lazy files, then resume analysis from
        // those roots only if an observation changes.
        while (files.observed < previous.observed) {
            if (d.queue == null) d.queue = try d.snapshot.roots(null, failure);
            const path = previous.by_path.keys()[files.observed];
            try files.enqueue(arena, path);
            if (!std.mem.eql(u8, path, import_path.process_start) and !std.mem.eql(u8, path, import_path.builtin)) return path;
            // The identical prefix fixes all inputs to these generated files.
            const source = previous.by_path.values()[files.observed].program.tree.source;
            try files.observe(s.gpa, arena, .{ .bytes = source }, previous, .{ .first = &s.diagnostic });
        }
        if (d.queue) |*q| q.work.deinit(q.gpa);
        d.snapshot.release(previous);
        s.state = .relink;
        return null;
    }
    if (d.queue == null) d.queue = try d.snapshot.roots(d.selection, failure);
    // Start short-lived arenas on the stack. Larger bodies spill to the
    // session allocator and reuse that capacity across the remaining units.
    var buffer: [65536]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, s.gpa);
    var scratch = std.heap.ArenaAllocator.init(backing.allocator());
    defer scratch.deinit();
    const queue = &d.queue.?;
    while (d.snapshot.prepare(s, queue, &scratch, emission) catch |err| {
        if (err == error.OutOfMemory) {
            s.clearDiagnostic();
            return err;
        }
        if (queue.namespace_errors.entries.count() != 0) {
            errdefer s.clearDiagnostic();
            const entries = queue.namespace_errors.entries.values();
            try s.extra_diagnostics.ensureUnusedCapacity(s.gpa, entries.len);
            for (entries) |entry| {
                if (s.diagnostic == null) {
                    try s.saveDiagnostic(entry.diagnostic);
                } else s.extra_diagnostics.appendAssumeCapacity(try entry.diagnostic.clone(s.gpa));
            }
        }
        if (s.diagnostic != null) {
            errdefer s.clearDiagnostic();
            if (try queue.logs.finish(queue.scratch)) |log| {
                const extra = s.extra_diagnostics.items;
                const last = if (extra.len == 0) &s.diagnostic.? else &extra[extra.len - 1];
                last.compile_log = try s.gpa.dupe(u8, log.compile_log);
            }
        }
        return err;
    }) |needed| {
        // The suspended analysis restarts when its missing input arrives.
        queue.namespace_errors.entries.clearRetainingCapacity();
        if (needed.kind == .bytes) return needed.path;
        try files.enqueue(arena, needed.path);
        const bytes = if (std.mem.eql(u8, needed.path, import_path.builtin))
            builtin_source
        else
            files.embeds.get(needed.path) orelse return needed.path;
        try files.observe(s.gpa, arena, .{ .bytes = bytes }, previous, .{ .first = &s.diagnostic });
        if (try files.nextZon(s.gpa, &s.diagnostic)) |path| return path;
    }
    if (try queue.logs.finish(queue.scratch)) |log| {
        try s.saveDiagnostic(log);
        return error.ComptimeError;
    }
    files.modules = .empty;
    files.overlap = null;
    files.retry = null;
    files.discovery = null;
    queue.work.deinit(s.gpa);
    s.state = .{ .building = d.snapshot };
    try s.jobs.begin();
    return null;
}

fn sameEntry(a: *const Snapshot, b: *const Snapshot) bool {
    // Compare requests, not the file-qualified symbol resolved by roots.
    return a.output == b.output and (a.output != .explicit or std.mem.eql(u8, a.entry.?, b.entry.?));
}

pub fn cancel(s: *Session) void {
    s.clearDiagnostic();
    s.rollback();
}

fn saveFailure(s: *Session, sema: *const Sema, err: anyerror) !void {
    if (try sema.failureDiagnostic(err)) |d| {
        return s.saveDiagnostic(d);
    } else if (sema.reason) |reason| {
        try s.saveDiagnostic(.at((sema.error_file orelse sema.file).path, sema.location, reason));
    }
    if (s.failure_path.len == 0) return;
    const decl = sema.failedDeclaration();
    const p = &decl.file.program;
    if (decl.file.path.len > s.failure_path.len) return;
    const file = s.failure_path[0..decl.file.path.len];
    @memcpy(file, decl.file.path);
    s.failed_decl = .{
        .file = file,
        .location = p.lines.location(p.tree.tokenStart(p.tree.firstToken(decl.node))).?,
    };
}

fn saveDiagnostic(s: *Session, borrowed: Diagnostic) !void {
    s.diagnostic = try borrowed.clone(s.gpa);
}

/// Borrows the primary and subsequent diagnostics for the same lifetime.
pub fn diagnosticAt(s: *const Session, i: usize) ?Diagnostic {
    if (i == 0) return s.diagnostic;
    if (i > s.extra_diagnostics.items.len) return null;
    return s.extra_diagnostics.items[i - 1];
}

/// After a failure, only report sites we can check with the files in hand.
/// Return true when the diagnostic budget is full.
fn collectFailure(s: *Session, queue: *Snapshot.Queue, sema: *const Sema, err: anyerror) !bool {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    if (err == error.MissingFile) {
        sema.files.missing = null;
        if (sema.diagnostic == null) return false;
    }
    try queue.logs.collect(queue.scratch, sema.evaluation.log);
    // A use of a failed declaration can only give a fallback expression
    // or statement error. Keep concrete diagnostics from partial ZIR.
    if (s.frontend_count != 0 and sema.diagnostic == null) return false;
    const d = try sema.failureDiagnostic(err) orelse Diagnostic.at((sema.error_file orelse sema.file).path, sema.location, sema.reason orelse return false);
    if (s.diagnostic == null) {
        try s.saveDiagnostic(d);
        return false;
    }
    var i: usize = 0;
    while (s.diagnosticAt(i)) |previous| : (i += 1) {
        if (try previous.order(d, sema.arena) == .eq) return false;
    }
    try s.extra_diagnostics.ensureUnusedCapacity(s.gpa, 1);
    s.extra_diagnostics.appendAssumeCapacity(try d.clone(s.gpa));
    return 1 + s.extra_diagnostics.items.len == Program.Diagnostics.limit;
}

fn clearDiagnostic(s: *Session) void {
    s.frontend_count = 0;
    s.failed_decl = null;
    for (s.extra_diagnostics.items) |extra| extra.deinit(s.gpa);
    s.extra_diagnostics.clearAndFree(s.gpa);
    const d = s.diagnostic orelse return;
    d.deinit(s.gpa);
    s.diagnostic = null;
}

fn rollback(s: *Session) void {
    s.jobs.cancel();
    const keep = if (s.committed) |*prev| &prev.files else &Files.empty;
    switch (s.state) {
        .discovering => |*d| {
            if (d.queue) |*q| q.work.deinit(q.gpa);
            d.snapshot.release(keep);
        },
        .building => |*a| a.release(keep),
        .idle, .relink => {},
    }
    s.state = .idle;
}

fn copyInput(arena: Allocator, input: ir.Function) !ir.Function {
    const values = try arena.dupe(ir.Value, input.values);
    for (values) |*v| if (v.kind == .call) {
        v.kind.call.abi = try v.kind.call.abi.save(arena);
    } else if (v.kind == .register_stores) {
        v.kind.register_stores.ops = try arena.dupe(ir.Naked, v.kind.register_stores.ops);
    };
    return .{
        .trace = input.trace,
        .values = values,
        .naked = if (input.naked) |ops| try arena.dupe(ir.Naked, ops) else null,
        .arguments = try arena.dupe(ir.Ref, input.arguments),
        .blocks = try arena.dupe(ir.Block, input.blocks),
        .result = input.result,
        .result_extension = input.result_extension,
        .floats = input.floats,
    };
}

/// Worker storage can be reset after accept, even on cancellation or rejection.
pub fn next(s: *Session, worker: Allocator) !?Job {
    if (s.state != .building) return null;
    const job = s.jobs.next(s.state.building.units.values()) orelse return null;
    errdefer s.cancel();
    return .{ .ticket = job.ticket, .input = try copyInput(worker, job.input.*), .arena = worker };
}

pub fn accept(s: *Session, result: Completion) !bool {
    if (s.state != .building) return false;
    const units = s.state.building.units.values();
    if (!s.jobs.accept(units, result.ticket, result.code.bytes)) return false;
    errdefer s.cancel();
    try units[result.ticket.index].saveCode(s.state.building.arena.allocator(), result.code);
    return true;
}

fn hasSyscall(input: ir.Function) bool {
    for (input.values) |*value| if (value.kind == .syscall) return true;
    return false;
}

/// Treat reused and worker-issued code as opaque. The driver must also
/// account for external link inputs.
pub fn mayPerformIo(s: *const Session) bool {
    if (s.state != .building) return true;
    for (s.state.building.units.values()) |*unit| switch (unit.state) {
        .ready => |input| if (hasSyscall(input.*)) return true,
        .issued, .done => if (unit.may_io) return true,
    };
    return false;
}

pub fn generate(s: *Session) !void {
    if (s.state != .building) return;
    errdefer s.cancel();
    var buffer: [16384]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, s.gpa);
    var worker = std.heap.ArenaAllocator.init(backing.allocator());
    defer worker.deinit();
    // Unlike jobs returned by next, inline jobs cannot outlive pending IR.
    while (s.jobs.next(s.state.building.units.values())) |ready| {
        const job: Job = .{ .ticket = ready.ticket, .input = ready.input.*, .arena = worker.allocator() };
        assert(try s.accept(try job.run()));
        _ = worker.reset(.retain_capacity);
    }
}

/// Caller owns the linked bytes, independently of the session.
pub fn finish(s: *Session) ![]u8 {
    return s.finishWithInputs(&.{}, &.{});
}

pub const LinkInput = objects.Input;
pub const writeArchive = objects.writeArchive;

/// Borrow the current link inputs only for this call, even on a Zig cache hit.
pub fn finishWithInputs(s: *Session, direct: []const LinkInput, archives: []const LinkInput) ![]u8 {
    const attempt = switch (s.state) {
        .idle => return error.Idle,
        .discovering => return error.Pending,
        .relink => &s.committed.?,
        .building => |*a| a,
    };
    if (s.state == .building) {
        try s.jobs.finish(attempt.units.values());
        for (attempt.units.values()) |*u| if (u.evaluated) {
            u.reads = &.{};
            u.dependencies = &.{};
            u.frame = null;
        };
        _ = attempt.pending.reset(.free_all);
    }
    errdefer s.cancel();
    const count = attempt.units.count();
    var buffer: [2048]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, s.gpa);
    var scratch = std.heap.ArenaAllocator.init(backing.allocator());
    defer scratch.deinit();
    const relocatable = attempt.output == .object or attempt.output == .library;
    const object_start = relocatable and attempt.entry != null;
    const atoms = try scratch.allocator().alloc(Atom, count + @as(usize, @intFromBool(attempt.tests != null or object_start)));
    if (attempt.tests) |tests| {
        const logs = attempt.data.get(import_path.test_runner ++ ":log_err_count");
        atoms[count] = try test_start.make(scratch.allocator(), attempt.files.by_path.keys()[0], tests, attempt.test_symbols, attempt.test_allocator, logs);
    }
    var call: [1]TextReloc = undefined;
    if (object_start) {
        call[0] = .call(attempt.entry.?, attempt.startup.callOffset());
        atoms[count] = .{ .name = "_start", .file = attempt.files.by_path.keys()[0], .line = 1, .code = attempt.startup.bytes(), .calls = &call };
    }
    for (atoms[0..count], attempt.units.keys(), attempt.units.values()) |*atom, name, *u| {
        atom.* = .{
            .name = name,
            .file = u.file,
            .alignment = u.alignment,
            .calls = u.relocations,
            .aliases = u.aliases.items,
            .line = u.line,
            .rows = u.rows,
            .undefined_rip = u.undefined_rip,
            .code = u.state.done,
        };
    }
    const image = if (relocatable) object: {
        for (attempt.data.values()) |cell| if (cell.is_tls) return error.UnsupportedLinkInput;
        if (archives.len != 0 or (attempt.output == .object and direct.len != 0)) return error.UnsupportedLinkInput;
        const data = if (attempt.data_exports) try objects.objectData(scratch.allocator(), attempt.data.values()) else attempt.data.values();
        const obj = try elf_relocatable.link(s.gpa, atoms, data);
        if (attempt.output == .object) break :object obj;
        defer s.gpa.free(obj);
        break :object try writeArchive(s.gpa, obj, direct);
    } else if (direct.len != 0 or archives.len != 0 or attempt.math != .none or attempt.data_exports) linked: {
        const entry = attempt.entry.?;
        const runtime = [_]LinkInput{.{ .name = "math.o", .bytes = switch (attempt.math) {
            .none, .scalar => @embedFile("math.o"),
            .wide => @embedFile("wide_math.o"),
            .unary => @embedFile("unary_math.o"),
        } }};
        const inputs = if (attempt.math != .none) try std.mem.concat(scratch.allocator(), LinkInput, &.{ direct, &runtime }) else direct;
        var resolved = try objects.resolveWithData(s.gpa, atoms, attempt.data.values(), inputs, archives, entry);
        defer resolved.deinit();
        try attempt.checkLinkedRetention(s, scratch.allocator(), resolved.atoms[atoms.len..], resolved.data[attempt.data.count()..]);
        break :linked try elf.linkExecutable(s.gpa, resolved.atoms, resolved.data, entry, attempt.startup);
    } else try elf.linkExecutable(s.gpa, atoms, attempt.data.values(), attempt.entry.?, attempt.startup);
    if (s.state == .building) {
        if (s.committed) |*prev| prev.release(&attempt.files);
        s.committed = attempt.*;
    } else {
        attempt.files.parsed = 0;
        attempt.reused = attempt.units.count();
    }
    s.state = .idle;
    return image;
}

pub fn compile(s: *Session, source: [:0]const u8, entry: []const u8) ![]u8 {
    return s.compileFiles(&.{.{ .path = Files.root, .bytes = source }}, entry);
}

pub fn compileFiles(s: *Session, sources: []const Source, entry: []const u8) ![]u8 {
    try s.beginFiles(sources, entry);
    try s.generate();
    return s.finish();
}

test "a reused leaf owns its indirect call and receiver edges" {
    const testing = std.testing;
    const source =
        \\fn leaf(_: *u8, cb: *const fn (u8) u8, x: u8) u8 { return cb(x); }
        \\fn id(x: u8) u8 { return x; }
        \\export fn start() u8 { var b: u8 = 0; return leaf(&b, id,
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    testing.allocator.free(try s.compile(source ++ "7); }", "start"));
    try s.begin(source ++ "9); }", "start");
    const old = s.committed.?.units.get("root.zig:leaf").?;
    const leaf = s.state.building.units.get("root.zig:leaf").?;
    try testing.expect(leaf.state == .done);
    // Check ownership while both arenas are live, before finish frees the old one.
    const edges = leaf.retention.receiver_edges.?;
    try testing.expectEqualDeep(&[_]call_borrow.Receiver.Edge{.{ .other = null }}, edges);
    try testing.expect(edges.ptr != old.retention.receiver_edges.?.ptr);
    inline for (.{ "steps", "args", "calls" }) |field| {
        const slice = @field(leaf.frame.?, field);
        try testing.expect(slice.len != 0 and slice.ptr != @field(old.frame.?, field).ptr);
    }
}

test "synchronous supply preserves the runner channel and needs no worker jobs" {
    const testing = std.testing;
    const gpa = testing.allocator;
    const caller = "export fn start() u64 { return leaf(); }\n";
    const leaf = "fn leaf() u64 { return 42; }\n";
    const syscall =
        \\fn leaf() u64 {
        \\    return asm volatile ("syscall" : [out] "={rax}" (-> u64),
        \\        : [nr] "{rax}" (39), : .{ .rcx = true, .r11 = true, .memory = true });
        \\}
    ;
    var s = Session.init(gpa);
    defer s.deinit();
    for ([_]struct { source: [:0]const u8, io: bool, reused: usize, units: usize }{
        .{ .source = caller ++ leaf, .io = false, .reused = 0, .units = 2 },
        // Move the same leaf. Replayed code is opaque even if originally pure.
        .{ .source = leaf ++ "export fn start() u64 { return leaf() + 1; }", .io = true, .reused = 1, .units = 2 },
        .{ .source = caller ++ syscall, .io = true, .reused = 0, .units = 2 },
        .{ .source = "export fn start() u64 { return 7; }\n" ++ syscall, .io = false, .reused = 0, .units = 1 },
    }) |step| {
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        const expected = try fresh.compile(step.source, "start");
        defer gpa.free(expected);
        _ = try s.request(Files.root, "start");
        try testing.expectEqual(null, try s.supplyAndGenerate(step.source));
        try testing.expectEqual(step.io, s.mayPerformIo());
        const image = try s.finish();
        defer gpa.free(image);
        try testing.expectEqualSlices(u8, expected, image);
        try testing.expectEqual(step.reused, s.committed.?.reused);
        try testing.expectEqual(step.units, s.committed.?.units.count());
    }
}

test "nested constructors recheck each handle destination after a leaf edit" {
    const testing = std.testing;
    const head =
        \\const Handle = struct { ptr: *anyopaque, tag: usize };
        \\const View = struct { bytes: []u8 };
        \\const Stack = struct { h: Handle, len: u8 };
        \\const Stream = struct { view: *View, left: Stack, right: Stack };
        \\fn left(h: Handle) Stack { return Stack{ .h = h, .len = 1 }; }
        \\fn stream(h: Handle, v: *View) Stream { return .{ .view = v, .left = left(h), .right = right(h) }; }
        \\fn run(h: Handle) u8 {
        \\    var bytes = [_]u8{ 7, 42 };
        \\    var view = View{ .bytes = &bytes };
        \\    const s = stream(h, &view);
        \\    return s.view.bytes[s.left.h.tag] + s.right.len;
        \\}
        \\export fn start() u8 { var dst: u8 = 0; return run(.{ .ptr = &dst, .tag = 1 }) + dst; }
        \\fn right(h: Handle) Stack {
    ;
    const tail = "return Stack{ .h = h, .len = 1 }; }";
    const write = "const p: *u8 = @ptrCast(h.ptr); p.* = 2; ";
    var s = Session.init(testing.allocator);
    defer s.deinit();
    var required: call_borrow.Inputs = .empty;
    required.set(0);
    inline for (.{ "", write, "" }) |edit| {
        try session_tests.checkSource(&s, head ++ edit ++ tail, "start", if (edit.len == 0) 43 else 45);
        const snap = s.committed.?;
        const run = snap.units.get("root.zig:run").?;
        try testing.expectEqual(edit.len == 0, snap.excludesDestinations(run.relocations[0], .empty, required));
    }
}

test "immutable table demands private functions and retargets a reused load and indirect call" {
    const testing = std.testing;
    const memory = @import("memory");
    const gpa = testing.allocator;
    const left = "fn left() u8 { return 19; }\n";
    const right = "fn right() u8 { return 83; }\n";
    const body =
        \\const T = struct { a: *const fn() u8 = left, b: *const fn() u8, n: u8 };
        \\const R = struct { ops: *const T };
        \\fn make() R { return .{ .ops = &T{ .n = 2, .b = &right } }; }
        \\export fn start() u8 { const p = make().ops; return p.b() - p.a() + p.n; }
        \\fn unused() u8 { return 256; }
    ;
    var incremental = Session.init(gpa);
    defer incremental.deinit();
    const revisions = [_]struct { [:0]const u8, u8, usize }{
        .{ left ++ right ++ body, 66, 0 },
        .{ right ++ left ++ body, 66, 4 },
        .{ right ++ "fn left() u8 { return 47; }\n" ++ body, 38, 3 },
    };
    for (revisions) |revision| {
        const source, const expected, const reused = revision;
        var fresh = Session.init(gpa);
        defer fresh.deinit();
        try fresh.begin(source, "start");
        const snap = &fresh.state.building;
        try testing.expectEqual(4, snap.units.count());
        const make = snap.units.get("root.zig:make").?;
        try testing.expectEqual(1, make.relocations.len);
        for (make.state.ready.values) |v| try testing.expect(v.kind != .alloc);
        var cells: [64]memory.Cell = undefined;
        var mem = memory.Memory.init(&cells);
        const graph = try session_tests.prepareGraph(&fresh, "start", &mem);
        var stack: [2]ir.Frame = undefined;
        var words: [64]u64 = undefined;
        try testing.expectEqual(expected, try graph.execute(&.{}, &stack, &words, .{ .blocks = 8 }, &mem));
        try testing.expectError(error.ReadOnly, mem.store(mem.base + 8, 8, 0));
        try fresh.generate();
        const image = try fresh.finish();
        defer gpa.free(image);
        if (session_tests.native) try session_tests.execute(image, .{ .exited = expected });

        _ = try incremental.request(Files.root, null);
        try testing.expectEqual(null, try incremental.supplyAndGenerate(source));
        try testing.expectEqual(reused, incremental.state.building.reused);
        const obj = try incremental.finish();
        defer gpa.free(obj);
        var resolved = try objects.resolve(gpa, &.{}, &.{.{ .name = "ops.o", .bytes = obj }}, &.{}, "start");
        defer resolved.deinit();
        const linked = try elf.linkWithData(gpa, resolved.atoms, resolved.data, "start");
        defer gpa.free(linked);
        if (session_tests.native) try session_tests.execute(linked, .{ .exited = expected });
    }
}
