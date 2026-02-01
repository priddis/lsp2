# LSP Server Implementation Plan

## Overview

Build an LSP server for Java that extracts information from ASTs to create a graph of classes and their references. The existing parser provides complete syntactic analysis; this plan covers the semantic layer needed for LSP features.

---

## Phase 1: Database Schema (db.zig)

### Current State
The db.zig file defines basic structures but lacks:
- Allocator/initialization
- Actual storage and indexing
- Import tracking
- Scope/visibility handling

### Improved Schema

```zig
const Db = @This();

// Core storage
allocator: std.mem.Allocator,
strings: *StringTable,

// Entity arrays
files: std.ArrayListUnmanaged(File),
packages: std.ArrayListUnmanaged(Package),
classes: std.ArrayListUnmanaged(Class),
methods: std.ArrayListUnmanaged(Method),
fields: std.ArrayListUnmanaged(Field),
parameters: std.ArrayListUnmanaged(Parameter),
imports: std.ArrayListUnmanaged(Import),

// Shared storage for qualified name parts
package_parts: std.ArrayListUnmanaged(StringHandle),

// Reference tracking
method_calls: std.ArrayListUnmanaged(MethodCall),
field_refs: std.ArrayListUnmanaged(FieldRef),
type_refs: std.ArrayListUnmanaged(TypeRef),

// Indexes for fast lookup
package_by_parts: std.HashMapUnmanaged(StringHandle.Slice, Package.Index, ...),
classes_by_package: std.HashMapUnmanaged(Package.Index, Class.Slice, ...),
classes_by_file: std.HashMapUnmanaged(FileHandle, Class.Slice, ...),
```

### Entity Structures

**File**
```zig
const File = struct {
    path: StringHandle,           // Absolute path
    package: Package.Index,       // Package this file belongs to
    imports: Import.Slice,        // Import declarations
    top_level_classes: Class.Slice,
    last_modified: i64,           // For incremental updates

    const Index = enum(u32) { _ };
    const Slice = struct { offset: u32, length: u32 };
};
```

**Package**
```zig
const Package = struct {
    parts: StringHandle.Slice,    // ["com", "example", "util"] - indices into package_parts
    files: File.Slice,

    const Index = enum(u32) {
        default,                  // Unnamed package
        java_lang,                // Implicit import
        _,
    };
};

// Helper to build FQN string on demand (for display)
fn packageFqn(db: *Db, pkg: Package.Index, buf: []u8) []u8 {
    const parts = db.getPackageParts(pkg);
    var len: usize = 0;
    for (parts, 0..) |part, i| {
        if (i > 0) { buf[len] = '.'; len += 1; }
        const s = db.strings.toSlice(part);
        @memcpy(buf[len..][0..s.len], s);
        len += s.len;
    }
    return buf[0..len];
}
```

**Import**
```zig
const Import = struct {
    package: Package.Index,       // "com.example" -> Package
    class_name: ?StringHandle,    // "MyClass", null for wildcard imports
    is_static: bool,
    is_wildcard: bool,            // import com.example.*
    offset: u32,                  // Source location for LSP navigation

    const Slice = struct { offset: u32, length: u32 };
    const Index = enum(u32) { _ };
};

// Matching is O(1) integer comparison
fn classMatchesImport(db: *Db, class: Class, import: Import) bool {
    if (import.is_wildcard) {
        return class.package == import.package;
    }
    return class.package == import.package and class.name == import.class_name;
}
```

**Class (enhanced)**
```zig
const Class = struct {
    name: StringHandle,           // Simple name: "MyClass"
    package: Package.Index,       // Package this class belongs to
    file: FileHandle,
    offset: u32,                  // Source location
    end_offset: u32,              // For range queries

    visibility: Visibility,
    flags: Flags,

    superclass: ?Class.Index,
    interfaces: Class.Slice,      // Implemented interfaces

    type_params: TypeParam.Slice, // Generic parameters
    enclosing: ?Class.Index,      // For inner classes

    methods: Method.Slice,
    fields: Field.Slice,
    inner_classes: Class.Slice,

    const Flags = packed struct {
        is_interface: bool = false,
        is_enum: bool = false,
        is_annotation: bool = false,
        is_record: bool = false,
        is_abstract: bool = false,
        is_final: bool = false,
        is_static: bool = false,  // For inner classes
        _padding: u9 = 0,
    };

    const Index = enum(u32) { _ };
    const Slice = struct { offset: u32, length: u32 };
};

// Build FQN on demand: "com.example.MyClass"
fn classFqn(db: *Db, class: Class, buf: []u8) []u8 {
    var len = packageFqn(db, class.package, buf).len;
    if (len > 0) { buf[len] = '.'; len += 1; }
    const name = db.strings.toSlice(class.name);
    @memcpy(buf[len..][0..name.len], name);
    return buf[0..len + name.len];
}
```

**Method (enhanced)**
```zig
const Method = struct {
    name: StringHandle,
    class: Class.Index,           // Owning class
    offset: u32,
    end_offset: u32,

    visibility: Visibility,
    flags: MethodFlags,

    return_type: TypeRef.Index,
    parameters: Parameter.Slice,
    type_params: TypeParam.Slice,
    throws: Class.Slice,

    // References FROM this method
    outgoing_calls: MethodCall.Slice,
    field_accesses: FieldRef.Slice,
    type_usages: TypeRef.Slice,

    // References TO this method (populated by indexer)
    incoming_calls: MethodCall.Slice,

    const MethodFlags = packed struct {
        is_constructor: bool = false,
        is_static: bool = false,
        is_abstract: bool = false,
        is_final: bool = false,
        is_synchronized: bool = false,
        is_native: bool = false,
        is_default: bool = false,  // Interface default method
        is_varargs: bool = false,
        _padding: u8 = 0,
    };
};
```

**Reference Structures**
```zig
const MethodCall = struct {
    caller: Method.Index,         // Method containing the call
    callee: ?Method.Index,        // Resolved target (null if unresolved)
    file: FileHandle,
    offset: u32,
    receiver_type: ?Class.Index,  // Type of object being called on

    const Slice = struct { offset: u32, length: u32 };
};

const FieldRef = struct {
    accessor: Method.Index,       // Method accessing the field
    field: ?Field.Index,          // Resolved field
    file: FileHandle,
    offset: u32,
    is_write: bool,               // true for assignments

    const Slice = struct { offset: u32, length: u32 };
};

const TypeRef = struct {
    class: ?Class.Index,          // Resolved type
    name: StringHandle,           // As written in source
    file: FileHandle,
    offset: u32,
    context: TypeRefContext,

    const TypeRefContext = enum {
        extends,
        implements,
        field_type,
        return_type,
        parameter_type,
        local_variable,
        cast,
        instanceof,
        new_expression,
        type_argument,
    };
};
```

**Visibility enum**
```zig
const Visibility = enum(u2) {
    private,
    package_private,  // default
    protected,
    public,
};
```

---

## Phase 2: AST to Database Extraction

### Extractor Module (extractor.zig)

Walks the AST and populates the database:

```zig
const Extractor = struct {
    db: *Db,
    ast: *const Ast,
    file: FileHandle,

    // Scope tracking during extraction
    current_package: Package.Index,
    current_class: ?Class.Index,
    current_method: ?Method.Index,
    import_scope: ImportScope,

    pub fn extract(db: *Db, ast: *const Ast, file_path: []const u8) !void {
        // 1. Create/update File entry
        // 2. Extract package declaration
        // 3. Extract imports
        // 4. Walk type declarations recursively
    }
};
```

### Extraction Algorithm

```
extractFile(ast):
    package = extractPackageDecl(ast)  // Returns Package.Index
    imports = extractImports(ast)

    for each type_decl in ast.queryClassDefs():
        extractClass(type_decl, package, enclosing=null)

extractPackageDecl(ast):
    // Walk QualifiedName node, collect identifier StringHandles
    parts_start = db.package_parts.items.len
    for child in ast.children(package_node):
        if child.tag == .Identifier:
            db.package_parts.append(child.text)  // Already a StringHandle
    parts_slice = { offset: parts_start, length: count }

    // Find or create Package with these parts
    return db.getOrCreatePackage(parts_slice)

extractImports(ast):
    for import_node in ast.queryImports():
        // Similar: collect parts, resolve to Package.Index
        parts = collectQualifiedNameParts(import_node)
        if is_wildcard:
            package = db.getOrCreatePackage(parts)
            db.imports.append(Import{ .package = package, .class_name = null, ... })
        else:
            package = db.getOrCreatePackage(parts[0..len-1])  // All but last
            class_name = parts[len-1]                         // Last part
            db.imports.append(Import{ .package = package, .class_name = class_name, ... })

extractClass(node, package, enclosing):
    class = db.classes.append(Class{
        name = ast.getText(node),  // Simple name StringHandle
        package = package,
        ...
    })

    for child in ast.children(node):
        switch child.tag:
            .MethodDecl* => extractMethod(child, class)
            .FieldDecl* => extractField(child, class)
            .InnerClassDecl* => extractClass(child, package, class)
            .Extends => extractSuperclass(child, class)
            .Implements => extractInterfaces(child, class)

extractMethod(node, class):
    method = db.methods.append(Method{...})

    // Walk method body for references
    for descendant in ast.descendants(node):
        switch descendant.tag:
            .MethodCall => recordMethodCall(descendant, method)
            .FieldAccess => recordFieldAccess(descendant, method)
            .ConstructorCall => recordConstructorCall(descendant, method)
            .Type, .GenericType => recordTypeUsage(descendant, method)
```

---

## Phase 3: Type Resolution

### Import Resolution

```zig
const ImportScope = struct {
    file_package: Package.Index,  // Package of current file
    imports: Import.Slice,        // All imports for this file

    pub fn resolve(self: *ImportScope, db: *Db, simple_name: StringHandle) ?Class.Index {
        const imports = db.importsSlice(self.imports);

        // 1. Check explicit imports (class_name matches)
        for (imports) |imp| {
            if (!imp.is_wildcard and imp.class_name == simple_name) {
                return db.findClassInPackage(imp.package, simple_name);
            }
        }

        // 2. Check same package
        if (db.findClassInPackage(self.file_package, simple_name)) |c| return c;

        // 3. Check wildcard imports
        for (imports) |imp| {
            if (imp.is_wildcard) {
                if (db.findClassInPackage(imp.package, simple_name)) |c| return c;
            }
        }

        // 4. Check java.lang (implicit)
        return db.findClassInPackage(.java_lang, simple_name);
    }
};

// Helper: find class by simple name within a package
fn findClassInPackage(db: *Db, pkg: Package.Index, name: StringHandle) ?Class.Index {
    const classes = db.classes_by_package.get(pkg) orelse return null;
    for (db.classesSlice(classes)) |class| {
        if (class.name == name) return classToIndex(class);
    }
    return null;
}
```

### Local Type Inference

For resolving method calls and field accesses, track local variable types:

```zig
const LocalScope = struct {
    variables: std.ArrayListUnmanaged(LocalVar),

    const LocalVar = struct {
        name: StringHandle,
        type: Class.Index,
        offset: u32,  // Declaration position
    };

    pub fn findVariable(self: *LocalScope, name: StringHandle, at_offset: u32) ?Class.Index {
        // Search backwards for most recent declaration before offset
    }
};
```

### Reference Resolution Pass

After initial extraction, run a resolution pass:

```zig
pub fn resolveReferences(db: *Db) void {
    for (db.method_calls.items) |*call| {
        if (call.callee != null) continue;  // Already resolved

        // Get receiver type
        const receiver = call.receiver_type orelse continue;
        const class = db.classes.items[@intFromEnum(receiver)];

        // Search class hierarchy for matching method
        call.callee = findMethodInHierarchy(db, class, call.name, call.arg_types);
    }
}
```

---

## Phase 4: LSP Server Infrastructure

### Server Architecture

```
                    +------------------+
                    |   LSP Client     |
                    |   (VS Code)      |
                    +--------+---------+
                             | JSON-RPC (stdio)
                    +--------+---------+
                    |   LSP Server     |
                    |   (lsp.zig)      |
                    +--------+---------+
                             |
              +--------------+--------------+
              |              |              |
      +-------+-------+ +----+----+ +-------+------+
      |   Request     | |  Index  | |   File       |
      |   Handlers    | |   (Db)  | |   Watcher    |
      +---------------+ +---------+ +--------------+
```

### LSP Module (lsp.zig)

```zig
const LspServer = struct {
    allocator: std.mem.Allocator,
    db: Db,
    parser: Parser,
    open_documents: std.StringHashMap(Document),

    pub fn run(self: *LspServer) !void {
        while (true) {
            const msg = try self.readMessage();
            const response = self.handleMessage(msg);
            try self.writeMessage(response);
        }
    }

    fn handleMessage(self: *LspServer, msg: JsonRpc.Message) ?JsonRpc.Response {
        return switch (msg.method) {
            "initialize" => self.handleInitialize(msg),
            "textDocument/didOpen" => self.handleDidOpen(msg),
            "textDocument/didChange" => self.handleDidChange(msg),
            "textDocument/definition" => self.handleGotoDefinition(msg),
            "textDocument/references" => self.handleFindReferences(msg),
            "textDocument/hover" => self.handleHover(msg),
            "textDocument/completion" => self.handleCompletion(msg),
            else => null,
        };
    }
};
```

### JSON-RPC Layer

```zig
const JsonRpc = struct {
    pub const Message = struct {
        jsonrpc: []const u8,
        id: ?i64,
        method: []const u8,
        params: std.json.Value,
    };

    pub fn readMessage(reader: anytype) !Message {
        // Read Content-Length header
        // Read blank line
        // Read JSON body
    }

    pub fn writeMessage(writer: anytype, response: Response) !void {
        // Write Content-Length header
        // Write blank line
        // Write JSON body
    }
};
```

---

## Phase 5: LSP Feature Implementation

### Go to Definition

```zig
fn handleGotoDefinition(self: *LspServer, params: DefinitionParams) ?Location {
    const file = self.db.getFile(params.uri);
    const offset = self.positionToOffset(file, params.position);

    // Find AST node at position
    const node = file.ast.findNodeAtOffset(offset) orelse return null;

    switch (node.tag) {
        .Identifier => {
            // Could be: variable, field, method, class reference
            const name = self.db.strings.toSlice(node.text);

            // Check if it's a method call
            if (node.parent().tag == .MethodCall) {
                return self.resolveMethodCall(node);
            }

            // Check local variables
            if (self.findLocalVariable(file, name, offset)) |local| {
                return Location{ .uri = file.uri, .range = local.range };
            }

            // Check class references
            if (self.db.resolveType(file, name)) |class| {
                return self.classToLocation(class);
            }
        },
        .MethodCall => return self.resolveMethodCall(node),
        .FieldAccess => return self.resolveFieldAccess(node),
        .Type, .GenericType => return self.resolveTypeReference(node),
    }
    return null;
}
```

### Find References

```zig
fn handleFindReferences(self: *LspServer, params: ReferenceParams) []Location {
    const file = self.db.getFile(params.uri);
    const offset = self.positionToOffset(file, params.position);
    const node = file.ast.findNodeAtOffset(offset) orelse return &.{};

    // Find the definition first
    const def = self.findDefinition(node) orelse return &.{};

    var results = std.ArrayList(Location).init(self.allocator);

    switch (def) {
        .method => |method_idx| {
            const method = self.db.methods.items[@intFromEnum(method_idx)];
            // Return all incoming calls
            for (self.db.methodCallsSlice(method.incoming_calls)) |call| {
                results.append(self.callToLocation(call));
            }
        },
        .field => |field_idx| {
            for (self.db.fieldRefs.items) |ref| {
                if (ref.field == field_idx) {
                    results.append(self.refToLocation(ref));
                }
            }
        },
        .class => |class_idx| {
            for (self.db.type_refs.items) |ref| {
                if (ref.class == class_idx) {
                    results.append(self.refToLocation(ref));
                }
            }
        },
    }

    return results.toOwnedSlice();
}
```

### Hover

```zig
fn handleHover(self: *LspServer, params: HoverParams) ?Hover {
    const node = self.findNodeAtPosition(params);
    const def = self.findDefinition(node) orelse return null;

    const signature = switch (def) {
        .method => |m| self.formatMethodSignature(m),
        .field => |f| self.formatFieldSignature(f),
        .class => |c| self.formatClassSignature(c),
    };

    return Hover{
        .contents = .{ .kind = .markdown, .value = signature },
    };
}
```

---

## Phase 6: Incremental Updates

### File Change Handling

```zig
fn handleDidChange(self: *LspServer, params: DidChangeParams) void {
    const file_idx = self.db.getFileIndex(params.uri);

    // Remove old data for this file
    self.db.removeFileData(file_idx);

    // Re-parse
    const new_content = params.contentChanges[0].text;
    const ast = self.parser.parse(new_content);

    // Re-extract
    Extractor.extract(&self.db, &ast, file_idx);

    // Re-resolve affected references
    self.db.resolveReferencesForFile(file_idx);
}
```

### Workspace Indexing

```zig
fn indexWorkspace(self: *LspServer, root_path: []const u8) !void {
    var walker = try std.fs.walkPath(self.allocator, root_path);
    defer walker.deinit();

    while (try walker.next()) |entry| {
        if (std.mem.endsWith(u8, entry.path, ".java")) {
            try self.indexFile(entry.path);
        }
    }

    // After all files indexed, resolve cross-file references
    self.db.resolveAllReferences();
}
```

---

## Implementation Order

### Milestone 1: Core Database ✅
- [x] Implement improved db.zig schema
- [x] Add initialization, allocation, basic operations
- [x] Add indexes (class_by_fqn, etc.)
- [x] Unit tests for database operations

### Milestone 2: Extraction ✅
- [x] Implement Extractor module
- [x] Extract classes, methods, fields from AST
- [x] Extract method calls, field accesses
- [x] Build FQN from package + class name
- [x] Tests with sample Java files

### Milestone 3: Resolution ✅
- [x] Implement ImportScope
- [x] Implement type resolution for simple cases
- [x] Resolve method calls within same class
- [x] Resolve cross-class references
- [x] Handle inheritance (search superclass)

### Milestone 4: LSP Protocol ✅
- [x] JSON-RPC message parsing/writing
- [x] Initialize/shutdown handlers
- [x] Document sync (didOpen, didChange)
- [x] Basic error responses

### Milestone 5: LSP Features ✅
- [x] textDocument/definition
- [x] textDocument/references
- [x] textDocument/hover
- [x] textDocument/documentSymbol

### Milestone 6: Polish (In Progress)
- [x] Incremental re-indexing (see Phase 7 below)
- [x] Workspace symbols
- [x] Diagnostics (from parse errors)
- [ ] Performance optimization

---

## Phase 7: Incremental Re-indexing

### Problem Statement

Currently, when a file is re-parsed (on `didChange`), old data remains in the database:
- Old classes, methods, fields still exist
- Old references (method_calls, field_refs, type_refs) accumulate
- Memory grows unbounded during long editing sessions
- Stale data can cause incorrect LSP responses

### Design Constraints

1. **Stable Indices**: Removing items from middle of arrays invalidates indices held elsewhere
2. **Cross-file References**: File A may reference entities in file B
3. **Performance**: Re-indexing a single file should be fast (< 100ms)
4. **Simplicity**: Avoid complex garbage collection

### Approach: Generation-Based Invalidation

Instead of removing entities, mark them as invalid using a generation counter.

#### Schema Changes

```zig
const Db = struct {
    // Add generation tracking
    current_generation: u32 = 0,
    file_generations: std.AutoHashMapUnmanaged(File.Index, u32),

    // Existing arrays unchanged, but entities get generation field
    classes: std.ArrayListUnmanaged(Class),
    methods: std.ArrayListUnmanaged(Method),
    // ...
};

const Class = struct {
    // Existing fields...
    name: StringHandle,
    package: Package.Index,
    file: File.Index,
    // ...

    // Add generation
    generation: u32,
};

// Same for Method, Field, MethodCall, FieldRef, TypeRef
```

#### Invalidation Logic

```zig
/// Called before re-extracting a file
pub fn invalidateFile(db: *Db, file: File.Index) void {
    // Bump global generation
    db.current_generation += 1;

    // Record this file's new generation
    db.file_generations.put(file, db.current_generation);

    // Note: Old entities remain in arrays but have old generation
}

/// Check if an entity is valid (not from a stale extraction)
pub fn isValid(db: *Db, comptime T: type, entity: T) bool {
    const file_gen = db.file_generations.get(entity.file) orelse return false;
    return entity.generation >= file_gen;
}
```

#### Query Filtering

All queries skip stale entities:

```zig
pub fn findClassByName(db: *Db, name: StringHandle) ?Class.Index {
    for (db.classes.items, 0..) |class, i| {
        if (!db.isValid(Class, class)) continue;  // Skip stale
        if (class.name.x == name.x) {
            return @enumFromInt(i);
        }
    }
    return null;
}

pub fn getMethodsForClass(db: *Db, class_idx: Class.Index) []Method {
    // Filter to only valid methods belonging to this class
    // ...
}
```

#### Reference Resolution

References to stale entities return null:

```zig
pub fn resolveMethodCall(db: *Db, call: *MethodCall) void {
    if (call.callee) |callee_idx| {
        const callee = db.methods.items[@intFromEnum(callee_idx)];
        if (!db.isValid(Method, callee)) {
            call.callee = null;  // Target was invalidated, re-resolve
        }
    }

    if (call.callee == null) {
        // Attempt resolution...
    }
}
```

### Periodic Compaction

To reclaim memory, periodically compact arrays by removing stale entries:

```zig
pub fn compact(db: *Db) void {
    // Only run when stale ratio exceeds threshold (e.g., 50%)
    const total = db.classes.items.len;
    var valid_count: usize = 0;
    for (db.classes.items) |class| {
        if (db.isValid(Class, class)) valid_count += 1;
    }

    if (valid_count * 2 > total) return;  // Not enough garbage

    // Build old->new index mapping
    var index_map = std.AutoHashMap(Class.Index, Class.Index).init(db.allocator);
    defer index_map.deinit();

    // Compact classes array
    var write_idx: usize = 0;
    for (db.classes.items, 0..) |class, read_idx| {
        if (db.isValid(Class, class)) {
            index_map.put(@enumFromInt(read_idx), @enumFromInt(write_idx));
            db.classes.items[write_idx] = class;
            write_idx += 1;
        }
    }
    db.classes.shrinkRetainingCapacity(write_idx);

    // Update all references using index_map
    for (db.methods.items) |*method| {
        if (index_map.get(method.class)) |new_idx| {
            method.class = new_idx;
        }
    }
    // ... update other references
}
```

### Alternative: Slot Reuse with Free Lists

For lower memory churn, reuse slots from removed entities:

```zig
const Db = struct {
    classes: std.ArrayListUnmanaged(Class),
    free_class_slots: std.ArrayListUnmanaged(Class.Index),

    pub fn allocClass(db: *Db) Class.Index {
        if (db.free_class_slots.popOrNull()) |slot| {
            return slot;
        }
        const idx = db.classes.items.len;
        db.classes.append(db.allocator, undefined);
        return @enumFromInt(idx);
    }

    pub fn freeClass(db: *Db, idx: Class.Index) void {
        db.classes.items[@intFromEnum(idx)].generation = 0;  // Mark invalid
        db.free_class_slots.append(db.allocator, idx);
    }
};
```

### Implementation Steps

1. **Add generation field** to all entity structs
2. **Add `invalidateFile()`** called at start of `parseDocument()`
3. **Add `isValid()` checks** to all query functions
4. **Update LSP handlers** to handle null results from stale references
5. **Add compaction** triggered on memory pressure or idle time
6. **Test** with rapid file edits to verify no stale data leaks

### File Change Flow

```
didChange(uri, content)
    │
    ├─► invalidateFile(file_index)
    │       └─► bump generation, record file's new generation
    │
    ├─► parse(content) → new AST
    │
    ├─► extract(ast, file_index)
    │       └─► new entities get current_generation
    │
    ├─► resolveForFile(file_index)
    │       └─► re-resolve references, skip stale targets
    │
    └─► publishDiagnostics()
```

### Memory Overhead

- +4 bytes per entity (generation field)
- For 100k entities: ~400KB overhead
- Acceptable for correctness benefit

---

## Suggested Improvements to Current Design

### 1. Add End Offsets to AST Nodes
Currently nodes only have start offset. Add `end_offset` for:
- Range-based queries
- Better error reporting
- Selection in editors

### 2. Store Modifiers as Flags
Instead of separate node tags like `PublicMethodDecl`, `PrivateMethodDecl`:
```zig
const Node = struct {
    tag: Tag,
    text: StringHandle,
    offset: u32,
    modifiers: Modifiers,  // Add this
};

const Modifiers = packed struct {
    visibility: Visibility,
    is_static: bool,
    is_final: bool,
    is_abstract: bool,
    // ...
};
```

This simplifies queries and extraction.

### 3. Pre-compute Parent Links
Current design requires scanning backward to find parents. Add:
```zig
parent_indices: []NodeIndex,  // Parallel array: parent_indices[i] = parent of node i
```

### 4. Separate Type Representation
For better type resolution, add explicit type representation:
```zig
const Type = union(enum) {
    primitive: PrimitiveType,
    class: Class.Index,
    array: struct { element: *Type, dimensions: u8 },
    generic: struct { base: Class.Index, args: []Type },
    wildcard: struct { bound: ?*Type, is_upper: bool },
};
```

### 5. Add Scope Tree
For accurate local variable resolution:
```zig
const Scope = struct {
    parent: ?Scope.Index,
    kind: enum { class, method, block, lambda },
    symbols: []Symbol,
    range: struct { start: u32, end: u32 },
};
```

---

## File Structure

```
src/
  main.zig           # CLI entry point
  Parser.zig         # Tokenizer + parser
  grammar.zig        # Grammar rules
  Ast.zig            # AST representation
  StringTable.zig    # String interning
  db.zig             # Symbol database (enhanced)
  extractor.zig      # AST -> Database extraction
  resolver.zig       # Type/reference resolution
  lsp/
    server.zig       # Main LSP server loop
    protocol.zig     # JSON-RPC + LSP types
    handlers.zig     # Request handlers
    transport.zig    # stdio communication
  tests/
    db_test.zig
    extractor_test.zig
    lsp_test.zig
```

---

## Key Design Decisions

### Why Store Qualified Names as Parts (not concatenated strings)?

The tokenizer emits separate tokens for `com.example.MyClass`:
```
[identifier "com"] [.] [identifier "example"] [.] [identifier "MyClass"]
```

We store these as `StringHandle.Slice` (array of handles) rather than concatenating into a single FQN string because:

1. **LSP click navigation** - User clicks on `example` in `import com.example.Foo`. With separate parts, each has a known offset. With a single token, we lose part positions.

2. **Parts already interned** - The tokenizer already put "com", "example", etc. in StringTable. No extra interning needed.

3. **Efficient matching** - Package equality is `Package.Index` comparison (O(1)). Import matching is integer comparison, not string prefix matching.

4. **Build FQN lazily** - When needed for display, concatenate on demand into a buffer. This is rare (hover, diagnostics) compared to lookups.

**Tradeoff:** Slightly more complex extraction (walk QualifiedName children), but cleaner overall design.

### Why Flat Arrays with Slices?
- Cache-friendly iteration
- Simple serialization for persistence
- Efficient bulk operations
- No pointer chasing

### Why Separate Resolution Pass?
- Forward references (class A uses class B defined later)
- Cross-file dependencies
- Can re-run resolution without re-parsing
- Simpler extraction logic

### Why Track Both Directions for References?
- `outgoing_calls`: For "find usages from this method"
- `incoming_calls`: For "find all callers" (find-references)
- Both needed for efficient LSP responses

### Unresolved References
Some references may never resolve (missing dependencies, typos). Store them anyway:
- `callee: ?Method.Index` - null means unresolved
- Still useful for partial results
- Can show "unresolved reference" diagnostics
