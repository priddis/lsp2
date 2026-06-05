const std = @import("std");

// ============================================================================
// JSON-RPC Types
// ============================================================================

pub const JsonRpcMessage = struct {
    jsonrpc: []const u8 = "2.0",
    id: ?Id = null,
    method: ?[]const u8 = null,
    params: ?std.json.Value = null,
    result: ?std.json.Value = null,
    @"error": ?ResponseError = null,

    pub const Id = union(enum) {
        integer: i64,
        string: []const u8,

        pub fn jsonParse(_: std.mem.Allocator, source: anytype, _: std.json.ParseOptions) !Id {
            switch (source.*) {
                .number => |n| return .{ .integer = n.int },
                .string => |s| return .{ .string = s },
                else => return error.UnexpectedToken,
            }
        }

        pub fn jsonStringify(self: Id, jws: anytype) !void {
            switch (self) {
                .integer => |i| try jws.write(i),
                .string => |s| try jws.write(s),
            }
        }
    };
};

pub const ResponseError = struct {
    code: i32,
    message: []const u8,
    data: ?std.json.Value = null,

    pub const Code = struct {
        pub const ParseError: i32 = -32700;
        pub const InvalidRequest: i32 = -32600;
        pub const MethodNotFound: i32 = -32601;
        pub const InvalidParams: i32 = -32602;
        pub const InternalError: i32 = -32603;
        pub const ServerNotInitialized: i32 = -32002;
        pub const UnknownErrorCode: i32 = -32001;
        pub const RequestCancelled: i32 = -32800;
        pub const ContentModified: i32 = -32801;
    };
};

// ============================================================================
// LSP Base Types
// ============================================================================

pub const Position = struct {
    line: u32,
    character: u32,
};

pub const Range = struct {
    start: Position,
    end: Position,
};

pub const Location = struct {
    uri: []const u8,
    range: Range,
};

pub const TextDocumentIdentifier = struct {
    uri: []const u8,
};

pub const VersionedTextDocumentIdentifier = struct {
    uri: []const u8,
    version: i32,
};

pub const TextDocumentItem = struct {
    uri: []const u8,
    languageId: []const u8,
    version: i32,
    text: []const u8,
};

pub const TextDocumentPositionParams = struct {
    textDocument: TextDocumentIdentifier,
    position: Position,
};

pub const TextDocumentContentChangeEvent = struct {
    text: []const u8,
    range: ?Range = null,
    rangeLength: ?u32 = null,
};

// ============================================================================
// Initialize
// ============================================================================

pub const InitializeParams = struct {
    processId: ?i32 = null,
    rootUri: ?[]const u8 = null,
    rootPath: ?[]const u8 = null,
    capabilities: ClientCapabilities = .{},
    workspaceFolders: ?[]const WorkspaceFolder = null,
};

pub const ClientCapabilities = struct {
    textDocument: ?TextDocumentClientCapabilities = null,
    workspace: ?WorkspaceClientCapabilities = null,
};

pub const TextDocumentClientCapabilities = struct {
    synchronization: ?struct {
        dynamicRegistration: ?bool = null,
        willSave: ?bool = null,
        willSaveWaitUntil: ?bool = null,
        didSave: ?bool = null,
    } = null,
    completion: ?struct {
        dynamicRegistration: ?bool = null,
        completionItem: ?struct {
            snippetSupport: ?bool = null,
        } = null,
    } = null,
    hover: ?struct {
        dynamicRegistration: ?bool = null,
        contentFormat: ?[]const []const u8 = null,
    } = null,
    definition: ?struct {
        dynamicRegistration: ?bool = null,
        linkSupport: ?bool = null,
    } = null,
    references: ?struct {
        dynamicRegistration: ?bool = null,
    } = null,
};

pub const WorkspaceClientCapabilities = struct {
    workspaceFolders: ?bool = null,
};

pub const WorkspaceFolder = struct {
    uri: []const u8,
    name: []const u8,
};

pub const InitializeResult = struct {
    capabilities: ServerCapabilities,
    serverInfo: ?ServerInfo = null,
};

pub const ServerCapabilities = struct {
    textDocumentSync: ?TextDocumentSyncOptions = null,
    hoverProvider: ?bool = null,
    completionProvider: ?CompletionOptions = null,
    definitionProvider: ?bool = null,
    referencesProvider: ?bool = null,
    documentSymbolProvider: ?bool = null,
    workspaceSymbolProvider: ?bool = null,
};

pub const TextDocumentSyncOptions = struct {
    openClose: ?bool = null,
    change: ?TextDocumentSyncKind = null,
    save: ?SaveOptions = null,
};

pub const TextDocumentSyncKind = enum(u8) {
    None = 0,
    Full = 1,
    Incremental = 2,

    pub fn jsonStringify(self: TextDocumentSyncKind, jws: anytype) !void {
        try jws.write(@intFromEnum(self));
    }
};

pub const SaveOptions = struct {
    includeText: ?bool = null,
};

pub const CompletionOptions = struct {
    triggerCharacters: ?[]const []const u8 = null,
    resolveProvider: ?bool = null,
};

// ============================================================================
// Completion
// ============================================================================

pub const CompletionParams = struct {
    textDocument: TextDocumentIdentifier,
    position: Position,
};

pub const CompletionItemKind = enum(u8) {
    Text = 1,
    Method = 2,
    Function = 3,
    Constructor = 4,
    Field = 5,
    Variable = 6,
    Class = 7,
    Interface = 8,
    Module = 9,
    Property = 10,
    Unit = 11,
    Value = 12,
    Enum = 13,
    Keyword = 14,
    Snippet = 15,
    Color = 16,
    File = 17,
    Reference = 18,
    Folder = 19,
    EnumMember = 20,
    Constant = 21,
    Struct = 22,
    Event = 23,
    Operator = 24,
    TypeParameter = 25,

    pub fn jsonStringify(self: CompletionItemKind, jws: anytype) !void {
        try jws.write(@intFromEnum(self));
    }
};

pub const CompletionItem = struct {
    label: []const u8,
    kind: ?CompletionItemKind = null,
    detail: ?[]const u8 = null,
    insertText: ?[]const u8 = null,
};

pub const ServerInfo = struct {
    name: []const u8,
    version: ?[]const u8 = null,
};

// ============================================================================
// Document Sync
// ============================================================================

pub const DidOpenTextDocumentParams = struct {
    textDocument: TextDocumentItem,
};

pub const DidChangeTextDocumentParams = struct {
    textDocument: VersionedTextDocumentIdentifier,
    contentChanges: []const TextDocumentContentChangeEvent,
};

pub const DidCloseTextDocumentParams = struct {
    textDocument: TextDocumentIdentifier,
};

pub const DidSaveTextDocumentParams = struct {
    textDocument: TextDocumentIdentifier,
    text: ?[]const u8 = null,
};

// ============================================================================
// Definition
// ============================================================================

pub const DefinitionParams = struct {
    textDocument: TextDocumentIdentifier,
    position: Position,
};

// ============================================================================
// References
// ============================================================================

pub const ReferenceParams = struct {
    textDocument: TextDocumentIdentifier,
    position: Position,
    context: ReferenceContext,
};

pub const ReferenceContext = struct {
    includeDeclaration: bool,
};

// ============================================================================
// Hover
// ============================================================================

pub const HoverParams = struct {
    textDocument: TextDocumentIdentifier,
    position: Position,
};

pub const Hover = struct {
    contents: MarkupContent,
    range: ?Range = null,
};

pub const MarkupContent = struct {
    kind: []const u8, // "plaintext" or "markdown"
    value: []const u8,
};

// ============================================================================
// Document Symbols
// ============================================================================

pub const DocumentSymbolParams = struct {
    textDocument: TextDocumentIdentifier,
};

pub const SymbolKind = enum(u8) {
    File = 1,
    Module = 2,
    Namespace = 3,
    Package = 4,
    Class = 5,
    Method = 6,
    Property = 7,
    Field = 8,
    Constructor = 9,
    Enum = 10,
    Interface = 11,
    Function = 12,
    Variable = 13,
    Constant = 14,
    String = 15,
    Number = 16,
    Boolean = 17,
    Array = 18,
    Object = 19,
    Key = 20,
    Null = 21,
    EnumMember = 22,
    Struct = 23,
    Event = 24,
    Operator = 25,
    TypeParameter = 26,

    pub fn jsonStringify(self: SymbolKind, jws: anytype) !void {
        try jws.write(@intFromEnum(self));
    }
};

pub const DocumentSymbol = struct {
    name: []const u8,
    detail: ?[]const u8 = null,
    kind: SymbolKind,
    range: Range,
    selectionRange: Range,
    children: ?[]const DocumentSymbol = null,
};

pub const SymbolInformation = struct {
    name: []const u8,
    kind: SymbolKind,
    location: Location,
    containerName: ?[]const u8 = null,
};

// ============================================================================
// Workspace Symbols
// ============================================================================

pub const WorkspaceSymbolParams = struct {
    query: []const u8,
};

// ============================================================================
// Diagnostics
// ============================================================================

pub const PublishDiagnosticsParams = struct {
    uri: []const u8,
    version: ?i32 = null,
    diagnostics: []const Diagnostic,
};

pub const Diagnostic = struct {
    range: Range,
    severity: ?DiagnosticSeverity = null,
    code: ?[]const u8 = null,
    source: ?[]const u8 = null,
    message: []const u8,
};

pub const DiagnosticSeverity = enum(u8) {
    Error = 1,
    Warning = 2,
    Information = 3,
    Hint = 4,

    pub fn jsonStringify(self: DiagnosticSeverity, jws: anytype) !void {
        try jws.write(@intFromEnum(self));
    }
};
