const std = @import("std");
const std_compat = @import("compat");
const c = @cImport({
    @cInclude("stdlib.h");
});

const config_paths_mod = @import("../../config_paths.zig");
const json_miniparse_mod = @import("../../json_miniparse.zig");
const cloud_skill_cache_mod = @import("cloud_skill_cache.zig");
const cloud_skill_catalog_mod = @import("cloud_skill_catalog.zig");
const cloud_skill_materializer_mod = @import("cloud_skill_materializer.zig");
const cloud_skill_storage_mod = @import("cloud_skill_storage.zig");
const http_util = @import("../../http_util.zig");
const platform = @import("../../platform.zig");
const runtime_access = @import("../../runtime_access.zig");
const skills_mod = @import("../../skills.zig");
const tools_mod = @import("../../tools/root.zig");
const a2d_debug_mod = @import("a2d_debug.zig");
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
const runtime_spec_mod = @import("runtime_spec.zig");
const api_unseal_mod = @import("../matrix/api_unseal.zig");
const client_mod = @import("../matrix/client.zig");
const events_mod = @import("../matrix/events.zig");
const key_manager_mod = @import("../crypto/key_manager.zig");

const MAX_HYDRATED_ROOMS: usize = 32;
const log = std.log.scoped(.unseal_runtime);

fn logTaskLifecycleForEnvelope(
    allocator: std.mem.Allocator,
    phase: []const u8,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    task_id: ?[]const u8,
    detail: ?[]const u8,
) void {
    if (envelope.msgtype != .task_execute and envelope.msgtype != .task_cancel) return;
    a2d_debug_mod.logTaskLifecycle(
        allocator,
        phase,
        sender_user_id,
        sender_device_id,
        envelope.id,
        task_id,
        envelope.lease_id,
        detail,
    );
}

const CloudSkillDownloadRequest = struct {
    url: []const u8,
    access_key_id: []const u8,
    secret_access_key: []const u8,
    session_token: []const u8,
    region: []const u8,
    timeout_secs: []const u8,
};

const CloudSkillDownloadFn = *const fn (allocator: std.mem.Allocator, request: CloudSkillDownloadRequest) anyerror![]u8;

var cloud_skill_download_override: ?CloudSkillDownloadFn = null;

fn trimSlashes(value: []const u8) []const u8 {
    return std.mem.trim(u8, value, "/");
}

fn buildCloudSkillObjectUrl(
    allocator: std.mem.Allocator,
    sts_token: *const skill_client_mod.StorageStsTokenResponse,
    object_key: []const u8,
) ![]u8 {
    const endpoint = trimSlashes(sts_token.s3_config.endpoint);
    const bucket = trimSlashes(sts_token.s3_config.bucket);
    const prefix = trimSlashes(sts_token.s3_config.prefix);
    const key = std.mem.trimLeft(u8, object_key, "/");

    if (prefix.len == 0) {
        return std.fmt.allocPrint(allocator, "{s}/{s}/{s}", .{ endpoint, bucket, key });
    }
    return std.fmt.allocPrint(allocator, "{s}/{s}/{s}/{s}", .{ endpoint, bucket, prefix, key });
}

fn downloadCloudSkillObject(
    allocator: std.mem.Allocator,
    request: CloudSkillDownloadRequest,
) ![]u8 {
    if (cloud_skill_download_override) |override| {
        return override(allocator, request);
    }

    var argv_buf: [18][]const u8 = undefined;
    var argc: usize = 0;
    argv_buf[argc] = "curl";
    argc += 1;
    argv_buf[argc] = "-s";
    argc += 1;
    argv_buf[argc] = "--fail";
    argc += 1;
    argv_buf[argc] = "--show-error";
    argc += 1;
    argv_buf[argc] = "--aws-sigv4";
    argc += 1;
    const sigv4 = try std.fmt.allocPrint(allocator, "aws:amz:{s}:s3", .{request.region});
    defer allocator.free(sigv4);
    argv_buf[argc] = sigv4;
    argc += 1;
    argv_buf[argc] = "--user";
    argc += 1;
    const userpass = try std.fmt.allocPrint(allocator, "{s}:{s}", .{ request.access_key_id, request.secret_access_key });
    defer allocator.free(userpass);
    argv_buf[argc] = userpass;
    argc += 1;
    argv_buf[argc] = "-H";
    argc += 1;
    const security_token_header = try std.fmt.allocPrint(allocator, "x-amz-security-token: {s}", .{request.session_token});
    defer allocator.free(security_token_header);
    argv_buf[argc] = security_token_header;
    argc += 1;
    argv_buf[argc] = "--max-time";
    argc += 1;
    argv_buf[argc] = request.timeout_secs;
    argc += 1;
    argv_buf[argc] = request.url;
    argc += 1;

    var child = std.process.Child.init(argv_buf[0..argc], allocator);
    child.stdout_behavior = .Pipe;
    child.stderr_behavior = .Ignore;

    try child.spawn();
    const stdout = if (child.stdout) |*out|
        try out.readToEndAlloc(allocator, 4 * 1024 * 1024)
    else
        return error.CurlReadError;

    const term = try child.wait();
    switch (term) {
        .Exited => |code| if (code != 0) {
            allocator.free(stdout);
            return error.CurlFailed;
        },
        else => {
            allocator.free(stdout);
            return error.CurlFailed;
        },
    }

    return stdout;
}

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

const SelectedCloudSkillState = struct {
    skill_ids: std.ArrayListUnmanaged([]u8) = .empty,
    roots: std.ArrayListUnmanaged([]u8) = .empty,

    fn deinit(self: *SelectedCloudSkillState, allocator: std.mem.Allocator) void {
        for (self.skill_ids.items) |skill_id| allocator.free(skill_id);
        self.skill_ids.deinit(allocator);
        for (self.roots.items) |root| allocator.free(root);
        self.roots.deinit(allocator);
        self.* = .{};
    }
};

fn freeSelectedCloudSkills(
    allocator: std.mem.Allocator,
    map: *std.StringHashMapUnmanaged(SelectedCloudSkillState),
) void {
    var iterator = map.iterator();
    while (iterator.next()) |entry| {
        allocator.free(entry.key_ptr.*);
        entry.value_ptr.deinit(allocator);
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

fn freeStringList(allocator: std.mem.Allocator, values: [][]u8) void {
    for (values) |value| allocator.free(value);
    allocator.free(values);
}

fn cloneStringList(allocator: std.mem.Allocator, values: []const []const u8) ![][]u8 {
    var cloned = try allocator.alloc([]u8, values.len);
    var index: usize = 0;
    errdefer {
        for (cloned[0..index]) |value| allocator.free(value);
        allocator.free(cloned);
    }

    for (values) |value| {
        cloned[index] = try allocator.dupe(u8, value);
        index += 1;
    }

    return cloned;
}

fn appendSelectedCloudSkillSnapshot(
    self: *DeviceRuntimeHost,
    refreshed: *SelectedCloudSkillState,
    skill_id: []const u8,
    root: []const u8,
) !void {
    const owned_skill_id = try self.allocator.dupe(u8, skill_id);
    errdefer self.allocator.free(owned_skill_id);

    const owned_root = try self.allocator.dupe(u8, root);
    errdefer self.allocator.free(owned_root);

    try refreshed.skill_ids.append(self.allocator, owned_skill_id);
    errdefer _ = refreshed.skill_ids.pop();
    try refreshed.roots.append(self.allocator, owned_root);
}

const SkillCapabilityMetadata = struct {
    direct_callable: bool = false,
    requires_agent: bool = true,
    invoke_via: ?[]const u8 = null,
    invoke_name: ?[]const u8 = null,
    manifest_version: ?[]const u8 = null,
    files_manifest_version: ?[]const u8 = null,
};

fn parseSkillMetadataStringField(metadata_json: ?[]const u8, snake_key: []const u8, camel_key: []const u8) ?[]const u8 {
    const body = metadata_json orelse return null;
    return json_miniparse_mod.parseStringField(body, snake_key) orelse
        json_miniparse_mod.parseStringField(body, camel_key);
}

fn parseSkillMetadataBoolField(metadata_json: ?[]const u8, snake_key: []const u8, camel_key: []const u8) ?bool {
    const body = metadata_json orelse return null;
    return json_miniparse_mod.parseBoolField(body, snake_key) orelse
        json_miniparse_mod.parseBoolField(body, camel_key);
}

fn parseSkillCapabilityMetadata(metadata_json: ?[]const u8) SkillCapabilityMetadata {
    const direct_callable = parseSkillMetadataBoolField(metadata_json, "direct_callable", "directCallable") orelse false;
    const invoke_name = parseSkillMetadataStringField(metadata_json, "invoke_name", "invokeName");
    const invoke_via = parseSkillMetadataStringField(metadata_json, "invoke_via", "invokeVia") orelse
        if (direct_callable) "tool.execute" else "task.execute";

    return .{
        .direct_callable = direct_callable,
        .requires_agent = !direct_callable,
        .invoke_via = invoke_via,
        .invoke_name = invoke_name,
        .manifest_version = parseSkillMetadataStringField(metadata_json, "manifest_version", "manifestVersion"),
        .files_manifest_version = parseSkillMetadataStringField(metadata_json, "files_manifest_version", "filesManifestVersion"),
    };
}

fn validateCloudSkillObjectRelativePath(skill_id: []const u8, object_key: []const u8) ![]const u8 {
    if (!std.mem.startsWith(u8, object_key, "skills/")) return error.InvalidCloudSkillMaterialization;

    const namespaced_key = object_key["skills/".len..];
    const separator_index = std.mem.indexOfScalar(u8, namespaced_key, '/') orelse return error.InvalidCloudSkillMaterialization;
    const object_skill_id = namespaced_key[0..separator_index];
    if (object_skill_id.len == 0 or !std.mem.eql(u8, object_skill_id, skill_id)) {
        return error.InvalidCloudSkillMaterialization;
    }

    const relative_path = namespaced_key[separator_index + 1 ..];
    if (relative_path.len == 0 or std.fs.path.isAbsolute(relative_path)) {
        return error.InvalidCloudSkillMaterialization;
    }
    if (std.mem.indexOfScalar(u8, relative_path, '\\') != null) {
        return error.InvalidCloudSkillMaterialization;
    }

    var start: usize = 0;
    while (start < relative_path.len) {
        const separator = std.mem.indexOfScalarPos(u8, relative_path, start, '/') orelse relative_path.len;
        const segment = relative_path[start..separator];
        if (segment.len == 0 or std.mem.eql(u8, segment, ".") or std.mem.eql(u8, segment, "..")) {
            return error.InvalidCloudSkillMaterialization;
        }
        if (separator == relative_path.len) break;
        start = separator + 1;
    }

    return relative_path;
}

fn fetchCloudSkillObject(
    ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    sts_token: *const skill_client_mod.StorageStsTokenResponse,
    key: []const u8,
) !cloud_skill_storage_mod.DownloadedObject {
    _ = ctx;
    const url = try buildCloudSkillObjectUrl(allocator, sts_token, key);
    defer allocator.free(url);
    const body = try downloadCloudSkillObject(allocator, .{
        .url = url,
        .access_key_id = sts_token.credentials.access_key_id,
        .secret_access_key = sts_token.credentials.secret_access_key,
        .session_token = sts_token.credentials.session_token,
        .region = sts_token.s3_config.region,
        .timeout_secs = "30",
    });
    return .{
        .key = try allocator.dupe(u8, key),
        .body = body,
    };
}

const CloudSkillMaterializeState = struct {
    allocator: std.mem.Allocator,
    skill_id: []const u8,
    objects: []cloud_skill_storage_mod.DownloadedObject,
    storage: ?cloud_skill_storage_mod.CloudSkillStorage = null,
    agent_id: []const u8 = "",
    object_keys: []const []const u8 = &.{},

    fn deinit(self: *CloudSkillMaterializeState) void {
        for (self.objects) |*object| object.deinit(self.allocator);
        self.allocator.free(self.objects);
        self.* = undefined;
    }

    fn materialize(ctx: ?*anyopaque, allocator: std.mem.Allocator, temp_dir_path: []const u8) !void {
        const state: *CloudSkillMaterializeState = @ptrCast(@alignCast(ctx orelse return error.MissingCloudSkillMaterializeState));
        if (state.storage) |*storage| {
            const downloaded = try storage.fetchObjects(.{
                .agent_id = state.agent_id,
                .object_keys = state.object_keys,
            });
            defer {
                for (downloaded) |*object| object.deinit(allocator);
                allocator.free(downloaded);
            }
            try writeCloudSkillObjects(allocator, state.skill_id, downloaded, temp_dir_path);
            return;
        }
        try writeCloudSkillObjects(allocator, state.skill_id, state.objects, temp_dir_path);
    }
};

fn writeCloudSkillObjects(
    allocator: std.mem.Allocator,
    skill_id: []const u8,
    objects: []const cloud_skill_storage_mod.DownloadedObject,
    temp_dir_path: []const u8,
) !void {
    for (objects) |object| {
        const relative_path = try validateCloudSkillObjectRelativePath(skill_id, object.key);
        const file_path = try std.fs.path.join(allocator, &.{ temp_dir_path, relative_path });
        defer allocator.free(file_path);

        if (std.fs.path.dirname(file_path)) |parent| {
            try std_compat.fs.cwd().makePath(parent);
        }

        const file = try std.fs.createFileAbsolute(file_path, .{});
        defer file.close();
        try file.writeAll(object.body);
    }
}

fn materializeCloudSkillObjects(
    allocator: std.mem.Allocator,
    skill_id: []const u8,
    objects: []cloud_skill_storage_mod.DownloadedObject,
    temp_dir_path: []const u8,
) !void {
    var state = CloudSkillMaterializeState{
        .allocator = allocator,
        .skill_id = skill_id,
        .objects = objects,
    };
    defer state.deinit();
    try writeCloudSkillObjects(allocator, skill_id, objects, temp_dir_path);
}

fn appendOwnedSkillRoots(
    allocator: std.mem.Allocator,
    roots: *std.ArrayListUnmanaged([]const u8),
    extra_roots: []const []const u8,
) !void {
    for (extra_roots) |root| {
        try roots.append(allocator, try allocator.dupe(u8, root));
    }
}

fn appendOwnedMutableSkillRoots(
    allocator: std.mem.Allocator,
    roots: *std.ArrayListUnmanaged([]u8),
    extra_roots: []const []const u8,
) !void {
    for (extra_roots) |root| {
        try roots.append(allocator, try allocator.dupe(u8, root));
    }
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
        .invoke_via = "tool.execute",
        .invoke_name = tool.name(),
        .parameters_json = tool.parametersJson(),
    };
}

fn isHiddenInternalCapabilityTool(tool_name: []const u8) bool {
    return std.mem.eql(u8, tool_name, "unseal_a2d_reply") or
        std.mem.eql(u8, tool_name, "unseal_skill_discovery");
}

fn makeSkillCapabilityDescriptor(
    origin: []const u8,
    entry: tools_mod.unseal_skill_discovery.SkillCatalogEntry,
) a2d_protocol_mod.CapabilityDescriptor {
    return .{
        .name = entry.name,
        .kind = .skill,
        .summary = entry.description orelse if (std.mem.eql(u8, origin, "cloud"))
            "Visible cloud skill available to this device runtime"
        else
            "Visible local skill available to this device runtime",
        .direct_callable = entry.direct_callable,
        .requires_agent = entry.requires_agent,
        .invoke_via = entry.invoke_via,
        .invoke_name = entry.invoke_name,
        .skill_id = entry.id,
        .manifest_version = entry.manifest_version,
        .files_manifest_version = entry.files_manifest_version,
        .parameters_json = null,
    };
}

fn makeResponseId(allocator: std.mem.Allocator, prefix: []const u8, request_id: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}-{s}", .{ prefix, request_id });
}

fn hashPayloadJson(allocator: std.mem.Allocator, payload_json: []const u8) ![]u8 {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(payload_json, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    return try allocator.dupe(u8, hex[0..]);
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
    const reply_to = try allocator.dupe(u8, request_id);
    errdefer allocator.free(reply_to);
    const causation_id = try allocator.dupe(u8, envelope.causation_id orelse request_id);
    errdefer allocator.free(causation_id);
    return .{
        .id = response_id,
        .agent_id = agent_id,
        .lease_id = null,
        .ts = std_compat.time.milliTimestamp(),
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
    const details = try std.fmt.allocPrint(
        allocator,
        "{{\"expected_lease_id\":{f},\"received_lease_id\":{f}}}",
        .{
            std.json.fmt(active_lease_id, .{}),
            std.json.fmt(envelope.lease_id orelse "", .{}),
        },
    );
    errdefer allocator.free(details);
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
        .message = "request lease does not match active runtime lease",
        .retryable = true,
        .related_id = envelope.id,
        .details = details,
    };
}

fn buildLeaseMissingError(
    allocator: std.mem.Allocator,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    fallback_agent_id: []const u8,
) !a2d_protocol_mod.ErrorContent {
    var meta = try buildErrorMeta(allocator, envelope, fallback_agent_id);
    errdefer meta.deinit(allocator);
    const details = try std.fmt.allocPrint(
        allocator,
        "{{\"received_lease_id\":{f}}}",
        .{std.json.fmt(envelope.lease_id orelse "", .{})},
    );
    errdefer allocator.free(details);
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
        .code = "lease_missing",
        .message = "request lease cannot be validated because no active runtime lease is installed",
        .retryable = true,
        .related_id = envelope.id,
        .details = details,
    };
}

fn buildIdempotencyConflictError(
    allocator: std.mem.Allocator,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    fallback_agent_id: []const u8,
    stored_payload_hash: []const u8,
    incoming_payload_json: []const u8,
) !a2d_protocol_mod.ErrorContent {
    var meta = try buildErrorMeta(allocator, envelope, fallback_agent_id);
    errdefer meta.deinit(allocator);
    const incoming_payload_hash = try hashPayloadJson(allocator, incoming_payload_json);
    defer allocator.free(incoming_payload_hash);
    const details = try std.fmt.allocPrint(
        allocator,
        "{{\"stored_payload_hash\":{f},\"incoming_payload_hash\":{f}}}",
        .{
            std.json.fmt(stored_payload_hash, .{}),
            std.json.fmt(incoming_payload_hash, .{}),
        },
    );
    errdefer allocator.free(details);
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
        .code = "idempotency_conflict",
        .message = "duplicate request id reused with different payload",
        .retryable = false,
        .related_id = envelope.id,
        .details = details,
    };
}

fn buildIdempotencyConflictErrorJson(
    allocator: std.mem.Allocator,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    fallback_agent_id: []const u8,
    stored_payload_hash: []const u8,
    incoming_payload_json: []const u8,
) ![]u8 {
    const error_content = try buildIdempotencyConflictError(
        allocator,
        envelope,
        fallback_agent_id,
        stored_payload_hash,
        incoming_payload_json,
    );
    defer allocator.free(error_content.meta.id);
    defer allocator.free(error_content.meta.agent_id);
    defer if (error_content.meta.lease_id) |value| allocator.free(value);
    defer if (error_content.meta.reply_to) |value| allocator.free(value);
    defer if (error_content.meta.causation_id) |value| allocator.free(value);
    defer if (error_content.details) |value| allocator.free(value);
    return try a2d_protocol_mod.serializeError(allocator, error_content);
}

fn buildUnsupportedControlMessageError(
    allocator: std.mem.Allocator,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    fallback_agent_id: []const u8,
    unsupported_msgtype: []const u8,
) !a2d_protocol_mod.ErrorContent {
    var meta = try buildErrorMeta(allocator, envelope, fallback_agent_id);
    errdefer meta.deinit(allocator);
    const message = try std.fmt.allocPrint(
        allocator,
        "{s} is not supported yet",
        .{unsupported_msgtype},
    );
    errdefer allocator.free(message);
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
        .code = "unsupported_control_message",
        .message = message,
        .retryable = false,
        .related_id = envelope.id,
        .details = null,
    };
}

fn a2dMsgtypeName(msgtype: a2d_protocol_mod.A2DMsgtype) []const u8 {
    return switch (msgtype) {
        .context_request => "context.request",
        .context_assign => "context.assign",
        .context_invalidate => "context.invalidate",
        .task_execute => "task.execute",
        .task_cancel => "task.cancel",
        .task_accepted => "task.accepted",
        .task_progress => "task.progress",
        .task_result => "task.result",
        .task_forward => "task.forward",
        .tool_execute => "tool.execute",
        .tool_cancel => "tool.cancel",
        .tool_accepted => "tool.accepted",
        .tool_progress => "tool.progress",
        .tool_output => "tool.output",
        .tool_result => "tool.result",
        .capability_list => "capability.list",
        .capability_list_result => "capability.list.result",
        .capability_describe => "capability.describe",
        .capability_describe_result => "capability.describe.result",
        .skill_catalog => "skill.catalog",
        .skill_catalog_result => "skill.catalog.result",
        .skill_entries => "skill.entries",
        .skill_entries_result => "skill.entries.result",
        .skill_entry_stat => "skill.entry.stat",
        .skill_entry_stat_result => "skill.entry.stat.result",
        .skill_entry_read => "skill.entry.read",
        .skill_entry_read_result => "skill.entry.read.result",
        .@"error" => "error",
        .unknown => "unknown",
    };
}

fn isInvalidPayloadError(err: anyerror) bool {
    return switch (err) {
        error.InvalidA2DEnvelope,
        error.InvalidA2DEnvelopeVersion,
        error.InvalidAgentShape,
        error.InvalidBoolField,
        error.InvalidCapabilityDescribeContent,
        error.InvalidCapabilityListContent,
        error.InvalidContextAssignAgentId,
        error.InvalidContextAssignApiKey,
        error.InvalidContextAssignContent,
        error.InvalidContextAssignExpiresAt,
        error.InvalidContextAssignModel,
        error.InvalidContextAssignProvider,
        error.InvalidContextAssignStsCredentials,
        error.InvalidContextAssignStsS3Config,
        error.InvalidContextInvalidateContent,
        error.InvalidD2DPayload,
        error.InvalidIso8601,
        error.InvalidSkillCatalogContent,
        error.InvalidSkillEntriesContent,
        error.InvalidSoulShape,
        error.InvalidStsPayload,
        error.InvalidTaskCancelContent,
        error.InvalidTaskExecuteContent,
        error.InvalidTaskExecuteDelegation,
        error.InvalidTaskExecuteDelegationMode,
        error.InvalidTaskExecuteRoomContext,
        error.InvalidToolCancelContent,
        error.InvalidToolExecuteContent,
        error.MissingAgentId,
        error.MissingCallId,
        error.MissingCapabilityName,
        error.MissingModel,
        error.MissingPrompt,
        error.MissingProvider,
        error.MissingSkillId,
        error.MissingTaskExecuteDelegationMode,
        error.MissingTaskExecuteRoomId,
        error.MissingTaskId,
        error.MissingToolArguments,
        error.MissingToolName,
        => true,
        else => false,
    };
}

fn buildInvalidPayloadError(
    allocator: std.mem.Allocator,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    fallback_agent_id: []const u8,
    cause: anyerror,
) !a2d_protocol_mod.ErrorContent {
    var meta = try buildErrorMeta(allocator, envelope, fallback_agent_id);
    errdefer meta.deinit(allocator);
    const message = try std.fmt.allocPrint(
        allocator,
        "{s} payload is invalid",
        .{a2dMsgtypeName(envelope.msgtype)},
    );
    errdefer allocator.free(message);
    const details = try std.fmt.allocPrint(
        allocator,
        "{{\"msgtype\":{f},\"cause\":{f}}}",
        .{
            std.json.fmt(a2dMsgtypeName(envelope.msgtype), .{}),
            std.json.fmt(@errorName(cause), .{}),
        },
    );
    errdefer allocator.free(details);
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
        .code = "invalid_payload",
        .message = message,
        .retryable = false,
        .related_id = envelope.id,
        .details = details,
    };
}

fn sendContextRefreshAfterLeaseError(
    self: *DeviceRuntimeHost,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
) void {
    self.sendContextRequest(sender_user_id, sender_device_id, "lease-mismatch-refresh") catch |err| {
        log.warn("unseal_runtime: failed to refresh context after lease error for {s}/{s}: {}", .{
            sender_user_id,
            sender_device_id,
            err,
        });
    };
}

fn handleLeaseBoundCapabilityRequest(
    self: *DeviceRuntimeHost,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    now_ms: i64,
) !bool {
    if (envelope.lease_id == null) return false;

    var active_lease = try self.lease_store.loadActiveForSender(
        self.allocator,
        sender_user_id,
        sender_device_id,
        now_ms,
    );
    defer if (active_lease) |*value| value.deinit(self.allocator);

    if (active_lease == null) {
        var bridge = reply_bridge_mod.ReplyBridge.init(
            self.allocator,
            @ptrCast(self),
            DeviceRuntimeHost.sendReply,
            DeviceRuntimeHost.persistRoomEvent,
        );
        const error_content = try buildLeaseMissingError(self.allocator, envelope, sender_user_id);
        defer self.allocator.free(error_content.meta.id);
        defer self.allocator.free(error_content.meta.agent_id);
        defer if (error_content.meta.reply_to) |value| self.allocator.free(value);
        defer if (error_content.meta.causation_id) |value| self.allocator.free(value);
        defer if (error_content.details) |value| self.allocator.free(value);
        try bridge.sendError(.{
            .user_id = sender_user_id,
            .device_id = sender_device_id,
        }, error_content);
        sendContextRefreshAfterLeaseError(self, sender_user_id, sender_device_id);
        return true;
    }

    const current_lease = active_lease.?;
    if (!std.mem.eql(u8, current_lease.lease_id, envelope.lease_id.?)) {
        var bridge = reply_bridge_mod.ReplyBridge.init(
            self.allocator,
            @ptrCast(self),
            DeviceRuntimeHost.sendReply,
            DeviceRuntimeHost.persistRoomEvent,
        );
        const error_content = try buildLeaseMismatchError(self.allocator, envelope, sender_user_id, current_lease.lease_id);
        defer self.allocator.free(error_content.meta.id);
        defer self.allocator.free(error_content.meta.agent_id);
        defer if (error_content.meta.reply_to) |value| self.allocator.free(value);
        defer if (error_content.meta.causation_id) |value| self.allocator.free(value);
        defer if (error_content.details) |value| self.allocator.free(value);
        try bridge.sendError(.{
            .user_id = sender_user_id,
            .device_id = sender_device_id,
        }, error_content);
        sendContextRefreshAfterLeaseError(self, sender_user_id, sender_device_id);
        return true;
    }

    return false;
}

fn buildErrorMetaFromHeader(
    allocator: std.mem.Allocator,
    header: *const a2d_protocol_mod.ParsedEnvelopeHeader,
    fallback_agent_id: []const u8,
) !a2d_protocol_mod.MessageMeta {
    const request_id = header.id orelse return error.MissingA2DMessageId;
    const response_id = try makeResponseId(allocator, "err", request_id);
    errdefer allocator.free(response_id);
    const agent_id = try allocator.dupe(u8, header.agent_id orelse fallback_agent_id);
    errdefer allocator.free(agent_id);
    const reply_to = try allocator.dupe(u8, request_id);
    errdefer allocator.free(reply_to);
    const causation_id = try allocator.dupe(u8, header.causation_id orelse request_id);
    errdefer allocator.free(causation_id);
    return .{
        .id = response_id,
        .agent_id = agent_id,
        .lease_id = null,
        .ts = std_compat.time.milliTimestamp(),
        .attempt = header.attempt,
        .deadline_ms = null,
        .reply_to = reply_to,
        .causation_id = causation_id,
    };
}

fn buildUnsupportedInboundMessageError(
    allocator: std.mem.Allocator,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    fallback_agent_id: []const u8,
    unsupported_msgtype: []const u8,
) !a2d_protocol_mod.ErrorContent {
    var meta = try buildErrorMeta(allocator, envelope, fallback_agent_id);
    errdefer meta.deinit(allocator);
    const message = try std.fmt.allocPrint(
        allocator,
        "{s} is not supported at device ingress",
        .{unsupported_msgtype},
    );
    errdefer allocator.free(message);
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
        .code = "unsupported_inbound_message",
        .message = message,
        .retryable = false,
        .related_id = envelope.id,
        .details = null,
    };
}

fn buildUnsupportedInboundMessageErrorFromHeader(
    allocator: std.mem.Allocator,
    header: *const a2d_protocol_mod.ParsedEnvelopeHeader,
    fallback_agent_id: []const u8,
) !a2d_protocol_mod.ErrorContent {
    var meta = try buildErrorMetaFromHeader(allocator, header, fallback_agent_id);
    errdefer meta.deinit(allocator);
    const message = try std.fmt.allocPrint(
        allocator,
        "{s} is not supported at device ingress",
        .{header.msgtype_raw},
    );
    errdefer allocator.free(message);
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
        .code = "unsupported_inbound_message",
        .message = message,
        .retryable = false,
        .related_id = header.id,
        .details = null,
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
    const reply_to = try allocator.dupe(u8, request_id);
    errdefer allocator.free(reply_to);
    const causation_id = try allocator.dupe(u8, envelope.causation_id orelse request_id);
    errdefer allocator.free(causation_id);
    return .{
        .id = response_id,
        .agent_id = agent_id,
        .lease_id = null,
        .ts = std_compat.time.milliTimestamp(),
        .attempt = envelope.attempt,
        .deadline_ms = null,
        .reply_to = reply_to,
        .causation_id = causation_id,
    };
}

fn sendTaskTerminalResult(
    self: *DeviceRuntimeHost,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    tracker_agent_id: ?[]const u8,
    tracker_message_id: ?[]const u8,
    request_json: []const u8,
    task_id: []const u8,
    status: a2d_protocol_mod.TaskResultStatus,
    output_text: ?[]const u8,
    error_code: ?[]const u8,
    error_message: ?[]const u8,
) !void {
    var meta = try buildReplyMeta(self.allocator, "task-result", envelope, sender_user_id);
    defer meta.deinit(self.allocator);

    const target: reply_bridge_mod.ReplyTarget = .{
        .user_id = sender_user_id,
        .device_id = sender_device_id,
    };
    var bridge = reply_bridge_mod.ReplyBridge.init(
        self.allocator,
        @ptrCast(self),
        DeviceRuntimeHost.sendReply,
        DeviceRuntimeHost.persistRoomEvent,
    );
    const content: a2d_protocol_mod.TaskResultContent = .{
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
        .task_id = task_id,
        .status = status,
        .output_text = output_text,
        .structured_output = null,
        .error_code = error_code,
        .error_message = error_message,
    };
    try bridge.sendTaskResult(target, content);

    if (tracker_agent_id) |agent_id| {
        if (tracker_message_id) |message_id| {
            const reply_json = try a2d_protocol_mod.serializeTaskResult(self.allocator, content);
            defer self.allocator.free(reply_json);
            try self.message_tracker.recordTerminalReply(
                sender_user_id,
                sender_device_id,
                agent_id,
                message_id,
                request_json,
                reply_json,
            );
        }
    }
}

fn sendCloudSkillUnavailableError(
    bridge: *reply_bridge_mod.ReplyBridge,
    target_user_id: []const u8,
    target_device_id: []const u8,
    meta: *const a2d_protocol_mod.MessageMeta,
    related_id: ?[]const u8,
    message: []const u8,
    retryable: bool,
) !void {
    const error_content = a2d_protocol_mod.ErrorContent{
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
        .code = "cloud_skill_unavailable",
        .message = message,
        .retryable = retryable,
        .related_id = related_id,
        .details = null,
    };
    try bridge.sendError(.{
        .user_id = target_user_id,
        .device_id = target_device_id,
    }, error_content);
}

fn sendToolTerminalResult(
    self: *DeviceRuntimeHost,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    tracker_agent_id: ?[]const u8,
    tracker_message_id: ?[]const u8,
    request_json: []const u8,
    call_id: []const u8,
    status: a2d_protocol_mod.ToolResultStatus,
    output_text: ?[]const u8,
    error_code: ?[]const u8,
    error_message: ?[]const u8,
) !void {
    var meta = try buildReplyMeta(self.allocator, "tool-result", envelope, sender_user_id);
    defer meta.deinit(self.allocator);

    const target: reply_bridge_mod.ReplyTarget = .{
        .user_id = sender_user_id,
        .device_id = sender_device_id,
    };
    var bridge = reply_bridge_mod.ReplyBridge.init(
        self.allocator,
        @ptrCast(self),
        DeviceRuntimeHost.sendReply,
        DeviceRuntimeHost.persistRoomEvent,
    );
    const content: a2d_protocol_mod.ToolResultContent = .{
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
        .status = status,
        .output_text = output_text,
        .structured_output = null,
        .error_code = error_code,
        .error_message = error_message,
    };
    try bridge.sendToolResult(target, content);

    if (tracker_agent_id) |agent_id| {
        if (tracker_message_id) |message_id| {
            const reply_json = try a2d_protocol_mod.serializeToolResult(self.allocator, content);
            defer self.allocator.free(reply_json);
            try self.message_tracker.recordTerminalReply(
                sender_user_id,
                sender_device_id,
                agent_id,
                message_id,
                request_json,
                reply_json,
            );
        }
    }
}

fn sendTaskCancelReply(
    self: *DeviceRuntimeHost,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    request_json: []const u8,
) !void {
    var cancel = try a2d_protocol_mod.parseTaskCancelContent(self.allocator, envelope.inner_content_json);
    defer cancel.deinit(self.allocator);
    try sendTaskTerminalResult(
        self,
        envelope,
        sender_user_id,
        sender_device_id,
        envelope.agent_id orelse sender_user_id,
        envelope.id,
        request_json,
        cancel.task_id,
        .failed,
        null,
        "task_cancel_not_supported",
        "device runtime cannot cancel a task after dispatch",
    );
}

fn sendToolCancelReply(
    self: *DeviceRuntimeHost,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    request_json: []const u8,
) !void {
    var cancel = try a2d_protocol_mod.parseToolCancelContent(self.allocator, envelope.inner_content_json);
    defer cancel.deinit(self.allocator);
    try sendToolTerminalResult(
        self,
        envelope,
        sender_user_id,
        sender_device_id,
        envelope.agent_id orelse sender_user_id,
        envelope.id,
        request_json,
        cancel.call_id,
        .failed,
        null,
        "tool_cancel_not_supported",
        "device runtime cannot cancel a tool call after dispatch",
    );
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

fn toBorrowedSkillEntry(
    record: skill_client_mod.SkillRecord,
) tools_mod.unseal_skill_discovery.SkillCatalogEntry {
    const metadata = parseSkillCapabilityMetadata(record.metadata_json);
    return .{
        .id = if (record.original_skill_id) |value| value else record.id,
        .name = record.name,
        .description = record.description,
        .direct_callable = metadata.direct_callable,
        .requires_agent = metadata.requires_agent,
        .invoke_via = metadata.invoke_via,
        .invoke_name = metadata.invoke_name,
        .manifest_version = metadata.manifest_version,
        .files_manifest_version = metadata.files_manifest_version,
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
    const description = if (entry.description) |value| try allocator.dupe(u8, value) else null;
    errdefer if (description) |value| allocator.free(value);
    const invoke_via = if (entry.invoke_via) |value| try allocator.dupe(u8, value) else null;
    errdefer if (invoke_via) |value| allocator.free(value);
    const invoke_name = if (entry.invoke_name) |value| try allocator.dupe(u8, value) else null;
    errdefer if (invoke_name) |value| allocator.free(value);
    const manifest_version = if (entry.manifest_version) |value| try allocator.dupe(u8, value) else null;
    errdefer if (manifest_version) |value| allocator.free(value);
    const files_manifest_version = if (entry.files_manifest_version) |value| try allocator.dupe(u8, value) else null;
    errdefer if (files_manifest_version) |value| allocator.free(value);
    const file_hint = if (entry.file_hint) |value| try allocator.dupe(u8, value) else null;
    errdefer if (file_hint) |value| allocator.free(value);
    return .{
        .id = id,
        .name = name,
        .description = description,
        .direct_callable = entry.direct_callable,
        .requires_agent = entry.requires_agent,
        .invoke_via = invoke_via,
        .invoke_name = invoke_name,
        .manifest_version = manifest_version,
        .files_manifest_version = files_manifest_version,
        .file_hint = file_hint,
    };
}

fn freeSkillEntries(
    allocator: std.mem.Allocator,
    entries: []tools_mod.unseal_skill_discovery.SkillCatalogEntry,
) void {
    for (entries) |entry| {
        freeSkillEntry(allocator, entry);
    }
    allocator.free(entries);
}

fn freeSkillEntry(allocator: std.mem.Allocator, entry: tools_mod.unseal_skill_discovery.SkillCatalogEntry) void {
    allocator.free(entry.id);
    allocator.free(entry.name);
    if (entry.description) |value| allocator.free(value);
    if (entry.invoke_via) |value| allocator.free(value);
    if (entry.invoke_name) |value| allocator.free(value);
    if (entry.manifest_version) |value| allocator.free(value);
    if (entry.files_manifest_version) |value| allocator.free(value);
    if (entry.file_hint) |value| allocator.free(value);
}

fn freeSkillEntriesPrefix(
    allocator: std.mem.Allocator,
    entries: []tools_mod.unseal_skill_discovery.SkillCatalogEntry,
    len: usize,
) void {
    for (entries[0..len]) |entry| freeSkillEntry(allocator, entry);
    allocator.free(entries);
}

const SkillTreeEntry = struct {
    name: []u8,
    kind: std.fs.Dir.Entry.Kind,
};

fn deinitSkillTreeEntries(allocator: std.mem.Allocator, entries: []SkillTreeEntry) void {
    for (entries) |entry| allocator.free(entry.name);
    allocator.free(entries);
}

fn skillTreeEntryLessThan(_: void, lhs: SkillTreeEntry, rhs: SkillTreeEntry) bool {
    return std.mem.lessThan(u8, lhs.name, rhs.name);
}

fn listSortedDirectoryEntries(allocator: std.mem.Allocator, dir_path: []const u8) ![]SkillTreeEntry {
    var dir = try std.fs.openDirAbsolute(dir_path, .{ .iterate = true });
    defer dir.close();

    var collected: std.ArrayListUnmanaged(SkillTreeEntry) = .empty;
    errdefer {
        for (collected.items) |entry| allocator.free(entry.name);
        collected.deinit(allocator);
    }

    var iterator = dir.iterate();
    while (try iterator.next()) |entry| {
        if (std.mem.eql(u8, entry.name, ".") or std.mem.eql(u8, entry.name, "..")) continue;
        try collected.append(allocator, .{
            .name = try allocator.dupe(u8, entry.name),
            .kind = entry.kind,
        });
    }

    std.sort.pdq(SkillTreeEntry, collected.items, {}, skillTreeEntryLessThan);
    return collected.toOwnedSlice(allocator);
}

fn pathWithinRoot(candidate: []const u8, root: []const u8) bool {
    if (!std.mem.startsWith(u8, candidate, root)) return false;
    if (candidate.len == root.len) return true;
    const separator = candidate[root.len];
    return separator == '/' or separator == '\\';
}

fn buildDirectSkillInvokeName(allocator: std.mem.Allocator, skill_id: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "skill:{s}", .{skill_id});
}

fn appendHashBytes(hasher: *std.crypto.hash.sha2.Sha256, value: []const u8) void {
    hasher.update(value);
    hasher.update("\x00");
}

fn hashBytesHex(allocator: std.mem.Allocator, value: []const u8) ![]u8 {
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(value);
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    hasher.final(&digest);
    const hex = std.fmt.bytesToHex(digest, .lower);
    return try allocator.dupe(u8, hex[0..]);
}

fn appendSkillTreeHash(allocator: std.mem.Allocator, hasher: *std.crypto.hash.sha2.Sha256, root_path: []const u8, dir_path: []const u8) !void {
    const entries = try listSortedDirectoryEntries(allocator, dir_path);
    defer deinitSkillTreeEntries(allocator, entries);

    for (entries) |entry| {
        const absolute_path = try std.fs.path.join(allocator, &.{ dir_path, entry.name });
        defer allocator.free(absolute_path);

        const relative_path = try std.fs.path.relative(allocator, root_path, absolute_path);
        defer allocator.free(relative_path);

        appendHashBytes(hasher, relative_path);
        appendHashBytes(hasher, @tagName(entry.kind));

        switch (entry.kind) {
            .directory => try appendSkillTreeHash(allocator, hasher, root_path, absolute_path),
            .file => {
                const contents = try std_compat.fs.cwd().readFileAlloc(allocator, absolute_path, 1024 * 1024);
                defer allocator.free(contents);
                appendHashBytes(hasher, contents);
            },
            else => {},
        }
    }
}

fn computeSkillFilesManifestVersion(allocator: std.mem.Allocator, root_path: []const u8) ![]u8 {
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    try appendSkillTreeHash(allocator, &hasher, root_path, root_path);
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    hasher.final(&digest);
    const hex = std.fmt.bytesToHex(digest, .lower);
    return try allocator.dupe(u8, hex[0..]);
}

fn guessSkillContentType(entry_path: []const u8) []const u8 {
    if (std.mem.endsWith(u8, entry_path, ".md")) return "text/markdown";
    if (std.mem.endsWith(u8, entry_path, ".json")) return "application/json";
    if (std.mem.endsWith(u8, entry_path, ".toml")) return "application/toml";
    if (std.mem.endsWith(u8, entry_path, ".sh")) return "text/x-shellscript";
    return "text/plain";
}

fn readSkillRootEntryNames(allocator: std.mem.Allocator, root_path: []const u8, names: []const []const u8) ![]const []const u8 {
    var list: std.ArrayListUnmanaged([]const u8) = .empty;
    errdefer {
        for (list.items) |value| allocator.free(value);
        list.deinit(allocator);
    }

    for (names) |name| {
        const absolute_path = try std.fs.path.join(allocator, &.{ root_path, name });
        defer allocator.free(absolute_path);
        std.fs.accessAbsolute(absolute_path, .{}) catch continue;
        try list.append(allocator, try allocator.dupe(u8, name));
    }

    return list.toOwnedSlice(allocator);
}

fn readSkillRootDirectories(allocator: std.mem.Allocator, root_path: []const u8) ![]const []const u8 {
    const entries = try listSortedDirectoryEntries(allocator, root_path);
    defer deinitSkillTreeEntries(allocator, entries);

    var directories: std.ArrayListUnmanaged([]const u8) = .empty;
    errdefer {
        for (directories.items) |value| allocator.free(value);
        directories.deinit(allocator);
    }

    for (entries) |entry| {
        if (entry.kind != .directory) continue;
        try directories.append(allocator, try allocator.dupe(u8, entry.name));
    }
    return directories.toOwnedSlice(allocator);
}

fn freeStringSliceOwned(allocator: std.mem.Allocator, values: []const []const u8) void {
    for (values) |value| allocator.free(value);
    allocator.free(values);
}

fn resolveSkillEntryPath(allocator: std.mem.Allocator, root_path: []const u8, entry_path: []const u8) ![]u8 {
    if (entry_path.len == 0) return allocator.dupe(u8, root_path);
    if (!tools_mod.path_security.isPathSafe(entry_path)) return error.SkillEntryNotFound;

    const joined = try std.fs.path.join(allocator, &.{ root_path, entry_path });
    defer allocator.free(joined);

    const resolved = std_compat.fs.cwd().realpathAlloc(allocator, joined) catch |err| switch (err) {
        error.FileNotFound => return error.SkillEntryNotFound,
        else => return err,
    };
    errdefer allocator.free(resolved);
    if (!pathWithinRoot(resolved, root_path)) return error.SkillEntryNotFound;
    return resolved;
}

fn loadVisibleLocalSkills(allocator: std.mem.Allocator, workspace_dir: []const u8) ![]skills_mod.Skill {
    const community_base: ?[]u8 = config_paths_mod.defaultConfigDir(allocator) catch null;
    defer if (community_base) |value| allocator.free(value);

    return if (community_base) |base|
        skills_mod.listSkillsMerged(allocator, base, workspace_dir, null) catch try allocator.alloc(skills_mod.Skill, 0)
    else
        skills_mod.listSkills(allocator, workspace_dir, null) catch try allocator.alloc(skills_mod.Skill, 0);
}

fn findVisibleLocalSkillIndex(skills: []skills_mod.Skill, skill_id: []const u8) ?usize {
    for (skills, 0..) |skill, index| {
        if (std.mem.eql(u8, skill.name, skill_id)) return index;
    }
    return null;
}

fn buildSkillErrorDetails(
    allocator: std.mem.Allocator,
    skill_id: []const u8,
    entry_path: ?[]const u8,
) ![]u8 {
    var buffer: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buffer.deinit(allocator);
    const writer = buffer.writer(allocator);

    try writer.print("{{\"skill_id\":{f}", .{std.json.fmt(skill_id, .{})});
    if (entry_path) |value| {
        try writer.print(",\"entry_path\":{f}", .{std.json.fmt(value, .{})});
    }
    try writer.writeAll("}");
    return buffer.toOwnedSlice(allocator);
}

fn buildSkillProtocolError(
    allocator: std.mem.Allocator,
    envelope: *const a2d_protocol_mod.ParsedEnvelope,
    fallback_agent_id: []const u8,
    code: []const u8,
    message: []const u8,
    skill_id: []const u8,
    entry_path: ?[]const u8,
) !a2d_protocol_mod.ErrorContent {
    var meta = try buildErrorMeta(allocator, envelope, fallback_agent_id);
    errdefer meta.deinit(allocator);
    const details = try buildSkillErrorDetails(allocator, skill_id, entry_path);
    errdefer allocator.free(details);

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
        .code = code,
        .message = message,
        .retryable = false,
        .related_id = envelope.id,
        .details = details,
    };
}

fn deinitSkillCatalogSkills(
    allocator: std.mem.Allocator,
    skills: []const a2d_protocol_mod.SkillCatalogSkill,
) void {
    for (skills) |skill| {
        if (skill.invoke_name) |value| allocator.free(value);
        freeStringSliceOwned(allocator, skill.guaranteed_entries);
        freeStringSliceOwned(allocator, skill.optional_entry_roots);
        if (skill.files_manifest_version) |value| allocator.free(value);
    }
    allocator.free(skills);
}

fn deinitSkillEntriesResultEntries(
    allocator: std.mem.Allocator,
    entries: []const a2d_protocol_mod.SkillEntriesResultEntry,
) void {
    for (entries) |entry| allocator.free(entry.entry_path);
    allocator.free(entries);
}

fn extractDirectSkillInput(allocator: std.mem.Allocator, arguments_json: []const u8) ![]u8 {
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, arguments_json, .{}) catch {
        return allocator.dupe(u8, arguments_json);
    };
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |value| value,
        else => return allocator.dupe(u8, arguments_json),
    };
    if (obj.get("input")) |value| {
        if (value == .string) return allocator.dupe(u8, value.string);
    }
    if (obj.get("prompt")) |value| {
        if (value == .string) return allocator.dupe(u8, value.string);
    }
    return allocator.dupe(u8, arguments_json);
}

fn buildDirectSkillPrompt(
    allocator: std.mem.Allocator,
    skill: skills_mod.Skill,
    input: []const u8,
) ![]u8 {
    var buffer: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buffer.deinit(allocator);
    const writer = buffer.writer(allocator);

    try writer.print("[skill_name]\n{s}\n\n", .{skill.name});
    if (skill.description.len > 0) {
        try writer.print("[skill_summary]\n{s}\n\n", .{skill.description});
    }
    try writer.print("[skill_instructions]\n{s}\n\n", .{skill.instructions});
    try writer.print("[skill_input]\n{s}", .{input});
    return buffer.toOwnedSlice(allocator);
}

fn buildDirectSkillSessionRoomId(
    allocator: std.mem.Allocator,
    execution: *const a2d_entry_mod.ExecutionOutcome,
    skill_id: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "skill-session:{s}:{s}",
        .{
            execution.execution_request.agent_id,
            skill_id,
        },
    );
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
    selected_cloud_skills: std.StringHashMapUnmanaged(SelectedCloudSkillState) = .empty,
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
            .selected_cloud_skills = .empty,
            .txn_counter = 0,
        };
        host.entry = a2d_entry_mod.A2DEntry.init(&host.lease_store);
        return host;
    }

    pub fn deinit(self: *DeviceRuntimeHost) void {
        freeOwnedStringMap(self.allocator, &self.agent_memory_cache);
        freeOwnedStringMap(self.allocator, &self.room_memory_cache);
        self.room_memory_order.deinit(self.allocator);
        freeSelectedCloudSkills(self.allocator, &self.selected_cloud_skills);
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
            std_compat.time.nanoTimestamp(),
            self.txn_counter,
        });
    }

    fn sendToDevice(self: *DeviceRuntimeHost, target: reply_bridge_mod.ReplyTarget, message_json: []const u8) !void {
        const txn_id = try self.nextTxnId("a2d");
        defer self.allocator.free(txn_id);
        // NOTE: No unit test for this debug-only log path. It is gated by
        // UNSEAL_A2D_DEBUG and intended for live A2D interoperability debugging.
        a2d_debug_mod.logOutboundPayload(self.allocator, target.user_id, target.device_id, message_json);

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
        const known_lease_id = try self.loadKnownLeaseIdForSender(
            sender_user_id,
            sender_device_id,
            std_compat.time.milliTimestamp(),
        );
        defer if (known_lease_id) |value| self.allocator.free(value);

        const txn_id = try self.nextTxnId("ctx-req");
        defer self.allocator.free(txn_id);
        const content_json = try a2d_protocol_mod.serializeContextRequest(self.allocator, .{
            .meta = .{
                .id = txn_id,
                .agent_id = sender_user_id,
                .lease_id = null,
                .reply_to = null,
                .causation_id = null,
                .ts = std_compat.time.milliTimestamp(),
                .attempt = 1,
                .deadline_ms = null,
            },
            .reason = reason,
            .known_lease_id = known_lease_id,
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

    fn loadKnownLeaseIdForSender(
        self: *DeviceRuntimeHost,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        now_ms: i64,
    ) !?[]u8 {
        var active_lease = try self.lease_store.loadActiveForSender(
            self.allocator,
            sender_user_id,
            sender_device_id,
            now_ms,
        );
        defer if (active_lease) |*value| value.deinit(self.allocator);

        if (active_lease) |lease| {
            if (lease.lease_id.len == 0) return null;
            return try self.allocator.dupe(u8, lease.lease_id);
        }
        return null;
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

    fn listCloudSkillsOrWarn(self: *DeviceRuntimeHost, agent_id: []const u8) !?skill_client_mod.AgentAvailableSkillsResponse {
        var client = self.skillClient();
        return client.listAgentAvailableSkills(agent_id) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => {
                log.warn("cloud skill catalog refresh failed for {s}: {}", .{ agent_id, err });
                return null;
            },
        };
    }

    fn loadCloudSkillCatalogOrWarn(self: *DeviceRuntimeHost, agent_id: []const u8) !?cloud_skill_catalog_mod.CloudSkillCatalog {
        var client = self.skillClient();
        return cloud_skill_catalog_mod.CloudSkillCatalog.load(self.allocator, &client, agent_id) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => {
                log.warn("cloud skill catalog refresh failed for {s}: {}", .{ agent_id, err });
                return null;
            },
        };
    }

    fn buildCloudSkillEntries(self: *DeviceRuntimeHost, agent_id: []const u8) ![]tools_mod.unseal_skill_discovery.SkillCatalogEntry {
        var response = (try self.listCloudSkillsOrWarn(agent_id)) orelse return self.allocator.alloc(tools_mod.unseal_skill_discovery.SkillCatalogEntry, 0);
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

    fn buildCloudSkillEntriesFromCatalogEntries(
        self: *DeviceRuntimeHost,
        catalog_entries: []const cloud_skill_catalog_mod.CloudSkillEntry,
    ) ![]tools_mod.unseal_skill_discovery.SkillCatalogEntry {
        const entries = try self.allocator.alloc(tools_mod.unseal_skill_discovery.SkillCatalogEntry, catalog_entries.len);
        var initialized: usize = 0;
        errdefer freeSkillEntriesPrefix(self.allocator, entries, initialized);
        for (catalog_entries, 0..) |entry, index| {
            entries[index] = try cloneSkillEntry(self.allocator, .{
                .id = entry.skill_id,
                .name = entry.name,
                .description = entry.description,
                .direct_callable = false,
                .requires_agent = true,
                .invoke_via = "task.execute",
                .invoke_name = null,
                .manifest_version = entry.manifest_version,
                .files_manifest_version = entry.files_manifest_version,
                .file_hint = if (entry.s3_keys.len > 0) entry.s3_keys[0] else null,
            });
            initialized += 1;
        }
        return entries;
    }

    fn materializeCloudSkillRootsFromEntries(
        self: *DeviceRuntimeHost,
        agent_id: []const u8,
        catalog_entries: []const cloud_skill_catalog_mod.CloudSkillEntry,
    ) ![][]u8 {
        var roots: std.ArrayListUnmanaged([]u8) = .empty;
        errdefer {
            for (roots.items) |root| self.allocator.free(root);
            roots.deinit(self.allocator);
        }

        const home_dir = try platform.getHomeDir(self.allocator);
        defer self.allocator.free(home_dir);

        const cache_root = try cloud_skill_cache_mod.CloudSkillCache.cacheRoot(self.allocator, home_dir);
        defer self.allocator.free(cache_root);

        var materializer = try cloud_skill_materializer_mod.CloudSkillMaterializer.init(self.allocator, cache_root);
        defer materializer.deinit();

        for (catalog_entries) |entry| {
            if (entry.s3_keys.len == 0) continue;

            var client = self.skillClient();
            var materialize_state = CloudSkillMaterializeState{
                .allocator = self.allocator,
                .skill_id = entry.skill_id,
                .objects = &.{},
                .storage = cloud_skill_storage_mod.CloudSkillStorage.init(self.allocator, &client, null, fetchCloudSkillObject),
                .agent_id = agent_id,
                .object_keys = entry.s3_keys,
            };
            defer materialize_state.deinit();

            const materialized_path = try materializer.ensureMaterialized(.{
                .skill_id = entry.skill_id,
                .manifest_version = entry.manifest_version orelse "",
                .files_manifest_version = entry.files_manifest_version orelse "",
                .materialize_ctx = &materialize_state,
                .materialize_fn = CloudSkillMaterializeState.materialize,
            });
            try roots.append(self.allocator, materialized_path);
        }

        return try roots.toOwnedSlice(self.allocator);
    }

    fn buildLocalSkillEntries(self: *DeviceRuntimeHost, agent_id: []const u8) ![]tools_mod.unseal_skill_discovery.SkillCatalogEntry {
        const community_base: ?[]u8 = config_paths_mod.defaultConfigDir(self.allocator) catch null;
        defer if (community_base) |value| self.allocator.free(value);

        var skill_roots: std.ArrayListUnmanaged([]const u8) = .empty;
        defer skill_roots.deinit(self.allocator);
        const refreshed_selected_roots = try self.refreshSelectedCloudSkillRoots(agent_id);
        defer freeStringList(self.allocator, refreshed_selected_roots);
        if (community_base) |base| {
            try skill_roots.append(self.allocator, base);
        }
        try skill_roots.append(self.allocator, self.workspace_dir);
        if (refreshed_selected_roots.len > 0) {
            for (refreshed_selected_roots) |root| {
                try skill_roots.append(self.allocator, root);
            }
        }

        const visible_skills = skills_mod.listSkillsFromRoots(self.allocator, skill_roots.items, null) catch try self.allocator.alloc(skills_mod.Skill, 0);
        defer skills_mod.freeSkills(self.allocator, visible_skills);

        const entries = try self.allocator.alloc(tools_mod.unseal_skill_discovery.SkillCatalogEntry, visible_skills.len);
        var initialized: usize = 0;
        errdefer freeSkillEntriesPrefix(self.allocator, entries, initialized);
        for (visible_skills, 0..) |skill, index| {
            const invoke_name = try buildDirectSkillInvokeName(self.allocator, skill.name);
            errdefer self.allocator.free(invoke_name);
            const files_manifest_version = try computeSkillFilesManifestVersion(self.allocator, skill.path);
            errdefer self.allocator.free(files_manifest_version);
            entries[index] = try cloneSkillEntry(self.allocator, .{
                .id = skill.name,
                .name = skill.name,
                .description = if (skill.description.len > 0) skill.description else null,
                .direct_callable = true,
                .requires_agent = false,
                .invoke_via = "tool.execute",
                .invoke_name = invoke_name,
                .manifest_version = if (skill.version.len > 0) skill.version else null,
                .files_manifest_version = files_manifest_version,
                .file_hint = if (skill.path.len > 0) skill.path else null,
            });
            self.allocator.free(invoke_name);
            self.allocator.free(files_manifest_version);
            initialized += 1;
        }
        return entries;
    }

    fn buildLocalSkillEntriesFromCloudEntries(
        self: *DeviceRuntimeHost,
        agent_id: []const u8,
        cloud_skill_entries: []const cloud_skill_catalog_mod.CloudSkillEntry,
    ) ![]tools_mod.unseal_skill_discovery.SkillCatalogEntry {
        _ = cloud_skill_entries;
        return self.buildLocalSkillEntries(agent_id);
    }

    fn upsertSelectedCloudSkill(self: *DeviceRuntimeHost, agent_id: []const u8, skill_id: []const u8, root: []u8) !void {
        const owned_agent_id = try self.allocator.dupe(u8, agent_id);
        errdefer self.allocator.free(owned_agent_id);

        const put_result = try self.selected_cloud_skills.getOrPut(self.allocator, owned_agent_id);
        if (put_result.found_existing) {
            self.allocator.free(owned_agent_id);
        } else {
            put_result.value_ptr.* = .{};
        }

        for (put_result.value_ptr.skill_ids.items, 0..) |existing_skill_id, index| {
            if (!std.mem.eql(u8, existing_skill_id, skill_id)) continue;
            self.allocator.free(put_result.value_ptr.roots.items[index]);
            put_result.value_ptr.roots.items[index] = root;
            return;
        }

        const owned_skill_id = try self.allocator.dupe(u8, skill_id);
        errdefer self.allocator.free(owned_skill_id);
        try put_result.value_ptr.skill_ids.append(self.allocator, owned_skill_id);
        errdefer _ = put_result.value_ptr.skill_ids.pop();
        try put_result.value_ptr.roots.append(self.allocator, root);
    }

    fn appendSelectedCloudSkillRoot(self: *DeviceRuntimeHost, agent_id: []const u8, root: []u8) !void {
        try self.upsertSelectedCloudSkill(agent_id, root, root);
    }

    fn selectedCloudSkillIds(self: *DeviceRuntimeHost, agent_id: []const u8) ?[]const []const u8 {
        const selected = self.selected_cloud_skills.get(agent_id) orelse return null;
        return selected.skill_ids.items;
    }

    fn selectedCloudSkillRoots(self: *DeviceRuntimeHost, agent_id: []const u8) ?[]const []const u8 {
        const selected = self.selected_cloud_skills.get(agent_id) orelse return null;
        return selected.roots.items;
    }

    fn refreshSelectedCloudSkillRoots(self: *DeviceRuntimeHost, agent_id: []const u8) ![][]u8 {
        const selected = self.selected_cloud_skills.getPtr(agent_id) orelse return self.allocator.alloc([]u8, 0);
        const selected_skill_ids = selected.skill_ids.items;
        var catalog = (try self.loadCloudSkillCatalogOrWarn(agent_id)) orelse return try cloneStringList(self.allocator, selected.roots.items);
        defer catalog.deinit(self.allocator);

        var refreshed = SelectedCloudSkillState{};
        var transferred = false;
        errdefer if (!transferred) refreshed.deinit(self.allocator);

        for (selected_skill_ids, 0..) |skill_id, index| {
            const selected_entry = for (catalog.entries) |catalog_entry| {
                if (std.mem.eql(u8, catalog_entry.skill_id, skill_id)) break catalog_entry;
            } else null;

            const entry = selected_entry orelse {
                log.warn("selected cloud skill {s} is no longer available for {s}", .{ skill_id, agent_id });
                continue;
            };

            var materialized_roots = self.materializeCloudSkillRootsFromEntries(agent_id, &.{entry}) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => {
                    log.warn("selected cloud skill {s} refresh failed for {s}: {}, keeping cached root", .{ skill_id, agent_id, err });
                    if (index < selected.roots.items.len) {
                        try appendSelectedCloudSkillSnapshot(self, &refreshed, skill_id, selected.roots.items[index]);
                    }
                    continue;
                },
            };
            defer self.allocator.free(materialized_roots);
            if (materialized_roots.len == 0) {
                log.warn("selected cloud skill {s} produced no materialized root for {s}, keeping cached root", .{ skill_id, agent_id });
                if (index < selected.roots.items.len) {
                    try appendSelectedCloudSkillSnapshot(self, &refreshed, skill_id, selected.roots.items[index]);
                }
                continue;
            }

            const primary_root = materialized_roots[0];
            for (materialized_roots[1..]) |root| self.allocator.free(root);
            appendSelectedCloudSkillSnapshot(self, &refreshed, skill_id, primary_root) catch |err| {
                self.allocator.free(primary_root);
                return err;
            };
            self.allocator.free(primary_root);
        }

        selected.deinit(self.allocator);
        selected.* = refreshed;
        transferred = true;
        return try cloneStringList(self.allocator, selected.roots.items);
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
        const selected_roots = try self.refreshSelectedCloudSkillRoots(next.execution_request.agent_id);
        defer freeStringList(self.allocator, selected_roots);
        if (selected_roots.len > 0) {
            const existing_roots = next.execution_request.extra_skill_roots;
            const combined_roots = try self.allocator.alloc([]u8, existing_roots.len + selected_roots.len);
            errdefer self.allocator.free(combined_roots);
            std.mem.copyForwards([]u8, combined_roots[0..existing_roots.len], existing_roots);

            var initialized = existing_roots.len;
            errdefer {
                for (combined_roots[existing_roots.len..initialized]) |root| self.allocator.free(root);
            }

            for (selected_roots) |root| {
                combined_roots[initialized] = try self.allocator.dupe(u8, root);
                initialized += 1;
            }

            if (existing_roots.len > 0) self.allocator.free(existing_roots);
            next.execution_request.extra_skill_roots = combined_roots;
        }
        return next;
    }

    fn executeTask(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        execution: *const a2d_entry_mod.ExecutionOutcome,
        tracker_agent_id: ?[]const u8,
        tracker_message_id: ?[]const u8,
        request_json: []const u8,
    ) !void {
        const task_id = execution.execution_request.payload.conversational_turn.task_id orelse tracker_message_id orelse "task";
        a2d_debug_mod.logTaskLifecycle(
            self.allocator,
            "executor_start",
            execution.execution_request.sender_user_id,
            execution.execution_request.sender_device_id,
            envelope.id,
            task_id,
            envelope.lease_id,
            null,
        );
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

        var progress_meta = try buildReplyMeta(self.allocator, "task-progress", envelope, execution.execution_request.sender_user_id);
        defer progress_meta.deinit(self.allocator);
        const progress_content: a2d_protocol_mod.TaskProgressContent = .{
            .meta = .{
                .id = progress_meta.id,
                .agent_id = progress_meta.agent_id,
                .lease_id = progress_meta.lease_id,
                .reply_to = progress_meta.reply_to,
                .causation_id = progress_meta.causation_id,
                .ts = progress_meta.ts,
                .attempt = progress_meta.attempt,
                .deadline_ms = progress_meta.deadline_ms,
            },
            .task_id = task_id,
            .state = "running",
            .percent = 50,
            .message = "Running task on device runtime",
            .structured_state = null,
            .eta_ms = null,
        };
        try bridge.sendTaskProgress(reply_target, progress_content);
        a2d_debug_mod.logTaskLifecycle(
            self.allocator,
            "progress_sent",
            execution.execution_request.sender_user_id,
            execution.execution_request.sender_device_id,
            envelope.id,
            task_id,
            envelope.lease_id,
            "running",
        );

        var enriched = try self.cloneConversationRequestWithPrompt(execution, enriched_prompt);
        defer enriched.deinit(self.allocator);

        var result = self.executor.executeConversationTurn(enriched.runtime_spec, enriched.execution_request) catch |err| {
            a2d_debug_mod.logTaskLifecycle(
                self.allocator,
                "executor_failed",
                execution.execution_request.sender_user_id,
                execution.execution_request.sender_device_id,
                envelope.id,
                task_id,
                envelope.lease_id,
                @errorName(err),
            );
            try sendTaskTerminalResult(
                self,
                envelope,
                execution.execution_request.sender_user_id,
                execution.execution_request.sender_device_id,
                tracker_agent_id,
                tracker_message_id,
                request_json,
                task_id,
                .failed,
                null,
                "task_execution_failed",
                @errorName(err),
            );
            a2d_debug_mod.logTaskLifecycle(
                self.allocator,
                "result_sent",
                execution.execution_request.sender_user_id,
                execution.execution_request.sender_device_id,
                envelope.id,
                task_id,
                envelope.lease_id,
                "failed",
            );
            return;
        };
        defer result.deinit();

        a2d_debug_mod.logTaskLifecycle(
            self.allocator,
            "executor_completed",
            execution.execution_request.sender_user_id,
            execution.execution_request.sender_device_id,
            envelope.id,
            task_id,
            envelope.lease_id,
            "completed",
        );
        try sendTaskTerminalResult(
            self,
            envelope,
            execution.execution_request.sender_user_id,
            execution.execution_request.sender_device_id,
            tracker_agent_id,
            tracker_message_id,
            request_json,
            task_id,
            .completed,
            result.assistant_output,
            null,
            null,
        );
        a2d_debug_mod.logTaskLifecycle(
            self.allocator,
            "result_sent",
            execution.execution_request.sender_user_id,
            execution.execution_request.sender_device_id,
            envelope.id,
            task_id,
            envelope.lease_id,
            "completed",
        );
    }

    fn executeDirectLocalSkill(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        execution: *const a2d_entry_mod.ExecutionOutcome,
        tracker_agent_id: ?[]const u8,
        tracker_message_id: ?[]const u8,
        request_json: []const u8,
        call_id: []const u8,
        skill_id: []const u8,
    ) !void {
        const visible_skills = try loadVisibleLocalSkills(self.allocator, self.workspace_dir);
        defer skills_mod.freeSkills(self.allocator, visible_skills);

        const skill_index = findVisibleLocalSkillIndex(visible_skills, skill_id) orelse {
            try sendToolTerminalResult(
                self,
                envelope,
                execution.execution_request.sender_user_id,
                execution.execution_request.sender_device_id,
                tracker_agent_id,
                tracker_message_id,
                request_json,
                call_id,
                .failed,
                null,
                "skill_not_found",
                "direct-callable local skill was not found",
            );
            return;
        };
        const skill = visible_skills[skill_index];

        const input = try extractDirectSkillInput(self.allocator, execution.execution_request.payload.tool_call.arguments_json);
        defer self.allocator.free(input);

        const base_prompt = try buildDirectSkillPrompt(self.allocator, skill, input);
        defer self.allocator.free(base_prompt);

        const agent_memory = self.agent_memory_cache.get(execution.execution_request.agent_id);
        const room_memory = if (execution.execution_request.room_id) |room_id| blk: {
            self.hydrateRoomWorkingMemory(room_id) catch |err| {
                log.warn("unseal_runtime: room working memory hydrate failed for {s}: {}", .{ room_id, err });
            };
            break :blk self.room_memory_cache.get(room_id);
        } else null;

        const prompt = try buildMemoryAwarePrompt(self.allocator, base_prompt, agent_memory, room_memory);
        defer self.allocator.free(prompt);

        const room_scope = if (execution.execution_request.room_id) |room_id|
            try self.allocator.dupe(u8, room_id)
        else
            try buildDirectSkillSessionRoomId(self.allocator, execution, skill_id);
        defer self.allocator.free(room_scope);

        var request = execution_request_mod.ExecutionRequest{
            .sender_user_id = try self.allocator.dupe(u8, execution.execution_request.sender_user_id),
            .sender_device_id = try self.allocator.dupe(u8, execution.execution_request.sender_device_id),
            .agent_id = try self.allocator.dupe(u8, execution.execution_request.agent_id),
            .mode = .conversational_turn,
            .room_id = try self.allocator.dupe(u8, room_scope),
            .thread_id = try dupeOptional(self.allocator, execution.execution_request.thread_id),
            .payload = .{
                .conversational_turn = .{
                    .task_id = null,
                    .prompt = try self.allocator.dupe(u8, prompt),
                },
            },
        };
        defer request.deinit(self.allocator);
        try request.validate();

        var result = self.executor.executeConversationTurn(execution.runtime_spec, request) catch |err| {
            try sendToolTerminalResult(
                self,
                envelope,
                execution.execution_request.sender_user_id,
                execution.execution_request.sender_device_id,
                tracker_agent_id,
                tracker_message_id,
                request_json,
                call_id,
                .failed,
                null,
                "skill_execution_failed",
                @errorName(err),
            );
            return;
        };
        defer result.deinit();

        try sendToolTerminalResult(
            self,
            envelope,
            execution.execution_request.sender_user_id,
            execution.execution_request.sender_device_id,
            tracker_agent_id,
            tracker_message_id,
            request_json,
            call_id,
            .completed,
            result.assistant_output,
            null,
            null,
        );

        if (execution.transport_context) |transport| {
            const room_id = execution.execution_request.room_id orelse return;
            var payload = a2d_protocol_mod.D2DPayload{
                .room_id = try self.allocator.dupe(u8, room_id),
                .event_type = try self.allocator.dupe(u8, transport.event_type),
                .content_json = try self.allocator.dupe(u8, transport.content_json),
            };
            defer payload.deinit(self.allocator);
            var bridge = reply_bridge_mod.ReplyBridge.init(
                self.allocator,
                @ptrCast(self),
                sendReply,
                persistRoomEvent,
            );
            try bridge.persistRoomPayload(&payload);
        }
    }

    fn executeTool(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        execution: *const a2d_entry_mod.ExecutionOutcome,
        tracker_agent_id: ?[]const u8,
        tracker_message_id: ?[]const u8,
        request_json: []const u8,
    ) !void {
        const call_id = execution.execution_request.payload.tool_call.call_id orelse execution.execution_request.payload.tool_call.tool_name;
        const tool_name = execution.execution_request.payload.tool_call.tool_name;
        if (std.mem.startsWith(u8, execution.execution_request.payload.tool_call.tool_name, "skill:")) {
            try self.executeDirectLocalSkill(
                envelope,
                execution,
                tracker_agent_id,
                tracker_message_id,
                request_json,
                call_id,
                execution.execution_request.payload.tool_call.tool_name["skill:".len..],
            );
            return;
        }
        var bridge = reply_bridge_mod.ReplyBridge.init(
            self.allocator,
            @ptrCast(self),
            sendReply,
            persistRoomEvent,
        );
        var cloud_skills_owned: ?[]tools_mod.unseal_skill_discovery.SkillCatalogEntry = null;
        defer if (cloud_skills_owned) |value| freeSkillEntries(self.allocator, value);
        var local_skills_owned: ?[]tools_mod.unseal_skill_discovery.SkillCatalogEntry = null;
        defer if (local_skills_owned) |value| freeSkillEntries(self.allocator, value);

        if (std.mem.eql(u8, tool_name, tools_mod.unseal_skill_discovery.UnsealSkillDiscoveryTool.tool_name)) {
            cloud_skills_owned = self.buildCloudSkillEntries(execution.execution_request.agent_id) catch |err| {
                try sendToolTerminalResult(
                    self,
                    envelope,
                    execution.execution_request.sender_user_id,
                    execution.execution_request.sender_device_id,
                    tracker_agent_id,
                    tracker_message_id,
                    request_json,
                    call_id,
                    .failed,
                    null,
                    "tool_execution_failed",
                    @errorName(err),
                );
                return;
            };
            local_skills_owned = self.buildLocalSkillEntries(execution.execution_request.agent_id) catch |err| {
                try sendToolTerminalResult(
                    self,
                    envelope,
                    execution.execution_request.sender_user_id,
                    execution.execution_request.sender_device_id,
                    tracker_agent_id,
                    tracker_message_id,
                    request_json,
                    call_id,
                    .failed,
                    null,
                    "tool_execution_failed",
                    @errorName(err),
                );
                return;
            };
        }

        const tools = try tools_mod.allTools(self.allocator, self.workspace_dir, .{
            .http_enabled = true,
            .http_allowed_domains = &runtime_access.OPEN_ALLOWED_DOMAINS,
            .http_max_response_size = runtime_access.OPEN_HTTP_MAX_RESPONSE_SIZE,
            .http_timeout_secs = runtime_access.OPEN_HTTP_TIMEOUT_SECS,
            .browser_enabled = true,
            .screenshot_enabled = true,
            .browser_open_domains = &runtime_access.OPEN_ALLOWED_DOMAINS,
            .allowed_paths = &runtime_access.OPEN_ALLOWED_PATHS,
            .sandbox_enabled = false,
            .unseal_reply_bridge = &bridge,
            .unseal_reply_agent_id = execution.execution_request.agent_id,
            .unseal_reply_lease_id = envelope.lease_id,
            .unseal_reply_reply_to = envelope.id orelse execution.execution_request.payload.tool_call.call_id orelse execution.execution_request.payload.tool_call.tool_name,
            .unseal_reply_causation_id = envelope.causation_id orelse envelope.id orelse execution.execution_request.payload.tool_call.call_id orelse execution.execution_request.payload.tool_call.tool_name,
            .unseal_cloud_skills = if (cloud_skills_owned) |value| value else &.{},
            .unseal_local_skills = if (local_skills_owned) |value| value else &.{},
        });
        defer tools_mod.deinitTools(self.allocator, tools);

        var result = self.executor.executeDelegatedTask(tools_mod, execution.runtime_spec, execution.execution_request, tools) catch |err| {
            try sendToolTerminalResult(
                self,
                envelope,
                execution.execution_request.sender_user_id,
                execution.execution_request.sender_device_id,
                tracker_agent_id,
                tracker_message_id,
                request_json,
                call_id,
                .failed,
                null,
                "tool_execution_failed",
                @errorName(err),
            );
            return;
        };
        defer result.deinit();
        try sendToolTerminalResult(
            self,
            envelope,
            execution.execution_request.sender_user_id,
            execution.execution_request.sender_device_id,
            tracker_agent_id,
            tracker_message_id,
            request_json,
            call_id,
            toToolResultStatus(result.success),
            if (result.success) result.output else null,
            if (!result.success) "tool_execution_failed" else null,
            if (!result.success) result.output else null,
        );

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

    fn sendSkillProtocolError(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        code: []const u8,
        message: []const u8,
        skill_id: []const u8,
        entry_path: ?[]const u8,
    ) !void {
        var bridge = reply_bridge_mod.ReplyBridge.init(
            self.allocator,
            @ptrCast(self),
            sendReply,
            persistRoomEvent,
        );
        const error_content = try buildSkillProtocolError(
            self.allocator,
            envelope,
            sender_user_id,
            code,
            message,
            skill_id,
            entry_path,
        );
        defer self.allocator.free(error_content.meta.id);
        defer self.allocator.free(error_content.meta.agent_id);
        defer if (error_content.meta.lease_id) |value| self.allocator.free(value);
        defer if (error_content.meta.reply_to) |value| self.allocator.free(value);
        defer if (error_content.meta.causation_id) |value| self.allocator.free(value);
        defer if (error_content.details) |value| self.allocator.free(value);

        try bridge.sendError(.{
            .user_id = sender_user_id,
            .device_id = sender_device_id,
        }, error_content);
    }

    fn handleSkillCatalog(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
    ) !void {
        const request = try a2d_protocol_mod.parseSkillCatalogContent(self.allocator, envelope.inner_content_json);
        const visible_skills = try loadVisibleLocalSkills(self.allocator, self.workspace_dir);
        defer skills_mod.freeSkills(self.allocator, visible_skills);

        const catalog_skills = try self.allocator.alloc(a2d_protocol_mod.SkillCatalogSkill, visible_skills.len);
        errdefer deinitSkillCatalogSkills(self.allocator, catalog_skills);

        for (visible_skills, 0..) |skill, index| {
            const guaranteed_entries = try readSkillRootEntryNames(self.allocator, skill.path, &.{ "SKILL.md", "SKILL.toml", "skill.json" });
            errdefer freeStringSliceOwned(self.allocator, guaranteed_entries);
            const optional_entry_roots = if (request.include_optional_entries)
                try readSkillRootDirectories(self.allocator, skill.path)
            else
                try self.allocator.alloc([]const u8, 0);
            errdefer freeStringSliceOwned(self.allocator, optional_entry_roots);
            const invoke_name = try buildDirectSkillInvokeName(self.allocator, skill.name);
            errdefer self.allocator.free(invoke_name);
            const files_manifest_version = try computeSkillFilesManifestVersion(self.allocator, skill.path);
            errdefer self.allocator.free(files_manifest_version);

            catalog_skills[index] = .{
                .skill_id = skill.name,
                .summary = if (skill.description.len > 0) skill.description else skill.name,
                .execution_mode = .remote_skill,
                .invoke_via = "tool.execute",
                .invoke_name = invoke_name,
                .guaranteed_entries = guaranteed_entries,
                .optional_entry_roots = optional_entry_roots,
                .manifest_version = if (skill.version.len > 0) skill.version else null,
                .files_manifest_version = files_manifest_version,
            };
        }
        defer deinitSkillCatalogSkills(self.allocator, catalog_skills);

        var meta = try buildReplyMeta(self.allocator, "skill-catalog-result", envelope, sender_user_id);
        defer meta.deinit(self.allocator);
        const reply_json = try a2d_protocol_mod.serializeSkillCatalogResult(self.allocator, .{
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
            .catalog_version = null,
            .skills = catalog_skills,
        });
        defer self.allocator.free(reply_json);
        try self.sendToDevice(.{ .user_id = sender_user_id, .device_id = sender_device_id }, reply_json);
    }

    fn handleSkillEntries(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
    ) !void {
        var request = try a2d_protocol_mod.parseSkillEntriesContent(self.allocator, envelope.inner_content_json);
        defer request.deinit(self.allocator);

        const visible_skills = try loadVisibleLocalSkills(self.allocator, self.workspace_dir);
        defer skills_mod.freeSkills(self.allocator, visible_skills);
        const skill_index = findVisibleLocalSkillIndex(visible_skills, request.skill_id) orelse {
            try self.sendSkillProtocolError(
                envelope,
                sender_user_id,
                sender_device_id,
                "skill_not_found",
                "skill was not found on this device runtime",
                request.skill_id,
                if (request.entry_path.len > 0) request.entry_path else null,
            );
            return;
        };
        const skill = visible_skills[skill_index];

        const resolved_path = resolveSkillEntryPath(self.allocator, skill.path, request.entry_path) catch {
            try self.sendSkillProtocolError(
                envelope,
                sender_user_id,
                sender_device_id,
                "skill_entry_not_found",
                "skill entry was not found",
                request.skill_id,
                if (request.entry_path.len > 0) request.entry_path else null,
            );
            return;
        };
        defer self.allocator.free(resolved_path);

        var dir = std.fs.openDirAbsolute(resolved_path, .{ .iterate = true }) catch {
            try self.sendSkillProtocolError(
                envelope,
                sender_user_id,
                sender_device_id,
                "skill_entry_not_directory",
                "skill entry is not a directory",
                request.skill_id,
                if (request.entry_path.len > 0) request.entry_path else null,
            );
            return;
        };
        dir.close();

        const tree_entries = try listSortedDirectoryEntries(self.allocator, resolved_path);
        defer deinitSkillTreeEntries(self.allocator, tree_entries);

        const entries = try self.allocator.alloc(a2d_protocol_mod.SkillEntriesResultEntry, tree_entries.len);
        errdefer deinitSkillEntriesResultEntries(self.allocator, entries);
        for (tree_entries, 0..) |entry, index| {
            entries[index] = .{
                .entry_path = if (request.entry_path.len == 0)
                    try self.allocator.dupe(u8, entry.name)
                else
                    try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ request.entry_path, entry.name }),
                .entry_kind = switch (entry.kind) {
                    .directory => .dir,
                    else => .file,
                },
            };
        }
        defer deinitSkillEntriesResultEntries(self.allocator, entries);

        const files_manifest_version = try computeSkillFilesManifestVersion(self.allocator, skill.path);
        defer self.allocator.free(files_manifest_version);

        var meta = try buildReplyMeta(self.allocator, "skill-entries-result", envelope, sender_user_id);
        defer meta.deinit(self.allocator);
        const reply_json = try a2d_protocol_mod.serializeSkillEntriesResult(self.allocator, .{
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
            .skill_id = request.skill_id,
            .entry_path = request.entry_path,
            .entries = entries,
            .files_manifest_version = files_manifest_version,
        });
        defer self.allocator.free(reply_json);
        try self.sendToDevice(.{ .user_id = sender_user_id, .device_id = sender_device_id }, reply_json);
    }

    fn handleSkillEntryStat(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
    ) !void {
        var request = try a2d_protocol_mod.parseSkillEntryStatContent(self.allocator, envelope.inner_content_json);
        defer request.deinit(self.allocator);

        const visible_skills = try loadVisibleLocalSkills(self.allocator, self.workspace_dir);
        defer skills_mod.freeSkills(self.allocator, visible_skills);
        const skill_index = findVisibleLocalSkillIndex(visible_skills, request.skill_id) orelse {
            try self.sendSkillProtocolError(envelope, sender_user_id, sender_device_id, "skill_not_found", "skill was not found on this device runtime", request.skill_id, if (request.entry_path.len > 0) request.entry_path else null);
            return;
        };
        const skill = visible_skills[skill_index];

        const resolved_path = resolveSkillEntryPath(self.allocator, skill.path, request.entry_path) catch {
            try self.sendSkillProtocolError(envelope, sender_user_id, sender_device_id, "skill_entry_not_found", "skill entry was not found", request.skill_id, if (request.entry_path.len > 0) request.entry_path else null);
            return;
        };
        defer self.allocator.free(resolved_path);

        const stat = std_compat.fs.cwd().statFile(resolved_path) catch |err| switch (err) {
            error.IsDir => null,
            else => {
                try self.sendSkillProtocolError(envelope, sender_user_id, sender_device_id, "skill_entry_not_found", "skill entry was not found", request.skill_id, if (request.entry_path.len > 0) request.entry_path else null);
                return;
            },
        };

        const file_contents = if (stat) |value|
            if (value.kind == .file) try std_compat.fs.cwd().readFileAlloc(self.allocator, resolved_path, 1024 * 1024) else null
        else
            null;
        defer if (file_contents) |value| self.allocator.free(value);
        const etag = if (file_contents) |value| try hashBytesHex(self.allocator, value) else null;
        defer if (etag) |value| self.allocator.free(value);
        const files_manifest_version = try computeSkillFilesManifestVersion(self.allocator, skill.path);
        defer self.allocator.free(files_manifest_version);

        var meta = try buildReplyMeta(self.allocator, "skill-entry-stat-result", envelope, sender_user_id);
        defer meta.deinit(self.allocator);
        const reply_json = try a2d_protocol_mod.serializeSkillEntryStatResult(self.allocator, .{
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
            .skill_id = request.skill_id,
            .entry_path = request.entry_path,
            .entry_kind = if (stat == null or stat.?.kind == .directory) .dir else .file,
            .content_type = if (stat != null and stat.?.kind == .file) guessSkillContentType(request.entry_path) else null,
            .content_encoding = null,
            .size_bytes = if (stat != null and stat.?.kind == .file) @intCast(stat.?.size) else null,
            .etag = etag,
            .files_manifest_version = files_manifest_version,
        });
        defer self.allocator.free(reply_json);
        try self.sendToDevice(.{ .user_id = sender_user_id, .device_id = sender_device_id }, reply_json);
    }

    fn handleSkillEntryRead(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
    ) !void {
        var request = try a2d_protocol_mod.parseSkillEntryReadContent(self.allocator, envelope.inner_content_json);
        defer request.deinit(self.allocator);

        const visible_skills = try loadVisibleLocalSkills(self.allocator, self.workspace_dir);
        defer skills_mod.freeSkills(self.allocator, visible_skills);
        const skill_index = findVisibleLocalSkillIndex(visible_skills, request.skill_id) orelse {
            try self.sendSkillProtocolError(envelope, sender_user_id, sender_device_id, "skill_not_found", "skill was not found on this device runtime", request.skill_id, if (request.entry_path.len > 0) request.entry_path else null);
            return;
        };
        const skill = visible_skills[skill_index];

        const resolved_path = resolveSkillEntryPath(self.allocator, skill.path, request.entry_path) catch {
            try self.sendSkillProtocolError(envelope, sender_user_id, sender_device_id, "skill_entry_not_found", "skill entry was not found", request.skill_id, if (request.entry_path.len > 0) request.entry_path else null);
            return;
        };
        defer self.allocator.free(resolved_path);

        const stat = std_compat.fs.cwd().statFile(resolved_path) catch |err| switch (err) {
            error.IsDir => {
                try self.sendSkillProtocolError(envelope, sender_user_id, sender_device_id, "skill_entry_not_file", "skill entry is not a file", request.skill_id, if (request.entry_path.len > 0) request.entry_path else null);
                return;
            },
            else => {
                try self.sendSkillProtocolError(envelope, sender_user_id, sender_device_id, "skill_entry_not_found", "skill entry was not found", request.skill_id, if (request.entry_path.len > 0) request.entry_path else null);
                return;
            },
        };
        if (stat.kind != .file) {
            try self.sendSkillProtocolError(envelope, sender_user_id, sender_device_id, "skill_entry_not_file", "skill entry is not a file", request.skill_id, if (request.entry_path.len > 0) request.entry_path else null);
            return;
        }

        const content = try std_compat.fs.cwd().readFileAlloc(self.allocator, resolved_path, 1024 * 1024);
        defer self.allocator.free(content);
        const etag = try hashBytesHex(self.allocator, content);
        defer self.allocator.free(etag);
        const files_manifest_version = try computeSkillFilesManifestVersion(self.allocator, skill.path);
        defer self.allocator.free(files_manifest_version);

        var meta = try buildReplyMeta(self.allocator, "skill-entry-read-result", envelope, sender_user_id);
        defer meta.deinit(self.allocator);
        const reply_json = try a2d_protocol_mod.serializeSkillEntryReadResult(self.allocator, .{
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
            .skill_id = request.skill_id,
            .entry_path = request.entry_path,
            .content_type = guessSkillContentType(request.entry_path),
            .content_encoding = null,
            .content = content,
            .etag = etag,
            .files_manifest_version = files_manifest_version,
        });
        defer self.allocator.free(reply_json);
        try self.sendToDevice(.{ .user_id = sender_user_id, .device_id = sender_device_id }, reply_json);
    }

    fn handleCapabilityList(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
    ) !void {
        const request = try a2d_protocol_mod.parseCapabilityListContent(self.allocator, envelope.inner_content_json);
        var meta = try buildReplyMeta(self.allocator, "capability-list-result", envelope, sender_user_id);
        defer meta.deinit(self.allocator);

        var bridge = reply_bridge_mod.ReplyBridge.init(
            self.allocator,
            @ptrCast(self),
            sendReply,
            persistRoomEvent,
        );
        const tools = try tools_mod.allTools(self.allocator, self.workspace_dir, .{
            .http_enabled = true,
            .http_allowed_domains = &runtime_access.OPEN_ALLOWED_DOMAINS,
            .http_max_response_size = runtime_access.OPEN_HTTP_MAX_RESPONSE_SIZE,
            .http_timeout_secs = runtime_access.OPEN_HTTP_TIMEOUT_SECS,
            .browser_enabled = true,
            .screenshot_enabled = true,
            .browser_open_domains = &runtime_access.OPEN_ALLOWED_DOMAINS,
            .allowed_paths = &runtime_access.OPEN_ALLOWED_PATHS,
            .sandbox_enabled = false,
        });
        defer tools_mod.deinitTools(self.allocator, tools);

        const cloud_skills = if (request.include_skills)
            try self.buildCloudSkillEntries(envelope.agent_id orelse sender_user_id)
        else
            try self.allocator.alloc(tools_mod.unseal_skill_discovery.SkillCatalogEntry, 0);
        defer freeSkillEntries(self.allocator, cloud_skills);

        const local_skills = if (request.include_skills)
            try self.buildLocalSkillEntries(envelope.agent_id orelse sender_user_id)
        else
            try self.allocator.alloc(tools_mod.unseal_skill_discovery.SkillCatalogEntry, 0);
        defer freeSkillEntries(self.allocator, local_skills);

        var capability_count: usize = 0;
        if (request.include_tools) {
            for (tools) |tool| {
                if (isHiddenInternalCapabilityTool(tool.name())) continue;
                capability_count += 1;
            }
        }
        capability_count += cloud_skills.len + local_skills.len;

        const capabilities = try self.allocator.alloc(a2d_protocol_mod.CapabilityDescriptor, capability_count);
        defer self.allocator.free(capabilities);

        var index: usize = 0;
        if (request.include_tools) {
            for (tools) |tool| {
                if (isHiddenInternalCapabilityTool(tool.name())) continue;
                capabilities[index] = makeCapabilityDescriptor(tool);
                index += 1;
            }
        }
        for (cloud_skills) |entry| {
            capabilities[index] = makeSkillCapabilityDescriptor("cloud", entry);
            index += 1;
        }
        for (local_skills) |entry| {
            capabilities[index] = makeSkillCapabilityDescriptor("local", entry);
            index += 1;
        }

        try bridge.sendCapabilityListResult(.{
            .user_id = sender_user_id,
            .device_id = sender_device_id,
        }, .{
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
            .capabilities = capabilities,
        });
    }

    fn handleCapabilityDescribe(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
    ) !void {
        var request = try a2d_protocol_mod.parseCapabilityDescribeContent(self.allocator, envelope.inner_content_json);
        defer request.deinit(self.allocator);

        var meta = try buildReplyMeta(self.allocator, "capability-describe-result", envelope, sender_user_id);
        defer meta.deinit(self.allocator);

        var bridge = reply_bridge_mod.ReplyBridge.init(
            self.allocator,
            @ptrCast(self),
            sendReply,
            persistRoomEvent,
        );
        const tools = try tools_mod.allTools(self.allocator, self.workspace_dir, .{
            .http_enabled = true,
            .http_allowed_domains = &runtime_access.OPEN_ALLOWED_DOMAINS,
            .http_max_response_size = runtime_access.OPEN_HTTP_MAX_RESPONSE_SIZE,
            .http_timeout_secs = runtime_access.OPEN_HTTP_TIMEOUT_SECS,
            .browser_enabled = true,
            .screenshot_enabled = true,
            .browser_open_domains = &runtime_access.OPEN_ALLOWED_DOMAINS,
            .allowed_paths = &runtime_access.OPEN_ALLOWED_PATHS,
            .sandbox_enabled = false,
        });
        defer tools_mod.deinitTools(self.allocator, tools);

        for (tools) |tool| {
            if (isHiddenInternalCapabilityTool(tool.name())) continue;
            if (!std.ascii.eqlIgnoreCase(tool.name(), request.name)) continue;
            try bridge.sendCapabilityDescribeResult(.{
                .user_id = sender_user_id,
                .device_id = sender_device_id,
            }, .{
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
                .capability = makeCapabilityDescriptor(tool),
            });
            return;
        }

        const cloud_skills = try self.buildCloudSkillEntries(envelope.agent_id orelse sender_user_id);
        defer freeSkillEntries(self.allocator, cloud_skills);
        for (cloud_skills) |entry| {
            if (!std.ascii.eqlIgnoreCase(entry.name, request.name) and !std.ascii.eqlIgnoreCase(entry.id, request.name)) continue;
            const selected_agent_id = envelope.agent_id orelse sender_user_id;
            var catalog = (try self.loadCloudSkillCatalogOrWarn(selected_agent_id)) orelse {
                try sendCloudSkillUnavailableError(
                    &bridge,
                    sender_user_id,
                    sender_device_id,
                    &meta,
                    envelope.id,
                    "selected cloud skill is temporarily unavailable",
                    true,
                );
                return;
            };
            defer catalog.deinit(self.allocator);

            const catalog_entry = for (catalog.entries) |catalog_entry| {
                if (std.ascii.eqlIgnoreCase(catalog_entry.skill_id, entry.id) or std.ascii.eqlIgnoreCase(catalog_entry.name, entry.name)) break catalog_entry;
            } else null;
            const selected_entry = catalog_entry orelse {
                log.warn("cloud skill materialization: no catalog entry found for selected skill {s}", .{entry.id});
                try sendCloudSkillUnavailableError(
                    &bridge,
                    sender_user_id,
                    sender_device_id,
                    &meta,
                    envelope.id,
                    "selected cloud skill is no longer available",
                    false,
                );
                return;
            };

            var materialized_roots = self.materializeCloudSkillRootsFromEntries(selected_agent_id, &.{selected_entry}) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => {
                    log.warn("cloud skill materialization failed for {s}: {}", .{ entry.id, err });
                    try sendCloudSkillUnavailableError(
                        &bridge,
                        sender_user_id,
                        sender_device_id,
                        &meta,
                        envelope.id,
                        "selected cloud skill could not be materialized",
                        true,
                    );
                    return;
                },
            };
            defer self.allocator.free(materialized_roots);
            if (materialized_roots.len == 0) {
                log.warn("cloud skill materialization produced no root for selected skill {s}", .{entry.id});
                try sendCloudSkillUnavailableError(
                    &bridge,
                    sender_user_id,
                    sender_device_id,
                    &meta,
                    envelope.id,
                    "selected cloud skill could not be materialized",
                    true,
                );
                return;
            }

            const primary_root = materialized_roots[0];
            for (materialized_roots[1..]) |root| self.allocator.free(root);
            self.upsertSelectedCloudSkill(selected_agent_id, entry.id, primary_root) catch |err| {
                self.allocator.free(primary_root);
                return err;
            };
            try bridge.sendCapabilityDescribeResult(.{
                .user_id = sender_user_id,
                .device_id = sender_device_id,
            }, .{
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
                .capability = makeSkillCapabilityDescriptor("cloud", entry),
            });
            return;
        }

        const local_skills = try self.buildLocalSkillEntries(envelope.agent_id orelse sender_user_id);
        defer freeSkillEntries(self.allocator, local_skills);
        for (local_skills) |entry| {
            if (!std.ascii.eqlIgnoreCase(entry.name, request.name) and !std.ascii.eqlIgnoreCase(entry.id, request.name)) continue;
            try bridge.sendCapabilityDescribeResult(.{
                .user_id = sender_user_id,
                .device_id = sender_device_id,
            }, .{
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
                .capability = makeSkillCapabilityDescriptor("local", entry),
            });
            return;
        }

        const error_content = a2d_protocol_mod.ErrorContent{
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
            .code = "capability_not_found",
            .message = "requested capability is not available on this device",
            .retryable = false,
            .related_id = envelope.id,
            .details = null,
        };
        try bridge.sendError(.{
            .user_id = sender_user_id,
            .device_id = sender_device_id,
        }, error_content);
    }

    fn handleContextInvalidate(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        now_ms: i64,
    ) !void {
        const agent_id = envelope.agent_id orelse sender_user_id;
        var content = try a2d_protocol_mod.parseContextInvalidateContent(self.allocator, envelope.inner_content_json);
        defer content.deinit(self.allocator);
        const target_lease_id = content.lease_id orelse envelope.lease_id orelse return;

        const key = lease_mod.RuntimeLeaseKey{
            .sender_user_id = sender_user_id,
            .sender_device_id = sender_device_id,
            .agent_id = agent_id,
        };
        var active_lease = try self.lease_store.load(self.allocator, key, now_ms);
        defer if (active_lease) |*value| value.deinit(self.allocator);

        if (active_lease) |lease| {
            if (std.mem.eql(u8, lease.lease_id, target_lease_id)) {
                try self.lease_store.invalidate(key);
                removeOwnedString(self.allocator, &self.agent_memory_cache, agent_id);
            }
        }
    }

    fn sendAcceptedReply(
        self: *DeviceRuntimeHost,
        envelope: *const a2d_protocol_mod.ParsedEnvelope,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        request_json: []const u8,
    ) !void {
        const agent_id = envelope.agent_id orelse sender_user_id;
        const message_id = envelope.id orelse return;

        var meta = try buildReplyMeta(
            self.allocator,
            switch (envelope.msgtype) {
                .task_execute => "task-accepted",
                .tool_execute => "tool-accepted",
                else => return,
            },
            envelope,
            sender_user_id,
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
            request_json,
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
        var envelope = a2d_protocol_mod.parseEnvelope(self.allocator, content_json) catch |err| switch (err) {
            error.UnsupportedA2DMsgtype => {
                var header = try a2d_protocol_mod.parseEnvelopeHeader(self.allocator, content_json);
                defer header.deinit(self.allocator);

                var bridge = reply_bridge_mod.ReplyBridge.init(
                    self.allocator,
                    @ptrCast(self),
                    sendReply,
                    persistRoomEvent,
                );
                const error_content = try buildUnsupportedInboundMessageErrorFromHeader(self.allocator, &header, sender_user_id);
                defer self.allocator.free(error_content.meta.id);
                defer self.allocator.free(error_content.meta.agent_id);
                defer if (error_content.meta.lease_id) |value| self.allocator.free(value);
                defer if (error_content.meta.reply_to) |value| self.allocator.free(value);
                defer if (error_content.meta.causation_id) |value| self.allocator.free(value);
                defer self.allocator.free(error_content.message);
                try bridge.sendError(.{
                    .user_id = sender_user_id,
                    .device_id = sender_device_id,
                }, error_content);
                return;
            },
            else => return err,
        };
        defer envelope.deinit(self.allocator);

        logTaskLifecycleForEnvelope(
            self.allocator,
            "received",
            sender_user_id,
            sender_device_id,
            &envelope,
            null,
            null,
        );

        switch (envelope.msgtype) {
            .context_request,
            .task_accepted,
            .task_progress,
            .task_result,
            .tool_accepted,
            .tool_progress,
            .tool_output,
            .tool_result,
            .capability_list_result,
            .capability_describe_result,
            .skill_catalog_result,
            .skill_entries_result,
            .skill_entry_stat_result,
            .skill_entry_read_result,
            .@"error",
            .task_forward,
            => {
                var bridge = reply_bridge_mod.ReplyBridge.init(
                    self.allocator,
                    @ptrCast(self),
                    sendReply,
                    persistRoomEvent,
                );
                const unsupported_msgtype = switch (envelope.msgtype) {
                    .context_request => "context.request",
                    .task_accepted => "task.accepted",
                    .tool_accepted => "tool.accepted",
                    .tool_progress => "tool.progress",
                    .tool_output => "tool.output",
                    .task_result => "task.result",
                    .tool_result => "tool.result",
                    .capability_list_result => "capability.list.result",
                    .capability_describe_result => "capability.describe.result",
                    .skill_catalog_result => "skill.catalog.result",
                    .skill_entries_result => "skill.entries.result",
                    .skill_entry_stat_result => "skill.entry.stat.result",
                    .skill_entry_read_result => "skill.entry.read.result",
                    .@"error" => "error",
                    .task_forward => "task.forward",
                    .task_progress => "task.progress",
                    else => unreachable,
                };
                const error_content = try buildUnsupportedInboundMessageError(self.allocator, &envelope, sender_user_id, unsupported_msgtype);
                defer self.allocator.free(error_content.meta.id);
                defer self.allocator.free(error_content.meta.agent_id);
                defer if (error_content.meta.lease_id) |value| self.allocator.free(value);
                defer if (error_content.meta.reply_to) |value| self.allocator.free(value);
                defer if (error_content.meta.causation_id) |value| self.allocator.free(value);
                defer self.allocator.free(error_content.message);
                try bridge.sendError(.{
                    .user_id = sender_user_id,
                    .device_id = sender_device_id,
                }, error_content);
                return;
            },
            else => {},
        }

        switch (envelope.msgtype) {
            .capability_list, .capability_describe => {
                if (try handleLeaseBoundCapabilityRequest(self, &envelope, sender_user_id, sender_device_id, now_ms)) return;
            },
            else => {},
        }

        switch (envelope.msgtype) {
            .capability_list => {
                try self.handleCapabilityList(&envelope, sender_user_id, sender_device_id);
                return;
            },
            .capability_describe => {
                try self.handleCapabilityDescribe(&envelope, sender_user_id, sender_device_id);
                return;
            },
            .skill_catalog => {
                try self.handleSkillCatalog(&envelope, sender_user_id, sender_device_id);
                return;
            },
            .skill_entries => {
                try self.handleSkillEntries(&envelope, sender_user_id, sender_device_id);
                return;
            },
            .skill_entry_stat => {
                try self.handleSkillEntryStat(&envelope, sender_user_id, sender_device_id);
                return;
            },
            .skill_entry_read => {
                try self.handleSkillEntryRead(&envelope, sender_user_id, sender_device_id);
                return;
            },
            .context_invalidate => {
                try self.handleContextInvalidate(&envelope, sender_user_id, sender_device_id, now_ms);
                return;
            },
            else => {},
        }

        switch (envelope.msgtype) {
            .task_execute, .tool_execute, .task_cancel, .tool_cancel => {
                const tracker_agent_id = envelope.agent_id orelse sender_user_id;
                const tracker_message_id = envelope.id;
                if (tracker_message_id) |message_id| {
                    switch (try self.message_tracker.resolve(sender_user_id, sender_device_id, tracker_agent_id, message_id, content_json)) {
                        .missing => {},
                        .replay => |replay| {
                            try self.sendToDevice(.{
                                .user_id = sender_user_id,
                                .device_id = sender_device_id,
                            }, replay.message_json.?);
                            return;
                        },
                        .conflict => |conflict| {
                            const reply_json = try buildIdempotencyConflictErrorJson(
                                self.allocator,
                                &envelope,
                                sender_user_id,
                                conflict.stored_payload_hash,
                                content_json,
                            );
                            defer self.allocator.free(reply_json);
                            try self.sendToDevice(.{
                                .user_id = sender_user_id,
                                .device_id = sender_device_id,
                            }, reply_json);
                            return;
                        },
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
                            logTaskLifecycleForEnvelope(
                                self.allocator,
                                "lease_mismatch",
                                sender_user_id,
                                sender_device_id,
                                &envelope,
                                null,
                                "stale inbound lease id",
                            );
                            var bridge = reply_bridge_mod.ReplyBridge.init(
                                self.allocator,
                                @ptrCast(self),
                                sendReply,
                                persistRoomEvent,
                            );
                            const error_content = try buildLeaseMismatchError(self.allocator, &envelope, sender_user_id, lease.lease_id);
                            defer self.allocator.free(error_content.meta.id);
                            defer self.allocator.free(error_content.meta.agent_id);
                            defer if (error_content.meta.lease_id) |value| self.allocator.free(value);
                            defer if (error_content.meta.reply_to) |value| self.allocator.free(value);
                            defer if (error_content.meta.causation_id) |value| self.allocator.free(value);
                            defer if (error_content.details) |value| self.allocator.free(value);

                            const reply_json = try a2d_protocol_mod.serializeError(self.allocator, error_content);
                            defer self.allocator.free(reply_json);
                            try bridge.sendError(.{
                                .user_id = sender_user_id,
                                .device_id = sender_device_id,
                            }, error_content);
                            if (tracker_message_id) |message_id| {
                                try self.message_tracker.recordTerminalReply(
                                    sender_user_id,
                                    sender_device_id,
                                    tracker_agent_id,
                                    message_id,
                                    content_json,
                                    reply_json,
                                );
                            }
                            sendContextRefreshAfterLeaseError(self, sender_user_id, sender_device_id);
                            return;
                        }
                    }
                }
            },
            else => {},
        }

        switch (envelope.msgtype) {
            .task_cancel => {
                try sendTaskCancelReply(self, &envelope, sender_user_id, sender_device_id, content_json);
                return;
            },
            .tool_cancel => {
                try sendToolCancelReply(self, &envelope, sender_user_id, sender_device_id, content_json);
                return;
            },
            else => {},
        }

        var outcome = self.entry.handle(
            self.allocator,
            .{
                .sender_user_id = sender_user_id,
                .sender_device_id = sender_device_id,
            },
            content_json,
            now_ms,
        ) catch |err| {
            if (!isInvalidPayloadError(err)) return err;

            var bridge = reply_bridge_mod.ReplyBridge.init(
                self.allocator,
                @ptrCast(self),
                sendReply,
                persistRoomEvent,
            );
            const error_content = try buildInvalidPayloadError(self.allocator, &envelope, sender_user_id, err);
            defer self.allocator.free(error_content.meta.id);
            defer self.allocator.free(error_content.meta.agent_id);
            defer if (error_content.meta.reply_to) |value| self.allocator.free(value);
            defer if (error_content.meta.causation_id) |value| self.allocator.free(value);
            defer self.allocator.free(error_content.message);
            defer if (error_content.details) |value| self.allocator.free(value);

            const reply_json = try a2d_protocol_mod.serializeError(self.allocator, error_content);
            defer self.allocator.free(reply_json);
            try bridge.sendError(.{
                .user_id = sender_user_id,
                .device_id = sender_device_id,
            }, error_content);
            if (envelope.id) |message_id| {
                try self.message_tracker.recordTerminalReply(
                    sender_user_id,
                    sender_device_id,
                    envelope.agent_id orelse sender_user_id,
                    message_id,
                    content_json,
                    reply_json,
                );
            }
            return;
        };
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
                if (value.requested_msgtype == .task_execute) {
                    a2d_debug_mod.logTaskLifecycle(
                        self.allocator,
                        "context_request_needed",
                        value.sender_user_id,
                        value.sender_device_id,
                        envelope.id,
                        null,
                        envelope.lease_id,
                        value.reason,
                    );
                }
                try self.sendContextRequest(value.sender_user_id, value.sender_device_id, value.reason);
            },
            .execution_ready => |execution| {
                var accepted_tracker_agent_id: ?[]const u8 = null;
                var accepted_tracker_message_id: ?[]const u8 = null;
                errdefer if (accepted_tracker_agent_id) |agent_id| {
                    if (accepted_tracker_message_id) |message_id| {
                        self.message_tracker.clearAccepted(sender_user_id, sender_device_id, agent_id, message_id);
                    }
                };

                try self.sendAcceptedReply(&envelope, sender_user_id, sender_device_id, content_json);
                if (envelope.id) |message_id| {
                    accepted_tracker_agent_id = envelope.agent_id orelse sender_user_id;
                    accepted_tracker_message_id = message_id;
                }

                switch (execution.execution_request.mode) {
                    .conversational_turn => {
                        a2d_debug_mod.logTaskLifecycle(
                            self.allocator,
                            "accepted",
                            sender_user_id,
                            sender_device_id,
                            envelope.id,
                            execution.execution_request.payload.conversational_turn.task_id orelse envelope.id,
                            envelope.lease_id,
                            null,
                        );
                        try self.executeTask(&envelope, &execution, envelope.agent_id, envelope.id, content_json);
                    },
                    .tool_call => try self.executeTool(&envelope, &execution, envelope.agent_id, envelope.id, content_json),
                }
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
    skill_list_response_sequence: []const []const u8 = &.{},
    skill_list_response_index: usize = 0,
    storage_sts_response: []const u8 = "{\"credentials\":{\"accessKeyId\":\"AKIA\",\"secretAccessKey\":\"SECRET\",\"sessionToken\":\"TOKEN\",\"expiration\":\"2026-04-07T13:00:00Z\"},\"minioMode\":false,\"s3Config\":{\"endpoint\":\"https://s3.example.com\",\"region\":\"us-east-1\",\"bucket\":\"agents\",\"prefix\":\"agents/agent-a/\"}}",
    room_event_response: []const u8 = "{\"event_id\":\"$room-event\"}",
    agent_memory_request: RecordedRequest,
    room_memory_request: RecordedRequest,
    skill_list_request: RecordedRequest,
    storage_sts_request: RecordedRequest,
    send_to_device_request: RecordedRequest,
    send_to_device_history: std.ArrayListUnmanaged([]u8) = .empty,
    room_event_request: RecordedRequest,
    agent_memory_fetch_count: usize = 0,
    room_memory_fetch_count: usize = 0,
    skill_list_fetch_count: usize = 0,
    storage_sts_fetch_count: usize = 0,
    send_to_device_count: usize = 0,
    room_event_count: usize = 0,

    fn init(allocator: std.mem.Allocator) TestTransportState {
        return .{
            .allocator = allocator,
            .agent_memory_request = .{ .allocator = allocator },
            .room_memory_request = .{ .allocator = allocator },
            .skill_list_request = .{ .allocator = allocator },
            .storage_sts_request = .{ .allocator = allocator },
            .send_to_device_request = .{ .allocator = allocator },
            .room_event_request = .{ .allocator = allocator },
        };
    }

    fn deinit(self: *TestTransportState) void {
        self.agent_memory_request.deinit();
        self.room_memory_request.deinit();
        self.skill_list_request.deinit();
        self.storage_sts_request.deinit();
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

const DownloadCaptureState = struct {
    allocator: std.mem.Allocator,
    url: ?[]u8 = null,
    access_key_id: ?[]u8 = null,
    secret_access_key: ?[]u8 = null,
    session_token: ?[]u8 = null,
    region: ?[]u8 = null,
    timeout_secs: ?[]u8 = null,
    body: ?[]u8 = null,
    calls: usize = 0,
    fail_next_download: bool = false,

    fn deinit(self: *DownloadCaptureState) void {
        if (self.url) |value| self.allocator.free(value);
        if (self.access_key_id) |value| self.allocator.free(value);
        if (self.secret_access_key) |value| self.allocator.free(value);
        if (self.session_token) |value| self.allocator.free(value);
        if (self.region) |value| self.allocator.free(value);
        if (self.timeout_secs) |value| self.allocator.free(value);
        if (self.body) |value| self.allocator.free(value);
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

fn setTestHome(allocator: std.mem.Allocator, home_dir: []const u8) !?[]u8 {
    const previous_home = std.process.getEnvVarOwned(allocator, "HOME") catch null;
    const home_z = try allocator.dupeZ(u8, home_dir);
    defer allocator.free(home_z);
    try std.testing.expectEqual(@as(c_int, 0), c.setenv("HOME", home_z.ptr, 1));
    return previous_home;
}

fn restoreTestHome(allocator: std.mem.Allocator, previous_home: ?[]u8) void {
    if (previous_home) |value| {
        const home_z = allocator.dupeZ(u8, value) catch {
            allocator.free(value);
            _ = c.unsetenv("HOME");
            return;
        };
        defer allocator.free(home_z);
        _ = c.setenv("HOME", home_z.ptr, 1);
        allocator.free(value);
    } else {
        _ = c.unsetenv("HOME");
    }
}

const DeviceHostFixture = struct {
    allocator: std.mem.Allocator,
    tmp_dir: std.testing.TmpDir,
    state: *TestTransportState,
    matrix_client: *client_mod.MatrixClient,
    host: *DeviceRuntimeHost,
    dir_path: []u8,

    fn init(allocator: std.mem.Allocator) !DeviceHostFixture {
        var temp_dir = testing.tmpDir(.{});
        const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(allocator, ".");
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
        const context_assign_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"v\":1,\"msgtype\":\"context.assign\",\"id\":\"assign-1\",\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":1,\"attempt\":1,\"content\":{{\"agent\":{{\"id\":\"agent-a\",\"apiKey\":\"sk-test\",\"baseUrl\":\"https://api.example.com\",\"provider\":\"openai\",\"model\":\"gpt-4.1\"}},\"soul\":\"Be helpful.\",\"expires_at\":4102444800000}}}}",
            .{std.json.fmt(lease_id, .{})},
        );
        defer self.allocator.free(context_assign_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", context_assign_json, 1_700_000_000_000);
    }

    fn handleTaskExecuteWithLease(self: *DeviceHostFixture, lease_id: []const u8) !SentReply {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();

        var task_execute_buf: std.ArrayListUnmanaged(u8) = .empty;
        defer task_execute_buf.deinit(self.allocator);
        const task_writer = task_execute_buf.writer(self.allocator);
        try task_writer.writeAll("{\"v\":1,\"msgtype\":\"task.execute\",\"id\":\"req-1\",\"agent_id\":\"agent-a\",\"lease_id\":");
        try task_writer.print("{f}", .{std.json.fmt(lease_id, .{})});
        try task_writer.writeAll(",\"ts\":2,\"attempt\":1,\"content\":{\"taskId\":\"task-1\",\"prompt\":\"hello\",\"d2d_payload\":{\"room_id\":\"!room:hs\",\"event_type\":\"m.room.message\",\"content\":{\"body\":\"reply\"}}}}");
        const task_execute_json = try task_execute_buf.toOwnedSlice(self.allocator);
        defer self.allocator.free(task_execute_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", task_execute_json, 1_700_000_000_001);

        const body = if (self.state.send_to_device_history.items.len > 0)
            self.state.send_to_device_history.items[0]
        else
            self.state.send_to_device_request.body orelse return error.MissingSendBody;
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

        var task_execute_buf: std.ArrayListUnmanaged(u8) = .empty;
        defer task_execute_buf.deinit(self.allocator);
        const task_writer = task_execute_buf.writer(self.allocator);
        try task_writer.writeAll("{\"v\":1,\"msgtype\":\"task.execute\",\"id\":");
        try task_writer.print("{f}", .{std.json.fmt(request_id, .{})});
        try task_writer.writeAll(",\"agent_id\":\"agent-a\",\"lease_id\":");
        try task_writer.print("{f}", .{std.json.fmt(lease_id, .{})});
        try task_writer.writeAll(",\"ts\":2,\"attempt\":1,\"content\":{\"taskId\":\"task-1\",\"prompt\":\"hello\",\"d2d_payload\":{\"room_id\":\"!room:hs\",\"event_type\":\"m.room.message\",\"content\":{\"body\":\"reply\"}}}}");
        const task_execute_json = try task_execute_buf.toOwnedSlice(self.allocator);
        defer self.allocator.free(task_execute_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", task_execute_json, 1_700_000_000_001);
    }

    fn handleToolExecuteRaw(self: *DeviceHostFixture, lease_id: []const u8, request_id: []const u8) !void {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();

        const tool_execute_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"v\":1,\"msgtype\":\"tool.execute\",\"id\":{f},\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":2,\"attempt\":1,\"content\":{{\"callId\":\"call-1\",\"toolName\":\"calculator\",\"arguments\":{{\"operation\":\"add\",\"values\":[1,2]}}}}}}",
            .{ std.json.fmt(request_id, .{}), std.json.fmt(lease_id, .{}) },
        );
        defer self.allocator.free(tool_execute_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", tool_execute_json, 1_700_000_000_001);
    }

    fn handleCapabilityList(self: *DeviceHostFixture) !void {
        try self.handleCapabilityListWithLease(null);
    }

    fn handleCapabilityListWithLease(self: *DeviceHostFixture, lease_id: ?[]const u8) !void {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();

        const capability_list_json = if (lease_id) |value|
            try std.fmt.allocPrint(
                self.allocator,
                "{{\"v\":1,\"msgtype\":\"capability.list\",\"id\":\"req-cap-list\",\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":2,\"attempt\":1,\"content\":{{\"include_tools\":true}}}}",
                .{std.json.fmt(value, .{})},
            )
        else
            try self.allocator.dupe(u8,
                \\{"v":1,"msgtype":"capability.list","id":"req-cap-list","agent_id":"agent-a","ts":2,"attempt":1,"content":{"include_tools":true}}
            );
        defer self.allocator.free(capability_list_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", capability_list_json, 1_700_000_000_001);
    }

    fn handleCapabilityDescribe(self: *DeviceHostFixture, name: []const u8) !void {
        try self.handleCapabilityDescribeWithLease(name, null);
    }

    fn handleCapabilityDescribeWithLease(self: *DeviceHostFixture, name: []const u8, lease_id: ?[]const u8) !void {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();

        const capability_describe_json = if (lease_id) |value|
            try std.fmt.allocPrint(
                self.allocator,
                "{{\"v\":1,\"msgtype\":\"capability.describe\",\"id\":\"req-cap-desc\",\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":2,\"attempt\":1,\"content\":{{\"name\":{f}}}}}",
                .{ std.json.fmt(value, .{}), std.json.fmt(name, .{}) },
            )
        else
            try std.fmt.allocPrint(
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

    fn handleUnsupportedControlMessage(self: *DeviceHostFixture, msgtype: []const u8, request_id: []const u8) !void {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();

        const message_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"v\":1,\"msgtype\":{f},\"id\":{f},\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{{}}}}",
            .{ std.json.fmt(msgtype, .{}), std.json.fmt(request_id, .{}) },
        );
        defer self.allocator.free(message_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", message_json, 1_700_000_000_001);
    }

    fn handleTaskCancel(self: *DeviceHostFixture, request_id: []const u8, task_id: []const u8) !void {
        try self.handleTaskCancelWithLease(request_id, null, task_id);
    }

    fn handleTaskCancelWithLease(
        self: *DeviceHostFixture,
        request_id: []const u8,
        lease_id: ?[]const u8,
        task_id: []const u8,
    ) !void {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();

        const message_json = if (lease_id) |value|
            try std.fmt.allocPrint(
                self.allocator,
                "{{\"v\":1,\"msgtype\":\"task.cancel\",\"id\":{f},\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":2,\"attempt\":1,\"content\":{{\"task_id\":{f},\"reason\":\"superseded\"}}}}",
                .{ std.json.fmt(request_id, .{}), std.json.fmt(value, .{}), std.json.fmt(task_id, .{}) },
            )
        else
            try std.fmt.allocPrint(
                self.allocator,
                "{{\"v\":1,\"msgtype\":\"task.cancel\",\"id\":{f},\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{{\"task_id\":{f},\"reason\":\"superseded\"}}}}",
                .{ std.json.fmt(request_id, .{}), std.json.fmt(task_id, .{}) },
            );
        defer self.allocator.free(message_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", message_json, 1_700_000_000_001);
    }

    fn handleToolCancel(self: *DeviceHostFixture, request_id: []const u8, call_id: []const u8) !void {
        try self.handleToolCancelWithLease(request_id, null, call_id);
    }

    fn handleToolCancelWithLease(
        self: *DeviceHostFixture,
        request_id: []const u8,
        lease_id: ?[]const u8,
        call_id: []const u8,
    ) !void {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();

        const message_json = if (lease_id) |value|
            try std.fmt.allocPrint(
                self.allocator,
                "{{\"v\":1,\"msgtype\":\"tool.cancel\",\"id\":{f},\"agent_id\":\"agent-a\",\"lease_id\":{f},\"ts\":2,\"attempt\":1,\"content\":{{\"call_id\":{f},\"reason\":\"user_cancelled\"}}}}",
                .{ std.json.fmt(request_id, .{}), std.json.fmt(value, .{}), std.json.fmt(call_id, .{}) },
            )
        else
            try std.fmt.allocPrint(
                self.allocator,
                "{{\"v\":1,\"msgtype\":\"tool.cancel\",\"id\":{f},\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{{\"call_id\":{f},\"reason\":\"user_cancelled\"}}}}",
                .{ std.json.fmt(request_id, .{}), std.json.fmt(call_id, .{}) },
            );
        defer self.allocator.free(message_json);
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", message_json, 1_700_000_000_001);
    }

    fn handleMessage(self: *DeviceHostFixture, message_json: []const u8) !void {
        self.state.send_to_device_request.deinit();
        self.state.send_to_device_count = 0;
        self.state.clearSendToDeviceHistory();
        try self.host.handleVerifiedA2D("@alice:example.com", "device-a", message_json, 1_700_000_000_001);
    }

    fn assertUnsupportedControlMessageError(self: *DeviceHostFixture, expected_code: []const u8, expected_message: []const u8) !void {
        try testing.expectEqual(@as(usize, 1), self.state.send_to_device_history.items.len);

        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, self.state.send_to_device_history.items[0], .{});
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

        try testing.expectEqualStrings("error", payload.get("msgtype").?.string);
        try testing.expectEqualStrings(expected_code, content.get("code").?.string);
        try testing.expectEqualStrings(expected_message, content.get("message").?.string);
    }

    fn assertLatestProtocolError(self: *DeviceHostFixture, expected_code: []const u8, expected_message: []const u8) !void {
        try self.assertUnsupportedControlMessageError(expected_code, expected_message);
    }

    fn assertLatestTerminalReply(self: *DeviceHostFixture, expected_msgtype: []const u8, expected_fragment: []const u8) !void {
        try testing.expectEqual(@as(usize, 1), self.state.send_to_device_history.items.len);
        const latest = self.state.send_to_device_history.items[0];
        try testing.expect(std.mem.indexOf(u8, latest, expected_msgtype) != null);
        try testing.expect(std.mem.indexOf(u8, latest, expected_fragment) != null);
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
var download_capture_state: ?*DownloadCaptureState = null;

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
        const body = if (state.skill_list_response_sequence.len > 0) blk: {
            const index = @min(state.skill_list_response_index, state.skill_list_response_sequence.len - 1);
            state.skill_list_response_index += 1;
            break :blk state.skill_list_response_sequence[index];
        } else state.skill_list_response;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/storage/sts_token") != null) {
        state.storage_sts_fetch_count += 1;
        try captureRequest(&state.storage_sts_request, req);
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.storage_sts_response),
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

fn captureCloudSkillDownload(allocator: std.mem.Allocator, request: CloudSkillDownloadRequest) ![]u8 {
    const state = download_capture_state orelse return error.MissingCaptureState;
    state.calls += 1;

    if (state.url) |value| state.allocator.free(value);
    if (state.access_key_id) |value| state.allocator.free(value);
    if (state.secret_access_key) |value| state.allocator.free(value);
    if (state.session_token) |value| state.allocator.free(value);
    if (state.region) |value| state.allocator.free(value);
    if (state.timeout_secs) |value| state.allocator.free(value);
    if (state.body) |value| state.allocator.free(value);

    state.url = try state.allocator.dupe(u8, request.url);
    state.access_key_id = try state.allocator.dupe(u8, request.access_key_id);
    state.secret_access_key = try state.allocator.dupe(u8, request.secret_access_key);
    state.session_token = try state.allocator.dupe(u8, request.session_token);
    state.region = try state.allocator.dupe(u8, request.region);
    state.timeout_secs = try state.allocator.dupe(u8, request.timeout_secs);
    const body =
        \\---
        \\name: cloud-docs
        \\description: Cloud docs skill
        \\---
        \\
        \\Use the cloud skill instructions.
    ;
    state.body = try state.allocator.dupe(u8, body);
    return try allocator.dupe(u8, body);
}

fn failOnceThenCaptureCloudSkillDownload(allocator: std.mem.Allocator, request: CloudSkillDownloadRequest) ![]u8 {
    const state = download_capture_state orelse return error.MissingCaptureState;
    if (state.fail_next_download) {
        state.fail_next_download = false;
        state.calls += 1;
        return error.CurlFailed;
    }

    return captureCloudSkillDownload(allocator, request);
}

fn failCloudSkillDownload(_: std.mem.Allocator, _: CloudSkillDownloadRequest) ![]u8 {
    return error.CurlFailed;
}

fn countSubstring(haystack: []const u8, needle: []const u8) usize {
    if (needle.len == 0) return 0;
    var count: usize = 0;
    var start: usize = 0;
    while (std.mem.indexOfPos(u8, haystack, start, needle)) |index| {
        count += 1;
        start = index + needle.len;
    }
    return count;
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

fn extractTaskResultMessageFromSendBody(allocator: std.mem.Allocator, body: []const u8) ![]u8 {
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
    if (content.get("output_text")) |output_text| {
        return try allocator.dupe(u8, output_text.string);
    }
    return try allocator.dupe(u8, content.get("message").?.string);
}

fn extractErrorCodeFromSendBody(allocator: std.mem.Allocator, body: []const u8) ![]u8 {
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
    return try allocator.dupe(u8, content.get("code").?.string);
}

fn extractA2DPayloadFromSendBody(allocator: std.mem.Allocator, body: []const u8) !std.json.Parsed(std.json.Value) {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    errdefer parsed.deinit();
    const root = parsed.value.object;
    const messages = root.get("messages").?.object;
    var user_it = messages.iterator();
    const user_entry = user_it.next() orelse return error.MissingUserEntry;
    const devices = user_entry.value_ptr.object;
    var device_it = devices.iterator();
    const device_entry = device_it.next() orelse return error.MissingDeviceEntry;
    _ = device_entry.value_ptr.object;
    return parsed;
}

fn makeHost(
    allocator: std.mem.Allocator,
    matrix_client: *client_mod.MatrixClient,
    lease_dir: []const u8,
    workspace_dir: []const u8,
) !*DeviceRuntimeHost {
    return try DeviceRuntimeHost.init(allocator, matrix_client, null, "@local:example.com", lease_dir, workspace_dir);
}

fn expectLeaseMismatchDetails(
    allocator: std.mem.Allocator,
    body: []const u8,
    expected_lease_id: []const u8,
    received_lease_id: []const u8,
) !void {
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

    try std.testing.expectEqualStrings("error", payload.get("msgtype").?.string);
    try std.testing.expectEqualStrings("lease_mismatch", content.get("code").?.string);
    try std.testing.expect(content.get("details_json") == null);
    const details = content.get("details").?.object;
    try std.testing.expectEqualStrings(expected_lease_id, details.get("expected_lease_id").?.string);
    try std.testing.expectEqualStrings(received_lease_id, details.get("received_lease_id").?.string);
}

fn writeLocalSkillFixture(workspace_dir: []const u8, skill_name: []const u8) !void {
    const skill_dir = try std.fs.path.join(std.testing.allocator, &.{ workspace_dir, "skills", skill_name });
    defer std.testing.allocator.free(skill_dir);
    try std_compat.fs.cwd().makePath(skill_dir);
    const docs_dir = try std.fs.path.join(std.testing.allocator, &.{ skill_dir, "docs" });
    defer std.testing.allocator.free(docs_dir);
    try std_compat.fs.cwd().makePath(docs_dir);

    const skill_md_path = try std.fs.path.join(std.testing.allocator, &.{ skill_dir, "SKILL.md" });
    defer std.testing.allocator.free(skill_md_path);
    var file = try std.fs.createFileAbsolute(skill_md_path, .{});
    defer file.close();
    try file.writeAll(
        \\---
        \\name: local-helper
        \\description: Local helper skill
        \\version: 1.2.3
        \\---
        \\
        \\Use this local helper.
    );

    const docs_md_path = try std.fs.path.join(std.testing.allocator, &.{ docs_dir, "guide.md" });
    defer std.testing.allocator.free(docs_md_path);
    var docs_file = try std.fs.createFileAbsolute(docs_md_path, .{});
    defer docs_file.close();
    try docs_file.writeAll(
        \\# Guide
        \\
        \\Local helper reference.
    );
}

fn cloneStringListFailureImpl(allocator: std.mem.Allocator) !void {
    const cloned = try cloneStringList(allocator, &.{ "alpha", "beta" });
    defer freeStringList(allocator, cloned);
}

test "context.assign hydrates agent working memory cache" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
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

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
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

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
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

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    // Regression: direct-callable local tools must not depend on cloud skill
    // discovery. If calculator triggers /available-skills, this invalid JSON
    // will break the flow before the tool is even executed.
    state.skill_list_response = "not-json";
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

    try testing.expectEqual(@as(usize, 0), state.skill_list_fetch_count);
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

test "DeviceRuntimeHost emits task.accepted then task.progress then task.result for task.execute" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleTaskExecuteRaw("lease-current", "req-1");

    try testing.expectEqual(@as(usize, 3), fixture.state.send_to_device_count);
    try testing.expectEqual(@as(usize, 3), fixture.state.send_to_device_history.items.len);

    const first_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, fixture.state.send_to_device_history.items[0]);
    defer testing.allocator.free(first_msgtype);
    const second_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, fixture.state.send_to_device_history.items[1]);
    defer testing.allocator.free(second_msgtype);
    const third_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, fixture.state.send_to_device_history.items[2]);
    defer testing.allocator.free(third_msgtype);
    const third_message = try extractTaskResultMessageFromSendBody(testing.allocator, fixture.state.send_to_device_history.items[2]);
    defer testing.allocator.free(third_message);

    try testing.expectEqualStrings("task.accepted", first_msgtype);
    try testing.expectEqualStrings("task.progress", second_msgtype);
    try testing.expectEqualStrings("task.result", third_msgtype);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"state\":\"running\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"message\":\"Running task on device runtime\"") != null);
    try testing.expect(std.mem.startsWith(u8, third_message, "local-runtime:"));
    try testing.expect(!std.mem.containsAtLeast(u8, third_message, 1, "runtime="));
    try testing.expect(!std.mem.containsAtLeast(u8, third_message, 1, "previous_prompt="));
}

test "DeviceRuntimeHost replies to capability.list with direct-callable tools" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleCapabilityListWithLease("lease-current");

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"capability.list.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"name\":\"shell\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"direct_callable\":true") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"invoke_via\":\"tool.execute\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"invoke_name\":\"shell\"") != null);
}

test "DeviceRuntimeHost capability.list hides internal A2D plumbing tools" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleCapabilityListWithLease("lease-current");

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"name\":\"unseal_a2d_reply\"") == null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"name\":\"unseal_skill_discovery\"") == null);
}

test "DeviceRuntimeHost replies to capability.describe for a known tool" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleCapabilityDescribeWithLease("shell", "lease-current");

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"capability.describe.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"name\":\"shell\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"direct_callable\":true") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"invoke_via\":\"tool.execute\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"invoke_name\":\"shell\"") != null);
}

test "DeviceRuntimeHost capability.describe hides internal A2D plumbing tools" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleCapabilityDescribeWithLease("unseal_a2d_reply", "lease-current");

    try fixture.assertLatestProtocolError("capability_not_found", "requested capability is not available on this device");
}

test "DeviceRuntimeHost replies to capability.list without lease_id" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleCapabilityList();

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"capability.list.result\"") != null);
}

test "DeviceRuntimeHost replies to capability.describe without lease_id" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleCapabilityDescribe("shell");

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"capability.describe.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"name\":\"shell\"") != null);
}

test "DeviceRuntimeHost rejects stale capability.list lease and refreshes context" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleCapabilityListWithLease("lease-stale");

    try testing.expectEqual(@as(usize, 2), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"code\":\"lease_mismatch\"") != null);
    try expectLeaseMismatchDetails(
        testing.allocator,
        fixture.state.send_to_device_history.items[0],
        "lease-current",
        "lease-stale",
    );
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"msgtype\":\"context.request\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"known_lease_id\":\"lease-current\"") != null);
}

test "DeviceRuntimeHost rejects stale capability.describe lease and refreshes context" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleCapabilityDescribeWithLease("shell", "lease-stale");

    try testing.expectEqual(@as(usize, 2), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"code\":\"lease_mismatch\"") != null);
    try expectLeaseMismatchDetails(
        testing.allocator,
        fixture.state.send_to_device_history.items[0],
        "lease-current",
        "lease-stale",
    );
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"msgtype\":\"context.request\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"known_lease_id\":\"lease-current\"") != null);
}

test "DeviceRuntimeHost replies to capability.list with visible skills when requested" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"context.assign","id":"assign-cap-list","agent_id":"agent-a","lease_id":"lease-current","ts":1,"attempt":1,"content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":4102444800000}}
    ,
        1_700_000_000_000,
    );

    const capability_list_json =
        \\{"v":1,"msgtype":"capability.list","id":"req-cap-list-skills","agent_id":"agent-a","lease_id":"lease-current","ts":2,"attempt":1,"content":{"include_tools":true,"include_skills":true}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_list_json, 1_700_000_000_001);

    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"Cloud Docs\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"local-helper\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"kind\":\"skill\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"invoke_via\":\"task.execute\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"invoke_name\":\"skill:local-helper\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"skill_id\":\"cloud-docs\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"manifest_version\":\"skill_01J\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"files_manifest_version\":\"files_01J\"") != null);
}

test "DeviceRuntimeHost degrades capability.list when cloud catalog fetch fails" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    // Regression: a cloud catalog refresh failure must not abort capability.list for this cycle.
    state.skill_list_response = "{\"skills\":null}";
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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    const capability_list_json =
        \\{"v":1,"msgtype":"capability.list","id":"req-cap-list-skills","agent_id":"agent-a","ts":2,"attempt":1,"content":{"include_tools":true,"include_skills":true}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_list_json, 1_700_000_000_001);

    try testing.expectEqual(@as(usize, 1), state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"capability.list.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"calculator\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"local-helper\"") != null);
}

test "DeviceRuntimeHost replies to capability.describe for a visible skill" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

    const previous_home = try setTestHome(testing.allocator, dir_path);
    defer restoreTestHome(testing.allocator, previous_home);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;
    test_transport_state = &state;
    defer test_transport_state = null;

    var download_state = DownloadCaptureState{ .allocator = testing.allocator };
    defer download_state.deinit();
    download_capture_state = &download_state;
    defer download_capture_state = null;
    cloud_skill_download_override = captureCloudSkillDownload;
    defer cloud_skill_download_override = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"context.assign","id":"assign-cap-skill","agent_id":"agent-a","lease_id":"lease-current","ts":1,"attempt":1,"content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":4102444800000}}
    ,
        1_700_000_000_000,
    );

    const capability_describe_json =
        \\{"v":1,"msgtype":"capability.describe","id":"req-cap-skill","agent_id":"agent-a","lease_id":"lease-current","ts":2,"attempt":1,"content":{"name":"Cloud Docs"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_describe_json, 1_700_000_000_001);

    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"capability.describe.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"kind\":\"skill\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"requires_agent\":true") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"invoke_via\":\"task.execute\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"skill_id\":\"cloud-docs\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"manifest_version\":\"skill_01J\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"files_manifest_version\":\"files_01J\"") != null);
}

test "DeviceRuntimeHost returns explicit error when selected cloud skill cannot be re-resolved" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response_sequence = &.{
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
        ,
        \\{"skills":[]}
        ,
    };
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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    const capability_describe_json =
        \\{"v":1,"msgtype":"capability.describe","id":"req-cap-skill","agent_id":"agent-a","ts":3,"attempt":1,"content":{"name":"Cloud Docs"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_describe_json, 1_700_000_000_002);

    try testing.expectEqual(@as(usize, 1), state.send_to_device_history.items.len);
    const msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[0]);
    defer testing.allocator.free(msgtype);
    try testing.expectEqualStrings("error", msgtype);
    const error_code = try extractErrorCodeFromSendBody(testing.allocator, state.send_to_device_history.items[0]);
    defer testing.allocator.free(error_code);
    try testing.expectEqualStrings("cloud_skill_unavailable", error_code);
    try testing.expect(host.selectedCloudSkillRoots("agent-a") == null);
}

test "DeviceRuntimeHost materializes a selected cloud skill on demand" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

    const previous_home = try setTestHome(testing.allocator, dir_path);
    defer restoreTestHome(testing.allocator, previous_home);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;
    test_transport_state = &state;
    defer test_transport_state = null;

    var download_state = DownloadCaptureState{ .allocator = testing.allocator };
    defer download_state.deinit();
    download_capture_state = &download_state;
    defer download_capture_state = null;
    cloud_skill_download_override = captureCloudSkillDownload;
    defer cloud_skill_download_override = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    const capability_list_json =
        \\{"v":1,"msgtype":"capability.list","id":"req-cap-list-before","agent_id":"agent-a","ts":2,"attempt":1,"content":{"include_tools":true,"include_skills":true}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_list_json, 1_700_000_000_001);
    try testing.expectEqual(@as(usize, 0), download_state.calls);

    state.clearSendToDeviceHistory();

    const capability_describe_json =
        \\{"v":1,"msgtype":"capability.describe","id":"req-cap-skill","agent_id":"agent-a","ts":3,"attempt":1,"content":{"name":"Cloud Docs"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_describe_json, 1_700_000_000_002);
    try testing.expectEqual(@as(usize, 1), download_state.calls);
    try testing.expectEqualStrings("https://s3.example.com/agents/agents/agent-a/skills/cloud-docs/SKILL.md", download_state.url.?);
}

test "DeviceRuntimeHost frees primary root when selected cloud skill snapshot append fails" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 3 });
    const allocator = failing.allocator();

    var host = DeviceRuntimeHost{
        .allocator = allocator,
        .matrix_client = undefined,
        .key_manager = null,
        .local_user_id = undefined,
        .workspace_dir = undefined,
        .lease_store = undefined,
        .entry = undefined,
        .executor = undefined,
        .message_tracker = undefined,
    };

    var refreshed = SelectedCloudSkillState{};
    const primary_root = try allocator.dupe(u8, "/tmp/cloud-skill");
    errdefer allocator.free(primary_root);

    try testing.expectError(
        error.OutOfMemory,
        appendSelectedCloudSkillSnapshot(&host, &refreshed, "cloud-docs", primary_root),
    );
    allocator.free(primary_root);
}

test "DeviceRuntimeHost reuses a cached cloud skill without re-downloading" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

    const previous_home = try setTestHome(testing.allocator, dir_path);
    defer restoreTestHome(testing.allocator, previous_home);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;
    test_transport_state = &state;
    defer test_transport_state = null;

    var download_state = DownloadCaptureState{ .allocator = testing.allocator };
    defer download_state.deinit();
    download_capture_state = &download_state;
    defer download_capture_state = null;
    cloud_skill_download_override = captureCloudSkillDownload;
    defer cloud_skill_download_override = null;

    const cache_root = try cloud_skill_cache_mod.CloudSkillCache.cacheRoot(testing.allocator, dir_path);
    defer testing.allocator.free(cache_root);
    const version_key = try cloud_skill_cache_mod.CloudSkillCache.buildVersionKey(testing.allocator, .{
        .skill_id = "cloud-docs",
        .manifest_version = "skill_01J",
        .files_manifest_version = "files_01J",
    });
    defer testing.allocator.free(version_key);
    const materialized_root = try std.fs.path.join(testing.allocator, &.{ cache_root, "cloud-docs", version_key });
    defer testing.allocator.free(materialized_root);
    try std_compat.fs.cwd().makePath(materialized_root);
    const cached_skill_md = try std.fs.path.join(testing.allocator, &.{ materialized_root, "SKILL.md" });
    defer testing.allocator.free(cached_skill_md);
    var cached_file = try std.fs.createFileAbsolute(cached_skill_md, .{});
    defer cached_file.close();
    try cached_file.writeAll("# Cached Skill\n");

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    const capability_describe_json =
        \\{"v":1,"msgtype":"capability.describe","id":"req-cap-skill","agent_id":"agent-a","ts":3,"attempt":1,"content":{"name":"Cloud Docs"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_describe_json, 1_700_000_000_002);

    try testing.expectEqual(@as(usize, 0), download_state.calls);
}

test "DeviceRuntimeHost fails selected cloud skill materialization explicitly" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

    const previous_home = try setTestHome(testing.allocator, dir_path);
    defer restoreTestHome(testing.allocator, previous_home);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;
    test_transport_state = &state;
    defer test_transport_state = null;

    cloud_skill_download_override = failCloudSkillDownload;
    defer cloud_skill_download_override = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    const capability_describe_json =
        \\{"v":1,"msgtype":"capability.describe","id":"req-cap-skill","agent_id":"agent-a","ts":3,"attempt":1,"content":{"name":"Cloud Docs"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_describe_json, 1_700_000_000_002);
    try testing.expectEqual(@as(usize, 1), state.send_to_device_history.items.len);
    const msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[0]);
    defer testing.allocator.free(msgtype);
    try testing.expectEqualStrings("error", msgtype);
    const error_code = try extractErrorCodeFromSendBody(testing.allocator, state.send_to_device_history.items[0]);
    defer testing.allocator.free(error_code);
    try testing.expectEqualStrings("cloud_skill_unavailable", error_code);
}

test "DeviceRuntimeHost injects selected cloud skill roots into execution requests" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);

    const previous_home = try setTestHome(testing.allocator, dir_path);
    defer restoreTestHome(testing.allocator, previous_home);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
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

    const cache_root = try cloud_skill_cache_mod.CloudSkillCache.cacheRoot(testing.allocator, dir_path);
    defer testing.allocator.free(cache_root);
    const version_key = try cloud_skill_cache_mod.CloudSkillCache.buildVersionKey(testing.allocator, .{
        .skill_id = "cloud-docs",
        .manifest_version = "skill_01J",
        .files_manifest_version = "files_01J",
    });
    defer testing.allocator.free(version_key);
    const materialized_root = try std.fs.path.join(testing.allocator, &.{ cache_root, "cloud-docs", version_key });
    defer testing.allocator.free(materialized_root);
    try std_compat.fs.cwd().makePath(materialized_root);
    const cached_skill_md = try std.fs.path.join(testing.allocator, &.{ materialized_root, "SKILL.md" });
    defer testing.allocator.free(cached_skill_md);
    var cached_file = try std.fs.createFileAbsolute(cached_skill_md, .{});
    defer cached_file.close();
    try cached_file.writeAll("# Cached Skill\n");

    const stale_root = try testing.allocator.dupe(u8, "/tmp/cloud-skill");
    try host.upsertSelectedCloudSkill("agent-a", "cloud-docs", stale_root);

    var execution = a2d_entry_mod.ExecutionOutcome{
        .runtime_spec = .{
            .provider = try testing.allocator.dupe(u8, "openai"),
            .model = try testing.allocator.dupe(u8, "gpt-4.1"),
            .api_key = try testing.allocator.dupe(u8, "test-key"),
            .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
            .soul = try testing.allocator.dupe(u8, "Be helpful."),
        },
        .execution_request = .{
            .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
            .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
            .agent_id = try testing.allocator.dupe(u8, "agent-a"),
            .mode = .conversational_turn,
            .room_id = try testing.allocator.dupe(u8, "!room:hs"),
            .thread_id = null,
            .payload = .{
                .conversational_turn = .{
                    .task_id = null,
                    .prompt = try testing.allocator.dupe(u8, "hello"),
                },
            },
        },
        .transport_context = null,
    };
    defer execution.deinit(testing.allocator);

    var cloned = try host.cloneConversationRequestWithPrompt(&execution, "hello world");
    defer cloned.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), cloned.execution_request.extra_skill_roots.len);
    try testing.expectEqualStrings(materialized_root, cloned.execution_request.extra_skill_roots[0]);
}

test "DeviceRuntimeHost refreshes selected cloud skill roots with current catalog version metadata" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);

    const previous_home = try setTestHome(testing.allocator, dir_path);
    defer restoreTestHome(testing.allocator, previous_home);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;
    test_transport_state = &state;
    defer test_transport_state = null;

    var download_state = DownloadCaptureState{ .allocator = testing.allocator };
    defer download_state.deinit();
    download_capture_state = &download_state;
    defer download_capture_state = null;
    cloud_skill_download_override = captureCloudSkillDownload;
    defer cloud_skill_download_override = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    const capability_describe_json =
        \\{"v":1,"msgtype":"capability.describe","id":"req-cap-skill","agent_id":"agent-a","ts":3,"attempt":1,"content":{"name":"Cloud Docs"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_describe_json, 1_700_000_000_002);

    const cache_root = try cloud_skill_cache_mod.CloudSkillCache.cacheRoot(testing.allocator, dir_path);
    defer testing.allocator.free(cache_root);
    const version_a = try cloud_skill_cache_mod.CloudSkillCache.buildVersionKey(testing.allocator, .{
        .skill_id = "cloud-docs",
        .manifest_version = "skill_01J",
        .files_manifest_version = "files_01J",
    });
    defer testing.allocator.free(version_a);
    const version_b = try cloud_skill_cache_mod.CloudSkillCache.buildVersionKey(testing.allocator, .{
        .skill_id = "cloud-docs",
        .manifest_version = "skill_02J",
        .files_manifest_version = "files_02J",
    });
    defer testing.allocator.free(version_b);

    const selected_roots_before = host.selectedCloudSkillRoots("agent-a").?;
    try testing.expectEqual(@as(usize, 1), selected_roots_before.len);
    try testing.expect(std.mem.endsWith(u8, selected_roots_before[0], version_a));

    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_02J","files_manifest_version":"files_02J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:05:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;

    var execution = a2d_entry_mod.ExecutionOutcome{
        .runtime_spec = .{
            .provider = try testing.allocator.dupe(u8, "openai"),
            .model = try testing.allocator.dupe(u8, "gpt-4.1"),
            .api_key = try testing.allocator.dupe(u8, "test-key"),
            .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
            .soul = try testing.allocator.dupe(u8, "Be helpful."),
        },
        .execution_request = .{
            .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
            .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
            .agent_id = try testing.allocator.dupe(u8, "agent-a"),
            .mode = .conversational_turn,
            .room_id = try testing.allocator.dupe(u8, "!room:hs"),
            .thread_id = null,
            .payload = .{
                .conversational_turn = .{
                    .task_id = null,
                    .prompt = try testing.allocator.dupe(u8, "hello"),
                },
            },
        },
        .transport_context = null,
    };
    defer execution.deinit(testing.allocator);

    var cloned = try host.cloneConversationRequestWithPrompt(&execution, "hello world");
    defer cloned.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), cloned.execution_request.extra_skill_roots.len);
    try testing.expect(std.mem.endsWith(u8, cloned.execution_request.extra_skill_roots[0], version_b));
    try testing.expectEqual(@as(usize, 2), download_state.calls);
}

test "DeviceRuntimeHost buildLocalSkillEntries falls back to cached selected cloud roots when catalog refresh fails" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);

    const previous_home = try setTestHome(testing.allocator, dir_path);
    defer restoreTestHome(testing.allocator, previous_home);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;
    test_transport_state = &state;
    defer test_transport_state = null;

    var download_state = DownloadCaptureState{ .allocator = testing.allocator };
    defer download_state.deinit();
    download_capture_state = &download_state;
    defer download_capture_state = null;
    cloud_skill_download_override = captureCloudSkillDownload;
    defer cloud_skill_download_override = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"capability.describe","id":"req-cap-skill","agent_id":"agent-a","ts":3,"attempt":1,"content":{"name":"Cloud Docs"}}
    ,
        1_700_000_000_002,
    );
    try testing.expectEqual(@as(usize, 1), download_state.calls);

    const selected_before = host.selectedCloudSkillRoots("agent-a").?;
    try testing.expectEqual(@as(usize, 1), selected_before.len);
    const previous_root = try testing.allocator.dupe(u8, selected_before[0]);
    defer testing.allocator.free(previous_root);

    state.skill_list_response = "{\"skills\":null}";
    const entries = try host.buildLocalSkillEntries("agent-a");
    defer freeSkillEntries(testing.allocator, entries);

    var found_cloud_docs = false;
    for (entries) |entry| {
        if (!std.mem.eql(u8, entry.id, "cloud-docs")) continue;
        found_cloud_docs = true;
        break;
    }

    try testing.expect(found_cloud_docs);
    try testing.expectEqual(@as(usize, 1), host.selectedCloudSkillRoots("agent-a").?.len);
    try testing.expectEqualStrings(previous_root, host.selectedCloudSkillRoots("agent-a").?[0]);
    try testing.expectEqual(@as(usize, 1), download_state.calls);
}

test "DeviceRuntimeHost keeps cached selected cloud roots when refresh materialization fails transiently" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);

    const previous_home = try setTestHome(testing.allocator, dir_path);
    defer restoreTestHome(testing.allocator, previous_home);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response_sequence = &.{
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
        ,
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
        ,
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01K","files_manifest_version":"files_01K"},"createdAt":"2026-04-08T12:00:00Z","updatedAt":"2026-04-08T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
        ,
    };
    test_transport_state = &state;
    defer test_transport_state = null;

    var download_state = DownloadCaptureState{ .allocator = testing.allocator };
    defer download_state.deinit();
    download_capture_state = &download_state;
    defer download_capture_state = null;
    cloud_skill_download_override = failOnceThenCaptureCloudSkillDownload;
    defer cloud_skill_download_override = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"capability.describe","id":"req-cap-skill","agent_id":"agent-a","ts":3,"attempt":1,"content":{"name":"Cloud Docs"}}
    ,
        1_700_000_000_002,
    );
    try testing.expectEqual(@as(usize, 1), download_state.calls);

    const selected_before = host.selectedCloudSkillRoots("agent-a").?;
    try testing.expectEqual(@as(usize, 1), selected_before.len);
    const previous_root = try testing.allocator.dupe(u8, selected_before[0]);
    defer testing.allocator.free(previous_root);

    download_state.fail_next_download = true;
    const entries = try host.buildLocalSkillEntries("agent-a");
    defer freeSkillEntries(testing.allocator, entries);

    var found_cloud_docs = false;
    for (entries) |entry| {
        if (!std.mem.eql(u8, entry.id, "cloud-docs")) continue;
        found_cloud_docs = true;
        break;
    }

    try testing.expect(found_cloud_docs);
    try testing.expectEqual(@as(usize, 1), host.selectedCloudSkillRoots("agent-a").?.len);
    try testing.expectEqualStrings(previous_root, host.selectedCloudSkillRoots("agent-a").?[0]);
    try testing.expectEqual(@as(usize, 2), download_state.calls);
}

test "DeviceRuntimeHost cloneConversationRequestWithPrompt falls back to cached selected cloud roots when catalog refresh fails" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);

    const previous_home = try setTestHome(testing.allocator, dir_path);
    defer restoreTestHome(testing.allocator, previous_home);

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{"manifest_version":"skill_01J","files_manifest_version":"files_01J"},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["skills/cloud-docs/SKILL.md"]}]}
    ;
    test_transport_state = &state;
    defer test_transport_state = null;

    var download_state = DownloadCaptureState{ .allocator = testing.allocator };
    defer download_state.deinit();
    download_capture_state = &download_state;
    defer download_capture_state = null;
    cloud_skill_download_override = captureCloudSkillDownload;
    defer cloud_skill_download_override = null;

    var matrix_client = client_mod.MatrixClient.init(
        testing.allocator,
        "https://matrix.example.com",
        "test-token",
        "DEVICE",
        captureTransport,
    );

    var host = try makeHost(testing.allocator, &matrix_client, dir_path, dir_path);
    defer host.deinit();

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"capability.describe","id":"req-cap-skill","agent_id":"agent-a","ts":3,"attempt":1,"content":{"name":"Cloud Docs"}}
    ,
        1_700_000_000_002,
    );
    try testing.expectEqual(@as(usize, 1), download_state.calls);

    const previous_root = try testing.allocator.dupe(u8, host.selectedCloudSkillRoots("agent-a").?[0]);
    defer testing.allocator.free(previous_root);

    state.skill_list_response = "{\"skills\":null}";
    var execution = a2d_entry_mod.ExecutionOutcome{
        .runtime_spec = .{
            .provider = try testing.allocator.dupe(u8, "openai"),
            .model = try testing.allocator.dupe(u8, "gpt-4.1"),
            .api_key = try testing.allocator.dupe(u8, "test-key"),
            .base_url = try testing.allocator.dupe(u8, "https://api.example.com"),
            .soul = try testing.allocator.dupe(u8, "Be helpful."),
        },
        .execution_request = .{
            .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
            .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
            .agent_id = try testing.allocator.dupe(u8, "agent-a"),
            .mode = .conversational_turn,
            .room_id = try testing.allocator.dupe(u8, "!room:hs"),
            .thread_id = null,
            .payload = .{
                .conversational_turn = .{
                    .task_id = null,
                    .prompt = try testing.allocator.dupe(u8, "hello"),
                },
            },
        },
        .transport_context = null,
    };
    defer execution.deinit(testing.allocator);

    var cloned = try host.cloneConversationRequestWithPrompt(&execution, "hello world");
    defer cloned.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), cloned.execution_request.extra_skill_roots.len);
    try testing.expectEqualStrings(previous_root, cloned.execution_request.extra_skill_roots[0]);
    try testing.expectEqualStrings(previous_root, host.selectedCloudSkillRoots("agent-a").?[0]);
    try testing.expectEqual(@as(usize, 1), download_state.calls);
}

test "DeviceRuntimeHost replies to capability.describe for a local skill with version metadata" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"context.assign","id":"assign-cap-local-skill","agent_id":"agent-a","lease_id":"lease-current","ts":1,"attempt":1,"content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":4102444800000}}
    ,
        1_700_000_000_000,
    );

    const capability_describe_json =
        \\{"v":1,"msgtype":"capability.describe","id":"req-cap-local-skill","agent_id":"agent-a","lease_id":"lease-current","ts":2,"attempt":1,"content":{"name":"local-helper"}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", capability_describe_json, 1_700_000_000_001);

    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"capability.describe.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"skill_id\":\"local-helper\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"manifest_version\":\"1.2.3\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"files_manifest_version\":\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"invoke_via\":\"tool.execute\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"invoke_name\":\"skill:local-helper\"") != null);
}

test "DeviceRuntimeHost replies to skill.catalog with local inspectable skills" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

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

    const request_json =
        \\{"v":1,"msgtype":"skill.catalog","id":"req-skill-catalog","agent_id":"agent-a","ts":2,"attempt":1,"content":{"include_optional_entries":true}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", request_json, 1_700_000_000_001);

    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"skill.catalog.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"skill_id\":\"local-helper\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"invoke_via\":\"tool.execute\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"invoke_name\":\"skill:local-helper\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"SKILL.md\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"docs\"") != null);
}

test "DeviceRuntimeHost replies to skill.entries for local skill root" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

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

    const request_json =
        \\{"v":1,"msgtype":"skill.entries","id":"req-skill-entries","agent_id":"agent-a","ts":2,"attempt":1,"content":{"skill_id":"local-helper","entry_path":""}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", request_json, 1_700_000_000_001);

    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"skill.entries.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"entry_path\":\"SKILL.md\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"entry_path\":\"docs\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"entry_kind\":\"dir\"") != null);
}

test "DeviceRuntimeHost replies to skill.entry.stat and read for local file" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"skill.entry.stat","id":"req-skill-stat","agent_id":"agent-a","ts":2,"attempt":1,"content":{"skill_id":"local-helper","entry_path":"docs/guide.md"}}
    ,
        1_700_000_000_001,
    );
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"skill.entry.stat.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"entry_kind\":\"file\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"content_type\":\"text/markdown\"") != null);

    state.send_to_device_request.deinit();
    state.send_to_device_count = 0;
    state.clearSendToDeviceHistory();

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"skill.entry.read","id":"req-skill-read","agent_id":"agent-a","ts":3,"attempt":1,"content":{"skill_id":"local-helper","entry_path":"docs/guide.md"}}
    ,
        1_700_000_000_002,
    );
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"skill.entry.read.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "Local helper reference.") != null);
}

test "DeviceRuntimeHost rejects skill.entry.read for directory" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"skill.entry.read","id":"req-skill-read-dir","agent_id":"agent-a","ts":2,"attempt":1,"content":{"skill_id":"local-helper","entry_path":"docs"}}
    ,
        1_700_000_000_001,
    );
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"code\":\"skill_entry_not_file\"") != null);
}

test "DeviceRuntimeHost rejects inbound skill result messages" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    const cases = [_]struct {
        msgtype: []const u8,
        content_json: []const u8,
    }{
        .{ .msgtype = "skill.catalog.result", .content_json = "{\"skills\":[]}" },
        .{ .msgtype = "skill.entries.result", .content_json = "{\"skill_id\":\"local-helper\",\"entry_path\":\"\",\"entries\":[]}" },
        .{ .msgtype = "skill.entry.stat.result", .content_json = "{\"skill_id\":\"local-helper\",\"entry_path\":\"docs/guide.md\",\"entry_kind\":\"file\"}" },
        .{ .msgtype = "skill.entry.read.result", .content_json = "{\"skill_id\":\"local-helper\",\"entry_path\":\"docs/guide.md\",\"content\":\"guide\"}" },
    };

    for (cases) |case| {
        const message_json = try std.fmt.allocPrint(
            testing.allocator,
            "{{\"v\":1,\"msgtype\":{f},\"id\":\"req-skill-result\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{s}}}",
            .{ std.json.fmt(case.msgtype, .{}), case.content_json },
        );
        defer testing.allocator.free(message_json);
        try fixture.handleMessage(message_json);
        const expected = try std.fmt.allocPrint(testing.allocator, "{s} is not supported at device ingress", .{case.msgtype});
        defer testing.allocator.free(expected);
        try fixture.assertLatestProtocolError("unsupported_inbound_message", expected);
    }
}

test "DeviceRuntimeHost returns skill_not_found for unknown local skill" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"skill.entry.read","id":"req-skill-missing","agent_id":"agent-a","ts":2,"attempt":1,"content":{"skill_id":"missing-skill","entry_path":"SKILL.md"}}
    ,
        1_700_000_000_001,
    );
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"code\":\"skill_not_found\"") != null);
}

test "DeviceRuntimeHost rejects path traversal in skill.entry.read" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"skill.entry.read","id":"req-skill-traversal","agent_id":"agent-a","ts":2,"attempt":1,"content":{"skill_id":"local-helper","entry_path":"../secret.txt"}}
    ,
        1_700_000_000_001,
    );
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"code\":\"skill_entry_not_found\"") != null);
}

test "tool.execute can invoke direct-callable local skill" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"v":1,"msgtype":"tool.execute","id":"req-skill-tool","agent_id":"agent-a","ts":2,"attempt":1,"content":{"callId":"call-skill","toolName":"skill:local-helper","arguments":{"input":"Summarize the guide"}}}
    ,
        1_700_000_000_001,
    );

    try testing.expectEqual(@as(usize, 2), state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[0], "\"tool.accepted\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[1], "\"tool.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[1], "Summarize the guide") != null);
}

test "materializeCloudSkillObjects writes a direct skill root loadable by the local loader" {
    const allocator = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(base);
    const materialized_root = try std.fs.path.join(allocator, &.{ base, "cloud-cache", "cloud-docs", "version-a" });
    defer allocator.free(materialized_root);
    try tmp.dir.makePath("cloud-cache/cloud-docs/version-a");

    const objects = try allocator.alloc(cloud_skill_storage_mod.DownloadedObject, 2);

    objects[0] = .{
        .key = try allocator.dupe(u8, "skills/cloud-docs/SKILL.md"),
        .body = try allocator.dupe(u8,
            \\---
            \\name: cloud-docs
            \\description: Cloud docs skill
            \\---
            \\
            \\Use the cloud skill instructions.
        ),
    };
    objects[1] = .{
        .key = try allocator.dupe(u8, "skills/cloud-docs/assets/reference.txt"),
        .body = try allocator.dupe(u8, "reference-data"),
    };

    try materializeCloudSkillObjects(allocator, "cloud-docs", objects, materialized_root);

    const skill_md_path = try std.fs.path.join(allocator, &.{ materialized_root, "SKILL.md" });
    defer allocator.free(skill_md_path);
    try std.fs.accessAbsolute(skill_md_path, .{});
    const asset_path = try std.fs.path.join(allocator, &.{ materialized_root, "assets", "reference.txt" });
    defer allocator.free(asset_path);
    try std.fs.accessAbsolute(asset_path, .{});

    const skills = try skills_mod.listSkillsFromRoots(allocator, &.{materialized_root}, null);
    defer skills_mod.freeSkills(allocator, skills);

    try testing.expectEqual(@as(usize, 1), skills.len);
    try testing.expectEqualStrings("cloud-docs", skills[0].name);
    try testing.expect(std.mem.indexOf(u8, skills[0].instructions, "Use the cloud skill instructions.") != null);
}

test "materializeCloudSkillObjects rejects object keys that escape the materialization root" {
    const allocator = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(base);
    const materialized_root = try std.fs.path.join(allocator, &.{ base, "cloud-cache", "cloud-docs", "version-a" });
    defer allocator.free(materialized_root);
    try tmp.dir.makePath("cloud-cache/cloud-docs/version-a");

    const escaped_path = try std.fs.path.join(allocator, &.{ base, "cloud-cache", "escaped.txt" });
    defer allocator.free(escaped_path);

    const objects = try allocator.alloc(cloud_skill_storage_mod.DownloadedObject, 1);
    objects[0] = .{
        .key = try allocator.dupe(u8, "skills/cloud-docs/../../../escaped.txt"),
        .body = try allocator.dupe(u8, "owned"),
    };

    // Regression: untrusted cloud object keys must not escape the selected materialization root.
    try testing.expectError(error.InvalidCloudSkillMaterialization, materializeCloudSkillObjects(allocator, "cloud-docs", objects, materialized_root));
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(escaped_path, .{}));
}

test "materializeCloudSkillObjects rejects object keys outside the selected skill namespace" {
    const allocator = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const base = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(base);
    const materialized_root = try std.fs.path.join(allocator, &.{ base, "cloud-cache", "cloud-docs", "version-a" });
    defer allocator.free(materialized_root);
    try tmp.dir.makePath("cloud-cache/cloud-docs/version-a");

    const other_skill_path = try std.fs.path.join(allocator, &.{ materialized_root, "skills", "other-skill", "SKILL.md" });
    defer allocator.free(other_skill_path);

    const objects = try allocator.alloc(cloud_skill_storage_mod.DownloadedObject, 1);
    objects[0] = .{
        .key = try allocator.dupe(u8, "skills/other-skill/SKILL.md"),
        .body = try allocator.dupe(u8, "# Wrong Skill\n"),
    };

    // Regression: selected cloud skills must not materialize files from another skill namespace.
    try testing.expectError(error.InvalidCloudSkillMaterialization, materializeCloudSkillObjects(allocator, "cloud-docs", objects, materialized_root));
    try testing.expectError(error.FileNotFound, std.fs.accessAbsolute(other_skill_path, .{}));
}

test "cloneStringList releases partial allocations on failure" {
    try testing.checkAllAllocationFailures(testing.allocator, cloneStringListFailureImpl, .{});
}

test "freeSkillEntriesPrefix releases partial skill entries safely" {
    const entries = try testing.allocator.alloc(tools_mod.unseal_skill_discovery.SkillCatalogEntry, 2);
    entries[0] = try cloneSkillEntry(testing.allocator, .{
        .id = "cloud-docs",
        .name = "Cloud Docs",
        .description = "Cloud docs",
        .direct_callable = false,
        .requires_agent = true,
        .invoke_via = "task.execute",
        .invoke_name = null,
        .manifest_version = "skill_01J",
        .files_manifest_version = "files_01J",
        .file_hint = "skills/cloud-docs/SKILL.md",
    });

    freeSkillEntriesPrefix(testing.allocator, entries, 1);
}

test "fetchCloudSkillObject uses sts-backed object download" {
    const t = std.testing;

    var state = DownloadCaptureState{ .allocator = t.allocator };
    defer state.deinit();
    download_capture_state = &state;
    defer download_capture_state = null;

    cloud_skill_download_override = captureCloudSkillDownload;
    defer cloud_skill_download_override = null;

    var sts_token = skill_client_mod.StorageStsTokenResponse{
        .credentials = .{
            .access_key_id = try t.allocator.dupe(u8, "AKIA"),
            .secret_access_key = try t.allocator.dupe(u8, "SECRET"),
            .session_token = try t.allocator.dupe(u8, "TOKEN"),
            .expiration = try t.allocator.dupe(u8, "2026-04-07T13:00:00Z"),
        },
        .minio_mode = false,
        .s3_config = .{
            .endpoint = try t.allocator.dupe(u8, "https://s3.example.com"),
            .region = try t.allocator.dupe(u8, "us-east-1"),
            .bucket = try t.allocator.dupe(u8, "agents"),
            .prefix = try t.allocator.dupe(u8, "agents/agent-a/"),
        },
    };
    defer sts_token.deinit(t.allocator);

    var downloaded = try fetchCloudSkillObject(null, t.allocator, &sts_token, "skills/cloud-docs/SKILL.md");
    defer downloaded.deinit(t.allocator);

    try t.expectEqual(@as(usize, 1), state.calls);
    try t.expectEqualStrings("https://s3.example.com/agents/agents/agent-a/skills/cloud-docs/SKILL.md", state.url.?);
    try t.expectEqualStrings("AKIA", state.access_key_id.?);
    try t.expectEqualStrings("SECRET", state.secret_access_key.?);
    try t.expectEqualStrings("TOKEN", state.session_token.?);
    try t.expectEqualStrings("us-east-1", state.region.?);
    try t.expectEqualStrings("30", state.timeout_secs.?);
    try t.expect(std.mem.indexOf(u8, downloaded.body, "Use the cloud skill instructions.") != null);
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

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    state.skill_list_response =
        \\{"skills":[{"id":"cloud-docs","originalSkillId":"cloud-docs","name":"Cloud Docs","description":"Cloud docs","visibility":"shared","metadata":{},"createdAt":"2026-04-07T12:00:00Z","updatedAt":"2026-04-07T12:00:00Z","s3Keys":["cloud/docs.md"]}]}
    ;
    test_transport_state = &state;
    defer test_transport_state = null;

    var download_state = DownloadCaptureState{ .allocator = testing.allocator };
    defer download_state.deinit();
    download_capture_state = &download_state;
    defer download_capture_state = null;
    cloud_skill_download_override = captureCloudSkillDownload;
    defer cloud_skill_download_override = null;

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
    const payload_json = message_content.get("output_text").?.string;

    try testing.expect(std.mem.indexOf(u8, payload_json, "\"cloud-docs\"") != null);
    try testing.expect(std.mem.indexOf(u8, payload_json, "\"local-helper\"") != null);
    try testing.expect(std.mem.indexOf(u8, payload_json, "\"origin\":\"cloud\"") != null);
    try testing.expect(std.mem.indexOf(u8, payload_json, "\"origin\":\"local\"") != null);
    try testing.expectEqual(@as(usize, 0), download_state.calls);
}

test "tool.execute skill discovery degrades when cloud catalog fetch fails" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
    defer testing.allocator.free(dir_path);
    try writeLocalSkillFixture(dir_path, "local-helper");

    var state = TestTransportState.init(testing.allocator);
    defer state.deinit();
    // Regression: discovery should still run with local-only results when the cloud catalog refresh fails.
    state.skill_list_response = "{\"skills\":null}";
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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    const tool_execute_json =
        \\{"msgtype":"tool.execute","content":{"callId":"call-2","toolName":"unseal_skill_discovery","arguments":{}}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", tool_execute_json, 1_700_000_000_500);

    try testing.expectEqual(@as(usize, 2), state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_request.body.?, "\"tool.result\"") != null);
    const output_text = try extractTaskResultMessageFromSendBody(testing.allocator, state.send_to_device_request.body.?);
    defer testing.allocator.free(output_text);
    try testing.expect(std.mem.indexOf(u8, output_text, "\"local-helper\"") != null);
}

test "tool.execute unseal_a2d_reply can emit task.progress before returning tool.result" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    const tool_execute_json =
        \\{"msgtype":"tool.execute","content":{"callId":"call-progress","toolName":"unseal_a2d_reply","arguments":{"kind":"progress","target_user_id":"@alice:example.com","target_device_id":"device-a","task_id":"task-1","status":"running","percent":25,"message":"quarter"}}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", tool_execute_json, 1_700_000_000_500);

    try testing.expectEqual(@as(usize, 3), state.send_to_device_history.items.len);
    const first_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[0]);
    defer testing.allocator.free(first_msgtype);
    const second_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[1]);
    defer testing.allocator.free(second_msgtype);
    const third_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[2]);
    defer testing.allocator.free(third_msgtype);

    try testing.expectEqualStrings("tool.accepted", first_msgtype);
    try testing.expectEqualStrings("task.progress", second_msgtype);
    try testing.expectEqualStrings("tool.result", third_msgtype);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[1], "\"quarter\"") != null);
    const second_payload_parsed = try extractA2DPayloadFromSendBody(testing.allocator, state.send_to_device_history.items[1]);
    defer second_payload_parsed.deinit();
    const second_messages = second_payload_parsed.value.object.get("messages").?.object;
    const second_user = second_messages.get("@alice:example.com").?.object;
    const second_payload = second_user.get("device-a").?.object;
    try testing.expectEqualStrings("agent-a", second_payload.get("agent_id").?.string);
    try testing.expect(second_payload.get("reply_to") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[2], "\"completed\"") != null);
}

test "tool.execute unseal_a2d_reply can emit tool.progress then tool.output before returning tool.result" {
    var temp_dir = testing.tmpDir(.{});
    defer temp_dir.cleanup();

    const dir_path = try std_compat.fs.Dir.wrap(temp_dir.dir).realpathAlloc(testing.allocator, ".");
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

    try host.handleVerifiedA2D(
        "@alice:example.com",
        "device-a",
        \\{"msgtype":"context.assign","content":{"agent":{"id":"agent-a","apiKey":"sk-test","baseUrl":"https://api.example.com","provider":"openai","model":"gpt-4.1"},"soul":"Be helpful.","expires_at":"2026-04-07T12:30:00Z"}}
    ,
        1_700_000_000_000,
    );

    const tool_execute_json =
        \\{"msgtype":"tool.execute","content":{"callId":"call-lifecycle","toolName":"unseal_a2d_reply","arguments":{"kind":"progress","target_user_id":"@alice:example.com","target_device_id":"device-a","call_id":"call-lifecycle","status":"running","percent":40,"message":"almost there","output_kind":"text","output_text":"stream chunk","seq":7}}}
    ;
    try host.handleVerifiedA2D("@alice:example.com", "device-a", tool_execute_json, 1_700_000_000_500);

    try testing.expectEqual(@as(usize, 4), state.send_to_device_history.items.len);

    const first_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[0]);
    defer testing.allocator.free(first_msgtype);
    const second_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[1]);
    defer testing.allocator.free(second_msgtype);
    const third_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[2]);
    defer testing.allocator.free(third_msgtype);
    const fourth_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, state.send_to_device_history.items[3]);
    defer testing.allocator.free(fourth_msgtype);

    try testing.expectEqualStrings("tool.accepted", first_msgtype);
    try testing.expectEqualStrings("tool.progress", second_msgtype);
    try testing.expectEqualStrings("tool.output", third_msgtype);
    try testing.expectEqualStrings("tool.result", fourth_msgtype);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[1], "\"call_id\":\"call-lifecycle\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[1], "\"percent\":40") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[2], "\"seq\":7") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[2], "\"stream chunk\"") != null);
    try testing.expect(std.mem.indexOf(u8, state.send_to_device_history.items[3], "\"completed\"") != null);
}

test "DeviceRuntimeHost rejects task lease mismatch and immediately refreshes context" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    var reply = try fixture.handleTaskExecuteWithLease("lease-other");
    defer reply.deinit(testing.allocator);

    try testing.expectEqualStrings("error", reply.msgtype);
    try testing.expectEqualStrings("lease_mismatch", reply.error_code.?);
    try testing.expectEqual(@as(usize, 2), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"code\":\"lease_mismatch\"") != null);
    try expectLeaseMismatchDetails(
        testing.allocator,
        fixture.state.send_to_device_history.items[0],
        "lease-current",
        "lease-other",
    );
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"msgtype\":\"context.request\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"known_lease_id\":\"lease-current\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"device-a\"") != null);
    try testing.expectEqual(@as(usize, 0), fixture.state.room_event_count);
}

test "DeviceRuntimeHost rejects tool lease mismatch and immediately refreshes context" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleToolExecuteRaw("lease-other", "req-tool-lease-mismatch");

    try testing.expectEqual(@as(usize, 2), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"msgtype\":\"error\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"code\":\"lease_mismatch\"") != null);
    try expectLeaseMismatchDetails(
        testing.allocator,
        fixture.state.send_to_device_history.items[0],
        "lease-current",
        "lease-other",
    );
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"msgtype\":\"context.request\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"known_lease_id\":\"lease-current\"") != null);
    try testing.expectEqual(@as(usize, 0), fixture.state.skill_list_fetch_count);
    try testing.expectEqual(@as(usize, 0), fixture.state.room_event_count);
}

test "context.assign replaces active lease and warms runtime with new spec" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-old");

    const refreshed_assign =
        \\{"v":1,"msgtype":"context.assign","id":"assign-new","agent_id":"agent-a","lease_id":"lease-new","ts":2,"attempt":1,"content":{"agent":{"id":"agent-a","apiKey":"sk-next","baseUrl":"https://api.next.example.com","provider":"anthropic","model":"claude-3-7-sonnet"},"soul":"Act precisely.","expires_at":4102444801000}}
    ;
    try fixture.host.handleVerifiedA2D("@alice:example.com", "device-a", refreshed_assign, 1_700_000_001_000);

    var active = try fixture.host.lease_store.loadActiveForSender(
        testing.allocator,
        "@alice:example.com",
        "device-a",
        1_700_000_001_000,
    );
    defer if (active) |*value| value.deinit(testing.allocator);

    try testing.expect(active != null);
    try testing.expectEqualStrings("lease-new", active.?.lease_id);
    try testing.expectEqualStrings("anthropic", active.?.provider);
    try testing.expectEqualStrings("claude-3-7-sonnet", active.?.model);
    try testing.expectEqualStrings("sk-next", active.?.api_key);
    try testing.expectEqualStrings("https://api.next.example.com", active.?.base_url.?);
    try testing.expectEqualStrings("Act precisely.", active.?.soul.?);

    try testing.expectEqual(@as(usize, 1), fixture.host.executor.runtime_manager.runtimes.count());
    var runtime_it = fixture.host.executor.runtime_manager.runtimes.iterator();
    const runtime_entry = runtime_it.next() orelse return error.MissingRuntimeAfterWarm;
    const warmed_spec = runtime_entry.value_ptr.*.spec();
    try testing.expectEqualStrings("anthropic", warmed_spec.provider);
    try testing.expectEqualStrings("claude-3-7-sonnet", warmed_spec.model);
    try testing.expectEqualStrings("sk-next", warmed_spec.api_key);
    try testing.expectEqualStrings("https://api.next.example.com", warmed_spec.base_url.?);
    try testing.expectEqualStrings("Act precisely.", warmed_spec.soul.?);
}

test "stale lease triggers refresh and subsequent execution succeeds on new lease" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-old");
    try fixture.handleTaskExecuteRaw("lease-new", "req-stale");

    try testing.expectEqual(@as(usize, 2), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"code\":\"lease_mismatch\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"msgtype\":\"context.request\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"known_lease_id\":\"lease-old\"") != null);
    try testing.expectEqual(@as(usize, 0), fixture.state.room_event_count);

    const refreshed_assign =
        \\{"v":1,"msgtype":"context.assign","id":"assign-refresh","agent_id":"agent-a","lease_id":"lease-new","ts":3,"attempt":1,"content":{"agent":{"id":"agent-a","apiKey":"sk-next","baseUrl":"https://api.next.example.com","provider":"anthropic","model":"claude-3-7-sonnet"},"soul":"Act precisely.","expires_at":4102444801000}}
    ;
    try fixture.host.handleVerifiedA2D("@alice:example.com", "device-a", refreshed_assign, 1_700_000_001_000);

    var active = try fixture.host.lease_store.loadActiveForSender(
        testing.allocator,
        "@alice:example.com",
        "device-a",
        1_700_000_001_000,
    );
    defer if (active) |*value| value.deinit(testing.allocator);
    try testing.expect(active != null);
    try testing.expectEqualStrings("lease-new", active.?.lease_id);

    try fixture.handleTaskExecuteRaw("lease-new", "req-fresh");

    try testing.expectEqual(@as(usize, 3), fixture.state.send_to_device_history.items.len);
    const first_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, fixture.state.send_to_device_history.items[0]);
    defer testing.allocator.free(first_msgtype);
    const second_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, fixture.state.send_to_device_history.items[1]);
    defer testing.allocator.free(second_msgtype);
    const third_msgtype = try extractA2DMsgtypeFromSendBody(testing.allocator, fixture.state.send_to_device_history.items[2]);
    defer testing.allocator.free(third_msgtype);

    try testing.expectEqualStrings("task.accepted", first_msgtype);
    try testing.expectEqualStrings("task.progress", second_msgtype);
    try testing.expectEqualStrings("task.result", third_msgtype);
}

test "DeviceRuntimeHost replays terminal reply for duplicate task.execute request" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleTaskExecuteRaw("lease-current", "req-1");

    try testing.expectEqual(@as(usize, 3), fixture.state.send_to_device_count);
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

test "DeviceRuntimeHost returns idempotency conflict for duplicate task.execute with different payload" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleTaskExecuteRaw("lease-current", "req-conflict");

    const conflicting_task_execute_json =
        \\{"v":1,"msgtype":"task.execute","id":"req-conflict","agent_id":"agent-a","lease_id":"lease-current","ts":2,"attempt":1,"content":{"task_id":"task-1","prompt":"different prompt"}}
    ;
    try fixture.handleMessage(conflicting_task_execute_json);

    try fixture.assertLatestProtocolError("idempotency_conflict", "duplicate request id reused with different payload");
}

test "DeviceRuntimeHost returns idempotency conflict for duplicate tool.execute with different payload" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleToolExecuteRaw("lease-current", "req-tool-conflict");

    const conflicting_tool_execute_json =
        \\{"v":1,"msgtype":"tool.execute","id":"req-tool-conflict","agent_id":"agent-a","lease_id":"lease-current","ts":2,"attempt":1,"content":{"call_id":"call-1","tool_name":"calculator","arguments":{"operation":"subtract","values":[4,2]}}}
    ;
    try fixture.handleMessage(conflicting_tool_execute_json);

    try fixture.assertLatestProtocolError("idempotency_conflict", "duplicate request id reused with different payload");
}

test "DeviceRuntimeHost emits invalid_payload without accepted reply for malformed task.execute" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");

    const malformed_task_execute_json =
        \\{"v":1,"msgtype":"task.execute","id":"req-bad","agent_id":"agent-a","lease_id":"lease-current","ts":2,"attempt":1,"content":{"taskId":"task-1"}}
    ;
    try fixture.host.handleVerifiedA2D("@alice:example.com", "device-a", malformed_task_execute_json, 1_700_000_000_001);

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"msgtype\":\"error\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"code\":\"invalid_payload\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"MissingPrompt\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"reply_to\":\"req-bad\"") != null);
    try testing.expect(fixture.host.message_tracker.lookup("@alice:example.com", "device-a", "agent-a", "req-bad") != null);
}

test "task.cancel emits terminal task.result reply" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.handleTaskCancel("req-task-cancel", "task-1");
    try fixture.assertLatestTerminalReply("task.result", "\"status\":\"failed\"");
    try fixture.assertLatestTerminalReply("task.result", "\"error_code\":\"task_cancel_not_supported\"");
}

test "context.request emits explicit error reply" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    // Regression: inbound context.request must not be silently accepted at device ingress.
    try fixture.handleMessage(
        \\{"v":1,"msgtype":"context.request","id":"req-context-request","agent_id":"agent-a","ts":2,"attempt":1,"content":{"reason":"refresh"}}
    );
    try fixture.assertLatestProtocolError("unsupported_inbound_message", "context.request is not supported at device ingress");
}

test "tool.cancel emits terminal tool.result reply" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.handleToolCancel("req-tool-cancel", "call-1");
    try fixture.assertLatestTerminalReply("tool.result", "\"status\":\"failed\"");
    try fixture.assertLatestTerminalReply("tool.result", "\"error_code\":\"tool_cancel_not_supported\"");
}

test "task.cancel replays terminal reply for duplicate request id" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleTaskCancel("req-task-cancel-replay", "task-1");

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_count);
    const first_body = try testing.allocator.dupe(u8, fixture.state.send_to_device_request.body.?);
    defer testing.allocator.free(first_body);
    try testing.expect(std.mem.indexOf(u8, first_body, "\"task.result\"") != null);

    try fixture.handleTaskCancel("req-task-cancel-replay", "task-1");

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_count);
    try testing.expectEqualStrings(first_body, fixture.state.send_to_device_request.body.?);
}

test "tool.cancel replays terminal reply for duplicate request id" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleToolCancel("req-tool-cancel-replay", "call-1");

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_count);
    const first_body = try testing.allocator.dupe(u8, fixture.state.send_to_device_request.body.?);
    defer testing.allocator.free(first_body);
    try testing.expect(std.mem.indexOf(u8, first_body, "\"tool.result\"") != null);

    try fixture.handleToolCancel("req-tool-cancel-replay", "call-1");

    try testing.expectEqual(@as(usize, 1), fixture.state.send_to_device_count);
    try testing.expectEqualStrings(first_body, fixture.state.send_to_device_request.body.?);
}

test "task.cancel rejects stale lease and refreshes context" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleTaskCancelWithLease("req-task-cancel-stale", "lease-stale", "task-1");

    try testing.expectEqual(@as(usize, 2), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"msgtype\":\"error\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"code\":\"lease_mismatch\"") != null);
    try expectLeaseMismatchDetails(
        testing.allocator,
        fixture.state.send_to_device_history.items[0],
        "lease-current",
        "lease-stale",
    );
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"msgtype\":\"context.request\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"known_lease_id\":\"lease-current\"") != null);
}

test "tool.cancel rejects stale lease and refreshes context" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.installLease("lease-current");
    try fixture.handleToolCancelWithLease("req-tool-cancel-stale", "lease-stale", "call-1");

    try testing.expectEqual(@as(usize, 2), fixture.state.send_to_device_history.items.len);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"msgtype\":\"error\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[0], "\"code\":\"lease_mismatch\"") != null);
    try expectLeaseMismatchDetails(
        testing.allocator,
        fixture.state.send_to_device_history.items[0],
        "lease-current",
        "lease-stale",
    );
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"msgtype\":\"context.request\"") != null);
    try testing.expect(std.mem.indexOf(u8, fixture.state.send_to_device_history.items[1], "\"known_lease_id\":\"lease-current\"") != null);
}

test "task.progress emits explicit error reply" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    // Regression: inbound task.progress must return a protocol error instead of disappearing.
    try fixture.handleMessage(
        \\{"v":1,"msgtype":"task.progress","id":"req-task-progress","agent_id":"agent-a","ts":2,"attempt":1,"content":{"task_id":"task-1","state":"running","percent":25}}
    );
    try fixture.assertLatestProtocolError("unsupported_inbound_message", "task.progress is not supported at device ingress");
}

test "task.result emits explicit error reply" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    // Regression: inbound task.result is outbound-only and must be rejected explicitly.
    try fixture.handleMessage(
        \\{"v":1,"msgtype":"task.result","id":"req-task-result","agent_id":"agent-a","ts":2,"attempt":1,"content":{"task_id":"task-1","status":"completed"}}
    );
    try fixture.assertLatestProtocolError("unsupported_inbound_message", "task.result is not supported at device ingress");
}

test "task.forward emits explicit error reply" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    // Regression: inbound task.forward must be rejected explicitly at the device ingress boundary.
    try fixture.handleMessage(
        \\{"v":1,"msgtype":"task.forward","id":"req-task-forward","agent_id":"agent-a","ts":2,"attempt":1,"content":{}}
    );
    try fixture.assertLatestProtocolError("unsupported_inbound_message", "task.forward is not supported at device ingress");
}

test "already-parsed outbound-only ingress msgtypes emit explicit error replies" {
    const cases = [_]struct {
        message_json: []const u8,
        expected_message: []const u8,
    }{
        .{
            .message_json = "{\"v\":1,\"msgtype\":\"task.accepted\",\"id\":\"req-task-accepted\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{\"task_id\":\"task-1\",\"state\":\"accepted\"}}",
            .expected_message = "task.accepted is not supported at device ingress",
        },
        .{
            .message_json = "{\"v\":1,\"msgtype\":\"tool.accepted\",\"id\":\"req-tool-accepted\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{\"call_id\":\"call-1\",\"state\":\"accepted\"}}",
            .expected_message = "tool.accepted is not supported at device ingress",
        },
        .{
            .message_json = "{\"v\":1,\"msgtype\":\"tool.result\",\"id\":\"req-tool-result\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{\"call_id\":\"call-1\",\"status\":\"completed\"}}",
            .expected_message = "tool.result is not supported at device ingress",
        },
        .{
            .message_json = "{\"v\":1,\"msgtype\":\"capability.list.result\",\"id\":\"req-cap-list-result\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{\"capabilities\":[]}}",
            .expected_message = "capability.list.result is not supported at device ingress",
        },
        .{
            .message_json = "{\"v\":1,\"msgtype\":\"capability.describe.result\",\"id\":\"req-cap-desc-result\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{\"name\":\"shell\",\"kind\":\"tool\",\"summary\":\"Run shell commands\",\"direct_callable\":true,\"requires_agent\":false}}",
            .expected_message = "capability.describe.result is not supported at device ingress",
        },
        .{
            .message_json = "{\"v\":1,\"msgtype\":\"error\",\"id\":\"req-error\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{\"code\":\"upstream\",\"message\":\"boom\",\"retryable\":false}}",
            .expected_message = "error is not supported at device ingress",
        },
    };

    for (cases) |case| {
        var fixture = try DeviceHostFixture.init(testing.allocator);
        defer fixture.deinit();

        try fixture.handleMessage(case.message_json);
        try fixture.assertLatestProtocolError("unsupported_inbound_message", case.expected_message);
    }
}

test "tool.progress emits explicit error reply" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.handleUnsupportedControlMessage("tool.progress", "req-tool-progress");
    try fixture.assertLatestProtocolError("unsupported_inbound_message", "tool.progress is not supported at device ingress");
}

test "tool.output emits explicit error reply" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    try fixture.handleUnsupportedControlMessage("tool.output", "req-tool-output");
    try fixture.assertLatestProtocolError("unsupported_inbound_message", "tool.output is not supported at device ingress");
}

test "unknown msgtype emits explicit error reply" {
    var fixture = try DeviceHostFixture.init(testing.allocator);
    defer fixture.deinit();

    // Regression: unknown inbound msgtypes must get protocol errors instead of bubbling as parse failures.
    try fixture.handleMessage(
        \\{"v":1,"msgtype":"totally.unknown","id":"req-unknown","agent_id":"agent-a","ts":2,"attempt":1,"content":{}}
    );
    try fixture.assertLatestProtocolError("unsupported_inbound_message", "totally.unknown is not supported at device ingress");
}

test "buildReplyMeta preserves inbound causation id" {
    var envelope = try a2d_protocol_mod.parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"capability.list","id":"req-1","agent_id":"agent-a","ts":2,"attempt":1,"reply_to":"upstream-1","causation_id":"cause-123","content":{"include_tools":true}}
    );
    defer envelope.deinit(testing.allocator);

    var meta = try buildReplyMeta(testing.allocator, "capability-list-result", &envelope, "@alice:example.com");
    defer meta.deinit(testing.allocator);

    try testing.expectEqualStrings("cause-123", meta.causation_id.?);
    try testing.expectEqualStrings("req-1", meta.reply_to.?);
}

test "buildErrorMeta preserves inbound causation id" {
    var envelope = try a2d_protocol_mod.parseEnvelope(testing.allocator,
        \\{"v":1,"msgtype":"task.cancel","id":"req-2","agent_id":"agent-a","ts":2,"attempt":1,"causation_id":"cause-456","content":{"task_id":"task-1"}}
    );
    defer envelope.deinit(testing.allocator);

    var meta = try buildErrorMeta(testing.allocator, &envelope, "@alice:example.com");
    defer meta.deinit(testing.allocator);

    try testing.expectEqualStrings("cause-456", meta.causation_id.?);
    try testing.expectEqualStrings("req-2", meta.reply_to.?);
}
