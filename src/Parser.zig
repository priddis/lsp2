const std = @import("std");
const StringTable = @import("StringTable.zig");
const StringHandle = StringTable.StringHandle;
const Tokenizer = @import("Tokenizer.zig");
const Token = Tokenizer.Token;
const TokenList = Tokenizer.TokenList;
const Ast = @import("Ast.zig");
const NodeIndex = Ast.NodeIndex;

const Parser = @This();

gpa: std.mem.Allocator,
tokens: TokenList,
strings: *StringTable,
ast: Ast,

pub fn parse(
    buf: [:0]const u8,
    string_table: *StringTable,
    gpa: std.mem.Allocator,
) !Ast {
    var tokens = try Tokenizer.tokenize(buf, string_table, gpa);
    defer tokens.tokens.deinit(gpa);
    var parser: Parser = .{
        .gpa = gpa,
        .strings = string_table,
        .tokens = tokens,
        .ast = Ast.init(gpa, string_table),
    };
    parser.parseCompilationUnit();
    return parser.ast;
}

fn peek(self: *Parser) ?Token {
    return self.tokens.peek();
}

fn advance(self: *Parser) void {
    self.tokens.advance();
}

fn matchToken(self: *Parser, token_type: Tokenizer.TokenType) bool {
    if (self.peek()) |tok| {
        return tok.type == token_type;
    }
    return false;
}

fn expectToken(self: *Parser, token_type: Tokenizer.TokenType) void {
    if (self.matchToken(token_type)) {
        self.advance();
    }
    return;
}

fn consumeToken(self: *Parser, token_type: Tokenizer.TokenType) ?Token {
    if (self.matchToken(token_type)) {
        const tok = self.peek();
        self.advance();
        return tok;
    }
    return null;
}

fn parseCompilationUnit(self: *Parser) void {
    // Package declaration (optional)
    self.parsePackageDecl();

    // Import declarations (zero or more)
    while (self.matchToken(.import_keyword)) {
        self.parseImportDecl();
    }

    // Type declarations (classes, interfaces, enums)
    while (self.peek() != null) {
        self.parseTypeDeclaration();
    }
}

fn parsePackageDecl(self: *Parser) void {
    if (!self.matchToken(.package_keyword)) return;

    const pkg_tok = self.consumeToken(.package_keyword).?;
    self.ast.addNode(.PackageDecl, pkg_tok.str, @intCast(pkg_tok.offset));
    const pkg_node = self.ast.last();

    self.parseQualifiedName();
    self.ast.connectLastChildNode(pkg_node, self.ast.last());

    self.expectToken(.semicolon);
}

//Returns true when
fn parseImportDecl(self: *Parser) void {
    if (!self.matchToken(.import_keyword)) return;

    const import_tok = self.consumeToken(.import_keyword).?;
    self.ast.addNode(.ImportDecl, import_tok.str, @intCast(import_tok.offset));
    const import_node = self.ast.last();

    // Optional static keyword (consumed but not stored separately)
    if (self.matchToken(.static_keyword)) {
        self.advance();
    }

    self.parseQualifiedName();
    self.ast.connectLastChildNode(import_node, self.ast.last());

    self.expectToken(.semicolon);
}

fn parseTypeDeclaration(self: *Parser) void {
    const mods = self.collectModifiers();

    const tok = self.peek() orelse return;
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
    self.ast.addNode(tag, name_tok.str, @intCast(name_tok.offset));
    const class_node = self.ast.last();

    // Optional: extends clause
    if (self.consumeToken(.extends_keyword) != null) {
        _ = self.parseQualifiedName();
    }

    // Optional: implements clause
    if (self.consumeToken(.implements_keyword) != null) {
        _ = self.parseQualifiedName();
        while (self.consumeToken(.comma) != null) {
            _ = self.parseQualifiedName();
        }
    }

    self.parseClassBody();
    self.ast.connectLastChildNode(class_node, self.ast.last());
}

fn parseClassBody(self: *Parser) void {
    self.expectToken(.lcurly);

    while (!self.matchToken(.rcurly) and self.peek() != null) {
        self.parseClassMember();
    }

    self.expectToken(.rcurly);
}

fn parseClassMember(self: *Parser) void {
    const mods = self.collectModifiers();

    // Check for nested type declarations
    if (self.peek()) |tok| {
        switch (tok.type) {
            .class_keyword => return self.parseClassDeclaration(mods),
            .interface_keyword => return self.parseInterfaceDeclaration(mods),
            .enum_keyword => return self.parseEnumDeclaration(mods),
            else => {},
        }
    }

    // Parse return type (or field type)
    self.parseType();
    if (self.ast.getTag(self.ast.last()) != .Type) {
        return;
    }

    // Get the member name
    const name_tok = self.consumeToken(.identifier) orelse return;

    // Method or constructor: has lparen
    if (self.matchToken(.lparen)) {
        const method_tag = mods.getMethodTag();
        self.ast.addNode(method_tag, name_tok.str, @intCast(name_tok.offset));
        const method_node = self.ast.last();

        self.parseParameterList();

        // Method body or semicolon (abstract/interface methods)
        if (self.matchToken(.lcurly)) {
            self.parseBlock();
        } else {
            self.expectToken(.semicolon);
        }

        self.ast.connectLastChildNode(method_node, self.ast.last());
    } else {
        // Field declaration
        const field_tag = mods.getFieldTag();
        self.ast.addNode(field_tag, name_tok.str, @intCast(name_tok.offset));
        const field_node = self.ast.last();

        // Optional initializer
        if (self.consumeToken(.equal) != null) {
            self.parseExpression();
        }

        self.expectToken(.semicolon);
        self.ast.connectLastChildNode(field_node, self.ast.last());
    }
}

fn parseParameterList(self: *Parser) void {
    self.expectToken(.lparen);

    var param_count: u32 = 0;

    while (!self.matchToken(.rparen) and self.peek() != null) {
        // Parse parameter type
        self.parseType();
        if (self.ast.getTag(self.ast.last()) != .Type) {
            break;
        }

        // Parse parameter name
        if (self.consumeToken(.identifier)) |param_tok| {
            self.ast.addNode(.Parameter, param_tok.str, @intCast(param_tok.offset));
            param_count += 1;
        }

        // Handle varargs
        while (self.matchToken(.lbracket)) {
            self.advance();
            self.expectToken(.rbracket);
        }

        if (self.consumeToken(.comma) == null) break;
    }

    self.expectToken(.rparen);
}

fn parseBlock(self: *Parser) void {
    const block_tok = self.consumeToken(.lcurly) orelse return;
    self.ast.addNode(.Block, block_tok.str, @intCast(block_tok.offset));
    const block_node = self.ast.last();

    while (!self.matchToken(.rcurly) and self.peek() != null) {
        self.parseStatement();
    }

    self.expectToken(.rcurly);
    self.ast.connectLastChildNode(block_node, self.ast.last());
}

fn parseStatement(self: *Parser) void {
    const tok = self.peek() orelse return;

    switch (tok.type) {
        .lcurly => self.parseBlock(),
        .if_keyword => self.parseIfStatement(),
        .for_keyword => self.parseForStatement(),
        .while_keyword => self.parseWhileStatement(),
        .do_keyword => self.parseDoWhileStatement(),
        .switch_keyword => self.parseSwitchStatement(),
        .return_keyword => {
            const ret_tok = self.consumeToken(.return_keyword).?;
            self.ast.addNode(.ReturnStatement, ret_tok.str, @intCast(ret_tok.offset));
            const ret_node = self.ast.last();

            if (!self.matchToken(.semicolon)) {
                self.parseExpression();
            }
            self.expectToken(.semicolon);

            self.ast.connectLastChildNode(ret_node, self.ast.last());
        },
        .try_keyword => self.parseTryStatement(),
        .throw_keyword => {
            const throw_tok = self.consumeToken(.throw_keyword).?;
            self.ast.addNode(.ThrowStatement, throw_tok.str, @intCast(throw_tok.offset));
            const throw_node = self.ast.last();

            self.parseExpression();
            self.expectToken(.semicolon);

            self.ast.connectLastChildNode(throw_node, self.ast.last());
        },
        .break_keyword => {
            const break_tok = self.consumeToken(.break_keyword).?;
            self.ast.addNode(.BreakStatement, break_tok.str, @intCast(break_tok.offset));
            self.expectToken(.semicolon);
        },
        .continue_keyword => {
            const cont_tok = self.consumeToken(.continue_keyword).?;
            self.ast.addNode(.ContinueStatement, cont_tok.str, @intCast(cont_tok.offset));
            self.expectToken(.semicolon);
        },
        .assert_keyword => {
            const assert_tok = self.consumeToken(.assert_keyword).?;
            self.ast.addNode(.AssertStatement, assert_tok.str, @intCast(assert_tok.offset));
            const assert_node = self.ast.last();

            self.parseExpression();
            self.expectToken(.semicolon);

            self.ast.connectLastChildNode(assert_node, self.ast.last());
        },
        .synchronized_keyword => self.parseSynchronizedStatement(),
        else => self.parseExpressionStatement(), //Local variable
    }
}

fn parseIfStatement(self: *Parser) void {
    const if_tok = self.consumeToken(.if_keyword).?;
    self.ast.addNode(.IfStatement, if_tok.str, @intCast(if_tok.offset));
    const if_node = self.ast.last();

    self.expectToken(.lparen);
    self.parseExpression();
    self.expectToken(.rparen);

    self.parseStatement();

    if (self.consumeToken(.else_keyword) != null) {
        self.parseStatement();
    }

    self.ast.connectLastChildNode(if_node, self.ast.last());
}

fn parseForStatement(self: *Parser) void {
    const for_tok = self.consumeToken(.for_keyword).?;
    self.ast.addNode(.ForLoop, for_tok.str, @intCast(for_tok.offset));
    const for_node = self.ast.last();

    self.expectToken(.lparen);

    // TODO: Distinguish between regular for and enhanced for (for-each)
    // For now, skip to closing paren
    var paren_depth: u32 = 1;
    while (paren_depth > 0 and self.peek() != null) {
        if (self.matchToken(.lparen)) paren_depth += 1;
        if (self.matchToken(.rparen)) paren_depth -= 1;
        if (paren_depth > 0) self.advance();
    }
    self.expectToken(.rparen);

    self.parseStatement();

    self.ast.connectLastChildNode(for_node, self.ast.last());
}

fn parseWhileStatement(self: *Parser) void {
    const while_tok = self.consumeToken(.while_keyword).?;
    self.ast.addNode(.WhileLoop, while_tok.str, @intCast(while_tok.offset));
    const while_node = self.ast.last();

    self.expectToken(.lparen);
    self.parseExpression();
    self.expectToken(.rparen);

    self.parseStatement();
    self.ast.connectLastChildNode(while_node, self.ast.last());
}

fn parseDoWhileStatement(self: *Parser) void {
    const do_tok = self.consumeToken(.do_keyword).?;
    self.ast.addNode(.DoWhileLoop, do_tok.str, @intCast(do_tok.offset));
    const do_node = self.ast.last();

    self.parseStatement();

    self.expectToken(.while_keyword);
    self.expectToken(.lparen);
    self.parseExpression();
    self.expectToken(.rparen);
    self.expectToken(.semicolon);
    self.ast.connectLastChildNode(do_node, self.ast.last());
}

fn parseSwitchStatement(self: *Parser) void {
    const switch_tok = self.consumeToken(.switch_keyword).?;
    self.ast.addNode(.SwitchStatement, switch_tok.str, @intCast(switch_tok.offset));
    const switch_node = self.ast.last();

    self.expectToken(.lparen);
    self.parseExpression();
    self.expectToken(.rparen);

    self.expectToken(.lcurly);

    while (!self.matchToken(.rcurly) and self.peek() != null) {
        if (self.matchToken(.case_keyword)) {
            const case_tok = self.consumeToken(.case_keyword).?;
            self.ast.addNode(.CaseBlock, case_tok.str, @intCast(case_tok.offset));
            const case_node = self.ast.last();

            self.parseExpression();
            self.expectToken(.colon);

            while (!self.matchToken(.case_keyword) and !self.matchToken(.default_keyword) and !self.matchToken(.rcurly) and self.peek() != null) {
                self.parseStatement();
            }

            self.ast.connectLastChildNode(case_node, self.ast.last());
        } else if (self.matchToken(.default_keyword)) {
            const default_tok = self.consumeToken(.default_keyword).?;
            self.ast.addNode(.DefaultBlock, default_tok.str, @intCast(default_tok.offset));
            const default_node = self.ast.last();

            self.expectToken(.colon);
            while (!self.matchToken(.case_keyword) and !self.matchToken(.default_keyword) and !self.matchToken(.rcurly) and self.peek() != null) {
                self.parseStatement();
            }
            self.ast.connectLastChildNode(default_node, self.ast.last());
        } else {
            self.advance();
        }
    }

    self.expectToken(.rcurly);
    self.ast.connectLastChildNode(switch_node, self.ast.last());
}

fn parseTryStatement(self: *Parser) void {
    const try_tok = self.consumeToken(.try_keyword).?;
    self.ast.addNode(.TryStatement, try_tok.str, @intCast(try_tok.offset));
    const try_node = self.ast.last();

    self.parseBlock();

    while (self.matchToken(.catch_keyword)) {
        const catch_tok = self.consumeToken(.catch_keyword).?;
        self.ast.addNode(.CatchBlock, catch_tok.str, @intCast(catch_tok.offset));
        const catch_node = self.ast.last();

        self.expectToken(.lparen);
        _ = self.parseType();
        self.expectToken(.identifier);
        self.expectToken(.rparen);

        self.parseBlock();

        self.ast.connectLastChildNode(catch_node, self.ast.last());
    }

    if (self.matchToken(.finally_keyword)) {
        const finally_tok = self.consumeToken(.finally_keyword).?;
        self.ast.addNode(.FinallyBlock, finally_tok.str, @intCast(finally_tok.offset));
        const finally_node = self.ast.last();
        self.parseBlock();
        self.ast.connectLastChildNode(finally_node, self.ast.last());
    }
    self.ast.connectLastChildNode(try_node, self.ast.last());
}

fn parseSynchronizedStatement(self: *Parser) void {
    const sync_tok = self.consumeToken(.synchronized_keyword).?;
    self.ast.addNode(.SynchronizedStatement, sync_tok.str, @intCast(sync_tok.offset));
    const sync_node = self.ast.last();

    self.expectToken(.lparen);
    self.parseExpression();
    self.expectToken(.rparen);

    self.parseBlock();

    self.ast.connectLastChildNode(sync_node, self.ast.last());
}

fn parseExpressionStatement(self: *Parser) void {
    // Check if this looks like a local variable declaration
    // (type followed by identifier)
    if (self.isTypeKeyword() or self.matchToken(.identifier)) {
        const saved_idx = self.tokens.index;

        // to parse as type
        _ = self.parseType();

        if (self.matchToken(.identifier)) {
            // This is a local variable declaration - skip it for now
            // Just consume until semicolon
            while (!self.matchToken(.semicolon) and self.peek() != null) {
                self.advance();
            }
            self.expectToken(.semicolon);
            return;
        }

        // Restore and parse as expression
        self.tokens.index = saved_idx;
    }

    const start_idx = self.ast.nodes.len;
    self.parseExpression();

    if (start_idx < self.ast.nodes.len) {
        self.ast.addNode(.ExpressionStatement, .{ .x = 0 }, 0);
        const expr_node = self.ast.last();
        self.ast.connectLastChildNode(expr_node, self.ast.last());
    }

    self.expectToken(.semicolon);
}

fn parseExpression(self: *Parser) void {
    self.parseTernaryExpr();

    // Assignment operators
    if (self.matchToken(.equal)) {
        const op_tok = self.consumeToken(.equal).?;
        self.ast.addNode(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseExpression();
    }
}

fn parseTernaryExpr(self: *Parser) void {
    self.parseOrExpr();

    if (self.matchToken(.question)) {
        const op_tok = self.consumeToken(.question).?;
        self.ast.addNode(.TernaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseExpression();
        self.expectToken(.colon);
        self.parseTernaryExpr();
    }
}

fn parseOrExpr(self: *Parser) void {
    self.parseAndExpr();

    while (self.matchToken(.pipepipe)) {
        const op_tok = self.consumeToken(.pipepipe).?;
        self.ast.addNode(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseAndExpr();
    }
}

fn parseAndExpr(self: *Parser) void {
    self.parseEqualityExpr();

    while (self.matchToken(.ampersandampersand)) {
        const op_tok = self.consumeToken(.ampersandampersand).?;
        self.ast.addNode(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseEqualityExpr();
    }
}

fn parseEqualityExpr(self: *Parser) void {
    self.parseRelationalExpr();

    while (self.matchToken(.equalequal) or self.matchToken(.notequal)) {
        const op_tok = self.peek().?;
        self.advance();
        self.ast.addNode(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseRelationalExpr();
    }
}

fn parseRelationalExpr(self: *Parser) void {
    self.parseAdditiveExpr();

    while (self.matchToken(.lessthan) or self.matchToken(.greaterthan) or
        self.matchToken(.lessthanorequal) or self.matchToken(.greaterthanorequal) or
        self.matchToken(.instanceof_keyword))
    {
        const op_tok = self.peek().?;
        self.advance();
        if (op_tok.type == .instanceof_keyword) {
            self.ast.addNode(.InstanceofExpression, op_tok.str, @intCast(op_tok.offset));
            _ = self.parseType();
        } else {
            self.ast.addNode(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
            self.parseAdditiveExpr();
        }
    }
}

fn parseAdditiveExpr(self: *Parser) void {
    self.parseMultiplicativeExpr();

    while (self.matchToken(.plus) or self.matchToken(.minus)) {
        const op_tok = self.peek().?;
        self.advance();
        self.ast.addNode(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseMultiplicativeExpr();
    }
}

fn parseMultiplicativeExpr(self: *Parser) void {
    self.parseUnaryExpr();

    while (self.matchToken(.star) or self.matchToken(.slash) or self.matchToken(.percent)) {
        const op_tok = self.peek().?;
        self.advance();
        self.ast.addNode(.BinaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseUnaryExpr();
    }
}

fn parseUnaryExpr(self: *Parser) void {
    if (self.matchToken(.bang) or self.matchToken(.minus) or self.matchToken(.plus)) {
        const op_tok = self.peek().?;
        self.advance();
        self.ast.addNode(.UnaryOp, op_tok.str, @intCast(op_tok.offset));
        self.parseUnaryExpr();
        return;
    }

    // Cast expression: (Type) expr
    if (self.matchToken(.lparen)) {
        const saved_idx = self.tokens.index;
        self.advance();

        if (self.isTypeKeyword()) {
            self.parseType();
            const type_node = self.ast.last();
            if (self.consumeToken(.rparen) != null and self.ast.getTag(type_node) == .Type) {
                self.ast.addNode(.CastExpression, .{ .x = 0 }, 0);
                self.parseUnaryExpr();
                return;
            }
        }

        // Not a cast, restore and parse as postfix
        self.tokens.index = saved_idx;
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
                    self.ast.addNode(.MethodCall, ident.str, @intCast(ident.offset));
                    self.parseArgumentList();
                } else {
                    self.ast.addNode(.FieldAccess, ident.str, @intCast(ident.offset));
                }
            }
        } else if (self.matchToken(.lbracket)) {
            self.advance();
            self.ast.addNode(.ArrayAccess, .{ .x = 0 }, 0);
            self.parseExpression();
            self.expectToken(.rbracket);
        } else if (self.matchToken(.lparen)) {
            // Method call on previous expression
            self.parseArgumentList();
        } else {
            break;
        }
    }
}

fn parsePrimaryExpr(self: *Parser) void {
    const tok = self.peek() orelse return;

    switch (tok.type) {
        .number, .number_long, .number_double => {
            self.advance();
            self.ast.addNode(.Literal, tok.str, @intCast(tok.offset));
        },
        .doublequote => {
            self.advance();
            if (self.matchToken(.string_literal)) {
                const str_tok = self.peek().?;
                self.ast.addNode(.Literal, str_tok.str, @intCast(str_tok.offset));
                self.advance();
            }
        },
        .singlequote => {
            self.advance();
            if (self.matchToken(.char_literal)) {
                const char_tok = self.peek().?;
                self.ast.addNode(.Literal, char_tok.str, @intCast(char_tok.offset));
                self.advance();
            }
        },
        .string_literal => {
            self.ast.addNode(.Literal, tok.str, @intCast(tok.offset));
            self.advance();
        },
        .char_literal => {
            self.ast.addNode(.Literal, tok.str, @intCast(tok.offset));
            self.advance();
        },
        .this_keyword => {
            self.advance();
            self.ast.addNode(.ThisExpression, tok.str, @intCast(tok.offset));
        },
        .super_keyword => {
            self.advance();
            self.ast.addNode(.SuperExpression, tok.str, @intCast(tok.offset));
        },
        .new_keyword => {
            self.advance();
            self.ast.addNode(.NewExpression, tok.str, @intCast(tok.offset));

            // Parse type
            _ = self.parseType();

            if (self.matchToken(.lparen)) {
                // Constructor call: new Type(args)
                self.parseArgumentList();
            } else if (self.matchToken(.lbracket)) {
                // Array creation: new Type[size]
                self.advance();
                self.parseExpression();
                self.expectToken(.rbracket);
            }
        },
        .lparen => {
            // Parenthesized expression
            self.advance();
            self.parseExpression();
            self.expectToken(.rparen);
        },
        .identifier => {
            self.advance();
            if (self.matchToken(.lparen)) {
                // Method call
                self.ast.addNode(.MethodCall, tok.str, @intCast(tok.offset));
                self.parseArgumentList();
            } else {
                self.ast.addNode(.Identifier, tok.str, @intCast(tok.offset));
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

fn parseType(self: *Parser) void {
    var type_str: ?StringHandle = null;
    var type_offset: u32 = 0;

    if (self.isTypeKeyword()) {
        const tok = self.peek().?;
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
            if (self.consumeToken(.identifier)) |_| {} else break;
        }
    } else if (self.matchToken(.void_keyword)) {
        const tok = self.consumeToken(.void_keyword).?;
        type_str = tok.str;
        type_offset = @intCast(tok.offset);
    } else {
        return;
    }

    // Handle array brackets
    while (self.matchToken(.lbracket)) {
        self.advance();
        self.expectToken(.rbracket);
    }

    if (type_str) |str| {
        self.ast.addNode(.Type, str, type_offset);
    }
}

fn parseInterfaceDeclaration(self: *Parser, mods: Modifiers) void {
    self.expectToken(.interface_keyword);

    const name_tok = self.consumeToken(.identifier) orelse return;
    const tag = mods.getInterfaceTag();
    self.ast.addNode(tag, name_tok.str, @intCast(name_tok.offset));
    const iface_node = self.ast.last();

    // Optional: extends clause (interfaces can extend multiple interfaces)
    if (self.consumeToken(.extends_keyword) != null) {
        _ = self.parseQualifiedName();
        while (self.consumeToken(.comma) != null) {
            _ = self.parseQualifiedName();
        }
    }

    self.parseClassBody();
    self.ast.connectLastChildNode(iface_node, self.ast.last());
}

fn parseEnumDeclaration(self: *Parser, mods: Modifiers) void {
    self.expectToken(.enum_keyword);

    const name_tok = self.consumeToken(.identifier) orelse return;
    const tag = mods.getEnumTag();
    self.ast.addNode(tag, name_tok.str, @intCast(name_tok.offset));
    const enum_node = self.ast.last();

    // Optional: implements clause
    if (self.consumeToken(.implements_keyword) != null) {
        _ = self.parseQualifiedName();
        while (self.consumeToken(.comma) != null) {
            _ = self.parseQualifiedName();
        }
    }

    self.expectToken(.lcurly);

    // Parse enum constants (comma-separated identifiers before any semicolon or method)
    while (self.matchToken(.identifier)) {
        const const_tok = self.consumeToken(.identifier).?;
        self.ast.addNode(.EnumConstant, const_tok.str, @intCast(const_tok.offset));

        if (self.consumeToken(.comma) == null) break;
    }

    // Optional semicolon followed by class body members
    if (self.consumeToken(.semicolon) != null) {
        while (!self.matchToken(.rcurly) and self.peek() != null) {
            self.parseClassMember();
        }
    }
    self.expectToken(.rcurly);

    self.ast.connectLastChildNode(enum_node, self.ast.last());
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
    while (self.peek()) |token| {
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

fn isTypeKeyword(self: *Parser) bool {
    if (self.peek()) |tok| {
        return switch (tok.type) {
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
    return false;
}

fn parseQualifiedName(self: *Parser) void {
    const first = self.consumeToken(.identifier) orelse return;
    self.ast.addNode(.Identifier, first.str, @intCast(first.offset));

    while (self.matchToken(.dot)) {
        self.advance();
        if (self.consumeToken(.identifier)) |ident| {
            self.ast.addNode(.Identifier, ident.str, @intCast(ident.offset));
        } else if (self.consumeToken(.star)) |star| {
            self.ast.addNode(.Identifier, star.str, @intCast(star.offset));
            break;
        } else {
            break;
        }
    }
    return;
}

fn getNodeText(ast: *Ast.Ast, node_idx: usize) []const u8 {
    const handle = ast.nodes.items(.text)[node_idx];
    const bytes = ast.string_table.string_bytes.items;
    const start = handle.x;
    var end = start;
    while (end < bytes.len and bytes[end] != 0) : (end += 1) {}
    return bytes[start..end];
}
