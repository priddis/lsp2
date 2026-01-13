const std = @import("std");
const StringTable = @import("StringTable.zig");
const StringHandle = StringTable.StringHandle;
const Tokenizer = @import("Tokenizer.zig");
const Token = Tokenizer.Token;
const TokenList = Tokenizer.TokenList;
const Ast = @import("Ast.zig");
const NodeIndex = Ast.NodeIndex;
const Parser = @import("Parser.zig");

pub fn parseFile(p: *Parser) void {
    // Package declaration (optional)
    parsePackageDecl(p);

    // Import declarations (zero or more)
    while (p.matchToken(.import_keyword)) {
        parseImportDecl(p);
    }

    // Type declarations (classes, interfaces, enums)
    while (p.peek().type != .eof) {
        parseTypeDeclaration(p);
    }
}

fn parsePackageDecl(p: *Parser) void {
    if (p.consumeToken(.package_keyword)) |pkg_tok| {
        const pkg_node = p.openParent(.PackageDecl, pkg_tok.str, @intCast(pkg_tok.offset));

        parseQualifiedName(p);
        p.closeParent(pkg_node, p.last());

        p.expectToken(.semicolon);
    }
}

fn parseImportDecl(p: *Parser) void {
    if (!p.matchToken(.import_keyword)) return;

    const import_tok = p.consumeToken(.import_keyword).?;
    const import_node = p.openParent(.ImportDecl, import_tok.str, @intCast(import_tok.offset));

    // Optional static keyword (consumed but not stored separately)
    if (p.matchToken(.static_keyword)) {
        p.advance();
    }

    parseQualifiedName(p);
    p.closeParent(import_node, p.last());

    p.expectToken(.semicolon);
}

fn parseAnnotation(p: *Parser) void {
    p.expectToken(.at);
    const annotation_tok = p.consumeToken(.identifier) orelse return;
    const annotation_node = p.openParent(.Annotation, annotation_tok.str, @intCast(annotation_tok.offset));

    // Check for annotation arguments
    if (p.matchToken(.lparen)) {
        p.advance();

        if (!p.matchToken(.rparen)) {
            // Parse annotation arguments (could be values or key=value pairs)
            parseAnnotationArgument(p);

            while (p.consumeToken(.comma) != null) {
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
        .identifier => {
            p.advance();
            p.addSibling(.Identifier, tok.str, @intCast(tok.offset));
        },
        .lbracket => {
            // Array literal in annotation
            p.advance();
            while (!p.matchToken(.rbracket) and p.peek().type != .eof) {
                parseAnnotationValue(p);
                if (p.peek().type != .rbracket) {
                    _ = p.consumeToken(.comma);
                }
            }
            p.expectToken(.rbracket);
        },
        else => {},
    }
}

fn parseTypeDeclaration(p: *Parser) void {
    const mods = collectModifiers(p);

    const tok = p.peek();
    if (tok.type == .eof) return;
    switch (tok.type) {
        .class_keyword => parseClassDeclaration(p, mods),
        .interface_keyword => parseInterfaceDeclaration(p, mods),
        .enum_keyword => parseEnumDeclaration(p, mods),
        else => p.advance(),
    }
}

fn parseClassDeclaration(p: *Parser, mods: Modifiers) void {
    p.expectToken(.class_keyword);

    const name_tok = p.consumeToken(.identifier) orelse return;
    const tag = mods.getClassTag();
    const class_node = p.openParent(tag, name_tok.str, @intCast(name_tok.offset));

    // Optional: extends clause
    if (p.consumeToken(.extends_keyword)) |extends_tok| {
        const extends_node = p.openParent(.Extends, extends_tok.str, @intCast(extends_tok.offset));
        parseQualifiedNameWithGenerics(p);
        p.closeParent(extends_node, p.last());
    }

    // Optional: implements clause
    if (p.consumeToken(.implements_keyword)) |implements_tok| {
        const implements_node = p.openParent(.Implements, implements_tok.str, @intCast(implements_tok.offset));
        parseQualifiedNameWithGenerics(p);
        while (p.consumeToken(.comma) != null) {
            parseQualifiedNameWithGenerics(p);
        }
        p.closeParent(implements_node, p.last());
    }

    parseClassBody(p);
    p.closeParent(class_node, p.last());
}

fn parseClassMembers(p: *Parser) void {
    while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
        parseClassMember(p);
    }
}

fn parseStaticInitializerBlock(p: *Parser) void {
    const lcurly_tok = p.consumeToken(.lcurly) orelse return;
    const static_init_node = p.openParent(.StaticInitializerBlock, .empty, @intCast(lcurly_tok.offset));
    while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
        parseStatement(p);
    }
    p.expectToken(.rcurly);
    p.closeParent(static_init_node, p.last());
}

fn parseClassBody(p: *Parser) void {
    p.expectToken(.lcurly);
    parseClassMembers(p);
    p.expectToken(.rcurly);
}

fn parseClassMember(p: *Parser) void {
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

    // Check for nested type declarations
    const tok = p.peek();
    if (tok.type != .eof) {
        switch (tok.type) {
            .class_keyword => return parseClassDeclaration(p, mods),
            .interface_keyword => return parseInterfaceDeclaration(p, mods),
            .enum_keyword => return parseEnumDeclaration(p, mods),
            else => {},
        }
    }

    // Check if this could be a constructor (identifier followed by lparen)
    // Constructors don't have a return type, so they're just: ClassName(params) { ... }
    if (p.matchToken(.identifier) and p.matchTokenRight(.lparen, 1)) {
        // This is a constructor
        const identifier = p.consumeToken(.identifier) orelse return;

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
    parseType(p);
    const return_type_tag = p.ast.getTag(p.last());
    if (return_type_tag != .Type and return_type_tag != .ArrayType) {
        return;
    }

    // Remember the index of the type node
    const type_node_idx = p.ast.last();

    // Get the member name
    const name_tok = p.consumeToken(.identifier) orelse return;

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
        var current_field_tok = name_tok;
        loop: while (true) {
            const field_tag = mods.getFieldTag();
            const field_node = p.openParent(field_tag, current_field_tok.str, @intCast(current_field_tok.offset));

            // Optional initializer
            if (p.consumeToken(.equal)) |eq_tok| {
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
            if (p.consumeToken(.comma) != null) {
                // Parse next field name - need to re-add the type for each field
                if (p.consumeToken(.identifier)) |next_name_tok| {
                    // Re-parse the same type for the next field
                    parseType(p);
                    current_field_tok = next_name_tok;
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

    const throws_tok = p.consumeToken(.throws_keyword).?;
    const throws_node = p.openParent(.Throws, throws_tok.str, @intCast(throws_tok.offset));

    // Parse exception types separated by commas
    while (true) {
        if (p.consumeToken(.identifier)) |exc_tok| {
            p.addSibling(.Identifier, exc_tok.str, @intCast(exc_tok.offset));

            // Handle qualified exception names (e.g., java.io.IOException)
            while (p.matchToken(.dot)) {
                p.advance();
                if (p.consumeToken(.identifier)) |part| {
                    p.addSibling(.Identifier, part.str, @intCast(part.offset));
                }
            }
        }

        if (p.consumeToken(.comma) == null) {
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

        // Skip parameter modifiers (final, etc)
        while (p.matchToken(.final_keyword) or p.matchToken(.volatile_keyword)) {
            p.advance();
        }

        // Parse parameter type
        parseType(p);
        const last_tag = p.ast.getTag(p.last());
        if (last_tag != .Type and last_tag != .ArrayType) {
            break;
        }

        // Parse parameter name
        if (p.consumeToken(.identifier)) |name_tok| {
            p.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));
        }

        // Handle array dimensions
        while (p.matchToken(.lbracket)) {
            p.advance();
            p.expectToken(.rbracket);
        }

        p.closeParent(param_node, p.last());

        if (p.consumeToken(.comma) == null) break;
    }

    p.expectToken(.rparen);
}

fn parseBlock(p: *Parser) void {
    const block_tok = p.consumeToken(.lcurly) orelse return;
    const block_node = p.openParent(.Block, block_tok.str, @intCast(block_tok.offset));

    while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
        parseStatement(p);
    }

    p.expectToken(.rcurly);
    p.closeParent(block_node, p.last());
}

fn parseStatement(p: *Parser) void {
    const tok = p.peek();

    switch (tok.type) {
        .eof => return,
        .lcurly => parseBlock(p),
        .if_keyword => parseIfStatement(p),
        .for_keyword => parseForStatement(p),
        .while_keyword => parseWhileStatement(p),
        .do_keyword => parseDoWhileStatement(p),
        .switch_keyword => parseSwitchStatement(p),
        .return_keyword => {
            const ret_tok = p.consumeToken(.return_keyword).?;
            const ret_node = p.openParent(.Return, ret_tok.str, @intCast(ret_tok.offset));

            if (!p.matchToken(.semicolon)) {
                parseExpression(p);
            }
            p.expectToken(.semicolon);

            p.closeParent(ret_node, p.last());
        },
        .try_keyword => parseTryStatement(p),
        .throw_keyword => {
            const throw_tok = p.consumeToken(.throw_keyword).?;
            const throw_node = p.openParent(.Throw, throw_tok.str, @intCast(throw_tok.offset));

            parseExpression(p);
            p.expectToken(.semicolon);

            p.closeParent(throw_node, p.last());
        },
        .break_keyword => {
            const break_tok = p.consumeToken(.break_keyword).?;
            p.addSibling(.Break, break_tok.str, @intCast(break_tok.offset));
            p.expectToken(.semicolon);
        },
        .continue_keyword => {
            const cont_tok = p.consumeToken(.continue_keyword).?;
            p.addSibling(.Continue, cont_tok.str, @intCast(cont_tok.offset));
            p.expectToken(.semicolon);
        },
        .assert_keyword => {
            const assert_tok = p.consumeToken(.assert_keyword).?;
            const assert_node = p.openParent(.Assert, assert_tok.str, @intCast(assert_tok.offset));

            parseExpression(p);
            p.expectToken(.semicolon);

            p.closeParent(assert_node, p.last());
        },
        .synchronized_keyword => parseSynchronizedStatement(p),
        .semicolon => return,
        else => parseAssignment(p), //Local variable
    }
}

fn parseIfStatement(p: *Parser) void {
    const if_tok = p.consumeToken(.if_keyword).?;
    const if_node = p.openParent(.If, if_tok.str, @intCast(if_tok.offset));

    p.expectToken(.lparen);
    parseExpression(p);
    p.expectToken(.rparen);

    parseStatement(p);

    if (p.consumeToken(.else_keyword) != null) {
        parseStatement(p);
    }

    p.closeParent(if_node, p.last());
}

fn isEnhancedForLoop(p: *Parser) bool {
    // Look ahead to detect enhanced for by searching for a colon at paren depth 0
    // Limited to 30 tokens ahead to avoid fuel exhaustion
    var offset: usize = 0;
    var paren_depth: u32 = 0;
    while (offset < 30) {
        const tok = p.peekRight(offset);
        if (tok.type == .eof) break;

        if (tok.type == .lparen) {
            paren_depth += 1;
        } else if (tok.type == .rparen) {
            if (paren_depth == 0) break; // End of for parameter list
            paren_depth -= 1;
        } else if (tok.type == .colon and paren_depth == 0) {
            return true; // Found colon at depth 0, this is enhanced for
        } else if (tok.type == .semicolon and paren_depth == 0) {
            return false; // Found semicolon at depth 0, this is traditional for
        }

        offset += 1;
    }

    return false; // Default to traditional for
}

fn parseForStatement(p: *Parser) void {
    const for_tok = p.consumeToken(.for_keyword).?;
    p.expectToken(.lparen);

    // Check if this is a traditional for or enhanced for (for-each)
    // Enhanced for has: Type Identifier : Expression
    // Traditional for has: (init); (cond); (update)

    const is_enhanced_for = isEnhancedForLoop(p);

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
    parseType(p);

    // Parse variable name
    const name_tok = p.consumeToken(.identifier) orelse return;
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
        const next_tok = p.peekRight(1);
        // Check: type identifier, or type [] identifier, or type [] [] identifier, etc.
        if (next_tok.type == .lbracket) {
            // Look further ahead for an identifier after the brackets
            var lookahead: usize = 1;
            while (lookahead < 10 and p.peekRight(lookahead).type == .lbracket) {
                lookahead += 2; // skip [ and ]
                if (p.peekRight(lookahead).type != .rbracket) break;
                lookahead += 1;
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
        // Local variable declaration
        const stmt_node = p.openParent(.Statement, .empty, @intCast(p.peek().offset));
        parseType(p);
        const name_tok = p.consumeToken(.identifier).?;
        p.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));

        if (p.matchToken(.equal)) {
            parseExpression(p);
        }
        p.closeParent(stmt_node, p.last());
    } else {
        // Expression
        const stmt_node = p.openParent(.Statement, .empty, @intCast(p.peek().offset));
        parseExpression(p);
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
    const while_tok = p.consumeToken(.while_keyword).?;
    const while_node = p.openParent(.WhileLoop, while_tok.str, @intCast(while_tok.offset));

    p.expectToken(.lparen);
    parseExpression(p);
    p.expectToken(.rparen);

    parseStatement(p);
    p.closeParent(while_node, p.last());
}

fn parseDoWhileStatement(p: *Parser) void {
    const do_tok = p.consumeToken(.do_keyword).?;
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
    const switch_tok = p.consumeToken(.switch_keyword).?;
    const switch_node = p.openParent(.Switch, switch_tok.str, @intCast(switch_tok.offset));

    p.expectToken(.lparen);
    parseExpression(p);
    p.expectToken(.rparen);

    p.expectToken(.lcurly);

    while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
        if (p.matchToken(.case_keyword)) {
            const case_tok = p.consumeToken(.case_keyword).?;
            const case_node = p.openParent(.CaseBlock, case_tok.str, @intCast(case_tok.offset));

            parseExpression(p);
            p.expectToken(.colon);

            while (!p.matchToken(.case_keyword) and !p.matchToken(.default_keyword) and !p.matchToken(.rcurly) and p.peek().type != .eof) {
                parseStatement(p);
            }

            p.closeParent(case_node, p.last());
        } else if (p.matchToken(.default_keyword)) {
            const default_tok = p.consumeToken(.default_keyword).?;
            const default_node = p.openParent(.DefaultBlock, default_tok.str, @intCast(default_tok.offset));

            p.expectToken(.colon);
            while (!p.matchToken(.case_keyword) and !p.matchToken(.default_keyword) and !p.matchToken(.rcurly) and p.peek().type != .eof) {
                parseStatement(p);
            }
            p.closeParent(default_node, p.last());
        } else {
            p.advance();
        }
    }

    p.expectToken(.rcurly);
    p.closeParent(switch_node, p.last());
}

fn parseTryStatement(p: *Parser) void {
    const try_tok = p.consumeToken(.try_keyword).?;
    const try_node = p.openParent(.Try, try_tok.str, @intCast(try_tok.offset));

    parseBlock(p);

    while (p.matchToken(.catch_keyword)) {
        const catch_tok = p.consumeToken(.catch_keyword).?;
        const catch_node = p.openParent(.CatchBlock, catch_tok.str, @intCast(catch_tok.offset));

        p.expectToken(.lparen);
        parseType(p);

        if (p.consumeToken(.identifier)) |param_tok| {
            p.addSibling(.Parameter, param_tok.str, @intCast(param_tok.offset));
        }
        p.expectToken(.rparen);

        parseBlock(p);

        p.closeParent(catch_node, p.last());
    }

    if (p.consumeToken(.finally_keyword)) |finally_tok| {
        const finally_node = p.openParent(.FinallyBlock, finally_tok.str, @intCast(finally_tok.offset));
        parseBlock(p);
        p.closeParent(finally_node, p.last());
    }
    p.closeParent(try_node, p.last());
}

fn parseSynchronizedStatement(p: *Parser) void {
    const sync_tok = p.consumeToken(.synchronized_keyword).?;
    const sync_node = p.openParent(.Synchronized, sync_tok.str, @intCast(sync_tok.offset));

    p.expectToken(.lparen);
    parseExpression(p);
    p.expectToken(.rparen);

    parseBlock(p);

    p.closeParent(sync_node, p.last());
}

fn looksLikeTypeDeclaration(p: *Parser) bool {
    // Check if tokens ahead look like a type declaration
    // Handles: Type id, Type<> id, Type.Type<> id, Type[] id, etc.
    if (!p.peek().isTypeOrIdentifier()) {
        return false;
    }

    var offset: usize = 1;

    // Skip past qualified names (java.util.List)
    while (offset < 10) {
        const tok = p.peekRight(offset);
        if (tok.type == .dot) {
            offset += 1;
            if (offset < 10 and p.peekRight(offset).isTypeOrIdentifier()) {
                offset += 1;
            } else {
                return false;
            }
        } else {
            break;
        }
    }

    // Now check what comes next: < (generic), [ (array), or identifier (variable name)
    if (offset < 10) {
        const tok = p.peekRight(offset);

        // Handle generics: Type<...>
        if (tok.type == .lessthan) {
            return true; // Generic type with variable declaration
        }

        // Handle arrays: Type[] or Type[][] etc.
        if (tok.type == .lbracket) {
            // Skip past array brackets
            var arr_offset = offset;
            while (arr_offset < 10 and p.peekRight(arr_offset).type == .lbracket) {
                arr_offset += 1;
                if (arr_offset < 10 and p.peekRight(arr_offset).type == .rbracket) {
                    arr_offset += 1;
                } else {
                    return false; // Malformed array
                }
            }
            // Check for identifier after the brackets
            if (arr_offset < 10 and p.peekRight(arr_offset).isTypeOrIdentifier()) {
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

fn parseAssignment(p: *Parser) void {
    // Check if this looks like a local variable declaration
    // (type followed by identifier, but NOT a function call like foo())
    // Also check for generics: Type<...> identifier
    if (looksLikeTypeDeclaration(p)) {

        // Open Statement node for the entire variable declaration
        const expr_node = p.openParent(.Statement, .empty, @intCast(p.peek().offset));

        // Try to parse as type
        parseType(p);

        // This is a variable declaration
        // Remember the type node before consuming the identifier
        const type_node_idx = p.ast.last();

        // Parse variable name
        const name_tok = p.consumeToken(.identifier) orelse return;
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
        if (p.choiceT(.equal)) |assignment_token| {
            p.addSibling(.Assignment, assignment_token.str, @intCast(assignment_token.offset));

            // Check if this is an array initializer {1, 2, 3}
            if (p.choiceT(.lcurly)) |initializer_token| {
                const init_node = p.openParent(.ArrayInitializer, StringHandle.empty, @intCast(initializer_token.offset));
                // Parse array elements
                if (!p.matchToken(.rcurly)) {
                    parseExpression(p);
                    while (p.choice(.comma)) {
                        if (p.matchToken(.rcurly)) {
                            p.reportError(.missing_array_item, "Element missing from array");
                            break; // trailing comma
                        }
                        parseExpression(p);
                    }
                }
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
    if (p.choiceT(.lcurly)) |initializer_token| {
        const init_node = p.openParent(.ArrayInitializer, StringHandle.empty, @intCast(initializer_token.offset));
        parseArrayInitializer(p);
        p.expectToken(.rcurly);
        p.closeParent(init_node, p.last());
    } else {
        parseExpression(p);
    }
    p.closeParent(element_node, p.last());
}

fn parseExpression(p: *Parser) void {
    parseTernaryExpr(p);

    // Assignment operators
    if (p.peek().isAssignment()) {
        const op_tok = p.peek();
        p.advance();
        p.addSibling(.Assignment, op_tok.str, @intCast(op_tok.offset));
        parseTernaryExpr(p);
    }
}

fn parseTernaryExpr(p: *Parser) void {
    parseOrExpr(p);

    if (p.choiceT(.question)) |op_tok| {
        p.addSibling(.TernaryOp, op_tok.str, @intCast(op_tok.offset));
        parseExpression(p);
        p.expectToken(.colon);
        parseTernaryExpr(p);
    }
}

fn parseOrExpr(p: *Parser) void {
    parseAndExpr(p);

    while (p.choiceT(.pipepipe)) |orToken| {
        p.addSibling(.BinaryOp, orToken.str, @intCast(orToken.offset));
        parseAndExpr(p);
    }
}

fn parseAndExpr(p: *Parser) void {
    parseEqualityExpr(p);

    if (p.consumeToken(.ampersandampersand)) |op_token| {
        p.addSibling(.BinaryOp, op_token.str, @intCast(op_token.offset));
        parseEqualityExpr(p);
    }
}

fn parseEqualityExpr(p: *Parser) void {
    pelationalExpr(p);

    const token = p.peek();
    if (token.type == .equalequal or token.type == .notequal) {
        p.addSibling(.BinaryOp, token.str, @intCast(token.offset));
        p.advance();
        pelationalExpr(p);
    }
}

fn pelationalExpr(p: *Parser) void {
    parseAdditiveExpr(p);

    while (true) {
        const tok_type = p.peek().type;
        if (tok_type != .lessthan and tok_type != .greaterthan and
            tok_type != .lessthanorequal and tok_type != .greaterthanorequal and
            tok_type != .instanceof_keyword) break;

        const op_tok = p.peek();
        p.advance();
        if (op_tok.type == .instanceof_keyword) {
            const instanceof_node = p.openParent(.InstanceofExpression, op_tok.str, @intCast(op_tok.offset));
            parseType(p);
            p.closeParent(instanceof_node, p.last());
        } else {
            p.addSibling(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
            parseAdditiveExpr(p);
        }
    }
}

fn parseAdditiveExpr(p: *Parser) void {
    parseMultiplicativeExpr(p);

    while (true) {
        const tok_type = p.peek().type;
        if (tok_type != .plus and tok_type != .minus) break;

        const op_tok = p.peek();
        p.advance();
        p.addSibling(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        parseMultiplicativeExpr(p);
    }
}

fn parseMultiplicativeExpr(p: *Parser) void {
    parseUnaryExpr(p);

    while (true) {
        const tok_type = p.peek().type;
        if (tok_type != .star and tok_type != .slash and tok_type != .percent) break;

        const op_tok = p.peek();
        p.advance();
        p.addSibling(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        parseUnaryExpr(p);
    }
}

fn parseUnaryExpr(p: *Parser) void {
    const tok_type = p.peek().type;
    if (tok_type == .bang or tok_type == .minus or tok_type == .plus or
        tok_type == .plusplus or tok_type == .minusminus)
    {
        const op_tok = p.peek();
        p.advance();
        p.addSibling(.UnaryOp, op_tok.str, @intCast(op_tok.offset));
        parseUnaryExpr(p);
        return;
    }

    if (p.matchToken(.lparen)) {
        p.advance();

        // Cast expression: (Type) expr
        if (p.peek().isTypeOrIdentifier() and p.peekRight(1).type == .rparen) {
            const cast_type_token = p.peek();
            const cast_node = p.openParent(.CastExpression, cast_type_token.str, @intCast(cast_type_token.offset));
            p.advance();
            p.advance();
            parseUnaryExpr(p);
            p.closeParent(cast_node, p.last());
            return;
        }
    }

    parsePostfixExpr(p);
}

fn parsePostfixExpr(p: *Parser) void {
    parsePrimaryExpr(p);

    while (true) {
        if (p.matchToken(.dot)) {
            p.advance();
            if (p.consumeToken(.identifier)) |ident| {
                if (p.matchToken(.lparen)) {
                    const method_node = p.openParent(.MethodCall, ident.str, @intCast(ident.offset));
                    parseArgumentList(p);
                    p.closeParent(method_node, p.last());
                } else {
                    p.addSibling(.FieldAccess, ident.str, @intCast(ident.offset));
                }
            }
        } else if (p.matchToken(.lbracket)) {
            const bracket_tok = p.consumeToken(.lbracket).?;
            const access_node = p.openParent(.ArrayAccess, bracket_tok.str, @intCast(bracket_tok.offset));
            parseExpression(p);
            p.expectToken(.rbracket);
            p.closeParent(access_node, p.last());
        } else if (p.matchToken(.lparen)) {
            // Method call on previous expression
            p.advance();
            parseArgumentList(p);
        } else if (p.matchToken(.plusplus) or p.matchToken(.minusminus)) {
            // Postfix ++ or --
            const op_tok = p.peek();
            p.advance();
            p.addSibling(.UnaryOp, op_tok.str, @intCast(op_tok.offset));
        } else {
            break;
        }
    }
}

fn parsePrimaryExpr(p: *Parser) void {
    const tok = p.peek();
    if (tok.type == .eof) return;

    switch (tok.type) {
        .number, .number_long, .number_double, .number_float => {
            p.advance();
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
        },
        .doublequote => {
            p.advance();
            if (p.matchToken(.string_literal)) {
                const str_tok = p.peek();
                p.addSibling(.Literal, str_tok.str, @intCast(str_tok.offset));
                p.advance();
            }
        },
        .singlequote => {
            p.advance();
            if (p.matchToken(.char_literal)) {
                const char_tok = p.peek();
                p.addSibling(.Literal, char_tok.str, @intCast(char_tok.offset));
                p.advance();
            }
        },
        .string_literal => {
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
            p.advance();
        },
        .char_literal => {
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
            p.advance();
        },
        .null_literal => {
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
            p.advance();
        },
        .this_keyword => {
            p.advance();
            p.addSibling(.ThisExpression, tok.str, @intCast(tok.offset));
        },
        .super_keyword => {
            p.advance();
            p.addSibling(.SuperExpression, tok.str, @intCast(tok.offset));
        },
        .new_keyword => {
            p.advance();
            const new_node = p.openParent(.NewExpression, tok.str, @intCast(tok.offset));

            // Parse type without consuming array dimensions
            const type_node_before = p.ast.last();
            parseTypeWithoutArrayDimensions(p);
            const type_node_after = p.ast.last();

            if (p.matchToken(.lparen)) {
                // Constructor call: new Type(args)
                parseArgumentList(p);
            } else if (p.matchToken(.lbracket)) {
                // Array creation: new Type[size]
                // Handle array dimensions and convert type to ArrayType
                while (p.matchToken(.lbracket)) {
                    p.advance();
                    // Check if this is just empty brackets (no size) or has a size expression
                    if (!p.matchToken(.rbracket)) {
                        parseExpression(p);
                    }
                    p.expectToken(.rbracket);
                }
                // Convert the Type node to ArrayType (it was just added by parseTypeWithoutArrayDimensions)
                if (@intFromEnum(type_node_before) < @intFromEnum(type_node_after)) {
                    const type_node_idx = @intFromEnum(type_node_after);
                    const type_tag = p.ast.nodes.items(.tag)[type_node_idx];
                    if (type_tag == .Type or type_tag == .GenericType) {
                        p.ast.nodes.items(.tag)[type_node_idx] = .ArrayType;
                    }
                }
            }

            // Check for array initializer or anonymous class body
            if (p.matchToken(.lcurly)) {
                if (p.peekLeft(1).type == .rbracket) {
                    // Parse array initializer: new Type[] { expr, expr, ... }
                    const init_node = p.openParent(.ArrayInitializer, StringHandle.empty, @intCast(p.peek().offset));
                    p.expectToken(.lcurly);
                    parseArrayInitializer(p);
                    p.expectToken(.rcurly);
                    p.closeParent(init_node, p.last());
                } else {
                    // Parse anonymous class body
                    const anon_node = p.openParent(.AnonymousClass, StringHandle.empty, @intCast(p.peek().offset));
                    p.expectToken(.lcurly);
                    parseClassMembers(p);
                    p.expectToken(.rcurly);
                    p.closeParent(anon_node, p.last());
                }
            }

            p.closeParent(new_node, p.last());
        },
        .lparen => {
            // Parenthesized expression
            p.advance();
            parseExpression(p);
            p.expectToken(.rparen);
        },
        .bool_literal_true, .bool_literal_false => {
            p.advance();
            p.addSibling(.Literal, tok.str, @intCast(tok.offset));
        },
        .identifier => {
            p.advance();
            if (p.matchToken(.lparen)) {
                // Function call
                const method_node = p.openParent(.MethodCall, tok.str, @intCast(tok.offset));
                parseArgumentList(p);
                p.closeParent(method_node, p.last());
            } else {
                p.addSibling(.Identifier, tok.str, @intCast(tok.offset));
            }
        },
        .semicolon => {
            p.advance();
            return;
        },
        else => {
            //std.debug,panic("unkown token typ for expression, {s}\n", .{p.peek().type});
        },
    }
}

fn parseArgumentList(p: *Parser) void {
    p.expectToken(.lparen);

    if (!p.matchToken(.rparen)) {
        parseExpression(p);

        while (p.consumeToken(.comma) != null) {
            parseExpression(p);
        }
    }

    p.expectToken(.rparen);
}

/// Parse type without consuming array dimension brackets
/// Used for new expressions where we need to handle [size] separately
fn parseTypeWithoutArrayDimensions(p: *Parser) void {
    var type_str: ?StringHandle = null;
    var type_offset: u32 = 0;

    if (isTypeKeyword(p)) {
        const tok = p.peek();
        type_str = tok.str;
        type_offset = @intCast(tok.offset);
        p.advance();
    } else if (p.matchToken(.identifier)) {
        // Reference type (could be qualified)
        const first = p.consumeToken(.identifier).?;
        type_str = first.str;
        type_offset = @intCast(first.offset);

        // Handle qualified types like java.util.List
        while (p.matchToken(.dot)) {
            p.advance();
            if (p.matchToken(.identifier)) {
                const last = p.consumeToken(.identifier).?;
                type_str = last.str;
                type_offset = @intCast(last.offset);
            }
        }
    } else if (p.matchToken(.void_keyword)) {
        const tok = p.consumeToken(.void_keyword).?;
        type_str = tok.str;
        type_offset = @intCast(tok.offset);
    } else {
        return;
    }

    // Handle generic type parameters <...>
    if (p.matchToken(.lessthan)) {
        const generic_node = p.openParent(.GenericType, type_str orelse .empty, type_offset);

        p.advance();
        // Parse generic type parameters
        var depth: u32 = 1;
        var last_type_str: ?StringHandle = null;
        var last_type_offset: u32 = 0;

        while (depth > 0 and p.peek().type != .eof) {
            const tok_type = p.peek().type;
            const tok = p.peek();

            // Parse type parameters as identifiers/types
            if (tok_type == .identifier) {
                // Track the last identifier (in case of qualified names)
                last_type_str = tok.str;
                last_type_offset = @intCast(tok.offset);
                p.advance();
            } else if (tok_type == .dot) {
                // Skip dots in qualified names within generics
                p.advance();
            } else if (tok_type == .comma) {
                // Comma signals end of this type parameter
                if (last_type_str) |str| {
                    p.addSibling(.Type, str, last_type_offset);
                    last_type_str = null;
                }
                p.advance();
            } else if (tok_type == .lessthan) {
                depth += 1;
                p.advance();
            } else if (tok_type == .greaterthan) {
                depth -= 1;
                if (depth == 0) {
                    // Add the last type parameter before closing
                    if (last_type_str) |str| {
                        p.addSibling(.Type, str, last_type_offset);
                    }
                    p.advance();
                    break;
                }
                p.advance();
            } else {
                p.advance();
            }
        }

        p.closeParent(generic_node, p.last());
    } else if (type_str) |str| {
        p.addSibling(.Type, str, type_offset);
    }
    // Note: Do NOT consume array brackets here - let caller handle them
}

fn parseType(p: *Parser) void {
    var type_str: ?StringHandle = null;
    var type_offset: u32 = 0;

    if (isTypeKeyword(p)) {
        const tok = p.peek();
        type_str = tok.str;
        type_offset = @intCast(tok.offset);
        p.advance();
    } else if (p.matchToken(.identifier)) {
        // Reference type (could be qualified)
        const first = p.consumeToken(.identifier).?;
        type_str = first.str;
        type_offset = @intCast(first.offset);

        // Handle qualified types like java.util.List
        while (p.matchToken(.dot)) {
            p.advance();
            if (p.matchToken(.identifier)) {
                const last = p.consumeToken(.identifier).?;
                type_str = last.str;
                type_offset = @intCast(last.offset);
            }
        }
    } else {
        return;
    }

    // Handle generic type parameters <...>
    if (p.matchToken(.lessthan)) {
        const generic_node = p.openParent(.GenericType, type_str orelse .empty, type_offset);

        p.advance();
        // Parse generic type parameters
        var depth: u32 = 1;
        var last_type_str: ?StringHandle = null;
        var last_type_offset: u32 = 0;

        while (depth > 0 and p.peek().type != .eof) {
            const tok_type = p.peek().type;
            const tok = p.peek();

            // Parse type parameters as identifiers/types
            if (tok_type == .identifier) {
                // Track the last identifier (in case of qualified names)
                last_type_str = tok.str;
                last_type_offset = @intCast(tok.offset);
                p.advance();
            } else if (tok_type == .dot) {
                // Skip dots in qualified names within generics
                p.advance();
            } else if (tok_type == .comma) {
                // Comma signals end of this type parameter
                if (last_type_str) |str| {
                    p.addSibling(.Type, str, last_type_offset);
                    last_type_str = null;
                }
                p.advance();
            } else if (tok_type == .lessthan) {
                depth += 1;
                p.advance();
            } else if (tok_type == .greaterthan) {
                depth -= 1;
                if (depth == 0) {
                    // Add the last type parameter before closing
                    if (last_type_str) |str| {
                        p.addSibling(.Type, str, last_type_offset);
                    }
                    p.advance();
                    break;
                }
                p.advance();
            } else {
                p.advance();
            }
        }

        p.closeParent(generic_node, p.last());
    } else if (type_str) |str| {
        p.addSibling(.Type, str, type_offset);
    }

    // Handle array brackets - change Type to ArrayType if present
    if (p.peek().type == .lbracket) {
        while (p.peek().type == .lbracket) {
            p.advance();
            p.expectToken(.rbracket);
        }
        // Change the last node tag from Type to ArrayType
        if (p.ast.nodes.len > 0) {
            const last_node_idx = @intFromEnum(p.ast.last());
            const last_tag = p.ast.nodes.items(.tag)[last_node_idx];
            if (last_tag == .Type) {
                p.ast.nodes.items(.tag)[last_node_idx] = .ArrayType;
            }
        }
    }
}

fn parseInterfaceDeclaration(p: *Parser, mods: Modifiers) void {
    p.expectToken(.interface_keyword);

    const name_tok = p.consumeToken(.identifier) orelse return;
    const tag = mods.getInterfaceTag();
    const iface_node = p.openParent(tag, name_tok.str, @intCast(name_tok.offset));

    // Optional: extends clause (interfaces can extend multiple interfaces)
    if (p.consumeToken(.extends_keyword)) |extends_tok| {
        const extends_node = p.openParent(.Extends, extends_tok.str, @intCast(extends_tok.offset));
        parseQualifiedName(p);
        while (p.consumeToken(.comma) != null) {
            parseQualifiedName(p);
        }
        p.closeParent(extends_node, p.last());
    }

    parseClassBody(p);
    p.closeParent(iface_node, p.last());
}

fn parseEnumDeclaration(p: *Parser, mods: Modifiers) void {
    p.expectToken(.enum_keyword);

    const name_tok = p.consumeToken(.identifier) orelse return;
    const tag = mods.getEnumTag();
    const enum_node = p.openParent(tag, name_tok.str, @intCast(name_tok.offset));

    // Optional: implements clause
    if (p.consumeToken(.implements_keyword)) |implements_tok| {
        const implements_node = p.openParent(.Implements, implements_tok.str, @intCast(implements_tok.offset));
        parseQualifiedName(p);
        while (p.consumeToken(.comma) != null) {
            parseQualifiedName(p);
        }
        p.closeParent(implements_node, p.last());
    }

    p.expectToken(.lcurly);

    // Parse enum constants (comma-separated identifiers before any semicolon or method)
    while (p.matchToken(.identifier)) {
        const const_tok = p.consumeToken(.identifier).?;
        p.addSibling(.EnumConstant, const_tok.str, @intCast(const_tok.offset));

        if (p.consumeToken(.comma) == null) break;
    }

    // Optional semicolon followed by class body members
    if (p.consumeToken(.semicolon) != null) {
        while (!p.matchToken(.rcurly) and p.peek().type != .eof) {
            parseClassMember(p);
        }
    }
    p.expectToken(.rcurly);

    p.closeParent(enum_node, p.last());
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

    fn getClassTag(p: Modifiers) Ast.Tag {
        if (p.is_public) {
            return if (p.is_abstract) .PublicAbstractClassDecl else .PublicClassDecl;
        } else if (p.is_private) {
            return if (p.is_abstract) .PrivateAbstractClassDecl else .PrivateClassDecl;
        } else if (p.is_protected) {
            return if (p.is_abstract) .ProtectedAbstractClassDecl else .ProtectedClassDecl;
        } else {
            return if (p.is_abstract) .DefaultAbstractClassDecl else .DefaultClassDecl;
        }
    }

    fn getInterfaceTag(p: Modifiers) Ast.Tag {
        if (p.is_public) {
            return if (p.is_abstract) .PublicAbstractInterfaceDecl else .PublicInterfaceDecl;
        } else if (p.is_private) {
            return if (p.is_abstract) .PrivateAbstractInterfaceDecl else .PrivateInterfaceDecl;
        } else if (p.is_protected) {
            return if (p.is_abstract) .ProtectedAbstractInterfaceDecl else .ProtectedInterfaceDecl;
        } else {
            return if (p.is_abstract) .DefaultAbstractInterfaceDecl else .DefaultInterfaceDecl;
        }
    }

    fn getEnumTag(p: Modifiers) Ast.Tag {
        if (p.is_public) {
            return .PublicEnumDecl;
        } else if (p.is_private) {
            return .PrivateEnumDecl;
        } else if (p.is_protected) {
            return .ProtectedEnumDecl;
        } else {
            return .DefaultEnumDecl;
        }
    }

    fn getMethodTag(p: Modifiers) Ast.Tag {
        if (p.is_public) {
            return if (p.is_static) .PublicStaticMethodDecl else if (p.is_abstract) .PublicAbstractMethodDecl else .PublicMethodDecl;
        } else if (p.is_private) {
            return if (p.is_static) .PrivateStaticMethodDecl else if (p.is_abstract) .PrivateAbstractMethodDecl else .PrivateMethodDecl;
        } else if (p.is_protected) {
            return if (p.is_static) .ProtectedStaticMethodDecl else if (p.is_abstract) .ProtectedAbstractMethodDecl else .ProtectedMethodDecl;
        } else {
            return if (p.is_static) .DefaultStaticMethodDecl else if (p.is_abstract) .DefaultAbstractMethodDecl else .DefaultMethodDecl;
        }
    }

    fn getFieldTag(p: Modifiers) Ast.Tag {
        if (p.is_public) {
            return if (p.is_static) .PublicStaticFieldDecl else if (p.is_abstract) .PublicAbstractFieldDecl else .PublicFieldDecl;
        } else if (p.is_private) {
            return if (p.is_static) .PrivateStaticFieldDecl else if (p.is_abstract) .PrivateAbstractFieldDecl else .PrivateFieldDecl;
        } else if (p.is_protected) {
            return if (p.is_static) .ProtectedStaticFieldDecl else if (p.is_abstract) .ProtectedAbstractFieldDecl else .ProtectedFieldDecl;
        } else {
            return if (p.is_static) .DefaultStaticFieldDecl else if (p.is_abstract) .DefaultAbstractFieldDecl else .DefaultFieldDecl;
        }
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
            .synchronized_keyword => mods.is_synchronized = true,
            .volatile_keyword => mods.is_volatile = true,
            .transient_keyword => mods.is_transient = true,
            .strictfp_keyword => mods.is_strictfp = true,
            .native_keyword => mods.is_native = true,
            else => break,
        }
        p.advance();
    }
    return mods;
}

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
        => true,
        else => false,
    };
}

fn parseQualifiedName(p: *Parser) void {
    const first = p.consumeToken(.identifier) orelse return;
    p.addSibling(.Identifier, first.str, @intCast(first.offset));

    while (p.matchToken(.dot)) {
        p.advance();
        if (p.consumeToken(.identifier)) |ident| {
            p.addSibling(.Identifier, ident.str, @intCast(ident.offset));
        } else if (p.consumeToken(.star)) |star| {
            p.addSibling(.Identifier, star.str, @intCast(star.offset));
            break;
        } else {
            break;
        }
    }
    return;
}

/// Parse qualified name with optional generic type parameters
/// Example: java.util.HashMap<String, Integer>
fn parseQualifiedNameWithGenerics(p: *Parser) void {
    const first = p.consumeToken(.identifier) orelse return;
    p.addSibling(.Identifier, first.str, @intCast(first.offset));
    var last_ident = first;
    var last_offset: u32 = @intCast(first.offset);

    while (p.matchToken(.dot)) {
        p.advance();
        if (p.consumeToken(.identifier)) |ident| {
            p.addSibling(.Identifier, ident.str, @intCast(ident.offset));
            last_ident = ident;
            last_offset = @intCast(ident.offset);
        } else if (p.consumeToken(.star)) |star| {
            p.addSibling(.Identifier, star.str, @intCast(star.offset));
            break;
        } else {
            break;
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
            // Parse generic type parameters
            var depth: u32 = 1;
            var last_type_str: ?StringHandle = null;
            var last_type_offset: u32 = 0;

            while (depth > 0 and p.peek().type != .eof) {
                const tok_type = p.peek().type;
                const tok = p.peek();

                // Parse type parameters as identifiers/types
                if (tok_type == .identifier) {
                    // Track the last identifier (in case of qualified names)
                    last_type_str = tok.str;
                    last_type_offset = @intCast(tok.offset);
                    p.advance();
                } else if (tok_type == .dot) {
                    // Skip dots in qualified names within generics
                    p.advance();
                } else if (tok_type == .comma) {
                    // Comma signals end of this type parameter
                    if (last_type_str) |str| {
                        p.addSibling(.Type, str, last_type_offset);
                        last_type_str = null;
                    }
                    p.advance();
                } else if (tok_type == .lessthan) {
                    depth += 1;
                    p.advance();
                } else if (tok_type == .greaterthan) {
                    depth -= 1;
                    if (depth == 0) {
                        // Add the last type parameter before closing
                        if (last_type_str) |str| {
                            p.addSibling(.Type, str, last_type_offset);
                        }
                        p.advance();
                        break;
                    }
                    p.advance();
                } else {
                    p.advance();
                }
            }

            p.closeParent(generic_parent, p.last());
        }
    }
}
