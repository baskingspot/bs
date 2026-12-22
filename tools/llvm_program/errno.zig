//! Errors returned by the Linux argument and I/O adapters.
pub const Error = error{ TOOBIG, IO, ISDIR };

pub fn check(code: u16) Error!void {
    if (code != 0) return error.IO;
}

pub fn describe(e: Error) []const u8 {
    if (e == error.TOOBIG) return "Argument list too long";
    if (e == error.ISDIR) return "Is a directory";
    return "I/O error";
}
