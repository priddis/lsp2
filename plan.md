# grammar.zig Refactoring Plan

## 1. Correctness Fixes

### 1.1 Fix `parseQualifiedNameWithGenerics` depth underflow (lines 2455-2476) ✓ DONE
- Added guards before `depth -= 2` and `depth -= 3` operations
- Matches the pattern used in `GenericScanner.handleClosingToken`

### 1.2 Fix `parseImportDecl` double-check of import_keyword (lines 476-478) ✓ DONE
- Removed redundant `matchToken` check
- Simplified to `consumeToken...orelse return`

### 1.3 Add `non-sealed` modifier detection in `collectModifiers` ✓ DONE
Added detection for `non-sealed` (Java's only hyphenated keyword) by checking for the sequence: `identifier("non")` + `minus` + `sealed_keyword`.

## 2. Design Improvements

### 2.1 Unify generic parsing logic ✓ DONE
Created `parseGenericContents(p: *Parser, mode: GenericParseMode)` helper that replaced duplicated code in:
- `parseType` ✓
- `parseTypeWithoutArrayDimensions` ✓
- `parseTypeAsArrayType` ✓
- `parseQualifiedNameWithGenerics` ✓
- `skipTypeParameters` ✓

The helper handles:
- Depth tracking with `<`, `>`, `>>`, `>>>`
- Type annotations (`@Anno`)
- Wildcards (`?`, `? extends T`, `? super T`) - now consistently emitted as Type nodes
- Nested generics
- Two modes: `skip` (just track depth) and `emit_types` (emit Type nodes for parameters)

### 2.2 Differentiate node types for different declaration contexts
Current: `LocalVariableDeclaration` used for:
- Local variables in methods
- Annotation element constants
- Method/lambda parameters
- For-loop variables

Proposed:
- Keep `LocalVariableDeclaration` for actual local variables
- Use `Parameter` consistently for method/lambda/catch parameters (already exists)
- Add `AnnotationConstant` for annotation interface constants
- Or accept this as intentional flattening and document it

### 2.3 Document flat expression AST design decision
- Add detailed comment explaining why operators are siblings not tree nodes
- Document expected downstream processing for precedence reconstruction
- Consider adding a helper function or separate pass that consumers can use

## 3. Robustness Improvements

### 3.1 Add error recovery for unclosed parent nodes ✓ PARTIALLY DONE
When `consumeToken` returns null after `openParent`, the parent is left unclosed.

Fixed locations:
- `parseEnhancedForStatement` - now closes `for_node` on early return ✓
- `parseAssignment` - now closes `expr_node` on early return ✓

Remaining locations (consume happens BEFORE openParent, so not actually broken):
- `parseClassDeclaration` line 697 - safe (consumeToken before openParent)
- `parseInterfaceDeclaration` line 1969 - safe
- `parseAnnotationDeclaration` line 2010 - safe
- `parseEnumDeclaration` line 2073 - safe
- `parseRecordDeclaration` line 2140 - safe

### 3.2 Add error nodes for parse failures
Consider adding an `Error` node type to mark where parsing failed, rather than silently returning.

## 4. Minor Fixes

### 4.1 Extract varargs detection helper ✓ DONE
Added `isVarargs(p)` and `consumeVarargs(p)` helpers. Updated 2 call sites in `parseParameterList` and `parseRecordDeclaration`.

### 4.2 Reconsider `var` in `isTypeKeyword` ✓ DONE
Added documentation comment explaining that `var` is a reserved type name (not a true primitive) valid only in specific contexts. Invalid uses should be caught by semantic analysis.

### 4.3 Fix modifier handling in annotation declarations ✓ DONE
Fixed bug where modifiers were consumed before checking for nested types, causing `parseClassMember` to see no modifiers. Now checks for nested types both before and after modifier collection.

## Implementation Order

1. **Phase 1 - Critical fixes** (correctness) ✓ COMPLETE
   - 1.1 Depth underflow fix ✓
   - 1.2 Import declaration fix ✓
   - 3.1 Unclosed parent nodes ✓ (fixed the actual issues; others were false positives)

2. **Phase 2 - Refactoring** (design) ✓ COMPLETE
   - 2.1 Unify generic parsing ✓ (created `parseGenericContents` helper with skip/emit_types modes)
   - 4.1 Varargs helper ✓ (created `isVarargs`/`consumeVarargs` helpers)

3. **Phase 3 - Cleanup** (minor) ✓ COMPLETE
   - 1.3 Non-sealed modifier ✓ (detects `non-sealed` as identifier + minus + sealed_keyword)
   - 2.2 Node type differentiation - SKIPPED (accepted as intentional)
   - 4.2 var keyword handling ✓ (added documentation comment)
   - 4.3 Unused modifier collection ✓ (fixed nested type handling in annotation declarations)

4. **Phase 4 - Documentation**
   - 2.3 Document flat AST design
   - Add inline comments for any remaining magic numbers
