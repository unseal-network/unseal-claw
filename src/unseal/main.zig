const std = @import("std");
const entry = @import("entry.zig");

comptime {
    _ = @import("ops.zig");
    _ = @import("entry_ops_route.zig");
    _ = @import("daemon_key_manager_integration_test.zig");
    _ = @import("runtime/ops_surface.zig");
    _ = @import("runtime/read.zig");
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    return entry.run(gpa.allocator());
}
