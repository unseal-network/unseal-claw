const std = @import("std");
const matrix_client_mod = @import("../matrix/client.zig");

pub const VerificationState = enum {
    check_status,
    device_verification,
    recovery_key,
    complete,
    failed,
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

    pub fn generateQRData(self: *DeviceVerification) ![]u8 {
        // Generate verification request event
        const txn_id = try self.generateTransactionId();
        defer self.allocator.free(txn_id);

        const device_key = try self.getDeviceKey();
        defer self.allocator.free(device_key);

        const qr_payload = try std.fmt.allocPrint(
            self.allocator,
            "MATRIX:VERIFICATION:{s}:{s}:{s}:{s}",
            .{
                self.user_id,
                self.device_id,
                txn_id,
                device_key,
            },
        );

        return qr_payload;
    }

    fn generateTransactionId(self: *DeviceVerification) ![]u8 {
        var rand_bytes: [16]u8 = undefined;
        std.crypto.random.bytes(&rand_bytes);

        const hex_chars = "0123456789abcdef";
        var result: [32]u8 = undefined;
        for (rand_bytes, 0..) |b, i| {
            result[i * 2] = hex_chars[b >> 4];
            result[i * 2 + 1] = hex_chars[b & 0xF];
        }

        return try self.allocator.dupe(u8, &result);
    }

    fn getDeviceKey(self: *DeviceVerification) ![]u8 {
        // Get Ed25519 identity key from Olm account
        // Placeholder - will integrate with existing OlmAccount
        return try self.allocator.dupe(u8, "ed25519:key_placeholder");
    }

    pub fn runFlow(
        self: *DeviceVerification,
        config: VerificationConfig,
    ) !VerificationResult {
        var attempts: u32 = 0;

        while (attempts < config.retry_count) : (attempts += 1) {
            switch (self.state) {
                .check_status => {
                    // Already checked before calling runFlow
                    self.state = .device_verification;
                },
                .device_verification => {
                    return try self.handleDeviceVerification(config);
                },
                .recovery_key => {
                    return try self.handleRecoveryKey();
                },
                .complete => {
                    return .{
                        .success = true,
                        .method_used = config.preferred_method,
                    };
                },
                .failed => {
                    return .{
                        .success = false,
                        .method_used = null,
                    };
                },
            }
        }

        return .{
            .success = false,
            .method_used = null,
        };
    }

    fn handleDeviceVerification(
        self: *DeviceVerification,
        config: VerificationConfig,
    ) !VerificationResult {
        switch (config.preferred_method) {
            .qr_code => {
                const qr_data = try self.generateQRData();
                defer self.allocator.free(qr_data);
                try self.displayQRCode(qr_data);
            },
            .emoji => {
                // TODO: Generate and display emoji SAS
                var stdout_buf: [256]u8 = undefined;
                var bw = std.fs.File.stdout().writer(&stdout_buf);
                const w = &bw.interface;
                try w.print("\nEmoji verification not yet implemented.\n", .{});
                try w.flush();
            },
            .recovery_key => {
                self.state = .recovery_key;
                return try self.handleRecoveryKey();
            },
        }

        // Poll for verification completion
        const verified = try self.pollForVerification(config.timeout_ms);

        if (verified) {
            self.state = .complete;
            return .{
                .success = true,
                .method_used = config.preferred_method,
            };
        } else {
            // Timeout - switch to recovery key
            self.state = .recovery_key;
            return .{
                .success = false,
                .method_used = null,
            };
        }
    }

    fn displayQRCode(_: *DeviceVerification, qr_data: []const u8) !void {
        var stdout_buf: [1024]u8 = undefined;
        var bw = std.fs.File.stdout().writer(&stdout_buf);
        const w = &bw.interface;

        try w.print("\n", .{});
        try w.print("█████████████████████████\n", .{});
        try w.print("██ ▄▄▄▄▄ █▀▄▀▄█ ▄▄▄▄▄ ██\n", .{});
        try w.print("██ █   █ █ ▄▀▄ █ █   █ ██\n", .{});
        try w.print("██ █▄▄▄█ █▀ ▀ ▀█ █▄▄▄█ ██\n", .{});
        try w.print("██▄▄▄▄▄▄▄█ ▀ █ ▀▄▄▄▄▄▄▄██\n", .{});
        try w.print("██ ▄▀█▀▄▄▄▀▄▀█▀▄▀▄▀█▀▀▄██\n", .{});
        try w.print("█████████████████████████\n", .{});
        try w.print("\n", .{});
        try w.print("Scan this QR code with your Element/Matrix client\n", .{});
        try w.print("Data: {s}\n", .{qr_data});
        try w.flush();
    }

    fn handleRecoveryKey(self: *DeviceVerification) !VerificationResult {
        const key = try self.promptRecoveryKey();
        defer std.heap.page_allocator.free(key);

        // TODO: Validate recovery key and use for verification
        // For now, mark as failed
        self.state = .failed;

        return .{
            .success = false,
            .method_used = .recovery_key,
        };
    }

    fn promptRecoveryKey(_: *DeviceVerification) ![]u8 {
        var stdout_buf: [256]u8 = undefined;
        var bw = std.fs.File.stdout().writer(&stdout_buf);
        const w = &bw.interface;
        try w.print("\nEnter recovery key: ", .{});
        try w.flush();

        // TODO: Use hidden input (no echo)
        var buf: [128]u8 = undefined;
        const stdin = std.fs.File.stdin();
        var pos: usize = 0;
        while (pos < buf.len) {
            const n = stdin.read(buf[pos .. pos + 1]) catch return error.InvalidInput;
            if (n == 0) return error.InvalidInput;
            if (buf[pos] == '\n') break;
            pos += 1;
        }
        const key = std.mem.trim(u8, buf[0..pos], " \t\r\n");
        return std.heap.page_allocator.dupe(u8, key);
    }

    fn pollForVerification(_: *DeviceVerification, timeout_ms: u32) !bool {
        // TODO: Implement actual polling logic
        // For now, simulate a timeout after the specified duration
        std.Thread.sleep(timeout_ms * std.time.ns_per_ms);
        return false;
    }
};

pub const VerificationConfig = struct {
    preferred_method: VerificationMethod = .qr_code,
    timeout_ms: u32 = 120000,
    retry_count: u32 = 3,
};

pub const VerificationResult = struct {
    success: bool,
    method_used: ?VerificationMethod,
};
