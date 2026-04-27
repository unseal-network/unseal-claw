const std = @import("std");
const std_compat = @import("compat");
const builtin = @import("builtin");
const device_verification_messages = @import("device_verification_messages.zig");
const device_verification_session = @import("device_verification_session.zig");
const device_verification_debug = @import("device_verification_debug.zig");
const matrix_client_mod = @import("../matrix/client.zig");
const matrix_daemon_mod = @import("../matrix/daemon.zig");
const matrix_store_mod = @import("../matrix/store.zig");
const runtime_auth_mod = @import("../runtime_auth.zig");
const olm_mod = @import("olm.zig");

// Matrix SAS emoji set (64 emojis for 6-bit values)
// Each emoji represents 6 bits, so 7 emojis = 42 bits
const SAS_EMOJI = [64][]const u8{
    "\xf0\x9f\x90\xb6", // 🐶
    "\xf0\x9f\x90\xb1", // 🐱
    "\xf0\x9f\xa6\x81", // 🦁
    "\xf0\x9f\x90\x8e", // 🐎
    "\xf0\x9f\xa6\x84", // 🦄
    "\xf0\x9f\x90\xb7", // 🐷
    "\xf0\x9f\x90\x98", // 🐘
    "\xf0\x9f\x90\xb0", // 🐰
    "\xf0\x9f\x90\xbc", // 🐼
    "\xf0\x9f\x90\x93", // 🐓
    "\xf0\x9f\x90\xa7", // 🐧
    "\xf0\x9f\x90\xa2", // 🐢
    "\xf0\x9f\x90\x9f", // 🐟
    "\xf0\x9f\x90\x99", // 🐙
    "\xf0\x9f\xa6\x8b", // 🦋
    "\xf0\x9f\x8c\xb7", // 🌷
    "\xf0\x9f\x8c\xb3", // 🌳
    "\xf0\x9f\x8c\xb5", // 🌵
    "\xf0\x9f\x8d\x84", // 🍄
    "\xf0\x9f\x8c\x8f", // 🌏
    "\xf0\x9f\x8c\x99", // 🌙
    "\xe2\x98\x81\xef\xb8\x8f", // ☁️
    "\xf0\x9f\x94\xa5", // 🔥
    "\xf0\x9f\x8d\x8c", // 🍌
    "\xf0\x9f\x8d\x8e", // 🍎
    "\xf0\x9f\x8d\x93", // 🍓
    "\xf0\x9f\x8c\xbd", // 🌽
    "\xf0\x9f\x8d\x95", // 🍕
    "\xf0\x9f\x8e\x82", // 🎂
    "\xe2\x9d\xa4\xef\xb8\x8f", // ❤️
    "\xf0\x9f\x99\x82", // 🙂
    "\xf0\x9f\xa4\x96", // 🤖
    "\xf0\x9f\x8e\xa9", // 🎩
    "\xf0\x9f\x91\x93", // 👓
    "\xf0\x9f\x94\xa7", // 🔧
    "\xf0\x9f\x8e\x85", // 🎅
    "\xf0\x9f\x91\x8d", // 👍
    "\xe2\x98\x82\xef\xb8\x8f", // ☂️
    "\xe2\x8c\x9b", // ⌛
    "\xe2\x8f\xb0", // ⏰
    "\xf0\x9f\x8e\x81", // 🎁
    "\xf0\x9f\x92\xa1", // 💡
    "\xf0\x9f\x93\x95", // 📕
    "\xe2\x9c\x8f\xef\xb8\x8f", // ✏️
    "\xf0\x9f\x93\x8e", // 📎
    "\xe2\x9c\x82\xef\xb8\x8f", // ✂️
    "\xf0\x9f\x94\x92", // 🔒
    "\xf0\x9f\x94\x91", // 🔑
    "\xf0\x9f\x94\xa8", // 🔨
    "\xe2\x98\x8e\xef\xb8\x8f", // ☎️
    "\xf0\x9f\x8f\x81", // 🏁
    "\xf0\x9f\x9a\x82", // 🚂
    "\xf0\x9f\x9a\xb2", // 🚲
    "\xe2\x9c\x88\xef\xb8\x8f", // ✈️
    "\xf0\x9f\x9a\x80", // 🚀
    "\xf0\x9f\x8f\x86", // 🏆
    "\xe2\x9a\xbd", // ⚽
    "\xf0\x9f\x8e\xb8", // 🎸
    "\xf0\x9f\x8e\xba", // 🎺
    "\xf0\x9f\x94\x94", // 🔔
    "\xe2\x9a\x93", // ⚓
    "\xf0\x9f\x8e\xa7", // 🎧
    "\xf0\x9f\x93\x81", // 📁
    "\xf0\x9f\x93\x8c", // 📌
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

const VerifiedDeviceOption = struct {
    device_id: []u8,
    display_name: ?[]u8,

    fn deinit(self: VerifiedDeviceOption, allocator: std.mem.Allocator) void {
        allocator.free(self.device_id);
        if (self.display_name) |name| allocator.free(name);
    }
};

const SasEmojiLabel = struct {
    symbol: []const u8,
    name: []const u8,
};

const SAS_EMOJI_LABELS = [64]SasEmojiLabel{
    .{ .symbol = "\xf0\x9f\x90\xb6", .name = "Dog" },
    .{ .symbol = "\xf0\x9f\x90\xb1", .name = "Cat" },
    .{ .symbol = "\xf0\x9f\xa6\x81", .name = "Lion" },
    .{ .symbol = "\xf0\x9f\x90\x8e", .name = "Horse" },
    .{ .symbol = "\xf0\x9f\xa6\x84", .name = "Unicorn" },
    .{ .symbol = "\xf0\x9f\x90\xb7", .name = "Pig" },
    .{ .symbol = "\xf0\x9f\x90\x98", .name = "Elephant" },
    .{ .symbol = "\xf0\x9f\x90\xb0", .name = "Rabbit" },
    .{ .symbol = "\xf0\x9f\x90\xbc", .name = "Panda" },
    .{ .symbol = "\xf0\x9f\x90\x93", .name = "Rooster" },
    .{ .symbol = "\xf0\x9f\x90\xa7", .name = "Penguin" },
    .{ .symbol = "\xf0\x9f\x90\xa2", .name = "Turtle" },
    .{ .symbol = "\xf0\x9f\x90\x9f", .name = "Fish" },
    .{ .symbol = "\xf0\x9f\x90\x99", .name = "Octopus" },
    .{ .symbol = "\xf0\x9f\xa6\x8b", .name = "Butterfly" },
    .{ .symbol = "\xf0\x9f\x8c\xb7", .name = "Flower" },
    .{ .symbol = "\xf0\x9f\x8c\xb3", .name = "Tree" },
    .{ .symbol = "\xf0\x9f\x8c\xb5", .name = "Cactus" },
    .{ .symbol = "\xf0\x9f\x8d\x84", .name = "Mushroom" },
    .{ .symbol = "\xf0\x9f\x8c\x8f", .name = "Globe" },
    .{ .symbol = "\xf0\x9f\x8c\x99", .name = "Moon" },
    .{ .symbol = "\xe2\x98\x81\xef\xb8\x8f", .name = "Cloud" },
    .{ .symbol = "\xf0\x9f\x94\xa5", .name = "Fire" },
    .{ .symbol = "\xf0\x9f\x8d\x8c", .name = "Banana" },
    .{ .symbol = "\xf0\x9f\x8d\x8e", .name = "Apple" },
    .{ .symbol = "\xf0\x9f\x8d\x93", .name = "Strawberry" },
    .{ .symbol = "\xf0\x9f\x8c\xbd", .name = "Corn" },
    .{ .symbol = "\xf0\x9f\x8d\x95", .name = "Pizza" },
    .{ .symbol = "\xf0\x9f\x8e\x82", .name = "Cake" },
    .{ .symbol = "\xe2\x9d\xa4\xef\xb8\x8f", .name = "Heart" },
    .{ .symbol = "\xf0\x9f\x99\x82", .name = "Smiley" },
    .{ .symbol = "\xf0\x9f\xa4\x96", .name = "Robot" },
    .{ .symbol = "\xf0\x9f\x8e\xa9", .name = "Hat" },
    .{ .symbol = "\xf0\x9f\x91\x93", .name = "Glasses" },
    .{ .symbol = "\xf0\x9f\x94\xa7", .name = "Spanner" },
    .{ .symbol = "\xf0\x9f\x8e\x85", .name = "Santa" },
    .{ .symbol = "\xf0\x9f\x91\x8d", .name = "Thumbs Up" },
    .{ .symbol = "\xe2\x98\x82\xef\xb8\x8f", .name = "Umbrella" },
    .{ .symbol = "\xe2\x8c\x9b", .name = "Hourglass" },
    .{ .symbol = "\xe2\x8f\xb0", .name = "Clock" },
    .{ .symbol = "\xf0\x9f\x8e\x81", .name = "Gift" },
    .{ .symbol = "\xf0\x9f\x92\xa1", .name = "Light Bulb" },
    .{ .symbol = "\xf0\x9f\x93\x95", .name = "Book" },
    .{ .symbol = "\xe2\x9c\x8f\xef\xb8\x8f", .name = "Pencil" },
    .{ .symbol = "\xf0\x9f\x93\x8e", .name = "Paperclip" },
    .{ .symbol = "\xe2\x9c\x82\xef\xb8\x8f", .name = "Scissors" },
    .{ .symbol = "\xf0\x9f\x94\x92", .name = "Lock" },
    .{ .symbol = "\xf0\x9f\x94\x91", .name = "Key" },
    .{ .symbol = "\xf0\x9f\x94\xa8", .name = "Hammer" },
    .{ .symbol = "\xe2\x98\x8e\xef\xb8\x8f", .name = "Telephone" },
    .{ .symbol = "\xf0\x9f\x8f\x81", .name = "Flag" },
    .{ .symbol = "\xf0\x9f\x9a\x82", .name = "Train" },
    .{ .symbol = "\xf0\x9f\x9a\xb2", .name = "Bicycle" },
    .{ .symbol = "\xe2\x9c\x88\xef\xb8\x8f", .name = "Aeroplane" },
    .{ .symbol = "\xf0\x9f\x9a\x80", .name = "Rocket" },
    .{ .symbol = "\xf0\x9f\x8f\x86", .name = "Trophy" },
    .{ .symbol = "\xe2\x9a\xbd", .name = "Ball" },
    .{ .symbol = "\xf0\x9f\x8e\xb8", .name = "Guitar" },
    .{ .symbol = "\xf0\x9f\x8e\xba", .name = "Trumpet" },
    .{ .symbol = "\xf0\x9f\x94\x94", .name = "Bell" },
    .{ .symbol = "\xe2\x9a\x93", .name = "Anchor" },
    .{ .symbol = "\xf0\x9f\x8e\xa7", .name = "Headphones" },
    .{ .symbol = "\xf0\x9f\x93\x81", .name = "Folder" },
    .{ .symbol = "\xf0\x9f\x93\x8c", .name = "Pin" },
};

pub const DeviceVerification = struct {
    allocator: std.mem.Allocator,
    state: VerificationState,
    access_token: []const u8,
    homeserver: []const u8,
    device_id: []const u8,
    user_id: []const u8,
    debug_verify: bool = false,
    matrix_daemon: ?*matrix_daemon_mod.MatrixDaemon = null,
    runtime_auth: ?*runtime_auth_mod.RuntimeAuth = null,
    test_sas_keypair: ?olm_mod.SasKeyPair = null,
    /// Our Ed25519 identity public key (base64, no padding).
    /// Set by uploadDeviceKeys(); used by sendVerificationMac().
    ed25519_pubkey: ?[]const u8 = null,

    pub fn init(
        allocator: std.mem.Allocator,
        homeserver: []const u8,
        access_token: []const u8,
        device_id: []const u8,
        user_id: []const u8,
        debug_verify: bool,
    ) DeviceVerification {
        return .{
            .allocator = allocator,
            .state = .check_status,
            .access_token = access_token,
            .homeserver = homeserver,
            .device_id = device_id,
            .user_id = user_id,
            .debug_verify = debug_verify,
            .matrix_daemon = null,
            .runtime_auth = null,
            .test_sas_keypair = null,
            .ed25519_pubkey = null,
        };
    }

    pub fn deinit(self: *DeviceVerification) void {
        if (self.ed25519_pubkey) |k| self.allocator.free(k);
        self.ed25519_pubkey = null;
        if (self.test_sas_keypair) |*sas_kp| sas_kp.deinit();
        self.test_sas_keypair = null;
    }

    fn debugCheckpoint(self: *DeviceVerification, comptime fmt: []const u8, args: anytype) void {
        device_verification_debug.logVerificationCheckpoint(self.debug_verify, fmt, args);
    }

    pub fn setMatrixDaemon(
        self: *DeviceVerification,
        daemon: *matrix_daemon_mod.MatrixDaemon,
    ) void {
        self.matrix_daemon = daemon;
    }

    pub fn setRuntimeAuth(
        self: *DeviceVerification,
        runtime_auth: *runtime_auth_mod.RuntimeAuth,
    ) void {
        self.runtime_auth = runtime_auth;
    }

    fn sendAuthorizedRequest(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        req: matrix_client_mod.HttpRequest,
        extra_headers: []const [2][]const u8,
    ) !matrix_client_mod.HttpResponse {
        return self.sendAuthorizedRequestWithRetry(transport, req, extra_headers, true);
    }

    fn sendAuthorizedRequestWithRetry(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        req: matrix_client_mod.HttpRequest,
        extra_headers: []const [2][]const u8,
        allow_refresh_retry: bool,
    ) !matrix_client_mod.HttpResponse {
        var owned_token: ?[]u8 = null;
        defer if (owned_token) |token| self.allocator.free(token);

        const access_token = if (self.runtime_auth) |runtime_auth| blk: {
            owned_token = try runtime_auth.currentAccessToken();
            break :blk owned_token.?;
        } else self.access_token;
        const auth_value = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{access_token});
        defer self.allocator.free(auth_value);

        var headers: std.ArrayListUnmanaged([2][]const u8) = .empty;
        defer headers.deinit(self.allocator);
        try headers.append(self.allocator, .{ "Authorization", auth_value });
        try headers.appendSlice(self.allocator, extra_headers);

        var request = req;
        request.headers = try headers.toOwnedSlice(self.allocator);
        defer self.allocator.free(request.headers.?);

        const response = try transport(self.allocator, request);
        if (!allow_refresh_retry or self.runtime_auth == null) return response;
        if (response.status != 401 and response.status != 403) return response;

        self.runtime_auth.?.refreshAccessToken(access_token) catch return response;
        self.allocator.free(response.body);
        return self.sendAuthorizedRequestWithRetry(transport, req, extra_headers, false);
    }

    const PreservedSignature = struct {
        key_id: []u8,
        signature: []u8,

        fn deinit(self: PreservedSignature, allocator: std.mem.Allocator) void {
            allocator.free(self.key_id);
            allocator.free(self.signature);
        }
    };

    fn generateSasKeyPair(self: *DeviceVerification) !olm_mod.SasKeyPair {
        if (builtin.is_test) {
            if (self.test_sas_keypair) |sas_kp| {
                self.test_sas_keypair = null;
                return sas_kp;
            }
        }
        return olm_mod.SasKeyPair.generate(self.allocator);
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

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const req = matrix_client_mod.HttpRequest{
            .method = "POST",
            .url = url,
            .body = request_body,
        };

        const resp = try self.sendAuthorizedRequest(transport, req, &headers);
        defer self.allocator.free(resp.body);

        if (resp.status != 200) {
            return error.StatusCheckFailed;
        }

        // Parse response to check if device has signatures
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();

        // A device is considered "verified" only when it is signed by the
        // account's current self-signing key, not merely by any historical
        // non-self signature.
        const device_keys = parsed.value.object.get("device_keys") orelse return false;
        const user_devices = device_keys.object.get(self.user_id) orelse return false;
        const our_device = user_devices.object.get(self.device_id) orelse return false;
        return deviceSignedByCurrentSelfSigningKey(parsed.value.object, our_device.object, self.user_id);
    }

    /// Find other verified devices that can verify us
    pub fn findVerifiedDevices(self: *DeviceVerification, transport: matrix_client_mod.TransportFn) ![]VerifiedDeviceOption {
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

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const req = matrix_client_mod.HttpRequest{
            .method = "POST",
            .url = url,
            .body = request_body,
        };

        const resp = try self.sendAuthorizedRequest(transport, req, &headers);
        defer self.allocator.free(resp.body);

        if (resp.status != 200) {
            return error.QueryFailed;
        }

        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();

        var verified_devices: std.ArrayListUnmanaged(VerifiedDeviceOption) = .empty;
        errdefer {
            for (verified_devices.items) |d| d.deinit(self.allocator);
            verified_devices.deinit(self.allocator);
        }

        const device_keys = parsed.value.object.get("device_keys") orelse return verified_devices.toOwnedSlice(self.allocator);
        const user_devices = device_keys.object.get(self.user_id) orelse return verified_devices.toOwnedSlice(self.allocator);

        var iter = user_devices.object.iterator();
        while (iter.next()) |entry| {
            const device_id = entry.key_ptr.*;
            // Skip our own device
            if (std.mem.eql(u8, device_id, self.device_id)) continue;

            const device_info = entry.value_ptr.*;
            if (deviceSignedByCurrentSelfSigningKey(parsed.value.object, device_info.object, self.user_id)) {
                const owned_device_id = try self.allocator.dupe(u8, device_id);
                errdefer self.allocator.free(owned_device_id);

                var display_name: ?[]u8 = null;
                if (device_info.object.get("unsigned")) |unsigned_value| {
                    if (unsigned_value == .object) {
                        if (unsigned_value.object.get("device_display_name")) |display_name_value| {
                            if (display_name_value == .string and display_name_value.string.len != 0) {
                                display_name = try self.allocator.dupe(u8, display_name_value.string);
                            }
                        }
                    }
                }
                errdefer if (display_name) |name| self.allocator.free(name);

                try verified_devices.append(self.allocator, .{
                    .device_id = owned_device_id,
                    .display_name = display_name,
                });
            }
        }

        return verified_devices.toOwnedSlice(self.allocator);
    }

    fn deviceSignedByCurrentSelfSigningKey(
        root: std.json.ObjectMap,
        device_obj: std.json.ObjectMap,
        user_id: []const u8,
    ) bool {
        const self_signing_keys = root.get("self_signing_keys") orelse return false;
        if (self_signing_keys != .object) return false;
        const user_self_signing = self_signing_keys.object.get(user_id) orelse return false;
        if (user_self_signing != .object) return false;
        const keys = user_self_signing.object.get("keys") orelse return false;
        if (keys != .object) return false;
        var key_iter = keys.object.iterator();
        const current_self_signing_key = if (key_iter.next()) |entry| entry.key_ptr.* else return false;

        const signatures = device_obj.get("signatures") orelse return false;
        if (signatures != .object) return false;
        const user_signatures = signatures.object.get(user_id) orelse return false;
        if (user_signatures != .object) return false;
        return user_signatures.object.contains(current_self_signing_key);
    }

    /// Upload device keys to the homeserver via POST /_matrix/client/v3/keys/upload.
    ///
    /// This must be called before sending a verification request so that other
    /// devices can look up our Ed25519/Curve25519 public keys.
    ///
    /// The `device_keys` object (without the `signatures` field) is serialised as
    /// canonical JSON (sorted keys, no whitespace) and signed with the Ed25519
    /// identity key via libolm's `olm_account_sign`.  The resulting signature is
    /// placed in `device_keys.signatures.<user_id>.ed25519:<device_id>`.
    pub fn uploadDeviceKeys(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        account: olm_mod.OlmAccount,
    ) !void {
        // Retrieve identity keys from libolm — returns JSON like:
        //   {"curve25519":"<b64>","ed25519":"<b64>"}
        const identity_json = try account.identityKeys(self.allocator);
        defer self.allocator.free(identity_json);

        const id_parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, identity_json, .{});
        defer id_parsed.deinit();

        const curve25519_b64 = (id_parsed.value.object.get("curve25519") orelse return error.MissingCurve25519Key).string;
        const ed25519_b64 = (id_parsed.value.object.get("ed25519") orelse return error.MissingEd25519Key).string;

        // Cache our Ed25519 pubkey so sendVerificationMac can use it later.
        if (self.ed25519_pubkey) |old| self.allocator.free(old);
        self.ed25519_pubkey = try self.allocator.dupe(u8, ed25519_b64);

        const preserved_signatures = try self.fetchExistingCrossSigningSignatures(transport);
        defer {
            for (preserved_signatures) |entry| entry.deinit(self.allocator);
            self.allocator.free(preserved_signatures);
        }

        // Build the device_keys object as canonical JSON (keys sorted, no whitespace).
        // Field order — alphabetical per Matrix spec canonical JSON:
        //   algorithms, device_id, keys, user_id
        // keys sub-object: curve25519:<id>, ed25519:<id>  (alphabetical)
        const keys_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"algorithms\":[\"m.olm.v1.curve25519-aes-sha2\",\"m.megolm.v1.aes-sha2\"]," ++
                "\"device_id\":\"{s}\"," ++
                "\"keys\":{{\"curve25519:{s}\":\"{s}\",\"ed25519:{s}\":\"{s}\"}}," ++
                "\"user_id\":\"{s}\"}}",
            .{
                self.device_id,
                self.device_id,
                curve25519_b64,
                self.device_id,
                ed25519_b64,
                self.user_id,
            },
        );
        defer self.allocator.free(keys_json);

        // Sign the canonical JSON with libolm.
        const signature_b64 = try account.sign(self.allocator, keys_json);
        defer self.allocator.free(signature_b64);

        // Build the full upload body including the signature.
        const sig_key = try std.fmt.allocPrint(self.allocator, "ed25519:{s}", .{self.device_id});
        defer self.allocator.free(sig_key);

        // Build the upload body: device_keys object with signatures field inserted,
        // plus an empty one_time_keys map.
        var upload_body_buf = std.array_list.Managed(u8).init(self.allocator);
        defer upload_body_buf.deinit();
        const upload_writer = upload_body_buf.writer();
        try upload_writer.print(
            "{{\"device_keys\":{{\"algorithms\":[\"m.olm.v1.curve25519-aes-sha2\",\"m.megolm.v1.aes-sha2\"]," ++
                "\"device_id\":\"{s}\"," ++
                "\"keys\":{{\"curve25519:{s}\":\"{s}\",\"ed25519:{s}\":\"{s}\"}}," ++
                "\"signatures\":{{\"{s}\":{{\"{s}\":\"{s}\"",
            .{
                self.device_id,
                self.device_id,
                curve25519_b64,
                self.device_id,
                ed25519_b64,
                self.user_id,
                sig_key,
                signature_b64,
            },
        );
        for (preserved_signatures) |entry| {
            try upload_writer.print(",{f}:{f}", .{
                std.json.fmt(entry.key_id, .{}),
                std.json.fmt(entry.signature, .{}),
            });
        }
        try upload_writer.print("}}}},\"user_id\":\"{s}\"}},\"one_time_keys\":{{}}}}", .{self.user_id});
        const upload_body = try upload_body_buf.toOwnedSlice();
        defer self.allocator.free(upload_body);

        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/keys/upload",
            .{self.homeserver},
        );
        defer self.allocator.free(url);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const resp = try self.sendAuthorizedRequest(transport, .{
            .method = "POST",
            .url = url,
            .body = upload_body,
        }, &headers);
        defer self.allocator.free(resp.body);

        if (resp.status < 200 or resp.status >= 300) {
            std.log.warn("uploadDeviceKeys: server returned {d}: {s}", .{ resp.status, resp.body });
            return error.UploadDeviceKeysFailed;
        }
        std.log.info("uploadDeviceKeys: keys uploaded successfully (device={s})", .{self.device_id});
    }

    fn fetchExistingCrossSigningSignatures(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
    ) ![]PreservedSignature {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/keys/query",
            .{self.homeserver},
        );
        defer self.allocator.free(url);

        const request_body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"device_keys\":{{\"{s}\":[\"{s}\"]}}}}",
            .{ self.user_id, self.device_id },
        );
        defer self.allocator.free(request_body);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const resp = self.sendAuthorizedRequest(transport, .{
            .method = "POST",
            .url = url,
            .body = request_body,
        }, &headers) catch |err| switch (err) {
            error.StatusCheckFailed, error.QueryFailed, error.DeviceKeysQueryFailed => return self.allocator.alloc(PreservedSignature, 0),
            else => return err,
        };
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return self.allocator.alloc(PreservedSignature, 0);

        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();
        const device_keys = parsed.value.object.get("device_keys") orelse return self.allocator.alloc(PreservedSignature, 0);
        if (device_keys != .object) return error.ExpectedJsonObject;
        const user_devices = device_keys.object.get(self.user_id) orelse return self.allocator.alloc(PreservedSignature, 0);
        if (user_devices != .object) return error.ExpectedJsonObject;
        const our_device = user_devices.object.get(self.device_id) orelse return self.allocator.alloc(PreservedSignature, 0);
        if (our_device != .object) return error.ExpectedJsonObject;
        const signatures = our_device.object.get("signatures") orelse return self.allocator.alloc(PreservedSignature, 0);
        if (signatures != .object) return error.ExpectedJsonObject;
        const user_sigs = signatures.object.get(self.user_id) orelse return self.allocator.alloc(PreservedSignature, 0);
        if (user_sigs != .object) return error.ExpectedJsonObject;

        const self_sig_key = try std.fmt.allocPrint(self.allocator, "ed25519:{s}", .{self.device_id});
        defer self.allocator.free(self_sig_key);

        var preserved: std.ArrayListUnmanaged(PreservedSignature) = .empty;
        errdefer {
            for (preserved.items) |entry| entry.deinit(self.allocator);
            preserved.deinit(self.allocator);
        }

        var iter = user_sigs.object.iterator();
        while (iter.next()) |entry| {
            if (std.mem.eql(u8, entry.key_ptr.*, self_sig_key)) continue;
            if (entry.value_ptr.* != .string) continue;
            try preserved.append(self.allocator, .{
                .key_id = try self.allocator.dupe(u8, entry.key_ptr.*),
                .signature = try self.allocator.dupe(u8, entry.value_ptr.*.string),
            });
        }

        return preserved.toOwnedSlice(self.allocator);
    }

    /// Send verification request to a specific device via to-device message.
    ///
    /// Per Matrix spec https://spec.matrix.org/v1.9/client-server-api/#mkeyverificationrequest
    /// the to-device content includes: from_device, transaction_id, methods, timestamp.
    /// NOTE: msgtype is NOT included — that field is only for in-room (DM) verification events.
    pub fn sendVerificationRequest(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        target_device_id: []const u8,
        txn_id: []const u8,
    ) !void {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/sendToDevice/m.key.verification.request/{s}",
            .{ self.homeserver, txn_id },
        );
        defer self.allocator.free(url);

        // to-device content per Matrix spec — no msgtype field
        const timestamp_ms = std.time.timestamp() * 1000;
        const content_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"from_device\":\"{s}\",\"transaction_id\":\"{s}\",\"methods\":[\"m.sas.v1\"],\"timestamp\":{d}}}",
            .{ self.device_id, txn_id, timestamp_ms },
        );
        defer self.allocator.free(content_json);

        const messages_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"{s}\":{{\"{s}\":{s}}}}}",
            .{ self.user_id, target_device_id, content_json },
        );
        defer self.allocator.free(messages_json);

        const body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"messages\":{s}}}",
            .{messages_json},
        );
        defer self.allocator.free(body);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const req = matrix_client_mod.HttpRequest{
            .method = "PUT",
            .url = url,
            .body = body,
        };

        const resp = try self.sendAuthorizedRequest(transport, req, &headers);
        defer self.allocator.free(resp.body);

        if (resp.status < 200 or resp.status >= 300) {
            std.log.warn("sendVerificationRequest: server returned {d}: {s}", .{ resp.status, resp.body });
            return error.SendRequestFailed;
        }
    }

    fn requireMatrixDaemon(self: *DeviceVerification) !*matrix_daemon_mod.MatrixDaemon {
        return self.matrix_daemon orelse error.MissingMatrixDaemon;
    }

    fn persistVerificationSuccess(
        self: *DeviceVerification,
        method: []const u8,
        ssss_default_key_present: bool,
        recovery_key_path_available: bool,
    ) !void {
        const daemon = try self.requireMatrixDaemon();
        try daemon.store.recordVerificationSuccess(self.user_id, self.device_id, .{
            .last_verified_method = method,
            .last_verified_at_ms = std_compat.time.milliTimestamp(),
            .ssss_default_key_present = ssss_default_key_present,
            .recovery_key_path_available = recovery_key_path_available,
        });
    }

    const WaitResult = struct { event_type: []const u8, content: []u8 };

    fn effectiveToDeviceEventType(row: *const matrix_store_mod.ToDeviceInboxRow) []const u8 {
        return row.inner_type orelse row.event_type;
    }

    fn toDevicePayloadJson(row: *const matrix_store_mod.ToDeviceInboxRow) []const u8 {
        return row.decrypted_json orelse row.content_json;
    }

    fn sameSyncBatch(lhs: ?[]const u8, rhs: ?[]const u8) bool {
        if (lhs == null or rhs == null) return false;
        return std.mem.eql(u8, lhs.?, rhs.?);
    }

    fn computeDeadline(timeout_ms: u64) i64 {
        return std_compat.time.milliTimestamp() + @as(i64, @intCast(timeout_ms));
    }

    fn remainingTimeoutMs(deadline_ms: i64) ?u32 {
        const now = std_compat.time.milliTimestamp();
        if (now >= deadline_ms) return null;
        const remaining_ms: i64 = deadline_ms - now;
        return @as(u32, @intCast(@min(remaining_ms, std.math.maxInt(u32))));
    }

    fn waitForInboxProgress(deadline_ms: i64) bool {
        const timeout_ms = remainingTimeoutMs(deadline_ms) orelse return false;
        const sleep_ms: u32 = @min(timeout_ms, 10);
        if (sleep_ms == 0) return false;
        std.Thread.sleep(@as(u64, sleep_ms) * std.time.ns_per_ms);
        return true;
    }

    fn openVerificationSubscription(
        self: *DeviceVerification,
        txn_id: []const u8,
    ) !matrix_daemon_mod.ToDeviceSubscription {
        const daemon = try self.requireMatrixDaemon();
        return daemon.subscribeToDevice(self.allocator, .{
            .transaction_id = txn_id,
        }, null);
    }

    fn waitForEitherEvent(
        self: *DeviceVerification,
        event_type_a: []const u8,
        event_type_b: []const u8,
        txn_id: []const u8,
        timeout_ms: u64,
    ) !?WaitResult {
        var subscription = try self.openVerificationSubscription(txn_id);
        defer subscription.daemon.unsubscribeToDevice(subscription);

        const deadline_ms = computeDeadline(timeout_ms);
        while (true) {
            const rows = try subscription.peek(self.allocator);
            defer {
                for (rows) |*row| row.deinit(self.allocator);
                self.allocator.free(rows);
            }

            if (rows.len == 0) {
                if (!waitForInboxProgress(deadline_ms)) return null;
                continue;
            }

            var consumed_through: ?i64 = null;
            var i: usize = 0;
            while (i < rows.len) : (i += 1) {
                const row = &rows[i];
                const effective_type = effectiveToDeviceEventType(row);
                consumed_through = row.journal_id;

                if (std.mem.eql(u8, effective_type, "m.key.verification.cancel")) {
                    subscription.advanceTo(row.journal_id);
                    return error.VerificationCancelled;
                }

                if (std.mem.eql(u8, effective_type, event_type_b)) {
                    self.debugCheckpoint("event=received type={s} txn={s} journal_id={d}", .{
                        event_type_b,
                        txn_id,
                        row.journal_id,
                    });
                    subscription.advanceTo(row.journal_id);
                    return .{
                        .event_type = event_type_b,
                        .content = try self.allocator.dupe(u8, toDevicePayloadJson(row)),
                    };
                }

                if (!std.mem.eql(u8, effective_type, event_type_a)) continue;

                const candidate_batch = row.sync_batch;
                var last_same_batch_journal = row.journal_id;
                var j = i + 1;
                while (candidate_batch != null and j < rows.len) : (j += 1) {
                    const next_row = &rows[j];
                    if (!sameSyncBatch(candidate_batch, next_row.sync_batch)) break;

                    const next_type = effectiveToDeviceEventType(next_row);
                    last_same_batch_journal = next_row.journal_id;
                    if (std.mem.eql(u8, next_type, "m.key.verification.cancel")) {
                        subscription.advanceTo(next_row.journal_id);
                        return error.VerificationCancelled;
                    }
                    if (std.mem.eql(u8, next_type, event_type_b)) {
                        self.debugCheckpoint("event=received type={s} txn={s} journal_id={d}", .{
                            event_type_b,
                            txn_id,
                            next_row.journal_id,
                        });
                        subscription.advanceTo(next_row.journal_id);
                        return .{
                            .event_type = event_type_b,
                            .content = try self.allocator.dupe(u8, toDevicePayloadJson(next_row)),
                        };
                    }
                }

                subscription.advanceTo(last_same_batch_journal);
                self.debugCheckpoint("event=received type={s} txn={s} journal_id={d}", .{
                    event_type_a,
                    txn_id,
                    row.journal_id,
                });
                return .{
                    .event_type = event_type_a,
                    .content = try self.allocator.dupe(u8, toDevicePayloadJson(row)),
                };
            }

            if (consumed_through) |journal_id| subscription.advanceTo(journal_id);
            if (!waitForInboxProgress(deadline_ms)) return null;
        }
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
        transport: matrix_client_mod.TransportFn,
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
                    return try self.handleDeviceVerification(transport, config);
                },
                .recovery_key => {
                    return try self.handleRecoveryKey(transport);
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
        transport: matrix_client_mod.TransportFn,
        config: VerificationConfig,
    ) !VerificationResult {
        switch (config.preferred_method) {
            .qr_code => {
                const qr_data = try self.generateQRData();
                defer self.allocator.free(qr_data);
                try self.displayQRCode(qr_data);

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
            },
            .emoji => {
                return try self.handleEmojiVerification(transport, config);
            },
            .recovery_key => {
                self.state = .recovery_key;
                return try self.handleRecoveryKey(transport);
            },
        }
    }

    fn handleEmojiVerification(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        _: VerificationConfig,
    ) !VerificationResult {
        var stdout_buf: [1024]u8 = undefined;
        const output_file = if (builtin.is_test) std.fs.File.stderr() else std.fs.File.stdout();
        var bw = output_file.writer(&stdout_buf);
        const w = &bw.interface;

        // Step 1: Find other verified devices that can verify us
        const verified_devices = try self.findVerifiedDevices(transport);
        defer {
            for (verified_devices) |d| d.deinit(self.allocator);
            self.allocator.free(verified_devices);
        }

        if (verified_devices.len == 0) {
            try w.print("\nNo verified devices found.\n", .{});
            try w.print("You need to use a device that's already verified to verify this one.\n", .{});
            try w.print("Options:\n", .{});
            try w.print("  1. Use recovery key verification instead\n", .{});
            try w.print("  2. Verify this device from Element Web/Desktop (Settings > Security & Privacy)\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }

        // Step 2: Display available devices and let user choose
        try w.print("\nFound {d} verified device(s) that can verify you:\n", .{verified_devices.len});
        for (verified_devices, 0..) |device, i| {
            const label = try DeviceVerification.formatVerifiedDeviceLabel(self.allocator, device.device_id, device.display_name);
            defer self.allocator.free(label);
            try w.print("  [{d}] {s}\n", .{ i + 1, label });
        }
        try w.print("\nSelect device to verify with (1-{d}): ", .{verified_devices.len});
        try w.flush();

        var sel_buf: [8]u8 = undefined;
        const stdin = std.fs.File.stdin();
        var sel_pos: usize = 0;
        while (sel_pos < sel_buf.len) {
            const n = stdin.read(sel_buf[sel_pos .. sel_pos + 1]) catch break;
            if (n == 0 or sel_buf[sel_pos] == '\n') break;
            sel_pos += 1;
        }
        const choice = std.mem.trim(u8, sel_buf[0..sel_pos], " \t\r\n");
        if (choice.len == 0 or choice[0] < '1' or choice[0] > '9') {
            try w.print("Invalid selection.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        const device_idx = choice[0] - '1';
        if (device_idx >= verified_devices.len) {
            try w.print("Invalid device selection.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        const target_device = verified_devices[device_idx].device_id;

        var session = device_verification_session.VerificationSession.init(
            self.allocator,
            self.user_id,
            self.device_id,
        );
        defer session.deinit();

        // Step 3: Send m.key.verification.request
        const txn_id = try self.generateTransactionId();
        defer self.allocator.free(txn_id);

        try w.print("\nSending verification request to {s}...\n", .{target_device});
        try w.flush();

        self.sendVerificationRequest(transport, target_device, txn_id) catch |err| {
            try w.print("Failed to send verification request: {}\n", .{err});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        };

        try w.print("Waiting for the other device to accept (up to 2 minutes)...\n", .{});
        try w.flush();

        // Step 4: Wait for m.key.verification.ready OR m.key.verification.start.
        // The other device may respond with either:
        //   - ready  → we are the initiator, we send start next
        //   - start  → they are the initiator, we are the responder and must send accept
        const wait_result = try self.waitForEitherEvent(
            "m.key.verification.ready",
            "m.key.verification.start",
            txn_id,
            120_000,
        );
        if (wait_result == null) {
            try w.print("Timed out waiting for the other device to accept.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        defer self.allocator.free(wait_result.?.content);

        if (std.mem.eql(u8, wait_result.?.event_type, "m.key.verification.start")) {
            // RESPONDER path: they sent start, we respond with accept.
            return try self.handleEmojiResponder(transport, target_device, wait_result.?.content, &session, w);
        }

        try device_verification_messages.validateReadyMethods(self.allocator, wait_result.?.content);

        // INITIATOR path (received ready): Step 5 — generate key pair, send start.
        self.debugCheckpoint("role=initiator target_device={s}", .{target_device});
        try session.noteRequestSent(txn_id, target_device);
        try session.noteReadyReceived(txn_id, target_device);
        var sas_kp = try self.generateSasKeyPair();
        defer sas_kp.deinit();

        const session_txn_id = try session.getTransactionId();
        const start_content = try device_verification_messages.buildCanonicalStartContent(self.allocator, .{
            .from_device = self.device_id,
            .transaction_id = session_txn_id,
        });
        defer self.allocator.free(start_content);

        try session.noteStartSent(session_txn_id);
        try session.captureCanonicalStartContent(session_txn_id, start_content);

        try self.sendVerificationStart(transport, target_device, session_txn_id, start_content);
        try w.print("Verification started! Waiting for the other device to respond...\n", .{});
        try w.flush();

        // Step 6: Wait for m.key.verification.accept (contains commitment)
        const accept_content = try self.waitForEvent("m.key.verification.accept", session_txn_id, 120_000);
        if (accept_content == null) {
            try w.print("Timed out waiting for accept.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        defer self.allocator.free(accept_content.?);

        // Extract commitment from accept message.
        const commitment = try self.extractStringField(accept_content.?, "commitment");
        defer self.allocator.free(commitment);

        var accepted = try device_verification_messages.parseAcceptedParameters(
            self.allocator,
            accept_content.?,
        );
        defer accepted.deinit(self.allocator);
        try session.captureNegotiatedParameters(
            session_txn_id,
            accepted.message_authentication_code,
            accepted.short_authentication_string,
        );
        self.debugCheckpoint(
            "negotiated hash={s} ka={s} mac={s} sas={s}",
            .{ accepted.hash, accepted.key_agreement_protocol, accepted.message_authentication_code, accepted.short_authentication_string },
        );

        // Step 7: Send our ephemeral pubkey via m.key.verification.key
        const our_pubkey_b64 = try sas_kp.publicKeyBase64(self.allocator);
        defer self.allocator.free(our_pubkey_b64);

        try self.sendVerificationKey(transport, target_device, session_txn_id, our_pubkey_b64);

        // Step 8: Wait for their m.key.verification.key (their ephemeral pubkey)
        const key_content = try self.waitForEvent("m.key.verification.key", session_txn_id, 120_000);
        if (key_content == null) {
            try w.print("Timed out waiting for the other device's key.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        defer self.allocator.free(key_content.?);

        const their_pubkey_b64 = try self.extractStringField(key_content.?, "key");
        defer self.allocator.free(their_pubkey_b64);

        // Step 9: Verify commitment against the canonical start content we captured once.
        const commitment_ok = try self.verifySessionCommitment(&session, commitment, their_pubkey_b64);
        if (!commitment_ok) {
            self.debugCheckpoint("commitment=failed", .{});
            try w.print("Commitment mismatch! Aborting verification.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        self.debugCheckpoint("commitment=verified", .{});

        try session.noteKeysExchanged(session_txn_id);
        const sas_info = try device_verification_messages.buildSasInfoString(self.allocator, .{
            .initiator_user_id = self.user_id,
            .initiator_device_id = self.device_id,
            .initiator_pubkey_b64 = our_pubkey_b64,
            .responder_user_id = self.user_id,
            .responder_device_id = target_device,
            .responder_pubkey_b64 = their_pubkey_b64,
            .transaction_id = session_txn_id,
        });
        defer self.allocator.free(sas_info);
        self.debugCheckpoint(
            "sas=info role=initiator our_pub={s} their_pub={s} info={s}",
            .{ our_pubkey_b64, their_pubkey_b64, sas_info },
        );
        const sas_bytes = try sas_kp.generateBytes(self.allocator, their_pubkey_b64, sas_info, 6);
        defer self.allocator.free(sas_bytes);
        const emoji = device_verification_messages.deriveEmojiFromBytes(sas_bytes);
        self.debugCheckpoint("sas=derived method={s}", .{try session.getNegotiatedShortAuthenticationString()});
        try self.displayNegotiatedSAS(
            try session.getNegotiatedShortAuthenticationString(),
            sas_bytes,
            our_pubkey_b64,
            their_pubkey_b64,
            self.user_id,
            self.device_id,
            self.user_id,
            target_device,
            session_txn_id,
            emoji,
        );

        // Step 11: Ask user to confirm emoji match
        const confirmed = try self.promptUserConfirmation();
        if (!confirmed) {
            try self.sendVerificationCancel(transport, target_device, session_txn_id, "m.user", "User rejected emoji");
            try w.print("Emoji mismatch — verification cancelled.\n", .{});
            try w.flush();
            try session.noteCancelled(session_txn_id);
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        try session.noteSasConfirmedLocal(session_txn_id);

        // Step 12: Send m.key.verification.mac
        self.debugCheckpoint("mac=send", .{});
        try self.sendVerificationMac(
            transport,
            target_device,
            session_txn_id,
            try session.getNegotiatedMacMethod(),
            &sas_kp,
            their_pubkey_b64,
            self.user_id,
            self.device_id,
            self.user_id,
            target_device,
        );

        // Step 13: Wait for their m.key.verification.mac (and optionally verify it)
        const mac_wait_result = self.waitForMacEvent(session_txn_id, 120_000) catch |err| {
            try session.noteFailed(session_txn_id);
            return err;
        };
        if (mac_wait_result == null) {
            try w.print("Timed out waiting for MAC from the other device.\n", .{});
            try w.flush();
            try session.noteFailed(session_txn_id);
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        const their_mac_content = mac_wait_result.?.mac_content;
        defer self.allocator.free(their_mac_content);
        try device_verification_messages.validateReceivedMacContent(
            self.allocator,
            their_mac_content,
            session_txn_id,
        );
        const mac_verified = try self.verifyReceivedMac(
            transport,
            their_mac_content,
            try session.getNegotiatedMacMethod(),
            &sas_kp,
            their_pubkey_b64,
            self.user_id,
            target_device,
            self.user_id,
            self.device_id,
            session_txn_id,
        );
        if (!mac_verified) {
            try session.noteFailed(session_txn_id);
            self.state = .failed;
            return error.MacVerificationFailed;
        }
        try session.noteMacExchanged(session_txn_id);
        self.debugCheckpoint("mac=received", .{});

        // Step 14: Send m.key.verification.done
        try self.sendVerificationDone(transport, target_device, session_txn_id);

        // Step 15: Wait for their m.key.verification.done
        if (!mac_wait_result.?.peer_done_received) {
            const done_content = try self.waitForEvent("m.key.verification.done", session_txn_id, 60_000);
            if (done_content) |dc| {
                self.allocator.free(dc);
            } else {
                try session.noteFailed(session_txn_id);
                self.state = .failed;
                return error.MissingDoneEvent;
            }
        }
        try session.noteDone(session_txn_id);

        try self.persistVerificationSuccess("emoji", false, false);
        try w.print("Verification complete!\n", .{});
        try w.flush();
        self.state = .complete;
        return .{ .success = true, .method_used = .emoji };
    }

    /// Handle the SAS responder path: the other device sent m.key.verification.start.
    /// We send accept, exchange keys, derive emoji, confirm, exchange MACs.
    fn handleEmojiResponder(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        target_device: []const u8,
        start_content: []const u8,
        session: *device_verification_session.VerificationSession,
        w: anytype,
    ) !VerificationResult {
        const start_txn_id = try self.extractStringField(start_content, "transaction_id");
        defer self.allocator.free(start_txn_id);

        const start_device_id = try self.extractStringField(start_content, "from_device");
        defer self.allocator.free(start_device_id);

        if (!std.mem.eql(u8, start_device_id, target_device)) return error.DeviceIdMismatch;

        self.debugCheckpoint("role=responder target_device={s}", .{target_device});
        try session.noteStartReceived(start_txn_id, start_device_id);

        const canonical_start_content = try device_verification_messages.canonicalizeStartContent(
            self.allocator,
            start_content,
        );
        defer self.allocator.free(canonical_start_content);
        try session.captureCanonicalStartContent(start_txn_id, canonical_start_content);

        // Generate our ephemeral SAS key pair.
        var sas_kp = try self.generateSasKeyPair();
        defer sas_kp.deinit();
        const our_pubkey_b64 = try sas_kp.publicKeyBase64(self.allocator);
        defer self.allocator.free(our_pubkey_b64);

        const session_txn_id = try session.getTransactionId();
        const stored_canonical_start_content = try session.getCanonicalStartContent();

        const commitment_b64 = try device_verification_messages.calculateCommitment(
            self.allocator,
            our_pubkey_b64,
            stored_canonical_start_content,
        );
        defer self.allocator.free(commitment_b64);

        var params = try device_verification_messages.parseAndSelectStartParameters(
            self.allocator,
            stored_canonical_start_content,
        );
        defer params.deinit(self.allocator);
        try session.captureNegotiatedParameters(
            session_txn_id,
            params.message_authentication_code,
            params.short_authentication_string,
        );
        self.debugCheckpoint(
            "negotiated hash={s} ka={s} mac={s} sas={s}",
            .{ params.hash, params.key_agreement_protocol, params.message_authentication_code, params.short_authentication_string },
        );
        self.debugCheckpoint("commitment=sent", .{});
        try self.sendVerificationAccept(transport, target_device, session_txn_id, commitment_b64, params);
        try w.print("Sent accept. Waiting for their key...\n", .{});
        try w.flush();

        // Send our ephemeral key immediately after accept.
        // Per Matrix SAS spec both sides send their key after accept; Element (the
        // initiator/start-sender) waits for our key before sending theirs, so we MUST
        // send first or the exchange deadlocks.
        try self.sendVerificationKey(transport, target_device, session_txn_id, our_pubkey_b64);

        // Wait for their m.key.verification.key (their ephemeral pubkey).
        const their_key_content = try self.waitForEvent("m.key.verification.key", session_txn_id, 120_000);
        if (their_key_content == null) {
            try w.print("Timed out waiting for the other device's key.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        defer self.allocator.free(their_key_content.?);
        const their_pubkey_b64 = try self.extractStringField(their_key_content.?, "key");
        defer self.allocator.free(their_pubkey_b64);

        try session.noteKeysExchanged(session_txn_id);
        const sas_info = try device_verification_messages.buildSasInfoString(self.allocator, .{
            .initiator_user_id = self.user_id,
            .initiator_device_id = target_device,
            .initiator_pubkey_b64 = their_pubkey_b64,
            .responder_user_id = self.user_id,
            .responder_device_id = self.device_id,
            .responder_pubkey_b64 = our_pubkey_b64,
            .transaction_id = session_txn_id,
        });
        defer self.allocator.free(sas_info);
        self.debugCheckpoint(
            "sas=info role=responder our_pub={s} their_pub={s} info={s}",
            .{ our_pubkey_b64, their_pubkey_b64, sas_info },
        );
        const sas_bytes = try sas_kp.generateBytes(self.allocator, their_pubkey_b64, sas_info, 6);
        defer self.allocator.free(sas_bytes);
        const emoji = device_verification_messages.deriveEmojiFromBytes(sas_bytes);
        self.debugCheckpoint("sas=derived method={s}", .{try session.getNegotiatedShortAuthenticationString()});
        try self.displayNegotiatedSAS(
            try session.getNegotiatedShortAuthenticationString(),
            sas_bytes,
            their_pubkey_b64,
            our_pubkey_b64,
            self.user_id,
            target_device,
            self.user_id,
            self.device_id,
            session_txn_id,
            emoji,
        );

        // Ask user to confirm emoji match.
        const confirmed = try self.promptUserConfirmation();
        if (!confirmed) {
            try self.sendVerificationCancel(transport, target_device, session_txn_id, "m.user", "User rejected emoji");
            try w.print("Emoji mismatch — verification cancelled.\n", .{});
            try w.flush();
            try session.noteCancelled(session_txn_id);
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        try session.noteSasConfirmedLocal(session_txn_id);

        // Send MAC (they are initiator, we are responder).
        self.debugCheckpoint("mac=send", .{});
        try self.sendVerificationMac(
            transport,
            target_device,
            session_txn_id,
            try session.getNegotiatedMacMethod(),
            &sas_kp,
            their_pubkey_b64,
            self.user_id,
            self.device_id,
            self.user_id,
            target_device,
        );

        // Wait for their MAC.
        const mac_wait_result = self.waitForMacEvent(session_txn_id, 120_000) catch |err| {
            try session.noteFailed(session_txn_id);
            return err;
        };
        if (mac_wait_result == null) {
            try w.print("Timed out waiting for MAC from the other device.\n", .{});
            try w.flush();
            try session.noteFailed(session_txn_id);
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        const their_mac = mac_wait_result.?.mac_content;
        defer self.allocator.free(their_mac);
        try device_verification_messages.validateReceivedMacContent(
            self.allocator,
            their_mac,
            session_txn_id,
        );
        const mac_verified = try self.verifyReceivedMac(
            transport,
            their_mac,
            try session.getNegotiatedMacMethod(),
            &sas_kp,
            their_pubkey_b64,
            self.user_id,
            target_device,
            self.user_id,
            self.device_id,
            session_txn_id,
        );
        if (!mac_verified) {
            try session.noteFailed(session_txn_id);
            self.state = .failed;
            return error.MacVerificationFailed;
        }
        try session.noteMacExchanged(session_txn_id);
        self.debugCheckpoint("mac=received", .{});

        // Send done.
        try self.sendVerificationDone(transport, target_device, session_txn_id);

        // Wait for their done.
        if (!mac_wait_result.?.peer_done_received) {
            const done = try self.waitForEvent("m.key.verification.done", session_txn_id, 60_000);
            if (done) |d| {
                self.allocator.free(d);
            } else {
                try session.noteFailed(session_txn_id);
                self.state = .failed;
                return error.MissingDoneEvent;
            }
        }
        try session.noteDone(session_txn_id);

        try self.persistVerificationSuccess("emoji", false, false);
        try w.print("Verification complete!\n", .{});
        try w.flush();
        self.state = .complete;
        return .{ .success = true, .method_used = .emoji };
    }

    /// Send m.key.verification.start (method: m.sas.v1) to target_device.
    /// `start_content` is the pre-built canonical JSON content string (used
    /// verbatim as the PUT body's messages content).
    fn sendVerificationStart(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        target_device_id: []const u8,
        txn_id: []const u8,
        start_content: []const u8,
    ) !void {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/sendToDevice/m.key.verification.start/{s}",
            .{ self.homeserver, txn_id },
        );
        defer self.allocator.free(url);

        const body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"messages\":{{\"{s}\":{{\"{s}\":{s}}}}}}}",
            .{ self.user_id, target_device_id, start_content },
        );
        defer self.allocator.free(body);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const resp = try self.sendAuthorizedRequest(transport, .{
            .method = "PUT",
            .url = url,
            .body = body,
        }, &headers);
        defer self.allocator.free(resp.body);
        if (resp.status < 200 or resp.status >= 300) {
            std.log.warn("sendVerificationStart: server returned {d}", .{resp.status});
            return error.SendStartFailed;
        }
    }

    /// Send m.key.verification.accept (responder path).
    /// commitment_b64 = base64(SHA-256(our_pubkey_b64 || start_content)).
    fn sendVerificationAccept(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        target_device_id: []const u8,
        txn_id: []const u8,
        commitment_b64: []const u8,
        params: device_verification_messages.NegotiatedParameters,
    ) !void {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/sendToDevice/m.key.verification.accept/{s}",
            .{ self.homeserver, txn_id },
        );
        defer self.allocator.free(url);

        const content = try std.fmt.allocPrint(
            self.allocator,
            "{{\"commitment\":\"{s}\"," ++
                "\"hash\":\"{s}\"," ++
                "\"key_agreement_protocol\":\"{s}\"," ++
                "\"message_authentication_code\":\"{s}\"," ++
                "\"method\":\"m.sas.v1\"," ++
                "\"short_authentication_string\":[\"{s}\"]," ++
                "\"transaction_id\":\"{s}\"}}",
            .{ commitment_b64, params.hash, params.key_agreement_protocol, params.message_authentication_code, params.short_authentication_string, txn_id },
        );
        defer self.allocator.free(content);

        const body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"messages\":{{\"{s}\":{{\"{s}\":{s}}}}}}}",
            .{ self.user_id, target_device_id, content },
        );
        defer self.allocator.free(body);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const resp = try self.sendAuthorizedRequest(transport, .{
            .method = "PUT",
            .url = url,
            .body = body,
        }, &headers);
        defer self.allocator.free(resp.body);

        if (resp.status != 200) {
            std.log.warn("sendVerificationAccept: status {d}", .{resp.status});
            return error.SendAcceptFailed;
        }
    }

    /// Send m.key.verification.key with our ephemeral Curve25519 pubkey (base64).
    fn sendVerificationKey(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        target_device_id: []const u8,
        txn_id: []const u8,
        pubkey_b64: []const u8,
    ) !void {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/sendToDevice/m.key.verification.key/{s}",
            .{ self.homeserver, txn_id },
        );
        defer self.allocator.free(url);

        const content = try std.fmt.allocPrint(
            self.allocator,
            "{{\"key\":\"{s}\",\"transaction_id\":\"{s}\"}}",
            .{ pubkey_b64, txn_id },
        );
        defer self.allocator.free(content);

        const body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"messages\":{{\"{s}\":{{\"{s}\":{s}}}}}}}",
            .{ self.user_id, target_device_id, content },
        );
        defer self.allocator.free(body);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const resp = try self.sendAuthorizedRequest(transport, .{
            .method = "PUT",
            .url = url,
            .body = body,
        }, &headers);
        defer self.allocator.free(resp.body);
        if (resp.status < 200 or resp.status >= 300) {
            std.log.warn("sendVerificationKey: server returned {d}", .{resp.status});
            return error.SendKeyFailed;
        }
    }

    /// Send m.key.verification.mac.
    /// The MAC covers our device key (ed25519) using HKDF-HMAC-SHA-256 v2.
    /// initiator_user/device = whoever sent start; responder_user/device = whoever sent accept.
    fn sendVerificationMac(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        target_device_id: []const u8,
        txn_id: []const u8,
        mac_method: []const u8,
        sas_kp: *olm_mod.SasKeyPair,
        their_pubkey_b64: []const u8,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        receiver_user_id: []const u8,
        receiver_device_id: []const u8,
    ) !void {
        // Retrieve our cached Ed25519 pubkey (set by uploadDeviceKeys).
        const our_ed25519_pubkey = self.ed25519_pubkey orelse return error.Ed25519PubkeyNotAvailable;
        self.debugCheckpoint(
            "event=send type=m.key.verification.mac txn={s} target_device={s} sender_device={s} receiver_device={s}",
            .{ txn_id, target_device_id, sender_device_id, receiver_device_id },
        );

        const key_id = try std.fmt.allocPrint(self.allocator, "ed25519:{s}", .{self.device_id});
        defer self.allocator.free(key_id);

        // --- Per-key MAC ---
        // HKDF info = base prefix + sender + sender_device + receiver + receiver_device + txn_id + key_id
        // Message   = our Ed25519 public key (base64, no padding)
        const mac_info_key = try std.fmt.allocPrint(
            self.allocator,
            "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}{s}",
            .{ sender_user_id, sender_device_id, receiver_user_id, receiver_device_id, txn_id, key_id },
        );
        defer self.allocator.free(mac_info_key);

        const key_mac_b64 = try sas_kp.calculateMac(
            self.allocator,
            their_pubkey_b64,
            mac_method,
            our_ed25519_pubkey,
            mac_info_key,
        );
        defer self.allocator.free(key_mac_b64);

        // --- KEY_IDS MAC ---
        // HKDF info = base prefix + sender + sender_device + receiver + receiver_device + txn_id + "KEY_IDS"
        // Message   = comma-separated sorted list of key IDs (e.g. "ed25519:DEVICEID")
        const mac_info_key_ids = try std.fmt.allocPrint(
            self.allocator,
            "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}KEY_IDS",
            .{ sender_user_id, sender_device_id, receiver_user_id, receiver_device_id, txn_id },
        );
        defer self.allocator.free(mac_info_key_ids);

        // Single key: message is just the key_id (no sorting needed for one entry).
        const keys_mac = try sas_kp.calculateMac(
            self.allocator,
            their_pubkey_b64,
            mac_method,
            key_id,
            mac_info_key_ids,
        );
        defer self.allocator.free(keys_mac);

        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/sendToDevice/m.key.verification.mac/{s}",
            .{ self.homeserver, txn_id },
        );
        defer self.allocator.free(url);

        const content = try std.fmt.allocPrint(
            self.allocator,
            "{{\"keys\":\"{s}\",\"mac\":{{\"{s}\":\"{s}\"}},\"transaction_id\":\"{s}\"}}",
            .{ keys_mac, key_id, key_mac_b64, txn_id },
        );
        defer self.allocator.free(content);

        const body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"messages\":{{\"{s}\":{{\"{s}\":{s}}}}}}}",
            .{ self.user_id, target_device_id, content },
        );
        defer self.allocator.free(body);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const resp = try self.sendAuthorizedRequest(transport, .{
            .method = "PUT",
            .url = url,
            .body = body,
        }, &headers);
        defer self.allocator.free(resp.body);
        if (resp.status < 200 or resp.status >= 300) {
            std.log.warn("sendVerificationMac: server returned {d}", .{resp.status});
            return error.SendMacFailed;
        }
    }

    /// Send m.key.verification.done.
    fn sendVerificationDone(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        target_device_id: []const u8,
        txn_id: []const u8,
    ) !void {
        self.debugCheckpoint(
            "event=send type=m.key.verification.done txn={s} target_device={s}",
            .{ txn_id, target_device_id },
        );
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/sendToDevice/m.key.verification.done/{s}",
            .{ self.homeserver, txn_id },
        );
        defer self.allocator.free(url);

        const content = try std.fmt.allocPrint(
            self.allocator,
            "{{\"transaction_id\":\"{s}\"}}",
            .{txn_id},
        );
        defer self.allocator.free(content);

        const body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"messages\":{{\"{s}\":{{\"{s}\":{s}}}}}}}",
            .{ self.user_id, target_device_id, content },
        );
        defer self.allocator.free(body);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const resp = try self.sendAuthorizedRequest(transport, .{
            .method = "PUT",
            .url = url,
            .body = body,
        }, &headers);
        defer self.allocator.free(resp.body);
        if (resp.status < 200 or resp.status >= 300) {
            std.log.warn("sendVerificationDone: server returned {d}", .{resp.status});
            // Not fatal — log and continue.
        }
    }

    /// Send m.key.verification.cancel.
    fn sendVerificationCancel(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        target_device_id: []const u8,
        txn_id: []const u8,
        code: []const u8,
        reason: []const u8,
    ) !void {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/sendToDevice/m.key.verification.cancel/{s}",
            .{ self.homeserver, txn_id },
        );
        defer self.allocator.free(url);

        const content = try std.fmt.allocPrint(
            self.allocator,
            "{{\"code\":\"{s}\",\"reason\":\"{s}\",\"transaction_id\":\"{s}\"}}",
            .{ code, reason, txn_id },
        );
        defer self.allocator.free(content);

        const body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"messages\":{{\"{s}\":{{\"{s}\":{s}}}}}}}",
            .{ self.user_id, target_device_id, content },
        );
        defer self.allocator.free(body);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const resp = try self.sendAuthorizedRequest(transport, .{
            .method = "PUT",
            .url = url,
            .body = body,
        }, &headers);
        defer self.allocator.free(resp.body);
        if (resp.status < 200 or resp.status >= 300) {
            std.log.warn("sendVerificationCancel: server returned {d}", .{resp.status});
        }
    }

    // ─────────────────────────────────────────────────────────────────────────
    // SAS crypto helpers
    // ─────────────────────────────────────────────────────────────────────────

    fn verifySessionCommitment(
        self: *DeviceVerification,
        session: *const device_verification_session.VerificationSession,
        commitment_b64: []const u8,
        responder_pubkey_b64: []const u8,
    ) !bool {
        return device_verification_messages.verifyCommitment(
            self.allocator,
            commitment_b64,
            responder_pubkey_b64,
            try session.getCanonicalStartContent(),
        );
    }

    /// Derive a per-field HKDF key and compute HMAC-SHA256(key, message).
    /// Returns base64-encoded (no padding) result. Caller owns the slice.
    fn deriveHkdfKey(
        self: *DeviceVerification,
        sas_kp: *olm_mod.SasKeyPair,
        their_pubkey_b64: []const u8,
        txn_id: []const u8,
        info: []const u8,
    ) ![]u8 {
        const shared_secret = try sas_kp.ecdh(their_pubkey_b64);
        const salt = [_]u8{0} ** 32;

        var prk: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.auth.hmac.sha2.HmacSha256.create(&prk, &shared_secret, &salt);
        _ = txn_id;

        var t1_input = try self.allocator.alloc(u8, info.len + 1);
        defer self.allocator.free(t1_input);
        @memcpy(t1_input[0..info.len], info);
        t1_input[info.len] = 0x01;

        var key: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.auth.hmac.sha2.HmacSha256.create(&key, t1_input, &prk);

        const result = try self.allocator.dupe(u8, &key);
        return result;
    }

    /// HMAC-SHA256(key_bytes, message) → base64-encoded (no padding).
    fn hmacSha256Base64(
        self: *DeviceVerification,
        key_bytes: []const u8,
        message: []const u8,
    ) ![]u8 {
        var mac: [std.crypto.auth.hmac.sha2.HmacSha256.mac_length]u8 = undefined;
        std.crypto.auth.hmac.sha2.HmacSha256.create(&mac, message, key_bytes);

        const enc = std.base64.standard_no_pad.Encoder;
        const len = enc.calcSize(mac.len);
        const buf = try self.allocator.alloc(u8, len);
        _ = enc.encode(buf, &mac);
        return buf;
    }

    fn calculateVerificationMac(
        self: *DeviceVerification,
        mac_method: []const u8,
        key_bytes: []const u8,
        message: []const u8,
    ) ![]u8 {
        var mac: [std.crypto.auth.hmac.sha2.HmacSha256.mac_length]u8 = undefined;
        std.crypto.auth.hmac.sha2.HmacSha256.create(&mac, message, key_bytes);
        return device_verification_messages.encodeMacForMethod(self.allocator, mac_method, &mac);
    }

    fn queryDeviceEd25519Key(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        user_id: []const u8,
        device_id: []const u8,
    ) ![]u8 {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/keys/query",
            .{self.homeserver},
        );
        defer self.allocator.free(url);

        const request_body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"device_keys\":{{\"{s}\":[\"{s}\"]}}}}",
            .{ user_id, device_id },
        );
        defer self.allocator.free(request_body);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const resp = try self.sendAuthorizedRequest(transport, .{
            .method = "POST",
            .url = url,
            .body = request_body,
        }, &headers);
        defer self.allocator.free(resp.body);
        if (resp.status != 200) return error.DeviceKeysQueryFailed;

        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();

        const device_keys = (parsed.value.object.get("device_keys") orelse return error.MissingDeviceKeys).object;
        const user_devices = (device_keys.get(user_id) orelse return error.MissingUserDeviceKeys).object;
        const device_entry = (user_devices.get(device_id) orelse return error.MissingDeviceKeyEntry).object;
        const keys = (device_entry.get("keys") orelse return error.MissingDeviceKeyMap).object;
        const key_field = try std.fmt.allocPrint(self.allocator, "ed25519:{s}", .{device_id});
        defer self.allocator.free(key_field);
        const ed25519 = (keys.get(key_field) orelse return error.MissingEd25519Key).string;
        return try self.allocator.dupe(u8, ed25519);
    }

    fn queryUserKeysResponse(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        user_id: []const u8,
    ) ![]u8 {
        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/keys/query",
            .{self.homeserver},
        );
        defer self.allocator.free(url);

        const request_body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"device_keys\":{{\"{s}\":[]}}}}",
            .{user_id},
        );
        defer self.allocator.free(request_body);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const resp = try self.sendAuthorizedRequest(transport, .{
            .method = "POST",
            .url = url,
            .body = request_body,
        }, &headers);

        if (resp.status != 200) {
            self.allocator.free(resp.body);
            return error.DeviceKeysQueryFailed;
        }
        return resp.body;
    }

    fn lookupCrossSigningKey(
        root: std.json.ObjectMap,
        section_name: []const u8,
        user_id: []const u8,
        key_id: []const u8,
    ) ?[]const u8 {
        const section = root.get(section_name) orelse return null;
        const section_object = switch (section) {
            .object => |value| value,
            else => return null,
        };
        const user_entry = section_object.get(user_id) orelse return null;
        const user_object = switch (user_entry) {
            .object => |value| value,
            else => return null,
        };
        const keys_value = user_object.get("keys") orelse return null;
        const keys_object = switch (keys_value) {
            .object => |value| value,
            else => return null,
        };
        const key_value = keys_object.get(key_id) orelse return null;
        return switch (key_value) {
            .string => |value| value,
            else => null,
        };
    }

    fn lookupVerificationKeyInQuery(
        root: std.json.ObjectMap,
        user_id: []const u8,
        device_id: []const u8,
        key_id: []const u8,
    ) ?[]const u8 {
        const device_keys_value = root.get("device_keys") orelse return null;
        const device_keys = switch (device_keys_value) {
            .object => |value| value,
            else => return null,
        };
        const user_devices_value = device_keys.get(user_id) orelse return null;
        const user_devices = switch (user_devices_value) {
            .object => |value| value,
            else => return null,
        };

        if (std.mem.startsWith(u8, key_id, "ed25519:")) {
            const suffix = key_id["ed25519:".len..];
            if (std.mem.eql(u8, suffix, device_id)) {
                if (user_devices.get(device_id)) |device_entry_value| {
                    if (lookupDeviceEntryKey(device_entry_value, key_id)) |key| return key;
                }
            }
        }

        if (lookupCrossSigningKey(root, "master_keys", user_id, key_id)) |key| return key;
        if (lookupCrossSigningKey(root, "self_signing_keys", user_id, key_id)) |key| return key;
        if (lookupCrossSigningKey(root, "user_signing_keys", user_id, key_id)) |key| return key;

        var iter = user_devices.iterator();
        while (iter.next()) |entry| {
            if (lookupDeviceEntryKey(entry.value_ptr.*, key_id)) |key| return key;
        }
        return null;
    }

    fn lookupDeviceEntryKey(device_entry_value: std.json.Value, key_id: []const u8) ?[]const u8 {
        const device_entry = switch (device_entry_value) {
            .object => |value| value,
            else => return null,
        };
        const keys_value = device_entry.get("keys") orelse return null;
        const keys_object = switch (keys_value) {
            .object => |value| value,
            else => return null,
        };
        const key_value = keys_object.get(key_id) orelse return null;
        return switch (key_value) {
            .string => |value| value,
            else => null,
        };
    }

    fn verifyReceivedMac(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        mac_content: []const u8,
        mac_method: []const u8,
        sas_kp: *olm_mod.SasKeyPair,
        their_pubkey_b64: []const u8,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        receiver_user_id: []const u8,
        receiver_device_id: []const u8,
        txn_id: []const u8,
    ) !bool {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, mac_content, .{});
        defer parsed.deinit();

        const root = parsed.value.object;
        const keys_mac = (root.get("keys") orelse return error.InvalidMacPayload).string;
        const mac_map = (root.get("mac") orelse return error.InvalidMacPayload).object;
        if (mac_map.count() == 0) return error.InvalidMacPayload;
        self.debugCheckpoint("mac=verify txn={s} advertised_keys={d}", .{ txn_id, mac_map.count() });

        var key_ids = std.ArrayListUnmanaged([]const u8){};
        defer key_ids.deinit(self.allocator);

        var key_iter = mac_map.iterator();
        while (key_iter.next()) |entry| {
            switch (entry.value_ptr.*) {
                .string => {},
                else => return error.InvalidMacPayload,
            }
            try key_ids.append(self.allocator, entry.key_ptr.*);
        }

        std.mem.sort([]const u8, key_ids.items, {}, struct {
            fn lessThan(_: void, lhs: []const u8, rhs: []const u8) bool {
                return std.mem.lessThan(u8, lhs, rhs);
            }
        }.lessThan);
        for (key_ids.items) |key_id| {
            self.debugCheckpoint("mac=verify key_id={s}", .{key_id});
        }

        const query_body = try self.queryUserKeysResponse(transport, sender_user_id);
        defer self.allocator.free(query_body);
        self.debugCheckpoint("mac=verify keys_query_bytes={d}", .{query_body.len});

        const query_parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, query_body, .{});
        defer query_parsed.deinit();
        const query_root = query_parsed.value.object;

        for (key_ids.items) |remote_key_id| {
            const remote_key_mac = switch (mac_map.get(remote_key_id) orelse return error.InvalidMacPayload) {
                .string => |value| value,
                else => return error.InvalidMacPayload,
            };
            const remote_key_value = lookupVerificationKeyInQuery(
                query_root,
                sender_user_id,
                sender_device_id,
                remote_key_id,
            ) orelse {
                self.debugCheckpoint("mac=verify key_lookup_missing key_id={s}", .{remote_key_id});
                return error.MissingEd25519Key;
            };

            const mac_info_key = try std.fmt.allocPrint(
                self.allocator,
                "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}{s}",
                .{ sender_user_id, sender_device_id, receiver_user_id, receiver_device_id, txn_id, remote_key_id },
            );
            defer self.allocator.free(mac_info_key);

            const expected_remote_key_mac = try sas_kp.calculateMac(
                self.allocator,
                their_pubkey_b64,
                mac_method,
                remote_key_value,
                mac_info_key,
            );
            defer self.allocator.free(expected_remote_key_mac);
            if (!std.mem.eql(u8, expected_remote_key_mac, remote_key_mac)) {
                self.debugCheckpoint(
                    "mac=verify key_mismatch key_id={s} expected={s} actual={s}",
                    .{ remote_key_id, expected_remote_key_mac, remote_key_mac },
                );
                return false;
            }
            self.debugCheckpoint("mac=verify key_ok key_id={s}", .{remote_key_id});
        }

        const mac_info_key_ids = try std.fmt.allocPrint(
            self.allocator,
            "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}KEY_IDS",
            .{ sender_user_id, sender_device_id, receiver_user_id, receiver_device_id, txn_id },
        );
        defer self.allocator.free(mac_info_key_ids);

        var joined_key_ids = std.ArrayListUnmanaged(u8){};
        defer joined_key_ids.deinit(self.allocator);
        for (key_ids.items, 0..) |key_id, index| {
            if (index != 0) try joined_key_ids.append(self.allocator, ',');
            try joined_key_ids.appendSlice(self.allocator, key_id);
        }

        const expected_keys_mac = try sas_kp.calculateMac(
            self.allocator,
            their_pubkey_b64,
            mac_method,
            joined_key_ids.items,
            mac_info_key_ids,
        );
        defer self.allocator.free(expected_keys_mac);
        if (!std.mem.eql(u8, expected_keys_mac, keys_mac)) {
            self.debugCheckpoint(
                "mac=verify key_ids_mismatch expected={s} actual={s} joined={s}",
                .{ expected_keys_mac, keys_mac, joined_key_ids.items },
            );
            return false;
        }
        self.debugCheckpoint("mac=verify key_ids_ok joined={s}", .{joined_key_ids.items});
        return true;
    }

    /// Extract a string field from a JSON object string.
    /// Returns an owned copy of the value. Returns error if not found.
    fn extractStringField(self: *DeviceVerification, json: []const u8, field: []const u8) ![]u8 {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, json, .{});
        defer parsed.deinit();
        const val = parsed.value.object.get(field) orelse return error.MissingField;
        return try self.allocator.dupe(u8, val.string);
    }

    fn waitForEvent(
        self: *DeviceVerification,
        event_type: []const u8,
        txn_id: []const u8,
        timeout_ms: u64,
    ) !?[]u8 {
        var subscription = try self.openVerificationSubscription(txn_id);
        defer subscription.daemon.unsubscribeToDevice(subscription);

        const effective_timeout_ms = if (builtin.is_test) @min(timeout_ms, 1_000) else timeout_ms;
        const deadline_ms = computeDeadline(effective_timeout_ms);
        while (true) {
            const rows = try subscription.peek(self.allocator);
            defer {
                for (rows) |*row| row.deinit(self.allocator);
                self.allocator.free(rows);
            }

            if (rows.len == 0) {
                if (!waitForInboxProgress(deadline_ms)) return null;
                continue;
            }

            var consumed_through: ?i64 = null;
            for (rows) |*row| {
                const effective_type = effectiveToDeviceEventType(row);
                consumed_through = row.journal_id;

                if (std.mem.eql(u8, effective_type, "m.key.verification.cancel")) {
                    subscription.advanceTo(row.journal_id);
                    return error.VerificationCancelled;
                }

                if (!std.mem.eql(u8, effective_type, event_type)) continue;

                subscription.advanceTo(row.journal_id);
                self.debugCheckpoint("event=received type={s} txn={s} journal_id={d}", .{
                    event_type,
                    txn_id,
                    row.journal_id,
                });
                return try self.allocator.dupe(u8, toDevicePayloadJson(row));
            }

            if (consumed_through) |journal_id| subscription.advanceTo(journal_id);
            if (!waitForInboxProgress(deadline_ms)) return null;
        }
    }

    const MacWaitResult = struct {
        mac_content: []u8,
        peer_done_received: bool,
    };

    fn waitForMacEvent(
        self: *DeviceVerification,
        txn_id: []const u8,
        timeout_ms: u64,
    ) !?MacWaitResult {
        var subscription = try self.openVerificationSubscription(txn_id);
        defer subscription.daemon.unsubscribeToDevice(subscription);

        const effective_timeout_ms = if (builtin.is_test) @min(timeout_ms, 1_000) else timeout_ms;
        const deadline_ms = computeDeadline(effective_timeout_ms);
        var peer_done_received = false;

        while (true) {
            const rows = try subscription.peek(self.allocator);
            defer {
                for (rows) |*row| row.deinit(self.allocator);
                self.allocator.free(rows);
            }

            if (rows.len == 0) {
                if (peer_done_received and remainingTimeoutMs(deadline_ms) == null) {
                    return error.VerificationDoneBeforeMac;
                }
                if (!waitForInboxProgress(deadline_ms)) return null;
                continue;
            }

            var consumed_through: ?i64 = null;
            var i: usize = 0;
            while (i < rows.len) : (i += 1) {
                const row = &rows[i];
                const effective_type = effectiveToDeviceEventType(row);
                consumed_through = row.journal_id;

                if (std.mem.eql(u8, effective_type, "m.key.verification.cancel")) {
                    subscription.advanceTo(row.journal_id);
                    return error.VerificationCancelled;
                }

                if (std.mem.eql(u8, effective_type, "m.key.verification.done")) {
                    self.debugCheckpoint("event=received type=m.key.verification.done txn={s} journal_id={d}", .{
                        txn_id,
                        row.journal_id,
                    });
                    peer_done_received = true;
                    continue;
                }

                if (!std.mem.eql(u8, effective_type, "m.key.verification.mac")) continue;

                self.debugCheckpoint("event=received type=m.key.verification.mac txn={s} journal_id={d}", .{
                    txn_id,
                    row.journal_id,
                });
                const mac_content = try self.allocator.dupe(u8, toDevicePayloadJson(row));
                var consumed_mac_batch = row.journal_id;
                var peer_done_after_mac = peer_done_received;
                const mac_batch = row.sync_batch;

                var j = i + 1;
                while (mac_batch != null and j < rows.len) : (j += 1) {
                    const next_row = &rows[j];
                    if (!sameSyncBatch(mac_batch, next_row.sync_batch)) break;

                    const next_type = effectiveToDeviceEventType(next_row);
                    consumed_mac_batch = next_row.journal_id;

                    if (std.mem.eql(u8, next_type, "m.key.verification.cancel")) {
                        self.allocator.free(mac_content);
                        subscription.advanceTo(next_row.journal_id);
                        return error.VerificationCancelled;
                    }
                    if (std.mem.eql(u8, next_type, "m.key.verification.done")) {
                        self.debugCheckpoint("event=received type=m.key.verification.done txn={s} journal_id={d}", .{
                            txn_id,
                            next_row.journal_id,
                        });
                        peer_done_after_mac = true;
                    }
                }

                subscription.advanceTo(consumed_mac_batch);
                return .{
                    .mac_content = mac_content,
                    .peer_done_received = peer_done_after_mac,
                };
            }

            if (consumed_through) |journal_id| subscription.advanceTo(journal_id);
            if (peer_done_received and remainingTimeoutMs(deadline_ms) == null) {
                return error.VerificationDoneBeforeMac;
            }
            if (!waitForInboxProgress(deadline_ms)) return null;
        }
    }

    fn displayQRCode(_: *DeviceVerification, qr_data: []const u8) !void {
        var stdout_buf: [1024]u8 = undefined;
        const output_file = if (builtin.is_test) std.fs.File.stderr() else std.fs.File.stdout();
        var bw = output_file.writer(&stdout_buf);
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

    fn displayNegotiatedSAS(
        self: *DeviceVerification,
        short_authentication_string: []const u8,
        sas_bytes: []const u8,
        initiator_pubkey_b64: []const u8,
        responder_pubkey_b64: []const u8,
        initiator_user_id: []const u8,
        initiator_device_id: []const u8,
        responder_user_id: []const u8,
        responder_device_id: []const u8,
        txn_id: []const u8,
        emoji: [7][]const u8,
    ) !void {
        if (std.mem.eql(u8, short_authentication_string, "emoji")) {
            return self.displayEmojiSAS(emoji);
        }
        if (!std.mem.eql(u8, short_authentication_string, "decimal")) {
            return error.NoSupportedShortAuthenticationString;
        }

        _ = initiator_pubkey_b64;
        _ = responder_pubkey_b64;
        _ = initiator_user_id;
        _ = initiator_device_id;
        _ = responder_user_id;
        _ = responder_device_id;
        _ = txn_id;
        const decimal = device_verification_messages.deriveDecimalFromBytes(sas_bytes[0..5]);

        var stdout_buf: [512]u8 = undefined;
        const output_file = if (builtin.is_test) std.fs.File.stderr() else std.fs.File.stdout();
        var bw = output_file.writer(&stdout_buf);
        const w = &bw.interface;
        try w.print("\n", .{});
        try w.print("=== VERIFY THESE NUMBERS MATCH ON YOUR OTHER DEVICE ===\n", .{});
        try w.print("\n", .{});
        try w.print("  {d}  {d}  {d}\n", .{ decimal.first, decimal.second, decimal.third });
        try w.print("\n", .{});
        try w.print("Do the numbers match? [y/n]: ", .{});
        try w.flush();
    }

    fn emojiName(symbol: []const u8) []const u8 {
        for (SAS_EMOJI_LABELS) |entry| {
            if (std.mem.eql(u8, entry.symbol, symbol)) return entry.name;
        }
        return "Unknown";
    }

    fn formatVerifiedDeviceLabel(
        allocator: std.mem.Allocator,
        device_id: []const u8,
        display_name: ?[]const u8,
    ) ![]u8 {
        if (display_name) |name| {
            return std.fmt.allocPrint(allocator, "{s} ({s})", .{ name, device_id });
        }
        return allocator.dupe(u8, device_id);
    }

    /// Base58 alphabet used by Matrix recovery keys.
    const BASE58_ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

    /// Decode a base58-encoded byte slice.  Caller owns the returned slice.
    fn base58Decode(self: *DeviceVerification, input: []const u8) ![]u8 {
        // Build reverse lookup: char → value (0-57), 0xff = invalid
        var lookup: [256]u8 = [_]u8{0xff} ** 256;
        for (BASE58_ALPHABET, 0..) |ch, i| lookup[ch] = @intCast(i);

        // Count leading '1's → leading zero bytes in output
        var leading_zeros: usize = 0;
        for (input) |ch| {
            if (ch != '1') break;
            leading_zeros += 1;
        }

        // Allocate a temporary byte buffer for big-integer arithmetic.
        // max output size: ceil(len * log(58)/log(256)) ≈ len * 733 / 1000 + 1
        const max_out = input.len * 733 / 1000 + 1 + leading_zeros;
        const buf = try self.allocator.alloc(u8, max_out);
        defer self.allocator.free(buf);
        @memset(buf, 0);

        var out_len: usize = 0;

        for (input) |ch| {
            const digit = lookup[ch];
            if (digit == 0xff) return error.InvalidBase58Character;

            var carry: u32 = digit;
            var j: usize = 0;
            // j counts from the *end* of the used portion (buf is filled right-to-left
            // relative to out_len, but we keep out_len expanding)
            var i: usize = out_len;
            while (i > 0) : (i -= 1) {
                carry += @as(u32, buf[i - 1]) * 58;
                buf[i - 1] = @intCast(carry & 0xff);
                carry >>= 8;
                j += 1;
            }
            while (carry > 0) {
                if (out_len >= max_out) return error.Base58OutputOverflow;
                // shift buffer right to make room at start
                std.mem.copyBackwards(u8, buf[1 .. out_len + 1], buf[0..out_len]);
                buf[0] = @intCast(carry & 0xff);
                carry >>= 8;
                out_len += 1;
            }
            if (out_len == 0 and digit != 0) {
                buf[0] = @intCast(digit);
                out_len = 1;
            } else if (out_len == 0 and digit == 0) {
                // leading zero digit — skip, leading_zeros already counted
            }
        }

        // Re-implement with standard big-endian integer decode:
        // The above approach has issues; use the standard positional algorithm.
        // Reset and redo properly.
        @memset(buf, 0);
        var result_len: usize = 0;

        for (input) |ch| {
            const digit = lookup[ch];
            if (digit == 0xff) return error.InvalidBase58Character;
            var carry: u32 = digit;
            var idx: usize = result_len;
            while (idx > 0) {
                idx -= 1;
                carry += @as(u32, buf[idx]) * 58;
                buf[idx] = @intCast(carry & 0xff);
                carry >>= 8;
            }
            if (carry > 0) {
                if (result_len >= max_out) return error.Base58OutputOverflow;
                std.mem.copyBackwards(u8, buf[1 .. result_len + 1], buf[0..result_len]);
                buf[0] = @intCast(carry & 0xff);
                result_len += 1;
            } else if (result_len == 0 and digit > 0) {
                buf[0] = @intCast(digit);
                result_len = 1;
            }
        }

        // Build final output: leading_zeros zero bytes + decoded bytes
        const total = leading_zeros + result_len;
        const out = try self.allocator.alloc(u8, total);
        @memset(out[0..leading_zeros], 0);
        if (result_len > 0) @memcpy(out[leading_zeros..], buf[0..result_len]);
        return out;
    }

    /// Decode a Matrix recovery key (base58, prefix 0x8b01, 32-byte key, 1 parity byte).
    /// Returns the 32-byte raw key material.  Caller owns returned slice.
    fn decodeRecoveryKey(self: *DeviceVerification, key_str: []const u8) ![32]u8 {
        // Strip spaces — Matrix formats the key as groups of 4 separated by spaces
        const stripped = try self.allocator.alloc(u8, key_str.len);
        defer self.allocator.free(stripped);
        var stripped_len: usize = 0;
        for (key_str) |ch| {
            if (ch != ' ') {
                stripped[stripped_len] = ch;
                stripped_len += 1;
            }
        }

        const decoded = try self.base58Decode(stripped[0..stripped_len]);
        defer self.allocator.free(decoded);

        // Must be exactly 35 bytes: 2 prefix + 32 key + 1 parity
        if (decoded.len != 35) return error.InvalidRecoveryKeyLength;

        // Check prefix
        if (decoded[0] != 0x8b or decoded[1] != 0x01) return error.InvalidRecoveryKeyPrefix;

        // Verify parity: XOR of all bytes must be 0
        var parity: u8 = 0;
        for (decoded) |b| parity ^= b;
        if (parity != 0) return error.InvalidRecoveryKeyParity;

        var key: [32]u8 = undefined;
        @memcpy(&key, decoded[2..34]);
        return key;
    }

    /// SSSS key info returned by fetchSsssKeyInfo.
    const SsssKeyInfo = struct {
        key_id: []u8, // caller owns
        iv: []u8, // base64, caller owns
        mac: []u8, // base64, caller owns
    };

    pub const SecretStorageRestoreStatus = enum {
        restored,
        unavailable,
        incomplete,
        invalid_key,
    };

    pub const SecretStorageRestoreResult = struct {
        status: SecretStorageRestoreStatus,
        reason: ?[]u8,
        remote_trust_updated: bool,
        local_state_persisted: bool,
        recovery_marker_cleared: bool,

        pub fn deinit(self: SecretStorageRestoreResult, allocator: std.mem.Allocator) void {
            if (self.reason) |value| allocator.free(value);
        }
    };

    /// Fetch the SSSS default key ID and key info (iv, mac) for key check.
    /// Caller must free key_id, iv, mac.
    fn fetchSsssKeyInfo(self: *DeviceVerification, transport: matrix_client_mod.TransportFn) !SsssKeyInfo {
        const headers = [_][2][]const u8{};

        // Step 1: fetch default key ID
        const default_key_url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/user/{s}/account_data/m.secret_storage.default_key",
            .{ self.homeserver, self.user_id },
        );
        defer self.allocator.free(default_key_url);

        const resp1 = try self.sendAuthorizedRequest(transport, .{
            .method = "GET",
            .url = default_key_url,
        }, &headers);
        defer self.allocator.free(resp1.body);

        if (resp1.status != 200) return error.SsssDefaultKeyNotFound;

        const parsed1 = try std.json.parseFromSlice(std.json.Value, self.allocator, resp1.body, .{});
        defer parsed1.deinit();
        const key_id_val = parsed1.value.object.get("key") orelse return error.SsssDefaultKeyMissingField;
        const key_id = try self.allocator.dupe(u8, key_id_val.string);
        errdefer self.allocator.free(key_id);

        // Step 2: fetch key info (iv, mac)
        const key_info_url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/user/{s}/account_data/m.secret_storage.key.{s}",
            .{ self.homeserver, self.user_id, key_id },
        );
        defer self.allocator.free(key_info_url);

        const resp2 = try self.sendAuthorizedRequest(transport, .{
            .method = "GET",
            .url = key_info_url,
        }, &headers);
        defer self.allocator.free(resp2.body);

        if (resp2.status != 200) return error.SsssKeyInfoNotFound;

        const parsed2 = try std.json.parseFromSlice(std.json.Value, self.allocator, resp2.body, .{});
        defer parsed2.deinit();
        const iv_val = parsed2.value.object.get("iv") orelse return error.SsssKeyInfoMissingIv;
        const mac_val = parsed2.value.object.get("mac") orelse return error.SsssKeyInfoMissingMac;

        return .{
            .key_id = key_id,
            .iv = try self.allocator.dupe(u8, iv_val.string),
            .mac = try self.allocator.dupe(u8, mac_val.string),
        };
    }

    /// HKDF-SHA256 with an 8-byte zero salt, producing 64 bytes of key material.
    /// info is the secret name (empty string for key check).
    /// Returns [64]u8 on stack (first 32 = AES key, last 32 = HMAC key).
    fn ssssHkdf(_: *DeviceVerification, key: [32]u8, info: []const u8) [64]u8 {
        const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
        const salt = [_]u8{0} ** 8;

        // HKDF-Extract: PRK = HMAC-SHA256(salt, IKM)
        var prk: [HmacSha256.mac_length]u8 = undefined;
        HmacSha256.create(&prk, &key, &salt);

        // HKDF-Expand: T(1) = HMAC-SHA256(PRK, info || 0x01)
        // T(2) = HMAC-SHA256(PRK, T(1) || info || 0x02)
        // We need 64 bytes = 2 × 32-byte blocks.

        // T(1)
        var t1_input = [_]u8{0} ** (256 + 1); // info max ~100 bytes + counter
        const t1_len = info.len + 1;
        @memcpy(t1_input[0..info.len], info);
        t1_input[info.len] = 0x01;

        var t1: [HmacSha256.mac_length]u8 = undefined;
        HmacSha256.create(&t1, t1_input[0..t1_len], &prk);

        // T(2)
        var t2_input = [_]u8{0} ** (32 + 256 + 1);
        @memcpy(t2_input[0..32], &t1);
        @memcpy(t2_input[32 .. 32 + info.len], info);
        t2_input[32 + info.len] = 0x02;
        const t2_len = 32 + info.len + 1;

        var t2: [HmacSha256.mac_length]u8 = undefined;
        HmacSha256.create(&t2, t2_input[0..t2_len], &prk);

        var out: [64]u8 = undefined;
        @memcpy(out[0..32], &t1);
        @memcpy(out[32..64], &t2);
        return out;
    }

    /// AES-256-CTR encrypt/decrypt (same operation).
    /// counter is 16 bytes (the IV), length=64 means the lower 64 bits increment.
    /// XORs src into dst in-place; dst and src may be the same slice.
    fn aesCtr256(_: *DeviceVerification, aes_key: [32]u8, counter: [16]u8, src: []const u8, dst: []u8) void {
        const Aes256 = std.crypto.core.aes.Aes256;
        const block_size = 16;

        var ctr = counter;
        var i: usize = 0;
        while (i < src.len) {
            // Encrypt the counter block to produce keystream
            var keystream: [block_size]u8 = undefined;
            const enc = Aes256.initEnc(aes_key);
            enc.encrypt(&keystream, &ctr);

            // XOR with src
            const chunk = @min(block_size, src.len - i);
            for (0..chunk) |j| {
                dst[i + j] = src[i + j] ^ keystream[j];
            }

            // Increment counter: lower 8 bytes (bytes 8–15) as big-endian 64-bit int
            // (Web Crypto "length: 64" means 64-bit counter in the rightmost 64 bits)
            var carry: u16 = 1;
            var k: usize = 15;
            while (carry > 0 and k >= 8) {
                carry += ctr[k];
                ctr[k] = @intCast(carry & 0xff);
                carry >>= 8;
                if (k == 8) break;
                k -= 1;
            }

            i += chunk;
        }
    }

    /// Validate the recovery key against the SSSS key check, then decrypt
    /// the named secret and return the plaintext.  Caller owns returned slice.
    ///
    /// The key check: encrypt 32 zero bytes with AES-CTR using keys derived
    /// from HKDF(key, salt=8×0, info=""), then HMAC over the ciphertext.
    /// Compare against the stored mac (ignoring trailing '=' padding).
    fn decryptSsssSecret(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        raw_key: [32]u8,
        key_info: SsssKeyInfo,
        secret_name: []const u8,
    ) ![]u8 {
        const Enc = std.base64.standard.Decoder;

        // --- Key check ---
        const check_km = self.ssssHkdf(raw_key, "");
        const check_aes_key: [32]u8 = check_km[0..32].*;
        const check_hmac_key: [32]u8 = check_km[32..64].*;

        // Decrypt 32 zero bytes with AES-CTR using the iv from key info
        const iv_decoded_len = try Enc.calcSizeForSlice(key_info.iv);
        if (iv_decoded_len > 16) return error.SsssIvTooLong;
        var iv_buf: [16]u8 = [_]u8{0} ** 16;
        try Enc.decode(&iv_buf, key_info.iv);

        const zero32 = [_]u8{0} ** 32;
        var check_ciphertext: [32]u8 = undefined;
        self.aesCtr256(check_aes_key, iv_buf, &zero32, &check_ciphertext);

        // HMAC-SHA256 over ciphertext
        const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
        var check_mac: [HmacSha256.mac_length]u8 = undefined;
        HmacSha256.create(&check_mac, &check_ciphertext, &check_hmac_key);

        // Base64-encode our computed mac, strip trailing '='
        const b64_enc = std.base64.standard_no_pad.Encoder;
        var our_mac_buf: [64]u8 = undefined;
        const our_mac_b64 = b64_enc.encode(&our_mac_buf, &check_mac);

        // Strip trailing '=' from stored mac for comparison
        const stored_mac_stripped = std.mem.trimRight(u8, key_info.mac, "=");
        if (!std.mem.eql(u8, our_mac_b64, stored_mac_stripped)) {
            return error.RecoveryKeyWrongMac;
        }

        // --- Fetch the encrypted secret ---
        const headers = [_][2][]const u8{};

        const secret_url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/user/{s}/account_data/{s}",
            .{ self.homeserver, self.user_id, secret_name },
        );
        defer self.allocator.free(secret_url);

        const resp = try self.sendAuthorizedRequest(transport, .{
            .method = "GET",
            .url = secret_url,
        }, &headers);
        defer self.allocator.free(resp.body);

        if (resp.status != 200) return error.SsssSecretNotFound;

        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();

        const encrypted_obj = parsed.value.object.get("encrypted") orelse return error.SsssSecretMissingEncrypted;
        const key_enc = encrypted_obj.object.get(key_info.key_id) orelse return error.SsssSecretKeyIdMismatch;

        const secret_iv_b64 = (key_enc.object.get("iv") orelse return error.SsssSecretMissingIv).string;
        const secret_ct_b64 = (key_enc.object.get("ciphertext") orelse return error.SsssSecretMissingCiphertext).string;
        const secret_mac_b64 = (key_enc.object.get("mac") orelse return error.SsssSecretMissingMac).string;

        // --- Derive AES + HMAC keys for this secret ---
        const km = self.ssssHkdf(raw_key, secret_name);
        const aes_key: [32]u8 = km[0..32].*;
        const hmac_key: [32]u8 = km[32..64].*;

        // Decode ciphertext
        const ct_len = try Enc.calcSizeForSlice(secret_ct_b64);
        const ct_buf = try self.allocator.alloc(u8, ct_len);
        defer self.allocator.free(ct_buf);
        try Enc.decode(ct_buf, secret_ct_b64);
        const ct_actual_len = ct_len; // calcSizeForSlice is exact for standard base64

        // Verify MAC: HMAC-SHA256(hmac_key, ciphertext)
        var computed_mac: [HmacSha256.mac_length]u8 = undefined;
        HmacSha256.create(&computed_mac, ct_buf[0..ct_actual_len], &hmac_key);

        var our_secret_mac_buf: [64]u8 = undefined;
        const our_secret_mac_b64 = b64_enc.encode(&our_secret_mac_buf, &computed_mac);
        const stored_secret_mac_stripped = std.mem.trimRight(u8, secret_mac_b64, "=");
        if (!std.mem.eql(u8, our_secret_mac_b64, stored_secret_mac_stripped)) {
            return error.SsssSecretBadMac;
        }

        // Decode IV for decryption
        const secret_iv_decoded_len = try Enc.calcSizeForSlice(secret_iv_b64);
        if (secret_iv_decoded_len > 16) return error.SsssSecretIvTooLong;
        var secret_iv: [16]u8 = [_]u8{0} ** 16;
        try Enc.decode(&secret_iv, secret_iv_b64);

        // AES-256-CTR decrypt
        const pt_buf = try self.allocator.alloc(u8, ct_actual_len);
        self.aesCtr256(aes_key, secret_iv, ct_buf[0..ct_actual_len], pt_buf);
        return pt_buf;
    }

    fn buildSecretStorageRestoreResult(
        self: *DeviceVerification,
        status: SecretStorageRestoreStatus,
        reason: []const u8,
        remote_trust_updated: bool,
        local_state_persisted: bool,
        recovery_marker_cleared: bool,
    ) !SecretStorageRestoreResult {
        const owned_reason = try self.allocator.dupe(u8, reason);
        return .{
            .status = status,
            .reason = owned_reason,
            .remote_trust_updated = remote_trust_updated,
            .local_state_persisted = local_state_persisted,
            .recovery_marker_cleared = recovery_marker_cleared,
        };
    }

    fn decodeMegolmBackupPrivateKeyPlaintext(_: *DeviceVerification, plaintext: []const u8) ![32]u8 {
        const trimmed = std.mem.trim(u8, plaintext, " \t\r\n");
        if (trimmed.len == 0) return error.EmptyMegolmBackupSecret;

        var private_key: [32]u8 = undefined;
        const no_pad_decoder = std.base64.standard_no_pad.Decoder;
        if (no_pad_decoder.calcSizeForSlice(trimmed)) |decoded_len| {
            if (decoded_len == private_key.len) {
                no_pad_decoder.decode(&private_key, trimmed) catch return error.InvalidMegolmBackupSecret;
                return private_key;
            }
        } else |_| {}

        const padded_decoder = std.base64.standard.Decoder;
        const decoded_len = padded_decoder.calcSizeForSlice(trimmed) catch return error.InvalidMegolmBackupSecret;
        if (decoded_len != private_key.len) return error.InvalidMegolmBackupSecret;
        padded_decoder.decode(&private_key, trimmed) catch return error.InvalidMegolmBackupSecret;
        return private_key;
    }

    pub fn restoreMegolmBackupPrivateKeyFromRecoveryKey(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        recovery_key: []const u8,
    ) ![32]u8 {
        if (!self.isValidRecoveryKeyFormat(recovery_key)) {
            return error.InvalidRecoveryKeyInput;
        }

        const raw_key = self.decodeRecoveryKey(recovery_key) catch return error.InvalidRecoveryKeyInput;

        const key_info = self.fetchSsssKeyInfo(transport) catch |err| switch (err) {
            error.SsssDefaultKeyNotFound,
            error.SsssDefaultKeyMissingField,
            error.SsssKeyInfoNotFound,
            error.SsssKeyInfoMissingIv,
            error.SsssKeyInfoMissingMac,
            => return error.SecretStorageUnavailable,
            else => return err,
        };
        defer {
            self.allocator.free(key_info.key_id);
            self.allocator.free(key_info.iv);
            self.allocator.free(key_info.mac);
        }

        const plaintext = self.decryptSsssSecret(
            transport,
            raw_key,
            key_info,
            "m.megolm_backup.v1",
        ) catch |err| switch (err) {
            error.SsssSecretNotFound => return error.MegolmBackupSecretUnavailable,
            error.RecoveryKeyWrongMac,
            error.SsssSecretBadMac,
            => return error.InvalidRecoveryKeyInput,
            else => return err,
        };
        defer {
            @memset(plaintext, 0);
            self.allocator.free(plaintext);
        }

        return self.decodeMegolmBackupPrivateKeyPlaintext(plaintext);
    }

    pub fn restoreCrossSigningFromRecoveryKey(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        store: *matrix_store_mod.MatrixStore,
        recovery_key: []const u8,
    ) !SecretStorageRestoreResult {
        if (!self.isValidRecoveryKeyFormat(recovery_key)) {
            return self.buildSecretStorageRestoreResult(.invalid_key, "invalid recovery key format", false, false, false);
        }

        const raw_key = self.decodeRecoveryKey(recovery_key) catch {
            return self.buildSecretStorageRestoreResult(.invalid_key, "invalid recovery key", false, false, false);
        };

        const key_info = self.fetchSsssKeyInfo(transport) catch |err| switch (err) {
            error.SsssDefaultKeyNotFound,
            error.SsssDefaultKeyMissingField,
            error.SsssKeyInfoNotFound,
            error.SsssKeyInfoMissingIv,
            error.SsssKeyInfoMissingMac,
            => return self.buildSecretStorageRestoreResult(.unavailable, "secret storage unavailable", false, false, false),
            else => return self.buildSecretStorageRestoreResult(.incomplete, @errorName(err), false, false, false),
        };
        defer {
            self.allocator.free(key_info.key_id);
            self.allocator.free(key_info.iv);
            self.allocator.free(key_info.mac);
        }

        const plaintext = self.decryptSsssSecret(
            transport,
            raw_key,
            key_info,
            "m.cross_signing.self_signing",
        ) catch |err| switch (err) {
            error.SsssSecretNotFound => return self.buildSecretStorageRestoreResult(.unavailable, "self-signing secret unavailable", false, false, false),
            error.RecoveryKeyWrongMac => return self.buildSecretStorageRestoreResult(.invalid_key, "recovery key does not match secret storage", false, false, false),
            else => return self.buildSecretStorageRestoreResult(.incomplete, @errorName(err), false, false, false),
        };
        defer self.allocator.free(plaintext);

        const trimmed_plaintext = std.mem.trim(u8, plaintext, " \t\r\n");
        if (trimmed_plaintext.len == 0) {
            return self.buildSecretStorageRestoreResult(.incomplete, "self-signing secret was empty", false, false, false);
        }

        self.signAndUploadDeviceKey(transport, trimmed_plaintext) catch |err| {
            return self.buildSecretStorageRestoreResult(.incomplete, @errorName(err), false, false, false);
        };

        store.recordVerificationSuccess(self.user_id, self.device_id, .{
            .last_verified_method = "recovery_key",
            .last_verified_at_ms = std_compat.time.milliTimestamp(),
            .ssss_default_key_present = true,
            .recovery_key_path_available = true,
        }) catch |err| {
            return self.buildSecretStorageRestoreResult(.incomplete, @errorName(err), true, false, false);
        };

        store.recordRecoveryRestore() catch |err| {
            return self.buildSecretStorageRestoreResult(.incomplete, @errorName(err), true, true, false);
        };

        return .{
            .status = .restored,
            .reason = null,
            .remote_trust_updated = true,
            .local_state_persisted = true,
            .recovery_marker_cleared = true,
        };
    }

    /// Sign the current device's keys with the Ed25519 self-signing key and
    /// upload the signature to the server via POST /keys/signatures/upload.
    fn signAndUploadDeviceKey(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        self_signing_seed_b64: []const u8,
    ) !void {
        // Decode the base64 seed (32 bytes)
        const Enc = std.base64.standard.Decoder;
        var seed: [32]u8 = undefined;
        const seed_decoded_len = try Enc.calcSizeForSlice(self_signing_seed_b64);
        if (seed_decoded_len != 32) return error.SelfSigningKeyInvalidSeedLength;
        try Enc.decode(&seed, self_signing_seed_b64);

        // Derive Ed25519 keypair from seed
        const kp = try std.crypto.sign.Ed25519.KeyPair.generateDeterministic(seed);
        var ss_pubkey_buf: [64]u8 = undefined;
        const b64_enc = std.base64.standard_no_pad.Encoder;
        const ss_pubkey_b64 = b64_enc.encode(&ss_pubkey_buf, &kp.public_key.bytes);

        // Re-query device keys to get curve25519 key as well
        const query_url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/keys/query",
            .{self.homeserver},
        );
        defer self.allocator.free(query_url);

        const query_body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"device_keys\":{{\"{s}\":[\"{s}\"]}}}}",
            .{ self.user_id, self.device_id },
        );
        defer self.allocator.free(query_body);

        const headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
        };

        const qresp = try self.sendAuthorizedRequest(transport, .{
            .method = "POST",
            .url = query_url,
            .body = query_body,
        }, &headers);
        defer self.allocator.free(qresp.body);

        if (qresp.status != 200) return error.KeysQueryFailed;

        const qparsed = try std.json.parseFromSlice(std.json.Value, self.allocator, qresp.body, .{});
        defer qparsed.deinit();

        const device_keys_obj = qparsed.value.object.get("device_keys") orelse return error.KeysQueryMissingField;
        const user_keys_obj = device_keys_obj.object.get(self.user_id) orelse return error.KeysQueryMissingField;
        const dev_obj = user_keys_obj.object.get(self.device_id) orelse return error.KeysQueryMissingField;

        const keys_obj = dev_obj.object.get("keys") orelse return error.KeysQueryMissingField;
        const curve_key_field = try std.fmt.allocPrint(self.allocator, "curve25519:{s}", .{self.device_id});
        defer self.allocator.free(curve_key_field);
        const ed_key_field = try std.fmt.allocPrint(self.allocator, "ed25519:{s}", .{self.device_id});
        defer self.allocator.free(ed_key_field);

        const curve25519_b64 = (keys_obj.object.get(curve_key_field) orelse return error.KeysQueryMissingField).string;
        const server_ed25519_b64 = (keys_obj.object.get(ed_key_field) orelse return error.KeysQueryMissingField).string;

        // Build the canonical JSON of the device keys (no signatures field) — same format as uploadDeviceKeys.
        const device_keys_json = try std.fmt.allocPrint(
            self.allocator,
            "{{\"algorithms\":[\"m.olm.v1.curve25519-aes-sha2\",\"m.megolm.v1.aes-sha2\"]," ++
                "\"device_id\":\"{s}\"," ++
                "\"keys\":{{\"curve25519:{s}\":\"{s}\",\"ed25519:{s}\":\"{s}\"}}," ++
                "\"user_id\":\"{s}\"}}",
            .{
                self.device_id,
                self.device_id,
                curve25519_b64,
                self.device_id,
                server_ed25519_b64,
                self.user_id,
            },
        );
        defer self.allocator.free(device_keys_json);

        // Sign with self-signing key
        const sig = try kp.sign(device_keys_json, null);
        const sig_bytes = sig.toBytes();
        var sig_b64_buf: [128]u8 = undefined;
        const sig_b64 = b64_enc.encode(&sig_b64_buf, &sig_bytes);

        // Also need the device's own self-signature (ed25519:<device_id>).
        // We need to re-sign with the device key (libolm). However, we don't have the
        // OlmAccount here.  The server already has this signature from uploadDeviceKeys.
        // For /keys/signatures/upload we only need to supply the NEW cross-signing
        // signature (ed25519:<ss_pubkey>). The server will merge it with existing sigs.
        // Build the upload body.
        const ss_key_field = try std.fmt.allocPrint(self.allocator, "ed25519:{s}", .{ss_pubkey_b64});
        defer self.allocator.free(ss_key_field);
        const self_sig_field = try std.fmt.allocPrint(self.allocator, "ed25519:{s}", .{self.device_id});
        defer self.allocator.free(self_sig_field);

        // Fetch the existing self-sig from the server response so we can include it
        const existing_sigs = dev_obj.object.get("signatures");
        var existing_self_sig_b64: []const u8 = "";
        if (existing_sigs) |sigs| {
            if (sigs.object.get(self.user_id)) |user_sigs| {
                if (user_sigs.object.get(self_sig_field)) |esig| {
                    existing_self_sig_b64 = esig.string;
                }
            }
        }

        const upload_body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"{s}\":{{\"{s}\":{{" ++
                "\"algorithms\":[\"m.olm.v1.curve25519-aes-sha2\",\"m.megolm.v1.aes-sha2\"]," ++
                "\"device_id\":\"{s}\"," ++
                "\"keys\":{{\"curve25519:{s}\":\"{s}\",\"ed25519:{s}\":\"{s}\"}}," ++
                "\"signatures\":{{\"{s}\":{{" ++
                "\"{s}\":\"{s}\"," ++
                "\"{s}\":\"{s}\"" ++
                "}}}}," ++
                "\"user_id\":\"{s}\"" ++
                "}}}}}}",
            .{
                self.user_id,
                self.device_id,
                self.device_id,
                self.device_id,
                curve25519_b64,
                self.device_id,
                server_ed25519_b64,
                self.user_id,
                self_sig_field,
                existing_self_sig_b64,
                ss_key_field,
                sig_b64,
                self.user_id,
            },
        );
        defer self.allocator.free(upload_body);

        const upload_url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/keys/signatures/upload",
            .{self.homeserver},
        );
        defer self.allocator.free(upload_url);

        const uresp = try self.sendAuthorizedRequest(transport, .{
            .method = "POST",
            .url = upload_url,
            .body = upload_body,
        }, &headers);
        defer self.allocator.free(uresp.body);

        if (uresp.status < 200 or uresp.status >= 300) {
            std.log.warn("signAndUploadDeviceKey: upload returned {d}: {s}", .{ uresp.status, uresp.body });
            return error.SignatureUploadFailed;
        }
        std.log.info("signAndUploadDeviceKey: cross-signing signature uploaded for device {s}", .{self.device_id});
    }

    fn handleRecoveryKey(self: *DeviceVerification, transport: matrix_client_mod.TransportFn) !VerificationResult {
        const key_str = try self.promptRecoveryKey();
        defer std.heap.page_allocator.free(key_str);

        const daemon = try self.requireMatrixDaemon();
        const result = try self.restoreCrossSigningFromRecoveryKey(transport, daemon.store, key_str);
        defer result.deinit(self.allocator);

        var stdout_buf: [256]u8 = undefined;
        const output_file = if (builtin.is_test) std.fs.File.stderr() else std.fs.File.stdout();
        var bw = output_file.writer(&stdout_buf);
        const w = &bw.interface;
        switch (result.status) {
            .restored => try w.print("Device cross-signed successfully using recovery key.\n", .{}),
            .invalid_key => try w.print("{s}\n", .{result.reason orelse "Invalid recovery key."}),
            .unavailable => try w.print("{s}\n", .{result.reason orelse "Secret storage unavailable."}),
            .incomplete => try w.print("{s}\n", .{result.reason orelse "Recovery completed incompletely."}),
        }
        try w.flush();

        if (result.status != .restored) {
            self.state = .failed;
            return .{ .success = false, .method_used = .recovery_key };
        }

        self.state = .complete;
        return .{ .success = true, .method_used = .recovery_key };
    }

    fn isValidRecoveryKeyFormat(_: *DeviceVerification, key: []const u8) bool {
        if (key.len < 10 or key.len > 128) return false;
        // Spaces are a standard part of the Matrix recovery key format (every 4 chars).
        const base58_chars = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";
        for (key) |ch| {
            if (ch == ' ') continue; // spaces are allowed between 4-char groups
            var found = false;
            for (base58_chars) |valid| {
                if (ch == valid) {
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
        const output_file = if (builtin.is_test) std.fs.File.stderr() else std.fs.File.stdout();
        var bw = output_file.writer(&stdout_buf);
        const w = &bw.interface;
        try w.print("\nEnter recovery key: ", .{});
        try w.flush();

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
        // TODO: Implement actual QR polling logic
        std.Thread.sleep(timeout_ms * std.time.ns_per_ms);
        return false;
    }

    // Generate 7 emoji SAS (Short Authentication String) — random fallback, not used in full flow.
    pub fn generateEmojiSAS(_: *DeviceVerification) ![7][]const u8 {
        var emoji: [7][]const u8 = undefined;
        var rand_bytes: [6]u8 = undefined;
        std.crypto.random.bytes(&rand_bytes);
        for (0..6) |i| {
            const idx: u6 = @truncate(rand_bytes[i] & 0x3F);
            emoji[i] = SAS_EMOJI[idx];
        }
        const idx7: u6 = @truncate(((rand_bytes[4] >> 6) | ((rand_bytes[5] & 0x0F) << 2)) & 0x3F);
        emoji[6] = SAS_EMOJI[idx7];
        return emoji;
    }

    fn displayEmojiSAS(_: *DeviceVerification, emoji: [7][]const u8) !void {
        var stdout_buf: [512]u8 = undefined;
        const output_file = if (builtin.is_test) std.fs.File.stderr() else std.fs.File.stdout();
        var bw = output_file.writer(&stdout_buf);
        const w = &bw.interface;
        try w.print("\n", .{});
        try w.print("=== VERIFY THESE EMOJI MATCH ON YOUR OTHER DEVICE ===\n", .{});
        try w.print("\n", .{});
        for (emoji) |e| {
            try w.print("  {s} {s}\n", .{ e, DeviceVerification.emojiName(e) });
        }
        try w.print("\n", .{});
        try w.print("\n", .{});
        try w.print("Do the emoji match? [y/n]: ", .{});
        try w.flush();
    }

    fn promptUserConfirmation(_: *DeviceVerification) !bool {
        if (builtin.is_test) return true;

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

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

fn mockKeysQuery(
    allocator: std.mem.Allocator,
    req: matrix_client_mod.HttpRequest,
) anyerror!matrix_client_mod.HttpResponse {
    _ = req;
    // Simulates a keys/query response with two devices:
    //   OUR_DEV  — has only a self-signature (not yet cross-signed)
    //   OTHER_DEV — has a cross-signing signature in addition to self-signature
    const body =
        \\{"self_signing_keys":{"@alice:example.com":{"user_id":"@alice:example.com","usage":["self_signing"],"keys":{"ed25519:CROSS_SIGNING_KEY":"cross-signing-pub"}}},"device_keys":{"@alice:example.com":{
        \\  "OUR_DEV":{
        \\    "device_id":"OUR_DEV","user_id":"@alice:example.com",
        \\    "signatures":{"@alice:example.com":{
        \\      "ed25519:OUR_DEV":"self_sig_value"
        \\    }}
        \\  },
        \\  "OTHER_DEV":{
        \\    "device_id":"OTHER_DEV","user_id":"@alice:example.com",
        \\    "signatures":{"@alice:example.com":{
        \\      "ed25519:OTHER_DEV":"self_sig_value",
        \\      "ed25519:CROSS_SIGNING_KEY":"cross_sig_value"
        \\    }}
        \\  }
        \\}},"failures":{}}
    ;
    return matrix_client_mod.HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, body),
    };
}

test "checkStatus returns false when device has only self-signature" {
    // Regression: checkStatus must not return true just because signatures != null.
    // A device with only its own self-signature is NOT verified.
    const allocator = std.testing.allocator;
    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "tok",
        "OUR_DEV",
        "@alice:example.com",
        false,
    );
    const result = try dv.checkStatus(mockKeysQuery);
    try std.testing.expect(!result);
}

test "checkStatus returns true when device has cross-signing signature" {
    // OTHER_DEV has a cross-signing signature — it is verified.
    const allocator = std.testing.allocator;
    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "tok",
        "OTHER_DEV",
        "@alice:example.com",
        false,
    );
    const result = try dv.checkStatus(mockKeysQuery);
    try std.testing.expect(result);
}

test "checkStatus returns false when device is absent from keys/query" {
    // If our device_id does not appear in the response, we are not verified.
    const allocator = std.testing.allocator;
    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "tok",
        "ABSENT_DEV",
        "@alice:example.com",
        false,
    );
    const result = try dv.checkStatus(mockKeysQuery);
    try std.testing.expect(!result);
}

fn mockKeysUpload(
    allocator: std.mem.Allocator,
    req: matrix_client_mod.HttpRequest,
) anyerror!matrix_client_mod.HttpResponse {
    if (std.mem.indexOf(u8, req.url, "keys/query") != null) {
        return matrix_client_mod.HttpResponse{
            .status = 200,
            .body = try allocator.dupe(
                u8,
                "{\"device_keys\":{\"@alice:example.com\":{\"TESTDEV\":{\"user_id\":\"@alice:example.com\",\"device_id\":\"TESTDEV\",\"keys\":{\"curve25519:TESTDEV\":\"curve-existing\",\"ed25519:TESTDEV\":\"ed-existing\"},\"signatures\":{\"@alice:example.com\":{\"ed25519:TESTDEV\":\"selfsig\",\"ed25519:SELF_SIGNING\":\"crosssig\"}}}}}}",
            ),
        };
    }
    if (std.mem.indexOf(u8, req.url, "keys/upload") != null) {
        // Verify the request body is valid JSON with device_keys and one_time_keys.
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, req.body.?, .{});
        defer parsed.deinit();
        _ = parsed.value.object.get("device_keys") orelse return error.MissingDeviceKeys;
        _ = parsed.value.object.get("one_time_keys") orelse return error.MissingOneTimeKeys;
        try std.testing.expect(std.mem.indexOf(u8, req.body.?, "\"ed25519:SELF_SIGNING\":\"crosssig\"") != null);
        return matrix_client_mod.HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"one_time_key_counts\":{\"curve25519\":0,\"signed_curve25519\":0}}"),
        };
    }
    return matrix_client_mod.HttpResponse{
        .status = 404,
        .body = try allocator.dupe(u8, "not found"),
    };
}

test "uploadDeviceKeys sends well-formed keys/upload request" {
    // Verify that uploadDeviceKeys POSTs a valid JSON body with device_keys and
    // one_time_keys fields, and handles a 200 response without error.
    const allocator = std.testing.allocator;
    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "tok",
        "TESTDEV",
        "@alice:example.com",
        false,
    );
    defer dv.deinit();
    const account = try olm_mod.OlmAccount.init(allocator);
    defer account.deinit(allocator);
    try dv.uploadDeviceKeys(mockKeysUpload, account);
}

const CapturedSend = struct {
    url: []u8,
    body: []u8,
};

fn verificationNoopTransport(
    allocator: std.mem.Allocator,
    _: matrix_client_mod.HttpRequest,
) anyerror!matrix_client_mod.HttpResponse {
    return .{
        .status = 500,
        .body = try allocator.dupe(u8, "unexpected transport call"),
    };
}

const VerificationDaemonHarness = struct {
    allocator: std.mem.Allocator,
    tmp_dir: std.testing.TmpDir,
    store: *matrix_store_mod.MatrixStore,
    client: *matrix_client_mod.MatrixClient,
    key_manager: *matrix_daemon_mod.TestKeyManager,
    daemon: *matrix_daemon_mod.MatrixDaemon,

    fn init(allocator: std.mem.Allocator) !VerificationDaemonHarness {
        var tmp_dir = std.testing.tmpDir(.{});
        const tmp_root = try std_compat.fs.Dir.wrap(tmp_dir.dir).realpathAlloc(allocator, ".");
        defer allocator.free(tmp_root);
        const db_path = try std.fs.path.join(allocator, &.{ tmp_root, "matrix.db" });
        defer allocator.free(db_path);

        const store = try allocator.create(matrix_store_mod.MatrixStore);
        errdefer allocator.destroy(store);
        store.* = try matrix_store_mod.MatrixStore.open(allocator, db_path);
        errdefer store.close();

        const client = try allocator.create(matrix_client_mod.MatrixClient);
        errdefer allocator.destroy(client);
        client.* = matrix_client_mod.MatrixClient.init(
            allocator,
            "https://example.com",
            "token",
            "OUR_DEV",
            verificationNoopTransport,
        );
        errdefer client.deinit();

        const key_manager = try allocator.create(matrix_daemon_mod.TestKeyManager);
        errdefer allocator.destroy(key_manager);
        key_manager.* = .{};
        errdefer key_manager.pending_a2d.deinit(allocator);

        const daemon = try allocator.create(matrix_daemon_mod.MatrixDaemon);
        errdefer allocator.destroy(daemon);
        daemon.* = matrix_daemon_mod.MatrixDaemon.init(allocator, client, store, key_manager);
        errdefer daemon.deinit();

        return .{
            .allocator = allocator,
            .tmp_dir = tmp_dir,
            .store = store,
            .client = client,
            .key_manager = key_manager,
            .daemon = daemon,
        };
    }

    fn deinit(self: *VerificationDaemonHarness) void {
        self.daemon.deinit();
        self.allocator.destroy(self.daemon);
        self.key_manager.pending_a2d.deinit(self.allocator);
        self.allocator.destroy(self.key_manager);
        self.client.deinit();
        self.allocator.destroy(self.client);
        self.store.close();
        self.allocator.destroy(self.store);
        self.tmp_dir.cleanup();
    }

    fn queueEvent(
        self: *VerificationDaemonHarness,
        event_type: []const u8,
        sender: []const u8,
        content_json: []const u8,
        txn_id: []const u8,
        sync_batch: []const u8,
        sync_batch_index: i64,
    ) !void {
        try self.store.insertToDeviceInboxEvent(.{
            .event_type = event_type,
            .sender = sender,
            .content_json = content_json,
            .sync_batch = sync_batch,
            .sync_batch_index = sync_batch_index,
            .transaction_id = txn_id,
        });
    }
};

const RestoreSecretStorageState = struct {
    allocator: std.mem.Allocator,
    default_key_body: []u8,
    key_info_body: []u8,
    secret_body: []u8,
    device_keys_body: ?[]u8 = null,
    upload_body: ?[]u8 = null,
    upload_calls: usize = 0,

    fn deinit(self: *RestoreSecretStorageState) void {
        self.allocator.free(self.default_key_body);
        self.allocator.free(self.key_info_body);
        self.allocator.free(self.secret_body);
        if (self.device_keys_body) |value| self.allocator.free(value);
        if (self.upload_body) |value| self.allocator.free(value);
    }
};

threadlocal var restore_secret_storage_state: ?*RestoreSecretStorageState = null;

fn restoreSecretStorageTransport(allocator: std.mem.Allocator, req: matrix_client_mod.HttpRequest) anyerror!matrix_client_mod.HttpResponse {
    const state = restore_secret_storage_state orelse return error.MissingRestoreSecretStorageState;

    if (std.mem.indexOf(u8, req.url, "m.secret_storage.default_key") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.default_key_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "m.secret_storage.key.restore-key") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.key_info_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "account_data/m.cross_signing.self_signing") != null or
        std.mem.indexOf(u8, req.url, "account_data/m.megolm_backup.v1") != null)
    {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.secret_body),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/keys/query") != null) {
        if (state.device_keys_body) |value| {
            return .{
                .status = 200,
                .body = try allocator.dupe(u8, value),
            };
        }
        return .{
            .status = 200,
            .body = try allocator.dupe(
                u8,
                "{\"device_keys\":{\"@user:example.com\":{\"OUR_DEV\":{\"user_id\":\"@user:example.com\",\"device_id\":\"OUR_DEV\",\"keys\":{\"curve25519:OUR_DEV\":\"curve25519-pubkey\",\"ed25519:OUR_DEV\":\"our-ed25519-pubkey\"}}}}}",
            ),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/signatures/upload") != null) {
        state.upload_calls += 1;
        if (state.upload_body) |value| allocator.free(value);
        state.upload_body = if (req.body) |body| try allocator.dupe(u8, body) else null;
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    return .{
        .status = 500,
        .body = try allocator.dupe(u8, "unexpected restore transport call"),
    };
}

fn base58EncodeForTest(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    const alphabet = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";
    var digits = try allocator.alloc(u8, input.len * 2 + 1);
    defer allocator.free(digits);

    var digits_len: usize = 1;
    digits[0] = 0;

    for (input) |byte| {
        var carry: u32 = byte;
        var i: usize = 0;
        while (i < digits_len) : (i += 1) {
            const value: u32 = @as(u32, digits[i]) * 256 + carry;
            digits[i] = @intCast(value % 58);
            carry = value / 58;
        }
        while (carry > 0) {
            digits[digits_len] = @intCast(carry % 58);
            digits_len += 1;
            carry /= 58;
        }
    }

    var leading_zero_count: usize = 0;
    while (leading_zero_count < input.len and input[leading_zero_count] == 0) {
        leading_zero_count += 1;
    }

    const out = try allocator.alloc(u8, leading_zero_count + digits_len);
    errdefer allocator.free(out);

    var out_index: usize = 0;
    while (out_index < leading_zero_count) : (out_index += 1) {
        out[out_index] = alphabet[0];
    }

    var digit_index: usize = 0;
    while (digit_index < digits_len) : (digit_index += 1) {
        out[leading_zero_count + digit_index] = alphabet[digits[digits_len - 1 - digit_index]];
    }

    return out;
}

fn buildRecoveryKeyForTest(allocator: std.mem.Allocator, raw_key: [32]u8) ![]u8 {
    var payload: [35]u8 = undefined;
    payload[0] = 0x8b;
    payload[1] = 0x01;
    @memcpy(payload[2..34], &raw_key);

    var parity: u8 = 0;
    for (payload[0..34]) |byte| {
        parity ^= byte;
    }
    payload[34] = parity;

    return base58EncodeForTest(allocator, payload[0..35]);
}

fn buildSecretStorageKeyInfoBodyForTest(allocator: std.mem.Allocator, raw_key: [32]u8) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    var iv: [16]u8 = [_]u8{0} ** 16;
    var iv_b64_buf: [32]u8 = undefined;
    const iv_b64 = encoder.encode(&iv_b64_buf, iv[0..]);

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();

    const check_km = dv.ssssHkdf(raw_key, "");
    const check_aes_key: [32]u8 = check_km[0..32].*;
    const check_hmac_key: [32]u8 = check_km[32..64].*;
    var zero32 = [_]u8{0} ** 32;
    var check_ciphertext: [32]u8 = undefined;
    dv.aesCtr256(check_aes_key, iv, zero32[0..], check_ciphertext[0..]);

    const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
    var check_mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&check_mac, check_ciphertext[0..], &check_hmac_key);
    var check_mac_b64_buf: [64]u8 = undefined;
    const check_mac_b64 = encoder.encode(&check_mac_b64_buf, check_mac[0..]);

    return std.fmt.allocPrint(
        allocator,
        "{{\"iv\":\"{s}\",\"mac\":\"{s}\"}}",
        .{ iv_b64, check_mac_b64 },
    );
}

fn buildSsssEncryptedSecretBodyForTest(
    allocator: std.mem.Allocator,
    raw_key: [32]u8,
    secret_name: []const u8,
    plaintext: []const u8,
) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    var iv: [16]u8 = [_]u8{0} ** 16;
    var iv_b64_buf: [32]u8 = undefined;
    const iv_b64 = encoder.encode(&iv_b64_buf, iv[0..]);

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();

    const secret_km = dv.ssssHkdf(raw_key, secret_name);
    const secret_aes_key: [32]u8 = secret_km[0..32].*;
    const secret_hmac_key: [32]u8 = secret_km[32..64].*;

    const secret_ciphertext = try allocator.alloc(u8, plaintext.len);
    defer allocator.free(secret_ciphertext);
    dv.aesCtr256(secret_aes_key, iv, plaintext, secret_ciphertext);

    const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
    var secret_mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&secret_mac, secret_ciphertext, &secret_hmac_key);
    var secret_mac_b64_buf: [64]u8 = undefined;
    const secret_mac_b64 = encoder.encode(&secret_mac_b64_buf, secret_mac[0..]);

    const secret_ciphertext_b64 = try allocator.alloc(u8, encoder.calcSize(secret_ciphertext.len));
    defer allocator.free(secret_ciphertext_b64);
    _ = encoder.encode(secret_ciphertext_b64, secret_ciphertext);

    return std.fmt.allocPrint(
        allocator,
        "{{\"encrypted\":{{\"restore-key\":{{\"iv\":\"{s}\",\"ciphertext\":\"{s}\",\"mac\":\"{s}\"}}}}}}",
        .{ iv_b64, secret_ciphertext_b64, secret_mac_b64 },
    );
}

fn extractEventContentFieldForTest(
    allocator: std.mem.Allocator,
    body: []const u8,
    field: []const u8,
) ![]u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const messages = (parsed.value.object.get("messages") orelse return error.MissingMessages).object;
    var user_iter = messages.iterator();
    const user_entry = user_iter.next() orelse return error.MissingMessages;
    const devices = user_entry.value_ptr.object;
    var device_iter = devices.iterator();
    const device_entry = device_iter.next() orelse return error.MissingMessages;
    const content = device_entry.value_ptr.object;
    const value = switch (content.get(field) orelse return error.MissingField) {
        .string => |string| string,
        else => return error.InvalidJsonType,
    };
    return try allocator.dupe(u8, value);
}

fn buildVerificationMacContentForTest(
    allocator: std.mem.Allocator,
    sender_sas_kp: *olm_mod.SasKeyPair,
    their_pubkey_b64: []const u8,
    mac_method: []const u8,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    sender_ed25519: []const u8,
    other_user_id: []const u8,
    other_device_id: []const u8,
    txn_id: []const u8,
) ![]u8 {
    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        sender_device_id,
        sender_user_id,
        false,
    );
    defer dv.deinit();

    const key_id = try std.fmt.allocPrint(allocator, "ed25519:{s}", .{sender_device_id});
    defer allocator.free(key_id);

    const mac_info_key = try std.fmt.allocPrint(
        allocator,
        "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}{s}",
        .{ sender_user_id, sender_device_id, other_user_id, other_device_id, txn_id, key_id },
    );
    defer allocator.free(mac_info_key);

    const key_mac_b64 = try sender_sas_kp.calculateMac(
        allocator,
        their_pubkey_b64,
        mac_method,
        sender_ed25519,
        mac_info_key,
    );
    defer allocator.free(key_mac_b64);

    const mac_info_key_ids = try std.fmt.allocPrint(
        allocator,
        "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}KEY_IDS",
        .{ sender_user_id, sender_device_id, other_user_id, other_device_id, txn_id },
    );
    defer allocator.free(mac_info_key_ids);

    const keys_mac = try sender_sas_kp.calculateMac(
        allocator,
        their_pubkey_b64,
        mac_method,
        key_id,
        mac_info_key_ids,
    );
    defer allocator.free(keys_mac);

    return try std.fmt.allocPrint(
        allocator,
        "{{\"keys\":\"{s}\",\"mac\":{{\"{s}\":\"{s}\"}},\"transaction_id\":\"{s}\"}}",
        .{ keys_mac, key_id, key_mac_b64, txn_id },
    );
}

const VerificationMacKeyFixture = struct {
    key_id: []const u8,
    key_value: []const u8,
};

fn buildVerificationMacContentForTestMulti(
    allocator: std.mem.Allocator,
    sender_sas_kp: *olm_mod.SasKeyPair,
    their_pubkey_b64: []const u8,
    mac_method: []const u8,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    other_user_id: []const u8,
    other_device_id: []const u8,
    txn_id: []const u8,
    fixtures: []const VerificationMacKeyFixture,
) ![]u8 {
    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        sender_device_id,
        sender_user_id,
        false,
    );
    defer dv.deinit();

    var key_ids = std.ArrayListUnmanaged([]const u8){};
    defer key_ids.deinit(allocator);
    var mac_entries = std.ArrayListUnmanaged(u8){};
    defer mac_entries.deinit(allocator);

    for (fixtures, 0..) |fixture, index| {
        try key_ids.append(allocator, fixture.key_id);

        const mac_info_key = try std.fmt.allocPrint(
            allocator,
            "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}{s}",
            .{ sender_user_id, sender_device_id, other_user_id, other_device_id, txn_id, fixture.key_id },
        );
        defer allocator.free(mac_info_key);

        const key_mac_b64 = try sender_sas_kp.calculateMac(
            allocator,
            their_pubkey_b64,
            mac_method,
            fixture.key_value,
            mac_info_key,
        );
        defer allocator.free(key_mac_b64);

        if (index != 0) try mac_entries.append(allocator, ',');
        const fragment = try std.fmt.allocPrint(
            allocator,
            "\"{s}\":\"{s}\"",
            .{ fixture.key_id, key_mac_b64 },
        );
        defer allocator.free(fragment);
        try mac_entries.appendSlice(allocator, fragment);
    }

    std.mem.sort([]const u8, key_ids.items, {}, struct {
        fn lessThan(_: void, lhs: []const u8, rhs: []const u8) bool {
            return std.mem.lessThan(u8, lhs, rhs);
        }
    }.lessThan);

    var joined_key_ids = std.ArrayListUnmanaged(u8){};
    defer joined_key_ids.deinit(allocator);
    for (key_ids.items, 0..) |key_id, index| {
        if (index != 0) try joined_key_ids.append(allocator, ',');
        try joined_key_ids.appendSlice(allocator, key_id);
    }

    const mac_info_key_ids = try std.fmt.allocPrint(
        allocator,
        "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}KEY_IDS",
        .{ sender_user_id, sender_device_id, other_user_id, other_device_id, txn_id },
    );
    defer allocator.free(mac_info_key_ids);

    const keys_mac = try sender_sas_kp.calculateMac(
        allocator,
        their_pubkey_b64,
        mac_method,
        joined_key_ids.items,
        mac_info_key_ids,
    );
    defer allocator.free(keys_mac);

    return try std.fmt.allocPrint(
        allocator,
        "{{\"keys\":\"{s}\",\"mac\":{{{s}}},\"transaction_id\":\"{s}\"}}",
        .{ keys_mac, mac_entries.items, txn_id },
    );
}

const ResponderTransportState = struct {
    allocator: std.mem.Allocator,
    expected_txn_id: []const u8,
    initiator_sas: *olm_mod.SasKeyPair,
    initiator_pubkey_b64: []const u8,
    initiator_ed25519: []const u8,
    initiator_cross_signing_key_id: ?[]const u8 = null,
    initiator_cross_signing_value: ?[]const u8 = null,
    responder_pubkey_b64: ?[]u8 = null,
    combine_mac_and_done: bool = false,
    sends: std.ArrayListUnmanaged(CapturedSend) = .empty,

    fn deinit(self: *ResponderTransportState) void {
        if (self.responder_pubkey_b64) |value| self.allocator.free(value);
        for (self.sends.items) |send| {
            self.allocator.free(send.url);
            self.allocator.free(send.body);
        }
        self.sends.deinit(self.allocator);
    }
};

threadlocal var responder_transport_state: ?*ResponderTransportState = null;

fn responderTransportMock(
    allocator: std.mem.Allocator,
    req: matrix_client_mod.HttpRequest,
) anyerror!matrix_client_mod.HttpResponse {
    const state = responder_transport_state orelse return error.MissingResponderTransportState;

    if (std.mem.eql(u8, req.method, "POST") and std.mem.indexOf(u8, req.url, "keys/query") != null) {
        const body = if (state.initiator_cross_signing_key_id != null and state.initiator_cross_signing_value != null)
            try std.fmt.allocPrint(
                allocator,
                "{{\"device_keys\":{{\"@user:example.com\":{{\"OTHER_DEV\":{{\"keys\":{{\"ed25519:OTHER_DEV\":\"{s}\"}}}}}}}},\"master_keys\":{{\"@user:example.com\":{{\"keys\":{{\"{s}\":\"{s}\"}}}}}}}}",
                .{ state.initiator_ed25519, state.initiator_cross_signing_key_id.?, state.initiator_cross_signing_value.? },
            )
        else
            try std.fmt.allocPrint(
                allocator,
                "{{\"device_keys\":{{\"@user:example.com\":{{\"OTHER_DEV\":{{\"keys\":{{\"ed25519:OTHER_DEV\":\"{s}\"}}}}}}}}}}",
                .{state.initiator_ed25519},
            );
        return .{
            .status = 200,
            .body = body,
        };
    }

    if (std.mem.eql(u8, req.method, "PUT")) {
        try state.sends.append(state.allocator, .{
            .url = try state.allocator.dupe(u8, req.url),
            .body = try state.allocator.dupe(u8, req.body.?),
        });
        if (std.mem.indexOf(u8, req.url, "m.key.verification.key") != null) {
            if (state.responder_pubkey_b64) |old| state.allocator.free(old);
            state.responder_pubkey_b64 = try extractEventContentFieldForTest(state.allocator, req.body.?, "key");
        }
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    return .{
        .status = 404,
        .body = try allocator.dupe(u8, "not found"),
    };
}

const BadMacResponderTransportState = struct {
    allocator: std.mem.Allocator,
    expected_txn_id: []const u8,
    initiator_pubkey_b64: []const u8,
    sends: std.ArrayListUnmanaged(CapturedSend) = .empty,

    fn deinit(self: *BadMacResponderTransportState) void {
        for (self.sends.items) |send| {
            self.allocator.free(send.url);
            self.allocator.free(send.body);
        }
        self.sends.deinit(self.allocator);
    }
};

threadlocal var bad_mac_responder_transport_state: ?*BadMacResponderTransportState = null;

fn badMacResponderTransportMock(
    allocator: std.mem.Allocator,
    req: matrix_client_mod.HttpRequest,
) anyerror!matrix_client_mod.HttpResponse {
    const state = bad_mac_responder_transport_state orelse return error.MissingResponderTransportState;

    if (std.mem.eql(u8, req.method, "PUT")) {
        try state.sends.append(state.allocator, .{
            .url = try state.allocator.dupe(u8, req.url),
            .body = try state.allocator.dupe(u8, req.body.?),
        });
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    return .{
        .status = 404,
        .body = try allocator.dupe(u8, "not found"),
    };
}

// Regression: `zig build test` runs test binaries with `--listen=-`, so tests
// must not write verification prompts to process stdout or they corrupt the
// test runner protocol and hang the full suite.
test "responder path uses initiator transaction id across accept key mac and done" {
    const allocator = std.testing.allocator;
    var harness = try VerificationDaemonHarness.init(allocator);
    defer harness.deinit();

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();
    dv.setMatrixDaemon(harness.daemon);
    dv.ed25519_pubkey = try allocator.dupe(u8, "our-ed25519-pubkey");

    var initiator_sas = try olm_mod.SasKeyPair.generate(allocator);
    defer initiator_sas.deinit();
    const initiator_pubkey_b64 = try initiator_sas.publicKeyBase64(allocator);
    defer allocator.free(initiator_pubkey_b64);
    var responder_sas = try olm_mod.SasKeyPair.generate(allocator);
    const responder_pubkey_b64 = try responder_sas.publicKeyBase64(allocator);
    defer allocator.free(responder_pubkey_b64);
    dv.test_sas_keypair = responder_sas;

    var transport_state = ResponderTransportState{
        .allocator = allocator,
        .expected_txn_id = "initiator-txn",
        .initiator_sas = &initiator_sas,
        .initiator_pubkey_b64 = initiator_pubkey_b64,
        .initiator_ed25519 = "remote-ed25519-pubkey",
    };
    defer transport_state.deinit();

    responder_transport_state = &transport_state;
    defer responder_transport_state = null;

    const key_content = try std.fmt.allocPrint(
        allocator,
        "{{\"key\":\"{s}\",\"transaction_id\":\"{s}\"}}",
        .{ initiator_pubkey_b64, transport_state.expected_txn_id },
    );
    defer allocator.free(key_content);
    try harness.queueEvent(
        "m.key.verification.key",
        "@user:example.com",
        key_content,
        transport_state.expected_txn_id,
        "step-0",
        0,
    );

    const mac_content = try buildVerificationMacContentForTest(
        allocator,
        &initiator_sas,
        responder_pubkey_b64,
        "hkdf-hmac-sha256.v2",
        "@user:example.com",
        "OTHER_DEV",
        transport_state.initiator_ed25519,
        "@user:example.com",
        "OUR_DEV",
        transport_state.expected_txn_id,
    );
    defer allocator.free(mac_content);
    try harness.queueEvent(
        "m.key.verification.mac",
        "@user:example.com",
        mac_content,
        transport_state.expected_txn_id,
        "step-1",
        0,
    );

    const done_content = try std.fmt.allocPrint(
        allocator,
        "{{\"transaction_id\":\"{s}\"}}",
        .{transport_state.expected_txn_id},
    );
    defer allocator.free(done_content);
    try harness.queueEvent(
        "m.key.verification.done",
        "@user:example.com",
        done_content,
        transport_state.expected_txn_id,
        "step-2",
        0,
    );

    const start_content = try device_verification_messages.buildCanonicalStartContent(allocator, .{
        .from_device = "OTHER_DEV",
        .transaction_id = transport_state.expected_txn_id,
    });
    defer allocator.free(start_content);

    var session = device_verification_session.VerificationSession.init(
        allocator,
        dv.user_id,
        dv.device_id,
    );
    defer session.deinit();

    var output = std.Io.Writer.Allocating.init(allocator);
    defer output.deinit();
    const result = try dv.handleEmojiResponder(
        responderTransportMock,
        "OTHER_DEV",
        start_content,
        &session,
        &output.writer,
    );

    try std.testing.expect(result.success);
    try std.testing.expectEqual(@as(?VerificationMethod, .emoji), result.method_used);
    const markers = try harness.store.loadVerificationMarkers(allocator);
    defer markers.deinit(allocator);
    try std.testing.expectEqualStrings("emoji", markers.last_verified_method.?);
    try std.testing.expect(markers.last_verified_at_ms != null);
    try std.testing.expect(!markers.ssss_default_key_present);
    try std.testing.expect(!markers.recovery_key_path_available);
    try std.testing.expectEqual(@as(usize, 4), transport_state.sends.items.len);

    for (transport_state.sends.items) |send| {
        try std.testing.expect(std.mem.indexOf(u8, send.url, "initiator-txn") != null);
        try std.testing.expect(std.mem.indexOf(u8, send.body, "\"transaction_id\":\"initiator-txn\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, send.url, "request-txn") == null);
        try std.testing.expect(std.mem.indexOf(u8, send.body, "\"transaction_id\":\"request-txn\"") == null);
    }
}

test "responder path accepts mac and done in the same sync batch" {
    const allocator = std.testing.allocator;
    var harness = try VerificationDaemonHarness.init(allocator);
    defer harness.deinit();

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();
    dv.setMatrixDaemon(harness.daemon);
    dv.ed25519_pubkey = try allocator.dupe(u8, "our-ed25519-pubkey");

    var initiator_sas = try olm_mod.SasKeyPair.generate(allocator);
    defer initiator_sas.deinit();
    const initiator_pubkey_b64 = try initiator_sas.publicKeyBase64(allocator);
    defer allocator.free(initiator_pubkey_b64);
    var responder_sas = try olm_mod.SasKeyPair.generate(allocator);
    const responder_pubkey_b64 = try responder_sas.publicKeyBase64(allocator);
    defer allocator.free(responder_pubkey_b64);
    dv.test_sas_keypair = responder_sas;

    var transport_state = ResponderTransportState{
        .allocator = allocator,
        .expected_txn_id = "initiator-txn",
        .initiator_sas = &initiator_sas,
        .initiator_pubkey_b64 = initiator_pubkey_b64,
        .initiator_ed25519 = "remote-ed25519-pubkey",
        .combine_mac_and_done = true,
    };
    defer transport_state.deinit();

    responder_transport_state = &transport_state;
    defer responder_transport_state = null;

    const key_content = try std.fmt.allocPrint(
        allocator,
        "{{\"key\":\"{s}\",\"transaction_id\":\"{s}\"}}",
        .{ initiator_pubkey_b64, transport_state.expected_txn_id },
    );
    defer allocator.free(key_content);
    try harness.queueEvent(
        "m.key.verification.key",
        "@user:example.com",
        key_content,
        transport_state.expected_txn_id,
        "step-0",
        0,
    );

    const mac_content = try buildVerificationMacContentForTest(
        allocator,
        &initiator_sas,
        responder_pubkey_b64,
        "hkdf-hmac-sha256.v2",
        "@user:example.com",
        "OTHER_DEV",
        transport_state.initiator_ed25519,
        "@user:example.com",
        "OUR_DEV",
        transport_state.expected_txn_id,
    );
    defer allocator.free(mac_content);
    try harness.queueEvent(
        "m.key.verification.mac",
        "@user:example.com",
        mac_content,
        transport_state.expected_txn_id,
        "step-1",
        0,
    );

    const done_content = try std.fmt.allocPrint(
        allocator,
        "{{\"transaction_id\":\"{s}\"}}",
        .{transport_state.expected_txn_id},
    );
    defer allocator.free(done_content);
    try harness.queueEvent(
        "m.key.verification.done",
        "@user:example.com",
        done_content,
        transport_state.expected_txn_id,
        "step-1",
        1,
    );

    const start_content = try device_verification_messages.buildCanonicalStartContent(allocator, .{
        .from_device = "OTHER_DEV",
        .transaction_id = transport_state.expected_txn_id,
    });
    defer allocator.free(start_content);

    var session = device_verification_session.VerificationSession.init(
        allocator,
        dv.user_id,
        dv.device_id,
    );
    defer session.deinit();

    var output = std.Io.Writer.Allocating.init(allocator);
    defer output.deinit();
    const result = try dv.handleEmojiResponder(
        responderTransportMock,
        "OTHER_DEV",
        start_content,
        &session,
        &output.writer,
    );

    try std.testing.expect(result.success);
    try std.testing.expectEqual(device_verification_session.SessionState.done, session.state);
    try std.testing.expectEqual(@as(usize, 4), transport_state.sends.items.len);
}

test "responder path accepts Element-style multi-key mac payloads" {
    const allocator = std.testing.allocator;
    var harness = try VerificationDaemonHarness.init(allocator);
    defer harness.deinit();

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();
    dv.setMatrixDaemon(harness.daemon);
    dv.ed25519_pubkey = try allocator.dupe(u8, "our-ed25519-pubkey");

    var initiator_sas = try olm_mod.SasKeyPair.generate(allocator);
    defer initiator_sas.deinit();
    const initiator_pubkey_b64 = try initiator_sas.publicKeyBase64(allocator);
    defer allocator.free(initiator_pubkey_b64);
    var responder_sas = try olm_mod.SasKeyPair.generate(allocator);
    const responder_pubkey_b64 = try responder_sas.publicKeyBase64(allocator);
    defer allocator.free(responder_pubkey_b64);
    dv.test_sas_keypair = responder_sas;

    const cross_key_id = "ed25519:CROSS_SIGNING_KEY";
    const cross_key_value = "cross-signing-ed25519-pubkey";

    var transport_state = ResponderTransportState{
        .allocator = allocator,
        .expected_txn_id = "initiator-txn",
        .initiator_sas = &initiator_sas,
        .initiator_pubkey_b64 = initiator_pubkey_b64,
        .initiator_ed25519 = "remote-ed25519-pubkey",
        .initiator_cross_signing_key_id = cross_key_id,
        .initiator_cross_signing_value = cross_key_value,
    };
    defer transport_state.deinit();

    responder_transport_state = &transport_state;
    defer responder_transport_state = null;

    const key_content = try std.fmt.allocPrint(
        allocator,
        "{{\"key\":\"{s}\",\"transaction_id\":\"{s}\"}}",
        .{ initiator_pubkey_b64, transport_state.expected_txn_id },
    );
    defer allocator.free(key_content);
    try harness.queueEvent(
        "m.key.verification.key",
        "@user:example.com",
        key_content,
        transport_state.expected_txn_id,
        "step-0",
        0,
    );

    const fixtures = [_]VerificationMacKeyFixture{
        .{ .key_id = "ed25519:OTHER_DEV", .key_value = transport_state.initiator_ed25519 },
        .{ .key_id = cross_key_id, .key_value = cross_key_value },
    };
    const mac_content = try buildVerificationMacContentForTestMulti(
        allocator,
        &initiator_sas,
        responder_pubkey_b64,
        "hkdf-hmac-sha256.v2",
        "@user:example.com",
        "OTHER_DEV",
        "@user:example.com",
        "OUR_DEV",
        transport_state.expected_txn_id,
        &fixtures,
    );
    defer allocator.free(mac_content);
    try harness.queueEvent(
        "m.key.verification.mac",
        "@user:example.com",
        mac_content,
        transport_state.expected_txn_id,
        "step-1",
        0,
    );

    const done_content = try std.fmt.allocPrint(
        allocator,
        "{{\"transaction_id\":\"{s}\"}}",
        .{transport_state.expected_txn_id},
    );
    defer allocator.free(done_content);
    try harness.queueEvent(
        "m.key.verification.done",
        "@user:example.com",
        done_content,
        transport_state.expected_txn_id,
        "step-2",
        0,
    );

    const start_content = try device_verification_messages.buildCanonicalStartContent(allocator, .{
        .from_device = "OTHER_DEV",
        .transaction_id = transport_state.expected_txn_id,
    });
    defer allocator.free(start_content);

    var session = device_verification_session.VerificationSession.init(
        allocator,
        dv.user_id,
        dv.device_id,
    );
    defer session.deinit();

    var output = std.Io.Writer.Allocating.init(allocator);
    defer output.deinit();
    const result = try dv.handleEmojiResponder(
        responderTransportMock,
        "OTHER_DEV",
        start_content,
        &session,
        &output.writer,
    );

    try std.testing.expect(result.success);
    try std.testing.expectEqual(device_verification_session.SessionState.done, session.state);
    try std.testing.expectEqual(@as(usize, 4), transport_state.sends.items.len);
}

test "waitForEvent returns cancellation instead of timing out" {
    const allocator = std.testing.allocator;
    var harness = try VerificationDaemonHarness.init(allocator);
    defer harness.deinit();

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();
    dv.setMatrixDaemon(harness.daemon);

    const cancel_content = try std.fmt.allocPrint(
        allocator,
        "{{\"code\":\"m.user\",\"reason\":\"User cancelled\",\"transaction_id\":\"{s}\"}}",
        .{"cancel-txn"},
    );
    defer allocator.free(cancel_content);
    try harness.queueEvent(
        "m.key.verification.cancel",
        "@user:example.com",
        cancel_content,
        "cancel-txn",
        "cancel-step",
        0,
    );

    const queued_rows = try harness.store.listInboxToDeviceEventsAfter(allocator, null, .{
        .transaction_id = "cancel-txn",
    });
    defer {
        for (queued_rows) |*row| row.deinit(allocator);
        allocator.free(queued_rows);
    }
    try std.testing.expectEqual(@as(usize, 1), queued_rows.len);
    try std.testing.expectEqualStrings(
        "m.key.verification.cancel",
        queued_rows[0].inner_type orelse queued_rows[0].event_type,
    );

    try std.testing.expectError(
        error.VerificationCancelled,
        dv.waitForEvent("m.key.verification.mac", "cancel-txn", 10),
    );
}

test "responder path rejects malformed mac payload before done" {
    const allocator = std.testing.allocator;
    var harness = try VerificationDaemonHarness.init(allocator);
    defer harness.deinit();

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();
    dv.setMatrixDaemon(harness.daemon);
    dv.ed25519_pubkey = try allocator.dupe(u8, "our-ed25519-pubkey");

    var initiator_sas = try olm_mod.SasKeyPair.generate(allocator);
    defer initiator_sas.deinit();
    const initiator_pubkey_b64 = try initiator_sas.publicKeyBase64(allocator);
    defer allocator.free(initiator_pubkey_b64);
    const responder_sas = try olm_mod.SasKeyPair.generate(allocator);
    dv.test_sas_keypair = responder_sas;

    var transport_state = BadMacResponderTransportState{
        .allocator = allocator,
        .expected_txn_id = "initiator-txn",
        .initiator_pubkey_b64 = initiator_pubkey_b64,
    };
    defer transport_state.deinit();

    bad_mac_responder_transport_state = &transport_state;
    defer bad_mac_responder_transport_state = null;

    const key_content = try std.fmt.allocPrint(
        allocator,
        "{{\"key\":\"{s}\",\"transaction_id\":\"{s}\"}}",
        .{ initiator_pubkey_b64, transport_state.expected_txn_id },
    );
    defer allocator.free(key_content);
    try harness.queueEvent(
        "m.key.verification.key",
        "@user:example.com",
        key_content,
        transport_state.expected_txn_id,
        "step-0",
        0,
    );

    const malformed_mac = try std.fmt.allocPrint(
        allocator,
        "{{\"transaction_id\":\"{s}\"}}",
        .{transport_state.expected_txn_id},
    );
    defer allocator.free(malformed_mac);
    try harness.queueEvent(
        "m.key.verification.mac",
        "@user:example.com",
        malformed_mac,
        transport_state.expected_txn_id,
        "step-1",
        0,
    );

    const start_content = try device_verification_messages.buildCanonicalStartContent(allocator, .{
        .from_device = "OTHER_DEV",
        .transaction_id = transport_state.expected_txn_id,
    });
    defer allocator.free(start_content);

    var session = device_verification_session.VerificationSession.init(
        allocator,
        dv.user_id,
        dv.device_id,
    );
    defer session.deinit();

    var output = std.Io.Writer.Allocating.init(allocator);
    defer output.deinit();
    try std.testing.expectError(
        error.InvalidMacPayload,
        dv.handleEmojiResponder(
            badMacResponderTransportMock,
            "OTHER_DEV",
            start_content,
            &session,
            &output.writer,
        ),
    );

    try std.testing.expectEqual(@as(usize, 3), transport_state.sends.items.len);
}

test "canonical start content is reused for commitment verification" {
    const allocator = std.testing.allocator;

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();

    var session = device_verification_session.VerificationSession.init(
        allocator,
        dv.user_id,
        dv.device_id,
    );
    defer session.deinit();

    try session.noteRequestSent("txn-init", "OTHER_DEV");
    try session.noteReadyReceived("txn-init", "OTHER_DEV");
    try session.noteStartSent("txn-init");

    const canonical_start_content = try device_verification_messages.buildCanonicalStartContent(allocator, .{
        .from_device = dv.device_id,
        .transaction_id = "txn-init",
    });
    defer allocator.free(canonical_start_content);
    try session.captureCanonicalStartContent("txn-init", canonical_start_content);

    var responder_sas = try olm_mod.SasKeyPair.generate(allocator);
    defer responder_sas.deinit();
    const responder_pubkey_b64 = try responder_sas.publicKeyBase64(allocator);
    defer allocator.free(responder_pubkey_b64);

    const commitment = try device_verification_messages.calculateCommitment(
        allocator,
        responder_pubkey_b64,
        canonical_start_content,
    );
    defer allocator.free(commitment);

    try std.testing.expect(try dv.verifySessionCommitment(&session, commitment, responder_pubkey_b64));

    const reordered_start_content =
        "{\"from_device\":\"OUR_DEV\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\",\"hkdf-hmac-sha256\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"emoji\",\"decimal\"],\"transaction_id\":\"txn-init\"}";
    try std.testing.expect(!(try device_verification_messages.verifyCommitment(
        allocator,
        commitment,
        responder_pubkey_b64,
        reordered_start_content,
    )));
}

test "start parameter negotiation selects supported hash protocol mac and sas" {
    const allocator = std.testing.allocator;

    const start_content =
        \\{"from_device":"anpFGWJwjE",
        \\"hashes":["sha512","sha256"],
        \\"key_agreement_protocols":["curve448-hkdf-sha512","curve25519-hkdf-sha256"],
        \\"message_authentication_codes":["unsupported","hkdf-hmac-sha256","hkdf-hmac-sha256.v2"],
        \\"method":"m.sas.v1",
        \\"short_authentication_string":["decimal","emoji"],
        \\"transaction_id":"test-txn-id"}
    ;

    var params = try device_verification_messages.parseAndSelectStartParameters(allocator, start_content);
    defer params.deinit(allocator);

    try std.testing.expectEqualStrings("sha256", params.hash);
    try std.testing.expectEqualStrings("curve25519-hkdf-sha256", params.key_agreement_protocol);
    try std.testing.expectEqualStrings("hkdf-hmac-sha256.v2", params.message_authentication_code);
    try std.testing.expectEqualStrings("emoji", params.short_authentication_string);
}

test "formatVerifiedDeviceLabel prefers display name and keeps device id" {
    const allocator = std.testing.allocator;

    const label = try DeviceVerification.formatVerifiedDeviceLabel(
        allocator,
        "DEVICE123",
        "Element Web",
    );
    defer allocator.free(label);

    try std.testing.expectEqualStrings("Element Web (DEVICE123)", label);
}

test "emojiName returns matrix emoji descriptions" {
    try std.testing.expectEqualStrings("Pizza", DeviceVerification.emojiName("\xf0\x9f\x8d\x95"));
    try std.testing.expectEqualStrings("Light Bulb", DeviceVerification.emojiName("\xf0\x9f\x92\xa1"));
}

const RefreshingCheckStatusState = struct {
    keys_query_calls: usize = 0,
    refresh_calls: usize = 0,
};

threadlocal var refreshing_check_status_state: ?*RefreshingCheckStatusState = null;

fn refreshingCheckStatusTransport(
    allocator: std.mem.Allocator,
    req: matrix_client_mod.HttpRequest,
) anyerror!matrix_client_mod.HttpResponse {
    const state = refreshing_check_status_state orelse return error.MissingTransportState;
    if (std.mem.indexOf(u8, req.url, "/oauth2/device-session/exchange") != null) {
        state.refresh_calls += 1;
        return .{
            .status = 200,
            .body = try allocator.dupe(
                u8,
                "{\"access_token\":\"fresh_token\",\"token_type\":\"Bearer\",\"expires_in\":300}",
            ),
        };
    }
    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/keys/query") != null) {
        state.keys_query_calls += 1;
        const auth_header = if (req.headers) |headers| blk: {
            for (headers) |header| {
                if (std.mem.eql(u8, header[0], "Authorization")) break :blk header[1];
            }
            break :blk "";
        } else "";
        if (std.mem.eql(u8, auth_header, "Bearer stale_token")) {
            return .{ .status = 401, .body = try allocator.dupe(u8, "{}") };
        }
        return .{
            .status = 200,
            .body = try allocator.dupe(
                u8,
                "{\"device_keys\":{\"@alice:example.com\":{\"DEV123\":{\"signatures\":{\"@alice:example.com\":{\"ed25519:DEV123\":\"selfsig\"}}}}}}",
            ),
        };
    }
    return error.UnexpectedRequest;
}

// Regression: device verification requests must refresh stale access tokens
// via device_session_token instead of failing the whole verification flow.
test "checkStatus refreshes access token after 401" {
    const allocator = std.testing.allocator;

    var state = RefreshingCheckStatusState{};
    refreshing_check_status_state = &state;
    defer refreshing_check_status_state = null;

    var runtime_auth = try runtime_auth_mod.RuntimeAuth.initOwned(allocator, .{
        .homeserver = "https://api.example.com",
        .user_id = "@alice:example.com",
        .device_id = "DEV123",
        .access_token = "stale_token",
        .device_session_token = "dst_123",
        .issuer = "https://account.example.com/",
        .credentials_path = null,
        .transport = refreshingCheckStatusTransport,
    });
    defer runtime_auth.deinit();

    var dv = DeviceVerification.init(
        allocator,
        "https://api.example.com",
        "stale_token",
        "DEV123",
        "@alice:example.com",
        false,
    );
    defer dv.deinit();
    dv.setRuntimeAuth(&runtime_auth);

    const verified = try dv.checkStatus(refreshingCheckStatusTransport);
    try std.testing.expect(!verified);
    try std.testing.expectEqual(@as(usize, 2), state.keys_query_calls);
    try std.testing.expectEqual(@as(usize, 1), state.refresh_calls);
}

test "recovery-key verification persistence records local markers" {
    const allocator = std.testing.allocator;
    var harness = try VerificationDaemonHarness.init(allocator);
    defer harness.deinit();

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();
    dv.setMatrixDaemon(harness.daemon);

    try dv.persistVerificationSuccess("recovery_key", true, true);

    const markers = try harness.store.loadVerificationMarkers(allocator);
    defer markers.deinit(allocator);
    try std.testing.expectEqualStrings("recovery_key", markers.last_verified_method.?);
    try std.testing.expect(markers.last_verified_at_ms != null);
    try std.testing.expect(markers.ssss_default_key_present);
    try std.testing.expect(markers.recovery_key_path_available);
}

test "secret storage recovery restore clears recovery-needed marker after successful restore" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const root = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(root);
    const db_path = try std.fs.path.join(allocator, &.{ root, "matrix.db" });
    defer allocator.free(db_path);

    var store = try matrix_store_mod.MatrixStore.open(allocator, db_path);
    defer store.close();
    try store.recordProfileScope("https://example.com", "@user:example.com", "OUR_DEV");
    try store.recordRecoveryNeeded("missing olm account");

    const raw_key: [32]u8 = .{
        1,  2,  3,  4,  5,  6,  7,  8,
        9,  10, 11, 12, 13, 14, 15, 16,
        17, 18, 19, 20, 21, 22, 23, 24,
        25, 26, 27, 28, 29, 30, 31, 32,
    };
    const recovery_key = try buildRecoveryKeyForTest(allocator, raw_key);
    defer allocator.free(recovery_key);

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();
    // Regression: restore must use the server-reported device keys, not stale local cache.
    dv.ed25519_pubkey = try allocator.dupe(u8, "local-stale-ed25519-pubkey");

    const default_key_body = try allocator.dupe(u8, "{\"key\":\"restore-key\"}");

    const encoder = std.base64.standard.Encoder;
    var iv: [16]u8 = [_]u8{0} ** 16;
    var iv_b64_buf: [32]u8 = undefined;
    const iv_b64 = encoder.encode(&iv_b64_buf, iv[0..]);

    const check_km = dv.ssssHkdf(raw_key, "");
    const check_aes_key: [32]u8 = check_km[0..32].*;
    const check_hmac_key: [32]u8 = check_km[32..64].*;
    var zero32 = [_]u8{0} ** 32;
    var check_ciphertext: [32]u8 = undefined;
    dv.aesCtr256(check_aes_key, iv, zero32[0..], check_ciphertext[0..]);

    const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
    var check_mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&check_mac, check_ciphertext[0..], &check_hmac_key);
    var check_mac_b64_buf: [64]u8 = undefined;
    const check_mac_b64 = encoder.encode(&check_mac_b64_buf, check_mac[0..]);

    const key_info_body = try std.fmt.allocPrint(
        allocator,
        "{{\"iv\":\"{s}\",\"mac\":\"{s}\"}}",
        .{ iv_b64, check_mac_b64 },
    );
    defer allocator.free(key_info_body);

    const seed: [32]u8 = .{
        0xaa, 0xab, 0xac, 0xad, 0xae, 0xaf, 0xb0, 0xb1,
        0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9,
        0xba, 0xbb, 0xbc, 0xbd, 0xbe, 0xbf, 0xc0, 0xc1,
        0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9,
    };
    var seed_b64_buf: [64]u8 = undefined;
    const seed_b64 = encoder.encode(&seed_b64_buf, seed[0..]);

    const secret_km = dv.ssssHkdf(raw_key, "m.cross_signing.self_signing");
    const secret_aes_key: [32]u8 = secret_km[0..32].*;
    const secret_hmac_key: [32]u8 = secret_km[32..64].*;
    var secret_ciphertext: [64]u8 = undefined;
    dv.aesCtr256(secret_aes_key, iv, seed_b64, secret_ciphertext[0..]);
    var secret_mac: [HmacSha256.mac_length]u8 = undefined;
    HmacSha256.create(&secret_mac, secret_ciphertext[0..seed_b64.len], &secret_hmac_key);
    var secret_mac_b64_buf: [64]u8 = undefined;
    const secret_mac_b64 = encoder.encode(&secret_mac_b64_buf, secret_mac[0..]);
    var secret_ciphertext_b64_buf: [128]u8 = undefined;
    const secret_ciphertext_b64 = encoder.encode(&secret_ciphertext_b64_buf, secret_ciphertext[0..seed_b64.len]);

    const secret_body = try std.fmt.allocPrint(
        allocator,
        "{{\"encrypted\":{{\"restore-key\":{{\"iv\":\"{s}\",\"ciphertext\":\"{s}\",\"mac\":\"{s}\"}}}}}}",
        .{ iv_b64, secret_ciphertext_b64, secret_mac_b64 },
    );
    defer allocator.free(secret_body);

    const device_keys_body = try allocator.dupe(
        u8,
        "{\"device_keys\":{\"@user:example.com\":{\"OUR_DEV\":{\"user_id\":\"@user:example.com\",\"device_id\":\"OUR_DEV\",\"keys\":{\"curve25519:OUR_DEV\":\"curve25519-server-pubkey\",\"ed25519:OUR_DEV\":\"server-ed25519-pubkey\"},\"signatures\":{\"@user:example.com\":{\"ed25519:OUR_DEV\":\"existing-self-sig\"}}}}}}",
    );
    defer allocator.free(device_keys_body);

    var restore_state = RestoreSecretStorageState{
        .allocator = allocator,
        .default_key_body = default_key_body,
        .key_info_body = try allocator.dupe(u8, key_info_body),
        .secret_body = try allocator.dupe(u8, secret_body),
        .device_keys_body = try allocator.dupe(u8, device_keys_body),
    };
    defer restore_state.deinit();
    restore_secret_storage_state = &restore_state;
    defer restore_secret_storage_state = null;

    var result = try dv.restoreCrossSigningFromRecoveryKey(restoreSecretStorageTransport, &store, recovery_key);
    defer result.deinit(allocator);

    try std.testing.expectEqual(DeviceVerification.SecretStorageRestoreStatus.restored, result.status);
    try std.testing.expect(result.remote_trust_updated);
    try std.testing.expect(result.local_state_persisted);
    try std.testing.expect(result.recovery_marker_cleared);
    try std.testing.expectEqual(@as(usize, 1), restore_state.upload_calls);
    try std.testing.expect(restore_state.upload_body != null);
    try std.testing.expect(std.mem.indexOf(u8, restore_state.upload_body.?, "server-ed25519-pubkey") != null);
    try std.testing.expect(std.mem.indexOf(u8, restore_state.upload_body.?, "local-stale-ed25519-pubkey") == null);

    const recovery_markers = try store.loadRecoveryModeMarkers(allocator);
    defer recovery_markers.deinit(allocator);
    try std.testing.expect(!recovery_markers.recovery_needed);
    try std.testing.expect(recovery_markers.recovery_reason == null);

    const verification = try store.loadVerificationMarkers(allocator);
    defer verification.deinit(allocator);
    try std.testing.expectEqualStrings("recovery_key", verification.last_verified_method.?);
    try std.testing.expect(verification.ssss_default_key_present);
    try std.testing.expect(verification.recovery_key_path_available);
}

test "recovery key decrypts megolm backup private key from secret storage" {
    const allocator = std.testing.allocator;

    const raw_key: [32]u8 = .{
        1,  2,  3,  4,  5,  6,  7,  8,
        9,  10, 11, 12, 13, 14, 15, 16,
        17, 18, 19, 20, 21, 22, 23, 24,
        25, 26, 27, 28, 29, 30, 31, 32,
    };
    const recovery_key = try buildRecoveryKeyForTest(allocator, raw_key);
    defer allocator.free(recovery_key);

    const backup_private_key = [_]u8{0x42} ** 32;
    var backup_private_key_b64_buf: [64]u8 = undefined;
    const backup_private_key_b64 = std.base64.standard_no_pad.Encoder.encode(
        &backup_private_key_b64_buf,
        &backup_private_key,
    );

    const default_key_body = try allocator.dupe(u8, "{\"key\":\"restore-key\"}");
    const key_info_body = try buildSecretStorageKeyInfoBodyForTest(allocator, raw_key);
    defer allocator.free(key_info_body);
    const secret_body = try buildSsssEncryptedSecretBodyForTest(
        allocator,
        raw_key,
        "m.megolm_backup.v1",
        backup_private_key_b64,
    );
    defer allocator.free(secret_body);

    var restore_state = RestoreSecretStorageState{
        .allocator = allocator,
        .default_key_body = default_key_body,
        .key_info_body = try allocator.dupe(u8, key_info_body),
        .secret_body = try allocator.dupe(u8, secret_body),
        .device_keys_body = try allocator.dupe(u8, "{}"),
    };
    defer restore_state.deinit();
    restore_secret_storage_state = &restore_state;
    defer restore_secret_storage_state = null;

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();

    const restored_private_key = try dv.restoreMegolmBackupPrivateKeyFromRecoveryKey(
        restoreSecretStorageTransport,
        recovery_key,
    );

    try std.testing.expectEqualSlices(u8, &backup_private_key, &restored_private_key);
}
