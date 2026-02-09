const std = @import("std");
const StringTable = @import("../StringTable.zig");
const StringHandle = StringTable.StringHandle;
const Tokenizer = @import("Tokenizer.zig");
const Token = Tokenizer.Token;
const TokenList = Tokenizer.TokenList;
const Ast = @import("Ast.zig");
const NodeIndex = Ast.NodeIndex;

const Parser = @This();
const grammar = @import("grammar.zig");
const assert = std.debug.assert;

pub const ParseError = struct {
    offset: u32, // Byte offset in source
    length: u16, // Length of problematic span
    msg: Message,
    expected: Tokenizer.TokenType, // What was expected (for missing token errors), .none if N/A

    pub const Message = enum {
        missing_token,
        unexpected_token,
        missing_right_brace,
        missing_right_paren,
        missing_semicolon,
        missing_identifier,
        fuel_exhausted, // Parser stuck without making progress
        invalid_expression,
        unclosed_block,
    };
};

file_name: []const u8,
gpa: std.mem.Allocator,
tokens: TokenList,
strings: *StringTable,
ast: Ast,
fuel: u16, //Fuel decrements on peek, and resets on advance. The purpose is to prevent infinite loops where no progress is made.
parse_errors: std.ArrayListUnmanaged(ParseError),
pub fn parse(
    buf: [:0]const u8,
    string_table: *StringTable,
    gpa: std.mem.Allocator,
    file_name: []const u8,
) !Ast {
    var tokens = try Tokenizer.tokenize(buf, string_table, gpa);
    defer tokens.tokens.deinit(gpa);
    defer tokens.errors.deinit(gpa);
    var parser: Parser = .{
        .gpa = gpa,
        .strings = string_table,
        .tokens = tokens,
        .ast = Ast.init(gpa, string_table),
        .fuel = std.math.maxInt(u16), //DO NOT INCREASE. Assume running out of fuel is a bug.
        .file_name = file_name,
        .parse_errors = .empty,
    };

    // Convert tokenizer errors to parse errors
    for (tokens.errors.items) |tok_err| {
        const msg: ParseError.Message = switch (tok_err.msg) {
            .unknown_character => .unexpected_token,
            .unterminated_string, .unterminated_text_block, .unterminated_char_literal => .unexpected_token,
        };
        parser.parse_errors.append(gpa, .{
            .offset = tok_err.offset,
            .length = tok_err.length,
            .msg = msg,
            .expected = .none,
        }) catch {};
    }

    grammar.parseFile(&parser);

    // Transfer parse errors to AST
    parser.ast.parse_errors = parser.parse_errors;

    return parser.ast;
}

pub fn peek(self: *Parser) Token {
    if (self.fuel == 0) {
        // Parser stuck without making progress - record error and force advance
        const t = self.tokens.peek();
        self.reportError(.fuel_exhausted, .none);

        // Force advance to make progress and reset fuel
        self.tokens.advance();
        self.fuel = std.math.maxInt(u16);

        // Return the token we just passed (or EOF if we hit end)
        return t;
    }
    self.fuel -= 1;
    return self.tokens.peek();
}

pub fn peekRight(self: *Parser, n: usize) Token {
    if (self.fuel == 0) {
        // Fuel exhausted during lookahead - record error and force advance
        self.reportError(.fuel_exhausted, .none);
        self.tokens.advance();
        self.fuel = std.math.maxInt(u16);
    }
    self.fuel -= 1;
    return self.tokens.peekRight(n);
}

pub fn peekLeft(self: *Parser, n: usize) Token {
    if (self.fuel == 0) {
        // Fuel exhausted during lookahead - record error and force advance
        self.reportError(.fuel_exhausted, .none);
        self.tokens.advance();
        self.fuel = std.math.maxInt(u16);
    }
    self.fuel -= 1;
    return self.tokens.peekLeft(n);
}

pub fn advance(self: *Parser) void {
    self.fuel = std.math.maxInt(u16); //DO NOT INCREASE. Assume running out of fuel is a bug.
    self.tokens.advance();
}

pub fn choice(self: *Parser, token_type: Tokenizer.TokenType) bool {
    const t = self.peek();
    if (t.type == token_type) self.advance();
    return t.type == token_type;
}

pub fn choiceT(self: *Parser, token_type: Tokenizer.TokenType) Token {
    const t = self.tokens.peek();
    if (t.type == token_type) {
        self.advance();
        return t;
    }
    return Token.none;
}

pub fn matchToken(self: *Parser, token_type: Tokenizer.TokenType) bool {
    return self.peek().type == token_type;
}
pub fn matchTokenRight(self: *Parser, token_type: Tokenizer.TokenType, offset: u8) bool {
    return self.peekRight(offset).type == token_type;
}

pub fn eof(self: *Parser) bool {
    return self.tokens.peek().token_type == .eof;
}

pub fn expectToken(self: *Parser, token_type: Tokenizer.TokenType) void {
    if (self.peek().type == .eof) {
        // Hit EOF unexpectedly - report appropriate error based on what we expected
        const msg: ParseError.Message = switch (token_type) {
            .rcurly => .unclosed_block,
            .rparen => .missing_right_paren,
            .semicolon => .missing_semicolon,
            else => .missing_token,
        };
        self.reportError(msg, token_type);
        // Don't advance past EOF
        return;
    }
    if (self.peek().type != token_type) {
        self.reportError(.missing_token, token_type);
    }
    self.advance();
}

/// Like expectToken but returns whether the token was found.
/// Does NOT advance if token is missing - caller must handle recovery.
pub fn tryExpectToken(self: *Parser, token_type: Tokenizer.TokenType) bool {
    if (self.peek().type == .eof) {
        // Hit EOF unexpectedly
        const msg: ParseError.Message = switch (token_type) {
            .rcurly => .unclosed_block,
            .rparen => .missing_right_paren,
            .semicolon => .missing_semicolon,
            else => .missing_token,
        };
        self.reportError(msg, token_type);
        return false;
    }
    if (self.peek().type != token_type) {
        self.reportError(.missing_token, token_type);
        return false;
    }
    self.advance();
    return true;
}

pub fn reportError(self: *Parser, msg: ParseError.Message, expected: Tokenizer.TokenType) void {
    const token = self.tokens.peek();
    self.parse_errors.append(self.gpa, .{
        .offset = token.offset,
        .length = @intCast(self.strings.toSlice(token.str).len),
        .msg = msg,
        .expected = expected,
    }) catch {};
}

/// Report an error with a specific offset (for errors at a different position than current token)
pub fn reportErrorAt(self: *Parser, offset: u32, length: u16, msg: ParseError.Message, expected: Tokenizer.TokenType) void {
    self.parse_errors.append(self.gpa, .{
        .offset = offset,
        .length = length,
        .msg = msg,
        .expected = expected,
    }) catch {};
}

/// Skip tokens until we reach a synchronization point (statement boundary).
/// Used for error recovery to continue parsing after an error.
pub fn recover(self: *Parser) void {
    while (self.peek().type != .eof) {
        switch (self.peek().type) {
            .semicolon => {
                self.advance();
                return;
            },
            .rcurly => return,
            .class_keyword,
            .interface_keyword,
            .enum_keyword,
            .public_keyword,
            .private_keyword,
            .protected_keyword,
            .static_keyword,
            .if_keyword,
            .for_keyword,
            .while_keyword,
            .return_keyword,
            .try_keyword,
            => return,
            else => self.advance(),
        }
    }
}

pub fn consumeToken(self: *Parser, token_type: Tokenizer.TokenType) Token {
    if (self.matchToken(token_type)) {
        const tok = self.peek();
        self.advance();
        return tok;
    }
    return Token.none;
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

pub fn last(self: *Parser) NodeIndex {
    return self.ast.last();
}

/// Create an error node representing unparseable content at the current position.
/// Used during error recovery when the parser can't build a valid subtree.
pub fn addErrorNode(self: *Parser) NodeIndex {
    const tok = self.tokens.peek();
    self.ast.nodes.append(self.gpa, .{
        .tag = .Error,
        .text = tok.str,
        .offset = tok.offset,
    }) catch std.debug.panic("Ran out of memory. Cannot allocate error node\n", .{});
    return self.ast.last();
}

/// Create an error node and skip tokens until reaching a sync point.
/// Returns the index of the error node created.
pub fn addErrorNodeAndSync(self: *Parser, comptime sync_tokens: []const Tokenizer.TokenType) NodeIndex {
    const error_node = self.addErrorNode();
    // Skip tokens until we reach a synchronization point
    while (self.peek().type != .eof) {
        for (sync_tokens) |sync_tok| {
            if (self.peek().type == sync_tok) {
                return error_node;
            }
        }
        self.advance();
    }
    return error_node;
}
