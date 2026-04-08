const std = @import("std");
const ops_models_mod = @import("ops_models.zig");

pub const ChatMode = enum {
    local,
    online,
};

pub const OutputMode = enum {
    text,
    json,
};

pub const SingleTurnResult = struct {
    mode: ChatMode,
    agent_selector: []u8,
    resolved_agent_id: []u8,
    runtime_identity: []u8,
    assistant_output: []u8,
    session_turn_index: usize,
    room_history_count: usize,
    dm_room_id: ?[]u8 = null,
    route_kind: ?ops_models_mod.SendRouteKind = null,
    direct_message_resolution: ?ops_models_mod.DirectMessageResolution = null,
    target_user_id: ?[]u8 = null,
    sent_event_id: ?[]u8 = null,
    transaction_id: ?[]u8 = null,
    reply_event_id: ?[]u8 = null,
    reply_sender: ?[]u8 = null,
    reply_message_type: ?[]u8 = null,
    reply_origin_server_ts: ?i64 = null,

    pub fn deinit(self: *SingleTurnResult, allocator: std.mem.Allocator) void {
        allocator.free(self.agent_selector);
        allocator.free(self.resolved_agent_id);
        allocator.free(self.runtime_identity);
        allocator.free(self.assistant_output);
        if (self.dm_room_id) |value| allocator.free(value);
        if (self.target_user_id) |value| allocator.free(value);
        if (self.sent_event_id) |value| allocator.free(value);
        if (self.transaction_id) |value| allocator.free(value);
        if (self.reply_event_id) |value| allocator.free(value);
        if (self.reply_sender) |value| allocator.free(value);
        if (self.reply_message_type) |value| allocator.free(value);
        self.* = undefined;
    }
};
