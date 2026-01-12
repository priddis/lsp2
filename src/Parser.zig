const std = @import("std");
const StringTable = @import("StringTable.zig");
const StringHandle = StringTable.StringHandle;
const Tokenizer = @import("Tokenizer.zig");
const Token = Tokenizer.Token;
const TokenList = Tokenizer.TokenList;
const Ast = @import("Ast.zig");
const NodeIndex = Ast.NodeIndex;

const Parser = @This();
const grammar = @import("grammar.zig");
const assert = std.debug.assert;

const ParseError = struct {
    row: usize,
    column: usize,
    msg: Message,
    extra: []const u8,
    const Message = enum { missing_token, missing_right_brace, missing_array_item };
};

file_name: []const u8,
gpa: std.mem.Allocator,
tokens: TokenList,
strings: *StringTable,
ast: Ast,
fuel: u16, //Fuel decrements on peek, and resets on advance. The purpose is to prevent infinite loops where no progress is made.
parse_errors: std.ArrayList(ParseError),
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
        .parse_errors = .empty,
    };
    grammar.parseFile(&parser);
    return parser.ast;
}

pub fn peek(self: *Parser) Token {
    if (self.fuel == 0) {
        var buf: [1024 * 100]u8 = undefined;
        var w = std.Io.Writer.fixed(&buf);
        self.ast.print(&w) catch @panic("Oh no!");
        const wstart = if (w.end < 1024) 0 else w.end - 1024;

        const t = self.tokens.peek();
        std.debug.panic("Too many recursive calls without progressing. Stopped on token: {s}({s}) in file {s}\nOffset:{d}\nContext:{s} {s} {s} {s} {s} {s}\n==========\n{s}\n==================\n", .{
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

pub fn peekRight(self: *Parser, n: usize) Token {
    if (self.fuel == 0) {
        const t = self.tokens.peek();
        std.debug.panic("out of fuel {s}({s})\n", .{ @tagName(t.type), self.strings.toSlice(t.str) });
    }
    self.fuel -= 1;
    return self.tokens.peekRight(n);
}

pub fn peekLeft(self: *Parser, n: usize) Token {
    if (self.fuel == 0) {
        const t = self.tokens.peek();
        std.debug.panic("out of fuel {s}({s})\n", .{ @tagName(t.type), self.strings.toSlice(t.str) });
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

pub fn choiceT(self: *Parser, token_type: Tokenizer.TokenType) ?Token {
    const t = self.tokens.peek();
    if (t.type == token_type) {
        self.advance();
        return t;
    }
    return null;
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
    if (self.peek().type != token_type) {
        self.reportError(.missing_token, "Missing token");
        //std.debug.panic("Expected token {s}, was {s}", .{ @tagName(token_type), @tagName(self.peek().type) });
    }
    self.advance();

    return;
}

pub fn reportError(self: *Parser, msg: ParseError.Message, extra: []const u8) void {
    _ = self;
    _ = msg;
    _ = extra;
    //const token = self.peek();
    //self.parse_errors.append(self.gpa, .{
    //    .row = 0,
    //    .column = token.offset,
    //    .msg = msg,
    //    .extra = extra,
    //}) catch {};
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

pub fn consumeToken(self: *Parser, token_type: Tokenizer.TokenType) ?Token {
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

pub fn last(self: *Parser) NodeIndex {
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
