const std = @import("std");

const a2d_ingress_mod = @import("../a2d/ingress.zig");
const a2d_sender_mod = @import("../a2d/sender.zig");
const api_unseal_mod = @import("../matrix/api_unseal.zig");
const config_bridge = @import("../config_bridge.zig");
const config_mod = @import("../../config.zig");
const olm_mod = @import("../crypto/olm.zig");
const client_mod = @import("../matrix/client.zig");
const setup_mod = @import("../setup.zig");
const log = std.log.scoped(.unseal_ingress);

fn runtimeLeaseDir(allocator: std.mem.Allocator, credentials_path: ?[]const u8) ![]u8 {
    if (credentials_path) |path| {
        const dir = std.fs.path.dirname(path) orelse ".";
        return std.fs.path.join(allocator, &.{ dir, "runtime-leases" });
    }

    const cwd = try std.fs.cwd().realpathAlloc(allocator, ".");
    defer allocator.free(cwd);
    return std.fs.path.join(allocator, &.{ cwd, ".nullclaw-unseal-runtime-leases" });
}

fn attachWithIdentity(
    allocator: std.mem.Allocator,
    config: config_mod.Config,
    session: setup_mod.MatrixRuntimeSession,
    live_user_id: ?[]const u8,
) !*IngressRuntime {
    const self = try allocator.create(IngressRuntime);
    errdefer allocator.destroy(self);

    self.* = .{
        .allocator = allocator,
        .config = config,
        .session = session,
        .ingress = undefined,
        .sender = undefined,
    };
    errdefer self.config.deinit();
    errdefer self.session.deinit();

    const unseal_config = self.config.channels.unsealPrimary() orelse return error.MissingUnsealChannel;
    if (!std.mem.eql(u8, unseal_config.approval_mode, "off")) {
        return error.UnsupportedUnsealApprovalMode;
    }
    const local_user_id = live_user_id orelse unseal_config.user_id;
    if (local_user_id.len == 0) return error.MissingUnsealUserId;

    const lease_dir = try runtimeLeaseDir(self.allocator, unseal_config.credentials_path);
    defer self.allocator.free(lease_dir);
    self.ingress = try a2d_ingress_mod.A2DIngress.init(
        self.allocator,
        self.session.client(),
        self.session.keyManager(),
        local_user_id,
        lease_dir,
        self.config.workspace_dir,
    );
    errdefer self.ingress.deinit();

    self.sender = try a2d_sender_mod.A2DSender.init(
        self.allocator,
        self.session.keyManager(),
        local_user_id,
    );
    errdefer self.sender.deinit();

    try self.session.daemon().registerHandler(self.ingress.eventHandler());
    return self;
}

pub const IngressRuntime = struct {
    allocator: std.mem.Allocator,
    config: config_mod.Config,
    session: setup_mod.MatrixRuntimeSession,
    ingress: *a2d_ingress_mod.A2DIngress,
    sender: a2d_sender_mod.A2DSender,

    pub fn sessionPtr(self: *IngressRuntime) *setup_mod.MatrixRuntimeSession {
        return &self.session;
    }

    pub fn configPtr(self: *IngressRuntime) *const config_mod.Config {
        return &self.config;
    }

    pub fn attach(
        allocator: std.mem.Allocator,
        config: config_mod.Config,
        session: setup_mod.MatrixRuntimeSession,
    ) !*IngressRuntime {
        return attachWithIdentity(allocator, config, session, null);
    }

    pub fn initFromLogin(
        allocator: std.mem.Allocator,
        homeserver: []const u8,
        creds_path: []const u8,
        transport: setup_mod.TransportFn,
        access_token: []const u8,
        device_id: []const u8,
        user_id: []const u8,
    ) !*IngressRuntime {
        var config = try config_bridge.buildUnsealConfig(allocator, homeserver, creds_path);
        var session = try setup_mod.startMatrixRuntimeSession(
            allocator,
            transport,
            homeserver,
            access_token,
            device_id,
            user_id,
            creds_path,
        );
        return attachWithIdentity(allocator, config, session, user_id) catch |err| {
            session.deinit();
            config.deinit();
            return err;
        };
    }

    pub fn deinit(self: *IngressRuntime) void {
        self.session.deinit();
        self.ingress.deinit();
        self.sender.deinit();
        self.config.deinit();
        self.allocator.destroy(self);
    }

    pub fn start(self: *IngressRuntime) !void {
        try self.session.startSync();
    }

    pub fn bootstrapCloudAgents(self: *IngressRuntime) !void {
        var api = api_unseal_mod.UnsealApiClient.init(self.allocator, self.session.client());
        const agents_json = api.listAgents() catch |err| {
            log.warn("bootstrapCloudAgents listAgents failed: {s}", .{@errorName(err)});
            return;
        };
        defer self.allocator.free(agents_json);

        const agent_user_ids = api_unseal_mod.listAgentUserIds(self.allocator, agents_json) catch |err| {
            log.warn("bootstrapCloudAgents parse failed: {s}", .{@errorName(err)});
            return;
        };
        defer {
            for (agent_user_ids) |user_id| self.allocator.free(user_id);
            self.allocator.free(agent_user_ids);
        }

        log.info("bootstrapCloudAgents discovered {d} agent(s)", .{agent_user_ids.len});
        for (agent_user_ids) |agent_user_id| {
            log.info("bootstrapCloudAgents requesting context for {s}", .{agent_user_id});
            self.sender.sendContextRequest(agent_user_id, null, "startup-bootstrap") catch |err| {
                log.warn("bootstrapCloudAgents request failed for {s}: {s}", .{ agent_user_id, @errorName(err) });
            };
        }
    }

    pub fn requestContextFromSelectedAgent(self: *IngressRuntime, selector: []const u8, reason: ?[]const u8) !void {
        var api = api_unseal_mod.UnsealApiClient.init(self.allocator, self.session.client());
        try self.sender.requestContextForSelectedAgent(&api, selector, reason);
    }
};

const TestTransportState = struct {
    allocator: std.mem.Allocator,
    last_method: ?[]u8 = null,
    last_url: ?[]u8 = null,
    last_body: ?[]u8 = null,
    agent_working_memory_body: []const u8 = "{\"workingMemory\":\"remember cloud\"}",
    agents_response_body: ?[]u8 = null,
    query_response_body: ?[]u8 = null,
    claim_response_body: ?[]u8 = null,

    fn deinit(self: *TestTransportState) void {
        if (self.last_method) |value| self.allocator.free(value);
        if (self.last_url) |value| self.allocator.free(value);
        if (self.last_body) |value| self.allocator.free(value);
        if (self.agents_response_body) |value| self.allocator.free(value);
        if (self.query_response_body) |value| self.allocator.free(value);
        if (self.claim_response_body) |value| self.allocator.free(value);
    }
};

var test_transport_state: ?*TestTransportState = null;

fn captureRequest(state: *TestTransportState, req: client_mod.HttpRequest) !void {
    if (state.last_method) |value| state.allocator.free(value);
    if (state.last_url) |value| state.allocator.free(value);
    if (state.last_body) |value| state.allocator.free(value);
    state.last_method = try state.allocator.dupe(u8, req.method);
    state.last_url = try state.allocator.dupe(u8, req.url);
    state.last_body = if (req.body) |body| try state.allocator.dupe(u8, body) else null;
}

fn testTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    const state = test_transport_state orelse return error.TestUnexpectedResult;
    try captureRequest(state, req);

    if (std.mem.indexOf(u8, req.url, "/sync") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"next_batch":"s1","to_device":{"events":[
                \\  {"type":"io.unseal.a2d","sender":"@agent:hs.example","sender_device":"AGENTDEV","content":{"v":1,"msgtype":"context.assign","id":"ctx-assign-1","agent_id":"@agent:hs.example","lease_id":"lease-1","ts":123,"attempt":1,"content":{"lease_id":"lease-1","agent":{"id":"@agent:hs.example","apiKey":"sk-live","provider":"custom-provider","model":"gpt-4","baseUrl":"https://api.example.com"},"soul":"runtime soul","expires_at":4102444800000}}},
                \\  {"type":"io.unseal.a2d","sender":"@agent:hs.example","sender_device":"AGENTDEV","content":{"v":1,"msgtype":"task.execute","id":"task-exec-1","agent_id":"@agent:hs.example","lease_id":"lease-1","ts":124,"attempt":1,"content":{"task_id":"task-1","prompt":"hello runtime","d2d_payload":{"room_id":"!room:hs","event_type":"m.room.message","content":{"body":"reply"}}}}}
                \\]},"rooms":{"join":{}},"device_lists":{"changed":[]}}
            ),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/chatbot/v1/agents/") != null and
        std.mem.indexOf(u8, req.url, "/working-memory") != null)
    {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.agent_working_memory_body),
        };
    }

    return .{ .status = 200, .body = try allocator.dupe(u8, "{}") };
}

fn testTransportNoContextAssign(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    const state = test_transport_state orelse return error.TestUnexpectedResult;
    try captureRequest(state, req);

    if (std.mem.indexOf(u8, req.url, "/sync") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"next_batch":"s2","to_device":{"events":[
                \\  {"type":"io.unseal.a2d","sender":"@agent:hs.example","sender_device":"AGENTDEV","content":{"v":1,"msgtype":"task.execute","id":"task-exec-need-provider","agent_id":"@agent:hs.example","lease_id":"lease-missing","ts":222,"attempt":1,"content":{"task_id":"task-missing-provider","prompt":"need provider","d2d_payload":{"room_id":"!room:hs","event_type":"m.room.message","content":{"body":"reply"}}}}}
                \\]},"rooms":{"join":{}},"device_lists":{"changed":[]}}
            ),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/query") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.query_response_body orelse return error.MissingQueryResponseBody),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/claim") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.claim_response_body orelse return error.MissingClaimResponseBody),
        };
    }

    return .{ .status = 200, .body = try allocator.dupe(u8, "{}") };
}

fn testTransportListAgents(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    const state = test_transport_state orelse return error.TestUnexpectedResult;
    try captureRequest(state, req);

    if (std.mem.indexOf(u8, req.url, "/chatbot/v1/agents") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.agents_response_body orelse return error.MissingAgentsResponseBody),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/query") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.query_response_body orelse return error.MissingQueryResponseBody),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/claim") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.claim_response_body orelse return error.MissingClaimResponseBody),
        };
    }

    return .{ .status = 200, .body = try allocator.dupe(u8, "{}") };
}

fn configureEncryptedSenderResponses(state: *TestTransportState) !void {
    const allocator = state.allocator;
    var remote_account = try olm_mod.OlmAccount.init(allocator);
    defer remote_account.deinit(allocator);
    try remote_account.generateOneTimeKeys(allocator, 1);

    const remote_identity_keys = try remote_account.identityKeys(allocator);
    defer allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(allocator);
    defer allocator.free(remote_otk_keys);
    const remote_curve25519 = olm_mod.extractCurve25519Key(remote_identity_keys);
    const remote_one_time_key = olm_mod.extractOneTimeKey(remote_otk_keys);

    state.agents_response_body = try allocator.dupe(
        u8,
        "{\"agents\":[{\"display_name\":\"Cloud Agent\",\"localpart\":\"agent\",\"server_name\":\"hs.example\"}]}",
    );

    var query_response: std.ArrayListUnmanaged(u8) = .empty;
    defer query_response.deinit(allocator);
    {
        const writer = query_response.writer(allocator);
        try writer.writeAll("{\"device_keys\":{\"@agent:hs.example\":{\"AGENTDEV\":{\"user_id\":\"@agent:hs.example\",\"device_id\":\"AGENTDEV\",\"keys\":{\"curve25519:AGENTDEV\":\"");
        try writer.writeAll(remote_curve25519);
        try writer.writeAll("\",\"ed25519:AGENTDEV\":\"sign-agent\"}}}}}");
    }
    state.query_response_body = try query_response.toOwnedSlice(allocator);

    var claim_response: std.ArrayListUnmanaged(u8) = .empty;
    defer claim_response.deinit(allocator);
    {
        const writer = claim_response.writer(allocator);
        try writer.writeAll("{\"one_time_keys\":{\"@agent:hs.example\":{\"AGENTDEV\":{\"signed_curve25519:AAAA\":{\"key\":\"");
        try writer.writeAll(remote_one_time_key);
        try writer.writeAll("\"}}}}}");
    }
    state.claim_response_body = try claim_response.toOwnedSlice(allocator);
}

test "IngressRuntime attaches live Matrix handler and routes task.execute through runtime host" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{ .allocator = allocator };
    test_transport_state = &state;
    defer {
        state.deinit();
        test_transport_state = null;
    }
    try configureEncryptedSenderResponses(&state);

    const config = config_mod.Config{
        .workspace_dir = "/tmp/nullclaw-unseal-runtime",
        .config_path = "/tmp/nullclaw-unseal-runtime/config.json",
        .allocator = allocator,
        .default_provider = "openrouter",
        .default_model = null,
        .default_temperature = 0.7,
        .providers = &.{},
        .channels = .{
            .unseal = &.{
                .{
                    .account_id = "default",
                    .homeserver = "https://hs.example",
                    .device_id = "DEV",
                    .user_id = "@me:hs.example",
                    .credentials_path = "/tmp/nullclaw-unseal-runtime/credentials.json",
                    .approval_mode = "off",
                    .approval_timeout_s = 300,
                    .context_request_timeout_s = 60,
                    .poll_interval_ms = 1000,
                },
            },
        },
    };

    const session = try setup_mod.startMatrixRuntimeSession(
        allocator,
        testTransport,
        "https://hs.example",
        "tok",
        "DEV",
        "@me:hs.example",
        "/tmp/nullclaw-unseal-runtime/credentials.json",
    );

    var runtime = try IngressRuntime.attach(allocator, config, session);
    defer runtime.deinit();

    try runtime.sessionPtr().daemon().syncOnce(allocator);

    try std.testing.expectEqual(@as(usize, 1), runtime.ingress.runtime_host.executor.runtime_manager.runtimes.count());
    try std.testing.expectEqualStrings("remember cloud", runtime.ingress.runtime_host.agent_memory_cache.get("@agent:hs.example").?);
    try std.testing.expectEqualStrings("PUT", state.last_method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/sendToDevice/io.unseal.a2d/") != null);
}

test "IngressRuntime uses the live Matrix client for context requests" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{ .allocator = allocator };
    test_transport_state = &state;
    defer {
        state.deinit();
        test_transport_state = null;
    }
    try configureEncryptedSenderResponses(&state);

    const config = config_mod.Config{
        .workspace_dir = "/tmp/nullclaw-unseal-runtime",
        .config_path = "/tmp/nullclaw-unseal-runtime/config.json",
        .allocator = allocator,
        .default_provider = "openrouter",
        .default_model = null,
        .default_temperature = 0.7,
        .providers = &.{},
        .channels = .{
            .unseal = &.{
                .{
                    .account_id = "default",
                    .homeserver = "https://hs.example",
                    .device_id = "DEV",
                    .user_id = "@me:hs.example",
                    .credentials_path = "/tmp/nullclaw-unseal-runtime/credentials.json",
                    .approval_mode = "off",
                    .approval_timeout_s = 300,
                    .context_request_timeout_s = 60,
                    .poll_interval_ms = 1000,
                },
            },
        },
    };

    const session = try setup_mod.startMatrixRuntimeSession(
        allocator,
        testTransportNoContextAssign,
        "https://hs.example",
        "tok",
        "DEV",
        "@me:hs.example",
        "/tmp/nullclaw-unseal-runtime/credentials.json",
    );

    var runtime = try IngressRuntime.attach(allocator, config, session);
    defer runtime.deinit();

    try runtime.sessionPtr().daemon().syncOnce(allocator);

    try std.testing.expectEqualStrings("PUT", state.last_method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/sendToDevice/io.unseal.a2d/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_body.?, "@agent:hs.example") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_body.?, "\"AGENTDEV\"") != null);
}

test "IngressRuntime.initFromLogin uses live identity for protocol sender and runtime host" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{ .allocator = allocator };
    test_transport_state = &state;
    defer {
        state.deinit();
        test_transport_state = null;
    }
    try configureEncryptedSenderResponses(&state);

    var runtime = try IngressRuntime.initFromLogin(
        allocator,
        "https://hs.example",
        "/tmp/nullclaw-unseal-runtime/credentials.json",
        testTransport,
        "tok",
        "DEV",
        "@me:hs.example",
    );
    defer runtime.deinit();

    try std.testing.expectEqualStrings("@me:hs.example", runtime.sender.local_user_id);

    try runtime.sessionPtr().daemon().syncOnce(allocator);

    try std.testing.expectEqualStrings("PUT", state.last_method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/sendToDevice/io.unseal.a2d/") != null);
}

test "IngressRuntime.requestContextFromSelectedAgent uses protocol sender path" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{ .allocator = allocator };
    test_transport_state = &state;
    defer {
        state.deinit();
        test_transport_state = null;
    }
    try configureEncryptedSenderResponses(&state);

    const config = config_mod.Config{
        .workspace_dir = "/tmp/nullclaw-unseal-runtime",
        .config_path = "/tmp/nullclaw-unseal-runtime/config.json",
        .allocator = allocator,
        .default_provider = "openrouter",
        .default_model = null,
        .default_temperature = 0.7,
        .providers = &.{},
        .channels = .{
            .unseal = &.{
                .{
                    .account_id = "default",
                    .homeserver = "https://hs.example",
                    .device_id = "DEV",
                    .user_id = "@me:hs.example",
                    .credentials_path = "/tmp/nullclaw-unseal-runtime/credentials.json",
                    .approval_mode = "off",
                    .approval_timeout_s = 300,
                    .context_request_timeout_s = 60,
                    .poll_interval_ms = 1000,
                },
            },
        },
    };

    const session = try setup_mod.startMatrixRuntimeSession(
        allocator,
        testTransportListAgents,
        "https://hs.example",
        "tok",
        "DEV",
        "@me:hs.example",
        "/tmp/nullclaw-unseal-runtime/credentials.json",
    );

    var runtime = try IngressRuntime.attach(allocator, config, session);
    defer runtime.deinit();

    try runtime.requestContextFromSelectedAgent("Cloud Agent", "manual");

    try std.testing.expectEqualStrings("PUT", state.last_method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/sendToDevice/io.unseal.a2d/") != null);
}

test "IngressRuntime.bootstrapCloudAgents uses protocol sender path" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{ .allocator = allocator };
    test_transport_state = &state;
    defer {
        state.deinit();
        test_transport_state = null;
    }
    try configureEncryptedSenderResponses(&state);

    const config = config_mod.Config{
        .workspace_dir = "/tmp/nullclaw-unseal-runtime",
        .config_path = "/tmp/nullclaw-unseal-runtime/config.json",
        .allocator = allocator,
        .default_provider = "openrouter",
        .default_model = null,
        .default_temperature = 0.7,
        .providers = &.{},
        .channels = .{
            .unseal = &.{
                .{
                    .account_id = "default",
                    .homeserver = "https://hs.example",
                    .device_id = "DEV",
                    .user_id = "@me:hs.example",
                    .credentials_path = "/tmp/nullclaw-unseal-runtime/credentials.json",
                    .approval_mode = "off",
                    .approval_timeout_s = 300,
                    .context_request_timeout_s = 60,
                    .poll_interval_ms = 1000,
                },
            },
        },
    };

    const session = try setup_mod.startMatrixRuntimeSession(
        allocator,
        testTransportListAgents,
        "https://hs.example",
        "tok",
        "DEV",
        "@me:hs.example",
        "/tmp/nullclaw-unseal-runtime/credentials.json",
    );

    var runtime = try IngressRuntime.attach(allocator, config, session);
    defer runtime.deinit();

    try runtime.bootstrapCloudAgents();

    try std.testing.expectEqualStrings("PUT", state.last_method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/sendToDevice/io.unseal.a2d/") != null);
}

test "IngressRuntime.attach releases owned config and session when unseal channel is missing" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    const arena_ptr = try allocator.create(std.heap.ArenaAllocator);
    arena_ptr.* = std.heap.ArenaAllocator.init(allocator);
    const arena = arena_ptr.allocator();

    const config = config_mod.Config{
        .workspace_dir = try arena.dupe(u8, tmp_path),
        .config_path = try std.fs.path.join(arena, &.{ tmp_path, "config.json" }),
        .allocator = arena,
        .arena = arena_ptr,
        .channels = .{ .unseal = &.{} },
    };

    const session = try setup_mod.startMatrixRuntimeSession(
        allocator,
        testTransport,
        "https://hs.example",
        "tok",
        "DEV",
        "@me:hs.example",
        creds_path,
    );

    try std.testing.expectError(error.MissingUnsealChannel, IngressRuntime.attach(allocator, config, session));
}

test "IngressRuntime.attach rejects non-off approval mode for three-layer runtime" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    const arena_ptr = try allocator.create(std.heap.ArenaAllocator);
    arena_ptr.* = std.heap.ArenaAllocator.init(allocator);
    const arena = arena_ptr.allocator();

    const unseal_entry = config_mod.UnsealConfig{
        .account_id = try arena.dupe(u8, "default"),
        .homeserver = try arena.dupe(u8, "https://hs.example"),
        .device_id = try arena.dupe(u8, "DEV"),
        .user_id = try arena.dupe(u8, "@me:hs.example"),
        .credentials_path = try arena.dupe(u8, creds_path),
        .approval_mode = try arena.dupe(u8, "first_task"),
    };
    const unseal_slice = try arena.dupe(config_mod.UnsealConfig, &.{unseal_entry});

    const config = config_mod.Config{
        .workspace_dir = try arena.dupe(u8, tmp_path),
        .config_path = try std.fs.path.join(arena, &.{ tmp_path, "config.json" }),
        .allocator = arena,
        .arena = arena_ptr,
        .channels = .{ .unseal = unseal_slice },
    };

    const session = try setup_mod.startMatrixRuntimeSession(
        allocator,
        testTransport,
        "https://hs.example",
        "tok",
        "DEV",
        "@me:hs.example",
        creds_path,
    );

    try std.testing.expectError(error.UnsupportedUnsealApprovalMode, IngressRuntime.attach(allocator, config, session));
}

test "IngressRuntime.attach releases owned config and session when handler registration fails" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    const arena_ptr = try allocator.create(std.heap.ArenaAllocator);
    arena_ptr.* = std.heap.ArenaAllocator.init(allocator);
    const arena = arena_ptr.allocator();

    const unseal_entry = config_mod.UnsealConfig{
        .account_id = try arena.dupe(u8, "default"),
        .homeserver = try arena.dupe(u8, "https://hs.example"),
        .device_id = try arena.dupe(u8, "DEV"),
        .user_id = try arena.dupe(u8, "@me:hs.example"),
        .credentials_path = try arena.dupe(u8, creds_path),
        .approval_mode = try arena.dupe(u8, "off"),
    };
    const unseal_slice = try arena.dupe(config_mod.UnsealConfig, &.{unseal_entry});

    const config = config_mod.Config{
        .workspace_dir = try arena.dupe(u8, tmp_path),
        .config_path = try std.fs.path.join(arena, &.{ tmp_path, "config.json" }),
        .allocator = arena,
        .arena = arena_ptr,
        .channels = .{ .unseal = unseal_slice },
    };

    var session = try setup_mod.startMatrixRuntimeSession(
        allocator,
        testTransport,
        "https://hs.example",
        "tok",
        "DEV",
        "@me:hs.example",
        creds_path,
    );

    var failing_allocator_state = std.testing.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    session.daemon().allocator = failing_allocator_state.allocator();

    try std.testing.expectError(error.OutOfMemory, IngressRuntime.attach(allocator, config, session));
}
