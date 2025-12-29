const std = @import("std");
const StringTable = @import("StringTable.zig");
const StringHandle = StringTable.StringHandle;

const State = enum {
    start,
    numeric,
    identifier,
    string_double,
    string_single,
};

pub const Token = struct {
    str: StringHandle,
    type: TokenType,
    offset: usize,
    length: usize,

    const eof_token = .{ .type = .eof, .str = .{ .x = 0 }, .offset = 0, .length = 0 };
};

pub const TokenList = struct {
    tokens: std.ArrayListUnmanaged(Token),
    index: usize,

    pub fn next(self: *TokenList) Token {
        defer self.index += 1;
        if (self.index >= self.tokens.items.len) {
            return .eof_token;
        }
        return self.tokens.items[self.index];
    }

    pub fn advance(self: *TokenList) void {
        self.index += 1;
    }

    pub fn peek(self: TokenList) Token {
        if (self.index >= self.tokens.items.len) {
            return .eof_token;
        }
        return self.tokens.items[self.index];
    }

    pub fn peekLeft(self: TokenList, offset: u8) Token {
        if (offset > self.index or self.index - offset >= self.tokens.items.len) {
            return .eof_token;
        }
        return self.tokens.items[self.index - offset];
    }

    pub fn peekRight(self: TokenList, offset: u8) ?Token {
        if (self.index + offset >= self.tokens.items.len) {
            return .eof_token;
        }
        return self.tokens.items[self.index + offset];
    }
};

pub fn tokenize(text: [:0]const u8, string_table: *StringTable, gpa: std.mem.Allocator) !TokenList {
    var i: usize = 0;
    var tokens: std.ArrayListUnmanaged(Token) = .empty;
    var next_token: Token = undefined;
    tokenize_loop: switch (State.start) {
        .start => switch (text[i]) {
            //Single char tokens (without quotes)
            '(', ')', '{', '}', '[', ']', ';', ',', '.', ':', '?' => |c| {
                const str = try string_table.put(text[i .. i + 1]);
                try tokens.append(gpa, .{ .str = str, .offset = i, .length = 1, .type = Constants.get(&.{c}) orelse std.debug.panic("unkown char {c} {d}", .{ c, c }) });
                i += 1;
                continue :tokenize_loop .start;
            },
            '"' => {
                next_token = .{ .offset = i + 1, .length = undefined, .type = .doublequote, .str = undefined };
                i += 1;
                continue :tokenize_loop .string_double;
            },
            '\'' => {
                next_token = .{ .offset = i + 1, .length = undefined, .type = .singlequote, .str = undefined };
                i += 1;
                continue :tokenize_loop .string_single;
            },
            'a'...'z', 'A'...'Z' => {
                next_token = .{ .offset = i, .length = undefined, .type = .identifier, .str = undefined };
                continue :tokenize_loop .identifier;
            },
            '0'...'9' => {
                next_token = .{ .offset = i, .length = undefined, .type = .number, .str = undefined };
                continue :tokenize_loop .numeric;
            },
            ' ', '\t', '\n' => {
                i += 1;
                continue :tokenize_loop .start;
            },
            '+', '*', '/', '-', '=', '\\' => |c| {
                next_token.type = Constants.get(&.{c}).?;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                next_token.length = i - next_token.offset;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => break :tokenize_loop,
            else => std.debug.panic("Unknown token '{c}' '{d}' at pos {d}", .{ text[i], text[i], i }),
        },
        .numeric => switch (text[i]) {
            '0'...'9' => {
                i += 1;
                continue :tokenize_loop .numeric;
            },

            //Token end states
            'l', 'L' => |c| {
                next_token.type = Constants.get(&.{c}) orelse .number;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                next_token.length = i - next_token.offset;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                next_token.length = i - next_token.offset;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                next_token.length = i - next_token.offset;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .identifier => switch (text[i]) {
            'a'...'z', 'A'...'Z', '0'...'9' => {
                i += 1;
                continue :tokenize_loop .identifier;
            },
            0 => {
                const token_str = text[next_token.offset..i];
                next_token.type = Constants.get(token_str) orelse .identifier;
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                next_token.length = i - next_token.offset;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                const token_str = text[next_token.offset..i];
                next_token.type = Constants.get(token_str) orelse .identifier;
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                next_token.length = i - next_token.offset;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .string_double => switch (text[i]) {
            '"' => {
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                next_token.type = .string_literal;
                next_token.length = i - next_token.offset;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => {
                std.debug.panic("Unterminated string literal", .{});
            },
            else => {
                i += 1;
                continue :tokenize_loop .string_double;
            },
        },
        .string_single => switch (text[i]) {
            '\'' => {
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                next_token.type = .char_literal;
                next_token.length = i - next_token.offset;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => {
                std.debug.panic("Unterminated char literal", .{});
            },
            else => {
                i += 1;
                continue :tokenize_loop .string_single;
            },
        },
    }
    return .{ .tokens = tokens, .index = 0 };
}

pub const TokenType = enum {
    eof,
    identifier,
    annotation,
    number,
    number_double,
    number_long,
    string_literal,
    char_literal,

    //Keywords
    abstract_keyword,
    continue_keyword,
    for_keyword,
    new_keyword,
    switch_keyword,
    assert_keyword,
    default_keyword,
    goto_keyword,
    package_keyword,
    synchronized_keyword,
    boolean_keyword,
    do_keyword,
    if_keyword,
    private_keyword,
    this_keyword,
    break_keyword,
    double_keyword,
    implements_keyword,
    protected_keyword,
    throw_keyword,
    byte_keyword,
    else_keyword,
    import_keyword,
    public_keyword,
    throws_keyword,
    case_keyword,
    enum_keyword,
    instanceof_keyword,
    return_keyword,
    transient_keyword,
    catch_keyword,
    extends_keyword,
    int_keyword,
    short_keyword,
    try_keyword,
    char_keyword,
    final_keyword,
    interface_keyword,
    static_keyword,
    class_keyword,
    finally_keyword,
    long_keyword,
    strictfp_keyword,
    volatile_keyword,
    const_keyword,
    float_keyword,
    native_keyword,
    super_keyword,
    while_keyword,
    var_keyword,
    void_keyword,

    //Symbols
    lparen,
    rparen,
    lcurly,
    rcurly,
    lbracket,
    rbracket,
    dot,
    singlequote,
    doublequote,
    bang,
    star,
    slash,
    slashslash,
    backslash,
    percent,
    plus,
    minus,
    comma,

    greaterthan,
    greaterthanorequal,
    lessthan,
    lessthanorequal,

    equal,
    equalequal,
    notequal,
    ampersand,
    ampersandampersand,
    pipe,
    pipepipe,

    semicolon,
    colon,
    question,
};
const Modifiers = std.StaticStringMap(TokenType).initComptime(.{
    .{ "l", .number_long },
    .{ "L", .number_long },
});

const Constants = std.StaticStringMap(TokenType).initComptime(.{
    .{ "(", .lparen },
    .{ ")", .rparen },
    .{ "{", .lcurly },
    .{ "}", .rcurly },
    .{ "[", .lbracket },
    .{ "]", .rbracket },
    .{ ";", .semicolon },
    .{ ":", .colon },
    .{ ".", .dot },
    .{ ",", .comma },
    .{ "\"", .doublequote },
    .{ "'", .singlequote },

    .{ "abstract", .abstract_keyword },
    .{ "continue", .continue_keyword },
    .{ "for", .for_keyword },
    .{ "new", .new_keyword },
    .{ "switch", .switch_keyword },
    .{ "assert", .assert_keyword },
    .{ "default", .default_keyword },
    .{ "goto", .goto_keyword },
    .{ "package", .package_keyword },
    .{ "synchronized", .synchronized_keyword },
    .{ "boolean", .boolean_keyword },
    .{ "do", .do_keyword },
    .{ "if", .if_keyword },
    .{ "private", .private_keyword },
    .{ "this", .this_keyword },
    .{ "break", .break_keyword },
    .{ "byte", .byte_keyword },
    .{ "double", .double_keyword },
    .{ "implements", .implements_keyword },
    .{ "protected", .protected_keyword },
    .{ "throw", .throw_keyword },
    .{ "else", .else_keyword },
    .{ "import", .import_keyword },
    .{ "public", .public_keyword },
    .{ "throws", .throws_keyword },
    .{ "case", .case_keyword },
    .{ "char", .char_keyword },
    .{ "enum", .enum_keyword },
    .{ "instanceof", .instanceof_keyword },
    .{ "int", .int_keyword },
    .{ "return", .return_keyword },
    .{ "short", .short_keyword },
    .{ "transient", .transient_keyword },
    .{ "catch", .catch_keyword },
    .{ "extends", .extends_keyword },
    .{ "float", .float_keyword },
    .{ "try", .try_keyword },
    .{ "final", .final_keyword },
    .{ "interface", .interface_keyword },
    .{ "static", .static_keyword },
    .{ "class", .class_keyword },
    .{ "finally", .finally_keyword },
    .{ "long", .long_keyword },
    .{ "strictfp", .strictfp_keyword },
    .{ "volatile", .volatile_keyword },
    .{ "const", .const_keyword },
    .{ "native", .native_keyword },
    .{ "super", .super_keyword },
    .{ "while", .while_keyword },
    .{ "var", .var_keyword },
    .{ "void", .void_keyword },
    .{ "+", .plus },
    .{ "-", .minus },
    .{ "/", .slash },
    .{ "*", .star },
    .{ "=", .equal },
    .{ "\\", .backslash },
    .{ "?", .question },
});

pub fn extract(gpa: std.mem.Allocator, T: type, items: []T, comptime field_name: []const u8) ![]@FieldType(T, field_name) {
    const result = try gpa.alloc(@FieldType(T, field_name), items.len);
    for (0..items.len) |i| {
        result[i] = @field(items[i], field_name);
    }
    return result;
}

test "keyword" {
    var debug_alloc: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_alloc.allocator();
    var string_table = StringTable.init(gpa);

    const code = "int;\x00";
    const expected = [_]TokenType{
        .int_keyword,
        .semicolon,
    };

    const tokens = try tokenize(code, &string_table, gpa);
    const token_types = try extract(gpa, Token, tokens.tokens.items, "type");
    try std.testing.expectEqualSlices(TokenType, &expected, token_types);
}

test "basic addition" {
    var debug_alloc: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_alloc.allocator();
    var string_table = StringTable.init(gpa);

    const code = ";int a = 3; long b = 0; return a + b;\x00";
    const expected = [_]TokenType{
        .semicolon,
        .int_keyword,
        .identifier,
        .equal,
        .number,
        .semicolon,
        .long_keyword,
        .identifier,
        .equal,
        .number,
        .semicolon,
        .return_keyword,
        .identifier,
        .plus,
        .identifier,
        .semicolon,
    };

    const tokens = try tokenize(code, &string_table, gpa);
    const token_types = try extract(gpa, Token, tokens.tokens.items, "type");
    try std.testing.expectEqualSlices(TokenType, &expected, token_types);
}
