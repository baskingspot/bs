//! Linux argv in the shape of KiBi's process argument list.
var words: [4096][]const u8 = undefined;
var count: usize = 0;

pub fn init(n: usize, ptr: [*]const [*:0]const u8) void {
    count = n;
    if (n > words.len) return;
    var remaining: usize = 65536;
    var i: usize = 0;
    while (i < n) : (i += 1) {
        const s = ptr[i];
        var len: usize = 0;
        while (s[len] != 0) len += 1;
        if (len >= remaining) {
            count = words.len + 1;
            return;
        }
        remaining -= len + 1;
        words[i] = s[0..len];
    }
}

pub fn args() error{TOOBIG}![]const []const u8 {
    if (count > words.len) return error.TOOBIG;
    return words[0..count];
}
