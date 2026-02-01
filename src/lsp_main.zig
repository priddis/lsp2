//! Java LSP Server Entry Point
//!
//! This is the main entry point for the Java Language Server Protocol implementation.
//! Run with: zig build lsp

const std = @import("std");
const Server = @import("lsp_server.zig").Server;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var server = Server.init(allocator);
    server.start();
    defer server.deinit();

    try server.run();
}
