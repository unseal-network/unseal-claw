const std = @import("std");

const config_paths_mod = @import("../../config_paths.zig");
const skills_mod = @import("../../skills.zig");
const tools_mod = @import("../../tools/root.zig");
const a2d_entry_mod = @import("a2d_entry.zig");
const a2d_protocol_mod = @import("a2d_protocol.zig");
const executor_mod = @import("executor.zig");
const lease_store_mod = @import("lease_store.zig");
const message_tracker_mod = @import("message_tracker.zig");
const memory_client_mod = @import("memory_client.zig");
const reply_bridge_mod = @import("reply_bridge.zig");
const skill_client_mod = @import("skill_client.zig");
const runtime_spec_mod = @import("runtime_spec.zig");
const api_unseal_mod = @import("../matrix/api_unseal.zig");
const client_mod = @import("../matrix/client.zig");
const events_mod = @import("../matrix/events.zig");
const key_manager_mod = @import("../crypto/key_manager.zig");

const MAX_HYDRATED_ROOMS: usize = 32;
const log = std.log.scoped(.unseal_runtime);

fn buildTargetedMessagesJson(
    allocator: std.mem.Allocator,
    target_user_id: []const u8,
    target_device_id: []const u8,
    content_json: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{{{f}:{{{f}:{s}}}}}",
        .{
            std.json.fmt(target_user_id, .{}),
            std.json.fmt(target_device_id, .{}),
            content_json,
        },
    );
}

fn freeOwnedStringMap(allocator: std.mem.Allocator, map: *std.StringHashMapUnmanaged([]u8)) void {
    var iterator = map.iterator();
    while (iterator.next()) |entry| {
        allocator.free(entry.key_ptr.*);
        allocator.free(entry.value_ptr.*);
    }
    map.deinit(allocator);
    map.* = .empty;
}

fn removeOwnedString(
    allocator: std.mem.Allocator,
    map: *std.StringHashMapUnmanaged([]u8),
    key: []const u8,
) void {
    if (map.fetchRemove(key)) |entry| {
        allocator.free(@constCast(entry.key));
        allocator.free(entry.value);
    }
}

fn putOwnedString(
    allocator: std.mem.Allocator,
    map: *std.StringHashMapUnmanaged([]u8),
    key: []const u8,
    value: []const u8,
) !void {
    const owned_key = try allocator.dupe(u8, key);
    errdefer allocator.free(owned_key);
    const owned_value = try allocator.dupe(u8, value);
    errdefer allocator.free(owned_value);

    const put_result = try map.getOrPut(allocator, owned_key);
    if (put_result.found_existing) {
        allocator.free(owned_key);
        allocator.free(put_result.value_ptr.*);
        put_result.value_ptr.* = owned_value;
        return;
    }
    put_result.value_ptr.* = owned_value;
}

fn putOwnedRoomMemory(
    allocator: std.mem.Allocator,
    map: *std.StringHashMapUnmanaged([]u8),
    room_order: *std.ArrayListUnmanaged([]const u8),
    room_id: []const u8,
    value: []const u8,
) !void {
    const existing = map.contains(room_id);
    try putOwnedString(allocator, map, room_id, value);

    if (existing) {
        for (room_order.items, 0..) |existing_room_id, index| {
            if (!std.mem.eql(u8, existing_room_id, room_id)) continue;
            if (index + 1 == room_order.items.len) return;
            const touched = room_order.orderedRemove(index);
            try room_order.append(allocator, touched);
            return;
        }
        return;
    }

    const stored_room_id = for (room_order.items) |existing_room_id| {
        if (std.mem.eql(u8, existing_room_id, room_id)) break existing_room_id;
    } else map.getKey(room_id).?;
    try room_order.append(allocator, stored_room_id);

    while (room_order.items.len > MAX_HYDRATED_ROOMS) {
        const oldest_room_id = room_order.orderedRemove(0);
        if (map.fetchRemove(oldest_room_id)) |entry| {
            allocator.free(@constCast(entry.key));
            allocator.free(entry.value);
        }
    }
}

fn removeOwnedRoomMemory(
    allocator: std.mem.Allocator,
    map: *std.StringHashMapUnmanaged([]u8),
    room_order: *std.ArrayListUnmanaged([]const u8),
    room_id: []const u8,
) void {
    if (map.fetchRemove(room_id)) |entry| {
        allocator.free(@constCast(entry.key));
        allocator.free(entry.value);
    }

    var index: usize = 0;
    while (index < room_order.items.len) : (index += 1) {
        if (!std.mem.eql(u8, room_order.items[index], room_id)) continue;
        _ = room_order.orderedRemove(index);
        break;
    }
}

fn dupeOptional(allocator: std.mem.Allocator, value: ?[]const u8) !?[]u8 {
    if (value) |slice| return try allocator.dupe(u8, slice);
    return null;
}

fn toTaskResultStatus(success: bool) a2d_protocol_mod.TaskResultStatus {
    return if (success) .completed else .failed;
}

fn toToolResultStatus(success: bool) a2d_protocol_mod.ToolResultStatus {
    return if (success) .completed else .failed;
}

fn makeResponseId(allocator: std.mem.Allocator, prefix: []const u8, request_id: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}-{s}", .{ prefix, request_id });
}

fn buildErrorMeta(
    allocator: std.mem.Allocator,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
) !a2d_protocol_mod.MessageMeta {
    const request_id = envelope.id orelse return error.MissingA2DMessageId;
    const response_id = try makeResponseId(allocator, "err", request_id);
    errdefer allocator.free(response_id);
    const agent_id = try allocator.dupe(u8, envelope.agent_id orelse return error.MissingA2DAgentId);
    errdefer allocator.free(agent_id);
    const lease_id = try dupeOptional(allocator, envelope.lease_id);
    errdefer if (lease_id) |value| allocator.free(value);
    const reply_to = try allocator.dupe(u8, request_id);
    errdefer allocator.free(reply_to);
    const causation_id = try allocator.dupe(u8, request_id);
    errdefer allocator.free(causation_id);
    return .{
        .id = response_id,
        .agent_id = agent_id,
        .lease_id = lease_id,
        .ts = std.time.milliTimestamp(),
        .attempt = 1,
        .deadline_ms = null,
        .reply_to = reply_to,
        .causation_id = causation_id,
    };
}

fn buildLeaseMismatchError(
    allocator: std.mem.Allocator,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    active_lease_id: []const u8,
) !a2d_protocol_mod.ErrorContent {
    var meta = try buildErrorMeta(allocator, envelope);
    errdefer meta.deinit(allocator);
    const details_json = try std.fmt.allocPrint(
        allocator,
        "{{\"expected_lease_id\":{f},\"received_lease_id\":{f}}}",
        .{
            std.json.fmt(active_lease_id, .{}),
            std.json.fmt(envelope.lease_id orelse "", .{}),
        },
    );
    errdefer allocator.free(details_json);
    return .{
        .meta = .{
            .id = meta.id,
            .agent_id = meta.agent_id,
            .lease_id = meta.lease_id,
            .reply_to = meta.reply_to,
            .causation_id = meta.causation_id,
            .ts = meta.ts,
            .attempt = meta.attempt,
            .deadline_ms = meta.deadline_ms,
        },
        .code = "lease_mismatch",
        .message = "execution lease does not match active runtime lease",
        .retryable = true,
        .related_id = envelope.id,
        .details_json = details_json,
    };
}

fn buildReplyMeta(
    allocator: std.mem.Allocator,
    prefix: []const u8,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
) !a2d_protocol_mod.MessageMeta {
    const request_id = envelope.id orelse return error.MissingA2DMessageId;
    const response_id = try makeResponseId(allocator, prefix, request_id);
    errdefer allocator.free(response_id);
    const agent_id = try allocator.dupe(u8, envelope.agent_id orelse return error.MissingA2DAgentId);
    errdefer allocator.free(agent_id);
    const lease_id = try dupeOptional(allocator, envelope.lease_id);
    errdefer if (lease_id) |value| allocator.free(value);
    const reply_to = try allocator.dupe(u8, request_id);
    errdefer allocator.free(reply_to);
    const causation_id = try allocator.dupe(u8, request_id);
    errdefer allocator.free(causation_id);
    return .{
        .id = response_id,
        .agent_id = agent_id,
        .lease_id = lease_id,
        .ts = std.time.milliTimestamp(),
        .attempt = 1,
        .deadline_ms = null,
        .reply_to = reply_to,
        .causation_id = causation_id,
    };
}

fn buildMemoryAwarePrompt(
    allocator: std.mem.Allocator,
    prompt: []const u8,
    agent_memory: ?[]const u8,
    room_memory: ?[]const u8,
) ![]u8 {
    if (agent_memory == null and room_memory == null) return allocator.dupe(u8, prompt);

    var buffer: std.ArrayListUnmanaged(u8) = .empty;
    defer buffer.deinit(allocator);
    const writer = buffer.writer(allocator);
    if (agent_memory) |value| {
        try writer.print("[agent_working_memory]\\n{s}\\n\\n", .{value});
    }
    if (room_memory) |value| {
        try writer.print("[room_working_memory]\\n{s}\\n\\n", .{value});
    }
    try writer.writeAll(prompt);
    return buffer.toOwnedSlice(allocator);
}

fn toBorrowedSkillEntry(record: skill_client_mod.SkillRecord) tools_mod.unseal_skill_discovery.SkillCatalogEntry {
    return .{
        .id = record.id,
        .name = record.name,
        .file_hint = if (record.s3_keys) |values| if (values.len > 0) values[0] else null else null,
    };
}

fn cloneSkillEntry(
    allocator: std.mem.Allocator,
    entry: tools_mod.unseal_skill_discovery.SkillCatalogEntry,
) !tools_mod.unseal_skill_discovery.SkillCatalogEntry {
    const id = try allocator.dupe(u8, entry.id);
    errdefer allocator.free(id);
    const name = try allocator.dupe(u8, entry.name);
    errdefer allocator.free(name);
    const file_hint = if (entry.file_hint) |value| try allocator.dupe(u8, value) else null;
    errdefer if (file_hint) |value| allocator.free(value);
    return .{ .id = id, .name = name, .file_hint = file_hint };
}

fn freeSkillEntries(
    allocator: std.mem.Allocator,
    entries: []tools_mod.unseal_skill_discovery.SkillCatalogEntry,
) void {
    for (entries) |entry| {
        allocator.free(entry.id);
        allocator.free(entry.name);
        if (entry.file_hint) |value| allocator.free(value);
    }
    allocator.free(entries);
}

fn freeSkillEntriesPrefix(
    allocator: std.mem.Allocator,
    entries: []tools_mod.unseal_skill_discovery.SkillCatalogEntry,
    len: usize,
) void {
    freeSkillEntries(allocator, entries[0..len]);
}

pub const DeviceRuntimeHost = struct {
    allocator: std.mem.Allocator,
    matrix_client: *client_mod.MatrixClient,
    key_manager: ?*key_manager_mod.KeyManager,
    local_user_id: []u8,
    workspace_dir: []u8,
    lease_store: lease_store_mod.LeaseStore,
    entry: a2d_entry_mod.A2DEntry,
    executor: executor_mod.Executor,
    message_tracker: message_tracker_mod.MessageTracker,
    agent_memory_cache: std.StringHashMapUnmanaged([]u8) = .empty,
    room_memory_cache: std.StringHashMapUnmanaged([]u8) = .empty,
    room_memory_order: std.ArrayListUnmanaged([]const u8) = .empty,
    txn_counter: u64 = 0,

    pub fn init(
        allocator: std.mem.Allocator,
        matrix_client: *client_mod.MatrixClient,
        key_manager: ?*key_manager_mod.KeyManager,
        local_user_id: []const u8,
        lease_dir: []const u8,
        workspace_dir: []const u8,
    ) !*DeviceRuntimeHost {
        const host = try allocator.create(DeviceRuntimeHost);
        errdefer allocator.destroy(host);

        const owned_local_user_id = try allocator.dupe(u8, local_user_id);
        errdefer allocator.free(owned_local_user_id);

        const owned_workspace_dir = try allocator.dupe(u8, workspace_dir);
        errdefer allocator.free(owned_workspace_dir);

        var lease_store = try lease_store_mod.LeaseStore.init(allocator, lease_dir);
        errdefer lease_store.deinit();

        host.* = .{
            .allocator = allocator,
            .matrix_client = matrix_client,
            .key_manager = key_manager,
            .local_user_id = owned_local_user_id,
            .workspace_dir = owned_workspace_dir,
            .lease_store = lease_store,
            .entry = undefined,
            .executor = executor_mod.Executor.init(allocator),
            .message_tracker = message_tracker_mod.MessageTracker.init(allocator),
            .agent_memory_cache = .empty,
            .room_memory_cache = .empty,
            .room_memory_order = .empty,
            .txn_counter = 0,
        };
        host.entry = a2d_entry_mod.A2DEntry.init(&host.lease_store);
        return host;
    }

    pub fn deinit(self: *DeviceRuntimeHost) void {
        freeOwnedStringMap(self.allocator, &self.agent_memory_cache);
        freeOwnedStringMap(self.allocator, &self.room_memory_cache);
        self.room_memory_order.deinit(self.allocator);
        self.executor.deinit();
        self.message_tracker.deinit();
        self.lease_store.deinit();
        self.allocator.free(self.local_user_id);
        self.allocator.free(self.workspace_dir);
        self.allocator.destroy(self);
    }

    fn nextTxnId(self: *DeviceRuntimeHost, prefix: []const u8) ![]u8 {
        self.txn_counter += 1;
        return std.fmt.allocPrint(self.allocator, "{s}-{d}-{d}", .{
            prefix,
            std.time.nanoTimestamp(),
            self.txn_counter,
        });
    }

    fn sendToDevice(self: *DeviceRuntimeHost, target: reply_bridge_mod.ReplyTarget, message_json: []const u8) !void {
        const txn_id = try self.nextTxnId("a2d");
        defer self.allocator.free(txn_id);

        if (self.key_manager) |key_manager| {
            try key_manager.sendEncryptedToUserDevices(
                self.allocator,
                self.local_user_id,
                target.user_id,
                target.device_id,
                events_mod.EVENT_A2D,
                message_json,
                txn_id,
            );
            return;
        }

        const messages_json = try buildTargetedMessagesJson(self.allocator, target.user_id, target.device_id, message_json);
        defer self.allocator.free(messages_json);
        try self.matrix_client.sendToDevice(events_mod.EVENT_A2D, txn_id, messages_json);
    }

    fn sendContextRequest(self: *DeviceRuntimeHost, sender_user_id: []const u8, sender_device_id: []const u8, reason: []const u8) !void {
        const content_json = try a2d_protocol_mod.serializeContextRequest(self.allocator, reason);
        defer self.allocator.free(content_json);

        const txn_id = try self.nextTxnId("ctx-req");
        defer self.allocator.free(txn_id);

        if (self.key_manager) |key_manager| {
            try key_manager.sendEncryptedToUserDevices(
                self.allocator,
                self.local_user_id,
                sender_user_id,
                sender_device_id,
                events_mod.EVENT_A2D,
                content_json,
                txn_id,
            );
            return;
        }

        const messages_json = try buildTargetedMessagesJson(self.allocator, sender_user_id, sender_device_id, content_json);
        defer self.allocator.free(messages_json);
        try self.matrix_client.sendToDevice(events_mod.EVENT_A2D, txn_id, messages_json);
    }

    fn persistRoomPayload(self: *DeviceRuntimeHost, payload: *const a2d_protocol_mod.D2DPayload) !void {
        const txn_id = try self.nextTxnId("room");
        defer self.allocator.free(txn_id);

        if (self.key_manager) |key_manager| {
            const event_id = try key_manager.sendRoomEvent(
                self.allocator,
                self.local_user_id,
                payload.room_id,
                payload.event_type,
                payload.content_json,
                txn_id,
            );
            defer self.allocator.free(event_id);
            return;
        }

        const event_id = try self.matrix_client.sendRoomEvent(payload.room_id, payload.event_type, payload.content_json, txn_id);
        defer self.allocator.free(event_id);
    }

    fn apiRequest(
        ctx: *anyopaque,
        allocator: std.mem.Allocator,
        method: []const u8,
        path: []const u8,
        body_json: ?[]const u8,
    ) ![]u8 {
        const self: *DeviceRuntimeHost = @ptrCast(@alignCast(ctx));
        var api = api_unseal_mod.UnsealApiClient.init(allocator, self.matrix_client);
        return api.requestPath(method, path, body_json);
    }

    fn sendReply(
        ctx: *anyopaque,
        allocator: std.mem.Allocator,
        target: reply_bridge_mod.ReplyTarget,
        message_json: []const u8,
    ) !void {
        _ = allocator;
        const self: *DeviceRuntimeHost = @ptrCast(@alignCast(ctx));
        try self.sendToDevice(target, message_json);
    }

    fn persistRoomEvent(
        ctx: *anyopaque,
        allocator: std.mem.Allocator,
        payload: *const a2d_protocol_mod.D2DPayload,
    ) !void {
        _ = allocator;
        const self: *DeviceRuntimeHost = @ptrCast(@alignCast(ctx));
        try self.persistRoomPayload(payload);
    }

    fn memoryClient(self: *DeviceRuntimeHost) memory_client_mod.MemoryClient {
        return memory_client_mod.MemoryClient.init(self.allocator, @ptrCast(self), apiRequest);
    }

    fn skillClient(self: *DeviceRuntimeHost) skill_client_mod.SkillClient {
        return skill_client_mod.SkillClient.init(self.allocator, @ptrCast(self), apiRequest);
    }

    fn hydrateAgentWorkingMemory(self: *DeviceRuntimeHost, agent_id: []const u8) !void {
        var client = self.memoryClient();
        var document = try client.getAgentWorkingMemory(agent_id);
        defer document.deinit(self.allocator);
        if (document.working_memory) |value| {
            try putOwnedString(self.allocator, &self.agent_memory_cache, agent_id, value);
        } else {
            removeOwnedString(self.allocator, &self.agent_memory_cache, agent_id);
        }
    }

    fn hydrateRoomWorkingMemory(self: *DeviceRuntimeHost, room_id: []const u8) !void {
        var client = self.memoryClient();
        var document = try client.getRoomWorkingMemory(room_id);
        defer document.deinit(self.allocator);
        if (document.working_memory) |value| {
            try putOwnedRoomMemory(self.allocator, &self.room_memory_cache, &self.room_memory_order, room_id, value);
        } else {
            removeOwnedRoomMemory(self.allocator, &self.room_memory_cache, &self.room_memory_order, room_id);
        }
    }

    fn buildCloudSkillEntries(self: *DeviceRuntimeHost, agent_id: []const u8) ![]tools_mod.unseal_skill_discovery.SkillCatalogEntry {
        var client = self.skillClient();
        var response = try client.listAgentAvailableSkills(agent_id);
        defer response.deinit(self.allocator);

        const entries = try self.allocator.alloc(tools_mod.unseal_skill_discovery.SkillCatalogEntry, response.skills.len);
        var initialized: usize = 0;
        errdefer freeSkillEntriesPrefix(self.allocator, entries, initialized);
        for (response.skills, 0..) |skill, index| {
            entries[index] = try cloneSkillEntry(self.allocator, toBorrowedSkillEntry(skill));
            initialized += 1;
        }
        return entries;
    }

    fn buildLocalSkillEntries(self: *DeviceRuntimeHost) ![]tools_mod.unseal_skill_discovery.SkillCatalogEntry {
        const community_base: ?[]u8 = config_paths_mod.defaultConfigDir(self.allocator) catch null;
        defer if (community_base) |value| self.allocator.free(value);

        const visible_skills = if (community_base) |base|
            skills_mod.listSkillsMerged(self.allocator, base, self.workspace_dir, null) catch try self.allocator.alloc(skills_mod.Skill, 0)
        else
            skills_mod.listSkills(self.allocator, self.workspace_dir, null) catch try self.allocator.alloc(skills_mod.Skill, 0);
        defer skills_mod.freeSkills(self.allocator, visible_skills);

        const entries = try self.allocator.alloc(tools_mod.unseal_skill_discovery.SkillCatalogEntry, visible_skills.len);
        var initialized: usize = 0;
        errdefer freeSkillEntriesPrefix(self.allocator, entries, initialized);
        for (visible_skills, 0..) |skill, index| {
            entries[index] = try cloneSkillEntry(self.allocator, .{
                .id = skill.name,
                .name = skill.name,
                .file_hint = if (skill.path.len > 0) skill.path else null,
            });
            initialized += 1;
        }
        return entries;
    }

    fn cloneConversationRequestWithPrompt(
        self: *DeviceRuntimeHost,
        request: *const a2d_entry_mod.ExecutionOutcome,
        prompt: []const u8,
    ) !a2d_entry_mod.ExecutionOutcome {
        var next = a2d_entry_mod.ExecutionOutcome{
            .runtime_spec = try request.runtime_spec.clone(self.allocator),
            .execution_request = try request.execution_request.clone(self.allocator),
            .transport_context = if (request.transport_context) |value| .{
                .event_type = try self.allocator.dupe(u8, value.event_type),
                .content_json = try self.allocator.dupe(u8, value.content_json),
            } else null,
        };
        errdefer next.deinit(self.allocator);

        self.allocator.free(next.execution_request.payload.conversational_turn.prompt);
        next.execution_request.payload.conversational_turn.prompt = try self.allocator.dupe(u8, prompt);
        return next;
    }

    fn executeTask(
        self: *DeviceRuntimeHost,
        execution: *const a2d_entry_mod.ExecutionOutcome,
        tracker_agent_id: ?[]const u8,
        tracker_message_id: ?[]const u8,
    ) !void {
        const agent_memory = self.agent_memory_cache.get(execution.execution_request.agent_id);
        const room_memory = if (execution.execution_request.room_id) |room_id| blk: {
            self.hydrateRoomWorkingMemory(room_id) catch |err| {
                log.warn("unseal_runtime: room working memory hydrate failed for {s}: {}", .{ room_id, err });
            };
            break :blk self.room_memory_cache.get(room_id);
        } else null;

        const enriched_prompt = try buildMemoryAwarePrompt(
            self.allocator,
            execution.execution_request.payload.conversational_turn.prompt,
            agent_memory,
            room_memory,
        );
        defer self.allocator.free(enriched_prompt);

        var enriched = try self.cloneConversationRequestWithPrompt(execution, enriched_prompt);
        defer enriched.deinit(self.allocator);

        var result = try self.executor.executeConversationTurn(enriched.runtime_spec, enriched.execution_request);
        defer result.deinit();

        const task_id = execution.execution_request.payload.conversational_turn.task_id orelse tracker_message_id orelse "task";
        const reply_target: reply_bridge_mod.ReplyTarget = .{
            .user_id = execution.execution_request.sender_user_id,
            .device_id = execution.execution_request.sender_device_id,
        };
        var bridge = reply_bridge_mod.ReplyBridge.init(
            self.allocator,
            @ptrCast(self),
            sendReply,
            persistRoomEvent,
        );
        const reply_content: a2d_protocol_mod.TaskResultContent = .{
            .task_id = task_id,
            .status = .completed,
            .message = result.assistant_output,
            .err = null,
        };
        try bridge.sendTaskResult(reply_target, reply_content);
        if (tracker_agent_id) |agent_id| {
            if (tracker_message_id) |message_id| {
                const reply_json = try a2d_protocol_mod.serializeTaskResult(self.allocator, reply_content);
                defer self.allocator.free(reply_json);
                try self.message_tracker.recordTerminalReply(
                    execution.execution_request.sender_user_id,
                    execution.execution_request.sender_device_id,
                    agent_id,
                    message_id,
                    reply_json,
                );
            }
        }
    }

    fn executeTool(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        execution: *const a2d_entry_mod.ExecutionOutcome,
        tracker_agent_id: ?[]const u8,
        tracker_message_id: ?[]const u8,
    ) !void {
        const cloud_skills = try self.buildCloudSkillEntries(execution.execution_request.agent_id);
        defer freeSkillEntries(self.allocator, cloud_skills);
        const local_skills = try self.buildLocalSkillEntries();
        defer freeSkillEntries(self.allocator, local_skills);

        var bridge = reply_bridge_mod.ReplyBridge.init(
            self.allocator,
            @ptrCast(self),
            sendReply,
            persistRoomEvent,
        );
        const tools = try tools_mod.allTools(self.allocator, self.workspace_dir, .{
            .unseal_reply_bridge = &bridge,
            .unseal_cloud_skills = cloud_skills,
            .unseal_local_skills = local_skills,
        });
        defer tools_mod.deinitTools(self.allocator, tools);

        var result = try self.executor.executeDelegatedTask(tools_mod, execution.runtime_spec, execution.execution_request, tools);
        defer result.deinit();

        const call_id = execution.execution_request.payload.tool_call.call_id orelse execution.execution_request.payload.tool_call.tool_name;
        const reply_target: reply_bridge_mod.ReplyTarget = .{
            .user_id = execution.execution_request.sender_user_id,
            .device_id = execution.execution_request.sender_device_id,
        };
        var meta = try buildReplyMeta(self.allocator, "tool-result", envelope);
        defer meta.deinit(self.allocator);
        const reply_content: a2d_protocol_mod.ToolResultContent = .{
            .meta = .{
                .id = meta.id,
                .agent_id = meta.agent_id,
                .lease_id = meta.lease_id,
                .reply_to = meta.reply_to,
                .causation_id = meta.causation_id,
                .ts = meta.ts,
                .attempt = meta.attempt,
                .deadline_ms = meta.deadline_ms,
            },
            .call_id = call_id,
            .status = toToolResultStatus(result.success),
            .output_text = if (result.success) result.output else null,
            .structured_output = null,
            .error_code = if (!result.success) "tool_execution_failed" else null,
            .error_message = if (!result.success) result.output else null,
        };
        try bridge.sendToolResult(reply_target, reply_content);
        if (tracker_agent_id) |agent_id| {
            if (tracker_message_id) |message_id| {
                const reply_json = try a2d_protocol_mod.serializeToolResult(self.allocator, reply_content);
                defer self.allocator.free(reply_json);
                try self.message_tracker.recordTerminalReply(
                    execution.execution_request.sender_user_id,
                    execution.execution_request.sender_device_id,
                    agent_id,
                    message_id,
                    reply_json,
                );
            }
        }

        if (execution.transport_context) |transport| {
            const room_id = execution.execution_request.room_id orelse return;
            var payload = a2d_protocol_mod.D2DPayload{
                .room_id = try self.allocator.dupe(u8, room_id),
                .event_type = try self.allocator.dupe(u8, transport.event_type),
                .content_json = try self.allocator.dupe(u8, transport.content_json),
            };
            defer payload.deinit(self.allocator);
            try bridge.persistRoomPayload(&payload);
        }
    }

    fn sendAcceptedReply(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
    ) !void {
        const agent_id = envelope.agent_id orelse return;
        const message_id = envelope.id orelse return;

        var meta = try buildReplyMeta(
            self.allocator,
            switch (envelope.msgtype) {
                .task_execute => "task-accepted",
                .tool_execute => "tool-accepted",
                else => return,
            },
            envelope,
        );
        defer meta.deinit(self.allocator);

        const target: reply_bridge_mod.ReplyTarget = .{
            .user_id = sender_user_id,
            .device_id = sender_device_id,
        };
        var bridge = reply_bridge_mod.ReplyBridge.init(
            self.allocator,
            @ptrCast(self),
            sendReply,
            persistRoomEvent,
        );

        const accepted_json = switch (envelope.msgtype) {
            .task_execute => blk: {
                var content_value = try a2d_protocol_mod.parseTaskExecuteContent(self.allocator, envelope.inner_content_json);
                defer content_value.deinit(self.allocator);
                const task_id = if (content_value.task_id) |value| value else message_id;
                const content: a2d_protocol_mod.TaskAcceptedContent = .{
                    .meta = .{
                        .id = meta.id,
                        .agent_id = meta.agent_id,
                        .lease_id = meta.lease_id,
                        .reply_to = meta.reply_to,
                        .causation_id = meta.causation_id,
                        .ts = meta.ts,
                        .attempt = meta.attempt,
                    },
                    .task_id = task_id,
                };
                try bridge.sendTaskAccepted(target, content);
                break :blk try a2d_protocol_mod.serializeTaskAccepted(self.allocator, content);
            },
            .tool_execute => blk: {
                var content_value = try a2d_protocol_mod.parseToolExecuteContent(self.allocator, envelope.inner_content_json);
                defer content_value.deinit(self.allocator);
                const call_id = content_value.call_id;
                const content: a2d_protocol_mod.ToolAcceptedContent = .{
                    .meta = .{
                        .id = meta.id,
                        .agent_id = meta.agent_id,
                        .lease_id = meta.lease_id,
                        .reply_to = meta.reply_to,
                        .causation_id = meta.causation_id,
                        .ts = meta.ts,
                        .attempt = meta.attempt,
                    },
                    .call_id = call_id,
                };
                try bridge.sendToolAccepted(target, content);
                break :blk try a2d_protocol_mod.serializeToolAccepted(self.allocator, content);
            },
            else => return,
        };
        defer self.allocator.free(accepted_json);
        try self.message_tracker.recordAcceptedReply(
            sender_user_id,
            sender_device_id,
            agent_id,
            message_id,
            accepted_json,
        );
    }

    pub fn handleVerifiedA2D(
        self: *DeviceRuntimeHost,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        content_json: []const u8,
        now_ms: i64,
    ) !void {
        var envelope = try a2d_protocol_mod.parseEnvelope(self.allocator, content_json);
        defer envelope.deinit(self.allocator);

        switch (envelope.msgtype) {
            .task_execute, .tool_execute => {
                const tracker_agent_id = envelope.agent_id;
                const tracker_message_id = envelope.id;
                if (tracker_agent_id) |agent_id| {
                    if (tracker_message_id) |message_id| {
                        if (self.message_tracker.lookup(sender_user_id, sender_device_id, agent_id, message_id)) |replay| {
                            switch (replay.state) {
                                .terminal_reply, .accepted => {
                                    try self.sendToDevice(.{
                                        .user_id = sender_user_id,
                                        .device_id = sender_device_id,
                                    }, replay.message_json.?);
                                },
                            }
                            return;
                        }
                    }
                }

                var active_lease = try self.lease_store.loadActiveForSender(
                    self.allocator,
                    sender_user_id,
                    sender_device_id,
                    now_ms,
                );
                defer if (active_lease) |*value| value.deinit(self.allocator);

                if (active_lease) |lease| {
                    if (envelope.lease_id) |lease_id| {
                        if (!std.mem.eql(u8, lease.lease_id, lease_id)) {
                            var bridge = reply_bridge_mod.ReplyBridge.init(
                                self.allocator,
                                @ptrCast(self),
                                sendReply,
                                persistRoomEvent,
                            );
                            const error_content = try buildLeaseMismatchError(self.allocator, &envelope, lease.lease_id);
                            defer self.allocator.free(error_content.meta.id);
                            defer self.allocator.free(error_content.meta.agent_id);
                            if (error_content.meta.lease_id) |value| self.allocator.free(value);
                            if (error_content.meta.reply_to) |value| self.allocator.free(value);
                            if (error_content.meta.causation_id) |value| self.allocator.free(value);
                            self.allocator.free(error_content.details_json.?);

                            const reply_json = try a2d_protocol_mod.serializeError(self.allocator, error_content);
                            defer self.allocator.free(reply_json);
                            try bridge.sendError(.{
                                .user_id = sender_user_id,
                                .device_id = sender_device_id,
                            }, error_content);
                            if (tracker_agent_id) |agent_id| {
                                if (tracker_message_id) |message_id| {
                                    try self.message_tracker.recordTerminalReply(
                                        sender_user_id,
                                        sender_device_id,
                                        agent_id,
                                        message_id,
                                        reply_json,
                                    );
                                }
                            }
                            return;
                        }
                    }

                    try self.sendAcceptedReply(&envelope, sender_user_id, sender_device_id);
                    if (tracker_agent_id) |agent_id| {
                        if (tracker_message_id) |message_id| {
                            errdefer self.message_tracker.clearAccepted(sender_user_id, sender_device_id, agent_id, message_id);
                        }
                    }
                }
            },
            else => {},
        }

        var outcome = try self.entry.handle(
            self.allocator,
            .{
                .sender_user_id = sender_user_id,
                .sender_device_id = sender_device_id,
            },
            content_json,
            now_ms,
        );
        defer outcome.deinit(self.allocator);

        switch (outcome) {
            .lease_assigned => |lease| {
                self.hydrateAgentWorkingMemory(lease.agent_id) catch |err| {
                    log.warn("unseal_runtime: agent working memory hydrate failed for {s}: {}", .{ lease.agent_id, err });
                };
                var active_lease = (try self.lease_store.loadActiveForSender(
                    self.allocator,
                    sender_user_id,
                    sender_device_id,
                    now_ms,
                )) orelse return error.MissingActiveLeaseAfterAssign;
                defer active_lease.deinit(self.allocator);

                var spec = try runtime_spec_mod.RuntimeSpec.fromLease(self.allocator, active_lease);
                defer spec.deinit(self.allocator);
                try self.executor.warmRuntime(spec, sender_user_id, sender_device_id, lease.agent_id);
                log.info("unseal_runtime: runtime warmed for {s} via {s}/{s}", .{ lease.agent_id, sender_user_id, sender_device_id });
            },
            .context_request_needed => |value| {
                try self.sendContextRequest(value.sender_user_id, value.sender_device_id, value.reason);
            },
            .execution_ready => |execution| switch (execution.execution_request.mode) {
                .conversational_turn => try self.executeTask(&execution, envelope.agent_id, envelope.id),
                .tool_call => try self.executeTool(&envelope, &execution, envelope.agent_id, envelope.id),
            },
        }
    }
};

const testing = std.testing;

const RecordedRequest = struct {
    allocator: std.mem.Allocator,
    method: ?[]u8 = null,
    url: ?[]u8 = null,
    body: ?[]u8 = null,

    fn deinit(self: *RecordedRequest) void {
        if (self.method) |value| self.allocator.free(value);
        if (self.url) |value| self.allocator.free(value);
        if (self.body) |value| self.allocator.free(value);
        self.* = .{ .allocator = self.allocator };
    }
};

const TestTransportState = struct {
    allocator: std.mem.Allocator,
    agent_memory_response: []const u8 = "{\"workingMemory\":\"agent memory\"}",
    room_memory_response: []const u8 = "{\"workingMemory\":\"room memory\"}",
    skill_list_response: []const u8 = "{\"skills\":[]}",
    room_event_response: []const u8 = "{\"event_id\":\"$room-event\"}",
    agent_memory_request: RecordedRequest,
    room_memory_request: RecordedRequest,
    skill_list_request: RecordedRequest,
    send_to_device_request: RecordedRequest,
    send_to_device_history: std.ArrayListUnmanaged([]u8) = .empty,
    room_event_request: RecordedRequest,
    agent_memory_fetch_count: usize = 0,
    room_memory_fetch_count: usize = 0,
    skill_list_fetch_count: usize = 0,
    send_to_device_count: usize = 0,
    room_event_count: usize = 0,

    fn init(allocator: std.mem.Allocator) TestTransportState {
        return .{
            .allocator = allocator,
            .agent_memory_request = .{ .allocator = allocator },
            .room_memory_request = .{ .allocator = allocator },
            .skill_list_request = .{ .allocator = allocator },
            .send_to_device_request = .{ .allocator = allocator },
            .room_event_request = .{ .allocator = allocator },
        };
    }

    fn deinit(self: *TestTransportState) void {
        self.agent_memory_request.deinit();
        self.room_memory_request.deinit();
        self.skill_list_request.deinit();
        self.send_to_device_request.deinit();
        for (self.send_to_device_history.items) |body| self.allocator.free(body);
        self.send_to_device_history.deinit(self.allocator);
        self.room_event_request.deinit();
    }
};

const SentReply = struct {
    msgtype: []u8,
    error_code: ?[]u8 = null,

    fn deinit(self: *SentReply, allocator: std.mem.Allocator) void {
        allocator.free(self.msgtype);
        if (self.error_code) |value| allocator.free(value);
    }
};

const DeviceHostFixture = struct {
    allocator: std.mem.Allocator,
    tmp_dir: std.testing.TmpDir,
    state: TestTransportState,
    matrix_client: client_mod.MatrixClient,
    host: *DeviceRuntimeHost,
    dir_path: []u8,

    fn init(allocator: std.mem.Allocator) !DeviceHostFixture {
        var temp_dir = testing.tmpDir(.{});
        const dir_path = try temp_dir.dir.realpathAlloc(allocator, ".");
        errdefer allocator.free(dir_path);

        var state = TestTransportState.init(allocator);
        errdefer state.deinit();
        test_transport_state = &state;
        errdefer test_transport_state = null;

        const matrix_client = client_mod.MatrixClient.init(
            allocator,
            "https://matrix.example.com",
            "test-token",
            "DEVICE",
            captureTransport,
        );

        const host = try makeHost(allocator, @constCast(&matrix_client), dir_path, dir_path);
        errdefer host.deinit();

        return .{
            .allocator = allocator,
            .tmp_dir = temp_dir,
            .state = state,
            .matrix_client = matrix_client,
            .host = host,
            .dir_path = dir_path,
        };
    }

    fn deinit(self: *DeviceHostFixture) void {
        self.host.deinit();
        self.state.deinit();
        self.allocator.free(self.dir_path);
        self.tmp_dir.cleanup();
        test_transport_state = null;
    }

    fn installLease(self: *DeviceHostFixture, lease_id: []const u8) !void {
        const context_assign_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"v\":1,\"msgtype\":\"context.assign\",\"id\":\"assign-1\",\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":1,\"attempt\":1,\"content\":{{\"agent\":{{\"id\":\"agent-a\",\"apiKey\":\"sk-test\",\"baseUrl\":\"https://api.example.com\",\"provider\":\"openai\",\"model\":\"gpt-4.1\"}},\"soul\":\"Be helpful.\",\"expires_at\":\"2026-04-07T12:30:00Z\"}}}}",
            .{std.json.fmt(lease_id, .{})},
        );
        defer self.allocator.free(context_assign_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", context_assign_json, 1_700_000_000_000);
    }

    fn handleTaskExecuteWithLease(self: *DeviceHostFixture, lease_id: []const u8) !SentReply {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        for (self.state.send_to_device_history.items) |body| self.allocator.free(body);
        self.state.send_to_device_history.clearRetainingCapacity();

        const task_execute_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"v\":1,\"msgtype\":\"task.execute\",\"id\":\"req-1\",\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":2,\"attempt\":1,\"content\":{{\"taskId\":\"task-1\",\"prompt\":\"hello\"}}}}",
            .{std.json.fmt(lease_id, .{})},
        );
        defer self.allocator.free(task_execute_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", task_execute_json, 1_700_000_000_001);

        const body = self.state.send_to_device_request.body orelse return error.MissingSendBody;
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, body, .{});
        defer parsed.deinit();
        const root = parsed.value.object;
        const messages = root.get("messages").?.object;
        var user_it = messages.iterator();
        const user_entry = user_it.next() orelse return error.MissingUserEntry;
        const devices = user_entry.value_ptr.object;
        var device_it = devices.iterator();
        const device_entry = device_it.next() orelse return error.MissingDeviceEntry;
        const payload = device_entry.value_ptr.object;
        const msgtype = try self.allocator.dupe(u8, payload.get("msgtype").?.string);
        errdefer self.allocator.free(msgtype);
        const content = payload.get("content").?.object;
        const error_code = if (content.get("code")) |value|
            try self.allocator.dupe(u8, value.string)
        else
            null;
        return .{
            .msgtype = msgtype,
            .error_code = error_code,
        };
    }

    fn handleTaskExecuteRaw(self: *DeviceHostFixture, lease_id: []const u8, request_id: []const u8) !void {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        for (self.state.send_to_device_history.items) |body| self.allocator.free(body);
        self.state.send_to_device_history.clearRetainingCapacity();

        const task_execute_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"v\":1,\"msgtype\":\"task.execute\",\"id\":{f},\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":2,\"attempt\":1,\"content\":{{\"taskId\":\"task-1\",\"prompt\":\"hello\"}}}}",
            .{ std.json.fmt(request_id, .{}), std.json.fmt(lease_id, .{}) },
        );
        defer self.allocator.free(task_execute_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", task_execute_json, 1_700_000_000_001);
    }
};

var test_transport_state: ?*TestTransportState = null;

fn captureRequest(record: *RecordedRequest, req: client_mod.HttpRequest) !void {
    if (record.method) |value| record.allocator.free(value);
    if (record.url) |value| record.allocator.free(value);
    if (record.body) |value| record.allocator.free(value);

    record.method = try record.allocator.dupe(u8, req.method);
    record.url = try record.allocator.dupe(u8, req.url);
    record.body = if (req.body) |body| try record.allocator.dupe(u8, body) else null;
}

fn captureTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    const state = test_transport_state orelse return error.MissingCaptureState;

    if (std.mem.indexOf(u8, req.url, "/available-skills") != null) {
        state.skill_list_fetch_count += 1;
        try captureRequest(&state.skill_list_request, req);
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.skill_list_response),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/chatbot/v1/agents/") != null and std.mem.indexOf(u8, req.url, "/working-memory") != null) {
        state.agent_memory_fetch_count += 1;
        try captureRequest(&state.agent_memory_request, req);
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.agent_memory_response),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/chatbot/v1/rooms/") != null and std.mem.indexOf(u8, req.url, "/working-memory") != null) {
        state.room_memory_fetch_count += 1;
        try captureRequest(&state.room_memory_request, req);
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.room_memory_response),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/sendToDevice/") != null) {
        state.send_to_device_count += 1;
        try captureRequest(&state.send_to_device_request, req);
        if (req.body) |body| try state.send_to_device_history.append(state.allocator, try state.allocator.dupe(u8, body));
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/rooms/") != null and std.mem.indexOf(u8, req.url, "/send/") != null) {
        state.room_event_count += 1;
        try captureRequest(&state.room_event_request, req);
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.room_event_response),
        };
    }

    return error.UnexpectedTransportRequest;
}

fn extractA2DMsgtypeFromSendBody(allocator: std.mem.Allocator, body: []const u8) ![]u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    const messages = root.get("messages").?.object;
    var user_it = messages.iterator();
    const user_entry = user_it.next() orelse return error.MissingUserEntry;
    const devices = user_entry.value_ptr.object;
    var device_it = devices.iterator();
    const device_entry = device_it.next() orelse return error.MissingDeviceEntry;
    const payload = device_entry.value_ptr.object;
    return try allocator.dupe(u8, payload.get("msgtype").?.string);
}

fn makeHost(
    allocator: std.mem.Allocator,
    matrix_client: *client_mod.MatrixClient,
    lease_dir: []const u8,
    workspace_dir: []const u8,
) !*DeviceRuntimeHost {
    return try DeviceRuntimeHost.init(allocator, matrix_client, null, "@local:example.com", lease_dir, workspace_dir);
}

fn writeLocalSkillFixture(workspace_dir: []const u8, skill_name: []const u8) !void {
    const skill_dir = try std.fs.path.join(std.testing.allocator, &.{ workspace_dir, "skills", skill_name });
    defer std.testing.allocator.free(skill_dir);
    try std.fs.cwd().makePath(skill_dir);

    const skill_md_path = try std.fs.path.join(std.testing.allocator, &.{ skill_dir, "SKILL.md" });
    defer std.testing.allocator.free(skill_md_path);
    var file = try std.fs.createFileAbsolute(skill_md_path, .{});
    defer file.close();
    try file.writeAll(
        \\---
        \\name: local-helper
        \\description: Local helper skill
        \\---
        \\
        \\Use this local helper.
    );
}

test "context.assign hydrates agent working memory cache" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try temp_dir.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    test_transport_state = &state;
    defer test_transport_state = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    const content_json =
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ;

    try host.handleVerifiedA2D("@alice:example.com", "device-a", content_json, 1_700_000_000_000);

    try testing.expectEqual(@as(usize, 1), state.agent_memory_fetch_count);
    try testing.expectEqualStrings("GET", state.agent_memory_request.method.?);
    try testing.expectEqualStrings("https://matrix.example.com/chatbot/v1/agents/agent-a/working-memory", state.agent_memory_request.url.?);
    try testing.expectEqualStrings("agent memory", host.agent_memory_cache.get("agent-a").?);
}

test "context.assign clears stale agent working memory when cloud returns null" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try temp_dir.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    test_transport_state = &state;
    defer test_transport_state = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    const initial_assign =
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", initial_assign, 1_700_000_000_000);
    try testing.expectEqualStrings("agent memory", host.agent_memory_cache.get("agent-a").?);

    state.agent_memory_response = "{\"workingMemory\":null}";
    const refreshed_assign =
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:31:00Z"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", refreshed_assign, 1_700_000_001_000);

    try testing.expect(host.agent_memory_cache.get("agent-a") == null);
}

test "task.execute includes agent and room memory in prompt" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try temp_dir.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    test_transport_state = &state;
    defer test_transport_state = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    const context_assign_json =
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", context_assign_json, 1_700_000_000_000);

    const task_execute_json =
        \\{"msgtype":"task.execute","content":{"taskId":"task-1","prompt":"Summarize the repo","d2d_payload":{"room_id":"!room:hs","event_type":"m.room.message","content":{"body":"reply"}}}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", task_execute_json, 1_700_000_000_500);

    try testing.expectEqual(@as(usize, 1), state.room_memory_fetch_count);
    try testing.expectEqualStrings("GET", state.room_memory_request.method.?);
    try testing.expectEqualStrings("https://matrix.example.com/chatbot/v1/rooms/%21room%3Ahs/working-memory", state.room_memory_request.url.?);

    var outcome = try host.entry.handle(
        testing.allocator,
        .{ .sender_user_id = "@alice:example.com", .sender_device_id = "device-a" },
        task_execute_json,
        1_700_000_000_500,
    );
    defer outcome.deinit(testing.allocator);

    const execution = switch (outcome) {
        .execution_ready => |value| value,
        else => return error.UnexpectedOutcome,
    };
    const prompt = try buildMemoryAwarePrompt(
        testing.allocator,
        execution.execution_request.payload.conversational_turn.prompt,
        host.agent_memory_cache.get("agent-a"),
        host.room_memory_cache.get("!room:hs"),
    );
    defer testing.allocator.free(prompt);

    var cloned = try host.cloneConversationRequestWithPrompt(&execution, prompt);
    defer cloned.deinit(testing.allocator);

    var result = try host.executor.executeConversationTurn(cloned.runtime_spec, cloned.execution_request);
    defer result.deinit();

    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "[agent_working_memory]"));
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "agent memory"));
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "[room_working_memory]"));
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "room memory"));
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "Summarize the repo"));
}

test "DeviceRuntimeHost emits tool.accepted then tool.result for tool.execute" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try temp_dir.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    test_transport_state = &state;
    defer test_transport_state = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    const context_assign_json =
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", context_assign_json, 1_700_000_000_000);

    const tool_execute_json =
        \\{"msgtype":"tool.execute","content":{"callId":"call-1","toolName":"calculator","arguments":{"operation":"add","values":[1,2]},"d2d_payload":{"room_id":"!room:hs","event_type":"m.room.message","content":{"body":"persist me"}}}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", tool_execute_json, 1_700_000_000_500);

    try testing.expectEqual(@as(usize, 1), state.skill_list_fetch_count);
    try testing.expectEqual(@as(usize, 2), state.send_to_device_count);
    try testing.expectEqual(@as(usize, 1), state.room_event_count);
    try testing.expectEqualStrings("PUT", state.send_to_device_request.method.?);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_request.url.?, "/sendToDevice/") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_request.body.?, "\"tool.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_request.body.?, "\"call-1\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_request.body.?, "\"completed\"") != null);

    try testing.expectEqual(@as(usize, 2), state.send_to_device_history.items.len);
    const first_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[0]);
    defer testing.allocator.free(first_msgtype);
    const second_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[1]);
    defer testing.allocator.free(second_msgtype);
    try testing.expectEqualStrings("tool.accepted", first_msgtype);
    try testing.expectEqualStrings("tool.result", second_msgtype);

    try testing.expectEqualStrings("PUT", state.room_event_request.method.?);
    try testing.expect(std.mem.indexOf(u8, state.room_event_request.url.?, "/rooms/%21room%3Ahs/send/m.room.message/") != null);
    try testing.expectEqualStrings("{\"body\":\"persist me\"}", state.room_event_request.body.?);
}

test "DeviceRuntimeHost emits task.accepted then task.result for task.execute" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleTaskExecuteRaw("lease-current", "req-1");

    try testing.expectEqual(@as(usize, 2), fixture.state.send_to_device_count);
    try testing.expectEqual(@as(usize, 2), fixture.state.send_to_device_history.items.len);

    const first_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, fixture.state.send_to_device_history.items[0]);
    defer testing.allocator.free(first_msgtype);
    const second_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, fixture.state.send_to_device_history.items[1]);
    defer testing.allocator.free(second_msgtype);

    try testing.expectEqualStrings("task.accepted", first_msgtype);
    try testing.expectEqualStrings("task.result", second_msgtype);
}

test "tool.execute skill discovery merges cloud and local catalogs" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try temp_dir.dir.realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["cloud/docs.md"]}]}
    ;
    test_transport_state = &state;
    defer test_transport_state = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    const context_assign_json =
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", context_assign_json, 1_700_000_000_000);

    const tool_execute_json =
        \\{"msgtype":"tool.execute","content":{"callId":"call-2","toolName":"unseal_skill_discovery","arguments":{}}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", tool_execute_json, 1_700_000_000_500);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.send_to_device_request.body.?, .{});
    defer parsed.deinit();
    const outer_messages = parsed.value.object.get("messages").?.object;
    const user_object = outer_messages.get("@alice:example.com").?.object;
    const device_message = user_object.get("device-a").?.object;
    const message_content = device_message.get("content").?.object;
    const payload_json = message_content.get("message").?.string;

    try testing.expect(std.mem.indexOf(u8, payload_json, "\"cloud-docs\"") != null);
    try testing.expect(std.mem.indexOf(u8, payload_json, "\"local-helper\"") != null);
    try testing.expect(std.mem.indexOf(u8, payload_json, "\"origin\":\"cloud\"") != null);
    try testing.expect(std.mem.indexOf(u8, payload_json, "\"origin\":\"local\"") != null);
}

test "DeviceRuntimeHost rejects execution lease mismatch with protocol error" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    var reply = try fixture.handleTaskExecuteWithLease("lease-other");
    defer reply.deinit(testing.allocator);

    try testing.expectEqualStrings("error", reply.msgtype);
    try testing.expectEqualStrings("lease_mismatch", reply.error_code.?);
}

test "DeviceRuntimeHost replays terminal reply for duplicate task.execute request" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleTaskExecuteRaw("lease-current", "req-1");

    try testing.expectEqual(@as(usize, 2), fixture.state.send_to_device_count);
    const first_body = try testing.allocator.dupe(u8, fixture.state.send_to_device_request.body.?);
    defer testing.allocator.free(first_body);
    try testing.expect(std.mem.indexOf(u8, first_body, "\"task.result\"") != null);

    try fixture.handleTaskExecuteRaw("lease-current", "req-1");

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_count);
    try testing.expectEqualStrings(first_body, fixture.state.send_to_device_request.body.?);
}

test "DeviceRuntimeHost clears accepted replay when execution fails before terminal reply" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");

    const malformed_task_execute_json =
        \\{"v":1,"msgtype":"task.execute","id":"req-bad","agent_id":"agent-a","lease_id":"lease-current","ts":2,"attempt":1,"content":{"taskId":"task-1"}}
    ;
    try testing.expectError(
        error.MissingRequiredField,
        fixture.host.handleVerifiedA2D("@alice:example.com", "device-a", malformed_task_execute_json, 1_700_000_000_001),
    );

    try testing.expect(fixture.host.message_tracker.lookup("@alice:example.com", "device-a", "agent-a", "req-bad") == null);
}
