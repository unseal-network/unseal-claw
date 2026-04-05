const std = @import("std");
const matrix_client_mod = @import("../matrix/client.zig");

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

    pub fn checkStatus(self: *DeviceVerification, transport: matrix_client_mod.TransportFn) !bool {
        // Query device keys from server
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/keys/query",
            .{self.homeserver},
        );
        defer self.allocator.free(url);

        const request_body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"device_keys\":{{\"{s}\":[]}}}}",
            .{self.user_id},
        );
        defer self.allocator.free(request_body);

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);

        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const req = matrix_client_mod.HttpRequest{
            .method = "POST",
            .url = url,
            .body = request_body,
            .headers = &headers,
        };

        const resp = try transport(self.allocator, req);
        defer self.allocator.free(resp.body);

        if (resp.status != 200) {
            return error.StatusCheckFailed;
        }

        // Parse response to check if device has signatures
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();

        // Check if our device has cross-signing signatures
        const device_keys = parsed.value.object.get("device_keys") orelse return false;
        const user_devices = device_keys.object.get(self.user_id) orelse return false;
        const our_device = user_devices.object.get(self.device_id) orelse return false;

        // Check for signatures field indicating verification
        return our_device.object.get("signatures") != null;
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
