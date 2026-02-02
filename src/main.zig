pub fn main() !void {
    //var debug_allocator: std.heap.DebugAllocator(.{
    //    .enable_memory_limit = true,
    //}) = .init;
    //debug_allocator.requested_memory_limit = 2_000_000_000;
    const gpa = std.heap.smp_allocator; //debug_allocator.allocator();
    var io_single_threaded = std.Io.Threaded.init_single_threaded;
    const io = io_single_threaded.io();
    const project = "/var/home/mp/parser/openjdk-jdk11";

    var string_table = StringTable.init(gpa);
    defer string_table.deinit();

    var project_dir = try std.Io.Dir.openDirAbsolute(io, project, .{ .iterate = true });
    defer project_dir.close(io);

    var buf: [1024]u8 = undefined;
    const stdoutw = writer_def: {
        var w = std.Io.File.stdout().writer(io, &buf);
        break :writer_def &w.interface;
    };

    var walker = try project_dir.walk(gpa);
    var stats = try AstStats.init(gpa);
    defer stats.deinit();
    while (walker.next(io) catch |e| std.debug.panic("Error walking {s}\n", .{@errorName(e)})) |entry| {
        if (entry.kind == .file and
            entry.basename.len > 5 and
            std.mem.eql(u8, ".java", entry.basename[entry.basename.len - 5 ..]) and
            !std.mem.eql(u8, "C.java", entry.basename) and
            !std.mem.eql(u8, "FileWithTabs.java", entry.basename) //Skip test file with illlegal characters. Remove this line later
        ) {
            //std.debug.print("{s} {s}\n", .{ entry.path, entry.basename });
            const source_file_text: [:0]const u8 = @ptrCast(entry.dir.readFileAllocOptions(io, entry.basename, gpa, .unlimited, .@"1", 0) catch |e| std.debug.panic("Could not read file {s} because {s}", .{ entry.path, @errorName(e) }));
            defer gpa.free(source_file_text);

            //const uri = try std.mem.concat(gpa, u8, &.{ "file://", project, "/", entry.path }); //TODO, use fs.join function
            var ast = try Parser.parse(source_file_text, &string_table, gpa, entry.path);
            const err = err_assign: {
                for (ast.nodes.items(.tag)) |n| {
                    if (n == .Error) {
                        break :err_assign true;
                    }
                }
                break :err_assign false;
            };
            if (err) {
                if (std.mem.find(u8, source_file_text, "@compile/fail") == null or
                    std.mem.find(u8, entry.path, "failures") == null)
                {
                    try ast.print(stdoutw);
                    try stdoutw.flush();
                    std.debug.panic("\nEncountered error node in file {s}\n", .{entry.path});
                } else {
                    std.debug.print("Skipping file {s}", .{entry.basename});
                    break;
                }
                try stats.add(ast);
            }
        }
        //if (entry.kind == .directory) {
        //    const rlpath = try std.fs.path.relative(gpa, project, entry.path);
        //    const rlpathz = try gpa.dupeZ(u8, rlpath);
        //    std.debug.print("watching directory {s}\n", .{rlpathz});
        //}
    }
    //std.debug.print("Memory usage {d}mb\n", .{Units.mb(debug_allocator.total_requested_bytes)});
    std.debug.print("String table bytes {d}mb\n", .{Units.mb(string_table.string_bytes.capacity * @sizeOf(usize))});
    std.debug.print("String table meta {d}mb\n", .{Units.mb(string_table.string_table.capacity() * @sizeOf(u32))});
    try stats.print(gpa);
}

pub const AstStats = struct {
    node_count: u64,
    capacity: u64,
    edges: u64,
    count: u64,
    tag_counts: std.AutoHashMapUnmanaged(Ast.Tag, u64),
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator) !AstStats {
        var stats: AstStats = .{
            .node_count = 0,
            .capacity = 0,
            .edges = 0,
            .count = 0,
            .tag_counts = .empty,
            .allocator = allocator,
        };

        for (std.enums.values(Ast.Tag)) |tag| {
            const entry = try stats.tag_counts.getOrPut(stats.allocator, tag);
            entry.value_ptr.* = 0;
        }
        return stats;
    }

    pub fn add(this: *AstStats, ast: Ast) !void {
        this.node_count += ast.nodes.len;
        this.capacity += ast.nodes.capacity;
        this.edges += ast.children_lengths.capacity();
        this.count += 1;

        // Count tags
        const tags = ast.nodes.items(.tag);
        for (tags) |tag| {
            const entry = try this.tag_counts.getOrPut(this.allocator, tag);
            entry.value_ptr.* += 1;
        }
    }

    pub fn print(stats: AstStats, gpa: std.mem.Allocator) !void {
        const TagCount = struct { tag: Ast.Tag, count: u64 };
        std.debug.print("AST nodes {d}\n", .{stats.node_count});
        std.debug.print(
            "AST node bytes {d}mb\n",
            .{Units.mb(stats.node_count * (@sizeOf(Ast.Tag) + @sizeOf(StringTable.StringHandle) + @sizeOf(u32)))},
        );
        const node_countf: f32 = @floatFromInt(stats.node_count);
        const ast_countf: f32 = @floatFromInt(stats.count);
        std.debug.print(
            "Average nodes {d}\n",
            .{node_countf / ast_countf},
        );
        std.debug.print("edges {d}\n", .{stats.edges});
        std.debug.print(
            "edge bytes {d}\n",
            .{stats.edges * (@sizeOf(Ast.NodeIndex) + @sizeOf(u32))},
        );

        // Print tag counts sorted by count
        std.debug.print("\nTag usage counts:\n", .{});

        var tag_list: std.ArrayList(TagCount) = .empty;
        defer tag_list.deinit(gpa);

        var iter = stats.tag_counts.iterator();
        while (iter.next()) |entry| {
            try tag_list.append(gpa, .{ .tag = entry.key_ptr.*, .count = entry.value_ptr.* });
        }

        std.mem.sort(
            TagCount,
            tag_list.items,
            {},
            struct {
                fn compare(_: void, a: TagCount, b: TagCount) bool {
                    return a.count > b.count;
                }
            }.compare,
        );

        for (tag_list.items) |item| {
            if (item.count > 0) {
                std.debug.print("  {s}: {d}\n", .{ @tagName(item.tag), item.count });
            }
        }
    }

    pub fn deinit(this: *AstStats) void {
        this.tag_counts.deinit(this.allocator);
    }
};

fn split_tokenize(buf: []const u8, string_table: *StringTable) !void {
    var spliterator = std.mem.splitScalar(u8, buf, ' ');
    while (spliterator.next()) |string| {
        _ = try string_table.put(string);
    }
}
fn testParseS(input: [:0]const u8, snapshot: Snapshot) !void {
    const gpa = std.testing.allocator;
    var buf: [1024 * 100]u8 = undefined;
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
    var buf: [1024 * 100]u8 = undefined;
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
        \\        Assignment(=)
        \\        Literal(5)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(y)
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(+)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(diff)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(-)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(prod)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(*)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(quot)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(/)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(mod)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(%)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(eq)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(==)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(ne)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(!=)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(lt)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(<)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(gt)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(>)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(le)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(<=)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(ge)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(>=)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(and)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(&&)
        \\        Identifier(y)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(or)
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        UnaryOp(!)
        \\        Identifier(flag)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(neg)
        \\        Assignment(=)
        \\        UnaryOp(-)
        \\        Identifier(x)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(pos)
        \\        Assignment(=)
        \\        UnaryOp(+)
        \\        Identifier(x)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(preInc)
        \\        Assignment(=)
        \\        UnaryOp(++)
        \\        Identifier(counter)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(preDec)
        \\        Assignment(=)
        \\        UnaryOp(--)
        \\        Identifier(counter)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(postInc)
        \\        Assignment(=)
        \\        Identifier(counter)
        \\        UnaryOp(++)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(postDec)
        \\        Assignment(=)
        \\        Identifier(counter)
        \\        UnaryOp(--)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(complex)
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        MethodCall(getValue)
        \\      Statement(_)
        \\        Type(String)
        \\        LocalVariableDeclaration(text)
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        Literal(10)
        \\      Statement(_)
        \\        Identifier(x)
        \\        Assignment(+=)
        \\        Literal(5)
        \\        BinaryOp(+)
        \\        Literal(1)
        \\      Statement(_)
        \\        Identifier(x)
        \\        Assignment(-=)
        \\        Literal(3)
        \\      Statement(_)
        \\        Identifier(x)
        \\        Assignment(*=)
        \\        Literal(2)
        \\      Statement(_)
        \\        Identifier(x)
        \\        Assignment(/=)
        \\        Literal(4)
        \\      Statement(_)
        \\        Identifier(x)
        \\        Assignment(%=)
        \\        Literal(3)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(flag)
        \\        Assignment(=)
        \\        Literal(true)
        \\      Statement(_)
        \\        Identifier(flag)
        \\        Assignment(&=)
        \\        Literal(false)
        \\      Statement(_)
        \\        Identifier(flag)
        \\        Assignment(|=)
        \\        Literal(true)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(y)
        \\        Assignment(=)
        \\        Literal(8)
        \\      Statement(_)
        \\        Identifier(y)
        \\        Assignment(>>=)
        \\        Literal(1)
        \\      Statement(_)
        \\        Identifier(y)
        \\        Assignment(<<=)
        \\        Literal(2)
        \\      Statement(_)
        \\        Identifier(y)
        \\        Assignment(>>>=)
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
        \\        Assignment(=)
        \\        Literal(10)
        \\      Statement(_)
        \\        Identifier(x)
        \\        Assignment(+=)
        \\        Literal(5)
        \\        BinaryOp(+)
        \\        Literal(1L)
        \\      Statement(_)
        \\        Identifier(x)
        \\        Assignment(-=)
        \\        Literal(3)
        \\      Statement(_)
        \\        Identifier(x)
        \\        Assignment(*=)
        \\        Literal(2)
        \\      Statement(_)
        \\        Identifier(x)
        \\        Assignment(/=)
        \\        Literal(4)
        \\      Statement(_)
        \\        Identifier(x)
        \\        Assignment(%=)
        \\        Literal(3)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(flag)
        \\        Assignment(=)
        \\        Literal(true)
        \\      Statement(_)
        \\        Identifier(flag)
        \\        Assignment(&=)
        \\        Literal(false)
        \\      Statement(_)
        \\        Identifier(flag)
        \\        Assignment(|=)
        \\        Literal(true)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(y)
        \\        Assignment(=)
        \\        Literal(8)
        \\      Statement(_)
        \\        Identifier(y)
        \\        Assignment(>>=)
        \\        Literal(1)
        \\      Statement(_)
        \\        Identifier(y)
        \\        Assignment(<<=)
        \\        Literal(2)
        \\      Statement(_)
        \\        Identifier(y)
        \\        Assignment(>>>=)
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
        \\            Assignment(=)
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
        \\            Assignment(=)
        \\            Literal(10)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(x)
        \\            Assignment(=)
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
        \\            Assignment(=)
        \\            Literal(10)
        \\        If(if)
        \\          Identifier(x)
        \\          BinaryOp(>)
        \\          Literal(5)
        \\          Block({)
        \\            Statement(_)
        \\              Identifier(x)
        \\              Assignment(=)
        \\              Literal(5)
        \\          Block({)
        \\            Statement(_)
        \\              Identifier(x)
        \\              Assignment(=)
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
        \\                Assignment(=)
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
        \\          Assignment(=)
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
        \\            Assignment(=)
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
        \\          Assignment(=)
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
        \\            Assignment(+=)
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
        \\          Assignment(=)
        \\          Literal(0)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Statement(_)
        \\          Identifier(i)
        \\          UnaryOp(++)
        \\        Statement(_)
        \\          Identifier(sum)
        \\          Assignment(+=)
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
        \\            Assignment(+=)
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
        \\          Assignment(=)
        \\          Literal(0)
        \\        Identifier(i)
        \\        BinaryOp(<)
        \\        Literal(10)
        \\        Block({)
        \\          Statement(_)
        \\            Identifier(i)
        \\            Assignment(+=)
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
        \\          Assignment(=)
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
        \\            Assignment(+=)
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
        \\          Assignment(=)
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
        \\              Assignment(=)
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
        \\                Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\            Assignment(+=)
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
        \\            Assignment(=)
        \\            Literal(small)
        \\          Break(break)
        \\        CaseBlock(case)
        \\          Literal(3)
        \\          Statement(_)
        \\            Identifier(result)
        \\            Assignment(=)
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
        \\                Assignment(=)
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
        \\          Assignment(=)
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
        \\          Assignment(=)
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
        \\            Assignment(+=)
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
        \\              Assignment(=)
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
        \\              Assignment(=)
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
        \\          Assignment(=)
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
        \\              Assignment(=)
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
        \\        Assignment(=)
        \\        Literal(0)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(b)
        \\        Assignment(=)
        \\        Literal(123)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(c)
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        Literal(1L)
        \\      Statement(_)
        \\        Type(long)
        \\        LocalVariableDeclaration(b)
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        Literal(1.5f)
        \\      Statement(_)
        \\        Type(float)
        \\        LocalVariableDeclaration(b)
        \\        Assignment(=)
        \\        Literal(0.5F)
        \\      Statement(_)
        \\        Type(float)
        \\        LocalVariableDeclaration(c)
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        Literal(1.5)
        \\      Statement(_)
        \\        Type(double)
        \\        LocalVariableDeclaration(b)
        \\        Assignment(=)
        \\        Literal(1.5d)
        \\      Statement(_)
        \\        Type(double)
        \\        LocalVariableDeclaration(c)
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        Literal(hello)
        \\      Statement(_)
        \\        Type(String)
        \\        LocalVariableDeclaration(b)
        \\        Assignment(=)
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
        \\        Assignment(=)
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

test "constructor_with_throws" {
    const javaSource =
        \\public class FileReader {
        \\    public FileReader(String path) throws IOException {
        \\        System.out.println(path);
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(FileReader)
        \\  PublicMethodDecl(FileReader)
        \\    Parameter(_)
        \\      Type(String)
        \\      LocalVariableDeclaration(path)
        \\    Throws(throws)
        \\      Identifier(IOException)
        \\    Block({)
        \\      Statement(_)
        \\        Identifier(System)
        \\        FieldAccess(out)
        \\        MethodCall(println)
        \\          Identifier(path)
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
        \\            Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          Type(String)
        \\          Literal(hello)
        \\      Statement(_)
        \\        Type(ArrayList)
        \\        LocalVariableDeclaration(list)
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          Type(String)
        \\          Literal(test)
        \\      Statement(_)
        \\        Type(boolean)
        \\        LocalVariableDeclaration(isString)
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          Type(String)
        \\          Literal(test)
        \\      Statement(_)
        \\        Type(String)
        \\        LocalVariableDeclaration(str)
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        Literal(5)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(result)
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\Annotation(SuppressWarnings)
        \\  Literal(javadoc)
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
        \\        Type(ScriptEngineManager)
        \\        LocalVariableDeclaration(factory)
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          Type(ScriptEngineManager)
        \\      Statement(_)
        \\        Type(ScriptEngine)
        \\        LocalVariableDeclaration(engine)
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        ArrayInitializer(_)
        \\          ArrayElement(_)
        \\            Literal(1)
        \\          ArrayElement(_)
        \\            Literal(2)
        \\          ArrayElement(_)
        \\            Literal(3)
        \\          ArrayElement(_)
        \\            Literal(4)
        \\          ArrayElement(_)
        \\            Literal(5)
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
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          ArrayType(int)
        \\          ArrayInitializer(_)
        \\            ArrayElement(_)
        \\              Literal(1)
        \\            ArrayElement(_)
        \\              Literal(2)
        \\            ArrayElement(_)
        \\              Literal(3)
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
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          ArrayType(String)
        \\          ArrayInitializer(_)
        \\            ArrayElement(_)
        \\              Literal(Alice)
        \\            ArrayElement(_)
        \\              Literal(Bob)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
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
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          ArrayType(Rule)
        \\          ArrayInitializer(_)
        \\            ArrayElement(_)
        \\              NewExpression(new)
        \\                Type(Rule)
        \\                NewExpression(new)
        \\                  Type(Handler)
        \\                  AnonymousClass(_)
        \\                    Type(void)
        \\                    PublicMethodDecl(run)
        \\                      Block({)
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
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          ArrayType(int)
        \\          Literal(3)
        \\          Literal(4)
        \\      Statement(_)
        \\        ArrayType(String)
        \\        LocalVariableDeclaration(grid)
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          ArrayType(String)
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
        \\    Assignment(=)
        \\    ArrayElement(_)
        \\      Literal(name1)
        \\    ArrayElement(_)
        \\      Literal(name2)
        \\    ArrayElement(_)
        \\      Literal(name3)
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
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          ArrayType(Color)
        \\          ArrayInitializer(_)
        \\            ArrayElement(_)
        \\              Literal(null)
        \\            ArrayElement(_)
        \\              ArrayInitializer(_)
        \\                ArrayElement(_)
        \\                  Identifier(Color)
        \\                  FieldAccess(blue)
        \\                ArrayElement(_)
        \\                  Identifier(Color)
        \\                  FieldAccess(red)
    ;
    try testParse(javaSource, expected);
}

test "2d static array" {
    const src =
        \\class ColorClass {
        \\ static Color colorsets[][] = new Color[][] {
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
        \\ }; 
        \\}
    ;
    const expected =
        \\DefaultClassDecl(ColorClass)
        \\  ArrayType(Color)
        \\  DefaultStaticFieldDecl(colorsets)
        \\    NewExpression(new)
        \\      ArrayType(Color)
        \\      ArrayInitializer(_)
        \\        ArrayElement(_)
        \\          Literal(null)
        \\        ArrayElement(_)
        \\          ArrayInitializer(_)
        \\            ArrayElement(_)
        \\              Identifier(Color)
        \\              FieldAccess(blue)
        \\            ArrayElement(_)
        \\              Identifier(Color)
        \\              FieldAccess(red)
        \\            ArrayElement(_)
        \\              Identifier(Color)
        \\              FieldAccess(green)
        \\            ArrayElement(_)
        \\              Identifier(Color)
        \\              FieldAccess(yellow)
        \\            ArrayElement(_)
        \\              Identifier(Color)
        \\              FieldAccess(blue)
        \\        ArrayElement(_)
        \\          ArrayInitializer(_)
        \\            ArrayElement(_)
        \\              Identifier(transparentBlack)
        \\            ArrayElement(_)
        \\              Identifier(Color)
        \\              FieldAccess(red)
        \\            ArrayElement(_)
        \\              Identifier(Color)
        \\              FieldAccess(green)
        \\            ArrayElement(_)
        \\              Identifier(transparentBlack)
        \\            ArrayElement(_)
        \\              Identifier(transparentBlack)
        \\        ArrayElement(_)
        \\          ArrayInitializer(_)
        \\            ArrayElement(_)
        \\              Identifier(Color)
        \\              FieldAccess(blue)
        \\            ArrayElement(_)
        \\              Identifier(translucentRed)
        \\            ArrayElement(_)
        \\              Identifier(translucentGreen)
        \\            ArrayElement(_)
        \\              Identifier(translucentYellow)
        \\            ArrayElement(_)
        \\              Identifier(translucentRed)
    ;
    try testParse(src, expected);
}

test "static field assigned with parenthesized expression" {
    const src =
        \\class ParenthesizedFieldExpression {
        \\ static int a = (10 - 1) + 1;
        \\}
    ;
    const expected =
        \\DefaultClassDecl(ParenthesizedFieldExpression)
        \\  Type(int)
        \\  DefaultStaticFieldDecl(a)
        \\    Literal(10)
        \\    BinaryOp(-)
        \\    Literal(1)
        \\    BinaryOp(+)
        \\    Literal(1)
    ;
    try testParse(src, expected);
}

test "super constructor" {
    const src =
        \\class LinkedList{
        \\ public LinkedList(int size) {
        \\  super(size);
        \\ }
        \\}
    ;
    const expected =
        \\DefaultClassDecl(LinkedList)
        \\  PublicMethodDecl(LinkedList)
        \\    Parameter(_)
        \\      Type(int)
        \\      LocalVariableDeclaration(size)
        \\    Block({)
        \\      Statement(_)
        \\        SuperExpression(super)
        \\          Identifier(size)
    ;
    try testParse(src, expected);
}
test "local class declaration" {
    const src =
        \\public class Main {
        \\public static void main(String args[]) {
        \\    class DemoInstVarsAccessorImpl extends DemoInstVarsAccessorImplBase {
        \\        private volatile JCheckBoxMenuItem ccthreadCB;
        \\        public void setCcthreadCB(JCheckBoxMenuItem ccthreadCB) {
        \\            this.ccthreadCB = ccthreadCB;
        \\        }
        \\        @Override
        \\        public JCheckBoxMenuItem getCcthreadCB() {
        \\            return ccthreadCB;
        \\        }
        \\    }
        \\    DemoInstVarsAccessorImpl demoInstVars = new DemoInstVarsAccessorImpl();
        \\    final DemoGroup group = new DemoGroup(args[0], demoInstVars);
        \\    JFrame f = new JFrame("Java2D(TM) Demo - DemoGroup");
        \\    f.addWindowListener(new WindowAdapter() {
        \\        @Override
        \\        public void windowClosing(WindowEvent e) {
        \\            System.exit(0);
        \\        }
        \\        @Override
        \\        public void windowDeiconified(WindowEvent e) {
        \\            group.setup(false);
        \\        }
        \\        @Override
        \\        public void windowIconified(WindowEvent e) {
        \\            group.shutDown(group.getPanel());
        \\        }
        \\    });
        \\}}
    ;
    const expected =
        \\PublicClassDecl(Main)
        \\  Type(void)
        \\  PublicStaticMethodDecl(main)
        \\    Parameter(_)
        \\      Type(String)
        \\      LocalVariableDeclaration(args)
        \\    Block({)
        \\      DefaultClassDecl(DemoInstVarsAccessorImpl)
        \\        Extends(extends)
        \\          Identifier(DemoInstVarsAccessorImplBase)
        \\        Type(JCheckBoxMenuItem)
        \\        PrivateFieldDecl(ccthreadCB)
        \\        Type(void)
        \\        PublicMethodDecl(setCcthreadCB)
        \\          Parameter(_)
        \\            Type(JCheckBoxMenuItem)
        \\            LocalVariableDeclaration(ccthreadCB)
        \\          Block({)
        \\            Statement(_)
        \\              ThisExpression(this)
        \\              FieldAccess(ccthreadCB)
        \\              Assignment(=)
        \\              Identifier(ccthreadCB)
        \\        Annotation(Override)
        \\        Type(JCheckBoxMenuItem)
        \\        PublicMethodDecl(getCcthreadCB)
        \\          Block({)
        \\            Return(return)
        \\              Identifier(ccthreadCB)
        \\      Statement(_)
        \\        Type(DemoInstVarsAccessorImpl)
        \\        LocalVariableDeclaration(demoInstVars)
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          Type(DemoInstVarsAccessorImpl)
        \\      Statement(_)
        \\        Type(DemoGroup)
        \\        LocalVariableDeclaration(group)
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          Type(DemoGroup)
        \\          Identifier(args)
        \\          ArrayAccess([)
        \\            Literal(0)
        \\          Identifier(demoInstVars)
        \\      Statement(_)
        \\        Type(JFrame)
        \\        LocalVariableDeclaration(f)
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          Type(JFrame)
        \\          Literal(Java2D(TM) Demo - DemoGroup)
        \\      Statement(_)
        \\        Identifier(f)
        \\        MethodCall(addWindowListener)
        \\          NewExpression(new)
        \\            Type(WindowAdapter)
        \\            AnonymousClass(_)
        \\              Annotation(Override)
        \\              Type(void)
        \\              PublicMethodDecl(windowClosing)
        \\                Parameter(_)
        \\                  Type(WindowEvent)
        \\                  LocalVariableDeclaration(e)
        \\                Block({)
        \\                  Statement(_)
        \\                    Identifier(System)
        \\                    MethodCall(exit)
        \\                      Literal(0)
        \\              Annotation(Override)
        \\              Type(void)
        \\              PublicMethodDecl(windowDeiconified)
        \\                Parameter(_)
        \\                  Type(WindowEvent)
        \\                  LocalVariableDeclaration(e)
        \\                Block({)
        \\                  Statement(_)
        \\                    Identifier(group)
        \\                    MethodCall(setup)
        \\                      Literal(false)
        \\              Annotation(Override)
        \\              Type(void)
        \\              PublicMethodDecl(windowIconified)
        \\                Parameter(_)
        \\                  Type(WindowEvent)
        \\                  LocalVariableDeclaration(e)
        \\                Block({)
        \\                  Statement(_)
        \\                    Identifier(group)
        \\                    MethodCall(shutDown)
        \\                      Identifier(group)
        \\                      MethodCall(getPanel)
    ;
    try testParse(src, expected);
}

test "lambda_simple" {
    const src =
        \\public class Lambda {
        \\    public void test() {
        \\        Function f = x -> x + 1;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Lambda)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Function)
        \\        LocalVariableDeclaration(f)
        \\        Assignment(=)
        \\        LambdaExpression(_)
        \\          Parameter(_)
        \\            Identifier(x)
        \\          Identifier(x)
        \\          BinaryOp(+)
        \\          Literal(1)
    ;
    try testParse(src, expected);
}

test "lambda_empty_params" {
    const src =
        \\public class Lambda {
        \\    public void test() {
        \\        Runnable r = () -> doSomething();
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Lambda)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Runnable)
        \\        LocalVariableDeclaration(r)
        \\        Assignment(=)
        \\        LambdaExpression(_)
        \\          MethodCall(doSomething)
    ;
    try testParse(src, expected);
}

test "lambda_parenthesized" {
    const src =
        \\public class Lambda {
        \\    public void test() {
        \\        Function f = (x) -> x * 2;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Lambda)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Function)
        \\        LocalVariableDeclaration(f)
        \\        Assignment(=)
        \\        LambdaExpression(_)
        \\          Parameter(_)
        \\            Identifier(x)
        \\          Identifier(x)
        \\          BinaryOp(*)
        \\          Literal(2)
    ;
    try testParse(src, expected);
}

test "lambda_multiple_params" {
    const src =
        \\public class Lambda {
        \\    public void test() {
        \\        BiFunction bf = (x, y) -> x + y;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Lambda)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(BiFunction)
        \\        LocalVariableDeclaration(bf)
        \\        Assignment(=)
        \\        LambdaExpression(_)
        \\          Parameter(_)
        \\            Identifier(x)
        \\          Parameter(_)
        \\            Identifier(y)
        \\          Identifier(x)
        \\          BinaryOp(+)
        \\          Identifier(y)
    ;
    try testParse(src, expected);
}

test "lambda_typed_params" {
    const src =
        \\public class Lambda {
        \\    public void test() {
        \\        Function f = (int x) -> x + 1;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Lambda)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Function)
        \\        LocalVariableDeclaration(f)
        \\        Assignment(=)
        \\        LambdaExpression(_)
        \\          Parameter(_)
        \\            Type(int)
        \\            Identifier(x)
        \\          Identifier(x)
        \\          BinaryOp(+)
        \\          Literal(1)
    ;
    try testParse(src, expected);
}

test "lambda_block_body" {
    const src =
        \\public class Lambda {
        \\    public void test() {
        \\        Function f = (x) -> { return x; };
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Lambda)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Function)
        \\        LocalVariableDeclaration(f)
        \\        Assignment(=)
        \\        LambdaExpression(_)
        \\          Parameter(_)
        \\            Identifier(x)
        \\          Block({)
        \\            Return(return)
        \\              Identifier(x)
    ;
    try testParse(src, expected);
}

test "lambda_as_argument" {
    const src =
        \\public class Lambda {
        \\    public void test() {
        \\        list.forEach(x -> process(x));
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Lambda)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Identifier(list)
        \\        MethodCall(forEach)
        \\          LambdaExpression(_)
        \\            Parameter(_)
        \\              Identifier(x)
        \\            MethodCall(process)
        \\              Identifier(x)
    ;
    try testParse(src, expected);
}

test "lambda_nested_blocks" {
    const src =
        \\public class Lambda {
        \\    public void test() {
        \\        Function f = (x) -> {
        \\            if (x > 0) {
        \\                return x;
        \\            } else {
        \\                return -x;
        \\            }
        \\        };
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Lambda)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(Function)
        \\        LocalVariableDeclaration(f)
        \\        Assignment(=)
        \\        LambdaExpression(_)
        \\          Parameter(_)
        \\            Identifier(x)
        \\          Block({)
        \\            If(if)
        \\              Identifier(x)
        \\              BinaryOp(>)
        \\              Literal(0)
        \\              Block({)
        \\                Return(return)
        \\                  Identifier(x)
        \\              Block({)
        \\                Return(return)
        \\                  UnaryOp(-)
        \\                  Identifier(x)
    ;
    try testParse(src, expected);
}

test "nested_block_in_method" {
    const src =
        \\public class Test {
        \\    public void test() {
        \\        int x = 1;
        \\        {
        \\            int y = 2;
        \\            x = y;
        \\        }
        \\        int z = x;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Test)
        \\  Type(void)
        \\  PublicMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(x)
        \\        Assignment(=)
        \\        Literal(1)
        \\      Block({)
        \\        Statement(_)
        \\          Type(int)
        \\          LocalVariableDeclaration(y)
        \\          Assignment(=)
        \\          Literal(2)
        \\        Statement(_)
        \\          Identifier(x)
        \\          Assignment(=)
        \\          Identifier(y)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(z)
        \\        Assignment(=)
        \\        Identifier(x)
    ;
    try testParse(src, expected);
}

test "Two statement for loop" {
    const src =
        \\public class Test {
        \\public String getServername(X509Certificate peerCert) {
        \\    for (Iterator<List<?>> itr = subjAltNames.iterator(); itr.hasNext(); ) {
        \\        List<?> next = itr.next();
        \\    }
        \\    return null;
        \\}
        \\}
    ;
    const expected =
        \\PublicClassDecl(Test)
        \\  Type(String)
        \\  PublicMethodDecl(getServername)
        \\    Parameter(_)
        \\      Type(X509Certificate)
        \\      LocalVariableDeclaration(peerCert)
        \\    Block({)
        \\      ForLoop(for)
        \\        Statement(_)
        \\          GenericType(Iterator)
        \\            Type(?)
        \\            Type(List)
        \\          LocalVariableDeclaration(itr)
        \\          Assignment(=)
        \\          Identifier(subjAltNames)
        \\          MethodCall(iterator)
        \\        Identifier(itr)
        \\        MethodCall(hasNext)
        \\        Block({)
        \\          Statement(_)
        \\            GenericType(List)
        \\              Type(?)
        \\            LocalVariableDeclaration(next)
        \\            Assignment(=)
        \\            Identifier(itr)
        \\            MethodCall(next)
        \\      Return(return)
        \\        Literal(null)
    ;
    try testParse(src, expected);
}

test "Interface default method" {
    const src =
        \\public interface Foo {
        \\    default void bar() {
        \\        return;
        \\    }
        \\}
    ;
    const expected =
        \\PublicInterfaceDecl(Foo)
        \\  Type(void)
        \\  InterfaceDefaultMethodDecl(bar)
        \\    Block({)
        \\      Return(return)
    ;
    try testParse(src, expected);
}

test "Annotation type declaration" {
    const src =
        \\public @interface Deprecated {
        \\    String since() default "";
        \\    boolean forRemoval() default false;
        \\}
    ;
    const expected =
        \\PublicAnnotationDecl(Deprecated)
        \\  Type(String)
        \\  AnnotationElement(since)
        \\    Literal()
        \\  Type(boolean)
        \\  AnnotationElement(forRemoval)
        \\    Literal(false)
    ;
    try testParse(src, expected);
}

test "Interface extends generic type" {
    const src =
        \\public interface ProcessHandle extends Comparable<ProcessHandle> {
        \\}
    ;
    const expected =
        \\PublicInterfaceDecl(ProcessHandle)
        \\  Extends(extends)
        \\    GenericType(Comparable)
        \\      Type(ProcessHandle)
    ;
    try testParse(src, expected);
}

test "Qualified annotation name" {
    const src =
        \\public class Foo {
        \\    @jdk.internal.vm.annotation.Contended("tlr")
        \\    int x;
        \\}
    ;
    const expected =
        \\PublicClassDecl(Foo)
        \\  Annotation(Contended)
        \\    Literal(tlr)
        \\  Type(int)
        \\  DefaultFieldDecl(x)
    ;
    try testParse(src, expected);
}

test "Wildcard extends" {
    const src =
        \\public class Foo {
        \\Class<? extends T> foo(Outer<T,K>.Inner bar) { }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Foo)
        \\  GenericType(Class)
        \\    Type(?)
        \\    Type(T)
        \\  DefaultMethodDecl(foo)
        \\    Parameter(_)
        \\      GenericType(Outer)
        \\        Type(T)
        \\        Type(K)
        \\      LocalVariableDeclaration(bar)
        \\    Block({)
    ;
    try testParse(src, expected);
}

test "Varargs parameter" {
    const src =
        \\public class Foo {
        \\void bar(List<String>... args) { }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Foo)
        \\  Type(void)
        \\  DefaultMethodDecl(bar)
        \\    Parameter(_)
        \\      GenericType(List)
        \\        Type(String)
        \\      LocalVariableDeclaration(args)
        \\    Block({)
    ;
    try testParse(src, expected);
}

test "Annotation array literal" {
    const src =
        \\public class Foo {
        \\@SuppressWarnings({"unchecked", "deprecation"})
        \\void bar() { }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Foo)
        \\  Annotation(SuppressWarnings)
        \\    Literal(unchecked)
        \\    Literal(deprecation)
        \\  Type(void)
        \\  DefaultMethodDecl(bar)
        \\    Block({)
    ;
    try testParse(src, expected);
}

test "Complex expressions in array brackets" {
    const src =
        \\public class ArrayExprTest {
        \\    void test() {
        \\        int x = arr[i + 1];
        \\        int y = matrix[row * 2][col - offset];
        \\        int z = new int[size * 2];
        \\        String[] data = new String[count + buffer];
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(ArrayExprTest)
        \\  Type(void)
        \\  DefaultMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(x)
        \\        Assignment(=)
        \\        Identifier(arr)
        \\        ArrayAccess([)
        \\          Identifier(i)
        \\          BinaryOp(+)
        \\          Literal(1)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(y)
        \\        Assignment(=)
        \\        Identifier(matrix)
        \\        ArrayAccess([)
        \\          Identifier(row)
        \\          BinaryOp(*)
        \\          Literal(2)
        \\        ArrayAccess([)
        \\          Identifier(col)
        \\          BinaryOp(-)
        \\          Identifier(offset)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(z)
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          ArrayType(int)
        \\          Identifier(size)
        \\          BinaryOp(*)
        \\          Literal(2)
        \\      Statement(_)
        \\        ArrayType(String)
        \\        LocalVariableDeclaration(data)
        \\        Assignment(=)
        \\        NewExpression(new)
        \\          ArrayType(String)
        \\          Identifier(count)
        \\          BinaryOp(+)
        \\          Identifier(buffer)
    ;
    try testParse(src, expected);
}

test "Runtime annotation" {
    const src =
        \\class Test {
        \\@Target(ElementType.METHOD)
        \\@Retention(RetentionPolicy.RUNTIME)
        \\@interface Compiled {
        \\}
        \\}
    ;
    const expected =
        \\DefaultClassDecl(Test)
        \\  Annotation(Target)
        \\    Identifier(ElementType)
        \\  Annotation(Retention)
        \\    Identifier(RetentionPolicy)
        \\  DefaultAnnotationDecl(Compiled)
    ;
    try testParse(src, expected);
}

test "Dollar sign in identifier" {
    const src =
        \\public class Foo {
        \\int $var;
        \\int var$name;
        \\int $$;
        \\}
    ;
    const expected =
        \\PublicClassDecl(Foo)
        \\  Type(int)
        \\  DefaultFieldDecl($var)
        \\  Type(int)
        \\  DefaultFieldDecl(var$name)
        \\  Type(int)
        \\  DefaultFieldDecl($$)
    ;
    try testParse(src, expected);
}

test "Shift operators" {
    const src =
        \\public class Test {
        \\    void test() {
        \\        int a = x << 2;
        \\        int b = y >> 3;
        \\        int c = z >>> 4;
        \\        x <<= 1;
        \\        y >>= 2;
        \\        z >>>= 3;
        \\    }
        \\}
    ;
    const expected =
        \\PublicClassDecl(Test)
        \\  Type(void)
        \\  DefaultMethodDecl(test)
        \\    Block({)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(a)
        \\        Assignment(=)
        \\        Identifier(x)
        \\        BinaryOp(<<)
        \\        Literal(2)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(b)
        \\        Assignment(=)
        \\        Identifier(y)
        \\        BinaryOp(>>)
        \\        Literal(3)
        \\      Statement(_)
        \\        Type(int)
        \\        LocalVariableDeclaration(c)
        \\        Assignment(=)
        \\        Identifier(z)
        \\        BinaryOp(>>>)
        \\        Literal(4)
        \\      Statement(_)
        \\        Identifier(x)
        \\        Assignment(<<=)
        \\        Literal(1)
        \\      Statement(_)
        \\        Identifier(y)
        \\        Assignment(>>=)
        \\        Literal(2)
        \\      Statement(_)
        \\        Identifier(z)
        \\        Assignment(>>>=)
        \\        Literal(3)
    ;
    try testParse(src, expected);
}

test "generic return" {
    const src =
        \\class Comparators {
        \\static <K> Spliterator<K> keySpliteratorFor(NavigableMap<K,?> m) {
        \\    if (m instanceof TreeMap) {
        \\        @SuppressWarnings("unchecked") TreeMap<K,Object> t =
        \\            (TreeMap<K,Object>) m;
        \\        return t.keySpliterator();
        \\    }
        \\    if (m instanceof DescendingSubMap) {
        \\        @SuppressWarnings("unchecked") DescendingSubMap<K,?> dm =
        \\            (DescendingSubMap<K,?>) m;
        \\        TreeMap<K,?> tm = dm.m;
        \\        if (dm == tm.descendingMap) {
        \\            @SuppressWarnings("unchecked") TreeMap<K,Object> t =
        \\                (TreeMap<K,Object>) tm;
        \\            return t.descendingKeySpliterator();
        \\        }
        \\    }
        \\    @SuppressWarnings("unchecked") NavigableSubMap<K,?> sm =
        \\        (NavigableSubMap<K,?>) m;
        \\    return sm.keySpliterator();
        \\}
        \\private class Enumerator<T> implements Enumeration<T>, Iterator<T> {
        \\    final Entry<?,?>[] table = Hashtable.this.table;
        \\
        \\}}
    ;
    // Just verify it parses without crashing
    const gpa = std.testing.allocator;
    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(src, &string_table, gpa, "test.java");
    defer ast.deinit();
}

test "var as a field name" {
    const src =
        \\class Test {
        \\      int var = 5;
        \\}
    ;
    const gpa = std.testing.allocator;
    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(src, &string_table, gpa, "test.java");
    defer ast.deinit();
}

test "var as a local variable name" {
    const src =
        \\class Test {
        \\    void method() {
        \\        int var = 5;
        \\        String var2 = "test";
        \\    }
        \\}
    ;
    const gpa = std.testing.allocator;
    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(src, &string_table, gpa, "test.java");
    defer ast.deinit();
}

test "var keyword comprehensive" {
    const src =
        \\class Test {
        \\    int var = 10;
        \\    void method() {
        \\        String var = "hello";
        \\        int x = var.length();
        \\    }
        \\}
    ;
    const gpa = std.testing.allocator;
    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(src, &string_table, gpa, "test.java");
    defer ast.deinit();
}

test "c-style array return type" {
    const src =
        \\class Test {
        \\    public short getIndexArray()[] {
        \\        return indices;
        \\    }
        \\    public int getMatrix()[][] {
        \\        return matrix;
        \\    }
        \\}
    ;
    const gpa = std.testing.allocator;
    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(src, &string_table, gpa, "test.java");
    defer ast.deinit();
}

test "for loop with ternary operator" {
    const src =
        \\class Test {
        \\    void method() {
        \\for (WatchEvent.Kind<?> event: events) {
        \\    if (event == StandardWatchEventKinds.ENTRY_CREATE) {
        \\        mask |= IN_CREATE | IN_MOVED_TO;
        \\        continue;
        \\    }
        \\    if (event == StandardWatchEventKinds.ENTRY_DELETE) {
        \\        mask |= IN_DELETE | IN_MOVED_FROM;
        \\        continue;
        \\    }
        \\    if (event == StandardWatchEventKinds.ENTRY_MODIFY) {
        \\        mask |= IN_MODIFY | IN_ATTRIB;
        \\        continue;
        \\    }
        \\}
        \\        for(in=basicLength>0 ? basicLength+1 : 0; in<srcLength; /* no op */) {
        \\            destLength+=cpLength;
        \\            ++i;
        \\        }
        \\        result.append(dest, 0, destLength);
        \\        return result;
        \\    }
        \\}
    ;
    const gpa = std.testing.allocator;
    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(src, &string_table, gpa, "test.java");
    defer ast.deinit();
}

test "ConsoleReader" {
    const src =
        \\class ConsoleReader {
        \\@Getter(attributes = Attribute.NOT_ENUMERABLE | Attribute.NOT_WRITABLE | Attribute.NOT_CONFIGURABLE)
        \\public ConsoleReader(final @Nullable String appName, final InputStream in, final OutputStream out, final @Nullable Terminal term) throws IOException {
        \\try (var scannerIOContext = new ScannerIOContext(scanner)) {
        \\    run(scannerIOContext);
        \\}
        \\    this(appName, in, out, term, null);
        \\}}
    ;
    const gpa = std.testing.allocator;
    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(src, &string_table, gpa, "test.java");
    defer ast.deinit();
}
test "Annotation def with void.class" {
    const src =
        \\public @interface MethodSpec {
        \\    /**
        \\     * The class in which the method is declared. If not specified, the annotated class is used as
        \\     * the declaring class.
        \\     */
        \\    Class<?> declaringClass() default MethodSpec.class;
        \\
        \\    /**
        \\     * The name of the method.
        \\     */
        \\    String name();
        \\
        \\    /**
        \\     * The types of the method's parameters. If not specified, then the {@linkplain #name() name} is
        \\     * expected to be unique within the declaring class.
        \\     */
        \\    Class<?>[] parameters() default {void.class}; }
    ;
    const gpa = std.testing.allocator;
    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(src, &string_table, gpa, "test.java");
    defer ast.deinit();
}

// ============================================================================
// Error Resilience Tests
// These tests verify the parser doesn't panic on malformed input and produces
// partial ASTs with error nodes and/or reports errors.
// ============================================================================

/// Helper function to test that parsing succeeds (doesn't panic) and check error count
fn testParseWithErrors(input: [:0]const u8, expected_error_count: usize) !Ast {
    const gpa = std.testing.allocator;
    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(input, &string_table, gpa, "error_test.java");
    // Note: We don't defer deinit here - caller is responsible
    try std.testing.expectEqual(expected_error_count, ast.parse_errors.items.len);
    return ast;
}

/// Helper to test that parsing succeeds without panicking (for smoke tests)
fn testParseNoFail(input: [:0]const u8) !void {
    const gpa = std.testing.allocator;
    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(input, &string_table, gpa, "error_test.java");
    defer ast.deinit();
    // Just verifying we got here without panicking
}

test "error_recovery_missing_semicolon" {
    // Missing semicolon after variable declaration
    const src: [:0]const u8 =
        \\public class Test {
        \\    int x = 5
        \\    int y = 10;
        \\}
    ;
    try testParseNoFail(src);
}

test "error_recovery_unclosed_brace" {
    // Unclosed class body
    const src: [:0]const u8 =
        \\public class Test {
        \\    int x = 5;
    ;
    try testParseNoFail(src);
}

test "error_recovery_unknown_character" {
    // Unknown character in source (tokenizer error)
    const src: [:0]const u8 =
        \\public class Test {
        \\    int x § 5;
        \\}
    ;
    try testParseNoFail(src);
}

test "error_recovery_incomplete_expression" {
    // Expression ending with operator
    const src: [:0]const u8 =
        \\public class Test {
        \\    int x = 5 +
        \\}
    ;
    try testParseNoFail(src);
}

test "error_recovery_unterminated_string" {
    // Unterminated string literal
    const src: [:0]const u8 =
        \\public class Test {
        \\    String s = "hello
        \\}
    ;
    try testParseNoFail(src);
}

test "error_recovery_malformed_class" {
    // Class declaration without body
    const src: [:0]const u8 =
        \\public class Test
    ;
    try testParseNoFail(src);
}

test "error_recovery_incomplete_method" {
    // Method declaration without body
    const src: [:0]const u8 =
        \\public class Test {
        \\    public void foo(
        \\}
    ;
    try testParseNoFail(src);
}

test "error_recovery_incomplete_if" {
    // If statement without body
    const src: [:0]const u8 =
        \\public class Test {
        \\    void test() {
        \\        if (x > 5)
        \\    }
        \\}
    ;
    try testParseNoFail(src);
}

test "error_recovery_incomplete_for" {
    // For loop without body
    const src: [:0]const u8 =
        \\public class Test {
        \\    void test() {
        \\        for (int i = 0; i < 10; i++)
        \\    }
        \\}
    ;
    try testParseNoFail(src);
}

test "error_recovery_incomplete_switch" {
    // Switch without closing brace
    const src: [:0]const u8 =
        \\public class Test {
        \\    void test() {
        \\        switch (x) {
        \\            case 1:
        \\                break;
        \\    }
        \\}
    ;
    try testParseNoFail(src);
}

test "error_recovery_incomplete_ternary" {
    // Ternary without false branch
    const src: [:0]const u8 =
        \\public class Test {
        \\    int x = y > 0 ? 1 :
        \\}
    ;
    try testParseNoFail(src);
}

test "error_recovery_multiple_errors" {
    // Multiple errors in one file
    const src: [:0]const u8 =
        \\public class Test {
        \\    int x = 5
        \\    String s = "unterminated
        \\    int § = bad;
        \\}
    ;
    try testParseNoFail(src);
}

test "error_recovery_empty_file" {
    // Empty file (edge case)
    const src: [:0]const u8 = "";
    try testParseNoFail(src);
}

test "error_recovery_only_comments" {
    // File with only comments
    const src: [:0]const u8 =
        \\// This is a comment
        \\/* This is a block comment */
    ;
    try testParseNoFail(src);
}

test "error_recovery_partial_annotation" {
    // Incomplete annotation
    const src: [:0]const u8 =
        \\@Override
        \\@SuppressWarnings(
        \\public class Test {}
    ;
    try testParseNoFail(src);
}

test "error_produces_ast" {
    // Verify that even with errors, we get a partial AST
    const src: [:0]const u8 =
        \\public class Test {
        \\    int x = 5;
    ;
    const gpa = std.testing.allocator;
    var string_table = StringTable.init(gpa);
    defer string_table.deinit();
    var ast = try Parser.parse(src, &string_table, gpa, "error_test.java");
    defer ast.deinit();
    // Should have at least the class declaration node
    try std.testing.expect(ast.nodes.len > 0);
}

const std = @import("std");
const StringTable = @import("StringTable.zig");
const Tokenizer = @import("Tokenizer.zig");
const Parser = @import("Parser.zig");
const Ast = @import("Ast.zig");
const Snapshot = @import("Snapshot.zig");
const Config = @import("Config.zig");
const snap = Snapshot.snap;
const Units = @import("Units.zig");
