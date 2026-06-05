const std = @import("std");
const types = @import("types.zig");
const transport = @import("transport.zig");
const Db = @import("../db/Db.zig");
const Ast = @import("../parser/Ast.zig");
const Parser = @import("../parser/Parser.zig");
const Extractor = @import("../db/extractor.zig");
const Resolver = @import("../db/resolver.zig");
const StringTable = @import("../StringTable.zig");

const log = std.log.scoped(.lsp);
const Server = @This();

allocator: std.mem.Allocator,
io: std.Io,
strings: StringTable,
db: Db,

// Open documents (uri -> content)
documents: std.StringHashMap(Document),

// State
initialized: bool = false,
shutdown_requested: bool = false,
root_uri: ?[]const u8 = null,

const Document = struct {
    content: [:0]u8,
    version: i32,
    ast: Ast,
    file_index: Db.File.Index,

    fn deinit(self: *Document, allocator: std.mem.Allocator) void {
        allocator.free(self.content);
        self.ast.deinit();
    }
};

pub fn init(self: *Server, allocator: std.mem.Allocator, io: std.Io) void {
    self.* = .{
        .allocator = allocator,
        .io = io,
        .strings = StringTable.init(allocator),
        .db = undefined,
        .documents = std.StringHashMap(Document).init(allocator),
    };
    self.db = Db.init(allocator, &self.strings);
}

pub fn deinit(self: *Server) void {
    var iter = self.documents.iterator();
    while (iter.next()) |entry| {
        self.allocator.free(entry.key_ptr.*);
        entry.value_ptr.deinit(self.allocator);
    }
    self.documents.deinit();
    self.db.deinit();
    self.strings.deinit();
    if (self.root_uri) |uri| self.allocator.free(uri);
}

pub fn run(self: *Server) !void {
    log.info("Java LSP server starting...", .{});

    var read_buffer: [16 * 1024]u8 = undefined;
    var stdin_reader = std.Io.File.stdin().readerStreaming(self.io, &read_buffer);
    const reader = &stdin_reader.interface;

    while (!self.shutdown_requested) {
        const message = transport.readMessage(self.allocator, reader) catch |err| switch (err) {
            error.EndOfStream => {
                log.info("Client disconnected", .{});
                break;
            },
            else => {
                log.err("Failed to read message: {}", .{err});
                continue;
            },
        };
        defer message.deinit();

        self.handleMessage(message.value) catch |err| {
            log.err("Failed to handle message: {}", .{err});
        };
    }

    log.info("Server shutting down", .{});
}

fn handleMessage(self: *Server, message: std.json.Value) !void {
    const obj = message.object;

    // Get request ID (null for notifications)
    const id: ?types.JsonRpcMessage.Id = blk: {
        if (obj.get("id")) |id_val| {
            switch (id_val) {
                .integer => |i| break :blk .{ .integer = i },
                .string => |s| break :blk .{ .string = s },
                else => break :blk null,
            }
        }
        break :blk null;
    };

    const method = obj.get("method") orelse {
        if (id) |i| {
            try transport.sendError(self.io, self.allocator, i, types.ResponseError.Code.InvalidRequest, "Missing method");
        }
        return;
    };
    const method_str = method.string;
    log.debug("→ {s}", .{method_str});

    // Get params
    const params = obj.get("params");

    // Dispatch based on method
    if (std.mem.eql(u8, method_str, "initialize")) {
        const req_id = id orelse return self.logInvalidRequest("initialize requires id");
        try self.handleInitialize(req_id, params);
    } else if (std.mem.eql(u8, method_str, "initialized")) {
        try self.handleInitialized();
    } else if (std.mem.eql(u8, method_str, "shutdown")) {
        const req_id = id orelse return self.logInvalidRequest("shutdown requires id");
        try self.handleShutdown(req_id);
    } else if (std.mem.eql(u8, method_str, "exit")) {
        self.shutdown_requested = true;
    } else if (std.mem.eql(u8, method_str, "textDocument/didOpen")) {
        const p = params orelse return self.logInvalidRequest("didOpen requires params");
        try self.handleDidOpen(p);
    } else if (std.mem.eql(u8, method_str, "textDocument/didChange")) {
        const p = params orelse return self.logInvalidRequest("didChange requires params");
        try self.handleDidChange(p);
    } else if (std.mem.eql(u8, method_str, "textDocument/didClose")) {
        const p = params orelse return self.logInvalidRequest("didClose requires params");
        try self.handleDidClose(p);
    } else if (std.mem.eql(u8, method_str, "textDocument/didSave")) {
        // No action needed for now
    } else if (std.mem.eql(u8, method_str, "textDocument/completion")) {
        const req_id = id orelse return self.logInvalidRequest("completion requires id");
        const p = params orelse return self.sendInvalidParams(req_id, "completion requires params");
        try self.handleCompletion(req_id, p);
    } else if (std.mem.eql(u8, method_str, "textDocument/definition")) {
        const req_id = id orelse return self.logInvalidRequest("definition requires id");
        const p = params orelse return self.sendInvalidParams(req_id, "definition requires params");
        try self.handleDefinition(req_id, p);
    } else if (std.mem.eql(u8, method_str, "textDocument/references")) {
        const req_id = id orelse return self.logInvalidRequest("references requires id");
        const p = params orelse return self.sendInvalidParams(req_id, "references requires params");
        try self.handleReferences(req_id, p);
    } else if (std.mem.eql(u8, method_str, "textDocument/hover")) {
        const req_id = id orelse return self.logInvalidRequest("hover requires id");
        const p = params orelse return self.sendInvalidParams(req_id, "hover requires params");
        try self.handleHover(req_id, p);
    } else if (std.mem.eql(u8, method_str, "textDocument/documentSymbol")) {
        const req_id = id orelse return self.logInvalidRequest("documentSymbol requires id");
        const p = params orelse return self.sendInvalidParams(req_id, "documentSymbol requires params");
        try self.handleDocumentSymbol(req_id, p);
    } else if (std.mem.eql(u8, method_str, "workspace/symbol")) {
        const req_id = id orelse return self.logInvalidRequest("workspaceSymbol requires id");
        const p = params orelse return self.sendInvalidParams(req_id, "workspaceSymbol requires params");
        try self.handleWorkspaceSymbol(req_id, p);
    } else if (std.mem.eql(u8, method_str, "$/cancelRequest")) {
        // Ignore cancel requests for now
    } else if (std.mem.eql(u8, method_str, "$/setTrace")) {
        // Ignore trace settings
    } else {
        if (id) |i| {
            try transport.sendError(self.io, self.allocator, i, types.ResponseError.Code.MethodNotFound, "Method not found");
        }
    }
}

fn logInvalidRequest(_: *Server, msg: []const u8) void {
    log.warn("Invalid request: {s}", .{msg});
}

fn sendInvalidParams(self: *Server, id: types.JsonRpcMessage.Id, msg: []const u8) void {
    transport.sendError(self.io, self.allocator, id, types.ResponseError.Code.InvalidParams, msg) catch {};
}

// ========================================================================
// Lifecycle Handlers
// ========================================================================

fn handleInitialize(self: *Server, id: types.JsonRpcMessage.Id, params: ?std.json.Value) !void {
    if (params) |p| {
        if (p.object.get("rootUri")) |root| {
            if (root != .null) {
                log.info("rootUri={s}", .{root.string});
                self.root_uri = try self.allocator.dupe(u8, root.string);
            } else {
                log.info("rootUri=null", .{});
            }
        }
        if (p.object.get("clientInfo")) |ci| {
            if (ci.object.get("name")) |name| log.info("client={s}", .{name.string});
        }
    }

    const result = types.InitializeResult{
        .capabilities = .{
            .textDocumentSync = .{
                .openClose = true,
                .change = .Full,
                .save = .{ .includeText = true },
            },
            .hoverProvider = true,
            .completionProvider = .{
                .triggerCharacters = &.{"."},
            },
            .definitionProvider = true,
            .referencesProvider = true,
            .documentSymbolProvider = true,
            .workspaceSymbolProvider = true,
        },
        .serverInfo = .{
            .name = "java-lsp",
            .version = "0.1.0",
        },
    };

    try transport.sendResponse(self.io, self.allocator, id, result);
}

fn handleInitialized(self: *Server) !void {
    self.initialized = true;
    log.info("Server initialized", .{});

    // Index workspace if root_uri is set
    if (self.root_uri) |uri| {
        self.indexWorkspace(uri) catch |err| {
            log.err("Failed to index workspace: {}", .{err});
        };
    }
}

fn handleShutdown(self: *Server, id: types.JsonRpcMessage.Id) !void {
    self.shutdown_requested = true;
    try transport.sendNullResponse(self.io, self.allocator, id);
}

// ========================================================================
// Document Sync Handlers
// ========================================================================

fn handleDidOpen(self: *Server, params: std.json.Value) !void {
    const text_doc = (params.object.get("textDocument") orelse return).object;
    const uri = (text_doc.get("uri") orelse return).string;
    const text = (text_doc.get("text") orelse return).string;
    const version = @as(i32, @intCast((text_doc.get("version") orelse return).integer));

    // Store document
    const uri_copy = try self.allocator.dupe(u8, uri);
    errdefer self.allocator.free(uri_copy);

    const content = try self.allocator.allocSentinel(u8, text.len, 0);
    @memcpy(content, text);

    var doc: Document = .{
        .content = content,
        .version = version,
        .ast = undefined,
        .file_index = .none,
    };

    // Parse and extract
    self.parseDocument(&doc, uri) catch |err| {
        log.err("Failed to parse document {s}: {}", .{ uri, err });
    };

    try self.documents.put(uri_copy, doc);

    // Send diagnostics
    try self.publishDiagnostics(uri, &doc);
}

fn handleDidChange(self: *Server, params: std.json.Value) !void {
    const text_doc = (params.object.get("textDocument") orelse return).object;
    const uri = (text_doc.get("uri") orelse return).string;
    const version = @as(i32, @intCast((text_doc.get("version") orelse return).integer));
    const changes = (params.object.get("contentChanges") orelse return).array;

    const doc = self.documents.getPtr(uri) orelse return;

    // For full sync, take the last change
    if (changes.items.len > 0) {
        const last_change = changes.items[changes.items.len - 1].object;
        const text = (last_change.get("text") orelse return).string;

        // Free old content
        self.allocator.free(doc.content);
        doc.ast.deinit();

        // Store new content
        const content = try self.allocator.allocSentinel(u8, text.len, 0);
        @memcpy(content, text);
        doc.content = content;
        doc.version = version;

        // Re-parse
        self.parseDocument(doc, uri) catch |err| {
            log.err("Failed to parse document {s}: {}", .{ uri, err });
        };

        // Send diagnostics
        try self.publishDiagnostics(uri, doc);
    }
}

fn handleDidClose(self: *Server, params: std.json.Value) !void {
    const text_doc = (params.object.get("textDocument") orelse return).object;
    const uri = (text_doc.get("uri") orelse return).string;

    if (self.documents.fetchRemove(uri)) |kv| {
        self.allocator.free(kv.key);
        var doc = kv.value;
        doc.deinit(self.allocator);
    }
}

// ========================================================================
// Feature Handlers
// ========================================================================

fn handleDefinition(self: *Server, id: types.JsonRpcMessage.Id, params: std.json.Value) !void {
    const text_doc_val = params.object.get("textDocument") orelse return transport.sendNullResponse(self.io, self.allocator, id);
    const text_doc = text_doc_val.object;
    const uri = text_doc.get("uri") orelse return transport.sendNullResponse(self.io, self.allocator, id);
    const position_val = params.object.get("position") orelse return transport.sendNullResponse(self.io, self.allocator, id);
    const position = position_val.object;
    const line = position.get("line") orelse return transport.sendNullResponse(self.io, self.allocator, id);
    const character = position.get("character") orelse return transport.sendNullResponse(self.io, self.allocator, id);

    const doc = self.documents.get(uri.string) orelse {
        try transport.sendNullResponse(self.io, self.allocator, id);
        return;
    };

    const ast = doc.ast;
    // Convert position to offset
    const offset = self.positionToOffset(doc.content, @intCast(line.integer), @intCast(character.integer));
    log.debug("definition: line={d} char={d} offset={d} file_index={d}", .{ line.integer, character.integer, offset, @intFromEnum(doc.file_index) });

    // Find node at offset
    const node = ast.findNodeAtOffset(offset);
    if (node == .none) {
        log.debug("definition: no node at offset {d}", .{offset});
        try transport.sendNullResponse(self.io, self.allocator, id);
        return;
    }
    log.debug("definition: node={d} tag={s} text={s}", .{ @intFromEnum(node), @tagName(ast.getTag(node)), self.strings.toSlice(ast.getText(node)) });

    // Try to find definition
    if (self.findDefinitionForNode(&ast, node, doc.file_index)) |def| {
        log.debug("definition: found def tag={s}", .{@tagName(def)});
        const loc = Resolver.getDefinitionLocation(&self.db, def);
        const file = self.db.getFile(loc.file);
        const file_uri = self.strings.toSlice(file.path);
        log.debug("definition: target uri={s} offset={d}", .{ file_uri, loc.offset });

        // Get document content for position conversion
        const target_doc = self.documents.get(file_uri);
        const start_pos = if (target_doc) |d|
            self.offsetToPosition(d.content, loc.offset)
        else blk: {
            log.debug("definition: target doc not open, returning line 0:0", .{});
            break :blk types.Position{ .line = 0, .character = 0 };
        };

        const result = types.Location{
            .uri = file_uri,
            .range = .{
                .start = start_pos,
                .end = start_pos,
            },
        };

        try transport.sendResponse(self.io, self.allocator, id, result);
    } else {
        log.debug("definition: no definition found for node tag={s}", .{@tagName(ast.getTag(node))});
        try transport.sendNullResponse(self.io, self.allocator, id);
    }
}

fn handleReferences(self: *Server, id: types.JsonRpcMessage.Id, params: std.json.Value) !void {
    const empty_locations = @as([]const types.Location, &.{});
    const text_doc_val = params.object.get("textDocument") orelse return transport.sendResponse(self.io, self.allocator, id, empty_locations);
    const text_doc = text_doc_val.object;
    const uri = text_doc.get("uri") orelse return transport.sendResponse(self.io, self.allocator, id, empty_locations);
    const position_val = params.object.get("position") orelse return transport.sendResponse(self.io, self.allocator, id, empty_locations);
    const position = position_val.object;
    const line = @as(u32, @intCast((position.get("line") orelse return transport.sendResponse(self.io, self.allocator, id, empty_locations)).integer));
    const character = @as(u32, @intCast((position.get("character") orelse return transport.sendResponse(self.io, self.allocator, id, empty_locations)).integer));

    const doc = self.documents.get(uri.string) orelse {
        try transport.sendResponse(self.io, self.allocator, id, @as([]const types.Location, &.{}));
        return;
    };

    const offset = self.positionToOffset(doc.content, line, character);
    const node = doc.ast.findNodeAtOffset(offset);
    if (node == .none) {
        try transport.sendResponse(self.io, self.allocator, id, @as([]const types.Location, &.{}));
        return;
    }

    var locations: std.ArrayList(types.Location) = .empty;
    defer locations.deinit(self.allocator);

    // Find what we're looking at and get its references
    if (self.findDefinitionForNode(&doc.ast, node, doc.file_index)) |def| {
        switch (def) {
            .method => |method_idx| {
                const refs = try Resolver.findMethodReferences(&self.db, method_idx, self.allocator);
                defer self.allocator.free(refs);

                for (refs) |ref_idx| {
                    const call = self.db.method_calls.items[@intFromEnum(ref_idx)];
                    const file = self.db.getFile(call.file);
                    const file_uri = self.strings.toSlice(file.path);

                    if (self.documents.get(file_uri)) |ref_doc| {
                        const pos = self.offsetToPosition(ref_doc.content, call.offset);
                        try locations.append(self.allocator, .{
                            .uri = file_uri,
                            .range = .{ .start = pos, .end = pos },
                        });
                    }
                }
            },
            .field => |field_idx| {
                const refs = try Resolver.findFieldReferences(&self.db, field_idx, self.allocator);
                defer self.allocator.free(refs);

                for (refs) |ref_idx| {
                    const ref = self.db.field_refs.items[@intFromEnum(ref_idx)];
                    const file = self.db.getFile(ref.file);
                    const file_uri = self.strings.toSlice(file.path);

                    if (self.documents.get(file_uri)) |ref_doc| {
                        const pos = self.offsetToPosition(ref_doc.content, ref.offset);
                        try locations.append(self.allocator, .{
                            .uri = file_uri,
                            .range = .{ .start = pos, .end = pos },
                        });
                    }
                }
            },
            .class => |class_idx| {
                const refs = try Resolver.findClassReferences(&self.db, class_idx, self.allocator);
                defer self.allocator.free(refs);

                for (refs) |ref_idx| {
                    const ref = self.db.type_refs.items[@intFromEnum(ref_idx)];
                    const file = self.db.getFile(ref.file);
                    const file_uri = self.strings.toSlice(file.path);

                    if (self.documents.get(file_uri)) |ref_doc| {
                        const pos = self.offsetToPosition(ref_doc.content, ref.offset);
                        try locations.append(self.allocator, .{
                            .uri = file_uri,
                            .range = .{ .start = pos, .end = pos },
                        });
                    }
                }
            },
            .parameter => {},
        }
    }

    try transport.sendResponse(self.io, self.allocator, id, locations.items);
}

fn handleHover(self: *Server, id: types.JsonRpcMessage.Id, params: std.json.Value) !void {
    const text_doc_val = params.object.get("textDocument") orelse return transport.sendNullResponse(self.io, self.allocator, id);
    const text_doc = text_doc_val.object;
    const uri = text_doc.get("uri") orelse return transport.sendNullResponse(self.io, self.allocator, id);
    const position_val = params.object.get("position") orelse return transport.sendNullResponse(self.io, self.allocator, id);
    const position = position_val.object;
    const line = position.get("line") orelse return transport.sendNullResponse(self.io, self.allocator, id);
    const character = position.get("character") orelse return transport.sendNullResponse(self.io, self.allocator, id);

    const doc = self.documents.get(uri.string) orelse {
        try transport.sendNullResponse(self.io, self.allocator, id);
        return;
    };

    const offset = self.positionToOffset(doc.content, @intCast(line.integer), @intCast(character.integer));
    const node = doc.ast.findNodeAtOffset(offset);
    if (node == .none) {
        try transport.sendNullResponse(self.io, self.allocator, id);
        return;
    }

    // Get hover info based on node type
    var hover_buf: [1024]u8 = undefined;
    if (self.getHoverInfo(&doc.ast, node, &hover_buf)) |info| {
        const result = types.Hover{
            .contents = .{
                .kind = "markdown",
                .value = info,
            },
        };
        try transport.sendResponse(self.io, self.allocator, id, result);
    } else {
        try transport.sendNullResponse(self.io, self.allocator, id);
    }
}

fn handleDocumentSymbol(self: *Server, id: types.JsonRpcMessage.Id, params: std.json.Value) !void {
    const empty_symbols = @as([]const types.SymbolInformation, &.{});
    const text_doc_val = params.object.get("textDocument") orelse return transport.sendResponse(self.io, self.allocator, id, empty_symbols);
    const text_doc = text_doc_val.object;
    const uri = text_doc.get("uri") orelse return transport.sendResponse(self.io, self.allocator, id, empty_symbols);

    const doc = self.documents.get(uri.string) orelse {
        try transport.sendResponse(self.io, self.allocator, id, @as([]const types.SymbolInformation, &.{}));
        return;
    };

    var symbols: std.ArrayList(types.SymbolInformation) = .empty;
    defer symbols.deinit(self.allocator);

    // Get file index
    const file_index = doc.file_index;
    const file = self.db.getFile(file_index);

    // Add classes
    const classes = self.db.classes.items[file.top_level_classes.offset..][0..file.top_level_classes.length];
    for (classes) |*class| {
        // Skip stale classes
        if (!self.db.isClassValid(class)) continue;

        const name = self.strings.toSlice(class.name);
        const pos = self.offsetToPosition(doc.content, class.offset);

        const kind: types.SymbolKind = if (class.flags.is_interface)
            .Interface
        else if (class.flags.is_enum)
            .Enum
        else
            .Class;

        try symbols.append(self.allocator, .{
            .name = name,
            .kind = kind,
            .location = .{
                .uri = uri.string,
                .range = .{ .start = pos, .end = pos },
            },
        });

        // Add methods
        const methods = self.db.getMethodsSlice(class.methods);
        for (methods) |*method| {
            // Skip stale methods
            if (!self.db.isMethodValid(method)) continue;

            const method_name = self.strings.toSlice(method.name);
            const method_pos = self.offsetToPosition(doc.content, method.offset);

            const method_kind: types.SymbolKind = if (method.flags.is_constructor)
                .Constructor
            else
                .Method;

            try symbols.append(self.allocator, .{
                .name = method_name,
                .kind = method_kind,
                .location = .{
                    .uri = uri.string,
                    .range = .{ .start = method_pos, .end = method_pos },
                },
                .containerName = name,
            });
        }

        // Add fields
        const fields = self.db.getFieldsSlice(class.fields);
        for (fields) |*field| {
            // Skip stale fields
            if (!self.db.isFieldValid(field)) continue;

            const field_name = self.strings.toSlice(field.name);
            const field_pos = self.offsetToPosition(doc.content, field.offset);

            try symbols.append(self.allocator, .{
                .name = field_name,
                .kind = .Field,
                .location = .{
                    .uri = uri.string,
                    .range = .{ .start = field_pos, .end = field_pos },
                },
                .containerName = name,
            });
        }
    }

    try transport.sendResponse(self.io, self.allocator, id, symbols.items);
}

fn handleWorkspaceSymbol(self: *Server, id: types.JsonRpcMessage.Id, params: std.json.Value) !void {
    const query = if (params.object.get("query")) |q| q.string else "";

    var symbols: std.ArrayList(types.SymbolInformation) = .empty;
    defer symbols.deinit(self.allocator);

    // Search all classes
    for (self.db.classes.items) |*class| {
        // Skip stale classes
        if (!self.db.isClassValid(class)) continue;

        const class_name = self.strings.toSlice(class.name);

        // Filter by query (case-insensitive substring match)
        if (query.len == 0 or containsIgnoreCase(class_name, query)) {
            const file = self.db.getFile(class.file);
            const file_uri = self.strings.toSlice(file.path);

            // Get position from offset (use first open document or default to 0,0)
            const pos = if (self.documents.get(file_uri)) |doc|
                self.offsetToPosition(doc.content, class.offset)
            else
                types.Position{ .line = 0, .character = 0 };

            const kind: types.SymbolKind = if (class.flags.is_interface)
                .Interface
            else if (class.flags.is_enum)
                .Enum
            else
                .Class;

            try symbols.append(self.allocator, .{
                .name = class_name,
                .kind = kind,
                .location = .{
                    .uri = file_uri,
                    .range = .{ .start = pos, .end = pos },
                },
            });
        }
    }

    // Search all methods
    for (self.db.methods.items) |*method| {
        // Skip stale methods
        if (!self.db.isMethodValid(method)) continue;

        const method_name = self.strings.toSlice(method.name);

        if (query.len == 0 or containsIgnoreCase(method_name, query)) {
            const class = self.db.getClass(method.class);
            const class_name = self.strings.toSlice(class.name);
            const file = self.db.getFile(class.file);
            const file_uri = self.strings.toSlice(file.path);

            const pos = if (self.documents.get(file_uri)) |doc|
                self.offsetToPosition(doc.content, method.offset)
            else
                types.Position{ .line = 0, .character = 0 };

            const kind: types.SymbolKind = if (method.flags.is_constructor)
                .Constructor
            else
                .Method;

            try symbols.append(self.allocator, .{
                .name = method_name,
                .kind = kind,
                .location = .{
                    .uri = file_uri,
                    .range = .{ .start = pos, .end = pos },
                },
                .containerName = class_name,
            });
        }
    }

    // Search all fields
    for (self.db.fields.items) |*field| {
        // Skip stale fields
        if (!self.db.isFieldValid(field)) continue;

        const field_name = self.strings.toSlice(field.name);

        if (query.len == 0 or containsIgnoreCase(field_name, query)) {
            const class = self.db.getClass(field.class);
            const class_name = self.strings.toSlice(class.name);
            const file = self.db.getFile(class.file);
            const file_uri = self.strings.toSlice(file.path);

            const pos = if (self.documents.get(file_uri)) |doc|
                self.offsetToPosition(doc.content, field.offset)
            else
                types.Position{ .line = 0, .character = 0 };

            try symbols.append(self.allocator, .{
                .name = field_name,
                .kind = .Field,
                .location = .{
                    .uri = file_uri,
                    .range = .{ .start = pos, .end = pos },
                },
                .containerName = class_name,
            });
        }
    }

    try transport.sendResponse(self.io, self.allocator, id, symbols.items);
}

// ========================================================================
// Completion Handler
// ========================================================================

fn handleCompletion(self: *Server, id: types.JsonRpcMessage.Id, params: std.json.Value) !void {
    const text_doc_val = params.object.get("textDocument") orelse return transport.sendResponse(
        self.io,
        self.allocator,
        id,
        @as([]const types.CompletionItem, &.{}),
    );
    const uri = text_doc_val.object.get("uri") orelse return transport.sendResponse(
        self.io,
        self.allocator,
        id,
        @as([]const types.CompletionItem, &.{}),
    );
    const position_val = params.object.get("position") orelse return transport.sendResponse(
        self.io,
        self.allocator,
        id,
        @as([]const types.CompletionItem, &.{}),
    );
    const position = position_val.object;
    const line = @as(u32, @intCast((position.get("line") orelse return).integer));
    const character = @as(u32, @intCast((position.get("character") orelse return).integer));

    const doc = self.documents.getPtr(uri.string) orelse {
        try transport.sendResponse(self.io, self.allocator, id, @as([]const types.CompletionItem, &.{}));
        return;
    };

    var items: std.ArrayList(types.CompletionItem) = .empty;
    defer items.deinit(self.allocator);

    const offset = self.positionToOffset(doc.content, line, character);
    const trigger = self.getCompletionTrigger(doc.content, offset);

    switch (trigger) {
        .dot => {
            // Member completion: find receiver type and list its members
            try self.completeMembersAfterDot(&doc.ast, doc, offset, &items);
        },
        .identifier => |prefix| {
            // Complete identifiers: locals, fields, methods, types, keywords
            try self.completeIdentifier(&doc.ast, doc, prefix, &items);
        },
        .none => {},
    }

    try transport.sendResponse(self.io, self.allocator, id, items.items);
}

const CompletionTrigger = union(enum) {
    dot: void,
    identifier: []const u8, // The partial identifier being typed
    none: void,
};

fn getCompletionTrigger(_: *Server, content: [:0]const u8, offset: u32) CompletionTrigger {
    if (offset == 0) return .none;
    const pos = @min(offset, @as(u32, @intCast(content.len)));

    // Check if just typed a dot
    if (pos > 0 and content[pos - 1] == '.') return .dot;

    // Scan backwards to find the start of the current identifier
    var start = pos;
    while (start > 0 and (std.ascii.isAlphanumeric(content[start - 1]) or content[start - 1] == '_')) {
        start -= 1;
    }

    if (start < pos) {
        return .{ .identifier = content[start..pos] };
    }

    return .none;
}

fn completeMembersAfterDot(self: *Server, ast: *const Ast, doc: *const Document, offset: u32, items: *std.ArrayList(types.CompletionItem)) !void {
    // Find the node just before the dot to determine the receiver type
    if (offset < 2) return;
    const before_dot = ast.findNodeAtOffset(offset - 2);
    if (before_dot == .none) return;

    const tag = ast.getTag(before_dot);
    const name = ast.getText(before_dot);

    // Try to resolve the receiver type
    var target_class: ?Db.Class.Index = null;

    if (tag == .Identifier or tag == .Type) {
        // Could be a variable reference or a class name for static access
        // Try class name first
        if (doc.file_index != .none) {
            const scope = Resolver.ImportScope.init(&self.db, doc.file_index);
            target_class = scope.resolve(name);
        }
        if (target_class == null) {
            // Try as a field — get the field's type
            for (self.db.fields.items) |*field| {
                if (!self.db.isFieldValid(field)) continue;
                if (field.name == name) {
                    // Get the field's type ref
                    const idx = @intFromEnum(field.type_ref);
                    if (idx < self.db.type_refs.items.len) {
                        const type_ref = self.db.type_refs.items[idx];
                        if (type_ref.class != .unresolved) {
                            target_class = type_ref.class;
                        }
                    }
                    break;
                }
            }
        }
    } else if (tag == .ThisExpression) {
        // this. — find enclosing class
        const class_node = ast.findEnclosingClass(before_dot);
        if (class_node != .none) {
            const class_name = ast.getText(class_node);
            if (doc.file_index != .none) {
                const scope = Resolver.ImportScope.init(&self.db, doc.file_index);
                target_class = scope.resolve(class_name);
            }
        }
    }

    // If we resolved a class, list its methods and fields
    if (target_class) |cls_idx| {
        const idx = @intFromEnum(cls_idx);
        if (idx < self.db.classes.items.len) {
            const class = self.db.classes.items[idx];

            // Add methods
            if (class.methods.length > 0) {
                const methods = self.db.getMethodsSlice(class.methods);
                for (methods) |*method| {
                    if (!self.db.isMethodValid(method)) continue;
                    try items.append(self.allocator, .{
                        .label = self.strings.toSlice(method.name),
                        .kind = if (method.flags.is_constructor) .Constructor else .Method,
                    });
                }
            }

            // Add fields
            if (class.fields.length > 0) {
                const fields = self.db.getFieldsSlice(class.fields);
                for (fields) |*field| {
                    if (!self.db.isFieldValid(field)) continue;
                    try items.append(self.allocator, .{
                        .label = self.strings.toSlice(field.name),
                        .kind = .Field,
                    });
                }
            }
        }
    }
}

fn completeIdentifier(self: *Server, _: *const Ast, doc: *const Document, prefix: []const u8, items: *std.ArrayList(types.CompletionItem)) !void {
    // 1. Keywords (contextual)
    const keywords = [_][]const u8{
        "abstract",  "assert",     "boolean", "break",        "byte",
        "case",      "catch",      "char",    "class",        "continue",
        "default",   "do",         "double",  "else",         "enum",
        "extends",   "final",      "finally", "float",        "for",
        "if",        "implements", "import",  "instanceof",   "int",
        "interface", "long",       "native",  "new",          "package",
        "private",   "protected",  "public",  "return",       "short",
        "static",    "super",      "switch",  "synchronized", "this",
        "throw",     "throws",     "try",     "void",         "volatile",
        "while",
    };

    for (keywords) |kw| {
        if (std.mem.startsWith(u8, kw, prefix)) {
            try items.append(self.allocator, .{
                .label = kw,
                .kind = .Keyword,
            });
        }
    }

    // 2. Types from imports and same package
    if (doc.file_index != .none) {
        const file = self.db.getFile(doc.file_index);
        const scope = Resolver.ImportScope.init(&self.db, doc.file_index);

        // Same-package classes
        for (self.db.classes.items) |*class| {
            if (!self.db.isClassValid(class)) continue;
            if (class.package != file.package and !scope.isAccessible(class.*)) continue;

            const name = self.strings.toSlice(class.name);
            if (std.mem.startsWith(u8, name, prefix)) {
                const kind: types.CompletionItemKind = if (class.flags.is_interface)
                    .Interface
                else if (class.flags.is_enum)
                    .Enum
                else
                    .Class;
                try items.append(self.allocator, .{
                    .label = name,
                    .kind = kind,
                });
            }
        }
    }

    // 3. Methods and fields from enclosing class
    // Find enclosing class to offer its members
    if (doc.file_index != .none) {
        // Find methods/fields in the same file
        for (self.db.methods.items) |*method| {
            if (!self.db.isMethodValid(method)) continue;
            const class = self.db.getClass(method.class);
            if (class.file != doc.file_index) continue;

            const name = self.strings.toSlice(method.name);
            if (std.mem.startsWith(u8, name, prefix)) {
                try items.append(self.allocator, .{
                    .label = name,
                    .kind = .Method,
                });
            }
        }

        for (self.db.fields.items) |*field| {
            if (!self.db.isFieldValid(field)) continue;
            const class = self.db.getClass(field.class);
            if (class.file != doc.file_index) continue;

            const name = self.strings.toSlice(field.name);
            if (std.mem.startsWith(u8, name, prefix)) {
                try items.append(self.allocator, .{
                    .label = name,
                    .kind = .Field,
                });
            }
        }
    }
}

// ========================================================================
// Helper Functions
// ========================================================================

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len > haystack.len) return false;
    if (needle.len == 0) return true;

    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        var match = true;
        for (0..needle.len) |j| {
            const h = std.ascii.toLower(haystack[i + j]);
            const n = std.ascii.toLower(needle[j]);
            if (h != n) {
                match = false;
                break;
            }
        }
        if (match) return true;
    }
    return false;
}

fn parseDocument(self: *Server, doc: *Document, uri: []const u8) !void {
    // Get path handle for URI
    const path_handle = try self.strings.put(uri);

    // Check if this file was previously indexed
    if (self.db.findFileByPath(path_handle)) |existing_file| {
        // Invalidate old data from this file before re-extracting
        self.db.invalidateFile(existing_file);
    }

    // Parse
    var ast = try Parser.parse(doc.content, &self.strings, self.allocator, uri);
    errdefer ast.deinit();

    // Extract (new entities will have the current generation)
    const file_index = try Extractor.extract(&self.db, &ast, self.allocator, path_handle, 0);

    // Resolve references for this file
    try Resolver.resolveForFile(&self.db, self.allocator, file_index);

    doc.ast = ast;
    doc.file_index = file_index;
}

fn publishDiagnostics(self: *Server, uri: []const u8, doc: *const Document) !void {
    var diagnostics: std.ArrayList(types.Diagnostic) = .empty;
    defer diagnostics.deinit(self.allocator);

    for (doc.ast.parse_errors.items) |err| {
        const pos = self.offsetToPosition(doc.content, err.offset);
        const end_pos = self.offsetToPosition(doc.content, err.offset + err.length);

        try diagnostics.append(self.allocator, .{
            .range = .{ .start = pos, .end = end_pos },
            .severity = .Error,
            .source = "java-lsp",
            .message = @tagName(err.msg),
        });
    }

    try transport.sendNotification(
        self.io,
        self.allocator,
        "textDocument/publishDiagnostics",
        types.PublishDiagnosticsParams{
            .uri = uri,
            .diagnostics = diagnostics.items,
        },
    );
}

fn findDefinitionForNode(self: *Server, ast: *const Ast, node: Ast.NodeIndex, file_index: ?Db.File.Index) ?Resolver.Definition {
    const tag = ast.getTag(node);
    const name = ast.getText(node);

    const scope: ?Resolver.ImportScope = if (file_index) |fi|
        Resolver.ImportScope.init(&self.db, fi)
    else
        null;

    // Check if it's a method call
    if (tag == .MethodCall or tag == .FunctionCall) {
        return self.findMethodDef(name, file_index, scope);
    }

    // Check if it's a type reference
    if (tag == .Type or tag == .GenericType) {
        // Use ImportScope for proper resolution (explicit imports > same package > wildcard > java.lang)
        if (scope) |s| {
            log.debug("findDef: resolving type '{s}' via import scope (file imports.length={d})", .{ self.strings.toSlice(name), s.file.imports.length });
            if (s.resolve(name)) |class_idx| {
                return .{ .class = class_idx };
            }
            log.debug("findDef: import scope returned null, total classes={d}", .{self.db.classes.items.len});
        }
        // Fall back to any matching class
        return self.findClassDefByName(name);
    }

    // Check if it's an identifier that might be a field or class name
    if (tag == .Identifier or tag == .FieldAccess) {
        // Try field first (local/member access)
        if (self.findFieldDef(name, file_index, scope)) |def| return def;
        // Fall back to class lookup (e.g. identifier in import statement)
        if (scope) |s| {
            if (s.resolve(name)) |class_idx| return .{ .class = class_idx };
        }
        return self.findClassDefByName(name);
    }

    return null;
}

/// Find a method definition, preferring same-file, then accessible via imports.
fn findMethodDef(self: *Server, name: StringTable.StringHandle, file_index: ?Db.File.Index, scope: ?Resolver.ImportScope) ?Resolver.Definition {
    var same_file_match: ?Resolver.Definition = null;
    var accessible_match: ?Resolver.Definition = null;
    var any_match: ?Resolver.Definition = null;

    for (self.db.methods.items, 0..) |*method, i| {
        if (!self.db.isMethodValid(method)) continue;
        if (method.name != name) continue;

        const def: Resolver.Definition = .{ .method = @enumFromInt(i) };
        const class = self.db.getClass(method.class);

        // Same file is highest priority
        if (file_index) |fi| {
            if (class.file == fi) {
                same_file_match = def;
                continue;
            }
        }

        // Accessible via imports is next
        if (accessible_match == null) {
            if (scope) |s| {
                if (s.isAccessible(class.*)) {
                    accessible_match = def;
                    continue;
                }
            }
        }

        if (any_match == null) any_match = def;
    }

    return same_file_match orelse accessible_match orelse any_match;
}

/// Find a class definition by name, preferring accessible matches.
fn findClassDefByName(self: *Server, name: StringTable.StringHandle) ?Resolver.Definition {
    for (self.db.classes.items, 0..) |*class, i| {
        if (!self.db.isClassValid(class)) continue;
        if (class.name == name) {
            return .{ .class = @enumFromInt(i) };
        }
    }
    return null;
}

/// Find a field definition, preferring same-file, then accessible via imports.
fn findFieldDef(self: *Server, name: StringTable.StringHandle, file_index: ?Db.File.Index, scope: ?Resolver.ImportScope) ?Resolver.Definition {
    var same_file_match: ?Resolver.Definition = null;
    var accessible_match: ?Resolver.Definition = null;
    var any_match: ?Resolver.Definition = null;

    for (self.db.fields.items, 0..) |*field, i| {
        if (!self.db.isFieldValid(field)) continue;
        if (field.name != name) continue;

        const def: Resolver.Definition = .{ .field = @enumFromInt(i) };
        const class = self.db.getClass(field.class);

        if (file_index) |fi| {
            if (class.file == fi) {
                same_file_match = def;
                continue;
            }
        }

        if (accessible_match == null) {
            if (scope) |s| {
                if (s.isAccessible(class.*)) {
                    accessible_match = def;
                    continue;
                }
            }
        }

        if (any_match == null) any_match = def;
    }

    return same_file_match orelse accessible_match orelse any_match;
}

fn getHoverInfo(self: *Server, ast: *const Ast, node: Ast.NodeIndex, buf: []u8) ?[]const u8 {
    const name_handle = ast.getText(node);

    // Find matching method
    for (self.db.methods.items) |*method| {
        // Skip stale methods
        if (!self.db.isMethodValid(method)) continue;

        if (method.name == name_handle) {
            const class = self.db.getClass(method.class);
            const class_name = self.strings.toSlice(class.name);
            const method_name = self.strings.toSlice(method.name);

            // Build method signature
            const visibility = switch (method.visibility) {
                .public => "public ",
                .private => "private ",
                .protected => "protected ",
                .package_private => "",
            };

            const static_str: []const u8 = if (method.flags.is_static) "static " else "";
            const abstract_str: []const u8 = if (method.flags.is_abstract) "abstract " else "";

            // Get return type if available
            const return_type = if (method.return_type != .none)
                self.strings.toSlice(self.db.type_refs.items[@intFromEnum(method.return_type)].name)
            else
                "void";

            return std.fmt.bufPrint(buf, "```java\n{s}{s}{s}{s} {s}.{s}()\n```", .{
                visibility,
                static_str,
                abstract_str,
                return_type,
                class_name,
                method_name,
            }) catch return null;
        }
    }

    // Find matching class
    for (self.db.classes.items) |*class| {
        // Skip stale classes
        if (!self.db.isClassValid(class)) continue;

        if (class.name == name_handle) {
            var fqn_buf: [256]u8 = undefined;
            const fqn = self.db.classFqn(class.*, &fqn_buf);

            const kind = if (class.flags.is_interface)
                "interface"
            else if (class.flags.is_enum)
                "enum"
            else if (class.flags.is_record)
                "record"
            else if (class.flags.is_abstract)
                "abstract class"
            else
                "class";

            const visibility = switch (class.visibility) {
                .public => "public ",
                .private => "private ",
                .protected => "protected ",
                .package_private => "",
            };

            return std.fmt.bufPrint(buf, "```java\n{s}{s} {s}\n```", .{
                visibility,
                kind,
                fqn,
            }) catch return null;
        }
    }

    // Find matching field
    for (self.db.fields.items) |*field| {
        // Skip stale fields
        if (!self.db.isFieldValid(field)) continue;

        if (field.name == name_handle) {
            const class = self.db.getClass(field.class);
            const class_name = self.strings.toSlice(class.name);
            const field_name = self.strings.toSlice(field.name);
            const field_type = self.strings.toSlice(self.db.type_refs.items[@intFromEnum(field.type_ref)].name);

            const visibility = switch (field.visibility) {
                .public => "public ",
                .private => "private ",
                .protected => "protected ",
                .package_private => "",
            };

            const static_str: []const u8 = if (field.flags.is_static) "static " else "";
            const final_str: []const u8 = if (field.flags.is_final) "final " else "";

            return std.fmt.bufPrint(buf, "```java\n{s}{s}{s}{s} {s}.{s}\n```", .{
                visibility,
                static_str,
                final_str,
                field_type,
                class_name,
                field_name,
            }) catch return null;
        }
    }

    return null;
}

fn positionToOffset(_: *Server, content: []const u8, line: u32, character: u32) u32 {
    var current_line: u32 = 0;
    var offset: u32 = 0;

    for (content, 0..) |c, i| {
        if (current_line == line) {
            const remaining = @min(character, @as(u32, @intCast(content.len - i)));
            return offset + remaining;
        }

        if (c == '\n') {
            current_line += 1;
        }
        offset += 1;
    }

    return offset;
}

fn offsetToPosition(_: *Server, content: []const u8, offset: u32) types.Position {
    var line: u32 = 0;
    var character: u32 = 0;

    const end = @min(offset, @as(u32, @intCast(content.len)));

    for (content[0..end]) |c| {
        if (c == '\n') {
            line += 1;
            character = 0;
        } else {
            character += 1;
        }
    }

    return .{ .line = line, .character = character };
}

const skip_dirs = [_][]const u8{ ".git", "build", "target", ".gradle", "node_modules", ".idea", ".settings", "bin", ".zig-cache" };

fn shouldSkipDir(basename: []const u8) bool {
    for (skip_dirs) |skip| {
        if (std.mem.eql(u8, basename, skip)) return true;
    }
    return false;
}

/// A parsed file handed off from a parse worker to the commit fiber.
/// `ast` is owned — commit fiber deinits it.
const ParsedFile = struct {
    path_handle: StringTable.StringHandle,
    ast: Ast,
};

pub fn indexWorkspace(self: *Server, root_uri: []const u8) !void {
    if (!std.mem.startsWith(u8, root_uri, "file://")) {
        return error.InvalidUri;
    }
    const root_path = root_uri["file://".len..];
    log.info("Indexing workspace: {s}", .{root_path});

    var root_dir = try std.Io.Dir.openDirAbsolute(self.io, root_path, .{ .iterate = true });
    defer root_dir.close(self.io);

    if (true) {
        try self.indexSerial(&root_dir, root_path);
        return;
    }
}

fn commitFile(self: *Server, pf: *ParsedFile) !void {
    defer pf.ast.deinit();

    if (self.db.findFileByPath(pf.path_handle)) |existing| {
        self.db.invalidateFile(existing);
    }

    const file_index = try Extractor.extract(&self.db, &pf.ast, self.allocator, pf.path_handle, 0);
    try Resolver.resolveForFile(&self.db, self.allocator, file_index);
}

fn indexSerial(
    self: *Server,
    root_dir: *std.Io.Dir,
    root_path: []const u8,
) !void {
    var walker = try root_dir.walkSelectively(self.allocator);
    defer walker.deinit();
    var success: usize = 0;
    var failed: usize = 0;

    while (try walker.next(self.io)) |entry| {
        if (entry.kind == .directory) {
            if (!shouldSkipDir(entry.basename)) try walker.enter(self.io, entry);
            continue;
        }
        if (!std.mem.endsWith(u8, entry.basename, ".java")) continue;

        self.indexSingleFile(root_dir, root_path, entry.path) catch |err| {
            log.warn("Failed to index {s}: {}", .{ entry.path, err });
            failed += 1;
            continue;
        };

        success += 1;
        if (success % 100 == 0) log.info("Indexed {d} files...", .{success});
    }

    log.info("Workspace indexing complete: {d} files indexed, {d} failed", .{ success, failed });
}

fn indexSingleFile(self: *Server, root_dir: *std.Io.Dir, root_path: []const u8, rel_path: []const u8) !void {
    const content: [:0]const u8 = @ptrCast(try root_dir.readFileAllocOptions(
        self.io,
        rel_path,
        self.allocator,
        .unlimited,
        .@"1",
        0,
    ));
    defer self.allocator.free(content);

    var uri_buf: [4096]u8 = undefined;
    const uri = std.fmt.bufPrint(&uri_buf, "file://{s}/{s}", .{ root_path, rel_path }) catch
        return error.PathTooLong;

    const path_handle = try self.strings.put(uri);

    const ast = try Parser.parse(content, &self.strings, self.allocator, uri);
    var parsed: ParsedFile = .{ .path_handle = path_handle, .ast = ast };
    try self.commitFile(&parsed);
}

/// Statistics returned from benchmark indexing
pub const IndexStats = struct {
    files_indexed: u32,
    files_skipped: u32,
    classes: u32,
    methods: u32,
    fields: u32,
};

test "positionToOffset: first line" {
    const gpa = std.testing.allocator;
    var server: Server = undefined;
    server.init(gpa, undefined);
    defer server.deinit();

    const content = "hello\nworld\n";
    // Line 0, char 3 => offset 3
    try std.testing.expectEqual(3, server.positionToOffset(content, 0, 3));
    // Line 1, char 0 => offset 6 (after "hello\n")
    try std.testing.expectEqual(6, server.positionToOffset(content, 1, 0));
    // Line 1, char 2 => offset 8
    try std.testing.expectEqual(8, server.positionToOffset(content, 1, 2));
}

test "offsetToPosition: basic" {
    const gpa = std.testing.allocator;
    var server: Server = undefined;
    server.init(gpa, undefined);
    defer server.deinit();

    const content = "hello\nworld\n";
    // Offset 0 => line 0, char 0
    const p0 = server.offsetToPosition(content, 0);
    try std.testing.expectEqual(0, p0.line);
    try std.testing.expectEqual(0, p0.character);
    // Offset 7 => line 1, char 1 ('o' in "world")
    const p7 = server.offsetToPosition(content, 7);
    try std.testing.expectEqual(1, p7.line);
    try std.testing.expectEqual(1, p7.character);
}

test "offsetToPosition and positionToOffset roundtrip" {
    const gpa = std.testing.allocator;
    var server: Server = undefined;
    server.init(gpa, undefined);
    defer server.deinit();

    const content = "line one\nline two\nline three\n";

    const offsets = [_]u32{ 0, 5, 9, 14, 18, 25 };
    for (offsets) |offset| {
        const pos = server.offsetToPosition(content, offset);
        const back = server.positionToOffset(content, pos.line, pos.character);
        try std.testing.expectEqual(offset, back);
    }
}

test "findDefinitionForNode: finds method by name" {
    const gpa = std.testing.allocator;
    var server: Server = undefined;
    server.init(gpa, undefined);
    defer server.deinit();

    const source: [:0]const u8 =
        \\public class Foo {
        \\  public void bar() {}
        \\  public void baz() { bar(); }
        \\}
    ;

    var ast = try Parser.parse(source, &server.strings, gpa, "test.java");
    defer ast.deinit();

    const path_handle = try server.strings.put("file://test.java");
    const file_index = try Extractor.extract(&server.db, &ast, gpa, path_handle, 0);

    // Find a MethodCall node for "bar()"
    const tags = ast.nodes.items(.tag);
    var call_idx: ?Ast.NodeIndex = null;
    for (tags, 0..) |tag, i| {
        if (tag == .MethodCall or tag == .FunctionCall) {
            const name = server.strings.toSlice(ast.getText(@enumFromInt(i)));
            if (std.mem.eql(u8, name, "bar")) {
                call_idx = @enumFromInt(i);
                break;
            }
        }
    }
    try std.testing.expect(call_idx != null);

    const def = server.findDefinitionForNode(&ast, call_idx.?, file_index);
    try std.testing.expect(def != null);
    try std.testing.expect(def.? == .method);
}

test "findDefinitionForNode: finds class by type name" {
    const gpa = std.testing.allocator;
    var server: Server = undefined;
    server.init(gpa, undefined);
    defer server.deinit();

    const source: [:0]const u8 =
        \\public class Foo {
        \\  public Foo bar() { return null; }
        \\}
    ;

    var ast = try Parser.parse(source, &server.strings, gpa, "test.java");
    defer ast.deinit();

    const path_handle = try server.strings.put("file://test.java");
    const file_index = try Extractor.extract(&server.db, &ast, gpa, path_handle, 0);

    // Find a Type node for "Foo" (the return type)
    const tags = ast.nodes.items(.tag);
    var type_idx: ?Ast.NodeIndex = null;
    for (tags, 0..) |tag, i| {
        if (tag == .Type) {
            const name = server.strings.toSlice(ast.getText(@enumFromInt(i)));
            if (std.mem.eql(u8, name, "Foo")) {
                type_idx = @enumFromInt(i);
                break;
            }
        }
    }
    try std.testing.expect(type_idx != null);

    const def = server.findDefinitionForNode(&ast, type_idx.?, file_index);
    try std.testing.expect(def != null);
    try std.testing.expect(def.? == .class);
}
