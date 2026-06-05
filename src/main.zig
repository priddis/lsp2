//! Java LSP Server Entry Point
//!
//! This is the main entry point for the Java Language Server Protocol implementation.
//!
//! Usage:
//!   zig build run                    # Start LSP server
//!   zig build run -- <path>          # Index directory and exit
//!   zig build run -- --help          # Show help

const std = @import("std");
const Server = @import("lsp/Server.zig");

pub const std_options: std.Options = .{
    .logFn = logFn,
    .log_level = .debug,
};

var g_log_fd: std.posix.fd_t = -1;

fn logFn(
    comptime level: std.log.Level,
    comptime scope: @TypeOf(.enum_literal),
    comptime format: []const u8,
    args: anytype,
) void {
    if (g_log_fd < 0) return;
    const level_str = comptime switch (level) {
        .err => "ERR",
        .warn => "WRN",
        .info => "INF",
        .debug => "DBG",
    };
    const scope_str = comptime if (scope == .default) "" else "." ++ @tagName(scope);

    var ts: std.os.linux.timespec = undefined;
    _ = std.os.linux.clock_gettime(std.os.linux.CLOCK.REALTIME, &ts);

    var prefix_buf: [64]u8 = undefined;
    const prefix = std.fmt.bufPrint(&prefix_buf, "[{d}][" ++ level_str ++ scope_str ++ "] ", .{ts.sec}) catch return;
    _ = std.os.linux.write(g_log_fd, prefix.ptr, prefix.len);

    var msg_buf: [4096]u8 = undefined;
    const msg = std.fmt.bufPrint(&msg_buf, format ++ "\n", args) catch return;
    _ = std.os.linux.write(g_log_fd, msg.ptr, msg.len);
}

comptime {
    // Pull in all modules so `zig build test` discovers their tests
    _ = @import("tests.zig");
    _ = @import("lsp/Server.zig");
    _ = @import("lsp/transport.zig");
    _ = @import("parser/Ast.zig");
    _ = @import("parser/Parser.zig");
    _ = @import("parser/Tokenizer.zig");
    _ = @import("StringTable.zig");
    _ = @import("db/Db.zig");
    _ = @import("db/extractor.zig");
    _ = @import("db/resolver.zig");
}

pub fn main(init: std.process.Init) !void {
    // Open log file before anything else so startup errors are captured.
    // Logs are appended to /tmp/java-lsp.log; view with: tail -f /tmp/java-lsp.log
    g_log_fd = std.posix.openat(
        std.posix.AT.FDCWD,
        "/tmp/java-lsp.log",
        .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true },
        0o644,
    ) catch -1;
    defer if (g_log_fd >= 0) {
        _ = std.os.linux.close(g_log_fd);
        g_log_fd = -1;
    };
    // Redirect stderr to the log file so Zig panic stack traces are captured.
    if (g_log_fd >= 0) _ = std.os.linux.dup2(g_log_fd, std.posix.STDERR_FILENO);

    const log = std.log.scoped(.main);
    log.info("=== java-lsp starting (pid={d}) ===", .{std.os.linux.getpid()});

    // Parse command line arguments
    var args = init.minimal.args.iterate();
    _ = args.next();

    const first_arg = args.next();
    log.debug("first_arg={?s}", .{first_arg});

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

        var server: Server = undefined;
        server.init(init.gpa, init.io);
        defer server.deinit();

        const absolute_path = try std.Io.Dir.cwd().realPathFileAlloc(init.io, arg, init.gpa);
        defer init.gpa.free(absolute_path);

        // Convert path to file:// URI
        var uri_buf: [4096]u8 = undefined;
        const uri = try std.fmt.bufPrint(&uri_buf, "file://{s}", .{absolute_path});

        // Use the standard LSP indexing code path
        try server.indexWorkspace(uri);

        std.debug.print("\n", .{});
    } else {
        // LSP server mode
        var server: Server = undefined;
        server.init(init.gpa, init.io);
        defer server.deinit();

        try server.run();
    }
}
