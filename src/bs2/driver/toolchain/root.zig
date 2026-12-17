//! Select an upstream Zig executable from a caller-owned discovery snapshot.

const std = @import("std");
const testing = std.testing;

pub const version = "0.17.1";

pub const Candidate = struct {
    path: []const u8,
    observation: Observation,
};

pub const Observation = union(enum) {
    unprobed,
    missing,
    /// Access, launch or unsuccessful exit. The host retains diagnostics.
    failed,
    /// Raw stdout from a successful `zig version`.
    version_output: []const u8,
};

pub const Decision = union(enum) {
    probe: []const u8,
    found: []const u8,
    not_found,
    override_missing,
    override_failed,
    override_wrong_version: []const u8,
};

/// BS_ZIG, when set, is the only candidate. Otherwise search PATH in
/// order, then any installation paths the caller appended. Stop at the
/// first unknown observation, even if a later candidate already matches.
/// No allocation or retained state. Results borrow the snapshot's strings
/// and describe only that snapshot; reselect after changing observations.
pub fn select(override: ?Candidate, search: []const Candidate) Decision {
    const candidates: []const Candidate = if (override) |*explicit| explicit[0..1] else search;
    for (candidates) |candidate| switch (candidate.observation) {
        .unprobed => return .{ .probe = candidate.path },
        .missing => if (override != null) return .override_missing,
        .failed => if (override != null) return .override_failed,
        .version_output => |output| {
            const got = std.mem.trim(u8, output, " \r\n");
            if (std.mem.eql(u8, got, version)) return .{ .found = candidate.path };
            if (override != null) return .{ .override_wrong_version = got };
        },
    };
    return .not_found;
}

test "BS_ZIG never falls back to a working PATH" {
    const search = &[_]Candidate{.{ .path = "bin/zig", .observation = .{ .version_output = "0.17.1" } }};
    var explicit: Candidate = .{ .path = "custom", .observation = .unprobed };
    try testing.expectEqualStrings("custom", select(explicit, search).probe);
    explicit.observation = .missing;
    try testing.expect(select(explicit, search) == .override_missing);
    explicit.observation = .failed;
    try testing.expect(select(explicit, search) == .override_failed);
    for ([_][]const u8{ "", "0.17.0", "0.17.10", "0.17.1-dev", "0.17.1\nextra" }) |wrong| {
        explicit.observation = .{ .version_output = wrong };
        try testing.expectEqualStrings(wrong, select(explicit, search).override_wrong_version);
    }
    explicit.observation = .{ .version_output = " 0.17.1\r\n" };
    try testing.expectEqualStrings("custom", select(explicit, search).found);
}

test "replacing an executable at the same path invalidates its previous match" {
    var output = "0.17.1".*;
    const search = [_]Candidate{
        .{ .path = "bin/zig", .observation = .{ .version_output = &output } },
        .{ .path = "cache/zig", .observation = .unprobed },
    };
    try testing.expectEqualStrings("bin/zig", select(null, &search).found);
    output[5] = '2';
    try testing.expectEqualStrings("cache/zig", select(null, &search).probe);
}

test "ordered search agrees with the first unresolved or matching slot" {
    const observations = [_]Observation{
        .unprobed, .{ .version_output = "0.17.1\n" }, .missing, .failed, .{ .version_output = "0.17.2" },
    };
    var search = [_]Candidate{
        .{ .path = "first", .observation = .unprobed },
        .{ .path = "second", .observation = .unprobed },
        .{ .path = "installed", .observation = .unprobed },
    };
    try testing.expect(select(null, &.{}) == .not_found);
    for (0..125) |case| {
        var digits = case;
        var expected: Decision = .not_found;
        // Model from lowest priority to highest, replacing the result
        // whenever a stronger candidate matters. Reuse storage across cases.
        var i = search.len;
        while (i != 0) {
            i -= 1;
            const slot = digits % observations.len;
            digits /= observations.len;
            search[i].observation = observations[slot];
            switch (slot) {
                0 => expected = .{ .probe = search[i].path },
                1 => expected = .{ .found = search[i].path },
                else => {},
            }
        }
        try testing.expectEqualDeep(expected, select(null, &search));
    }
}
