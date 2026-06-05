const std = @import("std");
const Ast = @import("../parser/Ast.zig");
const Db = @import("Db.zig");
const StringTable = @import("../StringTable.zig");
const StringHandle = StringTable.StringHandle;

const Extractor = @This();

// Core state
db: *Db,
ast: *Ast,
allocator: std.mem.Allocator,

// Current file being extracted
file_index: Db.File.Index,

// Scope tracking during extraction
current_package: Db.Package.Index,
current_class: ?Db.Class.Index,
current_method: ?Db.Method.Index,

// Generation for new entities (set from db.current_generation)
generation: u32,

// Temporary storage for collecting parts
parts_buffer: std.ArrayList(StringHandle),

pub fn extract(
    db: *Db,
    ast: *Ast,
    allocator: std.mem.Allocator,
    file_path: StringHandle,
    last_modified: i64,
) !Db.File.Index {
    var extractor = Extractor{
        .db = db,
        .ast = ast,
        .allocator = allocator,
        .file_index = undefined,
        .current_package = .default,
        .current_class = null,
        .current_method = null,
        .generation = db.getCurrentGeneration(),
        .parts_buffer = .empty,
    };
    defer extractor.parts_buffer.deinit(allocator);

    // Extract package declaration first
    extractor.current_package = try extractor.extractPackageDecl();

    // Extract imports
    const imports_start: u32 = @intCast(db.imports.items.len);
    try extractor.extractImports();
    const imports_end: u32 = @intCast(db.imports.items.len);

    // Create file entry
    const file = Db.File{
        .path = file_path,
        .package = extractor.current_package,
        .imports = .{ .offset = imports_start, .length = imports_end - imports_start },
        .top_level_classes = .{ .offset = 0, .length = 0 }, // Will be updated
        .last_modified = last_modified,
    };
    extractor.file_index = try db.addFile(file);

    // Extract top-level type declarations
    const classes_start: u32 = @intCast(db.classes.items.len);
    try extractor.extractTopLevelDecls();
    const classes_end: u32 = @intCast(db.classes.items.len);

    // Update file with class slice
    db.getFileMut(extractor.file_index).top_level_classes = .{
        .offset = classes_start,
        .length = classes_end - classes_start,
    };

    return extractor.file_index;
}

// ============================================================================
// Package Extraction
// ============================================================================

fn extractPackageDecl(self: *Extractor) !Db.Package.Index {
    const tags = self.ast.nodes.items(.tag);

    // Find PackageDecl node
    for (tags, 0..) |tag, i| {
        if (tag == .PackageDecl) {
            const node: Ast.NodeIndex = @enumFromInt(i);
            try self.collectQualifiedNameParts(node);
            return self.db.getOrCreatePackage(self.parts_buffer.items);
        }
    }

    // No package declaration - use default package
    return .default;
}

// ============================================================================
// Import Extraction
// ============================================================================

fn extractImports(self: *Extractor) !void {
    const tags = self.ast.nodes.items(.tag);
    const offsets = self.ast.nodes.items(.offset);

    for (tags, 0..) |tag, i| {
        if (tag == .ImportDecl) {
            const node: Ast.NodeIndex = @enumFromInt(i);
            try self.extractImport(node, offsets[i]);
        }
    }
}

fn extractImport(self: *Extractor, node: Ast.NodeIndex, offset: u32) !void {
    // Collect all identifier parts
    try self.collectQualifiedNameParts(node);

    if (self.parts_buffer.items.len == 0) return;

    const parts = self.parts_buffer.items;

    // Check for static import
    var is_static = false;
    var start_idx: usize = 0;
    if (parts.len > 0) {
        const first_part = self.db.strings.toSlice(parts[0]);
        if (std.mem.eql(u8, first_part, "static")) {
            is_static = true;
            start_idx = 1;
        }
    }

    const effective_parts = parts[start_idx..];
    if (effective_parts.len == 0) return;

    // Package is everything except the last part (class name or "*")
    const pkg_parts = effective_parts[0 .. effective_parts.len - 1];
    const package = try self.db.getOrCreatePackage(pkg_parts);
    const class_name = effective_parts[effective_parts.len - 1];

    _ = try self.db.addImport(.{
        .package = package,
        .class_name = class_name,
        .is_static = is_static,
        .offset = offset,
    });
}

// ============================================================================
// Type Declaration Extraction
// ============================================================================

fn extractTopLevelDecls(self: *Extractor) !void {
    const tags = self.ast.nodes.items(.tag);

    var i: usize = 0;
    while (i < tags.len) {
        const tag = tags[i];
        const node: Ast.NodeIndex = @enumFromInt(i);

        if (isClassDecl(tag) or isInterfaceDecl(tag) or isEnumDecl(tag) or isRecordDecl(tag)) {
            _ = try self.extractClass(node, .none);
        }

        // Skip to next top-level node
        const child_count = self.ast.children_lengths.get(node) orelse 0;
        i += 1 + child_count;
    }
}

fn extractClass(self: *Extractor, node: Ast.NodeIndex, enclosing: Db.Class.Index) error{OutOfMemory}!Db.Class.Index {
    const tag = self.ast.getTag(node);
    const name = self.ast.getText(node);
    const offset = self.ast.getOffset(node);
    const end_offset = self.computeEndOffset(node);

    const visibility = extractVisibility(tag);
    const flags = extractClassFlags(tag);

    // Record class start indices for members
    const methods_start: u32 = @intCast(self.db.methods.items.len);
    const fields_start: u32 = @intCast(self.db.fields.items.len);
    const inner_classes_start: u32 = @intCast(self.db.classes.items.len + 1); // +1 for this class
    const type_params_start: u32 = @intCast(self.db.type_params.items.len);

    // Create class entry (will update slices later)
    const class = Db.Class{
        .name = name,
        .package = self.current_package,
        .file = self.file_index,
        .offset = offset,
        .end_offset = end_offset,
        .visibility = visibility,
        .flags = flags,
        .superclass = .Object,
        .interfaces = .{ .offset = 0, .length = 0 },
        .type_params = .{ .offset = 0, .length = 0 },
        .enclosing = enclosing,
        .methods = .{ .offset = 0, .length = 0 },
        .fields = .{ .offset = 0, .length = 0 },
        .inner_classes = .{ .offset = 0, .length = 0 },
        .generation = self.generation,
    };

    const class_index = try self.db.addClass(class);

    // Save and set current class
    const prev_class = self.current_class;
    self.current_class = class_index;
    defer self.current_class = prev_class;

    // Extract class members
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        try self.extractClassMember(child, class_index);
    }

    // Update class with member slices
    const class_ptr = self.db.getClassMut(class_index);
    class_ptr.methods = .{
        .offset = methods_start,
        .length = @intCast(self.db.methods.items.len - methods_start),
    };
    class_ptr.fields = .{
        .offset = fields_start,
        .length = @intCast(self.db.fields.items.len - fields_start),
    };
    class_ptr.inner_classes = .{
        .offset = inner_classes_start,
        .length = @intCast(self.db.classes.items.len - inner_classes_start),
    };
    class_ptr.type_params = .{
        .offset = type_params_start,
        .length = @intCast(self.db.type_params.items.len - type_params_start),
    };

    return class_index;
}

fn extractClassMember(self: *Extractor, node: Ast.NodeIndex, class_index: Db.Class.Index) !void {
    const tag = self.ast.getTag(node);

    if (isMethodDecl(tag)) {
        _ = try self.extractMethod(node, class_index, false);
    } else if (tag == .ConstructorDecl) {
        _ = try self.extractMethod(node, class_index, true);
    } else if (isFieldDecl(tag)) {
        _ = try self.extractField(node, class_index);
    } else if (isInnerClassDecl(tag) or isInterfaceDecl(tag) or isEnumDecl(tag)) {
        _ = try self.extractClass(node, class_index);
    } else if (tag == .Extends) {
        try self.extractExtends(node, class_index);
    } else if (tag == .Implements) {
        try self.extractImplements(node, class_index);
    } else if (tag == .TypeParameter) {
        try self.extractTypeParameter(node);
    } else if (tag == .EnumConstant) {
        // Enum constants are like static fields
        try self.extractEnumConstant(node, class_index);
    }
}

// ============================================================================
// Method Extraction
// ============================================================================

fn extractMethod(self: *Extractor, node: Ast.NodeIndex, class_index: Db.Class.Index, is_constructor: bool) !Db.Method.Index {
    const tag = self.ast.getTag(node);
    const name = self.ast.getText(node);
    const offset = self.ast.getOffset(node);
    const end_offset = self.computeEndOffset(node);

    const visibility = if (is_constructor) .public else extractVisibility(tag);
    var flags = extractMethodFlags(tag);
    flags.is_constructor = is_constructor;

    // Record start indices
    const params_start: u32 = @intCast(self.db.parameters.items.len);
    const type_params_start: u32 = @intCast(self.db.type_params.items.len);
    const calls_start: u32 = @intCast(self.db.method_calls.items.len);
    const field_refs_start: u32 = @intCast(self.db.field_refs.items.len);
    const type_refs_start: u32 = @intCast(self.db.type_refs.items.len);

    // Create method entry
    const method = Db.Method{
        .name = name,
        .class = class_index,
        .offset = offset,
        .end_offset = end_offset,
        .visibility = visibility,
        .flags = flags,
        .return_type = .none,
        .parameters = .{ .offset = 0, .length = 0 },
        .type_params = .{ .offset = 0, .length = 0 },
        .throws = .{ .offset = 0, .length = 0 },
        .outgoing_calls = .{ .offset = 0, .length = 0 },
        .field_accesses = .{ .offset = 0, .length = 0 },
        .type_usages = .{ .offset = 0, .length = 0 },
        .incoming_calls = .{ .offset = 0, .length = 0 },
        .generation = self.generation,
    };

    const method_index = try self.db.addMethod(method);

    // Save and set current method
    const prev_method = self.current_method;
    self.current_method = method_index;
    defer self.current_method = prev_method;

    // Extract method children (parameters, body, etc.)
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        try self.extractMethodChild(child, method_index);
    }

    // Update method with slices
    const method_ptr = self.db.getMethodMut(method_index);
    method_ptr.parameters = .{
        .offset = params_start,
        .length = @intCast(self.db.parameters.items.len - params_start),
    };
    method_ptr.type_params = .{
        .offset = type_params_start,
        .length = @intCast(self.db.type_params.items.len - type_params_start),
    };
    method_ptr.outgoing_calls = .{
        .offset = calls_start,
        .length = @intCast(self.db.method_calls.items.len - calls_start),
    };
    method_ptr.field_accesses = .{
        .offset = field_refs_start,
        .length = @intCast(self.db.field_refs.items.len - field_refs_start),
    };
    method_ptr.type_usages = .{
        .offset = type_refs_start,
        .length = @intCast(self.db.type_refs.items.len - type_refs_start),
    };

    // Check for varargs in last parameter
    if (method_ptr.parameters.length > 0) {
        const last_param_idx = method_ptr.parameters.offset + method_ptr.parameters.length - 1;
        if (self.db.parameters.items[last_param_idx].is_varargs) {
            method_ptr.flags.is_varargs = true;
        }
    }

    return method_index;
}

fn extractMethodChild(self: *Extractor, node: Ast.NodeIndex, method_index: Db.Method.Index) !void {
    const tag = self.ast.getTag(node);

    switch (tag) {
        .Parameter => try self.extractParameter(node),
        .TypeParameter => try self.extractTypeParameter(node),
        .Type, .ArrayType, .GenericType => {
            // This is likely the return type
            const type_ref_idx = try self.extractTypeRef(node, .return_type);
            self.db.getMethodMut(method_index).return_type = type_ref_idx;
        },
        .Throws => try self.extractThrows(node, method_index),
        .Block => try self.extractBlock(node),
        else => {
            // Recursively check for references in other nodes
            try self.extractReferencesFromNode(node);
        },
    }
}

// ============================================================================
// Field Extraction
// ============================================================================

fn extractField(self: *Extractor, node: Ast.NodeIndex, class_index: Db.Class.Index) !Db.Field.Index {
    const tag = self.ast.getTag(node);
    const name = self.ast.getText(node);
    const offset = self.ast.getOffset(node);
    const end_offset = self.computeEndOffset(node);

    const visibility = extractVisibility(tag);
    const flags = extractFieldFlags(tag);

    // Find type child
    var type_ref_idx: ?Db.TypeRef.Index = null;
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        const child_tag = self.ast.getTag(child);
        if (child_tag == .Type or child_tag == .ArrayType or child_tag == .GenericType) {
            type_ref_idx = try self.extractTypeRef(child, .field_type);
            break;
        }
    }

    const field = Db.Field{
        .name = name,
        .class = class_index,
        .type_ref = type_ref_idx orelse @enumFromInt(0),
        .offset = offset,
        .end_offset = end_offset,
        .visibility = visibility,
        .flags = flags,
        .generation = self.generation,
    };

    return self.db.addField(field);
}

fn extractEnumConstant(self: *Extractor, node: Ast.NodeIndex, class_index: Db.Class.Index) !void {
    const name = self.ast.getText(node);
    const offset = self.ast.getOffset(node);
    const end_offset = self.computeEndOffset(node);

    // Enum constants are implicitly public static final
    const field = Db.Field{
        .name = name,
        .class = class_index,
        .type_ref = @enumFromInt(0), // Type is the enum itself
        .offset = offset,
        .end_offset = end_offset,
        .visibility = .public,
        .flags = .{ .is_static = true, .is_final = true },
        .generation = self.generation,
    };

    _ = try self.db.addField(field);
}

// ============================================================================
// Parameter Extraction
// ============================================================================

fn extractParameter(self: *Extractor, node: Ast.NodeIndex) !void {
    const name = self.ast.getText(node);
    const offset = self.ast.getOffset(node);

    // Find type child and check for varargs
    var type_ref_idx: ?Db.TypeRef.Index = null;
    var is_varargs = false;

    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        const child_tag = self.ast.getTag(child);
        if (child_tag == .Type or child_tag == .ArrayType or child_tag == .GenericType) {
            type_ref_idx = try self.extractTypeRef(child, .parameter_type);

            // Check if the type text contains "..."
            const type_text = self.db.strings.toSlice(self.ast.getText(child));
            if (std.mem.indexOf(u8, type_text, "...") != null) {
                is_varargs = true;
            }
        }
    }

    _ = try self.db.addParameter(.{
        .name = name,
        .type_ref = type_ref_idx orelse @enumFromInt(0),
        .offset = offset,
        .is_final = false, // TODO: detect final modifier
        .is_varargs = is_varargs,
    });
}

// ============================================================================
// Type Parameter Extraction
// ============================================================================

fn extractTypeParameter(self: *Extractor, node: Ast.NodeIndex) !void {
    const name = self.ast.getText(node);
    const offset = self.ast.getOffset(node);

    // TODO: extract bounds (extends)
    _ = try self.db.addTypeParam(.{
        .name = name,
        .bounds = .{ .offset = 0, .length = 0 },
        .offset = offset,
    });
}

// ============================================================================
// Type Reference Extraction
// ============================================================================

fn extractTypeRef(self: *Extractor, node: Ast.NodeIndex, context: Db.TypeRef.Context) !Db.TypeRef.Index {
    const tag = self.ast.getTag(node);
    const name = self.ast.getText(node);
    const offset = self.ast.getOffset(node);

    var array_dimensions: u8 = 0;
    if (tag == .ArrayType) {
        // Count array dimensions by looking at the text
        const text = self.db.strings.toSlice(name);
        for (text) |c| {
            if (c == '[') array_dimensions += 1;
        }
    }

    // Collect parts for qualified type names
    try self.collectQualifiedNameParts(node);
    const parts_start: u32 = @intCast(self.db.package_parts.items.len);
    try self.db.package_parts.appendSlice(self.db.allocator, self.parts_buffer.items);
    const parts_len: u32 = @intCast(self.parts_buffer.items.len);

    return self.db.addTypeRef(.{
        .class = .unresolved, // Will be resolved later
        .name = name,
        .parts = .{ .offset = parts_start, .length = parts_len },
        .file = self.file_index,
        .offset = offset,
        .context = context,
        .array_dimensions = array_dimensions,
        .generation = self.generation,
    });
}

// ============================================================================
// Extends/Implements Extraction
// ============================================================================

fn extractExtends(self: *Extractor, node: Ast.NodeIndex, class_index: Db.Class.Index) !void {
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        const child_tag = self.ast.getTag(child);
        if (child_tag == .Type or child_tag == .GenericType) {
            const type_ref_idx = try self.extractTypeRef(child, .extends);
            // Link the type ref back to the class so resolution can set superclass
            const class_ptr = self.db.getClassMut(class_index);
            // Store the type ref index encoded as a Class.Index — the resolver
            // will resolve this to an actual class later. For now, use a sentinel
            // that tells us "look at this type ref".
            _ = type_ref_idx;
            // We can't resolve yet (forward references), but we record the extends
            // type ref. The resolver's resolveTypeRefs pass will resolve the TypeRef,
            // and then we link superclass in a post-pass.
            class_ptr.superclass = .unresolved;
            break;
        }
    }
}

fn extractImplements(self: *Extractor, node: Ast.NodeIndex, class_index: Db.Class.Index) !void {
    const type_refs_start: u32 = @intCast(self.db.type_refs.items.len);

    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        const child_tag = self.ast.getTag(child);
        if (child_tag == .Type or child_tag == .GenericType) {
            _ = try self.extractTypeRef(child, .implements);
        }
    }

    // Record where the implements type refs are so the resolver can find them
    const type_refs_end: u32 = @intCast(self.db.type_refs.items.len);
    if (type_refs_end > type_refs_start) {
        const class_ptr = self.db.getClassMut(class_index);
        // Repurpose interfaces slice to point at type_refs indices
        // The resolver will use these to link actual class indices
        class_ptr.interfaces = .{ .offset = type_refs_start, .length = type_refs_end - type_refs_start };
    }
}

fn extractThrows(self: *Extractor, node: Ast.NodeIndex, method_index: Db.Method.Index) !void {
    const type_refs_start: u32 = @intCast(self.db.type_refs.items.len);

    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        const child_tag = self.ast.getTag(child);
        if (child_tag == .Type or child_tag == .GenericType) {
            _ = try self.extractTypeRef(child, .throws);
        }
    }

    const type_refs_end: u32 = @intCast(self.db.type_refs.items.len);
    if (type_refs_end > type_refs_start) {
        const method_ptr = self.db.getMethodMut(method_index);
        method_ptr.throws = .{ .offset = type_refs_start, .length = type_refs_end - type_refs_start };
    }
}

// ============================================================================
// Block/Statement Extraction (for references)
// ============================================================================

fn extractBlock(self: *Extractor, node: Ast.NodeIndex) !void {
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        try self.extractReferencesFromNode(child);
    }
}

fn extractReferencesFromNode(self: *Extractor, node: Ast.NodeIndex) error{OutOfMemory}!void {
    const tag = self.ast.getTag(node);

    switch (tag) {
        .MethodCall, .FunctionCall => try self.extractMethodCall(node),
        .FieldAccess => try self.extractFieldAccess(node),
        .ConstructorCall, .NewExpression => try self.extractConstructorCall(node),
        .LocalVariableDeclaration => try self.extractLocalVarDecl(node),
        .Type, .GenericType, .ArrayType => {
            _ = try self.extractTypeRef(node, .local_variable);
        },
        .CastExpression => try self.extractCast(node),
        .InstanceofExpression => try self.extractInstanceof(node),
        .Block => try self.extractBlock(node),
        else => {
            // Recursively process children
            var child_iter = self.ast.children(node);
            while (child_iter.next()) |child| {
                try self.extractReferencesFromNode(child);
            }
        },
    }
}

fn extractMethodCall(self: *Extractor, node: Ast.NodeIndex) !void {
    const method_index = self.current_method orelse return;
    const name = self.ast.getText(node);
    const offset = self.ast.getOffset(node);

    _ = try self.db.addMethodCall(.{
        .caller = method_index,
        .callee = .unresolved, // Will be resolved later
        .name = name,
        .file = self.file_index,
        .offset = offset,
        .receiver_type = .unresolved, // Will be resolved later
        .generation = self.generation,
    });

    // Process children for nested calls
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        try self.extractReferencesFromNode(child);
    }
}

fn extractFieldAccess(self: *Extractor, node: Ast.NodeIndex) !void {
    const method_index = self.current_method orelse return;
    const name = self.ast.getText(node);
    const offset = self.ast.getOffset(node);

    // Check if this is a write (assignment target)
    const parent = self.ast.getParent(node);
    const is_write = if (parent != .none) self.ast.getTag(parent) == .Assignment else false;

    _ = try self.db.addFieldRef(.{
        .accessor = method_index,
        .field = .unresolved, // Will be resolved later
        .name = name,
        .file = self.file_index,
        .offset = offset,
        .is_write = is_write,
        .generation = self.generation,
    });

    // Process children
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        try self.extractReferencesFromNode(child);
    }
}

fn extractConstructorCall(self: *Extractor, node: Ast.NodeIndex) !void {
    // Extract type being constructed
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        const child_tag = self.ast.getTag(child);
        if (child_tag == .Type or child_tag == .GenericType) {
            _ = try self.extractTypeRef(child, .new_expression);
        } else {
            try self.extractReferencesFromNode(child);
        }
    }
}

fn extractLocalVarDecl(self: *Extractor, node: Ast.NodeIndex) !void {
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        const child_tag = self.ast.getTag(child);
        if (child_tag == .Type or child_tag == .GenericType or child_tag == .ArrayType) {
            _ = try self.extractTypeRef(child, .local_variable);
        } else {
            try self.extractReferencesFromNode(child);
        }
    }
}

fn extractCast(self: *Extractor, node: Ast.NodeIndex) !void {
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        const child_tag = self.ast.getTag(child);
        if (child_tag == .Type or child_tag == .GenericType) {
            _ = try self.extractTypeRef(child, .cast);
        } else {
            try self.extractReferencesFromNode(child);
        }
    }
}

fn extractInstanceof(self: *Extractor, node: Ast.NodeIndex) !void {
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        const child_tag = self.ast.getTag(child);
        if (child_tag == .Type or child_tag == .GenericType) {
            _ = try self.extractTypeRef(child, .instanceof);
        } else {
            try self.extractReferencesFromNode(child);
        }
    }
}

// ============================================================================
// Helper Functions
// ============================================================================

fn collectQualifiedNameParts(self: *Extractor, node: Ast.NodeIndex) !void {
    self.parts_buffer.clearRetainingCapacity();

    // Collect all Identifier children
    var child_iter = self.ast.children(node);
    while (child_iter.next()) |child| {
        const child_tag = self.ast.getTag(child);
        if (child_tag == .Identifier) {
            try self.parts_buffer.append(self.allocator, self.ast.getText(child));
        } else if (child_tag == .Type or child_tag == .GenericType) {
            // For types, the name is directly on the node
            try self.parts_buffer.append(self.allocator, self.ast.getText(child));
        }
    }

    // If no children with identifiers, use the node's own text
    if (self.parts_buffer.items.len == 0) {
        const text = self.ast.getText(node);
        if (text != .empty) {
            try self.parts_buffer.append(self.allocator, text);
        }
    }
}

fn computeEndOffset(self: *Extractor, node: Ast.NodeIndex) u32 {
    // Find the last node in this subtree and use its offset
    const subtree_end = self.ast.getSubtreeEnd(node);
    return self.ast.getOffset(subtree_end);
}

// ============================================================================
// Tag Classification Helpers
// ============================================================================

fn isClassDecl(tag: Ast.Tag) bool {
    return switch (tag) {
        .PublicClassDecl,
        .PublicAbstractClassDecl,
        .PrivateClassDecl,
        .PrivateAbstractClassDecl,
        .DefaultClassDecl,
        .DefaultAbstractClassDecl,
        .ProtectedClassDecl,
        .ProtectedAbstractClassDecl,
        => true,
        else => false,
    };
}

fn isInnerClassDecl(tag: Ast.Tag) bool {
    return switch (tag) {
        .PublicInnerClassDecl,
        .PublicAbstractInnerClassDecl,
        .PrivateInnerClassDecl,
        .PrivateAbstractInnerClassDecl,
        .DefaultInnerClassDecl,
        .DefaultAbstractInnerClassDecl,
        .ProtectedInnerClassDecl,
        .ProtectedAbstractInnerClassDecl,
        => true,
        else => false,
    };
}

fn isInterfaceDecl(tag: Ast.Tag) bool {
    return switch (tag) {
        .PublicInterfaceDecl,
        .PublicAbstractInterfaceDecl,
        .PrivateInterfaceDecl,
        .PrivateAbstractInterfaceDecl,
        .DefaultInterfaceDecl,
        .DefaultAbstractInterfaceDecl,
        .ProtectedInterfaceDecl,
        .ProtectedAbstractInterfaceDecl,
        => true,
        else => false,
    };
}

fn isEnumDecl(tag: Ast.Tag) bool {
    return switch (tag) {
        .PublicEnumDecl,
        .PrivateEnumDecl,
        .DefaultEnumDecl,
        .ProtectedEnumDecl,
        => true,
        else => false,
    };
}

fn isRecordDecl(tag: Ast.Tag) bool {
    return switch (tag) {
        .PublicRecordDecl,
        .PrivateRecordDecl,
        .DefaultRecordDecl,
        .ProtectedRecordDecl,
        => true,
        else => false,
    };
}

fn isMethodDecl(tag: Ast.Tag) bool {
    return switch (tag) {
        .PublicMethodDecl,
        .PublicAbstractMethodDecl,
        .PublicStaticMethodDecl,
        .PrivateMethodDecl,
        .PrivateAbstractMethodDecl,
        .PrivateStaticMethodDecl,
        .DefaultMethodDecl,
        .DefaultAbstractMethodDecl,
        .DefaultStaticMethodDecl,
        .ProtectedMethodDecl,
        .ProtectedAbstractMethodDecl,
        .ProtectedStaticMethodDecl,
        .PublicInterfaceDefaultMethodDecl,
        .InterfaceDefaultMethodDecl,
        => true,
        else => false,
    };
}

fn isFieldDecl(tag: Ast.Tag) bool {
    return switch (tag) {
        .PublicFieldDecl,
        .PublicAbstractFieldDecl,
        .PublicStaticFieldDecl,
        .PrivateFieldDecl,
        .PrivateAbstractFieldDecl,
        .PrivateStaticFieldDecl,
        .DefaultFieldDecl,
        .DefaultAbstractFieldDecl,
        .DefaultStaticFieldDecl,
        .ProtectedFieldDecl,
        .ProtectedAbstractFieldDecl,
        .ProtectedStaticFieldDecl,
        => true,
        else => false,
    };
}

fn extractVisibility(tag: Ast.Tag) Db.Visibility {
    const tag_name = @tagName(tag);
    if (std.mem.startsWith(u8, tag_name, "Public")) return .public;
    if (std.mem.startsWith(u8, tag_name, "Private")) return .private;
    if (std.mem.startsWith(u8, tag_name, "Protected")) return .protected;
    return .package_private;
}

fn extractClassFlags(tag: Ast.Tag) Db.Class.Flags {
    var flags = Db.Class.Flags{};
    const tag_name = @tagName(tag);

    if (std.mem.indexOf(u8, tag_name, "Abstract") != null) flags.is_abstract = true;
    if (std.mem.indexOf(u8, tag_name, "Interface") != null) flags.is_interface = true;
    if (std.mem.indexOf(u8, tag_name, "Enum") != null) flags.is_enum = true;
    if (std.mem.indexOf(u8, tag_name, "Record") != null) flags.is_record = true;
    if (std.mem.indexOf(u8, tag_name, "Inner") != null) flags.is_static = false; // Inner classes default to non-static

    return flags;
}

fn extractMethodFlags(tag: Ast.Tag) Db.Method.Flags {
    var flags = Db.Method.Flags{};
    const tag_name = @tagName(tag);

    if (std.mem.indexOf(u8, tag_name, "Abstract") != null) flags.is_abstract = true;
    if (std.mem.indexOf(u8, tag_name, "Static") != null) flags.is_static = true;
    if (std.mem.indexOf(u8, tag_name, "InterfaceDefault") != null) flags.is_default = true;

    return flags;
}

fn extractFieldFlags(tag: Ast.Tag) Db.Field.Flags {
    var flags = Db.Field.Flags{};
    const tag_name = @tagName(tag);

    if (std.mem.indexOf(u8, tag_name, "Static") != null) flags.is_static = true;
    // Note: final, volatile, transient would need to be detected from modifiers

    return flags;
}

// ============================================================================
// Tests
// ============================================================================

const Parser = @import("../parser/Parser.zig");

test "extract simple class" {
    const source =
        \\package com.example;
        \\
        \\import java.util.List;
        \\import java.io.*;
        \\
        \\public class MyClass {
        \\    private int field;
        \\
        \\    public void doSomething(String arg) {
        \\        System.out.println(arg);
        \\    }
        \\}
    ;

    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var ast = try Parser.parse(source, &strings, std.testing.allocator, "Test.java");
    defer ast.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    const file_path = try strings.put("Test.java");
    const file_index = try extract(&db, &ast, std.testing.allocator, file_path, 0);

    // Verify file was created
    const file = db.getFile(file_index);
    try std.testing.expectEqualStrings("Test.java", strings.toSlice(file.path));

    // Verify package
    var buf: [256]u8 = undefined;
    const pkg_fqn = db.packageFqn(file.package, &buf);
    try std.testing.expectEqualStrings("com.example", pkg_fqn);

    // Verify imports
    try std.testing.expectEqual(@as(u32, 2), file.imports.length);

    // Verify class
    try std.testing.expectEqual(@as(u32, 1), file.top_level_classes.length);
    const class = db.classes.items[file.top_level_classes.offset];
    try std.testing.expectEqualStrings("MyClass", strings.toSlice(class.name));
    try std.testing.expectEqual(Db.Visibility.public, class.visibility);

    // Verify method
    try std.testing.expectEqual(@as(u32, 1), class.methods.length);
    const method = db.methods.items[class.methods.offset];
    try std.testing.expectEqualStrings("doSomething", strings.toSlice(method.name));
    try std.testing.expectEqual(Db.Visibility.public, method.visibility);

    // Verify field
    try std.testing.expectEqual(@as(u32, 1), class.fields.length);
    const field = db.fields.items[class.fields.offset];
    try std.testing.expectEqualStrings("field", strings.toSlice(field.name));
    try std.testing.expectEqual(Db.Visibility.private, field.visibility);
}

test "extract interface" {
    const source =
        \\public interface MyInterface {
        \\    void method1();
        \\    String method2(int x);
        \\}
    ;

    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var ast = try Parser.parse(source, &strings, std.testing.allocator, "MyInterface.java");
    defer ast.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    const file_path = try strings.put("MyInterface.java");
    _ = try extract(&db, &ast, std.testing.allocator, file_path, 0);

    // Verify interface (user classes start after reserved entries)
    const r = Db.Class.Index.reserved_count;
    try std.testing.expectEqual(@as(usize, r + 1), db.classes.items.len);
    const iface = db.classes.items[r];
    try std.testing.expectEqualStrings("MyInterface", strings.toSlice(iface.name));
    try std.testing.expect(iface.flags.is_interface);
}

test "extract enum" {
    const source =
        \\public enum Color {
        \\    RED,
        \\    GREEN,
        \\    BLUE
        \\}
    ;

    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var ast = try Parser.parse(source, &strings, std.testing.allocator, "Color.java");
    defer ast.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    const file_path = try strings.put("Color.java");
    _ = try extract(&db, &ast, std.testing.allocator, file_path, 0);

    // Verify enum (user classes start after reserved entries)
    const r = Db.Class.Index.reserved_count;
    try std.testing.expectEqual(@as(usize, r + 1), db.classes.items.len);
    const enumClass = db.classes.items[r];
    try std.testing.expectEqualStrings("Color", strings.toSlice(enumClass.name));
    try std.testing.expect(enumClass.flags.is_enum);

    // Verify enum constants as fields
    try std.testing.expectEqual(@as(u32, 3), enumClass.fields.length);
}

test "extract method calls" {
    const source =
        \\public class Test {
        \\    public void caller() {
        \\        helper();
        \\        obj.method();
        \\    }
        \\    private void helper() {}
        \\}
    ;

    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var ast = try Parser.parse(source, &strings, std.testing.allocator, "Test.java");
    defer ast.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    const file_path = try strings.put("Test.java");
    _ = try extract(&db, &ast, std.testing.allocator, file_path, 0);

    // Verify method calls were recorded
    try std.testing.expect(db.method_calls.items.len >= 2);
}

test "incremental re-extraction filters stale entities" {
    // Version 1: Class with methodA
    const source_v1 =
        \\public class MyClass {
        \\    public void methodA() {}
        \\}
    ;

    // Version 2: Same class but with methodB instead
    const source_v2 =
        \\public class MyClass {
        \\    public void methodB() {}
        \\}
    ;

    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    const file_path = try strings.put("MyClass.java");

    // Parse and extract v1
    var ast_v1 = try Parser.parse(source_v1, &strings, std.testing.allocator, "MyClass.java");
    defer ast_v1.deinit();
    const file_index_v1 = try extract(&db, &ast_v1, std.testing.allocator, file_path, 0);

    // Verify v1: should have 1 class, 1 method (methodA)
    const r = Db.Class.Index.reserved_count;
    try std.testing.expectEqual(@as(usize, r + 1), db.classes.items.len);
    try std.testing.expectEqual(@as(usize, 1), db.methods.items.len);

    const method_a = try strings.put("methodA");
    try std.testing.expectEqual(method_a, db.methods.items[0].name);

    // Count valid entities before invalidation
    var valid_before: usize = 0;
    for (db.methods.items) |*method| {
        if (db.isMethodValid(method)) valid_before += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), valid_before);

    // Simulate file edit: invalidate the file
    db.invalidateFile(file_index_v1);

    // methodA should now be stale
    try std.testing.expect(!db.isMethodValid(&db.methods.items[0]));

    // Parse and extract v2
    var ast_v2 = try Parser.parse(source_v2, &strings, std.testing.allocator, "MyClass.java");
    defer ast_v2.deinit();
    _ = try extract(&db, &ast_v2, std.testing.allocator, file_path, 0);

    // Now we have reserved + 2 classes and 2 methods in arrays (old + new)
    try std.testing.expectEqual(@as(usize, r + 2), db.classes.items.len);
    try std.testing.expectEqual(@as(usize, 2), db.methods.items.len);

    // But only 1 valid class and 1 valid method
    var valid_classes: usize = 0;
    for (db.classes.items) |*class| {
        if (db.isClassValid(class)) valid_classes += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), valid_classes);

    var valid_methods: usize = 0;
    for (db.methods.items) |*method| {
        if (db.isMethodValid(method)) valid_methods += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), valid_methods);

    // The valid method should be methodB, not methodA
    const method_b = try strings.put("methodB");
    for (db.methods.items) |*method| {
        if (db.isMethodValid(method)) {
            try std.testing.expectEqual(method_b, method.name);
        }
    }
}
