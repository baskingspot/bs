//! The supported ELF subset defines global function aliases, never bytes.
//! Names borrow the selected templates. Discard the state on any error.

const std = @import("std");
const Allocator = std.mem.Allocator;
const trim = std.mem.trim;
const testing = std.testing;

const space = " \t\r";

pub const Symbols = std.array_hash_map.String(Symbol);

const Symbol = struct {
    global: bool = false,
    function: bool = false,
    target: ?[]const u8 = null,

    pub fn resolve(s: Symbol, defined: bool) ![]const u8 {
        if (!s.global or !s.function or s.target == null) return error.UnsupportedAssembly;
        if (defined) return error.DuplicateSymbol;
        return s.target.?;
    }
};

fn identifier(name: []const u8) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0])) return false;
    for (name) |c| if (c != '_' and !std.ascii.isAlphanumeric(c)) return false;
    return true;
}

pub fn parse(arena: Allocator, symbols: *Symbols, source: []const u8) !void {
    var statements = std.mem.tokenizeAny(u8, source, ";\n");
    while (statements.next()) |raw| {
        const line = trim(u8, raw, space);
        if (line.len == 0) continue;
        const end = std.mem.findAny(u8, line, space) orelse return error.UnsupportedAssembly;
        const op = line[0..end];
        var args = std.mem.splitScalar(u8, line[end..], ',');
        const name = trim(u8, args.first(), space);
        if (!identifier(name)) return error.UnsupportedAssembly;
        const slot = try symbols.getOrPut(arena, name);
        const s = slot.value_ptr;
        if (!slot.found_existing) s.* = .{};
        if (std.mem.eql(u8, op, ".globl") or std.mem.eql(u8, op, ".global")) {
            s.global = true;
        } else {
            const arg = trim(u8, args.next() orelse return error.UnsupportedAssembly, space);
            if (std.mem.eql(u8, op, ".type")) {
                if (!std.mem.eql(u8, arg, "@function")) return error.UnsupportedAssembly;
                s.function = true;
            } else if (std.mem.eql(u8, op, ".set")) {
                if (s.target != null or !identifier(arg) or std.mem.eql(u8, name, arg)) return error.UnsupportedAssembly;
                s.target = arg;
            } else return error.UnsupportedAssembly;
        }
        if (args.next() != null) return error.UnsupportedAssembly;
    }
}

test "directives accumulate by symbol across templates and must all resolve" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var symbols: Symbols = .empty;
    try parse(arena.allocator(), &symbols, ".globl a; .global b\n.type a, @function;");
    try parse(arena.allocator(), &symbols, " .set a , impl2;\n.type b, @function");
    const a = symbols.get("a").?;
    try testing.expectEqualStrings("impl2", try a.resolve(false));
    try testing.expectError(error.DuplicateSymbol, a.resolve(true));
    try testing.expectError(error.UnsupportedAssembly, symbols.get("b").?.resolve(false));
    try testing.expectError(error.UnsupportedAssembly, (Symbol{ .global = true, .target = "x" }).resolve(false));
    try testing.expectError(error.UnsupportedAssembly, (Symbol{ .function = true, .target = "x" }).resolve(false));
}

test "reject unsupported instructions, expressions and malformed directives even after a complete alias" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "nop", ".weak a", ".globl 2a", ".set b,x+1", ".set b,b", ".set a,y", ".type a,@object", ".type a,@function,", ".set b x", ".globl x y", ".globl a\x00foo" }) |bad| {
        var symbols: Symbols = .empty;
        try parse(arena.allocator(), &symbols, ".globl a;.type a,@function;.set a,x");
        try testing.expectError(error.UnsupportedAssembly, parse(arena.allocator(), &symbols, bad));
    }
}
