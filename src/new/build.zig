const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The logic. Other packages can import this module.
    const mod = b.addModule("hello", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // The program: a thin main that gives the logic its input and output.
    const exe = b.addExecutable(.{
        .name = "hello",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "hello", .module = mod }},
        }),
    });
    b.installArtifact(exe);

    const run_exe = b.addRunArtifact(exe);
    run_exe.addPassthruArgs();
    b.step("run", "Run the program").dependOn(&run_exe.step);

    // Packages that depend on this one never fetch the test tools.
    if (!b.isRoot()) return;
    const testingx = b.dependencyLazy("testingx", .{ .target = target }) catch return;
    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "testingx", .module = testingx.module("testingx") }},
        }),
        .test_runner = .{ .path = testingx.path("src/runner.zig"), .mode = .simple },
    });
    const run_tests = b.addRunArtifact(tests);
    run_tests.addPassthruArgs();

    const test_step = b.step("test", "Run the tests and compile the program");
    test_step.dependOn(&run_tests.step);
    test_step.dependOn(&exe.step);
}
