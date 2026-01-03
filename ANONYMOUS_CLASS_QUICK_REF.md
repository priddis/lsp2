# Anonymous Class Implementation - Quick Reference

## Files to Modify

### 1. `src/Ast.zig`
**Lines 154-289** (Tag enum)

Add one new tag:
```zig
AnonymousClass,    // Anonymous class with methods and fields as direct children
```

### 2. `src/Parser.zig`
**Multiple locations**

#### Location A: Around line 300 (after `parseClassBody`)
Add new helper function:
```zig
fn parseClassMembers(self: *Parser) void {
    while (!self.matchToken(.rcurly) and self.peek().type != .eof) {
        self.parseClassMember();
    }
}
```

#### Location B: Update existing `parseClassBody` (around line 300)
Replace body with:
```zig
fn parseClassBody(self: *Parser) void {
    self.expectToken(.lcurly);
    self.parseClassMembers();
    self.expectToken(.rcurly);
}
```

#### Location C: Modify new expression handler (around lines 1091-1109)
In `parsePrimaryExpr()`, after `self.parseArgumentList()`:
```zig
// NEW: Check for anonymous class
if (self.matchToken(.lcurly)) {
    const anon_node = self.openParent(.AnonymousClass, .empty, @intCast(self.peek().offset));
    self.expectToken(.lcurly);
    self.parseClassMembers();
    self.expectToken(.rcurly);
    self.closeParent(anon_node, self.ast.last());
}
```

### 3. `src/main.zig`
**Add test cases** (around line 2872)

```zig
test "anonymous_class_simple" {
    const javaSource =
        \\public class Example {
        \\    public void test() {
        \\        Runnable r = new Runnable() {
        \\            public void run() { }
        \\        };
        \\    }
        \\}
    ;
    // Expected AST...
}

test "anonymous_class_with_args" {
    // Test anonymous class with constructor args
}

test "anonymous_class_with_annotations" {
    // Test with @Override, etc.
}
```

## Parser Flow Diagram

```
parsePrimaryExpr()
  ├─ matches .new_keyword
  │  ├─ advance()
  │  ├─ openParent(NewExpression)
  │  │
  │  ├─ parseType()              ← Parse "Runnable"
  │  │
  │  ├─ if .lparen
  │  │  └─ parseArgumentList()   ← Parse constructor args
  │  │
  │  ├─ NEW: if .lcurly
  │  │  ├─ openParent(AnonymousClass)
  │  │  ├─ expectToken(.lcurly)
  │  │  ├─ parseClassMembers()   ← Parse methods/fields
  │  │  │  └─ while !.rcurly
  │  │  │     └─ parseClassMember()
  │  │  ├─ expectToken(.rcurly)
  │  │  └─ closeParent()
  │  │
  │  └─ closeParent(NewExpression)
```

## AST Output Example

Input:
```java
new Runnable() {
    @Override
    public void run() { }
};
```

Expected Output:
```
NewExpression(new)
  Type(Runnable)
  AnonymousClass
    Annotation(Override)
    Type(void)
    PublicMethodDecl(run)
      Block({)
```

## Test Execution Checklist

- [ ] AST tag added and compiles
- [ ] `parseClassMembers()` extracted and works
- [ ] `parseClassBody()` refactored and existing tests pass
- [ ] New expression handler modified for anonymous classes
- [ ] Simple anonymous class test passes
- [ ] All existing tests still pass (regression check)
- [ ] Edge case tests added and passing
- [ ] Code review for style compliance
- [ ] PARSER_COVERAGE.md updated

## Common Issues & Solutions

| Issue | Solution |
|-------|----------|
| Compiler error about unknown tag | Ensure AnonymousClass is in Tag enum |
| Parser infinite loop | Check fuel system limits recursion |
| Existing tests fail | Verify parseClassBody refactoring maintained behavior |
| AST structure incorrect | Trace openParent/closeParent calls carefully |
| Anonymous class not detected | Check if `{` detection happens after `)` in parsePrimaryExpr |

## Performance Considerations

- Anonymous class parsing reuses existing `parseClassMember()` logic
- No additional allocations beyond what's needed for AST nodes
- Recursion depth limited by parser's fuel system
- Expected performance impact: negligible

## Related Code References

- Inner class parsing: `parseClassDeclaration()` around line 272
- Class body parsing: `parseClassBody()` around line 300
- Method parsing: `parseClassMember()` around line 310
- New expression: `parsePrimaryExpr()` around line 1091
- Tag enum: `src/Ast.zig` line 154
