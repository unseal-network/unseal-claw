//! D2D (Device-to-Device) protocol types and JSON helpers.
//!
//! These are the on-wire message schemas sent as `io.unseal.d2d` to-device
//! events between the unseal-unit execution node and the approver device
//! (typically the user's phone).
//!
//! Ported from unseal-unit src/protocol/d2d.zig.

const std = @import("std");

// ---------------------------------------------------------------------------
// Auth request / response
// ---------------------------------------------------------------------------

pub const D2DAuthRequestContent = struct {
    request_id: []u8,
    task_id: []u8,
    capability: []u8,
    payload_preview: ?[]u8,
    requested_at: i64,
    timeout_ms: u32,

    pub fn deinit(self: *D2DAuthRequestContent, allocator: std.mem.Allocator) void {
        allocator.free(self.request_id);
        allocator.free(self.task_id);
        allocator.free(self.capability);
        if (self.payload_preview) |pp| allocator.free(pp);
    }
};

pub const D2DAuthResponseContent = struct {
    request_id: []u8,
    approved: bool,
    reason: ?[]u8,
    responded_at: i64,

    pub fn deinit(self: *D2DAuthResponseContent, allocator: std.mem.Allocator) void {
        allocator.free(self.request_id);
        if (self.reason) |r| allocator.free(r);
    }
};

// ---------------------------------------------------------------------------
// JSON parsing
// ---------------------------------------------------------------------------

const D2DAuthRequestJson = struct {
    request_id: []const u8,
    task_id: []const u8,
    capability: []const u8,
    payload_preview: ?[]const u8 = null,
    requested_at: i64,
    timeout_ms: u32,
};

const D2DAuthResponseJson = struct {
    request_id: []const u8,
    approved: bool,
    reason: ?[]const u8 = null,
    responded_at: i64,
};

pub fn parseD2DAuthRequest(allocator: std.mem.Allocator, json: []const u8) !D2DAuthRequestContent {
    const parsed = try std.json.parseFromSlice(D2DAuthRequestJson, allocator, json, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();
    const v = parsed.value;

    const request_id = try allocator.dupe(u8, v.request_id);
    errdefer allocator.free(request_id);
    const task_id = try allocator.dupe(u8, v.task_id);
    errdefer allocator.free(task_id);
    const capability = try allocator.dupe(u8, v.capability);
    errdefer allocator.free(capability);
    const payload_preview: ?[]u8 = if (v.payload_preview) |pp|
        try allocator.dupe(u8, pp)
    else
        null;
    errdefer if (payload_preview) |pp| allocator.free(pp);

    return D2DAuthRequestContent{
        .request_id = request_id,
        .task_id = task_id,
        .capability = capability,
        .payload_preview = payload_preview,
        .requested_at = v.requested_at,
        .timeout_ms = v.timeout_ms,
    };
}

pub fn parseD2DAuthResponse(allocator: std.mem.Allocator, json: []const u8) !D2DAuthResponseContent {
    const parsed = try std.json.parseFromSlice(D2DAuthResponseJson, allocator, json, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();
    const v = parsed.value;

    const request_id = try allocator.dupe(u8, v.request_id);
    errdefer allocator.free(request_id);
    const reason: ?[]u8 = if (v.reason) |r|
        try allocator.dupe(u8, r)
    else
        null;
    errdefer if (reason) |r| allocator.free(r);

    return D2DAuthResponseContent{
        .request_id = request_id,
        .approved = v.approved,
        .reason = reason,
        .responded_at = v.responded_at,
    };
}

// ---------------------------------------------------------------------------
// JSON serialization
// ---------------------------------------------------------------------------

pub fn serializeD2DAuthRequest(allocator: std.mem.Allocator, content: D2DAuthRequestContent) ![]u8 {
    var buf = std.array_list.Managed(u8).init(allocator);
    defer buf.deinit();
    const w = buf.writer();

    try w.print("{{\"request_id\":{f},\"task_id\":{f},\"capability\":{f}", .{
        std.json.fmt(content.request_id, .{}),
        std.json.fmt(content.task_id, .{}),
        std.json.fmt(content.capability, .{}),
    });
    if (content.payload_preview) |pp| {
        try w.print(",\"payload_preview\":{f}", .{std.json.fmt(pp, .{})});
    } else {
        try w.writeAll(",\"payload_preview\":null");
    }
    try w.print(",\"requested_at\":{d},\"timeout_ms\":{d}}}", .{
        content.requested_at,
        content.timeout_ms,
    });

    return buf.toOwnedSlice();
}

pub fn serializeD2DAuthResponse(allocator: std.mem.Allocator, content: D2DAuthResponseContent) ![]u8 {
    var buf = std.array_list.Managed(u8).init(allocator);
    defer buf.deinit();
    const w = buf.writer();

    try w.print("{{\"request_id\":{f},\"approved\":{s}", .{
        std.json.fmt(content.request_id, .{}),
        if (content.approved) "true" else "false",
    });
    if (content.reason) |r| {
        try w.print(",\"reason\":{f}", .{std.json.fmt(r, .{})});
    } else {
        try w.writeAll(",\"reason\":null");
    }
    try w.print(",\"responded_at\":{d}}}", .{content.responded_at});

    return buf.toOwnedSlice();
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "parseD2DAuthRequest: round-trip" {
    const allocator = std.testing.allocator;

    var original = D2DAuthRequestContent{
        .request_id = try allocator.dupe(u8, "req-rt"),
        .task_id = try allocator.dupe(u8, "task-1"),
        .capability = try allocator.dupe(u8, "shell.exec"),
        .payload_preview = try allocator.dupe(u8, "ls -la"),
        .requested_at = 1712345678,
        .timeout_ms = 30000,
    };
    defer original.deinit(allocator);

    const serialized = try serializeD2DAuthRequest(allocator, original);
    defer allocator.free(serialized);

    var parsed = try parseD2DAuthRequest(allocator, serialized);
    defer parsed.deinit(allocator);

    try std.testing.expectEqualStrings(original.request_id, parsed.request_id);
    try std.testing.expectEqualStrings(original.task_id, parsed.task_id);
    try std.testing.expectEqualStrings(original.capability, parsed.capability);
    try std.testing.expectEqualStrings(original.payload_preview.?, parsed.payload_preview.?);
    try std.testing.expectEqual(original.requested_at, parsed.requested_at);
    try std.testing.expectEqual(original.timeout_ms, parsed.timeout_ms);
}

test "parseD2DAuthRequest: null payload_preview" {
    const allocator = std.testing.allocator;

    var original = D2DAuthRequestContent{
        .request_id = try allocator.dupe(u8, "req-2"),
        .task_id = try allocator.dupe(u8, "task-2"),
        .capability = try allocator.dupe(u8, "fs.read"),
        .payload_preview = null,
        .requested_at = 1712345679,
        .timeout_ms = 60000,
    };
    defer original.deinit(allocator);

    const serialized = try serializeD2DAuthRequest(allocator, original);
    defer allocator.free(serialized);

    var parsed = try parseD2DAuthRequest(allocator, serialized);
    defer parsed.deinit(allocator);

    try std.testing.expect(parsed.payload_preview == null);
}

test "parseD2DAuthResponse: approved" {
    const allocator = std.testing.allocator;

    const json =
        \\{"request_id":"req-abc","approved":true,"responded_at":1712345680}
    ;
    var content = try parseD2DAuthResponse(allocator, json);
    defer content.deinit(allocator);

    try std.testing.expectEqualStrings("req-abc", content.request_id);
    try std.testing.expect(content.approved);
    try std.testing.expect(content.reason == null);
}

test "parseD2DAuthResponse: denied with reason" {
    const allocator = std.testing.allocator;

    const json =
        \\{"request_id":"req-def","approved":false,"reason":"Denied by user","responded_at":1712345681}
    ;
    var content = try parseD2DAuthResponse(allocator, json);
    defer content.deinit(allocator);

    try std.testing.expect(!content.approved);
    try std.testing.expectEqualStrings("Denied by user", content.reason.?);
}

test "serializeD2DAuthResponse: round-trip" {
    const allocator = std.testing.allocator;

    var original = D2DAuthResponseContent{
        .request_id = try allocator.dupe(u8, "req-rr"),
        .approved = false,
        .reason = try allocator.dupe(u8, "No"),
        .responded_at = 1712345685,
    };
    defer original.deinit(allocator);

    const serialized = try serializeD2DAuthResponse(allocator, original);
    defer allocator.free(serialized);

    var parsed = try parseD2DAuthResponse(allocator, serialized);
    defer parsed.deinit(allocator);

    try std.testing.expectEqualStrings(original.request_id, parsed.request_id);
    try std.testing.expect(!parsed.approved);
    try std.testing.expectEqualStrings(original.reason.?, parsed.reason.?);
    try std.testing.expectEqual(original.responded_at, parsed.responded_at);
}
