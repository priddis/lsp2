const std = @import("std");
const types = @import("types.zig");
const log = std.log;

allocator: std.mem.Allocator,
io: std.Io,

// Caller must free with parsed.deinit().
// `reader` must persist across calls so its buffered bytes (which may include
// the start of the next message) are not dropped between messages.
pub fn readMessage(gpa: std.mem.Allocator, reader: *std.Io.Reader) !std.json.Parsed(std.json.Value) {
    // Read "Content-Length: N\r\n"
    const header = try reader.takeDelimiterInclusive('\n');
    const prefix = "Content-Length: ";
    if (!std.mem.startsWith(u8, header, prefix)) return error.InvalidHeader;
    const len_str = std.mem.trimEnd(u8, header[prefix.len..], "\r\n");
    const content_length = try std.fmt.parseInt(usize, len_str, 10);

    // Consume the blank separator line ("\r\n")
    _ = try reader.takeDelimiterInclusive('\n');

    // Read exactly content_length bytes — LSP bodies have no trailing newline
    const body = try reader.readAlloc(gpa, content_length);
    defer gpa.free(body);

    return std.json.parseFromSlice(
        std.json.Value,
        gpa,
        body,
        .{ .allocate = .alloc_always },
    );
}

pub fn sendResponse(io: std.Io, gpa: std.mem.Allocator, id: types.JsonRpcMessage.Id, result: anytype) !void {
    var response: std.ArrayList(u8) = .empty;
    defer response.deinit(gpa);

    try response.appendSlice(gpa, "{\"jsonrpc\":\"2.0\",\"id\":");

    switch (id) {
        .integer => |i| try response.print(gpa, "{d}", .{i}),
        .string => |s| try response.print(gpa, "{f}", .{std.json.fmt(s, .{})}),
    }

    try response.appendSlice(gpa, ",\"result\":");
    try response.print(gpa, "{f}", .{std.json.fmt(result, .{})});
    try response.appendSlice(gpa, "}");

    try send(io, response.items);
}

/// Send an error response.
pub fn sendError(io: std.Io, gpa: std.mem.Allocator, id: ?types.JsonRpcMessage.Id, code: i32, message: []const u8) !void {
    var response: std.ArrayList(u8) = .empty;
    defer response.deinit(gpa);

    try response.appendSlice(gpa, "{\"jsonrpc\":\"2.0\",\"id\":");

    if (id) |i| {
        switch (i) {
            .integer => |n| try response.print(gpa, "{d}", .{n}),
            .string => |s| try response.print(gpa, "{f}", .{std.json.fmt(s, .{})}),
        }
    } else {
        try response.appendSlice(gpa, "null");
    }

    try response.appendSlice(gpa, ",\"error\":{\"code\":");
    try response.print(gpa, "{d}", .{code});
    try response.appendSlice(gpa, ",\"message\":");
    try response.print(gpa, "{f}", .{std.json.fmt(message, .{})});
    try response.appendSlice(gpa, "}}");

    try send(io, response.items);
}

pub fn sendNullResponse(io: std.Io, gpa: std.mem.Allocator, id: types.JsonRpcMessage.Id) !void {
    var response: std.ArrayList(u8) = .empty;
    defer response.deinit(gpa);

    try response.appendSlice(gpa, "{\"jsonrpc\":\"2.0\",\"id\":");

    switch (id) {
        .integer => |i| try response.print(gpa, "{d}", .{i}),
        .string => |s| try response.print(gpa, "{f}", .{std.json.fmt(s, .{})}),
    }

    try response.appendSlice(gpa, ",\"result\":null}");

    try send(io, response.items);
}

pub fn sendNotification(io: std.Io, gpa: std.mem.Allocator, method: []const u8, params: anytype) !void {
    var response: std.ArrayList(u8) = .empty;
    defer response.deinit(gpa);

    try response.appendSlice(gpa, "{\"jsonrpc\":\"2.0\",\"method\":");
    try response.print(gpa, "{f}", .{std.json.fmt(method, .{})});

    const T = @TypeOf(params);
    if (T != @TypeOf(null) and T != void) {
        try response.appendSlice(gpa, ",\"params\":");
        try response.print(gpa, "{f}", .{std.json.fmt(params, .{})});
    }

    try response.appendSlice(gpa, "}");

    try send(io, response.items);
}

fn send(io: std.Io, content: []const u8) !void {
    var header_buf: [64]u8 = undefined;
    const header = std.fmt.bufPrint(&header_buf, "Content-Length: {d}\r\n\r\n", .{content.len}) catch unreachable;

    var write_buf: [1024]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writer(io, &write_buf);
    const writer = &stdout_writer.interface;
    try writer.writeAll(header);
    try writer.writeAll(content);
    try writer.flush();
}

// Prepends LSP `Content-Length`  Caller owns the returned slice.
pub fn lspRequest(gpa: std.mem.Allocator, json: []const u8) []u8 {
    return std.fmt.allocPrint(gpa, "Content-Length: {d}\r\n\r\n{s}", .{ json.len, json }) catch unreachable;
}

const expect = std.testing.expect;

test "init lsp request" {
    const req = lspRequest(std.testing.allocator, "{\"jsonrpc\":\"2.0\",\"method\":\"initialize\",\"id\":1,\"params\":{\"trace\":\"off\",\"processId\":2729,\"capabilities\":[],\"workspaceFolders\":null,\"rootUri\":null,\"rootPath\":null,\"clientInfo\":{\"version\":\"0.10.0-dev+Homebrew\",\"name\":\"Neovim\"}}}\n");
    var reader = std.Io.Reader.fixed(req);
    const parsed = try readMessage(std.testing.allocator, &reader);
    const jsonrpc = parsed.value.object.get("jsonrpc") orelse @panic("Missing process Id");
    try std.testing.expectEqualStrings("2.0", jsonrpc.string);
    parsed.deinit();
    std.testing.allocator.free(req);
}
