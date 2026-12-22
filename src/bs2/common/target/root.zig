//! Resolve a platform, not backend availability. Consumers use std.Target's
//! CPU, object format, calling convention and layout queries directly.

const std = @import("std");
const Target = std.Target;
const testing = std.testing;

/// Accept `native` or an unversioned arch-os[-abi]. Only `native` inherits
/// the ABI and loader. arch-native-abi inherits the Linux kernel range.
/// All use the platform baseline CPU.
/// No allocation. The result borrows no input text; any native OS version
/// strings must outlive it. CPU models point into std's static tables.
pub fn resolve(name: []const u8, host: ?*const Target) error{ MissingHost, UnsupportedTarget }!Target {
    const native = if (std.mem.eql(u8, name, "native")) host orelse return error.MissingHost else null;
    // Query.parse can resolve partial native names against the compiler's
    // own target. Never accept those or silently drop version constraints.
    if (std.mem.findScalar(u8, name, '.') != null) return error.UnsupportedTarget;
    const query: Target.Query = if (native) |h| .{
        .cpu_arch = h.cpu.arch,
        .os_tag = h.os.tag,
        .abi = h.abi,
    } else Target.Query.parse(.{ .arch_os_abi = name }) catch return error.UnsupportedTarget;
    const arch = query.cpu_arch orelse return error.UnsupportedTarget;
    const tag = query.os_tag orelse blk: {
        if (query.abi == null) return error.UnsupportedTarget;
        const h = host orelse return error.MissingHost;
        if (h.os.tag != .linux) return error.UnsupportedTarget;
        break :blk h.os.tag;
    };
    const abi = query.abi orelse Target.Abi.default(arch, tag);
    switch (tag) {
        .linux => {
            if (arch != .x86_64 and arch != .aarch64) return error.UnsupportedTarget;
            if (abi != .gnu and abi != .musl and abi != .none) return error.UnsupportedTarget;
        },
        .macos => if (arch != .aarch64 or abi != .none) return error.UnsupportedTarget,
        else => return error.UnsupportedTarget,
    }

    var os = if (native) |h| h.os else tag.defaultVersionRange(arch, abi);
    if (query.os_tag == null) os.version_range.linux.range = host.?.os.version_range.linux.range;
    var cpu = Target.Cpu.baseline(arch, os);
    // Zig 0.17.1's system resolver disables AES fusion on Apple silicon
    // after expanding model dependencies (Zig issue 37215).
    if (tag == .macos) cpu.features.removeFeature(@backingInt(Target.aarch64.Feature.fuse_aes));
    return .{
        .cpu = cpu,
        .os = os,
        .abi = abi,
        .ofmt = Target.ObjectFormat.default(tag, arch),
        .dynamic_linker = if (native) |h| h.dynamic_linker else .standard(cpu, tag, abi),
    };
}

test "Zig 0.17.1 baseline features and LP64 layouts" {
    const x86 = try resolve("x86_64-linux", null);
    const arm = try resolve("aarch64-linux", null);
    const mac = try resolve("aarch64-macos", null);
    for ([_]Target{ x86, arm, mac }) |t| {
        try testing.expectEqual(.little, t.cpu.arch.endian());
        try testing.expectEqual(64, t.ptrBitWidth());
        try testing.expectEqual(16, t.stackAlignment());
        try testing.expectEqual(32, t.cTypeBitSize(.int).?);
        try testing.expectEqual(64, t.cTypeBitSize(.long).?);
    }
    try testing.expectEqualStrings("x86_64", x86.cpu.model.name);
    try testing.expect(x86.cpu.has(.x86, .sse2) and !x86.cpu.has(.x86, .sse4_2));
    try testing.expect(x86.cCallingConvention().? == .x86_64_sysv);
    try testing.expectEqual(80, x86.cTypeBitSize(.longdouble).?);
    try testing.expectEqual(16, x86.cTypeByteSize(.longdouble).?);

    try testing.expectEqualStrings("generic", arm.cpu.model.name);
    try testing.expect(arm.cpu.has(.aarch64, .neon) and !arm.cpu.has(.aarch64, .lse));
    try testing.expect(arm.cpu.has(.aarch64, .fuse_aes));
    try testing.expect(arm.cCallingConvention().? == .aarch64_aapcs);
    try testing.expectEqual(.unsigned, arm.cCharSignedness().?);
    try testing.expectEqual(128, arm.cTypeBitSize(.longdouble).?);

    try testing.expectEqualStrings("apple_m1", mac.cpu.model.name);
    try testing.expect(mac.cpu.hasAll(.aarch64, &.{ .neon, .lse, .aes }));
    try testing.expect(!mac.cpu.has(.aarch64, .fuse_aes));
    try testing.expect(mac.cCallingConvention().? == .aarch64_aapcs_darwin);
    try testing.expectEqual(.signed, mac.cCharSignedness().?);
    try testing.expectEqual(64, mac.cTypeBitSize(.longdouble).?);
    try testing.expectEqual(8, mac.cTypeAlignment(.longdouble).?);
    try testing.expectEqual(.macho, mac.ofmt);
    try testing.expectEqual(.none, mac.abi);
    try testing.expectEqualStrings("/usr/lib/dyld", mac.dynamic_linker.get().?);
}

test "only native reads host observations and never inherits CPU extensions" {
    var host = try resolve("aarch64-linux-gnu", null);
    host.cpu = Target.aarch64.cpu.neoverse_v1.toCpu(.aarch64);
    host.os.version_range.linux.range.min.minor = 42;
    host.dynamic_linker = .init("/custom/ld.so");
    const native = try resolve("native", &host);
    try testing.expectEqual(.aarch64, native.cpu.arch);
    try testing.expectEqual(.linux, native.os.tag);
    try testing.expectEqual(.gnu, native.abi);
    try testing.expectEqual(42, native.os.version_range.linux.range.min.minor);
    try testing.expectEqualStrings("/custom/ld.so", native.dynamic_linker.get().?);
    try testing.expect(!native.cpu.has(.aarch64, .sve));
    try testing.expect(host.cpu.has(.aarch64, .sve));

    const explicit = try resolve("aarch64-linux", &host);
    try testing.expectEqual(.musl, explicit.abi);
    try testing.expectEqual(10, explicit.os.version_range.linux.range.min.minor);
    try testing.expectEqualStrings("/lib/ld-musl-aarch64.so.1", explicit.dynamic_linker.get().?);
    const cross = try resolve("x86_64-linux", &host);
    try testing.expectEqual(.x86_64, cross.cpu.arch);
    try testing.expectEqual(.musl, cross.abi);
    try testing.expectEqual(.elf, cross.ofmt);
    try testing.expectEqualStrings("/lib/ld-musl-x86_64.so.1", cross.dynamic_linker.get().?);
    try testing.expectError(error.MissingHost, resolve("native", null));
}

test "an explicit Linux ABI with native OS takes only the host kernel range" {
    var host = try resolve("x86_64-linux-musl", null);
    host.os.version_range.linux.range.min.minor = 42;
    const t = try resolve("x86_64-native-gnu", &host);
    try testing.expectEqual(.gnu, t.abi);
    try testing.expectEqual(42, t.os.version_range.linux.range.min.minor);
    try testing.expectEqualStrings("/lib64/ld-linux-x86-64.so.2", t.dynamic_linker.get().?);
    try testing.expectError(error.MissingHost, resolve("x86_64-native-gnu", null));
    try testing.expectError(error.UnsupportedTarget, resolve("x86_64-native-gnu", &try resolve("aarch64-macos", null)));
}

test "only supported architecture, OS and ABI combinations resolve" {
    var host = try resolve("aarch64-macos", null);
    for ([_][]const u8{ "", "native-native", "native-linux", "x86_64-native", "x86_64-linux-gnu.2.35", "aarch64-macos.14", "aarch64-linux-gnu-extra" }) |name| {
        try testing.expectError(error.UnsupportedTarget, resolve(name, &host));
    }
    host.cpu.arch = .x86_64;
    try testing.expectError(error.UnsupportedTarget, resolve("native", &host));
    const allowed = [_][]const u8{
        "x86_64-linux-none",  "x86_64-linux-musl",  "x86_64-linux-gnu",
        "aarch64-linux-none", "aarch64-linux-musl", "aarch64-linux-gnu",
        "aarch64-macos-none",
    };
    for (std.enums.values(Target.Cpu.Arch)) |arch| {
        for ([_]Target.Os.Tag{ .linux, .macos, .windows }) |os| {
            for (std.enums.values(Target.Abi)) |abi| {
                var buf: [64]u8 = undefined;
                const name = try std.mem.print(&buf, "{t}-{t}-{t}", .{ arch, os, abi });
                for (allowed) |valid| {
                    if (std.mem.eql(u8, valid, name)) break;
                } else {
                    try testing.expectError(error.UnsupportedTarget, resolve(name, &host));
                    continue;
                }
                const t = try resolve(name, &host);
                try testing.expectEqual(arch, t.cpu.arch);
                try testing.expectEqual(os, t.os.tag);
                try testing.expectEqual(abi, t.abi);
            }
        }
    }
}
