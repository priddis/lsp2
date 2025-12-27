# AST Design Plan: Data Oriented Design Approach

## Overview
Build a memory-efficient, cache-friendly AST using **Structure of Arrays (SoA)** with **index-based references** instead of pointers. This approach maximizes CPU cache locality and minimizes memory footprint.

## Core Principles

### 1. **Structure of Arrays (SoA) Over Array of Structures**
- **Current approach**: Single array of nodes with all fields together (cache unfriendly)
- **DOD approach**: Separate arrays per field type (cache friendly, better compression)

Example:
```zig
// DOD: Store related data together by field
nodes: struct {
    kind: []NodeKind,      // dense u8 or u32 enum
    first_child: []u32,    // index to first child
    sibling: []u32,        // index to next sibling  
    token_str: []StringHandle,
    offset: []u32,         // use u32 instead of usize when possible
}
```

### 2. **Index-Based References**
- Use `u32` indices instead of pointers
- References: indices into parallel arrays
- All indices default to `null` (sentinel value: `std.math.maxInt(u32)`)
- Benefits: 32-bit vs 64-bit pointers saves memory, serializes trivially

### 3. **Compact Node Representation**

**NodeKind enum (minimal size)**:
- `PackageDecl`, `ImportDecl`, `ClassDecl`, `MethodDecl`, `FieldDecl`, `LocalVar`, `Parameter`
- `Block`, `ReturnStatement`, `IfStatement`, `ForLoop`, `WhileLoop`, `SwitchStatement`, `CaseBlock`
- `Expression`, `BinaryOp`, `UnaryOp`, `MethodCall`, `FieldAccess`, `ArrayAccess`, `Literal`, `Identifier`
- Use `u8` enum tag (256 types max) to save space

**Node Fields**:
```zig
const Node = struct {
    kind: NodeKind,              // u8
    first_child: u32,            // index or NULL_INDEX
    sibling: u32,                // index or NULL_INDEX  
    value: StringHandle,         // name/literal token
    offset: u32,                 // source offset (4 bytes, u32 sufficient for most code)
}; // Total: 12 bytes per node (pack to 12-16 with alignment)
```

**Modifier Representation**:
- Modifiers (`public`, `static`, `final`, `abstract`, etc.) are represented as separate `Modifier` nodes in the tree
- Only nodes with modifiers pay the cost
- Pattern: modifiers are siblings/children preceding the modified node

```zig
// Example tree structure:
Modifier("public")
  └─ Modifier("static")
    └─ MethodDecl("main")
      └─ Block
        └─ ...
```

### 4. **Child Management Strategy: First-Child + Next-Sibling**

```
MethodDecl
├─ first_child → Type (sibling → Param1 (sibling → Param2 (sibling → Block)))
```

Each node stores:
- `first_child`: index to first child (or NULL_INDEX if no children)
- `sibling`: index to next sibling (or NULL_INDEX if last child)

Benefits:
- Only 2 indices per node (minimal overhead)
- Linear traversal is cache-efficient
- Variable arity—support any number of children
- Write-once, read-many AST pattern (optimal for parsing)

### 5. **Storage Layout**

```zig
pub const Ast = struct {
    allocator: std.mem.Allocator,
    
    // Node storage (parallel arrays)
    kinds: std.ArrayListUnmanaged(NodeKind),
    first_child: std.ArrayListUnmanaged(u32),
    sibling: std.ArrayListUnmanaged(u32),
    values: std.ArrayListUnmanaged(StringHandle),
    offsets: std.ArrayListUnmanaged(u32),
    
    // String deduplication (already have StringTable - reuse it)
    strings: *StringTable,
    
    // Type info storage (separate for types)
    // types: std.ArrayListUnmanaged(TypeInfo),  // if needed
    
    const NULL_INDEX = std.math.maxInt(u32);
    
    pub fn addNode(self: *Ast, kind: NodeKind, value: StringHandle, offset: u32) !u32 {
        const idx = self.kinds.items.len;
        try self.kinds.append(self.allocator, kind);
        try self.first_child.append(self.allocator, NULL_INDEX);
        try self.sibling.append(self.allocator, NULL_INDEX);
        try self.values.append(self.allocator, value);
        try self.offsets.append(self.allocator, offset);
        return @intCast(idx);
    }
    
    pub fn addChild(self: *Ast, parent_idx: u32, child_idx: u32) void {
        if (self.first_child.items[parent_idx] == NULL_INDEX) {
            self.first_child.items[parent_idx] = child_idx;
        } else {
            // Find last sibling and attach
            var current = self.first_child.items[parent_idx];
            while (self.sibling.items[current] != NULL_INDEX) {
                current = self.sibling.items[current];
            }
            self.sibling.items[current] = child_idx;
        }
    }
    
    pub fn children(self: *Ast, parent_idx: u32) ChildIterator {
        return .{ .ast = self, .current = self.first_child.items[parent_idx] };
    }
};

pub const ChildIterator = struct {
    ast: *Ast,
    current: u32,
    
    pub fn next(self: *ChildIterator) ?u32 {
        if (self.current == Ast.NULL_INDEX) return null;
        defer self.current = self.ast.sibling.items[self.current];
        return self.current;
    }
};
```

### 6. **Serialization Support**

**Advantages of this design**:
- ✅ All arrays are flat and contiguous - trivial to serialize
- ✅ No pointers to resolve - indices work across processes
- ✅ String deduplication via StringTable - reuse its serialization
- ✅ Can write arrays directly to disk (memory-copy serialization)

**Serialization pattern**:
```zig
pub fn serialize(self: *Ast, writer: anytype) !void {
    // Write array sizes
    try writer.writeInt(u32, self.kinds.items.len, .little);
    
    // Write each parallel array
    try writer.writeAll(std.mem.sliceAsBytes(self.kinds.items));
    try writer.writeAll(std.mem.sliceAsBytes(self.first_child.items));
    try writer.writeAll(std.mem.sliceAsBytes(self.sibling.items));
    // ... etc
}
```

### 7. **Memory Efficiency Estimate**

**Per-node overhead**:
- `kinds`: 1 byte (u8 enum)
- `first_child`: 4 bytes (u32)
- `sibling`: 4 bytes (u32)
- `values`: 4 bytes (StringHandle, typically u32)
- `offsets`: 4 bytes (u32)
- **Total: ~16 bytes per node** (with alignment padding)

**Modifiers**: Extra `Modifier` nodes only for declarations that have them (e.g., `public class Foo` costs 1 extra node for the `public` modifier)

For 100K nodes: ~1.6 MB pure AST

Compare to pointer-based (3 pointers + overhead): 24-48 bytes per node

### 8. **Implementation Phases**

**Phase 1: Core Structure**
- [ ] Define `NodeKind` enum (all Java node types)
- [ ] Implement `Ast` struct with SoA layout
- [ ] Basic `addNode()`, `addChild()` methods
- [ ] Child iterator

**Phase 2: Parser Integration**
- [ ] Adapt `Parser.zig` to use index-based API
- [ ] Test with simple Java class parsing

**Phase 3: Traversal & Query**
- [ ] Implement `getNode(idx)` to read all fields efficiently
- [ ] Add filtering iterators (e.g., "all methods in class")
- [ ] Add depth-first/breadth-first traversals

**Phase 4: Serialization**
- [ ] Implement `serialize()` / `deserialize()`
- [ ] Test round-trip fidelity

**Phase 5: Optimization**
- [ ] Measure cache misses with profiler
- [ ] Consider field reordering based on access patterns
- [ ] Profile memory fragmentation

## Key Design Decisions

| Decision | Choice | Rationale |
|----------|--------|-----------|
| **Pointer vs Index** | Index (u32) | 32-bit vs 64-bit, serializable, no relocation |
| **Child storage** | First-child + sibling | Simple, dense, cache-friendly |
| **Field layout** | SoA (parallel arrays) | Better cache locality, easier filtering |
| **Node size** | ~16 bytes | Minimal overhead, dense storage |
| **Modifiers** | Separate `Modifier` nodes | Only pay cost for nodes with modifiers |
| **Parent tracking** | Top-down traversal only | Saves 4 bytes/node, reconstructable if needed |
| **Enum tag size** | u8 (max 256 types) | More than sufficient for Java |
| **Offset type** | u32 | Supports files up to 4GB |

## Testing Strategy

- Tokenize → Parse → Serialize → Deserialize → Compare AST shapes
- Benchmark: Time to build 1M-node AST, memory peak
- Cache profiling: Measure L1/L2/L3 hit rates with `perf`

---

This design prioritizes:
1. **Memory density** (22 bytes/node vs 40+ for naive approach)
2. **Serializability** (trivial to save/load)
3. **Cache efficiency** (sequential array access, no pointer chasing)
4. **CPU efficiency** (flat arrays enable SIMD operations on fields)
