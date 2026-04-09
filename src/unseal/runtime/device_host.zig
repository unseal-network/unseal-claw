const std = @import("std");

const config_paths_mod = @import("../../config_paths.zig");
const skills_mod = @import("../../skills.zig");
const tools_mod = @import("../../tools/root.zig");
const a2d_envelope_mod = @import("../a2d/envelope.zig");
const a2d_reply_mod = @import("../a2d/reply.zig");
const a2d_types_mod = @import("../a2d/types.zig");
const a2d_entry_mod = @import("a2d_entry.zig");
const a2d_protocol_mod = @import("a2d_protocol.zig");
const execution_request_mod = @import("execution_request.zig");
const executor_mod = @import("executor.zig");
const lease_mod = @import("lease.zig");
const lease_store_mod = @import("lease_store.zig");
const message_tracker_mod = @import("message_tracker.zig");
const memory_client_mod = @import("memory_client.zig");
const reply_bridge_mod = @import("reply_bridge.zig");
const skill_client_mod = @import("skill_client.zig");
const runtime_manager_mod = @import("runtime_manager.zig");
const runtime_spec_mod = @import("runtime_spec.zig");
const tool_executor_mod = @import("tool_executor.zig");
const api_unseal_mod = @import("../matrix/api_unseal.zig");
const client_mod = @import("../matrix/client.zig");
const events_mod = @import("../matrix/events.zig");
const key_manager_mod = @import("../crypto/key_manager.zig");

const MAX_HYDRATED_ROOMS: usize = 32;
const log = std.log.scoped(.unseal_runtime);

const VerifiedSender = struct {
    sender_user_id: []const u8,
    sender_device_id: []const u8,
};

pub const BusinessEventList = struct {
    allocator: std.mem.Allocator,
    items: std.ArrayListUnmanaged(a2d_types_mod.BusinessEvent) = .empty,

    pub fn init(allocator: std.mem.Allocator) BusinessEventList {
        return .{
            .allocator = allocator,
            .items = .empty,
        };
    }

    pub fn deinit(self: *BusinessEventList) void {
        for (self.items.items) |*event| event.deinit(self.allocator);
        self.items.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn append(self: *BusinessEventList, event: a2d_types_mod.BusinessEvent) !void {
        try self.items.append(self.allocator, event);
    }
};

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

fn makeCapabilityDescriptor(tool: tools_mod.Tool) a2d_protocol_mod.CapabilityDescriptor {
    return .{
        .name = tool.name(),
        .kind = .tool,
        .summary = tool.description(),
        .direct_callable = true,
        .requires_agent = false,
        .parameters_json = tool.parametersJson(),
    };
}

fn makeSkillCapabilityDescriptor(
    origin: []const u8,
    entry: tools_mod.unseal_skill_discovery.SkillCatalogEntry,
) a2d_protocol_mod.CapabilityDescriptor {
    return .{
        .name = entry.name,
        .kind = .skill,
        .summary = if (std.mem.eql(u8, origin, "cloud"))
            "Visible cloud skill available to this device runtime"
        else
            "Visible local skill available to this device runtime",
        .direct_callable = false,
        .requires_agent = true,
        .parameters_json = null,
    };
}

fn makeResponseId(allocator: std.mem.Allocator, prefix: []const u8, request_id: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}-{s}", .{ prefix, request_id });
}

fn makeOwnedCapabilityDescriptor(
    allocator: std.mem.Allocator,
    tool: tools_mod.Tool,
) !a2d_types_mod.CapabilityDescriptor {
    return .{
        .name = try allocator.dupe(u8, tool.name()),
        .kind = .tool,
        .summary = try allocator.dupe(u8, tool.description()),
        .direct_callable = true,
        .requires_agent = false,
        .parameters_json = try allocator.dupe(u8, tool.parametersJson()),
    };
}

fn makeOwnedSkillCapabilityDescriptor(
    allocator: std.mem.Allocator,
    origin: []const u8,
    entry: tools_mod.unseal_skill_discovery.SkillCatalogEntry,
) !a2d_types_mod.CapabilityDescriptor {
    return .{
        .name = try allocator.dupe(u8, entry.name),
        .kind = .skill,
        .summary = try allocator.dupe(
            u8,
            if (std.mem.eql(u8, origin, "cloud"))
                "Visible cloud skill available to this device runtime"
            else
                "Visible local skill available to this device runtime",
        ),
        .direct_callable = false,
        .requires_agent = true,
        .parameters_json = null,
    };
}

fn buildEventMeta(
    allocator: std.mem.Allocator,
    prefix: []const u8,
    command_meta: *const a2d_types_mod.CommandMeta,
    now_ms: i64,
) !a2d_types_mod.EventMeta {
    const message_id = try makeResponseId(allocator, prefix, command_meta.message_id);
    errdefer allocator.free(message_id);
    const agent_id = try allocator.dupe(u8, command_meta.agent_id);
    errdefer allocator.free(agent_id);
    const lease_id = try dupeOptional(allocator, command_meta.lease_id);
    errdefer if (lease_id) |value| allocator.free(value);
    const reply_to = try allocator.dupe(u8, command_meta.message_id);
    errdefer allocator.free(reply_to);
    const causation_id = try allocator.dupe(u8, command_meta.message_id);
    errdefer allocator.free(causation_id);

    return .{
        .message_id = message_id,
        .agent_id = agent_id,
        .lease_id = lease_id,
        .reply_to = reply_to,
        .causation_id = causation_id,
        .ts = now_ms,
        .attempt = command_meta.attempt,
        .deadline_ms = null,
    };
}

fn buildTaskAcceptedEvent(
    allocator: std.mem.Allocator,
    command_meta: *const a2d_types_mod.CommandMeta,
    task_id: []const u8,
    now_ms: i64,
) !a2d_types_mod.BusinessEvent {
    return .{
        .meta = try buildEventMeta(allocator, "task-accepted", command_meta, now_ms),
        .payload = .{
            .task_accepted = .{
                .task_id = try allocator.dupe(u8, task_id),
            },
        },
    };
}

fn buildToolAcceptedEvent(
    allocator: std.mem.Allocator,
    command_meta: *const a2d_types_mod.CommandMeta,
    call_id: []const u8,
    now_ms: i64,
) !a2d_types_mod.BusinessEvent {
    return .{
        .meta = try buildEventMeta(allocator, "tool-accepted", command_meta, now_ms),
        .payload = .{
            .tool_accepted = .{
                .call_id = try allocator.dupe(u8, call_id),
            },
        },
    };
}

fn buildTaskResultEvent(
    allocator: std.mem.Allocator,
    command_meta: *const a2d_types_mod.CommandMeta,
    task_id: []const u8,
    status: a2d_types_mod.TaskResultStatus,
    output_text: ?[]const u8,
    structured_output: ?[]const u8,
    error_code: ?[]const u8,
    error_message: ?[]const u8,
    now_ms: i64,
) !a2d_types_mod.BusinessEvent {
    var event = try a2d_types_mod.BusinessEvent.initTaskResult(
        allocator,
        command_meta.message_id,
        command_meta.agent_id,
        task_id,
        status,
        output_text,
        structured_output,
        error_code,
        error_message,
    );
    errdefer event.deinit(allocator);

    allocator.free(event.meta.message_id);
    allocator.free(event.meta.agent_id);
    if (event.meta.lease_id) |value| allocator.free(value);
    if (event.meta.reply_to) |value| allocator.free(value);
    if (event.meta.causation_id) |value| allocator.free(value);
    event.meta = try buildEventMeta(allocator, "task-result", command_meta, now_ms);
    return event;
}

fn buildToolResultEvent(
    allocator: std.mem.Allocator,
    command_meta: *const a2d_types_mod.CommandMeta,
    call_id: []const u8,
    status: a2d_types_mod.ToolResultStatus,
    output_text: ?[]const u8,
    structured_output: ?[]const u8,
    error_code: ?[]const u8,
    error_message: ?[]const u8,
    now_ms: i64,
) !a2d_types_mod.BusinessEvent {
    return .{
        .meta = try buildEventMeta(allocator, "tool-result", command_meta, now_ms),
        .payload = .{
            .tool_result = .{
                .call_id = try allocator.dupe(u8, call_id),
                .status = status,
                .output_text = try dupeOptional(allocator, output_text),
                .structured_output = try dupeOptional(allocator, structured_output),
                .error_code = try dupeOptional(allocator, error_code),
                .error_message = try dupeOptional(allocator, error_message),
            },
        },
    };
}

fn buildProtocolErrorEvent(
    allocator: std.mem.Allocator,
    command_meta: *const a2d_types_mod.CommandMeta,
    prefix: []const u8,
    code: []const u8,
    message: []const u8,
    retryable: bool,
    related_id: ?[]const u8,
    details_json: ?[]const u8,
    now_ms: i64,
) !a2d_types_mod.BusinessEvent {
    return .{
        .meta = try buildEventMeta(allocator, prefix, command_meta, now_ms),
        .payload = .{
            .protocol_error = .{
                .code = try allocator.dupe(u8, code),
                .message = try allocator.dupe(u8, message),
                .retryable = retryable,
                .related_id = try dupeOptional(allocator, related_id),
                .details_json = try dupeOptional(allocator, details_json),
            },
        },
    };
}

fn isAcceptedEvent(event: a2d_types_mod.BusinessEvent) bool {
    return switch (event.payload) {
        .task_accepted, .tool_accepted => true,
        else => false,
    };
}

fn isTerminalEvent(event: a2d_types_mod.BusinessEvent) bool {
    return switch (event.payload) {
        .task_result, .tool_result, .protocol_error => true,
        else => false,
    };
}

fn isExecutionCommand(command: *const a2d_types_mod.A2DCommand) bool {
    return switch (command.payload) {
        .task_execute, .tool_execute => true,
        else => false,
    };
}

fn contextRequestReason(command: *const a2d_types_mod.A2DCommand) []const u8 {
    return switch (command.payload) {
        .task_execute => "request context.assign before task.execute",
        .tool_execute => "request context.assign before tool.execute",
        else => unreachable,
    };
}

fn buildErrorMeta(
    allocator: std.mem.Allocator,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    fallback_agent_id: []const u8,
) !a2d_protocol_mod.MessageMeta {
    const request_id = envelope.id orelse return error.MissingA2DMessageId;
    const response_id = try makeResponseId(allocator, "err", request_id);
    errdefer allocator.free(response_id);
    const agent_id = try allocator.dupe(u8, envelope.agent_id orelse fallback_agent_id);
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
        .attempt = envelope.attempt,
        .deadline_ms = null,
        .reply_to = reply_to,
        .causation_id = causation_id,
    };
}

fn buildLeaseMismatchError(
    allocator: std.mem.Allocator,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    fallback_agent_id: []const u8,
    active_lease_id: []const u8,
) !a2d_protocol_mod.ErrorContent {
    var meta = try buildErrorMeta(allocator, envelope, fallback_agent_id);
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
    fallback_agent_id: []const u8,
) !a2d_protocol_mod.MessageMeta {
    const request_id = envelope.id orelse return error.MissingA2DMessageId;
    const response_id = try makeResponseId(allocator, prefix, request_id);
    errdefer allocator.free(response_id);
    const agent_id = try allocator.dupe(u8, envelope.agent_id orelse fallback_agent_id);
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
        .attempt = envelope.attempt,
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
        const txn_id = try self.nextTxnId("ctx-req");
        defer self.allocator.free(txn_id);
        const content_json = try a2d_protocol_mod.serializeContextRequest(self.allocator, .{
            .meta = .{
                .id = txn_id,
                .agent_id = sender_user_id,
                .lease_id = null,
                .reply_to = null,
                .causation_id = null,
                .ts = std.time.milliTimestamp(),
                .attempt = 1,
                .deadline_ms = null,
            },
            .reason = reason,
            .known_lease_id = null,
        });
        defer self.allocator.free(content_json);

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

    fn cloneExecutionRequestWithPrompt(
        self: *DeviceRuntimeHost,
        request: execution_request_mod.ExecutionRequest,
        prompt: []const u8,
    ) !execution_request_mod.ExecutionRequest {
        var next = try request.clone(self.allocator);
        errdefer next.deinit(self.allocator);

        self.allocator.free(next.payload.conversational_turn.prompt);
        next.payload.conversational_turn.prompt = try self.allocator.dupe(u8, prompt);
        return next;
    }

    fn executeTask(
        self: *DeviceRuntimeHost,
        command_meta: *const a2d_types_mod.CommandMeta,
        spec: runtime_spec_mod.RuntimeSpec,
        request: execution_request_mod.ExecutionRequest,
        now_ms: i64,
    ) !a2d_types_mod.BusinessEvent {
        const agent_memory = self.agent_memory_cache.get(request.agent_id);
        const room_memory = if (request.room_id) |room_id| blk: {
            self.hydrateRoomWorkingMemory(room_id) catch |err| {
                log.warn("unseal_runtime: room working memory hydrate failed for {s}: {}", .{ room_id, err });
            };
            break :blk self.room_memory_cache.get(room_id);
        } else null;

        const enriched_prompt = try buildMemoryAwarePrompt(
            self.allocator,
            request.payload.conversational_turn.prompt,
            agent_memory,
            room_memory,
        );
        defer self.allocator.free(enriched_prompt);

        var enriched_request = try self.cloneExecutionRequestWithPrompt(request, enriched_prompt);
        defer enriched_request.deinit(self.allocator);

        var result = try self.executor.executeConversationTurn(spec, enriched_request);
        defer result.deinit();

        const task_id = request.payload.conversational_turn.task_id orelse command_meta.message_id;
        return try buildTaskResultEvent(
            self.allocator,
            command_meta,
            task_id,
            .completed,
            result.assistant_output,
            null,
            null,
            null,
            now_ms,
        );
    }

    fn executeTool(
        self: *DeviceRuntimeHost,
        command_meta: *const a2d_types_mod.CommandMeta,
        spec: runtime_spec_mod.RuntimeSpec,
        request: execution_request_mod.ExecutionRequest,
        payload: a2d_types_mod.ToolExecuteCommand,
        now_ms: i64,
    ) !a2d_types_mod.BusinessEvent {
        const cloud_skills = try self.buildCloudSkillEntries(request.agent_id);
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

        var result = try self.executor.executeDelegatedTask(tools_mod, spec, request, tools);
        defer result.deinit();

        if (payload.d2d_payload) |transport| {
            var room_payload = a2d_protocol_mod.D2DPayload{
                .room_id = try self.allocator.dupe(u8, transport.room_id),
                .event_type = try self.allocator.dupe(u8, transport.event_type),
                .content_json = try self.allocator.dupe(u8, transport.content_json),
            };
            defer room_payload.deinit(self.allocator);
            try bridge.persistRoomPayload(&room_payload);
        }

        const call_id = request.payload.tool_call.call_id orelse request.payload.tool_call.tool_name;
        return try buildToolResultEvent(
            self.allocator,
            command_meta,
            call_id,
            toToolResultStatus(result.success),
            if (result.success) result.output else null,
            null,
            if (!result.success) "tool_execution_failed" else null,
            if (!result.success) result.output else null,
            now_ms,
        );
    }

    fn handleCapabilityList(
        self: *DeviceRuntimeHost,
        command_meta: *const a2d_types_mod.CommandMeta,
        request: a2d_types_mod.CapabilityListCommand,
        now_ms: i64,
    ) !BusinessEventList {
        var events = BusinessEventList.init(self.allocator);
        errdefer events.deinit();

        const tools = try tools_mod.allTools(self.allocator, self.workspace_dir, .{});
        defer tools_mod.deinitTools(self.allocator, tools);

        const cloud_skills = if (request.include_skills)
            try self.buildCloudSkillEntries(command_meta.agent_id)
        else
            try self.allocator.alloc(tools_mod.unseal_skill_discovery.SkillCatalogEntry, 0);
        defer freeSkillEntries(self.allocator, cloud_skills);

        const local_skills = if (request.include_skills)
            try self.buildLocalSkillEntries()
        else
            try self.allocator.alloc(tools_mod.unseal_skill_discovery.SkillCatalogEntry, 0);
        defer freeSkillEntries(self.allocator, local_skills);

        var capability_count: usize = 0;
        if (request.include_tools) capability_count += tools.len;
        capability_count += cloud_skills.len + local_skills.len;

        const capabilities = try self.allocator.alloc(a2d_types_mod.CapabilityDescriptor, capability_count);
        var initialized: usize = 0;
        errdefer {
            for (capabilities[0..initialized]) |*descriptor| descriptor.deinit(self.allocator);
            self.allocator.free(capabilities);
        }

        if (request.include_tools) {
            for (tools) |tool| {
                capabilities[initialized] = try makeOwnedCapabilityDescriptor(self.allocator, tool);
                initialized += 1;
            }
        }
        for (cloud_skills) |entry| {
            capabilities[initialized] = try makeOwnedSkillCapabilityDescriptor(self.allocator, "cloud", entry);
            initialized += 1;
        }
        for (local_skills) |entry| {
            capabilities[initialized] = try makeOwnedSkillCapabilityDescriptor(self.allocator, "local", entry);
            initialized += 1;
        }

        try events.append(.{
            .meta = try buildEventMeta(self.allocator, "capability-list-result", command_meta, now_ms),
            .payload = .{
                .capability_list_result = .{
                    .capabilities = capabilities,
                },
            },
        });
        return events;
    }

    fn handleCapabilityDescribe(
        self: *DeviceRuntimeHost,
        command_meta: *const a2d_types_mod.CommandMeta,
        request: a2d_types_mod.CapabilityDescribeCommand,
        now_ms: i64,
    ) !BusinessEventList {
        var events = BusinessEventList.init(self.allocator);
        errdefer events.deinit();

        const tools = try tools_mod.allTools(self.allocator, self.workspace_dir, .{});
        defer tools_mod.deinitTools(self.allocator, tools);

        for (tools) |tool| {
            if (!std.ascii.eqlIgnoreCase(tool.name(), request.name)) continue;
            try events.append(.{
                .meta = try buildEventMeta(self.allocator, "capability-describe-result", command_meta, now_ms),
                .payload = .{
                    .capability_describe_result = .{
                        .capability = try makeOwnedCapabilityDescriptor(self.allocator, tool),
                    },
                },
            });
            return events;
        }

        const cloud_skills = try self.buildCloudSkillEntries(command_meta.agent_id);
        defer freeSkillEntries(self.allocator, cloud_skills);
        for (cloud_skills) |entry| {
            if (!std.ascii.eqlIgnoreCase(entry.name, request.name) and !std.ascii.eqlIgnoreCase(entry.id, request.name)) continue;
            try events.append(.{
                .meta = try buildEventMeta(self.allocator, "capability-describe-result", command_meta, now_ms),
                .payload = .{
                    .capability_describe_result = .{
                        .capability = try makeOwnedSkillCapabilityDescriptor(self.allocator, "cloud", entry),
                    },
                },
            });
            return events;
        }

        const local_skills = try self.buildLocalSkillEntries();
        defer freeSkillEntries(self.allocator, local_skills);
        for (local_skills) |entry| {
            if (!std.ascii.eqlIgnoreCase(entry.name, request.name) and !std.ascii.eqlIgnoreCase(entry.id, request.name)) continue;
            try events.append(.{
                .meta = try buildEventMeta(self.allocator, "capability-describe-result", command_meta, now_ms),
                .payload = .{
                    .capability_describe_result = .{
                        .capability = try makeOwnedSkillCapabilityDescriptor(self.allocator, "local", entry),
                    },
                },
            });
            return events;
        }

        try events.append(try buildProtocolErrorEvent(
            self.allocator,
            command_meta,
            "capability-describe-error",
            "capability_not_found",
            "requested capability is not available on this device",
            false,
            command_meta.message_id,
            null,
            now_ms,
        ));
        return events;
    }

    fn handleContextInvalidate(
        self: *DeviceRuntimeHost,
        sender: VerifiedSender,
        command_meta: *const a2d_types_mod.CommandMeta,
        payload: a2d_types_mod.ContextInvalidateCommand,
        now_ms: i64,
    ) !BusinessEventList {
        const target_lease_id = payload.lease_id orelse command_meta.lease_id orelse {
            return BusinessEventList.init(self.allocator);
        };

        const key = lease_mod.RuntimeLeaseKey{
            .sender_user_id = sender.sender_user_id,
            .sender_device_id = sender.sender_device_id,
            .agent_id = command_meta.agent_id,
        };
        var active_lease = try self.lease_store.load(self.allocator, key, now_ms);
        defer if (active_lease) |*value| value.deinit(self.allocator);

        if (active_lease) |lease| {
            if (std.mem.eql(u8, lease.lease_id, target_lease_id)) {
                try self.lease_store.invalidate(key);
                removeOwnedString(self.allocator, &self.agent_memory_cache, command_meta.agent_id);
            }
        }

        return BusinessEventList.init(self.allocator);
    }

    fn emitBusinessEvent(
        self: *DeviceRuntimeHost,
        target: reply_bridge_mod.ReplyTarget,
        event: a2d_types_mod.BusinessEvent,
    ) ![]u8 {
        const message_json = try a2d_reply_mod.serializeEvent(self.allocator, event);
        errdefer self.allocator.free(message_json);
        try self.sendToDevice(target, message_json);
        return message_json;
    }

    fn emitCommandEvents(
        self: *DeviceRuntimeHost,
        target: reply_bridge_mod.ReplyTarget,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        command: *const a2d_types_mod.A2DCommand,
        events: *const BusinessEventList,
    ) !void {
        const execution = isExecutionCommand(command);

        var accepted_recorded = false;
        errdefer if (accepted_recorded) {
            self.message_tracker.clearAccepted(
                sender_user_id,
                sender_device_id,
                command.meta.agent_id,
                command.meta.message_id,
            );
        };

        for (events.items.items) |event| {
            if (execution and isTerminalEvent(event)) {
                try self.message_tracker.recordTerminalReply(
                    sender_user_id,
                    sender_device_id,
                    command.meta.agent_id,
                    command.meta.message_id,
                    event,
                );
            }

            const event_json = try self.emitBusinessEvent(target, event);
            defer self.allocator.free(event_json);

            if (!execution) continue;
            if (isAcceptedEvent(event)) {
                try self.message_tracker.recordAcceptedReply(
                    sender_user_id,
                    sender_device_id,
                    command.meta.agent_id,
                    command.meta.message_id,
                    event,
                );
                accepted_recorded = true;
                continue;
            }
        }
    }

    pub fn dispatchVerifiedCommand(
        self: *DeviceRuntimeHost,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        command: a2d_types_mod.A2DCommand,
        now_ms: i64,
    ) !void {
        const target: reply_bridge_mod.ReplyTarget = .{
            .user_id = sender_user_id,
            .device_id = sender_device_id,
        };

        var events = try self.handleVerifiedCommand(
            sender_user_id,
            sender_device_id,
            command,
            now_ms,
        );
        defer events.deinit();
        try self.emitCommandEvents(target, sender_user_id, sender_device_id, &command, &events);
    }

    fn buildReplayEvents(
        self: *DeviceRuntimeHost,
        replay: message_tracker_mod.ReplayEntry,
    ) !BusinessEventList {
        var events = BusinessEventList.init(self.allocator);
        errdefer events.deinit();
        const event = replay.event orelse return error.MissingReplayEvent;
        try events.append(try event.clone(self.allocator));
        return events;
    }

    pub fn handleCommand(
        self: *DeviceRuntimeHost,
        sender: VerifiedSender,
        command: a2d_types_mod.A2DCommand,
        now_ms: i64,
    ) !BusinessEventList {
        switch (command.payload) {
            .context_assign => |payload| {
                var lease = try lease_store_mod.LeaseStore.buildLeaseFromContextAssign(
                    self.allocator,
                    sender.sender_user_id,
                    sender.sender_device_id,
                    command.meta.lease_id,
                    payload,
                    now_ms,
                );
                defer lease.deinit(self.allocator);

                _ = try self.lease_store.save(lease);

                var active_lease = (try self.lease_store.loadActiveForSender(
                    self.allocator,
                    sender.sender_user_id,
                    sender.sender_device_id,
                    now_ms,
                )) orelse return error.MissingActiveLeaseAfterAssign;
                defer active_lease.deinit(self.allocator);

                self.hydrateAgentWorkingMemory(active_lease.agent_id) catch |err| {
                    log.warn("unseal_runtime: agent working memory hydrate failed for {s}: {}", .{ active_lease.agent_id, err });
                };

                var spec = try runtime_spec_mod.RuntimeSpec.fromLease(self.allocator, active_lease);
                defer spec.deinit(self.allocator);
                try self.executor.warmRuntime(spec, sender.sender_user_id, sender.sender_device_id, active_lease.agent_id);
                log.info("unseal_runtime: runtime warmed for {s} via {s}/{s}", .{
                    active_lease.agent_id,
                    sender.sender_user_id,
                    sender.sender_device_id,
                });
                return BusinessEventList.init(self.allocator);
            },
            .task_execute => |payload| {
                var active_lease = (try self.lease_store.loadActiveForSender(
                    self.allocator,
                    sender.sender_user_id,
                    sender.sender_device_id,
                    now_ms,
                )) orelse return error.MissingActiveLease;
                defer active_lease.deinit(self.allocator);

                var spec = try runtime_spec_mod.RuntimeSpec.fromLease(self.allocator, active_lease);
                defer spec.deinit(self.allocator);
                var request = try runtime_manager_mod.RuntimeManager.buildTaskExecutionRequest(
                    self.allocator,
                    sender.sender_user_id,
                    sender.sender_device_id,
                    active_lease.agent_id,
                    payload,
                );
                defer request.deinit(self.allocator);

                var events = BusinessEventList.init(self.allocator);
                errdefer events.deinit();
                try events.append(try buildTaskAcceptedEvent(
                    self.allocator,
                    &command.meta,
                    payload.task_id orelse command.meta.message_id,
                    now_ms,
                ));
                try events.append(try self.executeTask(&command.meta, spec, request, now_ms));
                return events;
            },
            .tool_execute => |payload| {
                var active_lease = (try self.lease_store.loadActiveForSender(
                    self.allocator,
                    sender.sender_user_id,
                    sender.sender_device_id,
                    now_ms,
                )) orelse return error.MissingActiveLease;
                defer active_lease.deinit(self.allocator);

                var spec = try runtime_spec_mod.RuntimeSpec.fromLease(self.allocator, active_lease);
                defer spec.deinit(self.allocator);
                var request = try tool_executor_mod.ToolExecutor.buildToolExecutionRequest(
                    self.allocator,
                    sender.sender_user_id,
                    sender.sender_device_id,
                    active_lease.agent_id,
                    payload,
                );
                defer request.deinit(self.allocator);

                var events = BusinessEventList.init(self.allocator);
                errdefer events.deinit();
                try events.append(try buildToolAcceptedEvent(
                    self.allocator,
                    &command.meta,
                    payload.call_id,
                    now_ms,
                ));
                try events.append(try self.executeTool(&command.meta, spec, request, payload, now_ms));
                return events;
            },
            .capability_list => |payload| return self.handleCapabilityList(&command.meta, payload, now_ms),
            .capability_describe => |payload| return self.handleCapabilityDescribe(&command.meta, payload, now_ms),
            .context_invalidate => |payload| return self.handleContextInvalidate(sender, &command.meta, payload, now_ms),
            else => return error.UnsupportedA2DMsgtype,
        }
    }

    fn handleVerifiedCommand(
        self: *DeviceRuntimeHost,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        command: a2d_types_mod.A2DCommand,
        now_ms: i64,
    ) !BusinessEventList {
        const sender: VerifiedSender = .{
            .sender_user_id = sender_user_id,
            .sender_device_id = sender_device_id,
        };

        if (isExecutionCommand(&command)) {
            if (try self.message_tracker.lookup(
                self.allocator,
                sender_user_id,
                sender_device_id,
                command.meta.agent_id,
                command.meta.message_id,
            )) |value| {
                var replay = value;
                defer replay.deinit(self.allocator);
                return try self.buildReplayEvents(replay);
            }

            var active_lease = try self.lease_store.loadActiveForSender(
                self.allocator,
                sender_user_id,
                sender_device_id,
                now_ms,
            );
            defer if (active_lease) |*value| value.deinit(self.allocator);

            const lease = active_lease orelse {
                try self.sendContextRequest(sender_user_id, sender_device_id, contextRequestReason(&command));
                return BusinessEventList.init(self.allocator);
            };

            if (!std.mem.eql(u8, lease.agent_id, command.meta.agent_id)) {
                const details_json = try std.fmt.allocPrint(
                    self.allocator,
                    "{{\"expected_agent_id\":{f},\"received_agent_id\":{f}}}",
                    .{
                        std.json.fmt(lease.agent_id, .{}),
                        std.json.fmt(command.meta.agent_id, .{}),
                    },
                );
                defer self.allocator.free(details_json);

                var events = BusinessEventList.init(self.allocator);
                errdefer events.deinit();
                try events.append(try buildProtocolErrorEvent(
                    self.allocator,
                    &command.meta,
                    "err",
                    "agent_mismatch",
                    "execution agent does not match active runtime lease",
                    true,
                    command.meta.message_id,
                    details_json,
                    now_ms,
                ));
                return events;
            }

            if (command.meta.lease_id) |lease_id| {
                if (!std.mem.eql(u8, lease.lease_id, lease_id)) {
                    const details_json = try std.fmt.allocPrint(
                        self.allocator,
                        "{{\"expected_lease_id\":{f},\"received_lease_id\":{f}}}",
                        .{
                            std.json.fmt(lease.lease_id, .{}),
                            std.json.fmt(lease_id, .{}),
                        },
                    );
                    defer self.allocator.free(details_json);

                    var events = BusinessEventList.init(self.allocator);
                    errdefer events.deinit();
                    try events.append(try buildProtocolErrorEvent(
                        self.allocator,
                        &command.meta,
                        "err",
                        "lease_mismatch",
                        "execution lease does not match active runtime lease",
                        true,
                        command.meta.message_id,
                        details_json,
                        now_ms,
                    ));
                    return events;
                }
            }
        }

        return self.handleCommand(sender, command, now_ms);
    }

    pub fn handleVerifiedA2D(
        self: *DeviceRuntimeHost,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        content_json: []const u8,
        now_ms: i64,
    ) !void {
        var command = try a2d_envelope_mod.parseCommand(self.allocator, content_json);
        defer command.deinit(self.allocator);
        try self.dispatchVerifiedCommand(sender_user_id, sender_device_id, command, now_ms);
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
    fail_send_to_device_on_count: ?usize = null,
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
        self.clearSendToDeviceHistory();
        self.send_to_device_history.deinit(self.allocator);
        self.room_event_request.deinit();
    }

    fn clearSendToDeviceHistory(self: *TestTransportState) void {
        for (self.send_to_device_history.items) |body| self.allocator.free(body);
        self.send_to_device_history.clearRetainingCapacity();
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
    state: *TestTransportState,
    matrix_client: *client_mod.MatrixClient,
    host: *DeviceRuntimeHost,
    dir_path: []u8,

    fn init(allocator: std.mem.Allocator) !DeviceHostFixture {
        var temp_dir = testing.tmpDir(.{});
        const dir_path = try temp_dir.dir.realpathAlloc(allocator, ".");
        errdefer allocator.free(dir_path);

        const state = try allocator.create(TestTransportState);
        errdefer allocator.destroy(state);
        state.* = TestTransportState.init(allocator);
        errdefer state.deinit();
        test_transport_state = state;
        errdefer test_transport_state = null;

        const matrix_client = try allocator.create(client_mod.MatrixClient);
        errdefer allocator.destroy(matrix_client);
        matrix_client.* = client_mod.MatrixClient.init(
            allocator,
            "https://matrix.example.com",
            "test-token",
            "DEVICE",
            captureTransport,
        );

        const host = try makeHost(allocator, matrix_client, dir_path, dir_path);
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
        self.matrix_client.deinit();
        self.allocator.destroy(self.matrix_client);
        self.state.deinit();
        self.allocator.destroy(self.state);
        self.allocator.free(self.dir_path);
        self.tmp_dir.cleanup();
        test_transport_state = null;
    }

    fn installLease(self: *DeviceHostFixture, lease_id: []const u8) !void {
        const context_assign_json = try makeRawContextAssignJson(self.allocator, "assign-1", lease_id);
        defer self.allocator.free(context_assign_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", context_assign_json, 1_700_000_000_000);
    }

    fn handleTaskExecuteWithLease(self: *DeviceHostFixture, lease_id: []const u8) !SentReply {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();

        const task_execute_json = try makeRawTaskExecuteJson(
            self.allocator,
            "req-1",
            lease_id,
            "task-1",
            "hello",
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
        self.state.clearSendToDeviceHistory();

        const task_execute_json = try makeRawTaskExecuteJson(
            self.allocator,
            request_id,
            lease_id,
            "task-1",
            "hello",
        );
        defer self.allocator.free(task_execute_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", task_execute_json, 1_700_000_000_001);
    }

    fn handleToolExecuteRaw(self: *DeviceHostFixture, lease_id: []const u8, request_id: []const u8) !void {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();

        const tool_execute_json = try makeRawToolExecuteJson(
            self.allocator,
            request_id,
            lease_id,
            "call-1",
            "calculator",
            "{\"operation\":\"add\",\"values\":[1,2]}",
            null,
        );
        defer self.allocator.free(tool_execute_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", tool_execute_json, 1_700_000_000_001);
    }

    fn handleCapabilityList(self: *DeviceHostFixture) !void {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();

        const capability_list_json =
            \\{"v":1,"msgtype":"capability.list","id":"req-cap-list","agent_id":"agent-a","ts":2,"attempt":1,"content":{"include_tools":true}}
        ;
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", capability_list_json, 1_700_000_000_001);
    }

    fn handleCapabilityDescribe(self: *DeviceHostFixture, name: []const u8) !void {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();

        const capability_describe_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"v\":1,\"msgtype\":\"capability.describe\",\"id\":\"req-cap-desc\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{{\"name\":{f}}}}}",
            .{std.json.fmt(name, .{})},
        );
        defer self.allocator.free(capability_describe_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", capability_describe_json, 1_700_000_000_001);
    }

    fn handleContextInvalidate(self: *DeviceHostFixture, lease_id: []const u8) !void {
        const context_invalidate_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"v\":1,\"msgtype\":\"context.invalidate\",\"id\":\"req-invalidate\",\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":2,\"attempt\":1,\"content\":{{\"lease_id\":{f},\"reason\":\"rotated\"}}}}",
            .{ std.json.fmt(lease_id, .{}), std.json.fmt(lease_id, .{}) },
        );
        defer self.allocator.free(context_invalidate_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", context_invalidate_json, 1_700_000_000_001);
    }

    fn activeLeaseCount(self: *DeviceHostFixture) !usize {
        var lease = try self.host.lease_store.loadActiveForSender(
            self.allocator,
            "@alice:example.com",
            "device-a",
            1_700_000_000_001,
        );
        defer if (lease) |*value| value.deinit(self.allocator);
        return if (lease != null) 1 else 0;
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
        if (state.fail_send_to_device_on_count) |count| {
            if (state.send_to_device_count == count) return error.TestSendToDeviceFailed;
        }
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

fn extractA2DContentStringFieldFromSendBody(
    allocator: std.mem.Allocator,
    body: []const u8,
    field_name: []const u8,
) ![]u8 {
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
    const content = payload.get("content").?.object;
    return try allocator.dupe(u8, content.get(field_name).?.string);
}

fn makeHost(
    allocator: std.mem.Allocator,
    matrix_client: *client_mod.MatrixClient,
    lease_dir: []const u8,
    workspace_dir: []const u8,
) !*DeviceRuntimeHost {
    return try DeviceRuntimeHost.init(allocator, matrix_client, null, "@local:example.com", lease_dir, workspace_dir);
}

fn makeRawContextAssignJson(
    allocator: std.mem.Allocator,
    message_id: []const u8,
    lease_id: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{{\"v\":1,\"msgtype\":\"context.assign\",\"id\":{f},\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":1,\"attempt\":1,\"content\":{{\"lease_id\":{f},\"agent\":{{\"id\":\"agent-a\",\"apiKey\":\"sk-test\",\"baseUrl\":\"https://api.example.com\",\"provider\":\"openai\",\"model\":\"gpt-4.1\"}},\"soul\":\"Be helpful.\",\"expires_at\":\"2026-04-07T12:30:00Z\"}}}}",
        .{ std.json.fmt(message_id, .{}), std.json.fmt(lease_id, .{}), std.json.fmt(lease_id, .{}) },
    );
}

fn makeRawTaskExecuteJson(
    allocator: std.mem.Allocator,
    message_id: []const u8,
    lease_id: []const u8,
    task_id: []const u8,
    prompt: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{{\"v\":1,\"msgtype\":\"task.execute\",\"id\":{f},\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":2,\"attempt\":1,\"content\":{{\"task_id\":{f},\"prompt\":{f},\"d2d_payload\":{{\"room_id\":\"!room:hs\",\"event_type\":\"m.room.message\",\"content\":{{\"body\":\"reply\"}}}}}}}}",
        .{
            std.json.fmt(message_id, .{}),
            std.json.fmt(lease_id, .{}),
            std.json.fmt(task_id, .{}),
            std.json.fmt(prompt, .{}),
        },
    );
}

fn makeRawToolExecuteJson(
    allocator: std.mem.Allocator,
    message_id: []const u8,
    lease_id: []const u8,
    call_id: []const u8,
    tool_name: []const u8,
    arguments_json: []const u8,
    d2d_payload_json: ?[]const u8,
) ![]u8 {
    if (d2d_payload_json) |payload| {
        return std.fmt.allocPrint(
            allocator,
            "{{\"v\":1,\"msgtype\":\"tool.execute\",\"id\":{f},\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":2,\"attempt\":1,\"content\":{{\"call_id\":{f},\"tool_name\":{f},\"arguments\":{s},\"d2d_payload\":{s}}}}}",
            .{
                std.json.fmt(message_id, .{}),
                std.json.fmt(lease_id, .{}),
                std.json.fmt(call_id, .{}),
                std.json.fmt(tool_name, .{}),
                arguments_json,
                payload,
            },
        );
    }

    return std.fmt.allocPrint(
        allocator,
        "{{\"v\":1,\"msgtype\":\"tool.execute\",\"id\":{f},\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":2,\"attempt\":1,\"content\":{{\"call_id\":{f},\"tool_name\":{f},\"arguments\":{s}}}}}",
        .{
            std.json.fmt(message_id, .{}),
            std.json.fmt(lease_id, .{}),
            std.json.fmt(call_id, .{}),
            std.json.fmt(tool_name, .{}),
            arguments_json,
        },
    );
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

fn makeTypedContextAssignCommand(allocator: std.mem.Allocator, message_id: []const u8, lease_id: []const u8) !a2d_types_mod.A2DCommand {
    return .{
        .meta = .{
            .message_id = try allocator.dupe(u8, message_id),
            .agent_id = try allocator.dupe(u8, "agent-a"),
            .lease_id = try allocator.dupe(u8, lease_id),
            .reply_to = null,
            .causation_id = null,
            .ts = 1,
            .attempt = 1,
            .deadline_ms = null,
        },
        .payload = .{
            .context_assign = .{
                .agent_id = try allocator.dupe(u8, "agent-a"),
                .api_key = try allocator.dupe(u8, "sk-test"),
                .base_url = try allocator.dupe(u8, "https://api.example.com"),
                .provider = try allocator.dupe(u8, "openai"),
                .model = try allocator.dupe(u8, "gpt-4.1"),
                .soul = try allocator.dupe(u8, "Be helpful."),
                .sts = null,
                .expires_at_ms = 1_900_000_000_000,
            },
        },
    };
}

fn makeTypedTaskExecuteCommand(allocator: std.mem.Allocator, message_id: []const u8, lease_id: []const u8) !a2d_types_mod.A2DCommand {
    return .{
        .meta = .{
            .message_id = try allocator.dupe(u8, message_id),
            .agent_id = try allocator.dupe(u8, "agent-a"),
            .lease_id = try allocator.dupe(u8, lease_id),
            .reply_to = null,
            .causation_id = null,
            .ts = 2,
            .attempt = 1,
            .deadline_ms = null,
        },
        .payload = .{
            .task_execute = .{
                .task_id = try allocator.dupe(u8, "task-1"),
                .prompt = try allocator.dupe(u8, "hello typed host"),
                .d2d_payload = .{
                    .room_id = try allocator.dupe(u8, "!room:hs"),
                    .event_type = try allocator.dupe(u8, "m.room.message"),
                    .content_json = try allocator.dupe(u8, "{\"body\":\"reply\"}"),
                    .thread_id = null,
                },
            },
        },
    };
}

test "DeviceRuntimeHost typed context.assign works without raw JSON parsing in host logic" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();
    const sender: VerifiedSender = .{
        .sender_user_id = "@alice:example.com",
        .sender_device_id = "device-a",
    };

    var command = try makeTypedContextAssignCommand(testing.allocator, "assign-typed-1", "lease-typed-1");
    defer command.deinit(testing.allocator);

    var events = try fixture.host.handleCommand(sender, command, 1_700_000_000_000);
    defer events.deinit();

    try testing.expectEqual(@as(usize, 0), events.items.items.len);
    try testing.expectEqual(@as(usize, 0), fixture.state.send_to_device_count);
    try testing.expectEqual(@as(usize, 1), fixture.state.agent_memory_fetch_count);

    var active_lease = (try fixture.host.lease_store.loadActiveForSender(
        testing.allocator,
        "@alice:example.com",
        "device-a",
        1_700_000_000_000,
    )) orelse return error.MissingActiveLeaseAfterAssign;
    defer active_lease.deinit(testing.allocator);

    try testing.expectEqualStrings("agent-a", active_lease.agent_id);
    try testing.expectEqualStrings("lease-typed-1", active_lease.lease_id);
    try testing.expectEqualStrings("agent memory", fixture.host.agent_memory_cache.get("agent-a").?);
}

test "DeviceRuntimeHost typed task.execute returns accepted and result events" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();
    const sender: VerifiedSender = .{
        .sender_user_id = "@alice:example.com",
        .sender_device_id = "device-a",
    };

    var assign = try makeTypedContextAssignCommand(testing.allocator, "assign-typed-2", "lease-typed-2");
    defer assign.deinit(testing.allocator);
    var assign_events = try fixture.host.handleCommand(sender, assign, 1_700_000_000_000);
    defer assign_events.deinit();

    var command = try makeTypedTaskExecuteCommand(testing.allocator, "req-typed-1", "lease-typed-2");
    defer command.deinit(testing.allocator);

    var events = try fixture.host.handleCommand(sender, command, 1_700_000_000_500);
    defer events.deinit();

    try testing.expectEqual(@as(usize, 2), events.items.items.len);
    try testing.expectEqual(@as(usize, 0), fixture.state.send_to_device_count);

    switch (events.items.items[0].payload) {
        .task_accepted => |value| try testing.expectEqualStrings("task-1", value.task_id),
        else => return error.UnexpectedFirstEvent,
    }

    switch (events.items.items[1].payload) {
        .task_result => |value| {
            try testing.expectEqual(a2d_types_mod.TaskResultStatus.completed, value.status);
            try testing.expectEqualStrings("task-1", value.task_id);
            try testing.expect(value.output_text != null);
            try testing.expect(std.mem.containsAtLeast(u8, value.output_text.?, 1, "hello typed host"));
        },
        else => return error.UnexpectedSecondEvent,
    }
}

test "DeviceRuntimeHost typed verified helper returns protocol error for lease mismatch" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();
    const sender: VerifiedSender = .{
        .sender_user_id = "@alice:example.com",
        .sender_device_id = "device-a",
    };

    var assign = try makeTypedContextAssignCommand(testing.allocator, "assign-typed-mismatch", "lease-current");
    defer assign.deinit(testing.allocator);
    var assign_events = try fixture.host.handleCommand(sender, assign, 1_700_000_000_000);
    defer assign_events.deinit();

    var command = try makeTypedTaskExecuteCommand(testing.allocator, "req-mismatch", "lease-other");
    defer command.deinit(testing.allocator);

    var events = try fixture.host.handleVerifiedCommand("@alice:example.com", "device-a", command, 1_700_000_000_500);
    defer events.deinit();

    try testing.expectEqual(@as(usize, 1), events.items.items.len);
    switch (events.items.items[0].payload) {
        .protocol_error => |value| try testing.expectEqualStrings("lease_mismatch", value.code),
        else => return error.UnexpectedEvent,
    }
}

test "DeviceRuntimeHost typed verified helper rejects agent mismatch against active lease" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();
    const sender: VerifiedSender = .{
        .sender_user_id = "@alice:example.com",
        .sender_device_id = "device-a",
    };

    var assign = try makeTypedContextAssignCommand(testing.allocator, "assign-typed-agent-mismatch", "lease-current");
    defer assign.deinit(testing.allocator);
    var assign_events = try fixture.host.handleCommand(sender, assign, 1_700_000_000_000);
    defer assign_events.deinit();

    var command = try makeTypedTaskExecuteCommand(testing.allocator, "req-agent-mismatch", "lease-current");
    defer command.deinit(testing.allocator);
    testing.allocator.free(command.meta.agent_id);
    command.meta.agent_id = try testing.allocator.dupe(u8, "agent-b");

    var events = try fixture.host.handleVerifiedCommand("@alice:example.com", "device-a", command, 1_700_000_000_500);
    defer events.deinit();

    try testing.expectEqual(@as(usize, 1), events.items.items.len);
    switch (events.items.items[0].payload) {
        .protocol_error => |value| try testing.expectEqualStrings("agent_mismatch", value.code),
        else => return error.UnexpectedEvent,
    }
}

test "DeviceRuntimeHost typed verified helper replays tracked terminal event" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();
    const sender: VerifiedSender = .{
        .sender_user_id = "@alice:example.com",
        .sender_device_id = "device-a",
    };

    var assign = try makeTypedContextAssignCommand(testing.allocator, "assign-typed-replay", "lease-current");
    defer assign.deinit(testing.allocator);
    var assign_events = try fixture.host.handleCommand(sender, assign, 1_700_000_000_000);
    defer assign_events.deinit();

    var seed_command = try makeTypedTaskExecuteCommand(testing.allocator, "req-replay", "lease-current");
    defer seed_command.deinit(testing.allocator);
    var seed_events = try fixture.host.handleCommand(sender, seed_command, 1_700_000_000_500);
    defer seed_events.deinit();
    try testing.expectEqual(@as(usize, 2), seed_events.items.items.len);
    try fixture.host.message_tracker.recordTerminalReply(
        sender.sender_user_id,
        sender.sender_device_id,
        "agent-a",
        "req-replay",
        seed_events.items.items[1],
    );

    var replay_command = try makeTypedTaskExecuteCommand(testing.allocator, "req-replay", "lease-current");
    defer replay_command.deinit(testing.allocator);
    var replay_events = try fixture.host.handleVerifiedCommand("@alice:example.com", "device-a", replay_command, 1_700_000_000_501);
    defer replay_events.deinit();

    try testing.expectEqual(@as(usize, 1), replay_events.items.items.len);
    switch (replay_events.items.items[0].payload) {
        .task_result => |value| {
            try testing.expectEqualStrings("task-1", value.task_id);
            try testing.expect(value.output_text != null);
        },
        else => return error.UnexpectedReplayEvent,
    }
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

    const content_json = try makeRawContextAssignJson(testing.allocator, "assign-memory-1", "lease-memory-1");
    defer testing.allocator.free(content_json);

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

    const initial_assign = try makeRawContextAssignJson(testing.allocator, "assign-memory-2a", "lease-memory-2");
    defer testing.allocator.free(initial_assign);
    try host.handleVerifiedA2D("@alice:example.com", "device-a", initial_assign, 1_700_000_000_000);
    try testing.expectEqualStrings("agent memory", host.agent_memory_cache.get("agent-a").?);

    state.agent_memory_response = "{\"workingMemory\":null}";
    const refreshed_assign = try makeRawContextAssignJson(testing.allocator, "assign-memory-2b", "lease-memory-2");
    defer testing.allocator.free(refreshed_assign);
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

    const context_assign_json = try makeRawContextAssignJson(testing.allocator, "assign-room-1", "lease-room-1");
    defer testing.allocator.free(context_assign_json);
    try host.handleVerifiedA2D("@alice:example.com", "device-a", context_assign_json, 1_700_000_000_000);

    const task_execute_json = try makeRawTaskExecuteJson(
        testing.allocator,
        "task-room-1",
        "lease-room-1",
        "task-1",
        "Summarize the repo",
    );
    defer testing.allocator.free(task_execute_json);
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

    var cloned = try host.cloneExecutionRequestWithPrompt(execution.execution_request, prompt);
    defer cloned.deinit(testing.allocator);

    var result = try host.executor.executeConversationTurn(execution.runtime_spec, cloned);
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

    const context_assign_json = try makeRawContextAssignJson(testing.allocator, "assign-tool-1", "lease-tool-1");
    defer testing.allocator.free(context_assign_json);
    try host.handleVerifiedA2D("@alice:example.com", "device-a", context_assign_json, 1_700_000_000_000);

    const tool_execute_json = try makeRawToolExecuteJson(
        testing.allocator,
        "tool-calc-1",
        "lease-tool-1",
        "call-1",
        "calculator",
        "{\"operation\":\"add\",\"values\":[1,2]}",
        "{\"room_id\":\"!room:hs\",\"event_type\":\"m.room.message\",\"content\":{\"body\":\"persist me\"}}",
    );
    defer testing.allocator.free(tool_execute_json);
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

test "DeviceRuntimeHost replies to capability.list with direct-callable tools" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.handleCapabilityList();

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"capability.list.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"name\":\"shell\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"direct_callable\":true") != null);
}

test "DeviceRuntimeHost replies to capability.describe for a known tool" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.handleCapabilityDescribe("shell");

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"capability.describe.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"name\":\"shell\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"direct_callable\":true") != null);
}

test "DeviceRuntimeHost replies to capability.list with visible skills when requested" {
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

    const skill_assign_json = try makeRawContextAssignJson(testing.allocator, "assign-skill-list-1", "lease-skill-list-1");
    defer testing.allocator.free(skill_assign_json);
    try host.handleVerifiedA2D("@alice:example.com", "device-a", skill_assign_json, 1_700_000_000_000);

    const capability_list_json =
        \\{"v":1,"msgtype":"capability.list","id":"req-cap-list-skills","agent_id":"agent-a","ts":2,"attempt":1,"content":{"include_tools":true,"include_skills":true}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_list_json, 1_700_000_000_001);

    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"Cloud Docs\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"local-helper\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"kind\":\"skill\"") != null);
}

test "DeviceRuntimeHost replies to capability.describe for a visible skill" {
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

    const skill_describe_assign_json = try makeRawContextAssignJson(testing.allocator, "assign-skill-desc-1", "lease-skill-desc-1");
    defer testing.allocator.free(skill_describe_assign_json);
    try host.handleVerifiedA2D("@alice:example.com", "device-a", skill_describe_assign_json, 1_700_000_000_000);

    const capability_describe_json =
        \\{"v":1,"msgtype":"capability.describe","id":"req-cap-skill","agent_id":"agent-a","ts":2,"attempt":1,"content":{"name":"Cloud Docs"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_describe_json, 1_700_000_000_001);

    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"capability.describe.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"kind\":\"skill\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"requires_agent\":true") != null);
}

test "DeviceRuntimeHost invalidates active lease on context.invalidate" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-1");
    try testing.expectEqual(@as(usize, 1), try fixture.activeLeaseCount());

    try fixture.handleContextInvalidate("lease-1");

    try testing.expectEqual(@as(usize, 0), try fixture.activeLeaseCount());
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

    const context_assign_json = try makeRawContextAssignJson(testing.allocator, "assign-skill-tool-1", "lease-skill-tool-1");
    defer testing.allocator.free(context_assign_json);
    try host.handleVerifiedA2D("@alice:example.com", "device-a", context_assign_json, 1_700_000_000_000);

    const tool_execute_json = try makeRawToolExecuteJson(
        testing.allocator,
        "tool-skill-discovery-1",
        "lease-skill-tool-1",
        "call-2",
        "unseal_skill_discovery",
        "{}",
        null,
    );
    defer testing.allocator.free(tool_execute_json);
    try host.handleVerifiedA2D("@alice:example.com", "device-a", tool_execute_json, 1_700_000_000_500);

    try testing.expectEqual(@as(usize, 2), state.send_to_device_history.items.len);
    const first_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[0]);
    defer testing.allocator.free(first_msgtype);
    const second_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[1]);
    defer testing.allocator.free(second_msgtype);
    try testing.expectEqualStrings("tool.accepted", first_msgtype);
    try testing.expectEqualStrings("tool.result", second_msgtype);

    const output_text = try extractA2DContentStringFieldFromSendBody(
        testing.allocator,
        state.send_to_device_history.items[1],
        "output_text",
    );
    defer testing.allocator.free(output_text);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, output_text, .{});
    defer parsed.deinit();
    const skills = parsed.value.object.get("skills").?.array.items;

    var saw_cloud_docs = false;
    var saw_local_helper = false;
    var saw_cloud_origin = false;
    var saw_local_origin = false;
    for (skills) |entry| {
        const obj = entry.object;
        saw_cloud_docs = saw_cloud_docs or
            std.mem.eql(u8, obj.get("id").?.string, "cloud-docs") or
            std.mem.eql(u8, obj.get("name").?.string, "Cloud Docs");
        saw_local_helper = saw_local_helper or std.mem.eql(u8, obj.get("id").?.string, "local-helper");
        saw_cloud_origin = saw_cloud_origin or std.mem.eql(u8, obj.get("origin").?.string, "cloud");
        saw_local_origin = saw_local_origin or std.mem.eql(u8, obj.get("origin").?.string, "local");
    }

    try testing.expect(saw_cloud_docs);
    try testing.expect(saw_local_helper);
    try testing.expect(saw_cloud_origin);
    try testing.expect(saw_local_origin);
}

test "tool.execute unseal_a2d_reply can emit task.progress before returning tool.result" {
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

    const reply_assign_json = try makeRawContextAssignJson(testing.allocator, "assign-reply-tool-1", "lease-reply-tool-1");
    defer testing.allocator.free(reply_assign_json);
    try host.handleVerifiedA2D("@alice:example.com", "device-a", reply_assign_json, 1_700_000_000_000);

    const tool_execute_json = try makeRawToolExecuteJson(
        testing.allocator,
        "tool-reply-progress-1",
        "lease-reply-tool-1",
        "call-progress",
        "unseal_a2d_reply",
        "{\"kind\":\"progress\",\"target_user_id\":\"@alice:example.com\",\"target_device_id\":\"device-a\",\"task_id\":\"task-1\",\"status\":\"running\",\"percent\":25,\"message\":\"quarter\"}",
        null,
    );
    defer testing.allocator.free(tool_execute_json);
    try host.handleVerifiedA2D("@alice:example.com", "device-a", tool_execute_json, 1_700_000_000_500);

    try testing.expectEqual(@as(usize, 3), state.send_to_device_history.items.len);
    const first_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[0]);
    defer testing.allocator.free(first_msgtype);
    const second_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[1]);
    defer testing.allocator.free(second_msgtype);
    const third_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[2]);
    defer testing.allocator.free(third_msgtype);

    try testing.expectEqualStrings("task.progress", first_msgtype);
    try testing.expectEqualStrings("tool.accepted", second_msgtype);
    try testing.expectEqualStrings("tool.result", third_msgtype);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"quarter\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[2], "\"completed\"") != null);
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

test "DeviceRuntimeHost replays terminal reply for duplicate tool.execute request" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleToolExecuteRaw("lease-current", "req-tool-1");

    try testing.expectEqual(@as(usize, 2), fixture.state.send_to_device_count);
    const first_body = try testing.allocator.dupe(u8, fixture.state.send_to_device_request.body.?);
    defer testing.allocator.free(first_body);
    try testing.expect(std.mem.indexOf(u8, first_body, "\"tool.result\"") != null);

    try fixture.handleToolExecuteRaw("lease-current", "req-tool-1");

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
        error.MissingPrompt,
        fixture.host.handleVerifiedA2D("@alice:example.com", "device-a", malformed_task_execute_json, 1_700_000_000_001),
    );

    try testing.expect((try fixture.host.message_tracker.lookup(
        testing.allocator,
        "@alice:example.com",
        "device-a",
        "agent-a",
        "req-bad",
    )) == null);
}

test "DeviceRuntimeHost preserves terminal replay state when terminal send fails" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    fixture.state.fail_send_to_device_on_count = 2;

    try testing.expectError(
        error.TestSendToDeviceFailed,
        fixture.handleTaskExecuteRaw("lease-current", "req-terminal-fail"),
    );

    fixture.state.fail_send_to_device_on_count = null;
    try fixture.handleTaskExecuteRaw("lease-current", "req-terminal-fail");

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_count);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_request.body.?, "\"task.result\"") != null);
}
