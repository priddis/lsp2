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
) !Ast.Ast {
    const tokens = try Tokenizer.tokenize(buf, string_table, gpa);
    var parser: Parser = .{
        .gpa = gpa,
        .strings = string_table,
        .tokens = tokens,
        .ast = Ast.Ast.init(gpa, string_table),
    };
    try parser.parseCompilationUnit();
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

fn consumeToken(self: *Parser, token_type: Tokenizer.TokenType) ?Token {
    if (self.matchToken(token_type)) {
        const tok = self.peek();
        self.advance();
        return tok;
    }
    return null;
}

fn parseCompilationUnit(self: *Parser) (std.mem.Allocator.Error)!void {
    // Package declaration (optional)
    _ = self;
}

fn parsePackageDecl(self: *Parser) !void {
    // package com.example.app;
    _ = self;
}

fn parseImportDecl(self: *Parser) !void {
    _ = self;
}

fn parseTypeDeclaration(self: *Parser) !void {
    _ = self;
}

fn parseClassDeclaration(self: *Parser) !void {
    _ = self;
}

fn parseClassBody(self: *Parser, class_node: Ast.NodeIndex) !void {
    _ = class_node;
    _ = self;
}

fn parseClassMember(self: *Parser) !void {
    _ = self;
}

fn parseParameterList(self: *Parser, method_node: Ast.NodeIndex) !void {
    _ = method_node;
    _ = self;
}

fn parseBlock(self: *Parser, _: u32) (std.mem.Allocator.Error)!void {
    _ = self;
}

fn parseStatement(self: *Parser) !void {
    _ = self;
}

fn parseExpression(self: *Parser) !void {
    _ = self;
}

fn parseType(self: *Parser) !void {
    _ = self;
}

fn parseInterfaceDeclaration(self: *Parser) !void {
    _ = self;
}

fn parseEnumDeclaration(self: *Parser) !void {
    _ = self;
}

fn isModifier(self: *Parser) bool {
    if (self.peek()) |tok| {
        return switch (tok.type) {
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
            => true,
            else => false,
        };
    }
    return false;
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

const testing = std.testing;

test "parse simple class" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();

    const code =
        \\public class Main {
        \\}
    ;

    var string_table = StringTable.init(alloc);
    defer string_table.deinit();

    var ast = try parse(code, &string_table, alloc);
    defer ast.deinit();

    // Should have created nodes (modifier + class)
    try testing.expect(ast.nodeCount() >= 2);
}
