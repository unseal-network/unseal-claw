const std = @import("std");
const builtin = @import("builtin");

const prompt_mod = @import("../../agent/prompt.zig");
const channel_loop_mod = @import("../../channel_loop.zig");
const Config = @import("../../config.zig").Config;
const config_types = @import("../../config_types.zig");
const observability = @import("../../observability.zig");
const providers = @import("../../providers/root.zig");
const session_mod = @import("../../session.zig");
const a2d_debug_mod = @import("a2d_debug.zig");
const execution_planner_mod = @import("execution_planner.zig");
const execution_request_mod = @import("execution_request.zig");
const runtime_mod = @import("runtime.zig");
const runtime_spec_mod = @import("runtime_spec.zig");
const log = std.log.scoped(.unseal_runtime_host);

var test_chat_delay_ns = std.atomic.Value(u64).init(0);

fn dupeOptional(allocator: std.mem.Allocator, value: ?[]const u8) !?[]u8 {
    if (value) |slice| return try allocator.dupe(u8, slice);
    return null;
}

fn freeOptional(allocator: std.mem.Allocator, value: ?[]u8) void {
    if (value) |slice| allocator.free(slice);
}

const TestProvider = struct {
    const vtable = providers.Provider.VTable{
        .chatWithSystem = chatWithSystem,
        .chat = chat,
        .supportsNativeTools = supportsNativeTools,
        .supports_vision = supportsVision,
        .supports_vision_for_model = supportsVisionForModel,
        .getName = getName,
        .deinit = deinit,
    };

    pub fn provider(self: *TestProvider) providers.Provider {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    fn chatWithSystem(
        _: *anyopaque,
        allocator: std.mem.Allocator,
        _: ?[]const u8,
        _: []const u8,
        content: []const u8,
        _: f64,
    ) anyerror![]const u8 {
        if (builtin.is_test) {
            const delay_ns = test_chat_delay_ns.load(.acquire);
            if (delay_ns > 0) std.Thread.sleep(delay_ns);
        }
        return std.fmt.allocPrint(allocator, "local-runtime:{s}", .{content});
    }

    fn chat(
        _: *anyopaque,
        allocator: std.mem.Allocator,
        request: providers.ChatRequest,
        _: []const u8,
        _: f64,
    ) anyerror!providers.ChatResponse {
        if (builtin.is_test) {
            const delay_ns = test_chat_delay_ns.load(.acquire);
            if (delay_ns > 0) std.Thread.sleep(delay_ns);
        }
        var last_user: []const u8 = "";
        for (request.messages) |message| {
            if (message.role == .user) last_user = message.content;
        }
        return .{ .content = try std.fmt.allocPrint(allocator, "local-runtime:{s}", .{last_user}) };
    }

    fn supportsNativeTools(_: *anyopaque) bool {
        return true;
    }

    fn supportsVision(_: *anyopaque) bool {
        return true;
    }

    fn supportsVisionForModel(_: *anyopaque, _: []const u8) bool {
        return true;
    }

    fn getName(_: *anyopaque) []const u8 {
        return "test-local-runtime";
    }

    fn deinit(_: *anyopaque) void {}
};

const TestBacking = struct {
    workspace_dir: []u8,
    config_path: []u8,
    model: []u8,
    soul: ?[]u8,
    config: Config,
    provider: TestProvider = .{},
    noop: observability.NoopObserver = .{},
    session_mgr: session_mod.SessionManager,

    fn init(
        allocator: std.mem.Allocator,
        spec: runtime_spec_mod.RuntimeSpec,
    ) !TestBacking {
        const workspace_dir = try allocator.dupe(u8, "/tmp/nullclaw-unseal-runtime-test");
        errdefer allocator.free(workspace_dir);
        const config_path = try allocator.dupe(u8, "/tmp/nullclaw-unseal-runtime-test/config.json");
        errdefer allocator.free(config_path);
        const model = try allocator.dupe(u8, spec.model);
        errdefer allocator.free(model);
        const soul = try dupeOptional(allocator, spec.soul);
        errdefer freeOptional(allocator, soul);

        var cfg = Config{
            .workspace_dir = workspace_dir,
            .config_path = config_path,
            .default_provider = "test-local-runtime",
            .default_model = model,
            .allocator = allocator,
        };
        cfg.syncFlatFields();

        var backing = TestBacking{
            .workspace_dir = workspace_dir,
            .config_path = config_path,
            .model = model,
            .soul = soul,
            .config = cfg,
            .session_mgr = session_mod.SessionManager.init(
                allocator,
                &cfg,
                undefined,
                &.{},
                null,
                undefined,
                null,
                null,
            ),
        };

        backing.refreshSessionBindings();
        backing.session_mgr.unseal_model_override = try allocator.dupe(u8, spec.model);
        if (spec.soul) |value| {
            backing.session_mgr.unseal_system_prompt_override = try allocator.dupe(u8, value);
        }
        return backing;
    }

    fn refreshSessionBindings(self: *TestBacking) void {
        self.session_mgr.config = &self.config;
        self.session_mgr.provider = self.provider.provider();
        self.session_mgr.observer = self.noop.observer();
    }

    fn deinit(self: *TestBacking, allocator: std.mem.Allocator) void {
        self.session_mgr.deinit();
        freeOptional(allocator, self.soul);
        allocator.free(self.model);
        allocator.free(self.config_path);
        allocator.free(self.workspace_dir);
        self.* = undefined;
    }
};

pub const LiveRuntimeHost = struct {
    allocator: std.mem.Allocator,
    owned_spec: runtime_spec_mod.RuntimeSpec,
    runtime_identity: []u8,
    config: ?Config = null,
    runtime: ?*channel_loop_mod.ChannelRuntime = null,
    test_backing: ?TestBacking = null,

    pub fn init(allocator: std.mem.Allocator, runtime_spec: runtime_spec_mod.RuntimeSpec) !LiveRuntimeHost {
        var owned_spec = try runtime_spec.clone(allocator);
        errdefer owned_spec.deinit(allocator);

        const runtime_identity = try owned_spec.computeIdentityHash(allocator);
        errdefer allocator.free(runtime_identity);

        if (builtin.is_test) {
            var test_backing = try TestBacking.init(allocator, runtime_spec);
            errdefer test_backing.deinit(allocator);

            return .{
                .allocator = allocator,
                .owned_spec = owned_spec,
                .runtime_identity = runtime_identity,
                .config = null,
                .runtime = null,
                .test_backing = test_backing,
            };
        }

        var config = try Config.load(allocator);
        errdefer config.deinit();

        try applyRuntimeSpecToConfig(config.allocator, &config, owned_spec);

        const runtime = try channel_loop_mod.ChannelRuntime.init(allocator, &config);
        errdefer runtime.deinit();

        try setSessionOverrides(allocator, &runtime.session_mgr, owned_spec);

        return .{
            .allocator = allocator,
            .owned_spec = owned_spec,
            .runtime_identity = runtime_identity,
            .config = config,
            .runtime = runtime,
            .test_backing = null,
        };
    }

    pub fn deinit(self: *LiveRuntimeHost) void {
        if (self.runtime) |runtime| runtime.deinit();
        if (self.test_backing) |*backing| backing.deinit(self.allocator);
        if (self.config) |*config| config.deinit();
        self.allocator.free(self.runtime_identity);
        self.owned_spec.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn spec(self: *const LiveRuntimeHost) *const runtime_spec_mod.RuntimeSpec {
        return &self.owned_spec;
    }

    pub fn runtimeIdentity(self: *const LiveRuntimeHost) []const u8 {
        return self.runtime_identity;
    }

    pub fn refreshInternalBindings(self: *LiveRuntimeHost) void {
        if (self.runtime) |runtime| {
            if (self.config) |*config| {
                runtime.config = config;
                runtime.session_mgr.config = config;
            }
        }
        if (self.test_backing) |*backing| backing.refreshSessionBindings();
    }

    fn sessionManager(self: *LiveRuntimeHost) *session_mod.SessionManager {
        if (self.runtime) |runtime| return &runtime.session_mgr;
        return &self.test_backing.?.session_mgr;
    }

    pub fn executeConversationTurn(
        self: *LiveRuntimeHost,
        request: execution_request_mod.ExecutionRequest,
    ) !runtime_mod.ConversationTurnResult {
        if (request.mode != .conversational_turn) return error.UnsupportedExecutionMode;
        try request.validate();
        if (a2d_debug_mod.isA2DDebugEnabled()) {
            log.info(
                "a2d exec runtime_host phase=begin runtime_identity={s} sender={s} device={s} agent={s} room={s}",
                .{
                    self.runtime_identity,
                    request.sender_user_id,
                    request.sender_device_id,
                    request.agent_id,
                    request.room_id orelse "-",
                },
            );
        }

        var session_key = try execution_planner_mod.ExecutionPlanner.deriveSessionKey(self.allocator, request);
        defer session_key.deinit(self.allocator);
        if (a2d_debug_mod.isA2DDebugEnabled()) {
            log.info(
                "a2d exec runtime_host phase=session_key runtime_identity={s} key={s}",
                .{ self.runtime_identity, session_key.value },
            );
        }

        var working_memory_scope = try execution_planner_mod.ExecutionPlanner.deriveWorkingMemoryScope(self.allocator, request);
        defer working_memory_scope.deinit(self.allocator);
        if (a2d_debug_mod.isA2DDebugEnabled()) {
            log.info(
                "a2d exec runtime_host phase=working_memory_scope runtime_identity={s} scope={s}",
                .{ self.runtime_identity, working_memory_scope.value },
            );
        }

        const conversation_context = prompt_mod.buildConversationContext(.{
            .channel = "unseal",
            .account_id = request.sender_user_id,
            .sender_id = request.sender_user_id,
            .delivery_chat_id = request.room_id,
            .peer_id = request.room_id,
            .is_group = request.room_id != null,
            .group_id = request.room_id,
        });
        if (a2d_debug_mod.isA2DDebugEnabled()) {
            log.info(
                "a2d exec runtime_host phase=process_message_begin runtime_identity={s} key={s} room={s}",
                .{ self.runtime_identity, session_key.value, request.room_id orelse "-" },
            );
        }

        const assistant_output_const = try self.sessionManager().processMessageWithExtraSkillRoots(
            session_key.value,
            request.payload.conversational_turn.prompt,
            conversation_context,
            request.extra_skill_roots[0..],
        );
        if (a2d_debug_mod.isA2DDebugEnabled()) {
            log.info(
                "a2d exec runtime_host phase=process_message_done runtime_identity={s} bytes={d}",
                .{ self.runtime_identity, assistant_output_const.len },
            );
        }
        errdefer self.allocator.free(assistant_output_const);
        const assistant_output = @constCast(assistant_output_const);

        const session = try self.sessionManager().getOrCreate(session_key.value);
        if (a2d_debug_mod.isA2DDebugEnabled()) {
            log.info(
                "a2d exec runtime_host phase=session_loaded runtime_identity={s} turn_count={d}",
                .{ self.runtime_identity, session.turn_count },
            );
        }

        return .{
            .allocator = self.allocator,
            .runtime_identity = try self.allocator.dupe(u8, self.runtime_identity),
            .session_key = try self.allocator.dupe(u8, session_key.value),
            .working_memory_scope = try self.allocator.dupe(u8, working_memory_scope.value),
            .assistant_output = assistant_output,
            .session_turn_index = @intCast(session.turn_count),
            .room_history_count = @intCast(session.turn_count),
        };
    }
};

pub fn setTestChatDelayNs(delay_ns: u64) void {
    if (!builtin.is_test) return;
    test_chat_delay_ns.store(delay_ns, .release);
}

fn applyRuntimeSpecToConfig(
    allocator: std.mem.Allocator,
    config: *Config,
    spec: runtime_spec_mod.RuntimeSpec,
) !void {
    config.default_provider = try allocator.dupe(u8, spec.provider);
    config.default_model = try allocator.dupe(u8, spec.model);

    var replacement = try allocator.alloc(config_types.ProviderEntry, config.providers.len + 1);
    var count: usize = 0;
    var replaced = false;
    for (config.providers) |entry| {
        if (std.mem.eql(u8, entry.name, spec.provider)) {
            replacement[count] = .{
                .name = try allocator.dupe(u8, spec.provider),
                .api_key = try allocator.dupe(u8, spec.api_key),
                .base_url = if (spec.base_url) |value| try allocator.dupe(u8, value) else null,
                .native_tools = entry.native_tools,
                .user_agent = entry.user_agent,
                .api_mode = entry.api_mode,
                .chat_template_enable_thinking_param = entry.chat_template_enable_thinking_param,
                .max_streaming_prompt_bytes = entry.max_streaming_prompt_bytes,
            };
            replaced = true;
        } else {
            replacement[count] = entry;
        }
        count += 1;
    }
    if (!replaced) {
        replacement[count] = .{
            .name = try allocator.dupe(u8, spec.provider),
            .api_key = try allocator.dupe(u8, spec.api_key),
            .base_url = if (spec.base_url) |value| try allocator.dupe(u8, value) else null,
        };
        count += 1;
    }
    config.providers = replacement[0..count];
    config.syncFlatFields();
}

fn setSessionOverrides(
    allocator: std.mem.Allocator,
    session_mgr: *session_mod.SessionManager,
    spec: runtime_spec_mod.RuntimeSpec,
) !void {
    session_mgr.mutex.lock();
    defer session_mgr.mutex.unlock();

    if (session_mgr.unseal_model_override) |value| allocator.free(value);
    session_mgr.unseal_model_override = try allocator.dupe(u8, spec.model);

    if (session_mgr.unseal_system_prompt_override) |value| allocator.free(value);
    session_mgr.unseal_system_prompt_override = if (spec.soul) |value|
        try allocator.dupe(u8, value)
    else
        null;
}

test "LiveRuntimeHost refreshInternalBindings rebinds runtime config pointers" {
    const testing = std.testing;

    var config = Config{
        .workspace_dir = try testing.allocator.dupe(u8, "/tmp/nullclaw-live-runtime-host-test"),
        .config_path = try testing.allocator.dupe(u8, "/tmp/nullclaw-live-runtime-host-test/config.json"),
        .default_provider = "openai",
        .default_model = "gpt-5.4",
        .allocator = testing.allocator,
    };
    defer testing.allocator.free(config.config_path);
    defer testing.allocator.free(config.workspace_dir);
    config.syncFlatFields();

    var stale_config = config;
    stale_config.default_model = "stale-model";

    var noop: observability.NoopObserver = .{};
    var provider = TestProvider{};
    var session_mgr = session_mod.SessionManager.init(
        testing.allocator,
        &stale_config,
        provider.provider(),
        &.{},
        null,
        noop.observer(),
        null,
        null,
    );
    defer session_mgr.deinit();

    var runtime = channel_loop_mod.ChannelRuntime{
        .allocator = testing.allocator,
        .config = &stale_config,
        .session_mgr = session_mgr,
        .provider_bundle = undefined,
        .tools = &.{},
        .mem_rt = null,
        .bootstrap_provider = null,
        .runtime_observer = undefined,
        .subagent_manager = null,
        .policy_tracker = undefined,
        .security_policy = undefined,
    };

    var spec = runtime_spec_mod.RuntimeSpec{
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-5.4"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
        .soul = try testing.allocator.dupe(u8, "helpful"),
    };
    defer spec.deinit(testing.allocator);

    var host = LiveRuntimeHost{
        .allocator = testing.allocator,
        .owned_spec = spec,
        .runtime_identity = try testing.allocator.dupe(u8, "runtime-id"),
        .config = config,
        .runtime = &runtime,
        .test_backing = null,
    };
    defer {
        testing.allocator.free(host.runtime_identity);
        host.config = null;
    }

    host.refreshInternalBindings();

    try testing.expect(runtime.config == &host.config.?);
    try testing.expect(runtime.session_mgr.config == &host.config.?);
}
