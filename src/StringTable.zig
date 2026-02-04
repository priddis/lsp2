const std = @import("std");
const mem = std.mem;

string_bytes: std.ArrayListUnmanaged(u8),
/// Key is string_bytes index.
string_table: std.HashMapUnmanaged(u32, void, IndexContext, std.hash_map.default_max_load_percentage),
gpa: std.mem.Allocator,

const IndexContext = struct {
    string_bytes: *std.ArrayListUnmanaged(u8),

    pub fn eql(_: IndexContext, a: u32, b: u32) bool {
        return a == b;
    }

    pub fn hash(self: IndexContext, x: u32) u64 {
        const cast: [*:0]const u8 = @ptrCast(self.string_bytes.items.ptr);
        const x_slice = mem.span(cast + x);
        return std.hash_map.hashString(x_slice);
    }
};

const SliceAdapter = struct {
    string_bytes: *std.ArrayListUnmanaged(u8),

    pub fn eql(self: SliceAdapter, a_slice: []const u8, b: u32) bool {
        const cast: [*:0]const u8 = @ptrCast(self.string_bytes.items.ptr);
        const b_slice = mem.span(cast + b);
        return mem.eql(u8, a_slice, b_slice);
    }

    pub fn hash(_: SliceAdapter, adapted_key: []const u8) u64 {
        return std.hash_map.hashString(adapted_key);
    }
};
pub const StringHandle = enum(u32) {
    empty = 0,
    wildcard = 2, // "*" at index 2 (after "_\0")
    _,

    pub fn from(idx: u32) StringHandle {
        return @enumFromInt(idx);
    }

    pub fn index(self: StringHandle) u32 {
        return @intFromEnum(self);
    }

    pub fn equals(self: StringHandle, other: ?StringHandle) bool {
        return if (other) |o| self == o else false;
    }

    pub const Slice = struct {
        offset: u32,
        length: u32,
    };
};

pub fn init(gpa: std.mem.Allocator) @This() {
    var st: @This() = .{ .string_bytes = .{}, .string_table = .{}, .gpa = gpa };
    const empty_handle = st.put("_") catch std.debug.panic("No memory on startup!", .{});
    std.debug.assert(empty_handle == .empty);
    const wildcard_handle = st.put("*") catch std.debug.panic("No memory on startup!", .{});
    std.debug.assert(wildcard_handle == .wildcard);
    return st;
}

pub fn deinit(self: *@This()) void {
    self.string_bytes.deinit(self.gpa);
    self.string_table.deinit(self.gpa);
}

pub fn toSlice(self: @This(), str: StringHandle) []const u8 {
    const cast: [*:0]const u8 = @ptrCast(self.string_bytes.items.ptr);
    return mem.span(cast + str.index());
}

pub fn put(self: *@This(), string: []const u8) !StringHandle {
    if (self.get(string)) |handle| return handle;

    const index_context: IndexContext = .{ .string_bytes = &self.string_bytes };
    const idx: u32 = @intCast(self.string_bytes.items.len);
    try self.string_bytes.appendSlice(self.gpa, string);
    try self.string_bytes.append(self.gpa, 0);
    try self.string_table.putContext(self.gpa, idx, {}, index_context);
    return StringHandle.from(idx);
}

pub fn get(self: *@This(), string: []const u8) ?StringHandle {
    // now we want to check if a string exists based on a string literal
    const slice_context: SliceAdapter = .{ .string_bytes = &self.string_bytes };
    const found_entry = self.string_table.getEntryAdapted(@as([]const u8, string), slice_context) orelse return null;
    return StringHandle.from(found_entry.key_ptr.*);
}
