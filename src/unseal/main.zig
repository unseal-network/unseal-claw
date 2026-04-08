const builtin = @import("builtin");
const std = @import("std");
const entry = if (builtin.is_test) struct {} else @import("entry.zig");

comptime {
    _ = @import("runtime/read.zig");
}

pub fn main() !void {
    if (builtin.is_test) return;
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    return entry.run(gpa.allocator());
}
