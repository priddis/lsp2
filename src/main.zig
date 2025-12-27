const std = @import("std");
const StringTable = @import("StringTable.zig");
const Tokenizer = @import("Tokenizer.zig");
const Parser = @import("Parser.zig");
const Ast = @import("Ast.zig");

var debug_allocator: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .{ .requested_memory_limit = 4000 };

pub fn main() !void {
    const gpa, _ = gpa: {
        break :gpa switch (@import("builtin").mode) {
            .Debug, .ReleaseSafe => .{ debug_allocator.allocator(), true },
            .ReleaseFast, .ReleaseSmall => .{ std.heap.smp_allocator, false },
        };
    };
    defer std.debug.print("memory requested {d}", .{debug_allocator.total_requested_bytes});

    const mainClass: [:0]const u8 =
        \\package com.mp;
        \\import java.util.ArrayList;
        \\import java.concurrent;
        \\
        \\public class Main {
        \\
        \\            public static void main() {
        \\
        \\            }
        \\
        \\            private Long c = 1L;
        \\
        \\            private Integer add(int a, float b) {
        \\                return a + b + c;
        \\
        \\            }
        \\
        \\
        \\}
    ;

    var string_table = StringTable.init(gpa);
    var ast = try Parser.parse(mainClass, &string_table, gpa);
    defer ast.deinit();
    var stdout_buffer: [1024]u8 = undefined;
    var stdout = std.fs.File.stdout().writer(&stdout_buffer);
    try ast.print(&stdout.interface);
    return;
}
pub fn mb(comptime bytes: usize) usize {
    return bytes * 1024 * 1024;
}

fn split_tokenize(buf: []const u8, string_table: *StringTable) !void {
    var spliterator = std.mem.splitScalar(u8, buf, ' ');
    while (spliterator.next()) |string| {
        _ = try string_table.put(string);
    }
}

test "private_field" {
    const gpa = std.testing.allocator;
    var buf: [1024 * 10]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    const mainClass =
        \\package com.mp;
        \\import java.util.ArrayList;
        \\import java.concurrent;
        \\
        \\public class Main {
        \\
        \\            public static void main() {
        \\
        \\            }
        \\
        \\            private Long c = 1L;
        \\}
    ;
    var ast = try Parser.parse(mainClass, &string_table, gpa);
    defer ast.deinit();
    try ast.print(&w);
    const expected =
        \\PackageDecl(package)
        \\  Identifier(com)
        \\  Identifier(mp)
        \\ImportDecl(import)
        \\  Identifier(java)
        \\  Identifier(util)
        \\  Identifier(ArrayList)
        \\ImportDecl(import)
        \\  Identifier(java)
        \\  Identifier(concurrent)
        \\PublicClassDecl(Main)
        \\  PublicMethodDecl(main)
        \\    Type(void)
        \\    Block({)
        \\  PrivateFieldDecl(c)
        \\    Type(Long)
        \\    Literal(1L)
    ;
    try std.testing.expectEqualStrings(expected, buf[0..expected.len]);
}
