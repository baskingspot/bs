const Token = union(enum) { bearer: []const u8, none };
const Kind = enum { id, none };
const Value = union(Kind) { id: u32, none };

export fn inferredTag() void {
    const t: Token = .bearer;
    _ = t;
}

export fn ownTag() void {
    const v: Value = .id;
    _ = v;
}

pub fn main() void {}

// error
// union_from_literal.zig:6:23: error[type-mismatch]: coercion from enum '@typeInfo(union_from_literal.Token).@"union".tag_type.?' to union 'union_from_literal.Token' must initialize '[]const u8' field 'bearer'
//   | const t: Token = .bearer;
//   note union_from_literal.zig:1:29: field 'bearer' declared here
//   note union_from_literal.zig:1:15: union declared here: const Token = union(enum) { bearer: []const u8, none };
// union_from_literal.zig:11:23: error[type-mismatch]: coercion from enum 'union_from_literal.Kind' to union 'union_from_literal.Value' must initialize 'u32' field 'id'
//   | const v: Value = .id;
//   note union_from_literal.zig:3:29: field 'id' declared here
//   note union_from_literal.zig:3:15: union declared here: const Value = union(Kind) { id: u32, none };
// 2 errors
