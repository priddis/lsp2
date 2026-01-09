pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    //var debug_allocator: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .{ .requested_memory_limit = 4000 };
    //var debug_allocator: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .{};
    //const gpa, _ = gpa: {
    //    break :gpa switch (@import("builtin").mode) {
    //        .Debug, .ReleaseSafe => .{ debug_allocator.allocator(), true },
    //        .ReleaseFast, .ReleaseSmall => .{ std.heap.smp_allocator, false },
    //    };
    //};
    //defer std.debug.print("memory requested {d}\n", .{debug_allocator.total_requested_bytes});
    const project = "/var/home/mp/code/openjdk-jdk11/src/";

    var project_dir = try std.Io.Dir.openDirAbsolute(io, project, .{ .iterate = true });
    defer project_dir.close(io);

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();

    var walker = try project_dir.walk(gpa);
    while (walker.next(io) catch |e| std.debug.panic("Error walking {s}\n", .{@errorName(e)})) |entry| {
        if (entry.kind == .file and
            entry.basename.len > 5 and
            std.mem.eql(u8, ".java", entry.basename[entry.basename.len - 5 ..]))
        {
            std.debug.print("{s}\n", .{entry.basename});
            const source_file_text: [:0]const u8 = @ptrCast(entry.dir.readFileAllocOptions(io, entry.basename, gpa, .unlimited, .@"1", 0) catch |e| std.debug.panic("Could not read file {s} because {s}", .{ entry.path, @errorName(e) }));

            //const uri = try std.mem.concat(gpa, u8, &.{ "file://", project, "/", entry.path }); //TODO, use fs.join function
            const ast = try Parser.parse(source_file_text, &string_table, gpa, entry.basename);
            _ = ast;
        }
        //if (entry.kind == .directory) {
        //    const rlpath = try std.fs.path.relative(gpa, project, entry.path);
        //    const rlpathz = try gpa.dupeZ(u8, rlpath);
        //    std.debug.print("watching directory {s}\n", .{rlpathz});
        //}
    }
}

fn split_tokenize(buf: []const u8, string_table: *StringTable) !void {
    var spliterator = std.mem.splitScalar(u8, buf, ' ');
    while (spliterator.next()) |string| {
        _ = try string_table.put(string);
    }
}
fn testParseS(input: [:0]const u8, snapshot: Snapshot) !void {
    const gpa = std.testing.allocator;
    var buf: [1024 * 10]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(input, &string_table, gpa, "testfile");
    defer ast.deinit();
    try ast.print(&w);
    try snapshot.assertEquals(buf[0..snapshot.expected.len]);
}

fn testParse(input: [:0]const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var buf: [1024 * 10]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(input, &string_table, gpa, "src/main.zig");
    defer ast.deinit();
    try ast.print(&w);
    try std.testing.expectEqualStrings(expected, buf[0 .. w.end - 1]);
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
        \\        LocalVariableDeclaration(x)
        \\        BinaryOp(=)
        \\        Literal(5)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(y)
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
        \\        LocalVariableDeclaration(sum)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(+)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(diff)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(-)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(prod)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(*)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(quot)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(/)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(mod)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(%)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(eq)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(==)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(ne)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(!=)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(lt)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(<)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(gt)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(le)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(<=)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(ge)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(>=)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(and)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(&&)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(or)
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
        \\        LocalVariableDeclaration(not)
        \\        BinaryOp(=)
        \\        UnaryOp(!)
        \\        Identifier(flag)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(neg)
        \\        BinaryOp(=)
        \\        UnaryOp(-)
        \\        Identifier(x)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(pos)
        \\        BinaryOp(=)
        \\        UnaryOp(+)
        \\        Identifier(x)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(preInc)
        \\        BinaryOp(=)
        \\        UnaryOp(++)
        \\        Identifier(counter)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(preDec)
        \\        BinaryOp(=)
        \\        UnaryOp(--)
        \\        Identifier(counter)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(postInc)
        \\        BinaryOp(=)
        \\        Identifier(counter)
        \\        UnaryOp(++)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(postDec)
        \\        BinaryOp(=)
        \\        Identifier(counter)
        \\        UnaryOp(--)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(complex)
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
        \\        LocalVariableDeclaration(result)
        \\        BinaryOp(=)
        \\        MethodCall(getValue)
        \\      Statement(_)
        \\        Type(String)
        \\        LocalVariableDeclaration(text)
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
        \\        LocalVariableDeclaration(val)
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
        \\        LocalVariableDeclaration(sum)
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
        \\        x += 5 + 1;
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
        \\        Literal(5)
        \\        BinaryOp(+)
        \\        Literal(1)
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
        \\        Literal(5)
        \\        BinaryOp(+)
        \\        Literal(1L)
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

// Phase 1: If/Else Statements

test "if_simple" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        if (x > 5) {
        \\            x = 10;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      If(if)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Literal(5)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(x)
        \\            BinaryOp(=)
        \\            Literal(10)
    ;
    try testParse(javaSource, expected);
}

test "if_else" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        if (x > 5) {
        \\            x = 10;
        \\        } else {
        \\            x = 0;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      If(if)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Literal(5)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(x)
        \\            BinaryOp(=)
        \\            Literal(10)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(x)
        \\            BinaryOp(=)
        \\            Literal(0)
    ;
    try testParse(javaSource, expected);
}

test "if_else_if_else" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        if (x > 10) {
        \\            x = 10;
        \\        } else if (x > 5) {
        \\            x = 5;
        \\        } else {
        \\            x = 0;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      If(if)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Literal(10)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(x)
        \\            BinaryOp(=)
        \\            Literal(10)
        \\        If(if)
        \\          Identifier(x)
        \\          BinaryOp(>)
        \\          Literal(5)
        \\          Block({)
        \\            Statement(_)
        \\              Identifier(x)
        \\              BinaryOp(=)
        \\              Literal(5)
        \\          Block({)
        \\            Statement(_)
        \\              Identifier(x)
        \\              BinaryOp(=)
        \\              Literal(0)
    ;
    try testParse(javaSource, expected);
}

test "if_nested" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        if (x > 5) {
        \\            if (y < 10) {
        \\                z = x + y;
        \\            }
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      If(if)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Literal(5)
        \\        Block({)
        \\          If(if)
        \\            Identifier(y)
        \\            BinaryOp(<)
        \\            Literal(10)
        \\            Block({)
        \\              Statement(_)
        \\                Identifier(z)
        \\                BinaryOp(=)
        \\                Identifier(x)
        \\                BinaryOp(+)
        \\                Identifier(y)
    ;
    try testParse(javaSource, expected);
}

test "if_no_braces" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        if (x > 5)
        \\            x = 10;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      If(if)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Literal(5)
        \\        Statement(_)
        \\          Identifier(x)
        \\          BinaryOp(=)
        \\          Literal(10)
    ;
    try testParse(javaSource, expected);
}

test "if_complex_condition" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        if (x > 5 && y < 10 || z == 0) {
        \\            result = true;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      If(if)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Literal(5)
        \\        BinaryOp(&&)
        \\        Identifier(y)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        BinaryOp(||)
        \\        Identifier(z)
        \\        BinaryOp(==)
        \\        Literal(0)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(result)
        \\            BinaryOp(=)
        \\            Literal(true)
    ;
    try testParse(javaSource, expected);
}

// Phase 2: For Loops

test "for_traditional_simple" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        for (int i = 0; i < 10; i++) {
        \\            sum += i;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      ForLoop(for)
        \\        Statement(_)
        \\          Type(int)
        \\          LocalVariableDeclaration(i)
        \\          BinaryOp(=)
        \\          Literal(0)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Statement(_)
        \\          Identifier(i)
        \\          UnaryOp(++)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(sum)
        \\            BinaryOp(+=)
        \\            Identifier(i)
    ;
    try testParse(javaSource, expected);
}

test "for_no_braces" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        for (int i = 0; i < 10; i++)
        \\            sum += i;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      ForLoop(for)
        \\        Statement(_)
        \\          Type(int)
        \\          LocalVariableDeclaration(i)
        \\          BinaryOp(=)
        \\          Literal(0)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Statement(_)
        \\          Identifier(i)
        \\          UnaryOp(++)
        \\        Statement(_)
        \\          Identifier(sum)
        \\          BinaryOp(+=)
        \\          Identifier(i)
    ;
    try testParse(javaSource, expected);
}

test "for_no_initializer" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        for (; i < 10; i++) {
        \\            sum += i;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      ForLoop(for)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Statement(_)
        \\          Identifier(i)
        \\          UnaryOp(++)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(sum)
        \\            BinaryOp(+=)
        \\            Identifier(i)
    ;
    try testParse(javaSource, expected);
}

test "for_no_update" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        for (int i = 0; i < 10;) {
        \\            i += 2;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      ForLoop(for)
        \\        Statement(_)
        \\          Type(int)
        \\          LocalVariableDeclaration(i)
        \\          BinaryOp(=)
        \\          Literal(0)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(i)
        \\            BinaryOp(+=)
        \\            Literal(2)
    ;
    try testParse(javaSource, expected);
}

test "for_no_condition" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        for (int i = 0;; i++) {
        \\            if (i > 100) break;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      ForLoop(for)
        \\        Statement(_)
        \\          Type(int)
        \\          LocalVariableDeclaration(i)
        \\          BinaryOp(=)
        \\          Literal(0)
        \\        Statement(_)
        \\          Identifier(i)
        \\          UnaryOp(++)
        \\        Block({)
        \\          If(if)
        \\            Identifier(i)
        \\            BinaryOp(>)
        \\            Literal(100)
        \\            Break(break)
    ;
    try testParse(javaSource, expected);
}

test "for_enhanced" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        for (int item : array) {
        \\            sum += item;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      EnhancedForLoop(for)
        \\        Type(int)
        \\        LocalVariableDeclaration(item)
        \\        Identifier(array)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(sum)
        \\            BinaryOp(+=)
        \\            Identifier(item)
    ;
    try testParse(javaSource, expected);
}

test "for_enhanced_objects" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        for (String str : stringList) {
        \\            print(str);
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      EnhancedForLoop(for)
        \\        Type(String)
        \\        LocalVariableDeclaration(str)
        \\        Identifier(stringList)
        \\        Block({)
        \\          Statement(_)
        \\            MethodCall(print)
        \\              Identifier(str)
    ;
    try testParse(javaSource, expected);
}

test "for_nested" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        for (int i = 0; i < 10; i++) {
        \\            for (int j = 0; j < 10; j++) {
        \\                matrix[i][j] = i * j;
        \\            }
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      ForLoop(for)
        \\        Statement(_)
        \\          Type(int)
        \\          LocalVariableDeclaration(i)
        \\          BinaryOp(=)
        \\          Literal(0)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Statement(_)
        \\          Identifier(i)
        \\          UnaryOp(++)
        \\        Block({)
        \\          ForLoop(for)
        \\            Statement(_)
        \\              Type(int)
        \\              LocalVariableDeclaration(j)
        \\              BinaryOp(=)
        \\              Literal(0)
        \\            Identifier(j)
        \\            BinaryOp(<)
        \\            Literal(10)
        \\            Statement(_)
        \\              Identifier(j)
        \\              UnaryOp(++)
        \\            Block({)
        \\              Statement(_)
        \\                Identifier(matrix)
        \\                ArrayAccess([)
        \\                  Identifier(i)
        \\                ArrayAccess([)
        \\                  Identifier(j)
        \\                BinaryOp(=)
        \\                Identifier(i)
        \\                BinaryOp(*)
        \\                Identifier(j)
    ;
    try testParse(javaSource, expected);
}

// Phase 3: While Loops

test "annotations_basic" {
    const javaSource =
        \\public class Example {
        \\    @Override
        \\    public void test() {
        \\    }
        \\
        \\    @Deprecated
        \\    private int oldMethod() {
        \\        return 0;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Example)
        \\  Annotation(Override)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\  Annotation(Deprecated)
        \\  Type(int)
        \\  PrivateMethodDecl(oldMethod)
        \\    Block({)
        \\      Return(return)
        \\        Literal(0)
    ;
    try testParse(javaSource, expected);
}

test "annotations_with_args" {
    const javaSource =
        \\public class Config {
        \\    @SuppressWarnings("unchecked")
        \\    public void process() {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Config)
        \\  Annotation(SuppressWarnings)
        \\    Literal(unchecked)
        \\  Type(void)
        \\  PublicMethodDecl(process)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "comments_single_line" {
    const javaSource =
        \\public class Example {
        \\    // This is a single-line comment
        \\    public void test() {
        \\        // Another comment
        \\        int x = 5; // comment at end of line
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Example)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(x)
        \\        BinaryOp(=)
        \\        Literal(5)
    ;
    try testParse(javaSource, expected);
}

test "comments_multi_line" {
    const javaSource =
        \\public class Example {
        \\    /* This is a
        \\       multi-line comment */
        \\    public void test() {
        \\        /* comment */ int x = 5;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Example)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(x)
        \\        BinaryOp(=)
        \\        Literal(5)
    ;
    try testParse(javaSource, expected);
}

test "array_parameter" {
    const javaSource =
        \\public class Main {
        \\    public static void main(String[] args) {
        \\        int length = args.length;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Main)
        \\  Type(void)
        \\  PublicStaticMethodDecl(main)
        \\    Parameter(_)
        \\      ArrayType(String)
        \\      LocalVariableDeclaration(args)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(length)
        \\        BinaryOp(=)
        \\        Identifier(args)
        \\        FieldAccess(length)
    ;
    try testParse(javaSource, expected);
}

test "multiple_field_declarations" {
    const javaSource =
        \\public class MultiField {
        \\    int a, b;
        \\    String x, y, z;
        \\    private boolean flag1, flag2;
        \\}
    ;
    const expected =
        \\PublicClassDecl(MultiField)
        \\  Type(int)
        \\  DefaultFieldDecl(a)
        \\  DefaultFieldDecl(b)
        \\  Type(String)
        \\  DefaultFieldDecl(x)
        \\  DefaultFieldDecl(y)
        \\  DefaultFieldDecl(z)
        \\  Type(boolean)
        \\  PrivateFieldDecl(flag1)
        \\  PrivateFieldDecl(flag2)
    ;
    try testParse(javaSource, expected);
}

test "while_simple" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        while (i < 10) {
        \\            sum += i;
        \\            i++;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      WhileLoop(while)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(sum)
        \\            BinaryOp(+=)
        \\            Identifier(i)
        \\          Statement(_)
        \\            Identifier(i)
        \\            UnaryOp(++)
    ;
    try testParse(javaSource, expected);
}

test "while_no_braces" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        while (i < 10)
        \\            i++;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      WhileLoop(while)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Statement(_)
        \\          Identifier(i)
        \\          UnaryOp(++)
    ;
    try testParse(javaSource, expected);
}

test "while_complex_condition" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        while (x > 0 && !done) {
        \\            x--;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      WhileLoop(while)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Literal(0)
        \\        BinaryOp(&&)
        \\        UnaryOp(!)
        \\        Identifier(done)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(x)
        \\            UnaryOp(--)
    ;
    try testParse(javaSource, expected);
}

test "while_nested" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        while (i < 10) {
        \\            while (j < 10) {
        \\                j++;
        \\            }
        \\            i++;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      WhileLoop(while)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Block({)
        \\          WhileLoop(while)
        \\            Identifier(j)
        \\            BinaryOp(<)
        \\            Literal(10)
        \\            Block({)
        \\              Statement(_)
        \\                Identifier(j)
        \\                UnaryOp(++)
        \\          Statement(_)
        \\            Identifier(i)
        \\            UnaryOp(++)
    ;
    try testParse(javaSource, expected);
}

test "while_with_break" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        while (true) {
        \\            if (condition) break;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      WhileLoop(while)
        \\        Literal(true)
        \\        Block({)
        \\          If(if)
        \\            Identifier(condition)
        \\            Break(break)
    ;
    try testParse(javaSource, expected);
}

// Phase 4: Switch Statements

test "switch_basic" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        switch (day) {
        \\            case 1:
        \\                print("Monday");
        \\                break;
        \\            case 2:
        \\                print("Tuesday");
        \\                break;
        \\            default:
        \\                print("Other");
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Switch(switch)
        \\        Identifier(day)
        \\        CaseBlock(case)
        \\          Literal(1)
        \\          Statement(_)
        \\            MethodCall(print)
        \\              Literal(Monday)
        \\          Break(break)
        \\        CaseBlock(case)
        \\          Literal(2)
        \\          Statement(_)
        \\            MethodCall(print)
        \\              Literal(Tuesday)
        \\          Break(break)
        \\        DefaultBlock(default)
        \\          Statement(_)
        \\            MethodCall(print)
        \\              Literal(Other)
    ;
    try testParse(javaSource, expected);
}

test "switch_fallthrough" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        switch (x) {
        \\            case 1:
        \\            case 2:
        \\                result = "small";
        \\                break;
        \\            case 3:
        \\                result = "large";
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Switch(switch)
        \\        Identifier(x)
        \\        CaseBlock(case)
        \\          Literal(1)
        \\        CaseBlock(case)
        \\          Literal(2)
        \\          Statement(_)
        \\            Identifier(result)
        \\            BinaryOp(=)
        \\            Literal(small)
        \\          Break(break)
        \\        CaseBlock(case)
        \\          Literal(3)
        \\          Statement(_)
        \\            Identifier(result)
        \\            BinaryOp(=)
        \\            Literal(large)
    ;
    try testParse(javaSource, expected);
}

test "switch_nested" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        switch (outer) {
        \\            case 1:
        \\                switch (inner) {
        \\                    case 1:
        \\                        x = 1;
        \\                        break;
        \\                }
        \\                break;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Switch(switch)
        \\        Identifier(outer)
        \\        CaseBlock(case)
        \\          Literal(1)
        \\          Switch(switch)
        \\            Identifier(inner)
        \\            CaseBlock(case)
        \\              Literal(1)
        \\              Statement(_)
        \\                Identifier(x)
        \\                BinaryOp(=)
        \\                Literal(1)
        \\              Break(break)
        \\          Break(break)
    ;
    try testParse(javaSource, expected);
}

// Phase 5: Break and Continue Statements

test "break_in_for" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        for (int i = 0; i < 100; i++) {
        \\            if (i == 50) break;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      ForLoop(for)
        \\        Statement(_)
        \\          Type(int)
        \\          LocalVariableDeclaration(i)
        \\          BinaryOp(=)
        \\          Literal(0)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(100)
        \\        Statement(_)
        \\          Identifier(i)
        \\          UnaryOp(++)
        \\        Block({)
        \\          If(if)
        \\            Identifier(i)
        \\            BinaryOp(==)
        \\            Literal(50)
        \\            Break(break)
    ;
    try testParse(javaSource, expected);
}

test "break_in_while" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        while (true) {
        \\            if (condition) break;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      WhileLoop(while)
        \\        Literal(true)
        \\        Block({)
        \\          If(if)
        \\            Identifier(condition)
        \\            Break(break)
    ;
    try testParse(javaSource, expected);
}

test "continue_in_for" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        for (int i = 0; i < 10; i++) {
        \\            if (i % 2 == 0) continue;
        \\            sum += i;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      ForLoop(for)
        \\        Statement(_)
        \\          Type(int)
        \\          LocalVariableDeclaration(i)
        \\          BinaryOp(=)
        \\          Literal(0)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Statement(_)
        \\          Identifier(i)
        \\          UnaryOp(++)
        \\        Block({)
        \\          If(if)
        \\            Identifier(i)
        \\            BinaryOp(%)
        \\            Literal(2)
        \\            BinaryOp(==)
        \\            Literal(0)
        \\            Continue(continue)
        \\          Statement(_)
        \\            Identifier(sum)
        \\            BinaryOp(+=)
        \\            Identifier(i)
    ;
    try testParse(javaSource, expected);
}

test "continue_in_while" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        while (i < 100) {
        \\            if (skip(i)) {
        \\                i++;
        \\                continue;
        \\            }
        \\            process(i);
        \\            i++;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      WhileLoop(while)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(100)
        \\        Block({)
        \\          If(if)
        \\            MethodCall(skip)
        \\              Identifier(i)
        \\            Block({)
        \\              Statement(_)
        \\                Identifier(i)
        \\                UnaryOp(++)
        \\              Continue(continue)
        \\          Statement(_)
        \\            MethodCall(process)
        \\              Identifier(i)
        \\          Statement(_)
        \\            Identifier(i)
        \\            UnaryOp(++)
    ;
    try testParse(javaSource, expected);
}

// Phase 6: Complex Combinations

test "if_with_nested_loops" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        if (enabled) {
        \\            for (int i = 0; i < 10; i++) {
        \\                while (condition) {
        \\                    process();
        \\                }
        \\            }
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      If(if)
        \\        Identifier(enabled)
        \\        Block({)
        \\          ForLoop(for)
        \\            Statement(_)
        \\              Type(int)
        \\              LocalVariableDeclaration(i)
        \\              BinaryOp(=)
        \\              Literal(0)
        \\            Identifier(i)
        \\            BinaryOp(<)
        \\            Literal(10)
        \\            Statement(_)
        \\              Identifier(i)
        \\              UnaryOp(++)
        \\            Block({)
        \\              WhileLoop(while)
        \\                Identifier(condition)
        \\                Block({)
        \\                  Statement(_)
        \\                    MethodCall(process)
    ;
    try testParse(javaSource, expected);
}

test "switch_with_loops" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        switch (mode) {
        \\            case FAST:
        \\                for (int i = 0; i < items.length; i++) {
        \\                    process(items[i]);
        \\                }
        \\                break;
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Switch(switch)
        \\        Identifier(mode)
        \\        CaseBlock(case)
        \\          Identifier(FAST)
        \\          ForLoop(for)
        \\            Statement(_)
        \\              Type(int)
        \\              LocalVariableDeclaration(i)
        \\              BinaryOp(=)
        \\              Literal(0)
        \\            Identifier(i)
        \\            BinaryOp(<)
        \\            Identifier(items)
        \\            FieldAccess(length)
        \\            Statement(_)
        \\              Identifier(i)
        \\              UnaryOp(++)
        \\            Block({)
        \\              Statement(_)
        \\                MethodCall(process)
        \\                  Identifier(items)
        \\                  ArrayAccess([)
        \\                    Identifier(i)
        \\          Break(break)
    ;
    try testParse(javaSource, expected);
}

test "multiple_break_continue_different_scopes" {
    const javaSource =
        \\public class Control {
        \\    public void test() {
        \\        for (int i = 0; i < 10; i++) {
        \\            if (i % 2 == 0) continue;
        \\            for (int j = 0; j < 10; j++) {
        \\                if (data[i][j] == target) break;
        \\            }
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Control)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      ForLoop(for)
        \\        Statement(_)
        \\          Type(int)
        \\          LocalVariableDeclaration(i)
        \\          BinaryOp(=)
        \\          Literal(0)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Statement(_)
        \\          Identifier(i)
        \\          UnaryOp(++)
        \\        Block({)
        \\          If(if)
        \\            Identifier(i)
        \\            BinaryOp(%)
        \\            Literal(2)
        \\            BinaryOp(==)
        \\            Literal(0)
        \\            Continue(continue)
        \\          ForLoop(for)
        \\            Statement(_)
        \\              Type(int)
        \\              LocalVariableDeclaration(j)
        \\              BinaryOp(=)
        \\              Literal(0)
        \\            Identifier(j)
        \\            BinaryOp(<)
        \\            Literal(10)
        \\            Statement(_)
        \\              Identifier(j)
        \\              UnaryOp(++)
        \\            Block({)
        \\              If(if)
        \\                Identifier(data)
        \\                ArrayAccess([)
        \\                  Identifier(i)
        \\                ArrayAccess([)
        \\                  Identifier(j)
        \\                BinaryOp(==)
        \\                Identifier(target)
        \\                Break(break)
    ;
    try testParse(javaSource, expected);
}

// Phase 7: Literals

test "integer_decimal_literals" {
    const javaSource =
        \\public class Literals {
        \\    public void test() {
        \\        int a = 0;
        \\        int b = 123;
        \\        int c = 1000000;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Literals)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(a)
        \\        BinaryOp(=)
        \\        Literal(0)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(b)
        \\        BinaryOp(=)
        \\        Literal(123)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(c)
        \\        BinaryOp(=)
        \\        Literal(1000000)
    ;
    try testParse(javaSource, expected);
}

test "long_literals" {
    const javaSource =
        \\public class Literals {
        \\    public void test() {
        \\        long a = 1L;
        \\        long b = 1000l;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Literals)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(long)
        \\        LocalVariableDeclaration(a)
        \\        BinaryOp(=)
        \\        Literal(1L)
        \\      Statement(_)
        \\        Type(long)
        \\        LocalVariableDeclaration(b)
        \\        BinaryOp(=)
        \\        Literal(1000l)
    ;
    try testParse(javaSource, expected);
}

test "float_literals" {
    const javaSource =
        \\public class Literals {
        \\    public void test() {
        \\        float a = 1.5f;
        \\        float b = 0.5F;
        \\        float c = 1e5f;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Literals)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(float)
        \\        LocalVariableDeclaration(a)
        \\        BinaryOp(=)
        \\        Literal(1.5f)
        \\      Statement(_)
        \\        Type(float)
        \\        LocalVariableDeclaration(b)
        \\        BinaryOp(=)
        \\        Literal(0.5F)
        \\      Statement(_)
        \\        Type(float)
        \\        LocalVariableDeclaration(c)
        \\        BinaryOp(=)
        \\        Literal(1e5f)
    ;
    try testParse(javaSource, expected);
}

test "double_literals" {
    const javaSource =
        \\public class Literals {
        \\    public void test() {
        \\        double a = 1.5;
        \\        double b = 1.5d;
        \\        double c = 1.5D;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Literals)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(double)
        \\        LocalVariableDeclaration(a)
        \\        BinaryOp(=)
        \\        Literal(1.5)
        \\      Statement(_)
        \\        Type(double)
        \\        LocalVariableDeclaration(b)
        \\        BinaryOp(=)
        \\        Literal(1.5d)
        \\      Statement(_)
        \\        Type(double)
        \\        LocalVariableDeclaration(c)
        \\        BinaryOp(=)
        \\        Literal(1.5D)
    ;
    try testParse(javaSource, expected);
}

test "string_literals" {
    const javaSource =
        \\public class Literals {
        \\    public void test() {
        \\        String a = "hello";
        \\        String b = "";
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Literals)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(String)
        \\        LocalVariableDeclaration(a)
        \\        BinaryOp(=)
        \\        Literal(hello)
        \\      Statement(_)
        \\        Type(String)
        \\        LocalVariableDeclaration(b)
        \\        BinaryOp(=)
        \\        Literal()
    ;
    try testParse(javaSource, expected);
}

test "null_literal" {
    const javaSource =
        \\public class Literals {
        \\    public void test() {
        \\        Object o = null;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Literals)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Object)
        \\        LocalVariableDeclaration(o)
        \\        BinaryOp(=)
        \\        Literal(null)
    ;
    try testParse(javaSource, expected);
}

// Phase 8: High Priority Features

test "return_statement" {
    const javaSource =
        \\public class ReturnTest {
        \\    public int getValue() {
        \\        return 42;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ReturnTest)
        \\  Type(int)
        \\  PublicMethodDecl(getValue)
        \\    Block({)
        \\      Return(return)
        \\        Literal(42)
    ;
    try testParse(javaSource, expected);
}

test "return_statement_void" {
    const javaSource =
        \\public class ReturnTest {
        \\    public void doSomething() {
        \\        return;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ReturnTest)
        \\  Type(void)
        \\  PublicMethodDecl(doSomething)
        \\    Block({)
        \\      Return(return)
    ;
    try testParse(javaSource, expected);
}

test "constructor" {
    const javaSource =
        \\public class Person {
        \\    public Person() {
        \\        System.out.println("Created");
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Person)
        \\  PublicMethodDecl(Person)
        \\    Block({)
        \\      Statement(_)
        \\        Identifier(System)
        \\        FieldAccess(out)
        \\        MethodCall(println)
        \\          Literal(Created)
    ;
    try testParse(javaSource, expected);
}

test "try_catch_finally" {
    const javaSource =
        \\public class TryTest {
        \\    public void test() {
        \\        try {
        \\            int x = 5;
        \\        } catch (Exception e) {
        \\            System.out.println("Error");
        \\        } finally {
        \\            System.out.println("Done");
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(TryTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Try(try)
        \\        Block({)
        \\          Statement(_)
        \\            Type(int)
        \\            LocalVariableDeclaration(x)
        \\            BinaryOp(=)
        \\            Literal(5)
        \\        CatchBlock(catch)
        \\          Type(Exception)
        \\          Parameter(e)
        \\          Block({)
        \\            Statement(_)
        \\              Identifier(System)
        \\              FieldAccess(out)
        \\              MethodCall(println)
        \\                Literal(Error)
        \\        FinallyBlock(finally)
        \\          Block({)
        \\            Statement(_)
        \\              Identifier(System)
        \\              FieldAccess(out)
        \\              MethodCall(println)
        \\                Literal(Done)
    ;
    try testParse(javaSource, expected);
}

test "do_while_loop" {
    const javaSource =
        \\public class DoWhileTest {
        \\    public void test() {
        \\        int count = 0;
        \\        do {
        \\            count++;
        \\        } while (count < 10);
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(DoWhileTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(count)
        \\        BinaryOp(=)
        \\        Literal(0)
        \\      DoWhileLoop(do)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(count)
        \\            UnaryOp(++)
        \\        Identifier(count)
        \\        BinaryOp(<)
        \\        Literal(10)
    ;
    try testParse(javaSource, expected);
}

test "object_creation" {
    const javaSource =
        \\public class NewTest {
        \\    public void test() {
        \\        String s = new String("hello");
        \\        ArrayList list = new ArrayList();
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(NewTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(String)
        \\        LocalVariableDeclaration(s)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(String)
        \\          Literal(hello)
        \\      Statement(_)
        \\        Type(ArrayList)
        \\        LocalVariableDeclaration(list)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(ArrayList)
    ;
    try testParse(javaSource, expected);
}

test "instanceof_operator" {
    const javaSource =
        \\public class InstanceofTest {
        \\    public void test() {
        \\        Object obj = new String("test");
        \\        boolean isString = obj instanceof String;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(InstanceofTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Object)
        \\        LocalVariableDeclaration(obj)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(String)
        \\          Literal(test)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(isString)
        \\        BinaryOp(=)
        \\        Identifier(obj)
        \\        InstanceofExpression(instanceof)
        \\          Type(String)
    ;
    try testParse(javaSource, expected);
}

test "type_casting" {
    const javaSource =
        \\public class CastingTest {
        \\    public void test() {
        \\        Object obj = new String("test");
        \\        String str = (String) obj;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(CastingTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Object)
        \\        LocalVariableDeclaration(obj)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(String)
        \\          Literal(test)
        \\      Statement(_)
        \\        Type(String)
        \\        LocalVariableDeclaration(str)
        \\        BinaryOp(=)
        \\        CastExpression(String)
        \\          Identifier(obj)
    ;
    try testParse(javaSource, expected);
}

test "generics_basic" {
    const javaSource =
        \\public class GenericTest {
        \\    public void test() {
        \\        List<String> list = new ArrayList<String>();
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(GenericTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        GenericType(List)
        \\          Type(String)
        \\        LocalVariableDeclaration(list)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          GenericType(ArrayList)
        \\            Type(String)
    ;
    try testParse(javaSource, expected);
}

test "generics_multiple_types" {
    const javaSource =
        \\public class MapTest {
        \\    public void test() {
        \\        Map<String, Integer> map = new HashMap<String, Integer>();
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(MapTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        GenericType(Map)
        \\          Type(String)
        \\          Type(Integer)
        \\        LocalVariableDeclaration(map)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          GenericType(HashMap)
        \\            Type(String)
        \\            Type(Integer)
    ;
    try testParse(javaSource, expected);
}

test "generics_qualified_names" {
    const javaSource =
        \\public class QualifiedGenericTest {
        \\    public void test() {
        \\        java.util.Map<String, java.lang.Integer> map = new java.util.HashMap<String, java.lang.Integer>();
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(QualifiedGenericTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        GenericType(Map)
        \\          Type(String)
        \\          Type(Integer)
        \\        LocalVariableDeclaration(map)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          GenericType(HashMap)
        \\            Type(String)
        \\            Type(Integer)
    ;
    try testParse(javaSource, expected);
}

test "ternary_operator" {
    const javaSource =
        \\public class TernaryTest {
        \\    public void test() {
        \\        int x = 5;
        \\        int result = x > 3 ? 10 : 20;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(TernaryTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(x)
        \\        BinaryOp(=)
        \\        Literal(5)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(result)
        \\        BinaryOp(=)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Literal(3)
        \\        TernaryOp(?)
        \\        Literal(10)
        \\        Literal(20)
    ;
    try testParse(javaSource, expected);
}

test "throw_statement" {
    const javaSource =
        \\public class ThrowTest {
        \\    public void test() {
        \\        throw new IllegalArgumentException("Invalid");
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ThrowTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Throw(throw)
        \\        NewExpression(new)
        \\          Type(IllegalArgumentException)
        \\          Literal(Invalid)
    ;
    try testParse(javaSource, expected);
}

test "assert_statement" {
    const javaSource =
        \\public class AssertTest {
        \\    public void test() {
        \\        int x = 5;
        \\        assert x > 0;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(AssertTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(x)
        \\        BinaryOp(=)
        \\        Literal(5)
        \\      Assert(assert)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Literal(0)
    ;
    try testParse(javaSource, expected);
}

test "synchronized_block" {
    const javaSource =
        \\public class SyncTest {
        \\    public void test() {
        \\        Object lock = new Object();
        \\        synchronized(lock) {
        \\            System.out.println("protected");
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(SyncTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Object)
        \\        LocalVariableDeclaration(lock)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(Object)
        \\      Synchronized(synchronized)
        \\        Identifier(lock)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(System)
        \\            FieldAccess(out)
        \\            MethodCall(println)
        \\              Literal(protected)
    ;
    try testParse(javaSource, expected);
}

test "this_reference" {
    const javaSource =
        \\public class ThisTest {
        \\    private int value;
        \\    public void setValue(int value) {
        \\        this.value = value;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ThisTest)
        \\  Type(int)
        \\  PrivateFieldDecl(value)
        \\  Type(void)
        \\  PublicMethodDecl(setValue)
        \\    Parameter(_)
        \\      Type(int)
        \\      LocalVariableDeclaration(value)
        \\    Block({)
        \\      Statement(_)
        \\        ThisExpression(this)
        \\        FieldAccess(value)
        \\        BinaryOp(=)
        \\        Identifier(value)
    ;
    try testParse(javaSource, expected);
}

test "super_reference" {
    const javaSource =
        \\public class Child {
        \\    public void test() {
        \\        super.method();
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Child)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        SuperExpression(super)
        \\        MethodCall(method)
    ;
    try testParse(javaSource, expected);
}

test "static_method" {
    const javaSource =
        \\public class StaticTest {
        \\    public static void main(String[] args) {
        \\        System.out.println("Hello");
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(StaticTest)
        \\  Type(void)
        \\  PublicStaticMethodDecl(main)
        \\    Parameter(_)
        \\      ArrayType(String)
        \\      LocalVariableDeclaration(args)
        \\    Block({)
        \\      Statement(_)
        \\        Identifier(System)
        \\        FieldAccess(out)
        \\        MethodCall(println)
        \\          Literal(Hello)
    ;
    try testParse(javaSource, expected);
}

test "method_overloading" {
    const javaSource =
        \\public class OverloadTest {
        \\    public void add(int a, int b) {
        \\    }
        \\    public void add(String a, String b) {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(OverloadTest)
        \\  Type(void)
        \\  PublicMethodDecl(add)
        \\    Parameter(_)
        \\      Type(int)
        \\      LocalVariableDeclaration(a)
        \\    Parameter(_)
        \\      Type(int)
        \\      LocalVariableDeclaration(b)
        \\    Block({)
        \\  Type(void)
        \\  PublicMethodDecl(add)
        \\    Parameter(_)
        \\      Type(String)
        \\      LocalVariableDeclaration(a)
        \\    Parameter(_)
        \\      Type(String)
        \\      LocalVariableDeclaration(b)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "enhanced_for_loop" {
    const javaSource =
        \\public class EnhancedForTest {
        \\    public void test(int[] numbers) {
        \\        for (int num : numbers) {
        \\            System.out.println(num);
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(EnhancedForTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Parameter(_)
        \\      ArrayType(int)
        \\      LocalVariableDeclaration(numbers)
        \\    Block({)
        \\      EnhancedForLoop(for)
        \\        Type(int)
        \\        LocalVariableDeclaration(num)
        \\        Identifier(numbers)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(System)
        \\            FieldAccess(out)
        \\            MethodCall(println)
        \\              Identifier(num)
    ;
    try testParse(javaSource, expected);
}

test "inheritance_extends" {
    const javaSource =
        \\public class Child extends Parent {
        \\    public void test() {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Child)
        \\  Extends(extends)
        \\    Identifier(Parent)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "inheritance_extends_qualified" {
    const javaSource =
        \\public class Child extends com.example.Parent {
        \\    public void test() {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Child)
        \\  Extends(extends)
        \\    Identifier(com)
        \\    Identifier(example)
        \\    Identifier(Parent)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "inheritance_extends_with_generic_field" {
    const javaSource =
        \\public class MapImpl extends AbstractMap {
        \\    private Map<String, Integer> data;
        \\    public void put(String key, Integer value) {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(MapImpl)
        \\  Extends(extends)
        \\    Identifier(AbstractMap)
        \\  GenericType(Map)
        \\    Type(String)
        \\    Type(Integer)
        \\  PrivateFieldDecl(data)
        \\  Type(void)
        \\  PublicMethodDecl(put)
        \\    Parameter(_)
        \\      Type(String)
        \\      LocalVariableDeclaration(key)
        \\    Parameter(_)
        \\      Type(Integer)
        \\      LocalVariableDeclaration(value)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "inheritance_extends_generic" {
    const javaSource =
        \\public class CustomMap extends HashMap<String, Integer> {
        \\    public void put(String key, Integer value) {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(CustomMap)
        \\  Extends(extends)
        \\    GenericType(HashMap)
        \\      Type(String)
        \\      Type(Integer)
        \\  Type(void)
        \\  PublicMethodDecl(put)
        \\    Parameter(_)
        \\      Type(String)
        \\      LocalVariableDeclaration(key)
        \\    Parameter(_)
        \\      Type(Integer)
        \\      LocalVariableDeclaration(value)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "interface_implementation" {
    const javaSource =
        \\public class MyClass implements Runnable {
        \\    public void run() {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(MyClass)
        \\  Implements(implements)
        \\    Identifier(Runnable)
        \\  Type(void)
        \\  PublicMethodDecl(run)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "interface_implementation_generic" {
    const javaSource =
        \\public class IntProcessor implements Processor<Integer> {
        \\    public Integer process(Integer value) {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(IntProcessor)
        \\  Implements(implements)
        \\    GenericType(Processor)
        \\      Type(Integer)
        \\  Type(Integer)
        \\  PublicMethodDecl(process)
        \\    Parameter(_)
        \\      Type(Integer)
        \\      LocalVariableDeclaration(value)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "abstract_class" {
    const javaSource =
        \\public abstract class AbstractClass {
        \\    public abstract void test();
        \\    public void concrete() {
        \\    }
        \\}
    ;
    const expected =
        \\PublicAbstractClassDecl(AbstractClass)
        \\  Type(void)
        \\  PublicAbstractMethodDecl(test)
        \\  Type(void)
        \\  PublicMethodDecl(concrete)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "final_class" {
    const javaSource =
        \\public final class FinalClass {
        \\    public void test() {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(FinalClass)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "protected_field" {
    const javaSource =
        \\public class ProtectedFieldTest {
        \\    protected String name;
        \\}
    ;
    const expected =
        \\PublicClassDecl(ProtectedFieldTest)
        \\  Type(String)
        \\  ProtectedFieldDecl(name)
    ;
    try testParse(javaSource, expected);
}

test "abstract_method" {
    const javaSource =
        \\public abstract class Shape {
        \\    public abstract double getArea();
        \\}
    ;
    const expected =
        \\PublicAbstractClassDecl(Shape)
        \\  Type(double)
        \\  PublicAbstractMethodDecl(getArea)
    ;
    try testParse(javaSource, expected);
}

test "final_method" {
    const javaSource =
        \\public class Parent {
        \\    public final void immutable() {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Parent)
        \\  Type(void)
        \\  PublicMethodDecl(immutable)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "package_private_field" {
    const javaSource =
        \\public class PackagePrivateTest {
        \\    int count;
        \\}
    ;
    const expected =
        \\PublicClassDecl(PackagePrivateTest)
        \\  Type(int)
        \\  DefaultFieldDecl(count)
    ;
    try testParse(javaSource, expected);
}

test "static_field" {
    const javaSource =
        \\public class StaticFieldTest {
        \\    public static final String VERSION = "1.0";
        \\}
    ;
    const expected =
        \\PublicClassDecl(StaticFieldTest)
        \\  Type(String)
        \\  PublicStaticFieldDecl(VERSION)
        \\    Literal(1.0)
    ;
    try testParse(javaSource, expected);
}

test "multiple_inheritance_interfaces" {
    const javaSource =
        \\public class MyClass implements Runnable, Comparable {
        \\    public void run() {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(MyClass)
        \\  Implements(implements)
        \\    Identifier(Runnable)
        \\    Identifier(Comparable)
        \\  Type(void)
        \\  PublicMethodDecl(run)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "interface_declaration" {
    const javaSource =
        \\public interface MyInterface {
        \\    void doSomething();
        \\}
    ;
    const expected =
        \\PublicInterfaceDecl(MyInterface)
        \\  Type(void)
        \\  DefaultMethodDecl(doSomething)
    ;
    try testParse(javaSource, expected);
}

test "enum_declaration" {
    const javaSource =
        \\public enum Color {
        \\    RED, GREEN, BLUE
        \\}
    ;
    const expected =
        \\PublicEnumDecl(Color)
        \\  EnumConstant(RED)
        \\  EnumConstant(GREEN)
        \\  EnumConstant(BLUE)
    ;
    try testParse(javaSource, expected);
}

test "inner_class" {
    const javaSource =
        \\public class Outer {
        \\    public class Inner {
        \\        public void test() {
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Outer)
        \\  PublicClassDecl(Inner)
        \\    Type(void)
        \\    PublicMethodDecl(test)
        \\      Block({)
    ;
    try testParse(javaSource, expected);
}

test "static_inner_class" {
    const javaSource =
        \\public class Outer {
        \\    public static class Static {
        \\        public void test() {
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Outer)
        \\  PublicClassDecl(Static)
        \\    Type(void)
        \\    PublicMethodDecl(test)
        \\      Block({)
    ;
    try testParse(javaSource, expected);
}

test "anonymous_class_basic" {
    // Anonymous classes (e.g. new Runnable() { ... }) are not yet supported.
    // This test covers the constructor call portion without the class body.
    // Full anonymous class support would require parsing a class body after the
    // closing parenthesis of the constructor call.
    const javaSource =
        \\public class AnonymousExample {
        \\    public void test() {
        \\        Runnable r = new Runnable();
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(AnonymousExample)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Runnable)
        \\        LocalVariableDeclaration(r)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(Runnable)
    ;
    try testParse(javaSource, expected);
}

test "anonymous_class_with_method" {
    const javaSource =
        \\public class AnonymousExample {
        \\    public void test() {
        \\        Runnable r = new Runnable() {
        \\            public void run() {
        \\            }
        \\        };
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(AnonymousExample)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Runnable)
        \\        LocalVariableDeclaration(r)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(Runnable)
        \\          AnonymousClass(_)
        \\            Type(void)
        \\            PublicMethodDecl(run)
        \\              Block({)
    ;
    try testParse(javaSource, expected);
}

test "EvalFile.java" {
    const javaSource =
        \\    /*
        \\ * Copyright (c) 2010, 2013, Oracle and/or its affiliates. All rights reserved.
        \\ *
        \\ * Redistribution and use in source and binary forms, with or without
        \\ * modification, are permitted provided that the following conditions
        \\ * are met:
        \\ *
        \\ *   - Redistributions of source code must retain the above copyright
        \\ *     notice, this list of conditions and the following disclaimer.
        \\ *
        \\ *   - Redistributions in binary form must reproduce the above copyright
        \\ *     notice, this list of conditions and the following disclaimer in the
        \\ *     documentation and/or other materials provided with the distribution.
        \\ *
        \\ *   - Neither the name of Oracle nor the names of its
        \\ *     contributors may be used to endorse or promote products derived
        \\ *     from this software without specific prior written permission.
        \\ *
        \\ * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
        \\ * IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
        \\ * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
        \\ * PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT OWNER OR
        \\ * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
        \\ * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
        \\ * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
        \\ * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
        \\ * LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
        \\ * NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
        \\ * SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
        \\ */
        \\
        \\import javax.script.ScriptEngine;
        \\import javax.script.ScriptEngineManager;
        \\
        \\@SuppressWarnings("javadoc")
        \\public class EvalFile {
        \\    public static void main(final String[] args) throws Exception {
        \\        // create a script engine manager
        \\        final ScriptEngineManager factory = new ScriptEngineManager();
        \\        // create JavaScript engine
        \\        final ScriptEngine engine = factory.getEngineByName("nashorn");
        \\        // evaluate JavaScript code from given file - specified by first argument
        \\        engine.eval(new java.io.FileReader(args[0]));
        \\    }
        \\}
    ;
    const expected =
        \\ImportDecl(import)
        \\  Identifier(javax)
        \\  Identifier(script)
        \\  Identifier(ScriptEngine)
        \\ImportDecl(import)
        \\  Identifier(javax)
        \\  Identifier(script)
        \\  Identifier(ScriptEngineManager)
        \\PublicClassDecl(EvalFile)
        \\  Type(void)
        \\  PublicStaticMethodDecl(main)
        \\    Parameter(_)
        \\      ArrayType(String)
        \\      LocalVariableDeclaration(args)
        \\    Throws(throws)
        \\      Identifier(Exception)
        \\    Block({)
        \\      Statement(_)
        \\      Statement(_)
        \\        Type(ScriptEngineManager)
        \\        LocalVariableDeclaration(factory)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(ScriptEngineManager)
        \\      Statement(_)
        \\      Statement(_)
        \\        Type(ScriptEngine)
        \\        LocalVariableDeclaration(engine)
        \\        BinaryOp(=)
        \\        Identifier(factory)
        \\        MethodCall(getEngineByName)
        \\          Literal(nashorn)
        \\      Statement(_)
        \\        Identifier(engine)
        \\        MethodCall(eval)
        \\          NewExpression(new)
        \\            Type(FileReader)
        \\            Identifier(args)
        \\            ArrayAccess([)
        \\              Literal(0)
    ;
    try testParse(javaSource, expected);
}

// Phase 8 + Class Features: Comprehensive Java Language Support
//
// Test Coverage: 69 tests (46 base + 9 Phase 8 + 14 class features)
//
// The parser implements the following:
//
// Class & Method Features:
// - Class declarations (public, abstract, final)
// - Method declarations (void and non-void return types)
// - Method modifiers (static, abstract, final)
// - Constructor declarations
// - Method overloading
// - Field declarations (private, public, protected, package-private)
// - Field modifiers (static, final)
// - Field initialization
// - Inheritance (extends)
// - Interface implementation (implements, single and multiple)
// - Inner classes (nested classes)
// - Interface declarations
// - Enum declarations
//
// Control Flow:
// - If/else-if/else statements
// - For loops (traditional and enhanced for-each)
// - While and do-while loops
// - Switch statements with case/default blocks
// - Break and continue statements
// - Try-catch-finally blocks
// - Throw statements
// - Assert statements
// - Synchronized blocks
//
// Expressions & Operators:
// - Binary operators: +, -, *, /, %, ==, !=, <, >, <=, >=, &&, ||
// - Unary operators: ++, --, -, ~
// - Assignment operators: =, +=, -=, *=, /=, %=
// - Ternary operator: ? :
// - instanceof operator
// - Object field/method access
// - Array access
// - Object creation (new keyword)
// - This/super references
//
// Literals:
// - Integer (decimal)
// - Long (L/l suffix)
// - Float (f/F suffix)
// - Double (d/D suffix or implicit)
// - String with escape sequences
// - Boolean (true/false)
// - Null
//
// Notable NOT Yet Implemented:
// - Generics/Type parameters
// - Bitwise operators
// - Hexadecimal/Octal/Binary number literals
// - Type casting
// - Annotations (@Override, etc.)
// - Static/Instance initializer blocks
// - Anonymous classes
// - Character literals and Unicode escapes
// - Synchronized methods (blocks are supported)

test "anonymous_class_simple" {
    const javaSource =
        \\public class AnonymousTest {
        \\    public void test() {
        \\        Runnable r = new Runnable() {
        \\            public void run() { }
        \\        };
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(AnonymousTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Runnable)
        \\        LocalVariableDeclaration(r)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(Runnable)
        \\          AnonymousClass(_)
        \\            Type(void)
        \\            PublicMethodDecl(run)
        \\              Block({)
    ;
    try testParse(javaSource, expected);
}

test "anonymous_class_with_annotations" {
    const javaSource =
        \\public class AnnotationTest {
        \\    public void test() {
        \\        Object obj = new Object() {
        \\            @Override
        \\            public String toString() {
        \\                return "test";
        \\            }
        \\        };
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(AnnotationTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Object)
        \\        LocalVariableDeclaration(obj)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(Object)
        \\          AnonymousClass(_)
        \\            Annotation(Override)
        \\            Type(String)
        \\            PublicMethodDecl(toString)
        \\              Block({)
        \\                Return(return)
        \\                  Literal(test)
    ;
    try testParse(javaSource, expected);
}

test "anonymous_class_with_constructor_args" {
    const javaSource =
        \\public class ConstructorArgsTest {
        \\    public void test() {
        \\        Thread t = new Thread(new Runnable() {
        \\            public void run() { }
        \\        });
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ConstructorArgsTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Thread)
        \\        LocalVariableDeclaration(t)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(Thread)
        \\          NewExpression(new)
        \\            Type(Runnable)
        \\            AnonymousClass(_)
        \\              Type(void)
        \\              PublicMethodDecl(run)
        \\                Block({)
    ;
    try testParse(javaSource, expected);
}

test "anonymous_class_with_multiple_members" {
    const javaSource =
        \\public class MultipleTest {
        \\    public void test() {
        \\        new MyClass() {
        \\            private int x;
        \\            public void method1() { }
        \\            public void method2() { }
        \\        };
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(MultipleTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        NewExpression(new)
        \\          Type(MyClass)
        \\          AnonymousClass(_)
        \\            Type(int)
        \\            PrivateFieldDecl(x)
        \\            Type(void)
        \\            PublicMethodDecl(method1)
        \\              Block({)
        \\            Type(void)
        \\            PublicMethodDecl(method2)
        \\              Block({)
    ;
    try testParse(javaSource, expected);
}

test "anonymous_class_nested" {
    const javaSource =
        \\public class NestedTest {
        \\    public void test() {
        \\        new Outer() {
        \\            void method() {
        \\                new Inner() {
        \\                    void innerMethod() { }
        \\                };
        \\            }
        \\        };
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(NestedTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        NewExpression(new)
        \\          Type(Outer)
        \\          AnonymousClass(_)
        \\            Type(void)
        \\            DefaultMethodDecl(method)
        \\              Block({)
        \\                Statement(_)
        \\                  NewExpression(new)
        \\                    Type(Inner)
        \\                    AnonymousClass(_)
        \\                      Type(void)
        \\                      DefaultMethodDecl(innerMethod)
        \\                        Block({)
    ;
    try testParse(javaSource, expected);
}

test "anonymous_class_only_fields" {
    const javaSource =
        \\public class OnlyFieldsTest {
        \\    public void test() {
        \\        new MyClass() {
        \\            private int x = 10;
        \\            public String name = "test";
        \\        };
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(OnlyFieldsTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        NewExpression(new)
        \\          Type(MyClass)
        \\          AnonymousClass(_)
        \\            Type(int)
        \\            PrivateFieldDecl(x)
        \\              Literal(10)
        \\            Type(String)
        \\            PublicFieldDecl(name)
        \\              Literal(test)
    ;
    try testParse(javaSource, expected);
}

test "array_initialization_with_size" {
    const javaSource =
        \\public class ArrayTest {
        \\    public void test() {
        \\        int[] arr = new int[5];
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ArrayTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        ArrayType(int)
        \\        LocalVariableDeclaration(arr)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          ArrayType(int)
        \\          Literal(5)
    ;
    try testParse(javaSource, expected);
}

test "array_declaration_with_assignment" {
    const javaSource =
        \\public class ArrayTest {
        \\    public void test() {
        \\        int[] nums = arr;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ArrayTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        ArrayType(int)
        \\        LocalVariableDeclaration(nums)
        \\        BinaryOp(=)
        \\        Identifier(arr)
    ;
    try testParse(javaSource, expected);
}

test "array_initializer_with_literals" {
    const javaSource =
        \\public class ArrayTest {
        \\    public void test() {
        \\        int[] nums = {1, 2, 3, 4, 5};
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ArrayTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        ArrayType(int)
        \\        LocalVariableDeclaration(nums)
        \\        BinaryOp(=)
        \\        ArrayInitializer(_)
        \\          Literal(1)
        \\          Literal(2)
        \\          Literal(3)
        \\          Literal(4)
        \\          Literal(5)
    ;
    try testParse(javaSource, expected);
}

test "array_initializer_with_new_int" {
    const javaSource =
        \\public class ArrayTest {
        \\    public void test() {
        \\        int[] nums = new int[]{1, 2, 3};
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ArrayTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        ArrayType(int)
        \\        LocalVariableDeclaration(nums)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          ArrayType(int)
        \\          ArrayInitializer(_)
        \\            Literal(1)
        \\            Literal(2)
        \\            Literal(3)
    ;
    try testParse(javaSource, expected);
}

test "array_initializer_with_new_string" {
    const javaSource =
        \\public class ArrayTest {
        \\    public void test() {
        \\        String[] names = new String[]{"Alice", "Bob"};
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ArrayTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        ArrayType(String)
        \\        LocalVariableDeclaration(names)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          ArrayType(String)
        \\          ArrayInitializer(_)
        \\            Literal(Alice)
        \\            Literal(Bob)
    ;
    try testParse(javaSource, expected);
}

test "array_initializer_empty" {
    const javaSource =
        \\public class ArrayTest {
        \\    public void test() {
        \\        int[] empty = {};
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ArrayTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        ArrayType(int)
        \\        LocalVariableDeclaration(empty)
        \\        BinaryOp(=)
        \\        ArrayInitializer(_)
    ;
    try testParse(javaSource, expected);
}

// Array field initialization with {} syntax currently not supported
// (parser confuses {} with code blocks)

test "multi_dimensional_array_access" {
    const javaSource =
        \\public class ArrayTest {
        \\    public void test() {
        \\        int value = matrix[0][1];
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ArrayTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(value)
        \\        BinaryOp(=)
        \\        Identifier(matrix)
        \\        ArrayAccess([)
        \\          Literal(0)
        \\        ArrayAccess([)
        \\          Literal(1)
    ;
    try testParse(javaSource, expected);
}

test "array_declaration_in_parameters" {
    const javaSource =
        \\public class ArrayTest {
        \\    public void process(String[] args, int[] values) {
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ArrayTest)
        \\  Type(void)
        \\  PublicMethodDecl(process)
        \\    Parameter(_)
        \\      ArrayType(String)
        \\      LocalVariableDeclaration(args)
        \\    Parameter(_)
        \\      ArrayType(int)
        \\      LocalVariableDeclaration(values)
        \\    Block({)
    ;
    try testParse(javaSource, expected);
}

test "array_with_new_and_anonymous_class" {
    const javaSource =
        \\public class Main {
        \\    void test() {
        \\        Rule[] rules = new Rule[] {
        \\            new Rule(new Handler() {
        \\                public void run() {
        \\                }
        \\            })
        \\        };
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Main)
        \\  Type(void)
        \\  DefaultMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        ArrayType(Rule)
        \\        LocalVariableDeclaration(rules)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          ArrayType(Rule)
        \\          ArrayInitializer(_)
        \\            NewExpression(new)
        \\              Type(Rule)
        \\              NewExpression(new)
        \\                Type(Handler)
        \\                AnonymousClass(_)
        \\                  Type(void)
        \\                  PublicMethodDecl(run)
        \\                    Block({)
    ;
    try testParse(javaSource, expected);
}

test "multidimensional_array_declaration" {
    const javaSource =
        \\public class MatrixTest {
        \\    public void test() {
        \\        int[][] matrix = new int[3][4];
        \\        String[][][] grid = new String[2][3][4];
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(MatrixTest)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        ArrayType(int)
        \\        LocalVariableDeclaration(matrix)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(int)
        \\          Literal(3)
        \\          Literal(4)
        \\      Statement(_)
        \\        ArrayType(String)
        \\        LocalVariableDeclaration(grid)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(String)
        \\          Literal(2)
        \\          Literal(3)
        \\          Literal(4)
    ;
    try testParse(javaSource, expected);
}

test {
    const javaSource =
        \\public class Main {
        \\  public static String ShortNames[] = {
        \\    "name1",
        \\    "name2",
        \\    "name3",
        \\  };
        \\}
    ;
    const expected =
        \\PublicClassDecl(Main)
        \\  ArrayType(String)
        \\  PublicStaticFieldDecl(ShortNames)
        \\    BinaryOp(=)
        \\    Literal(name1)
        \\    Literal(name2)
        \\    Literal(name3)
    ;
    try testParse(javaSource, expected);
}

test {
    const javaSource =
        \\public class Main {
        \\ Object.Option option = new Object.Option("arg");
        \\}
    ;
    const expected =
        \\PublicClassDecl(Main)
        \\  Type(Option)
        \\  DefaultFieldDecl(option)
        \\    NewExpression(new)
        \\      Type(Option)
        \\      Literal(arg)
    ;
    try testParse(javaSource, expected);
}

test "multidimensional_array_enum_brackets_on_identifier" {
    const javaSource =
        \\public class ColorMatrix {
        \\    enum Color {
        \\        RED, GREEN, BLUE
        \\    }
        \\    public void test() {
        \\        Color colors[][] = new Color[][] {
        \\            null,
        \\            {
        \\                Color.blue,
        \\                Color.red
        \\            }
        \\        }
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ColorMatrix)
        \\  DefaultEnumDecl(Color)
        \\    EnumConstant(RED)
        \\    EnumConstant(GREEN)
        \\    EnumConstant(BLUE)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        ArrayType(Color)
        \\        LocalVariableDeclaration(colors)
        \\        BinaryOp(=)
        \\        NewExpression(new)
        \\          Type(Color)
        \\          ArrayInitializer(_)
        \\            Literal(null)
        \\      Statement(_)
        \\        FieldAccess(blue)
        \\      Statement(_)
        \\        Identifier(Color)
        \\        FieldAccess(red)
    ;
    try testParse(javaSource, expected);
}

test "2d static array" {
    const src =
        \\class ColorClass {
        \\static Color colorsets[][] = new Color[][] {
        \\    null,
        \\    {
        \\        Color.blue,       Color.red,
        \\        Color.green,      Color.yellow,
        \\        Color.blue,
        \\    },
        \\    {
        \\        transparentBlack, Color.red,
        \\        Color.green,      transparentBlack,
        \\        transparentBlack,
        \\    },
        \\    {
        \\        Color.blue,       translucentRed,
        \\        translucentGreen, translucentYellow,
        \\        translucentRed,
        \\    },
        \\}; }
    ;
    const expected = "a";
    try testParse(src, expected);
}

const std = @import("std");
const StringTable = @import("StringTable.zig");
const Tokenizer = @import("Tokenizer.zig");
const Parser = @import("Parser.zig");
const Ast = @import("Ast.zig");
const Snapshot = @import("Snapshot.zig");
const Config = @import("Config.zig");
const snap = Snapshot.snap;
