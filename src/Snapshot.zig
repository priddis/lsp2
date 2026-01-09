const std = @import("std");
const Units = @import("Units.zig");

source_location: std.builtin.SourceLocation,
expected: []const u8,

const Snapshot = @This();

pub fn assertEquals(s: Snapshot, in: []const u8) !void {
    s.expectEqualStrings(in) catch |e| {
        //if (e == error.TestExpectedEqual and std.process.Environ.containsConstant("SnapshotUpdate")) {
        if (false) {
            var src_dir = try std.fs.cwd().openDir("src", .{});
            defer src_dir.close();

            var source_file = src_dir.openFile(s.source_location.file, .{ .mode = .read_write }) catch std.debug.panic("file to update '{s}'\n", .{s.source_location.file});
            defer source_file.close();
            var buf: [20 * 1024]u8 = undefined;
            const bytes_read = try source_file.readAll(&buf);
            std.debug.assert(bytes_read < buf.len);
            const file_text = buf[0..bytes_read];
            var line_number: usize = 1;
            const snap_line_index: usize = search_for_snap: {
                for (file_text, 0..) |c, i| {
                    if (c == '\n') line_number += 1;
                    if (line_number == s.source_location.line) break :search_for_snap i;
                } else std.debug.panic("No line found\n", .{});
            };
            const snap_index = snap_line_index + s.source_location.column;
            std.debug.print("\"{s}\"\n", .{file_text[snap_index .. snap_index + 7]});
            std.debug.assert(std.mem.eql(u8, file_text[snap_index .. snap_index + 7], "@src(),"));
            const start = snap_index + 7;
            const end = std.mem.indexOf(u8, file_text, ")").?;
            std.debug.assert(std.mem.eql(u8, file_text[snap_index .. snap_index + 7], "@src(),"));
            var newline_splits = std.mem.splitScalar(u8, in, '\n');

            var wbuf: [4 * 1024]u8 = undefined;
            var w = source_file.writer(&wbuf);
            var writer = &w.interface;
            try writer.writeAll(file_text[0..start]);

            try writer.writeAll("\n\\\\");
            try writer.writeAll(newline_splits.first());

            while (newline_splits.next()) |line| {
                try writer.writeAll("\n\\\\");
                try writer.writeAll(line);
            }
            try writer.writeAll("\n");
            try writer.writeAll(file_text[end..]);

            //const updated_test = try writer.toOwnedSlice();
            try writer.flush();
            //defer std.testing.allocator.free(updated_test);
            //std.debug.print("Update is: \n {s} \n", .{updated_test});
            return;
        }

        return e;
    };
}

fn expectEqualStrings(s: Snapshot, actual: []const u8) !void {
    if (std.mem.indexOfDiff(u8, actual, s.expected)) |diff_index| {
        std.debug.print("\n====== expected this output: =========\n", .{});
        std.debug.print("{s}", .{s.expected});
        std.debug.print("\n======== instead found this: =========\n", .{});
        std.debug.print("{s}", .{actual});
        std.debug.print("\n======================================\n", .{});

        var diff_line_number: usize = 1;
        for (s.expected[0..diff_index]) |value| {
            if (value == '\n') diff_line_number += 1;
        }
        std.debug.print("First difference occurs on line {d}:\n", .{s.source_location.line + diff_line_number});
        return error.TestExpectedEqual;
    }
}

pub fn snap(
    source_location: std.builtin.SourceLocation,
    text: []const u8,
) Snapshot {
    return .{
        .source_location = source_location,
        .expected = text,
    };
}
