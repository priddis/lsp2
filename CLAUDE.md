# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

A Java parser written in Zig that tokenizes and parses Java source files into an AST. Uses the ohsnap library for snapshot testing.

## Build Commands

```bash
zig build              # Build the project
zig build run          # Build and run (parses Java files from hardcoded path in main.zig)
zig build test         # Run all unit tests
zig build check        # Check compilation without running
zig build snap         # Update snapshot test expectations (sets SnapshotUpdate=true)
```

Run filtered tests:
```bash
zig build test -Dtest-filter="test_name"
```

## Architecture

### Core Components

- **Parser.zig**: Main parser state machine. Holds token stream, AST builder, and "fuel" counter (prevents infinite loops). Entry point is `Parser.parse()` which tokenizes then calls grammar rules.

- **grammar.zig**: Java grammar rules as recursive descent functions. Starts with `parseFile()` which handles package declarations, imports, and type declarations. Each parse function takes a `*Parser` and builds AST nodes.

- **Tokenizer.zig**: Lexer that converts Java source into tokens. Uses labeled switch state machine pattern. Produces `TokenList` with peek/advance interface.

- **Ast.zig**: Flat AST representation using `MultiArrayList` of nodes. Parent-child relationships stored in separate `children_lengths` hashmap. Nodes have tag, text handle, and offset.

- **StringTable.zig**: String interning/deduplication. All identifiers and literals stored once, referenced by `StringHandle`.

### AST Structure

The AST is flat: all nodes stored in a single array. Parent nodes track child count via `children_lengths` map. Children are contiguous after their parent in the array.

To build AST:
1. `openParent()` - create parent node, get its index
2. Parse children (they append to same array)
3. `closeParent(parent_index, last_child_index)` - record span

### Parser "Fuel" Mechanism

Parser has a `fuel` counter that decrements on each `peek()` and resets on `advance()`. This detects infinite loops where the parser isn't consuming tokens. If fuel hits 0, it panics with context about the stuck position.

## Testing

Tests are inline in main.zig. They parse Java snippets and compare AST output against expected strings. The `Snapshot` module supports updating expected values automatically when `SnapshotUpdate` env var is set.
