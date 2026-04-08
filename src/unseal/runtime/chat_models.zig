const std = @import("std");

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

    pub fn deinit(self: *SingleTurnResult, allocator: std.mem.Allocator) void {
        allocator.free(self.agent_selector);
        allocator.free(self.resolved_agent_id);
        allocator.free(self.runtime_identity);
        allocator.free(self.assistant_output);
        self.* = undefined;
    }
};
