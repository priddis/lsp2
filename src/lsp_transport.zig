const std = @import("std");
const types = @import("lsp_types.zig");
const posix = std.posix;
const system = std.posix.system;

pub const Transport = struct {
    allocator: std.mem.Allocator,
    read_buffer: std.ArrayList(u8),
    line_buffer: [4096]u8 = undefined,

    pub fn init(allocator: std.mem.Allocator) Transport {
        return .{
            .allocator = allocator,
            .read_buffer = .empty,
        };
    }

    pub fn deinit(self: *Transport) void {
        self.read_buffer.deinit(self.allocator);
    }

    /// Read a JSON-RPC message from stdin.
    /// Returns the parsed JSON value. Caller must free with parsed.deinit().
    pub fn readMessage(self: *Transport) !std.json.Parsed(std.json.Value) {
        // Read headers
        var content_length: ?usize = null;

        while (true) {
            const line = try self.readLine();

            if (line.len == 0) {
                // Empty line marks end of headers
                break;
            }

            // Parse Content-Length header
            if (std.mem.startsWith(u8, line, "Content-Length: ")) {
                const value = line["Content-Length: ".len..];
                content_length = try std.fmt.parseInt(usize, value, 10);
            }
            // Ignore other headers (Content-Type, etc.)
        }

        const length = content_length orelse return error.MissingContentLength;

        // Read body
        self.read_buffer.clearRetainingCapacity();
        try self.read_buffer.resize(self.allocator, length);

        var total_read: usize = 0;
        while (total_read < length) {
            const n = try posix.read(posix.STDIN_FILENO, self.read_buffer.items[total_read..]);
            if (n == 0) return error.EndOfStream;
            total_read += n;
        }

        // Parse JSON
        return std.json.parseFromSlice(
            std.json.Value,
            self.allocator,
            self.read_buffer.items,
            .{ .allocate = .alloc_always },
        );
    }

    fn readLine(self: *Transport) ![]const u8 {
        var pos: usize = 0;

        while (pos < self.line_buffer.len - 1) {
            var buf: [1]u8 = undefined;
            const n = try posix.read(posix.STDIN_FILENO, &buf);
            if (n == 0) return error.EndOfStream;

            const c = buf[0];
            if (c == '\n') {
                // Strip trailing \r if present
                const end = if (pos > 0 and self.line_buffer[pos - 1] == '\r') pos - 1 else pos;
                return self.line_buffer[0..end];
            }

            self.line_buffer[pos] = c;
            pos += 1;
        }

        return error.LineTooLong;
    }

    fn sysWrite(buf: []const u8) !void {
        var written: usize = 0;
        while (written < buf.len) {
            const rc = system.write(posix.STDOUT_FILENO, buf[written..].ptr, buf.len - written);
            if (rc < 0) return error.WriteError;
            written += @intCast(rc);
        }
    }

    /// Send a JSON-RPC response.
    pub fn sendResponse(self: *Transport, id: types.JsonRpcMessage.Id, result: anytype) !void {
        var response: std.ArrayList(u8) = .empty;
        defer response.deinit(self.allocator);

        try response.appendSlice(self.allocator, "{\"jsonrpc\":\"2.0\",\"id\":");

        switch (id) {
            .integer => |i| try response.print(self.allocator, "{d}", .{i}),
            .string => |s| try response.print(self.allocator, "{f}", .{std.json.fmt(s, .{})}),
        }

        try response.appendSlice(self.allocator, ",\"result\":");
        try response.print(self.allocator, "{f}", .{std.json.fmt(result, .{})});
        try response.appendSlice(self.allocator, "}");

        try self.writeRaw(response.items);
    }

    /// Send an error response.
    pub fn sendError(self: *Transport, id: ?types.JsonRpcMessage.Id, code: i32, message: []const u8) !void {
        var response: std.ArrayList(u8) = .empty;
        defer response.deinit(self.allocator);

        try response.appendSlice(self.allocator, "{\"jsonrpc\":\"2.0\",\"id\":");

        if (id) |i| {
            switch (i) {
                .integer => |n| try response.print(self.allocator, "{d}", .{n}),
                .string => |s| try response.print(self.allocator, "{f}", .{std.json.fmt(s, .{})}),
            }
        } else {
            try response.appendSlice(self.allocator, "null");
        }

        try response.appendSlice(self.allocator, ",\"error\":{\"code\":");
        try response.print(self.allocator, "{d}", .{code});
        try response.appendSlice(self.allocator, ",\"message\":");
        try response.print(self.allocator, "{f}", .{std.json.fmt(message, .{})});
        try response.appendSlice(self.allocator, "}}");

        try self.writeRaw(response.items);
    }

    /// Send a null response.
    pub fn sendNullResponse(self: *Transport, id: types.JsonRpcMessage.Id) !void {
        var response: std.ArrayList(u8) = .empty;
        defer response.deinit(self.allocator);

        try response.appendSlice(self.allocator, "{\"jsonrpc\":\"2.0\",\"id\":");

        switch (id) {
            .integer => |i| try response.print(self.allocator, "{d}", .{i}),
            .string => |s| try response.print(self.allocator, "{f}", .{std.json.fmt(s, .{})}),
        }

        try response.appendSlice(self.allocator, ",\"result\":null}");

        try self.writeRaw(response.items);
    }

    /// Send a notification (no response expected).
    pub fn sendNotification(self: *Transport, method: []const u8, params: anytype) !void {
        var response: std.ArrayList(u8) = .empty;
        defer response.deinit(self.allocator);

        try response.appendSlice(self.allocator, "{\"jsonrpc\":\"2.0\",\"method\":");
        try response.print(self.allocator, "{f}", .{std.json.fmt(method, .{})});

        const T = @TypeOf(params);
        if (T != @TypeOf(null) and T != void) {
            try response.appendSlice(self.allocator, ",\"params\":");
            try response.print(self.allocator, "{f}", .{std.json.fmt(params, .{})});
        }

        try response.appendSlice(self.allocator, "}");

        try self.writeRaw(response.items);
    }

    fn writeRaw(self: *Transport, content: []const u8) !void {
        _ = self;
        var header_buf: [64]u8 = undefined;
        const header = std.fmt.bufPrint(&header_buf, "Content-Length: {d}\r\n\r\n", .{content.len}) catch unreachable;

        try sysWrite(header);
        try sysWrite(content);
    }
};
