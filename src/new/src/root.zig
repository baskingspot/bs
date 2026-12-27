//! hello counts words.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;

const testingx = @import("testingx");

/// Reads all of `in` and returns the number of words in it.
pub fn countWords(in: *Io.Reader) Io.Reader.Error!usize {
    var words: usize = 0;
    var in_word = false;
    while (true) {
        const byte = in.takeByte() catch |err| switch (err) {
            error.EndOfStream => return words,
            error.ReadFailed => return error.ReadFailed,
        };
        const space = std.ascii.isWhitespace(byte);
        if (!space and !in_word) words += 1;
        in_word = !space;
    }
}

test "counts words, not spaces" {
    var in: Io.Reader = .fixed("  one two\nthree ");
    try testing.expectEqual(3, try countWords(&in));
}

/// Compares `countWords` with a simpler way to get the same answer.
fn matchesTokenizer(_: void, gen: *testingx.Gen) anyerror!void {
    const Byte = enum(u8) { letter = 'a', space = ' ', newline = '\n' };
    var buffer: [32]Byte = undefined;
    const text: []const u8 = @ptrCast(gen.slice(Byte, &buffer));

    var expected: usize = 0;
    var tokens = std.mem.tokenizeAny(u8, text, &std.ascii.whitespace);
    while (tokens.next()) |_| expected += 1;

    var in: Io.Reader = .fixed(text);
    try testing.expectEqual(expected, try countWords(&in));
}

test "agrees with a tokenizer on random text" {
    try testingx.check({}, matchesTokenizer, .{});
}
