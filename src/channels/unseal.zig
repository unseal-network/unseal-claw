//! Unseal channel — Matrix to-device transport with Olm E2E encryption.
//!
//! Phase 2: credentials loading, MatrixClient init, Olm account, SessionCache,
//!          syncAndDispatch loop, vtableSend, Olm decrypt path.
//! Phase 3: D2D first_task approval (unseal_approval.zig)
//! Phase 4: ProviderConfigQueue / context.assign
//! Phase 5: MAS setup flow

const std = @import("std");
const root = @import("root.zig");
const config_types = @import("../config_types.zig");
const matrix_client_mod = @import("../matrix/client.zig");
const events_mod = @import("../matrix/events.zig");
const olm_mod = @import("../crypto/olm.zig");
const sessions_mod = @import("../crypto/sessions.zig");
const approval_mod = @import("unseal_approval.zig");
const provider_queue_mod = @import("unseal_provider_queue.zig");
const unseal_setup = @import("../unseal/setup.zig");
const a2d_mod = @import("../unseal/protocol/a2d.zig");
const ConversationContext = @import("../agent/prompt.zig").ConversationContext;

const log = std.log.scoped(.unseal);

// ---------------------------------------------------------------------------
// Credentials — loaded from credentials_path at vtableStart
// ---------------------------------------------------------------------------

pub const Credentials = struct {
    homeserver: []u8,
    access_token: []u8,
    device_id: []u8,
    user_id: []u8,
    /// Long-lived MAS device session token used to exchange for fresh access_tokens.
    /// Optional — not present in older credentials files.
    device_session_token: ?[]u8 = null,

    pub fn deinit(self: *Credentials, allocator: std.mem.Allocator) void {
        allocator.free(self.homeserver);
        allocator.free(self.access_token);
        allocator.free(self.device_id);
        allocator.free(self.user_id);
        if (self.device_session_token) |dst| allocator.free(dst);
    }
};

/// Parse credentials JSON: { homeserver, access_token, device_id, user_id, ... }
pub fn loadCredentials(allocator: std.mem.Allocator, path: []const u8) !Credentials {
    const json = try std.fs.cwd().readFileAlloc(allocator, path, 64 * 1024);
    defer allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = parsed.value.object;
    const hs = (obj.get("homeserver") orelse return error.MissingHomeserver).string;
    const at = (obj.get("access_token") orelse return error.MissingAccessToken).string;
    const did = (obj.get("device_id") orelse return error.MissingDeviceId).string;
    const uid = (obj.get("user_id") orelse return error.MissingUserId).string;

    return Credentials{
        .homeserver = try allocator.dupe(u8, hs),
        .access_token = try allocator.dupe(u8, at),
        .device_id = try allocator.dupe(u8, did),
        .user_id = try allocator.dupe(u8, uid),
        .device_session_token = if (obj.get("device_session_token")) |dst|
            try allocator.dupe(u8, dst.string)
        else
            null,
    };
}

// ---------------------------------------------------------------------------
// Real HTTP transport (stdlib net.http)
// ---------------------------------------------------------------------------

fn realHttpTransport(
    allocator: std.mem.Allocator,
    req: matrix_client_mod.HttpRequest,
) anyerror!matrix_client_mod.HttpResponse {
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

    // Convert [2][]const u8 headers to std.http.Header slice.
    var extra_headers: std.ArrayListUnmanaged(std.http.Header) = .empty;
    defer extra_headers.deinit(allocator);
    if (req.headers) |hdrs| {
        for (hdrs) |h| {
            try extra_headers.append(allocator, .{ .name = h[0], .value = h[1] });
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

    const status: u16 = @intFromEnum(result.status);
    const body = try allocator.dupe(u8, aw.writer.buffer[0..aw.writer.end]);

    return matrix_client_mod.HttpResponse{
        .status = status,
        .body = body,
    };
}

// ---------------------------------------------------------------------------
// UnsealChannel
// ---------------------------------------------------------------------------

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

    /// Running flag — set true by start(), false by stop().
    running: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    /// Runtime fields — initialised in vtableStart, freed in vtableStop.
    matrix_client: ?*matrix_client_mod.MatrixClient = null,
    olm_account: ?olm_mod.OlmAccount = null,
    session_cache: ?sessions_mod.SessionCache = null,
    /// Loaded access token (owned, may differ from config if credentials_path used).
    access_token: ?[]u8 = null,

    /// Counter for generating unique transaction IDs.
    txn_counter: u64 = 0,

    /// Discovered/stored homeserver URL from credentials file (may differ from
    /// cfg.homeserver when the server uses a well-known redirect, e.g.
    /// unseal.network → api.unseal.network).  Owned by this struct; freed in
    /// vtableStop.  When set, used instead of self.homeserver for MatrixClient.
    effective_homeserver: ?[]u8 = null,

    /// Approval table for first_task D2D approval mode.
    /// Initialised in vtableStart, freed in vtableStop.
    approval_table: ?approval_mod.ApprovalTable = null,

    /// Dynamic provider credentials received from cloud agent via context.assign.
    /// Initialised in vtableStart (empty), freed in vtableStop.
    provider_queue: ?provider_queue_mod.ProviderConfigQueue = null,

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
        };
    }

    // ── VTable shims ─────────────────────────────────────────────

    fn vtableStart(ptr: *anyopaque) anyerror!void {
        const self: *UnsealChannel = @ptrCast(@alignCast(ptr));

        // Resolve credentials: load from file if credentials_path is set.
        // If the file is missing (first launch), run MAS Device Authorization Grant.
        var access_token_owned: ?[]u8 = null;
        errdefer if (access_token_owned) |t| self.allocator.free(t);

        if (self.credentials_path) |path| {
            if (try unseal_setup.loadCredentials(self.allocator, path)) |creds| {
                // Credentials exist — use them directly.
                var c = creds;
                defer c.deinit(self.allocator);
                access_token_owned = try self.allocator.dupe(u8, creds.access_token);
                // Use the homeserver stored in credentials (the discovered API URL),
                // not the configured one (which may be a well-known alias like unseal.network).
                self.effective_homeserver = try self.allocator.dupe(u8, creds.homeserver);
            } else {
                // First launch: run MAS setup flow.
                log.info("unseal: no credentials found at {s} — running MAS setup", .{path});
                var new_creds = try unseal_setup.runMasSetup(self.allocator, .{
                    .homeserver = self.homeserver,
                    .credentials_path = path,
                    .transport = realHttpTransport,
                });
                defer new_creds.deinit(self.allocator);
                access_token_owned = try self.allocator.dupe(u8, new_creds.access_token);
                self.effective_homeserver = try self.allocator.dupe(u8, new_creds.homeserver);
            }
        } else {
            // No credentials file configured; cannot proceed.
            return error.NoCredentialsPath;
        }
        self.access_token = access_token_owned;

        // Initialise MatrixClient.
        const client_ptr = try self.allocator.create(matrix_client_mod.MatrixClient);
        errdefer self.allocator.destroy(client_ptr);
        const hs_url = self.effective_homeserver orelse self.homeserver;
        client_ptr.* = matrix_client_mod.MatrixClient.init(
            self.allocator,
            hs_url,
            self.access_token.?,
            self.device_id,
            realHttpTransport,
        );
        self.matrix_client = client_ptr;

        // Initialise OlmAccount — load from pickle sidecar if it exists, else
        // create a fresh account.  The pickle path is credentials_path + ".olm".
        // credentials_path is guaranteed non-null here (else branch returned above).
        const pickle_path = try unseal_setup.olmPicklePath(self.allocator, self.credentials_path.?);
        defer self.allocator.free(pickle_path);
        self.olm_account = try unseal_setup.loadOrInitOlmAccount(self.allocator, pickle_path);
        errdefer {
            self.olm_account.?.deinit(self.allocator);
            self.olm_account = null;
        }

        // Initialise SessionCache.
        self.session_cache = sessions_mod.SessionCache.init(self.allocator);

        // Initialise ApprovalTable (used for first_task mode).
        self.approval_table = approval_mod.ApprovalTable.init(self.allocator);

        // Initialise ProviderConfigQueue for dynamic credentials.
        self.provider_queue = provider_queue_mod.ProviderConfigQueue.init(self.allocator);

        self.running.store(true, .release);
        log.info("unseal channel started (homeserver={s}, user={s})", .{
            self.homeserver, self.user_id,
        });

        // Phase 4-E: send context.request to cloud agent so it replies with credentials.
        self.sendContextRequest() catch |err| {
            log.warn("unseal: failed to send initial context.request: {}", .{err});
        };
    }

    fn vtableStop(ptr: *anyopaque) void {
        const self: *UnsealChannel = @ptrCast(@alignCast(ptr));
        self.running.store(false, .release);

        if (self.approval_table) |*at| {
            at.deinit();
            self.approval_table = null;
        }
        if (self.provider_queue) |*pq| {
            pq.deinit();
            self.provider_queue = null;
        }
        if (self.session_cache) |*sc| {
            sc.deinit();
            self.session_cache = null;
        }
        if (self.olm_account) |*oa| {
            oa.deinit(self.allocator);
            self.olm_account = null;
        }
        if (self.matrix_client) |mc| {
            mc.deinit();
            self.allocator.destroy(mc);
            self.matrix_client = null;
        }
        if (self.access_token) |t| {
            self.allocator.free(t);
            self.access_token = null;
        }
        if (self.effective_homeserver) |hs| {
            self.allocator.free(hs);
            self.effective_homeserver = null;
        }

        log.info("unseal channel stopped", .{});
    }

    /// Send a reply to a Matrix to-device target.
    ///
    /// `target` is encoded as `"{user_id}/{device_id}"` (a single device) or
    /// `"{user_id}"` (all devices of that user, keyed with `"*"`).
    /// `message` is the plain-text reply string.
    fn vtableSend(ptr: *anyopaque, target: []const u8, message: []const u8, _: []const []const u8) anyerror!void {
        const self: *UnsealChannel = @ptrCast(@alignCast(ptr));

        const mc = self.matrix_client orelse return error.NotStarted;

        // Split target into user_id and device_id.
        const slash_idx = std.mem.indexOfScalar(u8, target, '/');
        const user_id: []const u8 = if (slash_idx) |s| target[0..s] else target;
        const device_key: []const u8 = if (slash_idx) |s| target[s + 1 ..] else "*";

        // Build content JSON using canonical a2d envelope format.
        const content_json = try a2d_mod.serializeTaskResult(self.allocator, .{
            .task_id = "",
            .status = .completed,
            .message = message,
            .err = null,
        });
        defer self.allocator.free(content_json);

        // Build messages_json: {"@user:hs": {"DEV": <content>}}
        const messages_json = try std.fmt.allocPrint(
            self.allocator,
            "{{{f}:{{{f}:{s}}}}}",
            .{
                std.json.fmt(user_id, .{}),
                std.json.fmt(device_key, .{}),
                content_json,
            },
        );
        defer self.allocator.free(messages_json);

        // Generate unique transaction ID.
        self.txn_counter += 1;
        const txn_id = try std.fmt.allocPrint(self.allocator, "unseal-{d}", .{self.txn_counter});
        defer self.allocator.free(txn_id);

        try mc.sendToDevice(events_mod.EVENT_A2D, txn_id, messages_json);
        log.debug("unseal sent reply to {s} (txn={s})", .{ target, txn_id });
    }

    fn vtableName(_: *anyopaque) []const u8 {
        return "unseal";
    }

    fn vtableHealthCheck(ptr: *anyopaque) bool {
        const self: *UnsealChannel = @ptrCast(@alignCast(ptr));
        return self.running.load(.acquire);
    }

    /// Send a `context.request` to-device event to our own user (all devices).
    /// The cloud agent device will respond with a `context.assign` containing credentials.
    pub fn sendContextRequest(self: *UnsealChannel) !void {
        const mc = self.matrix_client orelse return error.NotStarted;
        const content_json = try a2d_mod.serializeContextRequest(self.allocator, "initial");
        defer self.allocator.free(content_json);
        const messages_json = try std.fmt.allocPrint(
            self.allocator,
            "{{{f}:{{\"*\":{s}}}}}",
            .{ std.json.fmt(self.user_id, .{}), content_json },
        );
        defer self.allocator.free(messages_json);
        self.txn_counter += 1;
        const txn_id = try std.fmt.allocPrint(self.allocator, "ctx-req-{d}", .{self.txn_counter});
        defer self.allocator.free(txn_id);
        try mc.sendToDevice(events_mod.EVENT_A2D, txn_id, messages_json);
        log.debug("unseal: sent context.request", .{});
    }

    pub const vtable = root.Channel.VTable{
        .start = &vtableStart,
        .stop = &vtableStop,
        .send = &vtableSend,
        .name = &vtableName,
        .healthCheck = &vtableHealthCheck,
    };

    pub fn channel(self: *UnsealChannel) root.Channel {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }

    // ── Sync / dispatch ──────────────────────────────────────────

    /// Process one Matrix /sync response: decrypt and dispatch A2D events.
    ///
    /// `runtime` is passed as *anyopaque to avoid a circular import;
    /// callers in channel_loop.zig cast it to *ChannelRuntime before calling.
    pub fn syncOnce(
        self: *UnsealChannel,
        allocator: std.mem.Allocator,
        dispatch_fn: *const fn (
            allocator: std.mem.Allocator,
            us_ptr: *UnsealChannel,
            sender: []const u8,
            prompt: []const u8,
        ) void,
    ) !void {
        const mc = self.matrix_client orelse return error.NotStarted;

        const sync_result = try mc.sync(null, 5000);
        defer sync_result.deinit(allocator);

        for (sync_result.to_device_events) |ev| {
            // Phase 2-H: decrypt Olm-encrypted to-device events before dispatch.
            if (std.mem.eql(u8, ev.event_type, "m.room.encrypted")) {
                const decrypted = self.olmDecrypt(allocator, ev.sender, ev.content_json) catch |err| {
                    log.warn("unseal: Olm decrypt failed from {s}: {}", .{ ev.sender, err });
                    continue;
                };
                defer allocator.free(decrypted);

                // Re-parse decrypted payload to get inner event type + content.
                const inner = parseOlmInnerEvent(allocator, decrypted) catch |err| {
                    log.warn("unseal: inner event parse failed from {s}: {}", .{ ev.sender, err });
                    continue;
                };
                defer {
                    allocator.free(inner.event_type);
                    allocator.free(inner.content_json);
                }

                if (events_mod.isD2DEvent(inner.event_type)) {
                    self.handleD2DContent(allocator, inner.content_json);
                } else if (events_mod.isA2DEvent(inner.event_type)) {
                    self.dispatchA2DContent(allocator, ev.sender, inner.content_json, dispatch_fn);
                }
                continue;
            }

            // Plaintext io.unseal.d2d events (e.g. auth responses from approver device).
            if (events_mod.isD2DEvent(ev.event_type)) {
                self.handleD2DContent(allocator, ev.content_json);
                continue;
            }

            // Plaintext io.unseal.a2d events (development / trusted peers).
            if (!events_mod.isA2DEvent(ev.event_type)) continue;
            self.dispatchA2DContent(allocator, ev.sender, ev.content_json, dispatch_fn);
        }
    }

    /// Dispatch a single A2D content_json (after any decrypt).
    fn dispatchA2DContent(
        self: *UnsealChannel,
        allocator: std.mem.Allocator,
        sender: []const u8,
        content_json: []const u8,
        dispatch_fn: *const fn (std.mem.Allocator, *UnsealChannel, []const u8, []const u8) void,
    ) void {
        // Route by msgtype without allocating.
        const msgtype = a2d_mod.parseMsgtype(content_json);

        // Phase 4-D: handle context.assign — push credentials to queue for hotSwap.
        if (msgtype == .context_assign) {
            self.handleContextAssign(allocator, content_json);
            return;
        }

        if (msgtype != .task_execute) return;

        // Extract inner content envelope, then parse task.execute fields.
        const inner = a2d_mod.extractInnerContent(allocator, content_json) catch |err| {
            log.warn("unseal: failed to extract inner content from {s}: {}", .{ sender, err });
            return;
        };
        defer allocator.free(inner);

        var task_content = a2d_mod.parseTaskExecuteContent(allocator, inner) catch |err| {
            log.warn("unseal: failed to parse task.execute from {s}: {}", .{ sender, err });
            return;
        };
        defer task_content.deinit(allocator);

        dispatch_fn(allocator, self, sender, task_content.prompt);
    }

    /// Handle an inbound `context.assign` event — parse credentials and push to queue.
    fn handleContextAssign(self: *UnsealChannel, allocator: std.mem.Allocator, content_json: []const u8) void {
        var pq = if (self.provider_queue) |*q| q else return;

        // Extract inner content from envelope, then parse ContextAssignContent.
        const inner = a2d_mod.extractInnerContent(allocator, content_json) catch |err| {
            log.warn("unseal: failed to extract context.assign inner content: {}", .{err});
            return;
        };
        defer allocator.free(inner);

        var assigned = a2d_mod.parseContextAssignContent(allocator, inner) catch |err| {
            log.warn("unseal: failed to parse context.assign: {}", .{err});
            return;
        };
        defer assigned.deinit(allocator);

        pq.push(.{
            .api_key = assigned.api_key,
            .provider = assigned.provider,
            .model = assigned.model,
            .base_url = assigned.base_url,
            .soul = assigned.soul,
            .expires_at = assigned.expires_at_ms,
        }) catch |err| {
            log.warn("unseal: failed to push context.assign to provider_queue: {}", .{err});
            return;
        };

        log.info("unseal: context.assign received — provider={s} model={s} expires_at={d}", .{
            assigned.provider, assigned.model, assigned.expires_at_ms,
        });
    }

    /// Handle an inbound D2D content_json (auth responses from approver device).
    fn handleD2DContent(self: *UnsealChannel, allocator: std.mem.Allocator, content_json: []const u8) void {
        const at = if (self.approval_table) |*t| t else return;
        _ = at.handleAuthResponse(allocator, content_json) catch |err| {
            log.warn("unseal: failed to handle D2D auth response: {}", .{err});
        };
    }

    /// Decrypt an m.room.encrypted Olm to-device message.
    /// Returns owned plaintext (caller must free).
    fn olmDecrypt(
        self: *UnsealChannel,
        allocator: std.mem.Allocator,
        _sender: []const u8,
        content_json: []const u8,
    ) ![]u8 {
        _ = _sender;

        const account = self.olm_account orelse return error.NotStarted;
        var sc = &(self.session_cache orelse return error.NotStarted);

        // Parse the encrypted content.
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content_json, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;

        const sender_key_str = (obj.get("sender_key") orelse return error.MissingSenderKey).string;

        // Find our device key entry in ciphertext map.
        const ciphertext_map = (obj.get("ciphertext") orelse return error.MissingCiphertext).object;

        // Our Olm identity key — we look up the entry keyed by our identity key,
        // or fall back to iterating all entries (sender may not know our exact key yet).
        var msg_type_int: u64 = 0;
        var body_b64: ?[]const u8 = null;
        var it = ciphertext_map.iterator();
        while (it.next()) |kv| {
            const entry = kv.value_ptr.*.object;
            msg_type_int = @intCast(entry.get("type").?.integer);
            body_b64 = entry.get("body").?.string;
            break; // take the first entry — correct key is used by the sender
        }
        const b64 = body_b64 orelse return error.EmptyCiphertext;

        // Base64-decode the body.
        const decoder = std.base64.standard.Decoder;
        const decoded_len = try decoder.calcSizeForSlice(b64);
        const decoded = try allocator.alloc(u8, decoded_len);
        defer allocator.free(decoded);
        try decoder.decode(decoded, b64);

        const msg_type: olm_mod.MessageType = if (msg_type_int == 0) .pre_key else .message;
        // body must be mutable (libolm destroys it during decrypt)
        const body_copy = try allocator.dupe(u8, decoded);
        const cipher_msg = olm_mod.CipherMessage{
            .msg_type = msg_type,
            .body = body_copy,
        };

        // decryptToDevice takes ownership of cipher_msg.body on success.
        return sc.decryptToDevice(account, sender_key_str, cipher_msg);
    }
};

// ---------------------------------------------------------------------------
// Olm inner-event parsing
// ---------------------------------------------------------------------------

/// Parsed representation of a decrypted Olm to-device inner event.
/// Both fields are owned by the caller and must be freed.
pub const OlmInnerEvent = struct {
    event_type: []u8, // owned
    content_json: []u8, // owned (JSON string of the "content" sub-object)
};

/// Parse the plaintext produced by Olm decryption into an `OlmInnerEvent`.
///
/// Matrix Olm to-device inner payload format:
/// ```json
/// {
///   "type":    "io.unseal.a2d",
///   "content": { "msgtype": "task.execute", "prompt": "..." },
///   "sender":  "@alice:example.org",
///   ...
/// }
/// ```
///
/// Returns owned `event_type` and `content_json`; caller must free both.
pub fn parseOlmInnerEvent(allocator: std.mem.Allocator, decrypted: []const u8) !OlmInnerEvent {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, decrypted, .{});
    defer parsed.deinit();

    const obj = parsed.value.object;

    const type_val = obj.get("type") orelse return error.MissingType;
    const event_type = try allocator.dupe(u8, type_val.string);
    errdefer allocator.free(event_type);

    const content_val = obj.get("content") orelse return error.MissingContent;
    // Re-stringify the content sub-object to JSON string for the caller.
    const content_json = try std.json.Stringify.valueAlloc(allocator, content_val, .{});
    errdefer allocator.free(content_json);

    return OlmInnerEvent{
        .event_type = event_type,
        .content_json = content_json,
    };
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "UnsealChannel initFromConfig populates fields" {
    const cfg = config_types.UnsealConfig{
        .account_id = "main",
        .homeserver = "https://unseal.network",
        .device_id = "DEVID",
        .user_id = "@alice:unseal.network",
        .approval_mode = "first_task",
        .approval_timeout_s = 300,
        .context_request_timeout_s = 60,
        .poll_interval_ms = 2000,
    };
    var ch = UnsealChannel.initFromConfig(std.testing.allocator, cfg);
    try std.testing.expectEqualStrings("main", ch.account_id);
    try std.testing.expectEqualStrings("https://unseal.network", ch.homeserver);
    try std.testing.expectEqualStrings("@alice:unseal.network", ch.user_id);
    try std.testing.expectEqual(@as(u32, 300), ch.approval_timeout_s);
    try std.testing.expect(!ch.running.load(.acquire));

    const c = ch.channel();
    try std.testing.expectEqualStrings("unseal", c.name());
    try std.testing.expect(!c.healthCheck());
}

test "dispatchA2DContent routes task.execute via envelope format" {
    // Verify that parseMsgtype + extractInnerContent + parseTaskExecuteContent
    // correctly handles the nested envelope format used by the deployed cloud agent.
    const json =
        \\{"msgtype":"task.execute","content":{"taskId":"t1","prompt":"Hello world"}}
    ;
    try std.testing.expectEqual(a2d_mod.A2DMsgtype.task_execute, a2d_mod.parseMsgtype(json));
    const inner = try a2d_mod.extractInnerContent(std.testing.allocator, json);
    defer std.testing.allocator.free(inner);
    var c = try a2d_mod.parseTaskExecuteContent(std.testing.allocator, inner);
    defer c.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("Hello world", c.prompt);
    try std.testing.expectEqualStrings("t1", c.task_id.?);
}

test "dispatchA2DContent routes task.execute via legacy flat format" {
    // Legacy: prompt at top level, no nested content object.
    const json =
        \\{"msgtype":"task.execute","prompt":"Legacy prompt"}
    ;
    try std.testing.expectEqual(a2d_mod.A2DMsgtype.task_execute, a2d_mod.parseMsgtype(json));
    const inner = try a2d_mod.extractInnerContent(std.testing.allocator, json);
    defer std.testing.allocator.free(inner);
    var c = try a2d_mod.parseTaskExecuteContent(std.testing.allocator, inner);
    defer c.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("Legacy prompt", c.prompt);
}

test "dispatchA2DContent recognises context.assign" {
    const json =
        \\{"msgtype":"context.assign","content":{}}
    ;
    try std.testing.expectEqual(a2d_mod.A2DMsgtype.context_assign, a2d_mod.parseMsgtype(json));
}

test "parseOlmInnerEvent: extracts type and content_json" {
    const payload =
        \\{"type":"io.unseal.a2d","sender":"@bob:example.org","content":{"msgtype":"task.execute","prompt":"hello"}}
    ;
    const inner = try parseOlmInnerEvent(std.testing.allocator, payload);
    defer {
        std.testing.allocator.free(inner.event_type);
        std.testing.allocator.free(inner.content_json);
    }
    try std.testing.expectEqualStrings("io.unseal.a2d", inner.event_type);
    // content_json must be valid JSON containing the msgtype.
    try std.testing.expect(std.mem.indexOf(u8, inner.content_json, "task.execute") != null);
}

test "parseOlmInnerEvent: missing type returns error" {
    const payload =
        \\{"content":{"msgtype":"task.execute"}}
    ;
    try std.testing.expectError(error.MissingType, parseOlmInnerEvent(std.testing.allocator, payload));
}

test "parseOlmInnerEvent: missing content returns error" {
    const payload =
        \\{"type":"io.unseal.a2d"}
    ;
    try std.testing.expectError(error.MissingContent, parseOlmInnerEvent(std.testing.allocator, payload));
}
