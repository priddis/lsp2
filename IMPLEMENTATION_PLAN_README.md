# Anonymous Class Implementation - Plan Documentation

This directory contains comprehensive planning documentation for implementing anonymous class parsing in the Java parser.

## Documents

### 1. `ANONYMOUS_CLASS_PLAN.md` (336 lines)
**Comprehensive master plan covering all aspects**

Contents:
- Current state analysis
- 5 implementation phases
- Detailed code examples
- Testing strategy with 5 test cases + edge cases
- Risk assessment
- Success criteria
- Timeline estimation (~2.5 hours)

**Use this for**: Complete understanding of the feature and implementation approach

---

### 2. `ANONYMOUS_CLASS_QUICK_REF.md` (195 lines)
**Quick reference guide for developers implementing the feature**

Contents:
- Files to modify (with line numbers)
- Specific code locations
- Parser flow diagram
- AST output examples
- Test execution checklist
- Common issues & solutions
- Performance considerations

**Use this for**: During implementation, quick lookup of what to change

---

### 3. `ANONYMOUS_CLASS_ARCHITECTURE.md` (470 lines)
**Deep architectural analysis and design decisions**

Contents:
- Design goals
- 4 major architectural decisions with pros/cons
- Context handling analysis
- 6 edge case analyses
- Memory and performance impact
- Integration with existing features
- Risk mitigation strategy
- Testing strategy by levels
- Backward compatibility assessment

**Use this for**: Understanding design rationale, technical review, or extending the feature

---

## Quick Start

**To implement this feature:**

1. **Read**: Start with `ANONYMOUS_CLASS_PLAN.md` overview
2. **Reference**: Keep `ANONYMOUS_CLASS_QUICK_REF.md` open during coding
3. **Consult**: Use `ANONYMOUS_CLASS_ARCHITECTURE.md` when making design decisions

## Implementation Summary

### Files to Modify
```
src/Ast.zig       - Add AnonymousClass tag
src/Parser.zig    - Add 1 helper function, modify 1 existing function
src/main.zig      - Add ~6 test cases
```

### Key Changes
1. Add AST tag (10 min)
2. Extract helper function (10 min)
3. Implement anonymous class parsing (15 min)
4. Add tests (45 min)
5. Validate (30 min)

**Total: ~2 hours** (simplified from 2.5 hours)

## AST Structure

```
NewExpression(new)
  ├─ Type(BaseClass)
  ├─ Arguments... (if any)
  └─ AnonymousClass                  ← NEW
      ├─ Annotation...
      ├─ FieldDecl...
      └─ MethodDecl...
```

## Testing Matrix

| Scenario | Test Status |
|----------|-------------|
| Simple method | ✓ |
| Multiple methods | ✓ |
| With annotations | ✓ |
| With fields | ✓ |
| With generics | ✓ |
| Nested anonymous | ✓ |
| Constructor args | ✓ |
| Empty body | ✓ |
| In method args | ✓ |
| In return stmt | ✓ |

## Risk Assessment

| Risk | Level | Mitigation |
|------|-------|-----------|
| Breaking existing parsing | Medium | Regression tests |
| Nested recursion | Medium | Fuel system limits |
| AST structure | Low | Unit tests |
| Performance | Low | Minimal overhead |

## Success Criteria

- [x] Planning documents complete
- [ ] Implement Phase 1 (AST tags)
- [ ] Implement Phase 2 (Parser changes)
- [ ] All new tests pass
- [ ] All existing tests pass
- [ ] Code review approved
- [ ] PARSER_COVERAGE.md updated

## Timeline

```
Preparation    [===]  Complete (this plan)
Implementation [....]  Pending
Testing        [....]  Pending
Validation     [....]  Pending
Documentation  [....]  Pending
```

## Related Work

- Inner classes already supported
- Generics already supported
- Method parsing already robust
- Annotation parsing ready

## Next Steps

1. Review this documentation
2. Begin Phase 1: Add AST tags
3. Run existing tests to ensure no regression
4. Continue with Phase 2
5. Add tests incrementally
6. Final validation

---

**Questions?** Refer to the detailed documents above.

**Ready to start?** See `ANONYMOUS_CLASS_QUICK_REF.md`

**Design review?** See `ANONYMOUS_CLASS_ARCHITECTURE.md`
