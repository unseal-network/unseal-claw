const std = @import("std");
const entry = @import("entry.zig");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    return entry.run(gpa.allocator());
}
