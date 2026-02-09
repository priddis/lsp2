pub const Ast = @This();
pub const NodeIndex = enum(u32) {
    none = std.math.maxInt(u32),
    _,
};

const Parser = @import("Parser.zig");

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
// Parse errors collected during parsing
parse_errors: std.ArrayListUnmanaged(Parser.ParseError),

pub fn init(allocator: std.mem.Allocator, string_table: *StringTable) Ast {
    return .{
        .allocator = allocator,
        .nodes = .empty,
        .string_table = string_table,
        .children_lengths = .empty,
        .parse_errors = .empty,
    };
}

pub fn print(self: *Ast, writer: *std.Io.Writer) !void {
    if (self.nodes.len == 0) return;
    var index: usize = 0;
    while (index < self.nodes.len) {
        index = try self.printNode(writer, index, 0);
    }
}

fn printNode(self: *Ast, writer: *std.Io.Writer, index: usize, indent: usize) !usize {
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
    self.parse_errors.deinit(self.allocator);
}

pub fn peekTagLeft(self: *Ast, node_index: NodeIndex) Tag {
    return self.nodes.items(.tag)[@intFromEnum(node_index - 1)];
}
pub fn peekTagRight(self: *Ast, node_index: NodeIndex) Tag {
    return self.nodes.items(.tag)[@intFromEnum(node_index + 1)];
}
pub fn getTag(self: *const Ast, node_index: NodeIndex) Tag {
    return self.nodes.items(.tag)[@intFromEnum(node_index)];
}
pub fn getText(self: *const Ast, node_index: NodeIndex) StringHandle {
    return self.nodes.items(.text)[@intFromEnum(node_index)];
}
pub fn getOffset(self: *Ast, node_index: NodeIndex) u32 {
    return self.nodes.items(.offset)[@intFromEnum(node_index)];
}

pub fn last(self: *Ast) NodeIndex {
    return @enumFromInt(self.nodes.len - 1);
}

// ============================================================================
// Navigation Helpers for LSP Analysis
// ============================================================================

/// Find the parent of a node by scanning backwards to find a node whose
/// children span includes the target node.
pub fn getParent(self: *Ast, target: NodeIndex) NodeIndex {
    const targetIdx = @intFromEnum(target);
    if (targetIdx == 0) return .none;

    var i: u32 = 0;
    while (i < targetIdx) {
        const childCount = self.children_lengths.get(@enumFromInt(i)) orelse 0;
        // Check if this node's children span includes the target
        if (childCount > 0 and targetIdx <= i + childCount) {
            // This node contains target, but we want the direct parent
            // Keep searching for a closer parent
            var candidate: NodeIndex = @enumFromInt(i);
            var j = i + 1;
            while (j < targetIdx) {
                const innerCount = self.children_lengths.get(@enumFromInt(j)) orelse 0;
                if (innerCount > 0 and targetIdx <= j + innerCount) {
                    candidate = @enumFromInt(j);
                }
                j += 1;
            }
            return candidate;
        }
        i += 1;
    }
    return .none;
}

/// Get the index of the last node in this node's subtree.
/// If the node has no children, returns the node itself.
pub fn getSubtreeEnd(self: *Ast, node: NodeIndex) NodeIndex {
    const count = self.children_lengths.get(node) orelse 0;
    return @enumFromInt(@intFromEnum(node) + count);
}

/// Check if ancestor contains descendant in its subtree.
pub fn nodeContains(self: *Ast, ancestor: NodeIndex, descendant: NodeIndex) bool {
    const ancestorIdx = @intFromEnum(ancestor);
    const descendantIdx = @intFromEnum(descendant);

    if (descendantIdx <= ancestorIdx) return false;

    const childCount = self.children_lengths.get(ancestor) orelse 0;
    return descendantIdx <= ancestorIdx + childCount;
}

/// Get the next sibling of a node, or .none if this is the last child.
pub fn getNextSibling(self: *Ast, node: NodeIndex) NodeIndex {
    const subtreeEnd = @intFromEnum(self.getSubtreeEnd(node));
    const nextIdx = subtreeEnd + 1;

    // Check if we're past the end of the AST
    if (nextIdx >= self.nodes.len) return .none;

    // Find the parent to check if nextIdx is still within parent's children
    const parent = self.getParent(node);
    if (parent == .none) {
        // No parent means this is a top-level node
        // Next top-level node is a "sibling"
        return @enumFromInt(nextIdx);
    }

    const parentIdx = @intFromEnum(parent);
    const parentChildCount = self.children_lengths.get(parent) orelse 0;

    // Check if next index is still within parent's children range
    if (nextIdx <= parentIdx + parentChildCount) {
        return @enumFromInt(nextIdx);
    }

    return .none;
}

/// Get the previous sibling of a node, or .none if this is the first child.
pub fn getPrevSibling(self: *Ast, node: NodeIndex) NodeIndex {
    const nodeIdx = @intFromEnum(node);
    if (nodeIdx == 0) return .none;

    const parent = self.getParent(node);
    if (parent == .none) {
        // No parent - find previous top-level node
        // Need to scan backwards to find a node whose subtree ends just before us
        var i: u32 = 0;
        while (i < nodeIdx) {
            const subtreeEnd = @intFromEnum(self.getSubtreeEnd(@enumFromInt(i)));
            if (subtreeEnd + 1 == nodeIdx) {
                return @enumFromInt(i);
            }
            i += 1;
        }
        return .none;
    }

    const parentIdx = @intFromEnum(parent);

    // If we're the first child, no previous sibling
    if (nodeIdx == parentIdx + 1) return .none;

    // Scan parent's children to find the one just before us
    var childIdx = parentIdx + 1;
    var prevChild: NodeIndex = .none;

    while (childIdx < nodeIdx) {
        prevChild = @enumFromInt(childIdx);
        const subtreeEnd = @intFromEnum(self.getSubtreeEnd(@enumFromInt(childIdx)));
        childIdx = subtreeEnd + 1;
    }

    return prevChild;
}

/// Find the deepest node that contains the given source offset.
/// Returns .none if no node contains this offset.
pub fn findNodeAtOffset(self: *const Ast, offset: u32) NodeIndex {
    if (self.nodes.len == 0) return .none;

    const offsets = self.nodes.items(.offset);
    var best: NodeIndex = .none;

    // Find the last node whose offset is <= target offset
    // This works because children come after parents and have >= offsets
    for (offsets, 0..) |nodeOffset, i| {
        if (nodeOffset <= offset) {
            best = @enumFromInt(i);
        }
    }

    return best;
}

/// Find the nearest ancestor (including self) matching any of the given tags.
pub fn findEnclosingOfType(self: *Ast, node: NodeIndex, tags: []const Tag) NodeIndex {
    var current: NodeIndex = node;

    while (current != .none) {
        const nodeTag = self.getTag(current);
        for (tags) |tag| {
            if (nodeTag == tag) return current;
        }
        current = self.getParent(current);
    }

    return .none;
}

/// Find the enclosing method of a node.
pub fn findEnclosingMethod(self: *Ast, node: NodeIndex) NodeIndex {
    var current: NodeIndex = node;

    while (current != .none) {
        if (isMethodDecl(self.getTag(current))) {
            return current;
        }
        current = self.getParent(current);
    }

    return .none;
}

/// Find the enclosing class of a node.
pub fn findEnclosingClass(self: *Ast, node: NodeIndex) NodeIndex {
    var current: NodeIndex = node;

    while (current != .none) {
        if (isClassDecl(self.getTag(current))) {
            return current;
        }
        current = self.getParent(current);
    }

    return .none;
}

/// Iterator over the direct children of a node.
pub const ChildIterator = struct {
    ast: *Ast,
    current: u32,
    end: u32,

    pub fn next(self: *ChildIterator) ?NodeIndex {
        if (self.current >= self.end) return null;

        const result: NodeIndex = @enumFromInt(self.current);
        // Skip over this child's subtree to get to the next direct child
        const subtreeEnd = @intFromEnum(self.ast.getSubtreeEnd(result));
        self.current = subtreeEnd + 1;
        return result;
    }

    /// Reset iterator to beginning.
    pub fn reset(self: *ChildIterator, parent: NodeIndex) void {
        const count = self.ast.children_lengths.get(parent) orelse 0;
        self.current = @intFromEnum(parent) + 1;
        self.end = @intFromEnum(parent) + 1 + count;
    }

    /// Collect all children into a slice (caller owns memory).
    pub fn collect(self: *ChildIterator, allocator: std.mem.Allocator) ![]NodeIndex {
        var list = std.ArrayList(NodeIndex).init(allocator);
        while (self.next()) |child| {
            try list.append(child);
        }
        return list.toOwnedSlice();
    }
};

/// Get an iterator over the direct children of a node.
pub fn children(self: *Ast, parent: NodeIndex) ChildIterator {
    const count = self.children_lengths.get(parent) orelse 0;
    return .{
        .ast = self,
        .current = @intFromEnum(parent) + 1,
        .end = @intFromEnum(parent) + 1 + count,
    };
}

/// Iterator that walks up the tree from a node to the root.
pub const AncestorIterator = struct {
    ast: *Ast,
    current: NodeIndex,

    pub fn next(self: *AncestorIterator) ?NodeIndex {
        if (self.current == .none) return null;
        const curr = self.current;
        self.current = self.ast.getParent(curr);
        return curr;
    }

    /// Skip to the next ancestor (don't return the starting node).
    pub fn nextParent(self: *AncestorIterator) ?NodeIndex {
        if (self.current != .none) {
            self.current = self.ast.getParent(self.current);
        }
        if (self.current == .none) return null;
        return self.current;
    }
};

/// Get an iterator that walks up from a node through its ancestors.
/// The first call to next() returns the node itself.
pub fn ancestors(self: *Ast, node: NodeIndex) AncestorIterator {
    return .{
        .ast = self,
        .current = node,
    };
}

/// Get all ancestors as a slice (from node up to root, caller owns memory).
pub fn getAncestorSlice(self: *Ast, node: NodeIndex, allocator: std.mem.Allocator) ![]NodeIndex {
    var list = std.ArrayList(NodeIndex).init(allocator);
    var iter = self.ancestors(node);
    while (iter.next()) |ancestor| {
        try list.append(ancestor);
    }
    return list.toOwnedSlice();
}

/// Get the number of direct children of a node.
pub fn getChildCount(self: *Ast, node: NodeIndex) u32 {
    // Note: children_lengths stores total descendants, not direct children
    // To get direct child count, we need to iterate
    var iter = self.children(node);
    var count: u32 = 0;
    while (iter.next()) |_| {
        count += 1;
    }
    return count;
}

/// Get the depth of a node (0 for root nodes).
pub fn getDepth(self: *Ast, node: NodeIndex) u32 {
    var depth: u32 = 0;
    var current = self.getParent(node);
    while (current != .none) {
        depth += 1;
        current = self.getParent(current);
    }
    return depth;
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
/// Returns the index of the parent method, or .none if the node has no method ancestor
fn findParentMethod(ast: *Ast, targetIdx: Ast.NodeIndex) Ast.NodeIndex {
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

    return .none;
}

fn isClassDecl(tag: Ast.Tag) bool {
    return switch (tag) {
        .PublicClassDecl, .PublicAbstractClassDecl, .PrivateClassDecl, .PrivateAbstractClassDecl, .DefaultClassDecl, .DefaultAbstractClassDecl, .ProtectedClassDecl, .ProtectedAbstractClassDecl => true,
        else => false,
    };
}

fn isMethodDecl(tag: Ast.Tag) bool {
    return switch (tag) {
        .PublicMethodDecl, .PublicAbstractMethodDecl, .PublicStaticMethodDecl, .PrivateMethodDecl, .PrivateAbstractMethodDecl, .PrivateStaticMethodDecl, .DefaultMethodDecl, .DefaultAbstractMethodDecl, .DefaultStaticMethodDecl, .ProtectedMethodDecl, .ProtectedAbstractMethodDecl, .ProtectedStaticMethodDecl, .PublicInterfaceDefaultMethodDecl, .InterfaceDefaultMethodDecl => true,
        else => false,
    };
}

pub const Tag = enum(u8) {
    // Error node - represents unparseable regions in the AST
    // Created when parser encounters syntax errors and must skip tokens
    Error,

    // Top-level declarations
    PackageDecl,
    ImportDecl,
    AnnotationDecl,

    // Class members
    ConstructorDecl,
    InitializerBlock,
    StaticInitializerBlock,

    // One or more Statements
    Block,
    Return,
    Yield,
    If,
    ForLoop,
    EnhancedForLoop,
    WhileLoop,
    DoWhileLoop,
    Switch,
    CaseBlock,
    DefaultBlock,
    Try,
    CatchBlock,
    FinallyBlock,
    Throw,
    Break,
    Continue,
    Assert,
    Synchronized,

    Statement,
    Assignment,
    LocalVariableDeclaration,
    BinaryOp,
    UnaryOp,
    TernaryOp,
    MethodCall, // Call with a.thing() syntax
    FunctionCall, //Static call or private method call without this.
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
    AnonymousClass,
    ArrayInitializer,
    ArrayElement,
    Extends,
    Implements,
    Permits,
    Throws,

    // Types & Parameters
    Type,
    ArrayType,
    GenericType,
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
    PublicInterfaceDefaultMethodDecl,
    InterfaceDefaultMethodDecl,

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

    PublicAnnotationDecl,
    PrivateAnnotationDecl,
    DefaultAnnotationDecl,
    ProtectedAnnotationDecl,

    PublicEnumDecl,
    PrivateEnumDecl,
    DefaultEnumDecl,
    ProtectedEnumDecl,

    EnumConstant,

    // Records (Java 16+)
    PublicRecordDecl,
    PrivateRecordDecl,
    DefaultRecordDecl,
    ProtectedRecordDecl,
    RecordComponent,
};

/// Represents a class definition extracted from the AST.
pub const ClassDef = struct {
    name: StringHandle,
    offset: u32,
    node_index: NodeIndex,
};

/// Represents a method definition extracted from the AST.
pub const MethodDef = struct {
    name: StringHandle,
    offset: u32,
    node_index: NodeIndex,
};

/// Query all class definitions (name and offset) from the AST.
/// Caller owns the returned slice and must free it with the same allocator.
pub fn queryClassDefs(self: *Ast, allocator: std.mem.Allocator) ![]ClassDef {
    var classes = std.ArrayList(ClassDef).init(allocator);
    errdefer classes.deinit();

    const tags = self.nodes.items(.tag);
    const texts = self.nodes.items(.text);
    const offsets = self.nodes.items(.offset);

    for (tags, 0..) |tag, i| {
        if (isClassDecl(tag)) {
            try classes.append(.{
                .name = texts[i],
                .offset = offsets[i],
                .node_index = @enumFromInt(i),
            });
        }
    }

    return classes.toOwnedSlice();
}

/// Query all method definitions (name and offset) from the AST.
/// Caller owns the returned slice and must free it with the same allocator.
pub fn queryMethodDefs(self: *Ast, allocator: std.mem.Allocator) ![]MethodDef {
    var methods = std.ArrayList(MethodDef).init(allocator);
    errdefer methods.deinit();

    const tags = self.nodes.items(.tag);
    const texts = self.nodes.items(.text);
    const offsets = self.nodes.items(.offset);

    for (tags, 0..) |tag, i| {
        if (isMethodDecl(tag)) {
            try methods.append(.{
                .name = texts[i],
                .offset = offsets[i],
                .node_index = @enumFromInt(i),
            });
        }
    }

    return methods.toOwnedSlice();
}

const StringTable = @import("../StringTable.zig");
const StringHandle = StringTable.StringHandle;
const std = @import("std");
const assert = std.debug.assert;
