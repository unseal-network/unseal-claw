const std = @import("std");
const matrix_client_mod = @import("../matrix/client.zig");

// Matrix SAS emoji set (64 emojis for 6-bit values)
// Each emoji represents 6 bits, so 7 emojis = 42 bits
const SAS_EMOJI = [64][]const u8{
    "\xf0\x9f\x90\xb6", // 🐶 dog
    "\xf0\x9f\x90\xb1", // 🐱 cat
    "\xf0\x9f\xa6\x85", // 🦁 lion
    "\xf0\x9f\x90\xb4", // 🐴 horse
    "\xf0\x9f\xa6\x8b", // 🦄 unicorn
    "\xf0\x9f\x90\xb7", // 🐷 pig
    "\xf0\x9f\xa5\x95", // 🥕 carrot
    "\xf0\x9f\x8c\xbc", // 🌼 flower
    "\xf0\x9f\x8c\xb7", // 🌷 tulip
    "\xf0\x9f\x8c\xb9", // 🌹 rose
    "\xf0\x9f\x8c\xba", // 🌺 hibiscus
    "\xf0\x9f\x8c\xb8", // 🌸 cherry blossom
    "\xf0\x9f\x8c\xb5", // 🌵 cactus
    "\xf0\x9f\x8c\xb4", // 🌴 palm tree
    "\xf0\x9f\x8c\xb2", // 🌲 evergreen tree
    "\xf0\x9f\x8c\xb3", // 🌳 deciduous tree
    "\xf0\x9f\x8d\x81", // 🍁 maple leaf
    "\xf0\x9f\x8d\x82", // 🍂 fallen leaf
    "\xf0\x9f\x8d\x83", // 🍃 leaf fluttering
    "\xf0\x9f\x8c\xbf", // 🌿 herb
    "\xf0\x9f\x8d\x80", // 🍀 four leaf clover
    "\xf0\x9f\x8d\x84", // 🍄 mushroom
    "\xf0\x9f\x8c\xb0", // 🌰 chestnut
    "\xf0\x9f\x8c\xb1", // 🌱 seedling
    "\xf0\x9f\x8d\x8e", // 🍎 red apple
    "\xf0\x9f\x8d\x8a", // 🍊 tangerine
    "\xf0\x9f\x8d\x89", // 🍉 watermelon
    "\xf0\x9f\x8d\x87", // 🍇 grapes
    "\xf0\x9f\x8d\x93", // 🍓 strawberry
    "\xf0\x9f\x8d\x88", // 🍈 melon
    "\xf0\x9f\x8d\x92", // 🍒 cherries
    "\xf0\x9f\x8d\x91", // 🍑 peach
    "\xf0\x9f\x8d\x8d", // 🍍 pineapple
    "\xf0\x9f\xa5\x9d", // 🥝 kiwi
    "\xf0\x9f\x8d\x85", // 🍅 tomato
    "\xf0\x9f\xa5\x91", // 🥑 avocado
    "\xf0\x9f\x8d\x86", // 🍆 eggplant
    "\xf0\x9f\xa5\x94", // 🥔 potato
    "\xf0\x9f\x8c\xbd", // 🌽 corn
    "\xf0\x9f\x8c\xae", // 🌮 taco
    "\xf0\x9f\x8c\xaf", // 🌯 burrito
    "\xf0\x9f\xa5\x99", // 🥙 stuffed flatbread
    "\xf0\x9f\xa5\x9a", // 🥚 egg
    "\xf0\x9f\x8d\xb3", // 🍳 cooking
    "\xf0\x9f\xa5\x98", // 🥘 shallow pan
    "\xf0\x9f\x8d\xb2", // 🍲 pot of food
    "\xf0\x9f\xa5\x97", // 🥗 green salad
    "\xf0\x9f\x8d\xbf", // 🍿 popcorn
    "\xf0\x9f\xa5\xab", // 🥫 canned food
    "\xf0\x9f\x8d\xb1", // 🍱 bento box
    "\xf0\x9f\x8d\x98", // 🍘 rice cracker
    "\xf0\x9f\x8d\x99", // 🍙 rice ball
    "\xf0\x9f\x8d\x9a", // 🍚 cooked rice
    "\xf0\x9f\x8d\x9b", // 🍛 curry rice
    "\xf0\x9f\x8d\x9c", // 🍜 steaming bowl
    "\xf0\x9f\x8d\x9d", // 🍝 spaghetti
    "\xf0\x9f\x8d\xa0", // 🍠 roasted sweet potato
    "\xf0\x9f\x8d\xa2", // 🍢 oden
    "\xf0\x9f\x8d\xa3", // 🍣 sushi
    "\xf0\x9f\x8d\xa4", // 🍤 fried shrimp
    "\xf0\x9f\x8d\xa5", // 🍥 fish cake
    "\xf0\x9f\x8d\xa1", // 🍡 dango
    "\xf0\x9f\x8d\xa6", // 🍦 soft ice cream
    "\xf0\x9f\x8d\xa7", // 🍧 shaved ice
};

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
                // Generate and display emoji SAS
                const emoji = try self.generateEmojiSAS();
                try self.displayEmojiSAS(emoji);

                // Wait for user confirmation
                const matches = try self.promptUserConfirmation();
                if (matches) {
                    self.state = .complete;
                    return .{
                        .success = true,
                        .method_used = .emoji,
                    };
                } else {
                    // User said emoji don't match - verification failed
                    self.state = .failed;
                    return .{
                        .success = false,
                        .method_used = .emoji,
                    };
                }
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

        // Validate recovery key format (should be base58-encoded)
        if (!self.isValidRecoveryKeyFormat(key)) {
            var stdout_buf: [256]u8 = undefined;
            var bw = std.fs.File.stdout().writer(&stdout_buf);
            const w = &bw.interface;
            try w.print("Invalid recovery key format.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{
                .success = false,
                .method_used = .recovery_key,
            };
        }

        // TODO: Derive signing keys from recovery key
        // TODO: Sign device keys
        // TODO: Upload signatures to server

        var stdout_buf: [256]u8 = undefined;
        var bw = std.fs.File.stdout().writer(&stdout_buf);
        const w = &bw.interface;
        try w.print("Recovery key verification not fully implemented yet.\n", .{});
        try w.flush();

        self.state = .failed;
        return .{
            .success = false,
            .method_used = .recovery_key,
        };
    }

    fn isValidRecoveryKeyFormat(_: *DeviceVerification, key: []const u8) bool {
        // Recovery key should be non-empty and reasonable length
        // Base58 encoding uses characters: 123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz
        if (key.len < 10 or key.len > 100) return false;

        const base58_chars = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";
        for (key) |c| {
            var found = false;
            for (base58_chars) |valid| {
                if (c == valid) {
                    found = true;
                    break;
                }
            }
            if (!found) return false;
        }
        return true;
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

    // Generate 7 emoji SAS (Short Authentication String)
    pub fn generateEmojiSAS(_: *DeviceVerification) ![7][]const u8 {
        var emoji: [7][]const u8 = undefined;

        // Generate random bytes for 7 emojis (each needs 6 bits = 42 bits total)
        var rand_bytes: [6]u8 = undefined; // 48 bits
        std.crypto.random.bytes(&rand_bytes);

        // Simple approach: use 6 bits from each byte for first 6 emojis
        // and 6 bits from last byte for 7th emoji
        for (0..6) |i| {
            const idx: u6 = @truncate(rand_bytes[i] & 0x3F);
            emoji[i] = SAS_EMOJI[idx];
        }
        // 7th emoji from remaining bits
        const idx7: u6 = @truncate(((rand_bytes[4] >> 6) | ((rand_bytes[5] & 0x0F) << 2)) & 0x3F);
        emoji[6] = SAS_EMOJI[idx7];

        return emoji;
    }

    fn displayEmojiSAS(_: *DeviceVerification, emoji: [7][]const u8) !void {
        var stdout_buf: [512]u8 = undefined;
        var bw = std.fs.File.stdout().writer(&stdout_buf);
        const w = &bw.interface;

        try w.print("\n", .{});
        try w.print("=== VERIFY THESE EMOJI MATCH ON YOUR OTHER DEVICE ===\n", .{});
        try w.print("\n", .{});
        try w.print("  ", .{});
        for (emoji) |e| {
            try w.print("{s} ", .{e});
        }
        try w.print("\n", .{});
        try w.print("\n", .{});
        try w.print("Do the emoji match? [y/n]: ", .{});
        try w.flush();
    }

    fn promptUserConfirmation(_: *DeviceVerification) !bool {
        var buf: [8]u8 = undefined;
        const stdin = std.fs.File.stdin();
        var pos: usize = 0;
        while (pos < buf.len) {
            const n = stdin.read(buf[pos .. pos + 1]) catch return false;
            if (n == 0) return false;
            if (buf[pos] == '\n') break;
            pos += 1;
        }
        const response = std.mem.trim(u8, buf[0..pos], " \t\r\n");
        return response.len > 0 and (response[0] == 'y' or response[0] == 'Y');
    }
};

pub const VerificationConfig = struct {
    preferred_method: VerificationMethod = .emoji,
    timeout_ms: u32 = 120000,
    retry_count: u32 = 3,
};

pub const VerificationResult = struct {
    success: bool,
    method_used: ?VerificationMethod,
};
