const std = @import("std");

const api_unseal_mod = @import("../matrix/api_unseal.zig");
const client_mod = @import("../matrix/client.zig");
const events_mod = @import("../matrix/events.zig");
const key_manager_mod = @import("../crypto/key_manager.zig");
const olm_mod = @import("../crypto/olm.zig");
const store_mod = @import("../matrix/store.zig");
const a2d_mod = @import("../protocol/a2d.zig");

var next_txn_nonce: u64 = 0;

const TempStoreFixture = struct {
    allocator: std.mem.Allocator,
    tmp: std.testing.TmpDir,
    root: []u8,
    db_path: []u8,

    fn init(allocator: std.mem.Allocator) !TempStoreFixture {
        var tmp = std.testing.tmpDir(.{});
        errdefer tmp.cleanup();

        const root = try tmp.dir.realpathAlloc(allocator, ".");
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
    return std.fmt.allocPrint(allocator, "{s}-{d}-{d}", .{ prefix, std.time.nanoTimestamp(), nonce });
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
    reason: ?[]const u8,
) !void {
    const content_json = try a2d_mod.serializeContextRequest(allocator, reason);
    defer allocator.free(content_json);

    const txn_id = try nextTxnId(allocator, "ctx-req");
    defer allocator.free(txn_id);

    try key_manager.sendEncryptedToUserDevices(
        allocator,
        sender_user_id,
        target_user_id,
        null,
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
    const agents_json = try client.listAgents();
    const client_allocator = client.allocator;
    defer client_allocator.free(agents_json);

    const target_user_id = try api_unseal_mod.selectAgentUserId(allocator, agents_json, selector);
    defer allocator.free(target_user_id);

    try sendContextRequest(allocator, key_manager, sender_user_id, target_user_id, reason);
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
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/sendToDevice/m.room.encrypted/") != null);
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
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/sendToDevice/m.room.encrypted/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"context.request\"") == null);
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
    last_url: ?[]u8 = null,
    send_body: ?[]u8 = null,
    sync_request_count: usize = 0,

    fn deinit(self: *CaptureState) void {
        if (self.query_body) |value| self.allocator.free(value);
        if (self.claim_body) |value| self.allocator.free(value);
        if (self.agents_response_body) |value| self.allocator.free(value);
        if (self.query_response_body) |value| self.allocator.free(value);
        if (self.claim_response_body) |value| self.allocator.free(value);
        if (self.last_url) |value| self.allocator.free(value);
        if (self.send_body) |value| self.allocator.free(value);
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

    if (state.last_url) |value| allocator.free(value);
    state.last_url = try allocator.dupe(u8, req.url);
    if (state.send_body) |value| allocator.free(value);
    state.send_body = if (req.body) |value| try allocator.dupe(u8, value) else null;

    if (std.mem.indexOf(u8, req.url, "/rooms/") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"event_id\":\"$event\"}"),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/sendToDevice/m.room.encrypted/") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    return error.UnexpectedRequest;
}
