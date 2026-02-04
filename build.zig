const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // =========================================================================
    // Shared modules
    // =========================================================================

    const string_table_mod = b.createModule(.{
        .root_source_file = b.path("src/StringTable.zig"),
        .target = target,
        .optimize = optimize,
    });

    const tokenizer_mod = b.createModule(.{
        .root_source_file = b.path("src/parser/Tokenizer.zig"),
        .target = target,
        .optimize = optimize,
    });
    tokenizer_mod.addImport("StringTable", string_table_mod);

    const ast_mod = b.createModule(.{
        .root_source_file = b.path("src/parser/Ast.zig"),
        .target = target,
        .optimize = optimize,
    });
    ast_mod.addImport("StringTable", string_table_mod);

    const grammar_mod = b.createModule(.{
        .root_source_file = b.path("src/parser/grammar.zig"),
        .target = target,
        .optimize = optimize,
    });
    grammar_mod.addImport("StringTable", string_table_mod);
    grammar_mod.addImport("Tokenizer", tokenizer_mod);
    grammar_mod.addImport("Ast", ast_mod);

    const parser_mod = b.createModule(.{
        .root_source_file = b.path("src/parser/Parser.zig"),
        .target = target,
        .optimize = optimize,
    });
    parser_mod.addImport("StringTable", string_table_mod);
    parser_mod.addImport("Tokenizer", tokenizer_mod);
    parser_mod.addImport("Ast", ast_mod);
    parser_mod.addImport("grammar", grammar_mod);

    // Resolve circular dependencies
    ast_mod.addImport("Parser", parser_mod);
    grammar_mod.addImport("Parser", parser_mod);

    const db_mod = b.createModule(.{
        .root_source_file = b.path("src/db/Db.zig"),
        .target = target,
        .optimize = optimize,
    });
    db_mod.addImport("StringTable", string_table_mod);

    const extractor_mod = b.createModule(.{
        .root_source_file = b.path("src/db/extractor.zig"),
        .target = target,
        .optimize = optimize,
    });
    extractor_mod.addImport("StringTable", string_table_mod);
    extractor_mod.addImport("Ast", ast_mod);
    extractor_mod.addImport("Db", db_mod);
    extractor_mod.addImport("Parser", parser_mod);

    const resolver_mod = b.createModule(.{
        .root_source_file = b.path("src/db/resolver.zig"),
        .target = target,
        .optimize = optimize,
    });
    resolver_mod.addImport("StringTable", string_table_mod);
    resolver_mod.addImport("Db", db_mod);
    resolver_mod.addImport("Parser", parser_mod);
    resolver_mod.addImport("extractor", extractor_mod);

    // =========================================================================
    // Main parser executable
    // =========================================================================

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe_mod.addImport("StringTable", string_table_mod);
    exe_mod.addImport("Tokenizer", tokenizer_mod);
    exe_mod.addImport("Parser", parser_mod);
    exe_mod.addImport("Ast", ast_mod);

    const exe = b.addExecutable(.{
        .name = "parser",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    // =========================================================================
    // LSP server executable
    // =========================================================================

    const lsp_types_mod = b.createModule(.{
        .root_source_file = b.path("src/lsp/types.zig"),
        .target = target,
        .optimize = optimize,
    });

    const lsp_transport_mod = b.createModule(.{
        .root_source_file = b.path("src/lsp/transport.zig"),
        .target = target,
        .optimize = optimize,
    });
    lsp_transport_mod.addImport("types", lsp_types_mod);

    const lsp_server_mod = b.createModule(.{
        .root_source_file = b.path("src/lsp/server.zig"),
        .target = target,
        .optimize = optimize,
    });
    lsp_server_mod.addImport("types", lsp_types_mod);
    lsp_server_mod.addImport("transport", lsp_transport_mod);
    lsp_server_mod.addImport("Db", db_mod);
    lsp_server_mod.addImport("Ast", ast_mod);
    lsp_server_mod.addImport("Parser", parser_mod);
    lsp_server_mod.addImport("extractor", extractor_mod);
    lsp_server_mod.addImport("resolver", resolver_mod);
    lsp_server_mod.addImport("StringTable", string_table_mod);

    const lsp_mod = b.createModule(.{
        .root_source_file = b.path("src/lsp/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    lsp_mod.addImport("server", lsp_server_mod);

    const lsp_exe = b.addExecutable(.{
        .name = "java-lsp",
        .root_module = lsp_mod,
    });
    b.installArtifact(lsp_exe);

    const run_lsp = b.addRunArtifact(lsp_exe);
    run_lsp.step.dependOn(b.getInstallStep());
    const lsp_step = b.step("lsp", "Run the LSP server");
    lsp_step.dependOn(&run_lsp.step);

    // =========================================================================
    // Run and test steps
    // =========================================================================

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
