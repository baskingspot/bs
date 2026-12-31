const std = @import("std");

const zon = @import("build.zig.zon");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // bs compiles the std library of exactly one Zig release. By default it
    // uses the lib directory of the zig that builds bs, which `.agents/setup`
    // pins to 0.17.1.
    const zig_lib_dir = b.option(
        []const u8,
        "zig-lib-dir",
        "Default Zig 0.17.1 lib directory baked into bs (default: next to the building zig)",
    ) orelse defaultZigLibDir(b);

    const options = b.addOptions();
    options.addOption([]const u8, "zig_lib_dir", zig_lib_dir);
    // ziglint's rules as compile errors where a project's .bs.zon asks for
    // them. Off for now (owner, 2026-12-23).
    const lint = b.option(bool, "lint", "Enforce the lint section of .bs.zon") orelse false;
    options.addOption(bool, "lint", lint);
    // bs's own version, which `bs --version` prints.
    options.addOption([]const u8, "version", zon.version);

    // `-Dsanitize-thread`: a ThreadSanitizer build of bs, for checking the
    // state CodeGen workers share with the Sema thread (see "Parallel
    // function bodies" in docs/slop/architecture.md). Build it with
    // -Doptimize=fast, where libc's malloc is the allocator, which
    // ThreadSanitizer intercepts; std's SafeAllocator hands memory between
    // threads in ways it cannot see, and every reuse then looks like a race.
    const sanitize_thread = b.option(bool, "sanitize-thread", "Build bs with ThreadSanitizer (use with -Doptimize=fast)") orelse false;
    const strip = b.option(bool, "strip", "Omit debug info in bs");
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .sanitize_thread = sanitize_thread,
        .link_libc = if (sanitize_thread) true else null,
        .strip = strip,
    });
    exe_mod.addOptions("build_options", options);
    // The autodocs viewer `-femit-docs` writes (src/docs.zig).
    const docs_wasm = docsWasm(b, zig_lib_dir, optimize);
    exe_mod.addAnonymousImport("docs_wasm", .{ .root_source_file = docs_wasm });
    // The build runner's web UI client, which `zig build --fuzz` serves
    // (src/build_web.zig).
    const build_web_wasm = buildWebWasm(b, zig_lib_dir, optimize);
    exe_mod.addAnonymousImport("build_web_wasm", .{ .root_source_file = build_web_wasm });
    const rt_code = rtCode(b, zig_lib_dir);
    exe_mod.addImport("rt_code", rt_code);
    const skills_mod = skills(b);
    exe_mod.addImport("ziglint", ziglint(b, target, optimize));
    exe_mod.addImport("skills", skills_mod);

    const exe = b.addExecutable(.{ .name = "bs", .root_module = exe_mod });
    // Comptime evaluation recurses on the native stack: a 1000-deep
    // comptime recursion (the default branch quota) needs more than the
    // usual 8 MiB. The main thread gets what a worker gets (src/main.zig,
    // `thread_stack_size`), not upstream's 46 MiB: it lowers a file
    // whose ZIR is not ready when it first asks for it, and AstGen
    // recurses once per operand of a long `++` chain.
    exe.stack_size = 60 << 20;
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run bs").dependOn(&run_cmd.step);

    // The unit tests' module: bs's, plus inputs upstream zig cross-compiles
    // for the readers' tests, which bs itself does not embed.
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .sanitize_thread = sanitize_thread,
        .link_libc = if (sanitize_thread) true else null,
    });
    test_mod.addOptions("build_options", options);
    test_mod.addImport("rt_code", rt_code);
    test_mod.addImport("ziglint", ziglint(b, target, optimize));
    test_mod.addImport("skills", skills_mod);
    addTestInputs(b, test_mod);
    const unit_step = b.step("test-unit", "Run bs's unit tests");
    const fast_step = b.step("test-fast", "The default suite: compile and run test/run, test/diag and test/programs in a few compilations");
    // The compiler and its driver, for tests that compile in their own process.
    const core = b.createModule(.{ .root_source_file = b.path("src/core.zig"), .target = target, .optimize = optimize });
    core.addOptions("build_options", options);
    core.addAnonymousImport("docs_wasm", .{ .root_source_file = docs_wasm });
    core.addAnonymousImport("build_web_wasm", .{ .root_source_file = build_web_wasm });
    core.addImport("rt_code", rt_code);
    core.addImport("ziglint", ziglint(b, target, optimize));
    core.addImport("skills", skills_mod);
    const stub_lib = stubLib(b, zig_lib_dir);
    // Whole programs compiled by the test itself: from memory, and through
    // the driver and its cache.
    const compile_tests = b.createModule(.{
        .root_source_file = b.path("src/compile_tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "core", .module = core },
            .{ .name = "cases", .module = compileCases(b) },
            .{ .name = "stub_lib", .module = stub_lib },
        },
    });
    const compile_step = b.step("test-compile", "Compile programs in this process and check their errors, links and edits, and what the driver replies");
    compile_step.dependOn(addTests(b, compile_tests, "compile tests"));
    // They build and run x86_64-linux programs.
    if (target.result.os.tag == .linux and target.result.cpu.arch == .x86_64) {
        const verify_listen = b.addSystemCommand(&.{"sh"});
        verify_listen.addFileArg(b.path("test/programs/verify_listen.sh"));
        verify_listen.addArtifactArg(exe);
        _ = verify_listen.addOutputDirectoryArg("verify_listen");
        compile_step.dependOn(&verify_listen.step);
        fast_step.dependOn(compile_step);
    }
    // Thousands of small programs in one executable: one compile, one run.
    const corpus_step = b.step("test-corpus", "Compile test/programs/corpus with bs and check every program's result");
    // The first compilation lowers all of std to ZIR in the global cache,
    // which each that starts before it ends would do again.
    const first = b.addRunArtifact(exe);
    fast_step.dependOn(&first.step);
    const corpus = b.addRunArtifact(exe);
    corpus.step.dependOn(&first.step);
    corpus.setEnvironmentVariable("BS_CACHE", "off");
    corpus.addArgs(&.{ "build-exe", "-mcpu", "baseline" });
    corpus.addFileArg(b.path("test/programs/corpus/run.zig"));
    corpus.addFileInput(b.path("test/programs/corpus/debug.zig"));
    for (0..10) |i| corpus.addFileInput(b.path(b.fmt("test/programs/corpus/{d}.zig", .{i})));
    const run_corpus = std.Build.Step.Run.create(b, "run bs corpus");
    run_corpus.addFileArg(corpus.addOutputFileArg2("corpus", .{ .prefix = "-femit-bin=" }));
    run_corpus.expectExitCode(0);
    corpus_step.dependOn(&run_corpus.step);
    // Some of the programs are x86_64's alone.
    if (target.result.cpu.arch == .x86_64) fast_step.dependOn(corpus_step);
    // Programs whose panics, traces and output are checked, one child each.
    const run_programs_step = b.step("test-programs", "Compile test/run's programs into executables with bs and run each in a child of them");
    for ([_]Programs{ .static, .glibc }) |set| addPrograms(b, exe, run_programs_step, &first.step, set);
    fast_step.dependOn(run_programs_step);
    if (target.result.cpu.arch == .x86_64 and target.result.os.tag == .linux) {
        const inputs = b.addWriteFiles();
        _ = inputs.add("lib.zig", "pub fn leaf() u8 { return 40; }");
        const root = inputs.add("app.zig",
            \\const lib = @import("lib.zig");
            \\const std = @import("std");
            \\const linux = std.os.linux;
            \\const pairs = std.StaticStringMap(struct { []const u8, []const u8 }).initComptime(.{
            \\    .{ "longer", .{ "first", "*" } },
            \\    .{ "a", .{ "second", "!" } },
            \\});
            \\const Set = std.StringHashMapUnmanaged(void);
            \\fn emptySet() !Set {
            \\    var set: Set = .empty;
            \\    if (set.count() != 0) return error.Bad;
            \\    return set;
            \\}
            \\fn first(bytes: []const u8) u8 {
            \\    const V = @Vector(16, u8);
            \\    const matches = @as(V, bytes[0..16].*) == @as(V, @splat('x'));
            \\    return std.simd.firstTrue(matches) orelse 16;
            \\}
            \\fn find(bytes: []const u8, start: usize, needle: u8) usize {
            \\    return std.mem.findScalarPos(u8, bytes, start, needle) orelse 255;
            \\}
            \\fn overflows(x: u64) bool {
            \\    _ = std.math.ceilPowerOfTwo(u64, x) catch |err| return err == error.Overflow;
            \\    return false;
            \\}
            \\fn shorter(seen: []u8, a: []const u8, b: []const u8) bool {
            \\    seen[a.len - 1] = a[0];
            \\    seen[b.len - 1] = b[0];
            \\    return a.len < b.len;
            \\}
            \\const Letters = struct {
            \\    items: []u8,
            \\    pub fn lessThan(ctx: Letters, a: usize, b: usize) bool {
            \\        return ctx.items[a] < ctx.items[b];
            \\    }
            \\    pub fn swap(ctx: Letters, a: usize, b: usize) void {
            \\        std.mem.swap(u8, &ctx.items[a], &ctx.items[b]);
            \\    }
            \\};
            \\fn checkRange() bool {
            \\    var items = "~qwertyuiopasdfghjklzxcvbnm!".*;
            \\    std.sort.pdqContext(1, 27, Letters{ .items = &items });
            \\    for ("~abcdefghijklmnopqrstuvwxyz!", 0..) |c, i| {
            \\        if (items[i] != c) return false;
            \\    }
            \\    return true;
            \\}
            \\pub fn main(init: std.process.Init.Minimal) u8 {
            \\    if (!comptime checkRange()) return 64;
            \\    if (pairs.get("longer").?.@"1"[0] != 42 or pairs.get("a").?.@"0".len != 6) return 65;
            \\    const set = emptySet() catch return 66;
            \\    if (set.count() != 0) return 67;
            \\    if (first("................") != 16) return 8;
            \\    if (first("...............x") != 15) return 9;
            \\    if (first("...x.......x....") != 3) return 10;
            \\    const bytes = "x0123456789abcdef0123456789abcdex0123456xy";
            \\    if (find(bytes, 1, 'x') != 32) return 11;
            \\    if (find(bytes, 33, 'x') != 40) return 12;
            \\    if (find(bytes, 1, 'y') != 41) return 13;
            \\    if (find(bytes, 41, 'x') != 255) return 14;
            \\    if (std.mem.countScalar(u8, bytes, 'x') != 3) return 51;
            \\    if (!std.unicode.utf8ValidateSlice("0123456789abcdef0123456789abcde🌻")) return 52;
            \\    if (std.unicode.utf8ValidateSlice("0123456789abcde\xed\xa0\x80")) return 53;
            \\    if (std.math.ceilPowerOfTwoAssert(u64, 17) != 32) return 20;
            \\    if (std.math.ceilPowerOfTwoAssert(u64, 1 << 63) != 1 << 63) return 21;
            \\    const high = std.math.ceilPowerOfTwoPromote(u64, 0xffffffffffffffff);
            \\    if (high != 1 << 64) return 22;
            \\    if (!overflows(0x8000000000000001)) return 23;
            \\    var slots: std.StaticBitSet(96) = .empty;
            \\    if (slots.findFirstSet() != null) return 54;
            \\    slots.set(4);
            \\    slots.set(68);
            \\    slots.set(95);
            \\    slots.toggle(4);
            \\    if (slots.count() != 2) return 55;
            \\    if ((slots.findFirstSet() orelse return 56) != 68) return 57;
            \\    var small: std.StaticBitSet(63) = .empty;
            \\    small.set(62);
            \\    small.toggle(0);
            \\    small.unset(0);
            \\    if (!small.isSet(62) or small.count() != 1) return 58;
            \\    if ((small.findFirstSet() orelse return 59) != 62) return 60;
            \\    var cell: std.atomic.Value(u32) = .{ .raw = 17 };
            \\    if (cell.cmpxchgStrong(17, 301, .acquire, .monotonic) != null) return 61;
            \\    const old = cell.cmpxchgStrong(17, 42, .acquire, .monotonic) orelse return 62;
            \\    if (old != 301 or cell.swap(55, .release) != 301 or cell.raw != 55) return 63;
            \\    var wide: std.atomic.Value(u128) = .{ .raw = 1 << 100 };
            \\    if (wide.fetchAdd(7, .seq_cst) != 1 << 100 or wide.load(.seq_cst) != (1 << 100) + 7) return 68;
            \\    if (wide.cmpxchgStrong(7, 1, .seq_cst, .seq_cst).? != (1 << 100) + 7) return 69;
            \\    if (wide.cmpxchgStrong((1 << 100) + 7, 9, .seq_cst, .seq_cst) != null or wide.swap(3, .seq_cst) != 9) return 70;
            \\    wide.store(1 << 65, .seq_cst);
            \\    if (@atomicRmw(u128, &wide.raw, .Nand, 1 << 65, .seq_cst) != 1 << 65 or wide.raw != ~@as(u128, 1 << 65)) return 71;
            \\    var letters: [26]u8 = undefined;
            \\    for ("qwertyuiopasdfghjklzxcvbnm", 0..) |c, i| letters[i] = c;
            \\    std.mem.sortUnstable(u8, &letters, {}, std.sort.asc(u8));
            \\    for ("abcdefghijklmnopqrstuvwxyz", 0..) |c, i| {
            \\        if (letters[i] != c) return 24;
            \\    }
            \\    var words: [26][]const u8 = undefined;
            \\    for ("qwertyuiopasdfghjklzxcvbnm", 0..) |c, i| words[i] = "abcdefghijklmnopqrstuvwxyz"[c - 'a'..];
            \\    var seen: [26]u8 = undefined;
            \\    @memset(&seen, 0);
            \\    const context: []u8 = &seen;
            \\    std.mem.sortUnstable([]const u8, &words, context, shorter);
            \\    for (words, 0..) |word, i| {
            \\        if (word.len != i + 1 or word[0] != 'z' - i or seen[i] != word[0]) return 25;
            \\    }
            \\    const argv = init.args.vector;
            \\    if (argv.len != 5) return 3;
            \\    var args = init.args.iterate();
            \\    if (!args.skip() or !args.skip() or !args.skip()) return 15;
            \\    var count: usize = 0;
            \\    while (args.next()) |arg| {
            \\        if (arg[arg.len] != 0) return 16;
            \\        if (count == 0 and arg.len != 0) return 17;
            \\        if (count == 1) {
            \\            const name = std.fs.path.basename(arg);
            \\            if (name.len != 3 or name[0] != 'a' or name[1] != 'Z' or name[2] != '7') return 18;
            \\        }
            \\        count += 1;
            \\    }
            \\    if (count != 2 or args.skip()) return 19;
            \\    const env = init.environ.block.slice;
            \\    if (env[env.len] != null) return 7;
            \\    if (linux.elf_aux_maybe == null) return 20;
            \\    const needle = argv[1][0];
            \\    const opened = linux.openat(linux.AT.FDCWD, argv[2], .{ .CLOEXEC = true }, 0);
            \\    if (opened > 0x7fffffff) return 4;
            \\    const fd: i32 = @intCast(opened);
            \\    defer _ = linux.close(fd);
            \\    var data: [3]u8 = undefined;
            \\    if (linux.read(fd, &data, data.len) != 1) return 5;
            \\    if (data[0] != needle) return 6;
            \\    while (true) {
            \\        const n = linux.read(linux.STDIN_FILENO, &data, data.len);
            \\        if (n == 0) return lib.leaf() + 2;
            \\        if (n > data.len) return 1;
            \\        for (0..n) |i| {
            \\            if (data[i] == needle) data[i] = std.ascii.toUpper(data[i]);
            \\        }
            \\        if (linux.write(linux.STDOUT_FILENO, &data, n) != n) return 2;
            \\    }
            \\}
        );
        first.addArgs(&.{ "run", "--zig-lib-dir", zig_lib_dir, "-mcpu", "x86_64_v2" });
        first.addFileArg(root);
        first.addArgs(&.{ "--", "b" });
        first.addFileArg(inputs.add("needle", "b"));
        first.addArgs(&.{ "", "dir/aZ7/" });
        first.setStdIn(.{ .bytes = "b\x00ab\n" });
        first.expectStdOutEqual("B\x00aB\n");
        first.expectExitCode(42);

        _ = inputs.add("dep.zig", "// header\n  pub fn wide(x: [2]u128) void { _ = x; }");
        const blocked = b.addRunArtifact(exe);
        blocked.addArgs(&.{ "test", "--zig-lib-dir" });
        blocked.addDirectoryArg(stub_lib.root_source_file.?.dirname());
        blocked.addFileArg(inputs.add("blocked.zig", "test { @import(\"dep.zig\").wide(1); }"));
        blocked.expectExitCode(1);
        blocked.expectStdErrMatch("/blocked.zig:1:32: error[type-mismatch]: expected type '[2]u128', found 'comptime_int'\n");
        fast_step.dependOn(&blocked.step);

        const suite = inputs.add("suite.zig",
            \\const lib = @import("lib.zig");
            \\const expect = @import("std").testing.expect;
            \\const mem = @import("std").mem;
            \\const Io = @import("std").Io;
            \\fn submit(messages: []Io.net.IncomingMessage, parts: []const []const u8) !usize {
            \\    var slots: [2]Io.Operation.Storage = undefined;
            \\    var batch = Io.Batch.init(&slots);
            \\    const i = batch.add(.{ .net_write = .{ .socket_handle = 3, .data = parts } });
            \\    batch.addAt(1, .{ .net_receive = .{ .socket_handle = 4, .message_buffer = messages, .data_buffer = &.{}, .flags = .{} } });
            \\    const op = slots[i].submission.operation.net_write;
            \\    const count = op.data[0].len * 10 + op.data[1].len;
            \\    if (slots[1].submission.operation.net_receive.message_buffer.len != 3) return error.Wrong;
            \\    // Complete the first submission without a socket or a scheduler.
            \\    batch.submitted.head = slots[i].submission.node.next;
            \\    slots[i] = .{ .completion = .{ .node = .{ .next = .none }, .result = .{ .net_write = count } } };
            \\    batch.completed.head = .fromIndex(i);
            \\    batch.completed.tail = .fromIndex(i);
            \\    const got = batch.next().?;
            \\    return try got.result.net_write;
            \\}
            \\fn checkView(bytes: []u8, alias: []const u8, n: usize, k: usize) void {
            \\    const view = bytes[1..1+n];
            \\    mem.reverse(u8, view);
            \\    for (0..n) |i| {
            \\        if (alias[1+i] != n-i) unreachable;
            \\    }
            \\    mem.rotate(u8, view, k);
            \\    for (0..n) |i| {
            \\        if (alias[1+i] != n-(i+k)%n) unreachable;
            \\    }
            \\    if (alias[0] != 99 or alias[1+n] != 1+n) unreachable;
            \\}
            \\fn checkLeb(comptime n: usize, x: @Int(.unsigned, n * 7)) !void {
            \\    var bytes: [n]u8 = undefined;
            \\    @import("std").leb.writeUnsignedFixed(n, &bytes, x);
            \\    var decoded: u64 = 0;
            \\    var i: usize = n;
            \\    while (i != 0) {
            \\        i -= 1;
            \\        try expect((bytes[i] >= 128) == (i + 1 < n));
            \\        decoded = decoded * 128 + bytes[i] % 128;
            \\    }
            \\    try expect(decoded == x);
            \\}
            \\fn checkSpan(name: ?[*:0]const u16, addr: usize, len: usize) !void {
            \\    const span = mem.sliceTo(name, 0) orelse return expect(addr == 0);
            \\    if (@TypeOf(span) != [:0]const u16) return error.Wrong;
            \\    try expect(@intFromPtr(span.ptr) == addr);
            \\    try expect(span.len == len);
            \\    try expect(span[span.len] == 0);
            \\    const prefix = mem.sliceTo(name, 513) orelse return error.Wrong;
            \\    if (@TypeOf(prefix) != []const u16) return error.Wrong;
            \\    if (len == 0) return expect(prefix.len == 0);
            \\    try expect(prefix.len == 1 and prefix[0] == 7 and span[1] == 513);
            \\}
            \\fn next(x: u8) u8 { return x + 1; }
            \\const Kind = enum { a, b, c };
            \\const Item = struct { kind: Kind, n: usize };
            \\const Map = @import("std").enums.EnumMap(Kind, Item);
            \\fn Rows(comptime T: type) type {
            \\    return struct {
            \\        items: []T,
            \\        fn set(self: *@This(), row: T) void { self.items[1] = row; }
            \\    };
            \\}
            \\test "selected pass" {
            \\    var map = Map{};
            \\    map.put(.c, .{ .kind = .b, .n = 42 });
            \\    var iter = map.iterator();
            \\    const entry = iter.next().?;
            \\    try expect(entry.key == .c and entry.value.n == 42);
            \\    var row: [3][]const u8 = undefined;
            \\    const cells: [][]const u8 = &row;
            \\    @memset(cells, "abc");
            \\    var storage: [2][]const []const u8 = undefined;
            \\    var rows: Rows([]const []const u8) = .{ .items = &storage };
            \\    rows.set(&row);
            \\    try expect(mem.absorbSentinel(rows.items)[1][2][1] == 'b');
            \\    const auxv = @import("std").os.linux.elf_aux_maybe orelse return error.MissingAuxv;
            \\    const aux_words: [*]const usize = @ptrCast(auxv);
            \\    var pos: usize = 0;
            \\    while (aux_words[pos] != 6) : (pos += 2) {
            \\        if (aux_words[pos] == 0) return error.MissingPageSize;
            \\    }
            \\    try expect(aux_words[pos + 1] == 4096); // Linux x86_64 AT_PAGESZ
            \\    comptime {
            \\        var bytes = [_]u8{99, 1, 2, 3, 4, 5, 6};
            \\        checkView(&bytes, &bytes, 0, 0);
            \\        checkView(&bytes, &bytes, 1, 1);
            \\        checkView(&bytes, &bytes, 5, 2);
            \\    }
            \\    if (!@import("std").testing.backend_can_print) return error.Wrong;
            \\    if (!@import("std").meta.hasUniqueRepresentation(u8)) return error.Wrong;
            \\    if (@import("std").meta.hasUniqueRepresentation(bool)) return error.Wrong;
            \\    const bytes = [_]u8{ 0xb6, 0x19, 0xa3, 0x52 };
            \\    try expect(mem.readPackedInt(i12, &bytes, 5, .little) == -1843);
            \\    try expect(mem.readPackedInt(i12, &bytes, 5, .big) == -742);
            \\    try checkLeb(1, 127);
            \\    try checkLeb(3, 0);
            \\    try checkLeb(3, 624485);
            \\    try checkLeb(9, 0x7fff_ffff_ffff_ffff);
            \\    var words = [4:0]u16{ 7, 513, 0, 99 };
            \\    var empty = [0:0]u16{};
            \\    try checkSpan(null, 0, 0);
            \\    try checkSpan(&words, @intFromPtr(&words), 2);
            \\    try checkSpan(&empty, @intFromPtr(&empty), 0);
            \\    var messages: [3]Io.net.IncomingMessage = undefined;
            \\    const parts = [_][]const u8{ "four", "hi" };
            \\    if (try submit(&messages, &parts) != 42) return error.Wrong;
            \\    const x = lib.leaf();
            \\    if (x != 40) return error.Wrong;
            \\    try expect(next(x) == 41);
            \\}
            \\test "other" { @compileError("filtered"); }
            \\test "selected fail" {
            \\    try expect(lib.leaf() == 41);
            \\    if (next(255) == 0) return error.SkipZigTest;
            \\}
            \\test { return error.SkipZigTest; }
            \\test "selected streams" {
            \\    _ = @import("linux.zig").write(1, "\x01\x00\x02hello", 8);
            \\    _ = @import("linux.zig").write(2, "detail\n", 7);
            \\}
        );
        const check = b.addRunArtifact(exe);
        check.step.dependOn(&first.step);
        check.addArgs(&.{ "test", "--test-filter", "selected", "--zig-lib-dir", zig_lib_dir });
        check.addFileArg(suite);
        check.expectExitCode(1);
        check.expectStdOutEqual("\x01\x00\x02hello");
        check.expectStdErrMatch("1/4 suite.test.selected pass...OK\n2/4 suite.test.selected fail...FAIL (TestUnexpectedResult)\n");
        check.expectStdErrMatch("3/4 suite.test_0...SKIP\n4/4 suite.test.selected streams...detail\nOK\n2 passed; 1 skipped; 1 failed.\n");
        fast_step.dependOn(&check.step);

        // The run smoke test already compiles std.os.linux. Keep the syscall
        // two calls below the test so the runner must detect indirect I/O.
        _ = inputs.add("linux.zig",
            \\pub fn write(fd: i32, buf: [*]const u8, len: usize) usize {
            \\    return writeBytes(@as(u32, @bitCast(fd)), @intFromPtr(buf), len);
            \\}
            \\fn writeBytes(fd: usize, ptr: usize, len: usize) usize {
            \\    return asm volatile ("syscall"
            \\        : [ret] "={rax}" (-> u64),
            \\        : [nr] "{rax}" (1), [fd] "{rdi}" (fd),
            \\          [ptr] "{rsi}" (ptr), [len] "{rdx}" (len),
            \\        : .{ .rcx = true, .r11 = true, .memory = true });
            \\}
        );
    }
    const generator = b.addExecutable(.{ .name = "program-cases", .root_module = b.createModule(.{
        .root_source_file = b.path("src/program_cases.zig"),
        .target = b.graph.host,
        .optimize = .debug,
    }) });
    const suite = b.addRunArtifact(generator).addOutputDirectoryArg2("programs", .{}).path(b, "suite.zig");
    const oracle = b.addRunArtifact(b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = suite,
        .target = b.graph.host,
        .optimize = .debug,
    }) }));
    const sweep = b.addRunArtifact(exe);
    sweep.addArgs(&.{ "test", "-mcpu", "baseline" });
    if (b.option([]const u8, "case", "Run only the generated programs whose name contains this")) |name| sweep.addArgs(&.{ "--test-filter", name });
    sweep.addFileArg(suite);
    sweep.expectExitCode(0);
    sweep.step.dependOn(&oracle.step);
    b.step("test-generated", "Check 15,408 generated Zig programs with upstream, then with bs").dependOn(&sweep.step);
    // What only another program can judge: a loader, an unwinder, upstream's
    // linker, an aarch64 CPU, the build runner.
    const link_step = b.step("test-link", "Programs that other linkers, loaders and CPUs take: aarch64-linux, musl, C++");
    addLinkTests(b, exe, link_step, &first.step);
    const build_step = b.step("test-build", "Check `bs build` end to end on test/build/hello");
    addBuildTest(b, exe, build_step);
    const tools_step = b.step("test-tools", "Compile and run upstream's build runner and translate-c with bs");
    addToolTests(b, exe, tools_step);
    const test_step = b.step("test", "Run bs's tests");
    for ([_]*std.Build.Step{ unit_step, fast_step, link_step, build_step }) |part| test_step.dependOn(part);
    unit_step.dependOn(addTests(b, test_mod, "unit tests"));
    const upstream_step = b.step("test-upstream", "Run the run tests with upstream zig, the oracle");
    addUpstreamTests(b, exe, upstream_step);
    addStdDiagTest(b, exe, fast_step, &first.step);
    const lint_step = b.step("test-lint", "ziglint's rules as compile errors: test/lint (needs -Dlint)");
    if (lint) addLintTests(b, exe, lint_step, upstream_step) else lint_step.dependOn(&b.addFail("bs enforces no lint without -Dlint").step);
    if (b.graph.host.result.os.tag == .macos) addMacOsTests(b, exe, b.step("test-macos", "Build, run and edit programs for aarch64-macos"));

    // Always ReleaseFast: a Debug build of bs says nothing about its speed.
    const bench_link = b.addExecutable(.{ .name = "bench-link", .root_module = b.createModule(.{
        .root_source_file = b.path("src/bench_link.zig"),
        .target = target,
        .optimize = .fast,
    }) });
    const bench_intern = b.addExecutable(.{ .name = "bench-intern", .root_module = b.createModule(.{
        .root_source_file = b.path("src/bench_intern.zig"),
        .target = target,
        .optimize = .fast,
    }) });
    b.step("bench-intern", "Measure InternPool get() throughput on a Sema-like key mix").dependOn(&b.addRunArtifact(bench_intern).step);
    const bench_cache = b.addExecutable(.{ .name = "bench-cache", .root_module = b.createModule(.{
        .root_source_file = b.path("src/bench_cache.zig"),
        .target = target,
        .optimize = .fast,
    }) });
    b.step("bench-cache", "Measure cache storage: manifest, pack, relink from the pack, global store").dependOn(&b.addRunArtifact(bench_cache).step);
    const bench_link_run = b.addRunArtifact(bench_link);
    bench_link_run.addPassthruArgs();
    b.step("bench-link", "Measure link throughput on ~100k synthetic atoms (args: elf (default) or macho)").dependOn(&bench_link_run.step);

    // bs itself, ReleaseFast, generating every function of a build 10
    // more times after analysis (`BS_BENCH_CODEGEN`).
    const bench_bs_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = .fast,
    });
    bench_bs_mod.addOptions("build_options", options);
    bench_bs_mod.addAnonymousImport("docs_wasm", .{ .root_source_file = docs_wasm });
    bench_bs_mod.addAnonymousImport("build_web_wasm", .{ .root_source_file = build_web_wasm });
    bench_bs_mod.addImport("rt_code", rt_code);
    bench_bs_mod.addImport("ziglint", ziglint(b, target, .fast));
    bench_bs_mod.addImport("skills", skills_mod);
    const bench_bs = b.addExecutable(.{ .name = "bs", .root_module = bench_bs_mod });
    bench_bs.stack_size = exe.stack_size;
    const bench_codegen_run = b.addRunArtifact(bench_bs);
    bench_codegen_run.setEnvironmentVariable("BS_BENCH_CODEGEN", "10");
    bench_codegen_run.addArg("build-exe");
    bench_codegen_run.addFileArg(b.path("bench/workloads/hello/hello.zig"));
    bench_codegen_run.addArg("-fno-emit-bin");
    bench_codegen_run.has_side_effects = true;
    b.step("bench-codegen", "Measure the backend per stage, per IR instruction, on the hello workload (others: BS_BENCH_CODEGEN=n bs build-exe ...)").dependOn(&bench_codegen_run.step);

    // Reject a release request before building any prerequisites, including
    // when a focused step is requested directly.
    if (optimize != .debug) {
        const fail = b.addFail("Tests require Debug. Omit -Doptimize or use -Doptimize=debug.");
        for (b.top_level_steps.values()) |top| {
            const name = top.step.name;
            if (!std.mem.startsWith(u8, name, "test")) continue;
            top.step.dependencies.clearRetainingCapacity();
            top.step.dependOn(&fail.step);
        }
    }
}

/// The ziglint command, whose `main` is `bs lint`.
fn ziglint(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) *std.Build.Module {
    // It asks git for its version otherwise, which would answer with bs's.
    const dep = b.dependency("ziglint", .{ .target = target, .optimize = optimize, .version = @as([]const u8, "0.13.2") });
    return dep.artifact("ziglint").root_module;
}

/// The agent skills that `bs new` writes into a project, from
/// baskingspot/skills: `files`, each a path and its text.
fn skills(b: *std.Build) *std.Build.Module {
    const dep = b.dependency("skills", .{});
    const files = b.addWriteFiles();
    var root: std.Io.Writer.Allocating = .init(b.allocator);
    root.writer.writeAll("pub const files = [_]struct { []const u8, []const u8 }{\n") catch @panic("OOM");
    for ([_][]const u8{
        "design-for-verification/SKILL.md",
        "zig-017/SKILL.md",
        "zig-017/references/linux-raw-layer.md",
        "zig-017/references/style.md",
        "zig-017/references/zig-0.17-changes.md",
        "zig-017/references/zig-0.17.md",
    }) |path| {
        _ = files.addCopyFile(dep.path(b.pathJoin(&.{ "skills", path })), path);
        root.writer.print("    .{{ \"{s}\", @embedFile(\"{s}\") }},\n", .{ path, path }) catch @panic("OOM");
    }
    root.writer.writeAll("};\n") catch @panic("OOM");
    return b.createModule(.{ .root_source_file = files.add("skills.zig", root.written()) });
}

/// Runs a module's tests, on Linux several at once (test/runner.zig).
fn addTests(b: *std.Build, module: *std.Build.Module, name: []const u8) *std.Build.Step {
    const parallel = module.resolved_target.?.result.os.tag == .linux and module.link_libc != true;
    const run = b.addRunArtifact(b.addTest(.{
        .root_module = module,
        .test_runner = if (parallel) .{ .path = b.path("test/runner.zig"), .mode = .simple } else null,
    }));
    run.setName(b.fmt("run {s}", .{name}));
    if (parallel) run.expectExitCode(0);
    return &run.step;
}

/// What needs a linker, a loader, an unwinder or a CPU that is not bs's
/// or this host's. Everything else about links is in `addPrograms`'
/// executables and src/compile_tests.
fn addLinkTests(b: *std.Build, bs: *std.Build.Step.Compile, step: *std.Build.Step, first: *std.Build.Step) void {
    const host = b.graph.host.result;
    if (host.cpu.arch != .x86_64 or host.os.tag != .linux) return;
    const zig = upstreamZig(b);
    addPrograms(b, bs, step, first, .aarch64);
    // Upstream's linker takes bs's objects: a -fPIC archive in a PIE, whose
    // panic's trace reads the object's debug info.
    for ([_][]const u8{ "x86_64-linux", "aarch64-linux-gnu" }) |target| {
        const x86 = target[0] == 'x';
        const runner = if (x86) &.{} else aarch64LinuxGlibcRunner(b) orelse continue;
        const lib = b.addRunArtifact(bs);
        lib.step.dependOn(first);
        lib.addArgs(&.{ "build-lib", "-fPIC", "-target", target });
        // Its trace finds the program's segments through libc.
        if (!x86) lib.addArg("-lc");
        lib.addFileArg(b.path("test/obj/lib.zig"));
        // Its own linker for x86_64, and LLD for aarch64.
        const pie = b.addSystemCommand(if (x86) &.{ zig, "build-exe", "-fPIE", "-target", target } else &.{ zig, "cc", "-fPIE", "-pie", "-target", target });
        pie.addFileArg(b.path(if (x86) "test/obj/main.zig" else "test/obj/pie_main.c"));
        pie.addFileArg(lib.addOutputFileArg2("liblib.a", .{ .prefix = "-femit-bin=" }));
        const bin = pie.addOutputFileArg2("main", .{ .prefix = if (x86) "-femit-bin=" else "-o" });
        for ([_]bool{ false, true }) |panic| {
            const run = std.Build.Step.Run.create(b, b.fmt("run upstream's PIE of bs's library ({s}{s})", .{ target, if (panic) ", panic" else "" }));
            run.addArgs(runner);
            run.addFileArg(bin);
            if (panic) run.addArg("panic");
            run.addCheck(if (panic) .{ .expect_stderr_match = " in bs_overflow (lib.zig)\n    return x + 250;\n" } else .{ .expect_stdout_exact = "20 7 41\n" });
            run.addCheck(.{ .expect_term = if (panic) .{ .signal = .ABRT } else .{ .exited = 0 } });
            step.dependOn(&run.step);
        }
    }
    // An object merged from Zig, C and C++ with repeated COMDAT groups
    // (link/elf_merge.zig): exceptions unwind through upstream's link of it.
    const merge = b.addRunArtifact(bs);
    merge.step.dependOn(first);
    merge.setEnvironmentVariable("BS_ZIG", zig);
    merge.addArg("build-obj");
    for ([_][]const u8{ "merge_lib.zig", "merge.c" }) |file| merge.addFileArg(b.path(b.fmt("test/link_input/{s}", .{file})));
    for ([_][]const u8{ "merge1", "merge2" }) |stem| {
        const cxx = b.addSystemCommand(&.{ zig, "c++", "-c" });
        cxx.addFileArg(b.path(b.fmt("test/link_input/{s}.cpp", .{stem})));
        merge.addFileArg(cxx.addOutputFileArg2(b.fmt("{s}.o", .{stem}), .{ .prefix = "-o" }));
    }
    const merged = b.addSystemCommand(&.{ zig, "c++" });
    merged.addFileArg(merge.addOutputFileArg2("merged.o", .{ .prefix = "-femit-bin=" }));
    const run_merged = std.Build.Step.Run.create(b, "run upstream's link of bs's merged object");
    run_merged.addFileArg(merged.addOutputFileArg2("main", .{ .prefix = "-o" }));
    run_merged.addCheck(.{ .expect_stdout_exact = "caught neg\n10 8 1 4\n" });
    step.dependOn(&run_merged.step);
    // glibc's loader finds each export of a version script under its node.
    const versioned = b.addRunArtifact(bs);
    versioned.step.dependOn(first);
    versioned.setEnvironmentVariable("BS_ZIG", zig);
    versioned.addArgs(&.{ "build-lib", "-dynamic", "-lc", "-target", "x86_64-linux-gnu", "--name", "so_version", "--version-script" });
    for ([_][]const u8{ "map", "zig", "c" }) |ext| versioned.addFileArg(b.path(b.fmt("test/link_input/so_version.{s}", .{ext})));
    const version_main = b.addSystemCommand(&.{ zig, "build-exe", "-lc" });
    version_main.addFileArg(b.path("test/link_input/so_version_main.zig"));
    const run_versioned = std.Build.Step.Run.create(b, "run so_version_main (dlvsym in bs's shared library)");
    run_versioned.addFileArg(version_main.addOutputFileArg2("main", .{ .prefix = "-femit-bin=" }));
    run_versioned.addFileArg(versioned.addOutputFileArg2("libso_version.so", .{ .prefix = "-femit-bin=" }));
    run_versioned.addCheck(.{ .expect_stderr_exact = "ver_old@VER_1.0 1\nver_new@VER_1.1 2\nver_new@VER_1.0 none\nver_c_one@VER_1.0 3\nver_two@VER_1.0 5\nver_two@VER_1.1 6\nver_hidden none\nc_local_fn none\nc_local_ptr none\n" });
    step.dependOn(&run_versioned.step);
    // musl, libc++, libc++abi and libunwind built from the lib directory,
    // linked statically: exceptions, RTTI, constructors and thread_local.
    for ([_][]const u8{ "x86_64-linux-musl", "aarch64-linux-musl" }) |target| {
        const runner = if (target[0] == 'x') &.{} else aarch64LinuxRunner(b) orelse continue;
        const cxx = b.addRunArtifact(bs);
        cxx.step.dependOn(first);
        cxx.setEnvironmentVariable("BS_ZIG", zig);
        cxx.addArgs(&.{ "build-exe", "-lc++", "-target", target });
        for ([_][]const u8{ "cxx_main.zig", "cxx.cpp" }) |file| cxx.addFileArg(b.path(b.fmt("test/link_input/{s}", .{file})));
        const run = std.Build.Step.Run.create(b, b.fmt("run C++ for {s}", .{target}));
        run.addArgs(runner);
        run.addFileArg(cxx.addOutputFileArg2("main", .{ .prefix = "-femit-bin=" }));
        run.addCheck(.{ .expect_stdout_exact = "caught: boom at depth 4\ntype: 7Derived\nctor 42, tls tls42!, sum 6\n" });
        run.addCheck(.{ .expect_stderr_exact = "result 151, link_libcpp true\n" });
        step.dependOn(&run.step);
    }
    // An executable of C only: bs's start code calls its main, and its weak
    // references are imports that a preloaded library defines.
    const weak = b.addRunArtifact(bs);
    weak.step.dependOn(first);
    weak.setEnvironmentVariable("BS_ZIG", zig);
    weak.addArgs(&.{ "build-exe", "-lc", "-target", "x86_64-linux-gnu" });
    weak.addFileArg(b.path("test/link_input/weak_main.c"));
    const preload = b.addSystemCommand(&.{ zig, "cc", "-shared", "-fPIC" });
    preload.addFileArg(b.path("test/link_input/weak_def.c"));
    const run_weak = b.addSystemCommand(&.{ "sh", "-c", "\"$2\" && LD_PRELOAD=\"$1\" exec \"$2\"", "sh" });
    run_weak.setName("run weak_main, then with weak_def preloaded");
    run_weak.addFileArg(preload.addOutputFileArg2("libweak_def.so", .{ .prefix = "-o" }));
    run_weak.addFileArg(weak.addOutputFileArg2("weak_main", .{ .prefix = "-femit-bin=" }));
    run_weak.addCheck(.{ .expect_stdout_exact = "fn=-1 data=-1 ptr=0\nfn=42 data=7 ptr=0\n" });
    step.dependOn(&run_weak.step);
    // An executable of a C object alone, whose undefined behavior checks
    // call the runtime that the link brings, and whose constructor the start
    // code runs, as glibc before 2.34 needs.
    const checked = b.addSystemCommand(&.{ zig, "cc", "-c", "-DOLD_START", "-target", "x86_64-linux-gnu.2.31" });
    checked.addFileArg(b.path("test/link_input/cmain.c"));
    const objects = b.addRunArtifact(bs);
    objects.step.dependOn(first);
    objects.addArgs(&.{ "build-exe", "-lc", "-target", "x86_64-linux-gnu.2.31" });
    objects.addFileArg(checked.addOutputFileArg2("cmain.o", .{ .prefix = "-o" }));
    const run_objects = std.Build.Step.Run.create(b, "run bs's link of a C object alone");
    run_objects.addFileArg(objects.addOutputFileArg2("cmain", .{ .prefix = "-femit-bin=" }));
    run_objects.addArg("5");
    run_objects.addCheck(.{ .expect_stdout_exact = "argc=2 q=478165905515354922\n" });
    run_objects.addCheck(.{ .expect_term = .{ .exited = 7 } });
    step.dependOn(&run_objects.step);
}

/// `bs build` with bs as the build runner's compiler, which compiles the
/// runner first: test/build/check.sh.
fn addBuildTest(b: *std.Build, bs: *std.Build.Step.Compile, step: *std.Build.Step) void {
    const host = b.graph.host.result;
    if (host.cpu.arch != .x86_64 or host.os.tag != .linux) return;
    const run = b.addSystemCommand(&.{"sh"});
    run.setName("bs build test/build/hello");
    run.addFileArg(b.path("test/build/check.sh"));
    run.addArtifactArg2(bs, .{});
    run.addDirectoryArg2(b.path("test/build/hello"), .{});
    _ = run.addOutputDirectoryArg2("work", .{});
    // The runner hashes a directory argument's path, not its files.
    run.has_side_effects = true;
    run.addCheck(.{ .expect_term = .{ .exited = 0 } });
    step.dependOn(&run.step);
}

/// Upstream's programs that bs compiles for itself, which take a Debug bs
/// 15 s: CI runs this, and test/build/check.sh and src/translate_c.zig check
/// what bs does with them.
fn addToolTests(b: *std.Build, bs: *std.Build.Step.Compile, step: *std.Build.Step) void {
    const runner = b.addRunArtifact(bs);
    runner.setName("bs build --help");
    runner.setCwd(b.path("test/build/hello"));
    runner.addArgs(&.{ "build", "--help", "--cache-dir" });
    _ = runner.addOutputDirectoryArg2("cache", .{});
    runner.addFileInput(b.path("test/build/hello/build.zig"));
    runner.addCheck(.{ .expect_stdout_match = "Run hello's tests" });
    step.dependOn(&runner.step);
    const translate = b.addRunArtifact(bs);
    translate.addArgs(&.{ "translate-c", "-lc", "-target", "x86_64-linux-musl" });
    translate.addFileArg(b.path("test/link_input/translate_libc.h"));
    translate.addCheck(.{ .expect_stdout_match = "pub extern fn bundled() c_int;" });
    translate.addCheck(.{ .expect_stdout_match = "generic-musl/features.h" });
    step.dependOn(&translate.step);
}

/// On an Apple Silicon Mac: test/run's programs, C and Objective-C, the
/// SDK's headers, and Mach-O outputs through the cache.
fn addMacOsTests(b: *std.Build, bs: *std.Build.Step.Compile, step: *std.Build.Step) void {
    addRunTests(b, bs, step, .bs_macos);
    // An executable of C only: Clang's function
    // sanitizer puts a prefix before `main` in its section, so the
    // entry point is inside the section's atom.
    const c_exe = b.addRunArtifact(bs);
    c_exe.setName("bs build-exe -lc with only C sources on aarch64-macos");
    c_exe.addArgs(&.{ "build-exe", "-lc" });
    c_exe.addFileArg(b.path("test/link_input/cmain.c"));
    c_exe.setEnvironmentVariable("BS_ZIG", upstreamZig(b));
    const c_run = std.Build.Step.Run.create(b, "run bs -lc build of only C sources on aarch64-macos");
    c_run.addFileArg(c_exe.addOutputFileArg2("cmain", .{ .prefix = "-femit-bin=" }));
    c_run.addArg("5");
    c_run.addCheck(.{ .expect_stdout_exact = "argc=2 q=478165905515354922\n" });
    c_run.addCheck(.{ .expect_term = .{ .exited = 7 } });
    step.dependOn(&c_run.step);
    // Objective-C sources: one without the runtime, and a class that
    // sends messages through libobjc and Foundation, whose sections
    // the Mach-O linker places for the runtime.
    for ([_][]const u8{ "objc.m", "objc_class.m" }) |src| {
        const objc_exe = b.addRunArtifact(bs);
        objc_exe.setName(b.fmt("bs build-exe -lc with {s} on aarch64-macos", .{src}));
        objc_exe.addArgs(&.{ "build-exe", "-lc", "-lobjc", "-framework", "Foundation" });
        objc_exe.addFileArg(b.path("test/link_input/objc_main.zig"));
        objc_exe.addFileArg(b.path(b.fmt("test/link_input/{s}", .{src})));
        objc_exe.setEnvironmentVariable("BS_ZIG", upstreamZig(b));
        const objc_run = std.Build.Step.Run.create(b, b.fmt("run bs -lc build of {s} on aarch64-macos", .{src}));
        objc_run.addFileArg(objc_exe.addOutputFileArg2("main", .{ .prefix = "-femit-bin=" }));
        objc_run.addCheck(.{ .expect_term = .{ .exited = 3 } });
        step.dependOn(&objc_run.step);
    }
    // libc's headers are the SDK's, frameworks included (`xcrun
    // --show-sdk-path`); the lib directory has no frameworks.
    const tc_sdk = b.addRunArtifact(bs);
    tc_sdk.setName("bs translate-c takes libc's headers and frameworks from the macOS SDK");
    tc_sdk.addArg("translate-c");
    tc_sdk.addFileArg(b.path("test/link_input/tc_sdk/s.h"));
    tc_sdk.addCheck(.{ .expect_stdout_match = "pub const CFAllocatorRef = ?*const struct___CFAllocator;" });
    step.dependOn(&tc_sdk.step);
    for ([_][]const u8{ "obj", "link_input" }) |dir| {
        const cache = b.addSystemCommand(&.{"sh"});
        cache.setName(b.fmt("test/{s}/macos_cache.sh", .{dir}));
        cache.addFileArg(b.path(b.fmt("test/{s}/macos_cache.sh", .{dir})));
        cache.addArtifactArg2(bs, .{});
        if (std.mem.eql(u8, dir, "link_input")) {
            cache.addArg(upstreamZig(b));
            cache.addDirectoryArg2(b.path("test/link_input"), .{});
        }
        _ = cache.addOutputDirectoryArg2("work", .{});
        cache.has_side_effects = true;
        cache.addCheck(.{ .expect_term = .{ .exited = 0 } });
        step.dependOn(&cache.step);
    }
}

/// Runs test/run's programs for bs's target, and those of test/link_input
/// and test/obj with a `link` header, which names their C, assembly and Zig
/// objects, from one executable per CPU model (test/programs/programs.zig).
fn addPrograms(b: *std.Build, bs: *std.Build.Step.Compile, step: *std.Build.Step, first: *std.Build.Step, set: Programs) void {
    const runner = if (set == .aarch64) aarch64LinuxGlibcRunner(b) orelse return else &.{};
    const io = b.graph.io;
    const files = b.addWriteFiles();
    for ([_][]const u8{ "programs/programs.zig", "programs/stdio.zig", "run/rt.zig", "run/zon/data.zon", "run/zon/fl.zon", "run/zon/list.zon", "run/zon/packed.zon" }) |file| _ = files.addCopyFile(b.path(b.fmt("test/{s}", .{file})), b.fmt("run/{s}", .{std.mem.cutPrefix(u8, file, "programs/") orelse file["run/".len..]}));
    const compile = b.addRunArtifact(bs);
    compile.setName(b.fmt("bs build-exe {t} programs", .{set}));
    compile.step.dependOn(first);
    // It compiles glibc's crt1.o and libc_nonshared.a.
    if (set != .static) compile.setEnvironmentVariable("BS_ZIG", upstreamZig(b));
    // Nothing builds it again but after an edit of a program.
    compile.setEnvironmentVariable("BS_CACHE", "off");
    // Many of the programs panic on purpose.
    compile.setEnvironmentVariable("BS_FAILS", "off");
    compile.addArg("build-exe");
    compile.addArgs(switch (set) {
        .static => &.{ "-mcpu", "baseline" },
        // The features that `needs_cpu`'s programs name.
        .glibc => &.{ "-lc", "-target", "x86_64-linux-gnu", "-mcpu=x86_64_v3+pclmul+lzcnt+movbe+prfchw+rdrnd+rdseed+clflushopt+rdpid+sha" },
        .aarch64 => &.{ "-lc", "-target", "aarch64-linux-gnu" },
    });
    var paths: std.ArrayList([]const u8) = .empty;
    var linked: std.StringHashMapUnmanaged(void) = .empty;
    for ([_][]const u8{ "run", "link_input", "obj" }) |dir_name| {
        const dir_path = b.fmt("test/{s}", .{dir_name});
        b.dependOnDirectoryContents(b.path(dir_path));
        var dir = b.root.openDir(io, dir_path, .{ .iterate = true }) catch |err| std.debug.panic("unable to open {s}: {t}", .{ dir_path, err });
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch |err| std.debug.panic("unable to list {s}: {t}", .{ dir_path, err })) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".zig")) continue;
            // test/run's are at the root, where their types' names expect them.
            const path = if (std.mem.eql(u8, dir_name, "run")) b.graph.dupeString(entry.name) else b.fmt("{s}/{s}", .{ dir_name, entry.name });
            const test_path = b.fmt("{s}/{s}", .{ dir_path, entry.name });
            b.dependOnFileContents(b.path(test_path));
            const source = dir.readFileAlloc(io, entry.name, b.allocator, .limited(1 << 20)) catch |err| std.debug.panic("unable to read {s}: {t}", .{ test_path, err });
            if (!inPrograms(entry.name, source, set)) continue;
            // Its own memcpy would make bs build every program here again.
            if (std.mem.eql(u8, entry.name, "memcpy_own.zig")) continue;
            if (headerLine(source, "link")) |inputs| {
                var input_it = std.mem.splitScalar(u8, inputs, ' ');
                while (input_it.next()) |input| {
                    const input_path = b.fmt("{s}/{s}", .{ dir_path, input });
                    const new = linked.fetchPut(b.allocator, input_path, {}) catch @panic("OOM") == null;
                    if (new) addLinked(b, bs, compile, input_path, first, set == .aarch64);
                }
            }
            // A program's own `_start` is called, and is not the image's.
            var text = source;
            for ([_][2][]const u8{ .{ "pub export fn _start", "pub fn _start" }, .{ ".name = \"_start\"", ".name = \"start\"" }, .{ "call %[main:P]", if (set == .aarch64) "bl %[main]" else "call %[main:P]" } }) |edit| {
                text = std.mem.replaceOwned(u8, b.allocator, text, edit[0], edit[1]) catch @panic("OOM");
            }
            _ = files.add(b.fmt("run/{s}", .{path}), text);
            paths.append(b.allocator, path) catch @panic("OOM");
        }
    }
    std.mem.sort([]const u8, paths.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    var list: std.Io.Writer.Allocating = .init(b.allocator);
    list.writer.writeAll("pub const programs = .{\n") catch @panic("OOM");
    for (paths.items) |path| list.writer.print("    .{{ \"{0s}\", @embedFile(\"{0s}\"), @import(\"{0s}\") }},\n", .{path}) catch @panic("OOM");
    list.writer.writeAll("};\n") catch @panic("OOM");
    _ = files.add("run/list.zig", list.written());
    compile.addFileArg(files.getDirectory().path(b, "run/programs.zig"));
    const run = std.Build.Step.Run.create(b, b.fmt("run {t} programs", .{set}));
    run.addArgs(runner);
    run.addFileArg(compile.addOutputFileArg2("programs", .{ .prefix = "-femit-bin=" }));
    run.expectExitCode(0);
    step.dependOn(&run.step);
}

/// Programs for a CPU past x86-64-v2, which `addPrograms` compiles with the
/// glibc programs.
const needs_cpu = [_][]const u8{ "asm_x86_insns.zig", "mcpu_avx.zig" };

/// The executables that `addPrograms` makes: of the programs without libc, of
/// those with glibc, and of those for aarch64-linux, with glibc under qemu.
const Programs = enum { static, glibc, aarch64 };

/// Whether `addPrograms` runs a program in the executable `set`:
/// src/compile_tests checks edits and programs with flags.
fn inPrograms(file: []const u8, source: []const u8, set: Programs) bool {
    if (headerLine(source, "exit") == null and headerLine(source, "signal") == null) return false;
    const libc = headerLine(source, "libc") != null;
    const targets = headerLine(source, "targets");
    if (headerLine(source, "flags") != null) return false;
    // Those that link C for glibc are for both CPUs, and those that link
    // nothing without it.
    if (set == .aarch64) return !editInMemory(source) and if (targets) |t| std.mem.find(u8, t, "aarch64-linux") != null else libc == (headerLine(source, "link") != null);
    for (needs_cpu) |f| if (std.mem.eql(u8, file, f)) return set == .glibc;
    if (libc != (set == .glibc)) return false;
    // compile_tests/edits.zig builds these from their earlier version.
    if (editInMemory(source)) return false;
    return !(targets != null and std.mem.find(u8, targets.?, "x86_64-linux") == null);
}

/// The programs that src/compile_tests compiles each on its own, for
/// their flags or their own memcpy, and those it compiles on one thread and
/// on four.
const compiled_alone = [_][]const u8{ "inline_trace.zig", "memcpy_own.zig", "no_error_trace.zig", "shuffle_same_operand.zig", "strip.zig" };
const thread_checked = [_][]const u8{ "errors.zig", "std_patterns.zig" };

/// The value of a program's `//! key: value` header line.
fn headerLine(source: []const u8, key: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        const text = std.mem.cutPrefix(u8, line, "//! ") orelse return null;
        const rest = std.mem.cutPrefix(u8, text, key) orelse continue;
        if (std.mem.startsWith(u8, rest, ": ")) return rest[2..];
    }
    return null;
}

/// Links an object of the source at `path`: Zig's compiled by bs, the others
/// by upstream's Clang (a1.c and a2.c, whose functions call each other, into
/// archives).
fn addLinked(b: *std.Build, bs: *std.Build.Step.Compile, compile: *std.Build.Step.Run, path: []const u8, first: *std.Build.Step, aarch64: bool) void {
    const name = std.Io.Dir.path.basename(path);
    if (std.mem.endsWith(u8, name, ".zig")) {
        const object = b.addRunArtifact(bs);
        object.step.dependOn(first);
        object.addArg("build-obj");
        object.addFileArg(b.path(path));
        addProgramInputs(b, object, path);
        compile.addFileArg(object.addOutputFileArg2(b.fmt("{s}.o", .{name}), .{ .prefix = "-femit-bin=" }));
        return;
    }
    if (std.mem.endsWith(u8, name, ".so")) return addSharedLibrary(b, bs, compile, name["lib".len .. name.len - ".so".len], first, aarch64);
    if (std.mem.eql(u8, name, "so_tls_user.c")) {
        // One object for each TLS model.
        const descriptors: []const []const u8 = if (aarch64) &.{"-DSUFFIX=_desc"} else &.{ "-mtls-dialect=gnu2", "-DSUFFIX=_desc" };
        for ([_][]const []const u8{ &.{"-DSUFFIX=_gd"}, descriptors, &.{ "-ftls-model=initial-exec", "-DSUFFIX=_ie" } }, [_][]const u8{ "gd", "desc", "ie" }) |flags, suffix| {
            compile.addFileArg(ccObject(b, name, suffix, aarch64, std.mem.concat(b.allocator, []const u8, &.{ &.{"-fPIC"}, flags }) catch @panic("OOM")));
        }
        return;
    }
    const object = ccObject(b, name, "", aarch64, if (std.mem.eql(u8, name, "lib.c"))
        &.{"-fcommon"}
    else if (std.mem.eql(u8, name, "tlsdesc.c"))
        &.{ "-fPIC", "-mtls-dialect=gnu2" }
    else if (std.mem.startsWith(u8, name, "tls"))
        &.{"-fPIC"}
    else if (std.mem.eql(u8, name, "libc.c") or std.mem.eql(u8, name, "ifunc.c") or std.mem.eql(u8, name, "needed_ref.c"))
        &.{"-fPIC"}
    else if (std.mem.eql(u8, name, "copy.c") or std.mem.eql(u8, name, "shared_user.c"))
        // Another module's data without the GOT, which the executable must
        // copy. Clang compiles so only for musl.
        if (aarch64) &.{ "-target", "aarch64-linux-musl", "-fno-PIC", "-mtls-size=32" } else &.{ "-target", "x86_64-linux-musl", "-fno-PIC" }
    else if (std.mem.eql(u8, name, "asm_cpp.S"))
        &.{"-DASM_EXTRA=100"}
    else if (std.mem.eql(u8, name, "trace.c"))
        &.{"-fstack-protector-all"}
    else if (std.mem.eql(u8, name, "rt.c"))
        &.{"-Wno-atomic-alignment"}
    else
        &.{});
    if (std.mem.eql(u8, name, "a1.c") or std.mem.eql(u8, name, "a2.c")) {
        compile.addFileArg(ccArchive(b, object, b.fmt("lib{s}.a", .{name[0..2]})));
    } else compile.addFileArg(object);
    // Objects that share names, and the last again, byte for byte.
    if (std.mem.eql(u8, name, "rules.S")) for ([_][]const u8{ "2", "3", "4" }) |suffix| compile.addFileArg(ccObject(b, name, suffix, aarch64, &.{if (suffix[0] == '2') "-DSECOND" else "-DSAME"}));
    // Constructors of two objects, which the link orders by priority.
    if (std.mem.eql(u8, name, "ctor.c")) compile.addFileArg(ccObject(b, name, "2", aarch64, &.{"-DSECOND"}));
}

/// Links the shared library `lib<name>.so`, which the program finds through
/// its DT_RUNPATH. bs links bsinputs, of Zig and C sources, an object and
/// an archive, whose thread-locals have the general-dynamic,
/// local-dynamic and descriptor models; upstream's Clang links the others,
/// without libc, whose stubs it would take 20 s to build.
fn addSharedLibrary(b: *std.Build, bs: *std.Build.Step.Compile, compile: *std.Build.Step.Run, name: []const u8, first: *std.Build.Step, aarch64: bool) void {
    const target = if (aarch64) "aarch64-linux-gnu" else "x86_64-linux-gnu";
    const lib = if (std.mem.eql(u8, name, "bsinputs")) lib: {
        const lib = b.addRunArtifact(bs);
        lib.setName("bs build-lib -dynamic");
        lib.step.dependOn(first);
        lib.setEnvironmentVariable("BS_ZIG", upstreamZig(b));
        lib.addArgs(&.{ "build-lib", "-dynamic", "-lc", "-target", target, "--name", name });
        for ([_][]const u8{ "so_lib.zig", "merge.c", "so_interpose.c", "so_hidref.c", "so_libc.c" }) |source| lib.addFileArg(b.path(b.fmt("test/link_input/{s}", .{source})));
        lib.addFileArg(ccObject(b, "tls.c", "so", aarch64, &.{"-fPIC"}));
        lib.addFileArg(ccArchive(b, if (aarch64) ccObject(b, "so_desc.c", "", aarch64, &.{"-fPIC"}) else ccObject(b, "so_desc_gcc.s", "", aarch64, &.{}), "libdesc.a"));
        break :lib lib;
    } else lib: {
        const lib = b.addSystemCommand(&.{ upstreamZig(b), "cc", "-target", target, "-shared", "-fPIC", "-nostdlib", "-fno-sanitize=undefined", b.fmt("-Wl,-soname,lib{s}.so", .{name}) });
        const d = std.mem.eql(u8, name, "needed_d");
        if (d) lib.addArg("-DNEEDED_D");
        const source = if (d) "needed_c" else if (std.mem.eql(u8, name, "sotls")) "so_tls" else name;
        if (std.mem.eql(u8, name, "shared")) lib.addPrefixedFileArg("-Wl,--version-script=", b.path("test/link_input/shared.map"));
        lib.addFileArg(b.path(b.fmt("test/link_input/{s}.c", .{source})));
        break :lib lib;
    };
    const file = lib.addOutputFileArg2(b.fmt("lib{s}.so", .{name}), .{ .prefix = if (std.mem.eql(u8, name, "bsinputs")) "-femit-bin=" else "-o" });
    compile.addFileArg(file);
    compile.addArg("-rpath");
    compile.addDirectoryArg2(file.dirname(), .{});
}

fn ccArchive(b: *std.Build, object: std.Build.LazyPath, name: []const u8) std.Build.LazyPath {
    const ar = b.addSystemCommand(&.{ upstreamZig(b), "ar", "rcs" });
    const archive = ar.addOutputFileArg2(name, .{});
    ar.addFileArg(object);
    return archive;
}

/// test/link_input's `source` compiled by upstream's Clang, without UBSan,
/// whose runtime takes longer to compile than a program. `suffix` tells apart
/// the objects of one source.
fn ccObject(b: *std.Build, source: []const u8, suffix: []const u8, aarch64: bool, flags: []const []const u8) std.Build.LazyPath {
    const cc = b.addSystemCommand(&.{ upstreamZig(b), "cc", "-target", if (aarch64) "aarch64-linux-gnu" else "x86_64-linux-gnu", "-fno-sanitize=undefined", "-c" });
    cc.addArgs(flags);
    cc.addFileArg(b.path(b.fmt("test/link_input/{s}", .{source})));
    if (std.mem.eql(u8, source, "asm_cpp.S")) cc.addFileInput(b.path("test/link_input/asm.h"));
    return cc.addOutputFileArg2(b.fmt("{s}{s}.o", .{ source, suffix }), .{ .prefix = "-o" });
}

/// The files of the lib directory that bs's tests compile small programs
/// with (src/compile_tests/stub_lib/root.zig), and those it takes from the real one.
fn stubLib(b: *std.Build, zig_lib_dir: []const u8) *std.Build.Module {
    const files = b.addWriteFiles();
    for ([_][]const u8{ "root.zig", "std/std.zig", "compiler/test_runner.zig", "compiler_rt.zig", "compiler_rt/floor_ceil.zig", "compiler_rt/fmod.zig", "compiler_rt/memcpy.zig", "compiler_rt/memmove.zig", "compiler_rt/ssp.zig", "compiler_rt/trunc.zig" }) |path| _ = files.addCopyFile(b.path(b.fmt("src/compile_tests/stub_lib/{s}", .{path})), path);
    for ([_][]const u8{ "std/lang.zig", "std/debug/no_panic.zig" }) |path| _ = files.addCopyFile(.{ .cwd_relative = b.pathJoin(&.{ zig_lib_dir, path }) }, path);
    _ = files.add("real_dir", zig_lib_dir);
    // std/lang/assembly.zig has every architecture's clobbers, which would
    // take longer to parse than a program to compile. Those of bs's targets
    // come first.
    const clobbers = std.Io.Dir.cwd().readFileAlloc(b.graph.io, b.pathJoin(&.{ zig_lib_dir, "std", "lang", "assembly.zig" }), b.allocator, .limited(1 << 20)) catch |err| std.debug.panic("unable to read std/lang/assembly.zig: {t}", .{err});
    const others = std.mem.find(u8, clobbers, "    .arm, .armeb, ").?;
    _ = files.add("std/lang/assembly.zig", b.fmt("{s}}};\n", .{clobbers[0..others]}));
    return b.createModule(.{ .root_source_file = files.getDirectory().path(b, "root.zig") });
}

/// What src/compile_tests compiles: test/diag's programs, but those for
/// aarch64 and those whose errors come from the real std.
fn compileCases(b: *std.Build) *std.Build.Module {
    const io = b.graph.io;
    const files = b.addWriteFiles();
    var root: std.Io.Writer.Allocating = .init(b.allocator);
    const w = &root.writer;
    b.dependOnDirectoryContents(b.path("test/diag"));
    var dir = b.root.openDir(io, "test/diag", .{ .iterate = true }) catch |err| std.debug.panic("unable to open test/diag: {t}", .{err});
    defer dir.close(io);
    w.writeAll("pub const diag = [_][2][]const u8{\n") catch @panic("OOM");
    var it = dir.iterate();
    while (it.next(io) catch |err| std.debug.panic("unable to list test/diag: {t}", .{err})) |entry| {
        if (entry.kind != .file) continue;
        const path = b.fmt("test/diag/{s}", .{entry.name});
        b.dependOnFileContents(b.path(path));
        const source = dir.readFileAlloc(io, entry.name, b.allocator, .limited(1 << 20)) catch |err| std.debug.panic("unable to read {s}: {t}", .{ path, err });
        if (std.mem.endsWith(u8, entry.name, ".zig") and !diagInMemory(source)) continue;
        _ = files.addCopyFile(b.path(path), b.fmt("diag/{s}", .{entry.name}));
        w.print("    .{{ \"{s}\", @embedFile(\"diag/{s}\") }},\n", .{ entry.name, entry.name }) catch @panic("OOM");
    }
    for ([_][]const u8{ "module_overlap/foo.zig", "module_overlap/other.zig" }) |path| {
        _ = files.addCopyFile(b.path(b.fmt("test/diag/{s}", .{path})), b.fmt("diag/{s}", .{path}));
        w.print("    .{{ \"{s}\", @embedFile(\"diag/{s}\") }},\n", .{ path, path }) catch @panic("OOM");
    }
    w.writeAll("};\n") catch @panic("OOM");
    // test/run's programs with an earlier version (`addRunTests`), but those
    // that edit std or link libc.
    b.dependOnDirectoryContents(b.path("test/run"));
    var run_dir = b.root.openDir(io, "test/run", .{ .iterate = true }) catch |err| std.debug.panic("unable to open test/run: {t}", .{err});
    defer run_dir.close(io);
    w.writeAll("pub const edits = [_][2][]const u8{\n") catch @panic("OOM");
    it = run_dir.iterate();
    while (it.next(io) catch |err| std.debug.panic("unable to list test/run: {t}", .{err})) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".zig")) continue;
        const path = b.fmt("test/run/{s}", .{entry.name});
        b.dependOnFileContents(b.path(path));
        const source = run_dir.readFileAlloc(io, entry.name, b.allocator, .limited(1 << 20)) catch |err| std.debug.panic("unable to read {s}: {t}", .{ path, err });
        if (!editInMemory(source)) continue;
        _ = files.addCopyFile(b.path(path), b.fmt("run/{s}", .{entry.name}));
        w.print("    .{{ \"{s}\", @embedFile(\"run/{s}\") }},\n", .{ entry.name, entry.name }) catch @panic("OOM");
    }
    w.writeAll("};\npub const runs = struct {\n") catch @panic("OOM");
    for (compiled_alone ++ thread_checked) |name| {
        _ = files.addCopyFile(b.path(b.fmt("test/run/{s}", .{name})), b.fmt("run/{s}", .{name}));
        w.print("    pub const {s} = @embedFile(\"run/{s}\");\n", .{ name[0 .. name.len - ".zig".len], name }) catch @panic("OOM");
    }
    _ = files.addCopyFile(b.path("test/run/inline_trace/dep.zig"), "run/inline_trace/dep.zig");
    w.writeAll("    pub const inline_trace_dep = @embedFile(\"run/inline_trace/dep.zig\");\n};\npub const rt = @embedFile(\"run/rt.zig\");\n") catch @panic("OOM");
    const objects = [_]struct { []const u8, std.Build.LazyPath }{
        .{ "comdat1", ccObject(b, "comdat1.s", "", false, &.{}) },
        .{ "comdat2", ccObject(b, "comdat2.s", "", false, &.{}) },
        .{ "undef1", ccObject(b, "undef.c", "1", false, &.{"-DUNDEF=undef1"}) },
        .{ "undef2", ccObject(b, "undef.c", "2", false, &.{"-DUNDEF=undef2"}) },
        .{ "ifunc", ccObject(b, "ifunc.c", "", false, &.{"-DNO_CLONES"}) },
        .{ "weak_ref", ccObject(b, "weak_ref.c", "", false, &.{}) },
        .{ "a2", ccArchive(b, ccObject(b, "a2.c", "", false, &.{}), "liba2.a") },
        .{ "optional", ccObject(b, "weak_order.c", "_optional", false, &.{"-DOPTIONAL"}) },
        .{ "optional_aarch64", ccObject(b, "weak_order.c", "_optional_aarch64", true, &.{"-DOPTIONAL"}) },
        .{ "required", ccObject(b, "weak_order.c", "_required", false, &.{"-DREQUIRED"}) },
        .{ "weak_def", ccObject(b, "weak_order.c", "_weak", false, &.{"-DWEAK"}) },
        .{ "strong_def", ccObject(b, "weak_order.c", "_strong", false, &.{"-DSTRONG"}) },
        .{ "hooks", hooks: {
            const ar = b.addSystemCommand(&.{ upstreamZig(b), "ar", "rcs" });
            const archive = ar.addOutputFileArg2("libhooks.a", .{});
            for ([_][]const u8{ "WEAK", "STRONG" }) |define| ar.addFileArg(ccObject(b, "weak_order.c", define, false, &.{b.fmt("-D{s}", .{define})}));
            break :hooks archive;
        } },
        .{ "shared", sharedObject(b, "") },
        .{ "shared_code", sharedObject(b, "-DCODE") },
        .{ "shared_gone", sharedObject(b, "-DGONE") },
        .{ "edit", ccObject(b, "edit.c", "", false, &.{}) },
        .{ "edit_code", ccObject(b, "edit.c", "_code", false, &.{"-DCODE"}) },
        .{ "edit_moved", ccObject(b, "edit.c", "_moved", false, &.{ "-DCODE", "-DMOVED" }) },
        .{ "edit_helper", ccObject(b, "edit.c", "_helper", false, &.{ "-DCODE", "-DMOVED", "-DHELPER" }) },
    };
    for (objects) |object| {
        const path = b.fmt("objects/{s}", .{object[0]});
        _ = files.addCopyFile(object[1], path);
        w.print("pub const {s} = @embedFile(\"{s}\");\n", .{ object[0], path }) catch @panic("OOM");
    }
    _ = files.addCopyFile(b.path("test/run/rt.zig"), "run/rt.zig");
    _ = files.addCopyFile(b.path("test/obj/lib.zig"), "obj/lib.zig");
    w.writeAll("pub const obj_lib = @embedFile(\"obj/lib.zig\");\npub const aarch64_runner: ?[]const []const u8 = ") catch @panic("OOM");
    if (aarch64LinuxRunner(b)) |runner| {
        w.writeAll("&.{") catch @panic("OOM");
        for (runner) |arg| w.print(" \"{f}\",", .{std.zig.fmtString(arg)}) catch @panic("OOM");
        w.writeAll(" };\n") catch @panic("OOM");
    } else w.writeAll("null;\n") catch @panic("OOM");
    return b.createModule(.{ .root_source_file = files.add("cases.zig", root.written()) });
}

/// A version of the shared library that src/compile_tests/edits.zig changes.
fn sharedObject(b: *std.Build, define: []const u8) std.Build.LazyPath {
    const cc = b.addSystemCommand(&.{ upstreamZig(b), "cc", "-target", "x86_64-linux-gnu", "-shared", "-fPIC", "-nostdlib", "-fno-sanitize=undefined" });
    if (define.len != 0) cc.addArg(define);
    cc.addFileArg(b.path("test/link_input/edit_shared.c"));
    return cc.addOutputFileArg2("libshared.so", .{ .prefix = "-o" });
}

/// Whether src/compile_tests checks a test/diag program: bs compiles
/// for its target, and its errors need nothing of std but the start code.
fn diagInMemory(source: []const u8) bool {
    return std.mem.endsWith(u8, source, "\n") and
        std.mem.find(u8, source, "@import(\"std\")") == null;
}

/// Whether src/compile_tests checks a test/run program's edits.
fn editInMemory(source: []const u8) bool {
    return (std.mem.find(u8, source, "//! rebuild-") != null or std.mem.find(u8, source, "//! donor-") != null) and
        std.mem.find(u8, source, "//! libc: true") == null and
        std.mem.find(u8, source, "std.Io") == null;
}

/// Each `test/run/*.zig` program (other than the shared `rt.zig`) starts
/// with `//!` header lines giving its expected behavior:
///
///   //! exit: <code>            exit status
///   //! stdout: "<zig string>"  exact standard output
///   //! signal: <SIG>           killed by this signal instead
///   //! stderr: "<zig string>"  exact standard error
///   //! stderr-contains: "<zig string>"
///                               standard error contains this (repeatable;
///                               for output with addresses, such as stack
///                               traces)
///   //! rebuild-without: "<zig string>"
///                               bs first builds the program with the
///                               first occurrence of this text after the
///                               headers removed (repeatable: each text;
///                               `rebuild-replace: "<this>" "<earlier>"`
///                               replaces it instead), then as it is,
///                               then without again, then as it is,
///                               without, and as it is, then once more with
///                               nothing changed, all in the same place
///                               reusing its cache, and checks the last
///                               build. The first two edit builds compare
///                               themselves with full builds
///                               (`BS_CACHE_VERIFY`, `BS_CACHE_CHECK`),
///                               whose manifest then replaces theirs; the
///                               next three chain on the edit builds' own
///                               log, and only the last of them compares
///                               itself with a full build.
///   //! donor-without: "<zig string>"
///                               bs first builds the program without this
///                               text in another directory, then this one
///                               with an empty local cache and the same
///                               global cache, which replays the first as
///                               a donor; checks that it did, then builds
///                               it in full with the same error codes
///                               (`BS_CACHE_VERIFY=full`), which compares
///                               the nodes, and compares the outputs
///   //! donor-here-without: "<zig string>"
///                               the same, with the donor built at this
///                               program's path, so that the replay loads
///                               the functions in the root file too
///   //! flags: <arguments>      extra arguments for both compilers,
///                               separated by spaces (such as
///                               `-fno-error-tracing`); not with the rebuild
///                               and donor headers. With `-M` modules
///                               (paths from the repository root) they
///                               replace the program's path, which one of
///                               them names
///   //! upstream-stderr: "<zig string>"
///                               what the program writes to stderr when
///                               upstream builds it for x86_64-linux, for
///                               a program that checks something bs does
///                               better than upstream (frame sizes)
///   //! upstream-llvm: true     upstream builds the program with LLVM,
///                               for a program its self-hosted backend
///                               miscompiles or whose container-level
///                               assembly it drops
///   //! targets: <target> ...   the targets the program is for (default
///                               x86_64-linux, and in `addPrograms`
///                               aarch64-linux too). aarch64-linux needs qemu's
///                               user-mode emulator (`qemu-aarch64-static`
///                               or `qemu-aarch64` on PATH) on another
///                               host; aarch64-macos, a Mac
///
///   //! frames: <function>:<line>:<column> ...
///                               the frames of its own file in its trace
///                               (`addPrograms` only)
///
/// bs compiles them together, one executable per target and libc
/// (`addPrograms`), and those with an earlier version or flags in
/// src/compile_tests. `test-upstream` builds each with upstream zig, the
/// oracle, and `test-macos` each with bs.
/// A run test's `//! flags:` and its source: the path, unless the flags
/// give `-M` modules, whose files become inputs instead.
fn addFlags(b: *std.Build, r: *std.Build.Step.Run, flags: []const u8, src_path: []const u8) void {
    var modules = false;
    var it = std.mem.tokenizeScalar(u8, flags, ' ');
    while (it.next()) |f| {
        r.addArg(f);
        if (!std.mem.startsWith(u8, f, "-M")) continue;
        modules = true;
        r.addFileInput(b.path(f[std.mem.findScalar(u8, f, '=').? + 1 ..]));
    }
    if (!modules) r.addFileArg(b.path(src_path));
}

/// How this host runs aarch64-linux executables: natively (no prefix),
/// under qemu, or not at all (null). qemu emulates a Cortex-A53, an
/// ARMv8.0 core like the target's generic baseline, so newer instructions
/// (LSE atomics, FEAT_FP16) trap.
fn aarch64LinuxRunner(b: *std.Build) ?[]const []const u8 {
    const host = b.graph.host.result;
    if (host.cpu.arch == .aarch64 and host.os.tag == .linux) return &.{};
    if (host.os.tag != .linux) return null;
    const qemu = b.findProgram(.{ .names = &.{ "qemu-aarch64-static", "qemu-aarch64" } }) orelse return null;
    return b.allocator.dupe([]const u8, &.{ qemu, "-cpu", "cortex-a53" }) catch @panic("OOM");
}

/// `aarch64LinuxRunner` for executables linking glibc: under qemu, with
/// the aarch64 glibc that .agents/setup installs (libc6-arm64-cross) as
/// the emulator's sysroot; null when that is missing too.
fn aarch64LinuxGlibcRunner(b: *std.Build) ?[]const []const u8 {
    const runner = aarch64LinuxRunner(b) orelse return null;
    if (runner.len == 0) return runner;
    const sysroot = "/usr/aarch64-linux-gnu";
    std.Io.Dir.cwd().access(b.graph.io, sysroot ++ "/lib/ld-linux-aarch64.so.1", .{}) catch return null;
    return std.mem.concat(b.allocator, []const u8, &.{ runner, &.{ "-L", sysroot } }) catch @panic("OOM");
}

/// Who builds test/run's programs one by one: upstream zig, the oracle, for
/// x86_64-linux and aarch64-linux, or bs for aarch64-macos, on such a host.
/// `addPrograms` has bs's Linux builds.
const Builder = enum { upstream, bs_macos };

fn addRunTests(b: *std.Build, bs: *std.Build.Step.Compile, step: *std.Build.Step, builder: Builder) void {
    const io = b.graph.io;
    // The headers are read here, while configuring.
    b.dependOnDirectoryContents(b.path("test/run"));
    var dir = b.root.openDir(io, "test/run", .{ .iterate = true }) catch |err|
        std.debug.panic("unable to open test/run: {t}", .{err});
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch |err| std.debug.panic("unable to list test/run: {t}", .{err})) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".zig") or std.mem.eql(u8, entry.name, "rt.zig")) continue;
        names.append(b.allocator, b.graph.dupeString(entry.name)) catch @panic("OOM");
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);

    for (names.items) |file| {
        const name = file[0 .. file.len - ".zig".len];
        const src_path = b.fmt("test/run/{s}", .{file});
        // The directory dependency covers only its entries' names.
        b.dependOnFileContents(b.path(src_path));
        const source = dir.readFileAlloc(io, file, b.allocator, .limited(1 << 20)) catch |err|
            std.debug.panic("unable to read {s}: {t}", .{ src_path, err });
        if (headerLine(source, "exit") == null and headerLine(source, "signal") == null) std.debug.panic("{s}: missing '//! exit:' or '//! signal:' header", .{src_path});
        const libc = headerLine(source, "libc") != null;
        const targets = headerLine(source, "targets") orelse "x86_64-linux";
        for ([_][]const u8{ "x86_64-linux", "aarch64-linux", "aarch64-macos" }) |target| {
            if (std.mem.find(u8, targets, target) == null or (builder == .bs_macos) != std.mem.eql(u8, target, "aarch64-macos")) continue;
            const x86 = std.mem.eql(u8, target, "x86_64-linux");
            const runner: []const []const u8 = if (x86 or builder == .bs_macos) &.{} else (if (libc) aarch64LinuxGlibcRunner(b) else aarch64LinuxRunner(b)) orelse continue;
            const compile = if (builder == .upstream) b.addSystemCommand(&.{upstreamZig(b)}) else b.addRunArtifact(bs);
            compile.addArgs(&.{ "build-exe", "-target", if (libc and builder == .upstream) b.fmt("{s}-gnu", .{target}) else target });
            if (libc) compile.addArg("-lc");
            if (builder == .upstream and headerLine(source, "upstream-llvm") != null) compile.addArg("-fllvm") else if (builder == .upstream and x86) compile.addArgs(&.{ "-fno-llvm", "-fno-lld" });
            addFlags(b, compile, headerLine(source, "flags") orelse "", src_path);
            addProgramInputs(b, compile, src_path);
            const run = std.Build.Step.Run.create(b, b.fmt("run {s} ({s})", .{ name, target }));
            run.addArgs(runner);
            run.addFileArg(compile.addOutputFileArg2(name, .{ .prefix = "-femit-bin=" }));
            var lines = std.mem.splitScalar(u8, source, '\n');
            while (lines.next()) |line| {
                const key, const rest = std.mem.cutScalar(u8, std.mem.cutPrefix(u8, line, "//! ") orelse break, ':') orelse continue;
                const value = std.mem.trim(u8, rest, " ");
                if (std.mem.eql(u8, key, "exit")) {
                    run.addCheck(.{ .expect_term = .{ .exited = std.fmt.parseInt(u8, value, 10) catch std.debug.panic("{s}: bad exit code", .{src_path}) } });
                } else if (std.mem.eql(u8, key, "signal")) {
                    run.addCheck(.{ .expect_term = .{ .signal = std.meta.stringToEnum(std.posix.SIG, value) orelse std.debug.panic("{s}: bad signal", .{src_path}) } });
                } else if (std.mem.eql(u8, key, "stdout")) {
                    run.addCheck(.{ .expect_stdout_exact = parseString(b, value) });
                } else if (std.mem.eql(u8, key, "stderr") or std.mem.eql(u8, key, "upstream-stderr")) {
                    // Upstream's own text, where a program has one, is for x86_64.
                    const upstreams = builder == .upstream and x86 and headerLine(source, "upstream-stderr") != null;
                    if (upstreams == (key[0] == 'u')) run.addCheck(.{ .expect_stderr_exact = parseString(b, value) });
                } else if (std.mem.eql(u8, key, "stderr-contains")) {
                    const text = parseString(b, value);
                    // LLVM's traces name the root module where bs's and
                    // upstream's x86_64 backend's name the root file.
                    run.addCheck(.{ .expect_stderr_match = if (builder == .upstream and !x86)
                        std.mem.replaceOwned(u8, b.allocator, text, b.fmt("({s}.zig)", .{name}), b.fmt("({s})", .{name})) catch @panic("OOM")
                    else
                        text });
                }
            }
            step.dependOn(&run.step);
        }
    }
}

fn parseString(b: *std.Build, text: []const u8) []const u8 {
    return std.zig.string_literal.parseAlloc(b.allocator, text) catch std.debug.panic("bad string: {s}", .{text});
}

/// test/diag's programs whose errors come from the real std, analyzed
/// together, since each compile of it takes a Debug bs seconds: every line
/// each expects must be there, but the reference traces, which start at the
/// program that imports them all. src/compile_tests checks the others.
fn addStdDiagTest(b: *std.Build, bs: *std.Build.Step.Compile, step: *std.Build.Step, first: *std.Build.Step) void {
    const files = b.addWriteFiles();
    var root: std.Io.Writer.Allocating = .init(b.allocator);
    const run = b.addRunArtifact(bs);
    run.setName("bs's errors in uses of std");
    run.step.dependOn(first);
    run.setCwd(files.getDirectory());
    run.addArgs(&.{ "build-obj", "-target", "x86_64-linux", "-fno-emit-bin", "all.zig" });
    run.setEnvironmentVariable("BS_CACHE", "off");
    for (diagPrograms(b)) |file| {
        const source = readTestFile(b, b.fmt("test/diag/{s}", .{file}));
        if (diagInMemory(source)) continue;
        _ = files.addCopyFile(b.path(b.fmt("test/diag/{s}", .{file})), file);
        root.writer.print("comptime {{\n    _ = &@import(\"{s}\").main;\n}}\n", .{file}) catch @panic("OOM");
        const block = std.mem.findLast(u8, source, "\n// error\n").? + "\n// error\n".len;
        var lines = std.mem.splitScalar(u8, source[block..], '\n');
        while (lines.next()) |line| {
            const text = std.mem.cutPrefix(u8, line, "// ") orelse continue;
            const skip = for ([_][]const u8{ "args: ", "bs-only: ", "edit-from: ", "  ref: " }) |prefix| {
                if (std.mem.startsWith(u8, text, prefix)) break true;
            } else std.mem.endsWith(u8, text, " error") or std.mem.endsWith(u8, text, " errors");
            if (!skip) run.addCheck(.{ .expect_stderr_match = b.fmt("{s}\n", .{text}) });
        }
    }
    root.writer.writeAll("pub fn main() void {}\n") catch @panic("OOM");
    _ = files.add("all.zig", root.written());
    run.addCheck(.{ .expect_term = .{ .exited = 1 } });
    step.dependOn(&run.step);
}

fn diagPrograms(b: *std.Build) []const []const u8 {
    b.dependOnDirectoryContents(b.path("test/diag"));
    var dir = b.root.openDir(b.graph.io, "test/diag", .{ .iterate = true }) catch |err| std.debug.panic("unable to open test/diag: {t}", .{err});
    defer dir.close(b.graph.io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(b.graph.io) catch |err| std.debug.panic("unable to list test/diag: {t}", .{err})) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".zig")) names.append(b.allocator, b.graph.dupeString(entry.name)) catch @panic("OOM");
    }
    return names.items;
}

fn readTestFile(b: *std.Build, path: []const u8) []const u8 {
    b.dependOnFileContents(b.path(path));
    var dir = b.root.openDir(b.graph.io, std.Io.Dir.path.dirname(path).?, .{}) catch |err| std.debug.panic("unable to open the directory of {s}: {t}", .{ path, err });
    defer dir.close(b.graph.io);
    return dir.readFileAlloc(b.graph.io, std.Io.Dir.path.basename(path), b.allocator, .limited(1 << 20)) catch |err| std.debug.panic("unable to read {s}: {t}", .{ path, err });
}

/// Upstream zig, the oracle: it runs test/run's programs as their headers
/// say, and rejects test/diag's, but for the errors only bs gives.
fn addUpstreamTests(b: *std.Build, bs: *std.Build.Step.Compile, step: *std.Build.Step) void {
    addRunTests(b, bs, step, .upstream);
    for (diagPrograms(b)) |file| {
        const source = readTestFile(b, b.fmt("test/diag/{s}", .{file}));
        if (std.mem.find(u8, source, "\n// bs-only: ") != null) continue;
        const up = b.addSystemCommand(&.{ upstreamZig(b), "build-exe", "-fno-emit-bin" });
        up.setName(b.fmt("diag {s} (upstream rejects)", .{file}));
        if (std.mem.find(u8, source, "\n// args: -target ")) |at| {
            var args = std.mem.tokenizeAny(u8, source[at + "\n// args: ".len ..], " \n");
            up.addArgs(&.{ args.next().?, args.next().? });
        }
        up.addFileArg(b.path(b.fmt("test/diag/{s}", .{file})));
        up.addCheck(.{ .expect_stderr_match = "error: " });
        up.addCheck(.{ .expect_term = .{ .exited = 1 } });
        step.dependOn(&up.step);
    }
}

/// The ziglint rules as compile errors, with the `lint` section of a
/// project's `.bs.zon` (`src/lint/`). Each `test/lint/*.zig` file is a
/// case under test/lint/.bs.zon, and each directory one under its own,
/// with `main.zig` as its root file. The root file ends with a `// error`
/// block of bs's exact standard error, as a test/diag case's: `test` runs
/// `bs build-obj -fno-emit-bin` on it; `test-upstream` checks that
/// upstream zig, which reads no config, accepts it.
fn addLintTests(b: *std.Build, bs: *std.Build.Step.Compile, test_step: *std.Build.Step, upstream_step: *std.Build.Step) void {
    const io = b.graph.io;
    b.dependOnDirectoryContents(b.path("test/lint"));
    var dir = b.root.openDir(io, "test/lint", .{ .iterate = true }) catch |err|
        std.debug.panic("unable to open test/lint: {t}", .{err});
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch |err| std.debug.panic("unable to list test/lint: {t}", .{err})) |entry| {
        const case_dir, const file = switch (entry.kind) {
            .directory => .{ b.fmt("test/lint/{s}", .{entry.name}), "main.zig" },
            .file => if (std.mem.endsWith(u8, entry.name, ".zig")) .{ "test/lint", b.graph.dupeString(entry.name) } else continue,
            else => continue,
        };
        const src_path = b.fmt("{s}/{s}", .{ case_dir, file });
        const source = dir.readFileAlloc(io, src_path["test/lint/".len..], b.allocator, .limited(1 << 20)) catch |err|
            std.debug.panic("unable to read {s}: {t}", .{ src_path, err });
        const block = std.mem.findLast(u8, source, "\n// error\n") orelse
            std.debug.panic("{s}: missing '// error' block", .{src_path});
        var expected: std.ArrayList(u8) = .empty;
        var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, source[block + "\n// error\n".len ..], "\n"), '\n');
        while (lines.next()) |line| {
            if (!std.mem.startsWith(u8, line, "//")) std.debug.panic("{s}: non-comment line after '// error'", .{src_path});
            expected.appendSlice(b.allocator, if (line.len > 2) line[3..] else "") catch @panic("OOM");
            expected.append(b.allocator, '\n') catch @panic("OOM");
        }
        const name = if (entry.kind == .directory) entry.name else file;
        const run = b.addRunArtifact(bs);
        run.setName(b.fmt("lint {s}", .{name}));
        run.setCwd(b.path(case_dir));
        run.addArgs(&.{ "build-obj", "-target", "x86_64-linux", "-fno-emit-bin", file });
        // The file, what it imports and its lint config, read from its
        // directory.
        if (entry.kind == .directory) addDirectoryInputs(b, run, case_dir, true) else {
            run.addFileInput(b.path(src_path));
            run.addFileInput(b.path("test/lint/.bs.zon"));
        }
        run.setEnvironmentVariable("BS_CACHE", "off");
        run.addCheck(.{ .expect_stderr_exact = expected.items });
        run.addCheck(.{ .expect_term = .{ .exited = 1 } });
        test_step.dependOn(&run.step);

        const up = b.addSystemCommand(&.{ upstreamZig(b), "test", "-fno-emit-bin", file });
        up.setName(b.fmt("lint {s} (upstream accepts)", .{name}));
        up.setCwd(b.path(case_dir));
        up.expectExitCode(0);
        upstream_step.dependOn(&up.step);
    }

    // Lint is opt-in: a project without a config, or with a `.bs.zon`
    // that has no `lint` section, is not linted, and a `.ziglint.zon`,
    // which is ziglint's, turns nothing on. The cache: a build with lint
    // off that succeeded does not let a build a config turns lint on for
    // skip as unchanged, nor one config another's build, and turning lint
    // off builds again.
    const added = b.addSystemCommand(&.{
        "sh", "-c",
        \\set -e
        \\bs=$(realpath "$2")
        \\mkdir -p "$1"
        \\cd "$1"
        \\: > build.zig
        \\printf 'pub fn main() void {}\nfn Bad() void {}\ntest {\n    _ = &Bad;\n}\n' > main.zig
        \\c="--cache-dir l --global-cache-dir g -target x86_64-linux"
        \\"$bs" build-exe main.zig $c
        \\printf '.{}\n' > .bs.zon
        \\"$bs" build-exe main.zig $c
        \\printf '.{ .lint = .{} }\n' > .bs.zon
        \\if "$bs" build-exe main.zig $c 2>log; then echo "the build with lint on passed"; exit 1; fi
        \\grep -q "main.zig:2:4: error\[style, Z001\]: function 'Bad' should be camelCase" log || { cat log; exit 1; }
        \\if "$bs" build-exe main.zig $c 2>log; then echo "the build again passed"; exit 1; fi
        \\rm .bs.zon
        \\printf '.{}\n' > .ziglint.zon
        \\"$bs" build-exe main.zig $c
        \\rm .ziglint.zon
        \\printf '.{ .lint = .{ .rules = .{ .Z001 = .{ .enabled = false } } } }\n' > .bs.zon
        \\"$bs" build-exe main.zig $c
        \\printf '.{ .lint = .{} }\n' > .bs.zon
        \\if "$bs" build-exe main.zig $c 2>log; then echo "the build with Z001 on again passed"; exit 1; fi
        \\printf '.{ .lint = .{ .rules = .{ .Z001 = .{ .enabled = false } } } }\n' > .bs.zon
        \\"$bs" build-exe main.zig $c
        \\printf '.{ .lint = false }\n' > .bs.zon
        \\"$bs" build-exe main.zig $c
        \\# Z011 is Sema's: a unit recorded with lint off is analyzed again
        \\# once a config covers its file.
        \\printf 'const lib = @import("lib.zig");\npub fn main() void {\n    lib.thing();\n}\n' > main.zig
        \\printf '/// Deprecated: gone soon.\npub fn thing() void {}\n' > lib.zig
        \\"$bs" build-exe main.zig $c
        \\printf '.{ .lint = .{} }\n' > .bs.zon
        \\if "$bs" build-exe main.zig $c 2>log; then echo "the build with a config passed"; exit 1; fi
        \\grep -q "main.zig:3:9: error\[deprecated, Z011\]: 'thing' is deprecated: Deprecated: gone soon." log || { cat log; exit 1; }
        \\# And it reads doc comments, which no source hash covers:
        \\# deprecating a callee in another file fails the next edit build.
        \\printf '/// Does a thing.\npub fn thing() void {}\n' > lib.zig
        \\"$bs" build-exe main.zig $c
        \\printf '/// Deprecated: gone soon.\npub fn thing() void {}\n' > lib.zig
        \\if "$bs" build-exe main.zig $c 2>log; then echo "the build after deprecating passed"; exit 1; fi
        \\grep -q "main.zig:3:9: error\[deprecated, Z011\]: 'thing' is deprecated: Deprecated: gone soon." log || { cat log; exit 1; }
        \\printf '/// Does it again.\npub fn thing() void {}\n' > lib.zig
        \\"$bs" build-exe main.zig $c
        \\# Sema checks every rule it answers, and the report keeps those the
        \\# config turns on: a unit recorded with Z029 off is analyzed again
        \\# when it is turned on.
        \\printf 'fn take(v: u32) u32 {\n    return v;\n}\npub fn main() void {\n    _ = take(@as(u32, 1));\n}\n' > main.zig
        \\printf '.{ .lint = .{ .rules = .{ .Z029 = .{ .enabled = false } } } }\n' > .bs.zon
        \\"$bs" build-exe main.zig $c
        \\printf '.{ .lint = .{} }\n' > .bs.zon
        \\if "$bs" build-exe main.zig $c 2>log; then echo "the build with Z029 on passed"; exit 1; fi
        \\grep -q "main.zig:5:14: error\[style, Z029\]" log || { cat log; exit 1; }
        ,
        "sh",
    });
    added.setName("lint config added and removed (cache)");
    _ = added.addOutputDirectoryArg2("lint-cache", .{});
    added.addArtifactArg2(bs, .{});
    added.expectExitCode(0);
    test_step.dependOn(&added.step);
}

/// Declares what a test/run program reads besides its source as inputs
/// of `r`, a build of it: the files it imports or embeds by path, such as
/// rt.zig. A name without a file of its own is a module the flags give,
/// and a path built with `++` is left out.
fn addProgramInputs(b: *std.Build, r: *std.Build.Step.Run, src_path: []const u8) void {
    const io = b.graph.io;
    const dir = std.Io.Dir.path.dirname(src_path).?;
    var d = b.root.openDir(io, dir, .{}) catch |err| std.debug.panic("unable to open {s}: {t}", .{ dir, err });
    defer d.close(io);
    const source = d.readFileAlloc(io, std.Io.Dir.path.basename(src_path), b.allocator, .limited(1 << 20)) catch |err|
        std.debug.panic("unable to read {s}: {t}", .{ src_path, err });
    for ([_][]const u8{ "@import(\"", "@embedFile(\"" }) |needle| {
        var rest = source;
        while (std.mem.find(u8, rest, needle)) |at| {
            rest = rest[at + needle.len ..];
            const name = rest[0 .. std.mem.findScalar(u8, rest, '"') orelse continue];
            const path = b.pathJoin(&.{ dir, name });
            if (std.mem.eql(u8, path, src_path)) continue;
            const stat = b.root.statFile(io, path) catch continue;
            if (stat.kind == .file) r.addFileInput(b.path(path));
        }
    }
}

/// Declares the files under `sub_path` (in its subdirectories too when
/// `recursive`) as inputs of `run`, which reads them through a directory
/// argument or its working directory: the build runner hashes a
/// directory argument's path, not what is in it, so a step whose files
/// changed would otherwise pass from the cache.
fn addDirectoryInputs(b: *std.Build, run: *std.Build.Step.Run, sub_path: []const u8, recursive: bool) void {
    const io = b.graph.io;
    b.dependOnDirectoryContents(b.path(sub_path));
    var dir = b.root.openDir(io, sub_path, .{ .iterate = true }) catch |err|
        std.debug.panic("unable to open {s}: {t}", .{ sub_path, err });
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch |err| std.debug.panic("unable to list {s}: {t}", .{ sub_path, err })) |entry| {
        const path = b.fmt("{s}/{s}", .{ sub_path, entry.name });
        switch (entry.kind) {
            .file => run.addFileInput(b.path(path)),
            .directory => if (recursive) addDirectoryInputs(b, run, path, true),
            else => {},
        }
    }
}

/// Mach-O inputs for src/link/MachOInput.zig's and archive.zig's tests,
/// as upstream's Clang and llvm-ar write them for aarch64-macos: an object
/// and a Darwin archive of two more, as the imports `macho_input_main.o`
/// and `macho_input_lib.a`; and an ELF object for ElfInput.zig's.
fn addTestInputs(b: *std.Build, m: *std.Build.Module) void {
    const zig = upstreamZig(b);
    var objs: [3]std.Build.LazyPath = undefined;
    for ([_][]const u8{ "main", "member", "other" }, [_][]const u8{ "main.o", "macho_input_long_member_name.o", "other.o" }, &objs) |stem, out, *obj| {
        const cc = b.addSystemCommand(&.{ zig, "cc", "-target", "aarch64-macos", "-O2", "-c" });
        cc.addFileArg(b.path(b.fmt("test/link_input/macho_{s}.c", .{stem})));
        cc.addArg("-o");
        obj.* = cc.addOutputFileArg2(out, .{});
    }
    const ar = b.addSystemCommand(&.{ zig, "ar", "--format=darwin", "rcs" });
    const lib = ar.addOutputFileArg2("lib.a", .{});
    ar.addFileArg(objs[1]);
    ar.addFileArg(objs[2]);
    for ([_][]const u8{ "a", "b" }) |x| {
        const cc = b.addSystemCommand(&.{ zig, "cc", "-target", "aarch64-macos", "-c" });
        cc.addFileArg(b.path(b.fmt("test/link_input/macho_objc_{s}.m", .{x})));
        cc.addArg("-o");
        m.addAnonymousImport(b.fmt("macho_input_objc_{s}.o", .{x}), .{ .root_source_file = cc.addOutputFileArg2(b.fmt("objc_{s}.o", .{x}), .{}) });
    }
    for ([_][2][]const u8{ .{ "aarch64-macos", "macho_input_every.o" }, .{ "aarch64-linux", "elf_input_every_aarch64.o" } }) |x| {
        const cc = b.addSystemCommand(&.{ zig, "c++", "-target", x[0], "-g", "-fno-sanitize=undefined", "-c" });
        cc.addFileArg(b.path("test/link_input/every.cpp"));
        cc.addArg("-o");
        m.addAnonymousImport(x[1], .{ .root_source_file = cc.addOutputFileArg2("every.o", .{}) });
    }
    const every = b.addSystemCommand(&.{ zig, "cc", "-target", "x86_64-linux", "-g", "-c" });
    every.addFileArg(b.path("test/link_input/every.s"));
    every.addArg("-o");
    m.addAnonymousImport("elf_input_every.o", .{ .root_source_file = every.addOutputFileArg2("every.o", .{}) });
    m.addAnonymousImport("elf_input_shared.so", .{ .root_source_file = sharedObject(b, "") });
    m.addAnonymousImport("macho_input_main.o", .{ .root_source_file = objs[0] });
    m.addAnonymousImport("macho_input_lib.a", .{ .root_source_file = lib });
}

fn defaultZigLibDir(b: *std.Build) []const u8 {
    const io = b.graph.io;
    const zig = upstreamZig(b);
    const zig_exe = std.Io.Dir.cwd().realPathFileAlloc(io, zig, b.allocator) catch |err|
        std.debug.panic("unable to resolve zig executable path '{s}': {t}", .{ zig, err });
    return b.pathJoin(&.{ std.Io.Dir.path.dirname(zig_exe).?, "lib" });
}

/// Upstream zig builds the docs viewer and web client. Debug bs embeds
/// Debug builds; release binaries use upstream's modes for each viewer.
fn docsWasm(b: *std.Build, zig_lib_dir: []const u8, optimize: std.lang.Optimize) std.Build.LazyPath {
    const mode = if (optimize == .debug) "-ODebug" else "-OReleaseSmall";
    const cmd = b.addSystemCommand(&.{
        upstreamZig(b), "build-exe",
        "-target",      "wasm32-freestanding",
        "-mcpu",        "baseline+atomics+reference_types",
        mode,           "-fno-entry",
        "-rdynamic",    "--name",
        "main",         "--dep",
        "Walk",
    });
    cmd.addPrefixedFileArg("-Mroot=", .{ .cwd_relative = b.pathJoin(&.{ zig_lib_dir, "docs", "wasm", "main.zig" }) });
    cmd.addPrefixedFileArg("-MWalk=", .{ .cwd_relative = b.pathJoin(&.{ zig_lib_dir, "docs", "wasm", "Walk.zig" }) });
    return cmd.addOutputFileArg2("main.wasm", .{ .prefix = "-femit-bin=" });
}

/// Same CPU features and modules as `buildClientWasm` in
/// lib/compiler/Maker/WebServer.zig, but stripped.
fn buildWebWasm(b: *std.Build, zig_lib_dir: []const u8, optimize: std.lang.Optimize) std.Build.LazyPath {
    const mode = if (optimize == .debug) "-ODebug" else "-OReleaseFast";
    const cmd = b.addSystemCommand(&.{
        upstreamZig(b), "build-exe",
        "-target",      "wasm32-freestanding",
        "-mcpu",        "baseline+atomics+bulk_memory+multivalue+mutable_globals+nontrapping_fptoint+reference_types+sign_ext",
        mode,           "-fno-entry",
        "-rdynamic",    "-fsingle-threaded",
        // Without its DWARF: 0.4 MB in bs instead of 2.4 MB.
        "-fstrip",      "--name",
        "build-web",    "--dep",
        "Walk",         "--dep",
        "html_render",
    });
    cmd.addPrefixedFileArg("-Mroot=", .{ .cwd_relative = b.pathJoin(&.{ zig_lib_dir, "build-web", "main.zig" }) });
    cmd.addPrefixedFileArg("-MWalk=", .{ .cwd_relative = b.pathJoin(&.{ zig_lib_dir, "docs", "wasm", "Walk.zig" }) });
    cmd.addArgs(&.{ "--dep", "Walk" });
    cmd.addPrefixedFileArg("-Mhtml_render=", .{ .cwd_relative = b.pathJoin(&.{ zig_lib_dir, "docs", "wasm", "html_render.zig" }) });
    return cmd.addOutputFileArg2("build-web.wasm", .{ .prefix = "-femit-bin=" });
}

/// compiler_rt as upstream builds it for a program of any mode, and the names
/// and hashes of its sources (src/RtCode.zig). For any x86_64 CPU and
/// place in a program: no red zone, and nothing but relative addresses.
fn rtCode(b: *std.Build, zig_lib_dir: []const u8) *std.Build.Module {
    const cmd = b.addSystemCommand(&.{
        upstreamZig(b),        "build-obj",
        "-target",             "x86_64-linux",
        "-mcpu",               "x86_64",
        "-OReleaseFast",       "-fstrip",
        "-ffunction-sections", "-fdata-sections",
        "-fPIC",               "-fno-builtin",
        "-mno-red-zone",       "-fno-omit-frame-pointer",
        "-fno-stack-check",    "-fno-stack-protector",
        "-fno-unwind-tables",  "--name",
        "compiler_rt",
    });
    cmd.addFileArg(.{ .cwd_relative = b.pathJoin(&.{ zig_lib_dir, "compiler_rt.zig" }) });
    const files = b.addWriteFiles();
    _ = files.addCopyFile(cmd.addOutputFileArg2("compiler_rt.o", .{ .prefix = "-femit-bin=" }), "compiler_rt.o");

    const io = b.graph.io;
    var root: std.Io.Writer.Allocating = .init(b.allocator);
    const w = &root.writer;
    w.writeAll("pub const object = @embedFile(\"compiler_rt.o\");\npub const sources = [_]struct { []const u8, [16]u8 }{\n") catch @panic("OOM");
    var paths: std.ArrayList([]const u8) = .empty;
    paths.appendSlice(b.allocator, &.{ "compiler_rt.zig", "std/math.zig", "std/mem.zig", "std/simd.zig" }) catch @panic("OOM");
    for ([_][]const u8{ "compiler_rt", "std/math" }) |name| {
        var dir = std.Io.Dir.cwd().openDir(io, b.pathJoin(&.{ zig_lib_dir, name }), .{ .iterate = true }) catch |err| std.debug.panic("unable to open {s}: {t}", .{ name, err });
        defer dir.close(io);
        var it = dir.iterate();
        while (it.next(io) catch |err| std.debug.panic("unable to read {s}: {t}", .{ name, err })) |entry| {
            if (std.mem.endsWith(u8, entry.name, ".zig")) paths.append(b.allocator, b.pathJoin(&.{ name, entry.name })) catch @panic("OOM");
        }
    }
    std.mem.sortUnstable([]const u8, paths.items, {}, struct {
        fn lessThan(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lessThan);
    for (paths.items) |path| {
        const text = std.Io.Dir.cwd().readFileAlloc(io, b.pathJoin(&.{ zig_lib_dir, path }), b.allocator, .limited(1 << 28)) catch |err| std.debug.panic("unable to read {s}: {t}", .{ path, err });
        var digest: [16]u8 = undefined;
        std.crypto.hash.Blake3.hash(text, &digest, .{});
        w.print("    .{{ \"{s}\", .{any} }},\n", .{ path, digest }) catch @panic("OOM");
    }
    w.writeAll("};\n") catch @panic("OOM");
    return b.createModule(.{ .root_source_file = files.add("rt_code.zig", root.written()) });
}

fn upstreamZig(b: *std.Build) []const u8 {
    const io = b.graph.io;
    const zig_exe = b.graph.zig_exe;
    const real = std.Io.Dir.cwd().realPathFileAlloc(io, zig_exe, b.allocator) catch zig_exe;
    if (std.Io.Dir.cwd().access(io, b.pathJoin(&.{ std.Io.Dir.path.dirname(real) orelse ".", "lib", "std", "std.zig" }), .{})) |_| return zig_exe else |_| {}
    return b.findProgram(.{ .names = &.{"zig"} }) orelse std.debug.panic("'{s}' is not upstream zig, and no zig is on PATH", .{zig_exe});
}
