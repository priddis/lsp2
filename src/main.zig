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
    const class =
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
    var ast = try Parser.parse(class, &string_table, gpa);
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
        \\  Type(void)
        \\  PublicStaticMethodDecl(main)
        \\    Block({)
        \\  Type(Long)
        \\  PrivateFieldDecl(c)
        \\    Literal(1L)
    ;
    try std.testing.expectEqualStrings(expected, buf[0..expected.len]);
}

test "operator_precedence" {
    const gpa = std.testing.allocator;
    var buf: [1024 * 10]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    const class =
        \\public class Arithmetic {
        \\    public int addThenMultiply() {
        \\        return 1 + 2 * 3;
        \\    }
        \\    public int multiplyThenAdd() {
        \\        return 2 * 3 + 1;
        \\    }
        \\}
    ;
    var ast = try Parser.parse(class, &string_table, gpa);
    defer ast.deinit();
    try ast.print(&w);
    const expected =
        \\PublicClassDecl(Arithmetic)
        \\  Type(int)
        \\  PublicMethodDecl(addThenMultiply)
        \\    Block({)
        \\      ReturnStatement(return)
        \\        Literal(1)
        \\        BinaryOp(1 +)
        \\        Literal(2)
        \\        BinaryOp(2 *)
        \\        Literal(3)
        \\  Type(int)
        \\  PublicMethodDecl(multiplyThenAdd)
        \\    Block({)
        \\      ReturnStatement(return)
        \\        Literal(2)
        \\        BinaryOp(2 *)
        \\        Literal(3)
        \\        BinaryOp(3 +)
        \\        Literal(1)
    ;
    try std.testing.expectEqualStrings(expected, buf[0..expected.len]);
}

test "static_members" {
    const gpa = std.testing.allocator;
    var buf: [1024 * 10]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    const mainClass =
        \\public class Utilities {
        \\    public static int count = 0;
        \\    private static int limit = 100;
        \\    protected static void reset() {
        \\    }
        \\    private static int getValue() {
        \\        return 42;
        \\    }
        \\}
    ;
    var ast = try Parser.parse(mainClass, &string_table, gpa);
    defer ast.deinit();
    try ast.print(&w);
    const expected =
        \\PublicClassDecl(Utilities)
        \\  Type(int)
        \\  PublicStaticFieldDecl(count)
        \\    Literal(0)
        \\  Type(int)
        \\  PrivateStaticFieldDecl(limit)
        \\    Literal(100)
        \\  Type(void)
        \\  ProtectedStaticMethodDecl(reset)
        \\    Block({)
        \\  Type(int)
        \\  PrivateStaticMethodDecl(getValue)
        \\    Block({)
        \\      ReturnStatement(return)
        \\        Literal(42)
    ;
    try std.testing.expectEqualStrings(expected, buf[0..expected.len]);
}

test "string_literals" {
    const gpa = std.testing.allocator;
    var buf: [1024 * 10]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    const mainClass =
        \\public class StringTest {
        \\    private String message = "hello";
        \\    public String getMessage() {
        \\        return "world";
        \\    }
        \\}
    ;
    var ast = try Parser.parse(mainClass, &string_table, gpa);
    defer ast.deinit();
    try ast.print(&w);
    const expected =
        \\PublicClassDecl(StringTest)
        \\  Type(String)
        \\  PrivateFieldDecl(message)
        \\    Literal(hello)
        \\  Type(String)
        \\  PublicMethodDecl(getMessage)
        \\    Block({)
        \\      ReturnStatement(return)
        \\        Literal(world)
    ;
    try std.testing.expectEqualStrings(expected, buf[0..expected.len]);
}
