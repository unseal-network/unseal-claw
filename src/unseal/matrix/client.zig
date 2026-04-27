//! MatrixClient — lightweight Matrix /sync + sendToDevice client.
//!
//! Uses an injectable TransportFn so the HTTP layer can be swapped out
//! for a mock in tests without touching any networking code.

const std = @import("std");
const std_compat = @import("compat");
const runtime_auth_mod = @import("../runtime_auth.zig");
const setup_mod = @import("../setup.zig");
const user_agent_mod = @import("../user_agent.zig");

pub const HttpRequest = struct {
    method: []const u8,
    url: []const u8,
    headers: ?[][2][]const u8 = null,
    body: ?[]const u8 = null,
};

pub const HttpResponse = struct {
    status: u16,
    body: []u8,
};

pub const TransportFn = *const fn (
    allocator: std.mem.Allocator,
    req: HttpRequest,
) anyerror!HttpResponse;

/// Configuration for HTTP debug logging
pub const HttpDebugConfig = struct {
    enabled: bool = false,
    max_body_len: usize = 1000,
    log_prefix: []const u8 = "[HTTP]",
};

/// Global configuration for HTTP debug logging
pub var http_debug_config: HttpDebugConfig = .{};

/// Wraps a transport function with optional debug logging
/// MatrixClient performs logging locally; this remains as a compatibility no-op.
pub fn wrapTransport(inner: TransportFn) TransportFn {
    return inner;
}

/// Enable HTTP debug logging with default settings
pub fn enableHttpDebugLogging() void {
    http_debug_config.enabled = true;
    http_debug_logging_enabled = true;
}

/// Disable HTTP debug logging
pub fn disableHttpDebugLogging() void {
    http_debug_config.enabled = false;
    http_debug_logging_enabled = false;
}

/// Configure HTTP debug logging
pub fn configureHttpDebug(config: HttpDebugConfig) void {
    http_debug_config = config;
    http_debug_logging_enabled = config.enabled;
}

/// Backwards compatibility alias
pub var http_debug_logging_enabled: bool = false;

fn effectiveHttpDebugConfig() HttpDebugConfig {
    var config = http_debug_config;
    if (http_debug_logging_enabled != config.enabled) {
        config.enabled = http_debug_logging_enabled;
    }
    return config;
}

fn isHttpDebugEnabled() bool {
    return effectiveHttpDebugConfig().enabled;
}

fn appendUrlEncoded(writer: anytype, text: []const u8) !void {
    for (text) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~') {
            try writer.writeByte(c);
        } else {
            const upper = "0123456789ABCDEF";
            try writer.writeAll(&.{ '%', upper[(c >> 4) & 0x0F], upper[c & 0x0F] });
        }
    }
}

pub const ToDeviceEvent = struct {
    event_type: []const u8,
    sender: []const u8,
    sender_device: ?[]const u8,
    content_json: []const u8,
};

pub const ReceiptEvent = struct {
    room_id: []u8,
    event_id: []u8,
    user_id: []u8,
    receipt_type: []u8,
    receipt_ts: ?i64,

    pub fn deinit(self: ReceiptEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.event_id);
        allocator.free(self.user_id);
        allocator.free(self.receipt_type);
    }
};

pub const AccountDataEvent = struct {
    event_type: []const u8,
    content_json: []const u8,

    pub fn deinit(self: AccountDataEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.event_type);
        allocator.free(self.content_json);
    }
};

pub const WhoamiResult = struct {
    user_id: []u8,
    device_id: ?[]u8,
    pub fn deinit(self: WhoamiResult, allocator: std.mem.Allocator) void {
        allocator.free(self.user_id);
        if (self.device_id) |d| allocator.free(d);
    }
};

pub const OtkCounts = struct {
    curve25519: ?u32 = null,
    signed_curve25519: ?u32 = null,
};

pub const StateEvent = struct {
    event_type: []u8,
    state_key: []u8,
    content_json: []u8,
    pub fn deinit(self: StateEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.event_type);
        allocator.free(self.state_key);
        allocator.free(self.content_json);
    }
};

pub const TimelineEvent = struct {
    event_id: []u8,
    sender: []u8,
    event_type: []u8,
    state_key: ?[]u8 = null,
    content_json: []u8,
    origin_server_ts: i64,
    pub fn deinit(self: TimelineEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.event_id);
        allocator.free(self.sender);
        allocator.free(self.event_type);
        if (self.state_key) |value| allocator.free(value);
        allocator.free(self.content_json);
    }
};

pub const JoinedRoom = struct {
    room_id: []u8,
    timeline: []TimelineEvent,
    state: []StateEvent,
    account_data: []AccountDataEvent,

    pub fn deinit(self: JoinedRoom, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        for (self.timeline) |*ev| ev.deinit(allocator);
        allocator.free(self.timeline);
        for (self.state) |*ev| ev.deinit(allocator);
        allocator.free(self.state);
        for (self.account_data) |*event| event.deinit(allocator);
        allocator.free(self.account_data);
    }
};

pub const InvitedRoom = struct {
    room_id: []u8,
    state: []StateEvent,
    account_data: []AccountDataEvent,

    pub fn deinit(self: InvitedRoom, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        for (self.state) |*ev| ev.deinit(allocator);
        allocator.free(self.state);
        for (self.account_data) |*event| event.deinit(allocator);
        allocator.free(self.account_data);
    }
};

pub const LeftRoom = JoinedRoom;

pub const RoomMember = struct {
    user_id: []u8,
    membership: []u8,
    display_name: ?[]u8,
    pub fn deinit(self: RoomMember, allocator: std.mem.Allocator) void {
        allocator.free(self.user_id);
        allocator.free(self.membership);
        if (self.display_name) |d| allocator.free(d);
    }
};

pub const RoomMessagesResult = struct {
    start: []u8,
    end: ?[]u8,
    chunk: []TimelineEvent,
    pub fn deinit(self: RoomMessagesResult, allocator: std.mem.Allocator) void {
        allocator.free(self.start);
        if (self.end) |e| allocator.free(e);
        for (self.chunk) |*ev| ev.deinit(allocator);
        allocator.free(self.chunk);
    }
};

pub const SyncResult = struct {
    next_batch: []u8,
    to_device_events: []ToDeviceEvent,
    receipt_events: []ReceiptEvent = &.{},
    account_data: []AccountDataEvent,
    joined_rooms: []JoinedRoom,
    invited_rooms: []InvitedRoom,
    left_rooms: []LeftRoom,
    device_lists_changed: [][]u8,
    otk_counts: ?OtkCounts,

    pub fn deinit(self: SyncResult, allocator: std.mem.Allocator) void {
        allocator.free(self.next_batch);
        for (self.to_device_events) |ev| {
            allocator.free(ev.event_type);
            allocator.free(ev.sender);
            if (ev.sender_device) |value| allocator.free(value);
            allocator.free(ev.content_json);
        }
        allocator.free(self.to_device_events);
        for (self.receipt_events) |*receipt| receipt.deinit(allocator);
        allocator.free(self.receipt_events);
        for (self.account_data) |event| event.deinit(allocator);
        allocator.free(self.account_data);
        for (self.joined_rooms) |*jr| jr.deinit(allocator);
        allocator.free(self.joined_rooms);
        for (self.invited_rooms) |*room| room.deinit(allocator);
        allocator.free(self.invited_rooms);
        for (self.left_rooms) |*room| room.deinit(allocator);
        allocator.free(self.left_rooms);
        for (self.device_lists_changed) |uid| allocator.free(uid);
        allocator.free(self.device_lists_changed);
    }
};

pub const MatrixClient = struct {
    allocator: std.mem.Allocator,
    base_url: []const u8,
    access_token: []const u8,
    device_id: []const u8,
    transport: TransportFn,
    runtime_auth: ?*runtime_auth_mod.RuntimeAuth,

    pub fn init(
        allocator: std.mem.Allocator,
        base_url: []const u8,
        access_token: []const u8,
        device_id: []const u8,
        transport: TransportFn,
    ) MatrixClient {
        return MatrixClient{
            .allocator = allocator,
            .base_url = base_url,
            .access_token = access_token,
            .device_id = device_id,
            .transport = transport,
            .runtime_auth = null,
        };
    }

    pub fn deinit(self: *MatrixClient) void {
        _ = self;
    }

    pub fn sync(self: *MatrixClient, since: ?[]const u8, timeout_ms: u32) !SyncResult {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        const writer = url_buf.writer();
        try writer.print("{s}/_matrix/client/v3/sync?timeout={d}", .{
            self.base_url,
            timeout_ms,
        });
        if (since) |s| {
            try writer.writeAll("&since=");
            try appendUrlEncoded(writer, s);
        }

        const req = HttpRequest{
            .method = "GET",
            .url = try url_buf.toOwnedSlice(),
        };
        defer self.allocator.free(req.url);

        const resp = try self.sendAuthorizedRequest(req, &.{});
        defer self.allocator.free(resp.body);

        if (resp.status != 200) {
            return error.SyncFailed;
        }

        return try parseSyncResponse(self.allocator, resp.body);
    }

    pub fn sendToDevice(
        self: *MatrixClient,
        event_type: []const u8,
        txn_id: []const u8,
        messages_json: []const u8,
    ) !void {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        const writer = url_buf.writer();
        try writer.print("{s}/_matrix/client/v3/sendToDevice/", .{self.base_url});
        try appendUrlEncoded(writer, event_type);
        try writer.writeByte('/');
        try appendUrlEncoded(writer, txn_id);

        const body = try std.fmt.allocPrint(self.allocator, "{{\"messages\":{s}}}", .{messages_json});
        defer self.allocator.free(body);
        if (std.mem.eql(u8, event_type, "io.unseal.a2d") or std.mem.eql(u8, event_type, "m.room.encrypted")) {
            std.log.info("[A2D SEND] type={s} txn={s} body={s}", .{ event_type, txn_id, body });
        }
        var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};

        const req = HttpRequest{
            .method = "PUT",
            .url = try url_buf.toOwnedSlice(),
            .headers = headers[0..],
            .body = body,
        };
        defer self.allocator.free(req.url);

        const resp = try self.sendAuthorizedRequest(req, headers[0..]);
        defer self.allocator.free(resp.body);

        if (resp.status != 200) {
            return error.SendFailed;
        }
    }

    pub fn sendRoomEvent(
        self: *MatrixClient,
        room_id: []const u8,
        event_type: []const u8,
        content_json: []const u8,
        txn_id: []const u8,
    ) ![]u8 {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        const writer = url_buf.writer();
        try writer.print("{s}/_matrix/client/v3/rooms/", .{self.base_url});
        try appendUrlEncoded(writer, room_id);
        try writer.writeAll("/send/");
        try appendUrlEncoded(writer, event_type);
        try writer.writeByte('/');
        try appendUrlEncoded(writer, txn_id);
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
        const resp = try self.sendAuthorizedRequest(.{
            .method = "PUT",
            .url = url,
            .body = content_json,
            .headers = headers[0..],
        }, headers[0..]);
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.SendFailed;
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();
        const root = try expectObjectValue(parsed.value);
        const eid = try expectStringValue(root.get("event_id") orelse return error.MissingEventId);
        return try self.allocator.dupe(u8, eid);
    }

    pub fn getRoomMessages(
        self: *MatrixClient,
        room_id: []const u8,
        from: ?[]const u8,
        limit: u32,
    ) !RoomMessagesResult {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        const writer = url_buf.writer();
        try writer.print("{s}/_matrix/client/v3/rooms/", .{self.base_url});
        try appendUrlEncoded(writer, room_id);
        try writer.print("/messages?dir=b&limit={d}", .{limit});
        if (from) |f| {
            try writer.writeAll("&from=");
            try appendUrlEncoded(writer, f);
        }
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const resp = try self.sendAuthorizedRequest(.{ .method = "GET", .url = url }, &.{});
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.GetMessagesFailed;
        return parseRoomMessages(self.allocator, resp.body);
    }

    pub fn getRoomMembers(self: *MatrixClient, room_id: []const u8) ![]RoomMember {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        const writer = url_buf.writer();
        try writer.print("{s}/_matrix/client/v3/rooms/", .{self.base_url});
        try appendUrlEncoded(writer, room_id);
        try writer.writeAll("/members");
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const resp = try self.sendAuthorizedRequest(.{ .method = "GET", .url = url }, &.{});
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.GetMembersFailed;
        return parseRoomMembers(self.allocator, resp.body);
    }

    pub fn getJoinedRooms(self: *MatrixClient) ![][]u8 {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/joined_rooms",
            .{self.base_url},
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const resp = try self.sendAuthorizedRequest(.{ .method = "GET", .url = url }, &.{});
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.GetJoinedRoomsFailed;
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();
        const root = try expectObjectValue(parsed.value);
        const arr = try expectArrayValue(root.get("joined_rooms") orelse return error.MissingJoinedRooms);
        var rooms: std.ArrayListUnmanaged([]u8) = .empty;
        errdefer {
            for (rooms.items) |r| self.allocator.free(r);
            rooms.deinit(self.allocator);
        }
        for (arr.items) |item| {
            const room_id = try self.allocator.dupe(u8, try expectStringValue(item));
            errdefer self.allocator.free(room_id);
            try rooms.append(self.allocator, room_id);
        }
        return try rooms.toOwnedSlice(self.allocator);
    }

    pub fn createDirectMessageRoom(self: *MatrixClient, target_user_id: []const u8) ![]u8 {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/createRoom",
            .{self.base_url},
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);

        const body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"is_direct\":true,\"preset\":\"trusted_private_chat\",\"invite\":[{f}],\"initial_state\":[{{\"type\":\"m.room.encryption\",\"state_key\":\"\",\"content\":{{\"algorithm\":\"m.megolm.v1.aes-sha2\"}}}}]}}",
            .{std.json.fmt(target_user_id, .{})},
        );
        defer self.allocator.free(body);

        var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
        const resp = try self.sendAuthorizedRequest(.{
            .method = "POST",
            .url = url,
            .body = body,
            .headers = headers[0..],
        }, headers[0..]);
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.CreateRoomFailed;

        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();
        const root = try expectObjectValue(parsed.value);
        const room_id = try expectStringValue(root.get("room_id") orelse return error.MissingRoomId);
        return try self.allocator.dupe(u8, room_id);
    }

    pub fn uploadKeys(self: *MatrixClient, device_keys_json: []const u8, one_time_keys_json: []const u8) !void {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/keys/upload",
            .{self.base_url},
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"device_keys\":{s},\"one_time_keys\":{s}}}",
            .{ device_keys_json, one_time_keys_json },
        );
        defer self.allocator.free(body);
        var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
        const resp = try self.sendAuthorizedRequest(.{
            .method = "POST",
            .url = url,
            .body = body,
            .headers = headers[0..],
        }, headers[0..]);
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.UploadKeysFailed;
    }

    pub fn queryKeys(self: *MatrixClient, user_ids_json: []const u8) ![]u8 {
        // Returns raw JSON response body (owned)
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/keys/query",
            .{self.base_url},
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const body = try std.fmt.allocPrint(self.allocator, "{{\"device_keys\":{s}}}", .{user_ids_json});
        defer self.allocator.free(body);
        var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
        const resp = try self.sendAuthorizedRequest(.{
            .method = "POST",
            .url = url,
            .body = body,
            .headers = headers[0..],
        }, headers[0..]);
        if (resp.status != 200) {
            self.allocator.free(resp.body);
            return error.QueryKeysFailed;
        }
        return resp.body; // caller owns
    }

    pub fn getRoomKeyBackupVersion(self: *MatrixClient) ![]u8 {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/room_keys/version",
            .{self.base_url},
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const resp = try self.sendAuthorizedRequest(.{ .method = "GET", .url = url }, &.{});
        if (resp.status != 200) {
            self.allocator.free(resp.body);
            if (resp.status == 404) return error.RoomKeyBackupVersionUnavailable;
            return error.RoomKeyBackupVersionRequestFailed;
        }
        return resp.body;
    }

    pub fn getRoomKeyBackupKeys(self: *MatrixClient, version: []const u8) ![]u8 {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        const writer = url_buf.writer();
        try writer.print(
            "{s}/_matrix/client/v3/room_keys/keys?version=",
            .{self.base_url},
        );
        try appendUrlEncoded(writer, version);
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const resp = try self.sendAuthorizedRequest(.{ .method = "GET", .url = url }, &.{});
        if (resp.status != 200) {
            self.allocator.free(resp.body);
            return error.RoomKeyBackupDownloadFailed;
        }
        return resp.body;
    }

    pub fn putRoomKeyBackupKey(
        self: *MatrixClient,
        room_id: []const u8,
        session_id: []const u8,
        version: []const u8,
        key_backup_data_json: []const u8,
    ) ![]u8 {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        const writer = url_buf.writer();
        try writer.print(
            "{s}/_matrix/client/v3/room_keys/keys/",
            .{self.base_url},
        );
        try appendUrlEncoded(writer, room_id);
        try writer.writeByte('/');
        try appendUrlEncoded(writer, session_id);
        try writer.writeAll("?version=");
        try appendUrlEncoded(writer, version);
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);

        var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
        const resp = try self.sendAuthorizedRequest(.{
            .method = "PUT",
            .url = url,
            .body = key_backup_data_json,
            .headers = headers[0..],
        }, headers[0..]);
        if (resp.status != 200) {
            self.allocator.free(resp.body);
            return error.RoomKeyBackupUploadFailed;
        }
        return resp.body;
    }

    pub fn createRoomKeyBackupVersion(self: *MatrixClient, auth_data_json: []const u8) ![]u8 {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/room_keys/version",
            .{self.base_url},
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);

        const body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"algorithm\":\"m.megolm_backup.v1.curve25519-aes-sha2\",\"auth_data\":{s}}}",
            .{auth_data_json},
        );
        defer self.allocator.free(body);

        var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
        const resp = try self.sendAuthorizedRequest(.{
            .method = "POST",
            .url = url,
            .body = body,
            .headers = headers[0..],
        }, headers[0..]);
        if (resp.status != 200) {
            self.allocator.free(resp.body);
            return error.CreateRoomKeyBackupFailed;
        }
        return resp.body;
    }

    pub fn claimKeys(self: *MatrixClient, one_time_keys_json: []const u8) ![]u8 {
        // one_time_keys_json: {"@user:hs": {"DEVICEID": "signed_curve25519"}}
        // Returns raw JSON response body (owned)
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/keys/claim",
            .{self.base_url},
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const body = try std.fmt.allocPrint(self.allocator, "{{\"one_time_keys\":{s}}}", .{one_time_keys_json});
        defer self.allocator.free(body);
        var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
        const resp = try self.sendAuthorizedRequest(.{
            .method = "POST",
            .url = url,
            .body = body,
            .headers = headers[0..],
        }, headers[0..]);
        if (resp.status != 200) {
            self.allocator.free(resp.body);
            return error.ClaimKeysFailed;
        }
        return resp.body; // caller owns
    }

    pub fn whoami(self: *MatrixClient) !WhoamiResult {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/account/whoami",
            .{self.base_url},
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const resp = try self.sendAuthorizedRequest(.{ .method = "GET", .url = url }, &.{});
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.WhoamiFailed;
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();
        const root = try expectObjectValue(parsed.value);
        const uid = try expectStringValue(root.get("user_id") orelse return error.MissingUserId);
        const user_id = try self.allocator.dupe(u8, uid);
        errdefer self.allocator.free(user_id);
        const device_id: ?[]u8 = if (root.get("device_id")) |did|
            try self.allocator.dupe(u8, try expectStringValue(did))
        else
            null;
        return WhoamiResult{ .user_id = user_id, .device_id = device_id };
    }

    fn sendAuthorizedRequest(
        self: *MatrixClient,
        req: HttpRequest,
        extra_headers: []const [2][]const u8,
    ) !HttpResponse {
        return self.sendAuthorizedRequestWithRetry(req, extra_headers, true);
    }

    pub fn sendAuthorizedRaw(
        self: *MatrixClient,
        req: HttpRequest,
        extra_headers: []const [2][]const u8,
    ) !HttpResponse {
        return self.sendAuthorizedRequest(req, extra_headers);
    }

    fn sendAuthorizedRequestWithRetry(
        self: *MatrixClient,
        req: HttpRequest,
        extra_headers: []const [2][]const u8,
        allow_refresh_retry: bool,
    ) !HttpResponse {
        var owned_token: ?[]u8 = null;
        defer if (owned_token) |token| self.allocator.free(token);

        const access_token = if (self.runtime_auth) |runtime_auth| blk: {
            owned_token = try runtime_auth.currentAccessToken();
            break :blk owned_token.?;
        } else self.access_token;
        const auth_value = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{access_token});
        defer self.allocator.free(auth_value);

        var headers: std.ArrayListUnmanaged([2][]const u8) = .empty;
        defer headers.deinit(self.allocator);
        try headers.append(self.allocator, .{ "Authorization", auth_value });
        try headers.appendSlice(self.allocator, extra_headers);
        var request = req;
        request.headers = try headers.toOwnedSlice(self.allocator);
        defer self.allocator.free(request.headers.?);
        const response = try self.sendRequest(request);
        if (!allow_refresh_retry or self.runtime_auth == null) return response;
        if (response.status != 401 and response.status != 403) return response;

        self.runtime_auth.?.refreshAccessToken(access_token) catch return response;

        self.allocator.free(response.body);
        return self.sendAuthorizedRequestWithRetry(req, extra_headers, false);
    }

    fn sendRequest(self: *MatrixClient, req: HttpRequest) !HttpResponse {
        const cfg = effectiveHttpDebugConfig();
        const has_authorization = req.headers != null and findHeader(req.headers.?, "Authorization") != null;
        if (cfg.enabled) {
            std.log.debug("{s} {s} {s}", .{ cfg.log_prefix, req.method, req.url });
            if (req.body) |body| {
                if (has_authorization) {
                    std.log.debug("{s} Request body omitted for authenticated request", .{cfg.log_prefix});
                } else {
                    const max_len = @min(body.len, cfg.max_body_len);
                    std.log.debug("{s} Request body: {s}", .{ cfg.log_prefix, body[0..max_len] });
                }
            }
        }

        const start_time = std_compat.time.milliTimestamp();
        const resp = try self.transport(self.allocator, req);
        const elapsed = std_compat.time.milliTimestamp() - start_time;

        if (cfg.enabled) {
            std.log.debug("{s} Response status: {d} ({d}ms)", .{ cfg.log_prefix, resp.status, elapsed });
            if (has_authorization) {
                std.log.debug("{s} Response body omitted for authenticated request", .{cfg.log_prefix});
            } else {
                const max_len = @min(resp.body.len, cfg.max_body_len);
                std.log.debug("{s} Response body: {s}", .{ cfg.log_prefix, resp.body[0..max_len] });
            }
        }

        return resp;
    }
};

fn expectObjectValue(value: std.json.Value) !std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => error.ExpectedJsonObject,
    };
}

fn expectArrayValue(value: std.json.Value) !std.json.Array {
    return switch (value) {
        .array => |array| array,
        else => error.ExpectedJsonArray,
    };
}

fn expectStringValue(value: std.json.Value) ![]const u8 {
    return switch (value) {
        .string => |string| string,
        else => error.ExpectedJsonString,
    };
}

fn expectIntegerValue(value: std.json.Value) !i64 {
    return switch (value) {
        .integer => |integer| integer,
        else => error.ExpectedJsonInteger,
    };
}

fn expectNonNegativeU32(value: std.json.Value) !u32 {
    const integer = try expectIntegerValue(value);
    if (integer < 0) return error.ExpectedNonNegativeJsonInteger;
    return std.math.cast(u32, integer) orelse return error.ExpectedNonNegativeJsonInteger;
}

fn parseAccountDataEvents(
    allocator: std.mem.Allocator,
    room_obj: std.json.ObjectMap,
    account_data_field: []const u8,
) ![]AccountDataEvent {
    var account_data: std.ArrayListUnmanaged(AccountDataEvent) = .empty;
    errdefer {
        for (account_data.items) |*event| event.deinit(allocator);
        account_data.deinit(allocator);
    }

    if (room_obj.get(account_data_field)) |account_data_val| {
        const account_data_obj = try expectObjectValue(account_data_val);
        if (account_data_obj.get("events")) |account_events_val| {
            const account_events = try expectArrayValue(account_events_val);
            for (account_events.items) |event| {
                const event_obj = try expectObjectValue(event);
                const event_type = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("type") orelse return error.MissingType),
                );
                errdefer allocator.free(event_type);
                const content = event_obj.get("content") orelse return error.MissingContent;
                const content_json = try std.json.Stringify.valueAlloc(allocator, content, .{});
                errdefer allocator.free(content_json);
                try account_data.append(allocator, .{
                    .event_type = event_type,
                    .content_json = content_json,
                });
            }
        }
    }

    return try account_data.toOwnedSlice(allocator);
}

fn freeToDeviceEvents(allocator: std.mem.Allocator, events: []ToDeviceEvent) void {
    for (events) |event| {
        allocator.free(event.event_type);
        allocator.free(event.sender);
        allocator.free(event.content_json);
    }
    allocator.free(events);
}

fn freeReceiptEvents(allocator: std.mem.Allocator, events: []ReceiptEvent) void {
    for (events) |*receipt| receipt.deinit(allocator);
    allocator.free(events);
}

fn freeTimelineEvents(allocator: std.mem.Allocator, events: []TimelineEvent) void {
    for (events) |*event| event.deinit(allocator);
    allocator.free(events);
}

fn freeStateEvents(allocator: std.mem.Allocator, events: []StateEvent) void {
    for (events) |*event| event.deinit(allocator);
    allocator.free(events);
}

fn freeAccountDataEvents(allocator: std.mem.Allocator, events: []AccountDataEvent) void {
    for (events) |*event| event.deinit(allocator);
    allocator.free(events);
}

fn parseReceiptEvents(
    allocator: std.mem.Allocator,
    room_id: []const u8,
    room_obj: std.json.ObjectMap,
) ![]ReceiptEvent {
    var receipts: std.ArrayListUnmanaged(ReceiptEvent) = .empty;
    errdefer {
        for (receipts.items) |*receipt| receipt.deinit(allocator);
        receipts.deinit(allocator);
    }

    const ephemeral_val = room_obj.get("ephemeral") orelse return try receipts.toOwnedSlice(allocator);
    const ephemeral_obj = try expectObjectValue(ephemeral_val);
    const events_val = ephemeral_obj.get("events") orelse return try receipts.toOwnedSlice(allocator);
    const event_items = try expectArrayValue(events_val);
    for (event_items.items) |event| {
        const event_obj = try expectObjectValue(event);
        const event_type = if (event_obj.get("type")) |value| switch (value) {
            .string => |string| string,
            else => continue,
        } else continue;
        if (!std.mem.eql(u8, event_type, "m.receipt")) continue;

        const content_val = event_obj.get("content") orelse continue;
        const content_obj = try expectObjectValue(content_val);
        var receipt_it = content_obj.iterator();
        while (receipt_it.next()) |event_entry| {
            const event_id = event_entry.key_ptr.*;
            const receipt_types_val = event_entry.value_ptr.*;
            if (receipt_types_val != .object) continue;

            var receipt_types_it = receipt_types_val.object.iterator();
            while (receipt_types_it.next()) |receipt_type_entry| {
                const receipt_type = receipt_type_entry.key_ptr.*;
                const users_val = receipt_type_entry.value_ptr.*;
                if (users_val != .object) continue;

                var users_it = users_val.object.iterator();
                while (users_it.next()) |user_entry| {
                    const user_id = user_entry.key_ptr.*;
                    const receipt_info_val = user_entry.value_ptr.*;
                    const receipt_ts: ?i64 = if (receipt_info_val == .object) blk: {
                        if (receipt_info_val.object.get("ts")) |ts_value| {
                            break :blk switch (ts_value) {
                                .integer => |integer| integer,
                                else => null,
                            };
                        }
                        break :blk null;
                    } else null;

                    const room_id_copy = try allocator.dupe(u8, room_id);
                    errdefer allocator.free(room_id_copy);
                    const event_id_copy = try allocator.dupe(u8, event_id);
                    errdefer allocator.free(event_id_copy);
                    const user_id_copy = try allocator.dupe(u8, user_id);
                    errdefer allocator.free(user_id_copy);
                    const receipt_type_copy = try allocator.dupe(u8, receipt_type);
                    errdefer allocator.free(receipt_type_copy);

                    try receipts.append(allocator, .{
                        .room_id = room_id_copy,
                        .event_id = event_id_copy,
                        .user_id = user_id_copy,
                        .receipt_type = receipt_type_copy,
                        .receipt_ts = receipt_ts,
                    });
                }
            }
        }
    }

    return try receipts.toOwnedSlice(allocator);
}

fn freeJoinedRooms(allocator: std.mem.Allocator, rooms: []JoinedRoom) void {
    for (rooms) |*room| room.deinit(allocator);
    allocator.free(rooms);
}

fn freeInvitedRooms(allocator: std.mem.Allocator, rooms: []InvitedRoom) void {
    for (rooms) |*room| room.deinit(allocator);
    allocator.free(rooms);
}

fn freeOwnedStrings(allocator: std.mem.Allocator, items: [][]u8) void {
    for (items) |item| allocator.free(item);
    allocator.free(items);
}

fn parseRoomTimelineEvents(
    allocator: std.mem.Allocator,
    room_obj: std.json.ObjectMap,
) ![]TimelineEvent {
    var timeline: std.ArrayListUnmanaged(TimelineEvent) = .empty;
    errdefer {
        for (timeline.items) |*event| event.deinit(allocator);
        timeline.deinit(allocator);
    }

    if (room_obj.get("timeline")) |timeline_val| {
        const timeline_obj = try expectObjectValue(timeline_val);
        if (timeline_obj.get("events")) |timeline_events_val| {
            const timeline_events = try expectArrayValue(timeline_events_val);
            for (timeline_events.items) |event| {
                const event_obj = try expectObjectValue(event);
                const event_id = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("event_id") orelse return error.MissingEventId),
                );
                errdefer allocator.free(event_id);
                const sender = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("sender") orelse return error.MissingSender),
                );
                errdefer allocator.free(sender);
                const event_type = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("type") orelse return error.MissingType),
                );
                errdefer allocator.free(event_type);
                const state_key: ?[]u8 = if (event_obj.get("state_key")) |sk|
                    try allocator.dupe(u8, try expectStringValue(sk))
                else
                    null;
                errdefer if (state_key) |value| allocator.free(value);
                const content_json = if (event_obj.get("content")) |content|
                    try std.json.Stringify.valueAlloc(allocator, content, .{})
                else
                    try allocator.dupe(u8, "{}");
                errdefer allocator.free(content_json);
                const origin_server_ts: i64 = if (event_obj.get("origin_server_ts")) |timestamp|
                    try expectIntegerValue(timestamp)
                else
                    0;
                try timeline.append(allocator, .{
                    .event_id = event_id,
                    .sender = sender,
                    .event_type = event_type,
                    .state_key = state_key,
                    .content_json = content_json,
                    .origin_server_ts = origin_server_ts,
                });
            }
        }
    }

    return try timeline.toOwnedSlice(allocator);
}

fn parseRoomStateEvents(
    allocator: std.mem.Allocator,
    room_obj: std.json.ObjectMap,
    state_field: []const u8,
) ![]StateEvent {
    var state: std.ArrayListUnmanaged(StateEvent) = .empty;
    errdefer {
        for (state.items) |*event| event.deinit(allocator);
        state.deinit(allocator);
    }

    if (room_obj.get(state_field)) |state_val| {
        const state_obj = try expectObjectValue(state_val);
        if (state_obj.get("events")) |state_events_val| {
            const state_events = try expectArrayValue(state_events_val);
            for (state_events.items) |event| {
                const event_obj = try expectObjectValue(event);
                const event_type = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("type") orelse return error.MissingType),
                );
                errdefer allocator.free(event_type);
                const state_key = try allocator.dupe(
                    u8,
                    if (event_obj.get("state_key")) |value| try expectStringValue(value) else "",
                );
                errdefer allocator.free(state_key);
                const content_json = if (event_obj.get("content")) |content|
                    try std.json.Stringify.valueAlloc(allocator, content, .{})
                else
                    try allocator.dupe(u8, "{}");
                errdefer allocator.free(content_json);
                try state.append(allocator, .{
                    .event_type = event_type,
                    .state_key = state_key,
                    .content_json = content_json,
                });
            }
        }
    }

    return try state.toOwnedSlice(allocator);
}

pub fn parseSyncResponse(allocator: std.mem.Allocator, body: []const u8) !SyncResult {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();
    const root = try expectObjectValue(parsed.value);
    const next_batch = try allocator.dupe(
        u8,
        try expectStringValue(root.get("next_batch") orelse return error.MissingNextBatch),
    );
    errdefer allocator.free(next_batch);

    // Parse to_device events
    var events: std.ArrayListUnmanaged(ToDeviceEvent) = .empty;
    errdefer {
        for (events.items) |ev| {
            allocator.free(ev.event_type);
            allocator.free(ev.sender);
            allocator.free(ev.content_json);
        }
        events.deinit(allocator);
    }
    if (root.get("to_device")) |to_device| {
        const to_device_obj = try expectObjectValue(to_device);
        if (to_device_obj.get("events")) |events_val| {
            const event_items = try expectArrayValue(events_val);
            for (event_items.items) |ev| {
                const event_obj = try expectObjectValue(ev);
                const ev_type = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("type") orelse return error.MissingType),
                );
                errdefer allocator.free(ev_type);
                const sender = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("sender") orelse return error.MissingSender),
                );
                errdefer allocator.free(sender);
                const sender_device: ?[]u8 = if (event_obj.get("sender_device")) |value|
                    try allocator.dupe(u8, try expectStringValue(value))
                else
                    null;
                errdefer if (sender_device) |value| allocator.free(value);
                const content = event_obj.get("content") orelse return error.MissingContent;
                const content_json = try std.json.Stringify.valueAlloc(allocator, content, .{});
                errdefer allocator.free(content_json);
                try events.append(allocator, ToDeviceEvent{
                    .event_type = ev_type,
                    .sender = sender,
                    .sender_device = sender_device,
                    .content_json = content_json,
                });
            }
        }
    }

    const account_data = try parseAccountDataEvents(allocator, root, "account_data");
    errdefer freeAccountDataEvents(allocator, account_data);

    var receipt_events: std.ArrayListUnmanaged(ReceiptEvent) = .empty;
    errdefer {
        for (receipt_events.items) |*receipt| receipt.deinit(allocator);
        receipt_events.deinit(allocator);
    }

    var joined_rooms: std.ArrayListUnmanaged(JoinedRoom) = .empty;
    errdefer {
        for (joined_rooms.items) |*jr| jr.deinit(allocator);
        joined_rooms.deinit(allocator);
    }
    var invited_rooms: std.ArrayListUnmanaged(InvitedRoom) = .empty;
    errdefer {
        for (invited_rooms.items) |*room| room.deinit(allocator);
        invited_rooms.deinit(allocator);
    }
    var left_rooms: std.ArrayListUnmanaged(LeftRoom) = .empty;
    errdefer {
        for (left_rooms.items) |*room| room.deinit(allocator);
        left_rooms.deinit(allocator);
    }
    if (root.get("rooms")) |rooms_val| {
        const rooms_obj = try expectObjectValue(rooms_val);
        if (rooms_obj.get("join")) |join_val| {
            const joined_obj = try expectObjectValue(join_val);
            var it = joined_obj.iterator();
            while (it.next()) |entry| {
                const room_id = try allocator.dupe(u8, entry.key_ptr.*);
                errdefer allocator.free(room_id);
                const room_obj = try expectObjectValue(entry.value_ptr.*);
                const owned_timeline = try parseRoomTimelineEvents(allocator, room_obj);
                errdefer freeTimelineEvents(allocator, owned_timeline);
                const owned_state = try parseRoomStateEvents(allocator, room_obj, "state");
                errdefer freeStateEvents(allocator, owned_state);
                const owned_account_data = try parseAccountDataEvents(allocator, room_obj, "account_data");
                errdefer freeAccountDataEvents(allocator, owned_account_data);
                const owned_receipts = try parseReceiptEvents(allocator, entry.key_ptr.*, room_obj);
                errdefer freeReceiptEvents(allocator, owned_receipts);

                try joined_rooms.append(allocator, JoinedRoom{
                    .room_id = room_id,
                    .timeline = owned_timeline,
                    .state = owned_state,
                    .account_data = owned_account_data,
                });
                try receipt_events.appendSlice(allocator, owned_receipts);
                allocator.free(owned_receipts);
            }
        }
        if (rooms_obj.get("invite")) |invite_val| {
            const invited_obj = try expectObjectValue(invite_val);
            var it = invited_obj.iterator();
            while (it.next()) |entry| {
                const room_id = try allocator.dupe(u8, entry.key_ptr.*);
                errdefer allocator.free(room_id);
                const room_obj = try expectObjectValue(entry.value_ptr.*);
                const owned_state = try parseRoomStateEvents(allocator, room_obj, "invite_state");
                errdefer freeStateEvents(allocator, owned_state);
                const owned_account_data = try parseAccountDataEvents(allocator, room_obj, "account_data");
                errdefer freeAccountDataEvents(allocator, owned_account_data);
                const owned_receipts = try parseReceiptEvents(allocator, entry.key_ptr.*, room_obj);
                errdefer freeReceiptEvents(allocator, owned_receipts);

                try invited_rooms.append(allocator, .{
                    .room_id = room_id,
                    .state = owned_state,
                    .account_data = owned_account_data,
                });
                try receipt_events.appendSlice(allocator, owned_receipts);
                allocator.free(owned_receipts);
            }
        }
        if (rooms_obj.get("leave")) |leave_val| {
            const left_obj = try expectObjectValue(leave_val);
            var it = left_obj.iterator();
            while (it.next()) |entry| {
                const room_id = try allocator.dupe(u8, entry.key_ptr.*);
                errdefer allocator.free(room_id);
                const room_obj = try expectObjectValue(entry.value_ptr.*);
                const owned_timeline = try parseRoomTimelineEvents(allocator, room_obj);
                errdefer freeTimelineEvents(allocator, owned_timeline);
                const owned_state = try parseRoomStateEvents(allocator, room_obj, "state");
                errdefer freeStateEvents(allocator, owned_state);
                const owned_account_data = try parseAccountDataEvents(allocator, room_obj, "account_data");
                errdefer freeAccountDataEvents(allocator, owned_account_data);
                const owned_receipts = try parseReceiptEvents(allocator, entry.key_ptr.*, room_obj);
                errdefer freeReceiptEvents(allocator, owned_receipts);

                try left_rooms.append(allocator, .{
                    .room_id = room_id,
                    .timeline = owned_timeline,
                    .state = owned_state,
                    .account_data = owned_account_data,
                });
                try receipt_events.appendSlice(allocator, owned_receipts);
                allocator.free(owned_receipts);
            }
        }
    }

    // Parse device_lists.changed
    var dlc: std.ArrayListUnmanaged([]u8) = .empty;
    errdefer {
        for (dlc.items) |uid| allocator.free(uid);
        dlc.deinit(allocator);
    }
    if (root.get("device_lists")) |dl| {
        const device_lists = try expectObjectValue(dl);
        if (device_lists.get("changed")) |changed| {
            const changed_items = try expectArrayValue(changed);
            for (changed_items.items) |uid| {
                const owned_uid = try allocator.dupe(u8, try expectStringValue(uid));
                errdefer allocator.free(owned_uid);
                try dlc.append(allocator, owned_uid);
            }
        }
    }

    // Parse OTK counts
    var otk_counts: ?OtkCounts = null;
    if (root.get("device_one_time_keys_count")) |otkc| {
        const counts_obj = try expectObjectValue(otkc);
        var counts = OtkCounts{};
        if (counts_obj.get("curve25519")) |v| counts.curve25519 = try expectNonNegativeU32(v);
        if (counts_obj.get("signed_curve25519")) |v| counts.signed_curve25519 = try expectNonNegativeU32(v);
        otk_counts = counts;
    }

    const owned_events = try events.toOwnedSlice(allocator);
    errdefer freeToDeviceEvents(allocator, owned_events);

    const owned_receipt_events = try receipt_events.toOwnedSlice(allocator);
    errdefer freeReceiptEvents(allocator, owned_receipt_events);

    const owned_joined_rooms = try joined_rooms.toOwnedSlice(allocator);
    errdefer freeJoinedRooms(allocator, owned_joined_rooms);

    const owned_invited_rooms = try invited_rooms.toOwnedSlice(allocator);
    errdefer freeInvitedRooms(allocator, owned_invited_rooms);

    const owned_left_rooms = try left_rooms.toOwnedSlice(allocator);
    errdefer freeJoinedRooms(allocator, owned_left_rooms);

    const owned_device_lists_changed = try dlc.toOwnedSlice(allocator);
    errdefer freeOwnedStrings(allocator, owned_device_lists_changed);

    return SyncResult{
        .next_batch = next_batch,
        .to_device_events = owned_events,
        .receipt_events = owned_receipt_events,
        .account_data = account_data,
        .joined_rooms = owned_joined_rooms,
        .invited_rooms = owned_invited_rooms,
        .left_rooms = owned_left_rooms,
        .device_lists_changed = owned_device_lists_changed,
        .otk_counts = otk_counts,
    };
}

fn parseRoomMessages(allocator: std.mem.Allocator, body: []const u8) !RoomMessagesResult {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();
    const root = try expectObjectValue(parsed.value);
    const start = try allocator.dupe(u8, try expectStringValue(root.get("start") orelse return error.MissingStart));
    errdefer allocator.free(start);
    const end: ?[]u8 = if (root.get("end")) |e|
        try allocator.dupe(u8, try expectStringValue(e))
    else
        null;
    errdefer if (end) |e| allocator.free(e);
    var chunk: std.ArrayListUnmanaged(TimelineEvent) = .empty;
    errdefer {
        for (chunk.items) |*ev| ev.deinit(allocator);
        chunk.deinit(allocator);
    }
    if (root.get("chunk")) |arr| {
        const chunk_items = try expectArrayValue(arr);
        for (chunk_items.items) |ev| {
            const evo = try expectObjectValue(ev);
            const event_id = try allocator.dupe(
                u8,
                try expectStringValue(evo.get("event_id") orelse return error.MissingEventId),
            );
            errdefer allocator.free(event_id);
            const sndr = try allocator.dupe(
                u8,
                try expectStringValue(evo.get("sender") orelse return error.MissingSender),
            );
            errdefer allocator.free(sndr);
            const et = try allocator.dupe(
                u8,
                try expectStringValue(evo.get("type") orelse return error.MissingType),
            );
            errdefer allocator.free(et);
            const state_key: ?[]u8 = if (evo.get("state_key")) |sk|
                try allocator.dupe(u8, try expectStringValue(sk))
            else
                null;
            errdefer if (state_key) |value| allocator.free(value);
            const cj = if (evo.get("content")) |c|
                try std.json.Stringify.valueAlloc(allocator, c, .{})
            else
                try allocator.dupe(u8, "{}");
            errdefer allocator.free(cj);
            const ts: i64 = if (evo.get("origin_server_ts")) |ts_v|
                try expectIntegerValue(ts_v)
            else
                0;
            try chunk.append(allocator, TimelineEvent{
                .event_id = event_id,
                .sender = sndr,
                .event_type = et,
                .state_key = state_key,
                .content_json = cj,
                .origin_server_ts = ts,
            });
        }
    }
    return RoomMessagesResult{
        .start = start,
        .end = end,
        .chunk = try chunk.toOwnedSlice(allocator),
    };
}

fn parseRoomMembers(allocator: std.mem.Allocator, body: []const u8) ![]RoomMember {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();
    const root = try expectObjectValue(parsed.value);
    var members: std.ArrayListUnmanaged(RoomMember) = .empty;
    errdefer {
        for (members.items) |*m| m.deinit(allocator);
        members.deinit(allocator);
    }
    if (root.get("chunk")) |arr| {
        const chunk_items = try expectArrayValue(arr);
        for (chunk_items.items) |ev| {
            const evo = try expectObjectValue(ev);
            const uid = try allocator.dupe(
                u8,
                try expectStringValue(evo.get("state_key") orelse return error.MissingStateKey),
            );
            errdefer allocator.free(uid);
            const content = try expectObjectValue(evo.get("content") orelse return error.MissingContent);
            const membership = try allocator.dupe(
                u8,
                try expectStringValue(content.get("membership") orelse return error.MissingMembership),
            );
            errdefer allocator.free(membership);
            const display_name: ?[]u8 = if (content.get("displayname")) |dn|
                try allocator.dupe(u8, try expectStringValue(dn))
            else
                null;
            errdefer if (display_name) |dn| allocator.free(dn);
            try members.append(allocator, RoomMember{
                .user_id = uid,
                .membership = membership,
                .display_name = display_name,
            });
        }
    }
    return try members.toOwnedSlice(allocator);
}

fn mockSyncTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    _ = req;
    const json =
        \\{"next_batch":"s1_token","to_device":{"events":[
        \\  {"type":"x.unseal.task","sender":"@agent:example.com","sender_device":"DEVICE2",
        \\   "content":{"task_id":"task-001","capability":"shell"}}
        \\]},"rooms":{"join":{}},"device_lists":{}}
    ;
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, json),
    };
}

fn mockSendTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "PUT",
        "https://hs.example.com/_matrix/client/v3/sendToDevice/x.unseal.result%2Fchild/txn%20001",
        "tok",
    );
    if (req.body == null or std.mem.indexOf(u8, req.body.?, "messages") == null)
        return error.MissingMessages;
    try expectContentTypeJson(req);
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{}"),
    };
}

fn mockSendRoomEventTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "PUT",
        "https://hs.example.com/_matrix/client/v3/rooms/%21test%3Ahs/send/m.room.message%2Fcustom/txn%201",
        "tok",
    );
    try expectContentTypeJson(req);
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"event_id\":\"$abc\"}"),
    };
}

fn mockUploadKeysTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "POST",
        "https://hs.example.com/_matrix/client/v3/keys/upload",
        "tok",
    );
    if (req.body == null) return error.MissingBody;
    if (std.mem.indexOf(u8, req.body.?, "\"device_keys\"") == null) return error.MissingDeviceKeys;
    if (std.mem.indexOf(u8, req.body.?, "\"one_time_keys\"") == null) return error.MissingOneTimeKeys;
    try expectContentTypeJson(req);
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{}"),
    };
}

fn mockQueryKeysTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "POST",
        "https://hs.example.com/_matrix/client/v3/keys/query",
        "tok",
    );
    if (req.body == null) return error.MissingBody;
    if (std.mem.indexOf(u8, req.body.?, "\"device_keys\"") == null) return error.MissingDeviceKeys;
    try expectContentTypeJson(req);
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"device_keys\":{\"@alice:hs\":{\"DEV\":{\"user_id\":\"@alice:hs\"}}}}"),
    };
}

fn mockGetRoomKeyBackupVersionTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/room_keys/version",
        "tok",
    );
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"version\":\"3\"}"),
    };
}

fn mockMissingRoomKeyBackupVersionTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/room_keys/version",
        "tok",
    );
    return HttpResponse{
        .status = 404,
        .body = try allocator.dupe(u8, "{}"),
    };
}

fn mockFailedRoomKeyBackupVersionTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/room_keys/version",
        "tok",
    );
    return HttpResponse{
        .status = 500,
        .body = try allocator.dupe(u8, "{\"errcode\":\"M_UNKNOWN\"}"),
    };
}

fn mockGetRoomKeyBackupKeysTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/room_keys/keys?version=v%201%2F2%3F",
        "tok",
    );
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"rooms\":{}}"),
    };
}

fn mockPutRoomKeyBackupKeyTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "PUT",
        "https://hs.example.com/_matrix/client/v3/room_keys/keys/%21room%3Ahs/sess%2F1%3F?version=v%201%2F2%3F",
        "tok",
    );
    try expectContentTypeJson(req);
    if (req.body == null) return error.MissingBody;
    try std.testing.expectEqualStrings("{\"first_message_index\":1}", req.body.?);
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"etag\":\"ok\"}"),
    };
}

fn mockCreateRoomKeyBackupVersionTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "POST",
        "https://hs.example.com/_matrix/client/v3/room_keys/version",
        "tok",
    );
    try expectContentTypeJson(req);
    if (req.body == null) return error.MissingBody;
    try std.testing.expectEqualStrings(
        "{\"algorithm\":\"m.megolm_backup.v1.curve25519-aes-sha2\",\"auth_data\":{\"public_key\":\"abc\"}}",
        req.body.?,
    );
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"version\":\"3\"}"),
    };
}

fn mockWhoamiTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/account/whoami",
        "tok",
    );
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"user_id\":\"@alice:hs\"}"),
    };
}

fn mockSyncWithRoomsTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/sync?timeout=30000&since=s%20token%2Fwith%3Fchars",
        "tok",
    );
    const json =
        \\{"next_batch":"s2","rooms":{"join":{"!r:hs":{
        \\  "timeline":{"events":[
        \\    {"event_id":"$e1","type":"m.room.message","sender":"@a:hs",
        \\     "content":{"msgtype":"m.text","body":"hi"},"origin_server_ts":1000}
        \\  ]},
        \\  "state":{"events":[
        \\    {"type":"m.room.member","state_key":"@a:hs","content":{"membership":"join"}}
        \\  ]}}},"invite":{"!i:hs":{
        \\  "invite_state":{"events":[
        \\    {"type":"m.room.member","state_key":"@b:hs","content":{"membership":"invite"}}
        \\  ]}}},"leave":{"!l:hs":{
        \\  "timeline":{"events":[
        \\    {"event_id":"$e2","type":"m.room.member","sender":"@a:hs","state_key":"@a:hs","content":{"membership":"leave"},"origin_server_ts":2000}
        \\  ]},
        \\  "state":{"events":[
        \\    {"type":"m.room.member","state_key":"@a:hs","content":{"membership":"leave"}}
        \\  ]}}}},"device_lists":{"changed":["@b:hs"]},
        \\  "device_one_time_keys_count":{"signed_curve25519":3}}
    ;
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, json),
    };
}

fn mockRoomMessagesTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/rooms/%21room%3Ahs/messages?dir=b&limit=10&from=t%20token%2F123",
        "tok",
    );
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8,
            \\{"start":"t123","end":"t122","chunk":[{"event_id":"$m1","sender":"@alice:hs","type":"m.room.message","content":{"body":"hi"},"origin_server_ts":42}]}
        ),
    };
}

fn mockRoomMessagesErrorTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/rooms/%21room%3Ahs/messages?dir=b&limit=10",
        "tok",
    );
    return HttpResponse{
        .status = 500,
        .body = try allocator.dupe(u8, "{\"errcode\":\"M_UNKNOWN\"}"),
    };
}

fn mockRoomMembersTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/rooms/%21room%3Ahs/members",
        "tok",
    );
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8,
            \\{"chunk":[{"state_key":"@alice:hs","content":{"membership":"join","displayname":"Alice"}},{"state_key":"@bob:hs","content":{"membership":"invite"}}]}
        ),
    };
}

fn mockJoinedRoomsTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/joined_rooms",
        "tok",
    );
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"joined_rooms\":[\"!a:hs\",\"!b:hs\"]}"),
    };
}

fn mockEmptyJoinedRoomsTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/joined_rooms",
        "tok",
    );
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"joined_rooms\":[]}"),
    };
}

fn mockCreateDirectMessageRoomTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "POST",
        "https://hs.example.com/_matrix/client/v3/createRoom",
        "tok",
    );
    if (req.body == null) return error.MissingBody;
    try expectContentTypeJson(req);
    if (std.mem.indexOf(u8, req.body.?, "\"is_direct\":true") == null) return error.MissingDirectFlag;
    if (std.mem.indexOf(u8, req.body.?, "\"preset\":\"trusted_private_chat\"") == null) return error.MissingPreset;
    if (std.mem.indexOf(u8, req.body.?, "\"invite\":[\"@alice:hs\"]") == null) return error.MissingInvite;
    if (std.mem.indexOf(u8, req.body.?, "\"type\":\"m.room.encryption\"") == null) return error.MissingEncryptionState;
    if (std.mem.indexOf(u8, req.body.?, "\"algorithm\":\"m.megolm.v1.aes-sha2\"") == null) return error.MissingEncryptionAlgorithm;
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"room_id\":\"!dm:hs\"}"),
    };
}

fn mockCreateDirectMessageRoomMissingRoomIdTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "POST",
        "https://hs.example.com/_matrix/client/v3/createRoom",
        "tok",
    );
    try expectContentTypeJson(req);
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"creator\":\"@local:hs\"}"),
    };
}

fn mockCreateDirectMessageRoomErrorTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "POST",
        "https://hs.example.com/_matrix/client/v3/createRoom",
        "tok",
    );
    try expectContentTypeJson(req);
    return HttpResponse{
        .status = 403,
        .body = try allocator.dupe(u8, "{\"errcode\":\"M_FORBIDDEN\"}"),
    };
}

fn mockClaimKeysTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "POST",
        "https://hs.example.com/_matrix/client/v3/keys/claim",
        "tok",
    );
    if (req.body == null) return error.MissingBody;
    if (std.mem.indexOf(u8, req.body.?, "\"one_time_keys\"") == null) return error.MissingOneTimeKeys;
    try expectContentTypeJson(req);
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"one_time_keys\":{\"@alice:hs\":{\"DEV\":{\"signed_curve25519:AAAA\":{}}}}}"),
    };
}

fn mockWrappedFirstTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/sync?timeout=1",
        "tok",
    );
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"next_batch\":\"first\",\"rooms\":{\"join\":{}},\"device_lists\":{}}"),
    };
}

fn mockWrappedSecondTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/sync?timeout=1",
        "tok",
    );
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"next_batch\":\"second\",\"rooms\":{\"join\":{}},\"device_lists\":{}}"),
    };
}

fn mockMalformedSyncTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/sync?timeout=30000",
        "tok",
    );
    // Regression: malformed /sync payloads must return explicit parse errors instead of trapping.
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"next_batch\":123,\"rooms\":{\"join\":{}},\"device_lists\":{}}"),
    };
}

fn mockSyncNegativeOtkCountTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/sync?timeout=30000",
        "tok",
    );
    // Regression: negative OTK counts must return an explicit parse error instead of trapping.
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(
            u8,
            "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{}},\"device_lists\":{},\"device_one_time_keys_count\":{\"curve25519\":-1}}",
        ),
    };
}

fn mockSyncBadDeviceListsChangedTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/sync?timeout=30000",
        "tok",
    );
    // Regression: malformed device_lists.changed entries must return an explicit parse error.
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(
            u8,
            "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{}},\"device_lists\":{\"changed\":[123]}}",
        ),
    };
}

fn mockSyncBadTimelineEventsTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/sync?timeout=30000",
        "tok",
    );
    // Regression: malformed timeline event shapes must return an explicit parse error.
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(
            u8,
            "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{\"!r:hs\":{\"timeline\":{\"events\":[123]}}}},\"device_lists\":{}}",
        ),
    };
}

fn mockSyncBadToDeviceEventTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/sync?timeout=30000",
        "tok",
    );
    // Regression: malformed to_device event shapes must return an explicit parse error.
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(
            u8,
            "{\"next_batch\":\"s1\",\"to_device\":{\"events\":[123]},\"rooms\":{\"join\":{}},\"device_lists\":{}}",
        ),
    };
}

fn mockSyncBadStateEventsTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try expectAuthorizedRequest(
        req,
        "GET",
        "https://hs.example.com/_matrix/client/v3/sync?timeout=30000",
        "tok",
    );
    // Regression: malformed state event shapes must return an explicit parse error.
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(
            u8,
            "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{\"!r:hs\":{\"state\":{\"events\":[123]}}}},\"device_lists\":{}}",
        ),
    };
}

const RetryScenario = enum {
    refresh_succeeds,
    second_request_forbidden,
    refresh_fails,
};

const RetryCaptureState = struct {
    allocator: std.mem.Allocator,
    scenario: RetryScenario,
    matrix_calls: usize = 0,
    refresh_calls: usize = 0,
};

var retry_capture_state: ?*RetryCaptureState = null;

fn retryMatrixTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    const state = retry_capture_state orelse return error.MissingRetryCaptureState;

    state.matrix_calls += 1;
    try std.testing.expectEqualStrings("GET", req.method);
    try std.testing.expectEqualStrings("https://hs.example.com/_matrix/client/v3/account/whoami", req.url);

    const auth_value = findHeader(req.headers.?, "Authorization") orelse return error.MissingAuthorization;
    if (state.matrix_calls == 1) {
        try std.testing.expectEqualStrings("Bearer old_tok", auth_value);
        return .{
            .status = 401,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    try std.testing.expectEqualStrings("Bearer fresh_tok", auth_value);
    return .{
        .status = if (state.scenario == .second_request_forbidden) 403 else 200,
        .body = if (state.scenario == .second_request_forbidden)
            try allocator.dupe(u8, "{}")
        else
            try allocator.dupe(u8, "{\"user_id\":\"@alice:hs\"}"),
    };
}

fn retryRefreshTransport(allocator: std.mem.Allocator, req: setup_mod.HttpRequest) anyerror!setup_mod.HttpResponse {
    const state = retry_capture_state orelse return error.MissingRetryCaptureState;

    state.refresh_calls += 1;
    try std.testing.expectEqualStrings("POST", req.method);
    try std.testing.expect(std.mem.indexOf(u8, req.url, "/oauth2/device-session/exchange") != null);
    try std.testing.expect(req.body != null);
    try std.testing.expect(std.mem.indexOf(u8, req.body.?, "dst_123") != null);

    return .{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"access_token\":\"fresh_tok\",\"expires_in\":300}"),
    };
}

fn parseSyncResponseAllocationTest(allocator: std.mem.Allocator) !void {
    const body =
        \\{"next_batch":"s-alloc",
        \\ "to_device":{"events":[
        \\   {"type":"m.test","sender":"@alice:hs","content":{"k":"v"}}
        \\ ]},
        \\ "rooms":{"join":{"!r:hs":{
        \\   "timeline":{"events":[
        \\     {"event_id":"$e1","type":"m.room.member","sender":"@alice:hs","state_key":"@alice:hs","content":{"membership":"join"},"origin_server_ts":1}
        \\   ]},
        \\   "state":{"events":[
        \\     {"type":"m.room.member","state_key":"@alice:hs","content":{"membership":"join"}}
        \\   ]}
        \\ }}},
        \\ "device_lists":{"changed":["@bob:hs"]},
        \\ "device_one_time_keys_count":{"signed_curve25519":1}}
    ;
    const result = try parseSyncResponse(allocator, body);
    defer result.deinit(allocator);
}

fn getJoinedRoomsAllocationTest(allocator: std.mem.Allocator) !void {
    var client = MatrixClient.init(allocator, "https://hs.example.com", "tok", "DEV", mockJoinedRoomsTransport);
    defer client.deinit();

    const rooms = try client.getJoinedRooms();
    defer {
        for (rooms) |room_id| allocator.free(room_id);
        allocator.free(rooms);
    }
}

fn expectAuthorizedRequest(req: HttpRequest, expected_method: []const u8, expected_url: []const u8, expected_token: []const u8) !void {
    if (!std.mem.eql(u8, req.method, expected_method)) return error.UnexpectedMethod;
    if (!std.mem.eql(u8, req.url, expected_url)) return error.UnexpectedUrl;
    if (std.mem.indexOf(u8, req.url, "access_token=") != null) return error.AccessTokenLeakedInUrl;
    if (req.headers == null) return error.MissingHeaders;
    const auth_value = findHeader(req.headers.?, "Authorization") orelse return error.MissingAuthorization;
    var expected_auth: [256]u8 = undefined;
    const expected = try std.fmt.bufPrint(&expected_auth, "Bearer {s}", .{expected_token});
    if (!std.mem.eql(u8, auth_value, expected)) return error.UnexpectedAuthorization;
}

fn expectContentTypeJson(req: HttpRequest) !void {
    if (req.headers == null) return error.MissingHeaders;
    const content_type = findHeader(req.headers.?, "Content-Type") orelse return error.MissingContentType;
    if (!std.mem.eql(u8, content_type, "application/json")) return error.UnexpectedHeaderValue;
}

fn findHeader(headers: [][2][]const u8, name: []const u8) ?[]const u8 {
    for (headers) |header| {
        if (std.mem.eql(u8, header[0], name)) return header[1];
    }
    return null;
}

test "MatrixClient.init and deinit no leaks" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncTransport);
    defer client.deinit();
    try std.testing.expect(client.runtime_auth == null);
}

test "MatrixClient.sync parses to_device events" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncTransport);
    defer client.deinit();

    const result = try client.sync(null, 30_000);
    defer result.deinit(alloc);

    try std.testing.expectEqualStrings("s1_token", result.next_batch);
    try std.testing.expectEqual(@as(usize, 1), result.to_device_events.len);
    try std.testing.expectEqualStrings("x.unseal.task", result.to_device_events[0].event_type);
    try std.testing.expectEqualStrings("DEVICE2", result.to_device_events[0].sender_device.?);
}

test "MatrixClient.sendToDevice calls transport with correct URL" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSendTransport);
    defer client.deinit();
    try client.sendToDevice("x.unseal.result/child", "txn 001", "{\"@u:hs\":{\"DEV\":{}}}");
}

test "MatrixClient.sendRoomEvent returns event_id" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSendRoomEventTransport);
    defer client.deinit();
    const eid = try client.sendRoomEvent("!test:hs", "m.room.message/custom", "{}", "txn 1");
    defer alloc.free(eid);
    try std.testing.expectEqualStrings("$abc", eid);
}

test "MatrixClient.uploadKeys sends POST to keys/upload" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockUploadKeysTransport);
    defer client.deinit();
    try client.uploadKeys("{\"alg\":\"ed25519\"}", "{\"signed_curve25519\":{\"DEV\":\"abc\"}}");
}

test "MatrixClient.queryKeys returns raw response body" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockQueryKeysTransport);
    defer client.deinit();
    const body = try client.queryKeys("{\"@alice:hs\":{}}");
    defer alloc.free(body);
    try std.testing.expect(std.mem.indexOf(u8, body, "\"@alice:hs\"") != null);
}

test "MatrixClient.getRoomKeyBackupVersion calls latest backup endpoint" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockGetRoomKeyBackupVersionTransport);
    defer client.deinit();

    const body = try client.getRoomKeyBackupVersion();
    defer alloc.free(body);

    try std.testing.expectEqualStrings("{\"version\":\"3\"}", body);
}

test "MatrixClient.getRoomKeyBackupVersion distinguishes missing from failed response" {
    const alloc = std.testing.allocator;

    var missing_client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockMissingRoomKeyBackupVersionTransport);
    defer missing_client.deinit();
    try std.testing.expectError(error.RoomKeyBackupVersionUnavailable, missing_client.getRoomKeyBackupVersion());

    var failed_client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockFailedRoomKeyBackupVersionTransport);
    defer failed_client.deinit();
    try std.testing.expectError(error.RoomKeyBackupVersionRequestFailed, failed_client.getRoomKeyBackupVersion());
}

test "MatrixClient.getRoomKeyBackupKeys calls backup keys endpoint with encoded version" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockGetRoomKeyBackupKeysTransport);
    defer client.deinit();

    const body = try client.getRoomKeyBackupKeys("v 1/2?");
    defer alloc.free(body);

    try std.testing.expectEqualStrings("{\"rooms\":{}}", body);
}

test "MatrixClient.putRoomKeyBackupKey stores one session in backup version" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockPutRoomKeyBackupKeyTransport);
    defer client.deinit();

    const body = try client.putRoomKeyBackupKey("!room:hs", "sess/1?", "v 1/2?", "{\"first_message_index\":1}");
    defer alloc.free(body);

    try std.testing.expectEqualStrings("{\"etag\":\"ok\"}", body);
}

test "MatrixClient.createRoomKeyBackupVersion posts auth data payload" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockCreateRoomKeyBackupVersionTransport);
    defer client.deinit();

    const body = try client.createRoomKeyBackupVersion("{\"public_key\":\"abc\"}");
    defer alloc.free(body);

    try std.testing.expectEqualStrings("{\"version\":\"3\"}", body);
}

test "MatrixClient.whoami returns user_id" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockWhoamiTransport);
    defer client.deinit();
    const result = try client.whoami();
    defer result.deinit(alloc);
    try std.testing.expectEqualStrings("@alice:hs", result.user_id);
    try std.testing.expect(result.device_id == null);
}

test "MatrixClient retries once after runtime auth refresh on 401" {
    const alloc = std.testing.allocator;
    var state = RetryCaptureState{
        .allocator = alloc,
        .scenario = .refresh_succeeds,
    };
    retry_capture_state = &state;
    defer retry_capture_state = null;

    var auth = try runtime_auth_mod.RuntimeAuth.initOwned(alloc, .{
        .homeserver = "https://hs.example.com",
        .user_id = "@alice:hs",
        .device_id = "DEV",
        .access_token = "old_tok",
        .device_session_token = "dst_123",
        .issuer = "https://issuer.example.com",
        .transport = retryRefreshTransport,
    });
    defer auth.deinit();

    var client = MatrixClient.init(alloc, "https://hs.example.com", "old_tok", "DEV", retryMatrixTransport);
    defer client.deinit();
    client.runtime_auth = &auth;

    const result = try client.whoami();
    defer result.deinit(alloc);

    try std.testing.expectEqualStrings("@alice:hs", result.user_id);
    try std.testing.expectEqual(@as(usize, 2), state.matrix_calls);
    try std.testing.expectEqual(@as(usize, 1), state.refresh_calls);
}

test "MatrixClient retries at most once after runtime auth refresh" {
    const alloc = std.testing.allocator;
    var state = RetryCaptureState{
        .allocator = alloc,
        .scenario = .second_request_forbidden,
    };
    retry_capture_state = &state;
    defer retry_capture_state = null;

    var auth = try runtime_auth_mod.RuntimeAuth.initOwned(alloc, .{
        .homeserver = "https://hs.example.com",
        .user_id = "@alice:hs",
        .device_id = "DEV",
        .access_token = "old_tok",
        .device_session_token = "dst_123",
        .issuer = "https://issuer.example.com",
        .transport = retryRefreshTransport,
    });
    defer auth.deinit();

    var client = MatrixClient.init(alloc, "https://hs.example.com", "old_tok", "DEV", retryMatrixTransport);
    defer client.deinit();
    client.runtime_auth = &auth;

    try std.testing.expectError(error.WhoamiFailed, client.whoami());
    try std.testing.expectEqual(@as(usize, 2), state.matrix_calls);
    try std.testing.expectEqual(@as(usize, 1), state.refresh_calls);
}

test "MatrixClient returns original auth error when runtime auth refresh fails" {
    const alloc = std.testing.allocator;
    var state = RetryCaptureState{
        .allocator = alloc,
        .scenario = .refresh_fails,
    };
    retry_capture_state = &state;
    defer retry_capture_state = null;

    var auth = try runtime_auth_mod.RuntimeAuth.initOwned(alloc, .{
        .homeserver = "https://hs.example.com",
        .user_id = "@alice:hs",
        .device_id = "DEV",
        .access_token = "old_tok",
        .device_session_token = null,
        .issuer = "https://issuer.example.com",
        .transport = retryRefreshTransport,
    });
    defer auth.deinit();

    var client = MatrixClient.init(alloc, "https://hs.example.com", "old_tok", "DEV", retryMatrixTransport);
    defer client.deinit();
    client.runtime_auth = &auth;

    try std.testing.expectError(error.WhoamiFailed, client.whoami());
    try std.testing.expectEqual(@as(usize, 1), state.matrix_calls);
    try std.testing.expectEqual(@as(usize, 0), state.refresh_calls);
}

test "MatrixClient.sync parses joined, invited, and left rooms" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncWithRoomsTransport);
    defer client.deinit();
    const result = try client.sync("s token/with?chars", 30_000);
    defer result.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms.len);
    try std.testing.expectEqualStrings("!r:hs", result.joined_rooms[0].room_id);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms[0].timeline.len);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms[0].state.len);
    try std.testing.expectEqualStrings("m.room.member", result.joined_rooms[0].state[0].event_type);
    try std.testing.expect(std.mem.indexOf(u8, result.joined_rooms[0].state[0].content_json, "\"membership\":\"join\"") != null);
    try std.testing.expectEqual(@as(usize, 1), result.invited_rooms.len);
    try std.testing.expectEqualStrings("!i:hs", result.invited_rooms[0].room_id);
    try std.testing.expectEqual(@as(usize, 1), result.invited_rooms[0].state.len);
    try std.testing.expectEqual(@as(usize, 1), result.left_rooms.len);
    try std.testing.expectEqualStrings("!l:hs", result.left_rooms[0].room_id);
    try std.testing.expectEqual(@as(usize, 1), result.left_rooms[0].timeline.len);
    try std.testing.expectEqual(@as(usize, 1), result.device_lists_changed.len);
    try std.testing.expectEqualStrings("@b:hs", result.device_lists_changed[0]);
    try std.testing.expect(result.otk_counts != null);
    try std.testing.expectEqual(@as(?u32, 3), result.otk_counts.?.signed_curve25519);
}

test "MatrixClient.getRoomMessages parses chunk" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockRoomMessagesTransport);
    defer client.deinit();

    const result = try client.getRoomMessages("!room:hs", "t token/123", 10);
    defer result.deinit(alloc);

    try std.testing.expectEqualStrings("t123", result.start);
    try std.testing.expectEqualStrings("t122", result.end.?);
    try std.testing.expectEqual(@as(usize, 1), result.chunk.len);
    try std.testing.expectEqualStrings("$m1", result.chunk[0].event_id);
    try std.testing.expectEqual(@as(i64, 42), result.chunk[0].origin_server_ts);
    try std.testing.expect(result.chunk[0].state_key == null);
}

test "MatrixClient.sync preserves timeline state_key for state events" {
    const alloc = std.testing.allocator;
    const body =
        \\{"next_batch":"s1","rooms":{"join":{"!r:hs":{"timeline":{"events":[
        \\  {"event_id":"$e1","sender":"@alice:hs","type":"m.room.member","state_key":"@alice:hs","content":{"membership":"join"},"origin_server_ts":1}
        \\]},"state":{"events":[]}}}},"device_lists":{}}
    ;
    const result = try parseSyncResponse(alloc, body);
    defer result.deinit(alloc);

    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms.len);
    try std.testing.expectEqualStrings("@alice:hs", result.joined_rooms[0].timeline[0].state_key.?);
}

test "MatrixClient.getRoomMessages preserves timeline state_key for state events" {
    const alloc = std.testing.allocator;
    const body =
        \\{"start":"s1","chunk":[
        \\  {"event_id":"$e1","sender":"@alice:hs","type":"m.room.member","state_key":"@alice:hs","content":{"membership":"join"},"origin_server_ts":1}
        \\]}
    ;
    const result = try parseRoomMessages(alloc, body);
    defer result.deinit(alloc);

    try std.testing.expectEqual(@as(usize, 1), result.chunk.len);
    try std.testing.expectEqualStrings("@alice:hs", result.chunk[0].state_key.?);
}

test "MatrixClient.getRoomMessages returns explicit error on non-200" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockRoomMessagesErrorTransport);
    defer client.deinit();

    try std.testing.expectError(error.GetMessagesFailed, client.getRoomMessages("!room:hs", null, 10));
}

test "MatrixClient.getRoomMembers parses members" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockRoomMembersTransport);
    defer client.deinit();

    const members = try client.getRoomMembers("!room:hs");
    defer {
        for (members) |member| member.deinit(alloc);
        alloc.free(members);
    }

    try std.testing.expectEqual(@as(usize, 2), members.len);
    try std.testing.expectEqualStrings("@alice:hs", members[0].user_id);
    try std.testing.expectEqualStrings("join", members[0].membership);
    try std.testing.expectEqualStrings("Alice", members[0].display_name.?);
    try std.testing.expectEqualStrings("@bob:hs", members[1].user_id);
    try std.testing.expect(members[1].display_name == null);
}

test "MatrixClient.getJoinedRooms returns owned room ids" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockJoinedRoomsTransport);
    defer client.deinit();

    const rooms = try client.getJoinedRooms();
    defer {
        for (rooms) |room_id| alloc.free(room_id);
        alloc.free(rooms);
    }

    try std.testing.expectEqual(@as(usize, 2), rooms.len);
    try std.testing.expectEqualStrings("!a:hs", rooms[0]);
    try std.testing.expectEqualStrings("!b:hs", rooms[1]);
}

test "MatrixClient.getJoinedRooms empty result still returns owned slice" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockEmptyJoinedRoomsTransport);
    defer client.deinit();

    const rooms = try client.getJoinedRooms();
    defer alloc.free(rooms);

    try std.testing.expectEqual(@as(usize, 0), rooms.len);
}

test "MatrixClient.createDirectMessageRoom returns owned room id" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockCreateDirectMessageRoomTransport);
    defer client.deinit();

    const room_id = try client.createDirectMessageRoom("@alice:hs");
    defer alloc.free(room_id);

    try std.testing.expectEqualStrings("!dm:hs", room_id);
}

test "MatrixClient.createDirectMessageRoom returns explicit error when response omits room_id" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockCreateDirectMessageRoomMissingRoomIdTransport);
    defer client.deinit();

    try std.testing.expectError(error.MissingRoomId, client.createDirectMessageRoom("@alice:hs"));
}

test "MatrixClient.createDirectMessageRoom returns explicit error on non-200" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockCreateDirectMessageRoomErrorTransport);
    defer client.deinit();

    try std.testing.expectError(error.CreateRoomFailed, client.createDirectMessageRoom("@alice:hs"));
}

test "MatrixClient.claimKeys returns raw response body" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockClaimKeysTransport);
    defer client.deinit();

    const body = try client.claimKeys("{\"@alice:hs\":{\"DEV\":\"signed_curve25519\"}}");
    defer alloc.free(body);

    try std.testing.expect(std.mem.indexOf(u8, body, "\"one_time_keys\"") != null);
}

test "wrapTransport keeps each client bound to its own transport" {
    const alloc = std.testing.allocator;
    configureHttpDebug(.{ .enabled = true });
    defer configureHttpDebug(.{});

    var first_client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", wrapTransport(mockWrappedFirstTransport));
    defer first_client.deinit();
    var second_client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", wrapTransport(mockWrappedSecondTransport));
    defer second_client.deinit();

    const first = try first_client.sync(null, 1);
    defer first.deinit(alloc);
    const second = try second_client.sync(null, 1);
    defer second.deinit(alloc);

    try std.testing.expectEqualStrings("first", first.next_batch);
    try std.testing.expectEqualStrings("second", second.next_batch);
}

test "http debug logging alias stays in sync with config helpers" {
    http_debug_logging_enabled = false;
    enableHttpDebugLogging();
    try std.testing.expect(http_debug_logging_enabled);
    disableHttpDebugLogging();
    try std.testing.expect(!http_debug_logging_enabled);
    configureHttpDebug(.{ .enabled = true });
    try std.testing.expect(http_debug_logging_enabled);
    configureHttpDebug(.{ .enabled = false });
    try std.testing.expect(!http_debug_logging_enabled);
}

test "http debug logging direct alias write changes effective logging state" {
    configureHttpDebug(.{ .enabled = false });
    http_debug_logging_enabled = true;
    try std.testing.expect(isHttpDebugEnabled());

    configureHttpDebug(.{ .enabled = true });
    http_debug_logging_enabled = false;
    try std.testing.expect(!isHttpDebugEnabled());
}

test "MatrixClient.sync returns explicit error for malformed next_batch" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockMalformedSyncTransport);
    defer client.deinit();

    try std.testing.expectError(error.ExpectedJsonString, client.sync(null, 30_000));
}

test "MatrixClient.sync returns explicit error for negative OTK count" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncNegativeOtkCountTransport);
    defer client.deinit();

    try std.testing.expectError(error.ExpectedNonNegativeJsonInteger, client.sync(null, 30_000));
}

test "MatrixClient.sync returns explicit error for malformed device_lists changed element" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncBadDeviceListsChangedTransport);
    defer client.deinit();

    try std.testing.expectError(error.ExpectedJsonString, client.sync(null, 30_000));
}

test "MatrixClient.sync returns explicit error for malformed timeline event shape" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncBadTimelineEventsTransport);
    defer client.deinit();

    try std.testing.expectError(error.ExpectedJsonObject, client.sync(null, 30_000));
}

test "MatrixClient.sync returns explicit error for malformed to_device event shape" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncBadToDeviceEventTransport);
    defer client.deinit();

    try std.testing.expectError(error.ExpectedJsonObject, client.sync(null, 30_000));
}

test "MatrixClient.sync returns explicit error for malformed state event shape" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncBadStateEventsTransport);
    defer client.deinit();

    try std.testing.expectError(error.ExpectedJsonObject, client.sync(null, 30_000));
}

test "parseSyncResponse frees staged ownership on out-of-memory" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parseSyncResponseAllocationTest, .{});
}

test "MatrixClient.getJoinedRooms frees duplicated room ids on out-of-memory" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, getJoinedRoomsAllocationTest, .{});
}
