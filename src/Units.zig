pub fn mb(comptime bytes: usize) usize {
    return bytes * 1024 * 1024;
}

pub fn kb(comptime bytes: usize) usize {
    return bytes * 1024;
}
