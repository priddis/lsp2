const std = @import("std");

pub fn main() !void {
    std.debug.print("hello requested {d}", .{});
}

test {
    const s = @import("Snapshot.zig").snap(@src(),
\\actual_input\\actual_input\\actual_input\\actual_input
);

pub fn main() !void {
    std.debug.print("hello requested {d}", .{});
}

test {
    const s = @import("Snapshot.zig").snap(@src(),
        \\actual_input
        \\actual_input
        \\actual_input
    );
    try s.assertEquals(
        \\actual_input
        \\actual_input
        \\actual_input
        \\actual_input
    );
}
