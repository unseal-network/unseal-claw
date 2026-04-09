const std = @import("std");

const api_unseal_mod = @import("../matrix/api_unseal.zig");
const client_mod = @import("../matrix/client.zig");
const events_mod = @import("../matrix/events.zig");
const key_manager_mod = @import("../crypto/key_manager.zig");
const olm_mod = @import("../crypto/olm.zig");
const reply_mod = @import("reply.zig");
const store_mod = @import("../matrix/store.zig");

pub const A2DSender = struct {
    allocator: std.mem.Allocator,
    key_manager: *key_manager_mod.KeyManager,
    local_user_id: []u8,
    txn_counter: u64 = 0,

    pub fn init(
        allocator: std.mem.Allocator,
        key_manager: *key_manager_mod.KeyManager,
        local_user_id: []const u8,
    ) !A2DSender {
        return .{
            .allocator = allocator,
            .key_manager = key_manager,
            .local_user_id = try allocator.dupe(u8, local_user_id),
            .txn_counter = 0,
        };
    }

    pub fn deinit(self: *A2DSender) void {
        self.allocator.free(self.local_user_id);
        self.* = undefined;
    }

    fn nextTxnId(self: *A2DSender, prefix: []const u8) ![]u8 {
        self.txn_counter += 1;
        return std.fmt.allocPrint(self.allocator, "{s}-{d}-{d}", .{
            prefix,
            std.time.nanoTimestamp(),
            self.txn_counter,
        });
    }

    pub fn sendContextRequest(
        self: *A2DSender,
        target_user_id: []const u8,
        target_device_id: ?[]const u8,
        reason: ?[]const u8,
    ) !void {
        const txn_id = try self.nextTxnId("ctx-req");
        defer self.allocator.free(txn_id);

        const content_json = try reply_mod.serializeContextRequest(self.allocator, .{
            .meta = .{
                .id = txn_id,
                .agent_id = target_user_id,
                .lease_id = null,
                .reply_to = null,
                .causation_id = null,
                .ts = std.time.milliTimestamp(),
                .attempt = 1,
                .deadline_ms = null,
            },
            .reason = reason,
            .known_lease_id = null,
            .want_memory_sync = null,
            .want_skill_index = null,
        });
        defer self.allocator.free(content_json);

        try self.key_manager.sendEncryptedToUserDevices(
            self.allocator,
            self.local_user_id,
            target_user_id,
            target_device_id,
            events_mod.EVENT_A2D,
            content_json,
            txn_id,
        );
    }

    pub fn requestContextForSelectedAgent(
        self: *A2DSender,
        api: *api_unseal_mod.UnsealApiClient,
        selector: []const u8,
        reason: ?[]const u8,
    ) !void {
        const agents_json = try api.listAgents();
        defer api.allocator.free(agents_json);

        const target_user_id = try api_unseal_mod.selectAgentUserId(self.allocator, agents_json, selector);
        defer self.allocator.free(target_user_id);

        try self.sendContextRequest(target_user_id, null, reason);
    }
};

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

const CaptureState = struct {
    allocator: std.mem.Allocator,
    agents_response_body: ?[]u8 = null,
    query_response_body: ?[]u8 = null,
    claim_response_body: ?[]u8 = null,
    last_url: ?[]u8 = null,
    send_body: ?[]u8 = null,
    sync_request_count: usize = 0,

    fn deinit(self: *CaptureState) void {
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
        const response_body = state.query_response_body orelse return error.MissingQueryResponseBody;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, response_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/claim") != null) {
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

    if (std.mem.indexOf(u8, req.url, "/sendToDevice/m.room.encrypted/") != null or
        std.mem.indexOf(u8, req.url, "/sendToDevice/io.unseal.a2d/") != null)
    {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    return error.UnexpectedRequest;
}

test "A2DSender requests selected agent context without sync" {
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
    defer query_response.deinit(allocator);
    {
        const writer = query_response.writer(allocator);
        try writer.writeAll("{\"device_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"user_id\":\"@cloud-bot:hs.example\",\"device_id\":\"CLOUDDEV\",\"keys\":{\"curve25519:CLOUDDEV\":\"");
        try writer.writeAll(remote_curve25519);
        try writer.writeAll("\",\"ed25519:CLOUDDEV\":\"sign-cloud\"}}}}}");
    }
    state.query_response_body = try query_response.toOwnedSlice(allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    defer claim_response.deinit(allocator);
    {
        const writer = claim_response.writer(allocator);
        try writer.writeAll("{\"one_time_keys\":{\"@cloud-bot:hs.example\":{\"CLOUDDEV\":{\"signed_curve25519:AAAA\":{\"key\":\"");
        try writer.writeAll(remote_one_time_key);
        try writer.writeAll("\"}}}}}");
    }
    state.claim_response_body = try claim_response.toOwnedSlice(allocator);

    state.agents_response_body = try allocator.dupe(
        u8,
        "{\"agents\":[{\"display_name\":\"Cloud Agent\",\"localpart\":\"cloud-bot\",\"server_name\":\"hs.example\"}]}",
    );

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

    var sender = try A2DSender.init(allocator, &key_manager, "@local:hs.example");
    defer sender.deinit();

    var api = api_unseal_mod.UnsealApiClient.init(allocator, &matrix);
    try sender.requestContextForSelectedAgent(&api, "Cloud Agent", "manual");

    try std.testing.expectEqual(@as(usize, 0), state.sync_request_count);
    try std.testing.expect(state.last_url != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/sendToDevice/io.unseal.a2d/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"@cloud-bot:hs.example\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.send_body.?, "\"context.request\"") == null);
}
