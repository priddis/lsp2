# Plan to Implement Anonymous Class Parsing

## Overview
Anonymous classes in Java are inline class definitions created using the `new` keyword with a superclass/interface followed by a class body. This document outlines the implementation plan.

### Example Syntax
```java
Runnable r = new Runnable() {
    @Override
    public void run() {
        System.out.println("Hello");
    }
};

// With constructor arguments
new Thread(new Runnable() {
    public void run() { }
}).start();

// Extending a class with constructor args
new MyClass(arg1, arg2) {
    @Override
    public void doSomething() { }
};
```

## Current State

### What Works
- Regular constructor calls: `new Type()` and `new Type(args)`
- Generic types in new expressions: `new HashMap<String, Integer>()`
- Parsing class declarations with methods and fields

### What's Missing
- Parsing the `{ ... }` class body after the constructor call
- AST node type for anonymous classes
- Distinguishing anonymous class body from method body

## Implementation Plan

### Phase 1: AST Enhancement

#### 1.1 Add Anonymous Class Node Type
In `src/Ast.zig`, add to the Tag enum:
```zig
AnonymousClass,    // Anonymous class with methods and fields as direct children
```

**Rationale**: 
- Single tag is simpler and more consistent with how regular classes work
- Methods and fields are direct children (no unnecessary wrapper)
- Matches existing AST design patterns
- Reduces AST depth and complexity

#### 1.2 Structure
```
NewExpression(new)
  Type(BaseType)
  AnonymousClass
    Annotation(Override)
    Type(void)
    PublicMethodDecl(run)
      Block({)
```

### Phase 2: Parser Enhancement

#### 2.1 Modify `parsePrimaryExpr()` - NewExpression Handler
**File**: `src/Parser.zig` lines 1091-1109

Current code:
```zig
.new_keyword => {
    self.advance();
    const new_node = self.openParent(.NewExpression, tok.str, @intCast(tok.offset));
    
    self.parseType();
    
    if (self.matchToken(.lparen)) {
        self.parseArgumentList();
    } else if (self.matchToken(.lbracket)) {
        self.advance();
        self.parseExpression();
        self.expectToken(.rbracket);
    }
    
    self.closeParent(new_node, self.ast.last());
},
```

**Changes needed**:
1. After parsing the argument list for the constructor, check for `{`
2. If found, parse anonymous class members directly
3. Create `AnonymousClass` node to wrap them

**New flow**:
```zig
.new_keyword => {
    self.advance();
    const new_node = self.openParent(.NewExpression, tok.str, @intCast(tok.offset));
    
    self.parseType();
    
    if (self.matchToken(.lparen)) {
        self.parseArgumentList();
    } else if (self.matchToken(.lbracket)) {
        // array creation
    }
    
    // NEW: Check for anonymous class
    if (self.matchToken(.lcurly)) {
        const anon_node = self.openParent(.AnonymousClass, .empty, @intCast(self.peek().offset));
        self.expectToken(.lcurly);
        self.parseClassMembers();
        self.expectToken(.rcurly);
        self.closeParent(anon_node, self.ast.last());
    }
    
    self.closeParent(new_node, self.ast.last());
},
```

#### 2.2 Extract `parseClassMembers()` Helper Function
**File**: `src/Parser.zig`

**Location**: After `parseClassBody()` (around line 300)

**Implementation**:
```zig
fn parseClassMembers(self: *Parser) void {
    while (!self.matchToken(.rcurly) and self.peek().type != .eof) {
        self.parseClassMember();
    }
}
```

**Rationale**: 
- Reuses existing `parseClassMember()` logic
- DRY principle - parse methods, fields, annotations consistently
- Used by both regular and anonymous classes

#### 2.3 Refactor `parseClassBody()`
**Current implementation** calls `parseClassMember()` in a loop.

**Update**:
```zig
fn parseClassBody(self: *Parser) void {
    self.expectToken(.lcurly);
    self.parseClassMembers();
    self.expectToken(.rcurly);
}
```

**Benefit**: Single source of truth for parsing class members

### Phase 3: Testing Strategy

#### 3.1 Unit Tests (in `src/main.zig`)

**Test 1: Simple Anonymous Class**
```java
Runnable r = new Runnable() {
    public void run() { }
};
```
Expected AST:
```
NewExpression(new)
  Type(Runnable)
  AnonymousClass
    Type(void)
    PublicMethodDecl(run)
      Block({)
```

**Test 2: Anonymous Class with Annotations**
```java
Object obj = new Object() {
    @Override
    public String toString() {
        return "test";
    }
};
```

**Test 3: Anonymous Class with Constructor Arguments**
```java
Thread t = new Thread(new Runnable() {
    public void run() { }
});
```

**Test 4: Anonymous Class with Multiple Members**
```java
new MyClass() {
    private int x;
    public void method1() { }
    public void method2() { }
};
```

**Test 5: Nested Anonymous Classes**
```java
new Outer() {
    void method() {
        new Inner() {
            void innerMethod() { }
        };
    }
};
```

#### 3.2 Edge Cases to Test
- Anonymous class with no methods (only fields)
- Anonymous class with constructor arguments
- Anonymous class implementing multiple interfaces
- Anonymous class in method arguments vs variable assignment
- Nested anonymous classes (anonymous class inside another anonymous class)

### Phase 4: Implementation Steps

#### Step 1: Add AST Tag
- Edit `src/Ast.zig`
- Add `AnonymousClass` to Tag enum
- No tag filtering/checking logic updates needed

#### Step 2: Extract Helper Function
- Add `parseClassMembers()` to `src/Parser.zig`
- Refactor existing `parseClassBody()` to use it
- Verify existing class parsing still works (run all tests)

#### Step 3: Implement Anonymous Class Parsing
- Modify new expression handler to detect and parse anonymous classes
- Use `parseClassMembers()` for the body
- Test with simple anonymous class

#### Step 4: Add Comprehensive Tests
- Create test cases (use test code from Phase 3.1)
- Verify all scenarios work correctly
- Update PARSER_COVERAGE.md to mark anonymous classes as implemented

#### Step 5: Validation & Refinement
- Run full test suite
- Check for memory leaks or other issues
- Performance testing with large anonymous classes

### Phase 5: Integration Considerations

#### 5.1 Inner Classes vs Anonymous Classes
Anonymous classes are different from inner classes:
- **Inner classes**: Named classes defined inside another class
- **Anonymous classes**: Unnamed classes defined inline in expressions

Current parser already supports inner classes. Anonymous classes are a subset of inner class functionality.

#### 5.2 Method/Expression Context
Anonymous classes can appear in:
1. **Variable initialization**: `Type x = new Type() { ... };`
2. **Method arguments**: `method(new Type() { ... })`
3. **Return statements**: `return new Type() { ... };`

The parser should handle all contexts since it's parsing at the expression level.

#### 5.3 Scope & Visibility
- Anonymous class members inherit visibility rules
- No explicit visibility modifiers in anonymous classes (implicitly package-private)
- Can access enclosing scope variables

## Risk Assessment

### Low Risk
- Adding new AST tags (isolated change)
- Adding new parser function (doesn't affect existing code)
- Testing with simple cases

### Medium Risk
- Modifying `parseClassBody()` and related functions
- Could affect existing class parsing
- **Mitigation**: Comprehensive regression testing

### High Risk
- Nested anonymous classes (recursion in parser)
- Complex expressions with anonymous classes
- **Mitigation**: Test thoroughly, use fuel system for recursion limiting

## Success Criteria

1. ✅ Anonymous classes parse without errors
2. ✅ Existing tests continue to pass
3. ✅ AST structure correctly represents class hierarchy
4. ✅ All test cases from Phase 3.1 pass
5. ✅ PARSER_COVERAGE.md updated
6. ✅ Code follows existing style guidelines

## Timeline Estimate

- **Phase 1 (AST)**: 15 minutes
- **Phase 2 (Parser)**: 45 minutes
- **Phase 3-4 (Testing & Implementation)**: 60 minutes
- **Phase 5 (Validation)**: 30 minutes
- **Total**: ~2.5 hours

## Related Features for Future Work

Once anonymous classes are implemented, these related features could be added:
- Lambda expressions (similar syntax but for functional interfaces)
- Method references (:`Class::method`)
- Functional interfaces (interfaces with single abstract method)
