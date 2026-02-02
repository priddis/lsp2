const std = @import("std");
const Db = @import("db.zig");
const StringTable = @import("StringTable.zig");
const StringHandle = StringTable.StringHandle;

const Resolver = @This();

db: *Db,
allocator: std.mem.Allocator,

// Temporary storage for building incoming references
incoming_calls_builder: std.AutoArrayHashMapUnmanaged(Db.Method.Index, std.ArrayListUnmanaged(Db.MethodCall.Index)),

// ============================================================================
// Public API
// ============================================================================

/// Resolve all references in the database.
/// Should be called after all files have been extracted.
pub fn resolveAll(db: *Db, allocator: std.mem.Allocator) !void {
    var resolver = Resolver{
        .db = db,
        .allocator = allocator,
        .incoming_calls_builder = .{},
    };
    defer resolver.deinit();

    // Phase 1: Resolve type references
    try resolver.resolveTypeRefs();

    // Phase 2: Resolve method calls
    try resolver.resolveMethodCalls();

    // Phase 3: Resolve field references
    try resolver.resolveFieldRefs();

    // Phase 4: Build incoming call lists
    try resolver.buildIncomingCalls();
}

/// Parallel context for resolution workers
const ParallelResolveContext = struct {
    db: *Db,

    // Type refs partition
    type_refs_start: usize,
    type_refs_end: usize,

    // Method calls partition
    method_calls_start: usize,
    method_calls_end: usize,

    // Field refs partition
    field_refs_start: usize,
    field_refs_end: usize,

    fn resolveTypeRefsWorker(ctx: *ParallelResolveContext) void {
        const refs = ctx.db.type_refs.items[ctx.type_refs_start..ctx.type_refs_end];
        for (refs) |*ref| {
            if (!ctx.db.isTypeRefValid(ref)) continue;
            if (ref.class != null) continue;

            const file = ctx.db.getFile(ref.file);
            ref.class = resolveTypeNameStatic(ctx.db, ref.name, ref.parts, file);
        }
    }

    fn resolveMethodCallsWorker(ctx: *ParallelResolveContext) void {
        const calls = ctx.db.method_calls.items[ctx.method_calls_start..ctx.method_calls_end];
        for (calls) |*call| {
            if (!ctx.db.isMethodCallValid(call)) continue;
            if (call.callee != null) continue;

            call.callee = resolveMethodCallStatic(ctx.db, call);
        }
    }

    fn resolveFieldRefsWorker(ctx: *ParallelResolveContext) void {
        const refs = ctx.db.field_refs.items[ctx.field_refs_start..ctx.field_refs_end];
        for (refs) |*ref| {
            if (!ctx.db.isFieldRefValid(ref)) continue;
            if (ref.field != null) continue;

            ref.field = resolveFieldRefStatic(ctx.db, ref);
        }
    }
};

/// Static version of resolveTypeName (no self parameter, for parallel use)
fn resolveTypeNameStatic(db: *Db, name: StringHandle, parts: StringHandle.Slice, file: *const Db.File) ?Db.Class.Index {
    const name_str = db.strings.toSlice(name);

    // Check for primitive types
    if (resolvePrimitiveStatic(name_str)) |prim| {
        return prim;
    }

    // If we have qualified parts, try to resolve directly
    if (parts.length > 1) {
        return resolveQualifiedTypeStatic(db, parts);
    }

    // Simple name - use import resolution
    return resolveSimpleNameStatic(db, name, file);
}

fn resolvePrimitiveStatic(name: []const u8) ?Db.Class.Index {
    if (std.mem.eql(u8, name, "byte")) return .prim_byte;
    if (std.mem.eql(u8, name, "short")) return .prim_short;
    if (std.mem.eql(u8, name, "int")) return .prim_int;
    if (std.mem.eql(u8, name, "long")) return .prim_long;
    if (std.mem.eql(u8, name, "float")) return .prim_float;
    if (std.mem.eql(u8, name, "double")) return .prim_double;
    if (std.mem.eql(u8, name, "boolean")) return .prim_boolean;
    if (std.mem.eql(u8, name, "char")) return .prim_char;
    if (std.mem.eql(u8, name, "void")) return .prim_void;
    return null;
}

fn resolveQualifiedTypeStatic(db: *Db, parts: StringHandle.Slice) ?Db.Class.Index {
    if (parts.length == 0) return null;

    const all_parts = db.package_parts.items[parts.offset..][0..parts.length];
    if (all_parts.len == 0) return null;

    const pkg_parts = all_parts[0 .. all_parts.len - 1];
    const class_name = all_parts[all_parts.len - 1];

    for (db.packages.items, 0..) |pkg, i| {
        if (partsEqualStatic(db, pkg.parts, pkg_parts)) {
            const pkg_index: Db.Package.Index = @enumFromInt(i);
            return db.findClassInPackage(pkg_index, class_name);
        }
    }

    return null;
}

fn resolveSimpleNameStatic(db: *Db, name: StringHandle, file: *const Db.File) ?Db.Class.Index {
    const imports = db.getImportsSlice(file.imports);

    // 1. Check explicit imports
    for (imports) |imp| {
        if (!imp.is_wildcard) {
            if (imp.class_name) |class_name| {
                if (class_name.x == name.x) {
                    return db.findClassInPackage(imp.package, class_name);
                }
            }
        }
    }

    // 2. Check same package
    if (db.findClassInPackage(file.package, name)) |class| {
        return class;
    }

    // 3. Check wildcard imports
    for (imports) |imp| {
        if (imp.is_wildcard) {
            if (db.findClassInPackage(imp.package, name)) |class| {
                return class;
            }
        }
    }

    // 4. Check java.lang (implicit import)
    if (db.findClassInPackage(.java_lang, name)) |class| {
        return class;
    }

    return null;
}

fn partsEqualStatic(db: *Db, slice: StringHandle.Slice, parts: []const StringHandle) bool {
    const stored = db.package_parts.items[slice.offset..][0..slice.length];
    if (stored.len != parts.len) return false;
    for (stored, parts) |a, b| {
        if (a.x != b.x) return false;
    }
    return true;
}

fn resolveMethodCallStatic(db: *Db, call: *const Db.MethodCall) ?Db.Method.Index {
    if (call.receiver_type) |receiver| {
        return findMethodInClassStatic(db, receiver, call.name);
    }

    const caller = db.getMethod(call.caller);
    return findMethodInHierarchyStatic(db, caller.class, call.name);
}

fn findMethodInClassStatic(db: *Db, class_index: Db.Class.Index, name: StringHandle) ?Db.Method.Index {
    const idx = @intFromEnum(class_index);
    if (idx >= db.classes.items.len) return null;

    const class = db.getClass(class_index);
    const methods = db.getMethodsSlice(class.methods);

    for (methods, 0..) |method, i| {
        if (method.name.x == name.x) {
            return @enumFromInt(class.methods.offset + i);
        }
    }

    return null;
}

fn findMethodInHierarchyStatic(db: *Db, class_index: Db.Class.Index, name: StringHandle) ?Db.Method.Index {
    var current: ?Db.Class.Index = class_index;
    var depth: u32 = 0;
    const max_depth: u32 = 100;

    while (current) |cls| {
        if (depth >= max_depth) break;
        depth += 1;

        if (findMethodInClassStatic(db, cls, name)) |method| {
            return method;
        }

        const idx = @intFromEnum(cls);
        if (idx >= db.classes.items.len) break;

        const class = db.getClass(cls);
        current = class.superclass;
    }

    return null;
}

fn resolveFieldRefStatic(db: *Db, ref: *const Db.FieldRef) ?Db.Field.Index {
    const accessor = db.getMethod(ref.accessor);
    return findFieldInHierarchyStatic(db, accessor.class, ref.name);
}

fn findFieldInClassStatic(db: *Db, class_index: Db.Class.Index, name: StringHandle) ?Db.Field.Index {
    const idx = @intFromEnum(class_index);
    if (idx >= db.classes.items.len) return null;

    const class = db.getClass(class_index);
    const fields = db.getFieldsSlice(class.fields);

    for (fields, 0..) |field, i| {
        if (field.name.x == name.x) {
            return @enumFromInt(class.fields.offset + i);
        }
    }

    return null;
}

fn findFieldInHierarchyStatic(db: *Db, class_index: Db.Class.Index, name: StringHandle) ?Db.Field.Index {
    var current: ?Db.Class.Index = class_index;
    var depth: u32 = 0;
    const max_depth: u32 = 100;

    while (current) |cls| {
        if (depth >= max_depth) break;
        depth += 1;

        if (findFieldInClassStatic(db, cls, name)) |field| {
            return field;
        }

        const idx = @intFromEnum(cls);
        if (idx >= db.classes.items.len) break;

        const class = db.getClass(cls);
        current = class.superclass;
    }

    return null;
}

/// Resolve all references in parallel using multiple threads.
pub fn resolveAllParallel(db: *Db, allocator: std.mem.Allocator, num_threads: u32) !void {
    const thread_count = @max(1, @min(num_threads, 64));

    // Phase 1: Parallel type resolution
    {
        const total = db.type_refs.items.len;
        const chunk_size = (total + thread_count - 1) / thread_count;

        var contexts: [64]ParallelResolveContext = undefined;
        var threads: [64]std.Thread = undefined;
        var spawned: usize = 0;

        var start: usize = 0;
        while (start < total) : (spawned += 1) {
            const end = @min(start + chunk_size, total);
            contexts[spawned] = .{
                .db = db,
                .type_refs_start = start,
                .type_refs_end = end,
                .method_calls_start = 0,
                .method_calls_end = 0,
                .field_refs_start = 0,
                .field_refs_end = 0,
            };
            threads[spawned] = try std.Thread.spawn(.{}, ParallelResolveContext.resolveTypeRefsWorker, .{&contexts[spawned]});
            start = end;
        }

        for (0..spawned) |i| {
            threads[i].join();
        }
    }

    // Phase 2: Parallel method call resolution
    {
        const total = db.method_calls.items.len;
        const chunk_size = (total + thread_count - 1) / thread_count;

        var contexts: [64]ParallelResolveContext = undefined;
        var threads: [64]std.Thread = undefined;
        var spawned: usize = 0;

        var start: usize = 0;
        while (start < total) : (spawned += 1) {
            const end = @min(start + chunk_size, total);
            contexts[spawned] = .{
                .db = db,
                .type_refs_start = 0,
                .type_refs_end = 0,
                .method_calls_start = start,
                .method_calls_end = end,
                .field_refs_start = 0,
                .field_refs_end = 0,
            };
            threads[spawned] = try std.Thread.spawn(.{}, ParallelResolveContext.resolveMethodCallsWorker, .{&contexts[spawned]});
            start = end;
        }

        for (0..spawned) |i| {
            threads[i].join();
        }
    }

    // Phase 3: Parallel field reference resolution
    {
        const total = db.field_refs.items.len;
        const chunk_size = (total + thread_count - 1) / thread_count;

        var contexts: [64]ParallelResolveContext = undefined;
        var threads: [64]std.Thread = undefined;
        var spawned: usize = 0;

        var start: usize = 0;
        while (start < total) : (spawned += 1) {
            const end = @min(start + chunk_size, total);
            contexts[spawned] = .{
                .db = db,
                .type_refs_start = 0,
                .type_refs_end = 0,
                .method_calls_start = 0,
                .method_calls_end = 0,
                .field_refs_start = start,
                .field_refs_end = end,
            };
            threads[spawned] = try std.Thread.spawn(.{}, ParallelResolveContext.resolveFieldRefsWorker, .{&contexts[spawned]});
            start = end;
        }

        for (0..spawned) |i| {
            threads[i].join();
        }
    }

    // Phase 4: Build incoming call lists (serial - needs aggregation)
    var resolver = Resolver{
        .db = db,
        .allocator = allocator,
        .incoming_calls_builder = .{},
    };
    defer resolver.deinit();
    try resolver.buildIncomingCalls();
}

/// Resolve references for a single file (for incremental updates).
pub fn resolveForFile(db: *Db, allocator: std.mem.Allocator, file_index: Db.File.Index) !void {
    var resolver = Resolver{
        .db = db,
        .allocator = allocator,
        .incoming_calls_builder = .{},
    };
    defer resolver.deinit();

    const file = db.getFile(file_index);

    // Resolve type refs in this file
    for (db.type_refs.items) |*ref| {
        if (ref.file == file_index and ref.class == null) {
            ref.class = resolver.resolveTypeName(ref.name, ref.parts, file);
        }
    }

    // Resolve method calls from methods in this file
    for (db.method_calls.items) |*call| {
        if (call.file == file_index and call.callee == null) {
            call.callee = resolver.resolveMethodCall(call);
        }
    }

    // Resolve field refs in this file
    for (db.field_refs.items) |*ref| {
        if (ref.file == file_index and ref.field == null) {
            ref.field = resolver.resolveFieldRef(ref);
        }
    }
}

fn deinit(self: *Resolver) void {
    var iter = self.incoming_calls_builder.iterator();
    while (iter.next()) |entry| {
        entry.value_ptr.deinit(self.allocator);
    }
    self.incoming_calls_builder.deinit(self.allocator);
}

// ============================================================================
// Type Resolution
// ============================================================================

fn resolveTypeRefs(self: *Resolver) !void {
    for (self.db.type_refs.items) |*ref| {
        // Skip stale references
        if (!self.db.isTypeRefValid(ref)) continue;

        if (ref.class != null) continue; // Already resolved

        const file = self.db.getFile(ref.file);
        ref.class = self.resolveTypeName(ref.name, ref.parts, file);
    }
}

fn resolveTypeName(self: *Resolver, name: StringHandle, parts: StringHandle.Slice, file: *const Db.File) ?Db.Class.Index {
    const name_str = self.db.strings.toSlice(name);

    // Check for primitive types
    if (self.resolvePrimitive(name_str)) |prim| {
        return prim;
    }

    // If we have qualified parts, try to resolve directly
    if (parts.length > 1) {
        return self.resolveQualifiedType(parts);
    }

    // Simple name - use import resolution
    return self.resolveSimpleName(name, file);
}

fn resolvePrimitive(self: *Resolver, name: []const u8) ?Db.Class.Index {
    _ = self;
    if (std.mem.eql(u8, name, "byte")) return .prim_byte;
    if (std.mem.eql(u8, name, "short")) return .prim_short;
    if (std.mem.eql(u8, name, "int")) return .prim_int;
    if (std.mem.eql(u8, name, "long")) return .prim_long;
    if (std.mem.eql(u8, name, "float")) return .prim_float;
    if (std.mem.eql(u8, name, "double")) return .prim_double;
    if (std.mem.eql(u8, name, "boolean")) return .prim_boolean;
    if (std.mem.eql(u8, name, "char")) return .prim_char;
    if (std.mem.eql(u8, name, "void")) return .prim_void;
    return null;
}

fn resolveQualifiedType(self: *Resolver, parts: StringHandle.Slice) ?Db.Class.Index {
    if (parts.length == 0) return null;

    // Package is all but last part, class name is last part
    const all_parts = self.db.package_parts.items[parts.offset..][0..parts.length];
    if (all_parts.len == 0) return null;

    const pkg_parts = all_parts[0 .. all_parts.len - 1];
    const class_name = all_parts[all_parts.len - 1];

    // Find or check package exists
    for (self.db.packages.items, 0..) |pkg, i| {
        if (self.partsEqual(pkg.parts, pkg_parts)) {
            const pkg_index: Db.Package.Index = @enumFromInt(i);
            return self.db.findClassInPackage(pkg_index, class_name);
        }
    }

    return null;
}

fn resolveSimpleName(self: *Resolver, name: StringHandle, file: *const Db.File) ?Db.Class.Index {
    const imports = self.db.getImportsSlice(file.imports);

    // 1. Check explicit imports
    for (imports) |imp| {
        if (!imp.is_wildcard) {
            if (imp.class_name) |class_name| {
                if (class_name.x == name.x) {
                    return self.db.findClassInPackage(imp.package, class_name);
                }
            }
        }
    }

    // 2. Check same package
    if (self.db.findClassInPackage(file.package, name)) |class| {
        return class;
    }

    // 3. Check wildcard imports
    for (imports) |imp| {
        if (imp.is_wildcard) {
            if (self.db.findClassInPackage(imp.package, name)) |class| {
                return class;
            }
        }
    }

    // 4. Check java.lang (implicit import)
    if (self.db.findClassInPackage(.java_lang, name)) |class| {
        return class;
    }

    return null;
}

fn partsEqual(self: *Resolver, slice: StringHandle.Slice, parts: []const StringHandle) bool {
    const stored = self.db.package_parts.items[slice.offset..][0..slice.length];
    if (stored.len != parts.len) return false;
    for (stored, parts) |a, b| {
        if (a.x != b.x) return false;
    }
    return true;
}

// ============================================================================
// Method Call Resolution
// ============================================================================

fn resolveMethodCalls(self: *Resolver) !void {
    for (self.db.method_calls.items) |*call| {
        // Skip stale references
        if (!self.db.isMethodCallValid(call)) continue;

        if (call.callee != null) continue; // Already resolved

        call.callee = self.resolveMethodCall(call);
    }
}

fn resolveMethodCall(self: *Resolver, call: *const Db.MethodCall) ?Db.Method.Index {
    // If we have a receiver type, search that class
    if (call.receiver_type) |receiver| {
        return self.findMethodInClass(receiver, call.name);
    }

    // No receiver - could be:
    // 1. Method in same class
    // 2. Static import
    // 3. Inherited method

    // Get the caller's class
    const caller = self.db.getMethod(call.caller);
    const caller_class = caller.class;

    // Search in caller's class and superclasses
    return self.findMethodInHierarchy(caller_class, call.name);
}

fn findMethodInClass(self: *Resolver, class_index: Db.Class.Index, name: StringHandle) ?Db.Method.Index {
    // Handle primitive pseudo-classes (they have no methods)
    const idx = @intFromEnum(class_index);
    if (idx < @intFromEnum(Db.Class.Index.prim_byte)) {
        // This is a well-known class index, might not have been populated yet
    }
    if (idx >= self.db.classes.items.len) return null;

    const class = self.db.getClass(class_index);
    const methods = self.db.getMethodsSlice(class.methods);

    for (methods, 0..) |method, i| {
        if (method.name.x == name.x) {
            return @enumFromInt(class.methods.offset + i);
        }
    }

    return null;
}

fn findMethodInHierarchy(self: *Resolver, class_index: Db.Class.Index, name: StringHandle) ?Db.Method.Index {
    var current: ?Db.Class.Index = class_index;
    var depth: u32 = 0;
    const max_depth: u32 = 100; // Prevent infinite loops

    while (current) |cls| {
        if (depth >= max_depth) break;
        depth += 1;

        if (self.findMethodInClass(cls, name)) |method| {
            return method;
        }

        // Move to superclass
        const idx = @intFromEnum(cls);
        if (idx >= self.db.classes.items.len) break;

        const class = self.db.getClass(cls);
        current = class.superclass;
    }

    return null;
}

// ============================================================================
// Field Reference Resolution
// ============================================================================

fn resolveFieldRefs(self: *Resolver) !void {
    for (self.db.field_refs.items) |*ref| {
        // Skip stale references
        if (!self.db.isFieldRefValid(ref)) continue;

        if (ref.field != null) continue; // Already resolved

        ref.field = self.resolveFieldRef(ref);
    }
}

fn resolveFieldRef(self: *Resolver, ref: *const Db.FieldRef) ?Db.Field.Index {
    // Get the accessor's class
    const accessor = self.db.getMethod(ref.accessor);
    const accessor_class = accessor.class;

    // Search in accessor's class and superclasses
    return self.findFieldInHierarchy(accessor_class, ref.name);
}

fn findFieldInClass(self: *Resolver, class_index: Db.Class.Index, name: StringHandle) ?Db.Field.Index {
    const idx = @intFromEnum(class_index);
    if (idx >= self.db.classes.items.len) return null;

    const class = self.db.getClass(class_index);
    const fields = self.db.getFieldsSlice(class.fields);

    for (fields, 0..) |field, i| {
        if (field.name.x == name.x) {
            return @enumFromInt(class.fields.offset + i);
        }
    }

    return null;
}

fn findFieldInHierarchy(self: *Resolver, class_index: Db.Class.Index, name: StringHandle) ?Db.Field.Index {
    var current: ?Db.Class.Index = class_index;
    var depth: u32 = 0;
    const max_depth: u32 = 100;

    while (current) |cls| {
        if (depth >= max_depth) break;
        depth += 1;

        if (self.findFieldInClass(cls, name)) |field| {
            return field;
        }

        // Move to superclass
        const idx = @intFromEnum(cls);
        if (idx >= self.db.classes.items.len) break;

        const class = self.db.getClass(cls);
        current = class.superclass;
    }

    return null;
}

// ============================================================================
// Incoming Calls (for find-references)
// ============================================================================

fn buildIncomingCalls(self: *Resolver) !void {
    // Group calls by callee
    for (self.db.method_calls.items, 0..) |call, i| {
        if (call.callee) |callee| {
            const gop = try self.incoming_calls_builder.getOrPut(self.allocator, callee);
            if (!gop.found_existing) {
                gop.value_ptr.* = .{};
            }
            try gop.value_ptr.append(self.allocator, @enumFromInt(i));
        }
    }

    // Now we have incoming calls grouped - update the methods
    // Note: This is a simplified version. A full implementation would
    // store the incoming calls in a separate array and update the slices.
    // For now, we leave incoming_calls empty and rely on linear scan
    // in find-references. A future optimization would be to:
    // 1. Allocate space for incoming call indices
    // 2. Copy the grouped indices
    // 3. Update method.incoming_calls slices
}

// ============================================================================
// Import Scope Helper (for LSP)
// ============================================================================

pub const ImportScope = struct {
    db: *Db,
    file: *const Db.File,

    pub fn init(db: *Db, file_index: Db.File.Index) ImportScope {
        return .{
            .db = db,
            .file = db.getFile(file_index),
        };
    }

    /// Resolve a simple class name using this file's imports.
    pub fn resolve(self: *const ImportScope, simple_name: StringHandle) ?Db.Class.Index {
        const imports = self.db.getImportsSlice(self.file.imports);

        // 1. Check explicit imports
        for (imports) |imp| {
            if (!imp.is_wildcard) {
                if (imp.class_name) |class_name| {
                    if (class_name.x == simple_name.x) {
                        return self.db.findClassInPackage(imp.package, class_name);
                    }
                }
            }
        }

        // 2. Check same package
        if (self.db.findClassInPackage(self.file.package, simple_name)) |class| {
            return class;
        }

        // 3. Check wildcard imports
        for (imports) |imp| {
            if (imp.is_wildcard) {
                if (self.db.findClassInPackage(imp.package, simple_name)) |class| {
                    return class;
                }
            }
        }

        // 4. Check java.lang (implicit import)
        return self.db.findClassInPackage(.java_lang, simple_name);
    }

    /// Check if a class is accessible from this file (considering imports and package).
    pub fn isAccessible(self: *const ImportScope, class: Db.Class) bool {
        // Same package - always accessible
        if (class.package == self.file.package) return true;

        // Public classes are accessible if imported
        if (class.visibility == .public) {
            const imports = self.db.getImportsSlice(self.file.imports);
            for (imports) |imp| {
                if (self.db.classMatchesImport(class, imp)) return true;
            }
            // Check java.lang
            if (class.package == .java_lang) return true;
        }

        return false;
    }
};

// ============================================================================
// Find References Helper
// ============================================================================

/// Find all references to a method.
pub fn findMethodReferences(db: *Db, method_index: Db.Method.Index, allocator: std.mem.Allocator) ![]Db.MethodCall.Index {
    var results: std.ArrayList(Db.MethodCall.Index) = .empty;
    errdefer results.deinit(allocator);

    for (db.method_calls.items, 0..) |*call, i| {
        // Skip stale references
        if (!db.isMethodCallValid(call)) continue;

        if (call.callee) |callee| {
            if (callee == method_index) {
                try results.append(allocator, @enumFromInt(i));
            }
        }
    }

    return results.toOwnedSlice(allocator);
}

/// Find all references to a field.
pub fn findFieldReferences(db: *Db, field_index: Db.Field.Index, allocator: std.mem.Allocator) ![]Db.FieldRef.Index {
    var results: std.ArrayList(Db.FieldRef.Index) = .empty;
    errdefer results.deinit(allocator);

    for (db.field_refs.items, 0..) |*ref, i| {
        // Skip stale references
        if (!db.isFieldRefValid(ref)) continue;

        if (ref.field) |field| {
            if (field == field_index) {
                try results.append(allocator, @enumFromInt(i));
            }
        }
    }

    return results.toOwnedSlice(allocator);
}

/// Find all references to a class (type usages).
pub fn findClassReferences(db: *Db, class_index: Db.Class.Index, allocator: std.mem.Allocator) ![]Db.TypeRef.Index {
    var results: std.ArrayList(Db.TypeRef.Index) = .empty;
    errdefer results.deinit(allocator);

    for (db.type_refs.items, 0..) |*ref, i| {
        // Skip stale references
        if (!db.isTypeRefValid(ref)) continue;

        if (ref.class) |class| {
            if (class == class_index) {
                try results.append(allocator, @enumFromInt(i));
            }
        }
    }

    return results.toOwnedSlice(allocator);
}

// ============================================================================
// Go To Definition Helper
// ============================================================================

pub const Definition = union(enum) {
    class: Db.Class.Index,
    method: Db.Method.Index,
    field: Db.Field.Index,
    parameter: Db.Parameter.Index,
};

/// Get the location (file and offset) of a definition.
pub fn getDefinitionLocation(db: *Db, def: Definition) struct { file: Db.File.Index, offset: u32 } {
    return switch (def) {
        .class => |idx| {
            const class = db.getClass(idx);
            return .{ .file = class.file, .offset = class.offset };
        },
        .method => |idx| {
            const method = db.getMethod(idx);
            const class = db.getClass(method.class);
            return .{ .file = class.file, .offset = method.offset };
        },
        .field => |idx| {
            const field = db.getField(idx);
            const class = db.getClass(field.class);
            return .{ .file = class.file, .offset = field.offset };
        },
        .parameter => |idx| {
            const param = &db.parameters.items[@intFromEnum(idx)];
            // Parameters don't store file directly, would need to find containing method
            return .{ .file = @enumFromInt(0), .offset = param.offset };
        },
    };
}

// ============================================================================
// Tests
// ============================================================================

const Parser = @import("Parser.zig");
const Extractor = @import("extractor.zig");

test "resolve primitive types" {
    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    var resolver = Resolver{
        .db = &db,
        .allocator = std.testing.allocator,
        .incoming_calls_builder = .{},
    };
    defer resolver.deinit();

    try std.testing.expectEqual(Db.Class.Index.prim_int, resolver.resolvePrimitive("int").?);
    try std.testing.expectEqual(Db.Class.Index.prim_boolean, resolver.resolvePrimitive("boolean").?);
    try std.testing.expectEqual(Db.Class.Index.prim_void, resolver.resolvePrimitive("void").?);
    try std.testing.expectEqual(@as(?Db.Class.Index, null), resolver.resolvePrimitive("String"));
}

test "resolve same package class" {
    const source1 =
        \\package com.example;
        \\public class ClassA {
        \\    public void method() {}
        \\}
    ;

    const source2 =
        \\package com.example;
        \\public class ClassB {
        \\    ClassA field;
        \\}
    ;

    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    // Parse and extract both files
    var ast1 = try Parser.parse(source1, &strings, std.testing.allocator, "ClassA.java");
    defer ast1.deinit();
    const path1 = try strings.put("ClassA.java");
    _ = try Extractor.extract(&db, &ast1, std.testing.allocator, path1, 0);

    var ast2 = try Parser.parse(source2, &strings, std.testing.allocator, "ClassB.java");
    defer ast2.deinit();
    const path2 = try strings.put("ClassB.java");
    _ = try Extractor.extract(&db, &ast2, std.testing.allocator, path2, 0);

    // Resolve references
    try resolveAll(&db, std.testing.allocator);

    // Check that ClassA reference in ClassB was resolved
    var resolved_count: usize = 0;
    for (db.type_refs.items) |ref| {
        if (ref.class != null) {
            resolved_count += 1;
        }
    }
    try std.testing.expect(resolved_count > 0);
}

test "resolve imported class" {
    const source1 =
        \\package com.example.util;
        \\public class Helper {
        \\    public void help() {}
        \\}
    ;

    const source2 =
        \\package com.example;
        \\import com.example.util.Helper;
        \\public class Main {
        \\    Helper h;
        \\}
    ;

    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    // Parse and extract both files
    var ast1 = try Parser.parse(source1, &strings, std.testing.allocator, "Helper.java");
    defer ast1.deinit();
    const path1 = try strings.put("Helper.java");
    _ = try Extractor.extract(&db, &ast1, std.testing.allocator, path1, 0);

    var ast2 = try Parser.parse(source2, &strings, std.testing.allocator, "Main.java");
    defer ast2.deinit();
    const path2 = try strings.put("Main.java");
    _ = try Extractor.extract(&db, &ast2, std.testing.allocator, path2, 0);

    // Resolve references
    try resolveAll(&db, std.testing.allocator);

    // Verify Helper was found
    const helper_name = strings.get("Helper").?;
    var found_helper = false;
    for (db.classes.items) |class| {
        if (class.name.x == helper_name.x) {
            found_helper = true;
            break;
        }
    }
    try std.testing.expect(found_helper);
}

test "find method references" {
    const source =
        \\public class Test {
        \\    public void target() {}
        \\    public void caller1() { target(); }
        \\    public void caller2() { target(); }
        \\}
    ;

    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    var ast = try Parser.parse(source, &strings, std.testing.allocator, "Test.java");
    defer ast.deinit();

    const path = try strings.put("Test.java");
    _ = try Extractor.extract(&db, &ast, std.testing.allocator, path, 0);

    // Resolve
    try resolveAll(&db, std.testing.allocator);

    // Find the target method
    const target_name = strings.get("target").?;
    var target_method: ?Db.Method.Index = null;
    for (db.methods.items, 0..) |method, i| {
        if (method.name.x == target_name.x) {
            target_method = @enumFromInt(i);
            break;
        }
    }

    try std.testing.expect(target_method != null);

    // Find references to target
    const refs = try findMethodReferences(&db, target_method.?, std.testing.allocator);
    defer std.testing.allocator.free(refs);

    // Should have 2 calls to target()
    try std.testing.expectEqual(@as(usize, 2), refs.len);
}

test "import scope resolution" {
    const source =
        \\package com.example;
        \\import java.util.List;
        \\import java.io.*;
        \\public class Test {}
    ;

    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    var ast = try Parser.parse(source, &strings, std.testing.allocator, "Test.java");
    defer ast.deinit();

    const path = try strings.put("Test.java");
    const file_index = try Extractor.extract(&db, &ast, std.testing.allocator, path, 0);

    const scope = ImportScope.init(&db, file_index);

    // Verify scope file matches
    const file = db.getFile(file_index);
    try std.testing.expectEqual(file.package, scope.file.package);

    // Verify imports were captured
    try std.testing.expectEqual(@as(u32, 2), scope.file.imports.length);
}
