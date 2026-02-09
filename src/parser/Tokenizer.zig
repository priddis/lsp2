const std = @import("std");
const StringTable = @import("../StringTable.zig");
const StringHandle = StringTable.StringHandle;

const State = enum {
    start,
    numeric,
    numeric_zero,
    numeric_hex,
    numeric_hex_dot,
    numeric_hex_exponent,
    numeric_hex_exponent_digits,
    numeric_octal,
    numeric_binary,
    numeric_decimal,
    numeric_exponent,
    identifier,
    identifier_unicode,
    string_double,
    string_single,
    text_block,
};

pub const Token = struct {
    str: StringHandle,
    type: TokenType,
    offset: u32,

    pub const none: Token = .{ .type = .none, .str = .empty, .offset = 0 };
    const eof_token: Token = .{ .type = .eof, .str = .empty, .offset = 0 };

    pub fn isTypeOrIdentifier(t: *const Token) bool {
        return switch (t.type) {
            .int_keyword,
            .long_keyword,
            .float_keyword,
            .double_keyword,
            .boolean_keyword,
            .byte_keyword,
            .char_keyword,
            .short_keyword,
            .identifier,
            .var_keyword, // var can be used as a variable name in Java
            => true,
            else => false,
        };
    }

    pub fn isAssignment(t: *const Token) bool {
        return switch (t.type) {
            .equal, .plusequal, .minusequal, .starequal, .slashequal, .percentequal, .ampersandequal, .pipeequal, .caretequal, .lshiftequal, .rshiftequal, .urshiftequal => true,
            else => false,
        };
    }
};

/// Error encountered during tokenization
pub const TokenError = struct {
    offset: u32, // Byte offset in source
    length: u16, // Length of problematic span
    msg: Message,

    pub const Message = enum {
        unknown_character,
        unterminated_string,
        unterminated_text_block,
        unterminated_char_literal,
    };
};

pub const TokenList = struct {
    tokens: std.ArrayListUnmanaged(Token),
    errors: std.ArrayListUnmanaged(TokenError),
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

    pub fn peekLeft(self: TokenList, offset: usize) Token {
        if (offset > self.index or self.index - offset >= self.tokens.items.len) {
            return .eof_token;
        }
        return self.tokens.items[self.index - offset];
    }

    pub fn peekRight(self: TokenList, offset: usize) Token {
        if (self.index + offset >= self.tokens.items.len) {
            return .eof_token;
        }
        return self.tokens.items[self.index + offset];
    }
};

pub fn tokenize(text: [:0]const u8, string_table: *StringTable, gpa: std.mem.Allocator) !TokenList {
    var i: u32 = 0;
    var tokens: std.ArrayListUnmanaged(Token) = .empty;
    var errors: std.ArrayListUnmanaged(TokenError) = .empty;
    var next_token: Token = undefined;
    tokenize_loop: switch (State.start) {
        .start => switch (text[i]) {
            //Single char tokens (without quotes)
            '(', ')', '{', '}', '[', ']', ';', ',', '^' => |c| {
                const str = try string_table.put(text[i .. i + 1]);
                try tokens.append(gpa, .{ .str = str, .offset = i, .type = Constants.get(&.{c}) orelse std.debug.panic("unknown char {c} {d}", .{ c, c }) });
                i += 1;
                continue :tokenize_loop .start;
            },
            '.' => {
                // Check if this is a float literal like .5
                if (i + 1 < text.len and std.ascii.isDigit(text[i + 1])) {
                    next_token = .{ .offset = i, .type = .number, .str = undefined };
                    i += 1;
                    continue :tokenize_loop .numeric_decimal;
                }
                const str = try string_table.put(".");
                try tokens.append(gpa, .{ .str = str, .offset = i, .type = Constants.get(".").? });
                i += 1;
                continue :tokenize_loop .start;
            },
            ':' => {
                var token_len: u32 = 1;
                var token_str: []const u8 = undefined;

                // Check for ::
                if (i + 1 < text.len and text[i + 1] == ':') {
                    token_len = 2;
                }
                token_str = text[i .. i + token_len];

                const str = try string_table.put(token_str);
                try tokens.append(gpa, .{ .str = str, .offset = i, .type = Constants.get(token_str).? });
                i += token_len;
                continue :tokenize_loop .start;
            },
            '?' => {
                const str = try string_table.put("?");
                try tokens.append(gpa, .{ .str = str, .offset = i, .type = Constants.get("?") orelse std.debug.panic("unknown char ?", .{}) });
                i += 1;
                continue :tokenize_loop .start;
            },
            '"' => {
                // Check for text block (triple quotes)
                if (i + 2 < text.len and text[i + 1] == '"' and text[i + 2] == '"') {
                i += 3;
                // Skip to end of line (text block content starts after newline)
                while (i < text.len and text[i] != '\n') {
                    i += 1;
                }
                if (i < text.len) i += 1; // skip the newline
                next_token = .{ .offset = i, .type = .string_literal, .str = undefined };
                continue :tokenize_loop .text_block;
                }
                next_token = .{ .offset = i + 1, .type = .doublequote, .str = undefined };
                i += 1;
                continue :tokenize_loop .string_double;
            },
            '\'' => {
                next_token = .{ .offset = i + 1, .type = .singlequote, .str = undefined };
                i += 1;
                continue :tokenize_loop .string_single;
            },
            'a'...'z', 'A'...'Z', '_', '$' => {
                next_token = .{ .offset = i, .type = .identifier, .str = undefined };
                continue :tokenize_loop .identifier;
            },
            '0' => {
                next_token = .{ .offset = i, .type = .number, .str = undefined };
                i += 1;
                continue :tokenize_loop .numeric_zero;
            },
            '1'...'9' => {
                next_token = .{ .offset = i, .type = .number, .str = undefined };
                continue :tokenize_loop .numeric;
            },
            ' ', '\t', '\n', '\r', 0x0c, 0x1a, '`', '#' => {
                // 0x0c is form feed (\f), 0x1a is SUB (Ctrl+Z), '`' is backtick, '#' is not valid in Java
                i += 1;
                continue :tokenize_loop .start;
            },
            '@' => {
                // Check for @interface (annotation type declaration)
                if (i + 10 <= text.len and std.mem.eql(u8, text[i .. i + 10], "@interface")) {
                    // Make sure it's not followed by an identifier char
                    const next_char = if (i + 10 < text.len) text[i + 10] else 0;
                    const is_ident_char = (next_char >= 'a' and next_char <= 'z') or
                        (next_char >= 'A' and next_char <= 'Z') or
                        (next_char >= '0' and next_char <= '9') or next_char == '_' or next_char == '$';
                    if (!is_ident_char) {
                        const str = try string_table.put("@interface");
                        try tokens.append(gpa, .{ .str = str, .offset = i, .type = .at_interface_keyword });
                        i += 10;
                        continue :tokenize_loop .start;
                    }
                }
                const str = try string_table.put("@");
                try tokens.append(gpa, .{ .str = str, .offset = i, .type = .at });
                i += 1;
                continue :tokenize_loop .start;
            },
            '+', '*', '/', '-', '=', '\\', '!', '<', '>', '&', '|', '%', '~' => {
                // Check for comments first (only when the char is '/')
                if (text[i] == '/' and i + 1 < text.len) {
                    if (text[i + 1] == '/') {
                        // Single-line comment: skip to end of line
                        i += 2;
                        while (i < text.len and text[i] != '\n') {
                            i += 1;
                        }
                        if (i < text.len and text[i] == '\n') {
                            i += 1;
                        }
                        continue :tokenize_loop .start;
                    } else if (text[i + 1] == '*') {
                        // Multi-line comment: skip to */
                        i += 2;
                        while (i + 1 < text.len) {
                            if (text[i] == '*' and text[i + 1] == '/') {
                                i += 2;
                                break;
                            }
                            i += 1;
                        }
                        continue :tokenize_loop .start;
                    }
                }

                // Check for Unicode escape starting an identifier: \uXXXX
                if (text[i] == '\\' and i + 5 < text.len and text[i + 1] == 'u') {
                    // Verify it's followed by hex digits
                    const is_hex = std.ascii.isHex(text[i + 2]) and
                        std.ascii.isHex(text[i + 3]) and
                        std.ascii.isHex(text[i + 4]) and
                        std.ascii.isHex(text[i + 5]);
                    if (is_hex) {
                        // Treat as start of identifier containing Unicode escape
                        next_token = .{ .offset = i, .type = .identifier, .str = undefined };
                        i += 6; // Skip \uXXXX
                        continue :tokenize_loop .identifier_unicode;
                    }
                }

                var token_len: u32 = 1;
                var token_str: []const u8 = undefined;

                // Check for four-character operators first
                if (i + 4 <= text.len) {
                    const four_char = text[i .. i + 4];
                    if (Constants.get(four_char) != null) {
                        token_len = 4;
                        token_str = four_char;
                    } else if (i + 3 <= text.len) {
                        const three_char = text[i .. i + 3];
                        if (Constants.get(three_char) != null) {
                            token_len = 3;
                            token_str = three_char;
                        } else if (i + 1 < text.len) {
                            const two_char = text[i .. i + 2];
                            if (Constants.get(two_char) != null) {
                                token_len = 2;
                                token_str = two_char;
                            } else {
                                token_str = text[i .. i + 1];
                            }
                        } else {
                            token_str = text[i .. i + 1];
                        }
                    } else if (i + 1 < text.len) {
                        const two_char = text[i .. i + 2];
                        if (Constants.get(two_char) != null) {
                            token_len = 2;
                            token_str = two_char;
                        } else {
                            token_str = text[i .. i + 1];
                        }
                    } else {
                        token_str = text[i .. i + 1];
                    }
                } else if (i + 3 <= text.len) {
                    const three_char = text[i .. i + 3];
                    if (Constants.get(three_char) != null) {
                        token_len = 3;
                        token_str = three_char;
                    } else if (i + 1 < text.len) {
                        const two_char = text[i .. i + 2];
                        if (Constants.get(two_char) != null) {
                            token_len = 2;
                            token_str = two_char;
                        } else {
                            token_str = text[i .. i + 1];
                        }
                    } else {
                        token_str = text[i .. i + 1];
                    }
                } else if (i + 1 < text.len) {
                    const two_char = text[i .. i + 2];
                    if (Constants.get(two_char) != null) {
                        token_len = 2;
                        token_str = two_char;
                    } else {
                        token_str = text[i .. i + 1];
                    }
                } else {
                    token_str = text[i .. i + 1];
                }

                next_token.type = Constants.get(token_str).?;
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += token_len;
                continue :tokenize_loop .start;
            },
            0 => break :tokenize_loop,
            // UTF-8 multi-byte sequences (used in identifiers, comments, strings)
            // 0xC0-0xDF: 2-byte, 0xE0-0xEF: 3-byte, 0xF0-0xF7: 4-byte
            0xC0...0xDF, 0xE0...0xEF, 0xF0...0xF7 => {
                // Treat as start of identifier containing Unicode
                next_token = .{ .offset = i, .type = .identifier, .str = undefined };
                i += 1;
                continue :tokenize_loop .identifier_unicode;
            },
            else => {
                // Unknown character - emit error token and continue
                const str = try string_table.put(text[i .. i + 1]);
                try tokens.append(gpa, .{ .str = str, .offset = i, .type = .@"error" });
                try errors.append(gpa, .{ .offset = i, .length = 1, .msg = .unknown_character });
                i += 1;
                continue :tokenize_loop .start;
            },
        },
        .numeric => switch (text[i]) {
            '0'...'9', '_' => {
                i += 1;
                continue :tokenize_loop .numeric;
            },
            '.' => {
                // Check if next char is a digit (decimal point in float)
                if (i + 1 < text.len and std.ascii.isDigit(text[i + 1])) {
                    i += 1;
                    continue :tokenize_loop .numeric_decimal;
                } else {
                    // Not a decimal, end the number
                    next_token.type = .number;
                    const token_str = text[next_token.offset..i];
                    const handle = try string_table.put(token_str);
                    next_token.str = handle;
                    try tokens.append(gpa, next_token);
                    continue :tokenize_loop .start;
                }
            },
            'e', 'E' => {
                i += 1;
                // Handle optional sign
                if (i < text.len and (text[i] == '+' or text[i] == '-')) {
                    i += 1;
                }
                continue :tokenize_loop .numeric_exponent;
            },
            'f', 'F' => {
                next_token.type = .number_float;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            'd', 'D' => {
                next_token.type = .number_double;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            'l', 'L' => {
                next_token.type = .number_long;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .numeric_zero => switch (text[i]) {
            'x', 'X' => {
                i += 1;
                continue :tokenize_loop .numeric_hex;
            },
            'b', 'B' => {
                i += 1;
                continue :tokenize_loop .numeric_binary;
            },
            '0'...'7' => {
                continue :tokenize_loop .numeric_octal;
            },
            '8', '9' => {
                continue :tokenize_loop .numeric;
            },
            '.' => {
                if (i + 1 < text.len and std.ascii.isDigit(text[i + 1])) {
                    i += 1;
                    continue :tokenize_loop .numeric_decimal;
                } else {
                    next_token.type = .number;
                    const token_str = text[next_token.offset..i];
                    const handle = try string_table.put(token_str);
                    next_token.str = handle;
                    try tokens.append(gpa, next_token);
                    continue :tokenize_loop .start;
                }
            },
            'l', 'L' => {
                next_token.type = .number_long;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            'f', 'F' => {
                next_token.type = .number_float;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            'd', 'D' => {
                next_token.type = .number_double;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .numeric_hex => switch (text[i]) {
            '0'...'9', 'a'...'f', 'A'...'F', '_' => {
                i += 1;
                continue :tokenize_loop .numeric_hex;
            },
            '.' => {
                i += 1;
                continue :tokenize_loop .numeric_hex_dot;
            },
            'p', 'P' => {
                i += 1;
                continue :tokenize_loop .numeric_hex_exponent;
            },
            'l', 'L' => {
                next_token.type = .number_long;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .numeric_hex_dot => switch (text[i]) {
            '0'...'9', 'a'...'f', 'A'...'F', '_' => {
                i += 1;
                continue :tokenize_loop .numeric_hex_dot;
            },
            'p', 'P' => {
                i += 1;
                continue :tokenize_loop .numeric_hex_exponent;
            },
            else => {
                // Malformed hex float, emit what we have
                next_token.type = .number_double;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .numeric_hex_exponent => switch (text[i]) {
            '+', '-' => {
                i += 1;
                continue :tokenize_loop .numeric_hex_exponent_digits;
            },
            '0'...'9' => {
                i += 1;
                continue :tokenize_loop .numeric_hex_exponent_digits;
            },
            else => {
                // Malformed hex float, emit what we have
                next_token.type = .number_double;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .numeric_hex_exponent_digits => switch (text[i]) {
            '0'...'9', '_' => {
                i += 1;
                continue :tokenize_loop .numeric_hex_exponent_digits;
            },
            'f', 'F' => {
                next_token.type = .number_float;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            'd', 'D' => {
                next_token.type = .number_double;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => {
                next_token.type = .number_double;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                next_token.type = .number_double;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .numeric_octal => switch (text[i]) {
            '0'...'7' => {
                i += 1;
                continue :tokenize_loop .numeric_octal;
            },
            'l', 'L' => {
                next_token.type = .number_long;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .numeric_binary => switch (text[i]) {
            '0', '1', '_' => {
                i += 1;
                continue :tokenize_loop .numeric_binary;
            },
            'l', 'L' => {
                next_token.type = .number_long;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .numeric_decimal => switch (text[i]) {
            '0'...'9' => {
                i += 1;
                continue :tokenize_loop .numeric_decimal;
            },
            'e', 'E' => {
                i += 1;
                if (i < text.len and (text[i] == '+' or text[i] == '-')) {
                    i += 1;
                }
                continue :tokenize_loop .numeric_exponent;
            },
            'f', 'F' => {
                next_token.type = .number_float;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            'd', 'D' => {
                next_token.type = .number_double;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .numeric_exponent => switch (text[i]) {
            '0'...'9' => {
                i += 1;
                continue :tokenize_loop .numeric_exponent;
            },
            'f', 'F' => {
                next_token.type = .number_float;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            'd', 'D' => {
                next_token.type = .number_double;
                const token_str = text[next_token.offset .. i + 1];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            0 => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                next_token.type = .number;
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .identifier => switch (text[i]) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', '$' => {
                i += 1;
                continue :tokenize_loop .identifier;
            },
            // UTF-8 multi-byte sequences in identifiers
            0x80...0xBF, 0xC0...0xDF, 0xE0...0xEF, 0xF0...0xF7 => {
                i += 1;
                continue :tokenize_loop .identifier_unicode;
            },
            // Unicode escape within identifier: \uXXXX
            '\\' => {
                if (i + 5 < text.len and text[i + 1] == 'u' and
                    std.ascii.isHex(text[i + 2]) and std.ascii.isHex(text[i + 3]) and
                    std.ascii.isHex(text[i + 4]) and std.ascii.isHex(text[i + 5]))
                {
                    i += 6; // Skip \uXXXX
                    continue :tokenize_loop .identifier_unicode;
                } else {
                    // Not a valid unicode escape, end the identifier
                    const token_str = text[next_token.offset..i];
                    next_token.type = Constants.get(token_str) orelse .identifier;
                    const handle = try string_table.put(token_str);
                    next_token.str = handle;
                    try tokens.append(gpa, next_token);
                    continue :tokenize_loop .start;
                }
            },
            0 => {
                const token_str = text[next_token.offset..i];
                next_token.type = Constants.get(token_str) orelse .identifier;
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                const token_str = text[next_token.offset..i];
                next_token.type = Constants.get(token_str) orelse .identifier;
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                continue :tokenize_loop .start;
            },
        },
        .identifier_unicode => switch (text[i]) {
            'a'...'z', 'A'...'Z', '0'...'9', '_', '$' => {
                i += 1;
                continue :tokenize_loop .identifier_unicode;
            },
            // UTF-8 continuation bytes and lead bytes
            0x80...0xBF, 0xC0...0xDF, 0xE0...0xEF, 0xF0...0xF7 => {
                i += 1;
                continue :tokenize_loop .identifier_unicode;
            },
            // Unicode escape within identifier: \uXXXX
            '\\' => {
                if (i + 5 < text.len and text[i + 1] == 'u' and
                    std.ascii.isHex(text[i + 2]) and std.ascii.isHex(text[i + 3]) and
                    std.ascii.isHex(text[i + 4]) and std.ascii.isHex(text[i + 5]))
                {
                    i += 6; // Skip \uXXXX
                    continue :tokenize_loop .identifier_unicode;
                } else {
                    // Not a valid unicode escape, end the identifier
                    const token_str = text[next_token.offset..i];
                    next_token.type = .identifier;
                    const handle = try string_table.put(token_str);
                    next_token.str = handle;
                    try tokens.append(gpa, next_token);
                    continue :tokenize_loop .start;
                }
            },
            0 => {
                const token_str = text[next_token.offset..i];
                next_token.type = .identifier;
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                try tokens.append(gpa, next_token);
                break :tokenize_loop;
            },
            else => {
                const token_str = text[next_token.offset..i];
                next_token.type = .identifier;
                const handle = try string_table.put(token_str);
                next_token.str = handle;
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
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            '\\' => {
                i += 1;
                if (i < text.len) {
                    i += 1;
                }
                continue :tokenize_loop .string_double;
            },
            0 => {
                // End of file or null byte - unterminated string literal
                const handle = try string_table.put(text[next_token.offset..i]);
                next_token.str = handle;
                next_token.type = .@"error";
                try tokens.append(gpa, next_token);
                try errors.append(gpa, .{
                    .offset = next_token.offset,
                    .length = @intCast(i - next_token.offset),
                    .msg = .unterminated_string,
                });
                break :tokenize_loop;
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
                try tokens.append(gpa, next_token);
                i += 1;
                continue :tokenize_loop .start;
            },
            '\\' => {
                i += 1;
                if (i < text.len) {
                    i += 1;
                }
                continue :tokenize_loop .string_single;
            },
            0 => {
                // End of file or null byte - unterminated char literal
                const handle = try string_table.put(text[next_token.offset..i]);
                next_token.str = handle;
                next_token.type = .@"error";
                try tokens.append(gpa, next_token);
                try errors.append(gpa, .{
                    .offset = next_token.offset,
                    .length = @intCast(i - next_token.offset),
                    .msg = .unterminated_char_literal,
                });
                break :tokenize_loop;
            },
            else => {
                i += 1;
                continue :tokenize_loop .string_single;
            },
        },
        .text_block => {
            // Check for EOF - emit error token for unterminated text block
            if (i >= text.len or text[i] == 0) {
                const token_str = text[next_token.offset..i];
                const handle = try string_table.put(token_str);
                next_token.str = handle;
                next_token.type = .@"error";
                try tokens.append(gpa, next_token);
                try errors.append(gpa, .{
                    .offset = next_token.offset,
                    .length = @intCast(i - next_token.offset),
                    .msg = .unterminated_text_block,
                });
                break :tokenize_loop;
            }
            // Look for closing """ (but not \""" which is escaped quote + two quotes)
            // We need 3+ consecutive quotes where the first is NOT escaped
            if (text[i] == '"') {
                // Check if this quote is escaped (preceded by odd number of backslashes)
                var backslash_count: usize = 0;
                var j = i;
                while (j > next_token.offset and text[j - 1] == '\\') {
                    backslash_count += 1;
                    j -= 1;
                }
                const is_escaped = (backslash_count % 2) == 1;

                // Count consecutive quotes
                var quote_count: usize = 0;
                var k = i;
                while (k < text.len and text[k] == '"') {
                    quote_count += 1;
                    k += 1;
                }

                // If not escaped and we have 3+ quotes, close the text block
                // For \"""" (escaped quote + 3 quotes), skip the escaped quote and close at the next 3
                if (!is_escaped and quote_count >= 3) {
                    const token_str = text[next_token.offset..i];
                    const handle = try string_table.put(token_str);
                    next_token.str = handle;
                    next_token.type = .string_literal;
                    try tokens.append(gpa, next_token);
                    i += 3; // consume exactly 3 quotes
                    continue :tokenize_loop .start;
                }
            }
            i += 1;
            continue :tokenize_loop .text_block;
        },
    }
    return .{ .tokens = tokens, .errors = errors, .index = 0 };
}

//TokenTypes are lowercase to distinguish from Ast.Tag
pub const TokenType = enum {
    none, // Sentinel for "no token" - used instead of optionals
    eof,
    @"error", // Invalid/unknown token for error recovery
    identifier,
    annotation,
    number,
    number_double,
    number_float,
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
    sealed_keyword,
    int_keyword,
    short_keyword,
    try_keyword,
    char_keyword,
    final_keyword,
    interface_keyword,
    at_interface_keyword,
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
    bool_literal_true,
    bool_literal_false,
    null_literal,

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
    plusplus,
    minusminus,

    greaterthan,
    greaterthanorequal,
    lessthan,
    lessthanorequal,

    equal,
    equalequal,
    notequal,
    plusequal,
    minusequal,
    starequal,
    slashequal,
    percentequal,
    ampersand,
    ampersandampersand,
    ampersandequal,
    pipe,
    pipepipe,
    pipeequal,
    caret,
    caretequal,
    arrow,
    doublecolon,
    lshift,
    lshiftequal,
    rshift,
    rshiftequal,
    urshift,
    urshiftequal,

    semicolon,
    colon,
    question,
    at,
    tilde,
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
    .{ "sealed", .sealed_keyword },
    // "permits" is a contextual keyword - handled as identifier and checked in grammar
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
    .{ "true", .bool_literal_true },
    .{ "false", .bool_literal_false },
    .{ "null", .null_literal },
    .{ "+", .plus },
    .{ "-", .minus },
    .{ "/", .slash },
    .{ "*", .star },
    .{ "%", .percent },
    .{ "=", .equal },
    .{ "\\", .backslash },
    .{ "?", .question },
    .{ "!", .bang },
    .{ "<", .lessthan },
    .{ ">", .greaterthan },
    .{ "&", .ampersand },
    .{ "|", .pipe },
    .{ "==", .equalequal },
    .{ "!=", .notequal },
    .{ "<=", .lessthanorequal },
    .{ ">=", .greaterthanorequal },
    .{ "&&", .ampersandampersand },
    .{ "||", .pipepipe },
    .{ "->", .arrow },
    .{ "::", .doublecolon },
    .{ "++", .plusplus },
    .{ "--", .minusminus },
    .{ "+=", .plusequal },
    .{ "-=", .minusequal },
    .{ "*=", .starequal },
    .{ "/=", .slashequal },
    .{ "%=", .percentequal },
    .{ "&=", .ampersandequal },
    .{ "|=", .pipeequal },
    .{ "^=", .caretequal },
    .{ "^", .caret },
    .{ "<<=", .lshiftequal },
    .{ "<<", .lshift },
    .{ ">>>=", .urshiftequal },
    .{ ">>>", .urshift },
    .{ ">>=", .rshiftequal },
    .{ ">>", .rshift },
    .{ "~", .tilde },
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

test "hex literal" {
    var debug_alloc: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_alloc.allocator();
    var string_table = StringTable.init(gpa);

    const code = "int x = 0xFF;\x00";
    const expected = [_]TokenType{
        .int_keyword,
        .identifier,
        .equal,
        .number,
        .semicolon,
    };

    const tokens = try tokenize(code, &string_table, gpa);
    const token_types = try extract(gpa, Token, tokens.tokens.items, "type");
    try std.testing.expectEqualSlices(TokenType, &expected, token_types);
    try std.testing.expectEqualStrings("0xFF", string_table.toSlice(tokens.tokens.items[3].str));
}

test "octal literal" {
    var debug_alloc: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_alloc.allocator();
    var string_table = StringTable.init(gpa);

    const code = "int x = 0755;\x00";
    const expected = [_]TokenType{
        .int_keyword,
        .identifier,
        .equal,
        .number,
        .semicolon,
    };

    const tokens = try tokenize(code, &string_table, gpa);
    const token_types = try extract(gpa, Token, tokens.tokens.items, "type");
    try std.testing.expectEqualSlices(TokenType, &expected, token_types);
    try std.testing.expectEqualStrings("0755", string_table.toSlice(tokens.tokens.items[3].str));
}

test "binary literal" {
    var debug_alloc: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_alloc.allocator();
    var string_table = StringTable.init(gpa);

    const code = "int x = 0b1010;\x00";
    const expected = [_]TokenType{
        .int_keyword,
        .identifier,
        .equal,
        .number,
        .semicolon,
    };

    const tokens = try tokenize(code, &string_table, gpa);
    const token_types = try extract(gpa, Token, tokens.tokens.items, "type");
    try std.testing.expectEqualSlices(TokenType, &expected, token_types);
    try std.testing.expectEqualStrings("0b1010", string_table.toSlice(tokens.tokens.items[3].str));
}

test "hex long literal" {
    var debug_alloc: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_alloc.allocator();
    var string_table = StringTable.init(gpa);

    const code = "long x = 0xDEADBEEFL;\x00";
    const expected = [_]TokenType{
        .long_keyword,
        .identifier,
        .equal,
        .number_long,
        .semicolon,
    };

    const tokens = try tokenize(code, &string_table, gpa);
    const token_types = try extract(gpa, Token, tokens.tokens.items, "type");
    try std.testing.expectEqualSlices(TokenType, &expected, token_types);
}

test "hex float literal" {
    var debug_alloc: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_alloc.allocator();
    var string_table = StringTable.init(gpa);

    const code = "double x = 0x1.0p10;\x00";
    const expected = [_]TokenType{
        .double_keyword,
        .identifier,
        .equal,
        .number_double,
        .semicolon,
    };

    const tokens = try tokenize(code, &string_table, gpa);
    const token_types = try extract(gpa, Token, tokens.tokens.items, "type");
    try std.testing.expectEqualSlices(TokenType, &expected, token_types);
    try std.testing.expectEqualStrings("0x1.0p10", string_table.toSlice(tokens.tokens.items[3].str));
}

test "hex float literal with negative exponent" {
    var debug_alloc: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_alloc.allocator();
    var string_table = StringTable.init(gpa);

    const code = "float x = 0xABp-5f;\x00";
    const expected = [_]TokenType{
        .float_keyword,
        .identifier,
        .equal,
        .number_float,
        .semicolon,
    };

    const tokens = try tokenize(code, &string_table, gpa);
    const token_types = try extract(gpa, Token, tokens.tokens.items, "type");
    try std.testing.expectEqualSlices(TokenType, &expected, token_types);
    try std.testing.expectEqualStrings("0xABp-5f", string_table.toSlice(tokens.tokens.items[3].str));
}
