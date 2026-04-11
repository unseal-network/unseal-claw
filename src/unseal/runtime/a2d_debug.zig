const builtin = @import("builtin");
const std = @import("std");

const log = std.log.scoped(.a2d_debug);
const testing = std.testing;

pub const A2DDebugConfig = struct {
    enabled: bool = false,
};

pub var a2d_debug_config: A2DDebugConfig = .{};
pub var a2d_debug_logging_enabled: bool = false;

pub fn enableA2DDebugLogging() void {
    a2d_debug_config.enabled = true;
    a2d_debug_logging_enabled = true;
}

pub fn disableA2DDebugLogging() void {
    a2d_debug_config.enabled = false;
    a2d_debug_logging_enabled = false;
}

pub fn configureA2DDebug(config: A2DDebugConfig) void {
    a2d_debug_config = config;
    a2d_debug_logging_enabled = config.enabled;
}

fn envRequestsA2DDebug() bool {
    if (builtin.is_test) return false;
    const raw = std.posix.getenv("UNSEAL_A2D_DEBUG") orelse return false;
    const value: []const u8 = raw;
    return std.mem.eql(u8, value, "1") or
        std.ascii.eqlIgnoreCase(value, "true") or
        std.ascii.eqlIgnoreCase(value, "yes") or
        std.ascii.eqlIgnoreCase(value, "on");
}

fn effectiveA2DDebugConfig() A2DDebugConfig {
    var config = a2d_debug_config;
    if (a2d_debug_logging_enabled != config.enabled) {
        config.enabled = a2d_debug_logging_enabled;
    }
    if (!config.enabled and envRequestsA2DDebug()) {
        config.enabled = true;
    }
    return config;
}

pub fn isA2DDebugEnabled() bool {
    return effectiveA2DDebugConfig().enabled;
}

fn valueOrDash(value: ?[]const u8) []const u8 {
    return value orelse "-";
}

pub fn buildInboundPayloadLogLine(
    allocator: std.mem.Allocator,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    payload_json: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "a2d inbound decrypted sender={s} device={s} content={s}",
        .{ sender_user_id, sender_device_id, payload_json },
    );
}

pub fn logInboundPayload(
    allocator: std.mem.Allocator,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    payload_json: []const u8,
) void {
    if (!isA2DDebugEnabled()) return;
    const line = buildInboundPayloadLogLine(allocator, sender_user_id, sender_device_id, payload_json) catch return;
    defer allocator.free(line);
    log.info("{s}", .{line});
}

pub fn buildOutboundPayloadLogLine(
    allocator: std.mem.Allocator,
    target_user_id: []const u8,
    target_device_id: []const u8,
    payload_json: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "a2d outbound plaintext target={s} device={s} content={s}",
        .{ target_user_id, target_device_id, payload_json },
    );
}

pub fn logOutboundPayload(
    allocator: std.mem.Allocator,
    target_user_id: []const u8,
    target_device_id: []const u8,
    payload_json: []const u8,
) void {
    if (!isA2DDebugEnabled()) return;
    const line = buildOutboundPayloadLogLine(
        allocator,
        target_user_id,
        target_device_id,
        payload_json,
    ) catch return;
    defer allocator.free(line);
    log.info("{s}", .{line});
}

pub fn buildTaskLifecycleLogLine(
    allocator: std.mem.Allocator,
    phase: []const u8,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    request_id: ?[]const u8,
    task_id: ?[]const u8,
    lease_id: ?[]const u8,
    detail: ?[]const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "a2d task phase={s} sender={s} device={s} request_id={s} task_id={s} lease_id={s} detail={s}",
        .{
            phase,
            sender_user_id,
            sender_device_id,
            valueOrDash(request_id),
            valueOrDash(task_id),
            valueOrDash(lease_id),
            valueOrDash(detail),
        },
    );
}

pub fn logTaskLifecycle(
    allocator: std.mem.Allocator,
    phase: []const u8,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    request_id: ?[]const u8,
    task_id: ?[]const u8,
    lease_id: ?[]const u8,
    detail: ?[]const u8,
) void {
    if (!isA2DDebugEnabled()) return;
    const line = buildTaskLifecycleLogLine(
        allocator,
        phase,
        sender_user_id,
        sender_device_id,
        request_id,
        task_id,
        lease_id,
        detail,
    ) catch return;
    defer allocator.free(line);
    log.info("{s}", .{line});
}

test "a2d debug logging alias stays in sync with config helpers" {
    configureA2DDebug(.{ .enabled = false });
    try testing.expect(!isA2DDebugEnabled());
    try testing.expect(!a2d_debug_logging_enabled);

    enableA2DDebugLogging();
    try testing.expect(isA2DDebugEnabled());
    try testing.expect(a2d_debug_logging_enabled);

    disableA2DDebugLogging();
    try testing.expect(!isA2DDebugEnabled());
    try testing.expect(!a2d_debug_logging_enabled);

    configureA2DDebug(.{ .enabled = true });
    try testing.expect(isA2DDebugEnabled());
    try testing.expect(a2d_debug_logging_enabled);
}

test "build inbound payload log line includes decrypted content" {
    const line = try buildInboundPayloadLogLine(
        testing.allocator,
        "@kimi:keepsecret.io",
        "BOT_KIMI",
        "{\"msgtype\":\"task.execute\",\"content\":{\"task_id\":\"task-1\",\"prompt\":\"echo hi\"}}",
    );
    defer testing.allocator.free(line);

    try testing.expect(std.mem.indexOf(u8, line, "sender=@kimi:keepsecret.io") != null);
    try testing.expect(std.mem.indexOf(u8, line, "device=BOT_KIMI") != null);
    try testing.expect(std.mem.indexOf(u8, line, "\"msgtype\":\"task.execute\"") != null);
    try testing.expect(std.mem.indexOf(u8, line, "\"prompt\":\"echo hi\"") != null);
}

test "build outbound payload log line includes reply content" {
    const line = try buildOutboundPayloadLogLine(
        testing.allocator,
        "@kimi:keepsecret.io",
        "BOT_KIMI",
        "{\"msgtype\":\"capability.list.result\",\"content\":{\"capabilities\":[{\"name\":\"shell\"}]}}",
    );
    defer testing.allocator.free(line);

    try testing.expect(std.mem.indexOf(u8, line, "target=@kimi:keepsecret.io") != null);
    try testing.expect(std.mem.indexOf(u8, line, "device=BOT_KIMI") != null);
    try testing.expect(std.mem.indexOf(u8, line, "\"msgtype\":\"capability.list.result\"") != null);
    try testing.expect(std.mem.indexOf(u8, line, "\"name\":\"shell\"") != null);
}

test "build task lifecycle log line includes correlation fields" {
    const line = try buildTaskLifecycleLogLine(
        testing.allocator,
        "result_sent",
        "@kimi:keepsecret.io",
        "BOT_KIMI",
        "req-1",
        "task-1",
        "lease-current",
        "completed",
    );
    defer testing.allocator.free(line);

    try testing.expect(std.mem.indexOf(u8, line, "phase=result_sent") != null);
    try testing.expect(std.mem.indexOf(u8, line, "sender=@kimi:keepsecret.io") != null);
    try testing.expect(std.mem.indexOf(u8, line, "device=BOT_KIMI") != null);
    try testing.expect(std.mem.indexOf(u8, line, "request_id=req-1") != null);
    try testing.expect(std.mem.indexOf(u8, line, "task_id=task-1") != null);
    try testing.expect(std.mem.indexOf(u8, line, "lease_id=lease-current") != null);
    try testing.expect(std.mem.indexOf(u8, line, "detail=completed") != null);
}
