const builtin = @import("builtin");
const std = @import("std");
const std_compat = @import("compat");

const root_channel = @import("../channels/root.zig");
const config_types = if (builtin.is_test) test_config_types else @import("../config_types.zig");
const a2d_mod = if (builtin.is_test) test_a2d else @import("protocol/a2d.zig");
const api_unseal_mod = @import("matrix/api_unseal.zig");
const client_mod = @import("matrix/client.zig");
const daemon_mod = @import("matrix/daemon.zig");
const events_mod = @import("matrix/events.zig");
const approval_mod = @import("approval.zig");
const key_manager_mod = @import("crypto/key_manager.zig");
const store_mod = @import("matrix/store.zig");
const runtime_a2d_mod = @import("runtime/a2d_protocol.zig");
const runtime_host_mod = @import("runtime/device_host.zig");

const log = std.log.scoped(.unseal);

const test_config_types = struct {
    pub const UnsealConfig = @import("../config_types.zig").UnsealConfig;
};

const test_a2d = struct {
    pub const A2DMsgtype = enum {
        task_execute,
        tool_execute,
        context_request,
        context_assign,
        task_result,
        task_forward,
        task_progress,
        unknown,
    };

    pub const TaskExecuteContent = struct {
        task_id: ?[]u8,
        prompt: []u8,

        pub fn deinit(self: *TaskExecuteContent, allocator: std.mem.Allocator) void {
            if (self.task_id) |task_id| allocator.free(task_id);
            allocator.free(self.prompt);
        }
    };

    pub const ContextAssignContent = struct {
        agent_id: []u8,
        api_key: ?[]u8,
        base_url: ?[]u8,
        provider: []u8,
        model: []u8,
        soul: ?[]u8,
        expires_at_ms: i64,

        pub fn deinit(self: *ContextAssignContent, allocator: std.mem.Allocator) void {
            allocator.free(self.agent_id);
            if (self.api_key) |value| allocator.free(value);
            if (self.base_url) |value| allocator.free(value);
            allocator.free(self.provider);
            allocator.free(self.model);
            if (self.soul) |soul| allocator.free(soul);
        }
    };

    pub fn serializeContextRequest(allocator: std.mem.Allocator, reason: ?[]const u8) ![]u8 {
        if (reason) |value| {
            return std.fmt.allocPrint(
                allocator,
                "{{\"msgtype\":\"context.request\",\"content\":{{\"reason\":{f}}}}}",
                .{std.json.fmt(value, .{})},
            );
        }
        return allocator.dupe(u8, "{\"msgtype\":\"context.request\",\"content\":{}}");
    }

    pub fn parseMsgtype(content_json: []const u8) A2DMsgtype {
        const parsed = std.json.parseFromSlice(std.json.Value, std.heap.page_allocator, content_json, .{}) catch return .unknown;
        defer parsed.deinit();
        const obj = switch (parsed.value) {
            .object => |value| value,
            else => return .unknown,
        };
        const value = obj.get("msgtype") orelse return .unknown;
        const msgtype = switch (value) {
            .string => |string| string,
            else => return .unknown,
        };
        if (std.mem.eql(u8, msgtype, "task.execute")) return .task_execute;
        if (std.mem.eql(u8, msgtype, "tool.execute")) return .tool_execute;
        if (std.mem.eql(u8, msgtype, "context.request")) return .context_request;
        if (std.mem.eql(u8, msgtype, "context.assign")) return .context_assign;
        return .unknown;
    }

    pub fn extractInnerContent(allocator: std.mem.Allocator, content_json: []const u8) ![]u8 {
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content_json, .{});
        defer parsed.deinit();
        const obj = switch (parsed.value) {
            .object => |value| value,
            else => return allocator.dupe(u8, content_json),
        };
        if (obj.get("content")) |content| {
            return std.json.Stringify.valueAlloc(allocator, content, .{});
        }
        return allocator.dupe(u8, content_json);
    }

    pub fn parseTaskExecuteContent(allocator: std.mem.Allocator, json: []const u8) !TaskExecuteContent {
        const Repr = struct {
            taskId: ?[]const u8 = null,
            prompt: []const u8,
        };
        const parsed = try std.json.parseFromSlice(Repr, allocator, json, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        const prompt = try allocator.dupe(u8, parsed.value.prompt);
        errdefer allocator.free(prompt);
        const task_id: ?[]u8 = if (parsed.value.taskId) |tid|
            try allocator.dupe(u8, tid)
        else
            null;
        errdefer if (task_id) |value| allocator.free(value);
        return .{ .task_id = task_id, .prompt = prompt };
    }

    pub fn parseContextAssignContent(allocator: std.mem.Allocator, content_json: []const u8) !ContextAssignContent {
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content_json, .{});
        defer parsed.deinit();
        const obj = switch (parsed.value) {
            .object => |value| value,
            else => return error.ExpectedJsonObject,
        };

        const agent_obj = if (obj.get("agent")) |agent| switch (agent) {
            .object => |value| value,
            else => null,
        } else null;

        const getField = struct {
            fn get(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
                const value = map.get(key) orelse return null;
                return switch (value) {
                    .string => |string| string,
                    else => null,
                };
            }
        }.get;

        const agent_id_raw = if (agent_obj) |agent| getField(agent, "id") else getField(obj, "agentId");
        const agent_id = try allocator.dupe(u8, agent_id_raw orelse return error.MissingAgentId);
        errdefer allocator.free(agent_id);

        const api_key_raw = if (agent_obj) |agent| getField(agent, "apiKey") orelse getField(obj, "apiKey") else getField(obj, "apiKey");
        const base_url_raw = if (agent_obj) |agent| getField(agent, "baseUrl") orelse getField(obj, "baseUrl") else getField(obj, "baseUrl");
        const provider_raw = if (agent_obj) |agent| getField(agent, "provider") orelse getField(obj, "provider") else getField(obj, "provider");
        const model_raw = if (agent_obj) |agent| getField(agent, "model") orelse getField(obj, "model") else getField(obj, "model");

        const api_key: ?[]u8 = if (api_key_raw) |value| blk: {
            if (value.len == 0) break :blk null;
            break :blk try allocator.dupe(u8, value);
        } else null;
        errdefer if (api_key) |value| allocator.free(value);
        const base_url: ?[]u8 = if (base_url_raw) |value| blk: {
            if (value.len == 0) break :blk null;
            break :blk try allocator.dupe(u8, value);
        } else null;
        errdefer if (base_url) |value| allocator.free(value);
        const provider = try allocator.dupe(u8, provider_raw orelse return error.MissingProvider);
        errdefer allocator.free(provider);
        const model = try allocator.dupe(u8, model_raw orelse return error.MissingModel);
        errdefer allocator.free(model);
        const soul: ?[]u8 = if (obj.get("soul")) |value| switch (value) {
            .string => |string| try allocator.dupe(u8, string),
            else => null,
        } else null;
        errdefer if (soul) |value| allocator.free(value);
        const expires_at_ms: i64 = if (obj.get("expires_at")) |value| switch (value) {
            .integer => |integer| integer,
            .string => |string| std.fmt.parseInt(i64, string, 10) catch 0,
            else => 0,
        } else 0;

        return .{
            .agent_id = agent_id,
            .api_key = api_key,
            .base_url = base_url,
            .provider = provider,
            .model = model,
            .soul = soul,
            .expires_at_ms = expires_at_ms,
        };
    }
};

pub const UnsealChannel = struct {
    allocator: std.mem.Allocator,
    account_id: []const u8 = "default",
    homeserver: []const u8,
    device_id: []const u8,
    user_id: []const u8,
    credentials_path: ?[]const u8,
    approval_mode: []const u8,
    approval_timeout_s: u32,
    context_request_timeout_s: u32,
    poll_interval_ms: u32,

    running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    matrix_client: ?*client_mod.MatrixClient = null,
    store: ?*store_mod.MatrixStore = null,
    key_manager: ?*key_manager_mod.KeyManager = null,
    daemon: ?*daemon_mod.MatrixDaemon = null,
    approval_table: ?approval_mod.ApprovalTable = null,
    runtime_host: ?*runtime_host_mod.DeviceRuntimeHost = null,
    txn_counter: u64 = 0,
    access_token: ?[]u8 = null,
    effective_homeserver: ?[]u8 = null,

    pub fn initFromConfig(allocator: std.mem.Allocator, cfg: config_types.UnsealConfig) UnsealChannel {
        return .{
            .allocator = allocator,
            .account_id = cfg.account_id,
            .homeserver = cfg.homeserver,
            .device_id = cfg.device_id,
            .user_id = cfg.user_id,
            .credentials_path = cfg.credentials_path,
            .approval_mode = cfg.approval_mode,
            .approval_timeout_s = cfg.approval_timeout_s,
            .context_request_timeout_s = cfg.context_request_timeout_s,
            .poll_interval_ms = cfg.poll_interval_ms,
            .approval_table = approval_mod.ApprovalTable.init(allocator),
        };
    }

    pub fn deinit(self: *UnsealChannel) void {
        if (self.approval_table) |*table| {
            table.deinit();
            self.approval_table = null;
        }
        if (self.runtime_host) |host| {
            host.deinit();
            self.runtime_host = null;
        }
        // UnsealChannel only borrows Matrix runtime components. Their lifetime is
        // owned by MatrixRuntimeSession or the direct test harness that injected
        // them via setMatrixClient / field assignment.
        self.daemon = null;
        self.key_manager = null;
        self.store = null;
        self.matrix_client = null;
        if (self.access_token) |token| {
            self.allocator.free(token);
            self.access_token = null;
        }
        if (self.effective_homeserver) |homeserver| {
            self.allocator.free(homeserver);
            self.effective_homeserver = null;
        }
    }

    pub fn setMatrixClient(self: *UnsealChannel, client: *client_mod.MatrixClient) void {
        self.matrix_client = client;
    }

    pub fn eventHandler(self: *UnsealChannel) daemon_mod.EventHandler {
        return .{
            .ptr = self,
            .vtable = &.{
                .handleA2DEvent = handleA2DEvent,
                .handleD2DEvent = handleD2DEvent,
            },
        };
    }

    fn realHttpTransport(
        allocator: std.mem.Allocator,
        req: client_mod.HttpRequest,
    ) anyerror!client_mod.HttpResponse {
        var client = std.http.Client{ .allocator = allocator };
        defer client.deinit();

        const method: std.http.Method = if (std.mem.eql(u8, req.method, "GET"))
            .GET
        else if (std.mem.eql(u8, req.method, "PUT"))
            .PUT
        else if (std.mem.eql(u8, req.method, "POST"))
            .POST
        else
            return error.UnsupportedMethod;

        var extra_headers: std.ArrayListUnmanaged(std.http.Header) = .empty;
        defer extra_headers.deinit(allocator);
        if (req.headers) |headers| {
            for (headers) |header| {
                try extra_headers.append(allocator, .{ .name = header[0], .value = header[1] });
            }
        }

        var aw: std.Io.Writer.Allocating = .init(allocator);
        defer aw.deinit();

        const result = try client.fetch(.{
            .location = .{ .url = req.url },
            .method = method,
            .payload = req.body,
            .extra_headers = extra_headers.items,
            .response_writer = &aw.writer,
        });

        return .{
            .status = @intFromEnum(result.status),
            .body = try allocator.dupe(u8, aw.writer.buffer[0..aw.writer.end]),
        };
    }

    fn dbPath(allocator: std.mem.Allocator, credentials_path: []const u8) ![]u8 {
        const dir = std.fs.path.dirname(credentials_path) orelse ".";
        return std.fs.path.join(allocator, &.{ dir, "matrix.db" });
    }

    fn extractServerName(user_id: []const u8) []const u8 {
        const colon = std.mem.indexOfScalar(u8, user_id, ':') orelse return user_id;
        if (colon + 1 >= user_id.len) return user_id;
        return user_id[colon + 1 ..];
    }

    fn runtimeLeaseDir(self: *UnsealChannel) ![]u8 {
        if (self.credentials_path) |credentials_path| {
            const dir = std.fs.path.dirname(credentials_path) orelse ".";
            return std.fs.path.join(self.allocator, &.{ dir, "runtime-leases" });
        }

        const cwd = try std_compat.fs.cwd().realpathAlloc(self.allocator, ".");
        defer self.allocator.free(cwd);
        return std.fs.path.join(self.allocator, &.{ cwd, ".nullclaw-unseal-runtime-leases" });
    }

    fn workspaceDir(self: *UnsealChannel) ![]u8 {
        return std_compat.fs.cwd().realpathAlloc(self.allocator, ".");
    }

    fn ensureRuntimeHost(self: *UnsealChannel) !*runtime_host_mod.DeviceRuntimeHost {
        if (self.runtime_host) |host| return host;

        const matrix_client = self.matrix_client orelse return error.NotStarted;
        const lease_dir = try self.runtimeLeaseDir();
        defer self.allocator.free(lease_dir);
        const workspace_dir = try self.workspaceDir();
        defer self.allocator.free(workspace_dir);

        const host = try runtime_host_mod.DeviceRuntimeHost.init(
            self.allocator,
            matrix_client,
            self.key_manager,
            self.user_id,
            lease_dir,
            workspace_dir,
        );
        self.runtime_host = host;
        return host;
    }

    pub fn sendContextRequest(self: *UnsealChannel, target_user_id: []const u8, reason: ?[]const u8) !void {
        return self.sendContextRequestTargeted(target_user_id, null, reason);
    }

    pub fn sendContextRequestTargeted(
        self: *UnsealChannel,
        target_user_id: []const u8,
        target_device_id: ?[]const u8,
        reason: ?[]const u8,
    ) !void {
        const known_lease_id = try self.loadKnownLeaseIdForTarget(target_user_id, target_device_id);
        defer if (known_lease_id) |value| self.allocator.free(value);

        self.txn_counter += 1;
        const txn_id = try std.fmt.allocPrint(self.allocator, "ctx-req-{d}-{d}", .{
            std_compat.time.nanoTimestamp(),
            self.txn_counter,
        });
        defer self.allocator.free(txn_id);

        const content_json = try runtime_a2d_mod.serializeContextRequest(self.allocator, .{
            .meta = .{
                .id = txn_id,
                .agent_id = target_user_id,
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
            log.info("unseal: sending encrypted context.request to {s}{s}", .{
                target_user_id,
                if (target_device_id) |value| value else "/*",
            });
            try key_manager.sendEncryptedToUserDevices(
                self.allocator,
                self.user_id,
                target_user_id,
                target_device_id,
                events_mod.EVENT_A2D,
                content_json,
                txn_id,
            );
            return;
        }

        const mc = self.matrix_client orelse return error.NotStarted;
        const messages_json = try buildTargetedMessagesJson(self.allocator, target_user_id, target_device_id, content_json);
        defer self.allocator.free(messages_json);
        try mc.sendToDevice(events_mod.EVENT_A2D, txn_id, messages_json);
    }

    fn loadKnownLeaseIdForTarget(
        self: *UnsealChannel,
        target_user_id: []const u8,
        target_device_id: ?[]const u8,
    ) !?[]u8 {
        const device_id = target_device_id orelse return null;
        const runtime_host = try self.ensureRuntimeHost();
        const now_ms = std_compat.time.milliTimestamp();
        var active_lease = try runtime_host.lease_store.loadActiveForSender(
            self.allocator,
            target_user_id,
            device_id,
            now_ms,
        );
        defer if (active_lease) |*value| value.deinit(self.allocator);

        if (active_lease) |lease| {
            if (lease.lease_id.len == 0) return null;
            return try self.allocator.dupe(u8, lease.lease_id);
        }
        return null;
    }

    pub fn requestContextFromSelectedAgent(
        self: *UnsealChannel,
        api: *api_unseal_mod.UnsealApiClient,
        selector: []const u8,
        reason: ?[]const u8,
    ) !void {
        if (api_unseal_mod.looksLikeMatrixUserId(selector)) {
            try self.sendContextRequest(selector, reason);
            return;
        }

        const agents_json = try api.listAgents();
        defer api.allocator.free(agents_json);

        const target_user_id = try api_unseal_mod.selectAgentUserId(api.allocator, agents_json, selector);
        defer api.allocator.free(target_user_id);

        try self.sendContextRequest(target_user_id, reason);
    }

    pub fn sendContextRequestToSender(
        self: *UnsealChannel,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        reason: ?[]const u8,
    ) !void {
        try self.sendContextRequestTargeted(sender_user_id, sender_device_id, reason);
    }

    fn handleD2DContent(self: *UnsealChannel, allocator: std.mem.Allocator, content_json: []const u8) void {
        const table = if (self.approval_table) |*t| t else return;
        _ = table.handleAuthResponse(allocator, content_json) catch |err| {
            log.warn("unseal: failed to handle D2D auth response: {}", .{err});
        };
    }

    fn checkApproval(
        self: *UnsealChannel,
        allocator: std.mem.Allocator,
        sender: []const u8,
        sender_device: []const u8,
        prompt: []const u8,
    ) bool {
        if (self.approval_table == null) return true;
        if (!std.mem.eql(u8, self.approval_mode, "first_task")) return true;

        const table = if (self.approval_table) |*t| t else return true;
        const sender_key = approval_mod.buildSenderDeviceKey(allocator, sender, sender_device) catch |err| {
            log.warn("unseal: failed to build approval key for {s}/{s}: {}", .{ sender, sender_device, err });
            return false;
        };
        defer allocator.free(sender_key);

        const needs = table.needsApproval(sender_key) catch |err| {
            log.warn("unseal: approval lookup failed for {s}/{s}: {}", .{ sender, sender_device, err });
            return false;
        };
        if (!needs) return true;

        const request_id = approval_mod.generateRequestId(allocator) catch |err| {
            log.warn("unseal: failed to generate approval request_id: {}", .{err});
            return false;
        };
        defer allocator.free(request_id);

        const preview_len = @min(prompt.len, 200);
        const preview: ?[]const u8 = if (preview_len > 0) prompt[0..preview_len] else null;

        const req_json = approval_mod.buildAuthRequestJson(
            allocator,
            request_id,
            sender_key,
            preview,
            self.approval_timeout_s * 1000,
        ) catch |err| {
            log.warn("unseal: failed to build approval request for {s}/{s}: {}", .{ sender, sender_device, err });
            return false;
        };
        defer allocator.free(req_json);

        const messages_json = buildTargetedMessagesJson(allocator, self.user_id, null, req_json) catch |err| {
            log.warn("unseal: failed to build D2D approval fanout for {s}: {}", .{ sender, err });
            return false;
        };
        defer allocator.free(messages_json);

        self.txn_counter += 1;
        const txn_id = std.fmt.allocPrint(allocator, "d2d-{d}-{d}", .{
            std_compat.time.nanoTimestamp(),
            self.txn_counter,
        }) catch |err| {
            log.warn("unseal: failed to allocate approval txn id: {}", .{err});
            return false;
        };
        defer allocator.free(txn_id);

        const mc = self.matrix_client orelse {
            table.clearPendingRequest(sender_key);
            return false;
        };
        table.recordPendingRequest(sender_key, request_id) catch |err| {
            log.warn("unseal: failed to record pending approval for {s}/{s}: {}", .{ sender, sender_device, err });
            table.clearPendingRequest(sender_key);
            return false;
        };

        mc.sendToDevice(events_mod.EVENT_D2D, txn_id, messages_json) catch |err| {
            log.warn("unseal: failed to send D2D auth request to {s}: {}", .{ self.user_id, err });
            table.clearPendingRequest(sender_key);
            return false;
        };

        // First-task approval is asynchronous. Send the D2D request and let the
        // sender retry after an auth response arrives instead of blocking the
        // Matrix sync path inside handleA2DEvent().
        return false;
    }
};

fn buildTargetedMessagesJson(
    allocator: std.mem.Allocator,
    target_user_id: []const u8,
    target_device_id: ?[]const u8,
    content_json: []const u8,
) ![]u8 {
    if (target_device_id) |device_id| {
        return std.fmt.allocPrint(
            allocator,
            "{{{f}:{{{f}:{s}}}}}",
            .{
                std.json.fmt(target_user_id, .{}),
                std.json.fmt(device_id, .{}),
                content_json,
            },
        );
    }

    return std.fmt.allocPrint(
        allocator,
        "{{{f}:{{\"*\":{s}}}}}",
        .{
            std.json.fmt(target_user_id, .{}),
            content_json,
        },
    );
}

fn handleA2DEvent(
    ptr: *anyopaque,
    allocator: std.mem.Allocator,
    sender: []const u8,
    sender_device: []const u8,
    content_json: []const u8,
) !void {
    const self: *UnsealChannel = @ptrCast(@alignCast(ptr));
    _ = allocator;
    const runtime_host = try self.ensureRuntimeHost();
    const now_ms = std_compat.time.milliTimestamp();

    if (runtime_a2d_mod.parseMsgtype(self.allocator, content_json) catch null) |msgtype| switch (msgtype) {
        .task_execute => blk: {
            var active_lease = try runtime_host.lease_store.loadActiveForSender(
                self.allocator,
                sender,
                sender_device,
                now_ms,
            );
            defer if (active_lease) |*lease| lease.deinit(self.allocator);
            if (active_lease == null) {
                runtime_host.handleVerifiedA2D(sender, sender_device, content_json, now_ms) catch |err| {
                    log.warn("unseal: failed to request runtime context from {s}/{s}: {}", .{ sender, sender_device, err });
                };
                return;
            }

            const maybe_inner: ?[]u8 = blk_inner: {
                const inner = a2d_mod.extractInnerContent(self.allocator, content_json) catch |err| {
                    log.warn("unseal: failed to extract task.execute inner content from {s}: {}", .{ sender, err });
                    break :blk_inner null;
                };
                break :blk_inner inner;
            };
            if (maybe_inner) |inner| {
                defer self.allocator.free(inner);
                var task_content = a2d_mod.parseTaskExecuteContent(self.allocator, inner) catch |err| {
                    log.warn("unseal: failed to parse task.execute from {s}: {}", .{ sender, err });
                    break :blk;
                };
                defer task_content.deinit(self.allocator);
                if (!self.checkApproval(self.allocator, sender, sender_device, task_content.prompt)) return;
            }
        },
        else => {},
    };

    runtime_host.handleVerifiedA2D(sender, sender_device, content_json, now_ms) catch |err| {
        log.warn("unseal: failed to handle verified a2d from {s}/{s}: {}", .{ sender, sender_device, err });
    };
}

fn handleD2DEvent(
    ptr: *anyopaque,
    allocator: std.mem.Allocator,
    sender: []const u8,
    content_json: []const u8,
) !void {
    const self: *UnsealChannel = @ptrCast(@alignCast(ptr));
    _ = sender;
    self.handleD2DContent(allocator, content_json);
}

const CaptureState = struct {
    allocator: std.mem.Allocator,
    method: ?[]u8 = null,
    url: ?[]u8 = null,
    body: ?[]u8 = null,
    methods: std.ArrayListUnmanaged([]u8) = .empty,
    urls: std.ArrayListUnmanaged([]u8) = .empty,
    bodies: std.ArrayListUnmanaged(?[]u8) = .empty,
    agent_working_memory_body: []const u8 = "{\"workingMemory\":null}",
    room_working_memory_body: []const u8 = "{\"workingMemory\":null}",
    available_skills_body: []const u8 = "{\"skills\":[]}",
    fail_d2d_send: bool = false,

    fn deinit(self: *CaptureState) void {
        if (self.method) |value| self.allocator.free(value);
        if (self.url) |value| self.allocator.free(value);
        if (self.body) |value| self.allocator.free(value);
        for (self.methods.items) |value| self.allocator.free(value);
        self.methods.deinit(self.allocator);
        for (self.urls.items) |value| self.allocator.free(value);
        self.urls.deinit(self.allocator);
        for (self.bodies.items) |maybe_value| if (maybe_value) |value| self.allocator.free(value);
        self.bodies.deinit(self.allocator);
    }

    fn sawRequest(self: *const CaptureState, method: []const u8, url_substring: []const u8) bool {
        for (self.methods.items, self.urls.items) |recorded_method, recorded_url| {
            if (std.mem.eql(u8, recorded_method, method) and std.mem.indexOf(u8, recorded_url, url_substring) != null) return true;
        }
        return false;
    }

    fn sawRequestBodySubstring(self: *const CaptureState, url_substring: []const u8, needle: []const u8) bool {
        for (self.urls.items, self.bodies.items) |recorded_url, recorded_body| {
            if (std.mem.indexOf(u8, recorded_url, url_substring) == null) continue;
            const body = recorded_body orelse continue;
            if (std.mem.indexOf(u8, body, needle) != null) return true;
        }
        return false;
    }
};

var capture_state: ?*CaptureState = null;

fn expectLatestA2DProtocolError(
    state: *const CaptureState,
    expected_code: []const u8,
    expected_message_fragment: []const u8,
) !void {
    try std.testing.expectEqualStrings("PUT", state.method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.url.?, "/sendToDevice/io.unseal.a2d/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "\"msgtype\":\"error\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, expected_code) != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, expected_message_fragment) != null);
}

fn lookupTransport(allocator: std.mem.Allocator, req: client_mod.HttpRequest) !client_mod.HttpResponse {
    const state = capture_state orelse return error.MissingCaptureState;

    if (state.method) |value| state.allocator.free(value);
    if (state.url) |value| state.allocator.free(value);
    if (state.body) |value| state.allocator.free(value);

    state.method = try state.allocator.dupe(u8, req.method);
    state.url = try state.allocator.dupe(u8, req.url);
    state.body = if (req.body) |body| try state.allocator.dupe(u8, body) else null;
    try state.methods.append(state.allocator, try state.allocator.dupe(u8, req.method));
    try state.urls.append(state.allocator, try state.allocator.dupe(u8, req.url));
    try state.bodies.append(state.allocator, if (req.body) |body| try state.allocator.dupe(u8, body) else null);

    if (state.fail_d2d_send and std.mem.indexOf(u8, req.url, "/sendToDevice/io.unseal.d2d/") != null) {
        return .{ .status = 500, .body = try allocator.dupe(u8, "{}") };
    }
    if (std.mem.indexOf(u8, req.url, "/chatbot/v1/agents") != null) {
        if (std.mem.indexOf(u8, req.url, "/working-memory") != null) {
            return .{ .status = 200, .body = try allocator.dupe(u8, state.agent_working_memory_body) };
        }
        if (std.mem.indexOf(u8, req.url, "/available-skills") != null) {
            return .{ .status = 200, .body = try allocator.dupe(u8, state.available_skills_body) };
        }
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\[{"id":1,"bot_name":"noise","localpart":"noise","server_name":"hs.example","display_name":"Noise"},
                \\ {"id":2,"bot_name":"cloud-bot","localpart":"cloud-bot","server_name":"hs.example","display_name":"Cloud Agent"}]
            ),
        };
    }
    if (std.mem.indexOf(u8, req.url, "/chatbot/v1/rooms/") != null and
        std.mem.indexOf(u8, req.url, "/working-memory") != null)
    {
        return .{ .status = 200, .body = try allocator.dupe(u8, state.room_working_memory_body) };
    }

    return .{ .status = 200, .body = try allocator.dupe(u8, "{}") };
}

fn makeCredentialsPath(allocator: std.mem.Allocator, tmp: *std.testing.TmpDir) ![]u8 {
    const dir = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(dir);
    return std.fs.path.join(allocator, &.{ dir, "credentials.json" });
}

fn initTestChannel(credentials_path: []const u8, approval_mode: []const u8) UnsealChannel {
    return UnsealChannel.initFromConfig(std.testing.allocator, .{
        .account_id = "default",
        .homeserver = "https://hs.example",
        .device_id = "LOCALDEV",
        .user_id = "@local:hs.example",
        .credentials_path = credentials_path,
        .approval_mode = approval_mode,
        .approval_timeout_s = 300,
        .context_request_timeout_s = 60,
        .poll_interval_ms = 1000,
    });
}

test "sendContextRequest targets selected agent user_id only" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var api = api_unseal_mod.UnsealApiClient.init(std.testing.allocator, &client);
    var ch = UnsealChannel.initFromConfig(std.testing.allocator, .{
        .account_id = "default",
        .homeserver = "https://hs.example",
        .device_id = "LOCALDEV",
        .user_id = "@local:hs.example",
        .credentials_path = null,
        .approval_mode = "first_task",
        .approval_timeout_s = 300,
        .context_request_timeout_s = 60,
        .poll_interval_ms = 1000,
    });
    defer ch.deinit();
    ch.setMatrixClient(&client);

    try ch.requestContextFromSelectedAgent(&api, "Cloud Agent", "initial");
    try std.testing.expectEqualStrings("PUT", state.method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "@cloud-bot:hs.example") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "@local:hs.example") == null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "\"*\"") != null);
}

test "requestContextFromSelectedAgent bypasses agent listing for explicit matrix user id" {
    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var api = api_unseal_mod.UnsealApiClient.init(std.testing.allocator, &client);
    var ch = UnsealChannel.initFromConfig(std.testing.allocator, .{
        .account_id = "default",
        .homeserver = "https://hs.example",
        .device_id = "LOCALDEV",
        .user_id = "@local:hs.example",
        .credentials_path = null,
        .approval_mode = "first_task",
        .approval_timeout_s = 300,
        .context_request_timeout_s = 60,
        .poll_interval_ms = 1000,
    });
    defer ch.deinit();
    ch.setMatrixClient(&client);

    try ch.requestContextFromSelectedAgent(&api, "@kimi:keepsecret.io", "initial");

    try std.testing.expectEqualStrings("PUT", state.method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.url.?, "/sendToDevice/io.unseal.a2d/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "@kimi:keepsecret.io") != null);
    try std.testing.expect(!state.sawRequest("GET", "/chatbot/v1/agents"));
}

test "sendContextRequestTargeted includes active known_lease_id for explicit target device" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "off");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    // Regression: targeted context.request must surface the device's current lease id
    // so cloud can decide whether it needs to rotate context.
    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@agent:hs",
        "AGENTDEV",
        "{\"v\":1,\"msgtype\":\"context.assign\",\"id\":\"assign-lease-known\",\"agent_id\":\"@agent:hs\",\"lease_id\":\"lease-current\",\"ts\":1,\"attempt\":1,\"content\":{\"agent\":{\"id\":\"@agent:hs\",\"apiKey\":\"k\",\"provider\":\"openai\",\"model\":\"gpt-test\",\"baseUrl\":\"https://api.example.com\"},\"soul\":\"sys\",\"expires_at\":4102444800000}}",
    );

    try ch.sendContextRequestTargeted("@agent:hs", "AGENTDEV", "refresh");

    try std.testing.expectEqualStrings("PUT", state.method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.url.?, "/sendToDevice/io.unseal.a2d/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "\"msgtype\":\"context.request\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "\"known_lease_id\":\"lease-current\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "\"AGENTDEV\"") != null);
}

test "eventHandler context.assign stores runtime lease and hydrates agent memory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{
        .allocator = std.testing.allocator,
        .agent_working_memory_body = "{\"workingMemory\":\"remember cloud\"}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "off");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@agent:hs",
        "AGENTDEV",
        "{\"msgtype\":\"context.assign\",\"content\":{\"agent\":{\"id\":\"@agent:hs\",\"apiKey\":\"k\",\"provider\":\"openai\",\"model\":\"gpt-test\",\"baseUrl\":\"https://api.example.com\"},\"soul\":\"sys\",\"expires_at\":4102444800000}}",
    );

    try std.testing.expect(ch.runtime_host != null);
    var lease = try ch.runtime_host.?.lease_store.loadActiveForSender(
        std.testing.allocator,
        "@agent:hs",
        "AGENTDEV",
        std_compat.time.milliTimestamp(),
    );
    defer if (lease) |*value| value.deinit(std.testing.allocator);

    try std.testing.expect(lease != null);
    try std.testing.expectEqualStrings("@agent:hs", lease.?.agent_id);
    try std.testing.expectEqualStrings("openai", lease.?.provider);
    try std.testing.expectEqualStrings("gpt-test", lease.?.model);
    try std.testing.expectEqualStrings("k", lease.?.api_key);
    try std.testing.expectEqual(@as(i64, 4102444800000), lease.?.expires_at_ms);
    try std.testing.expectEqualStrings("remember cloud", ch.runtime_host.?.agent_memory_cache.get("@agent:hs").?);
    try std.testing.expect(state.sawRequest("GET", "/chatbot/v1/agents/%40agent%3Ahs/working-memory"));
}

test "eventHandler rejects context.assign without usable api key" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "off");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@agent:hs",
        "AGENTDEV",
        "{\"msgtype\":\"context.assign\",\"content\":{\"agent\":{\"id\":\"@agent:hs\",\"apiKey\":\"\",\"provider\":\"openai\",\"model\":\"gpt-test\",\"baseUrl\":\"https://api.example.com\"},\"soul\":\"sys\",\"expires_at\":4102444800000}}",
    );
    var first = try ch.runtime_host.?.lease_store.loadActiveForSender(
        std.testing.allocator,
        "@agent:hs",
        "AGENTDEV",
        std_compat.time.milliTimestamp(),
    );
    defer if (first) |*value| value.deinit(std.testing.allocator);
    try std.testing.expect(first == null);

    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@agent:hs",
        "AGENTDEV",
        "{\"msgtype\":\"context.assign\",\"content\":{\"agent\":{\"id\":\"@agent:hs\",\"provider\":\"openai\",\"model\":\"gpt-test\",\"baseUrl\":\"https://api.example.com\"},\"soul\":\"sys\",\"expires_at\":4102444800000}}",
    );
    var second = try ch.runtime_host.?.lease_store.loadActiveForSender(
        std.testing.allocator,
        "@agent:hs",
        "AGENTDEV",
        std_compat.time.milliTimestamp(),
    );
    defer if (second) |*value| value.deinit(std.testing.allocator);
    try std.testing.expect(second == null);
}

test "eventHandler task.execute requests sender context when runtime lease is missing" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "off");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "ALICEDEV",
        "{\"msgtype\":\"task.execute\",\"content\":{\"prompt\":\"hello daemon\"}}",
    );

    try std.testing.expectEqualStrings("PUT", state.method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.url.?, "/sendToDevice/io.unseal.a2d/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "@alice:hs") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "\"ALICEDEV\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "\"msgtype\":\"context.request\"") != null);
}

test "eventHandler task.progress emits explicit protocol error instead of silent ignore" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "off");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    // Regression: inbound task.progress must reach the runtime and elicit a protocol error reply.
    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "ALICEDEV",
        "{\"v\":1,\"msgtype\":\"task.progress\",\"id\":\"req-task-progress\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{\"task_id\":\"task-1\",\"state\":\"running\",\"percent\":25}}",
    );

    try expectLatestA2DProtocolError(&state, "\"code\":\"unsupported_inbound_message\"", "task.progress is not supported at device ingress");
}

test "eventHandler context.request emits explicit protocol error instead of silent ignore" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "off");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    // Regression: inbound context.request must no longer be dropped at the channel boundary.
    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "ALICEDEV",
        "{\"v\":1,\"msgtype\":\"context.request\",\"id\":\"req-context-request\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{\"reason\":\"refresh\"}}",
    );

    try expectLatestA2DProtocolError(&state, "\"code\":\"unsupported_inbound_message\"", "context.request is not supported at device ingress");
}

test "eventHandler task.cancel forwards to runtime and emits terminal reply instead of channel swallow" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "off");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    // Regression: task.cancel used to be classified as unknown by the channel shim and dropped.
    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "ALICEDEV",
        "{\"v\":1,\"msgtype\":\"task.cancel\",\"id\":\"req-task-cancel\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{\"task_id\":\"task-1\"}}",
    );

    try std.testing.expectEqualStrings("PUT", state.method.?);
    try std.testing.expect(std.mem.indexOf(u8, state.url.?, "/sendToDevice/io.unseal.a2d/") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "\"msgtype\":\"task.result\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, state.body.?, "\"error_code\":\"task_cancel_not_supported\"") != null);
}

test "eventHandler malformed task.execute emits invalid_payload instead of silent drop" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "off");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "ALICEDEV",
        "{\"v\":1,\"msgtype\":\"context.assign\",\"id\":\"assign-1\",\"agent_id\":\"agent-a\",\"lease_id\":\"lease-current\",\"ts\":1,\"attempt\":1,\"content\":{\"agent\":{\"id\":\"agent-a\",\"apiKey\":\"sk-test\",\"baseUrl\":\"https://api.example.com\",\"provider\":\"openai\",\"model\":\"gpt-4.1\"},\"soul\":\"Be helpful.\",\"expires_at\":4102444800000}}",
    );

    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "ALICEDEV",
        "{\"v\":1,\"msgtype\":\"task.execute\",\"id\":\"req-bad\",\"agent_id\":\"agent-a\",\"lease_id\":\"lease-current\",\"ts\":2,\"attempt\":1,\"content\":{\"taskId\":\"task-1\"}}",
    );

    try expectLatestA2DProtocolError(&state, "\"code\":\"invalid_payload\"", "task.execute payload is invalid");
}

test "eventHandler unknown msgtype emits explicit protocol error instead of silent ignore" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{ .allocator = std.testing.allocator };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "off");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    // Regression: unknown inbound msgtypes must return a protocol error instead of vanishing.
    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "ALICEDEV",
        "{\"v\":1,\"msgtype\":\"totally.unknown\",\"id\":\"req-unknown\",\"agent_id\":\"agent-a\",\"ts\":2,\"attempt\":1,\"content\":{}}",
    );

    try expectLatestA2DProtocolError(&state, "\"code\":\"unsupported_inbound_message\"", "totally.unknown is not supported at device ingress");
}

test "eventHandler task.execute runs through runtime host when lease is active" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{
        .allocator = std.testing.allocator,
        .agent_working_memory_body = "{\"workingMemory\":\"remember cloud\"}",
        .room_working_memory_body = "{\"workingMemory\":\"room context\"}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "off");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@agent:hs",
        "AGENTDEV",
        "{\"msgtype\":\"context.assign\",\"content\":{\"agent\":{\"id\":\"@agent:hs\",\"apiKey\":\"k\",\"provider\":\"openai\",\"model\":\"gpt-test\",\"baseUrl\":\"https://api.example.com\"},\"soul\":\"sys\",\"expires_at\":4102444800000}}",
    );

    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@agent:hs",
        "AGENTDEV",
        "{\"msgtype\":\"task.execute\",\"content\":{\"taskId\":\"task-1\",\"prompt\":\"hello daemon\",\"d2d_payload\":{\"room_id\":\"!room:hs\",\"event_type\":\"m.room.message\",\"content\":{\"body\":\"persist me\"}}}}",
    );

    try std.testing.expect(ch.runtime_host != null);
    try std.testing.expectEqual(@as(usize, 1), ch.runtime_host.?.executor.runtime_manager.runtimes.count());
    try std.testing.expectEqualStrings("room context", ch.runtime_host.?.room_memory_cache.get("!room:hs").?);
}

test "eventHandler task.execute sends async approval request and leaves sender pending" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{
        .allocator = std.testing.allocator,
        .agent_working_memory_body = "{\"workingMemory\":\"remember cloud\"}",
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "first_task");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "ALICEDEV",
        "{\"msgtype\":\"context.assign\",\"content\":{\"agent\":{\"id\":\"@alice:hs\",\"apiKey\":\"k\",\"provider\":\"openai\",\"model\":\"gpt-test\",\"baseUrl\":\"https://api.example.com\"},\"soul\":\"sys\",\"expires_at\":4102444800000}}",
    );
    const warmed_runtime_count = ch.runtime_host.?.executor.runtime_manager.runtimes.count();
    try std.testing.expectEqual(@as(usize, 1), warmed_runtime_count);

    // Regression: first_task approval must send a D2D auth request and return
    // immediately instead of blocking the sync loop waiting for a response.
    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "ALICEDEV",
        "{\"msgtype\":\"task.execute\",\"content\":{\"prompt\":\"hello daemon\"}}",
    );

    const sender_key = try approval_mod.buildSenderDeviceKey(std.testing.allocator, "@alice:hs", "ALICEDEV");
    defer std.testing.allocator.free(sender_key);
    try std.testing.expectEqual(@as(usize, 1), ch.approval_table.?.pendingCount());
    try std.testing.expect(ch.approval_table.?.decisionFor(sender_key) == .pending);
    try std.testing.expectEqual(warmed_runtime_count, ch.runtime_host.?.executor.runtime_manager.runtimes.count());
    try std.testing.expect(state.sawRequest("PUT", "/sendToDevice/io.unseal.d2d/"));
}

test "eventHandler task.execute rolls back pending approval on send failure" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const credentials_path = try makeCredentialsPath(std.testing.allocator, &tmp);
    defer std.testing.allocator.free(credentials_path);

    var state = CaptureState{
        .allocator = std.testing.allocator,
        .agent_working_memory_body = "{\"workingMemory\":\"remember cloud\"}",
        .fail_d2d_send = true,
    };
    defer state.deinit();
    capture_state = &state;
    defer capture_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example",
        "tok",
        "LOCALDEV",
        lookupTransport,
    );
    defer client.deinit();

    var ch = initTestChannel(credentials_path, "first_task");
    defer ch.deinit();
    ch.setMatrixClient(&client);

    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "ALICEDEV",
        "{\"msgtype\":\"context.assign\",\"content\":{\"agent\":{\"id\":\"@alice:hs\",\"apiKey\":\"k\",\"provider\":\"openai\",\"model\":\"gpt-test\",\"baseUrl\":\"https://api.example.com\"},\"soul\":\"sys\",\"expires_at\":4102444800000}}",
    );
    const warmed_runtime_count = ch.runtime_host.?.executor.runtime_manager.runtimes.count();
    try std.testing.expectEqual(@as(usize, 1), warmed_runtime_count);

    try ch.eventHandler().handleA2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "ALICEDEV",
        "{\"msgtype\":\"task.execute\",\"content\":{\"prompt\":\"hello daemon\"}}",
    );

    const sender_key = try approval_mod.buildSenderDeviceKey(std.testing.allocator, "@alice:hs", "ALICEDEV");
    defer std.testing.allocator.free(sender_key);
    try std.testing.expectEqual(@as(usize, 0), ch.approval_table.?.pendingCount());
    try std.testing.expect(ch.approval_table.?.decisionFor(sender_key) == .pending);
    try std.testing.expectEqual(warmed_runtime_count, ch.runtime_host.?.executor.runtime_manager.runtimes.count());
    try std.testing.expect(state.sawRequest("PUT", "/sendToDevice/io.unseal.d2d/"));
}

test "eventHandler routes D2D auth response into approval table" {
    var ch = UnsealChannel.initFromConfig(std.testing.allocator, .{
        .account_id = "default",
        .homeserver = "https://hs",
        .device_id = "MYDEV",
        .user_id = "@me:hs",
        .credentials_path = null,
        .approval_mode = "first_task",
        .approval_timeout_s = 300,
        .context_request_timeout_s = 60,
        .poll_interval_ms = 1000,
    });
    defer ch.deinit();

    const sender_key = try approval_mod.buildSenderDeviceKey(std.testing.allocator, "@alice:hs", "ALICEDEV");
    defer std.testing.allocator.free(sender_key);
    _ = try ch.approval_table.?.needsApproval(sender_key);
    try ch.approval_table.?.recordPendingRequest(sender_key, "req-123");

    try ch.eventHandler().handleD2DEvent(
        std.testing.allocator,
        "@alice:hs",
        "{\"request_id\":\"req-123\",\"approved\":true,\"responded_at\":1712345680}",
    );

    try std.testing.expectEqual(@as(usize, 0), ch.approval_table.?.pendingCount());
    try std.testing.expect(!try ch.approval_table.?.needsApproval(sender_key));
}
