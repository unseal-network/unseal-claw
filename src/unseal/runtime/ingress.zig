const std = @import("std");

const api_unseal_mod = @import("../matrix/api_unseal.zig");
const channel_mod = @import("../channel.zig");
const config_bridge = @import("../config_bridge.zig");
const config_mod = @import("../../config.zig");
const client_mod = @import("../matrix/client.zig");
const setup_mod = @import("../setup.zig");
const log = std.log.scoped(.unseal_ingress);

fn applyLiveMatrixIdentity(
    channel: *channel_mod.UnsealChannel,
    device_id: []const u8,
    user_id: []const u8,
) void {
    // Compatibility: config_bridge intentionally leaves runtime identity blank,
    // so the production ingress path must overlay the live Matrix identity that
    // first-task approval and local reply routing already depend on.
    channel.device_id = device_id;
    channel.user_id = user_id;
}

pub const IngressRuntime = struct {
    allocator: std.mem.Allocator,
    config: config_mod.Config,
    session: setup_mod.MatrixRuntimeSession,
    channel: channel_mod.UnsealChannel,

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
        const self = try allocator.create(IngressRuntime);
        errdefer allocator.destroy(self);

        self.* = .{
            .allocator = allocator,
            .config = config,
            .session = session,
            .channel = undefined,
        };
        errdefer self.config.deinit();
        errdefer self.session.deinit();

        const unseal_config = self.config.channels.unsealPrimary() orelse return error.MissingUnsealChannel;
        self.channel = channel_mod.UnsealChannel.initFromConfig(allocator, unseal_config);
        errdefer self.channel.deinit();

        self.channel.setMatrixClient(self.session.client());
        self.channel.key_manager = self.session.keyManager();
        try self.session.daemon().registerHandler(self.channel.eventHandler());
        return self;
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
        var runtime = attach(allocator, config, session) catch |err| {
            session.deinit();
            config.deinit();
            return err;
        };
        applyLiveMatrixIdentity(&runtime.channel, device_id, user_id);
        return runtime;
    }

    pub fn deinit(self: *IngressRuntime) void {
        self.channel.matrix_client = null;
        self.channel.key_manager = null;
        self.channel.daemon = null;
        self.channel.store = null;
        self.session.deinit();
        self.channel.deinit();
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
            self.channel.sendContextRequest(agent_user_id, "startup-bootstrap") catch |err| {
                log.warn("bootstrapCloudAgents request failed for {s}: {s}", .{ agent_user_id, @errorName(err) });
            };
        }
    }

    pub fn requestContextFromSelectedAgent(self: *IngressRuntime, selector: []const u8, reason: ?[]const u8) !void {
        var api = api_unseal_mod.UnsealApiClient.init(self.allocator, self.session.client());
        try self.channel.requestContextFromSelectedAgent(&api, selector, reason);
    }
};

const TestTransportState = struct {
    allocator: std.mem.Allocator,
    last_method: ?[]u8 = null,
    last_url: ?[]u8 = null,
    last_body: ?[]u8 = null,
    agent_working_memory_body: []const u8 = "{\"workingMemory\":\"remember cloud\"}",

    fn deinit(self: *TestTransportState) void {
        if (self.last_method) |value| self.allocator.free(value);
        if (self.last_url) |value| self.allocator.free(value);
        if (self.last_body) |value| self.allocator.free(value);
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
                \\  {"type":"io.unseal.a2d","sender":"@agent:hs.example","sender_device":"AGENTDEV","content":{"msgtype":"context.assign","content":{"agent":{"id":"@agent:hs.example","apiKey":"sk-live","provider":"custom-provider","model":"gpt-4","baseUrl":"https://api.example.com"},"soul":"runtime soul","expires_at":4102444800000}}},
                \\  {"type":"io.unseal.a2d","sender":"@agent:hs.example","sender_device":"AGENTDEV","content":{"msgtype":"task.execute","content":{"taskId":"task-1","prompt":"hello runtime"}}}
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
                \\  {"type":"io.unseal.a2d","sender":"@agent:hs.example","sender_device":"AGENTDEV","content":{"msgtype":"task.execute","content":{"prompt":"need provider"}}}
                \\]},"rooms":{"join":{}},"device_lists":{"changed":[]}}
            ),
        };
    }

    return .{ .status = 200, .body = try allocator.dupe(u8, "{}") };
}

test "IngressRuntime attaches live Matrix handler and routes task.execute through runtime host" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{ .allocator = allocator };
    test_transport_state = &state;
    defer {
        state.deinit();
        test_transport_state = null;
    }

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

    try std.testing.expect(runtime.channel.runtime_host != null);
    try std.testing.expectEqual(@as(usize, 1), runtime.channel.runtime_host.?.executor.runtime_manager.runtimes.count());
    try std.testing.expectEqualStrings("remember cloud", runtime.channel.runtime_host.?.agent_memory_cache.get("@agent:hs.example").?);
    try std.testing.expectEqualStrings("GET", state.last_method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/chatbot/v1/agents/%40agent%3Ahs.example/working-memory") != null);
}

test "IngressRuntime uses the live Matrix client for context requests" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{ .allocator = allocator };
    test_transport_state = &state;
    defer {
        state.deinit();
        test_transport_state = null;
    }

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

test "IngressRuntime.initFromLogin overlays live identity for first-task approval compatibility" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{ .allocator = allocator };
    test_transport_state = &state;
    defer {
        state.deinit();
        test_transport_state = null;
    }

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

    try std.testing.expectEqualStrings("DEV", runtime.channel.device_id);
    try std.testing.expectEqualStrings("@me:hs.example", runtime.channel.user_id);
    try std.testing.expectEqualStrings("first_task", runtime.channel.approval_mode);

    try runtime.sessionPtr().daemon().syncOnce(allocator);

    try std.testing.expectEqualStrings("PUT", state.last_method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.last_url.?, "/sendToDevice/io.unseal.d2d/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_body.?, "@me:hs.example") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.last_body.?, "\"request_id\"") != null);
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
