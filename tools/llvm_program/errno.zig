//! Errors returned by the Linux argument and write adapters.
pub const Error = error{ TOOBIG, IO };

pub fn check(code: u16) Error!void {
    if (code != 0) return error.IO;
}

pub fn describe(e: Error) []const u8 {
    if (e == error.TOOBIG) return "Argument list too long";
    return "I/O error";
}
