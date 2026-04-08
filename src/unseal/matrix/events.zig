//! Protocol event type constants and struct definitions for the
//! io.unseal.a2d and io.unseal.d2d to-device event schemas.

const std = @import("std");

// ---------------------------------------------------------------------------
// A2D (Agent-to-Device) Protocol Event Types
// ---------------------------------------------------------------------------

/// Outer Matrix event type for A2D messages
pub const EVENT_A2D = "io.unseal.a2d";

/// Outer Matrix event type for D2D messages
pub const EVENT_D2D = "io.unseal.d2d";

/// A2D msgtype values (inner content type)
pub const A2D_MSGTYPE_TASK_EXECUTE = "task.execute";
pub const A2D_MSGTYPE_TASK_RESULT = "task.result";
pub const A2D_MSGTYPE_TASK_PROGRESS = "task.progress";
pub const A2D_MSGTYPE_TASK_FORWARD = "task.forward";
pub const A2D_MSGTYPE_CONTEXT_REQUEST = "context.request";
pub const A2D_MSGTYPE_CONTEXT_ASSIGN = "context.assign";
pub const A2D_MSGTYPE_CONTEXT_INVALIDATE = "context.invalidate";
pub const A2D_MSGTYPE_TASK_ACCEPTED = "task.accepted";
pub const A2D_MSGTYPE_TASK_CANCEL = "task.cancel";
pub const A2D_MSGTYPE_TOOL_ACCEPTED = "tool.accepted";
pub const A2D_MSGTYPE_TOOL_PROGRESS = "tool.progress";
pub const A2D_MSGTYPE_TOOL_OUTPUT = "tool.output";
pub const A2D_MSGTYPE_TOOL_RESULT = "tool.result";
pub const A2D_MSGTYPE_TOOL_CANCEL = "tool.cancel";
pub const A2D_MSGTYPE_CAPABILITY_LIST = "capability.list";
pub const A2D_MSGTYPE_CAPABILITY_LIST_RESULT = "capability.list.result";
pub const A2D_MSGTYPE_CAPABILITY_DESCRIBE = "capability.describe";
pub const A2D_MSGTYPE_CAPABILITY_DESCRIBE_RESULT = "capability.describe.result";
pub const A2D_MSGTYPE_ERROR = "error";

/// D2D msgtype values
pub const D2D_MSGTYPE_AUTH_REQUEST = "auth.request";
pub const D2D_MSGTYPE_AUTH_RESPONSE = "auth.response";

// ---------------------------------------------------------------------------
// A2D Message Types
// ---------------------------------------------------------------------------

/// A2D envelope - outer structure from Matrix to-device event
pub const A2DEnvelope = struct {
    type: []const u8, // "io.unseal.a2d"
    room_id: []const u8,
    content: A2DContent,
};

/// A2D content - inner business message
pub const A2DContent = struct {
    msgtype: []const u8,
    // Union of different content types based on msgtype
    task_execute: ?TaskExecuteContent = null,
    task_result: ?TaskResultContent = null,
    task_progress: ?TaskProgressContent = null,
    context_assign: ?ContextAssignContent = null,
};

pub const TaskExecuteContent = struct {
    task_id: ?[]const u8,
    prompt: []const u8,
};

pub const TaskResultContent = struct {
    task_id: []const u8,
    status: []const u8, // "completed" or "failed"
    message: ?[]const u8 = null,
    error_message: ?[]const u8 = null, // renamed from 'error' to avoid keyword
};

pub const TaskProgressContent = struct {
    task_id: []const u8,
    status: []const u8, // "pending", "running", "paused", "retrying"
    percent: u8,
    message: ?[]const u8 = null,
};

pub const AgentInfo = struct {
    id: []const u8,
    api_key: []const u8,
    base_url: []const u8,
    provider: []const u8,
    model: []const u8,
};

pub const StsCredentials = struct {
    access_key_id: []const u8,
    secret_access_key: []const u8,
    session_token: []const u8,
    expiration: []const u8,
};

pub const S3Config = struct {
    endpoint: []const u8,
    region: []const u8,
    bucket: []const u8,
    prefix: []const u8,
};

pub const AgentContext = struct {
    agent: AgentInfo,
    soul: []const u8,
    sts_credentials: StsCredentials,
    s3_config: S3Config,
    expires_at: []const u8,
};

pub const ContextAssignContent = struct {
    agent_context: AgentContext,
};

// ---------------------------------------------------------------------------
// Event Type Checkers
// ---------------------------------------------------------------------------

/// Check if event type is an A2D (Agent-to-Device) event
pub fn isA2DEvent(event_type: []const u8) bool {
    return std.mem.eql(u8, event_type, EVENT_A2D);
}

/// Check if event type is a D2D (Device-to-Device) event
pub fn isD2DEvent(event_type: []const u8) bool {
    return std.mem.eql(u8, event_type, EVENT_D2D);
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "isA2DEvent: detects A2D events" {
    try std.testing.expect(isA2DEvent("io.unseal.a2d"));
    try std.testing.expect(!isA2DEvent("io.unseal.d2d"));
    try std.testing.expect(!isA2DEvent("m.room.message"));
}

test "isD2DEvent: detects D2D events" {
    try std.testing.expect(isD2DEvent("io.unseal.d2d"));
    try std.testing.expect(!isD2DEvent("io.unseal.a2d"));
    try std.testing.expect(!isD2DEvent("m.room.message"));
}
