pub fn mode() [:0]const u8 {
    return if (@import("builtin").have_error_return_tracing) "tracing" else "no tracing";
}
