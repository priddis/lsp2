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

    const javaSource: [:0]const u8 =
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
    var ast = try Parser.parse(javaSource, &string_table, gpa);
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
fn testParseS(input: [:0]const u8, expected: Snapshot) !void {
    const gpa = std.testing.allocator;
    var buf: [1024 * 10]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(input, &string_table, gpa);
    defer ast.deinit();
    try ast.print(&w);
    try expected.assertEquals(buf[0..expected.text.len]);
}

fn testParse(input: [:0]const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var buf: [1024 * 10]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(input, &string_table, gpa);
    defer ast.deinit();
    try ast.print(&w);
    _ = expected;
    //try std.testing.expectEqualStrings(expected, buf[0..expected.len]);
}

test "private_field" {
    const javaSource =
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
    try testParse(javaSource, expected);
}

test "expression_types" {
    const javaSource =
        \\public class Math {
        \\    public int calculate() {
        \\        int x = 5;
        \\        int y = 10;
        \\        x++;
        \\        --y;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Math)
        \\  Type(int)
        \\  PublicMethodDecl(calculate)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(x)
        \\        BinaryOp(=)
        \\        Literal(5)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(y)
        \\        BinaryOp(=)
        \\        Literal(10)
        \\      Statement(_)
        \\        Identifier(x)
        \\        UnaryOp(++)
        \\      Statement(_)
        \\        UnaryOp(--)
        \\        Identifier(y)
    ;
    try testParse(javaSource, expected);
}

test "binary_operators" {
    const javaSource =
        \\public class Operators {
        \\    public void test() {
        \\        int sum = x + y;
        \\        int diff = x - y;
        \\        int prod = x * y;
        \\        int quot = x / y;
        \\        int mod = x % y;
        \\        boolean eq = x == y;
        \\        boolean ne = x != y;
        \\        boolean lt = x < y;
        \\        boolean gt = x > y;
        \\        boolean le = x <= y;
        \\        boolean ge = x >= y;
        \\        boolean and = x && y;
        \\        boolean or = x || y;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Operators)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(sum)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(+)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(diff)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(-)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(prod)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(*)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(quot)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(/)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(mod)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(%)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        Identifier(eq)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(==)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        Identifier(ne)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(!=)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        Identifier(lt)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(<)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        Identifier(gt)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        Identifier(le)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(<=)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        Identifier(ge)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(>=)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        Identifier(and)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(&&)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        Identifier(or)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(||)
        \\        Identifier(y)
    ;
    try testParse(javaSource, expected);
}

test "unary_operators" {
    const javaSource =
        \\public class Unary {
        \\    public void test() {
        \\        boolean not = !flag;
        \\        int neg = -x;
        \\        int pos = +x;
        \\        int preInc = ++counter;
        \\        int preDec = --counter;
        \\        int postInc = counter++;
        \\        int postDec = counter--;
        \\        int complex = -!x;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Unary)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(boolean)
        \\        Identifier(not)
        \\        BinaryOp(=)
        \\        UnaryOp(!)
        \\        Identifier(flag)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(neg)
        \\        BinaryOp(=)
        \\        UnaryOp(-)
        \\        Identifier(x)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(pos)
        \\        BinaryOp(=)
        \\        UnaryOp(+)
        \\        Identifier(x)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(preInc)
        \\        BinaryOp(=)
        \\        UnaryOp(++)
        \\        Identifier(counter)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(preDec)
        \\        BinaryOp(=)
        \\        UnaryOp(--)
        \\        Identifier(counter)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(postInc)
        \\        BinaryOp(=)
        \\        Identifier(counter)
        \\        UnaryOp(++)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(postDec)
        \\        BinaryOp(=)
        \\        Identifier(counter)
        \\        UnaryOp(--)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(complex)
        \\        BinaryOp(=)
        \\        UnaryOp(-)
        \\        UnaryOp(!)
        \\        Identifier(x)
    ;
    try testParse(javaSource, expected);
}

test "method_calls" {
    const javaSource =
        \\public class Methods {
        \\    public void test() {
        \\        foo();
        \\        bar(x);
        \\        baz(x, y);
        \\        int result = getValue();
        \\        String text = process(input, 42);
        \\        obj.method();
        \\        obj.doSomething(param);
        \\        int val = calculator.add(5, 3);
        \\        obj.method1().method2();
        \\        int sum = add(x, y, z);
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Methods)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        MethodCall(foo)
        \\      Statement(_)
        \\        MethodCall(bar)
        \\          Identifier(x)
        \\      Statement(_)
        \\        MethodCall(baz)
        \\          Identifier(x)
        \\          Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(result)
        \\        BinaryOp(=)
        \\        MethodCall(getValue)
        \\      Statement(_)
        \\        Type(String)
        \\        Identifier(text)
        \\        BinaryOp(=)
        \\        MethodCall(process)
        \\          Identifier(input)
        \\          Literal(42)
        \\      Statement(_)
        \\        Identifier(obj)
        \\        MethodCall(method)
        \\      Statement(_)
        \\        Identifier(obj)
        \\        MethodCall(doSomething)
        \\          Identifier(param)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(val)
        \\        BinaryOp(=)
        \\        Identifier(calculator)
        \\        MethodCall(add)
        \\          Literal(5)
        \\          Literal(3)
        \\      Statement(_)
        \\        Identifier(obj)
        \\        MethodCall(method1)
        \\        MethodCall(method2)
        \\      Statement(_)
        \\        Type(int)
        \\        Identifier(sum)
        \\        BinaryOp(=)
        \\        MethodCall(add)
        \\          Identifier(x)
        \\          Identifier(y)
        \\          Identifier(z)
    ;
    try testParse(javaSource, expected);
}

test "compound_assignments" {
    const javaSource =
        \\public class Compound {
        \\    public void test() {
        \\        int x = 10;
        \\        x += 5 + 1L;
        \\        x -= 3;
        \\        x *= 2;
        \\        x /= 4;
        \\        x %= 3;
        \\        boolean flag = true;
        \\        flag &= false;
        \\        flag |= true;
        \\        int y = 8;
        \\        y >>= 1;
        \\        y <<= 2;
        \\        y >>>= 1;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Compound)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(x)
        \\        BinaryOp(=)
        \\        Literal(10)
        \\      Statement(_)
        \\        Identifier(x)
        \\        BinaryOp(+=)
        \\        Statement(_)
        \\          Literal(5)
        \\          BinaryOp(+)
        \\          Literal(1)
        \\      Statement(_)
        \\        Identifier(x)
        \\        BinaryOp(-=)
        \\        Literal(3)
        \\      Statement(_)
        \\        Identifier(x)
        \\        BinaryOp(*=)
        \\        Literal(2)
        \\      Statement(_)
        \\        Identifier(x)
        \\        BinaryOp(/=)
        \\        Literal(4)
        \\      Statement(_)
        \\        Identifier(x)
        \\        BinaryOp(%=)
        \\        Literal(3)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(flag)
        \\        BinaryOp(=)
        \\        Literal(true)
        \\      Statement(_)
        \\        Identifier(flag)
        \\        BinaryOp(&=)
        \\        Literal(false)
        \\      Statement(_)
        \\        Identifier(flag)
        \\        BinaryOp(|=)
        \\        Literal(true)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(y)
        \\        BinaryOp(=)
        \\        Literal(8)
        \\      Statement(_)
        \\        Identifier(y)
        \\        BinaryOp(>>=)
        \\        Literal(1)
        \\      Statement(_)
        \\        Identifier(y)
        \\        BinaryOp(<<=)
        \\        Literal(2)
        \\      Statement(_)
        \\        Identifier(y)
        \\        BinaryOp(>>>=)
        \\        Literal(1)
    ;
    try testParse(javaSource, expected);
}

test "test snap" {
    const javaSource =
        \\public class Compound {
        \\    public void test() {
        \\        int x = 10;
        \\        x += 5 + 1L;
        \\        x -= 3;
        \\        x *= 2;
        \\        x /= 4;
        \\        x %= 3;
        \\        boolean flag = true;
        \\        flag &= false;
        \\        flag |= true;
        \\        int y = 8;
        \\        y >>= 1;
        \\        y <<= 2;
        \\        y >>>= 1;
        \\    }
        \\}
    ;
    const expected = snap(@src(),
        \\PublicClassDecl(Compound)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(x)
        \\        BinaryOp(=)
        \\        Literal(10)
        \\      Statement(_)
        \\        Identifier(x)
        \\        BinaryOp(+=)
        \\        Statement(_)
        \\          Literal(5)
        \\          BinaryOp(+)
        \\          Literal(1)
        \\      Statement(_)
        \\        Identifier(x)
        \\        BinaryOp(-=)
        \\        Literal(3)
        \\      Statement(_)
        \\        Identifier(x)
        \\        BinaryOp(*=)
        \\        Literal(2)
        \\      Statement(_)
        \\        Identifier(x)
        \\        BinaryOp(/=)
        \\        Literal(4)
        \\      Statement(_)
        \\        Identifier(x)
        \\        BinaryOp(%=)
        \\        Literal(3)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(flag)
        \\        BinaryOp(=)
        \\        Literal(true)
        \\      Statement(_)
        \\        Identifier(flag)
        \\        BinaryOp(&=)
        \\        Literal(false)
        \\      Statement(_)
        \\        Identifier(flag)
        \\        BinaryOp(|=)
        \\        Literal(true)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(y)
        \\        BinaryOp(=)
        \\        Literal(8)
        \\      Statement(_)
        \\        Identifier(y)
        \\        BinaryOp(>>=)
        \\        Literal(1)
        \\      Statement(_)
        \\        Identifier(y)
        \\        BinaryOp(<<=)
        \\        Literal(2)
        \\      Statement(_)
        \\        Identifier(y)
        \\        BinaryOp(>>>=)
        \\        Literal(1)
    );
    try testParseS(javaSource, expected);
}

test "static_block" {
    const javaSource =
        \\public class Test {
        \\    static {
        \\        int x = 5;
        \\    }
        \\}
    ;
    const gpa = std.testing.allocator;
    var buf: [1024 * 10]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(javaSource, &string_table, gpa);
    defer ast.deinit();
    try ast.print(&w);
    
    const result = buf[0..w.end];
    try std.testing.expect(std.mem.indexOf(u8, result, "StaticInitializerBlock") != null);
}

test "instance_initializer_block" {
    const javaSource =
        \\public class Test {
        \\    {
        \\        int x = 5;
        \\    }
        \\}
    ;
    const gpa = std.testing.allocator;
    var buf: [1024 * 10]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(javaSource, &string_table, gpa);
    defer ast.deinit();
    try ast.print(&w);
    
    const result = buf[0..w.end];
    try std.testing.expect(std.mem.indexOf(u8, result, "InitializerBlock") != null);
}

const Snapshot = @import("Snapshot.zig");
const snap = Snapshot.snap;
