const std = @import("std");
const StringTable = @import("../StringTable.zig");
const StringHandle = StringTable.StringHandle;
const Tokenizer = @import("Tokenizer.zig");
const Token = Tokenizer.Token;
const TokenList = Tokenizer.TokenList;
const Ast = @import("Ast.zig");
const NodeIndex = Ast.NodeIndex;
const Parser = @import("Parser.zig");

// ============================================================================
// Lookahead Limits
// ============================================================================
// These constants define maximum token lookahead distances for various parsing
// decisions. They prevent unbounded scanning while being large enough to handle
// typical Java constructs. The limits are generous to accommodate:
// - Deeply nested generics: Map<List<Map<A, B>>, Set<C>>
// - Long qualified names: com.example.very.long.package.ClassName
// - Complex type declarations with annotations and generics

/// Maximum lookahead for simple type detection (qualified name without generics).
/// Handles: com.example.pkg.ClassName (up to ~5 segments with dots)
const MAX_SIMPLE_TYPE_LOOKAHEAD: usize = 10;

/// Maximum lookahead for cast expressions and type parsing.
/// Handles type + generic params: Map<String, Integer>
const MAX_CAST_LOOKAHEAD: usize = 20;

/// Maximum lookahead for control flow analysis (enhanced for-loop detection).
/// Must scan past type + variable + potential generics to find : or ;
const MAX_CONTROL_FLOW_LOOKAHEAD: usize = 30;

/// Maximum lookahead for generic type parameters.
/// Handles deeply nested generics: Map<List<Map<A, B>>, Set<List<C>>>
const MAX_GENERIC_LOOKAHEAD: usize = 50;

/// Maximum lookahead for complex declarations (arrays with multiple dimensions).
/// Handles: Type<Generic>[][] identifier
const MAX_DECLARATION_LOOKAHEAD: usize = 60;

// ============================================================================
// Generic Type Parameter Helpers
// ============================================================================
// Java's >> and >>> operators are ambiguous with nested generic type closing
// brackets. These helpers handle the disambiguation by tracking angle bracket
// depth and treating >> as two > and >>> as three > when appropriate.

const GenericScanner = struct {
    /// Handle a token that might close generic brackets.
    /// Returns the new depth after processing the token.
    /// Returns null if the token is a shift operator (not generic closing).
    fn handleClosingToken(tok_type: Tokenizer.TokenType, depth: u32) ?u32 {
        return switch (tok_type) {
            .greaterthan => if (depth > 0) depth - 1 else null,
            .rshift => if (depth >= 2) depth - 2 else null,
            .urshift => if (depth >= 3) depth - 3 else null,
            else => depth, // Not a closing token, depth unchanged
        };
    }

    /// Skip past generic type parameters starting at the given offset.
    /// Assumes the < has already been seen at offset-1.
    /// Returns the offset after the closing >, or null if no valid generic found.
    fn skipGenerics(p: *Parser, start_offset: usize, max_offset: usize) ?usize {
        var offset = start_offset;
        var depth: u32 = 1;

        while (depth > 0 and offset < max_offset) {
            const tok = p.peekRight(offset);
            if (tok.type == .eof) return null;

            if (tok.type == .lessthan) {
                depth += 1;
            } else if (handleClosingToken(tok.type, depth)) |new_depth| {
                depth = new_depth;
            } else if (tok.type == .rshift or tok.type == .urshift) {
                // These are shift operators, not generic closing
                return null;
            }
            offset += 1;
        }

        return if (depth == 0) offset else null;
    }
};

// ============================================================================
// Generic Content Parsing
// ============================================================================
// Unified helper for parsing the contents of generic type parameters <...>.
// Handles depth tracking, >>/>>> disambiguation, and optional AST emission.

const GenericParseMode = enum {
    /// Just skip past generic contents, no AST emission
    skip,
    /// Emit Type nodes for each type parameter
    emit_types,
};

/// Parse the contents of generic type parameters after the opening <.
/// Caller must have already consumed the <. This function parses until
/// the matching > (handling >> and >>> appropriately).
fn parseGenericContents(p: *Parser, mode: GenericParseMode) void {
    var depth: u32 = 1;
    var last_type_str: StringHandle = .empty;
    var last_type_offset: u32 = 0;

    while (depth > 0 and p.peek().type != .eof) {
        const tok_type = p.peek().type;
        const tok = p.peek();

        if (tok_type == .lessthan) {
            depth += 1;
            p.advance();
        } else if (tok_type == .greaterthan) {
            depth -= 1;
            if (depth == 0) {
                if (mode == .emit_types) {
                    if (last_type_str != .empty) {
                        p.addSibling(.Type, last_type_str, last_type_offset);
                    }
                }
                p.advance();
                break;
            }
            p.advance();
        } else if (tok_type == .rshift) {
            // >> in generics context means two closing >
            if (depth >= 2) {
                depth -= 2;
                if (depth == 0) {
                    if (mode == .emit_types) {
                        if (last_type_str != .empty) {
                            p.addSibling(.Type, last_type_str, last_type_offset);
                        }
                    }
                    p.advance();
                    break;
                }
                p.advance();
            } else {
                break; // Shift operator, not generic closing
            }
        } else if (tok_type == .urshift) {
            // >>> in generics context means three closing >
            if (depth >= 3) {
                depth -= 3;
                if (depth == 0) {
                    if (mode == .emit_types) {
                        if (last_type_str != .empty) {
                            p.addSibling(.Type, last_type_str, last_type_offset);
                        }
                    }
                    p.advance();
                    break;
                }
                p.advance();
            } else {
                break; // Shift operator, not generic closing
            }
        } else if (mode == .emit_types) {
            // Only process these tokens in emit mode
            if (tok_type == .identifier) {
                last_type_str = tok.str;
                last_type_offset = @intCast(tok.offset);
                p.advance();
            } else if (isTypeKeywordToken(tok_type)) {
                last_type_str = tok.str;
                last_type_offset = @intCast(tok.offset);
                p.advance();
            } else if (tok_type == .dot or tok_type == .lbracket or tok_type == .rbracket) {
                p.advance();
            } else if (tok_type == .question) {
                // Wildcard: ? or ? extends T or ? super T
                p.addSibling(.Type, tok.str, @intCast(tok.offset));
                p.advance();
            } else if (tok_type == .extends_keyword or tok_type == .super_keyword) {
                p.advance();
            } else if (tok_type == .comma) {
                if (last_type_str != .empty) {
                    p.addSibling(.Type, last_type_str, last_type_offset);
                    last_type_str = .empty;
                }
                p.advance();
            } else if (tok_type == .at) {
                parseAnnotation(p);
            } else {
                p.advance();
            }
        } else {
            // Skip mode - just advance
            p.advance();
        }
    }
}

// ============================================================================
// Varargs Helper
// ============================================================================
// Java varargs are represented as three consecutive dots: Type... name

/// Check if the current position is a varargs indicator (...)
fn isVarargs(p: *Parser) bool {
    return p.matchToken(.dot) and
        p.matchTokenRight(.dot, 1) and
        p.matchTokenRight(.dot, 2);
}

/// Consume the varargs indicator (...). Call only after isVarargs() returns true.
fn consumeVarargs(p: *Parser) void {
    p.advance(); // first dot
    p.advance(); // second dot
    p.advance(); // third dot
}

/// Check if there's an array bracket `[` after any annotations at the current position.
/// This is used to distinguish `Type @Anno []` (array with annotation) from
/// `Type @Anno ... name` (varargs with annotation).
fn hasArrayBracketAfterAnnotations(p: *Parser) bool {
    var offset: u8 = 0;
    while (true) {
        const tok = p.peekRight(offset);
        if (tok.type == .at) {
            // Skip past annotation: @ identifier [.identifier]* [(args)]
            offset += 1; // skip @
            if (p.peekRight(offset).type != .identifier) return false;
            offset += 1; // skip identifier
            // Skip qualified name parts
            while (p.peekRight(offset).type == .dot and p.peekRight(offset + 1).type == .identifier) {
                offset += 2;
            }
            // Skip annotation arguments if present
            if (p.peekRight(offset).type == .lparen) {
                offset += 1; // skip (
                var depth: u32 = 1;
                while (depth > 0 and offset < 255) {
                    const t = p.peekRight(offset).type;
                    if (t == .lparen) depth += 1;
                    if (t == .rparen) depth -= 1;
                    if (t == .eof) return false;
                    offset += 1;
                }
            }
        } else if (tok.type == .lbracket) {
            return true;
        } else {
            return false;
        }
    }
}

// ============================================================================
// Error Recovery
// ============================================================================
// When the parser encounters unexpected tokens, it synchronizes to known
// recovery points rather than silently advancing. This provides better error
// recovery and makes debugging easier.

const Sync = struct {
    const TokenType = Tokenizer.TokenType;

    /// Synchronization tokens for type declaration context
    const type_decl = [_]TokenType{
        .class_keyword,
        .interface_keyword,
        .enum_keyword,
        .at_interface_keyword,
        .rcurly,
        .eof,
    };

    /// Synchronization tokens for class member context
    const class_member = [_]TokenType{
        .public_keyword,
        .private_keyword,
        .protected_keyword,
        .static_keyword,
        .final_keyword,
        .abstract_keyword,
        .class_keyword,
        .interface_keyword,
        .enum_keyword,
        .rcurly,
        .eof,
    };

    /// Synchronization tokens for statement context
    const statement = [_]TokenType{
        .semicolon,
        .rcurly,
        .if_keyword,
        .for_keyword,
        .while_keyword,
        .do_keyword,
        .switch_keyword,
        .return_keyword,
        .try_keyword,
        .throw_keyword,
        .eof,
    };

    /// Skip tokens until reaching one of the synchronization tokens
    fn synchronize(p: *Parser, comptime sync_tokens: []const TokenType) void {
        while (p.peek().type != .eof) {
            for (sync_tokens) |sync_tok| {
                if (p.peek().type == sync_tok) return;
            }
            p.advance();
        }
    }

    /// Skip tokens until reaching a type declaration keyword
    fn toTypeDecl(p: *Parser) void {
        synchronize(p, &type_decl);
    }

    /// Skip tokens until reaching a class member boundary
    fn toClassMember(p: *Parser) void {
        synchronize(p, &class_member);
    }

    /// Skip tokens until reaching a statement boundary
    fn toStatement(p: *Parser) void {
        synchronize(p, &statement);
    }
};

// ============================================================================
// Lookahead Predicates
// ============================================================================
// These functions scan ahead in the token stream to determine the syntactic
// category of upcoming tokens without consuming them. They are used to resolve
// ambiguities in Java's grammar (e.g., cast vs parenthesized expression).

const Lookahead = struct {
    /// Check if we're at an enhanced for loop: for (Type var : iterable)
    /// vs traditional for loop: for (init; cond; update)
    fn isEnhancedForLoop(p: *Parser) bool {
        // Look ahead to detect enhanced for by searching for a colon at paren depth 0
        // Need to distinguish from ternary operators (? :) which also have colons
        // Also need to ignore ? inside generic types like List<?>
        var offset: usize = 0;
        var paren_depth: u32 = 0;
        var angle_depth: u32 = 0; // Track generic type parameters <...>
        var question_depth: u32 = 0; // Track ternary operators at current paren depth
        while (offset < MAX_CONTROL_FLOW_LOOKAHEAD) {
            const tok = p.peekRight(offset);
            if (tok.type == .eof) break;

            if (tok.type == .lparen) {
                paren_depth += 1;
            } else if (tok.type == .rparen) {
                if (paren_depth == 0) break; // End of for parameter list
                paren_depth -= 1;
            } else if (tok.type == .lessthan) {
                angle_depth += 1;
            } else if (tok.type == .greaterthan and angle_depth > 0) {
                angle_depth -= 1;
            } else if (tok.type == .question and paren_depth == 0 and angle_depth == 0) {
                question_depth += 1; // Found ? at depth 0 outside generics, expect matching :
            } else if (tok.type == .colon and paren_depth == 0) {
                if (question_depth > 0) {
                    question_depth -= 1; // This : matches a ?, part of ternary
                } else {
                    return true; // Found colon at depth 0 with no matching ?, this is enhanced for
                }
            } else if (tok.type == .semicolon and paren_depth == 0) {
                return false; // Found semicolon at depth 0, this is traditional for
            }

            offset += 1;
        }

        return false; // Default to traditional for
    }

    /// Check if tokens ahead look like a type declaration (variable declaration)
    /// Handles: Type id, Type<> id, Type.Type<> id, Type[] id, etc.
    fn isTypeDeclaration(p: *Parser) bool {
        if (!p.peek().isTypeOrIdentifier()) {
            return false;
        }

        var offset: usize = 1;

        // Skip past qualified names (java.util.List)
        while (offset < MAX_SIMPLE_TYPE_LOOKAHEAD) {
            const tok = p.peekRight(offset);
            if (tok.type == .dot) {
                offset += 1;
                if (offset < MAX_SIMPLE_TYPE_LOOKAHEAD and p.peekRight(offset).isTypeOrIdentifier()) {
                    offset += 1;
                } else {
                    return false;
                }
            } else {
                break;
            }
        }

        // Now check what comes next: < (generic), [ (array), or identifier (variable name)
        if (offset < MAX_SIMPLE_TYPE_LOOKAHEAD) {
            const tok = p.peekRight(offset);

            // Handle generics: Type<...>
            if (tok.type == .lessthan) {
                return true; // Generic type with variable declaration
            }

            // Handle arrays: Type[] or Type[][] etc.
            if (tok.type == .lbracket) {
                // Skip past array brackets
                var arr_offset = offset;
                while (arr_offset < MAX_SIMPLE_TYPE_LOOKAHEAD and p.peekRight(arr_offset).type == .lbracket) {
                    arr_offset += 1;
                    if (arr_offset < MAX_SIMPLE_TYPE_LOOKAHEAD and p.peekRight(arr_offset).type == .rbracket) {
                        arr_offset += 1;
                    } else {
                        return false; // Malformed array
                    }
                }
                // Check for identifier after the brackets
                if (arr_offset < MAX_SIMPLE_TYPE_LOOKAHEAD and p.peekRight(arr_offset).isTypeOrIdentifier()) {
                    return true;
                }
                return false;
            }

            // Direct identifier after type (no generics or arrays)
            if (tok.isTypeOrIdentifier()) {
                return true;
            }
        }

        return false;
    }

    /// Check if < is starting generic type parameters followed by [] or :: (method reference context)
    /// vs being a comparison operator
    fn isGenericTypeInMethodRef(p: *Parser) bool {
        // Skip past generic parameters
        var offset = GenericScanner.skipGenerics(p, 1, MAX_GENERIC_LOOKAHEAD) orelse return false;

        // After the generic parameters, skip any array brackets []
        while (offset < MAX_GENERIC_LOOKAHEAD) {
            const tok = p.peekRight(offset);
            if (tok.type == .lbracket) {
                if (p.peekRight(offset + 1).type == .rbracket) {
                    offset += 2; // Skip []
                } else {
                    return false; // [ without immediate ] is array access
                }
            } else {
                break;
            }
        }

        // Check if we see :: (method reference)
        return p.peekRight(offset).type == .doublecolon;
    }

    /// Check if we're at a lambda expression: (params) -> body or identifier -> body
    fn isLambda(p: *Parser) bool {
        if (p.peek().type == .identifier and p.peekRight(1).type == .arrow) {
            return true;
        }

        if (p.peek().type != .lparen) return false;

        var offset: usize = 1;
        var paren_depth: u32 = 1;

        while (offset < MAX_GENERIC_LOOKAHEAD and paren_depth > 0) {
            const tok = p.peekRight(offset);
            if (tok.type == .eof) return false;
            if (tok.type == .lparen) paren_depth += 1;
            if (tok.type == .rparen) paren_depth -= 1;
            offset += 1;
        }

        return p.peekRight(offset).type == .arrow;
    }

    /// Check if ( starts a cast expression or a parenthesized expression
    fn isCast(p: *Parser) bool {
        // Look for pattern: (Type) followed by expression start
        // A cast looks like: (int), (String), (List<String>), (@Anno Type), etc.
        var offset: usize = 1; // Skip (

        // Skip leading type annotations: (@Anno Type)
        offset = skipAnnotationsLookahead(p, offset);

        const first_tok = p.peekRight(offset);

        // Must start with a type keyword or identifier
        if (!first_tok.isTypeOrIdentifier()) {
            // Check for primitive type keywords
            const first_type = first_tok.type;
            switch (first_type) {
                .int_keyword, .long_keyword, .float_keyword, .double_keyword, .boolean_keyword, .byte_keyword, .char_keyword, .short_keyword => {},
                else => return false,
            }
        }
        offset += 1;

        // Skip qualified names and generics
        while (offset < MAX_CAST_LOOKAHEAD) {
            const tok = p.peekRight(offset);
            if (tok.type == .dot) {
                offset += 1;
                if (p.peekRight(offset).type == .identifier) {
                    offset += 1;
                } else {
                    return false;
                }
            } else if (tok.type == .lessthan) {
                // Skip generic parameters using helper
                offset = GenericScanner.skipGenerics(p, offset + 1, MAX_CONTROL_FLOW_LOOKAHEAD) orelse return false;
            } else if (tok.type == .lbracket) {
                // Array type
                offset += 1;
                if (p.peekRight(offset).type == .rbracket) {
                    offset += 1;
                } else {
                    return false;
                }
            } else {
                break;
            }
        }

        // Must end with )
        if (p.peekRight(offset).type != .rparen) return false;

        // After ) must be an expression start (identifier, literal, (, new, this, etc.)
        const after_tok = p.peekRight(offset + 1);
        return switch (after_tok.type) {
            .identifier, .number, .number_long, .number_double, .number_float, .string_literal, .char_literal, .bool_literal_true, .bool_literal_false, .null_literal, .this_keyword, .super_keyword, .new_keyword, .lparen, .bang, .tilde, .plusplus, .minusminus, .plus, .minus => true,
            else => false,
        };
    }

    /// Skip annotations in lookahead, returning the new offset after all annotations
    fn skipAnnotationsLookahead(p: *Parser, start_offset: usize) usize {
        var offset = start_offset;
        while (offset < MAX_CONTROL_FLOW_LOOKAHEAD) {
            const tok = p.peekRight(offset);
            if (tok.type != .at) break;
            // Skip past annotation: @ identifier [.identifier]* [(args)]
            offset += 1; // skip @
            if (p.peekRight(offset).type != .identifier) break;
            offset += 1; // skip identifier
            // Skip qualified name parts
            while (p.peekRight(offset).type == .dot and p.peekRight(offset + 1).type == .identifier) {
                offset += 2;
            }
            // Skip annotation arguments if present
            if (p.peekRight(offset).type == .lparen) {
                offset += 1; // skip (
                var depth: u32 = 1;
                while (depth > 0 and offset < MAX_CONTROL_FLOW_LOOKAHEAD) {
                    const t = p.peekRight(offset).type;
                    if (t == .lparen) depth += 1;
                    if (t == .rparen) depth -= 1;
                    if (t == .eof) break;
                    offset += 1;
                }
            }
        }
        return offset;
    }

    /// Check if the new expression is creating an array (new Type[...])
    fn isArrayCreation(p: *Parser) bool {
        var offset: usize = 0;

        // Skip leading type annotations: new @Anno Type[...]
        offset = skipAnnotationsLookahead(p, offset);

        // Skip the type name
        const first_tok = p.peekRight(offset);
        if (first_tok.isTypeOrIdentifier() or isTypeKeywordToken(first_tok.type)) {
            offset += 1;
        } else {
            return false;
        }

        // Skip qualified names and generics
        while (offset < MAX_CONTROL_FLOW_LOOKAHEAD) {
            const tok = p.peekRight(offset);
            if (tok.type == .dot) {
                offset += 1;
                if (p.peekRight(offset).type == .identifier) {
                    offset += 1;
                } else {
                    break;
                }
            } else if (tok.type == .lessthan) {
                // Skip generic parameters using helper
                offset = GenericScanner.skipGenerics(p, offset + 1, MAX_GENERIC_LOOKAHEAD) orelse return false;
            } else {
                break;
            }
        }

        // Skip annotations before array bracket: new Object @Anno [...]
        offset = skipAnnotationsLookahead(p, offset);

        // Check if next token is [ (array creation)
        return p.peekRight(offset).type == .lbracket;
    }

    /// Check if we're at a variable declaration in try-with-resources
    /// Pattern: Type identifier = ...
    fn isVariableDeclaration(p: *Parser) bool {
        // Must start with a type
        if (!p.peek().isTypeOrIdentifier()) {
            return false;
        }

        var offset: usize = 1;

        // Skip qualified names (java.util.List)
        while (offset < MAX_SIMPLE_TYPE_LOOKAHEAD) {
            const tok = p.peekRight(offset);
            if (tok.type == .dot) {
                offset += 1;
                if (offset < MAX_SIMPLE_TYPE_LOOKAHEAD and p.peekRight(offset).type == .identifier) {
                    offset += 1;
                } else {
                    return false;
                }
            } else {
                break;
            }
        }

        // Skip generics <...>
        if (offset < MAX_SIMPLE_TYPE_LOOKAHEAD and p.peekRight(offset).type == .lessthan) {
            offset = GenericScanner.skipGenerics(p, offset + 1, MAX_GENERIC_LOOKAHEAD) orelse return false;
        }

        // Skip array brackets []
        while (offset < MAX_SIMPLE_TYPE_LOOKAHEAD) {
            const tok = p.peekRight(offset);
            if (tok.type == .lbracket) {
                offset += 1;
                if (offset < MAX_SIMPLE_TYPE_LOOKAHEAD and p.peekRight(offset).type == .rbracket) {
                    offset += 1;
                } else {
                    return false;
                }
            } else {
                break;
            }
        }

        // Must be followed by identifier then =
        if (offset >= MAX_SIMPLE_TYPE_LOOKAHEAD) return false;
        if (p.peekRight(offset).type != .identifier) return false;
        offset += 1;

        // Check for = (variable declaration with initialization)
        return offset < MAX_SIMPLE_TYPE_LOOKAHEAD and p.peekRight(offset).type == .equal;
    }
};

// ============================================================================
// Contextual Keywords (JLS §3.9)
// ============================================================================
// These identifiers have special meaning in certain contexts but can be used
// as regular identifiers elsewhere.

/// Check if current token is the contextual keyword "record"
fn isRecordKeyword(p: *Parser) bool {
    const tok = p.peek();
    if (tok.type != .identifier) return false;
    const name = p.strings.toSlice(tok.str);
    return std.mem.eql(u8, name, "record");
}

fn isPermitsKeyword(p: *Parser) bool {
    const tok = p.peek();
    if (tok.type != .identifier) return false;
    const name = p.strings.toSlice(tok.str);
    return std.mem.eql(u8, name, "permits");
}

fn isYieldKeyword(p: *Parser) bool {
    const tok = p.peek();
    if (tok.type != .identifier) return false;
    const name = p.strings.toSlice(tok.str);
    return std.mem.eql(u8, name, "yield");
}

// ============================================================================
// Top-Level Parsing (JLS §7 - Packages and Modules)
// ============================================================================

/// JLS §7.3 - Compilation Units
/// CompilationUnit: [PackageDeclaration] {ImportDeclaration} {TypeDeclaration}
pub fn parseFile(p: *Parser) void {
    // Package declaration (optional)
    parsePackageDecl(p);

    // Import declarations (zero or more)
    while (p.matchToken(.import_keyword)) {
        parseImportDecl(p);
    }

    // Type declarations (classes, interfaces, enums)
    while (p.peek().type != .eof and p.peek().type != .rcurly) {
        parseTypeDeclaration(p);
    }
}

/// JLS §7.4.1 - Named Package Declarations
/// PackageDeclaration: {PackageModifier} package Identifier {. Identifier} ;
fn parsePackageDecl(p: *Parser) void {
    const pkg_tok = p.consumeToken(.package_keyword);
    if (pkg_tok.type == .none) return;
    const pkg_node = p.openParent(.PackageDecl, pkg_tok.str, @intCast(pkg_tok.offset));

    parseQualifiedName(p);
    p.closeParent(pkg_node, p.last());

    p.expectToken(.semicolon);
}

/// JLS §7.5 - Import Declarations
/// ImportDeclaration: SingleTypeImportDeclaration | TypeImportOnDemandDeclaration
///                  | SingleStaticImportDeclaration | StaticImportOnDemandDeclaration
fn parseImportDecl(p: *Parser) void {
    const import_tok = p.consumeToken(.import_keyword);
    if (import_tok.type == .none) return;
    const import_node = p.openParent(.ImportDecl, import_tok.str, @intCast(import_tok.offset));

    // Optional static keyword (consumed but not stored separately)
    if (p.matchToken(.static_keyword)) {
        p.advance();
    }

    parseQualifiedName(p);
    p.closeParent(import_node, p.last());

    p.expectToken(.semicolon);
}

/// JLS §9.7 - Annotations
/// Annotation: NormalAnnotation | MarkerAnnotation | SingleElementAnnotation
fn parseAnnotation(p: *Parser) void {
    p.expectToken(.at);
    const annotation_tok = p.consumeToken(.identifier);
    if (annotation_tok.type == .none) return;
    var last_tok = annotation_tok;

    // Handle qualified annotation names like @jdk.internal.vm.annotation.Contended
    // Check ahead to ensure identifier follows dot before consuming
    while (p.matchToken(.dot) and p.matchTokenRight(.identifier, 1)) {
        p.advance(); // consume dot
        const ident = p.consumeToken(.identifier);
        if (ident.type != .none) {
            last_tok = ident;
        } else {
            break;
        }
    }

    const annotation_node = p.openParent(.Annotation, last_tok.str, @intCast(last_tok.offset));

    // Check for annotation arguments
    if (p.matchToken(.lparen)) {
        p.advance();

        if (!p.matchToken(.rparen)) {
            // Parse annotation arguments (could be values or key=value pairs)
            parseAnnotationArgument(p);

            while (p.consumeToken(.comma).type != .none) {
                parseAnnotationArgument(p);
            }
        }

        p.expectToken(.rparen);
    }

    p.closeParent(annotation_node, p.last());
}

fn parseAnnotationArgument(p: *Parser) void {
    // Check for named argument (key=value) by looking ahead
    if (p.matchToken(.identifier) and p.matchTokenRight(.equal, 1)) {
        // Named argument: consume the key identifier
        p.expectToken(.identifier);
        p.advance(); // consume the '='
        parseAnnotationValue(p);
    } else {
        // Just a value
        parseAnnotationValue(p);
    }
}

fn parseAnnotationValue(p: *Parser) void {
    const tok = p.peek();
    if (tok.type == .eof) return;

    switch (tok.type) {
        .number, .number_long, .number_double, .number_float => {
            p.advance();
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
        },
        .minus => {
            // Negative number: -1, -3.14, etc.
            p.advance();
            if (p.peek().type == .number or p.peek().type == .number_long or
                p.peek().type == .number_double or p.peek().type == .number_float)
            {
                const num_tok = p.peek();
                p.advance();
                p.addSibling(.Literal, num_tok.str, @intCast(num_tok.offset));
            }
        },
        .bang => {
            // Negated value: !BOUND, !EXPERT, etc.
            p.advance();
            parseAnnotationValue(p);
        },
        .doublequote => {
            p.advance();
            if (p.matchToken(.string_literal)) {
                const str_tok = p.peek();
                p.addSibling(.Literal, str_tok.str, @intCast(str_tok.offset));
                p.advance();
            }
        },
        .string_literal => {
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
            p.advance();
        },
        .bool_literal_true, .bool_literal_false => {
            p.advance();
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
        },
        .char_literal => {
            p.advance();
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
        },
        // Primitive type class literals: void.class, int.class, int[].class, int[][][].class, etc.
        .void_keyword, .int_keyword, .long_keyword, .float_keyword, .double_keyword, .boolean_keyword, .byte_keyword, .char_keyword, .short_keyword => {
            p.advance();
            // Handle array brackets for primitive array types
            while (p.matchToken(.lbracket) and p.matchTokenRight(.rbracket, 1)) {
                p.advance(); // consume [
                p.advance(); // consume ]
            }
            // Handle .class
            if (p.matchToken(.dot) and p.matchTokenRight(.class_keyword, 1)) {
                p.advance(); // consume dot
                p.advance(); // consume class keyword
            }
            p.addSibling(.Identifier, tok.str, @intCast(tok.offset));
        },
        .identifier => {
            // Handle qualified names like ElementType.METHOD or Foo.class or Foo[].class
            // Also handle method calls like nonExistent() or Foo.bar()
            p.advance();
            while (p.matchToken(.dot) and (p.matchTokenRight(.identifier, 1) or p.matchTokenRight(.class_keyword, 1))) {
                p.advance(); // consume dot
                p.advance(); // consume identifier or class keyword
            }
            // Handle method call syntax: identifier() or Qualified.name()
            if (p.matchToken(.lparen)) {
                p.advance(); // consume (
                // Skip arguments (could be nested expressions)
                var paren_depth: u32 = 1;
                while (paren_depth > 0 and p.peek().type != .eof) {
                    if (p.peek().type == .lparen) paren_depth += 1;
                    if (p.peek().type == .rparen) paren_depth -= 1;
                    if (paren_depth > 0) p.advance();
                }
                p.expectToken(.rparen);
            }
            // Handle array type class literals: Obj[].class
            while (p.matchToken(.lbracket) and p.matchTokenRight(.rbracket, 1)) {
                p.advance(); // consume [
                p.advance(); // consume ]
            }
            // Handle .class after array brackets
            if (p.matchToken(.dot) and p.matchTokenRight(.class_keyword, 1)) {
                p.advance(); // consume dot
                p.advance(); // consume class keyword
            }
            p.addSibling(.Identifier, tok.str, @intCast(tok.offset));
        },
        .lbracket => {
            // Array literal in annotation (alternative syntax)
            p.advance();
            while (!p.matchToken(.rbracket) and p.peek().type != .eof) {
                parseAnnotationValue(p);
                if (p.peek().type != .rbracket) {
                    _ = p.consumeToken(.comma);
                }
            }
            p.expectToken(.rbracket);
        },
        .lcurly => {
            // Array literal in annotation: @Foo({"a", "b"})
            p.advance();
            while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
                const before = p.peek();
                parseAnnotationValue(p);
                if (p.peek().type != .rcurly) {
                    _ = p.consumeToken(.comma);
                }
                // Progress detection
                if (p.peek().type == before.type and p.peek().offset == before.offset) {
                    p.reportError(.unexpected_token, .none);
                    _ = p.addErrorNode();
                    p.advance();
                }
            }
            p.expectToken(.rcurly);
        },
        .at => {
            // Nested annotation: @Foo({@Bar, @Baz})
            parseAnnotation(p);
        },
        else => {},
    }

    // Handle binary operators (e.g., string concatenation with +, bitwise OR with |, multiplication *, division /)
    while (p.matchToken(.plus) or p.matchToken(.pipe) or p.matchToken(.star) or p.matchToken(.slash)) {
        p.advance();
        parseAnnotationValue(p);
    }
}

// ============================================================================
// Type Declarations (JLS §8, §9)
// ============================================================================

/// JLS §7.6 - Top Level Type Declarations
/// TypeDeclaration: ClassDeclaration | InterfaceDeclaration | ;
fn parseTypeDeclaration(p: *Parser) void {
    // Parse annotations first (e.g., @SuppressWarnings before public class)
    while (p.matchToken(.at)) {
        parseAnnotation(p);
    }

    const mods = collectModifiers(p);

    const tok = p.peek();
    if (tok.type == .eof) return;
    switch (tok.type) {
        .class_keyword => parseClassDeclaration(p, mods),
        .interface_keyword => parseInterfaceDeclaration(p, mods),
        .enum_keyword => parseEnumDeclaration(p, mods),
        .at_interface_keyword => parseAnnotationDeclaration(p, mods),
        .identifier => {
            // Check for contextual keyword "record"
            if (isRecordKeyword(p)) {
                parseRecordDeclaration(p, mods);
            } else {
                // Unknown identifier in type declaration context - synchronize
                Sync.toTypeDecl(p);
            }
        },
        else => {
            // Unexpected token in type declaration context - synchronize
            Sync.toTypeDecl(p);
        },
    }
}

/// JLS §8.1 - Class Declarations
/// ClassDeclaration: NormalClassDeclaration | EnumDeclaration | RecordDeclaration
/// NormalClassDeclaration: {ClassModifier} class TypeIdentifier [TypeParameters]
///                         [ClassExtends] [ClassImplements] [ClassPermits] ClassBody
fn parseClassDeclaration(p: *Parser, mods: Modifiers) void {
    p.expectToken(.class_keyword);

    const name_tok = p.consumeToken(.identifier);
    if (name_tok.type == .none) return;
    const tag = mods.getClassTag();
    const class_node = p.openParent(tag, name_tok.str, @intCast(name_tok.offset));

    // Skip generic type parameters: class Foo<T, U extends Bar>
    if (p.matchToken(.lessthan)) {
        skipTypeParameters(p);
    }

    // Optional: extends clause
    const extends_tok = p.consumeToken(.extends_keyword);
    if (extends_tok.type != .none) {
        const extends_node = p.openParent(.Extends, extends_tok.str, @intCast(extends_tok.offset));
        // Skip type annotations on superclass (e.g., extends @TypeAnno Thread)
        while (p.matchToken(.at)) {
            parseAnnotation(p);
        }
        parseQualifiedNameWithGenerics(p);
        p.closeParent(extends_node, p.last());
    }

    // Optional: implements clause
    const implements_tok = p.consumeToken(.implements_keyword);
    if (implements_tok.type != .none) {
        const implements_node = p.openParent(.Implements, implements_tok.str, @intCast(implements_tok.offset));
        // Skip type annotations on interface (e.g., implements @TypeAnno Runnable)
        while (p.matchToken(.at)) {
            parseAnnotation(p);
        }
        parseQualifiedNameWithGenerics(p);
        while (p.consumeToken(.comma).type != .none) {
            // Skip type annotations on additional interfaces
            while (p.matchToken(.at)) {
                parseAnnotation(p);
            }
            parseQualifiedNameWithGenerics(p);
        }
        p.closeParent(implements_node, p.last());
    }

    // Optional: permits clause (sealed classes, Java 17+)
    if (isPermitsKeyword(p)) {
        const permits_tok = p.peek();
        p.advance();
        const permits_node = p.openParent(.Permits, permits_tok.str, @intCast(permits_tok.offset));
        parseQualifiedNameWithGenerics(p);
        while (p.consumeToken(.comma).type != .none) {
            parseQualifiedNameWithGenerics(p);
        }
        p.closeParent(permits_node, p.last());
    }

    parseClassBody(p);
    p.closeParent(class_node, p.last());
}

fn parseClassMembers(p: *Parser) void {
    while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
        const before = p.peek();
        parseClassMember(p);
        // If no progress was made, skip the problematic token to avoid infinite loop
        if (p.peek().type == before.type and p.peek().offset == before.offset) {
            p.reportError(.unexpected_token, .none);
            _ = p.addErrorNode();
            p.advance();
        }
    }
}

fn parseStaticInitializerBlock(p: *Parser) void {
    const lcurly_tok = p.consumeToken(.lcurly);
    if (lcurly_tok.type == .none) return;
    const static_init_node = p.openParent(.StaticInitializerBlock, .empty, @intCast(lcurly_tok.offset));
    while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
        const before = p.peek();
        parseStatement(p);
        // If no progress was made, skip the problematic token to avoid infinite loop
        if (p.peek().type == before.type and p.peek().offset == before.offset) {
            p.reportError(.unexpected_token, .none);
            _ = p.addErrorNode();
            p.advance();
        }
    }
    p.expectToken(.rcurly);
    p.closeParent(static_init_node, p.last());
}

fn parseInstanceInitializerBlock(p: *Parser) void {
    const lcurly_tok = p.consumeToken(.lcurly);
    if (lcurly_tok.type == .none) return;
    const init_node = p.openParent(.InitializerBlock, .empty, @intCast(lcurly_tok.offset));
    while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
        const before = p.peek();
        parseStatement(p);
        // If no progress was made, skip the problematic token to avoid infinite loop
        if (p.peek().type == before.type and p.peek().offset == before.offset) {
            p.reportError(.unexpected_token, .none);
            _ = p.addErrorNode();
            p.advance();
        }
    }
    p.expectToken(.rcurly);
    p.closeParent(init_node, p.last());
}

fn parseClassBody(p: *Parser) void {
    p.expectToken(.lcurly);
    parseClassMembers(p);
    p.expectToken(.rcurly);
}

/// JLS §8.1.6 - Class Body and Member Declarations
/// ClassMemberDeclaration: FieldDeclaration | MethodDeclaration | ClassDeclaration
///                       | InterfaceDeclaration | ;
fn parseClassMember(p: *Parser) void {
    // Handle empty declarations (bare semicolons)
    if (p.matchToken(.semicolon)) {
        p.advance();
        return;
    }

    // Parse annotations first
    while (p.matchToken(.at)) {
        parseAnnotation(p);
    }

    const mods = collectModifiers(p);

    // Check for static initializer block: static { ... }
    if (mods.is_static and p.matchToken(.lcurly)) {
        parseStaticInitializerBlock(p);
        return;
    }

    // Check for instance initializer block: { ... }
    if (p.matchToken(.lcurly)) {
        parseInstanceInitializerBlock(p);
        return;
    }

    // Check for nested type declarations
    const tok = p.peek();
    if (tok.type != .eof) {
        switch (tok.type) {
            .class_keyword => return parseClassDeclaration(p, mods),
            .interface_keyword => return parseInterfaceDeclaration(p, mods),
            .enum_keyword => return parseEnumDeclaration(p, mods),
            .at_interface_keyword => return parseAnnotationDeclaration(p, mods),
            else => {},
        }
        // Check for contextual keyword "record"
        if (isRecordKeyword(p)) {
            return parseRecordDeclaration(p, mods);
        }
    }

    // Skip method-level generic type parameters: <T extends Foo, U>
    if (p.matchToken(.lessthan)) {
        skipTypeParameters(p);
    }

    // Parse annotations that appear after modifiers but before the type
    // e.g., public final native @PolymorphicSignature Object get(...)
    while (p.matchToken(.at)) {
        parseAnnotation(p);
    }

    // Check if this could be a constructor (identifier followed by lparen)
    // Constructors don't have a return type, so they're just: ClassName(params) { ... }
    if (p.matchToken(.identifier) and p.matchTokenRight(.lparen, 1)) {
        // This is a constructor
        const identifier = p.consumeToken(.identifier);
        if (identifier.type == .none) return;

        const method_tag = mods.getMethodTag();
        const method_node = p.openParent(method_tag, identifier.str, @intCast(identifier.offset));

        parseParameterList(p);

        // Handle throws clause
        if (p.matchToken(.throws_keyword)) {
            parseThrowsClause(p);
        }

        // Method body or semicolon (abstract/interface methods)
        if (p.matchToken(.lcurly)) {
            parseBlock(p);
        } else {
            p.expectToken(.semicolon);
        }

        p.closeParent(method_node, p.last());
        return;
    }

    // Parse return type (or field type)
    const type_node_idx = parseType(p);
    if (type_node_idx == .none) return;
    const return_type_tag = p.ast.getTag(type_node_idx);
    if (return_type_tag != .Type and return_type_tag != .ArrayType and return_type_tag != .GenericType) {
        return;
    }

    // Handle type annotations on array dimensions: boolean @Anno1 [] @Anno2 [] fieldName
    // Skip annotations followed by [] pairs before the identifier
    while (p.matchToken(.at) or p.matchToken(.lbracket)) {
        if (p.matchToken(.at)) {
            parseAnnotation(p);
        } else if (p.matchToken(.lbracket)) {
            p.advance();
            p.expectToken(.rbracket);
            // Mark as array type
            const type_idx = @intFromEnum(type_node_idx);
            const tag = p.ast.nodes.items(.tag)[type_idx];
            if (tag == .Type or tag == .GenericType) {
                p.ast.nodes.items(.tag)[type_idx] = .ArrayType;
            }
        }
    }

    // Get the member name
    // var is a valid identifier, sealed can be used as method/field name
    if (p.peek().type != .identifier and p.peek().type != .var_keyword and p.peek().type != .sealed_keyword) {
        return;
    }
    const name_tok = p.peek();
    p.advance();

    // Check for array brackets after identifier (e.g., String names[])
    // This happens before checking for lparen (method) vs field
    if (p.peek().type == .lbracket) {
        while (p.peek().type == .lbracket) {
            p.advance();
            p.expectToken(.rbracket);
        }
        // Change the type node to ArrayType
        const type_idx = @intFromEnum(type_node_idx);
        const tag = p.ast.nodes.items(.tag)[type_idx];
        if (tag == .Type) {
            p.ast.nodes.items(.tag)[type_idx] = .ArrayType;
        }
    }

    // Method or constructor: has lparen
    if (p.matchToken(.lparen)) {
        const method_tag = mods.getMethodTag();
        const method_node = p.openParent(method_tag, name_tok.str, @intCast(name_tok.offset));

        parseParameterList(p);

        // Handle C-style array brackets after parameter list (e.g., short getArray()[] or int ret() @TA[])
        // This is an alternative syntax for declaring array return types
        // Also handles annotations before array brackets: ret(Object obj) @TA[] throws
        while (p.peek().type == .lbracket or p.peek().type == .at) {
            if (p.matchToken(.at)) {
                parseAnnotation(p);
            } else if (p.matchToken(.lbracket)) {
                p.advance();
                p.expectToken(.rbracket);
                // Change the return type node to ArrayType
                const type_idx = @intFromEnum(type_node_idx);
                const tag = p.ast.nodes.items(.tag)[type_idx];
                if (tag == .Type or tag == .GenericType) {
                    p.ast.nodes.items(.tag)[type_idx] = .ArrayType;
                }
            }
        }

        // Handle throws clause
        if (p.matchToken(.throws_keyword)) {
            parseThrowsClause(p);
        }

        // Method body or semicolon (abstract/interface methods)
        if (p.matchToken(.lcurly)) {
            parseBlock(p);
        } else {
            p.expectToken(.semicolon);
        }

        p.closeParent(method_node, p.last());
    } else {
        // Field declaration(s) - can have multiple comma-separated fields with same type
        // The type has already been parsed above
        // Supports: Shape shapes[], txShapes[]; or int x, y, z;
        var current_field_tok = name_tok;

        loop: while (true) {
            const field_tag = mods.getFieldTag();
            const field_node = p.openParent(field_tag, current_field_tok.str, @intCast(current_field_tok.offset));

            // Optional initializer
            const eq_tok = p.consumeToken(.equal);
            if (eq_tok.type != .none) {
                // Check if this is an array initializer {1, 2, 3}
                if (p.matchToken(.lcurly)) {
                    p.addSibling(.Assignment, eq_tok.str, @intCast(eq_tok.offset));
                    p.advance(); // consume {

                    parseArrayInitializer(p);
                    p.expectToken(.rcurly);
                } else {
                    parseExpression(p);
                }
            }

            p.closeParent(field_node, p.last());

            // Check for comma (multiple declarations with same type)
            if (p.consumeToken(.comma).type != .none) {
                const next_name_tok = p.consumeToken(.identifier);
                if (next_name_tok.type != .none) {
                    current_field_tok = next_name_tok;

                    // Check for array brackets after this field's identifier (e.g., txShapes[])
                    if (p.peek().type == .lbracket) {
                        while (p.peek().type == .lbracket) {
                            p.advance();
                            p.expectToken(.rbracket);
                        }
                    }
                    // Type is shared by all fields in the declaration, don't re-add it
                    continue :loop;
                }
            }

            // No more fields
            break;
        }

        p.expectToken(.semicolon);
    }
}

fn parseThrowsClause(p: *Parser) void {
    if (!p.matchToken(.throws_keyword)) return;

    const throws_tok = p.consumeToken(.throws_keyword);
    const throws_node = p.openParent(.Throws, throws_tok.str, @intCast(throws_tok.offset));

    // Parse exception types separated by commas
    while (true) {
        // Skip type annotations on exception types (e.g., @TypeAnno RuntimeException)
        while (p.matchToken(.at)) {
            parseAnnotation(p);
        }

        const exc_tok = p.consumeToken(.identifier);
        if (exc_tok.type != .none) {
            p.addSibling(.Identifier, exc_tok.str, @intCast(exc_tok.offset));

            // Handle qualified exception names (e.g., java.io.IOException)
            while (p.matchToken(.dot)) {
                p.advance();
                const part = p.consumeToken(.identifier);
                if (part.type != .none) {
                    p.addSibling(.Identifier, part.str, @intCast(part.offset));
                }
            }
        }

        if (p.consumeToken(.comma).type == .none) {
            break;
        }
    }

    p.closeParent(throws_node, p.last());
}

fn parseParameterList(p: *Parser) void {
    p.expectToken(.lparen);

    while (!p.matchToken(.rparen) and p.peek().type != .eof) {
        const param_tok = p.peek();
        const param_node = p.openParent(.Parameter, .empty, @intCast(param_tok.offset));

        // Parse parameter annotations and modifiers (can be interleaved)
        while (p.matchToken(.at) or p.matchToken(.final_keyword) or p.matchToken(.volatile_keyword)) {
            if (p.matchToken(.at)) {
                parseAnnotation(p);
            } else {
                p.advance();
            }
        }

        // Parse parameter type
        const param_type_node = parseType(p);
        if (param_type_node == .none) break;
        const param_type_tag = p.ast.getTag(param_type_node);
        if (param_type_tag != .Type and param_type_tag != .ArrayType and param_type_tag != .GenericType) {
            break;
        }

        // Handle type annotations before varargs: Type @Annotation ... name
        while (p.matchToken(.at)) {
            parseAnnotation(p);
        }

        // Handle varargs: Type... name
        if (isVarargs(p)) {
            consumeVarargs(p);
        }

        // Parse parameter name (var and sealed are valid as parameter names)
        // Also handle receiver parameters: this or Outer.this
        if (p.peek().type == .identifier or p.peek().type == .var_keyword or p.peek().type == .sealed_keyword) {
            const name_tok = p.peek();
            p.advance();
            // Check for receiver parameter: Outer.this
            if (p.matchToken(.dot) and p.matchTokenRight(.this_keyword, 1)) {
                p.advance(); // consume dot
                p.advance(); // consume this
            }
            p.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));
        } else if (p.matchToken(.this_keyword)) {
            // Simple receiver parameter: this
            const this_tok = p.consumeToken(.this_keyword);
            p.addSibling(.LocalVariableDeclaration, this_tok.str, @intCast(this_tok.offset));
        }

        // Handle array dimensions
        while (p.matchToken(.lbracket)) {
            p.advance();
            p.expectToken(.rbracket);
        }

        p.closeParent(param_node, p.last());

        if (p.consumeToken(.comma).type == .none) break;
    }

    p.expectToken(.rparen);
}

// ============================================================================
// Blocks and Statements (JLS §14)
// ============================================================================

/// JLS §14.2 - Blocks
/// Block: { [BlockStatements] }
fn parseBlock(p: *Parser) void {
    const block_tok = p.consumeToken(.lcurly);
    if (block_tok.type == .none) return;
    const block_node = p.openParent(.Block, block_tok.str, @intCast(block_tok.offset));

    while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
        const before = p.peek();
        parseStatement(p);
        // If no progress was made, skip the problematic token to avoid infinite loop
        if (p.peek().type == before.type and p.peek().offset == before.offset) {
            p.reportError(.unexpected_token, .none);
            _ = p.addErrorNode();
            p.advance();
        }
    }

    p.expectToken(.rcurly);
    p.closeParent(block_node, p.last());
}

/// JLS §14.5 - Statements
/// Statement: Block | EmptyStatement | ExpressionStatement | IfStatement | ...
fn parseStatement(p: *Parser) void {
    // Parse annotations first
    while (p.matchToken(.at)) {
        parseAnnotation(p);
    }

    const mods = collectModifiers(p);
    const tok = p.peek();

    switch (tok.type) {
        .eof => return,
        .lcurly => parseBlock(p),
        .if_keyword => parseIfStatement(p),
        .for_keyword => parseForStatement(p),
        .while_keyword => parseWhileStatement(p),
        .do_keyword => parseDoWhileStatement(p),
        .switch_keyword => parseSwitchStatement(p),
        .class_keyword => parseClassDeclaration(p, mods),
        .interface_keyword => parseInterfaceDeclaration(p, mods),
        .enum_keyword => parseEnumDeclaration(p, mods),
        .return_keyword => {
            const ret_tok = p.consumeToken(.return_keyword);
            const ret_node = p.openParent(.Return, ret_tok.str, @intCast(ret_tok.offset));

            if (!p.matchToken(.semicolon)) {
                parseExpression(p);
            }
            p.expectToken(.semicolon);

            p.closeParent(ret_node, p.last());
        },
        .try_keyword => parseTryStatement(p),
        .throw_keyword => {
            const throw_tok = p.consumeToken(.throw_keyword);
            const throw_node = p.openParent(.Throw, throw_tok.str, @intCast(throw_tok.offset));

            parseExpression(p);
            p.expectToken(.semicolon);

            p.closeParent(throw_node, p.last());
        },
        .break_keyword => {
            const break_tok = p.consumeToken(.break_keyword);
            p.addSibling(.Break, break_tok.str, @intCast(break_tok.offset));
            p.expectToken(.semicolon);
        },
        .continue_keyword => {
            const cont_tok = p.consumeToken(.continue_keyword);
            p.addSibling(.Continue, cont_tok.str, @intCast(cont_tok.offset));
            _ = p.consumeToken(.identifier); // optional label
            p.expectToken(.semicolon);
        },
        .assert_keyword => {
            const assert_tok = p.consumeToken(.assert_keyword);
            const assert_node = p.openParent(.Assert, assert_tok.str, @intCast(assert_tok.offset));

            parseExpression(p);
            p.expectToken(.semicolon);

            p.closeParent(assert_node, p.last());
        },
        .synchronized_keyword => parseSynchronizedStatement(p),
        .semicolon => {
            p.advance(); // consume empty statement
        },
        .identifier => {
            // Check for contextual keywords
            if (isYieldKeyword(p)) {
                // yield statement in switch expressions (Java 12+)
                const yield_tok = p.peek();
                p.advance();
                const yield_node = p.openParent(.Yield, yield_tok.str, @intCast(yield_tok.offset));

                parseExpression(p);
                p.expectToken(.semicolon);

                p.closeParent(yield_node, p.last());
            } else if (isRecordKeyword(p)) {
                // Local record declaration (Java 16+)
                parseRecordDeclaration(p, mods);
            } else {
                parseAssignment(p);
            }
        },
        else => parseAssignment(p), //Local variable
    }
}

fn parseIfStatement(p: *Parser) void {
    const if_tok = p.consumeToken(.if_keyword);
    const if_node = p.openParent(.If, if_tok.str, @intCast(if_tok.offset));

    p.expectToken(.lparen);
    parseExpression(p);
    p.expectToken(.rparen);

    parseStatement(p);

    if (p.consumeToken(.else_keyword).type != .none) {
        parseStatement(p);
    }

    p.closeParent(if_node, p.last());
}

fn parseForStatement(p: *Parser) void {
    const for_tok = p.consumeToken(.for_keyword);
    p.expectToken(.lparen);

    // Check if this is a traditional for or enhanced for (for-each)
    // Enhanced for has: Type Identifier : Expression
    // Traditional for has: (init); (cond); (update)

    const is_enhanced_for = Lookahead.isEnhancedForLoop(p);

    if (is_enhanced_for) {
        parseEnhancedForStatement(p, for_tok);
    } else {
        parseTraditionalForStatement(p, for_tok);
    }
}

fn parseTraditionalForStatement(p: *Parser, for_tok: Token) void {
    const for_node = p.openParent(.ForLoop, for_tok.str, @intCast(for_tok.offset));

    // Parse initializer
    if (!p.matchToken(.semicolon)) {
        parseInitializer(p);
    }
    p.expectToken(.semicolon);

    // Parse condition
    if (!p.matchToken(.semicolon)) {
        parseCondition(p);
    }
    p.expectToken(.semicolon);

    // Parse update
    if (!p.matchToken(.rparen)) {
        parseUpdate(p);
    }

    p.expectToken(.rparen);
    parseStatement(p);

    p.closeParent(for_node, p.last());
}

fn parseEnhancedForStatement(p: *Parser, for_tok: Token) void {
    const for_node = p.openParent(.EnhancedForLoop, for_tok.str, @intCast(for_tok.offset));

    // Parse type
    _ = parseType(p);

    // Parse variable name
    const name_tok = p.consumeToken(.identifier);
    if (name_tok.type == .none) {
        p.closeParent(for_node, p.last());
        return;
    }
    p.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));

    // Expect colon
    p.expectToken(.colon);

    // Parse iterable expression
    parseExpression(p);

    p.expectToken(.rparen);
    parseStatement(p);

    p.closeParent(for_node, p.last());
}

fn parseInitializer(p: *Parser) void {
    // Check if this is a variable declaration or expression
    // Need to check for type followed by identifier (or type followed by [] and then identifier)
    var is_declaration = false;

    if (p.peek().isTypeOrIdentifier()) {
        var lookahead: usize = 1;

        // Skip over generic type parameters <...> if present
        if (p.peekRight(lookahead).type == .lessthan) {
            lookahead = GenericScanner.skipGenerics(p, lookahead + 1, MAX_GENERIC_LOOKAHEAD) orelse lookahead;
        }

        const next_tok = p.peekRight(lookahead);
        // Check: type identifier, or type [] identifier, or type [] [] identifier, etc.
        if (next_tok.type == .lbracket) {
            // Look further ahead for an identifier after the brackets
            while (lookahead < MAX_DECLARATION_LOOKAHEAD and p.peekRight(lookahead).type == .lbracket) {
                lookahead += 1; // skip [
                if (p.peekRight(lookahead).type != .rbracket) break;
                lookahead += 1; // skip ]
            }
            // Check if we found an identifier after the brackets
            if (p.peekRight(lookahead).type == .identifier) {
                is_declaration = true;
            }
        } else if (next_tok.isTypeOrIdentifier()) {
            is_declaration = true;
        }
    }

    if (is_declaration) {
        // Local variable declaration(s) - may have multiple comma-separated
        const stmt_node = p.openParent(.Statement, .empty, @intCast(p.peek().offset));
        _ = parseType(p);

        // Parse first variable
        var name_tok = p.consumeToken(.identifier);
        p.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));
        if (p.matchToken(.equal)) {
            parseExpression(p);
        }

        // Handle comma-separated declarations with same type
        while (p.consumeToken(.comma).type != .none) {
            name_tok = p.consumeToken(.identifier);
            if (name_tok.type == .none) break;
            p.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));
            if (p.matchToken(.equal)) {
                parseExpression(p);
            }
        }

        p.closeParent(stmt_node, p.last());
    } else {
        // Expression(s) - may have multiple comma-separated
        const stmt_node = p.openParent(.Statement, .empty, @intCast(p.peek().offset));
        parseExpression(p);

        // Handle comma-separated expressions
        while (p.consumeToken(.comma).type != .none) {
            parseExpression(p);
        }

        p.closeParent(stmt_node, p.last());
    }
}

fn parseCondition(p: *Parser) void {
    parseExpression(p);
}

fn parseUpdate(p: *Parser) void {
    const stmt_node = p.openParent(.Statement, .empty, @intCast(p.peek().offset));
    parseExpression(p);
    p.closeParent(stmt_node, p.last());
}

fn parseWhileStatement(p: *Parser) void {
    const while_tok = p.consumeToken(.while_keyword);
    const while_node = p.openParent(.WhileLoop, while_tok.str, @intCast(while_tok.offset));

    p.expectToken(.lparen);
    parseExpression(p);
    p.expectToken(.rparen);

    parseStatement(p);
    p.closeParent(while_node, p.last());
}

fn parseDoWhileStatement(p: *Parser) void {
    const do_tok = p.consumeToken(.do_keyword);
    const do_node = p.openParent(.DoWhileLoop, do_tok.str, @intCast(do_tok.offset));

    parseStatement(p);

    p.expectToken(.while_keyword);
    p.expectToken(.lparen);
    parseExpression(p);
    p.expectToken(.rparen);
    p.expectToken(.semicolon);
    p.closeParent(do_node, p.last());
}

fn parseSwitchStatement(p: *Parser) void {
    const switch_tok = p.consumeToken(.switch_keyword);
    const switch_node = p.openParent(.Switch, switch_tok.str, @intCast(switch_tok.offset));

    p.expectToken(.lparen);
    parseExpression(p);
    p.expectToken(.rparen);

    p.expectToken(.lcurly);

    while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
        const outer_before = p.peek();
        if (p.matchToken(.case_keyword)) {
            const case_tok = p.consumeToken(.case_keyword);
            const case_node = p.openParent(.CaseBlock, case_tok.str, @intCast(case_tok.offset));

            parseExpression(p);

            // Handle both traditional colon and arrow syntax
            if (p.matchToken(.arrow)) {
                p.advance(); // consume arrow
                // Arrow syntax: single expression/statement or block
                if (p.matchToken(.lcurly)) {
                    parseBlock(p);
                } else {
                    parseStatement(p);
                }
            } else {
                p.expectToken(.colon);
                while (!p.matchToken(.case_keyword) and !p.matchToken(.default_keyword) and !p.matchToken(.rcurly) and p.peek().type != .eof) {
                    const before = p.peek();
                    parseStatement(p);
                    if (p.peek().type == before.type and p.peek().offset == before.offset) {
                        p.reportError(.unexpected_token, .none);
                        _ = p.addErrorNode();
                        p.advance();
                    }
                }
            }

            p.closeParent(case_node, p.last());
        } else if (p.matchToken(.default_keyword)) {
            const default_tok = p.consumeToken(.default_keyword);
            const default_node = p.openParent(.DefaultBlock, default_tok.str, @intCast(default_tok.offset));

            // Handle both traditional colon and arrow syntax
            if (p.matchToken(.arrow)) {
                p.advance(); // consume arrow
                if (p.matchToken(.lcurly)) {
                    parseBlock(p);
                } else {
                    parseStatement(p);
                }
            } else {
                p.expectToken(.colon);
                while (!p.matchToken(.case_keyword) and !p.matchToken(.default_keyword) and !p.matchToken(.rcurly) and p.peek().type != .eof) {
                    const before = p.peek();
                    parseStatement(p);
                    if (p.peek().type == before.type and p.peek().offset == before.offset) {
                        p.reportError(.unexpected_token, .none);
                        _ = p.addErrorNode();
                        p.advance();
                    }
                }
            }
            p.closeParent(default_node, p.last());
        } else {
            // Unknown token in switch body - create error node and advance
            p.reportError(.unexpected_token, .none);
            _ = p.addErrorNode();
            p.advance();
        }
        // Outer loop progress detection
        if (p.peek().type == outer_before.type and p.peek().offset == outer_before.offset) {
            p.advance();
        }
    }

    p.expectToken(.rcurly);
    p.closeParent(switch_node, p.last());
}

fn parseTryResourceSpecification(p: *Parser) void {
    p.expectToken(.lparen);

    // Parse resources: Type name = expr; Type name = expr; ... or just expr (Java 9+)
    while (!p.matchToken(.rparen) and p.peek().type != .eof) {
        const before = p.peek();

        // Skip annotations and modifiers (final, etc.)
        while (p.matchToken(.at) or p.matchToken(.final_keyword)) {
            if (p.matchToken(.at)) {
                parseAnnotation(p);
            } else {
                p.advance();
            }
        }

        // Try to determine if this is "Type name = expr" or just "expr"
        // If it's a type followed by identifier and =, parse as variable declaration
        // Otherwise, parse as expression (Java 9+ effectively final variable)
        const is_var_decl = Lookahead.isVariableDeclaration(p);

        if (is_var_decl) {
            // Parse resource: Type name = expression
            _ = parseType(p);

            const name_tok = p.consumeToken(.identifier);
            if (name_tok.type != .none) {
                p.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));
            }

            if (p.matchToken(.equal)) {
                p.advance();
                parseExpression(p);
            }
        } else {
            // Java 9+: just an expression (effectively final variable)
            parseExpression(p);
        }

        // If no progress was made, skip the token to avoid infinite loop
        if (p.peek().type == before.type and p.peek().offset == before.offset) {
            p.advance();
        }

        // Resources separated by semicolon
        if (!p.matchToken(.rparen)) {
            _ = p.consumeToken(.semicolon);
        }
    }

    p.expectToken(.rparen);
}

fn parseTryStatement(p: *Parser) void {
    const try_tok = p.consumeToken(.try_keyword);
    const try_node = p.openParent(.Try, try_tok.str, @intCast(try_tok.offset));

    // Handle try-with-resources: try (Resource r = ...) { }
    if (p.matchToken(.lparen)) {
        parseTryResourceSpecification(p);
    }

    parseBlock(p);

    while (p.matchToken(.catch_keyword)) {
        const catch_tok = p.consumeToken(.catch_keyword);
        const catch_node = p.openParent(.CatchBlock, catch_tok.str, @intCast(catch_tok.offset));

        p.expectToken(.lparen);
        _ = parseType(p);

        const param_tok = p.consumeToken(.identifier);
        if (param_tok.type != .none) {
            p.addSibling(.Parameter, param_tok.str, @intCast(param_tok.offset));
        }
        p.expectToken(.rparen);

        parseBlock(p);

        p.closeParent(catch_node, p.last());
    }

    const finally_tok = p.consumeToken(.finally_keyword);
    if (finally_tok.type != .none) {
        const finally_node = p.openParent(.FinallyBlock, finally_tok.str, @intCast(finally_tok.offset));
        parseBlock(p);
        p.closeParent(finally_node, p.last());
    }
    p.closeParent(try_node, p.last());
}

fn parseSynchronizedStatement(p: *Parser) void {
    const sync_tok = p.consumeToken(.synchronized_keyword);
    const sync_node = p.openParent(.Synchronized, sync_tok.str, @intCast(sync_tok.offset));

    p.expectToken(.lparen);
    parseExpression(p);
    p.expectToken(.rparen);

    parseBlock(p);

    p.closeParent(sync_node, p.last());
}

fn parseAssignment(p: *Parser) void {
    // Check if this looks like a local variable declaration
    // (type followed by identifier, but NOT a function call like foo())
    // Also check for generics: Type<...> identifier
    if (Lookahead.isTypeDeclaration(p)) {

        // Open Statement node for the entire variable declaration
        const expr_node = p.openParent(.Statement, .empty, @intCast(p.peek().offset));

        // Try to parse as type
        // Remember the type node (parseType returns the type node index)
        const type_node_idx = parseType(p);
        if (type_node_idx == .none) {
            p.closeParent(expr_node, p.last());
            return;
        }

        // Parse variable name
        // var is a valid identifier
        if (p.peek().type != .identifier and p.peek().type != .var_keyword) {
            p.closeParent(expr_node, p.last());
            return;
        }
        const name_tok = p.peek();
        p.advance();
        p.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));

        // Handle array brackets after identifier (e.g., String names[])
        if (p.peek().type == .lbracket) {
            while (p.peek().type == .lbracket) {
                p.advance();
                p.expectToken(.rbracket);
            }
            // Change the type node to ArrayType
            const type_idx = @intFromEnum(type_node_idx);
            const tag = p.ast.nodes.items(.tag)[type_idx];
            if (tag == .Type) {
                p.ast.nodes.items(.tag)[type_idx] = .ArrayType;
            }
        }

        // Optional initializer - parse the full expression (including assignment)
        const assignment_token = p.choiceT(.equal);
        if (assignment_token.type != .none) {
            p.addSibling(.Assignment, assignment_token.str, @intCast(assignment_token.offset));

            // Check if this is an array initializer {1, 2, 3}
            const initializer_token = p.choiceT(.lcurly);
            if (initializer_token.type != .none) {
                const init_node = p.openParent(.ArrayInitializer, StringHandle.empty, @intCast(initializer_token.offset));
                parseArrayInitializer(p);
                p.expectToken(.rcurly);
                p.closeParent(init_node, p.last());
            } else {
                parseExpression(p);
            }
        }

        p.expectToken(.semicolon);
        p.closeParent(expr_node, p.last());
        return;
    }

    const expr_node = p.openParent(.Statement, .empty, @intCast(p.peek().offset));
    parseExpression(p);
    p.expectToken(.semicolon);
    p.closeParent(expr_node, p.last());
}

fn parseArrayInitializer(p: *Parser) void {
    if (p.matchToken(.rcurly)) return;

    parseArrayElement(p);
    while (p.choice(.comma)) {
        if (p.matchToken(.rcurly)) break;
        parseArrayElement(p);
    }
}

fn parseArrayElement(p: *Parser) void {
    const element_node = p.openParent(.ArrayElement, StringHandle.empty, @intCast(p.peek().offset));
    const initializer_token = p.choiceT(.lcurly);
    if (initializer_token.type != .none) {
        const init_node = p.openParent(.ArrayInitializer, StringHandle.empty, @intCast(initializer_token.offset));
        parseArrayInitializer(p);
        p.expectToken(.rcurly);
        p.closeParent(init_node, p.last());
    } else {
        parseExpression(p);
    }
    p.closeParent(element_node, p.last());
}

fn parseArgumentList(p: *Parser) void {
    p.expectToken(.lparen);

    if (!p.matchToken(.rparen)) {
        parseExpression(p);

        while (p.consumeToken(.comma).type != .none) {
            parseExpression(p);
        }
    }

    p.expectToken(.rparen);
}

/// Parse type without consuming array dimension brackets
/// Used for new expressions where we need to handle [size] separately
fn parseTypeWithoutArrayDimensions(p: *Parser) void {
    var type_str: StringHandle = .empty;
    var type_offset: u32 = 0;

    // Skip type annotations: new @Anno Type()
    while (p.matchToken(.at)) {
        parseAnnotation(p);
    }

    if (isTypeKeyword(p)) {
        const tok = p.peek();
        type_str = tok.str;
        type_offset = @intCast(tok.offset);
        p.advance();
    } else if (p.matchToken(.identifier)) {
        // Reference type (could be qualified)
        const first = p.consumeToken(.identifier);
        type_str = first.str;
        type_offset = @intCast(first.offset);

        // Handle qualified types like java.util.List
        // Only consume dot if followed by identifier (not for varargs ...)
        while (p.matchToken(.dot) and p.matchTokenRight(.identifier, 1)) {
            p.advance();
            const last = p.consumeToken(.identifier);
            type_str = last.str;
            type_offset = @intCast(last.offset);
        }
    } else if (p.matchToken(.void_keyword)) {
        const tok = p.consumeToken(.void_keyword);
        type_str = tok.str;
        type_offset = @intCast(tok.offset);
    } else {
        return;
    }

    // Handle generic type parameters <...>
    if (p.matchToken(.lessthan)) {
        const generic_node = p.openParent(.GenericType, type_str, type_offset);
        p.advance();
        parseGenericContents(p, .emit_types);
        p.closeParent(generic_node, p.last());
    } else if (type_str != .empty) {
        p.addSibling(.Type, type_str, type_offset);
    }
    // Note: Do NOT consume array brackets here - let caller handle them
}

fn parseType(p: *Parser) NodeIndex {
    var type_str: StringHandle = .empty;
    var type_offset: u32 = 0;

    if (isTypeKeyword(p)) {
        const tok = p.peek();
        type_str = tok.str;
        type_offset = @intCast(tok.offset);
        p.advance();
    } else if (p.matchToken(.identifier)) {
        // Reference type (could be qualified)
        const first = p.consumeToken(.identifier);
        type_str = first.str;
        type_offset = @intCast(first.offset);

        // Handle qualified types like java.util.List
        // Also handle type annotations in qualified names: Outer.@Anno Inner
        while (p.matchToken(.dot)) {
            // Check if next token is identifier or annotation (for type annotations)
            const next = p.peekRight(1).type;
            if (next != .identifier and next != .at) break;

            p.advance(); // consume dot

            // Skip type annotations between dot and identifier
            while (p.matchToken(.at)) {
                parseAnnotation(p);
            }

            const last = p.consumeToken(.identifier);
            if (last.type != .none) {
                type_str = last.str;
                type_offset = @intCast(last.offset);
            } else {
                break;
            }
        }
    } else {
        return .none;
    }

    // Handle generic type parameters <...>
    if (p.matchToken(.lessthan)) {
        const generic_node = p.openParent(.GenericType, type_str, type_offset);
        p.advance();
        parseGenericContents(p, .emit_types);
        p.closeParent(generic_node, p.last());

        // Handle qualified type after generic: Outer<T>.Inner or Outer<T>.@Anno Inner
        while (p.matchToken(.dot)) {
            const next = p.peekRight(1).type;
            if (next != .identifier and next != .at) break;

            p.advance(); // consume dot

            // Skip type annotations between dot and identifier
            while (p.matchToken(.at)) {
                parseAnnotation(p);
            }

            const inner_ident = p.consumeToken(.identifier);
            if (inner_ident.type != .none) {
                // Handle generics on the inner type: Outer<T>.Inner<U>
                if (p.matchToken(.lessthan)) {
                    p.advance();
                    parseGenericContents(p, .emit_types);
                }
            } else {
                break;
            }
        }
    } else if (type_str != .empty) {
        p.addSibling(.Type, type_str, type_offset);
    }

    // Handle array brackets - change Type to ArrayType if present
    // Also skip type annotations before array brackets: byte @Anno []
    // Only consume @ if it's followed by [ (to avoid consuming varargs annotations)
    // Remember the type node index before any annotations are added
    const type_node_for_array = p.ast.last();
    while (p.peek().type == .lbracket or (p.peek().type == .at and hasArrayBracketAfterAnnotations(p))) {
        if (p.peek().type == .at) {
            parseAnnotation(p);
        } else {
            p.advance(); // consume [
            p.expectToken(.rbracket);
            // Change the type node tag to ArrayType (not last node, which might be an annotation)
            const type_idx = @intFromEnum(type_node_for_array);
            const type_tag = p.ast.nodes.items(.tag)[type_idx];
            if (type_tag == .Type or type_tag == .GenericType) {
                p.ast.nodes.items(.tag)[type_idx] = .ArrayType;
            }
        }
    }
    return type_node_for_array;
}

/// JLS §9.1 - Interface Declarations
/// InterfaceDeclaration: NormalInterfaceDeclaration | AnnotationInterfaceDeclaration
/// NormalInterfaceDeclaration: {InterfaceModifier} interface TypeIdentifier
///                             [TypeParameters] [InterfaceExtends] [InterfacePermits] InterfaceBody
fn parseInterfaceDeclaration(p: *Parser, mods: Modifiers) void {
    p.expectToken(.interface_keyword);

    const name_tok = p.consumeToken(.identifier);
    if (name_tok.type == .none) return;
    const tag = mods.getInterfaceTag();
    const iface_node = p.openParent(tag, name_tok.str, @intCast(name_tok.offset));

    // Skip generic type parameters: interface Foo<T>
    if (p.matchToken(.lessthan)) {
        skipTypeParameters(p);
    }

    // Optional: extends clause (interfaces can extend multiple interfaces)
    const extends_tok = p.consumeToken(.extends_keyword);
    if (extends_tok.type != .none) {
        const extends_node = p.openParent(.Extends, extends_tok.str, @intCast(extends_tok.offset));
        // Skip type annotations on interface (e.g., extends @TypeAnno Runnable)
        while (p.matchToken(.at)) {
            parseAnnotation(p);
        }
        parseQualifiedNameWithGenerics(p);
        while (p.consumeToken(.comma).type != .none) {
            // Skip type annotations on additional interfaces
            while (p.matchToken(.at)) {
                parseAnnotation(p);
            }
            parseQualifiedNameWithGenerics(p);
        }
        p.closeParent(extends_node, p.last());
    }

    // Optional: permits clause (sealed interfaces, Java 17+)
    if (isPermitsKeyword(p)) {
        const permits_tok = p.peek();
        p.advance();
        const permits_node = p.openParent(.Permits, permits_tok.str, @intCast(permits_tok.offset));
        parseQualifiedNameWithGenerics(p);
        while (p.consumeToken(.comma).type != .none) {
            parseQualifiedNameWithGenerics(p);
        }
        p.closeParent(permits_node, p.last());
    }

    parseClassBody(p);
    p.closeParent(iface_node, p.last());
}

/// JLS §9.6 - Annotation Interface Declarations
/// AnnotationInterfaceDeclaration: {InterfaceModifier} @ interface TypeIdentifier
///                                 AnnotationInterfaceBody
fn parseAnnotationDeclaration(p: *Parser, mods: Modifiers) void {
    p.expectToken(.at_interface_keyword);

    const name_tok = p.consumeToken(.identifier);
    if (name_tok.type == .none) return;
    const tag = mods.getAnnotationTag();
    const annot_node = p.openParent(tag, name_tok.str, @intCast(name_tok.offset));

    p.expectToken(.lcurly);

    // Parse annotation elements
    while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
        const before = p.peek();

        // Skip annotations on elements
        while (p.matchToken(.at)) {
            parseAnnotation(p);
        }

        // Check for nested types BEFORE consuming modifiers
        // (parseClassMember handles its own annotations and modifiers)
        if (p.matchToken(.class_keyword) or p.matchToken(.interface_keyword) or
            p.matchToken(.enum_keyword) or p.matchToken(.at_interface_keyword))
        {
            parseClassMember(p);
            continue;
        }

        // For annotation elements, consume and discard modifiers
        // (annotation elements are implicitly public abstract)
        _ = collectModifiers(p);

        // Check for nested types that might appear after modifiers
        if (p.matchToken(.class_keyword) or p.matchToken(.interface_keyword) or
            p.matchToken(.enum_keyword) or p.matchToken(.at_interface_keyword))
        {
            // Modifiers already consumed - this is a bug in source code,
            // but we still need to parse the nested type
            parseClassMember(p);
            continue;
        }

        // Parse type
        if (!p.peek().isTypeOrIdentifier()) {
            // No type found - create error node and advance
            if (p.peek().type == before.type and p.peek().offset == before.offset) {
                p.reportError(.unexpected_token, .none);
                _ = p.addErrorNode();
                p.advance();
            }
            continue;
        }
        _ = parseType(p);

        // Parse element name
        const elem_name = p.consumeToken(.identifier);
        if (elem_name.type == .none) {
            // No identifier found - create error node and advance
            if (p.peek().type == before.type and p.peek().offset == before.offset) {
                p.reportError(.missing_identifier, .identifier);
                _ = p.addErrorNode();
                p.advance();
            }
            continue;
        }

        // Check for () which indicates an annotation element
        if (p.matchToken(.lparen)) {
            const elem_node = p.openParent(.AnnotationElement, elem_name.str, @intCast(elem_name.offset));
            p.advance(); // consume (
            // Skip any content inside parentheses (malformed code may have parameters)
            while (!p.matchToken(.rparen) and p.peek().type != .eof) {
                p.advance();
            }
            p.expectToken(.rparen);

            // Optional default value
            if (p.consumeToken(.default_keyword).type != .none) {
                parseAnnotationValue(p);
            }

            p.expectToken(.semicolon);
            p.closeParent(elem_node, p.last());
        } else {
            // It's a constant field
            p.addSibling(.LocalVariableDeclaration, elem_name.str, @intCast(elem_name.offset));
            if (p.matchToken(.equal)) {
                parseExpression(p);
            }
            p.expectToken(.semicolon);
        }

        // Progress detection
        if (p.peek().type == before.type and p.peek().offset == before.offset) {
            p.reportError(.unexpected_token, .none);
            _ = p.addErrorNode();
            p.advance();
        }
    }

    p.expectToken(.rcurly);
    p.closeParent(annot_node, p.last());
}

/// JLS §8.9 - Enum Classes
/// EnumDeclaration: {ClassModifier} enum TypeIdentifier [ClassImplements] EnumBody
fn parseEnumDeclaration(p: *Parser, mods: Modifiers) void {
    p.expectToken(.enum_keyword);

    const name_tok = p.consumeToken(.identifier);
    if (name_tok.type == .none) return;
    const tag = mods.getEnumTag();
    const enum_node = p.openParent(tag, name_tok.str, @intCast(name_tok.offset));

    // Optional: implements clause
    const implements_tok = p.consumeToken(.implements_keyword);
    if (implements_tok.type != .none) {
        const implements_node = p.openParent(.Implements, implements_tok.str, @intCast(implements_tok.offset));
        parseQualifiedNameWithGenerics(p);
        while (p.consumeToken(.comma).type != .none) {
            parseQualifiedNameWithGenerics(p);
        }
        p.closeParent(implements_node, p.last());
    }

    p.expectToken(.lcurly);

    // Parse enum constants (comma-separated, may have annotations, arguments, and bodies)
    while (p.matchToken(.identifier) or p.matchToken(.at)) {
        // Parse annotations on enum constant
        while (p.matchToken(.at)) {
            parseAnnotation(p);
        }

        if (!p.matchToken(.identifier)) break;

        const const_tok = p.consumeToken(.identifier);
        const enum_const_node = p.openParent(.EnumConstant, const_tok.str, @intCast(const_tok.offset));

        // Optional constructor arguments: RED(255, 0, 0)
        if (p.matchToken(.lparen)) {
            parseArgumentList(p);
        }

        // Optional anonymous class body: RED { @Override void method() {} }
        if (p.matchToken(.lcurly)) {
            const anon_node = p.openParent(.AnonymousClass, StringHandle.empty, @intCast(p.peek().offset));
            p.advance(); // consume {
            while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
                const before_anon = p.peek();
                parseClassMember(p);
                if (p.peek().type == before_anon.type and p.peek().offset == before_anon.offset) {
                    p.reportError(.unexpected_token, .none);
                    _ = p.addErrorNode();
                    p.advance();
                }
            }
            p.expectToken(.rcurly);
            p.closeParent(anon_node, p.last());
        }

        p.closeParent(enum_const_node, p.last());

        if (p.consumeToken(.comma).type == .none) break;
    }

    // Optional semicolon followed by class body members
    if (p.consumeToken(.semicolon).type != .none) {
        while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
            const before_member = p.peek();
            parseClassMember(p);
            if (p.peek().type == before_member.type and p.peek().offset == before_member.offset) {
                p.reportError(.unexpected_token, .none);
                _ = p.addErrorNode();
                p.advance();
            }
        }
    }
    p.expectToken(.rcurly);

    p.closeParent(enum_node, p.last());
}

/// JLS §8.10 - Record Classes
/// RecordDeclaration: {ClassModifier} record TypeIdentifier [TypeParameters]
///                    RecordHeader [ClassImplements] RecordBody
fn parseRecordDeclaration(p: *Parser, mods: Modifiers) void {
    // Consume contextual keyword "record"
    _ = p.consumeToken(.identifier);

    const name_tok = p.consumeToken(.identifier);
    if (name_tok.type == .none) return;
    const tag = mods.getRecordTag();
    const record_node = p.openParent(tag, name_tok.str, @intCast(name_tok.offset));

    // Optional: generic type parameters
    if (p.matchToken(.lessthan)) {
        skipTypeParameters(p);
    }

    // Record components: (Type1 name1, Type2 name2)
    p.expectToken(.lparen);
    while (!p.matchToken(.rparen) and p.peek().type != .eof) {
        // Skip annotations on parameters
        while (p.matchToken(.at)) {
            parseAnnotation(p);
        }

        const component_tok = p.peek();
        const component_node = p.openParent(.RecordComponent, .empty, @intCast(component_tok.offset));

        _ = parseType(p);

        // Handle varargs: Type... name
        if (isVarargs(p)) {
            consumeVarargs(p);
        }

        // var is valid as a parameter name
        if (p.peek().type == .identifier or p.peek().type == .var_keyword) {
            const id_tok = p.peek();
            p.advance();
            p.addSibling(.Identifier, id_tok.str, @intCast(id_tok.offset));
        }

        p.closeParent(component_node, p.last());

        if (p.consumeToken(.comma).type == .none) break;
    }
    p.expectToken(.rparen);

    // Optional: implements clause
    const rec_implements_tok = p.consumeToken(.implements_keyword);
    if (rec_implements_tok.type != .none) {
        const implements_node = p.openParent(.Implements, rec_implements_tok.str, @intCast(rec_implements_tok.offset));
        parseQualifiedNameWithGenerics(p);
        while (p.consumeToken(.comma).type != .none) {
            parseQualifiedNameWithGenerics(p);
        }
        p.closeParent(implements_node, p.last());
    }

    // Record body
    parseClassBody(p);
    p.closeParent(record_node, p.last());
}

const Modifiers = packed struct {
    is_public: bool = false,
    is_private: bool = false,
    is_protected: bool = false,
    is_static: bool = false,
    is_final: bool = false,
    is_abstract: bool = false,
    is_synchronized: bool = false,
    is_volatile: bool = false,
    is_transient: bool = false,
    is_strictfp: bool = false,
    is_native: bool = false,
    is_default: bool = false,
    is_sealed: bool = false,
    is_non_sealed: bool = false,

    const Visibility = enum(u2) { default = 0, public = 1, private = 2, protected = 3 };

    fn getVisibility(self: Modifiers) Visibility {
        if (self.is_public) return .public;
        if (self.is_private) return .private;
        if (self.is_protected) return .protected;
        return .default;
    }

    // Tag lookup tables: [visibility][modifier_variant]
    // Class/Interface: [visibility][is_abstract]
    const class_tags = [4][2]Ast.Tag{
        .{ .DefaultClassDecl, .DefaultAbstractClassDecl },
        .{ .PublicClassDecl, .PublicAbstractClassDecl },
        .{ .PrivateClassDecl, .PrivateAbstractClassDecl },
        .{ .ProtectedClassDecl, .ProtectedAbstractClassDecl },
    };

    const interface_tags = [4][2]Ast.Tag{
        .{ .DefaultInterfaceDecl, .DefaultAbstractInterfaceDecl },
        .{ .PublicInterfaceDecl, .PublicAbstractInterfaceDecl },
        .{ .PrivateInterfaceDecl, .PrivateAbstractInterfaceDecl },
        .{ .ProtectedInterfaceDecl, .ProtectedAbstractInterfaceDecl },
    };

    // Enum/Annotation/Record: [visibility] (no abstract variant)
    const enum_tags = [4]Ast.Tag{ .DefaultEnumDecl, .PublicEnumDecl, .PrivateEnumDecl, .ProtectedEnumDecl };
    const annotation_tags = [4]Ast.Tag{ .DefaultAnnotationDecl, .PublicAnnotationDecl, .PrivateAnnotationDecl, .ProtectedAnnotationDecl };
    const record_tags = [4]Ast.Tag{ .DefaultRecordDecl, .PublicRecordDecl, .PrivateRecordDecl, .ProtectedRecordDecl };

    // Method/Field: [visibility][variant] where variant is 0=normal, 1=static, 2=abstract
    const method_tags = [4][3]Ast.Tag{
        .{ .DefaultMethodDecl, .DefaultStaticMethodDecl, .DefaultAbstractMethodDecl },
        .{ .PublicMethodDecl, .PublicStaticMethodDecl, .PublicAbstractMethodDecl },
        .{ .PrivateMethodDecl, .PrivateStaticMethodDecl, .PrivateAbstractMethodDecl },
        .{ .ProtectedMethodDecl, .ProtectedStaticMethodDecl, .ProtectedAbstractMethodDecl },
    };

    const field_tags = [4][3]Ast.Tag{
        .{ .DefaultFieldDecl, .DefaultStaticFieldDecl, .DefaultAbstractFieldDecl },
        .{ .PublicFieldDecl, .PublicStaticFieldDecl, .PublicAbstractFieldDecl },
        .{ .PrivateFieldDecl, .PrivateStaticFieldDecl, .PrivateAbstractFieldDecl },
        .{ .ProtectedFieldDecl, .ProtectedStaticFieldDecl, .ProtectedAbstractFieldDecl },
    };

    fn getClassTag(self: Modifiers) Ast.Tag {
        return class_tags[@intFromEnum(self.getVisibility())][@intFromBool(self.is_abstract)];
    }

    fn getInterfaceTag(self: Modifiers) Ast.Tag {
        return interface_tags[@intFromEnum(self.getVisibility())][@intFromBool(self.is_abstract)];
    }

    fn getEnumTag(self: Modifiers) Ast.Tag {
        return enum_tags[@intFromEnum(self.getVisibility())];
    }

    fn getAnnotationTag(self: Modifiers) Ast.Tag {
        return annotation_tags[@intFromEnum(self.getVisibility())];
    }

    fn getRecordTag(self: Modifiers) Ast.Tag {
        return record_tags[@intFromEnum(self.getVisibility())];
    }

    fn getMethodTag(self: Modifiers) Ast.Tag {
        // Special case: Java interface default methods
        if (self.is_default) {
            return if (self.is_public) .PublicInterfaceDefaultMethodDecl else .InterfaceDefaultMethodDecl;
        }
        const variant: usize = if (self.is_static) 1 else if (self.is_abstract) 2 else 0;
        return method_tags[@intFromEnum(self.getVisibility())][variant];
    }

    fn getFieldTag(self: Modifiers) Ast.Tag {
        const variant: usize = if (self.is_static) 1 else if (self.is_abstract) 2 else 0;
        return field_tags[@intFromEnum(self.getVisibility())][variant];
    }
};

fn collectModifiers(p: *Parser) Modifiers {
    var mods: Modifiers = .{};
    while (true) {
        const token = p.peek();
        switch (token.type) {
            .public_keyword => mods.is_public = true,
            .private_keyword => mods.is_private = true,
            .protected_keyword => mods.is_protected = true,
            .static_keyword => mods.is_static = true,
            .final_keyword => mods.is_final = true,
            .abstract_keyword => mods.is_abstract = true,
            .synchronized_keyword => {
                // Don't consume synchronized if followed by ( - that's a synchronized statement
                if (p.peekRight(1).type == .lparen) break;
                mods.is_synchronized = true;
            },
            .volatile_keyword => mods.is_volatile = true,
            .transient_keyword => mods.is_transient = true,
            .strictfp_keyword => mods.is_strictfp = true,
            .native_keyword => mods.is_native = true,
            .default_keyword => {
                // Don't consume default if followed by : - that's a switch default case
                if (p.peekRight(1).type == .colon) break;
                mods.is_default = true;
            },
            .sealed_keyword => {
                // Don't consume sealed if followed by ( - that's a method named "sealed"
                if (p.peekRight(1).type == .lparen) break;
                mods.is_sealed = true;
            },
            .identifier => {
                // Check for non-sealed (hyphenated keyword): non-sealed
                const name = p.strings.toSlice(token.str);
                if (std.mem.eql(u8, name, "non") and
                    p.peekRight(1).type == .minus and
                    p.peekRight(2).type == .sealed_keyword)
                {
                    mods.is_non_sealed = true;
                    p.advance(); // consume "non"
                    p.advance(); // consume "-"
                    // sealed_keyword will be consumed by the loop's p.advance()
                } else {
                    break;
                }
            },
            else => break,
        }
        p.advance();
    }
    return mods;
}

/// Skip over generic type parameters like <T extends Foo, U super Bar>
fn skipTypeParameters(p: *Parser) void {
    if (!p.matchToken(.lessthan)) return;
    p.advance(); // consume <
    parseGenericContents(p, .skip);
}

/// Check if current token is a primitive type keyword or `var`.
/// Note: `var` is a reserved type name (Java 10+) for type inference, not a true
/// primitive type. It's valid only in local variable declarations, for-loop inits,
/// try-with-resources, and lambda parameters (Java 11+). Invalid uses (e.g., in
/// method return types or `new` expressions) should be caught by semantic analysis.
fn isTypeKeyword(p: *Parser) bool {
    const tok = p.peek();
    return switch (tok.type) {
        .void_keyword,
        .int_keyword,
        .long_keyword,
        .float_keyword,
        .double_keyword,
        .boolean_keyword,
        .byte_keyword,
        .char_keyword,
        .short_keyword,
        .var_keyword,
        => true,
        else => false,
    };
}

fn parseQualifiedName(p: *Parser) void {
    const first = p.consumeToken(.identifier);
    if (first.type == .none) return;
    p.addSibling(.Identifier, first.str, @intCast(first.offset));

    while (p.matchToken(.dot)) {
        p.advance();
        const ident = p.consumeToken(.identifier);
        if (ident.type != .none) {
            p.addSibling(.Identifier, ident.str, @intCast(ident.offset));
        } else {
            const star = p.consumeToken(.star);
            if (star.type != .none) {
                p.addSibling(.Identifier, star.str, @intCast(star.offset));
                break;
            } else {
                break;
            }
        }
    }
}

/// Parse qualified name with optional generic type parameters
/// Example: java.util.HashMap<String, Integer>
fn parseQualifiedNameWithGenerics(p: *Parser) void {
    const first = p.consumeToken(.identifier);
    if (first.type == .none) return;
    p.addSibling(.Identifier, first.str, @intCast(first.offset));
    var last_offset: u32 = @intCast(first.offset);

    while (p.matchToken(.dot)) {
        p.advance();
        // Skip type annotations between dot and identifier (e.g., java.util. @Anno Comparator)
        while (p.matchToken(.at)) {
            parseAnnotation(p);
        }
        const ident = p.consumeToken(.identifier);
        if (ident.type != .none) {
            p.addSibling(.Identifier, ident.str, @intCast(ident.offset));
            last_offset = @intCast(ident.offset);
        } else {
            const star = p.consumeToken(.star);
            if (star.type != .none) {
                p.addSibling(.Identifier, star.str, @intCast(star.offset));
                break;
            } else {
                break;
            }
        }
    }

    // Check for generic type parameters <...>
    if (p.matchToken(.lessthan)) {
        // We need to convert the last Identifier to a GenericType
        const last_node_idx = @intFromEnum(p.ast.last());
        const last_tag = p.ast.nodes.items(.tag)[last_node_idx];

        if (last_tag == .Identifier) {
            // Change last Identifier to be the parent of a GenericType
            p.ast.nodes.items(.tag)[last_node_idx] = .GenericType;
            const generic_parent = @as(NodeIndex, @enumFromInt(last_node_idx));

            p.advance();
            parseGenericContents(p, .emit_types);
            p.closeParent(generic_parent, p.last());
        }
    }
}

// ============================================================================
// Expressions (JLS §15)
// ============================================================================
// NOTE: This parser produces a flat AST where binary operators are siblings
// rather than forming a tree. Operator precedence must be resolved downstream
// by consumers of the AST, not during parsing.

/// JLS §15.1 - Evaluation, Denotation, and Result
/// Expression: AssignmentExpression | LambdaExpression
/// This is the main entry point for expression parsing.
pub fn parseExpression(p: *Parser) void {
    // Parse primary with optional prefix operators
    parseUnaryExpr(p);

    // Parse postfix ops and selectors (method calls, field access, array access, ++/--)
    parsePostfixExpr(p);

    // Parse binary operators in a loop (flat AST - operators are siblings)
    while (isBinaryOperator(p.peek().type)) {
        const op_tok = p.peek();
        p.addSibling(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        p.advance();

        // Check for EOF after operator - incomplete expression
        if (p.peek().type == .eof) {
            p.reportError(.invalid_expression, .none);
            _ = p.addErrorNode();
            return;
        }

        // Parse the right operand
        parseUnaryExpr(p);
        parsePostfixExpr(p);
    }

    // Handle assignment operators
    if (p.peek().isAssignment()) {
        const assign_tok = p.peek();
        p.addSibling(.Assignment, assign_tok.str, @intCast(assign_tok.offset));
        p.advance();

        // Check for EOF after assignment - incomplete expression
        if (p.peek().type == .eof) {
            p.reportError(.invalid_expression, .none);
            _ = p.addErrorNode();
            return;
        }

        // Check if RHS is an array initializer
        const initializer_token = p.choiceT(.lcurly);
        if (initializer_token.type != .none) {
            const init_node = p.openParent(.ArrayInitializer, StringHandle.empty, @intCast(initializer_token.offset));
            parseArrayInitializer(p);
            p.expectToken(.rcurly);
            p.closeParent(init_node, p.last());
        } else {
            parseExpression(p);
        }
    }

    // Handle ternary: condition ? trueExpr : falseExpr
    if (p.matchToken(.question)) {
        p.addSibling(.TernaryOp, p.peek().str, @intCast(p.peek().offset));
        p.advance();

        // Check for EOF after ?
        if (p.peek().type == .eof) {
            p.reportError(.invalid_expression, .none);
            _ = p.addErrorNode();
            return;
        }

        parseExpression(p); // true branch
        p.expectToken(.colon);

        // Check for EOF after :
        if (p.peek().type == .eof) {
            p.reportError(.invalid_expression, .none);
            _ = p.addErrorNode();
            return;
        }

        parseExpression(p); // false branch
    }

    // Handle instanceof (including pattern matching: x instanceof String s)
    if (p.matchToken(.instanceof_keyword)) {
        const instanceof_tok = p.peek();
        const instanceof_node = p.openParent(.InstanceofExpression, instanceof_tok.str, @intCast(instanceof_tok.offset));
        p.advance();

        // Check for EOF after instanceof
        if (p.peek().type == .eof) {
            p.reportError(.invalid_expression, .none);
            _ = p.addErrorNode();
            p.closeParent(instanceof_node, p.last());
            return;
        }

        _ = parseType(p);
        // Java 16+ pattern matching: optional binding variable after type
        _ = p.consumeToken(.identifier);
        p.closeParent(instanceof_node, p.last());
    }
}

/// Parse unary expressions (prefix operators)
fn parseUnaryExpr(p: *Parser) void {
    const tok = p.peek();

    switch (tok.type) {
        // Prefix operators: ++, --, !, ~, +, -
        .plusplus, .minusminus, .bang, .tilde => {
            p.addSibling(.UnaryOp, tok.str, @intCast(tok.offset));
            p.advance();
            parseUnaryExpr(p);
        },
        .plus, .minus => {
            // Check if this could be a unary + or - (before a number or identifier)
            p.addSibling(.UnaryOp, tok.str, @intCast(tok.offset));
            p.advance();
            parseUnaryExpr(p);
        },
        .lparen => {
            // Could be lambda, cast (Type)expr, or parenthesized expression
            // Check in order: lambda, cast, parenthesized
            if (Lookahead.isLambda(p)) {
                parseLambdaExpression(p);
            } else if (Lookahead.isCast(p)) {
                // Cast expression - get the type name for the CastExpression node
                p.advance(); // consume (
                // Get the type name for the cast expression text
                // Skip leading annotations: (@Anno Type)
                var offset: usize = 0;
                offset = Lookahead.skipAnnotationsLookahead(p, offset);
                const type_tok = p.peekRight(offset);
                var type_name = type_tok.str;
                // For primitive types, the type keyword itself is the name
                // For reference types, we need to find the final identifier
                while (offset < MAX_CAST_LOOKAHEAD) {
                    const next = p.peekRight(offset);
                    if (next.type == .identifier) {
                        type_name = next.str;
                        offset += 1;
                    } else if (next.type == .dot) {
                        offset += 1;
                    } else {
                        break;
                    }
                }
                const cast_node = p.openParent(.CastExpression, type_name, @intCast(tok.offset));
                // Skip the type (don't add to AST)
                while (p.peek().type != .rparen and p.peek().type != .eof) {
                    p.advance();
                }
                p.expectToken(.rparen);
                parseUnaryExpr(p);
                p.closeParent(cast_node, p.last());
            } else {
                // Parenthesized expression
                p.advance();
                parseExpression(p);
                p.expectToken(.rparen);
            }
        },
        else => parsePrimaryExpr(p),
    }
}

/// Parse lambda parameter list: () or (x) or (x, y) or (int x, String y)
fn parseLambdaParameterList(p: *Parser) void {
    p.expectToken(.lparen);

    while (!p.matchToken(.rparen) and p.peek().type != .eof) {
        const param_tok = p.peek();
        const param_node = p.openParent(.Parameter, .empty, @intCast(param_tok.offset));

        // Handle optional 'final' modifier on lambda parameter
        _ = p.consumeToken(.final_keyword);

        // Check if this is a typed parameter (type identifier) or untyped (just identifier)
        // Typed: int x, String y, List<T> z, Object[] arr, Foo.Bar x
        // Untyped: x, y
        const next_type = p.peekRight(1).type;
        if (p.matchToken(.identifier) and (next_type == .identifier or next_type == .lessthan or next_type == .lbracket or next_type == .dot)) {
            // This is typed: first identifier is type (possibly generic or array), then name
            // e.g. String x, List<T> y, Object[] arr
            _ = parseType(p);
            const name_tok = p.consumeToken(.identifier);
            if (name_tok.type != .none) {
                p.addSibling(.Identifier, name_tok.str, @intCast(name_tok.offset));
            }
        } else if (isTypeKeyword(p)) {
            // Primitive type followed by identifier
            _ = parseType(p);
            const name_tok = p.consumeToken(.identifier);
            if (name_tok.type != .none) {
                p.addSibling(.Identifier, name_tok.str, @intCast(name_tok.offset));
            }
        } else {
            const name_tok = p.consumeToken(.identifier);
            if (name_tok.type != .none) {
                // Just an identifier (untyped parameter)
                p.addSibling(.Identifier, name_tok.str, @intCast(name_tok.offset));
            }
        }

        p.closeParent(param_node, p.last());

        if (p.consumeToken(.comma).type == .none) break;
    }

    p.expectToken(.rparen);
}

/// Parse lambda expression: x -> expr, (x) -> expr, (x, y) -> expr, () -> expr
fn parseLambdaExpression(p: *Parser) void {
    const start_tok = p.peek();
    const lambda_node = p.openParent(.LambdaExpression, .empty, @intCast(start_tok.offset));

    // Parse parameters: simple identifier or parenthesized list
    if (p.matchToken(.identifier) and p.peekRight(1).type == .arrow) {
        // Simple: x -> expr
        const param_tok = p.consumeToken(.identifier);
        const param_node = p.openParent(.Parameter, .empty, @intCast(param_tok.offset));
        p.addSibling(.Identifier, param_tok.str, @intCast(param_tok.offset));
        p.closeParent(param_node, p.last());
    } else if (p.matchToken(.lparen)) {
        parseLambdaParameterList(p);
    }

    p.expectToken(.arrow);

    // Parse body: block or expression
    if (p.matchToken(.lcurly)) {
        parseBlock(p);
    } else {
        parseExpression(p);
    }

    p.closeParent(lambda_node, p.last());
}

/// Parse primary expressions (literals, identifiers, this, super, new, parenthesized)
fn parsePrimaryExpr(p: *Parser) void {
    const tok = p.peek();
    if (tok.type == .eof) return;

    switch (tok.type) {
        // Literals
        .number, .number_long, .number_double, .number_float => {
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
            p.advance();
        },
        .string_literal, .char_literal => {
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
            p.advance();
        },
        .bool_literal_true, .bool_literal_false, .null_literal => {
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
            p.advance();
        },
        // Identifier - could be lambda, variable, or start of method call
        // var_keyword is included because 'var' can be used as an identifier in expressions
        .identifier, .var_keyword => {
            // Check if this is a simple lambda: identifier ->
            if (p.peekRight(1).type == .arrow) {
                parseLambdaExpression(p);
            } else if (p.peekRight(1).type == .lparen) {
                // Method call: identifier(
                const call_node = p.openParent(.MethodCall, tok.str, @intCast(tok.offset));
                p.advance(); // consume identifier
                parseArgumentList(p);
                p.closeParent(call_node, p.last());
            } else {
                p.addSibling(.Identifier, tok.str, @intCast(tok.offset));
                p.advance();
            }
        },
        // this/super
        .this_keyword => {
            // Check for this() constructor call
            if (p.peekRight(1).type == .lparen) {
                const this_node = p.openParent(.ThisExpression, tok.str, @intCast(tok.offset));
                p.advance(); // consume 'this'
                p.advance(); // consume '('
                // Parse arguments
                if (!p.matchToken(.rparen)) {
                    parseExpression(p);
                    while (p.choice(.comma)) {
                        parseExpression(p);
                    }
                }
                p.expectToken(.rparen);
                p.closeParent(this_node, p.last());
            } else {
                p.addSibling(.ThisExpression, tok.str, @intCast(tok.offset));
                p.advance();
            }
        },
        .super_keyword => {
            // Check for super() constructor call
            if (p.peekRight(1).type == .lparen) {
                const super_node = p.openParent(.SuperExpression, tok.str, @intCast(tok.offset));
                p.advance(); // consume 'super'
                p.advance(); // consume '('
                // Parse arguments
                if (!p.matchToken(.rparen)) {
                    parseExpression(p);
                    while (p.choice(.comma)) {
                        parseExpression(p);
                    }
                }
                p.expectToken(.rparen);
                p.closeParent(super_node, p.last());
            } else {
                p.addSibling(.SuperExpression, tok.str, @intCast(tok.offset));
                p.advance();
            }
        },
        // new expression
        .new_keyword => parseNewExpr(p),
        // switch expression (Java 12+)
        .switch_keyword => parseSwitchStatement(p),
        // Parenthesized expression (should be handled in parseUnaryExpr for casts)
        .lparen => {
            p.advance();
            parseExpression(p);
            p.expectToken(.rparen);
        },
        // Primitive type for class literals: int.class, int[].class
        .int_keyword, .long_keyword, .float_keyword, .double_keyword, .boolean_keyword, .byte_keyword, .char_keyword, .short_keyword, .void_keyword => {
            p.addSibling(.Type, tok.str, @intCast(tok.offset));
            p.advance();
            // Handle array dimensions: int[]
            while (p.matchToken(.lbracket)) {
                p.advance();
                p.expectToken(.rbracket);
            }
        },
        else => {},
    }
}

/// Parse postfix expressions (method calls, field access, array access, ++/--)
fn parsePostfixExpr(p: *Parser) void {
    while (true) {
        const tok = p.peek();
        switch (tok.type) {
            // Postfix increment/decrement
            .plusplus, .minusminus => {
                p.addSibling(.UnaryOp, tok.str, @intCast(tok.offset));
                p.advance();
            },
            // Method call or field access
            .dot => {
                p.advance();

                // Handle explicit generic type parameters: .<TypeArgs>method()
                // e.g., Comparator.<String>comparing(...)
                if (p.matchToken(.lessthan)) {
                    skipTypeParameters(p);
                }

                const id_tok = p.consumeToken(.identifier);
                if (id_tok.type == .none) {
                    // Could be .class, .this, .new, or similar keywords
                    if (p.matchToken(.class_keyword)) {
                        const class_tok = p.peek();
                        p.addSibling(.Identifier, class_tok.str, @intCast(class_tok.offset));
                        p.advance();
                    } else if (p.matchToken(.this_keyword)) {
                        // Qualified this: OuterClass.this
                        const this_tok = p.peek();
                        p.addSibling(.ThisExpression, this_tok.str, @intCast(this_tok.offset));
                        p.advance();
                    } else if (p.matchToken(.new_keyword)) {
                        // Qualified new: outer.new Inner()
                        parseNewExpr(p);
                    }
                    continue;
                }

                if (p.matchToken(.lparen)) {
                    // Method call
                    const call_node = p.openParent(.MethodCall, id_tok.str, @intCast(id_tok.offset));
                    parseArgumentList(p);
                    p.closeParent(call_node, p.last());
                } else {
                    // Field access - just add identifier (flat AST)
                    p.addSibling(.FieldAccess, id_tok.str, @intCast(id_tok.offset));
                }
            },
            // Array access or array type for method references
            .lbracket => {
                // Check if this is empty brackets [] for array type (method references like Type[]::new)
                // vs array access with expression inside [expr]
                if (p.peekRight(1).type == .rbracket) {
                    // Empty brackets - this is array type syntax for method references
                    // Skip all consecutive [] pairs
                    while (p.matchToken(.lbracket) and p.peekRight(1).type == .rbracket) {
                        p.advance(); // consume [
                        p.advance(); // consume ]
                    }
                    // Continue to potentially handle :: after the brackets
                } else {
                    // Array access with expression inside
                    const bracket_tok = p.peek();
                    p.advance();
                    const array_node = p.openParent(.ArrayAccess, bracket_tok.str, @intCast(bracket_tok.offset));
                    parseExpression(p);
                    p.expectToken(.rbracket);
                    p.closeParent(array_node, p.last());
                }
            },
            // Method reference (::)
            .doublecolon => {
                p.advance();
                const ref_tok = p.peek();
                if (p.matchToken(.identifier) or p.matchToken(.new_keyword)) {
                    p.addSibling(.MethodReference, ref_tok.str, @intCast(ref_tok.offset));
                    p.advance();
                }
            },
            // Generic type parameters for method references (Type<T>::method)
            .lessthan => {
                // Check if this looks like generic type parameters followed by :: or []
                // Look ahead to find matching > and check what follows
                if (Lookahead.isGenericTypeInMethodRef(p)) {
                    // Skip the generic parameters
                    skipTypeParameters(p);
                    // Continue loop to handle [] or :: that follows
                } else {
                    break; // This is a comparison operator, not generics
                }
            },
            else => break,
        }
    }
}

/// Parse new expressions: new Type(args), new Type[size], new Type[] {...}
fn parseNewExpr(p: *Parser) void {
    const new_tok = p.consumeToken(.new_keyword);
    if (new_tok.type == .none) return;
    const new_node = p.openParent(.NewExpression, new_tok.str, @intCast(new_tok.offset));

    // Check what follows type: ( for constructor, [ for array
    const is_array_creation = Lookahead.isArrayCreation(p);

    if (is_array_creation) {
        // Array creation: new Type[size] or new Type[] {...}
        // Parse type and emit as ArrayType
        parseTypeAsArrayType(p);

        // Skip annotations on first dimension: new Object @Anno [...]
        while (p.matchToken(.at)) {
            parseAnnotation(p);
        }

        // Now handle the array dimensions (already past the type)
        if (p.matchToken(.lbracket)) {
            p.advance(); // consume [

            if (p.matchToken(.rbracket)) {
                // new Type[] {...} - array with initializer
                p.advance(); // consume ]

                // Handle multi-dimensional: new Type[][] or new Type @Anno [] @Anno []
                while (true) {
                    // Skip annotations before additional dimension brackets
                    while (p.matchToken(.at)) {
                        parseAnnotation(p);
                    }
                    if (!p.matchToken(.lbracket)) break;
                    p.advance();
                    p.expectToken(.rbracket);
                }

                // Expect array initializer
                if (p.matchToken(.lcurly)) {
                    p.advance();
                    const init_node = p.openParent(.ArrayInitializer, StringHandle.empty, @intCast(p.peekLeft(1).offset));
                    if (!p.matchToken(.rcurly)) {
                        parseArrayElement(p);
                        while (p.choice(.comma)) {
                            if (p.matchToken(.rcurly)) break;
                            parseArrayElement(p);
                        }
                    }
                    p.expectToken(.rcurly);
                    p.closeParent(init_node, p.last());
                }
            } else {
                // new Type[size] - array with size
                parseExpression(p);
                p.expectToken(.rbracket);

                // Handle additional dimensions: new int[x][y] or new int[x] @Anno [] or new int[x] @Anno [y]
                while (true) {
                    // Skip annotations before additional dimension brackets
                    while (p.matchToken(.at)) {
                        parseAnnotation(p);
                    }
                    if (!p.matchToken(.lbracket)) break;
                    p.advance();
                    if (!p.matchToken(.rbracket)) {
                        parseExpression(p);
                    }
                    p.expectToken(.rbracket);
                }
            }
        }
    } else {
        // Constructor call: new Type(args)
        parseTypeWithoutArrayDimensions(p);

        if (p.matchToken(.lparen)) {
            parseArgumentList(p);

            // Check for anonymous class body
            if (p.matchToken(.lcurly)) {
                const anon_node = p.openParent(.AnonymousClass, StringHandle.empty, @intCast(p.peek().offset));
                p.advance(); // consume {
                while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
                    const before = p.peek();
                    parseClassMember(p);
                    if (p.peek().type == before.type and p.peek().offset == before.offset) {
                        p.reportError(.unexpected_token, .none);
                        _ = p.addErrorNode();
                        p.advance();
                    }
                }
                p.expectToken(.rcurly);
                p.closeParent(anon_node, p.last());
            }
        }
    }

    p.closeParent(new_node, p.last());
}

fn isTypeKeywordToken(tok_type: Tokenizer.TokenType) bool {
    return switch (tok_type) {
        .int_keyword, .long_keyword, .float_keyword, .double_keyword, .boolean_keyword, .byte_keyword, .char_keyword, .short_keyword => true,
        else => false,
    };
}

/// Parse type and emit it as ArrayType (for array creation expressions)
fn parseTypeAsArrayType(p: *Parser) void {
    var type_str: StringHandle = .empty;
    var type_offset: u32 = 0;

    // Skip type annotations: new @Anno Type[]
    while (p.matchToken(.at)) {
        parseAnnotation(p);
    }

    if (isTypeKeyword(p)) {
        const tok = p.peek();
        type_str = tok.str;
        type_offset = @intCast(tok.offset);
        p.advance();
    } else if (p.matchToken(.identifier)) {
        const first = p.consumeToken(.identifier);
        type_str = first.str;
        type_offset = @intCast(first.offset);

        // Handle qualified types
        while (p.matchToken(.dot)) {
            p.advance();
            if (p.matchToken(.identifier)) {
                const last = p.consumeToken(.identifier);
                type_str = last.str;
                type_offset = @intCast(last.offset);
            }
        }
    } else {
        return;
    }

    // Handle generic type parameters <...>
    if (p.matchToken(.lessthan)) {
        const generic_node = p.openParent(.GenericType, type_str, type_offset);
        p.advance();
        parseGenericContents(p, .skip);
        p.closeParent(generic_node, p.last());
        // Change to ArrayType since we're in array creation
        const last_node_idx = @intFromEnum(p.ast.last());
        p.ast.nodes.items(.tag)[last_node_idx] = .ArrayType;
    } else if (type_str != .empty) {
        p.addSibling(.ArrayType, type_str, type_offset);
    }
}

/// Check if a token type is a binary operator
fn isBinaryOperator(tok_type: Tokenizer.TokenType) bool {
    return switch (tok_type) {
        // Arithmetic
        .plus, .minus, .star, .slash, .percent => true,
        // Comparison
        .equalequal, .notequal, .lessthan, .greaterthan, .lessthanorequal, .greaterthanorequal => true,
        // Logical
        .ampersandampersand, .pipepipe => true,
        // Bitwise
        .ampersand, .pipe, .caret, .lshift, .rshift, .urshift => true,
        else => false,
    };
}
