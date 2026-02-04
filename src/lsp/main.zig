//! Java LSP Server Entry Point
//!
//! This is the main entry point for the Java Language Server Protocol implementation.
//! Run with: zig build lsp
//!
//! Benchmark mode (index only, no LSP):
//!   zig-out/bin/java-lsp --benchmark /path/to/java/project
//!   zig-out/bin/java-lsp --benchmark /path/to/java/project -j 8

const std = @import("std");
const Server = @import("server").Server;

pub fn main(init: std.process.Init) !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer std.debug.assert(gpa.deinit() == .ok);
    const allocator = gpa.allocator();

    // Parse command line arguments
    var args = init.minimal.args.iterate();
    _ = args.next(); // Skip program name

    var benchmark_path: ?[]const u8 = null;
    var num_threads: u32 = 1;
    var skip_resolve: bool = false;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--benchmark")) {
            benchmark_path = args.next();
            if (benchmark_path == null) {
                std.debug.print("Error: --benchmark requires a path argument\n", .{});
                return error.MissingArgument;
            }
        } else if (std.mem.eql(u8, arg, "-j") or std.mem.eql(u8, arg, "--threads")) {
            const threads_str = args.next() orelse {
                std.debug.print("Error: -j/--threads requires a number argument\n", .{});
                return error.MissingArgument;
            };
            num_threads = std.fmt.parseInt(u32, threads_str, 10) catch {
                std.debug.print("Error: invalid thread count '{s}'\n", .{threads_str});
                return error.InvalidArgument;
            };
            if (num_threads == 0) num_threads = 1;
        } else if (std.mem.eql(u8, arg, "--no-resolve")) {
            skip_resolve = true;
        } else if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            std.debug.print(
                \\Java LSP Server
                \\
                \\Usage:
                \\  java-lsp              Start LSP server (communicates via stdin/stdout)
                \\  java-lsp --benchmark <path>  Index a directory and exit (for performance testing)
                \\
                \\Options:
                \\  --benchmark <path>    Index the specified directory and print stats
                \\  -j, --threads <n>     Number of threads for parallel indexing (default: 1)
                \\  --no-resolve          Skip reference resolution (faster, for parse/extract benchmarking)
                \\  --help, -h            Show this help message
                \\
            , .{});
            return;
        }
    }

    if (benchmark_path) |path| {
        try runBenchmark(allocator, path, num_threads, skip_resolve);
    } else {
        var server = Server.init(allocator);
        server.start();
        defer server.deinit();

        try server.run();
    }
}

fn runBenchmark(allocator: std.mem.Allocator, path: []const u8, num_threads: u32, skip_resolve: bool) !void {
    std.debug.print("Benchmarking indexing of: {s}\n", .{path});
    if (skip_resolve) std.debug.print("(skipping reference resolution)\n", .{});

    var server = Server.init(allocator);
    server.start();
    defer server.deinit();

    var timer = try std.time.Timer.start();

    const stats = if (num_threads > 1)
        try server.indexWorkspaceBenchmarkParallel(path, num_threads, skip_resolve)
    else
        try server.indexWorkspaceBenchmark(path, skip_resolve);

    const elapsed_ns = timer.read();
    const elapsed_ms = @as(f64, @floatFromInt(elapsed_ns)) / 1_000_000.0;
    const elapsed_s = elapsed_ms / 1000.0;

    std.debug.print("\n=== Indexing Complete ===\n", .{});
    std.debug.print("Threads: {d}\n", .{num_threads});
    std.debug.print("Time: {d:.2} ms ({d:.2} s)\n", .{ elapsed_ms, elapsed_s });
    std.debug.print("Files indexed: {d}\n", .{stats.files_indexed});
    std.debug.print("Files skipped (errors): {d}\n", .{stats.files_skipped});
    std.debug.print("Classes: {d}\n", .{stats.classes});
    std.debug.print("Methods: {d}\n", .{stats.methods});
    std.debug.print("Fields: {d}\n", .{stats.fields});

    if (stats.files_indexed > 0) {
        const files_per_sec = @as(f64, @floatFromInt(stats.files_indexed)) / elapsed_s;
        std.debug.print("Throughput: {d:.1} files/sec\n", .{files_per_sec});
    }
}
