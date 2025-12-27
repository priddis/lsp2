# Implementation Plan for Parser.zig

## Phase 1: Core Infrastructure

1. **`parseCompilationUnit`** — Entry point. Parse optional `package`, zero or more `import`, then one or more type declarations (class/interface/enum). Loop until tokens exhausted.

2. **`parsePackageDecl`** — Match `package_keyword`, then parse qualified name (`identifier` + `.` chain), consume `semicolon`. Add `PackageDecl` node.

3. **`parseImportDecl`** — Match `import_keyword`, optional `static_keyword`, parse qualified name (handle `*` for wildcard), consume `semicolon`. Add `ImportDecl` node.

## Phase 2: Type Declarations

4. **`parseTypeDeclaration`** — Collect modifiers, then dispatch to `parseClassDeclaration`, `parseInterfaceDeclaration`, or `parseEnumDeclaration` based on keyword.

5. **`parseClassDeclaration`** — Consume `class_keyword`, identifier, optional `extends`, optional `implements` (comma-separated), then delegate to `parseClassBody`. Choose appropriate `Tag` (e.g., `PublicClassDecl`) based on collected modifiers.

6. **`parseInterfaceDeclaration`** — Similar pattern with `interface_keyword`.

7. **`parseEnumDeclaration`** — Handle `enum_keyword`, enum constants, then optional body.

## Phase 3: Class Members

8. **`parseClassBody`** — Consume `lcurly`, loop calling `parseClassMember` until `rcurly`. Track children count for parent node.

9. **`parseClassMember`** — Collect modifiers, parse type, then disambiguate:
   - Constructor (identifier matches class name + `lparen`)
   - Method (identifier + `lparen`)
   - Field (identifier + `=` or `semicolon`)
   - Nested class/interface/enum

10. **`parseParameterList`** — Inside parens, parse comma-separated `Type identifier` pairs, add `Parameter` nodes.

## Phase 4: Statements

11. **`parseBlock`** — Consume `lcurly`, loop `parseStatement` until `rcurly`, add `Block` node.

12. **`parseStatement`** — Dispatch based on keyword:
    - `if_keyword` → `IfStatement`
    - `for_keyword` → `ForLoop` or `EnhancedForLoop`
    - `while_keyword` → `WhileLoop`
    - `do_keyword` → `DoWhileLoop`
    - `switch_keyword` → `SwitchStatement`
    - `return_keyword` → `ReturnStatement`
    - `try_keyword` → `TryStatement`
    - `throw_keyword` → `ThrowStatement`
    - `break_keyword` / `continue_keyword`
    - `lcurly` → nested block
    - Otherwise → `ExpressionStatement` or local variable declaration

## Phase 5: Expressions

13. **`parseExpression`** — Implement precedence climbing or Pratt parsing:
    - Handle binary operators (`+`, `-`, `*`, `/`, `=`, `==`, etc.)
    - Unary ops (`!`, `-`)
    - Ternary (`?:`)
    - Primary expressions (literals, identifiers, `this`, `super`, `new`, method calls, field access, array access, casts, lambdas)

14. **`parseType`** — Primitive keywords or qualified identifier, with optional `[]` for arrays. Add `Type` node.

## Phase 6: Helper Additions

- Add error handling/reporting (store error info, recover at statement boundaries)
- Add a `collectModifiers` helper that returns a modifier bitmask
- Add `parseQualifiedName` for dotted names
- Update `children_lengths` map when closing compound nodes
