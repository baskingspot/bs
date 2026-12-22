//! One finite product of legal Zig programs. The index in programs is
//! the feature mask, so every subset has an independently checked result.
name: []const u8,
programs: []const Program,

pub const Program = struct { files: []const File, expected: u8 };
pub const File = struct { path: []const u8, bytes: [:0]const u8 };
