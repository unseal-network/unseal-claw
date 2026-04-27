const std = @import("std");
const std_compat = @import("compat");

const chat_models_mod = @import("chat_models.zig");
const execution_request_mod = @import("execution_request.zig");
const executor_mod = @import("executor.zig");
const lease_mod = @import("lease.zig");
const lease_store_mod = @import("lease_store.zig");
const runtime_spec_mod = @import("runtime_spec.zig");
const setup_mod = @import("../setup.zig");

const REFRESH_POLL_ATTEMPTS: usize = 20;
const REFRESH_POLL_INTERVAL_MS: u64 = 250;

pub const ContextRequesterFn = *const fn (*LocalChatExecutor, []const u8, []const u8, setup_mod.Credentials) anyerror!void;

pub const LocalChatExecutor = struct {
    allocator: std.mem.Allocator,
    executor: executor_mod.Executor,

    pub fn init(allocator: std.mem.Allocator) LocalChatExecutor {
        return .{
            .allocator = allocator,
            .executor = executor_mod.Executor.init(allocator),
        };
    }

    pub fn deinit(self: *LocalChatExecutor) void {
        self.executor.deinit();
        self.* = undefined;
    }

    fn loadActiveLease(
        self: *LocalChatExecutor,
        credentials_path: []const u8,
        agent_selector: []const u8,
        now_ms: i64,
    ) !?lease_mod.RuntimeLease {
        const lease_dir = try leaseDirForCredentialsPath(self.allocator, credentials_path);
        defer self.allocator.free(lease_dir);

        var lease_store = try lease_store_mod.LeaseStore.init(self.allocator, lease_dir);
        defer lease_store.deinit();
        return lease_store.loadActiveForSelector(self.allocator, agent_selector, now_ms);
    }

    fn loadOrRefreshActiveLease(
        self: *LocalChatExecutor,
        credentials_path: []const u8,
        agent_selector: []const u8,
        creds: setup_mod.Credentials,
        requester: ContextRequesterFn,
    ) !lease_mod.RuntimeLease {
        if (try self.loadActiveLease(credentials_path, agent_selector, std_compat.time.milliTimestamp())) |lease| {
            return lease;
        }

        try requester(self, agent_selector, credentials_path, creds);

        var attempt: usize = 0;
        while (attempt < REFRESH_POLL_ATTEMPTS) : (attempt += 1) {
            if (try self.loadActiveLease(credentials_path, agent_selector, std_compat.time.milliTimestamp())) |lease| {
                return lease;
            }
            std.Thread.sleep(REFRESH_POLL_INTERVAL_MS * std.time.ns_per_ms);
        }

        return error.NoActiveRuntimeLease;
    }

    fn executeSingleTurnWithRequester(
        self: *LocalChatExecutor,
        credentials_path: []const u8,
        agent_selector: []const u8,
        prompt: []const u8,
        requester: ContextRequesterFn,
    ) !chat_models_mod.SingleTurnResult {
        var creds = (try setup_mod.loadCredentials(self.allocator, credentials_path)) orelse return error.MissingCredentials;
        defer creds.deinit(self.allocator);

        var lease = try self.loadOrRefreshActiveLease(
            credentials_path,
            agent_selector,
            creds,
            requester,
        );
        defer lease.deinit(self.allocator);

        var runtime_spec = try runtime_spec_mod.RuntimeSpec.fromLease(self.allocator, lease);
        defer runtime_spec.deinit(self.allocator);

        const synthetic_room_id = try buildSyntheticRoomId(self.allocator, lease.agent_id);
        defer self.allocator.free(synthetic_room_id);

        var request = execution_request_mod.ExecutionRequest{
            .sender_user_id = try self.allocator.dupe(u8, creds.user_id),
            .sender_device_id = try self.allocator.dupe(u8, creds.device_id),
            .agent_id = try self.allocator.dupe(u8, lease.agent_id),
            .mode = .conversational_turn,
            .room_id = try self.allocator.dupe(u8, synthetic_room_id),
            .thread_id = null,
            .payload = .{
                .conversational_turn = .{
                    .task_id = null,
                    .prompt = try self.allocator.dupe(u8, prompt),
                },
            },
        };
        defer request.deinit(self.allocator);

        var result = try self.executor.executeConversationTurn(runtime_spec, request);
        defer result.deinit();

        return .{
            .mode = .local,
            .agent_selector = try self.allocator.dupe(u8, agent_selector),
            .resolved_agent_id = try self.allocator.dupe(u8, lease.agent_id),
            .runtime_identity = try self.allocator.dupe(u8, result.runtime_identity),
            .assistant_output = try self.allocator.dupe(u8, result.assistant_output),
            .session_turn_index = result.session_turn_index,
            .room_history_count = result.room_history_count,
        };
    }

    pub fn executeSingleTurn(
        self: *LocalChatExecutor,
        credentials_path: []const u8,
        agent_selector: []const u8,
        prompt: []const u8,
        requester: ContextRequesterFn,
    ) !chat_models_mod.SingleTurnResult {
        return self.executeSingleTurnWithRequester(credentials_path, agent_selector, prompt, requester);
    }
};

pub fn leaseDirForCredentialsPath(allocator: std.mem.Allocator, credentials_path: []const u8) ![]u8 {
    const dir = std.fs.path.dirname(credentials_path) orelse return error.InvalidCredentialsPath;
    return try std.fs.path.join(allocator, &.{ dir, "runtime-leases" });
}

fn buildSyntheticRoomId(allocator: std.mem.Allocator, agent_id: []const u8) ![]u8 {
    return try std.fmt.allocPrint(allocator, "local:chat:{s}", .{agent_id});
}

fn testNoopRequester(
    _: *LocalChatExecutor,
    _: []const u8,
    _: []const u8,
    _: setup_mod.Credentials,
) !void {}

fn testLeaseRequester(
    self: *LocalChatExecutor,
    agent_selector: []const u8,
    credentials_path: []const u8,
    _: setup_mod.Credentials,
) !void {
    const lease_dir = try leaseDirForCredentialsPath(self.allocator, credentials_path);
    defer self.allocator.free(lease_dir);
    try std_compat.fs.cwd().makePath(lease_dir);

    var lease_store = try lease_store_mod.LeaseStore.init(self.allocator, lease_dir);
    defer lease_store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try self.allocator.dupe(u8, "@agent:example.com"),
        .sender_device_id = try self.allocator.dupe(u8, "AGENTDEV"),
        .agent_id = try self.allocator.dupe(u8, agent_selector),
        .provider = try self.allocator.dupe(u8, "openai"),
        .model = try self.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try self.allocator.dupe(u8, "test-key"),
        .base_url = try self.allocator.dupe(u8, "https://api.example.com"),
        .soul = try self.allocator.dupe(u8, "helpful"),
        .sts = try self.allocator.dupe(u8, "{\"role\":\"device\"}"),
        .assigned_at_ms = std_compat.time.milliTimestamp(),
        .expires_at_ms = std_compat.time.milliTimestamp() + 60_000,
        .content_hash = try self.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(self.allocator);
    _ = try lease_store.save(lease);
}

test "local chat executes against an active runtime lease" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);

    var creds = setup_mod.Credentials{
        .homeserver = try testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer creds.deinit(testing.allocator);
    try setup_mod.saveCredentials(testing.allocator, creds_path, creds);

    const lease_dir = try leaseDirForCredentialsPath(testing.allocator, creds_path);
    defer testing.allocator.free(lease_dir);
    try std_compat.fs.cwd().makePath(lease_dir);

    var lease_store = try lease_store_mod.LeaseStore.init(testing.allocator, lease_dir);
    defer lease_store.deinit();

    var lease = lease_mod.RuntimeLease{
        .sender_user_id = try testing.allocator.dupe(u8, "@agent:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "AGENTDEV"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .provider = try testing.allocator.dupe(u8, "openai"),
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
        .soul = try testing.allocator.dupe(u8, "helpful"),
        .sts = try testing.allocator.dupe(u8, "{\"role\":\"device\"}"),
        .assigned_at_ms = std_compat.time.milliTimestamp(),
        .expires_at_ms = std_compat.time.milliTimestamp() + 60_000,
        .content_hash = try testing.allocator.dupe(u8, "placeholder"),
    };
    defer lease.deinit(testing.allocator);
    _ = try lease_store.save(lease);

    var runner = LocalChatExecutor.init(testing.allocator);
    defer runner.deinit();

    var result = try runner.executeSingleTurn(
        creds_path,
        "agent-a",
        "hello local runtime",
        testNoopRequester,
    );
    defer result.deinit(testing.allocator);

    try testing.expectEqual(chat_models_mod.ChatMode.local, result.mode);
    try testing.expectEqualStrings("agent-a", result.resolved_agent_id);
    try testing.expectEqual(@as(usize, 1), result.session_turn_index);
    try testing.expectEqual(@as(usize, 1), result.room_history_count);
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "hello local runtime"));
}

test "local chat rejects missing runtime lease" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);

    var creds = setup_mod.Credentials{
        .homeserver = try testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer creds.deinit(testing.allocator);
    try setup_mod.saveCredentials(testing.allocator, creds_path, creds);

    var runner = LocalChatExecutor.init(testing.allocator);
    defer runner.deinit();

    try testing.expectError(
        error.NoActiveRuntimeLease,
        runner.executeSingleTurnWithRequester(
            creds_path,
            "agent-a",
            "hello local runtime",
            testNoopRequester,
        ),
    );
}

test "local chat refreshes a missing runtime lease through the requester path" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(root_dir);

    const config_dir = try std.fs.path.join(testing.allocator, &.{ root_dir, ".config", "nullclaw" });
    defer testing.allocator.free(config_dir);
    try std_compat.fs.cwd().makePath(config_dir);

    const creds_path = try std.fs.path.join(testing.allocator, &.{ config_dir, "credentials.json" });
    defer testing.allocator.free(creds_path);

    var creds = setup_mod.Credentials{
        .homeserver = try testing.allocator.dupe(u8, "https://example.com"),
        .access_token = try testing.allocator.dupe(u8, "tok_abc"),
        .device_id = try testing.allocator.dupe(u8, "DEVTEST"),
        .user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
    };
    defer creds.deinit(testing.allocator);
    try setup_mod.saveCredentials(testing.allocator, creds_path, creds);

    var runner = LocalChatExecutor.init(testing.allocator);
    defer runner.deinit();

    var result = try runner.executeSingleTurnWithRequester(
        creds_path,
        "agent-refresh",
        "refresh me",
        testLeaseRequester,
    );
    defer result.deinit(testing.allocator);

    try testing.expectEqualStrings("agent-refresh", result.resolved_agent_id);
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "refresh me"));
}
