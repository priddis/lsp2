# Anonymous Class Implementation - Architecture Analysis

## Design Goals

1. **Consistency**: Reuse existing parsing patterns (parseClassBody, parseClassMember)
2. **Maintainability**: Minimize changes to existing code paths
3. **Correctness**: Proper AST representation of class hierarchy
4. **Performance**: No additional overhead beyond standard parsing

## Architectural Decisions

### Decision 1: Single Tag vs Dual Tags for Anonymous Classes

**Question**: Should we use one tag (`AnonymousClass`) or two tags (`AnonymousClassDecl` + `AnonymousClassBody`)?

**Options**:
- A) Single tag: `AnonymousClass` (CHOSEN)
- B) Dual tags: `AnonymousClassDecl` + `AnonymousClassBody`
- C) Reuse: Use existing `PublicClassDecl` etc. with special handling

**Chosen: Option A (Single Tag)**

**Rationale**:
- Matches existing AST pattern for regular classes (no separate "body" wrapper)
- Methods and fields are direct children (simpler hierarchy)
- Consistent with how `PublicClassDecl` works
- Reduces unnecessary AST depth
- Easier to query and traverse

**Trade-offs**:
- Only one tag added to enum (minimal)
- Simpler implementation
- More maintainable long-term

---

### Decision 2: Helper Function for Class Members

**Question**: Should we refactor common logic for parsing class members?

**Options**:
- A) Duplicate code in both parseClassBody and anonymous parsing (REJECTED)
- B) Extract `parseClassMembers()` helper (CHOSEN)
- C) Inline in both locations

**Chosen: Option B (Extract Helper)**

**Implementation**:
```zig
fn parseClassMembers(self: *Parser) void {
    while (!self.matchToken(.rcurly) and self.peek().type != .eof) {
        self.parseClassMember();
    }
}

fn parseClassBody(self: *Parser) void {
    self.expectToken(.lcurly);
    self.parseClassMembers();
    self.expectToken(.rcurly);
}

// In parsePrimaryExpr(), for anonymous classes:
if (self.matchToken(.lcurly)) {
    const anon_node = self.openParent(.AnonymousClass, .empty, offset);
    self.expectToken(.lcurly);
    self.parseClassMembers();
    self.expectToken(.rcurly);
    self.closeParent(anon_node, self.ast.last());
}
```

**Advantages**:
- DRY principle (single source of truth)
- Maintainability (changes in one place affect both)
- Consistent parsing logic
- Simpler code

**Disadvantages**:
- Minor refactoring of existing parseClassBody
- Requires regression testing

---

### Decision 3: Parser Detection Point

**Question**: Where should anonymous class detection occur?

**Options**:
- A) In `parsePrimaryExpr()` (CHOSEN)
- B) In `parseExpression()` level
- C) In special "new expression" handler

**Chosen: Option A (parsePrimaryExpr)**

**Rationale**:
- Anonymous classes are primary expressions
- Detection naturally follows constructor parsing
- Minimal changes to expression hierarchy
- Follows parser's recursive descent pattern

**Location in code**:
```zig
// In parsePrimaryExpr, .new_keyword case
.new_keyword => {
    self.advance();
    const new_node = self.openParent(.NewExpression, tok.str, @intCast(tok.offset));
    
    self.parseType();
    
    if (self.matchToken(.lparen)) {
        self.parseArgumentList();
    } else if (self.matchToken(.lbracket)) {
        // array creation
    }
    
    // Check for anonymous class body HERE
    if (self.matchToken(.lcurly)) {
        const anon_decl = self.openParent(.AnonymousClassDecl, .empty, offset);
        self.parseAnonymousClassBody();
        self.closeParent(anon_decl, self.ast.last());
    }
    
    self.closeParent(new_node, self.ast.last());
},
```

---

### Decision 4: Handling Constructor Arguments

**Question**: How to represent constructor arguments for anonymous classes?

**Current code**:
```zig
if (self.matchToken(.lparen)) {
    self.parseArgumentList();
}
```

**Analysis**:
- Arguments are already parsed as part of NewExpression
- Anonymous class body is independent of arguments
- No special handling needed

**Example AST**:
```
NewExpression(new)
  Type(HashMap)
  GenericType...
  GenericType...         ← Constructor args are at this level
  AnonymousClassDecl
    AnonymousClassBody
      ... methods ...
```

---

## Context Handling

### Java Syntax Contexts for Anonymous Classes

```java
// Context 1: Variable initialization
Runnable r = new Runnable() { ... };

// Context 2: Method argument
method(new Runnable() { ... });

// Context 3: Return statement
return new Runnable() { ... };

// Context 4: Nested (inside another anonymous class)
new Outer() {
    void test() {
        new Inner() { ... };
    }
};
```

### Parser Handling

Since parsing happens at the `parsePrimaryExpr()` level, all contexts are automatically handled:
- Variable assignment: `r = new Runnable() { ... };` → parseExpression → parsePrimaryExpr
- Method argument: `method(new Runnable() { ... });` → parseArgumentList → parseExpression
- Return statement: `return new Runnable() { ... };` → parseReturnStatement → parseExpression
- Nested: Same recursion handles depth

**No additional context awareness needed.**

---

## Edge Cases Analysis

### Case 1: Empty Anonymous Class
```java
new Object() {};
```
**Handling**: parseClassMembers() loop never executes, AnonymousClassBody has no children
**Status**: ✓ Handled

### Case 2: Only Fields, No Methods
```java
new Object() {
    int x = 5;
    String name = "test";
};
```
**Handling**: parseClassMember() processes field declarations
**Status**: ✓ Handled

### Case 3: Static Fields/Methods (Invalid Java)
```java
new Object() {
    static int x = 5;  // Invalid!
};
```
**Handling**: Parser will accept (grammar doesn't enforce), but Java compiler rejects
**Status**: ⚠️ Syntax accepted, semantics invalid (acceptable for parser)

### Case 4: Abstract Methods (Invalid Java)
```java
new Object() {
    abstract void test();  // Invalid - Object is not abstract
};
```
**Handling**: Parser accepts, Java compiler rejects
**Status**: ⚠️ Same as case 3

### Case 5: Constructor Declaration in Anonymous Class
```java
new Runnable() {
    MyConstructor() { }  // Valid - constructor can be declared
};
```
**Handling**: parseClassMember() will call parseConstructor() if it sees matching identifier
**Status**: ✓ Handled by existing logic

### Case 6: Nested Anonymous Classes
```java
new Outer() {
    void test() {
        new Inner() {
            public void run() { }
        };
    }
};
```
**Handling**: Recursion in parseExpression → parseClassMember → parseClassMember handles nested new
**Status**: ✓ Handled (fuel system limits depth)

---

## Memory and Performance Impact

### Memory Usage
- Two new Tag enum values: +2 bytes per anonymous class in enum (negligible)
- Two new AST nodes per anonymous class (standard overhead)
- No additional data structures needed

### Parsing Speed
- Additional check for `{` after `)`: O(1)
- Reuses all existing parsing functions: No additional overhead
- Fuel system already prevents deep recursion

**Expected impact**: < 1% slower on average code

---

## Integration with Existing Features

### With Generics
```java
new HashMap<String, Integer>() {
    void test() { }
};
```
**Status**: ✓ Already works (parseType handles generics)

### With Type Casting
```java
Object obj = (Runnable) new Runnable() { };
```
**Status**: ✓ Cast handled by parseUnaryExpr

### With Method Calls
```java
method(new Runnable() { });
```
**Status**: ✓ Method call parsing delegates to parseArgumentList

### With Inheritance
```java
new MyClass() {
    @Override
    public void test() { }
};
```
**Status**: ✓ Annotations handled by parseClassMember

---

## Risk Mitigation Strategy

### Risk 1: Breaking Existing Class Parsing
**Mitigation**:
- Extract helper function (parseClassMembers) only, don't change logic
- Extensive regression testing
- Review parseClassBody refactoring carefully

### Risk 2: Infinite Loop in Nested Anonymous Classes
**Mitigation**:
- Fuel system already limits recursion
- Same protection as regular nested classes
- Test with depth limit

### Risk 3: Incorrect AST Structure
**Mitigation**:
- Clear parent-child relationships with openParent/closeParent
- Review offset tracking for new nodes
- Unit tests with manual AST inspection

### Risk 4: Performance Degradation
**Mitigation**:
- No additional allocations in hot path
- Single `matchToken` check before parsing
- Profile if concerns arise

---

## Testing Strategy

### Unit Test Levels

**Level 1: Basic Parsing**
- Single method, no args
- Single method with args
- Multiple methods

**Level 2: Complex Features**
- With annotations
- With generics in base class
- With nested anonymous classes

**Level 3: Edge Cases**
- Empty body
- Only fields
- Fields + methods
- Constructor in anonymous class

**Level 4: Integration**
- Anonymous class in method arguments
- Chained calls: `method1(new A() { }).method2()`
- As return value

**Level 5: Regression**
- All existing tests pass
- No performance degradation
- Memory usage stable

---

## Backward Compatibility

**Compatibility**: ✓ Fully backward compatible

**Reasoning**:
- Only new feature, no changes to existing syntax
- New AST tags don't affect existing code
- Parser refactoring (parseClassMembers) is transparent

---

## Future Extensions

### Related Features
1. **Lambda Expressions** (similar pattern)
2. **Method References** (related syntax)
3. **Functional Interfaces** (requires anonymous class with single method)

### Extension Points
- Anonymous class type checking could be added later
- Symbol table integration for name resolution
- Type inference for generic parameters

---

## Conclusion

The proposed architecture:
- ✓ Maintains consistency with existing code patterns
- ✓ Uses proven recursive descent approach
- ✓ Minimizes risk with careful refactoring
- ✓ Supports all Java anonymous class variations
- ✓ Maintains backward compatibility
- ✓ Sets foundation for related features
