const std = @import("std");

pub const VerificationState = enum {
    check_status,
    device_verification,
    recovery_key,
    complete,
    error,
};

pub const VerificationMethod = enum {
    qr_code,
    emoji,
    recovery_key,
};

pub const DeviceVerification = struct {
    allocator: std.mem.Allocator,
    state: VerificationState,
    access_token: []const u8,
    homeserver: []const u8,
    device_id: []const u8,
    user_id: []const u8,

    pub fn init(allocator: std.mem.Allocator, homeserver: []const u8, access_token: []const u8, device_id: []const u8, user_id: []const u8) DeviceVerification {
        return .{
            .allocator = allocator,
            .state = .check_status,
            .access_token = access_token,
            .homeserver = homeserver,
            .device_id = device_id,
            .user_id = user_id,
        };
    }
};

pub fn runFlow(self: *DeviceVerification, config: VerificationConfig) !VerificationResult {
    _ = self;
    _ = config;
    return error.NotImplemented;
}

pub const VerificationConfig = struct {
    preferred_method: VerificationMethod = .qr_code,
    timeout_ms: u32 = 120000,
    retry_count: u32 = 3,
};

pub const VerificationResult = struct {
    success: bool,
    method_used: ?VerificationMethod,
};
