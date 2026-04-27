//! MatrixClient — lightweight Matrix /sync + sendToDevice client.
//!
//! Uses an injectable TransportFn so the HTTP layer can be swapped out
//! for a mock in tests without touching any networking code.

const std = @import("std");
const std_compat = @import("../compat.zig");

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

/// Current transport function being used (set by wrapTransport)
var current_transport: TransportFn = undefined;

/// Transport function that applies logging based on global config
fn loggedTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    const cfg = http_debug_config;

    if (cfg.enabled) {
        std.log.debug("{s} {s} {s}", .{ cfg.log_prefix, req.method, req.url });
        if (req.body) |body| {
            const max_len = @min(body.len, cfg.max_body_len);
            std.log.debug("{s} Request body: {s}", .{ cfg.log_prefix, body[0..max_len] });
        }
    }

    const start_time = std_compat.time.milliTimestamp();
    const resp = try current_transport(allocator, req);
    const elapsed = std_compat.time.milliTimestamp() - start_time;

    if (cfg.enabled) {
        std.log.debug("{s} Response status: {d} ({d}ms)", .{ cfg.log_prefix, resp.status, elapsed });
        const max_len = @min(resp.body.len, cfg.max_body_len);
        std.log.debug("{s} Response body: {s}", .{ cfg.log_prefix, resp.body[0..max_len] });
    }

    return resp;
}

/// Wraps a transport function with optional debug logging
/// Returns the original transport if logging is disabled, or a wrapped version if enabled
pub fn wrapTransport(inner: TransportFn) TransportFn {
    if (!http_debug_config.enabled) {
        return inner;
    }
    current_transport = inner;
    return loggedTransport;
}

/// Enable HTTP debug logging with default settings
pub fn enableHttpDebugLogging() void {
    http_debug_config.enabled = true;
}

/// Disable HTTP debug logging
pub fn disableHttpDebugLogging() void {
    http_debug_config.enabled = false;
}

/// Configure HTTP debug logging
pub fn configureHttpDebug(config: HttpDebugConfig) void {
    http_debug_config = config;
}

/// Backwards compatibility alias
pub var http_debug_logging_enabled: bool = undefined;

pub const ToDeviceEvent = struct {
    event_type: []const u8,
    sender: []const u8,
    content_json: []const u8,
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
    content_json: []u8,
    origin_server_ts: i64,
    pub fn deinit(self: TimelineEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.event_id);
        allocator.free(self.sender);
        allocator.free(self.event_type);
        allocator.free(self.content_json);
    }
};

pub const JoinedRoom = struct {
    room_id: []u8,
    timeline: []TimelineEvent,
    state: []StateEvent,
    pub fn deinit(self: JoinedRoom, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        for (self.timeline) |*ev| ev.deinit(allocator);
        allocator.free(self.timeline);
        for (self.state) |*ev| ev.deinit(allocator);
        allocator.free(self.state);
    }
};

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
    joined_rooms: []JoinedRoom,
    device_lists_changed: [][]u8,
    otk_counts: ?OtkCounts,

    pub fn deinit(self: SyncResult, allocator: std.mem.Allocator) void {
        allocator.free(self.next_batch);
        for (self.to_device_events) |ev| {
            allocator.free(ev.event_type);
            allocator.free(ev.sender);
            allocator.free(ev.content_json);
        }
        allocator.free(self.to_device_events);
        for (self.joined_rooms) |*jr| jr.deinit(allocator);
        allocator.free(self.joined_rooms);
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
        };
    }

    pub fn deinit(self: *MatrixClient) void {
        _ = self;
    }

    pub fn sync(self: *MatrixClient, since: ?[]const u8, timeout_ms: u32) !SyncResult {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        const writer = url_buf.writer();
        try writer.print("{s}/_matrix/client/v3/sync?access_token={s}&timeout={d}", .{
            self.base_url,
            self.access_token,
            timeout_ms,
        });
        if (since) |s| {
            try writer.print("&since={s}", .{s});
        }

        const req = HttpRequest{
            .method = "GET",
            .url = try url_buf.toOwnedSlice(),
        };
        defer self.allocator.free(req.url);

        const resp = try self.transport(self.allocator, req);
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
        try writer.print("{s}/_matrix/client/v3/sendToDevice/{s}/{s}?access_token={s}", .{
            self.base_url,
            event_type,
            txn_id,
            self.access_token,
        });

        const body = try std.fmt.allocPrint(self.allocator, "{{\"messages\":{s}}}", .{messages_json});
        defer self.allocator.free(body);

        const req = HttpRequest{
            .method = "PUT",
            .url = try url_buf.toOwnedSlice(),
            .body = body,
        };
        defer self.allocator.free(req.url);

        const resp = try self.transport(self.allocator, req);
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
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/rooms/{s}/send/{s}/{s}?access_token={s}",
            .{ self.base_url, room_id, event_type, txn_id, self.access_token },
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
        const resp = try self.transport(self.allocator, .{
            .method = "PUT",
            .url = url,
            .body = content_json,
            .headers = headers[0..],
        });
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.SendFailed;
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();
        const eid = parsed.value.object.get("event_id") orelse return error.MissingEventId;
        return try self.allocator.dupe(u8, eid.string);
    }

    pub fn getRoomMessages(
        self: *MatrixClient,
        room_id: []const u8,
        from: ?[]const u8,
        limit: u32,
    ) !RoomMessagesResult {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/rooms/{s}/messages?access_token={s}&dir=b&limit={d}",
            .{ self.base_url, room_id, self.access_token, limit },
        );
        if (from) |f| try url_buf.writer().print("&from={s}", .{f});
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const resp = try self.transport(self.allocator, .{ .method = "GET", .url = url });
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.GetMessagesFailed;
        return parseRoomMessages(self.allocator, resp.body);
    }

    pub fn getRoomMembers(self: *MatrixClient, room_id: []const u8) ![]RoomMember {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/rooms/{s}/members?access_token={s}",
            .{ self.base_url, room_id, self.access_token },
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const resp = try self.transport(self.allocator, .{ .method = "GET", .url = url });
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.GetMembersFailed;
        return parseRoomMembers(self.allocator, resp.body);
    }

    pub fn getJoinedRooms(self: *MatrixClient) ![][]u8 {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/joined_rooms?access_token={s}",
            .{ self.base_url, self.access_token },
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const resp = try self.transport(self.allocator, .{ .method = "GET", .url = url });
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.GetJoinedRoomsFailed;
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();
        const arr = parsed.value.object.get("joined_rooms") orelse return &.{};
        var rooms: std.ArrayListUnmanaged([]u8) = .empty;
        errdefer {
            for (rooms.items) |r| self.allocator.free(r);
            rooms.deinit(self.allocator);
        }
        for (arr.array.items) |item| {
            try rooms.append(self.allocator, try self.allocator.dupe(u8, item.string));
        }
        return try rooms.toOwnedSlice(self.allocator);
    }

    pub fn uploadKeys(self: *MatrixClient, device_keys_json: []const u8, one_time_keys_json: []const u8) !void {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/keys/upload?access_token={s}",
            .{ self.base_url, self.access_token },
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
        const resp = try self.transport(self.allocator, .{
            .method = "POST",
            .url = url,
            .body = body,
            .headers = headers[0..],
        });
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.UploadKeysFailed;
    }

    pub fn queryKeys(self: *MatrixClient, user_ids_json: []const u8) ![]u8 {
        // Returns raw JSON response body (owned)
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/keys/query?access_token={s}",
            .{ self.base_url, self.access_token },
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const body = try std.fmt.allocPrint(self.allocator, "{{\"device_keys\":{s}}}", .{user_ids_json});
        defer self.allocator.free(body);
        var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
        const resp = try self.transport(self.allocator, .{
            .method = "POST",
            .url = url,
            .body = body,
            .headers = headers[0..],
        });
        if (resp.status != 200) {
            self.allocator.free(resp.body);
            return error.QueryKeysFailed;
        }
        return resp.body; // caller owns
    }

    pub fn claimKeys(self: *MatrixClient, one_time_keys_json: []const u8) ![]u8 {
        // one_time_keys_json: {"@user:hs": {"DEVICEID": "signed_curve25519"}}
        // Returns raw JSON response body (owned)
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        try url_buf.writer().print(
            "{s}/_matrix/client/v3/keys/claim?access_token={s}",
            .{ self.base_url, self.access_token },
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const body = try std.fmt.allocPrint(self.allocator, "{{\"one_time_keys\":{s}}}", .{one_time_keys_json});
        defer self.allocator.free(body);
        var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
        const resp = try self.transport(self.allocator, .{
            .method = "POST",
            .url = url,
            .body = body,
            .headers = headers[0..],
        });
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
            "{s}/_matrix/client/v3/account/whoami?access_token={s}",
            .{ self.base_url, self.access_token },
        );
        const url = try url_buf.toOwnedSlice();
        defer self.allocator.free(url);
        const resp = try self.transport(self.allocator, .{ .method = "GET", .url = url });
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.WhoamiFailed;
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();
        const uid = parsed.value.object.get("user_id") orelse return error.MissingUserId;
        const user_id = try self.allocator.dupe(u8, uid.string);
        errdefer self.allocator.free(user_id);
        const device_id: ?[]u8 = if (parsed.value.object.get("device_id")) |did|
            try self.allocator.dupe(u8, did.string)
        else
            null;
        return WhoamiResult{ .user_id = user_id, .device_id = device_id };
    }
};

fn parseSyncResponse(allocator: std.mem.Allocator, body: []const u8) !SyncResult {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();
    const root = parsed.value;

    const next_batch = try allocator.dupe(u8, root.object.get("next_batch").?.string);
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
    if (root.object.get("to_device")) |to_device| {
        if (to_device.object.get("events")) |events_val| {
            for (events_val.array.items) |ev| {
                const event_obj = ev.object;
                const type_val = event_obj.get("type") orelse continue;
                const sender_val = event_obj.get("sender") orelse continue;
                const content_val = event_obj.get("content") orelse continue;
                const ev_type = try allocator.dupe(u8, type_val.string);
                errdefer allocator.free(ev_type);
                const sender = try allocator.dupe(u8, sender_val.string);
                errdefer allocator.free(sender);
                const content_json = try std.json.Stringify.valueAlloc(allocator, content_val, .{});
                errdefer allocator.free(content_json);
                try events.append(allocator, ToDeviceEvent{
                    .event_type = ev_type,
                    .sender = sender,
                    .content_json = content_json,
                });
            }
        }
    }

    // Parse rooms.join
    var joined_rooms: std.ArrayListUnmanaged(JoinedRoom) = .empty;
    errdefer {
        for (joined_rooms.items) |*jr| jr.deinit(allocator);
        joined_rooms.deinit(allocator);
    }
    if (root.object.get("rooms")) |rooms_val| {
        if (rooms_val.object.get("join")) |join_val| {
            var it = join_val.object.iterator();
            while (it.next()) |entry| {
                const room_id = try allocator.dupe(u8, entry.key_ptr.*);
                errdefer allocator.free(room_id);
                const room_obj = entry.value_ptr.*;

                // Parse timeline events
                var timeline: std.ArrayListUnmanaged(TimelineEvent) = .empty;
                errdefer {
                    for (timeline.items) |*tev| tev.deinit(allocator);
                    timeline.deinit(allocator);
                }
                if (room_obj.object.get("timeline")) |tl| {
                    if (tl.object.get("events")) |tl_events| {
                        for (tl_events.array.items) |tev| {
                            const tev_obj = tev.object;
                            const eid_val = tev_obj.get("event_id") orelse continue;
                            const sender_val = tev_obj.get("sender") orelse continue;
                            const type_val = tev_obj.get("type") orelse continue;
                            const content_val = tev_obj.get("content");
                            const event_id = try allocator.dupe(u8, eid_val.string);
                            errdefer allocator.free(event_id);
                            const sndr = try allocator.dupe(u8, sender_val.string);
                            errdefer allocator.free(sndr);
                            const et = try allocator.dupe(u8, type_val.string);
                            errdefer allocator.free(et);
                            const cj = if (content_val) |c|
                                try std.json.Stringify.valueAlloc(allocator, c, .{})
                            else
                                try allocator.dupe(u8, "{}");
                            errdefer allocator.free(cj);
                            const ts: i64 = if (tev_obj.get("origin_server_ts")) |ts_val|
                                ts_val.integer
                            else
                                0;
                            try timeline.append(allocator, TimelineEvent{
                                .event_id = event_id,
                                .sender = sndr,
                                .event_type = et,
                                .content_json = cj,
                                .origin_server_ts = ts,
                            });
                        }
                    }
                }

                // Parse state events
                var state: std.ArrayListUnmanaged(StateEvent) = .empty;
                errdefer {
                    for (state.items) |*sev| sev.deinit(allocator);
                    state.deinit(allocator);
                }
                if (room_obj.object.get("state")) |st| {
                    if (st.object.get("events")) |st_events| {
                        for (st_events.array.items) |sev| {
                            const sev_obj = sev.object;
                            const type_val = sev_obj.get("type") orelse continue;
                            const state_key_val = sev_obj.get("state_key");
                            const content_val = sev_obj.get("content");
                            const set = try allocator.dupe(u8, type_val.string);
                            errdefer allocator.free(set);
                            const ssk = try allocator.dupe(u8, if (state_key_val) |v| v.string else "");
                            errdefer allocator.free(ssk);
                            const scj = if (content_val) |c|
                                try std.json.Stringify.valueAlloc(allocator, c, .{})
                            else
                                try allocator.dupe(u8, "{}");
                            errdefer allocator.free(scj);
                            try state.append(allocator, StateEvent{
                                .event_type = set,
                                .state_key = ssk,
                                .content_json = scj,
                            });
                        }
                    }
                }

                try joined_rooms.append(allocator, JoinedRoom{
                    .room_id = room_id,
                    .timeline = try timeline.toOwnedSlice(allocator),
                    .state = try state.toOwnedSlice(allocator),
                });
            }
        }
    }

    // Parse device_lists.changed
    var dlc: std.ArrayListUnmanaged([]u8) = .empty;
    errdefer {
        for (dlc.items) |uid| allocator.free(uid);
        dlc.deinit(allocator);
    }
    if (root.object.get("device_lists")) |dl| {
        if (dl.object.get("changed")) |changed| {
            for (changed.array.items) |uid| {
                try dlc.append(allocator, try allocator.dupe(u8, uid.string));
            }
        }
    }

    // Parse OTK counts
    var otk_counts: ?OtkCounts = null;
    if (root.object.get("device_one_time_keys_count")) |otkc| {
        var counts = OtkCounts{};
        if (otkc.object.get("curve25519")) |v| counts.curve25519 = @intCast(v.integer);
        if (otkc.object.get("signed_curve25519")) |v| counts.signed_curve25519 = @intCast(v.integer);
        otk_counts = counts;
    }

    return SyncResult{
        .next_batch = next_batch,
        .to_device_events = try events.toOwnedSlice(allocator),
        .joined_rooms = try joined_rooms.toOwnedSlice(allocator),
        .device_lists_changed = try dlc.toOwnedSlice(allocator),
        .otk_counts = otk_counts,
    };
}

fn parseRoomMessages(allocator: std.mem.Allocator, body: []const u8) !RoomMessagesResult {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();
    const root = parsed.value;
    const start = try allocator.dupe(u8, (root.object.get("start") orelse return error.MissingStart).string);
    errdefer allocator.free(start);
    const end: ?[]u8 = if (root.object.get("end")) |e|
        try allocator.dupe(u8, e.string)
    else
        null;
    errdefer if (end) |e| allocator.free(e);
    var chunk: std.ArrayListUnmanaged(TimelineEvent) = .empty;
    errdefer {
        for (chunk.items) |*ev| ev.deinit(allocator);
        chunk.deinit(allocator);
    }
    if (root.object.get("chunk")) |arr| {
        for (arr.array.items) |ev| {
            const evo = ev.object;
            const eid_v = evo.get("event_id") orelse continue;
            const sender_val = evo.get("sender") orelse continue;
            const type_val = evo.get("type") orelse continue;
            const content_val = evo.get("content");
            const event_id = try allocator.dupe(u8, eid_v.string);
            errdefer allocator.free(event_id);
            const sndr = try allocator.dupe(u8, sender_val.string);
            errdefer allocator.free(sndr);
            const et = try allocator.dupe(u8, type_val.string);
            errdefer allocator.free(et);
            const cj = if (content_val) |c|
                try std.json.Stringify.valueAlloc(allocator, c, .{})
            else
                try allocator.dupe(u8, "{}");
            errdefer allocator.free(cj);
            const ts: i64 = if (evo.get("origin_server_ts")) |ts_v| ts_v.integer else 0;
            try chunk.append(allocator, TimelineEvent{
                .event_id = event_id,
                .sender = sndr,
                .event_type = et,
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
    var members: std.ArrayListUnmanaged(RoomMember) = .empty;
    errdefer {
        for (members.items) |*m| m.deinit(allocator);
        members.deinit(allocator);
    }
    if (parsed.value.object.get("chunk")) |arr| {
        for (arr.array.items) |ev| {
            const evo = ev.object;
            const state_key_val = evo.get("state_key") orelse continue;
            const content_val = evo.get("content") orelse continue;
            const membership_val = content_val.object.get("membership") orelse continue;
            const uid = try allocator.dupe(u8, state_key_val.string);
            errdefer allocator.free(uid);
            const membership = try allocator.dupe(u8, membership_val.string);
            errdefer allocator.free(membership);
            const display_name: ?[]u8 = if (content_val.object.get("displayname")) |dn|
                try allocator.dupe(u8, dn.string)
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
        \\  {"type":"x.unseal.task","sender":"@agent:example.com",
        \\   "content":{"task_id":"task-001","capability":"shell"}}
        \\]},"rooms":{"join":{}},"device_lists":{}}
    ;
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, json),
    };
}

fn mockSendTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    if (std.mem.indexOf(u8, req.url, "sendToDevice") == null) return error.UnexpectedUrl;
    if (req.body == null or std.mem.indexOf(u8, req.body.?, "messages") == null)
        return error.MissingMessages;
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{}"),
    };
}

fn mockSendRoomEventTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    if (std.mem.indexOf(u8, req.url, "rooms/!test:hs/send/m.room.message/txn1") == null)
        return error.UnexpectedUrl;
    if (!std.mem.eql(u8, req.method, "PUT")) return error.UnexpectedMethod;
    if (req.headers == null or req.headers.?.len == 0) return error.MissingHeaders;
    if (!std.mem.eql(u8, req.headers.?[0][0], "Content-Type")) return error.UnexpectedHeaderName;
    if (!std.mem.eql(u8, req.headers.?[0][1], "application/json")) return error.UnexpectedHeaderValue;
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"event_id\":\"$abc\"}"),
    };
}

fn mockUploadKeysTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    if (std.mem.indexOf(u8, req.url, "keys/upload") == null) return error.UnexpectedUrl;
    if (!std.mem.eql(u8, req.method, "POST")) return error.UnexpectedMethod;
    if (req.body == null) return error.MissingBody;
    if (std.mem.indexOf(u8, req.body.?, "\"device_keys\"") == null) return error.MissingDeviceKeys;
    if (std.mem.indexOf(u8, req.body.?, "\"one_time_keys\"") == null) return error.MissingOneTimeKeys;
    if (req.headers == null or req.headers.?.len == 0) return error.MissingHeaders;
    if (!std.mem.eql(u8, req.headers.?[0][1], "application/json")) return error.UnexpectedHeaderValue;
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{}"),
    };
}

fn mockQueryKeysTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    if (std.mem.indexOf(u8, req.url, "keys/query") == null) return error.UnexpectedUrl;
    if (!std.mem.eql(u8, req.method, "POST")) return error.UnexpectedMethod;
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(
            u8,
            "{\"device_keys\":{\"@alice:hs\":{\"DEV\":{\"user_id\":\"@alice:hs\"}}}}",
        ),
    };
}

fn mockJsonPostTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    try std.testing.expect(req.headers != null);
    const headers = req.headers.?;
    try std.testing.expectEqual(@as(usize, 1), headers.len);
    try std.testing.expectEqualStrings("Content-Type", headers[0][0]);
    try std.testing.expectEqualStrings("application/json", headers[0][1]);

    if (std.mem.indexOf(u8, req.url, "/keys/upload") != null) {
        return HttpResponse{ .status = 200, .body = try allocator.dupe(u8, "{}") };
    }
    if (std.mem.indexOf(u8, req.url, "/keys/query") != null) {
        return HttpResponse{ .status = 200, .body = try allocator.dupe(u8, "{\"device_keys\":{}}") };
    }
    if (std.mem.indexOf(u8, req.url, "/keys/claim") != null) {
        return HttpResponse{ .status = 200, .body = try allocator.dupe(u8, "{\"one_time_keys\":{}}") };
    }
    return error.UnexpectedUrl;
}

fn mockWhoamiTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    if (!std.mem.eql(u8, req.method, "GET")) return error.UnexpectedMethod;
    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/account/whoami") == null)
        return error.UnexpectedUrl;
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"user_id\":\"@alice:hs\"}"),
    };
}

fn mockSyncWithRoomsTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    _ = req;
    const json =
        \\{"next_batch":"s2","rooms":{"join":{"!r:hs":{
        \\  "timeline":{"events":[
        \\    {"event_id":"$e1","type":"m.room.message","sender":"@a:hs",
        \\     "content":{"msgtype":"m.text","body":"hi"},"origin_server_ts":1000}
        \\  ]},
        \\  "state":{"events":[]}}}},"device_lists":{"changed":["@b:hs"]},
        \\  "device_one_time_keys_count":{"signed_curve25519":3}}
    ;
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, json),
    };
}

test "MatrixClient.init and deinit no leaks" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncTransport);
    defer client.deinit();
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
}

test "MatrixClient.sendToDevice calls transport with correct URL" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSendTransport);
    defer client.deinit();
    try client.sendToDevice("x.unseal.result", "txn-001", "{\"@u:hs\":{\"DEV\":{}}}");
}

test "MatrixClient.sendRoomEvent returns event_id" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSendRoomEventTransport);
    defer client.deinit();
    const eid = try client.sendRoomEvent("!test:hs", "m.room.message", "{}", "txn1");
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

test "MatrixClient.uploadKeys sends JSON content-type header" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockJsonPostTransport);
    defer client.deinit();

    // Regression: JSON POST requests must pass a slice-backed header list accepted by HttpRequest.
    try client.uploadKeys("{}", "{}");
}

test "MatrixClient.queryKeys sends JSON content-type header" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockJsonPostTransport);
    defer client.deinit();

    const body = try client.queryKeys("[]");
    defer alloc.free(body);
    try std.testing.expectEqualStrings("{\"device_keys\":{}}", body);
}

test "MatrixClient.claimKeys sends JSON content-type header" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockJsonPostTransport);
    defer client.deinit();

    const body = try client.claimKeys("{}");
    defer alloc.free(body);
    try std.testing.expectEqualStrings("{\"one_time_keys\":{}}", body);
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

test "MatrixClient.sync parses joined_rooms and device_lists_changed" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncWithRoomsTransport);
    defer client.deinit();
    const result = try client.sync(null, 30_000);
    defer result.deinit(alloc);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms.len);
    try std.testing.expectEqualStrings("!r:hs", result.joined_rooms[0].room_id);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms[0].timeline.len);
    try std.testing.expectEqual(@as(usize, 1), result.device_lists_changed.len);
    try std.testing.expectEqualStrings("@b:hs", result.device_lists_changed[0]);
    try std.testing.expect(result.otk_counts != null);
    try std.testing.expectEqual(@as(?u32, 3), result.otk_counts.?.signed_curve25519);
}
