pub fn kb(int: anytype) f32 {
    const bytes: f32 = @floatFromInt(int);
    const result: f32 = bytes / (1024.0);
    return result;
}
pub fn mb(int: anytype) f32 {
    const bytes: f32 = @floatFromInt(int);
    const result: f32 = bytes / (1024.0 * 1024.0);
    return result;
}
pub fn gb(int: anytype) f32 {
    const bytes: f32 = @floatFromInt(int);
    const result: f32 = bytes / (1024.0 * 1024.0 * 1024.0);
    return result;
}
