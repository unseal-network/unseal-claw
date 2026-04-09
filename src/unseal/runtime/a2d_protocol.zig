//! Runtime compatibility shim for A2D protocol logic.
//!
//! Task 2 moves envelope parsing and reply serialization into `src/unseal/a2d/**`
//! while preserving the legacy runtime import surface for incremental migration.

const envelope = @import("../a2d/envelope.zig");
const reply = @import("../a2d/reply.zig");
const types = @import("../a2d/types.zig");
const std = @import("std");

pub const D2DPayload = envelope.D2DPayload;
pub const StsPayload = types.StsPayload;
pub const TaskExecuteContent = envelope.TaskExecuteContent;
pub const ContextAssignContent = envelope.ContextAssignContent;
pub const ToolExecuteContent = envelope.ToolExecuteContent;
pub const CapabilityDescribeRequestContent = envelope.CapabilityDescribeRequestContent;
pub const CapabilityListRequestContent = envelope.CapabilityListRequestContent;
pub const ContextInvalidateContent = envelope.ContextInvalidateContent;
pub const A2DMsgtype = envelope.A2DMsgtype;
pub const MessageMeta = envelope.MessageMeta;
pub const ParsedEnvelope = envelope.ParsedEnvelope;
pub const parseD2DPayload = envelope.parseD2DPayload;
pub const parseTaskExecuteContent = envelope.parseTaskExecuteContent;
pub const parseContextAssignContent = envelope.parseContextAssignContent;
pub const parseToolExecuteContent = envelope.parseToolExecuteContent;
pub const parseCapabilityDescribeContent = envelope.parseCapabilityDescribeContent;
pub const parseCapabilityListContent = envelope.parseCapabilityListContent;
pub const parseContextInvalidateContent = envelope.parseContextInvalidateContent;
pub const parseEnvelope = envelope.parseEnvelope;
pub const extractInnerContent = envelope.extractInnerContent;
pub const parseCommand = envelope.parseCommand;

pub const MessageMetaView = reply.MessageMetaView;
pub const ContextRequestContent = reply.ContextRequestContent;
pub const TaskAcceptedContent = reply.TaskAcceptedContent;
pub const ToolAcceptedContent = reply.ToolAcceptedContent;
pub const TaskResultStatus = reply.TaskResultStatus;
pub const TaskResultContent = reply.TaskResultContent;
pub const TaskProgressContent = reply.TaskProgressContent;
pub const ToolResultStatus = reply.ToolResultStatus;
pub const ToolResultContent = reply.ToolResultContent;
pub const CapabilityKind = reply.CapabilityKind;
pub const CapabilityDescriptor = reply.CapabilityDescriptor;
pub const CapabilityListResultContent = reply.CapabilityListResultContent;
pub const CapabilityDescribeResultContent = reply.CapabilityDescribeResultContent;
pub const ErrorContent = reply.ErrorContent;
pub const serializeContextRequest = reply.serializeContextRequest;
pub const serializeTaskAccepted = reply.serializeTaskAccepted;
pub const serializeToolAccepted = reply.serializeToolAccepted;
pub const serializeTaskResult = reply.serializeTaskResult;
pub const serializeTaskProgress = reply.serializeTaskProgress;
pub const serializeToolResult = reply.serializeToolResult;
pub const serializeCapabilityListResult = reply.serializeCapabilityListResult;
pub const serializeCapabilityDescribeResult = reply.serializeCapabilityDescribeResult;
pub const serializeError = reply.serializeError;

/// Runtime compatibility classifier for current callers.
/// This stays allocation-free and returns `.unknown` on malformed input.
pub fn parseMsgtype(content_json: []const u8) A2DMsgtype {
    const needle = "\"msgtype\"";
    const idx = std.mem.indexOf(u8, content_json, needle) orelse return .unknown;
    const after = content_json[idx + needle.len ..];

    var i: usize = 0;
    while (i < after.len and (after[i] == ' ' or after[i] == ':' or after[i] == '\t' or after[i] == '\n' or after[i] == '\r')) : (i += 1) {}
    if (i >= after.len or after[i] != '"') return .unknown;

    i += 1;
    const start = i;
    while (i < after.len and after[i] != '"') : (i += 1) {}
    if (i >= after.len) return .unknown;

    const value = after[start..i];
    if (std.mem.eql(u8, value, "context.request")) return .context_request;
    if (std.mem.eql(u8, value, "context.assign")) return .context_assign;
    if (std.mem.eql(u8, value, "context.invalidate")) return .context_invalidate;
    if (std.mem.eql(u8, value, "task.execute")) return .task_execute;
    if (std.mem.eql(u8, value, "task.accepted")) return .task_accepted;
    if (std.mem.eql(u8, value, "task.progress")) return .task_progress;
    if (std.mem.eql(u8, value, "task.result")) return .task_result;
    if (std.mem.eql(u8, value, "task.cancel")) return .task_cancel;
    if (std.mem.eql(u8, value, "tool.execute")) return .tool_execute;
    if (std.mem.eql(u8, value, "tool.accepted")) return .tool_accepted;
    if (std.mem.eql(u8, value, "tool.progress")) return .tool_progress;
    if (std.mem.eql(u8, value, "tool.output")) return .tool_output;
    if (std.mem.eql(u8, value, "tool.result")) return .tool_result;
    if (std.mem.eql(u8, value, "tool.cancel")) return .tool_cancel;
    if (std.mem.eql(u8, value, "capability.list")) return .capability_list;
    if (std.mem.eql(u8, value, "capability.list.result")) return .capability_list_result;
    if (std.mem.eql(u8, value, "capability.describe")) return .capability_describe;
    if (std.mem.eql(u8, value, "capability.describe.result")) return .capability_describe_result;
    if (std.mem.eql(u8, value, "error")) return .@"error";
    if (std.mem.eql(u8, value, "task.forward")) return .task_forward;
    return .unknown;
}
