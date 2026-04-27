const std = @import("std");
const std_compat = @import("compat");
const builtin = @import("builtin");

const api_unseal_mod = @import("../matrix/api_unseal.zig");
const channel_mod = @import("../channel.zig");
const config_bridge = @import("../config_bridge.zig");
const config_mod = @import("../../config.zig");
const client_mod = @import("../matrix/client.zig");
const platform = @import("../../platform.zig");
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

fn clearBorrowedSessionBindings(channel: *channel_mod.UnsealChannel) void {
    channel.matrix_client = null;
    channel.key_manager = null;
    channel.daemon = null;
    channel.store = null;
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
        errdefer {
            clearBorrowedSessionBindings(&self.channel);
            self.channel.deinit();
        }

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
        clearBorrowedSessionBindings(&self.channel);
        self.session.deinit();
        self.channel.deinit();
        self.config.deinit();
        self.allocator.destroy(self);
    }

    pub fn start(self: *IngressRuntime) !void {
        self.session.startSync() catch |err| switch (err) {
            error.SyncLoopAlreadyRunning => return,
            else => return err,
        };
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

    pub fn recoverCloudAgents(self: *IngressRuntime) !void {
        var api = api_unseal_mod.UnsealApiClient.init(self.allocator, self.session.client());
        const agents_json = api.listAgents() catch |err| {
            log.warn("recoverCloudAgents listAgents failed: {s}", .{@errorName(err)});
            return;
        };
        defer self.allocator.free(agents_json);

        const agent_user_ids = api_unseal_mod.listAgentUserIds(self.allocator, agents_json) catch |err| {
            log.warn("recoverCloudAgents parse failed: {s}", .{@errorName(err)});
            return;
        };
        defer {
            for (agent_user_ids) |user_id| self.allocator.free(user_id);
            self.allocator.free(agent_user_ids);
        }

        log.info("recoverCloudAgents discovered {d} agent(s)", .{agent_user_ids.len});
        for (agent_user_ids) |agent_user_id| {
            log.info("recoverCloudAgents requesting context for {s}", .{agent_user_id});
            self.channel.sendContextRequest(agent_user_id, "recovery") catch |err| {
                log.warn("recoverCloudAgents request failed for {s}: {s}", .{ agent_user_id, @errorName(err) });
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
    methods: std.ArrayListUnmanaged([]u8) = .empty,
    urls: std.ArrayListUnmanaged([]u8) = .empty,
    bodies: std.ArrayListUnmanaged(?[]u8) = .empty,

    fn deinit(self: *TestTransportState) void {
        if (self.last_method) |value| self.allocator.free(value);
        if (self.last_url) |value| self.allocator.free(value);
        if (self.last_body) |value| self.allocator.free(value);
        for (self.methods.items) |value| self.allocator.free(value);
        self.methods.deinit(self.allocator);
        for (self.urls.items) |value| self.allocator.free(value);
        self.urls.deinit(self.allocator);
        for (self.bodies.items) |maybe_value| if (maybe_value) |value| self.allocator.free(value);
        self.bodies.deinit(self.allocator);
    }

    fn sawRequest(self: *const TestTransportState, method: []const u8, url_substring: []const u8) bool {
        for (self.methods.items, self.urls.items) |recorded_method, recorded_url| {
            if (std.mem.eql(u8, recorded_method, method) and std.mem.indexOf(u8, recorded_url, url_substring) != null) return true;
        }
        return false;
    }

    fn sawRequestBodySubstring(self: *const TestTransportState, url_substring: []const u8, needle: []const u8) bool {
        for (self.urls.items, self.bodies.items) |recorded_url, recorded_body| {
            if (std.mem.indexOf(u8, recorded_url, url_substring) == null) continue;
            const body = recorded_body orelse continue;
            if (std.mem.indexOf(u8, body, needle) != null) return true;
        }
        return false;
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
    try state.methods.append(state.allocator, try state.allocator.dupe(u8, req.method));
    try state.urls.append(state.allocator, try state.allocator.dupe(u8, req.url));
    try state.bodies.append(state.allocator, if (req.body) |body| try state.allocator.dupe(u8, body) else null);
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

    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/keys/query") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(
                u8,
                "{\"device_keys\":{\"@agent:hs.example\":{\"AGENTDEV\":{\"user_id\":\"@agent:hs.example\",\"device_id\":\"AGENTDEV\",\"keys\":{\"curve25519:AGENTDEV\":\"curve-agent\",\"ed25519:AGENTDEV\":\"sign-agent\"}}}}}",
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

    if (std.mem.indexOf(u8, req.url, "/chatbot/v1/agents") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\[{"id":1,"bot_name":"cloud-bot","localpart":"agent","server_name":"hs.example","display_name":"Cloud Agent"}]
            ),
        };
    }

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

    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/keys/query") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(
                u8,
                "{\"device_keys\":{\"@agent:hs.example\":{\"AGENTDEV\":{\"user_id\":\"@agent:hs.example\",\"device_id\":\"AGENTDEV\",\"keys\":{\"curve25519:AGENTDEV\":\"curve-agent\",\"ed25519:AGENTDEV\":\"sign-agent\"}}}}}",
            ),
        };
    }

    return .{ .status = 200, .body = try allocator.dupe(u8, "{}") };
}

fn seedAgentDeviceKey(session: *setup_mod.MatrixRuntimeSession) !void {
    try session.store().saveDeviceKey(
        "@agent:hs.example",
        "AGENTDEV",
        "curve-agent",
        "sign-agent",
        "{\"user_id\":\"@agent:hs.example\",\"device_id\":\"AGENTDEV\",\"keys\":{\"curve25519:AGENTDEV\":\"curve-agent\",\"ed25519:AGENTDEV\":\"sign-agent\"}}",
        false,
    );
}

fn makeIngressCredentialsPath(allocator: std.mem.Allocator, tmp: *std.testing.TmpDir) ![]u8 {
    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const runtime_dir = try std.fs.path.join(allocator, &.{ tmp_path, "runtime" });
    defer allocator.free(runtime_dir);
    try std_compat.fs.cwd().makePath(runtime_dir);

    const creds_path = try std.fs.path.join(allocator, &.{ runtime_dir, "credentials.json" });
    errdefer allocator.free(creds_path);
    try std_compat.fs.cwd().writeFile(.{
        .sub_path = creds_path,
        .data = "{\"homeserver\":\"https://hs.example\",\"access_token\":\"tok\",\"device_id\":\"DEV\",\"user_id\":\"@me:hs.example\"}",
    });
    return creds_path;
}

test "IngressRuntime attaches live Matrix handler and routes task.execute through runtime host" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const creds_path = try makeIngressCredentialsPath(allocator, &tmp);
    defer allocator.free(creds_path);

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
                    .credentials_path = creds_path,
                    .approval_mode = "off",
                    .approval_timeout_s = 300,
                    .context_request_timeout_s = 60,
                    .poll_interval_ms = 1000,
                },
            },
        },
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

    try seedAgentDeviceKey(&session);
    var runtime = try IngressRuntime.attach(allocator, config, session);
    defer runtime.deinit();
    runtime.channel.key_manager = null;

    try runtime.sessionPtr().daemon().syncOnce(allocator);

    try std.testing.expect(runtime.channel.runtime_host != null);
    try std.testing.expectEqual(@as(usize, 1), runtime.channel.runtime_host.?.executor.runtime_manager.runtimes.count());
    try std.testing.expectEqualStrings("remember cloud", runtime.channel.runtime_host.?.agent_memory_cache.get("@agent:hs.example").?);
    try std.testing.expect(state.sawRequest("PUT", "/sendToDevice/io.unseal.a2d/"));
    try std.testing.expect(state.sawRequestBodySubstring("/sendToDevice/io.unseal.a2d/", "@agent:hs.example"));
    try std.testing.expect(state.sawRequestBodySubstring("/sendToDevice/io.unseal.a2d/", "\"AGENTDEV\""));
}

test "IngressRuntime uses the live Matrix client for context requests" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const creds_path = try makeIngressCredentialsPath(allocator, &tmp);
    defer allocator.free(creds_path);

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
                    .credentials_path = creds_path,
                    .approval_mode = "off",
                    .approval_timeout_s = 300,
                    .context_request_timeout_s = 60,
                    .poll_interval_ms = 1000,
                },
            },
        },
    };

    var session = try setup_mod.startMatrixRuntimeSession(
        allocator,
        testTransportNoContextAssign,
        "https://hs.example",
        "tok",
        "DEV",
        "@me:hs.example",
        creds_path,
    );

    try seedAgentDeviceKey(&session);
    var runtime = try IngressRuntime.attach(allocator, config, session);
    defer runtime.deinit();
    runtime.channel.key_manager = null;

    try runtime.sessionPtr().daemon().syncOnce(allocator);

    try std.testing.expect(state.sawRequest("PUT", "/sendToDevice/io.unseal.a2d/"));
    try std.testing.expect(state.sawRequestBodySubstring("/sendToDevice/io.unseal.a2d/", "@agent:hs.example"));
    try std.testing.expect(state.sawRequestBodySubstring("/sendToDevice/io.unseal.a2d/", "\"AGENTDEV\""));
}

test "IngressRuntime recovery path sends recovery context request" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const creds_path = try makeIngressCredentialsPath(allocator, &tmp);
    defer allocator.free(creds_path);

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
                    .credentials_path = creds_path,
                    .approval_mode = "off",
                    .approval_timeout_s = 300,
                    .context_request_timeout_s = 60,
                    .poll_interval_ms = 1000,
                },
            },
        },
    };

    var session = try setup_mod.startMatrixRuntimeSession(
        allocator,
        testTransportNoContextAssign,
        "https://hs.example",
        "tok",
        "DEV",
        "@me:hs.example",
        creds_path,
    );

    try seedAgentDeviceKey(&session);
    var runtime = try IngressRuntime.attach(allocator, config, session);
    defer runtime.deinit();
    runtime.channel.key_manager = null;

    try runtime.recoverCloudAgents();

    try std.testing.expect(state.sawRequest("PUT", "/sendToDevice/io.unseal.a2d/"));
    try std.testing.expect(state.sawRequestBodySubstring("/sendToDevice/io.unseal.a2d/", "\"msgtype\":\"context.request\""));
    try std.testing.expect(state.sawRequestBodySubstring("/sendToDevice/io.unseal.a2d/", "\"reason\":\"recovery\""));
}

test "IngressRuntime.initFromLogin overlays live identity for first-task approval compatibility" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const creds_path = try makeIngressCredentialsPath(allocator, &tmp);
    defer allocator.free(creds_path);

    var state = TestTransportState{ .allocator = allocator };
    test_transport_state = &state;
    defer {
        state.deinit();
        test_transport_state = null;
    }

    var runtime = try IngressRuntime.initFromLogin(
        allocator,
        "https://hs.example",
        creds_path,
        testTransport,
        "tok",
        "DEV",
        "@me:hs.example",
    );
    defer runtime.deinit();

    try std.testing.expectEqualStrings("DEV", runtime.channel.device_id);
    try std.testing.expectEqualStrings("@me:hs.example", runtime.channel.user_id);
    try std.testing.expectEqualStrings("off", runtime.channel.approval_mode);
    runtime.channel.approval_mode = "first_task";

    try runtime.sessionPtr().daemon().syncOnce(allocator);

    try std.testing.expect(state.sawRequest("PUT", "/sendToDevice/io.unseal.d2d/"));
    try std.testing.expect(state.sawRequestBodySubstring("/sendToDevice/io.unseal.d2d/", "@me:hs.example"));
    try std.testing.expect(state.sawRequestBodySubstring("/sendToDevice/io.unseal.d2d/", "\"request_id\""));
}

test "IngressRuntime.start reuses a live sync owner lock instead of failing" {
    if (comptime builtin.os.tag == .windows) return error.SkipZigTest;

    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const creds_path = try makeIngressCredentialsPath(allocator, &tmp);
    defer allocator.free(creds_path);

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
                    .credentials_path = creds_path,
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
        creds_path,
    );

    var owner = std.process.Child.init(&.{ platform.getShell(), platform.getShellFlag(), "sleep 30" }, allocator);
    owner.stdin_behavior = .Ignore;
    owner.stdout_behavior = .Ignore;
    owner.stderr_behavior = .Ignore;
    try owner.spawn();
    defer {
        _ = owner.kill() catch {};
        _ = owner.wait() catch {};
    }

    const lock_path = try setup_mod.syncLoopLockPath(
        allocator,
        "https://hs.example",
        "@me:hs.example",
        "DEV",
        creds_path,
    );
    defer {
        std.fs.deleteFileAbsolute(lock_path) catch {};
        allocator.free(lock_path);
    }

    const lock_dir = std.fs.path.dirname(lock_path) orelse return error.TestUnexpectedResult;
    try std_compat.fs.cwd().makePath(lock_dir);
    {
        var file = try std.fs.createFileAbsolute(lock_path, .{ .truncate = true });
        defer file.close();
        const payload = try std.fmt.allocPrint(
            allocator,
            "{{\"pid\":{},\"started_at_ms\":{}}}",
            .{ owner.id, std_compat.time.milliTimestamp() },
        );
        defer allocator.free(payload);
        try file.writeAll(payload);
    }

    var runtime = try IngressRuntime.attach(allocator, config, session);
    defer runtime.deinit();

    try runtime.start();
    try std.testing.expect(runtime.session.daemon_thread == null);
}

test "IngressRuntime.attach releases owned config and session when unseal channel is missing" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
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

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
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
