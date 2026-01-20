pub fn gb(int: anytype) u64 {
    return @floatFromInt(int) / (1024.0 * 1024.0 * 1024.0);
}
pub fn mb(int: anytype) u64 {
    return @floatFromInt(int) / (1024.0 * 1024.0);
}
