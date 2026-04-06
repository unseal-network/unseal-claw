const std = @import("std");

/// Loaded/saved credentials shared by setup and legacy bridge code.
pub const Credentials = struct {
    homeserver: []u8,
    access_token: []u8,
    device_id: []u8,
    user_id: []u8,
    /// Long-lived MAS device session token used to exchange for fresh access_tokens.
    /// Optional and absent in older credentials files.
    device_session_token: ?[]u8 = null,

    pub fn deinit(self: *Credentials, allocator: std.mem.Allocator) void {
        allocator.free(self.homeserver);
        allocator.free(self.access_token);
        allocator.free(self.device_id);
        allocator.free(self.user_id);
        if (self.device_session_token) |dst| allocator.free(dst);
    }
};
