//! Linux maps the entire static allocation at startup.
pub fn commit(_: []const u8, _: u64) bool {
    return true;
}
