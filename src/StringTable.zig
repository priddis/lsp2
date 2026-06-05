const std = @import("std");
const mem = std.mem;

string_bytes: std.ArrayList(u8),
/// Key is string_bytes index.
string_table: std.HashMapUnmanaged(u32, void, IndexContext, std.hash_map.default_max_load_percentage),
gpa: std.mem.Allocator,
/// Protects string_bytes and string_table.
/// Capacity of string_bytes is fixed at init (see `max_string_bytes`) so that
/// slices returned by `toSlice` remain valid across concurrent `put` calls
/// without holding the lock.
mutex: std.Io.Mutex,

const IndexContext = struct {
    string_bytes: *std.ArrayList(u8),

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
    string_bytes: *std.ArrayList(u8),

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
    const max_string_bytes: usize = 256 * 1024 * 1024; //avoid reallocation with 256mb static allocation on startup

    var st: @This() = .{ .string_bytes = .empty, .string_table = .{}, .gpa = gpa, .mutex = undefined };
    st.string_bytes.ensureTotalCapacity(gpa, max_string_bytes) catch
        std.debug.panic("StringTable: failed to reserve {d} bytes", .{max_string_bytes});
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

pub fn toSlice(self: *const @This(), str: StringHandle) []const u8 {
    const cast: [*:0]const u8 = @ptrCast(self.string_bytes.items.ptr);
    return mem.span(cast + str.index());
}

pub fn put(self: *@This(), string: []const u8) !StringHandle {
    if (self.get(string)) |existing| return existing;

    const needed = self.string_bytes.items.len + string.len + 1;
    if (needed > self.string_bytes.capacity) return error.StringTableFull;

    const idx: u32 = @intCast(self.string_bytes.items.len);
    self.string_bytes.appendSliceAssumeCapacity(string);
    self.string_bytes.appendAssumeCapacity(0);
    const index_context: IndexContext = .{ .string_bytes = &self.string_bytes };
    try self.string_table.putContext(self.gpa, idx, {}, index_context);
    return StringHandle.from(idx);
}

pub fn get(self: *@This(), string: []const u8) ?StringHandle {
    const slice_context: SliceAdapter = .{ .string_bytes = &self.string_bytes };
    const found_entry = self.string_table.getEntryAdapted(@as([]const u8, string), slice_context) orelse return null;
    return StringHandle.from(found_entry.key_ptr.*);
}

test "intern and retrieve" {
    var st = @This().init(std.testing.allocator);
    defer st.deinit();

    const h1 = try st.put("hello");
    try std.testing.expectEqualStrings("hello", st.toSlice(h1));
}

test "dedup returns same handle" {
    var st = @This().init(std.testing.allocator);
    defer st.deinit();

    const h1 = try st.put("foo");
    const h2 = try st.put("foo");
    try std.testing.expectEqual(h1, h2);
}

test "different strings get different handles" {
    var st = @This().init(std.testing.allocator);
    defer st.deinit();

    const h1 = try st.put("abc");
    const h2 = try st.put("def");
    try std.testing.expect(h1 != h2);
    try std.testing.expectEqualStrings("abc", st.toSlice(h1));
    try std.testing.expectEqualStrings("def", st.toSlice(h2));
}

test "get returns null for missing key" {
    var st = @This().init(std.testing.allocator);
    defer st.deinit();

    try std.testing.expectEqual(null, st.get("nonexistent"));
}

test "get returns handle for existing key" {
    var st = @This().init(std.testing.allocator);
    defer st.deinit();

    const h = try st.put("bar");
    try std.testing.expectEqual(h, st.get("bar").?);
}

test "sentinel handles" {
    var st = @This().init(std.testing.allocator);
    defer st.deinit();

    try std.testing.expectEqualStrings("_", st.toSlice(.empty));
    try std.testing.expectEqualStrings("*", st.toSlice(.wildcard));
}

test "StringHandle.equals" {
    const a = StringHandle.from(5);
    const b = StringHandle.from(5);
    const c = StringHandle.from(10);

    try std.testing.expect(a.equals(b));
    try std.testing.expect(!a.equals(c));
    try std.testing.expect(!a.equals(null));
}
