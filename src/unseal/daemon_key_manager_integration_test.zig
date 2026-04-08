const std = @import("std");
const daemon_mod = @import("matrix/daemon.zig");
const client_mod = @import("matrix/client.zig");
const key_manager_mod = @import("crypto/key_manager.zig");
const megolm_mod = @import("crypto/megolm.zig");
const olm_mod = @import("crypto/olm.zig");
const store_mod = @import("matrix/store.zig");

const TrackingAllocator = struct {
    const Header = struct {
        owner: *TrackingAllocator,
        offset: usize,
        total_len: usize,
        base_alignment: std.mem.Alignment,
    };

    child: std.mem.Allocator,
    alloc_count: usize = 0,
    free_count: usize = 0,
    mismatch_detected: bool = false,

    const vtable: std.mem.Allocator.VTable = .{
        .alloc = alloc,
        .resize = std.mem.Allocator.noResize,
        .remap = std.mem.Allocator.noRemap,
        .free = free,
    };

    fn init(child: std.mem.Allocator) TrackingAllocator {
        return .{ .child = child };
    }

    fn allocator(self: *TrackingAllocator) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }

    fn alloc(
        ptr: *anyopaque,
        len: usize,
        alignment: std.mem.Alignment,
        ret_addr: usize,
    ) ?[*]u8 {
        const self: *TrackingAllocator = @ptrCast(@alignCast(ptr));
        self.alloc_count += 1;

        const effective_bytes = @max(alignment.toByteUnits(), @alignOf(Header));
        const effective_alignment = std.mem.Alignment.fromByteUnits(effective_bytes);
        const total_len = @sizeOf(Header) + len + effective_bytes;
        const base = self.child.rawAlloc(total_len, effective_alignment, ret_addr) orelse return null;
        const base_addr = @intFromPtr(base);
        const payload_addr = std.mem.alignForward(usize, base_addr + @sizeOf(Header), effective_bytes);
        const payload_ptr: [*]u8 = @ptrFromInt(payload_addr);
        const header_ptr: *Header = @ptrFromInt(payload_addr - @sizeOf(Header));
        header_ptr.* = .{
            .owner = self,
            .offset = payload_addr - base_addr,
            .total_len = total_len,
            .base_alignment = effective_alignment,
        };
        return payload_ptr;
    }

    fn free(
        ptr: *anyopaque,
        memory: []u8,
        alignment: std.mem.Alignment,
        ret_addr: usize,
    ) void {
        _ = alignment;
        const self: *TrackingAllocator = @ptrCast(@alignCast(ptr));
        self.free_count += 1;
        const header_ptr: *Header = @ptrFromInt(@intFromPtr(memory.ptr) - @sizeOf(Header));
        const header = header_ptr.*;
        if (header.owner != self) self.mismatch_detected = true;
        const base_ptr: [*]u8 = @ptrFromInt(@intFromPtr(memory.ptr) - header.offset);
        self.child.rawFree(base_ptr[0..header.total_len], header.base_alignment, ret_addr);
    }
};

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

test "daemon helpers keep pending A2D ownership on key manager allocator" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var daemon_allocator_state = TrackingAllocator.init(std.testing.allocator);
    var key_allocator_state = TrackingAllocator.init(std.testing.allocator);
    var sync_allocator_state = TrackingAllocator.init(std.testing.allocator);
    daemon_allocator_state.alloc_count += 0;
    key_allocator_state.alloc_count += 0;
    sync_allocator_state.alloc_count += 0;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "DEVICE",
        mockNoOpTransport,
    );
    defer client.deinit();

    var key_manager = try key_manager_mod.KeyManager.init(
        key_allocator_state.allocator(),
        &store,
        &client,
        "DEVICE",
        "hs",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const plaintext = "{\"msgtype\":\"task.execute\",\"content\":{\"prompt\":\"hello from retry\"}}";
    const outbound = try megolm_mod.MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);
    const session_key = try outbound.getSessionKey(std.testing.allocator);
    defer std.testing.allocator.free(session_key);
    const session_id = try outbound.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(session_id);
    const megolm_ciphertext = try outbound.encrypt(std.testing.allocator, plaintext);
    defer std.testing.allocator.free(megolm_ciphertext);

    const sender_account = try olm_mod.OlmAccount.init(std.testing.allocator);
    defer sender_account.deinit(std.testing.allocator);
    const sender_identity_keys = try sender_account.identityKeys(std.testing.allocator);
    defer std.testing.allocator.free(sender_identity_keys);
    const sender_curve_key = olm_mod.extractCurve25519Key(sender_identity_keys);

    const daemon_alloc_before_queue = daemon_allocator_state.alloc_count;
    const key_alloc_before_queue = key_allocator_state.alloc_count;
    try daemon_mod.queuePendingMegolmA2D(
        key_manager_mod.KeyManager,
        &key_manager,
        sender_curve_key,
        session_id,
        "@alice:hs",
        "ALICEDEV",
        megolm_ciphertext,
    );

    try std.testing.expectEqual(@as(usize, 1), key_manager.pending_a2d.items.len);
    try std.testing.expectEqual(daemon_alloc_before_queue, daemon_allocator_state.alloc_count);
    try std.testing.expect(key_allocator_state.alloc_count > key_alloc_before_queue);
    try std.testing.expect(!daemon_allocator_state.mismatch_detected);
    try std.testing.expect(!key_allocator_state.mismatch_detected);
    try std.testing.expect(!sync_allocator_state.mismatch_detected);

    const room_key_event_content = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"type\":\"m.room_key\",\"sender_device\":\"ALICEDEV\",\"content\":{{\"room_id\":\"!a2d_DEVICE_ALICEDEV:hs\",\"session_id\":\"{s}\",\"session_key\":\"{s}\",\"algorithm\":\"m.megolm.v1.aes-sha2\"}}}}",
        .{ session_id, session_key },
    );
    defer std.testing.allocator.free(room_key_event_content);

    const stored = try key_manager.storeMegolmInboundFromRoomKey(
        std.testing.allocator,
        "ALICEDEV",
        sender_curve_key,
        room_key_event_content,
    );
    defer stored.deinit(std.testing.allocator);

    var pending_dispatches: std.ArrayListUnmanaged(daemon_mod.PendingDispatch) = .empty;
    defer {
        for (pending_dispatches.items) |pending| pending.deinit(sync_allocator_state.allocator());
        pending_dispatches.deinit(sync_allocator_state.allocator());
    }

    const daemon_alloc_before_retry = daemon_allocator_state.alloc_count;
    try daemon_mod.retryPendingA2DDispatches(
        key_manager_mod.KeyManager,
        sync_allocator_state.allocator(),
        &key_manager,
        &pending_dispatches,
        stored.sender_key,
        stored.session_id,
    );

    try std.testing.expectEqual(@as(usize, 1), pending_dispatches.items.len);
    switch (pending_dispatches.items[0]) {
        .a2d => |event| {
            try std.testing.expectEqualStrings("@alice:hs", event.sender);
            try std.testing.expectEqualStrings("ALICEDEV", event.sender_device);
            try std.testing.expectEqualStrings(plaintext, event.content_json);
        },
        else => return error.ExpectedA2DDispatch,
    }
    try std.testing.expectEqual(@as(usize, 0), key_manager.pending_a2d.items.len);
    try std.testing.expectEqual(daemon_alloc_before_retry, daemon_allocator_state.alloc_count);
    try std.testing.expect(!daemon_allocator_state.mismatch_detected);
    try std.testing.expect(!key_allocator_state.mismatch_detected);
    try std.testing.expect(!sync_allocator_state.mismatch_detected);
}
