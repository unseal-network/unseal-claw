const std = @import("std");
const yc = @import("nullclaw");

const channel_mod = @import("../channel.zig");
const config_bridge = @import("../config_bridge.zig");
const config_types = yc.config.config_types;
const client_mod = @import("../matrix/client.zig");
const provider_queue_mod = yc.provider_queue;
const setup_mod = @import("../setup.zig");
const subagent_mod = yc.subagent;
const subagent_runner = yc.subagent_runner;

const log = std.log.scoped(.unseal_runtime);

const DEFAULT_SYSTEM_PROMPT =
    "You are a local runtime executor for a verified cloud-agent task. Execute the task with the available tools and return the result concisely.";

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

fn providerEntryToConfig(entry: anytype) config_types.ProviderEntry {
    return .{
        .name = entry.provider,
        .api_key = entry.api_key,
        .base_url = entry.base_url,
        .native_tools = true,
        .user_agent = null,
        .api_mode = .chat_completions,
        .chat_template_enable_thinking_param = false,
        .max_streaming_prompt_bytes = null,
    };
}

pub const TaskDispatchAdapter = struct {
    config: *const yc.config.Config,
    task_runner: subagent_mod.TaskRunnerFn = subagent_runner.runTaskWithTools,

    const OwnedTaskRunRequest = struct {
        request: subagent_mod.TaskRunRequest,
        provider_snapshot: ?provider_queue_mod.ProviderEntry = null,
        owned_configured_providers: ?[]config_types.ProviderEntry = null,

        fn deinit(self: *OwnedTaskRunRequest, allocator: std.mem.Allocator) void {
            if (self.provider_snapshot) |snapshot| snapshot.deinit(allocator);
            if (self.owned_configured_providers) |providers| allocator.free(providers);
        }
    };

    pub fn init(config: *const yc.config.Config) TaskDispatchAdapter {
        return .{ .config = config };
    }

    fn buildOwnedRequest(
        self: *TaskDispatchAdapter,
        allocator: std.mem.Allocator,
        channel: *channel_mod.UnsealChannel,
        prompt: []const u8,
    ) !OwnedTaskRunRequest {
        const provider_snapshot = if (channel.provider_queue) |*queue| try queue.peekOwned(allocator) else null;
        errdefer if (provider_snapshot) |snapshot| snapshot.deinit(allocator);

        var configured_providers: []const config_types.ProviderEntry = self.config.providers;
        var owned_configured_providers: ?[]config_types.ProviderEntry = null;

        if (provider_snapshot) |snapshot| {
            const providers = try allocator.alloc(config_types.ProviderEntry, self.config.providers.len + 1);
            errdefer allocator.free(providers);
            providers[0] = providerEntryToConfig(snapshot);
            for (self.config.providers, 0..) |entry, i| {
                providers[i + 1] = entry;
            }
            configured_providers = providers;
            owned_configured_providers = providers;
        }

        const default_provider = if (provider_snapshot) |snapshot| snapshot.provider else self.config.default_provider;
        const default_model = if (provider_snapshot) |snapshot| snapshot.model else self.config.default_model;
        const api_key = if (provider_snapshot) |snapshot| snapshot.api_key else self.config.defaultProviderKey();

        return .{
            .request = .{
                .task = prompt,
                .system_prompt = DEFAULT_SYSTEM_PROMPT,
                .api_key = api_key,
                .default_provider = default_provider,
                .default_model = default_model,
                .temperature = self.config.default_temperature,
                .workspace_dir = self.config.workspace_dir,
                .allowed_paths = self.config.autonomy.allowed_paths,
                .http_enabled = self.config.http_request.enabled,
                .http_allowed_domains = self.config.http_request.allowed_domains,
                .http_max_response_size = self.config.http_request.max_response_size,
                .http_timeout_secs = self.config.http_request.timeout_secs,
                .tools_config = self.config.tools,
                .memory_config = self.config.memory,
                .max_tool_iterations = self.config.agent.max_tool_iterations,
                .autonomy = self.config.autonomy.level,
                .workspace_only = self.config.autonomy.workspace_only,
                .allowed_commands = self.config.autonomy.allowed_commands,
                .max_actions_per_hour = self.config.autonomy.max_actions_per_hour,
                .require_approval_for_medium_risk = self.config.autonomy.require_approval_for_medium_risk,
                .block_high_risk_commands = self.config.autonomy.block_high_risk_commands,
                .allow_raw_url_chars = self.config.autonomy.allow_raw_url_chars,
                .configured_providers = configured_providers,
                .observer = null,
            },
            .provider_snapshot = provider_snapshot,
            .owned_configured_providers = owned_configured_providers,
        };
    }

    pub fn dispatchTaskExecute(
        ptr: *anyopaque,
        allocator: std.mem.Allocator,
        channel: *channel_mod.UnsealChannel,
        sender: []const u8,
        prompt: []const u8,
    ) void {
        const self: *TaskDispatchAdapter = @ptrCast(@alignCast(ptr));
        var owned_request = self.buildOwnedRequest(allocator, channel, prompt) catch |err| {
            log.warn("unseal: failed to build task.execute request for {s}: {}", .{ sender, err });
            return;
        };
        defer owned_request.deinit(allocator);

        const result = self.task_runner(allocator, owned_request.request) catch |err| {
            log.warn("unseal: task.execute runner failed for {s}: {}", .{ sender, err });
            return;
        };
        defer allocator.free(result);
    }
};

pub const IngressRuntime = struct {
    allocator: std.mem.Allocator,
    config: yc.config.Config,
    session: setup_mod.MatrixRuntimeSession,
    channel: channel_mod.UnsealChannel,
    dispatch: TaskDispatchAdapter,

    pub fn sessionPtr(self: *IngressRuntime) *setup_mod.MatrixRuntimeSession {
        return &self.session;
    }

    pub fn configPtr(self: *IngressRuntime) *const yc.config.Config {
        return &self.config;
    }

    pub fn taskDispatch(self: *IngressRuntime) *TaskDispatchAdapter {
        return &self.dispatch;
    }

    pub fn attach(
        allocator: std.mem.Allocator,
        config: yc.config.Config,
        session: setup_mod.MatrixRuntimeSession,
    ) !*IngressRuntime {
        const self = try allocator.create(IngressRuntime);
        errdefer allocator.destroy(self);

        self.* = .{
            .allocator = allocator,
            .config = config,
            .session = session,
            .channel = undefined,
            .dispatch = undefined,
        };
        errdefer self.config.deinit();
        errdefer self.session.deinit();

        self.dispatch = TaskDispatchAdapter.init(&self.config);
        const unseal_config = self.config.channels.unsealPrimary() orelse return error.MissingUnsealChannel;
        self.channel = channel_mod.UnsealChannel.initFromConfig(allocator, unseal_config);
        errdefer self.channel.deinit();

        self.channel.setMatrixClient(self.session.client());
        self.channel.setDispatchContext(&self.dispatch, TaskDispatchAdapter.dispatchTaskExecute);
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
        self.session.deinit();
        self.channel.deinit();
        self.config.deinit();
        self.allocator.destroy(self);
    }
};

test "IngressRuntime attaches live Matrix handler and dispatches task.execute" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{};
    test_transport_state = &state;
    defer {
        state.deinit(allocator);
        test_transport_state = null;
    }

    const tmp_dir = "/tmp/nullclaw-unseal-runtime";
    const config = yc.config.Config{
        .workspace_dir = tmp_dir,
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
    runtime.taskDispatch().task_runner = captureTaskRunner;

    try runtime.sessionPtr().daemon().syncOnce(allocator);

    try std.testing.expectEqual(@as(usize, 1), state.runner_calls);
    try std.testing.expectEqualStrings("hello runtime", state.last_task.?);
    try std.testing.expectEqualStrings("custom-provider", state.last_default_provider.?);
    try std.testing.expectEqualStrings("sk-live", state.last_api_key.?);
    try std.testing.expectEqualStrings("gpt-4", state.last_default_model.?);
    try std.testing.expectEqualStrings("https://api.example.com", state.last_provider_base_url.?);
}

test "IngressRuntime uses the live Matrix client for context requests" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{};
    test_transport_state = &state;
    defer {
        state.deinit(allocator);
        test_transport_state = null;
    }

    const config = yc.config.Config{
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
    try std.testing.expect(std.mem.indexOf(u8, state.last_body.?, "@me:hs.example") != null);
}

test "IngressRuntime.initFromLogin overlays live identity for first-task approval compatibility" {
    const allocator = std.testing.allocator;
    var state = TestTransportState{};
    test_transport_state = &state;
    defer {
        state.deinit(allocator);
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

    const config = yc.config.Config{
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

    const unseal_entry = yc.config.UnsealConfig{
        .account_id = try arena.dupe(u8, "default"),
        .homeserver = try arena.dupe(u8, "https://hs.example"),
        .device_id = try arena.dupe(u8, "DEV"),
        .user_id = try arena.dupe(u8, "@me:hs.example"),
        .credentials_path = try arena.dupe(u8, creds_path),
        .approval_mode = try arena.dupe(u8, "off"),
    };
    const unseal_slice = try arena.dupe(yc.config.UnsealConfig, &.{unseal_entry});

    const config = yc.config.Config{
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

test "TaskDispatchAdapter.buildOwnedRequest keeps provider override memory alive after return" {
    const allocator = std.testing.allocator;
    var channel = channel_mod.UnsealChannel.initFromConfig(allocator, .{
        .account_id = "default",
        .homeserver = "https://hs.example",
        .device_id = "DEV",
        .user_id = "@me:hs.example",
        .credentials_path = null,
        .approval_mode = "off",
        .approval_timeout_s = 300,
        .context_request_timeout_s = 60,
        .poll_interval_ms = 1000,
    });
    defer channel.deinit();

    try channel.provider_queue.?.push(.{
        .api_key = "sk-owned",
        .provider = "owned-provider",
        .model = "owned-model",
        .base_url = "https://api.example.com",
        .soul = "system",
        .expires_at_ms = std.time.milliTimestamp() + 60_000,
    });

    const config = yc.config.Config{
        .workspace_dir = "/tmp/nullclaw-unseal-runtime",
        .config_path = "/tmp/nullclaw-unseal-runtime/config.json",
        .allocator = allocator,
        .default_provider = "fallback-provider",
        .default_model = "fallback-model",
        .providers = &.{
            .{
                .name = "fallback-provider",
                .api_key = "fallback-key",
            },
        },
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

    var dispatch = TaskDispatchAdapter.init(&config);
    var owned_request = try dispatch.buildOwnedRequest(allocator, &channel, "run owned request");
    defer owned_request.deinit(allocator);

    const heap_noise = try allocator.alloc(u8, 16 * 1024);
    defer allocator.free(heap_noise);
    @memset(heap_noise, 0xaa);

    try std.testing.expect(owned_request.provider_snapshot != null);
    try std.testing.expect(owned_request.owned_configured_providers != null);
    try std.testing.expectEqualStrings("run owned request", owned_request.request.task);
    try std.testing.expectEqualStrings("owned-provider", owned_request.request.default_provider);
    try std.testing.expectEqualStrings("owned-model", owned_request.request.default_model.?);
    try std.testing.expectEqualStrings("sk-owned", owned_request.request.api_key.?);
    try std.testing.expectEqual(@as(usize, 2), owned_request.request.configured_providers.len);
    try std.testing.expectEqualStrings("owned-provider", owned_request.request.configured_providers[0].name);
    try std.testing.expectEqualStrings("https://api.example.com", owned_request.request.configured_providers[0].base_url.?);
}

const TestTransportState = struct {
    runner_calls: usize = 0,
    last_task: ?[]u8 = null,
    last_default_provider: ?[]u8 = null,
    last_default_model: ?[]u8 = null,
    last_api_key: ?[]u8 = null,
    last_provider_base_url: ?[]u8 = null,
    last_method: ?[]u8 = null,
    last_url: ?[]u8 = null,
    last_body: ?[]u8 = null,

    fn deinit(self: *TestTransportState, allocator: std.mem.Allocator) void {
        if (self.last_task) |value| allocator.free(value);
        if (self.last_default_provider) |value| allocator.free(value);
        if (self.last_default_model) |value| allocator.free(value);
        if (self.last_api_key) |value| allocator.free(value);
        if (self.last_provider_base_url) |value| allocator.free(value);
        if (self.last_method) |value| allocator.free(value);
        if (self.last_url) |value| allocator.free(value);
        if (self.last_body) |value| allocator.free(value);
    }
};

var test_transport_state: ?*TestTransportState = null;

fn captureTaskRunner(allocator: std.mem.Allocator, request: subagent_mod.TaskRunRequest) ![]const u8 {
    const state = test_transport_state orelse return error.TestUnexpectedResult;
    state.runner_calls += 1;

    if (state.last_task) |value| allocator.free(value);
    if (state.last_default_provider) |value| allocator.free(value);
    if (state.last_default_model) |value| allocator.free(value);
    if (state.last_api_key) |value| allocator.free(value);
    if (state.last_provider_base_url) |value| allocator.free(value);

    state.last_task = try allocator.dupe(u8, request.task);
    state.last_default_provider = try allocator.dupe(u8, request.default_provider);
    state.last_default_model = if (request.default_model) |value| try allocator.dupe(u8, value) else null;
    state.last_api_key = if (request.api_key) |value| try allocator.dupe(u8, value) else null;
    state.last_provider_base_url = if (request.configured_providers.len > 0) blk: {
        if (request.configured_providers[0].base_url) |value| {
            break :blk try allocator.dupe(u8, value);
        }
        break :blk null;
    } else null;
    return allocator.dupe(u8, "runner-ok");
}

fn testTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    const state = test_transport_state orelse return error.TestUnexpectedResult;
    if (state.last_method) |value| allocator.free(value);
    if (state.last_url) |value| allocator.free(value);
    if (state.last_body) |value| allocator.free(value);
    state.last_method = try allocator.dupe(u8, req.method);
    state.last_url = try allocator.dupe(u8, req.url);
    state.last_body = if (req.body) |body| try allocator.dupe(u8, body) else null;

    if (std.mem.indexOf(u8, req.url, "/sync") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"next_batch":"s1","to_device":{"events":[
                \\  {"type":"io.unseal.a2d","sender":"@agent:hs.example","content":{"msgtype":"context.assign","content":{"apiKey":"sk-live","provider":"custom-provider","model":"gpt-4","baseUrl":"https://api.example.com","expires_at":4102444800000}}},
                \\  {"type":"io.unseal.a2d","sender":"@agent:hs.example","content":{"msgtype":"task.execute","content":{"prompt":"hello runtime"}}}
                \\]},"rooms":{"join":{}},"device_lists":{"changed":[]}}
            ),
        };
    }

    return .{ .status = 200, .body = try allocator.dupe(u8, "{}") };
}

fn testTransportNoContextAssign(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    const state = test_transport_state orelse return error.TestUnexpectedResult;
    if (state.last_method) |value| allocator.free(value);
    if (state.last_url) |value| allocator.free(value);
    if (state.last_body) |value| allocator.free(value);
    state.last_method = try allocator.dupe(u8, req.method);
    state.last_url = try allocator.dupe(u8, req.url);
    state.last_body = if (req.body) |body| try allocator.dupe(u8, body) else null;

    if (std.mem.indexOf(u8, req.url, "/sync") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"next_batch":"s2","to_device":{"events":[
                \\  {"type":"io.unseal.a2d","sender":"@agent:hs.example","content":{"msgtype":"task.execute","content":{"prompt":"need provider"}}}
                \\]},"rooms":{"join":{}},"device_lists":{"changed":[]}}
            ),
        };
    }

    return .{ .status = 200, .body = try allocator.dupe(u8, "{}") };
}
