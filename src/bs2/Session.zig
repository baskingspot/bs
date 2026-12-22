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
const atom_cache = @import("atom_cache");
const backend = @import("backend");
const compile_log = @import("compile_log");
const quota_floor: u32 = @import("comptime_budget").Budget.max_lowerings;
const declaration_cache = @import("declaration_cache");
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

const ApplicationGraph = @import("ApplicationGraph.zig");
const Comptime = @import("Comptime.zig");
const comptime_reference = @import("comptime_reference.zig");
const constant_data = @import("constant_data.zig");
const Files = @import("Files.zig");
const LibraryClosure = @import("LibraryClosure.zig");
const LibraryInput = @import("LibraryInput.zig");
const LibraryReplay = @import("LibraryReplay.zig");
const math_symbols = @import("math_symbols.zig");
const Program = @import("Program.zig");
const Reachability = @import("Reachability.zig");
const Sema = @import("Sema.zig");
const StartupRequests = @import("StartupRequests.zig");
const test_start = @import("test_start.zig");
const session_tests = @import("tests.zig");
const TypeFailure = @import("TypeFailure.zig");
const x86 = @import("x86.zig");

pub const SyntaxCache = @import("SyntaxCache.zig");

pub const Session = @This();
const Scheduler = scheduler.Scheduler(*const ir.Function, []const u8);
const Allocator = std.mem.Allocator;
pub const Source = Files.Source;
pub const library = import_path.library;
pub const linkMode = backend.linkMode;

// Semantic bindings only: preserve the program's std.SemanticVersion identity
// without evaluating parse. Files.embed renders the observable module text.
const builtin_source = blk: {
    const v = builtin.zig_version;
    break :blk std.fmt.comptimePrint(
        \\pub const zig_version: @import("std").SemanticVersion = .{{ .major = {d}, .minor = {d}, .patch = {d} }};
        \\pub const zig_version_string = "{s}";
        \\pub const target = struct {{
        \\    pub fn linuxTriple(allocator: @import("std").mem.Allocator) ![]u8 {{
        \\        const b = @import("builtin");
        \\        return @import("std").Target.linuxTripleSimple(allocator, b.cpu.arch, b.os.tag, b.abi);
        \\    }}
        \\}};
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
glibc: std.SemanticVersion,
cpu: *const std.Target.Cpu.Model,
single_threaded: bool = false,
link_libc: bool = false,
pie: bool = false,
jobs: Scheduler,
committed: ?Snapshot,
retry: Files.Retry,
state: union(enum) {
    idle,
    discovering: struct {
        snapshot: Snapshot,
        selection: ?TestSelection = null,
        queue: ?Snapshot.Queue = null,
        replay: ?Reachability.Probe = null,
        validation: ?[]u8 = null,
    },
    relink,
    building: Snapshot,
},
/// Owned until the next request, explicit cancel or deinit.
diagnostic: ?Diagnostic,
/// Object drivers can collect ordinary errors and independent specialized
/// namespace failures, bounded by Program.Diagnostics.limit and NamespaceErrors.limit.
collect_object_errors: bool = false,
/// Borrowed during supply only. Syntax retains the supplySyntax lifetime.
candidates: ?*Candidates = null,
extra_diagnostics: std.ArrayList(Diagnostic) = .empty,
/// Leading diagnostics in frontend order, before Sema demand order.
frontend_count: usize = 0,
/// Optional caller storage for the declaration under analysis when no
/// precise span exists. An empty or short buffer leaves failed_decl null.
/// The result borrows this buffer until the next request or cancellation.
failure_path: []u8,
failed_decl: ?struct { file: []const u8, location: Location },

pub const Candidates = Files.Candidates;

pub fn init(gpa: Allocator) Session {
    return .{
        .gpa = gpa,
        .abi = Files.empty.abi,
        .linux_range = Files.empty.linux_range,
        .glibc = Files.empty.glibc,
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
    // For evaluated units these are valid only until finish.
    dependencies: []const Sema.Dependency,
    relocations: []TextReloc,
    aliases: std.ArrayList(Atom.Alias) = .empty,
    output_facts: Sema.OutputFacts,
    evaluated: bool,
    reads_error_codes: bool,
    reads_output_mode: bool,
    plain_function: bool,
    panic_use: Sema.PanicUse,
    state: Scheduler.State,
    may_io: bool = true,
    saved: ?LibraryReplay.Saved = null,

    fn saveCode(u: *Unit, arena: Allocator, code: x86.Code) !void {
        u.state = .{ .done = try arena.dupe(u8, code.bytes) };
        u.rows = try arena.dupe(Atom.Row, code.rows);
        u.undefined_rip = code.undefined_rip;
        for (u.relocations, code.rel32) |*r, offset| r.offset = offset;
    }

    fn atom(u: *const Unit, name: []const u8) Atom {
        return .{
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

    pub fn bindings(u: *const Unit) []const Sema.Dependency {
        return u.dependencies[0..u.relocations.len];
    }

    fn uninitialized(u: *const Unit, session: *Session, site: Location) !void {
        try session.saveDiagnostic(.at(u.file, .{ .line = u.line + site.line, .column = site.column }, .{ .lowering = "use of undefined value here causes illegal behavior" }));
        return error.Uninitialized;
    }

    pub fn queries(u: *const Unit) []const Sema.Dependency {
        return u.dependencies[u.relocations.len..];
    }

    fn leaf(u: *const Unit) bool {
        return !u.evaluated and u.dependencies.len == 0 and u.scalars.len == 0 and u.imports.len == 0 and u.reads.len == 0;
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
    restored: declaration_cache.Index = .empty,
    seed: LibraryClosure.Seed = .{},
    graph: []const u8 = &.{},
    reached: ?Reachability.Recorder = null,
    boundary: ?LibraryClosure.Boundary = null,
    tail: ?LibraryClosure.Boundary = null,
    cached: ?LibraryClosure.Hit = null,
    prefix: ?LibraryReplay.Prefix = null,
    files: Files = .empty,
    units: std.array_hash_map.String(Unit) = .empty,
    data: std.array_hash_map.String(Data) = .empty,
    output: enum { object, library, explicit, implicit },
    entry: ?[]const u8,
    startup: elf.Startup = .plain,
    startup_requests: []const u8 = &.{},
    tests: ?[]const runner.Test = null,
    test_symbols: []const []const u8 = &.{},
    test_allocator: ?test_start.Hooks = null,
    math: math_symbols.Runtime = .none,
    data_exports: bool = false,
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
        if (s.reached != null) Reachability.detach(&s.files);
        s.files.releaseExcept(s.arena.child_allocator, keep);
        s.units.deinit(s.arena.child_allocator);
        s.pending.deinit();
        s.arena.deinit();
    }

    const Work = union(enum) {
        function: Function,
        test_root: struct { decl: Files.Decl, name: []const u8 },

        const Function = struct {
            decl: Files.Decl,
            quota: u32 = 0,
            deferred: bool = false,
            early: bool = false,
            checked: bool = false,
            input: ?std.Build.Cache.BinDigest = null,

            // A demand keeps its first declaration even if later callers raise
            // the quota. The two cuts hash that quota separately.
            fn key(f: *Function, files: *const Files, scratch: Allocator) ?std.Build.Cache.BinDigest {
                if (!f.checked) {
                    f.input = LibraryInput.key(files, f.decl, scratch);
                    f.checked = true;
                }
                return f.input;
            }
        };
    };
    const Queue = struct {
        // The two per-function maps grow throughout discovery. Return their
        // old backing arrays instead of keeping every capacity in an arena.
        gpa: Allocator,
        scratch: Allocator,
        // A missing file restarts the declaration, not the allocation cycle.
        // Keep only empty arenas across supplies, never a live Sema or graph.
        temporary: std.heap.ArenaAllocator,
        graphs: [2]std.heap.ArenaAllocator,
        failure: Program.Diagnostics,
        selection: ?TestSelection,
        pending_main: ?Files.Decl = null,
        main: ?Program.Main = null,
        work: std.array_hash_map.String(Work) = .empty,
        applications_first: bool = false,
        cursor: usize = 0,
        frontier: usize = 0,
        private_caller: bool = false,
        deferred_cursor: usize = 0,
        specializing: bool = false,
        specialization: usize = 0,
        split: usize = 0,
        exact_tail: ?std.Build.Cache.BinDigest = null,
        needs_exact_quota: bool = false,
        reverse: ?std.AutoHashMapUnmanaged(usize, u32) = .empty,
        probe: ?LibraryClosure.Probe = null,
        buffered: Files.Inputs = .empty,
        called_application: bool = false,
        guarded_root: bool = false,
        guarded_callback: ?*const Program.Argument.Callback = null,
        literals: LibraryClosure.Literals = .empty,
        root_strings: std.ArrayList(usize) = .empty,
        borrowed_literals: usize = 0,
        roots: std.ArrayList(usize) = .empty,
        ready_root: ?usize = null,
        retry: ?usize = null,
        initializers: Sema.Initializers = .{},
        startup: StartupRequests = .{},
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
        recording: ?LibraryReplay.Recorder = null,
        graph: ?ApplicationGraph = null,

        fn deinit(q: *Queue) void {
            q.work.deinit(q.gpa);
            q.temporary.deinit();
            for (&q.graphs) |*graph| graph.deinit();
            q.* = undefined;
        }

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
            if (q.recording) |*r| r.visit(index, container, name);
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
            // Layouts can carry just the leaf name or a private symbol path.
            // Test names must follow the declaration, whichever use reached it
            // first. Computed types have no direct path, so keep their name.
            const owner: ?[]const u8 = if (container == .main_struct_inst) null else blk: {
                if (q.selection == null and name != null) break :blk name;
                for (zir.typeDecls(container)) |i| {
                    const decl = zir.getDeclaration(i);
                    if (decl.linkage == .@"export" or decl.kind == .@"comptime") break;
                    if (q.selection != null and (decl.kind == .@"test" or decl.kind == .decltest or decl.kind == .unnamed_test)) break;
                } else return;
                var parts: [64][]const u8 = undefined;
                const path = namespace.containerPath(zir, container, &parts) catch |err| switch (err) {
                    error.UnknownNamespace => break :blk name orelse return err,
                    else => return err,
                };
                if (path.names.len == 1) break :blk path.names[0];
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

        fn guardedCallback(q: *const Queue, decl: Files.Decl) bool {
            const cb = q.guarded_callback orelse return false;
            // bindMethod copies the enclosing scope. Compare its live slices
            // by identity, not just the anonymous method's symbol.
            return decl.instance.len == 0 and std.mem.eql(u8, decl.file.path, cb.file) and
                std.meta.eql(decl.enclosing orelse return false, (cb.local orelse return false).*) and
                std.mem.eql(u8, decl.file.program.zir.nullTerminatedString(decl.decl.name), cb.name);
        }

        fn demand(q: *Queue, decl: Files.Decl, quota: u32) !void {
            if (decl.decl.linkage == .@"extern") return;
            if (q.recording) |*r| r.demand(decl, quota);
            const external = import_path.stdRelative(decl.file.path) == null;
            if (q.frontier != 0 and external and !q.guardedCallback(decl) and
                !(q.guarded_root and import_path.named(decl.file.path) != null)) q.called_application = true;
            // The tail may also call a specialization we already emitted.
            // Remember its quota before deduplication raises it. A call back
            // into application code cannot be certified by a library input.
            if (q.split != 0) if (q.reverse) |*reverse| {
                if (external) {
                    if (!q.guarded_root) q.reverse = null;
                } else if (q.work.getIndex(decl.symbol)) |i| {
                    const first = &q.work.values()[i].function;
                    if (i < q.split and first.early and q.guarded_root) {
                        // The guarded cut already includes every available key.
                        if (first.input == null) q.reverse = null;
                    } else if (i < q.split and first.early) {
                        _ = reverse.getOrPutValue(q.scratch, i, first.quota) catch {
                            q.reverse = null;
                        };
                    }
                }
            };
            // Consecutive callers often demand the same callee.
            const keys = q.work.keys();
            if (quota == 0 and keys.len != 0 and std.mem.eql(u8, keys[keys.len - 1], decl.symbol)) return;
            const slot = try q.work.getOrPut(q.gpa, decl.symbol);
            if (slot.found_existing) {
                const pending = &slot.value_ptr.function;
                pending.quota = @max(pending.quota, quota);
                return;
            }
            const early = q.split == 0 and specialized(decl);
            slot.value_ptr.* = .{ .function = .{ .decl = decl, .quota = quota, .early = early, .deferred = q.private_caller and early } };
            if (q.selection != null) try q.functions.append(q.scratch, slot.index);
        }

        fn restore(q: *Queue, s: *Snapshot, scratch: Allocator, caller: Files.Decl, quota: u32, id: std.Build.Cache.BinDigest, traced: bool) !bool {
            const hit = s.restored.get(id) orelse return false;
            if (traced != (hit.transcript.len != 0)) return false;
            // A bare trap has no binding to replay when a handler appears.
            const panic_use: Sema.PanicUse = @bitCast(hit.panic_use);
            if (panic_use.call and s.customPanic()) return false;
            const a = s.arena.allocator();
            var relocations: []TextReloc = &.{};
            var saved: ?LibraryReplay.Saved = null;
            if (traced) {
                const bytes = try a.dupe(u8, hit.transcript);
                const trace = LibraryReplay.Transcript.read(scratch, bytes, &s.files, hit.code.len) orelse return false;
                if (trace.root) |root| {
                    const current = s.prefix.?.rootKey(&s.files) orelse return false;
                    if (!std.mem.eql(u8, root, current)) return false;
                }
                // Resolve the whole batch before touching reachability. A
                // snapshot-local instance still needs a fresh caller.
                const targets = try scratch.alloc(Files.Decl, trace.demands.len);
                for (trace.demands, targets) |d, *target| {
                    const file = s.files.by_path.get(d.file).?;
                    if (import_path.isMain(d.file)) {
                        if (!import_path.isMain(caller.file.path)) return false;
                        const name = std.mem.cutPrefix(u8, d.symbol, file.path) orelse return false;
                        const index = file.program.decls.getIndex(std.mem.cutPrefix(u8, name, ":") orelse return false) orelse return false;
                        target.* = file.declaration(index);
                        if (!std.mem.eql(u8, target.symbol, d.symbol)) return false;
                    } else if (q.work.getPtr(d.symbol)) |current| {
                        if (current.function.decl.file != file) return false;
                        target.* = current.function.decl;
                    } else {
                        const capture = d.target orelse return false;
                        target.* = capture.resolve(q.scratch, &s.files, file, d.symbol) orelse return false;
                    }
                }
                relocations = try a.alloc(TextReloc, trace.references.len);
                for (trace.references, relocations) |r, *rel| {
                    if (r.kind != .error_name) continue;
                    const codes = try s.files.relocationCodes(a);
                    rel.* = .data(error_flow.Codes.symbol, r.offset, codes.encode(r.value) catch return false, 0);
                }
                // The decoded list dies with this unit's scratch. The names
                // borrow the saved bytes, which live through serialization.
                if (trace.root != null) s.files.mergeObservations(.{ .root = true });
                if (s.boundary != null) if (trace.membership) |reads| {
                    const owned = q.scratch.dupe(atom_cache.Membership, reads) catch return false;
                    s.files.mergeObservations(.{ .membership = owned });
                };
                for (trace.visits) |v| try q.reach(s, s.files.by_path.getIndex(v.file).?, @fromBackingInt(v.container), v.name);
                for (trace.demands, targets) |d, target| try q.demand(target, d.quota);
                for (trace.references, relocations, 0..) |r, *rel, i| {
                    switch (r.kind) {
                        .call, .address => {
                            rel.* = .call(r.value, r.offset);
                            if (r.kind == .address) rel.kind = .code_address;
                        },
                        .error_name => q.needs_error_table = true,
                        .error_base => {
                            q.needs_error_table = true;
                            rel.* = .data(error_flow.Codes.symbol, r.offset, 0, 0);
                        },
                        .error_strings => {
                            q.needs_error_names = true;
                            rel.* = .data(error_flow.Codes.names_symbol, r.offset, 0, 0);
                        },
                        .aggregate => {
                            // Callback demands already ran in transcript order.
                            try q.table(s, r.value, r.table.?.*, &.{}, null);
                            rel.* = .data(r.value, r.offset, 0, 0);
                        },
                        .literal => {
                            const slot = try q.literals.getOrPut(q.scratch, r.value);
                            if (!slot.found_existing) {
                                const name = try q.literalName(a, caller.symbol, i);
                                const storage = try a.dupeSentinel(u8, r.value, 0);
                                try s.data.put(a, name, .rodata(name, storage[0 .. storage.len + 1], 1));
                                slot.value_ptr.* = .{ .symbol = name };
                            } else try q.borrowLiteral(s, slot.value_ptr, caller.symbol, i);
                            rel.* = .data(slot.value_ptr.symbol, r.offset, slot.value_ptr.offset, 0);
                        },
                    }
                }
                saved = .{ .id = id, .bytes = bytes };
            }
            try q.addUnit(s, caller.symbol, .{
                .file = caller.file.path,
                .source = caller.source(),
                .line = caller.decl.src_line + 1,
                .alignment = if (try caller.file.program.declAlignment(caller.decl)) |alignment| @intCast(alignment.toByteUnits()) else null,
                .instance_quota = quota,
                .observed_column = null,
                .rows = try a.dupe(Atom.Row, hit.rows),
                .undefined_rip = hit.undefined_rip,
                .reads = &.{},
                .scalars = &.{},
                .imports = &.{},
                .dependencies = &.{},
                .relocations = relocations,
                .output_facts = .empty,
                .evaluated = traced,
                .reads_error_codes = false,
                .reads_output_mode = false,
                .plain_function = !traced,
                .panic_use = panic_use,
                .state = .{ .done = try a.dupe(u8, hit.code) },
                .saved = saved,
            });
            q.initializers = .{};
            s.reused += 1;
            return true;
        }

        // A row can point at a table with relocations of its own. Materialize
        // those targets before publishing the array, even on a text hit.
        fn linkedArray(q: *Queue, s: *Snapshot, writer: *Sema, array: Program.Array) !void {
            const a = s.arena.allocator();
            var addresses: std.ArrayList(constant_data.Address) = .empty;
            try q.namedTables(s, array);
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
                        try q.table(s, name, literal, writer.queries.items, null);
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

        fn namedTables(q: *Queue, s: *Snapshot, array: Program.Array) !void {
            if (array.storage != .frozen) return;
            for (array.storage.frozen.table.slots) |slot| {
                if (slot.target != .named) continue;
                const child = slot.target.named.table;
                try q.table(s, child.symbol.?, child.*, &.{}, null);
            }
        }

        // The constants of the function that owns a table.
        const Siblings = struct {
            key: []const u8,
            bindings: []const Sema.Binding,

            fn symbol(siblings: Siblings, q: *const Queue, arena: Allocator, order: u32) ![]const u8 {
                for (siblings.bindings, 0..) |binding, i| {
                    const dep = &binding.dependency;
                    if (dep.order != order) continue;
                    if (dep.target != null or dep.kind != .literal_aggregate) return binding.decl.symbol;
                    return dep.kind.literal_aggregate.symbol orelse q.literalName(arena, siblings.key, i);
                }
                return error.UnsupportedSignature;
            }
        };

        // Like an array binding, replay reuses the caller's displacement
        // but materializes this revision's bytes and targets exactly once.
        fn table(q: *Queue, s: *Snapshot, symbol: []const u8, init_data: constant_data.Table, queries: []const Sema.Binding, siblings: ?Siblings) anyerror!void {
            const a = s.arena.allocator();
            // Insert children before taking a slot that growth could invalidate.
            for (init_data.slots) |field| if (field.target == .named) {
                const child = field.target.named.table;
                try q.table(s, child.symbol.?, child.*, &.{}, null);
            };
            const slot = try s.data.getOrPut(a, symbol);
            if (slot.found_existing) {
                // This caller may become the first user after an edit. Its
                // queries run too late to reproduce the initializer's order.
                if (q.recording) |*r| for (init_data.slots) |field| {
                    if (field.target == .callback) r.demand(queries[field.target.callback].decl, 0);
                };
                return;
            }
            const pointers = try a.alloc(Pointer, init_data.slots.len);
            for (pointers, init_data.slots) |*ptr, field| {
                ptr.* = switch (field.target) {
                    .callback => |query| blk: {
                        const decl = queries[query].decl;
                        try q.demand(decl, 0);
                        break :blk .{ .offset = field.offset, .target = decl.symbol, .target_offset = 0, .encoding = .callback64 };
                    },
                    .evaluated => |target| .{ .offset = field.offset, .target = target, .target_offset = 0, .encoding = .callback64 },
                    .data => |target| .{ .offset = field.offset, .target = target.symbol, .target_offset = target.offset, .encoding = .abs64 },
                    .named => |child| .{ .offset = field.offset, .target = child.table.symbol.?, .target_offset = child.offset, .encoding = .abs64 },
                    .sibling => |other| .{ .offset = field.offset, .target = try (siblings orelse return error.UnsupportedSignature).symbol(q, a, other.order), .target_offset = other.offset, .encoding = .abs64 },
                    .interior => |offset| blk: {
                        if (field.string_descriptor) {
                            const len = std.mem.readInt(u64, init_data.bytes[field.offset + 8 ..][0..8], .little);
                            const bytes = init_data.bytes[offset..][0..len];
                            const entry = try q.literals.getOrPut(q.scratch, bytes);
                            if (!entry.found_existing) {
                                // The table may belong to a temporary lowering arena.
                                entry.key_ptr.* = try q.scratch.dupe(u8, bytes);
                                entry.value_ptr.* = .{ .symbol = symbol, .offset = offset };
                            } else entry.value_ptr.used = true;
                            break :blk .{ .offset = field.offset, .target = entry.value_ptr.symbol, .target_offset = entry.value_ptr.offset, .encoding = .abs64 };
                        }
                        break :blk .{ .offset = field.offset, .target = symbol, .target_offset = offset, .encoding = .abs64 };
                    },
                };
            }
            slot.value_ptr.* = try init_data.encodeTable(a, symbol, pointers);
        }

        fn literalName(q: *const Queue, arena: Allocator, key: []const u8, index: usize) ![]const u8 {
            // Neither the format text nor the number of application functions
            // is stable across edits. Use the ordinal inside this band.
            return if (q.specializing)
                arena.print(":str-band:{d}:{d}", .{ q.specialization, index })
            else
                arena.print(":str:{d}:{s}:{d}", .{ key.len, key, index });
        }

        fn borrowLiteral(q: *Queue, s: *Snapshot, loc: *LibraryClosure.Location, key: []const u8, index: usize) !void {
            if (loc.used) return;
            loc.used = true;
            const f = try q.scratch.create(atom_cache.Literal.Placement);
            f.* = .{ .symbol = try q.literalName(s.arena.allocator(), key, index), .index = s.data.count(), .order = q.borrowed_literals };
            q.borrowed_literals += 1;
            loc.fallback = f;
        }

        fn specialized(d: Files.Decl) bool {
            if (import_path.stdRelative(d.file.path) == null) return false;
            for (d.instance) |arg| switch (arg) {
                .string, .enum_arg => return true,
                .function => |f| if (f.local != null or import_path.stdRelative(f.file) == null) return true,
                .inferred_record, .record_pointer_type => |r| if (r.ty.record.local() != null or Sema.callerLocalRecord(r.ty)) return true,
                .record_type, .type_address => |r| if (r.record.local() != null or Sema.callerLocalRecord(r)) return true,
                else => {},
            };
            // A nested method can close over the comparator of its caller.
            if (d.enclosing) |e| if (e.factory) |f| if (f.origin == .local) {
                for (f.args) |arg| if (arg == .function) return true;
            };
            return false;
        }

        fn reverseDemands(q: *const Queue, s: *const Snapshot, arena: Allocator, scratch: Allocator) ?[]const atom_cache.Reverse {
            const reverse = q.reverse orelse return null;
            if (reverse.count() > atom_cache.max_size / @sizeOf(atom_cache.Reverse)) return null;
            const saved = arena.alloc(atom_cache.Reverse, reverse.count()) catch return null;
            var it = reverse.iterator();
            for (saved) |*entry| {
                const item = it.next().?;
                const i = item.key_ptr.*;
                const f = &q.work.values()[i].function;
                const input = f.key(&s.files, scratch) orelse return null;
                entry.* = .{ .symbol = f.decl.symbol, .input = input, .quota = item.value_ptr.* };
            }
            return saved;
        }

        fn closed(q: *const Queue, s: *const Snapshot) bool {
            return !q.called_application and q.data_aliases.count() == 0 and !s.data_exports and
                s.files.embeds.count() == 0 and s.files.zon.count() == 0;
        }

        // The library can observe more than the list of callees. In particular
        // the first address for an equal string and the integer assigned to an
        // error both depend on what the application discovered before this cut.
        fn boundary(q: *Queue, s: *const Snapshot, scratch: Allocator, tail: bool) ?LibraryClosure.Boundary {
            if (!q.closed(s) or s.files.overlap != null or q.assembly.count() != 0 or q.weak_exports.count() != 0) return null;
            var h: std.Build.Cache.HashHelper = .{};
            h.addBytes(s.entry.?);
            h.addBytes(s.files.root_module);
            h.add(s.startup.args);
            h.add(s.startup.result);
            h.add(s.math);
            h.add(q.needs_error_names);
            h.add(q.needs_error_table);
            h.add(@as(u3, @bitCast(q.panic_use)));
            const root = &s.files.by_path.values()[0].program;
            // A hit bypasses demandPanic, unlike entry selection above.
            if (root.decls.get("panic")) |decl| if (decl.is_pub and !q.guarded_root) return null;
            h.add(q.guarded_root);
            if (q.guarded_root) {
                // A fresh cut after callbacks can include root reads and named
                // module calls. Guard their sources, import bindings and every
                // existing symbol that can satisfy a demand in the suffix.
                h.addListOfBytes(s.files.by_path.keys()[0..s.files.observed]);
                h.addListOfBytes(s.files.modules.keys());
                for (s.files.modules.values()) |module| {
                    h.addBytes(module.root);
                    h.addListOfBytes(module.deps.keys());
                    h.addListOfBytes(module.deps.values());
                }
                h.addListOfBytes(q.work.keys());
            }
            h.addBytes(s.files.by_path.keys()[0]);
            // File slots are local to discovery. Keep library inputs and their
            // visits in order, interleaving only observable application errors.
            for (s.files.by_path.values()[0..s.files.observed], 0..) |file, index| {
                if (library(file.path) != null or std.mem.eql(u8, file.path, import_path.builtin) or
                    (q.guarded_root and (index == 0 or import_path.named(file.path) != null)))
                {
                    h.add(@as(u8, 1));
                    h.addBytes(file.path);
                    h.addBytes(file.program.tree.source);
                    h.add(index < q.seen_files.items.len and q.seen_files.items[index]);
                } else {
                    // Error numbers follow first occurrence in discovery order.
                    // Library bytes already fix their names. Hash each application's
                    // ordered names in place without touching the live table.
                    var codes: error_flow.Codes = .empty;
                    Files.addErrorCodes(&codes, scratch, file) catch return null;
                    if (codes.names.count() == 0) continue;
                    h.add(@as(u8, 2));
                    h.addListOfBytes(codes.names.keys());
                }
            }
            h.add(@as(u8, 0));
            // Private file functions cannot be observed by the library. Keep
            // exported names and methods that can satisfy a guarded callback.
            for (s.units.keys(), s.units.values()) |name, *unit| {
                const private = std.mem.findScalar(u8, name, ':') != null;
                if (!private or (!tail and q.work.getPtr(name).?.function.decl.enclosing != null)) h.addBytes(name);
                if (unit.output_facts.require_wait != null or unit.output_facts.joined != null) return null;
                for (unit.dependencies) |*dep| if (dep.require_outputs.len != 0) return null;
            }
            h.addBytes("");
            h.add(q.work.count() - s.units.count());
            var keyed = true;
            var quotas: std.Build.Cache.HashHelper = .{};
            var relaxed = false;
            for (q.work.values()) |*work| {
                const f = &work.function;
                if (import_path.stdRelative(f.decl.file.path) == null) continue;
                if (q.guarded_root) h.add(f.early);
                if (tail and f.early) {
                    if (q.guarded_root) {
                        h.add(f.quota);
                        h.addOptional(f.key(&s.files, scratch));
                    }
                    continue;
                }
                const input = f.key(&s.files, scratch) orelse {
                    // Local layouts have no persistent identity. Keep recording
                    // the cut, but only probe after analyzing those bodies.
                    if (tail or !f.early) return null;
                    keyed = false;
                    continue;
                };
                h.addBytes(&input);
                if (!tail) h.add(f.deferred);
                // The key above covers one-method local scopes. Keep at most
                // one direct application callback; other demands veto replay.
                if (q.guarded_callback == null) for (f.decl.instance) |arg| {
                    if (arg == .function and import_path.stdRelative(arg.function.file) == null) {
                        if (tail) return null;
                        q.guarded_callback = arg.function;
                        break;
                    }
                };
                // At the graph ceiling, more quota can only affect branch
                // evaluation. Keep an exact key until the pending bodies
                // prove they neither need nor pass on that extra allowance.
                if (tail and !q.guarded_root and f.quota >= quota_floor) {
                    h.add(quota_floor);
                    quotas.add(f.quota);
                    relaxed = true;
                } else h.add(f.quota);
            }
            // A full hit can still execute an application callback. Keep its
            // complete namespace context until we have checked that body.
            if (!tail and q.guarded_callback != null) {
                h.addListOfBytes(s.files.by_path.keys()[0..s.files.observed]);
                h.addBytes(std.mem.sliceAsBytes(q.seen_files.items));
            }
            // Hash membership, not the bucket order of a map keyed by file slot.
            const Visit = struct {
                path: []const u8,
                container: u32,

                const Self = @This();

                fn before(_: void, a: Self, b: Self) bool {
                    return switch (std.mem.order(u8, a.path, b.path)) {
                        .lt => true,
                        .gt => false,
                        .eq => a.container < b.container,
                    };
                }
            };
            const visits = scratch.alloc(Visit, q.seen_nested.count()) catch return null;
            var nested = q.seen_nested.keyIterator();
            for (visits) |*visit| {
                const key = nested.next().?;
                visit.* = .{ .path = s.files.by_path.keys()[key[0]], .container = @backingInt(key[1]) };
            }
            std.mem.sortUnstable(Visit, visits, {}, Visit.before);
            h.add(visits.len);
            for (visits) |visit| {
                h.addBytes(visit.path);
                h.add(visit.container);
            }
            // The application relinks its own strings. The library observes
            // their values only through the pool lookups recorded below.
            var literals = q.literals.iterator();
            while (literals.next()) |literal| {
                const loc = literal.value_ptr;
                if (tail and !q.guarded_root) {
                    loc.earlier = loc.used;
                    loc.earlier_fallback = loc.fallback;
                }
                loc.used = false;
                loc.fallback = null;
            }
            var cells: std.ArrayList(Data) = .empty;
            cells.ensureTotalCapacity(scratch, s.data.count()) catch return null;
            // Named root strings have their own addresses, outside the literal
            // pool. The application relinks them; a root read guards the suffix.
            var strings = q.root_strings.items;
            for (s.data.values(), 0..) |cell, i| {
                if (strings.len != 0 and strings[0] == i) {
                    strings = strings[1..];
                    if (!q.guarded_root) continue;
                }
                if (cell.public == null and cell.pointers.len == 0 and LibraryClosure.privateLiteral(cell.name)) continue;
                cells.appendAssumeCapacity(cell);
            }
            var data: Io.Writer.Allocating = .init(scratch);
            atom_cache.encode(&data.writer, .{ .atoms = &.{}, .data = cells.items }) catch return null;
            h.addBytes(data.written());
            if (relaxed) {
                h.addBytes("quota floor");
                quotas.addBytes(&h.peekBin());
                q.exact_tail = quotas.peekBin();
                q.needs_exact_quota = s.seed.hasTail(q.exact_tail.?);
            }
            const id = if (q.needs_exact_quota) q.exact_tail.? else h.peekBin();
            return .{ .id = if (keyed) id else LibraryClosure.Boundary.unavailable, .units = s.units.count(), .files = s.files.observed, .data = s.data.count() };
        }

        const SymbolOrder = struct {
            keys: []const []const u8,

            pub fn lessThan(order: SymbolOrder, i: usize, j: usize) bool {
                return std.mem.lessThan(u8, order.keys[i], order.keys[j]);
            }
        };

        fn next(q: *Queue, s: *Snapshot, scratch: Allocator) ?usize {
            if (q.retry) |index| {
                q.retry = null;
                return index;
            }
            if (q.selection == null) {
                if (q.applications_first) {
                    while (q.cursor < q.work.count()) {
                        const i = q.cursor;
                        q.cursor += 1;
                        if (import_path.stdRelative(q.work.values()[i].function.decl.file.path) == null) return i;
                    }
                    // Call order belongs to the application. Give discovery
                    // and emission the same library order on warm and cold builds.
                    q.work.sortUnstable(SymbolOrder{ .keys = q.work.keys() });
                    q.private_caller = false;
                    q.applications_first = false;
                    q.frontier = q.cursor;
                    q.cursor = 0;
                    q.specializing = true;
                }
                // Analyze the instances most sensitive to application edits
                // and any callbacks they reach before probing the rest.
                if (q.specializing) {
                    while (q.cursor < q.work.count()) {
                        const i = q.cursor;
                        q.cursor += 1;
                        const f = &q.work.values()[i].function;
                        if (f.deferred) continue;
                        if (import_path.stdRelative(f.decl.file.path) == null) {
                            if (i < q.frontier) continue;
                        } else if (!f.early) {
                            // A snapshot-local input cannot guard a pending
                            // demand. Analyze it and its callbacks before the cut.
                            if (f.key(&s.files, scratch) != null) continue;
                            f.early = true;
                        }
                        q.specialization += 1;
                        return i;
                    }
                    // Drain the root and startup specializations before private
                    // imports can change which caller first demands a dependency.
                    while (q.deferred_cursor < q.frontier) {
                        const i = q.deferred_cursor;
                        q.deferred_cursor += 1;
                        if (!q.work.values()[i].function.deferred) continue;
                        q.specialization += 1;
                        return i;
                    }
                    q.specializing = false;
                    q.split = q.cursor;
                    q.cursor = 0;
                }
                while (q.cursor < q.work.count()) {
                    const i = q.cursor;
                    q.cursor += 1;
                    if (i >= q.split) return i;
                    const f = &q.work.values()[i].function;
                    if (!f.early and import_path.stdRelative(f.decl.file.path) != null) return i;
                }
                return null;
            }
            // Zig 0.17 swap-removes the first ready function. The next
            // declaration is already at the head when this body adds roots.
            if (q.functions.items.len != 0) return q.functions.swapRemove(0);
            const root = q.ready_root orelse q.roots.pop() orelse return null;
            q.ready_root = q.roots.pop();
            return root;
        }
    };

    fn customPanic(s: *const Snapshot) bool {
        const decl = s.files.by_path.values()[0].program.decls.get("panic") orelse return false;
        return !s.files.is_test and decl.is_pub;
    }

    fn roots(s: *Snapshot, selection: ?TestSelection, failure: Program.Diagnostics) !Queue {
        const scratch = try reserve(&s.pending);
        // A complete reachability hit never consults individual declarations.
        s.restored = declaration_cache.decode(scratch, s.seed.declarations) catch .empty;
        s.files.discovery = .{ .arena = scratch };
        var queue: Queue = .{
            .gpa = s.arena.child_allocator,
            .scratch = scratch,
            .temporary = .init(s.arena.child_allocator),
            .graphs = @splat(.init(s.arena.child_allocator)),
            .applications_first = s.output == .explicit or s.output == .implicit,
            .selection = selection,
            .failure = failure,
            .namespace_errors = .{ .arena = scratch },
        };
        errdefer queue.deinit();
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
                // The C runtime calls an exported main directly with argc, argv and envp.
                if (!s.files.link_libc) {
                    const function = entry.function.decl;
                    const signature = (try function.file.program.function(function.decl, &.{})).signature;
                    if (signature.variadic or signature.count != 0 or signature.result != .scalar or signature.result.scalar != .integer) return error.UnsupportedEntry;
                }
            } else switch (s.output) {
                .explicit => return error.MissingEntry,
                .implicit => if (!try s.demandMain(&queue)) return error.MissingEntry,
                .object, .library => _ = try s.demandMain(&queue),
            }
        }
        try s.units.ensureTotalCapacity(queue.gpa, queue.work.count());
        if (s.prefix != null and selection == null and queue.applications_first)
            queue.graph = ApplicationGraph.init(scratch, &s.files, s.seed.graph) catch null;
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
        queue.pending_main = main;
        return true;
    }

    // Like the parameter type, an entry alias can request another module.
    fn prepareMain(s: *Snapshot, session: *Session, queue: *Queue, scratch: Allocator, root_main: Files.Decl) !void {
        var reached: std.ArrayList(Files.Namespace) = .empty;
        const main = if (root_main.file.program.isFunctionDecl(root_main.decl)) root_main else blk: {
            var origin: Files.Origin = .empty;
            const bound = try s.files.bind(.call, scratch, root_main.file, .decl("main"), &reached, &origin);
            if (bound.member != null or bound.factory_method != null or bound.receiver != null) return error.UnsupportedEntry;
            break :blk bound.file.declaration(bound.index);
        };
        const p = &main.file.program;
        queue.main = try p.mainParameter(main.decl);
        const result = if (queue.main) |m| m.result else (try p.function(main.decl, &.{})).signature.result;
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
        const parameter = if (queue.main) |m| try s.files.checkMainParameter(scratch, main.file, m.ty, &reached) else null;
        for (reached.items) |ns| try queue.reach(s, ns.file, ns.container, ns.name);
        const entry = if (parameter == .full) try s.processStart(session, queue, result) else main;
        s.startup.args = parameter != null;
        s.entry = entry.symbol;
        try queue.demand(entry, 0);
        queue.pending_main = null;
    }

    fn processStart(s: *Snapshot, session: *Session, queue: *Queue, result: Program.Result) !Files.Decl {
        const source = @embedFile("process_start.zig");
        const bytes: [:0]const u8 = switch (result) {
            .plain_void, .never => source ++ "const fallible = false; const status = false;",
            .scalar => source ++ "const fallible = false; const status = true;",
            .error_void, .error_never => source ++ "const fallible = true; const status = false;",
            .error_scalar => source ++ "const fallible = true; const status = true;",
            else => unreachable, // checked by prepareMain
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
        if (queue.pending_main) |main| {
            defer _ = temporary.reset(.retain_capacity);
            s.prepareMain(session, queue, scratch, main) catch |err| {
                if (err == error.MissingFile) return s.files.missing.?;
                return err;
            };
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
                if (table.symbol) |symbol| try queue.table(s, symbol, literal, sema.queries.items, null);
                continue;
            }
            const retry = queue.retry != null;
            const app = queue.applications_first;
            const specializing = queue.specializing;
            // Close the preceding library unit, including any checks and
            // initializers it queued. A retry still owns its partial reads.
            if (!retry) if (s.boundary) |*cut| {
                s.files.mergeObservations(cut.reads);
                cut.reads = s.files.observations;
                if (cut.reads.sibling or (cut.reads.root and !queue.guarded_root)) s.boundary = null;
            };
            const i = queue.next(s, scratch) orelse {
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
            const split = specializing and !queue.specializing;
            if (((app and !queue.applications_first) or split) and s.prefix != null and emission == .synchronous) {
                if (split and (s.boundary == null or queue.called_application)) {
                    queue.guarded_root = true;
                    queue.guarded_callback = null;
                    queue.called_application = false;
                }
                const tail = split and !queue.guarded_root;
                const boundary_slot = if (tail) &s.tail else &s.boundary;
                boundary_slot.* = queue.boundary(s, scratch, split);
                if (boundary_slot.*) |cut| {
                    const candidate = LibraryClosure.Hit.open(a, scratch, s.seed, cut.id, &s.files, &queue.literals, tail) catch null;
                    if (candidate) |hit| accept: {
                        if (tail) {
                            for (hit.group.tail.?.reverse) |d| {
                                const index = queue.work.getIndex(d.symbol) orelse break :accept;
                                if (index >= queue.split) break :accept;
                                const f = &queue.work.values()[index].function;
                                if (!f.early or f.quota != d.quota) break :accept;
                                const input = f.key(&s.files, scratch) orelse break :accept;
                                if (!std.meta.eql(input, d.input)) break :accept;
                            }
                            for (hit.group.image.atoms) |atom| if (s.units.contains(atom.name)) break :accept;
                            for (hit.group.image.data) |cell| if (s.data.contains(cell.name)) break :accept;
                        }
                        queue.retry = i;
                        queue.probe = .{ .hit = hit };
                        s.files.observations = .{};
                        return .{ .kind = .source, .path = queue.probe.?.next() };
                    }
                }
            }
            s.files.reads_output_mode = false;
            if (s.reached) |*r| r.begin(&s.files);
            if (!retry) s.files.observations = .{};
            const key = queue.work.keys()[i];
            const work = queue.work.values()[i];
            const quota = if (work == .function) work.function.quota else 0;
            // A replayed body has no record of speculative or nested charges.
            // Check the few pending instances in place, in normal demand order.
            const watch = queue.exact_tail != null and !queue.needs_exact_quota and i < queue.split and quota >= quota_floor;
            const caller: Files.Decl = switch (work) {
                inline else => |item| item.decl,
            };
            const file = caller.file;
            queue.private_caller = queue.applications_first and file != s.files.by_path.values()[0] and library(file.path) == null;
            const decl = caller.decl;
            // AstGen can fold a captured constant directly into a local body.
            const source = caller.source();
            const plain = work == .function and caller.enclosing == null and caller.instance.len == 0 and quota == 0 and
                (s.entry == null or !std.mem.eql(u8, key, s.entry.?));
            var library_id = if (s.prefix) |*prefix| prefix.key(scratch, &s.files, caller, quota) else null;
            const app_id = if (queue.graph != null and quota == 0 and (plain or s.output == .explicit)) queue.graph.?.key(caller) else null;
            if (!watch and s.restored.count() != 0) {
                if (plain and try queue.restore(s, scratch, caller, quota, declaration_cache.key(file.path, key, source), false)) continue;
                if (library_id) |id| if (try queue.restore(s, scratch, caller, quota, id, true)) continue;
                if (app_id) |id| if (queue.graph.?.prior.reusable(id) and try queue.restore(s, scratch, caller, quota, id, true)) {
                    queue.graph.?.prior.reused(id);
                    queue.graph.?.recorded = true;
                    continue;
                };
            }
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
            const valid = !watch and old != null and old.?.instance_quota == quota and session.committed.?.files.sameTarget(&s.files) and
                (!old.?.panic_use.call or (!s.customPanic() and !session.committed.?.customPanic())) and
                (!old.?.reads_output_mode or session.committed.?.files.output_mode == s.files.output_mode) and
                (old.?.observed_column == null or std.mem.eql(u8, session.committed.?.files.root_module, s.files.root_module)) and
                std.mem.eql(u8, old.?.file, file.path) and old.?.valid(source, decl) and
                (!old.?.reads_error_codes or session.committed.?.files.codes.sameMapping(try s.files.errorCodes(a)));
            if (valid and old.?.leaf()) {
                // A leaf has no demands to replay. Its output summary must
                // still outlive the previous snapshot.
                var unit = old.?.*;
                unit.aliases = .empty; // Rebind from this revision's file checks.
                unit.may_io = true;
                unit.file = file.path;
                unit.source = source;
                unit.line = decl.src_line + 1;
                unit.state = .{ .done = try a.dupe(u8, unit.state.done) };
                unit.rows = try a.dupe(Atom.Row, unit.rows);
                unit.output_facts = try old.?.output_facts.clone(a);
                try queue.addUnit(s, key, unit);
                s.reused += 1;
                continue;
            }
            var evaluation = queue.startEvaluation(scratch, a);
            evaluation.spares = &queue.graphs;
            evaluation.budget.branches.raise(quota);
            if (watch) evaluation.budget.branches.exact = &queue.needs_exact_quota;
            var sema = Sema.init(scratch, a, &s.files, caller, &evaluation);
            const reuse = valid and try sema.replay(old.?.bindings(), old.?.queries(), old.?.scalars, old.?.imports, old.?.reads);
            var lowered: ir.Function = undefined;
            if (!reuse) {
                if (valid) sema = Sema.init(scratch, a, &s.files, caller, &evaluation);
                queue.initializers.arena = queue.scratch;
                evaluation.retry = &queue.initializers;
                const startup = i == 0 and s.prefix != null and s.output == .implicit and
                    std.mem.eql(u8, file.path, import_path.process_start) and std.mem.eql(u8, key, s.entry.?);
                const requests = startup or (library_id != null and caller.instance.len == 0 and
                    import_path.named(file.path) != null and queue.applications_first);
                if (requests) if (queue.startup.next(&s.files, library_id, &s.seed.startup)) |path| {
                    s.files.missing = .{ .path = path, .kind = .source };
                    try queue.startup.record(a, &s.files, library_id);
                    queue.retry = i;
                    return s.files.missing.?;
                };
                // Startup and named application bodies replay their own requests.
                if (s.prefix != null and !startup and (queue.specializing or (queue.applications_first and library_id == null)) and
                    queue.buffered.count() == 0 and s.files.overlap == null) if (session.candidates) |batch|
                {
                    s.files.candidates = .{ .batch = batch, .gpa = session.gpa, .arena = a };
                };
                defer s.files.candidates = null;
                lowered = (switch (work) {
                    .function => if (queue.main != null and std.mem.eql(u8, key, s.entry.?)) sema.analyzeMain(queue.main.?) else sema.analyze(null),
                    .test_root => |root| sema.analyzeTest(decl, root.name),
                }) catch |err| {
                    if (err == error.MissingFile) {
                        // Commit work only at a declaration boundary. Supply
                        // resumes this one without repeating earlier units.
                        if (s.reached) |*r| r.suspendBody(&s.files);
                        if (requests) try queue.startup.record(a, &s.files, library_id);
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
                // An accepted prediction grows the prefix without a retry.
                // Certify the same inputs as an ordinary suspended analysis.
                if (library_id != null and s.prefix.?.count != s.files.observed)
                    library_id = s.prefix.?.key(scratch, &s.files, caller, quota);
                queue.initializers = .{};
                evaluation.retry = null;
                if (queue.namespace_errors.first()) |err| {
                    try queue.logs.collect(queue.scratch, evaluation.log);
                    try s.remainingFunctions(session, queue, i + 1, temporary);
                    return err;
                }
            }
            if (s.reached) |*r| r.finishBody(a, &sema, s.units.count(), quota, queue.main != null and std.mem.eql(u8, key, s.entry.?));
            // Data is rebuilt even on a text hit. Its calls can demand lazy
            // imports, so publish neither partial cells nor tables on retry.
            for (sema.bindings.items) |binding| {
                const kind = binding.dependency.kind;
                switch (kind) {
                    .global => {},
                    .data => |array| if (binding.dependency.target == null or !constant_data.needsWriter(array)) continue,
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
                    if (s.reached) |*r| r.retryWriter(&s.files, s.units.count());
                    queue.retry = i;
                    return s.files.missing.?;
                };
                try queue.follow(s, &writer, &targets);
            }
            if (reuse) s.reused += 1;
            if (library_id) |id| if (emission == .synchronous) {
                queue.recording = LibraryReplay.Recorder.start(id, &sema);
            };
            if (app_id) |id| if (emission == .synchronous and !reuse) {
                if (queue.graph.?.record(queue.scratch, id, &sema) catch false)
                    queue.recording = LibraryReplay.Recorder.start(id, &sema);
            };
            defer queue.recording = null;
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
                        const location = queue.literals.getPtr(str.literal) orelse break :blk null;
                        try queue.borrowLiteral(s, location, key, index);
                        literal_offset = location.offset;
                        break :blk location.symbol;
                    },
                    else => null,
                };
                const symbol = named orelse try queue.literalName(a, key, index);
                relocations[index] = .{
                    .target = symbol,
                    .kind = if (binding.dependency.function_address) .code_address else switch (binding.dependency.kind) {
                        .call, .math => .call,
                        else => if (s.files.usesTls(binding.dependency.is_tls)) .tpoff32 else .data,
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
                        bindings[index].kind.extern_address.source = try proofs.dupe(u8, ext.source);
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
                        relocations[index].target_offset = try (try s.files.relocationCodes(a)).encode(name);
                    },
                    .literal_aggregate => |literal| {
                        try queue.table(s, symbol, literal, sema.queries.items, .{ .key = key, .bindings = sema.bindings.items });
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
                            if (str == .literal and binding.dependency.target == null) {
                                try queue.literals.put(queue.scratch, storage, .{ .symbol = symbol });
                            } else if (s.prefix != null and queue.applications_first and str == .literal and
                                binding.decl.file == s.files.by_path.values()[0] and binding.decl.enclosing == null and !binding.decl.decl.is_pub)
                            {
                                try queue.root_strings.append(queue.scratch, slot.index);
                            }
                        }
                        if (str == .literal) bindings[index].kind.string.literal = slot.value_ptr.bytes[literal_offset..][0..str.literal.len];
                    },
                    .global => {},
                    .data => |array| {
                        // Code depends on shape alone. Always link this revision's bytes.
                        try queue.namedTables(s, array);
                        const slot = try s.data.getOrPut(a, symbol);
                        if (!slot.found_existing) {
                            const program = &binding.decl.file.program;
                            slot.value_ptr.* = try constant_data.encode(a, scratch, program, symbol, if (binding.decl.decl.kind == .@"var") .data else .rodata, array);
                            slot.value_ptr.is_tls = s.files.usesTls(binding.dependency.is_tls);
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
                .output_facts = if (reuse) try old.?.output_facts.clone(a) else sema.output_facts,
                .evaluated = evaluated,
                .reads_error_codes = if (reuse) old.?.reads_error_codes else evaluation.reads_error_codes,
                .reads_output_mode = s.files.reads_output_mode or (reuse and old.?.reads_output_mode),
                .plain_function = plain and evaluation.queries.items.len == 0 and sema.export_aliases.count() == 0,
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
                    if (queue.recording) |*r| unit.saved = r.save(a, &sema, relocations, &s.prefix.?);
                },
            }
            try queue.addUnit(s, key, unit);
        }
        if (s.files.observations.sibling or (!queue.guarded_root and s.files.observations.root) or !queue.closed(s)) s.boundary = null;
        if (queue.guarded_root and queue.reverse == null) s.boundary = null;
        if (s.tail) |*cut| {
            if (queue.needs_exact_quota) cut.id = queue.exact_tail.?;
            if (queue.reverseDemands(s, a, scratch)) |reverse| cut.reverse = reverse else s.tail = null;
        }
        if (s.tail) |*cut| cut.record(a, &queue.literals, &s.data, false) catch {
            s.tail = null;
        };
        if (s.boundary) |*cut| cut.record(a, &queue.literals, &s.data, true) catch {
            s.boundary = null;
        };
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
        // Only aliases owned by a cached atom survive a group hit.
        if (s.boundary) |cut| for (s.units.values()[0..cut.units]) |*unit| {
            if (unit.aliases.items.len != 0) s.boundary = null;
        };
        if (s.tail) |cut| for (s.units.values()[0..cut.units]) |*unit| {
            if (unit.aliases.items.len != 0) s.tail = null;
        };
        try s.checkCallOutputs(session);
        // Use this revision's reachable storage, including globals recovered
        // by replay. A user module named os/linux.zig has a different owner.
        s.startup.auxv = auxv: {
            if (s.files.link_libc or s.output == .object or s.output == .library) break :auxv null;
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

    fn writesOutput(s: *const Snapshot, first: TextReloc, slot: u8, width: ir.Width, all_returns: bool) bool {
        var edge = first;
        var input = slot;
        for (0..s.units.count()) |_| {
            if (edge.kind != .call) return false;
            const callee = s.units.getPtr(edge.target) orelse return false;
            for (callee.output_facts.outputs) |output| {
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
        if (decode.output_facts.linux_body != .decoder or wrapper.output_facts.linux_body != .wait4) return false;
        const syscall = s.units.getPtr(wrapper.relocations[wrapper.output_facts.linux_body.wait4].target) orelse return false;
        return syscall.output_facts.linux_body == .syscall4;
    }

    fn joinedThread(s: *const Snapshot, u: *const Unit) bool {
        const proof = u.output_facts.joined.?;
        const clone = u.relocations[proof.clone];
        const join = u.relocations[proof.join];
        const entry = u.relocations[proof.entry];
        if (clone.kind != .call or !std.mem.eql(u8, clone.target, "std:os/linux.zig:clone") or
            join.kind != .call or !std.mem.eql(u8, join.target, "std:Thread.zig:join") or entry.kind != .code_address) return false;
        const wrapper = s.units.getPtr(entry.target) orelse return false;
        const body = wrapper.output_facts.linux_body;
        if (body != .packet_call) return false;
        // Join reports no callback status. An error return must write too.
        return s.writesOutput(wrapper.relocations[body.packet_call], 0, .dword, true);
    }

    // Even a reused caller must see this revision's writes before it can
    // read a previously undefined output. User pointer lifetimes are not
    // part of that contract.
    fn checkCallOutputs(s: *const Snapshot, session: *Session) !void {
        for (s.units.values()) |*u| {
            if (u.output_facts.require_wait) |proof| {
                if (!s.blockingWait(u, proof.wait, proof.decoder)) return u.uninitialized(session, proof.site);
            }
            if (u.output_facts.joined) |proof| {
                if (!s.joinedThread(u)) return u.uninitialized(session, proof.output);
            }
            // A disk transcript admits no per-call output obligations.
            if (u.dependencies.len == 0) continue;
            for (u.bindings(), u.relocations) |*dep, edge| {
                for (dep.require_outputs) |proof| {
                    if (!s.writesOutput(edge, proof.slot, proof.width, proof.all_returns)) return u.uninitialized(session, proof.site);
                }
            }
        }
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
    d.snapshot.files.glibc = s.glibc;
    d.snapshot.files.cpu = cpu;
    d.snapshot.files.single_threaded = s.single_threaded;
    d.snapshot.files.link_libc = s.link_libc;
    d.snapshot.files.pie = s.pie;
    d.snapshot.startup.pie = s.pie;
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
    d.snapshot.startup.args = true;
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

/// The driver verified the enclosing executable manifest for this invocation.
/// Borrow it until the last supply or cancellation. A live session has richer
/// proofs, so only seed a fresh one. A malformed index is a cold start.
pub fn restoreDeclarations(s: *Session, bytes: []const u8) void {
    const snapshot = &s.state.discovering.snapshot;
    assert(snapshot.files.observed == 0);
    if (s.committed != null) return;
    snapshot.prefix = .{};
    snapshot.seed = .split(bytes);
}

/// Keep bytes immutable through session deinit. On a group hit the snapshot
/// borrows the record and saveDeclarations can return the original bytes.
pub fn restorePersistentDeclarations(s: *Session, bytes: []const u8) void {
    if (s.committed != null) return;
    s.restoreDeclarations(bytes);
    s.state.discovering.snapshot.seed.persistent = bytes;
}

fn writeGroup(out: *Io.Writer.Allocating, limit: usize, snapshot: *const Snapshot, cut: LibraryClosure.Boundary) !void {
    const atoms = try out.allocator.alloc(Atom, snapshot.units.count() - cut.units);
    for (atoms, snapshot.units.keys()[cut.units..], snapshot.units.values()[cut.units..]) |*atom, name, *u| atom.* = u.atom(name);
    const image: atom_cache.Image = .{ .atoms = atoms, .data = snapshot.data.values()[cut.data..] };
    try LibraryClosure.Seed.write(out, limit, cut, snapshot.tail, &snapshot.files, snapshot.math, snapshot.startup.auxv, image, if (snapshot.cached == null) .original else .recent);
}

/// Evaluated units can outlive their temporary dependencies only with a
/// complete transcript. Prefer the smaller, independent proof for leaves.
pub fn saveDeclarations(s: *const Session, arena: Allocator, limit: usize) ![]const u8 {
    const header = LibraryClosure.Seed.header_size;
    if (limit < header) return &.{};
    const snapshot = &s.committed.?;
    const refresh = snapshot.cached != null and snapshot.tail != null and snapshot.boundary != null;
    if (snapshot.cached != null and !refresh) if (snapshot.seed.persistent) |bytes| {
        if (bytes.len <= limit) return bytes;
    };
    var out: Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll(&@as([20]u8, @splat(0)));
    try out.writer.writeAll(&LibraryClosure.Seed.targetKey(&snapshot.files));
    if (snapshot.cached) |*hit| {
        if (hit.record.len <= limit - header) try out.writer.writeAll(hit.record);
    } else if (snapshot.boundary) |cut| {
        writeGroup(&out, limit, snapshot, cut) catch out.shrinkRetainingCapacity(header);
    }
    std.mem.writeInt(u32, out.written()[0..4], @intCast(out.written().len - header), .little);
    if (snapshot.startup_requests.len <= limit - out.written().len) {
        std.mem.writeInt(u32, out.written()[4..8], @intCast(snapshot.startup_requests.len), .little);
        try out.writer.writeAll(snapshot.startup_requests);
    }
    if (snapshot.cached) |*hit| if (hit.record.len <= limit - header) {
        const start = out.written().len;
        if (refresh) writeGroup(&out, limit, snapshot, snapshot.boundary.?) catch out.shrinkRetainingCapacity(start);
        if (start == out.written().len and hit.recent.len <= limit - start) try out.writer.writeAll(hit.recent);
        std.mem.writeInt(u32, out.written()[8..12], @intCast(out.written().len - start), .little);
    };
    if (snapshot.reached) |*r| {
        const start = out.written().len;
        const group = std.mem.readInt(u32, out.written()[0..4], .little) != 0;
        const units = if (group) snapshot.boundary.?.units else snapshot.units.count();
        const data = if (group) snapshot.boundary.?.data else snapshot.data.count();
        const atoms = try arena.alloc(Atom, units);
        for (atoms, snapshot.units.keys()[0..units], snapshot.units.values()[0..units]) |*atom, name, *u| atom.* = u.atom(name);
        r.write(&out, limit, &snapshot.files, snapshot.entry.?, snapshot.startup, snapshot.math, snapshot.data_exports, .{
            .atoms = atoms,
            .data = snapshot.data.values()[0..data],
        }) catch out.shrinkRetainingCapacity(start);
        std.mem.writeInt(u32, out.written()[16..20], @intCast(out.written().len - start), .little);
    }
    if (snapshot.cached != null and snapshot.seed.declarations.len + snapshot.seed.graph.len <= limit - out.written().len) {
        // A graph certifies only the declarations published alongside it.
        std.mem.writeInt(u32, out.written()[12..16], @intCast(snapshot.seed.graph.len), .little);
        try out.writer.writeAll(snapshot.seed.graph);
        try out.writer.writeAll(snapshot.seed.declarations);
        return out.written();
    }
    if (snapshot.graph.len <= limit - out.written().len) {
        std.mem.writeInt(u32, out.written()[12..16], @intCast(snapshot.graph.len), .little);
        try out.writer.writeAll(snapshot.graph);
    }
    for (snapshot.units.keys(), snapshot.units.values()) |name, *u| {
        const leaf = u.plain_function and u.leaf() and !u.reads_error_codes and !u.reads_output_mode and u.observed_column == null and
            std.meta.eql(u.output_facts, Sema.OutputFacts.empty);
        if (!leaf and u.saved == null) continue;
        const result: declaration_cache.Entry = .{
            .code = u.state.done,
            .rows = u.rows,
            .undefined_rip = u.undefined_rip,
            .panic_use = @bitCast(u.panic_use),
            .transcript = if (leaf) &.{} else u.saved.?.bytes,
        };
        try result.append(&out, limit, if (leaf) declaration_cache.key(u.file, name, u.source) else u.saved.?.id);
    }
    return out.written();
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
    if (s.state.discovering.replay) |*p| return !p.wantsSyntax();
    if (s.state.discovering.queue) |*q| if (q.probe != null) return true;
    const need = s.state.discovering.snapshot.files.missing orelse return false;
    return need.kind == .bytes;
}

/// Borrow until the next supply, failed read or cancellation. Read through
/// EOF: a full buffer means the file grew and needs ordinary supply instead.
pub fn validationBuffer(s: *Session) !?[]u8 {
    const d = &s.state.discovering;
    if (d.validation) |buf| return buf;
    const len = if (d.replay) |*p| blk: {
        if (p.wantsSyntax()) return null;
        const n = p.record.later[p.cursor].len;
        if (n > p.remaining) return null;
        break :blk n;
    } else blk: {
        const q = if (d.queue) |*q| q else return null;
        const p = if (q.probe) |*p| p else return null;
        const n = p.hit.group.inputs[p.cursor].len;
        if (n > p.remaining) return null;
        break :blk n;
    };
    d.validation = try d.snapshot.pending.allocator().alloc(u8, len + 1);
    return d.validation;
}

/// Only the application prefix repeats on a library group hit. Check before
/// supplying the file, since its analysis can start the group probe.
pub fn wantsPrefixSyntax(s: *const Session) bool {
    if (s.state.discovering.queue) |*q| if (!q.applications_first) return false;
    return !s.wantsBytes();
}

/// End discovery at the failed read. Only the observed prefix has source sites.
pub fn failRead(s: *Session, path: []const u8, err: anyerror) !void {
    defer s.rollback();
    if (s.state.discovering.replay != null) try s.resumeBuffered();
    if (s.state.discovering.queue) |*q| if (q.probe != null) try s.resumeBuffered();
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
    return s.supplyInput(.{ .bytes = bytes }, .scheduled, null);
}

/// Emit completed bodies before returning their scratch storage. Like
/// supply, this never publishes a revision or skips the final graph checks.
pub fn supplyAndGenerate(s: *Session, bytes: [:0]const u8) !?[]const u8 {
    return s.supplyInput(.{ .bytes = bytes }, .synchronous, null);
}

pub const sourceDigest = LibraryClosure.digest;

/// Consume the first n bytes of validationBuffer. The executable index and
/// the pending probe both use the digest of this exact observation.
pub fn supplyBuffered(s: *Session, n: usize, digest: *std.Build.Cache.BinDigest) !?[]const u8 {
    const buf = s.state.discovering.validation.?;
    buf[n] = 0;
    const bytes = buf[0..n :0];
    digest.* = sourceDigest(bytes);
    return s.supplyInput(.{ .bytes = bytes }, .synchronous, digest.*);
}

pub const Syntax = Program.Syntax;

/// The caller keeps the newest-language AST, its source and the ZIR generated
/// from that AST immutable until session deinit, including across rollback.
pub fn supplySyntax(s: *Session, parsed: *const Syntax) !?[]const u8 {
    return s.supplyInput(.{ .syntax = parsed }, .scheduled, null);
}

/// Same lifetime as supplySyntax, with the driver's synchronous emission.
pub fn supplySyntaxAndGenerate(s: *Session, parsed: *const Syntax) !?[]const u8 {
    return s.supplyInput(.{ .syntax = parsed }, .synchronous, null);
}

/// Startup has its own exact transcript. Wait until an application body
/// first suspends before considering speculative library inputs.
pub fn wantsCandidates(s: *const Session) bool {
    const d = &s.state.discovering;
    const q = if (d.queue) |*queue| queue else return false;
    const i = q.retry orelse return false;
    if (s.wantsBytes()) return false;
    if (!q.applications_first) return q.specializing;
    return i != 0 or d.snapshot.output != .implicit or
        !std.mem.eql(u8, q.work.values()[i].function.decl.file.path, import_path.process_start);
}

/// On a cold start only the imports of files already supplied can predict
/// the next demand. Visit each file once. Paths borrow the current attempt.
pub fn candidateImports(s: *const Session, cursor: *usize, paths: *std.array_hash_map.String(void), arena: Allocator, limit: usize) !void {
    const files = &s.state.discovering.snapshot.files;
    if (files.overlap != null or s.committed != null) return;
    while (cursor.* < files.observed) : (cursor.* += 1) {
        const file = files.by_path.values()[cursor.*];
        // Startup reaches broad std namespaces for just one child. Predict
        // siblings only after two later imports, ignoring back edges to std.
        if (import_path.stdRelative(file.path) != null and file.imports.count() > 4) {
            var live: usize = 0;
            for (file.imports.values()) |dep| {
                const index = files.by_path.getIndex(dep) orelse continue;
                if (index <= cursor.* or index >= files.observed) continue;
                live += 1;
                if (live == 2) break;
            } else continue;
        }
        for ([_][]const []const u8{ file.imports.values(), file.named.values() }) |imports| {
            for (imports) |path| {
                if (paths.count() == limit) return;
                if (files.by_path.contains(path) or import_path.isZon(path)) continue;
                if (import_path.stdRelative(path) == null and import_path.named(path) == null) continue;
                try paths.put(arena, path, {});
            }
        }
    }
}

/// Borrow a successfully supplied file until the next session operation.
/// The final supply may already have moved the snapshot into building.
pub fn suppliedSyntax(s: *const Session, path: []const u8) ?Syntax {
    const files = switch (s.state) {
        .discovering => |*d| &d.snapshot.files,
        .building => |*b| &b.files,
        else => return null,
    };
    const i = files.by_path.getIndex(path) orelse return null;
    if (i >= files.observed) return null;
    const p = &files.by_path.values()[i].program;
    return .{ .tree = p.tree, .zir = p.zir, .indexes = .{ .lines = p.lines, .addresses = p.addresses } };
}

const Emission = enum { scheduled, synchronous };

fn supplyInput(s: *Session, input: Files.Input, emission: Emission, retained: ?std.Build.Cache.BinDigest) !?[]const u8 {
    if (s.state != .discovering) return error.NotRequested;
    errdefer s.rollback();
    const d = &s.state.discovering;
    d.validation = null;
    const arena = d.snapshot.arena.allocator();
    const files = &d.snapshot.files;
    const previous = if (s.committed) |*prev| &prev.files else &Files.empty;
    if (d.replay) |*probe| {
        if (try probe.observe(d.snapshot.pending.allocator(), input, retained)) return s.advanceReplay();
        try s.resumeBuffered();
    }
    if (d.queue) |*q| if (q.probe) |*probe| {
        const bytes = switch (input) {
            .bytes => |b| b,
            .syntax => |syntax| syntax.tree.source,
        };
        switch (try probe.observe(q.scratch, bytes, retained)) {
            .more => return probe.next(),
            .miss => try s.resumeBuffered(),
            .hit => {
                const hit = &probe.hit;
                d.snapshot.cached = hit.*;
                d.snapshot.math = hit.math;
                d.snapshot.startup.auxv = hit.group.auxv;
                d.snapshot.reused += hit.group.image.atoms.len;
                return s.complete();
            },
        }
    };
    if (files.observed == 0) {
        files.output_mode = switch (d.snapshot.output) {
            .object => .Obj,
            .library => .Lib,
            .implicit, .explicit => .Exe,
        };
        if (files.modules.count() != 0) {
            files.root_module = try arena.dupe(u8, files.modules.keys()[0]);
            for (files.modules.keys()[1..], files.modules.values()[1..]) |name, module| {
                if (module.single_threaded == !files.single_threaded)
                    try files.thread_overrides.put(arena, try arena.dupe(u8, name), {});
            }
        } else if (files.is_test) files.root_module = "test";
        // setModules may follow restoreDeclarations. Even an unused override
        // can switch the whole executable from ordinary storage to TLS.
        if (d.snapshot.seed.target) |key| {
            if (!std.mem.eql(u8, key, &LibraryClosure.Seed.targetKey(files))) d.snapshot.seed = .{};
        }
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
        s.committed.?.cached == null and s.committed.?.tests == null and std.mem.eql(u8, files.by_path.keys()[0], previous.by_path.keys()[0]) and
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
        if (d.queue) |*q| q.deinit();
        d.snapshot.release(previous);
        s.state = .relink;
        return null;
    }
    const resuming = d.queue != null;
    if (!resuming and d.selection == null and emission == .synchronous and (d.snapshot.output == .implicit or d.snapshot.output == .explicit)) {
        if (d.snapshot.seed.persistent) |seed| {
            const entry = if (d.snapshot.output == .implicit) null else d.snapshot.entry;
            d.replay = Reachability.Probe.open(arena, d.snapshot.pending.allocator(), files, entry, d.snapshot.seed) catch null;
            if (d.replay != null) return s.advanceReplay();
            if (seed.len == 0) d.snapshot.reached = Reachability.Recorder.start(arena, files, entry) catch null;
        }
    }
    if (!resuming) d.queue = try d.snapshot.roots(d.selection, failure);
    return s.resumeDiscovery(emission, resuming);
}

fn advanceReplay(s: *Session) !?[]const u8 {
    const d = &s.state.discovering;
    const snapshot = &d.snapshot;
    const p = &d.replay.?;
    const path = p.advance(s.gpa, snapshot.arena.allocator(), &snapshot.files, builtin_source) catch {
        try s.restartReplay();
        return s.resumeDiscovery(.synchronous, false);
    };
    if (path != null) return path;
    snapshot.entry = p.record.entry;
    snapshot.startup = p.record.startup;
    snapshot.data_exports = p.record.data_exports;
    snapshot.math = p.record.math;
    snapshot.cached = p.hit(snapshot.seed);
    snapshot.reused = p.atoms.len - p.rebuilt;
    snapshot.files.modules = .empty;
    snapshot.restored = .empty;
    s.state = .{ .building = snapshot.* };
    try s.jobs.begin();
    return null;
}

fn restartReplay(s: *Session) !void {
    const d = &s.state.discovering;
    d.snapshot.seed.record = &.{};
    d.queue = try d.snapshot.roots(null, .{ .first = &s.diagnostic });
    d.queue.?.buffered = d.replay.?.buffered;
    d.replay = null;
}

// Reconstruct the exact import site even when the first change is a failed
// read. The mismatching input still belongs to the caller of supplyInput.
fn resumeBuffered(s: *Session) !void {
    const d = &s.state.discovering;
    const expected = if (d.replay) |*p| blk: {
        const path = p.next();
        try s.restartReplay();
        break :blk path;
    } else blk: {
        const q = &d.queue.?;
        const path = q.probe.?.next();
        // Never launch a second probe while replaying a failed source check.
        d.snapshot.seed.record = &.{};
        q.buffered = q.probe.?.buffered;
        q.probe = null;
        break :blk path;
    };
    const path = try s.resumeDiscovery(.synchronous, true) orelse return error.InvalidRecord;
    if (!std.mem.eql(u8, path, expected)) return error.InvalidRecord;
}

fn resumeDiscovery(s: *Session, emission: Emission, resuming: bool) !?[]const u8 {
    const d = &s.state.discovering;
    const arena = d.snapshot.arena.allocator();
    const files = &d.snapshot.files;
    const previous = if (s.committed) |*prev| &prev.files else &Files.empty;
    // A compilation that finishes in one supply can still use the stack.
    var buffer: [65536]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, s.gpa);
    var scratch = std.heap.ArenaAllocator.init(backing.allocator());
    defer scratch.deinit();
    const queue = &d.queue.?;
    const temporary = if (resuming) &queue.temporary else &scratch;
    while (d.snapshot.prepare(s, queue, temporary, emission) catch |err| {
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
        if (queue.probe != null or needed.kind == .bytes) return needed.path;
        try files.enqueue(arena, needed.path);
        const bytes = if (std.mem.eql(u8, needed.path, import_path.builtin))
            builtin_source
        else
            queue.buffered.get(needed.path) orelse files.embeds.get(needed.path) orelse return needed.path;
        try files.observe(s.gpa, arena, .{ .bytes = bytes }, previous, .{ .first = &s.diagnostic });
        if (try files.nextZon(s.gpa, &s.diagnostic)) |path| return path;
    }
    return s.complete();
}

fn complete(s: *Session) !?[]const u8 {
    const d = &s.state.discovering;
    const files = &d.snapshot.files;
    const queue = &d.queue.?;
    if (try queue.logs.finish(queue.scratch)) |log| {
        try s.saveDiagnostic(log);
        return error.ComptimeError;
    }
    if (d.snapshot.reached) |*r| {
        r.guard(files);
        Reachability.detach(files);
    }
    files.modules = .empty;
    files.overlap = null;
    files.retry = null;
    files.discovery = null;
    d.snapshot.restored = .empty;
    d.snapshot.startup_requests = queue.startup.saved.items;
    const seed = &d.snapshot.seed;
    if (d.snapshot.cached == null) {
        if (queue.graph) |*graph| d.snapshot.graph = graph.finish(queue.scratch, d.snapshot.arena.allocator()) catch &.{};
        seed.* = .{};
    } else {
        const arena = d.snapshot.arena.allocator();
        if (seed.persistent == null) seed.* = .{
            .declarations = try arena.dupe(u8, seed.declarations),
            .graph = try arena.dupe(u8, seed.graph),
        };
        // A tail hit finishes before the normal end-of-discovery recording.
        // Save just the newly emitted prefix while the queue still owns its reads.
        if (d.snapshot.tail != null) if (d.snapshot.boundary) |*cut| {
            if (std.meta.eql(cut.id, LibraryClosure.Boundary.unavailable) or cut.units == d.snapshot.units.count()) {
                d.snapshot.boundary = null;
            } else cut.record(arena, &queue.literals, &d.snapshot.data, true) catch {
                d.snapshot.boundary = null;
            };
        };
    }
    queue.deinit();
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
            if (d.queue) |*q| q.deinit();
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
    if (s.state != .building or s.state.building.cached != null) return true;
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

/// The selected runtime is immutable and independent of the session. Both
/// the built-in linker and the driver need the bs2-specific float helpers.
pub fn mathObject(runtime: math_symbols.Runtime) ?LinkInput {
    return .{ .name = "math.o", .bytes = switch (runtime) {
        .none => return null,
        .scalar => @embedFile("math.o"),
        .wide => @embedFile("wide_math.o"),
        .unary => @embedFile("unary_math.o"),
    } };
}

/// Borrow the current link inputs only for this call, even on a Zig cache hit.
/// For libc executables, return the program object. The driver supplies the
/// target runtime and explicit inputs to the final link on every invocation.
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
        };
        _ = attempt.pending.reset(.free_all);
    }
    errdefer s.cancel();
    const count = attempt.units.count();
    var buffer: [2048]u8 = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, s.gpa);
    var scratch = std.heap.ArenaAllocator.init(backing.allocator());
    defer scratch.deinit();
    const libc = attempt.files.link_libc;
    const relocatable = libc or attempt.output == .object or attempt.output == .library;
    const object_start = relocatable and attempt.entry != null and (!libc or !std.mem.eql(u8, attempt.entry.?, "main"));
    const tail: atom_cache.Image = if (attempt.cached) |*hit| hit.group.image else .{ .atoms = &.{}, .data = &.{} };
    var call: [1]TextReloc = undefined;
    const prefix = count + @intFromBool(attempt.tests != null) + @intFromBool(object_start);
    const atoms = if (prefix == 0) tail.atoms else blk: {
        const all = try scratch.allocator().alloc(Atom, prefix + tail.atoms.len);
        for (all[0..count], attempt.units.keys(), attempt.units.values()) |*atom, name, *u| atom.* = u.atom(name);
        if (attempt.tests) |tests| {
            const logs = attempt.data.get(import_path.test_runner ++ ":log_err_count");
            all[count] = try test_start.make(scratch.allocator(), attempt.files.by_path.keys()[0], tests, attempt.test_symbols, attempt.test_allocator, logs);
        }
        if (object_start) {
            const root = attempt.files.by_path.keys()[0];
            if (libc) {
                all[prefix - 1] = attempt.startup.cMain(root, attempt.entry.?, &call);
            } else {
                call[0] = .call(attempt.entry.?, attempt.startup.callOffset());
                all[prefix - 1] = .{ .name = "_start", .file = root, .line = 1, .code = attempt.startup.bytes(), .calls = &call };
            }
        }
        @memcpy(all[prefix..], tail.atoms);
        break :blk all;
    };
    const cells = if (attempt.data.count() == 0) tail.data else if (tail.data.len == 0) attempt.data.values() else try std.mem.concat(scratch.allocator(), Data, &.{ attempt.data.values(), tail.data });
    const image = if (relocatable) object: {
        if (archives.len != 0 or (attempt.output != .library and direct.len != 0)) return error.UnsupportedLinkInput;
        const data = if (attempt.data_exports) try objects.objectData(scratch.allocator(), cells) else cells;
        const obj = try elf_relocatable.link(s.gpa, atoms, data);
        if (attempt.output != .library) break :object obj;
        defer s.gpa.free(obj);
        break :object try writeArchive(s.gpa, obj, direct);
    } else if (direct.len != 0 or archives.len != 0 or attempt.math != .none or attempt.data_exports) linked: {
        const entry = attempt.entry.?;
        const inputs = if (mathObject(attempt.math)) |runtime| try std.mem.concat(scratch.allocator(), LinkInput, &.{ direct, &.{runtime} }) else direct;
        var resolved = try objects.resolveWithData(s.gpa, atoms, cells, inputs, archives, entry);
        defer resolved.deinit();
        break :linked try elf.linkExecutable(s.gpa, resolved.atoms, resolved.data, entry, attempt.startup);
    } else try elf.linkExecutable(s.gpa, atoms, cells, attempt.entry.?, attempt.startup);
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

test "a reused leaf owns its output summary" {
    const testing = std.testing;
    const source =
        \\fn leaf(x: *u8) void { x.* = 7; }
        \\export fn start() u8 { var b: u8 = undefined; leaf(&b); return b +
    ;
    var s = Session.init(testing.allocator);
    defer s.deinit();
    testing.allocator.free(try s.compile(source ++ " 7; }", "start"));
    try s.begin(source ++ " 9; }", "start");
    const old = s.committed.?.units.get("root.zig:leaf").?;
    const leaf = s.state.building.units.get("root.zig:leaf").?;
    try testing.expect(leaf.state == .done);
    // Check ownership while both arenas are live, before finish frees the old one.
    try testing.expectEqual(1, leaf.output_facts.outputs.len);
    try testing.expectEqualDeep(old.output_facts.outputs, leaf.output_facts.outputs);
    try testing.expect(leaf.output_facts.outputs.ptr != old.output_facts.outputs.ptr);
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

test "nested constructors observe a leaf edit through a copied handle" {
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
    inline for (.{ "", write, "" }) |edit| {
        try session_tests.checkSource(&s, head ++ edit ++ tail, "start", if (edit.len == 0) 43 else 45);
        if (edit.len != 0) try testing.expectEqual(4, s.committed.?.reused);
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
