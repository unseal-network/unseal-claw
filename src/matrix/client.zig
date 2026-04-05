//! MatrixClient — lightweight Matrix /sync + sendToDevice client.
//!
//! Uses an injectable TransportFn so the HTTP layer can be swapped out
//! for a mock in tests without touching any networking code.

const std = @import("std");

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

    const start_time = std.time.milliTimestamp();
    const resp = try current_transport(allocator, req);
    const elapsed = std.time.milliTimestamp() - start_time;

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

pub const SyncResult = struct {
    next_batch: []u8,
    to_device_events: []ToDeviceEvent,

    pub fn deinit(self: SyncResult, allocator: std.mem.Allocator) void {
        allocator.free(self.next_batch);
        for (self.to_device_events) |ev| {
            allocator.free(ev.event_type);
            allocator.free(ev.sender);
            allocator.free(ev.content_json);
        }
        allocator.free(self.to_device_events);
    }
};

pub const MatrixClient = struct {
    allocator: std.mem.Allocator,
    base_url: []const u8,
    access_token: []const u8,
    device_id: []const u8,
    transport: TransportFn,
    since_token: ?[]u8,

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
            .since_token = null,
        };
    }

    pub fn deinit(self: *MatrixClient) void {
        if (self.since_token) |token| {
            self.allocator.free(token);
            self.since_token = null;
        }
    }

    pub fn sync(self: *MatrixClient) !SyncResult {
        var url_buf = std.array_list.Managed(u8).init(self.allocator);
        defer url_buf.deinit();
        const writer = url_buf.writer();
        try writer.print("{s}/_matrix/client/v3/sync?access_token={s}", .{ self.base_url, self.access_token });
        if (self.since_token) |since| {
            try writer.print("&since={s}", .{since});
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

        const result = try parseSyncResponse(self.allocator, resp.body);

        // Update since_token for next sync
        if (self.since_token) |old_token| {
            self.allocator.free(old_token);
        }
        self.since_token = try self.allocator.dupe(u8, result.next_batch);

        return result;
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
};

fn parseSyncResponse(allocator: std.mem.Allocator, body: []const u8) !SyncResult {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const root = parsed.value;

    const next_batch = try allocator.dupe(u8, root.object.get("next_batch").?.string);
    errdefer allocator.free(next_batch);

    var events = std.array_list.Managed(ToDeviceEvent).init(allocator);
    defer events.deinit();

    if (root.object.get("to_device")) |to_device| {
        if (to_device.object.get("events")) |events_val| {
            for (events_val.array.items) |ev| {
                const event_obj = ev.object;
                const ev_type = try allocator.dupe(u8, event_obj.get("type").?.string);
                errdefer allocator.free(ev_type);

                const sender = try allocator.dupe(u8, event_obj.get("sender").?.string);
                errdefer allocator.free(sender);

                const content = event_obj.get("content").?;
                const content_json = try std.json.Stringify.valueAlloc(allocator, content, .{});
                errdefer allocator.free(content_json);

                try events.append(ToDeviceEvent{
                    .event_type = ev_type,
                    .sender = sender,
                    .content_json = content_json,
                });
            }
        }
    }

    return SyncResult{
        .next_batch = next_batch,
        .to_device_events = try events.toOwnedSlice(),
    };
}

fn mockSyncTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    _ = req;
    const json =
        \\{"next_batch":"s1_token","to_device":{"events":[
        \\  {"type":"x.unseal.task","sender":"@agent:example.com",
        \\   "content":{"task_id":"task-001","capability":"shell"}}
        \\]}}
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

test "MatrixClient.init and deinit no leaks" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncTransport);
    defer client.deinit();
    try std.testing.expect(client.since_token == null);
}

test "MatrixClient.sync parses to_device events" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncTransport);
    defer client.deinit();

    const result = try client.sync();
    defer result.deinit(alloc);

    try std.testing.expectEqualStrings("s1_token", result.next_batch);
    try std.testing.expectEqual(@as(usize, 1), result.to_device_events.len);
    try std.testing.expectEqualStrings("x.unseal.task", result.to_device_events[0].event_type);
}

test "MatrixClient.sync updates since_token" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSyncTransport);
    defer client.deinit();

    const r1 = try client.sync();
    defer r1.deinit(alloc);
    try std.testing.expect(client.since_token != null);
    try std.testing.expectEqualStrings("s1_token", client.since_token.?);
}

test "MatrixClient.sendToDevice calls transport with correct URL" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSendTransport);
    defer client.deinit();
    try client.sendToDevice("x.unseal.result", "txn-001", "{\"@u:hs\":{\"DEV\":{}}}");
}
