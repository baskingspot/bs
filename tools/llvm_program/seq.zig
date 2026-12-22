export fn entry(argc: usize, argv: [*]const [*:0]const u8) usize {
    @import("kibi").process.init(argc, argv);
    return @import("app.zig").main();
}
