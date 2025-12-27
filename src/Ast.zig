pub const Ast = @This();
const NodeIndex = enum(u32) { _ };

allocator: std.mem.Allocator,
nodes: std.MultiArrayList(struct {
    tag: Tag,
    text: StringHandle,
    offset: u32,
}),
//Stores the number of children for each node
children_lengths: std.AutoHashMapUnmanaged(NodeIndex, u32),
// String deduplication
string_table: *StringTable,

pub fn init(allocator: std.mem.Allocator, string_table: *StringTable) Ast {
    return .{
        .allocator = allocator,
        .nodes = .empty,
        .string_table = string_table,
        .children_lengths = .empty,
    };
}

pub fn deinit(self: *Ast) void {
    self.nodes.deinit(self.allocator);
}

pub fn peekTagLeft(self: *Ast, node_index: NodeIndex, offset: usize) Tag {
    return self.nodes.items(.tag)[@intFromEnum(node_index - offset)];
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
pub fn addNode(self: *Ast, tag: Tag, value: StringHandle, offset: u32) !NodeIndex {
    return @enumFromInt(try self.nodes.addOne(
        self.allocator,
        .{
            .tag = tag,
            .text = value,
            .offset = offset,
        },
    ));
}

pub fn last(self: *Ast) NodeIndex {
    return @enumFromInt(self.nodes.len - 1);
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
    PrivateMethodDecl,
    PrivateAbstractMethodDecl,
    DefaultMethodDecl,
    DefaultAbstractMethodDecl,
    ProtectedMethodDecl,
    ProtectedAbstractMethodDecl,

    PublicFieldDecl,
    PublicAbstractFieldDecl,
    PrivateFieldDecl,
    PrivateAbstractFieldDecl,
    DefaultFieldDecl,
    DefaultAbstractFieldDecl,
    ProtectedFieldDecl,
    ProtectedAbstractFieldDecl,

    PublicInnerClassDecl,
    PublicAbstractInnerClassDecl,
    PrivateInnerClassDecl,
    PrivateAbstractInnerClassDecl,
    DefaultInnerClassDecl,
    DefaultAbstractInnerClassDecl,
    ProtectedInnerClassDecl,
    ProtectedAbstractInnerClassDecl,
};

const std = @import("std");
const StringTable = @import("StringTable.zig");
const StringHandle = StringTable.StringHandle;
