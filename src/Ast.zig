pub const Ast = @This();
pub const NodeIndex = enum(u32) { _ };

allocator: std.mem.Allocator,
nodes: std.MultiArrayList(struct {
    tag: Tag,
    text: StringHandle,
    offset: u32,
}),
//Stores the number of children for each node
children_lengths: std.AutoHashMapUnmanaged(NodeIndex, u32),
// String deduplication
string_table: *const StringTable,

pub fn init(allocator: std.mem.Allocator, string_table: *StringTable) Ast {
    return .{
        .allocator = allocator,
        .nodes = .empty,
        .string_table = string_table,
        .children_lengths = .empty,
    };
}

pub fn print(self: *Ast, writer: anytype) !void {
    if (self.nodes.len == 0) return;
    var index: usize = 0;
    while (index < self.nodes.len) {
        index = try self.printNode(writer, index, 0);
    }
}

fn printNode(self: *Ast, writer: anytype, index: usize, indent: usize) !usize {
    if (index >= self.nodes.len) return index;

    const node = self.nodes.get(index);

    // Print indentation
    for (0..indent) |_| {
        try writer.writeAll("  ");
    }

    // Print node
    try writer.print("{s}({s})\n", .{ @tagName(node.tag), self.string_table.toSlice(node.text) });

    // Print children if any and return next index after this node's subtree
    if (self.children_lengths.get(@enumFromInt(index))) |length| {
        const child_start = index + 1;
        const child_end = index + length + 1;
        var child_idx = child_start;
        while (child_idx < child_end) {
            child_idx = try self.printNode(writer, child_idx, indent + 1);
        }
        return child_end;
    }

    return index + 1;
}

pub fn deinit(self: *Ast) void {
    self.nodes.deinit(self.allocator);
    self.children_lengths.deinit(self.allocator);
}

pub fn peekTagLeft(self: *Ast, node_index: NodeIndex) Tag {
    return self.nodes.items(.tag)[@intFromEnum(node_index - 1)];
}
pub fn peekTagRight(self: *Ast, node_index: NodeIndex) Tag {
    return self.nodes.items(.tag)[@intFromEnum(node_index + 1)];
}
pub fn getTag(self: *Ast, node_index: NodeIndex) Tag {
    return self.nodes.items(.tag)[@intFromEnum(node_index)];
}
pub fn getText(self: *Ast, node_index: NodeIndex) StringHandle {
    return self.nodes.items(.text)[@intFromEnum(node_index)];
}
pub fn getOffset(self: *Ast, node_index: NodeIndex) u32 {
    return self.nodes.items(.text)[@intFromEnum(node_index)];
}

/// Add a new node to the AST
/// Returns the index of the new node
pub fn addNode(self: *Ast, tag: Tag, value: StringHandle, offset: u32) void {
    self.nodes.append(
        self.allocator,
        .{
            .tag = tag,
            .text = value,
            .offset = offset,
        },
    ) catch std.debug.panic("Ran out of memory. Cannot allocate any more nodes", .{});
}

/// Child Nodes in the AST are contiguous in the ast array after the parent.
/// This method connects the parent and the last child node. It can then be assumed all nodes between the
/// parent and last child are also descendants of the same parent.
pub fn connectLastChildNode(self: *Ast, parent: NodeIndex, child: NodeIndex) void {
    self.children_lengths.put(self.allocator, parent, @intFromEnum(child) - @intFromEnum(parent)) catch {
        std.debug.panic("Out of memory, cannot add childnode", .{});
    };
}

pub fn last(self: *Ast) NodeIndex {
    return @enumFromInt(self.nodes.len - 1);
}

/// Iterate all methods of a class node
/// classNodeIndex: the index of a class declaration node
/// methodFn: called for each method with its index
fn iterateClassMethods(
    ast: *Ast,
    classNodeIndex: Ast.NodeIndex,
    methodFn: fn (Ast.NodeIndex) void,
) !void {
    const classTag = ast.getTag(classNodeIndex);

    // Verify this is actually a class declaration
    if (!isClassDecl(classTag)) {
        return error.NotAClass;
    }

    // Get the number of direct children of this class
    const childrenCount = ast.children_lengths.get(classNodeIndex) orelse 0;
    const childStart = @intFromEnum(classNodeIndex);
    const childEnd = childStart + childrenCount;

    // Iterate through children
    for (childStart..childEnd) |i| {
        const tag = ast.peekTagRight();

        if (isMethodDecl(tag)) {
            try methodFn(@enumFromInt(i));
        }

        // Skip over this node's subtree if it has children
        const nodeChildrenCount = ast.children_lengths.get(@enumFromInt(i)) orelse 0;
        i += 1 + nodeChildrenCount;
    }
}

/// Find the parent method of a given node
/// Returns the index of the parent method, or null if the node has no method ancestor
fn findParentMethod(ast: *Ast, targetIdx: Ast.NodeIndex) ?Ast.NodeIndex {
    const target: u32 = @intFromEnum(targetIdx);
    var idx: i64 = @intCast(target - 1);

    while (idx >= 0) : (idx -= 1) {
        const nodeIdx: u32 = @intCast(idx);
        const childCount = ast.children_lengths.get(@enumFromInt(nodeIdx)) orelse 0;

        // If this node's children span the target node
        if (nodeIdx < target and target <= nodeIdx + childCount) {
            const tag = ast.nodes.items(.tag)[nodeIdx];
            if (isMethodDecl(tag)) {
                return @enumFromInt(nodeIdx);
            }
        }
    }

    return null;
}

fn isClassDecl(tag: Ast.Tag) bool {
    return switch (tag) {
        .PublicClassDecl, .PublicAbstractClassDecl, .PrivateClassDecl, .PrivateAbstractClassDecl, .DefaultClassDecl, .DefaultAbstractClassDecl, .ProtectedClassDecl, .ProtectedAbstractClassDecl => true,
        else => false,
    };
}

fn isMethodDecl(tag: Ast.Tag) bool {
    return switch (tag) {
        .PublicMethodDecl, .PublicAbstractMethodDecl, .PublicStaticMethodDecl, .PrivateMethodDecl, .PrivateAbstractMethodDecl, .PrivateStaticMethodDecl, .DefaultMethodDecl, .DefaultAbstractMethodDecl, .DefaultStaticMethodDecl, .ProtectedMethodDecl, .ProtectedAbstractMethodDecl, .ProtectedStaticMethodDecl => true,
        else => false,
    };
}

pub const Tag = enum(u8) {
    // Top-level declarations
    PackageDecl,
    ImportDecl,
    AnnotationDecl,

    // Class members
    ConstructorDecl,
    InitializerBlock,
    StaticInitializerBlock,

    // Statements
    Block,
    ReturnStatement,
    IfStatement,
    ForLoop,
    EnhancedForLoop,
    WhileLoop,
    DoWhileLoop,
    SwitchStatement,
    CaseBlock,
    DefaultBlock,
    TryStatement,
    CatchBlock,
    FinallyBlock,
    ThrowStatement,
    BreakStatement,
    ContinueStatement,
    AssertStatement,
    SynchronizedStatement,
    ExpressionStatement,

    // Expressions
    BinaryOp,
    UnaryOp,
    TernaryOp,
    MethodCall,
    ConstructorCall,
    FieldAccess,
    ArrayAccess,
    ArrayCreation,
    CastExpression,
    InstanceofExpression,
    LambdaExpression,
    MethodReference,
    Literal,
    Identifier,
    ThisExpression,
    SuperExpression,
    NewExpression,

    // Types & Parameters
    Type,
    TypeParameter,
    Parameter,

    // Annotations
    Annotation,
    AnnotationElement,

    // Misc
    Block_start,
    Block_end,

    //ModifiedTags
    PublicClassDecl,
    PublicAbstractClassDecl,
    PrivateClassDecl,
    PrivateAbstractClassDecl,
    DefaultClassDecl,
    DefaultAbstractClassDecl,
    ProtectedClassDecl,
    ProtectedAbstractClassDecl,

    PublicMethodDecl,
    PublicAbstractMethodDecl,
    PublicStaticMethodDecl,
    PrivateMethodDecl,
    PrivateAbstractMethodDecl,
    PrivateStaticMethodDecl,
    DefaultMethodDecl,
    DefaultAbstractMethodDecl,
    DefaultStaticMethodDecl,
    ProtectedMethodDecl,
    ProtectedAbstractMethodDecl,
    ProtectedStaticMethodDecl,

    PublicFieldDecl,
    PublicAbstractFieldDecl,
    PublicStaticFieldDecl,
    PrivateFieldDecl,
    PrivateAbstractFieldDecl,
    PrivateStaticFieldDecl,
    DefaultFieldDecl,
    DefaultAbstractFieldDecl,
    DefaultStaticFieldDecl,
    ProtectedFieldDecl,
    ProtectedAbstractFieldDecl,
    ProtectedStaticFieldDecl,

    PublicInnerClassDecl,
    PublicAbstractInnerClassDecl,
    PrivateInnerClassDecl,
    PrivateAbstractInnerClassDecl,
    DefaultInnerClassDecl,
    DefaultAbstractInnerClassDecl,
    ProtectedInnerClassDecl,
    ProtectedAbstractInnerClassDecl,

    PublicInterfaceDecl,
    PublicAbstractInterfaceDecl,
    PrivateInterfaceDecl,
    PrivateAbstractInterfaceDecl,
    DefaultInterfaceDecl,
    DefaultAbstractInterfaceDecl,
    ProtectedInterfaceDecl,
    ProtectedAbstractInterfaceDecl,

    PublicEnumDecl,
    PrivateEnumDecl,
    DefaultEnumDecl,
    ProtectedEnumDecl,

    EnumConstant,
};

const std = @import("std");
const StringTable = @import("StringTable.zig");
const StringHandle = StringTable.StringHandle;
