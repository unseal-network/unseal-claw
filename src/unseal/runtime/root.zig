const lease_mod = @import("lease.zig");
const lease_store = @import("lease_store.zig");
const runtime_spec_mod = @import("runtime_spec.zig");
const execution_request_mod = @import("execution_request.zig");
const execution_planner_mod = @import("execution_planner.zig");
const runtime_manager_mod = @import("runtime_manager.zig");
const runtime_mod = @import("runtime.zig");
const executor_mod = @import("executor.zig");
const tool_executor_mod = @import("tool_executor.zig");
const a2d_entry_mod = @import("a2d_entry.zig");
const a2d_protocol_mod = @import("a2d_protocol.zig");
const memory_client_mod = @import("memory_client.zig");
const skill_client_mod = @import("skill_client.zig");
const ops_models_mod = @import("ops_models.zig");
const reply_bridge_mod = @import("reply_bridge.zig");
const compat_cases_mod = @import("compat_cases.zig");
const chat_models_mod = @import("chat_models.zig");
const chat_local_mod = @import("chat_local.zig");
const chat_online_mod = @import("chat_online.zig");
const chat_repl_mod = @import("chat_repl.zig");
const message_tracker_mod = @import("message_tracker.zig");
pub const unseal_a2d = @import("../a2d/root.zig");

// When `zig test src/unseal/runtime/root.zig` is run directly, this file
// becomes the root module. Export a local `tools` module so runtime-local test
// code can resolve the same interface shape without importing parent paths.
pub const tools = @import("tool_test_compat.zig");

pub const RuntimeLeaseKey = lease_mod.RuntimeLeaseKey;
pub const RuntimeLease = lease_mod.RuntimeLease;
pub const LeaseStore = lease_store.LeaseStore;
pub const RuntimeSpec = runtime_spec_mod.RuntimeSpec;
pub const ExecutionMode = execution_request_mod.ExecutionMode;
pub const ExecutionRequest = execution_request_mod.ExecutionRequest;
pub const RuntimeIdentity = execution_planner_mod.RuntimeIdentity;
pub const SessionKey = execution_planner_mod.SessionKey;
pub const WorkingMemoryScope = execution_planner_mod.WorkingMemoryScope;
pub const RuntimeReuseDecision = execution_planner_mod.RuntimeReuseDecision;
pub const MemoryFreshnessDecision = execution_planner_mod.MemoryFreshnessDecision;
pub const CloudSyncPolicy = execution_planner_mod.CloudSyncPolicy;
pub const SkillVisibilityInput = execution_planner_mod.SkillVisibilityInput;
pub const VisibleSkillCatalog = execution_planner_mod.VisibleSkillCatalog;
pub const ExecutionPlanner = execution_planner_mod.ExecutionPlanner;
pub const RuntimeManager = runtime_manager_mod.RuntimeManager;
pub const ConversationTurnResult = runtime_mod.ConversationTurnResult;
pub const Runtime = runtime_mod.Runtime;
pub const Executor = executor_mod.Executor;
pub const JsonObjectMap = tool_executor_mod.SharedTools.JsonObjectMap;
pub const JsonValue = tool_executor_mod.SharedTools.JsonValue;
pub const getString = tool_executor_mod.SharedTools.getString;
pub const Tool = tool_executor_mod.SharedTools.Tool;
pub const ToolResult = tool_executor_mod.SharedTools.ToolResult;
pub const ToolVTable = tool_executor_mod.SharedTools.ToolVTable;
pub const ToolExecutionResult = tool_executor_mod.ToolExecutionResult;
pub const ToolExecutor = tool_executor_mod.ToolExecutor;
pub const A2DEntry = a2d_entry_mod.A2DEntry;
pub const SenderIdentity = a2d_entry_mod.SenderIdentity;
pub const A2DTransportContext = a2d_entry_mod.A2DTransportContext;
pub const ExecutionOutcome = a2d_entry_mod.ExecutionOutcome;
pub const EntryOutcome = a2d_entry_mod.EntryOutcome;
pub const A2DMsgtype = a2d_protocol_mod.A2DMsgtype;
pub const D2DPayload = a2d_protocol_mod.D2DPayload;
pub const TaskResultStatus = a2d_protocol_mod.TaskResultStatus;
pub const TaskResultContent = a2d_protocol_mod.TaskResultContent;
pub const TaskProgressContent = a2d_protocol_mod.TaskProgressContent;
pub const serializeContextRequest = a2d_protocol_mod.serializeContextRequest;
pub const serializeTaskResult = a2d_protocol_mod.serializeTaskResult;
pub const serializeTaskProgress = a2d_protocol_mod.serializeTaskProgress;
pub const WorkingMemoryDocument = memory_client_mod.WorkingMemoryDocument;
pub const WorkingMemoryUpdateRequest = memory_client_mod.WorkingMemoryUpdateRequest;
pub const WorkingMemoryUpdateResult = memory_client_mod.WorkingMemoryUpdateResult;
pub const MemoryClient = memory_client_mod.MemoryClient;
pub const SkillVisibility = skill_client_mod.SkillVisibility;
pub const SkillRecord = skill_client_mod.SkillRecord;
pub const AgentAvailableSkillsResponse = skill_client_mod.AgentAvailableSkillsResponse;
pub const SkillDetailResponse = skill_client_mod.SkillDetailResponse;
pub const StorageStsTokenRequest = skill_client_mod.StorageStsTokenRequest;
pub const StorageStsTokenResponse = skill_client_mod.StorageStsTokenResponse;
pub const SkillClient = skill_client_mod.SkillClient;
pub const ReplyTarget = reply_bridge_mod.ReplyTarget;
pub const ReplyBridge = reply_bridge_mod.ReplyBridge;
pub const MessageTracker = message_tracker_mod.MessageTracker;
pub const SendRequestFn = memory_client_mod.SendRequestFn;
pub const SendReplyFn = reply_bridge_mod.SendReplyFn;
pub const PersistRoomEventFn = reply_bridge_mod.PersistRoomEventFn;
pub const ChatMode = chat_models_mod.ChatMode;
pub const ChatOutputMode = chat_models_mod.OutputMode;
pub const ChatSingleTurnResult = chat_models_mod.SingleTurnResult;
pub const ChatContextRequesterFn = chat_local_mod.ContextRequesterFn;
pub const LocalChatExecutor = chat_local_mod.LocalChatExecutor;
pub const OnlineChatExecutor = chat_online_mod.OnlineChatExecutor;
pub const ChatReplSession = chat_repl_mod.LocalReplSession;
pub const ChatRepl = chat_repl_mod;
pub const SendRouteKind = ops_models_mod.SendRouteKind;
pub const DirectMessageResolution = ops_models_mod.DirectMessageResolution;
pub const leaseDirForCredentialsPath = chat_local_mod.leaseDirForCredentialsPath;

const std = @import("std");

test {
    _ = @import("message_tracker.zig");
}

fn expectBridgedTestPasses(filter: []const u8) !void {
    const command = try std.fmt.allocPrint(
        std.testing.allocator,
        "NULLCLAW_RUNTIME_ROOT_BRIDGE_SKIP=1 zig build test --summary all -- --test-filter {f}",
        .{std.json.fmt(filter, .{})},
    );
    defer std.testing.allocator.free(command);

    const result = try std.process.Child.run(.{
        .allocator = std.testing.allocator,
        .argv = &[_][]const u8{ "zsh", "-lc", command },
    });
    defer std.testing.allocator.free(result.stdout);
    defer std.testing.allocator.free(result.stderr);

    try std.testing.expectEqual(@as(u8, 0), result.term.Exited);
}

test "DeviceRuntimeHost emits lease mismatch and duplicate replay host coverage bridge" {
    if (std.posix.getenv("NULLCLAW_RUNTIME_ROOT_BRIDGE_SKIP") != null) return;

    try expectBridgedTestPasses("DeviceRuntimeHost emits task.accepted then task.result for task.execute");
    try expectBridgedTestPasses("DeviceRuntimeHost emits tool.accepted then tool.result for tool.execute");
    try expectBridgedTestPasses("DeviceRuntimeHost replies to capability.list with direct-callable tools");
    try expectBridgedTestPasses("DeviceRuntimeHost replies to capability.describe for a known tool");
    try expectBridgedTestPasses("DeviceRuntimeHost replies to capability.list with visible skills when requested");
    try expectBridgedTestPasses("DeviceRuntimeHost replies to capability.describe for a visible skill");
    try expectBridgedTestPasses("DeviceRuntimeHost invalidates active lease on context.invalidate");
    try expectBridgedTestPasses("tool.execute unseal_a2d_reply can emit task.progress before returning tool.result");
    try expectBridgedTestPasses("DeviceRuntimeHost rejects execution lease mismatch with protocol error");
    try expectBridgedTestPasses("DeviceRuntimeHost replays terminal reply for duplicate task.execute request");
}

fn makeLease(
    allocator: std.mem.Allocator,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    agent_id: []const u8,
    soul: []const u8,
    expires_at_ms: i64,
) !RuntimeLease {
    return .{
        .sender_user_id = try allocator.dupe(u8, sender_user_id),
        .sender_device_id = try allocator.dupe(u8, sender_device_id),
        .agent_id = try allocator.dupe(u8, agent_id),
        .lease_id = try allocator.dupe(u8, "lease-1"),
        .provider = try allocator.dupe(u8, "openai"),
        .model = try allocator.dupe(u8, "gpt-4.1"),
        .api_key = try allocator.dupe(u8, "test-key"),
        .base_url = try allocator.dupe(u8, "https://api.example.com"),
        .soul = try allocator.dupe(u8, soul),
        .sts = try allocator.dupe(u8, "{\"role\":\"device\"}"),
        .assigned_at_ms = 100,
        .expires_at_ms = expires_at_ms,
        .content_hash = try allocator.dupe(u8, "placeholder"),
    };
}

test "runtime lease hash changes when content changes" {
    const testing = std.testing;

    var lease_a = try makeLease(testing.allocator, "@alice:example.com", "device-a", "agent-a", "helpful", 200);
    defer lease_a.deinit(testing.allocator);
    var lease_b = try makeLease(testing.allocator, "@alice:example.com", "device-a", "agent-a", "very helpful", 200);
    defer lease_b.deinit(testing.allocator);

    const hash_a = try RuntimeLease.computeContentHash(testing.allocator, lease_a);
    defer testing.allocator.free(hash_a);
    const hash_b = try RuntimeLease.computeContentHash(testing.allocator, lease_b);
    defer testing.allocator.free(hash_b);

    try testing.expect(!std.mem.eql(u8, hash_a, hash_b));
}

test "lease store isolates sender contexts with same agent" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease_a = try makeLease(testing.allocator, "@alice:example.com", "device-a", "agent-a", "helpful", std.time.milliTimestamp() + 60_000);
    defer lease_a.deinit(testing.allocator);
    var lease_b = try makeLease(testing.allocator, "@bob:example.com", "device-b", "agent-a", "helpful", std.time.milliTimestamp() + 60_000);
    defer lease_b.deinit(testing.allocator);

    _ = try store.save(lease_a);
    _ = try store.save(lease_b);

    var loaded_a = try store.load(testing.allocator, lease_a.key(), std.time.milliTimestamp());
    try testing.expect(loaded_a != null);
    defer if (loaded_a) |*value| value.deinit(testing.allocator);

    var loaded_b = try store.load(testing.allocator, lease_b.key(), std.time.milliTimestamp());
    try testing.expect(loaded_b != null);
    defer if (loaded_b) |*value| value.deinit(testing.allocator);

    try testing.expectEqualStrings("@alice:example.com", loaded_a.?.sender_user_id);
    try testing.expectEqualStrings("device-a", loaded_a.?.sender_device_id);
    try testing.expectEqualStrings("agent-a", loaded_a.?.agent_id);

    try testing.expectEqualStrings("@bob:example.com", loaded_b.?.sender_user_id);
    try testing.expectEqualStrings("device-b", loaded_b.?.sender_device_id);
    try testing.expectEqualStrings("agent-a", loaded_b.?.agent_id);
}

test "lease store round trips lease storage" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var runtime_lease = try makeLease(testing.allocator, "@alice:example.com", "device-a", "agent-a", "helpful", std.time.milliTimestamp() + 60_000);
    defer runtime_lease.deinit(testing.allocator);

    const expected_hash = try RuntimeLease.computeContentHash(testing.allocator, runtime_lease);
    defer testing.allocator.free(expected_hash);

    _ = try store.save(runtime_lease);
    var loaded = try store.load(testing.allocator, runtime_lease.key(), std.time.milliTimestamp());
    try testing.expect(loaded != null);
    defer if (loaded) |*value| value.deinit(testing.allocator);

    try testing.expectEqualStrings("agent-a", loaded.?.agent_id);
    try testing.expectEqualStrings("openai", loaded.?.provider);
    try testing.expectEqualStrings("gpt-4.1", loaded.?.model);
    try testing.expectEqualStrings("test-key", loaded.?.api_key);
    try testing.expectEqualStrings(expected_hash, loaded.?.content_hash);
}

test "lease store prunes expired lease entries" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var runtime_lease = try makeLease(testing.allocator, "@alice:example.com", "device-a", "agent-a", "helpful", std.time.milliTimestamp() - 1);
    defer runtime_lease.deinit(testing.allocator);

    _ = try store.save(runtime_lease);
    try testing.expectEqual(@as(u64, 1), try store.pruneExpired(std.time.milliTimestamp()));

    var loaded = try store.load(testing.allocator, runtime_lease.key(), std.time.milliTimestamp());
    defer if (loaded) |*value| value.deinit(testing.allocator);
    try testing.expect(loaded == null);
}

test "lease store overwrites when content hash changes" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const lease_dir = try tmp.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(lease_dir);

    var store = try LeaseStore.init(testing.allocator, lease_dir);
    defer store.deinit();

    var lease_a = try makeLease(testing.allocator, "@alice:example.com", "device-a", "agent-a", "helpful", std.time.milliTimestamp() + 60_000);
    defer lease_a.deinit(testing.allocator);
    var lease_b = try makeLease(testing.allocator, "@alice:example.com", "device-a", "agent-a", "very helpful", lease_a.expires_at_ms + 60_000);
    defer lease_b.deinit(testing.allocator);

    const hash_a = try RuntimeLease.computeContentHash(testing.allocator, lease_a);
    defer testing.allocator.free(hash_a);
    const hash_b = try RuntimeLease.computeContentHash(testing.allocator, lease_b);
    defer testing.allocator.free(hash_b);
    try testing.expect(!std.mem.eql(u8, hash_a, hash_b));

    _ = try store.save(lease_a);
    _ = try store.save(lease_b);

    var loaded = try store.load(testing.allocator, lease_b.key(), std.time.milliTimestamp());
    try testing.expect(loaded != null);
    defer if (loaded) |*value| value.deinit(testing.allocator);

    try testing.expectEqualStrings("very helpful", loaded.?.soul.?);
    try testing.expectEqualStrings(hash_b, loaded.?.content_hash);
}

test "runtime root includes imported runtime module tests" {
    _ = runtime_spec_mod;
    _ = execution_request_mod;
    _ = execution_planner_mod;
    _ = runtime_manager_mod;
    _ = runtime_mod;
    _ = executor_mod;
    _ = tool_executor_mod;
    _ = a2d_entry_mod;
    _ = a2d_protocol_mod;
    _ = memory_client_mod;
    _ = skill_client_mod;
    _ = reply_bridge_mod;
    _ = compat_cases_mod;
    _ = message_tracker_mod;
}
