const std = @import("std");
const std_compat = @import("compat");

const api_unseal_mod = @import("../matrix/api_unseal.zig");
const client_mod = @import("../matrix/client.zig");
const events_mod = @import("../matrix/events.zig");
const key_manager_mod = @import("../crypto/key_manager.zig");
const megolm_mod = @import("../crypto/megolm.zig");
const olm_mod = @import("../crypto/olm.zig");
const room_key_backup_mod = @import("../crypto/room_key_backup.zig");
const ops_models_mod = @import("ops_models.zig");
const store_mod = @import("../matrix/store.zig");
const a2d_mod = @import("a2d_protocol.zig");

const log = std.log.scoped(.unseal_send);

var next_txn_nonce: u64 = 0;
const DEFAULT_DM_JOIN_WAIT_ATTEMPTS: usize = 20;
const DEFAULT_DM_JOIN_WAIT_MS: u64 = 500;

const TempStoreFixture = struct {
    allocator: std.mem.Allocator,
    tmp: std.testing.TmpDir,
    root: []u8,
    db_path: []u8,

    fn init(allocator: std.mem.Allocator) !TempStoreFixture {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();

        const root = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
        errdefer allocator.free(root);

        const db_path = try std.fs.path.join(allocator, &.{ root, "matrix.db" });
        errdefer allocator.free(db_path);

        return .{
            .allocator = allocator,
            .tmp = tmp,
            .root = root,
            .db_path = db_path,
        };
    }

    fn deinit(self: *TempStoreFixture) void {
        self.allocator.free(self.db_path);
        self.allocator.free(self.root);
        self.tmp.cleanup();
    }
};

fn nextTxnId(allocator: std.mem.Allocator, prefix: []const u8) ![]u8 {
    const nonce = @atomicRmw(u64, &next_txn_nonce, .Add, 1, .monotonic);
    return std.fmt.allocPrint(allocator, "{s}-{d}-{d}", .{ prefix, std_compat.time.nanoTimestamp(), nonce });
}

fn appendJsonString(writer: anytype, value: []const u8) !void {
    try writer.print("{f}", .{std.json.fmt(value, .{})});
}

fn appendHtmlEscaped(writer: anytype, value: []const u8) !void {
    for (value) |c| {
        switch (c) {
            '&' => try writer.writeAll("&amp;"),
            '<' => try writer.writeAll("&lt;"),
            '>' => try writer.writeAll("&gt;"),
            '"' => try writer.writeAll("&quot;"),
            '\'' => try writer.writeAll("&#39;"),
            else => try writer.writeByte(c),
        }
    }
}

fn buildContextRequestJson(
    allocator: std.mem.Allocator,
    agent_id: []const u8,
    request_id: []const u8,
    reason: ?[]const u8,
    known_lease_id: ?[]const u8,
) ![]u8 {
    return a2d_mod.serializeContextRequest(allocator, .{
        .meta = .{
            .id = request_id,
            .agent_id = agent_id,
            .lease_id = null,
            .reply_to = null,
            .causation_id = null,
            .ts = std_compat.time.milliTimestamp(),
            .attempt = 1,
            .deadline_ms = null,
        },
        .reason = reason,
        .known_lease_id = known_lease_id,
    });
}

fn buildFormattedBody(
    allocator: std.mem.Allocator,
    message: []const u8,
    mentions: []const []const u8,
) ![]u8 {
    var body: std.ArrayListUnmanaged(u8) = .empty;
    errdefer body.deinit(allocator);
    const writer = body.writer(allocator);

    try appendHtmlEscaped(writer, message);
    if (mentions.len > 0) {
        try writer.writeAll("<br/>");
        for (mentions, 0..) |mention, index| {
            if (index != 0) try writer.writeByte(' ');
            try writer.writeAll("<a href=\"https://matrix.to/#/");
            try appendHtmlEscaped(writer, mention);
            try writer.writeAll("\">");
            try appendHtmlEscaped(writer, mention);
            try writer.writeAll("</a>");
        }
    }

    return body.toOwnedSlice(allocator);
}

fn buildRoomMessageContentJson(
    allocator: std.mem.Allocator,
    message: []const u8,
    mentions: []const []const u8,
    reply_to: ?[]const u8,
) ![]u8 {
    var content: std.ArrayListUnmanaged(u8) = .empty;
    errdefer content.deinit(allocator);
    const writer = content.writer(allocator);

    try writer.writeAll("{\"msgtype\":\"m.text\",\"body\":");
    try appendJsonString(writer, message);

    if (mentions.len > 0) {
        const formatted_body = try buildFormattedBody(allocator, message, mentions);
        defer allocator.free(formatted_body);

        try writer.writeAll(",\"format\":\"org.matrix.custom.html\",\"formatted_body\":");
        try appendJsonString(writer, formatted_body);
        try writer.writeAll(",\"m.mentions\":{\"user_ids\":[");
        for (mentions, 0..) |mention, index| {
            if (index != 0) try writer.writeByte(',');
            try appendJsonString(writer, mention);
        }
        try writer.writeAll("]}");
    }

    if (reply_to) |event_id| {
        try writer.writeAll(",\"m.relates_to\":{\"m.in_reply_to\":{\"event_id\":");
        try appendJsonString(writer, event_id);
        try writer.writeAll("}}");
    }

    try writer.writeByte('}');
    return content.toOwnedSlice(allocator);
}

fn buildSendResult(
    allocator: std.mem.Allocator,
    destination: []const u8,
    event_type: []const u8,
    route_kind: ops_models_mod.SendRouteKind,
    direct_message_resolution: ?ops_models_mod.DirectMessageResolution,
    direct_message_route: ?ops_models_mod.DirectMessageRoute,
    target_user_id: ?[]const u8,
    event_id: []u8,
    transaction_id: []u8,
) !ops_models_mod.SendResult {
    errdefer allocator.free(event_id);
    errdefer allocator.free(transaction_id);

    const destination_owned = try allocator.dupe(u8, destination);
    errdefer allocator.free(destination_owned);
    const event_type_owned = try allocator.dupe(u8, event_type);
    errdefer allocator.free(event_type_owned);
    const target_user_id_owned = if (target_user_id) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (target_user_id_owned) |value| allocator.free(value);

    return .{
        .destination = destination_owned,
        .event_type = event_type_owned,
        .route_kind = route_kind,
        .direct_message_resolution = direct_message_resolution,
        .direct_message_route = direct_message_route,
        .target_user_id = target_user_id_owned,
        .event_id = event_id,
        .transaction_id = transaction_id,
    };
}

const DirectMessageRouteSelection = struct {
    room_id: []u8,
    resolution: ops_models_mod.DirectMessageResolution,
};

fn directMessageRouteResolutionString(resolution: ops_models_mod.DirectMessageResolution) []const u8 {
    return switch (resolution) {
        .existing => "existing",
        .created => "created",
    };
}

fn roomUsesMegolmEncryption(
    allocator: std.mem.Allocator,
    store: *store_mod.MatrixStore,
    room_id: []const u8,
) !bool {
    const room_algorithm = try store.loadRoomEncryptionAlgorithm(allocator, room_id);
    defer if (room_algorithm) |algorithm| allocator.free(algorithm);
    if (room_algorithm) |algorithm| {
        if (std.mem.eql(u8, algorithm, "m.megolm.v1.aes-sha2")) return true;
    }

    const state = try store.loadRoomState(allocator, room_id, "m.room.encryption", "");
    defer if (state) |*row| row.deinit(allocator);
    return state != null;
}

fn refreshDirectMessageMembers(
    store: *store_mod.MatrixStore,
    matrix: *client_mod.MatrixClient,
    room_id: []const u8,
) ![]client_mod.RoomMember {
    const members = try matrix.getRoomMembers(room_id);
    errdefer {
        for (members) |*member| member.deinit(store.allocator);
        store.allocator.free(members);
    }

    for (members) |member| {
        try store.upsertRoomMember(room_id, member.user_id, member.membership, member.display_name);
    }

    return members;
}

fn waitForJoinedDirectMessageMember(
    store: *store_mod.MatrixStore,
    matrix: *client_mod.MatrixClient,
    room_id: []const u8,
    target_user_id: []const u8,
) !void {
    var attempt: usize = 0;
    while (attempt < DEFAULT_DM_JOIN_WAIT_ATTEMPTS) : (attempt += 1) {
        const members = refreshDirectMessageMembers(store, matrix, room_id) catch |err| switch (err) {
            error.GetMembersFailed => {
                std.Thread.sleep(DEFAULT_DM_JOIN_WAIT_MS * std.time.ns_per_ms);
                continue;
            },
            else => return err,
        };
        defer {
            for (members) |*member| member.deinit(store.allocator);
            store.allocator.free(members);
        }

        for (members) |member| {
            if (std.mem.eql(u8, member.user_id, target_user_id) and std.mem.eql(u8, member.membership, "join")) {
                return;
            }
        }
        std.Thread.sleep(DEFAULT_DM_JOIN_WAIT_MS * std.time.ns_per_ms);
    }
}

pub fn sendRoomEvent(
    allocator: std.mem.Allocator,
    key_manager: *key_manager_mod.KeyManager,
    sender_user_id: []const u8,
    room_id: []const u8,
    event_type: []const u8,
    content_json: []const u8,
) ![]u8 {
    const txn_id = try nextTxnId(allocator, "ops-room");
    defer allocator.free(txn_id);

    return key_manager.sendRoomEvent(
        allocator,
        sender_user_id,
        room_id,
        event_type,
        content_json,
        txn_id,
    );
}

pub fn sendRoomMessage(
    allocator: std.mem.Allocator,
    key_manager: *key_manager_mod.KeyManager,
    sender_user_id: []const u8,
    room_id: []const u8,
    message: []const u8,
    mentions: []const []const u8,
    reply_to: ?[]const u8,
) !ops_models_mod.SendResult {
    const content_json = try buildRoomMessageContentJson(allocator, message, mentions, reply_to);
    defer allocator.free(content_json);

    const txn_id = try nextTxnId(allocator, "ops-room");
    errdefer allocator.free(txn_id);

    const event_id = try key_manager.sendRoomEvent(
        allocator,
        sender_user_id,
        room_id,
        "m.room.message",
        content_json,
        txn_id,
    );

    return buildSendResult(
        allocator,
        room_id,
        "m.room.message",
        .room,
        null,
        null,
        null,
        event_id,
        txn_id,
    );
}

pub fn resolveDirectMessageRoom(
    allocator: std.mem.Allocator,
    store: *store_mod.MatrixStore,
    matrix: *client_mod.MatrixClient,
    sender_user_id: []const u8,
    target_user_id: []const u8,
) !DirectMessageRouteSelection {
    if (try store.loadDirectMessageRoute(allocator, sender_user_id, target_user_id)) |stored_route| {
        defer stored_route.deinit(allocator);

        if (try store.isDirectMessageRoomValid(stored_route.room_id, sender_user_id, target_user_id)) {
            const room_id = try allocator.dupe(u8, stored_route.room_id);
            errdefer allocator.free(room_id);
            return .{
                .room_id = room_id,
                .resolution = .existing,
            };
        }

        const room_id = try matrix.createDirectMessageRoom(target_user_id);
        errdefer allocator.free(room_id);

        try store.upsertRoom(room_id, null, null);
        try store.upsertRoomMember(room_id, sender_user_id, "join", null);
        try store.upsertRoomMember(room_id, target_user_id, "invite", null);

        return .{
            .room_id = room_id,
            .resolution = .created,
        };
    }

    if (try store.findDirectMessageRoom(allocator, sender_user_id, target_user_id)) |room_id| {
        return .{
            .room_id = room_id,
            .resolution = .existing,
        };
    }

    const room_id = try matrix.createDirectMessageRoom(target_user_id);
    errdefer allocator.free(room_id);

    try store.upsertRoom(room_id, null, null);
    try store.upsertRoomMember(room_id, sender_user_id, "join", null);
    try store.upsertRoomMember(room_id, target_user_id, "invite", null);

    return .{
        .room_id = room_id,
        .resolution = .created,
    };
}

pub fn sendDirectMessage(
    allocator: std.mem.Allocator,
    store: *store_mod.MatrixStore,
    matrix: *client_mod.MatrixClient,
    key_manager: *key_manager_mod.KeyManager,
    sender_user_id: []const u8,
    target_user_id: []const u8,
    message: []const u8,
    mentions: []const []const u8,
    reply_to: ?[]const u8,
) !ops_models_mod.SendResult {
    const route = try resolveDirectMessageRoom(
        allocator,
        store,
        matrix,
        sender_user_id,
        target_user_id,
    );
    defer allocator.free(route.room_id);

    if (route.resolution == .created) {
        waitForJoinedDirectMessageMember(store, matrix, route.room_id, target_user_id) catch |err| {
            log.warn("failed to refresh direct-message membership before direct-message send: {}", .{err});
        };
    }

    const content_json = try buildRoomMessageContentJson(allocator, message, mentions, reply_to);
    defer allocator.free(content_json);

    const txn_id = try nextTxnId(allocator, "ops-room");
    errdefer allocator.free(txn_id);

    const event_id = try key_manager.sendRoomEvent(
        allocator,
        sender_user_id,
        route.room_id,
        "m.room.message",
        content_json,
        txn_id,
    );
    errdefer allocator.free(event_id);

    const confirmed_at_ms = std_compat.time.milliTimestamp();
    var route_confirmed_at_ms: ?i64 = confirmed_at_ms;
    store.upsertDirectMessageRoute(
        sender_user_id,
        target_user_id,
        route.room_id,
        directMessageRouteResolutionString(route.resolution),
        confirmed_at_ms,
    ) catch |err| {
        log.warn("failed to persist direct-message route after send: {}", .{err});
        route_confirmed_at_ms = null;
    };

    if (!(try roomUsesMegolmEncryption(allocator, store, route.room_id))) {
        // Persist plaintext local anchors only for non-E2EE rooms. Encrypted
        // rooms must wait for sync to project the real m.room.encrypted event
        // back into the store so local inspection doesn't falsely show a
        // plaintext send.
        // NOTE: No unit test for this warning path. Simulating a local DB write
        // failure after a successful remote Matrix send would require a
        // faulting MatrixStore seam that the current runtime does not expose.
        store.insertRoomEvent(
            event_id,
            route.room_id,
            sender_user_id,
            "m.room.message",
            content_json,
            content_json,
            std_compat.time.milliTimestamp(),
        ) catch |err| {
            log.warn("failed to persist local direct-message anchor after send: {}", .{err});
        };
    }

    return buildSendResult(
        allocator,
        route.room_id,
        "m.room.message",
        .direct_message,
        route.resolution,
        .{
            .resolution = route.resolution,
            .last_confirmed_at_ms = route_confirmed_at_ms,
        },
        target_user_id,
        event_id,
        txn_id,
    );
}

pub fn sendEncryptedToDevice(
    allocator: std.mem.Allocator,
    key_manager: *key_manager_mod.KeyManager,
    sender_user_id: []const u8,
    target_user_id: []const u8,
    target_device_id: ?[]const u8,
    event_type: []const u8,
    content_json: []const u8,
) !void {
    const txn_id = try nextTxnId(allocator, "ops-td");
    defer allocator.free(txn_id);

    try key_manager.sendEncryptedToUserDevices(
        allocator,
        sender_user_id,
        target_user_id,
        target_device_id,
        event_type,
        content_json,
        txn_id,
    );
}

pub fn sendContextRequest(
    allocator: std.mem.Allocator,
    key_manager: *key_manager_mod.KeyManager,
    sender_user_id: []const u8,
    target_user_id: []const u8,
    target_device_id: ?[]const u8,
    reason: ?[]const u8,
    known_lease_id: ?[]const u8,
) !void {
    const txn_id = try nextTxnId(allocator, "ctx-req");
    defer allocator.free(txn_id);
    const content_json = try buildContextRequestJson(allocator, target_user_id, txn_id, reason, known_lease_id);
    defer allocator.free(content_json);

    try key_manager.sendEncryptedToUserDevices(
        allocator,
        sender_user_id,
        target_user_id,
        target_device_id,
        events_mod.EVENT_A2D,
        content_json,
        txn_id,
    );
}

pub fn requestConfigForSelectedAgent(
    allocator: std.mem.Allocator,
    client: *api_unseal_mod.UnsealApiClient,
    key_manager: *key_manager_mod.KeyManager,
    selector: []const u8,
    reason: ?[]const u8,
    sender_user_id: []const u8,
) !void {
    if (api_unseal_mod.looksLikeMatrixUserId(selector)) {
        try sendContextRequest(allocator, key_manager, sender_user_id, selector, null, reason, null);
        return;
    }

    const agents_json = try client.listAgents();
    const client_allocator = client.allocator;
    defer client_allocator.free(agents_json);

    const target_user_id = try api_unseal_mod.selectAgentUserId(allocator, agents_json, selector);
    defer allocator.free(target_user_id);

    try sendContextRequest(allocator, key_manager, sender_user_id, target_user_id, null, reason, null);
}

pub fn sendToDeviceRaw(
    matrix: *client_mod.MatrixClient,
    event_type: []const u8,
    txn_id: []const u8,
    messages_json: []const u8,
) !void {
    try matrix.sendToDevice(event_type, txn_id, messages_json);
}

test "sendRoomEvent does not require the sync loop" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const event_id = try sendRoomEvent(
        allocator,
        &key_manager,
        "@local:hs.example",
        "!room:hs.example",
        "m.room.message",
        "{\"body\":\"hello\"}",
    );
    defer allocator.free(event_id);

    try std.testing.expectEqual(@as(usize, 0), state.sync_request_count);
    try std.testing.expect(state.last_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/rooms/%21room%3Ahs.example/send/m.room.message/") != null);
    try std.testing.expect(std.mem.indexOf(u8, event_id, "$") != null);
}

test "sendRoomEvent encrypts messages for rooms table megolm rooms" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var remote_account = try olm_mod.OlmAccount.init(allocator);
    defer remote_account.deinit(allocator);
    try remote_account.generateOneTimeKeys(allocator, 1);
    const remote_identity_keys = try remote_account.identityKeys(allocator);
    defer allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(allocator);
    defer allocator.free(remote_otk_keys);
    const remote_curve25519 = olm_mod.extractCurve25519Key(remote_identity_keys);
    const remote_one_time_key = olm_mod.extractOneTimeKey(remote_otk_keys);

    var query_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer query_response.deinit(allocator);
    {
        const writer = query_response.writer(allocator);
        try writer.writeAll("{\"device_keys\":{\"@target:hs.example\":{\"TARGETDEV\":{\"user_id\":\"@target:hs.example\",\"device_id\":\"TARGETDEV\",\"keys\":{\"curve25519:TARGETDEV\":\"");
        try writer.writeAll(remote_curve25519);
        try writer.writeAll("\",\"ed25519:TARGETDEV\":\"sign-target\"}}},\"@local:hs.example\":{\"LOCALOTHER\":{\"user_id\":\"@local:hs.example\",\"device_id\":\"LOCALOTHER\",\"keys\":{\"curve25519:LOCALOTHER\":\"curve-local-other\",\"ed25519:LOCALOTHER\":\"sign-local-other\"}}}}}");
    }
    state.query_response_body = try query_response.toOwnedSlice(allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer claim_response.deinit(allocator);
    {
        const writer = claim_response.writer(allocator);
        try writer.writeAll("{\"one_time_keys\":{\"@target:hs.example\":{\"TARGETDEV\":{\"signed_curve25519:AAAA\":{\"key\":\"");
        try writer.writeAll(remote_one_time_key);
        try writer.writeAll("\"}}}}}");
    }
    state.claim_response_body = try claim_response.toOwnedSlice(allocator);

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();
    try store.upsertRoom("!room:hs.example", null, "m.megolm.v1.aes-sha2");
    // Regression: malformed encryption state must not downgrade rooms-table megolm metadata to plaintext.
    try store.upsertRoomState("!room:hs.example", "m.room.encryption", "", "{\"algorithm\":42}");
    try store.upsertRoomMember("!room:hs.example", "@local:hs.example", "join", null);
    try store.upsertRoomMember("!room:hs.example", "@target:hs.example", "join", null);

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const event_id = try sendRoomEvent(
        allocator,
        &key_manager,
        "@local:hs.example",
        "!room:hs.example",
        "m.room.message",
        "{\"msgtype\":\"m.text\",\"body\":\"hello encrypted room\"}",
    );
    defer allocator.free(event_id);

    try std.testing.expectEqual(@as(usize, 0), state.sync_request_count);
    try std.testing.expectEqual(@as(usize, 1), state.send_to_device_count);
    try std.testing.expect(state.last_to_device_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_to_device_url.?, "/sendToDevice/m.room.encrypted/") != null);
    try std.testing.expect(state.last_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/rooms/%21room%3Ahs.example/send/m.room.encrypted/") != null);
    try std.testing.expect(state.send_body != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"algorithm\":\"m.megolm.v1.aes-sha2\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"ciphertext\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "hello encrypted room") == null);
    try std.testing.expect(std.mem.indexOf(u8, event_id, "$") != null);
}

test "sendRoomEvent uploads generated megolm session to trusted room key backup" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    const backup_private_key = [_]u8{7} ** 32;
    const backup_public_key = try room_key_backup_mod.deriveBackupPublicKeyBase64(allocator, backup_private_key);
    defer allocator.free(backup_public_key);
    state.backup_version_response_body = try std.fmt.allocPrint(
        allocator,
        "{{\"version\":\"7\",\"algorithm\":\"m.megolm_backup.v1.curve25519-aes-sha2\",\"auth_data\":{{\"public_key\":{f}}}}}",
        .{std.json.fmt(backup_public_key, .{})},
    );

    var remote_account = try olm_mod.OlmAccount.init(allocator);
    defer remote_account.deinit(allocator);
    try remote_account.generateOneTimeKeys(allocator, 1);
    const remote_identity_keys = try remote_account.identityKeys(allocator);
    defer allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(allocator);
    defer allocator.free(remote_otk_keys);
    const remote_curve25519 = olm_mod.extractCurve25519Key(remote_identity_keys);
    const remote_one_time_key = olm_mod.extractOneTimeKey(remote_otk_keys);

    var query_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer query_response.deinit(allocator);
    {
        const writer = query_response.writer(allocator);
        try writer.writeAll("{\"device_keys\":{\"@target:hs.example\":{\"TARGETDEV\":{\"user_id\":\"@target:hs.example\",\"device_id\":\"TARGETDEV\",\"keys\":{\"curve25519:TARGETDEV\":\"");
        try writer.writeAll(remote_curve25519);
        try writer.writeAll("\",\"ed25519:TARGETDEV\":\"sign-target\"}}}}}");
    }
    state.query_response_body = try query_response.toOwnedSlice(allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer claim_response.deinit(allocator);
    {
        const writer = claim_response.writer(allocator);
        try writer.writeAll("{\"one_time_keys\":{\"@target:hs.example\":{\"TARGETDEV\":{\"signed_curve25519:AAAA\":{\"key\":\"");
        try writer.writeAll(remote_one_time_key);
        try writer.writeAll("\"}}}}}");
    }
    state.claim_response_body = try claim_response.toOwnedSlice(allocator);

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();
    try store.upsertRoom("!room:hs.example", null, "m.megolm.v1.aes-sha2");
    try store.upsertRoomMember("!room:hs.example", "@local:hs.example", "join", null);
    try store.upsertRoomMember("!room:hs.example", "@target:hs.example", "join", null);

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const first_event_id = try sendRoomEvent(
        allocator,
        &key_manager,
        "@local:hs.example",
        "!room:hs.example",
        "m.room.message",
        "{\"msgtype\":\"m.text\",\"body\":\"warmup encrypted room\"}",
    );
    defer allocator.free(first_event_id);
    try std.testing.expectEqual(@as(usize, 0), state.backup_put_count);

    try store.recordRoomKeyBackupStatus(.{
        .version = "7",
        .public_key = backup_public_key,
        .trusted = true,
        .enabled = true,
        .last_error = null,
    });

    const event_id = try sendRoomEvent(
        allocator,
        &key_manager,
        "@local:hs.example",
        "!room:hs.example",
        "m.room.message",
        "{\"msgtype\":\"m.text\",\"body\":\"hello encrypted room\"}",
    );
    defer allocator.free(event_id);

    const outbound = (try store.loadMegolmOutbound(allocator, "!room:hs.example")).?;
    defer outbound.deinit(allocator);
    const pickle_key = key_manager.derivePickleKey();
    var outbound_session = try @import("../crypto/megolm.zig").MegolmOutboundSession.fromPickle(
        allocator,
        outbound.pickle,
        &pickle_key,
    );
    defer outbound_session.deinit(allocator);
    const raw_session_key = try outbound_session.getSessionKey(allocator);
    defer allocator.free(raw_session_key);

    try std.testing.expect(state.last_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/rooms/%21room%3Ahs.example/send/m.room.encrypted/") != null);
    try std.testing.expect(state.backup_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.backup_url.?, "/room_keys/keys/%21room%3Ahs.example/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.backup_url.?, "version=7") != null);
    try std.testing.expect(state.backup_body != null);
    try std.testing.expect(std.mem.indexOf(u8, state.backup_body.?, "\"session_data\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.backup_body.?, "hello encrypted room") == null);
    try std.testing.expect(std.mem.indexOf(u8, state.backup_body.?, raw_session_key) == null);

    const backup_response_json = try std.fmt.allocPrint(
        allocator,
        "{{\"rooms\":{{{f}:{{\"sessions\":{{{f}:{s}}}}}}}}}",
        .{
            std.json.fmt("!room:hs.example", .{}),
            std.json.fmt(outbound.session_id, .{}),
            state.backup_body.?,
        },
    );
    defer allocator.free(backup_response_json);
    const restored_sessions = try room_key_backup_mod.parseRoomKeyBackupKeysJson(allocator, backup_private_key, backup_response_json);
    defer {
        for (restored_sessions) |restored| restored.deinit(allocator);
        allocator.free(restored_sessions);
    }
    try std.testing.expectEqual(@as(usize, 1), restored_sessions.len);
    try std.testing.expectEqual(@as(u32, 1), restored_sessions[0].first_message_index);

    const sent_content = try std.json.parseFromSlice(std.json.Value, allocator, state.send_body.?, .{});
    defer sent_content.deinit();
    const sent_ciphertext = switch (sent_content.value.object.get("ciphertext") orelse return error.MissingCiphertext) {
        .string => |value| value,
        else => return error.ExpectedJsonString,
    };

    var inbound = try megolm_mod.MegolmInboundSession.initFromKey(allocator, restored_sessions[0].session_key);
    defer inbound.deinit(allocator);
    // Regression: the uploaded backup key must decrypt the already-sent message index, not only future messages.
    const decrypted = try inbound.decrypt(allocator, sent_ciphertext);
    defer allocator.free(decrypted);
    try std.testing.expect(std.mem.indexOf(u8, decrypted, "hello encrypted room") != null);

    try std.testing.expect(try store.hasRoomKeyBackupUpload("!room:hs.example", outbound.session_id, "7"));
    try std.testing.expect(state.room_send_order < state.backup_put_order);

    const second_event_id = try sendRoomEvent(
        allocator,
        &key_manager,
        "@local:hs.example",
        "!room:hs.example",
        "m.room.message",
        "{\"msgtype\":\"m.text\",\"body\":\"hello encrypted room\"}",
    );
    defer allocator.free(second_event_id);

    try std.testing.expectEqual(@as(usize, 1), state.backup_put_count);
}

test "sendRoomEvent skips room key backup upload without local trusted backup" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    const backup_private_key = [_]u8{8} ** 32;
    const backup_public_key = try room_key_backup_mod.deriveBackupPublicKeyBase64(allocator, backup_private_key);
    defer allocator.free(backup_public_key);
    state.backup_version_response_body = try std.fmt.allocPrint(
        allocator,
        "{{\"version\":\"7\",\"algorithm\":\"m.megolm_backup.v1.curve25519-aes-sha2\",\"auth_data\":{{\"public_key\":{f}}}}}",
        .{std.json.fmt(backup_public_key, .{})},
    );

    var remote_account = try olm_mod.OlmAccount.init(allocator);
    defer remote_account.deinit(allocator);
    try remote_account.generateOneTimeKeys(allocator, 1);
    const remote_identity_keys = try remote_account.identityKeys(allocator);
    defer allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(allocator);
    defer allocator.free(remote_otk_keys);
    const remote_curve25519 = olm_mod.extractCurve25519Key(remote_identity_keys);
    const remote_one_time_key = olm_mod.extractOneTimeKey(remote_otk_keys);

    var query_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer query_response.deinit(allocator);
    {
        const writer = query_response.writer(allocator);
        try writer.writeAll("{\"device_keys\":{\"@target:hs.example\":{\"TARGETDEV\":{\"user_id\":\"@target:hs.example\",\"device_id\":\"TARGETDEV\",\"keys\":{\"curve25519:TARGETDEV\":\"");
        try writer.writeAll(remote_curve25519);
        try writer.writeAll("\",\"ed25519:TARGETDEV\":\"sign-target\"}}}}}");
    }
    state.query_response_body = try query_response.toOwnedSlice(allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer claim_response.deinit(allocator);
    {
        const writer = claim_response.writer(allocator);
        try writer.writeAll("{\"one_time_keys\":{\"@target:hs.example\":{\"TARGETDEV\":{\"signed_curve25519:AAAA\":{\"key\":\"");
        try writer.writeAll(remote_one_time_key);
        try writer.writeAll("\"}}}}}");
    }
    state.claim_response_body = try claim_response.toOwnedSlice(allocator);

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();
    try store.upsertRoom("!room:hs.example", null, "m.megolm.v1.aes-sha2");
    try store.upsertRoomMember("!room:hs.example", "@local:hs.example", "join", null);
    try store.upsertRoomMember("!room:hs.example", "@target:hs.example", "join", null);

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const event_id = try sendRoomEvent(
        allocator,
        &key_manager,
        "@local:hs.example",
        "!room:hs.example",
        "m.room.message",
        "{\"msgtype\":\"m.text\",\"body\":\"hello encrypted room\"}",
    );
    defer allocator.free(event_id);

    try std.testing.expect(state.last_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/rooms/%21room%3Ahs.example/send/m.room.encrypted/") != null);
    try std.testing.expect(std.mem.indexOf(u8, event_id, "$") != null);
    try std.testing.expectEqual(@as(usize, 0), state.backup_put_count);

    const status = try store.loadRoomKeyBackupStatus(allocator);
    defer status.deinit(allocator);
    try std.testing.expect(status.last_error != null);
}

test "sendRoomEvent builds message-only room content" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const result = try sendRoomMessage(
        allocator,
        &key_manager,
        "@local:hs.example",
        "!room:hs.example",
        "hello",
        &.{},
        null,
    );
    defer result.deinit(allocator);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, state.send_body.?, .{});
    defer parsed.deinit();
    const object = switch (parsed.value) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("m.text", object.get("msgtype").?.string);
    try std.testing.expectEqualStrings("hello", object.get("body").?.string);
    try std.testing.expect(object.get("format") == null);
    try std.testing.expect(object.get("formatted_body") == null);
    try std.testing.expect(object.get("m.mentions") == null);
    try std.testing.expect(object.get("m.relates_to") == null);
}

test "sendRoomEvent adds mention metadata" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const result = try sendRoomMessage(
        allocator,
        &key_manager,
        "@local:hs.example",
        "!room:hs.example",
        "hello",
        &.{ "@alice:hs.example", "@bob:hs.example" },
        null,
    );
    defer result.deinit(allocator);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, state.send_body.?, .{});
    defer parsed.deinit();
    const object = switch (parsed.value) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("m.text", object.get("msgtype").?.string);
    try std.testing.expectEqualStrings("hello", object.get("body").?.string);
    try std.testing.expectEqualStrings("org.matrix.custom.html", object.get("format").?.string);
    try std.testing.expect(std.mem.indexOf(u8, object.get("formatted_body").?.string, "@alice:hs.example") != null);
    const mentions = switch (object.get("m.mentions").?) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    const user_ids = switch (mentions.get("user_ids").?) {
        .array => |value| value,
        else => return error.ExpectedJsonArray,
    };
    try std.testing.expectEqual(@as(usize, 2), user_ids.items.len);
    try std.testing.expectEqualStrings("@alice:hs.example", user_ids.items[0].string);
    try std.testing.expectEqualStrings("@bob:hs.example", user_ids.items[1].string);
}

test "sendRoomEvent adds reply target metadata" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const result = try sendRoomMessage(
        allocator,
        &key_manager,
        "@local:hs.example",
        "!room:hs.example",
        "hello",
        &.{},
        "$reply-event",
    );
    defer result.deinit(allocator);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, state.send_body.?, .{});
    defer parsed.deinit();
    const object = switch (parsed.value) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    const relates_to = switch (object.get("m.relates_to").?) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    const in_reply_to = switch (relates_to.get("m.in_reply_to").?) {
        .object => |value| value,
        else => return error.ExpectedJsonObject,
    };
    try std.testing.expectEqualStrings("$reply-event", in_reply_to.get("event_id").?.string);
}

test "sendRoomEvent returns normalized send result DTO" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const result = try sendRoomMessage(
        allocator,
        &key_manager,
        "@local:hs.example",
        "!room:hs.example",
        "hello",
        &.{},
        null,
    );
    defer result.deinit(allocator);

    try std.testing.expectEqualStrings("!room:hs.example", result.destination);
    try std.testing.expectEqualStrings("m.room.message", result.event_type);
    try std.testing.expectEqual(ops_models_mod.SendRouteKind.room, result.route_kind);
    try std.testing.expect(result.direct_message_route == null);
    try std.testing.expect(result.target_user_id == null);
    try std.testing.expect(result.event_id != null);
    try std.testing.expect(result.transaction_id != null);
    try std.testing.expect(std.mem.startsWith(u8, result.transaction_id.?, "ops-room-"));
    try std.testing.expect(std.mem.startsWith(u8, result.event_id.?, "$"));
}

test "chat reuses existing dm room for target user id" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();
    try store.upsertDirectMessageRoute("@local:hs.example", "@target:hs.example", "!dm-z:hs.example", "existing", 1);
    try store.upsertRoom("!dm-z:hs.example", null, null);
    try store.upsertRoomMember("!dm-z:hs.example", "@target:hs.example", "join", null);
    try store.upsertRoomMember("!dm-z:hs.example", "@local:hs.example", "join", null);

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const result = try sendDirectMessage(
        allocator,
        &store,
        &matrix,
        &key_manager,
        "@local:hs.example",
        "@target:hs.example",
        "hello",
        &.{},
        null,
    );
    defer result.deinit(allocator);

    try std.testing.expect(state.last_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/rooms/%21dm-z%3Ahs.example/send/m.room.message/") != null);
    try std.testing.expectEqualStrings("!dm-z:hs.example", result.destination);
    try std.testing.expectEqual(ops_models_mod.SendRouteKind.direct_message, result.route_kind);
    try std.testing.expectEqual(ops_models_mod.DirectMessageResolution.existing, result.direct_message_route.?.resolution);
    try std.testing.expectEqualStrings("@target:hs.example", result.target_user_id.?);
    try std.testing.expectEqual(@as(usize, 0), state.members_request_count);

    const route = (try store.loadDirectMessageRoute(allocator, "@local:hs.example", "@target:hs.example")) orelse return error.ExpectedRoute;
    defer route.deinit(allocator);
    try std.testing.expectEqualStrings("!dm-z:hs.example", route.room_id);
    try std.testing.expectEqualStrings("existing", route.resolution);
    try std.testing.expect(route.last_confirmed_at_ms > 0);
    try std.testing.expect(result.direct_message_route.?.last_confirmed_at_ms.? > 0);
}

// Regression: a persisted DM route must still guide sendDirectMessage after reopen.
test "sendDirectMessage reuses persisted dm route after reopen" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    {
        var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
        defer store.close();
        try store.upsertDirectMessageRoute("@local:hs.example", "@target:hs.example", "!dm-z:hs.example", "existing", 1);
        try store.upsertRoom("!dm-z:hs.example", null, null);
        try store.upsertRoomMember("!dm-z:hs.example", "@target:hs.example", "join", null);
        try store.upsertRoomMember("!dm-z:hs.example", "@local:hs.example", "join", null);
    }

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const result = try sendDirectMessage(
        allocator,
        &store,
        &matrix,
        &key_manager,
        "@local:hs.example",
        "@target:hs.example",
        "hello",
        &.{},
        null,
    );
    defer result.deinit(allocator);

    try std.testing.expect(state.last_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/rooms/%21dm-z%3Ahs.example/send/m.room.message/") != null);
    try std.testing.expectEqualStrings("!dm-z:hs.example", result.destination);
    try std.testing.expectEqual(ops_models_mod.SendRouteKind.direct_message, result.route_kind);
    try std.testing.expectEqual(ops_models_mod.DirectMessageResolution.existing, result.direct_message_route.?.resolution);
    try std.testing.expectEqualStrings("@target:hs.example", result.target_user_id.?);
    try std.testing.expect(result.direct_message_route.?.last_confirmed_at_ms.? > 0);
    try std.testing.expectEqual(@as(usize, 0), state.members_request_count);

    const route = (try store.loadDirectMessageRoute(allocator, "@local:hs.example", "@target:hs.example")) orelse return error.ExpectedRoute;
    defer route.deinit(allocator);
    try std.testing.expectEqualStrings("!dm-z:hs.example", route.room_id);
    try std.testing.expectEqualStrings("existing", route.resolution);
    try std.testing.expect(route.last_confirmed_at_ms > 0);
}

test "sendDirectMessage does not repair stale route into ambiguous two-person room" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();
    try store.upsertDirectMessageRoute("@local:hs.example", "@target:hs.example", "!stale:hs.example", "existing", 1);
    try store.upsertRoom("!repair:hs.example", null, null);
    try store.upsertRoomMember("!repair:hs.example", "@target:hs.example", "join", null);
    try store.upsertRoomMember("!repair:hs.example", "@local:hs.example", "join", null);

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const result = try sendDirectMessage(
        allocator,
        &store,
        &matrix,
        &key_manager,
        "@local:hs.example",
        "@target:hs.example",
        "hello",
        &.{},
        null,
    );
    defer result.deinit(allocator);

    try std.testing.expect(state.last_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/rooms/%21created-dm%3Ahs.example/send/m.room.message/") != null);
    try std.testing.expectEqualStrings("!created-dm:hs.example", result.destination);
    try std.testing.expectEqual(ops_models_mod.SendRouteKind.direct_message, result.route_kind);
    try std.testing.expectEqual(ops_models_mod.DirectMessageResolution.created, result.direct_message_route.?.resolution);
    try std.testing.expectEqualStrings("@target:hs.example", result.target_user_id.?);
    try std.testing.expect(result.direct_message_route.?.last_confirmed_at_ms.? > 0);
    try std.testing.expectEqual(@as(usize, 1), state.members_request_count);

    const route = (try store.loadDirectMessageRoute(allocator, "@local:hs.example", "@target:hs.example")) orelse return error.ExpectedRoute;
    defer route.deinit(allocator);
    try std.testing.expectEqualStrings("!created-dm:hs.example", route.room_id);
    try std.testing.expectEqualStrings("created", route.resolution);
    try std.testing.expect(route.last_confirmed_at_ms > 0);

    const resolved_room_id = try store.findDirectMessageRoom(allocator, "@local:hs.example", "@target:hs.example");
    defer if (resolved_room_id) |room_id| allocator.free(room_id);
    try std.testing.expectEqualStrings("!created-dm:hs.example", resolved_room_id.?);
    try std.testing.expect(!std.mem.eql(u8, resolved_room_id.?, "!repair:hs.example"));
    try std.testing.expectEqualStrings(result.destination, resolved_room_id.?);
}

test "chat creates dm room when stale route must be recreated" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();
    try store.upsertDirectMessageRoute(
        "@local:hs.example",
        "@target:hs.example",
        "!stale:hs.example",
        "existing",
        1,
    );

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    const result = try sendDirectMessage(
        allocator,
        &store,
        &matrix,
        &key_manager,
        "@local:hs.example",
        "@target:hs.example",
        "hello",
        &.{},
        null,
    );
    defer result.deinit(allocator);

    try std.testing.expect(state.last_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/rooms/%21created-dm%3Ahs.example/send/m.room.message/") != null);
    try std.testing.expectEqualStrings("!created-dm:hs.example", result.destination);
    try std.testing.expectEqual(ops_models_mod.SendRouteKind.direct_message, result.route_kind);
    try std.testing.expectEqual(ops_models_mod.DirectMessageResolution.created, result.direct_message_route.?.resolution);
    try std.testing.expectEqualStrings("@target:hs.example", result.target_user_id.?);
    try std.testing.expect(result.direct_message_route.?.last_confirmed_at_ms.? > 0);
    try std.testing.expectEqual(@as(usize, 1), state.members_request_count);

    const route = (try store.loadDirectMessageRoute(allocator, "@local:hs.example", "@target:hs.example")) orelse return error.ExpectedRoute;
    defer route.deinit(allocator);
    try std.testing.expectEqualStrings("!created-dm:hs.example", route.room_id);
    try std.testing.expectEqualStrings("created", route.resolution);
    try std.testing.expect(route.last_confirmed_at_ms > 0);

    const resolved_room_id = try store.findDirectMessageRoom(allocator, "@local:hs.example", "@target:hs.example");
    defer if (resolved_room_id) |room_id| allocator.free(room_id);
    try std.testing.expectEqualStrings("!created-dm:hs.example", resolved_room_id.?);
}

test "sendEncryptedToDevice does not require the sync loop" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var remote_account = try olm_mod.OlmAccount.init(allocator);
    defer remote_account.deinit(allocator);
    try remote_account.generateOneTimeKeys(allocator, 1);
    const remote_identity_keys = try remote_account.identityKeys(allocator);
    defer allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(allocator);
    defer allocator.free(remote_otk_keys);
    const remote_curve25519 = olm_mod.extractCurve25519Key(remote_identity_keys);
    const remote_one_time_key = olm_mod.extractOneTimeKey(remote_otk_keys);

    var query_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer query_response.deinit(allocator);
    {
        const writer = query_response.writer(allocator);
        try writer.writeAll("{\"device_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"user_id\":\"@cloud-bot:hs.example\",\"device_id\":\"CLOUDDEV\",\"keys\":{\"curve25519:CLOUDDEV\":\"");
        try writer.writeAll(remote_curve25519);
        try writer.writeAll("\",\"ed25519:CLOUDDEV\":\"sign-cloud\"}}}}}");
    }
    state.query_response_body = try query_response.toOwnedSlice(allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer claim_response.deinit(allocator);
    {
        const writer = claim_response.writer(allocator);
        try writer.writeAll("{\"one_time_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"signed_curve25519:AAAA\":{\"key\":\"");
        try writer.writeAll(remote_one_time_key);
        try writer.writeAll("\"}}}}}");
    }
    state.claim_response_body = try claim_response.toOwnedSlice(allocator);

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    try sendEncryptedToDevice(
        allocator,
        &key_manager,
        "@local:hs.example",
        "@cloud-bot:hs.example",
        "CLOUDDEV",
        events_mod.EVENT_A2D,
        "{\"msgtype\":\"context.request\",\"content\":{\"reason\":\"manual\"}}",
    );

    try std.testing.expectEqual(@as(usize, 0), state.sync_request_count);
    try std.testing.expect(state.last_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/sendToDevice/io.unseal.a2d/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"@cloud-bot:hs.example\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"CLOUDDEV\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"manual\"") == null);
}

test "requestConfigForSelectedAgent sends context request without sync" {
    const allocator = std.testing.allocator;
    var state = CaptureState{ .allocator = allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var fixture = try TempStoreFixture.init(allocator);
    defer fixture.deinit();

    var matrix = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example",
        "token",
        "DEVICE",
        captureTransport,
    );
    defer matrix.deinit();

    var remote_account = try olm_mod.OlmAccount.init(allocator);
    defer remote_account.deinit(allocator);
    try remote_account.generateOneTimeKeys(allocator, 1);
    const remote_identity_keys = try remote_account.identityKeys(allocator);
    defer allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(allocator);
    defer allocator.free(remote_otk_keys);
    const remote_curve25519 = olm_mod.extractCurve25519Key(remote_identity_keys);
    const remote_one_time_key = olm_mod.extractOneTimeKey(remote_otk_keys);

    var query_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer query_response.deinit(allocator);
    {
        const writer = query_response.writer(allocator);
        try writer.writeAll("{\"device_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"user_id\":\"@cloud-bot:hs.example\",\"device_id\":\"CLOUDDEV\",\"keys\":{\"curve25519:CLOUDDEV\":\"");
        try writer.writeAll(remote_curve25519);
        try writer.writeAll("\",\"ed25519:CLOUDDEV\":\"sign-cloud\"}}}}}");
    }
    state.query_response_body = try query_response.toOwnedSlice(allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    errdefer claim_response.deinit(allocator);
    {
        const writer = claim_response.writer(allocator);
        try writer.writeAll("{\"one_time_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"signed_curve25519:AAAA\":{\"key\":\"");
        try writer.writeAll(remote_one_time_key);
        try writer.writeAll("\"}}}}}");
    }
    state.claim_response_body = try claim_response.toOwnedSlice(allocator);

    var agents_json: std.ArrayListUnmanaged(u8) = .empty;
    errdefer agents_json.deinit(allocator);
    {
        const writer = agents_json.writer(allocator);
        try writer.writeAll("{\"agents\":[{\"display_name\":\"Cloud Agent\",\"localpart\":\"cloud-bot\",\"server_name\":\"hs.example\"},{\"display_name\":\"Other Agent\",\"localpart\":\"other-bot\",\"server_name\":\"hs.example\"}]}");
    }
    state.agents_response_body = try agents_json.toOwnedSlice(allocator);

    var store = try store_mod.MatrixStore.open(allocator, fixture.db_path);
    defer store.close();

    var key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &store,
        &matrix,
        "DEVICE",
        "hs.example",
    );
    defer key_manager.deinit();
    try key_manager.loadFromStore();

    var api = api_unseal_mod.UnsealApiClient.init(allocator, &matrix);

    try requestConfigForSelectedAgent(
        allocator,
        &api,
        &key_manager,
        "Cloud Agent",
        "initial",
        "@local:hs.example",
    );

    try std.testing.expectEqual(@as(usize, 0), state.sync_request_count);
    try std.testing.expect(state.query_body != null);
    try std.testing.expect(state.claim_body != null);
    try std.testing.expect(state.send_body != null);
    try std.testing.expect(std.mem.indexOf(u8, state.query_body.?, "\"@cloud-bot:hs.example\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.claim_body.?, "\"CLOUDDEV\":\"signed_curve25519\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/sendToDevice/io.unseal.a2d/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"context.request\"") == null);
}

test "buildContextRequestJson includes known lease id when provided" {
    const allocator = std.testing.allocator;

    const json = try buildContextRequestJson(
        allocator,
        "@cloud-bot:hs.example",
        "ctx-req-test",
        "refresh",
        "lease-current",
    );
    defer allocator.free(json);

    try std.testing.expect(std.mem.indexOf(u8, json, "\"msgtype\":\"context.request\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"reason\":\"refresh\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"known_lease_id\":\"lease-current\"") != null);
}

test "txn ids are unique across rapid consecutive sends" {
    const allocator = std.testing.allocator;

    // Regression: timestamp-only txn ids could collide for rapid consecutive sends.
    const first = try nextTxnId(allocator, "ops-room");
    defer allocator.free(first);
    const second = try nextTxnId(allocator, "ops-room");
    defer allocator.free(second);

    try std.testing.expect(!std.mem.eql(u8, first, second));
    try std.testing.expect(std.mem.startsWith(u8, first, "ops-room-"));
    try std.testing.expect(std.mem.startsWith(u8, second, "ops-room-"));
}

const CaptureState = struct {
    allocator: std.mem.Allocator,
    query_body: ?[]u8 = null,
    claim_body: ?[]u8 = null,
    agents_response_body: ?[]u8 = null,
    query_response_body: ?[]u8 = null,
    claim_response_body: ?[]u8 = null,
    backup_version_response_body: ?[]u8 = null,
    last_url: ?[]u8 = null,
    send_body: ?[]u8 = null,
    backup_url: ?[]u8 = null,
    backup_body: ?[]u8 = null,
    last_to_device_url: ?[]u8 = null,
    last_to_device_body: ?[]u8 = null,
    backup_put_count: usize = 0,
    request_sequence: usize = 0,
    room_send_order: usize = 0,
    backup_put_order: usize = 0,
    send_to_device_count: usize = 0,
    members_request_count: usize = 0,
    sync_request_count: usize = 0,

    fn deinit(self: *CaptureState) void {
        if (self.query_body) |value| self.allocator.free(value);
        if (self.claim_body) |value| self.allocator.free(value);
        if (self.agents_response_body) |value| self.allocator.free(value);
        if (self.query_response_body) |value| self.allocator.free(value);
        if (self.claim_response_body) |value| self.allocator.free(value);
        if (self.backup_version_response_body) |value| self.allocator.free(value);
        if (self.last_url) |value| self.allocator.free(value);
        if (self.send_body) |value| self.allocator.free(value);
        if (self.backup_url) |value| self.allocator.free(value);
        if (self.backup_body) |value| self.allocator.free(value);
        if (self.last_to_device_url) |value| self.allocator.free(value);
        if (self.last_to_device_body) |value| self.allocator.free(value);
    }
};

var capture_state: ?*CaptureState = null;

fn captureTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    const state = capture_state orelse return error.MissingCaptureState;

    if (std.mem.indexOf(u8, req.url, "/sync") != null) {
        state.sync_request_count += 1;
        return error.SyncRequestNotAllowed;
    }

    if (std.mem.indexOf(u8, req.url, "/chatbot/v1/agents") != null) {
        const response_body = state.agents_response_body orelse return error.MissingAgentsResponseBody;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, response_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/query") != null) {
        if (state.query_body) |value| allocator.free(value);
        state.query_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        const response_body = state.query_response_body orelse return error.MissingQueryResponseBody;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, response_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/claim") != null) {
        if (state.claim_body) |value| allocator.free(value);
        state.claim_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        const response_body = state.claim_response_body orelse return error.MissingClaimResponseBody;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, response_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/room_keys/version") != null) {
        const response_body = state.backup_version_response_body orelse return error.MissingBackupVersionResponseBody;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, response_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/room_keys/keys/") != null) {
        state.backup_put_count += 1;
        state.request_sequence += 1;
        state.backup_put_order = state.request_sequence;
        if (state.backup_url) |value| allocator.free(value);
        state.backup_url = try allocator.dupe(u8, req.url);
        if (state.backup_body) |value| allocator.free(value);
        state.backup_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/createRoom") != null) {
        if (state.last_url) |value| allocator.free(value);
        state.last_url = try allocator.dupe(u8, req.url);
        if (state.send_body) |value| allocator.free(value);
        state.send_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"room_id\":\"!created-dm:hs.example\"}"),
        };
    }

    if (state.last_url) |value| allocator.free(value);
    state.last_url = try allocator.dupe(u8, req.url);
    if (state.send_body) |value| allocator.free(value);
    state.send_body = if (req.body) |value| try allocator.dupe(u8, value) else null;

    if (std.mem.indexOf(u8, req.url, "/members") != null) {
        state.members_request_count += 1;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"chunk\":[{\"state_key\":\"@local:hs.example\",\"content\":{\"membership\":\"join\"}},{\"state_key\":\"@target:hs.example\",\"content\":{\"membership\":\"join\"}}]}"),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/rooms/") != null) {
        state.request_sequence += 1;
        state.room_send_order = state.request_sequence;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"event_id\":\"$event\"}"),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/sendToDevice/m.room.encrypted/") != null) {
        state.send_to_device_count += 1;
        if (state.last_to_device_url) |value| allocator.free(value);
        state.last_to_device_url = try allocator.dupe(u8, req.url);
        if (state.last_to_device_body) |value| allocator.free(value);
        state.last_to_device_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/sendToDevice/io.unseal.a2d/") != null) {
        state.send_to_device_count += 1;
        if (state.last_to_device_url) |value| allocator.free(value);
        state.last_to_device_url = try allocator.dupe(u8, req.url);
        if (state.last_to_device_body) |value| allocator.free(value);
        state.last_to_device_body = if (req.body) |value| try allocator.dupe(u8, value) else null;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    return error.UnexpectedRequest;
}
