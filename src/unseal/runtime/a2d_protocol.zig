//! Runtime compatibility shim for A2D protocol logic.
//!
//! Task 2 moves envelope parsing and reply serialization into `src/unseal/a2d/**`
//! while preserving the legacy runtime import surface for incremental migration.

const envelope = @import("../a2d/envelope.zig");
const reply = @import("../a2d/reply.zig");

pub const D2DPayload = envelope.D2DPayload;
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
pub const parseMsgtype = envelope.parseMsgtype;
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
