//! A std for the programs of bs's tests: `std.lang` is the real one, and
//! the start code and panic handlers are as small as they can be. The start
//! code has std's call chain, so that errors keep their reference traces.

const arch = @import("builtin").cpu.arch;
const root = @import("root");

pub const lang = @import("lang.zig");

const std = @This();

/// What a generated `builtin.zig` names.
// ast-grep-ignore: public-struct-field-default -- as in std
pub const Target = struct {
    cpu: Cpu,
    os: Os,
    abi: Abi = .none,
    ofmt: ObjectFormat = .elf,
    dynamic_linker: DynamicLinker = .none,

    // ast-grep-ignore: public-struct-field-default -- as in std
    pub const Cpu = struct {
        arch: Arch,
        model: *const Model = &x86.cpu.x86_64,
        features: u0 = 0,

        pub const Arch = enum {
            x86_16,
            x86,
            x86_64,
            aarch64,
            aarch64_be,

            pub fn endian(_: Arch) std.lang.Endian {
                return .little;
            }
        };
        pub const Model = struct { name: []const u8 };
    };
    pub const x86 = struct {
        pub const cpu = struct {
            pub const x86_64: Cpu.Model = .{ .name = "x86_64" };
            pub const x86_64_v2: Cpu.Model = .{ .name = "x86_64_v2" };
            pub const x86_64_v3: Cpu.Model = .{ .name = "x86_64_v3" };
            pub const x86_64_v4: Cpu.Model = .{ .name = "x86_64_v4" };
        };

        pub fn featureSet(_: anytype) u0 {
            return 0;
        }
    };
    pub const aarch64 = struct {
        pub const cpu = struct {
            pub const generic: Cpu.Model = .{ .name = "generic" };
            pub const neoverse_n1: Cpu.Model = .{ .name = "neoverse_n1" };
            pub const apple_m1: Cpu.Model = .{ .name = "apple_m1" };
        };

        pub const featureSet = x86.featureSet;
    };
    pub const Os = struct {
        tag: enum { linux, macos, windows, uefi },
        version_range: union { linux: struct { range: Range, glibc: Version, android: u32 }, semver: Range } = undefined,

        const Range = struct { min: Version, max: Version };
        const Version = struct { major: u32, minor: u32, patch: u32 };
    };
    pub const Abi = enum { none, gnu, musl };
    pub const ObjectFormat = enum { elf, macho };
    pub const DynamicLinker = struct {
        pub const none: DynamicLinker = .{};

        pub fn init(_: []const u8) DynamicLinker {
            return .{};
        }
    };

    pub fn cCallingConvention(_: Target) ?std.lang.CallingConvention {
        return .{ .x86_64_sysv = .{} };
    }
};

pub const debug = struct {
    pub const simple_panic = no_panic;
    // ziglint-ignore: Z028 -- as in std
    pub const no_panic = @import("debug/no_panic.zig");

    pub fn defaultPanic(_: []const u8, _: ?usize) noreturn {
        @trap();
    }

    pub fn assert(ok: bool) void {
        if (!ok) unreachable;
    }

    /// Integers, bools, enums, strings and vectors, whatever the braces hold.
    pub fn print(comptime fmt: []const u8, args: anytype) void {
        comptime var at: usize = 0;
        comptime var n: usize = 0;
        inline while (at < fmt.len) {
            comptime var end = at;
            inline while (end < fmt.len and fmt[end] != '{') end += 1;
            if (end > at) write(2, fmt[at..end]);
            if (end == fmt.len) return;
            inline while (fmt[end] != '}') end += 1;
            printValue(args[n]);
            n += 1;
            at = end + 1;
        }
    }

    fn printValue(value: anytype) void {
        switch (@typeInfo(@TypeOf(value))) {
            .int, .comptime_int => {
                var buf: [40]u8 = undefined;
                var i: usize = buf.len;
                const wide: i64 = @intCast(value);
                var left = @abs(wide);
                while (true) {
                    i -= 1;
                    buf[i] = '0' + @as(u8, @intCast(left % 10));
                    left /= 10;
                    if (left == 0) break;
                }
                if (wide < 0) write(2, "-");
                write(2, buf[i..]);
            },
            .bool => write(2, if (value) "true" else "false"),
            .@"enum" => write(2, @tagName(value)),
            .vector => |v| {
                write(2, "{ ");
                inline for (0..v.len) |i| {
                    if (i != 0) write(2, ", ");
                    printValue(value[i]);
                }
                write(2, " }");
            },
            .pointer => |p| if (p.size == .c) {
                var len: usize = 0;
                while (value[len] != 0) len += 1;
                write(2, value[0..len]);
            } else write(2, value),
            else => write(2, value),
        }
    }

    pub fn FullPanic(comptime _: anytype) type {
        return no_panic;
    }
};

pub const meta = struct {
    pub fn Tag(comptime T: type) type {
        return @typeInfo(T).@"union".tag_type.?;
    }

    pub fn stringToEnum(comptime T: type, name: []const u8) ?T {
        return StaticStringMap(T).initEnum().get(name);
    }
};

/// As std's: a generic struct with field defaults that name its own
/// declarations, filled in at comptime.
fn StaticStringMap(comptime V: type) type {
    return struct {
        kvs: *const KVs = &empty_kvs,
        max_len: u32 = 0,

        const Self = @This();
        const KVs = struct { keys: [*]const []const u8, values: [*]const V, len: u32 };
        const empty_kvs = KVs{ .keys = &empty_keys, .values = &empty_vals, .len = 0 };
        const empty_keys = [0][]const u8{};
        const empty_vals = [0]V{};

        inline fn initEnum() Self {
            comptime {
                var self: Self = .{};
                const names = @typeInfo(V).@"enum".field_names;
                const keys: [names.len][]const u8 = names[0..names.len].*;
                var values: [names.len]V = undefined;
                for (&values, names) |*value, name| {
                    value.* = @field(V, name);
                    self.max_len = @max(self.max_len, name.len);
                }
                const final = values;
                self.kvs = &.{ .keys = &keys, .values = &final, .len = names.len };
                return self;
            }
        }

        fn get(self: Self, name: []const u8) ?V {
            if (name.len > self.max_len) return null;
            for (self.kvs.keys[0..self.kvs.len], self.kvs.values) |key, value| {
                if (key.len == name.len and for (key, name) |a, b| {
                    if (a != b) break false;
                } else true) return value;
            }
            return null;
        }
    };
}

pub const math = struct {
    pub fn add(comptime T: type, a: T, b: T) error{Overflow}!T {
        const sum, const overflow = @addWithOverflow(a, b);
        return if (overflow != 0) error.Overflow else sum;
    }
};

/// Runs the function at once, from an instance of an entry point as std's.
pub const Thread = struct {
    pub fn spawn(_: anytype, comptime function: anytype, args: anytype) !Thread {
        const Instance = struct {
            fn entryFn(raw: *const anyopaque) void {
                const typed: *const @TypeOf(args) = @ptrCast(@alignCast(raw));
                const result = @call(.auto, function, typed.*);
                if (@typeInfo(@TypeOf(result)) == .error_union) result catch unreachable;
            }
        };
        const entry: *const fn (*const anyopaque) void = &Instance.entryFn;
        entry(&args);
        return .{};
    }

    pub fn join(_: Thread) void {}
    pub fn detach(_: Thread) void {}
};

fn write(fd: usize, bytes: []const u8) void {
    switch (arch) {
        .aarch64 => _ = asm volatile ("svc #0"
            : [ret] "={x0}" (-> usize),
            : [number] "{x8}" (64),
              [arg1] "{x0}" (fd),
              [arg2] "{x1}" (@intFromPtr(bytes.ptr)),
              [arg3] "{x2}" (bytes.len),
            : .{ .memory = true }),
        else => _ = asm volatile ("syscall"
            : [ret] "={rax}" (-> usize),
            : [number] "{rax}" (1),
              [arg1] "{rdi}" (fd),
              [arg2] "{rsi}" (@intFromPtr(bytes.ptr)),
              [arg3] "{rdx}" (bytes.len),
            : .{ .rcx = true, .r11 = true, .memory = true }),
    }
}

const start = struct {
    // ziglint-ignore: Z031 -- the entry point's name
    fn _start() callconv(.naked) noreturn {
        asm volatile (switch (arch) {
                .aarch64 =>
                \\ mov fp, #0
                \\ mov lr, #0
                \\ mov x0, sp
                \\ and sp, x0, #-16
                \\ b %[posixCallMainAndExit]
                ,
                else =>
                \\ xorl %%ebp, %%ebp
                \\ movq %%rsp, %%rdi
                \\ andq $-16, %%rsp
                \\ callq %[posixCallMainAndExit:P]
                ,
            }
            :
            : [posixCallMainAndExit] "X" (&posixCallMainAndExit),
        );
    }

    fn posixCallMainAndExit(stack: [*]usize) callconv(.c) noreturn {
        if (arch == .x86_64) initThreadLocals(stack);
        exit(callMainWithArgs());
    }

    const Phdr = extern struct { type: u32, flags: u32, offset: u64, vaddr: u64, paddr: u64, filesz: u64, memsz: u64, alignment: u64 };

    /// The program's thread-locals, which end where `%fs` points.
    var thread_locals: [4096]u8 align(64) = @splat(0);

    /// `stack` has the argument count, the arguments, the environment and
    /// the auxiliary vector, each but the first ended by a 0.
    fn initThreadLocals(stack: [*]usize) void {
        var at = stack[0] + 2;
        while (stack[at] != 0) at += 1;
        at += 1;
        var phdrs: []const Phdr = &.{};
        while (stack[at] != 0) : (at += 2) switch (stack[at]) {
            3 => phdrs.ptr = @ptrFromInt(stack[at + 1]),
            5 => phdrs.len = stack[at + 1],
            else => {},
        };
        const end = &thread_locals[thread_locals.len - 64];
        for (phdrs) |ph| if (ph.type == 7) {
            const size = (ph.memsz + ph.alignment - 1) & ~(ph.alignment - 1);
            const to: [*]u8 = @ptrFromInt(@intFromPtr(end) - size);
            for (@as([*]const u8, @ptrFromInt(ph.vaddr))[0..ph.filesz], 0..) |b, i| to[i] = b;
        };
        @as(*usize, @ptrCast(@alignCast(end))).* = @intFromPtr(end);
        _ = asm volatile ("syscall"
            : [ret] "={rax}" (-> usize),
            : [number] "{rax}" (158),
              [arg1] "{rdi}" (0x1002),
              [arg2] "{rsi}" (@intFromPtr(end)),
            : .{ .rcx = true, .r11 = true, .memory = true });
    }

    inline fn callMainWithArgs() u8 {
        return callMain();
    }

    inline fn callMain() u8 {
        return wrapMain(root.main());
    }

    inline fn wrapMain(result: anytype) u8 {
        const ok = if (@typeInfo(@TypeOf(result)) == .error_union) result catch return 1 else result;
        return switch (@TypeOf(ok)) {
            void => 0,
            noreturn => unreachable,
            u8 => ok,
            else => @compileError("expected main to return nothing or u8"),
        };
    }

    fn exit(code: u8) noreturn {
        switch (arch) {
            .aarch64 => asm volatile ("svc #0"
                :
                : [number] "{x8}" (94),
                  [arg1] "{x0}" (code),
                : .{ .memory = true }),
            else => asm volatile ("syscall"
                :
                : [number] "{rax}" (231),
                  [arg1] "{rdi}" (code),
                : .{ .rcx = true, .r11 = true, .memory = true }),
        }
        unreachable;
    }
};

fn cMain(_: c_int, _: [*]const ?[*:0]const u8) callconv(.c) c_int {
    return start.callMain();
}

comptime {
    _ = root;
    const builtin = @import("builtin");
    if (builtin.output_mode == .Exe and !@hasDecl(root, "_start")) {
        if (builtin.link_libc) @export(&cMain, .{ .name = "main" }) else @export(&start._start, .{ .name = "_start" });
    }
}
