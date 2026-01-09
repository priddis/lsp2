const std = @import("std");
const StringTable = @import("StringTable.zig");
const StringHandle = StringTable.StringHandle;
const Tokenizer = @import("Tokenizer.zig");
const Token = Tokenizer.Token;
const TokenList = Tokenizer.TokenList;
const Ast = @import("Ast.zig");
const NodeIndex = Ast.NodeIndex;

const Parser = @This();
const assert = std.debug.assert;

file_name: []const u8,
gpa: std.mem.Allocator,
tokens: TokenList,
strings: *StringTable,
ast: Ast,
fuel: u16,

pub fn parse(
    buf: [:0]const u8,
    string_table: *StringTable,
    gpa: std.mem.Allocator,
    file_name: []const u8,
) !Ast {
    var tokens = try Tokenizer.tokenize(buf, string_table, gpa);
    defer tokens.tokens.deinit(gpa);
    var parser: Parser = .{
        .gpa = gpa,
        .strings = string_table,
        .tokens = tokens,
        .ast = Ast.init(gpa, string_table),
        .fuel = std.math.maxInt(u16), //DO NOT INCREASE. Assume running out of fuel is a bug.
        .file_name = file_name,
    };
    parser.parseFile();
    return parser.ast;
}

fn peek(self: *Parser) Token {
    if (self.fuel == 0) {
        var buf: [1024 * 10]u8 = undefined;
        var w = std.Io.Writer.fixed(&buf);
        self.ast.print(&w) catch @panic("Oh no!");
        const wstart = if (w.end < 1024) 0 else w.end - 1024;

        const t = self.tokens.peek();
        std.debug.panic("out of fuel. Stopped on token: {s}({s}) in file {s}\nOffset:{d}\nContext:{s} {s} {s} {s} {s} {s}\n==========\n{s}\n==================\n", .{
            @tagName(t.type),
            self.strings.toSlice(t.str),
            self.file_name,
            self.tokens.peek().offset,
            self.strings.toSlice(self.tokens.peekLeft(1).str),
            self.strings.toSlice(t.str),
            self.strings.toSlice(self.tokens.peekRight(1).str),
            self.strings.toSlice(self.tokens.peekRight(2).str),
            self.strings.toSlice(self.tokens.peekRight(3).str),
            self.strings.toSlice(self.tokens.peekRight(4).str),
            buf[wstart..w.end],
        });
    }
    self.fuel -= 1;
    return self.tokens.peek();
}

fn peekRight(self: *Parser, n: usize) Token {
    if (self.fuel == 0) {
        const t = self.tokens.peek();
        std.debug.panic("out of fuel {s}({s})\n", .{ @tagName(t.type), self.strings.toSlice(t.str) });
    }
    self.fuel -= 1;
    return self.tokens.peekRight(n);
}

fn peekLeft(self: *Parser, n: usize) Token {
    if (self.fuel == 0) {
        const t = self.tokens.peek();
        std.debug.panic("out of fuel {s}({s})\n", .{ @tagName(t.type), self.strings.toSlice(t.str) });
    }
    self.fuel -= 1;
    return self.tokens.peekLeft(n);
}

fn advance(self: *Parser) void {
    self.fuel = std.math.maxInt(u16); //DO NOT INCREASE. Assume running out of fuel is a bug.
    self.tokens.advance();
}

fn matchToken(self: *Parser, token_type: Tokenizer.TokenType) bool {
    return self.peek().type == token_type;
}
fn matchTokenRight(self: *Parser, token_type: Tokenizer.TokenType, offset: u8) bool {
    return self.peekRight(offset).type == token_type;
}

fn expectToken(self: *Parser, token_type: Tokenizer.TokenType) void {
    if (self.peek().type != token_type) {
        reportError();
        //std.debug.panic("Expected token {s}, was {s}", .{ @tagName(token_type), @tagName(self.peek().type) });
    }
    self.advance();

    return;
}

fn reportError() void {}

fn consumeToken(self: *Parser, token_type: Tokenizer.TokenType) ?Token {
    if (self.matchToken(token_type)) {
        const tok = self.peek();
        self.advance();
        return tok;
    }
    return null;
}

pub fn addSibling(self: *Parser, tag: Ast.Tag, value: StringHandle, offset: u32) void {
    self.ast.nodes.append(self.gpa, .{
        .tag = tag,
        .text = value,
        .offset = offset,
    }) catch std.debug.panic("Ran out of memory. Cannot allocate any more nodes\n", .{});
}

pub fn openParent(self: *Parser, tag: Ast.Tag, value: StringHandle, offset: u32) NodeIndex {
    self.ast.nodes.append(self.gpa, .{
        .tag = tag,
        .text = value,
        .offset = offset,
    }) catch std.debug.panic("Ran out of memory. Cannot allocate any more nodes\n", .{});
    return self.ast.last();
}

/// Child Nodes in the AST are contiguous in the ast array after the parent.
/// This method connects the parent and the last child node. It can then be assumed all nodes between the
/// parent and last child are also descendants of the same parent.
pub fn closeParent(self: *Parser, parent: NodeIndex, child: NodeIndex) void {
    assert(@intFromEnum(child) >= @intFromEnum(parent));
    self.ast.children_lengths.put(
        self.gpa,
        parent,
        @intFromEnum(child) - @intFromEnum(parent),
    ) catch std.debug.panic("Out of memory, cannot close parent\n", .{});
}

fn parseFile(self: *Parser) void {
    // Package declaration (optional)
    self.parsePackageDecl();

    // Import declarations (zero or more)
    while (self.matchToken(.import_keyword)) {
        self.parseImportDecl();
    }

    // Type declarations (classes, interfaces, enums)
    while (self.peek().type != .eof) {
        self.parseTypeDeclaration();
    }
}

fn parsePackageDecl(self: *Parser) void {
    if (self.consumeToken(.package_keyword)) |pkg_tok| {
        const pkg_node = self.openParent(.PackageDecl, pkg_tok.str, @intCast(pkg_tok.offset));

        self.parseQualifiedName();
        self.closeParent(pkg_node, self.ast.last());

        self.expectToken(.semicolon);
    }
}

fn parseImportDecl(self: *Parser) void {
    if (!self.matchToken(.import_keyword)) return;

    const import_tok = self.consumeToken(.import_keyword).?;
    const import_node = self.openParent(.ImportDecl, import_tok.str, @intCast(import_tok.offset));

    // Optional static keyword (consumed but not stored separately)
    if (self.matchToken(.static_keyword)) {
        self.advance();
    }

    self.parseQualifiedName();
    self.closeParent(import_node, self.ast.last());

    self.expectToken(.semicolon);
}

fn parseAnnotation(self: *Parser) void {
    self.expectToken(.at);
    const annotation_tok = self.consumeToken(.identifier) orelse return;
    const annotation_node = self.openParent(.Annotation, annotation_tok.str, @intCast(annotation_tok.offset));

    // Check for annotation arguments
    if (self.matchToken(.lparen)) {
        self.advance();

        if (!self.matchToken(.rparen)) {
            // Parse annotation arguments (could be values or key=value pairs)
            self.parseAnnotationArgument();

            while (self.consumeToken(.comma) != null) {
                self.parseAnnotationArgument();
            }
        }

        self.expectToken(.rparen);
    }

    self.closeParent(annotation_node, self.ast.last());
}

fn parseAnnotationArgument(self: *Parser) void {
    // Check for named argument (key=value) by looking ahead
    if (self.matchToken(.identifier) and self.matchTokenRight(.equal, 1)) {
        // Named argument: consume the key identifier
        self.expectToken(.identifier);
        self.advance(); // consume the '='
        self.parseAnnotationValue();
    } else {
        // Just a value
        self.parseAnnotationValue();
    }
}

fn parseAnnotationValue(self: *Parser) void {
    const tok = self.peek();
    if (tok.type == .eof) return;

    switch (tok.type) {
        .number, .number_long, .number_double, .number_float => {
            self.advance();
            self.addSibling(.Literal, tok.str, @intCast(tok.offset));
        },
        .doublequote => {
            self.advance();
            if (self.matchToken(.string_literal)) {
                const str_tok = self.peek();
                self.addSibling(.Literal, str_tok.str, @intCast(str_tok.offset));
                self.advance();
            }
        },
        .string_literal => {
            self.addSibling(.Literal, tok.str, @intCast(tok.offset));
            self.advance();
        },
        .bool_literal_true, .bool_literal_false => {
            self.advance();
            self.addSibling(.Literal, tok.str, @intCast(tok.offset));
        },
        .identifier => {
            self.advance();
            self.addSibling(.Identifier, tok.str, @intCast(tok.offset));
        },
        .lbracket => {
            // Array literal in annotation
            self.advance();
            while (!self.matchToken(.rbracket) and self.peek().type != .eof) {
                self.parseAnnotationValue();
                if (self.peek().type != .rbracket) {
                    _ = self.consumeToken(.comma);
                }
            }
            self.expectToken(.rbracket);
        },
        else => {},
    }
}

fn parseTypeDeclaration(self: *Parser) void {
    const mods = self.collectModifiers();

    const tok = self.peek();
    if (tok.type == .eof) return;
    switch (tok.type) {
        .class_keyword => self.parseClassDeclaration(mods),
        .interface_keyword => self.parseInterfaceDeclaration(mods),
        .enum_keyword => self.parseEnumDeclaration(mods),
        else => self.advance(),
    }
}

fn parseClassDeclaration(self: *Parser, mods: Modifiers) void {
    self.expectToken(.class_keyword);

    const name_tok = self.consumeToken(.identifier) orelse return;
    const tag = mods.getClassTag();
    const class_node = self.openParent(tag, name_tok.str, @intCast(name_tok.offset));

    // Optional: extends clause
    if (self.consumeToken(.extends_keyword)) |extends_tok| {
        const extends_node = self.openParent(.Extends, extends_tok.str, @intCast(extends_tok.offset));
        self.parseQualifiedNameWithGenerics();
        self.closeParent(extends_node, self.ast.last());
    }

    // Optional: implements clause
    if (self.consumeToken(.implements_keyword)) |implements_tok| {
        const implements_node = self.openParent(.Implements, implements_tok.str, @intCast(implements_tok.offset));
        self.parseQualifiedNameWithGenerics();
        while (self.consumeToken(.comma) != null) {
            self.parseQualifiedNameWithGenerics();
        }
        self.closeParent(implements_node, self.ast.last());
    }

    self.parseClassBody();
    self.closeParent(class_node, self.ast.last());
}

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

fn parseClassMember(self: *Parser) void {
    // Parse annotations first
    while (self.matchToken(.at)) {
        self.parseAnnotation();
    }

    const mods = self.collectModifiers();

    // Check for nested type declarations
    const tok = self.peek();
    if (tok.type != .eof) {
        switch (tok.type) {
            .class_keyword => return self.parseClassDeclaration(mods),
            .interface_keyword => return self.parseInterfaceDeclaration(mods),
            .enum_keyword => return self.parseEnumDeclaration(mods),
            else => {},
        }
    }

    // Check if this could be a constructor (identifier followed by lparen)
    // Constructors don't have a return type, so they're just: ClassName(params) { ... }
    if (self.matchToken(.identifier) and self.matchTokenRight(.lparen, 1)) {
        // This is a constructor
        const identifier = self.consumeToken(.identifier) orelse return;

        const method_tag = mods.getMethodTag();
        const method_node = self.openParent(method_tag, identifier.str, @intCast(identifier.offset));

        self.parseParameterList();

        // Handle throws clause
        if (self.matchToken(.throws_keyword)) {
            self.parseThrowsClause();
        }

        // Method body or semicolon (abstract/interface methods)
        if (self.matchToken(.lcurly)) {
            self.parseBlock();
        } else {
            self.expectToken(.semicolon);
        }

        self.closeParent(method_node, self.ast.last());
        return;
    }

    // Parse return type (or field type)
    self.parseType();
    const return_type_tag = self.ast.getTag(self.ast.last());
    if (return_type_tag != .Type and return_type_tag != .ArrayType) {
        return;
    }

    // Remember the index of the type node
    const type_node_idx = self.ast.last();

    // Get the member name
    const name_tok = self.consumeToken(.identifier) orelse return;

    // Check for array brackets after identifier (e.g., String names[])
    // This happens before checking for lparen (method) vs field
    if (self.peek().type == .lbracket) {
        while (self.peek().type == .lbracket) {
            self.advance();
            self.expectToken(.rbracket);
        }
        // Change the type node to ArrayType
        const type_idx = @intFromEnum(type_node_idx);
        const tag = self.ast.nodes.items(.tag)[type_idx];
        if (tag == .Type) {
            self.ast.nodes.items(.tag)[type_idx] = .ArrayType;
        }
    }

    // Method or constructor: has lparen
    if (self.matchToken(.lparen)) {
        const method_tag = mods.getMethodTag();
        const method_node = self.openParent(method_tag, name_tok.str, @intCast(name_tok.offset));

        self.parseParameterList();

        // Handle throws clause
        if (self.matchToken(.throws_keyword)) {
            self.parseThrowsClause();
        }

        // Method body or semicolon (abstract/interface methods)
        if (self.matchToken(.lcurly)) {
            self.parseBlock();
        } else {
            self.expectToken(.semicolon);
        }

        self.closeParent(method_node, self.ast.last());
    } else {
        // Field declaration(s) - can have multiple comma-separated fields with same type
        // The type has already been parsed above
        var current_field_tok = name_tok;
        loop: while (true) {
            const field_tag = mods.getFieldTag();
            const field_node = self.openParent(field_tag, current_field_tok.str, @intCast(current_field_tok.offset));

            // Optional initializer
            if (self.consumeToken(.equal)) |eq_tok| {
                // Check if this is an array initializer {1, 2, 3}
                if (self.matchToken(.lcurly)) {
                    self.addSibling(.BinaryOp, eq_tok.str, @intCast(eq_tok.offset));
                    self.advance(); // consume {
                    // Parse array elements directly (no ArrayInitializer wrapper)
                    if (!self.matchToken(.rcurly)) {
                        self.parseExpression();
                        while (self.matchToken(.comma)) {
                            self.advance();
                            if (self.matchToken(.rcurly)) break; // trailing comma
                            self.parseExpression();
                        }
                    }
                    self.expectToken(.rcurly);
                } else {
                    self.parseExpression();
                }
            }

            self.closeParent(field_node, self.ast.last());

            // Check for comma (multiple declarations with same type)
            if (self.consumeToken(.comma) != null) {
                // Parse next field name - need to re-add the type for each field
                if (self.consumeToken(.identifier)) |next_name_tok| {
                    // Re-parse the same type for the next field
                    self.parseType();
                    current_field_tok = next_name_tok;
                    continue :loop;
                }
            }

            // No more fields
            break;
        }

        self.expectToken(.semicolon);
    }
}

fn parseThrowsClause(self: *Parser) void {
    if (!self.matchToken(.throws_keyword)) return;

    const throws_tok = self.consumeToken(.throws_keyword).?;
    const throws_node = self.openParent(.Throws, throws_tok.str, @intCast(throws_tok.offset));

    // Parse exception types separated by commas
    while (true) {
        if (self.consumeToken(.identifier)) |exc_tok| {
            self.addSibling(.Identifier, exc_tok.str, @intCast(exc_tok.offset));

            // Handle qualified exception names (e.g., java.io.IOException)
            while (self.matchToken(.dot)) {
                self.advance();
                if (self.consumeToken(.identifier)) |part| {
                    self.addSibling(.Identifier, part.str, @intCast(part.offset));
                }
            }
        }

        if (self.consumeToken(.comma) == null) {
            break;
        }
    }

    self.closeParent(throws_node, self.ast.last());
}

fn parseParameterList(self: *Parser) void {
    self.expectToken(.lparen);

    var param_count: u32 = 0;

    while (!self.matchToken(.rparen) and self.peek().type != .eof) {
        const param_tok = self.peek();
        const param_node = self.openParent(.Parameter, .empty, @intCast(param_tok.offset));

        // Skip parameter modifiers (final, etc)
        while (self.matchToken(.final_keyword) or self.matchToken(.volatile_keyword)) {
            self.advance();
        }

        // Parse parameter type
        self.parseType();
        const last_tag = self.ast.getTag(self.ast.last());
        if (last_tag != .Type and last_tag != .ArrayType) {
            break;
        }

        // Parse parameter name
        if (self.consumeToken(.identifier)) |name_tok| {
            self.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));
            param_count += 1;
        }

        // Handle array dimensions
        while (self.matchToken(.lbracket)) {
            self.advance();
            self.expectToken(.rbracket);
        }

        self.closeParent(param_node, self.ast.last());

        if (self.consumeToken(.comma) == null) break;
    }

    self.expectToken(.rparen);
}

fn parseBlock(self: *Parser) void {
    const block_tok = self.consumeToken(.lcurly) orelse return;
    const block_node = self.openParent(.Block, block_tok.str, @intCast(block_tok.offset));

    while (!self.matchToken(.rcurly) and self.peek().type != .eof) {
        self.parseStatement();
    }

    self.expectToken(.rcurly);
    self.closeParent(block_node, self.ast.last());
}

fn parseStatement(self: *Parser) void {
    const tok = self.peek();
    if (tok.type == .eof) return;

    switch (tok.type) {
        .lcurly => self.parseBlock(),
        .if_keyword => self.parseIfStatement(),
        .for_keyword => self.parseForStatement(),
        .while_keyword => self.parseWhileStatement(),
        .do_keyword => self.parseDoWhileStatement(),
        .switch_keyword => self.parseSwitchStatement(),
        .return_keyword => {
            const ret_tok = self.consumeToken(.return_keyword).?;
            const ret_node = self.openParent(.Return, ret_tok.str, @intCast(ret_tok.offset));

            if (!self.matchToken(.semicolon)) {
                self.parseExpression();
            }
            self.expectToken(.semicolon);

            self.closeParent(ret_node, self.ast.last());
        },
        .try_keyword => self.parseTryStatement(),
        .throw_keyword => {
            const throw_tok = self.consumeToken(.throw_keyword).?;
            const throw_node = self.openParent(.Throw, throw_tok.str, @intCast(throw_tok.offset));

            self.parseExpression();
            self.expectToken(.semicolon);

            self.closeParent(throw_node, self.ast.last());
        },
        .break_keyword => {
            const break_tok = self.consumeToken(.break_keyword).?;
            self.addSibling(.Break, break_tok.str, @intCast(break_tok.offset));
            self.expectToken(.semicolon);
        },
        .continue_keyword => {
            const cont_tok = self.consumeToken(.continue_keyword).?;
            self.addSibling(.Continue, cont_tok.str, @intCast(cont_tok.offset));
            self.expectToken(.semicolon);
        },
        .assert_keyword => {
            const assert_tok = self.consumeToken(.assert_keyword).?;
            const assert_node = self.openParent(.Assert, assert_tok.str, @intCast(assert_tok.offset));

            self.parseExpression();
            self.expectToken(.semicolon);

            self.closeParent(assert_node, self.ast.last());
        },
        .synchronized_keyword => self.parseSynchronizedStatement(),
        else => self.parseAssignment(), //Local variable
    }
}

fn parseIfStatement(self: *Parser) void {
    const if_tok = self.consumeToken(.if_keyword).?;
    const if_node = self.openParent(.If, if_tok.str, @intCast(if_tok.offset));

    self.expectToken(.lparen);
    self.parseExpression();
    self.expectToken(.rparen);

    self.parseStatement();

    if (self.consumeToken(.else_keyword) != null) {
        self.parseStatement();
    }

    self.closeParent(if_node, self.ast.last());
}

fn isEnhancedForLoop(self: *Parser) bool {
    // Look ahead to detect enhanced for by searching for a colon at paren depth 0
    // Limited to 30 tokens ahead to avoid fuel exhaustion
    var offset: usize = 0;
    var paren_depth: u32 = 0;
    while (offset < 30) {
        const tok = self.peekRight(offset);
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

fn parseForStatement(self: *Parser) void {
    const for_tok = self.consumeToken(.for_keyword).?;
    self.expectToken(.lparen);

    // Check if this is a traditional for or enhanced for (for-each)
    // Enhanced for has: Type Identifier : Expression
    // Traditional for has: (init); (cond); (update)

    const is_enhanced_for = self.isEnhancedForLoop();

    if (is_enhanced_for) {
        self.parseEnhancedForStatement(for_tok);
    } else {
        self.parseTraditionalForStatement(for_tok);
    }
}

fn parseTraditionalForStatement(self: *Parser, for_tok: Token) void {
    const for_node = self.openParent(.ForLoop, for_tok.str, @intCast(for_tok.offset));

    // Parse initializer
    if (!self.matchToken(.semicolon)) {
        self.parseInitializer();
    }
    self.expectToken(.semicolon);

    // Parse condition
    if (!self.matchToken(.semicolon)) {
        self.parseCondition();
    }
    self.expectToken(.semicolon);

    // Parse update
    if (!self.matchToken(.rparen)) {
        self.parseUpdate();
    }

    self.expectToken(.rparen);
    self.parseStatement();

    self.closeParent(for_node, self.ast.last());
}

fn parseEnhancedForStatement(self: *Parser, for_tok: Token) void {
    const for_node = self.openParent(.EnhancedForLoop, for_tok.str, @intCast(for_tok.offset));

    // Parse type
    self.parseType();

    // Parse variable name
    const name_tok = self.consumeToken(.identifier) orelse return;
    self.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));

    // Expect colon
    self.expectToken(.colon);

    // Parse iterable expression
    self.parseExpression();

    self.expectToken(.rparen);
    self.parseStatement();

    self.closeParent(for_node, self.ast.last());
}

fn parseInitializer(self: *Parser) void {
    // Check if this is a variable declaration or expression
    // Need to check for type followed by identifier (or type followed by [] and then identifier)
    var is_declaration = false;

    if (self.peek().isTypeOrIdentifier()) {
        const next_tok = self.peekRight(1);
        // Check: type identifier, or type [] identifier, or type [] [] identifier, etc.
        if (next_tok.type == .lbracket) {
            // Look further ahead for an identifier after the brackets
            var lookahead: usize = 1;
            while (lookahead < 10 and self.peekRight(lookahead).type == .lbracket) {
                lookahead += 2; // skip [ and ]
                if (self.peekRight(lookahead).type != .rbracket) break;
                lookahead += 1;
            }
            // Check if we found an identifier after the brackets
            if (self.peekRight(lookahead).type == .identifier) {
                is_declaration = true;
            }
        } else if (next_tok.isTypeOrIdentifier()) {
            is_declaration = true;
        }
    }

    if (is_declaration) {
        // Local variable declaration
        const stmt_node = self.openParent(.Statement, .empty, @intCast(self.peek().offset));
        self.parseType();
        const name_tok = self.consumeToken(.identifier).?;
        self.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));

        if (self.matchToken(.equal)) {
            self.parseExpression();
        }
        self.closeParent(stmt_node, self.ast.last());
    } else {
        // Expression
        const stmt_node = self.openParent(.Statement, .empty, @intCast(self.peek().offset));
        self.parseExpression();
        self.closeParent(stmt_node, self.ast.last());
    }
}

fn parseCondition(self: *Parser) void {
    self.parseExpression();
}

fn parseUpdate(self: *Parser) void {
    const stmt_node = self.openParent(.Statement, .empty, @intCast(self.peek().offset));
    self.parseExpression();
    self.closeParent(stmt_node, self.ast.last());
}

fn parseWhileStatement(self: *Parser) void {
    const while_tok = self.consumeToken(.while_keyword).?;
    const while_node = self.openParent(.WhileLoop, while_tok.str, @intCast(while_tok.offset));

    self.expectToken(.lparen);
    self.parseExpression();
    self.expectToken(.rparen);

    self.parseStatement();
    self.closeParent(while_node, self.ast.last());
}

fn parseDoWhileStatement(self: *Parser) void {
    const do_tok = self.consumeToken(.do_keyword).?;
    const do_node = self.openParent(.DoWhileLoop, do_tok.str, @intCast(do_tok.offset));

    self.parseStatement();

    self.expectToken(.while_keyword);
    self.expectToken(.lparen);
    self.parseExpression();
    self.expectToken(.rparen);
    self.expectToken(.semicolon);
    self.closeParent(do_node, self.ast.last());
}

fn parseSwitchStatement(self: *Parser) void {
    const switch_tok = self.consumeToken(.switch_keyword).?;
    const switch_node = self.openParent(.Switch, switch_tok.str, @intCast(switch_tok.offset));

    self.expectToken(.lparen);
    self.parseExpression();
    self.expectToken(.rparen);

    self.expectToken(.lcurly);

    while (!self.matchToken(.rcurly) and self.peek().type != .eof) {
        if (self.matchToken(.case_keyword)) {
            const case_tok = self.consumeToken(.case_keyword).?;
            const case_node = self.openParent(.CaseBlock, case_tok.str, @intCast(case_tok.offset));

            self.parseExpression();
            self.expectToken(.colon);

            while (!self.matchToken(.case_keyword) and !self.matchToken(.default_keyword) and !self.matchToken(.rcurly) and self.peek().type != .eof) {
                self.parseStatement();
            }

            self.closeParent(case_node, self.ast.last());
        } else if (self.matchToken(.default_keyword)) {
            const default_tok = self.consumeToken(.default_keyword).?;
            const default_node = self.openParent(.DefaultBlock, default_tok.str, @intCast(default_tok.offset));

            self.expectToken(.colon);
            while (!self.matchToken(.case_keyword) and !self.matchToken(.default_keyword) and !self.matchToken(.rcurly) and self.peek().type != .eof) {
                self.parseStatement();
            }
            self.closeParent(default_node, self.ast.last());
        } else {
            self.advance();
        }
    }

    self.expectToken(.rcurly);
    self.closeParent(switch_node, self.ast.last());
}

fn parseTryStatement(self: *Parser) void {
    const try_tok = self.consumeToken(.try_keyword).?;
    const try_node = self.openParent(.Try, try_tok.str, @intCast(try_tok.offset));

    self.parseBlock();

    while (self.matchToken(.catch_keyword)) {
        const catch_tok = self.consumeToken(.catch_keyword).?;
        const catch_node = self.openParent(.CatchBlock, catch_tok.str, @intCast(catch_tok.offset));

        self.expectToken(.lparen);
        self.parseType();

        if (self.consumeToken(.identifier)) |param_tok| {
            self.addSibling(.Parameter, param_tok.str, @intCast(param_tok.offset));
        }
        self.expectToken(.rparen);

        self.parseBlock();

        self.closeParent(catch_node, self.ast.last());
    }

    if (self.consumeToken(.finally_keyword)) |finally_tok| {
        const finally_node = self.openParent(.FinallyBlock, finally_tok.str, @intCast(finally_tok.offset));
        self.parseBlock();
        self.closeParent(finally_node, self.ast.last());
    }
    self.closeParent(try_node, self.ast.last());
}

fn parseSynchronizedStatement(self: *Parser) void {
    const sync_tok = self.consumeToken(.synchronized_keyword).?;
    const sync_node = self.openParent(.Synchronized, sync_tok.str, @intCast(sync_tok.offset));

    self.expectToken(.lparen);
    self.parseExpression();
    self.expectToken(.rparen);

    self.parseBlock();

    self.closeParent(sync_node, self.ast.last());
}

fn looksLikeTypeDeclaration(self: *Parser) bool {
    // Check if tokens ahead look like a type declaration
    // Handles: Type id, Type<> id, Type.Type<> id, Type[] id, etc.
    if (!self.peek().isTypeOrIdentifier()) {
        return false;
    }

    var offset: usize = 1;

    // Skip past qualified names (java.util.List)
    while (offset < 10) {
        const tok = self.peekRight(offset);
        if (tok.type == .dot) {
            offset += 1;
            if (offset < 10 and self.peekRight(offset).isTypeOrIdentifier()) {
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
        const tok = self.peekRight(offset);

        // Handle generics: Type<...>
        if (tok.type == .lessthan) {
            return true; // Generic type with variable declaration
        }

        // Handle arrays: Type[] or Type[][] etc.
        if (tok.type == .lbracket) {
            // Skip past array brackets
            var arr_offset = offset;
            while (arr_offset < 10 and self.peekRight(arr_offset).type == .lbracket) {
                arr_offset += 1;
                if (arr_offset < 10 and self.peekRight(arr_offset).type == .rbracket) {
                    arr_offset += 1;
                } else {
                    return false; // Malformed array
                }
            }
            // Check for identifier after the brackets
            if (arr_offset < 10 and self.peekRight(arr_offset).isTypeOrIdentifier()) {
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

fn parseAssignment(self: *Parser) void {
    // Check if this looks like a local variable declaration
    // (type followed by identifier, but NOT a function call like foo())
    // Also check for generics: Type<...> identifier
    if (self.looksLikeTypeDeclaration()) {

        // Open Statement node for the entire variable declaration
        const expr_node = self.openParent(.Statement, .empty, @intCast(self.peek().offset));

        // Try to parse as type
        self.parseType();

        // This is a variable declaration
        // Remember the type node before consuming the identifier
        const type_node_idx = self.ast.last();

        // Parse variable name
        const name_tok = self.consumeToken(.identifier).?;
        self.addSibling(.LocalVariableDeclaration, name_tok.str, @intCast(name_tok.offset));

        // Handle array brackets after identifier (e.g., String names[])
        if (self.peek().type == .lbracket) {
            while (self.peek().type == .lbracket) {
                self.advance();
                self.expectToken(.rbracket);
            }
            // Change the type node to ArrayType
            const type_idx = @intFromEnum(type_node_idx);
            const tag = self.ast.nodes.items(.tag)[type_idx];
            if (tag == .Type) {
                self.ast.nodes.items(.tag)[type_idx] = .ArrayType;
            }
        }

        // Optional initializer - parse the full expression (including assignment)
        if (self.matchToken(.equal)) {
            self.advance(); // consume =
            // Add BinaryOp for the assignment
            self.addSibling(.BinaryOp, self.tokens.tokens.items[self.tokens.index - 1].str, @intCast(self.tokens.tokens.items[self.tokens.index - 1].offset));

            // Check if this is an array initializer {1, 2, 3}
            if (self.matchToken(.lcurly)) {
                const init_node = self.openParent(.ArrayInitializer, StringHandle.empty, @intCast(self.peek().offset));
                self.advance(); // consume {
                // Parse array elements
                if (!self.matchToken(.rcurly)) {
                    self.parseExpression();
                    while (self.matchToken(.comma)) {
                        self.advance();
                        if (self.matchToken(.rcurly)) break; // trailing comma
                        self.parseExpression();
                    }
                }
                self.expectToken(.rcurly);
                self.closeParent(init_node, self.ast.last());
            } else {
                self.parseExpression();
            }
        }

        self.expectToken(.semicolon);
        self.closeParent(expr_node, self.ast.last());
        return;
    }

    const expr_node = self.openParent(.Statement, .empty, @intCast(self.peek().offset));
    self.parseExpression();
    self.expectToken(.semicolon);
    self.closeParent(expr_node, self.ast.last());
}

fn parseExpression(self: *Parser) void {
    self.parseTernaryExpr();

    // Assignment operators
    if (self.peek().isAssignment()) {
        const op_tok = self.peek();
        self.advance();
        self.addSibling(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseTernaryExpr();
    }
}

fn parseTernaryExpr(self: *Parser) void {
    self.parseOrExpr();

    if (self.matchToken(.question)) {
        const op_tok = self.consumeToken(.question).?;
        self.addSibling(.TernaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseExpression();
        self.expectToken(.colon);
        self.parseTernaryExpr();
    }
}

fn parseOrExpr(self: *Parser) void {
    self.parseAndExpr();

    while (self.matchToken(.pipepipe)) {
        const op_tok = self.consumeToken(.pipepipe).?;
        self.addSibling(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseAndExpr();
    }
}

fn parseAndExpr(self: *Parser) void {
    self.parseEqualityExpr();

    if (self.consumeToken(.ampersandampersand)) |op_token| {
        self.addSibling(.BinaryOp, op_token.str, @intCast(op_token.offset));
        self.parseEqualityExpr();
    }
}

fn parseEqualityExpr(self: *Parser) void {
    self.parseRelationalExpr();

    const tok_type = self.peek().type;
    if (tok_type == .equalequal or tok_type == .notequal) {
        const op_tok = self.peek();
        self.advance();
        self.addSibling(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseRelationalExpr();
    }
}

fn parseRelationalExpr(self: *Parser) void {
    self.parseAdditiveExpr();

    while (true) {
        const tok_type = self.peek().type;
        if (tok_type != .lessthan and tok_type != .greaterthan and
            tok_type != .lessthanorequal and tok_type != .greaterthanorequal and
            tok_type != .instanceof_keyword) break;

        const op_tok = self.peek();
        self.advance();
        if (op_tok.type == .instanceof_keyword) {
            const instanceof_node = self.openParent(.InstanceofExpression, op_tok.str, @intCast(op_tok.offset));
            self.parseType();
            self.closeParent(instanceof_node, self.ast.last());
        } else {
            self.addSibling(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
            self.parseAdditiveExpr();
        }
    }
}

fn parseAdditiveExpr(self: *Parser) void {
    self.parseMultiplicativeExpr();

    while (true) {
        const tok_type = self.peek().type;
        if (tok_type != .plus and tok_type != .minus) break;

        const op_tok = self.peek();
        self.advance();
        self.addSibling(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseMultiplicativeExpr();
    }
}

fn parseMultiplicativeExpr(self: *Parser) void {
    self.parseUnaryExpr();

    while (true) {
        const tok_type = self.peek().type;
        if (tok_type != .star and tok_type != .slash and tok_type != .percent) break;

        const op_tok = self.peek();
        self.advance();
        self.addSibling(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseUnaryExpr();
    }
}

fn parseUnaryExpr(self: *Parser) void {
    const tok_type = self.peek().type;
    if (tok_type == .bang or tok_type == .minus or tok_type == .plus or
        tok_type == .plusplus or tok_type == .minusminus)
    {
        const op_tok = self.peek();
        self.advance();
        self.addSibling(.UnaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseUnaryExpr();
        return;
    }

    if (self.matchToken(.lparen)) {
        self.advance();

        // Cast expression: (Type) expr
        if (self.peek().isTypeOrIdentifier() and self.peekRight(1).type == .rparen) {
            const cast_type_token = self.peek();
            const cast_node = self.openParent(.CastExpression, cast_type_token.str, @intCast(cast_type_token.offset));
            self.advance();
            self.advance();
            self.parseUnaryExpr();
            self.closeParent(cast_node, self.ast.last());
            return;
        }
    }

    self.parsePostfixExpr();
}

fn parsePostfixExpr(self: *Parser) void {
    self.parsePrimaryExpr();

    while (true) {
        if (self.matchToken(.dot)) {
            self.advance();
            if (self.consumeToken(.identifier)) |ident| {
                if (self.matchToken(.lparen)) {
                    const method_node = self.openParent(.MethodCall, ident.str, @intCast(ident.offset));
                    self.parseArgumentList();
                    self.closeParent(method_node, self.ast.last());
                } else {
                    self.addSibling(.FieldAccess, ident.str, @intCast(ident.offset));
                }
            }
        } else if (self.matchToken(.lbracket)) {
            const bracket_tok = self.consumeToken(.lbracket).?;
            const access_node = self.openParent(.ArrayAccess, bracket_tok.str, @intCast(bracket_tok.offset));
            self.parseExpression();
            self.expectToken(.rbracket);
            self.closeParent(access_node, self.ast.last());
        } else if (self.matchToken(.lparen)) {
            // Method call on previous expression
            self.advance();
            self.parseArgumentList();
        } else if (self.matchToken(.plusplus) or self.matchToken(.minusminus)) {
            // Postfix ++ or --
            const op_tok = self.peek();
            self.advance();
            self.addSibling(.UnaryOp, op_tok.str, @intCast(op_tok.offset));
        } else {
            break;
        }
    }
}

fn parsePrimaryExpr(self: *Parser) void {
    const tok = self.peek();
    if (tok.type == .eof) return;

    switch (tok.type) {
        .number, .number_long, .number_double, .number_float => {
            self.advance();
            self.addSibling(.Literal, tok.str, @intCast(tok.offset));
        },
        .doublequote => {
            self.advance();
            if (self.matchToken(.string_literal)) {
                const str_tok = self.peek();
                self.addSibling(.Literal, str_tok.str, @intCast(str_tok.offset));
                self.advance();
            }
        },
        .singlequote => {
            self.advance();
            if (self.matchToken(.char_literal)) {
                const char_tok = self.peek();
                self.addSibling(.Literal, char_tok.str, @intCast(char_tok.offset));
                self.advance();
            }
        },
        .string_literal => {
            self.addSibling(.Literal, tok.str, @intCast(tok.offset));
            self.advance();
        },
        .char_literal => {
            self.addSibling(.Literal, tok.str, @intCast(tok.offset));
            self.advance();
        },
        .null_literal => {
            self.addSibling(.Literal, tok.str, @intCast(tok.offset));
            self.advance();
        },
        .this_keyword => {
            self.advance();
            self.addSibling(.ThisExpression, tok.str, @intCast(tok.offset));
        },
        .super_keyword => {
            self.advance();
            self.addSibling(.SuperExpression, tok.str, @intCast(tok.offset));
        },
        .new_keyword => {
            self.advance();
            const new_node = self.openParent(.NewExpression, tok.str, @intCast(tok.offset));

            // Parse type without consuming array dimensions
            const type_node_before = self.ast.last();
            self.parseTypeWithoutArrayDimensions();
            const type_node_after = self.ast.last();

            if (self.matchToken(.lparen)) {
                // Constructor call: new Type(args)
                self.parseArgumentList();
            } else if (self.matchToken(.lbracket)) {
                // Array creation: new Type[size]
                // Handle array dimensions and convert type to ArrayType
                while (self.matchToken(.lbracket)) {
                    self.advance();
                    // Check if this is just empty brackets (no size) or has a size expression
                    if (!self.matchToken(.rbracket)) {
                        self.parseExpression();
                    }
                    self.expectToken(.rbracket);
                }
                // Convert the Type node to ArrayType (it was just added by parseTypeWithoutArrayDimensions)
                if (@intFromEnum(type_node_before) < @intFromEnum(type_node_after)) {
                    const type_node_idx = @intFromEnum(type_node_after);
                    const type_tag = self.ast.nodes.items(.tag)[type_node_idx];
                    if (type_tag == .Type or type_tag == .GenericType) {
                        self.ast.nodes.items(.tag)[type_node_idx] = .ArrayType;
                    }
                }
            }

            // Check for array initializer or anonymous class body
            if (self.matchToken(.lcurly)) {
                if (self.peekLeft(1).type == .rbracket) {
                    // Parse array initializer: new Type[] { expr, expr, ... }
                    const init_node = self.openParent(.ArrayInitializer, StringHandle.empty, @intCast(self.peek().offset));
                    self.expectToken(.lcurly);

                    if (!self.matchToken(.rcurly)) {
                        self.parseExpression();
                        while (self.matchToken(.comma)) {
                            self.advance();
                            if (self.matchToken(.rcurly)) break; // trailing comma
                            self.parseExpression();
                        }
                    }

                    self.expectToken(.rcurly);
                    self.closeParent(init_node, self.ast.last());
                } else {
                    // Parse anonymous class body
                    const anon_node = self.openParent(.AnonymousClass, StringHandle.empty, @intCast(self.peek().offset));
                    self.expectToken(.lcurly);
                    self.parseClassMembers();
                    self.expectToken(.rcurly);
                    self.closeParent(anon_node, self.ast.last());
                }
            }

            self.closeParent(new_node, self.ast.last());
        },
        .lparen => {
            // Parenthesized expression
            self.advance();
            self.parseExpression();
            self.expectToken(.rparen);
        },
        .bool_literal_true, .bool_literal_false => {
            self.advance();
            self.addSibling(.Literal, tok.str, @intCast(tok.offset));
        },
        .identifier => {
            self.advance();
            if (self.matchToken(.lparen)) {
                // Function call
                const method_node = self.openParent(.MethodCall, tok.str, @intCast(tok.offset));
                self.parseArgumentList();
                self.closeParent(method_node, self.ast.last());
            } else {
                self.addSibling(.Identifier, tok.str, @intCast(tok.offset));
            }
        },
        else => {},
    }
}

fn parseArgumentList(self: *Parser) void {
    self.expectToken(.lparen);

    if (!self.matchToken(.rparen)) {
        self.parseExpression();

        while (self.consumeToken(.comma) != null) {
            self.parseExpression();
        }
    }

    self.expectToken(.rparen);
}

/// Parse type without consuming array dimension brackets
/// Used for new expressions where we need to handle [size] separately
fn parseTypeWithoutArrayDimensions(self: *Parser) void {
    var type_str: ?StringHandle = null;
    var type_offset: u32 = 0;

    if (self.isTypeKeyword()) {
        const tok = self.peek();
        type_str = tok.str;
        type_offset = @intCast(tok.offset);
        self.advance();
    } else if (self.matchToken(.identifier)) {
        // Reference type (could be qualified)
        const first = self.consumeToken(.identifier).?;
        type_str = first.str;
        type_offset = @intCast(first.offset);

        // Handle qualified types like java.util.List
        while (self.matchToken(.dot)) {
            self.advance();
            if (self.matchToken(.identifier)) {
                const last = self.consumeToken(.identifier).?;
                type_str = last.str;
                type_offset = @intCast(last.offset);
            }
        }
    } else if (self.matchToken(.void_keyword)) {
        const tok = self.consumeToken(.void_keyword).?;
        type_str = tok.str;
        type_offset = @intCast(tok.offset);
    } else {
        return;
    }

    // Handle generic type parameters <...>
    if (self.matchToken(.lessthan)) {
        const generic_node = self.openParent(.GenericType, type_str orelse .empty, type_offset);

        self.advance();
        // Parse generic type parameters
        var depth: u32 = 1;
        var last_type_str: ?StringHandle = null;
        var last_type_offset: u32 = 0;

        while (depth > 0 and self.peek().type != .eof) {
            const tok_type = self.peek().type;
            const tok = self.peek();

            // Parse type parameters as identifiers/types
            if (tok_type == .identifier) {
                // Track the last identifier (in case of qualified names)
                last_type_str = tok.str;
                last_type_offset = @intCast(tok.offset);
                self.advance();
            } else if (tok_type == .dot) {
                // Skip dots in qualified names within generics
                self.advance();
            } else if (tok_type == .comma) {
                // Comma signals end of this type parameter
                if (last_type_str) |str| {
                    self.addSibling(.Type, str, last_type_offset);
                    last_type_str = null;
                }
                self.advance();
            } else if (tok_type == .lessthan) {
                depth += 1;
                self.advance();
            } else if (tok_type == .greaterthan) {
                depth -= 1;
                if (depth == 0) {
                    // Add the last type parameter before closing
                    if (last_type_str) |str| {
                        self.addSibling(.Type, str, last_type_offset);
                    }
                    self.advance();
                    break;
                }
                self.advance();
            } else {
                self.advance();
            }
        }

        self.closeParent(generic_node, self.ast.last());
    } else if (type_str) |str| {
        self.addSibling(.Type, str, type_offset);
    }
    // Note: Do NOT consume array brackets here - let caller handle them
}

fn parseType(self: *Parser) void {
    var type_str: ?StringHandle = null;
    var type_offset: u32 = 0;

    if (self.isTypeKeyword()) {
        const tok = self.peek();
        type_str = tok.str;
        type_offset = @intCast(tok.offset);
        self.advance();
    } else if (self.matchToken(.identifier)) {
        // Reference type (could be qualified)
        const first = self.consumeToken(.identifier).?;
        type_str = first.str;
        type_offset = @intCast(first.offset);

        // Handle qualified types like java.util.List
        while (self.matchToken(.dot)) {
            self.advance();
            if (self.matchToken(.identifier)) {
                const last = self.consumeToken(.identifier).?;
                type_str = last.str;
                type_offset = @intCast(last.offset);
            }
        }
    } else {
        return;
    }

    // Handle generic type parameters <...>
    if (self.matchToken(.lessthan)) {
        const generic_node = self.openParent(.GenericType, type_str orelse .empty, type_offset);

        self.advance();
        // Parse generic type parameters
        var depth: u32 = 1;
        var last_type_str: ?StringHandle = null;
        var last_type_offset: u32 = 0;

        while (depth > 0 and self.peek().type != .eof) {
            const tok_type = self.peek().type;
            const tok = self.peek();

            // Parse type parameters as identifiers/types
            if (tok_type == .identifier) {
                // Track the last identifier (in case of qualified names)
                last_type_str = tok.str;
                last_type_offset = @intCast(tok.offset);
                self.advance();
            } else if (tok_type == .dot) {
                // Skip dots in qualified names within generics
                self.advance();
            } else if (tok_type == .comma) {
                // Comma signals end of this type parameter
                if (last_type_str) |str| {
                    self.addSibling(.Type, str, last_type_offset);
                    last_type_str = null;
                }
                self.advance();
            } else if (tok_type == .lessthan) {
                depth += 1;
                self.advance();
            } else if (tok_type == .greaterthan) {
                depth -= 1;
                if (depth == 0) {
                    // Add the last type parameter before closing
                    if (last_type_str) |str| {
                        self.addSibling(.Type, str, last_type_offset);
                    }
                    self.advance();
                    break;
                }
                self.advance();
            } else {
                self.advance();
            }
        }

        self.closeParent(generic_node, self.ast.last());
    } else if (type_str) |str| {
        self.addSibling(.Type, str, type_offset);
    }

    // Handle array brackets - change Type to ArrayType if present
    if (self.peek().type == .lbracket) {
        while (self.peek().type == .lbracket) {
            self.advance();
            self.expectToken(.rbracket);
        }
        // Change the last node tag from Type to ArrayType
        if (self.ast.nodes.len > 0) {
            const last_node_idx = @intFromEnum(self.ast.last());
            const last_tag = self.ast.nodes.items(.tag)[last_node_idx];
            if (last_tag == .Type) {
                self.ast.nodes.items(.tag)[last_node_idx] = .ArrayType;
            }
        }
    }
}

fn parseInterfaceDeclaration(self: *Parser, mods: Modifiers) void {
    self.expectToken(.interface_keyword);

    const name_tok = self.consumeToken(.identifier) orelse return;
    const tag = mods.getInterfaceTag();
    const iface_node = self.openParent(tag, name_tok.str, @intCast(name_tok.offset));

    // Optional: extends clause (interfaces can extend multiple interfaces)
    if (self.consumeToken(.extends_keyword)) |extends_tok| {
        const extends_node = self.openParent(.Extends, extends_tok.str, @intCast(extends_tok.offset));
        self.parseQualifiedName();
        while (self.consumeToken(.comma) != null) {
            self.parseQualifiedName();
        }
        self.closeParent(extends_node, self.ast.last());
    }

    self.parseClassBody();
    self.closeParent(iface_node, self.ast.last());
}

fn parseEnumDeclaration(self: *Parser, mods: Modifiers) void {
    self.expectToken(.enum_keyword);

    const name_tok = self.consumeToken(.identifier) orelse return;
    const tag = mods.getEnumTag();
    const enum_node = self.openParent(tag, name_tok.str, @intCast(name_tok.offset));

    // Optional: implements clause
    if (self.consumeToken(.implements_keyword)) |implements_tok| {
        const implements_node = self.openParent(.Implements, implements_tok.str, @intCast(implements_tok.offset));
        self.parseQualifiedName();
        while (self.consumeToken(.comma) != null) {
            self.parseQualifiedName();
        }
        self.closeParent(implements_node, self.ast.last());
    }

    self.expectToken(.lcurly);

    // Parse enum constants (comma-separated identifiers before any semicolon or method)
    while (self.matchToken(.identifier)) {
        const const_tok = self.consumeToken(.identifier).?;
        self.addSibling(.EnumConstant, const_tok.str, @intCast(const_tok.offset));

        if (self.consumeToken(.comma) == null) break;
    }

    // Optional semicolon followed by class body members
    if (self.consumeToken(.semicolon) != null) {
        while (!self.matchToken(.rcurly) and self.peek().type != .eof) {
            self.parseClassMember();
        }
    }
    self.expectToken(.rcurly);

    self.closeParent(enum_node, self.ast.last());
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

    fn getClassTag(self: Modifiers) Ast.Tag {
        if (self.is_public) {
            return if (self.is_abstract) .PublicAbstractClassDecl else .PublicClassDecl;
        } else if (self.is_private) {
            return if (self.is_abstract) .PrivateAbstractClassDecl else .PrivateClassDecl;
        } else if (self.is_protected) {
            return if (self.is_abstract) .ProtectedAbstractClassDecl else .ProtectedClassDecl;
        } else {
            return if (self.is_abstract) .DefaultAbstractClassDecl else .DefaultClassDecl;
        }
    }

    fn getInterfaceTag(self: Modifiers) Ast.Tag {
        if (self.is_public) {
            return if (self.is_abstract) .PublicAbstractInterfaceDecl else .PublicInterfaceDecl;
        } else if (self.is_private) {
            return if (self.is_abstract) .PrivateAbstractInterfaceDecl else .PrivateInterfaceDecl;
        } else if (self.is_protected) {
            return if (self.is_abstract) .ProtectedAbstractInterfaceDecl else .ProtectedInterfaceDecl;
        } else {
            return if (self.is_abstract) .DefaultAbstractInterfaceDecl else .DefaultInterfaceDecl;
        }
    }

    fn getEnumTag(self: Modifiers) Ast.Tag {
        if (self.is_public) {
            return .PublicEnumDecl;
        } else if (self.is_private) {
            return .PrivateEnumDecl;
        } else if (self.is_protected) {
            return .ProtectedEnumDecl;
        } else {
            return .DefaultEnumDecl;
        }
    }

    fn getMethodTag(self: Modifiers) Ast.Tag {
        if (self.is_public) {
            return if (self.is_static) .PublicStaticMethodDecl else if (self.is_abstract) .PublicAbstractMethodDecl else .PublicMethodDecl;
        } else if (self.is_private) {
            return if (self.is_static) .PrivateStaticMethodDecl else if (self.is_abstract) .PrivateAbstractMethodDecl else .PrivateMethodDecl;
        } else if (self.is_protected) {
            return if (self.is_static) .ProtectedStaticMethodDecl else if (self.is_abstract) .ProtectedAbstractMethodDecl else .ProtectedMethodDecl;
        } else {
            return if (self.is_static) .DefaultStaticMethodDecl else if (self.is_abstract) .DefaultAbstractMethodDecl else .DefaultMethodDecl;
        }
    }

    fn getFieldTag(self: Modifiers) Ast.Tag {
        if (self.is_public) {
            return if (self.is_static) .PublicStaticFieldDecl else if (self.is_abstract) .PublicAbstractFieldDecl else .PublicFieldDecl;
        } else if (self.is_private) {
            return if (self.is_static) .PrivateStaticFieldDecl else if (self.is_abstract) .PrivateAbstractFieldDecl else .PrivateFieldDecl;
        } else if (self.is_protected) {
            return if (self.is_static) .ProtectedStaticFieldDecl else if (self.is_abstract) .ProtectedAbstractFieldDecl else .ProtectedFieldDecl;
        } else {
            return if (self.is_static) .DefaultStaticFieldDecl else if (self.is_abstract) .DefaultAbstractFieldDecl else .DefaultFieldDecl;
        }
    }
};

fn collectModifiers(self: *Parser) Modifiers {
    var mods: Modifiers = .{};
    while (true) {
        const token = self.peek();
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
        self.advance();
    }
    return mods;
}

/// Lookahead to determine if a brace block is an array initializer or anonymous class body.
/// Array initializer: new int[] { 1, 2, 3 }
/// Anonymous class: new Type() { @Override void method() {} }
/// Key difference: array initializers contain expressions separated by commas/closing brace.
/// Anonymous classes contain member declarations (which may have modifiers/types).
fn isArrayInitializerBlock(self: *Parser) bool {
    // We're currently at '{'
    if (!self.matchToken(.lcurly)) {
        return false;
    }

    // Check first token after '{'
    const first_tok_offset: usize = 1;
    const first_tok = self.tokens.peekRight(first_tok_offset);

    // Empty braces {} - treat as array initializer
    if (first_tok.type == .rcurly) {
        return true;
    }

    // Tokens that unambiguously indicate class member declarations
    switch (first_tok.type) {
        .public_keyword,
        .private_keyword,
        .protected_keyword,
        .static_keyword,
        .final_keyword,
        .abstract_keyword,
        .synchronized_keyword,
        .volatile_keyword,
        .transient_keyword,
        .strictfp_keyword,
        .native_keyword,
        .default_keyword,
        .at,
        => return false,
    }

    // Scan a limited window ahead to look for distinguishing patterns
    // We look for commas (array), or patterns suggesting methods/fields (class)
    // Limit scan to 30 tokens ahead to avoid excessive lookahead

    var depth: u32 = 1;
    var offset: usize = 1;
    var found_comma = false;
    var last_tok_type: Tokenizer.TokenType = first_tok.type;

    while (depth > 0 and offset < 30) {
        const tok = self.tokens.peekRight(offset);

        if (tok.type == .eof) {
            break;
        }

        switch (tok.type) {
            .lcurly => {
                depth += 1;
            },
            .rcurly => {
                depth -= 1;
            },
            .comma => {
                // Comma strongly suggests array initializer
                if (depth == 1) {
                    found_comma = true;
                }
            },
            .lparen => {
                // Parentheses after 'new' suggest constructor call (array element), not method declaration
                // Method declarations typically come after modifiers or types, not 'new'
                // Only return false if we see a method-like pattern: ( without 'new' nearby
                if (depth == 1 and !found_comma and last_tok_type != .new_keyword) {
                    return false;
                }
            },
            else => {},
        }

        last_tok_type = tok.type;
        offset += 1;
    }

    return found_comma;
}

fn isTypeKeyword(self: *Parser) bool {
    const tok = self.peek();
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

fn parseQualifiedName(self: *Parser) void {
    const first = self.consumeToken(.identifier) orelse return;
    self.addSibling(.Identifier, first.str, @intCast(first.offset));

    while (self.matchToken(.dot)) {
        self.advance();
        if (self.consumeToken(.identifier)) |ident| {
            self.addSibling(.Identifier, ident.str, @intCast(ident.offset));
        } else if (self.consumeToken(.star)) |star| {
            self.addSibling(.Identifier, star.str, @intCast(star.offset));
            break;
        } else {
            break;
        }
    }
    return;
}

/// Parse qualified name with optional generic type parameters
/// Example: java.util.HashMap<String, Integer>
fn parseQualifiedNameWithGenerics(self: *Parser) void {
    const first = self.consumeToken(.identifier) orelse return;
    self.addSibling(.Identifier, first.str, @intCast(first.offset));
    var last_ident = first;
    var last_offset: u32 = @intCast(first.offset);

    while (self.matchToken(.dot)) {
        self.advance();
        if (self.consumeToken(.identifier)) |ident| {
            self.addSibling(.Identifier, ident.str, @intCast(ident.offset));
            last_ident = ident;
            last_offset = @intCast(ident.offset);
        } else if (self.consumeToken(.star)) |star| {
            self.addSibling(.Identifier, star.str, @intCast(star.offset));
            break;
        } else {
            break;
        }
    }

    // Check for generic type parameters <...>
    if (self.matchToken(.lessthan)) {
        // We need to convert the last Identifier to a GenericType
        const last_node_idx = @intFromEnum(self.ast.last());
        const last_tag = self.ast.nodes.items(.tag)[last_node_idx];

        if (last_tag == .Identifier) {
            // Change last Identifier to be the parent of a GenericType
            self.ast.nodes.items(.tag)[last_node_idx] = .GenericType;
            const generic_parent = @as(NodeIndex, @enumFromInt(last_node_idx));

            self.advance();
            // Parse generic type parameters
            var depth: u32 = 1;
            var last_type_str: ?StringHandle = null;
            var last_type_offset: u32 = 0;

            while (depth > 0 and self.peek().type != .eof) {
                const tok_type = self.peek().type;
                const tok = self.peek();

                // Parse type parameters as identifiers/types
                if (tok_type == .identifier) {
                    // Track the last identifier (in case of qualified names)
                    last_type_str = tok.str;
                    last_type_offset = @intCast(tok.offset);
                    self.advance();
                } else if (tok_type == .dot) {
                    // Skip dots in qualified names within generics
                    self.advance();
                } else if (tok_type == .comma) {
                    // Comma signals end of this type parameter
                    if (last_type_str) |str| {
                        self.addSibling(.Type, str, last_type_offset);
                        last_type_str = null;
                    }
                    self.advance();
                } else if (tok_type == .lessthan) {
                    depth += 1;
                    self.advance();
                } else if (tok_type == .greaterthan) {
                    depth -= 1;
                    if (depth == 0) {
                        // Add the last type parameter before closing
                        if (last_type_str) |str| {
                            self.addSibling(.Type, str, last_type_offset);
                        }
                        self.advance();
                        break;
                    }
                    self.advance();
                } else {
                    self.advance();
                }
            }

            self.closeParent(generic_parent, self.ast.last());
        }
    }
}
