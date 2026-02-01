const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const exe = b.addExecutable(.{
        .name = "parser",
        .root_module = exe_mod,
    });

    b.installArtifact(exe);

    // LSP Server executable
    const lsp_mod = b.createModule(.{
        .root_source_file = b.path("src/lsp_main.zig"),
        .target = target,
        .optimize = optimize,
    });

    const lsp_exe = b.addExecutable(.{
        .name = "java-lsp",
        .root_module = lsp_mod,
    });

    b.installArtifact(lsp_exe);

    const run_lsp = b.addRunArtifact(lsp_exe);
    run_lsp.step.dependOn(b.getInstallStep());
    const lsp_step = b.step("lsp", "Run the LSP server");
    lsp_step.dependOn(&run_lsp.step);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());

    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    const test_filters = b.option([]const []const u8, "test-filter", "Skip tests that do not match any filter") orelse &[0][]const u8{};

    const exe_unit_tests = b.addTest(.{
        .root_module = exe_mod,
        .filters = test_filters,
    });
    const run_exe_unit_tests = b.addRunArtifact(exe_unit_tests);

    const exe_check = b.addExecutable(.{
        .name = "tokenize",
        .root_module = exe_mod,
    });
    const check = b.step("check", "Check compilation");
    check.dependOn(&exe_check.step);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_exe_unit_tests.step);

    const run_snapshot = b.addRunArtifact(exe_unit_tests);
    run_snapshot.setEnvironmentVariable("SnapshotUpdate", "true");
    const snap_step = b.step("snap", "Snapshot expected test");
    snap_step.dependOn(&run_snapshot.step);
}
