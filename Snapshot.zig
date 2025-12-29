const std = @import("std");
const Units = @import("units.zig");

source_location: std.builtin.SourceLocation,
text: []const u8,

const Snapshot = @This();

pub fn expect(s: Snapshot, in: []const u8) !void {
    std.testing.expectEqualStrings(s.text, in) catch |e| {
        if (e == error.TestExpectedEqual and std.process.hasEnvVarConstant("SnapshotUpdate")) {
            var f = try std.fs.cwd().openFile(s.source_location.file);
            var buf: [10 * 1024]u8 = undefined;
            const file_text = try f.reader().initInterface(&buf).readAlloc(std.testing.allocator);
            defer std.testing.allocator.free(file_text);
            var line: usize = 1;
            for (file_text, 0..) |c, i| {
                if (c == '\n') line += 1;
                if (line == s.source_location.line) break i;
            }
        }

        return e;
    };
}

fn expectEqualStrings(s: Snapshot, actual: []const u8, expected: []const u8) !void {
    if (std.mem.indexOfDiff(u8, actual, expected)) |diff_index| {
        std.debug.print("\n====== expected this output: =========\n", .{});
        std.debug.print(expected);
        std.debug.print("\n======== instead found this: =========\n", .{});
        std.debug.print(actual);
        std.debug.print("\n======================================\n", .{});

        var diff_line_number: usize = 1;
        for (expected[0..diff_index]) |value| {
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
        .text = text,
    };
}
