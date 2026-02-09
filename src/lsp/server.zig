const std = @import("std");
const types = @import("types.zig");
const Transport = @import("transport.zig").Transport;
const Db = @import("../db/Db.zig");
const Ast = @import("../parser/Ast.zig");
const Parser = @import("../parser/Parser.zig");
const Extractor = @import("../db/extractor.zig");
const Resolver = @import("../db/resolver.zig");
const StringTable = @import("../StringTable.zig");

const log = std.log.scoped(.lsp);

pub const Server = struct {
    allocator: std.mem.Allocator,
    transport: Transport,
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
        ast: ?Ast,
        file_index: ?Db.File.Index,

        fn deinit(self: *Document, allocator: std.mem.Allocator) void {
            allocator.free(self.content);
            if (self.ast) |*ast| ast.deinit();
        }
    };

    pub fn init(allocator: std.mem.Allocator) Server {
        return .{
            .allocator = allocator,
            .transport = Transport.init(allocator),
            .strings = StringTable.init(allocator),
            .db = undefined, // Initialized in start()
            .documents = std.StringHashMap(Document).init(allocator),
        };
    }

    /// Must be called after init() before using the server.
    /// This is needed because db holds a pointer to strings.
    pub fn start(self: *Server) void {
        self.db = Db.init(self.allocator, &self.strings);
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
        self.transport.deinit();
        if (self.root_uri) |uri| self.allocator.free(uri);
    }

    pub fn run(self: *Server) !void {
        log.info("Java LSP server starting...", .{});

        while (!self.shutdown_requested) {
            const message = self.transport.readMessage() catch |err| {
                if (err == error.EndOfStream) {
                    log.info("Client disconnected", .{});
                    break;
                }
                log.err("Failed to read message: {}", .{err});
                continue;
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

        // Get method
        const method = obj.get("method") orelse {
            if (id) |i| {
                try self.transport.sendError(i, types.ResponseError.Code.InvalidRequest, "Missing method");
            }
            return;
        };
        const method_str = method.string;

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
                try self.transport.sendError(i, types.ResponseError.Code.MethodNotFound, "Method not found");
            }
        }
    }

    fn logInvalidRequest(_: *Server, msg: []const u8) void {
        log.warn("Invalid request: {s}", .{msg});
    }

    fn sendInvalidParams(self: *Server, id: types.JsonRpcMessage.Id, msg: []const u8) void {
        self.transport.sendError(id, types.ResponseError.Code.InvalidParams, msg) catch {};
    }

    // ========================================================================
    // Lifecycle Handlers
    // ========================================================================

    fn handleInitialize(self: *Server, id: types.JsonRpcMessage.Id, params: ?std.json.Value) !void {
        if (params) |p| {
            if (p.object.get("rootUri")) |root| {
                if (root != .null) {
                    self.root_uri = try self.allocator.dupe(u8, root.string);
                }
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

        try self.transport.sendResponse(id, result);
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
        try self.transport.sendNullResponse(id);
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

        var doc = Document{
            .content = content,
            .version = version,
            .ast = null,
            .file_index = null,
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
            if (doc.ast) |*ast| ast.deinit();

            // Store new content
            const content = try self.allocator.allocSentinel(u8, text.len, 0);
            @memcpy(content, text);
            doc.content = content;
            doc.version = version;
            doc.ast = null;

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
        const text_doc_val = params.object.get("textDocument") orelse return self.transport.sendNullResponse(id);
        const text_doc = text_doc_val.object;
        const uri = (text_doc.get("uri") orelse return self.transport.sendNullResponse(id)).string;
        const position_val = params.object.get("position") orelse return self.transport.sendNullResponse(id);
        const position = position_val.object;
        const line = @as(u32, @intCast((position.get("line") orelse return self.transport.sendNullResponse(id)).integer));
        const character = @as(u32, @intCast((position.get("character") orelse return self.transport.sendNullResponse(id)).integer));

        const doc = self.documents.get(uri) orelse {
            try self.transport.sendNullResponse(id);
            return;
        };

        const ast = doc.ast orelse {
            try self.transport.sendNullResponse(id);
            return;
        };

        // Convert position to offset
        const offset = self.positionToOffset(doc.content, line, character);

        // Find node at offset
        const node = ast.findNodeAtOffset(offset);
        if (node == .none) {
            try self.transport.sendNullResponse(id);
            return;
        }

        // Try to find definition
        if (self.findDefinitionForNode(&ast, node, doc.file_index)) |def| {
            const loc = Resolver.getDefinitionLocation(&self.db, def);
            const file = self.db.getFile(loc.file);
            const file_uri = self.strings.toSlice(file.path);

            // Get document content for position conversion
            const target_doc = self.documents.get(file_uri);
            const target_content = if (target_doc) |d| d.content else doc.content;

            const start_pos = self.offsetToPosition(target_content, loc.offset);

            const result = types.Location{
                .uri = file_uri,
                .range = .{
                    .start = start_pos,
                    .end = start_pos,
                },
            };

            try self.transport.sendResponse(id, result);
        } else {
            try self.transport.sendNullResponse(id);
        }
    }

    fn handleReferences(self: *Server, id: types.JsonRpcMessage.Id, params: std.json.Value) !void {
        const empty_locations = @as([]const types.Location, &.{});
        const text_doc_val = params.object.get("textDocument") orelse return self.transport.sendResponse(id, empty_locations);
        const text_doc = text_doc_val.object;
        const uri = (text_doc.get("uri") orelse return self.transport.sendResponse(id, empty_locations)).string;
        const position_val = params.object.get("position") orelse return self.transport.sendResponse(id, empty_locations);
        const position = position_val.object;
        const line = @as(u32, @intCast((position.get("line") orelse return self.transport.sendResponse(id, empty_locations)).integer));
        const character = @as(u32, @intCast((position.get("character") orelse return self.transport.sendResponse(id, empty_locations)).integer));

        const doc = self.documents.get(uri) orelse {
            try self.transport.sendResponse(id, @as([]const types.Location, &.{}));
            return;
        };

        const ast = doc.ast orelse {
            try self.transport.sendResponse(id, @as([]const types.Location, &.{}));
            return;
        };

        const offset = self.positionToOffset(doc.content, line, character);
        const node = ast.findNodeAtOffset(offset);
        if (node == .none) {
            try self.transport.sendResponse(id, @as([]const types.Location, &.{}));
            return;
        }

        var locations: std.ArrayList(types.Location) = .empty;
        defer locations.deinit(self.allocator);

        // Find what we're looking at and get its references
        if (self.findDefinitionForNode(&ast, node, doc.file_index)) |def| {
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

        try self.transport.sendResponse(id, locations.items);
    }

    fn handleHover(self: *Server, id: types.JsonRpcMessage.Id, params: std.json.Value) !void {
        const text_doc_val = params.object.get("textDocument") orelse return self.transport.sendNullResponse(id);
        const text_doc = text_doc_val.object;
        const uri = (text_doc.get("uri") orelse return self.transport.sendNullResponse(id)).string;
        const position_val = params.object.get("position") orelse return self.transport.sendNullResponse(id);
        const position = position_val.object;
        const line = @as(u32, @intCast((position.get("line") orelse return self.transport.sendNullResponse(id)).integer));
        const character = @as(u32, @intCast((position.get("character") orelse return self.transport.sendNullResponse(id)).integer));

        const doc = self.documents.get(uri) orelse {
            try self.transport.sendNullResponse(id);
            return;
        };

        const ast = doc.ast orelse {
            try self.transport.sendNullResponse(id);
            return;
        };

        const offset = self.positionToOffset(doc.content, line, character);
        const node = ast.findNodeAtOffset(offset);
        if (node == .none) {
            try self.transport.sendNullResponse(id);
            return;
        }

        // Get hover info based on node type
        var hover_buf: [1024]u8 = undefined;
        if (self.getHoverInfo(&ast, node, &hover_buf)) |info| {
            const result = types.Hover{
                .contents = .{
                    .kind = "markdown",
                    .value = info,
                },
            };
            try self.transport.sendResponse(id, result);
        } else {
            try self.transport.sendNullResponse(id);
        }
    }

    fn handleDocumentSymbol(self: *Server, id: types.JsonRpcMessage.Id, params: std.json.Value) !void {
        const empty_symbols = @as([]const types.SymbolInformation, &.{});
        const text_doc_val = params.object.get("textDocument") orelse return self.transport.sendResponse(id, empty_symbols);
        const text_doc = text_doc_val.object;
        const uri = (text_doc.get("uri") orelse return self.transport.sendResponse(id, empty_symbols)).string;

        const doc = self.documents.get(uri) orelse {
            try self.transport.sendResponse(id, @as([]const types.SymbolInformation, &.{}));
            return;
        };

        _ = doc.ast orelse {
            try self.transport.sendResponse(id, @as([]const types.SymbolInformation, &.{}));
            return;
        };

        var symbols: std.ArrayList(types.SymbolInformation) = .empty;
        defer symbols.deinit(self.allocator);

        // Get file index
        const file_index = doc.file_index orelse {
            try self.transport.sendResponse(id, @as([]const types.SymbolInformation, &.{}));
            return;
        };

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
                    .uri = uri,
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
                        .uri = uri,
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
                        .uri = uri,
                        .range = .{ .start = field_pos, .end = field_pos },
                    },
                    .containerName = name,
                });
            }
        }

        try self.transport.sendResponse(id, symbols.items);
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

        try self.transport.sendResponse(id, symbols.items);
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

        if (doc.ast) |ast| {
            for (ast.parse_errors.items) |err| {
                const pos = self.offsetToPosition(doc.content, err.offset);
                const end_pos = self.offsetToPosition(doc.content, err.offset + err.length);

                try diagnostics.append(self.allocator, .{
                    .range = .{ .start = pos, .end = end_pos },
                    .severity = .Error,
                    .source = "java-lsp",
                    .message = @tagName(err.msg),
                });
            }
        }

        try self.transport.sendNotification("textDocument/publishDiagnostics", types.PublishDiagnosticsParams{
            .uri = uri,
            .diagnostics = diagnostics.items,
        });
    }

    fn findDefinitionForNode(self: *Server, ast: *const Ast, node: Ast.NodeIndex, file_index: ?Db.File.Index) ?Resolver.Definition {
        const tag = ast.getTag(node);
        const name = ast.getText(node);

        // Check if it's a method call
        if (tag == .MethodCall or tag == .FunctionCall) {
            // First try to find method in the same file
            if (file_index) |fi| {
                for (self.db.methods.items, 0..) |*method, i| {
                    // Skip stale methods
                    if (!self.db.isMethodValid(method)) continue;

                    if (method.name == name) {
                        const class = self.db.getClass(method.class);
                        if (class.file == fi) {
                            return .{ .method = @enumFromInt(i) };
                        }
                    }
                }
            }
            // Fall back to any matching method
            for (self.db.methods.items, 0..) |*method, i| {
                // Skip stale methods
                if (!self.db.isMethodValid(method)) continue;

                if (method.name == name) {
                    return .{ .method = @enumFromInt(i) };
                }
            }
        }

        // Check if it's a type reference
        if (tag == .Type or tag == .GenericType) {
            // First try import resolution if we have file context
            if (file_index) |fi| {
                const scope = Resolver.ImportScope.init(&self.db, fi);
                if (scope.resolve(name)) |class_idx| {
                    // ImportScope.resolve already filters stale via findClassInPackage
                    return .{ .class = class_idx };
                }
            }
            // Fall back to any matching class
            for (self.db.classes.items, 0..) |*class, i| {
                // Skip stale classes
                if (!self.db.isClassValid(class)) continue;

                if (class.name == name) {
                    return .{ .class = @enumFromInt(i) };
                }
            }
        }

        // Check if it's an identifier that might be a field
        if (tag == .Identifier or tag == .FieldAccess) {
            // First try to find field in the same file
            if (file_index) |fi| {
                for (self.db.fields.items, 0..) |*field, i| {
                    // Skip stale fields
                    if (!self.db.isFieldValid(field)) continue;

                    if (field.name == name) {
                        const class = self.db.getClass(field.class);
                        if (class.file == fi) {
                            return .{ .field = @enumFromInt(i) };
                        }
                    }
                }
            }
            // Fall back to any matching field
            for (self.db.fields.items, 0..) |*field, i| {
                // Skip stale fields
                if (!self.db.isFieldValid(field)) continue;

                if (field.name == name) {
                    return .{ .field = @enumFromInt(i) };
                }
            }
        }

        return null;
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

    pub fn indexWorkspace(self: *Server, root_uri: []const u8) !void {
        // Convert URI to path
        const path = uriToPath(root_uri) orelse return;

        // Create local io context for file operations
        var io_impl = std.Io.Threaded.init_single_threaded;
        const io = io_impl.io();

        var dir = std.Io.Dir.openDirAbsolute(io, path, .{ .iterate = true }) catch return;
        defer dir.close(io);

        var walker = dir.walk(self.allocator) catch return;
        defer walker.deinit();

        while (walker.next(io) catch null) |entry| {
            if (entry.kind != .file) continue;
            if (!std.mem.endsWith(u8, entry.basename, ".java")) continue;

            // Read file content
            const content: [:0]const u8 = @ptrCast(entry.dir.readFileAllocOptions(
                io,
                entry.basename,
                self.allocator,
                .unlimited,
                .@"1",
                0,
            ) catch continue);
            defer self.allocator.free(content);

            // Build URI for this file
            var uri_buf: [4096]u8 = undefined;
            const uri = std.fmt.bufPrint(&uri_buf, "file://{s}", .{entry.path}) catch continue;

            // Parse and extract
            var ast = Parser.parse(content, &self.strings, self.allocator, uri) catch continue;
            defer ast.deinit();

            const path_handle = self.strings.put(uri) catch continue;
            _ = Extractor.extract(&self.db, &ast, self.allocator, path_handle, 0) catch continue;
        }

        // Resolve all references
        try Resolver.resolveAll(&self.db, self.allocator);

        log.info("Indexed workspace: {} classes, {} methods", .{ self.db.classes.items.len, self.db.methods.items.len });
        self.db.printMemoryStats();
    }

    fn uriToPath(uri: []const u8) ?[]const u8 {
        if (std.mem.startsWith(u8, uri, "file://")) {
            return uri["file://".len..];
        }
        return null;
    }

    /// Statistics returned from benchmark indexing
    pub const IndexStats = struct {
        files_indexed: u32,
        files_skipped: u32,
        classes: u32,
        methods: u32,
        fields: u32,
    };

    /// Result from parsing a single file (stored for later extraction)
    const ParsedFile = struct {
        ast: Ast,
        uri: []const u8,
        local_strings: StringTable,

        fn deinit(self: *ParsedFile, allocator: std.mem.Allocator) void {
            self.ast.deinit();
            self.local_strings.deinit();
            allocator.free(self.uri);
        }
    };

    /// Work item for the file queue (producer-consumer)
    const FileWorkItem = struct {
        content: [:0]const u8,
        uri: []const u8,

        fn deinit(self: *FileWorkItem, allocator: std.mem.Allocator) void {
            allocator.free(self.content);
            allocator.free(self.uri);
        }
    };

    /// Bounded queue for file contents (producer-consumer pattern)
    const FileQueue = struct {
        const QUEUE_SIZE = 64; // Buffer up to 64 files

        items: [QUEUE_SIZE]?FileWorkItem = [_]?FileWorkItem{null} ** QUEUE_SIZE,
        head: usize = 0, // Next position to read from
        tail: usize = 0, // Next position to write to
        count: usize = 0, // Number of items in queue

        mutex: std.Thread.Mutex = .{},
        not_empty: std.Thread.Condition = .{},
        not_full: std.Thread.Condition = .{},

        done: bool = false, // Reader has finished

        fn push(self: *FileQueue, item: FileWorkItem) void {
            self.mutex.lock();
            defer self.mutex.unlock();

            // Wait until there's space
            while (self.count == QUEUE_SIZE) {
                self.not_full.wait(&self.mutex);
            }

            self.items[self.tail] = item;
            self.tail = (self.tail + 1) % QUEUE_SIZE;
            self.count += 1;

            self.not_empty.signal();
        }

        fn pop(self: *FileQueue) ?FileWorkItem {
            self.mutex.lock();
            defer self.mutex.unlock();

            // Wait until there's an item or we're done
            while (self.count == 0 and !self.done) {
                self.not_empty.wait(&self.mutex);
            }

            if (self.count == 0) return null; // Done and empty

            const item = self.items[self.head];
            self.items[self.head] = null;
            self.head = (self.head + 1) % QUEUE_SIZE;
            self.count -= 1;

            self.not_full.signal();
            return item;
        }

        fn setDone(self: *FileQueue) void {
            self.mutex.lock();
            defer self.mutex.unlock();
            self.done = true;
            self.not_empty.broadcast(); // Wake all waiting consumers
        }
    };

    /// Pipelined indexing context with producer-consumer I/O
    const PipelinedIndexContext = struct {
        // File queue (producer writes, consumers read)
        file_queue: *FileQueue,

        // Results (protected by results_mutex)
        results_mutex: std.Thread.Mutex,
        parsed_files: *std.ArrayListUnmanaged(ParsedFile),

        allocator: std.mem.Allocator,

        // Stats (atomic)
        files_indexed: std.atomic.Value(u32),
        files_skipped: std.atomic.Value(u32),

        /// Reader thread: reads files and pushes to queue
        fn reader(ctx: *PipelinedIndexContext, file_paths: []const []const u8, base_path: []const u8) void {
            var io_impl = std.Io.Threaded.init_single_threaded;
            const io = io_impl.io();

            var dir = std.Io.Dir.openDirAbsolute(io, base_path, .{}) catch {
                ctx.file_queue.setDone();
                return;
            };
            defer dir.close(io);

            for (file_paths) |file_path| {
                // Read file content
                const content: [:0]const u8 = @ptrCast(dir.readFileAllocOptions(
                    io,
                    file_path,
                    ctx.allocator,
                    .unlimited,
                    .@"1",
                    0,
                ) catch {
                    _ = ctx.files_skipped.fetchAdd(1, .monotonic);
                    continue;
                });

                // Build URI
                var uri_buf: [4096]u8 = undefined;
                const uri_slice = std.fmt.bufPrint(&uri_buf, "file://{s}/{s}", .{ base_path, file_path }) catch {
                    ctx.allocator.free(content);
                    _ = ctx.files_skipped.fetchAdd(1, .monotonic);
                    continue;
                };
                const uri = ctx.allocator.dupe(u8, uri_slice) catch {
                    ctx.allocator.free(content);
                    _ = ctx.files_skipped.fetchAdd(1, .monotonic);
                    continue;
                };

                // Push to queue (may block if queue is full)
                ctx.file_queue.push(.{ .content = content, .uri = uri });
            }

            ctx.file_queue.setDone();
        }

        /// Parser thread: pulls from queue and parses
        fn parser(ctx: *PipelinedIndexContext) void {
            while (true) {
                // Get next file from queue
                var work_item = ctx.file_queue.pop() orelse break;

                // Parse with per-thread StringTable
                var local_strings = StringTable.init(ctx.allocator);
                var ast = Parser.parse(work_item.content, &local_strings, ctx.allocator, work_item.uri) catch {
                    local_strings.deinit();
                    work_item.deinit(ctx.allocator);
                    _ = ctx.files_skipped.fetchAdd(1, .monotonic);
                    continue;
                };

                // Free the content (we're done with it)
                ctx.allocator.free(work_item.content);

                // Store result
                ctx.results_mutex.lock();
                ctx.parsed_files.append(ctx.allocator, .{
                    .ast = ast,
                    .uri = work_item.uri,
                    .local_strings = local_strings,
                }) catch {
                    ctx.results_mutex.unlock();
                    ast.deinit();
                    local_strings.deinit();
                    ctx.allocator.free(work_item.uri);
                    _ = ctx.files_skipped.fetchAdd(1, .monotonic);
                    continue;
                };
                ctx.results_mutex.unlock();

                _ = ctx.files_indexed.fetchAdd(1, .monotonic);
            }
        }
    };

    /// Index a directory without LSP protocol, for benchmarking.
    /// Takes a filesystem path directly (not a URI).
    pub fn indexWorkspaceBenchmark(self: *Server, path: []const u8, skip_resolve: bool) !IndexStats {
        var stats = IndexStats{
            .files_indexed = 0,
            .files_skipped = 0,
            .classes = 0,
            .methods = 0,
            .fields = 0,
        };

        // Create local io context for file operations
        var io_impl = std.Io.Threaded.init_single_threaded;
        const io = io_impl.io();

        var dir = try std.Io.Dir.openDirAbsolute(io, path, .{ .iterate = true });
        defer dir.close(io);

        var walker = try dir.walk(self.allocator);
        defer walker.deinit();

        while (walker.next(io) catch null) |entry| {
            if (entry.kind != .file) continue;
            if (!std.mem.endsWith(u8, entry.basename, ".java")) continue;

            // Read file content
            const content: [:0]const u8 = @ptrCast(entry.dir.readFileAllocOptions(
                io,
                entry.basename,
                self.allocator,
                .unlimited,
                .@"1",
                0,
            ) catch {
                stats.files_skipped += 1;
                continue;
            });
            defer self.allocator.free(content);

            // Build URI for this file
            var uri_buf: [4096]u8 = undefined;
            const uri = std.fmt.bufPrint(&uri_buf, "file://{s}/{s}", .{ path, entry.path }) catch {
                stats.files_skipped += 1;
                continue;
            };

            // Parse and extract
            var ast = Parser.parse(content, &self.strings, self.allocator, uri) catch {
                stats.files_skipped += 1;
                continue;
            };
            defer ast.deinit();

            const path_handle = self.strings.put(uri) catch {
                stats.files_skipped += 1;
                continue;
            };
            _ = Extractor.extract(&self.db, &ast, self.allocator, path_handle, 0) catch {
                stats.files_skipped += 1;
                continue;
            };

            stats.files_indexed += 1;
        }

        // Resolve all references (optional)
        if (!skip_resolve) {
            try Resolver.resolveAll(&self.db, self.allocator);
        }

        stats.classes = @intCast(self.db.classes.items.len);
        stats.methods = @intCast(self.db.methods.items.len);
        stats.fields = @intCast(self.db.fields.items.len);

        return stats;
    }

    /// Index a directory in parallel without LSP protocol, for benchmarking.
    /// Uses a producer-consumer model: 1 reader thread + N parser threads.
    pub fn indexWorkspaceBenchmarkParallel(self: *Server, path: []const u8, num_threads: u32, skip_resolve: bool) !IndexStats {
        // Phase 1: Collect all file paths
        var file_paths: std.ArrayListUnmanaged([]const u8) = .empty;
        defer {
            for (file_paths.items) |p| self.allocator.free(p);
            file_paths.deinit(self.allocator);
        }

        {
            var io_impl = std.Io.Threaded.init_single_threaded;
            const io = io_impl.io();

            var dir = try std.Io.Dir.openDirAbsolute(io, path, .{ .iterate = true });
            defer dir.close(io);

            var walker = try dir.walk(self.allocator);
            defer walker.deinit();

            while (walker.next(io) catch null) |entry| {
                if (entry.kind != .file) continue;
                if (!std.mem.endsWith(u8, entry.basename, ".java")) continue;

                const path_copy = try self.allocator.dupe(u8, entry.path);
                try file_paths.append(self.allocator, path_copy);
            }
        }

        std.debug.print("Found {d} Java files, using 1 reader + {d} parser threads...\n", .{ file_paths.items.len, num_threads });

        // Phase 2: Create shared context for pipelined parsing
        var file_queue: FileQueue = .{};
        var parsed_files: std.ArrayListUnmanaged(ParsedFile) = .empty;
        defer {
            for (parsed_files.items) |*pf| pf.deinit(self.allocator);
            parsed_files.deinit(self.allocator);
        }

        var ctx = PipelinedIndexContext{
            .file_queue = &file_queue,
            .results_mutex = .{},
            .parsed_files = &parsed_files,
            .allocator = self.allocator,
            .files_indexed = std.atomic.Value(u32).init(0),
            .files_skipped = std.atomic.Value(u32).init(0),
        };

        // Phase 3: Spawn reader thread and parser threads
        const parser_count = @max(1, @min(num_threads, 64));
        var parser_threads: [64]std.Thread = undefined;

        // Start reader thread
        const reader_thread = try std.Thread.spawn(.{}, PipelinedIndexContext.reader, .{ &ctx, file_paths.items, path });

        // Start parser threads
        for (0..parser_count) |i| {
            parser_threads[i] = try std.Thread.spawn(.{}, PipelinedIndexContext.parser, .{&ctx});
        }

        // Phase 4: Wait for all threads
        var phase_timer = std.time.Timer.start() catch unreachable;

        reader_thread.join();
        for (0..parser_count) |i| {
            parser_threads[i].join();
        }

        const parse_time_ms = @as(f64, @floatFromInt(phase_timer.read())) / 1_000_000.0;
        std.debug.print("Parsing complete ({d:.0}ms), extracting {d} files...\n", .{ parse_time_ms, parsed_files.items.len });

        // Phase 5: Extract from parsed ASTs (serial, but fast)
        phase_timer.reset();
        var extract_errors: u32 = 0;
        var remap_time_ns: u64 = 0;
        var extract_time_ns: u64 = 0;

        for (parsed_files.items) |*pf| {
            // Re-intern the URI
            const path_handle = self.strings.put(pf.uri) catch {
                extract_errors += 1;
                continue;
            };

            // Remap AST string handles from local to main StringTable
            var remap_timer = std.time.Timer.start() catch unreachable;
            self.remapAstStrings(&pf.ast, &pf.local_strings) catch {
                extract_errors += 1;
                continue;
            };
            remap_time_ns += remap_timer.read();

            // Extract
            var extract_timer = std.time.Timer.start() catch unreachable;
            _ = Extractor.extract(&self.db, &pf.ast, self.allocator, path_handle, 0) catch {
                extract_errors += 1;
                continue;
            };
            extract_time_ns += extract_timer.read();
        }

        const remap_time_ms = @as(f64, @floatFromInt(remap_time_ns)) / 1_000_000.0;
        const extract_time_ms = @as(f64, @floatFromInt(extract_time_ns)) / 1_000_000.0;
        std.debug.print("  Remap: {d:.0}ms, Extract: {d:.0}ms\n", .{ remap_time_ms, extract_time_ms });

        // Phase 6: Resolve all references (optional, parallel)
        if (!skip_resolve) {
            phase_timer.reset();
            try Resolver.resolveAllParallel(&self.db, self.allocator, num_threads);
            const resolve_time_ms = @as(f64, @floatFromInt(phase_timer.read())) / 1_000_000.0;
            std.debug.print("Resolve ({d} threads): {d:.0}ms\n", .{ num_threads, resolve_time_ms });
        } else {
            std.debug.print("Resolve: skipped\n", .{});
        }

        return IndexStats{
            .files_indexed = ctx.files_indexed.load(.monotonic) - extract_errors,
            .files_skipped = ctx.files_skipped.load(.monotonic) + extract_errors,
            .classes = @intCast(self.db.classes.items.len),
            .methods = @intCast(self.db.methods.items.len),
            .fields = @intCast(self.db.fields.items.len),
        };
    }

    /// Remap string handles in an AST from a local StringTable to the server's main StringTable
    fn remapAstStrings(self: *Server, ast: *Ast, local_strings: *StringTable) !void {
        const texts = ast.nodes.items(.text);
        for (texts) |*text| {
            if (text.* != .empty) {
                // Get the string from local table and re-intern in main table
                const str = local_strings.toSlice(text.*);
                text.* = try self.strings.put(str);
            }
        }
    }
};

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer std.debug.assert(gpa.deinit() == .ok);
    const allocator = gpa.allocator();

    var server = Server.init(allocator);
    defer server.deinit();

    try server.run();
}
