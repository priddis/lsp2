//! Java LSP Server Entry Point
//!
//! This is the main entry point for the Java Language Server Protocol implementation.
//!
//! Usage:
//!   zig build run                    # Start LSP server
//!   zig build run -- <path>          # Index directory and exit
//!   zig build run -- --help          # Show help

const std = @import("std");
const Server = @import("lsp/server.zig").Server;

pub fn main(init: std.process.Init) !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer std.debug.assert(gpa.deinit() == .ok);
    const allocator = gpa.allocator();

    // Parse command line arguments
    var args = init.minimal.args.iterate();
    _ = args.next(); // Skip program name

    const first_arg = args.next();

    if (first_arg) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            std.debug.print(
                \\Java LSP Server
                \\
                \\Usage:
                \\  parser           Start LSP server (communicates via stdin/stdout)
                \\  parser <path>    Index a directory and exit (prints stats)
                \\  parser --help    Show this help message
                \\
            , .{});
            return;
        }

        // Index-only mode
        try runIndexOnly(allocator, arg);
    } else {
        // LSP server mode
        var server = Server.init(allocator);
        server.start();
        defer server.deinit();

        try server.run();
    }
}

fn runIndexOnly(allocator: std.mem.Allocator, path: []const u8) !void {
    std.debug.print("Indexing: {s}\n\n", .{path});

    var server = Server.init(allocator);
    server.start();
    defer server.deinit();

    // Convert path to file:// URI
    var uri_buf: [4096]u8 = undefined;
    const uri = try std.fmt.bufPrint(&uri_buf, "file://{s}", .{path});

    // Use the standard LSP indexing code path
    try server.indexWorkspace(uri);

    std.debug.print("\n", .{});
}
