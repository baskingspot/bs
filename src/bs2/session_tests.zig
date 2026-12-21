pub const Session = @import("Session.zig");

test {
    _ = @import("host_tests.zig");
    _ = @import("argument_slot_tests.zig");
    _ = @import("bit_count_tests.zig");
    _ = @import("bool_comparison_tests.zig");
    _ = @import("comptime_tests.zig");
    _ = @import("DeclLocator.zig");
    _ = @import("entry_tests.zig");
    _ = @import("enum_tests.zig");
    _ = @import("error_tests.zig");
    _ = @import("float_tests.zig");
    _ = @import("generic_tests.zig");
    _ = @import("import_tests.zig");
    _ = @import("in_comptime_tests.zig");
    _ = @import("instance_codec.zig");
    _ = @import("layout_query_tests.zig");
    _ = @import("LibraryInput.zig");
    _ = @import("LibraryReplay.zig");
    _ = @import("linux_calls.zig");
    _ = @import("local_namespace_tests.zig");
    _ = @import("min_max_tests.zig");
    _ = @import("optional_tests.zig");
    _ = @import("namespace_import_tests.zig");
    _ = @import("numeric_tests.zig");
    _ = @import("overflow_tests.zig");
    _ = @import("packed_tests.zig");
    _ = @import("scalar_arithmetic_tests.zig");
    _ = @import("scalar_import_tests.zig");
    _ = @import("revision_tests.zig");
    _ = @import("shift_tests.zig");
    _ = @import("SyntaxCache.zig");
    _ = @import("tests.zig");
    _ = @import("type_value_tests.zig");
    _ = @import("vector_tests.zig");
    _ = @import("void_tests.zig");
}
