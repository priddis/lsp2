const std = @import("std");
const StringTable = @import("../StringTable.zig");
const StringHandle = StringTable.StringHandle;

const Db = @This();

// Core storage
allocator: std.mem.Allocator,
strings: *StringTable,

// Generation tracking for incremental updates
current_generation: u32 = 1,
file_generations: std.AutoHashMapUnmanaged(File.Index, u32) = .empty,

// Entity arrays
files: std.ArrayList(File) = .empty,
packages: std.ArrayList(Package) = .empty,
classes: std.ArrayList(Class) = .empty,
methods: std.ArrayList(Method) = .empty,
fields: std.ArrayList(Field) = .empty,
parameters: std.ArrayList(Parameter) = .empty,
imports: std.ArrayList(Import) = .empty,
type_params: std.ArrayList(TypeParam) = .empty,

// Shared storage for qualified name parts
package_parts: std.ArrayList(StringHandle) = .empty,

// Reference tracking
method_calls: std.ArrayList(MethodCall) = .empty,
field_refs: std.ArrayList(FieldRef) = .empty,
type_refs: std.ArrayList(TypeRef) = .empty,

// Indexes for fast lookup
files_by_path: std.AutoHashMapUnmanaged(StringHandle, File.Index) = .empty,
classes_by_package: std.AutoHashMapUnmanaged(Package.Index, Class.Slice) = .empty,
classes_by_file: std.AutoHashMapUnmanaged(File.Index, Class.Slice) = .empty,
methods_by_class: std.AutoHashMapUnmanaged(Class.Index, Method.Slice) = .empty,

pub fn init(allocator: std.mem.Allocator, strings: *StringTable) Db {
    var db: Db = .{
        .allocator = allocator,
        .strings = strings,
    };

    // Prepopulate empty package and java.lang
    _ = db.getOrCreatePackage(&.{}) catch return db;

    const java = db.strings.put("java") catch return db;
    const lang = db.strings.put("lang") catch return db;

    _ = db.getOrCreatePackage(&.{ java, lang }) catch return db;

    // Pre-populate classes array with placeholders for reserved Class.Index values
    // (none, unresolved, Object, String, ..., prim_void) so that user-defined classes
    // get indices that don't collide with sentinels.
    const reserved_count = Class.Index.reserved_count;
    db.classes.ensureTotalCapacity(db.allocator, reserved_count) catch return db;
    const placeholder: Class = .{
        .name = .empty,
        .package = .default,
        .file = @enumFromInt(0),
        .offset = 0,
        .end_offset = 0,
        .visibility = .public,
        .flags = .{},
        .superclass = .none,
        .interfaces = .{ .offset = 0, .length = 0 },
        .type_params = .{ .offset = 0, .length = 0 },
        .enclosing = .none,
        .methods = .{ .offset = 0, .length = 0 },
        .fields = .{ .offset = 0, .length = 0 },
        .inner_classes = .{ .offset = 0, .length = 0 },
    };
    for (0..reserved_count) |_| {
        db.classes.appendAssumeCapacity(placeholder);
    }

    return db;
}

pub fn deinit(self: *Db) void {
    self.files.deinit(self.allocator);
    self.packages.deinit(self.allocator);
    self.classes.deinit(self.allocator);
    self.methods.deinit(self.allocator);
    self.fields.deinit(self.allocator);
    self.parameters.deinit(self.allocator);
    self.imports.deinit(self.allocator);
    self.type_params.deinit(self.allocator);
    self.package_parts.deinit(self.allocator);
    self.method_calls.deinit(self.allocator);
    self.field_refs.deinit(self.allocator);
    self.type_refs.deinit(self.allocator);
    self.files_by_path.deinit(self.allocator);
    self.classes_by_package.deinit(self.allocator);
    self.classes_by_file.deinit(self.allocator);
    self.methods_by_class.deinit(self.allocator);
    self.file_generations.deinit(self.allocator);
}

pub fn printMemoryStats(self: *const Db) void {
    const mb = 1024.0 * 1024.0;

    const Entry = struct {
        name: []const u8,
        count: usize,
        bytes: usize,
    };

    const entries = [_]Entry{
        .{ .name = "files", .count = self.files.items.len, .bytes = self.files.capacity * @sizeOf(File) },
        .{ .name = "packages", .count = self.packages.items.len, .bytes = self.packages.capacity * @sizeOf(Package) },
        .{ .name = "classes", .count = self.classes.items.len, .bytes = self.classes.capacity * @sizeOf(Class) },
        .{ .name = "methods", .count = self.methods.items.len, .bytes = self.methods.capacity * @sizeOf(Method) },
        .{ .name = "fields", .count = self.fields.items.len, .bytes = self.fields.capacity * @sizeOf(Field) },
        .{ .name = "parameters", .count = self.parameters.items.len, .bytes = self.parameters.capacity * @sizeOf(Parameter) },
        .{ .name = "imports", .count = self.imports.items.len, .bytes = self.imports.capacity * @sizeOf(Import) },
        .{ .name = "type_params", .count = self.type_params.items.len, .bytes = self.type_params.capacity * @sizeOf(TypeParam) },
        .{ .name = "package_parts", .count = self.package_parts.items.len, .bytes = self.package_parts.capacity * @sizeOf(StringHandle) },
        .{ .name = "method_calls", .count = self.method_calls.items.len, .bytes = self.method_calls.capacity * @sizeOf(MethodCall) },
        .{ .name = "field_refs", .count = self.field_refs.items.len, .bytes = self.field_refs.capacity * @sizeOf(FieldRef) },
        .{ .name = "type_refs", .count = self.type_refs.items.len, .bytes = self.type_refs.capacity * @sizeOf(TypeRef) },
        .{ .name = "files_by_path", .count = self.files_by_path.count(), .bytes = hashMapBytes(@TypeOf(self.files_by_path), self.files_by_path.capacity()) },
        .{ .name = "classes_by_package", .count = self.classes_by_package.count(), .bytes = hashMapBytes(@TypeOf(self.classes_by_package), self.classes_by_package.capacity()) },
        .{ .name = "classes_by_file", .count = self.classes_by_file.count(), .bytes = hashMapBytes(@TypeOf(self.classes_by_file), self.classes_by_file.capacity()) },
        .{ .name = "methods_by_class", .count = self.methods_by_class.count(), .bytes = hashMapBytes(@TypeOf(self.methods_by_class), self.methods_by_class.capacity()) },
        .{ .name = "file_generations", .count = self.file_generations.count(), .bytes = hashMapBytes(@TypeOf(self.file_generations), self.file_generations.capacity()) },
    };

    var total_bytes: usize = 0;
    std.debug.print("{s:<20} {s:>12} {s:>12} {s:>10}\n", .{ "Type", "Count", "Size (bytes)", "Size (MB)" });
    std.debug.print("{s:-<20} {s:->12} {s:->12} {s:->10}\n", .{ "", "", "", "" });

    for (entries) |e| {
        total_bytes += e.bytes;
        std.debug.print("{s:<20} {d:>12} {d:>12} {d:>10.2}\n", .{
            e.name,
            e.count,
            e.bytes,
            @as(f64, @floatFromInt(e.bytes)) / mb,
        });
    }

    std.debug.print("{s:-<20} {s:->12} {s:->12} {s:->10}\n", .{ "", "", "", "" });
    std.debug.print("{s:<20} {s:>12} {d:>12} {d:>10.2}\n", .{
        "TOTAL",
        "",
        total_bytes,
        @as(f64, @floatFromInt(total_bytes)) / mb,
    });
}

fn hashMapBytes(comptime MapType: type, capacity: usize) usize {
    return @sizeOf(MapType.Entry) * capacity;
}

// ============================================================================
// Incremental Indexing - Generation-based Invalidation
// ============================================================================

/// Invalidate all entities from a file before re-extraction.
/// Call this before re-parsing a file that has changed.
pub fn invalidateFile(self: *Db, file_index: File.Index) void {
    // Bump global generation
    self.current_generation += 1;

    // Record this file's new generation
    self.file_generations.put(self.allocator, file_index, self.current_generation) catch {};

    // Invalidate references pointing to entities in this file
    // References TO entities in this file will become stale automatically
    // because those entities will have old generations.

    // Also clear resolved references FROM this file so they get re-resolved
    for (self.method_calls.items) |*call| {
        if (call.file == file_index) {
            call.callee = .unresolved; // Will be re-resolved
        }
    }
    for (self.field_refs.items) |*ref| {
        if (ref.file == file_index) {
            ref.field = .unresolved; // Will be re-resolved
        }
    }
    for (self.type_refs.items) |*ref| {
        if (ref.file == file_index) {
            ref.class = .unresolved; // Will be re-resolved
        }
    }
}

/// Get the current generation number for new entities.
pub fn getCurrentGeneration(self: *const Db) u32 {
    return self.current_generation;
}

/// Check if a class is valid (not from a stale extraction).
pub fn isClassValid(self: *const Db, class: *const Class) bool {
    const file_gen = self.file_generations.get(class.file) orelse return true;
    return class.generation >= file_gen;
}

/// Check if a class index is valid.
pub fn isClassIndexValid(self: *const Db, index: Class.Index) bool {
    const idx = @intFromEnum(index);
    // Primitive types and well-known classes are always valid
    if (idx < @intFromEnum(Class.Index.prim_void) + 1) return true;
    if (idx >= self.classes.items.len) return false;
    return self.isClassValid(&self.classes.items[idx]);
}

/// Check if a method is valid (not from a stale extraction).
pub fn isMethodValid(self: *const Db, method: *const Method) bool {
    // Method validity depends on its class's validity
    if (!self.isClassIndexValid(method.class)) return false;
    const class = self.getClass(method.class);
    const file_gen = self.file_generations.get(class.file) orelse return true;
    return method.generation >= file_gen;
}

/// Check if a method index is valid.
pub fn isMethodIndexValid(self: *const Db, index: Method.Index) bool {
    const idx = @intFromEnum(index);
    if (idx >= self.methods.items.len) return false;
    return self.isMethodValid(&self.methods.items[idx]);
}

/// Check if a field is valid (not from a stale extraction).
pub fn isFieldValid(self: *const Db, field: *const Field) bool {
    if (!self.isClassIndexValid(field.class)) return false;
    const class = self.getClass(field.class);
    const file_gen = self.file_generations.get(class.file) orelse return true;
    return field.generation >= file_gen;
}

/// Check if a field index is valid.
pub fn isFieldIndexValid(self: *const Db, index: Field.Index) bool {
    const idx = @intFromEnum(index);
    if (idx >= self.fields.items.len) return false;
    return self.isFieldValid(&self.fields.items[idx]);
}

/// Check if a type reference is valid.
pub fn isTypeRefValid(self: *const Db, ref: *const TypeRef) bool {
    const file_gen = self.file_generations.get(ref.file) orelse return true;
    return ref.generation >= file_gen;
}

/// Check if a method call reference is valid.
pub fn isMethodCallValid(self: *const Db, call: *const MethodCall) bool {
    const file_gen = self.file_generations.get(call.file) orelse return true;
    return call.generation >= file_gen;
}

/// Check if a field reference is valid.
pub fn isFieldRefValid(self: *const Db, ref: *const FieldRef) bool {
    const file_gen = self.file_generations.get(ref.file) orelse return true;
    return ref.generation >= file_gen;
}

/// Find an existing file by path, returning its index if found.
pub fn findFileByPath(self: *const Db, path: StringHandle) ?File.Index {
    return self.files_by_path.get(path);
}

// ============================================================================
// Package operations
// ============================================================================

pub fn getOrCreatePackage(self: *Db, parts: []const StringHandle) !Package.Index {
    // Search for existing package with same parts
    for (self.packages.items, 0..) |pkg, i| {
        if (self.partsEqual(pkg.parts, parts)) {
            return @enumFromInt(i);
        }
    }

    // Create new package
    const parts_offset: u32 = @intCast(self.package_parts.items.len);
    try self.package_parts.appendSlice(self.allocator, parts);

    const index: u32 = @intCast(self.packages.items.len);
    try self.packages.append(self.allocator, .{
        .parts = .{ .offset = parts_offset, .length = @intCast(parts.len) },
    });
    return @enumFromInt(index);
}

fn partsEqual(self: *Db, slice: StringHandle.Slice, parts: []const StringHandle) bool {
    const stored = self.getPackageParts(slice);
    if (stored.len != parts.len) return false;
    for (stored, parts) |a, b| {
        if (a != b) return false;
    }
    return true;
}

pub fn getPackageParts(self: *const Db, slice: StringHandle.Slice) []const StringHandle {
    return self.package_parts.items[slice.offset..][0..slice.length];
}

pub fn packageFqn(self: *const Db, pkg: Package.Index, buf: []u8) []const u8 {
    const parts = self.getPackageParts(self.packages.items[@intFromEnum(pkg)].parts);
    var len: usize = 0;
    for (parts, 0..) |part, i| {
        if (i > 0) {
            buf[len] = '.';
            len += 1;
        }
        const s = self.strings.toSlice(part);
        @memcpy(buf[len..][0..s.len], s);
        len += s.len;
    }
    return buf[0..len];
}

// ============================================================================
// Class operations
// ============================================================================

pub fn addClass(self: *Db, class: Class) !Class.Index {
    const index: u32 = @intCast(self.classes.items.len);
    try self.classes.append(self.allocator, class);
    return @enumFromInt(index);
}

pub fn getClass(self: *const Db, index: Class.Index) *const Class {
    return &self.classes.items[@intFromEnum(index)];
}

pub fn getClassMut(self: *Db, index: Class.Index) *Class {
    return &self.classes.items[@intFromEnum(index)];
}

pub fn classFqn(self: *const Db, class: Class, buf: []u8) []const u8 {
    var len = self.packageFqn(class.package, buf).len;
    if (len > 0) {
        buf[len] = '.';
        len += 1;
    }
    const name = self.strings.toSlice(class.name);
    @memcpy(buf[len..][0..name.len], name);
    return buf[0 .. len + name.len];
}

pub fn findClassInPackage(self: *const Db, pkg: Package.Index, name: StringHandle) ?Class.Index {
    // First try the index if available
    if (self.classes_by_package.get(pkg)) |slice| {
        for (self.classes.items[slice.offset..][0..slice.length], 0..) |class, i| {
            if (class.name == name and self.isClassValid(&class)) {
                return @enumFromInt(slice.offset + i);
            }
        }
    }

    // Fall back to linear scan (needed when index is stale or not built)
    for (self.classes.items, 0..) |class, i| {
        if (class.package == pkg and class.name == name and self.isClassValid(&class)) {
            return @enumFromInt(i);
        }
    }
    return null;
}

// ============================================================================
// Method operations
// ============================================================================

pub fn addMethod(self: *Db, method: Method) !Method.Index {
    const index: u32 = @intCast(self.methods.items.len);
    try self.methods.append(self.allocator, method);
    return @enumFromInt(index);
}

pub fn getMethod(self: *const Db, index: Method.Index) *const Method {
    return &self.methods.items[@intFromEnum(index)];
}

pub fn getMethodMut(self: *Db, index: Method.Index) *Method {
    return &self.methods.items[@intFromEnum(index)];
}

pub fn getMethodsSlice(self: *const Db, slice: Method.Slice) []const Method {
    return self.methods.items[slice.offset..][0..slice.length];
}

// ============================================================================
// Field operations
// ============================================================================

pub fn addField(self: *Db, field: Field) !Field.Index {
    const index: u32 = @intCast(self.fields.items.len);
    try self.fields.append(self.allocator, field);
    return @enumFromInt(index);
}

pub fn getField(self: *const Db, index: Field.Index) *const Field {
    return &self.fields.items[@intFromEnum(index)];
}

pub fn getFieldsSlice(self: *const Db, slice: Field.Slice) []const Field {
    return self.fields.items[slice.offset..][0..slice.length];
}

// ============================================================================
// Import operations
// ============================================================================

pub fn addImport(self: *Db, import_decl: Import) !Import.Index {
    const index: u32 = @intCast(self.imports.items.len);
    try self.imports.append(self.allocator, import_decl);
    return @enumFromInt(index);
}

pub fn getImportsSlice(self: *const Db, slice: Import.Slice) []const Import {
    return self.imports.items[slice.offset..][0..slice.length];
}

pub fn classMatchesImport(_: *const Db, class: Class, import_decl: Import) bool {
    if (import_decl.isWildcard()) {
        return class.package == import_decl.package;
    }
    return class.package == import_decl.package and class.name == import_decl.class_name;
}

// ============================================================================
// File operations
// ============================================================================

pub fn addFile(self: *Db, file: File) !File.Index {
    const index: u32 = @intCast(self.files.items.len);
    try self.files.append(self.allocator, file);
    const file_index: File.Index = @enumFromInt(index);
    try self.files_by_path.put(self.allocator, file.path, file_index);
    return file_index;
}

pub fn getFile(self: *const Db, index: File.Index) *const File {
    std.debug.assert(index != .none);
    return &self.files.items[@intFromEnum(index)];
}

pub fn getFileMut(self: *Db, index: File.Index) *File {
    return &self.files.items[@intFromEnum(index)];
}

// ============================================================================
// Reference operations
// ============================================================================

pub fn addMethodCall(self: *Db, call: MethodCall) !MethodCall.Index {
    const index: u32 = @intCast(self.method_calls.items.len);
    try self.method_calls.append(self.allocator, call);
    return @enumFromInt(index);
}

pub fn addFieldRef(self: *Db, ref: FieldRef) !FieldRef.Index {
    const index: u32 = @intCast(self.field_refs.items.len);
    try self.field_refs.append(self.allocator, ref);
    return @enumFromInt(index);
}

pub fn addTypeRef(self: *Db, ref: TypeRef) !TypeRef.Index {
    const index: u32 = @intCast(self.type_refs.items.len);
    try self.type_refs.append(self.allocator, ref);
    return @enumFromInt(index);
}

pub fn getMethodCallsSlice(self: *const Db, slice: MethodCall.Slice) []const MethodCall {
    return self.method_calls.items[slice.offset..][0..slice.length];
}

pub fn getFieldRefsSlice(self: *const Db, slice: FieldRef.Slice) []const FieldRef {
    return self.field_refs.items[slice.offset..][0..slice.length];
}

pub fn getTypeRefsSlice(self: *const Db, slice: TypeRef.Slice) []const TypeRef {
    return self.type_refs.items[slice.offset..][0..slice.length];
}

// ============================================================================
// Parameter operations
// ============================================================================

pub fn addParameter(self: *Db, param: Parameter) !Parameter.Index {
    const index: u32 = @intCast(self.parameters.items.len);
    try self.parameters.append(self.allocator, param);
    return @enumFromInt(index);
}

pub fn getParametersSlice(self: *const Db, slice: Parameter.Slice) []const Parameter {
    return self.parameters.items[slice.offset..][0..slice.length];
}

// ============================================================================
// Type parameter operations
// ============================================================================

pub fn addTypeParam(self: *Db, param: TypeParam) !TypeParam.Index {
    const index: u32 = @intCast(self.type_params.items.len);
    try self.type_params.append(self.allocator, param);
    return @enumFromInt(index);
}

pub fn getTypeParamsSlice(self: *const Db, slice: TypeParam.Slice) []const TypeParam {
    return self.type_params.items[slice.offset..][0..slice.length];
}

// ============================================================================
// Entity Types
// ============================================================================

pub const Visibility = enum(u2) {
    private,
    package_private, // default
    protected,
    public,
};

pub const File = struct {
    path: StringHandle,
    package: Package.Index,
    imports: Import.Slice,
    top_level_classes: Class.Slice,
    last_modified: i64,

    pub const Index = enum(u32) { none = std.math.maxInt(u32), _ };
    pub const Slice = struct { offset: u32, length: u32 };
};

pub const Package = struct {
    parts: StringHandle.Slice, // Indices into package_parts array

    pub const Index = enum(u32) {
        default = 0, // Unnamed package
        java_lang = 1, // Implicit import
        _,
    };
    pub const Slice = struct { offset: u32, length: u32 };
};

pub const Import = struct {
    package: Package.Index,
    class_name: StringHandle, // StringHandle.wildcard for wildcard imports
    is_static: bool,
    offset: u32, // Source location for LSP navigation

    pub fn isWildcard(self: Import) bool {
        return self.class_name == .wildcard;
    }

    pub const Index = enum(u32) { _ };
    pub const Slice = struct { offset: u32, length: u32 };
};

pub const Class = struct {
    name: StringHandle, // Simple name
    package: Package.Index,
    file: File.Index,
    offset: u32,
    end_offset: u32,

    visibility: Visibility,
    flags: Flags,

    superclass: Class.Index, // .none for Object, .Object for most classes
    interfaces: Class.Slice,

    type_params: TypeParam.Slice,
    enclosing: Class.Index, // For inner classes, .none if top-level

    methods: Method.Slice,
    fields: Field.Slice,
    inner_classes: Class.Slice,

    // Generation for incremental invalidation
    generation: u32 = 0,

    pub const Flags = packed struct(u16) {
        is_interface: bool = false,
        is_enum: bool = false,
        is_annotation: bool = false,
        is_record: bool = false,
        is_abstract: bool = false,
        is_final: bool = false,
        is_static: bool = false, // For inner classes
        _padding: u9 = 0,
    };

    pub const Index = enum(u32) {
        // Sentinel for "no superclass" (only java.lang.Object has this)
        none,
        // Sentinel for unresolved type references
        unresolved,
        // Well-known classes from java.lang
        Object,
        String,
        Class,
        Enum,
        Throwable,
        Exception,
        RuntimeException,
        Error,
        // Primitive wrappers
        Byte,
        Short,
        Integer,
        Long,
        Float,
        Double,
        Boolean,
        Character,
        Void,
        // Primitive types (pseudo-classes for type resolution)
        prim_byte,
        prim_short,
        prim_int,
        prim_long,
        prim_float,
        prim_double,
        prim_boolean,
        prim_char,
        prim_void,
        _,

        pub const reserved_count: u32 = @intFromEnum(Index.prim_void) + 1;
    };
    pub const Slice = struct { offset: u32, length: u32 };
};

pub const Field = struct {
    name: StringHandle,
    class: Class.Index, // Owning class
    type_ref: TypeRef.Index,
    offset: u32,
    end_offset: u32,

    visibility: Visibility,
    flags: Flags,

    // Generation for incremental invalidation
    generation: u32 = 0,

    pub const Flags = packed struct(u8) {
        is_static: bool = false,
        is_final: bool = false,
        is_volatile: bool = false,
        is_transient: bool = false,
        _padding: u4 = 0,
    };

    pub const Index = enum(u32) {
        unresolved = std.math.maxInt(u32),
        _,
    };
    pub const Slice = struct { offset: u32, length: u32 };
};

pub const Method = struct {
    name: StringHandle,
    class: Class.Index, // Owning class
    offset: u32,
    end_offset: u32,

    visibility: Visibility,
    flags: Flags,

    return_type: TypeRef.Index,
    parameters: Parameter.Slice,
    type_params: TypeParam.Slice,
    throws: Class.Slice,

    // References FROM this method
    outgoing_calls: MethodCall.Slice,
    field_accesses: FieldRef.Slice,
    type_usages: TypeRef.Slice,

    // References TO this method (populated during resolution)
    incoming_calls: MethodCall.Slice,

    // Generation for incremental invalidation
    generation: u32 = 0,

    pub const Flags = packed struct(u16) {
        is_constructor: bool = false,
        is_static: bool = false,
        is_abstract: bool = false,
        is_final: bool = false,
        is_synchronized: bool = false,
        is_native: bool = false,
        is_default: bool = false, // Interface default method
        is_varargs: bool = false,
        _padding: u8 = 0,
    };

    pub const Index = enum(u32) {
        unresolved = std.math.maxInt(u32),
        _,
    };
    pub const Slice = struct { offset: u32, length: u32 };
};

pub const Parameter = struct {
    name: StringHandle,
    type_ref: TypeRef.Index,
    offset: u32,
    is_final: bool,
    is_varargs: bool,

    pub const Index = enum(u32) { _ };
    pub const Slice = struct { offset: u32, length: u32 };
};

pub const TypeParam = struct {
    name: StringHandle,
    bounds: Class.Slice, // extends bounds
    offset: u32,

    pub const Index = enum(u32) { _ };
    pub const Slice = struct { offset: u32, length: u32 };
};

pub const MethodCall = struct {
    caller: Method.Index, // Method containing the call
    callee: Method.Index, // Resolved target (.unresolved if not yet resolved)
    name: StringHandle, // Method name being called
    file: File.Index,
    offset: u32,
    receiver_type: Class.Index, // Type of object being called on (.unresolved if unknown)

    // Generation for incremental invalidation
    generation: u32 = 0,

    pub const Index = enum(u32) { _ };
    pub const Slice = struct { offset: u32, length: u32 };
};

pub const FieldRef = struct {
    accessor: Method.Index, // Method accessing the field
    field: Field.Index, // Resolved field (.unresolved if not yet resolved)
    name: StringHandle, // Field name being accessed
    file: File.Index,
    offset: u32,
    is_write: bool, // true for assignments

    // Generation for incremental invalidation
    generation: u32 = 0,

    pub const Index = enum(u32) { _ };
    pub const Slice = struct { offset: u32, length: u32 };
};

pub const TypeRef = struct {
    class: Class.Index, // Resolved type (.unresolved if not yet resolved)
    name: StringHandle, // As written in source (simple name)
    parts: StringHandle.Slice, // For qualified names, empty for simple names
    file: File.Index,
    offset: u32,
    context: Context,
    array_dimensions: u8, // 0 for non-arrays

    // Generation for incremental invalidation
    generation: u32 = 0,

    pub const Context = enum {
        extends,
        implements,
        permits,
        field_type,
        return_type,
        parameter_type,
        local_variable,
        cast,
        instanceof,
        new_expression,
        type_argument,
        throws,
        annotation,
    };

    pub const Index = enum(u32) {
        none = std.math.maxInt(u32),
        _,
    };
    pub const Slice = struct { offset: u32, length: u32 };
};

// ============================================================================
// Tests
// ============================================================================

test "init and deinit" {
    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    // Should have default and java.lang packages
    try std.testing.expectEqual(@as(usize, 2), db.packages.items.len);
}

test "package creation and lookup" {
    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    const com = try strings.put("com");
    const example = try strings.put("example");
    const util = try strings.put("util");

    const pkg1 = try db.getOrCreatePackage(&.{ com, example });
    const pkg2 = try db.getOrCreatePackage(&.{ com, example, util });
    const pkg3 = try db.getOrCreatePackage(&.{ com, example }); // Should return same as pkg1

    try std.testing.expect(pkg1 != pkg2);
    try std.testing.expectEqual(pkg1, pkg3);

    // Check FQN generation
    var buf: [256]u8 = undefined;
    const fqn1 = db.packageFqn(pkg1, &buf);
    try std.testing.expectEqualStrings("com.example", fqn1);

    const fqn2 = db.packageFqn(pkg2, &buf);
    try std.testing.expectEqualStrings("com.example.util", fqn2);
}

test "class FQN" {
    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    const com = try strings.put("com");
    const example = try strings.put("example");
    const my_class = try strings.put("MyClass");

    const pkg = try db.getOrCreatePackage(&.{ com, example });

    const class = Class{
        .name = my_class,
        .package = pkg,
        .file = @enumFromInt(0),
        .offset = 0,
        .end_offset = 100,
        .visibility = .public,
        .flags = .{},
        .superclass = .Object,
        .interfaces = .{ .offset = 0, .length = 0 },
        .type_params = .{ .offset = 0, .length = 0 },
        .enclosing = .none,
        .methods = .{ .offset = 0, .length = 0 },
        .fields = .{ .offset = 0, .length = 0 },
        .inner_classes = .{ .offset = 0, .length = 0 },
    };

    var buf: [256]u8 = undefined;
    const fqn = db.classFqn(class, &buf);
    try std.testing.expectEqualStrings("com.example.MyClass", fqn);
}

test "import matching" {
    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    const com = try strings.put("com");
    const example = try strings.put("example");
    const my_class = try strings.put("MyClass");
    const other_class = try strings.put("OtherClass");

    const pkg = try db.getOrCreatePackage(&.{ com, example });

    const class = Class{
        .name = my_class,
        .package = pkg,
        .file = @enumFromInt(0),
        .offset = 0,
        .end_offset = 100,
        .visibility = .public,
        .flags = .{},
        .superclass = .Object,
        .interfaces = .{ .offset = 0, .length = 0 },
        .type_params = .{ .offset = 0, .length = 0 },
        .enclosing = .none,
        .methods = .{ .offset = 0, .length = 0 },
        .fields = .{ .offset = 0, .length = 0 },
        .inner_classes = .{ .offset = 0, .length = 0 },
    };

    // Wildcard import should match
    const wildcard_import = Import{
        .package = pkg,
        .class_name = StringHandle.wildcard,
        .is_static = false,
        .offset = 0,
    };
    try std.testing.expect(wildcard_import.isWildcard());
    try std.testing.expect(db.classMatchesImport(class, wildcard_import));

    // Explicit import with matching name should match
    const explicit_import = Import{
        .package = pkg,
        .class_name = my_class,
        .is_static = false,
        .offset = 0,
    };
    try std.testing.expect(!explicit_import.isWildcard());
    try std.testing.expect(db.classMatchesImport(class, explicit_import));

    // Explicit import with different name should not match
    const other_import = Import{
        .package = pkg,
        .class_name = other_class,
        .is_static = false,
        .offset = 0,
    };
    try std.testing.expect(!db.classMatchesImport(class, other_import));
}

test "incremental indexing - invalidation filters stale entities" {
    var strings = StringTable.init(std.testing.allocator);
    defer strings.deinit();

    var db = Db.init(std.testing.allocator, &strings);
    defer db.deinit();

    const com = try strings.put("com");
    const example = try strings.put("example");
    const my_class = try strings.put("MyClass");
    const old_method = try strings.put("oldMethod");
    const new_method = try strings.put("newMethod");
    const test_file = try strings.put("Test.java");

    const pkg = try db.getOrCreatePackage(&.{ com, example });

    // Create a file entry
    const file_index = try db.addFile(.{
        .path = test_file,
        .package = pkg,
        .imports = .{ .offset = 0, .length = 0 },
        .top_level_classes = .{ .offset = 0, .length = 0 },
        .last_modified = 0,
    });

    // Record initial generation for this file
    try db.file_generations.put(db.allocator, file_index, db.current_generation);

    // Add a class with generation 1
    const class_v1 = Class{
        .name = my_class,
        .package = pkg,
        .file = file_index,
        .offset = 0,
        .end_offset = 100,
        .visibility = .public,
        .flags = .{},
        .superclass = .Object,
        .interfaces = .{ .offset = 0, .length = 0 },
        .type_params = .{ .offset = 0, .length = 0 },
        .enclosing = .none,
        .methods = .{ .offset = 0, .length = 0 },
        .fields = .{ .offset = 0, .length = 0 },
        .inner_classes = .{ .offset = 0, .length = 0 },
        .generation = db.current_generation,
    };
    const class_idx = try db.addClass(class_v1);

    // Add a method with generation 1
    const method_v1 = Method{
        .name = old_method,
        .class = class_idx,
        .offset = 10,
        .end_offset = 50,
        .visibility = .public,
        .flags = .{},
        .return_type = .none,
        .parameters = .{ .offset = 0, .length = 0 },
        .type_params = .{ .offset = 0, .length = 0 },
        .throws = .{ .offset = 0, .length = 0 },
        .outgoing_calls = .{ .offset = 0, .length = 0 },
        .field_accesses = .{ .offset = 0, .length = 0 },
        .type_usages = .{ .offset = 0, .length = 0 },
        .incoming_calls = .{ .offset = 0, .length = 0 },
        .generation = db.current_generation,
    };
    _ = try db.addMethod(method_v1);

    // Verify class and method are valid
    try std.testing.expect(db.isClassValid(&db.classes.items[@intFromEnum(class_idx)]));
    try std.testing.expect(db.isMethodValid(&db.methods.items[0]));

    // Verify we can find the class
    const found_before = db.findClassInPackage(pkg, my_class);
    try std.testing.expect(found_before != null);

    // Simulate file change: invalidate the file
    db.invalidateFile(file_index);

    // Old class and method should now be invalid (stale)
    try std.testing.expect(!db.isClassValid(&db.classes.items[@intFromEnum(class_idx)]));
    try std.testing.expect(!db.isMethodValid(&db.methods.items[0]));

    // findClassInPackage should NOT find the stale class anymore
    const found_after_invalidate = db.findClassInPackage(pkg, my_class);
    try std.testing.expect(found_after_invalidate == null);

    // Add new version of the class with current generation
    const class_v2 = Class{
        .name = my_class,
        .package = pkg,
        .file = file_index,
        .offset = 0,
        .end_offset = 150, // Different end offset
        .visibility = .public,
        .flags = .{},
        .superclass = .Object,
        .interfaces = .{ .offset = 0, .length = 0 },
        .type_params = .{ .offset = 0, .length = 0 },
        .enclosing = .none,
        .methods = .{ .offset = 0, .length = 0 },
        .fields = .{ .offset = 0, .length = 0 },
        .inner_classes = .{ .offset = 0, .length = 0 },
        .generation = db.current_generation,
    };
    const class_idx_v2 = try db.addClass(class_v2);

    // Add new method
    const method_v2 = Method{
        .name = new_method,
        .class = class_idx_v2,
        .offset = 10,
        .end_offset = 60,
        .visibility = .public,
        .flags = .{},
        .return_type = .none,
        .parameters = .{ .offset = 0, .length = 0 },
        .type_params = .{ .offset = 0, .length = 0 },
        .throws = .{ .offset = 0, .length = 0 },
        .outgoing_calls = .{ .offset = 0, .length = 0 },
        .field_accesses = .{ .offset = 0, .length = 0 },
        .type_usages = .{ .offset = 0, .length = 0 },
        .incoming_calls = .{ .offset = 0, .length = 0 },
        .generation = db.current_generation,
    };
    _ = try db.addMethod(method_v2);

    // New class and method should be valid
    try std.testing.expect(db.isClassValid(&db.classes.items[@intFromEnum(class_idx_v2)]));
    try std.testing.expect(db.isMethodValid(&db.methods.items[1]));

    // Old ones are still invalid
    try std.testing.expect(!db.isClassValid(&db.classes.items[@intFromEnum(class_idx)]));
    try std.testing.expect(!db.isMethodValid(&db.methods.items[0]));

    // findClassInPackage should find the NEW class
    const found_new = db.findClassInPackage(pkg, my_class);
    try std.testing.expect(found_new != null);
    try std.testing.expectEqual(class_idx_v2, found_new.?);

    // Total entities in arrays: reserved + 2 classes, 2 methods (old + new)
    // But only 1 of each is valid
    try std.testing.expectEqual(@as(usize, Class.Index.reserved_count + 2), db.classes.items.len);
    try std.testing.expectEqual(@as(usize, 2), db.methods.items.len);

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
}
