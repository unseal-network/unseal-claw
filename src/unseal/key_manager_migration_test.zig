const std = @import("std");
const client_mod = @import("matrix/client.zig");
const store_mod = @import("matrix/store.zig");
const key_manager_mod = @import("crypto/key_manager.zig");

fn mockNoOpTransport(
    allocator: std.mem.Allocator,
    req: client_mod.HttpRequest,
) !client_mod.HttpResponse {
    _ = req;
    return .{
        .status = 200,
        .body = try allocator.dupe(u8, "{}"),
    };
}

test "unseal crypto key manager init exposes empty pending A2D queue" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        mockNoOpTransport,
    );
    defer client.deinit();

    var key_manager = try key_manager_mod.KeyManager.init(
        std.testing.allocator,
        &store,
        &client,
        "MYDEV",
        "hs",
    );
    defer key_manager.deinit();

    try std.testing.expectEqual(@as(usize, 0), key_manager.pending_a2d.items.len);
}
