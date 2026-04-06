const std = @import("std");
const builtin = @import("builtin");
const device_verification_messages = @import("device_verification_messages.zig");
const device_verification_session = @import("device_verification_session.zig");
const device_verification_debug = @import("device_verification_debug.zig");
const matrix_client_mod = @import("../../matrix/client.zig");
const olm_mod = @import("../../crypto/olm.zig");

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
    debug_verify: bool = false,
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
            .ed25519_pubkey = null,
        };
    }

    pub fn deinit(self: *DeviceVerification) void {
        if (self.ed25519_pubkey) |k| self.allocator.free(k);
        self.ed25519_pubkey = null;
    }

    fn debugCheckpoint(self: *DeviceVerification, comptime fmt: []const u8, args: anytype) void {
        device_verification_debug.logVerificationCheckpoint(self.debug_verify, fmt, args);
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

        // Check if our device has cross-signing signatures (not just a self-signature).
        // A device is considered "verified" when the user's self-signing key has signed it.
        // The self-signing key ID differs from the device ID, so we look for at least one
        // signature in signatures[user_id] whose key name is NOT "ed25519:<device_id>".
        const device_keys = parsed.value.object.get("device_keys") orelse return false;
        const user_devices = device_keys.object.get(self.user_id) orelse return false;
        const our_device = user_devices.object.get(self.device_id) orelse return false;

        const sigs = our_device.object.get("signatures") orelse return false;
        const user_sigs = sigs.object.get(self.user_id) orelse return false;

        // Build the self-signature key name to exclude ("ed25519:<device_id>")
        const self_sig_key = try std.fmt.allocPrint(self.allocator, "ed25519:{s}", .{self.device_id});
        defer self.allocator.free(self_sig_key);

        // If any signature key is NOT our own device key, it's a cross-signing signature.
        var iter = user_sigs.object.iterator();
        while (iter.next()) |entry| {
            if (!std.mem.eql(u8, entry.key_ptr.*, self_sig_key)) {
                return true; // found a cross-signing signature
            }
        }
        return false; // only self-signature present — not yet cross-signed/verified
    }

    /// Find other verified devices that can verify us
    pub fn findVerifiedDevices(self: *DeviceVerification, transport: matrix_client_mod.TransportFn) ![][]const u8 {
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
            return error.QueryFailed;
        }

        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
        defer parsed.deinit();

        var verified_devices: std.ArrayListUnmanaged([]const u8) = .empty;
        errdefer {
            for (verified_devices.items) |d| self.allocator.free(d);
            verified_devices.deinit(self.allocator);
        }

        const device_keys = parsed.value.object.get("device_keys") orelse return verified_devices.toOwnedSlice(self.allocator);
        const user_devices = device_keys.object.get(self.user_id) orelse return verified_devices.toOwnedSlice(self.allocator);

        var iter = user_devices.object.iterator();
        while (iter.next()) |entry| {
            const device_id = entry.key_ptr.*;
            // Skip our own device
            if (std.mem.eql(u8, device_id, self.device_id)) continue;

            // A device is "verified" only if it has a cross-signing signature —
            // i.e. at least one signature in signatures[user_id] whose key name
            // is NOT "ed25519:<device_id>" (which would be just a self-signature).
            const device_info = entry.value_ptr.*;
            const sigs = device_info.object.get("signatures") orelse continue;
            const user_sigs = sigs.object.get(self.user_id) orelse continue;
            const self_sig_key = try std.fmt.allocPrint(self.allocator, "ed25519:{s}", .{device_id});
            defer self.allocator.free(self_sig_key);
            var has_cross_sig = false;
            var sig_iter = user_sigs.object.iterator();
            while (sig_iter.next()) |sig_entry| {
                if (!std.mem.eql(u8, sig_entry.key_ptr.*, self_sig_key)) {
                    has_cross_sig = true;
                    break;
                }
            }
            if (has_cross_sig) {
                try verified_devices.append(self.allocator, try self.allocator.dupe(u8, device_id));
            }
        }

        return verified_devices.toOwnedSlice(self.allocator);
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
        const upload_body = try std.fmt.allocPrint(
            self.allocator,
            "{{\"device_keys\":{{\"algorithms\":[\"m.olm.v1.curve25519-aes-sha2\",\"m.megolm.v1.aes-sha2\"]," ++
                "\"device_id\":\"{s}\"," ++
                "\"keys\":{{\"curve25519:{s}\":\"{s}\",\"ed25519:{s}\":\"{s}\"}}," ++
                "\"signatures\":{{\"{s}\":{{\"{s}\":\"{s}\"}}}}," ++
                "\"user_id\":\"{s}\"}}," ++
                "\"one_time_keys\":{{}}}}",
            .{
                self.device_id,
                self.device_id,
                curve25519_b64,
                self.device_id,
                ed25519_b64,
                self.user_id,
                sig_key,
                signature_b64,
                self.user_id,
            },
        );
        defer self.allocator.free(upload_body);

        const url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/keys/upload",
            .{self.homeserver},
        );
        defer self.allocator.free(url);

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);

        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const resp = try transport(self.allocator, .{
            .method = "POST",
            .url = url,
            .body = upload_body,
            .headers = &headers,
        });
        defer self.allocator.free(resp.body);

        if (resp.status < 200 or resp.status >= 300) {
            std.log.warn("uploadDeviceKeys: server returned {d}: {s}", .{ resp.status, resp.body });
            return error.UploadDeviceKeysFailed;
        }
        std.log.info("uploadDeviceKeys: keys uploaded successfully (device={s})", .{self.device_id});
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

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);

        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const req = matrix_client_mod.HttpRequest{
            .method = "PUT",
            .url = url,
            .body = body,
            .headers = &headers,
        };

        const resp = try transport(self.allocator, req);
        defer self.allocator.free(resp.body);

        if (resp.status < 200 or resp.status >= 300) {
            std.log.warn("sendVerificationRequest: server returned {d}: {s}", .{ resp.status, resp.body });
            return error.SendRequestFailed;
        }
    }

    /// Poll /sync for an incoming to-device event matching txn_id and event_type.
    /// Returns the content JSON of the matching event, or null on timeout.
    /// Caller must free the returned slice.
    fn pollSyncForToDevice(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        event_type: []const u8,
        txn_id: []const u8,
        timeout_ms: u64,
    ) !?[]u8 {
        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{.{ "Authorization", auth_header }};

        const deadline_ms: u64 = @intCast(std.time.milliTimestamp() + @as(i64, @intCast(timeout_ms)));
        var since: ?[]u8 = null;
        defer if (since) |s| self.allocator.free(s);

        while (@as(u64, @intCast(std.time.milliTimestamp())) < deadline_ms) {
            const url = if (since) |s|
                try std.fmt.allocPrint(self.allocator, "{s}/_matrix/client/v3/sync?timeout=5000&since={s}", .{ self.homeserver, s })
            else
                try std.fmt.allocPrint(self.allocator, "{s}/_matrix/client/v3/sync?timeout=5000", .{self.homeserver});
            defer self.allocator.free(url);

            const resp = transport(self.allocator, .{
                .method = "GET",
                .url = url,
                .headers = &headers,
            }) catch |err| {
                std.log.warn("pollSyncForToDevice: sync failed: {}", .{err});
                std.Thread.sleep(2 * std.time.ns_per_s);
                continue;
            };
            defer self.allocator.free(resp.body);

            if (resp.status != 200) {
                std.log.warn("pollSyncForToDevice: sync returned {d}", .{resp.status});
                std.Thread.sleep(2 * std.time.ns_per_s);
                continue;
            }

            const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{}) catch {
                std.Thread.sleep(2 * std.time.ns_per_s);
                continue;
            };
            defer parsed.deinit();

            // Update since token
            if (parsed.value.object.get("next_batch")) |nb| {
                if (since) |s| self.allocator.free(s);
                since = try self.allocator.dupe(u8, nb.string);
            }

            // Scan to_device events
            const to_device = parsed.value.object.get("to_device") orelse continue;
            const events = to_device.object.get("events") orelse continue;

            for (events.array.items) |ev| {
                const ev_type = ev.object.get("type") orelse continue;
                if (std.mem.eql(u8, ev_type.string, "m.key.verification.cancel")) {
                    const content = ev.object.get("content") orelse continue;
                    const ev_txn = content.object.get("transaction_id") orelse continue;
                    if (std.mem.eql(u8, ev_txn.string, txn_id)) return error.VerificationCancelled;
                }
                if (!std.mem.eql(u8, ev_type.string, event_type)) continue;

                const content = ev.object.get("content") orelse continue;
                const ev_txn = content.object.get("transaction_id") orelse continue;
                if (!std.mem.eql(u8, ev_txn.string, txn_id)) continue;

                // Match found — return content JSON
                const content_str = try std.json.Stringify.valueAlloc(self.allocator, content, .{});
                return content_str;
            }
        }

        return null; // timeout
    }

    /// Poll sync until one of two event types arrives for the given txn_id.
    /// Returns the matched event type and its content JSON (caller owns content).
    /// Returns null on timeout.
    const WaitResult = struct { event_type: []const u8, content: []u8 };

    fn pollSyncForEitherEvent(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        event_type_a: []const u8,
        event_type_b: []const u8,
        txn_id: []const u8,
        timeout_ms: u64,
    ) !?WaitResult {
        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{.{ "Authorization", auth_header }};

        const deadline_ms: u64 = @intCast(std.time.milliTimestamp() + @as(i64, @intCast(timeout_ms)));
        var since: ?[]u8 = null;
        defer if (since) |s| self.allocator.free(s);

        while (@as(u64, @intCast(std.time.milliTimestamp())) < deadline_ms) {
            const url = if (since) |s|
                try std.fmt.allocPrint(self.allocator, "{s}/_matrix/client/v3/sync?timeout=5000&since={s}", .{ self.homeserver, s })
            else
                try std.fmt.allocPrint(self.allocator, "{s}/_matrix/client/v3/sync?timeout=5000", .{self.homeserver});
            defer self.allocator.free(url);

            const resp = transport(self.allocator, .{
                .method = "GET",
                .url = url,
                .headers = &headers,
            }) catch |err| {
                std.log.warn("pollSyncForEitherEvent: sync failed: {}", .{err});
                std.Thread.sleep(2 * std.time.ns_per_s);
                continue;
            };
            defer self.allocator.free(resp.body);

            if (resp.status != 200) {
                std.log.warn("pollSyncForEitherEvent: sync returned {d}", .{resp.status});
                std.Thread.sleep(2 * std.time.ns_per_s);
                continue;
            }

            const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{}) catch {
                std.Thread.sleep(2 * std.time.ns_per_s);
                continue;
            };
            defer parsed.deinit();

            if (parsed.value.object.get("next_batch")) |nb| {
                if (since) |s| self.allocator.free(s);
                since = try self.allocator.dupe(u8, nb.string);
            }

            const to_device = parsed.value.object.get("to_device") orelse continue;
            const events = to_device.object.get("events") orelse continue;

            // Scan all events in the batch. If both event_type_a and event_type_b
            // appear in the same batch (e.g. ready + start), prefer event_type_b
            // (start) so we take the responder path — the remote device already
            // committed to being the initiator.
            var result_a: ?WaitResult = null;
            var result_b: ?WaitResult = null;

            for (events.array.items) |ev| {
                const ev_type = ev.object.get("type") orelse continue;
                if (std.mem.eql(u8, ev_type.string, "m.key.verification.cancel")) {
                    const content = ev.object.get("content") orelse continue;
                    const ev_txn = content.object.get("transaction_id") orelse continue;
                    if (std.mem.eql(u8, ev_txn.string, txn_id)) return error.VerificationCancelled;
                }
                const matches_a = std.mem.eql(u8, ev_type.string, event_type_a);
                const matches_b = std.mem.eql(u8, ev_type.string, event_type_b);
                if (!matches_a and !matches_b) continue;

                const content = ev.object.get("content") orelse continue;
                const ev_txn = content.object.get("transaction_id") orelse continue;
                if (!std.mem.eql(u8, ev_txn.string, txn_id)) continue;

                const content_str = try std.json.Stringify.valueAlloc(self.allocator, content, .{});
                if (matches_b) {
                    if (result_a) |r| self.allocator.free(r.content);
                    result_a = null;
                    result_b = WaitResult{ .event_type = event_type_b, .content = content_str };
                    break; // start takes highest priority; no need to scan further
                } else if (result_a == null) {
                    result_a = WaitResult{ .event_type = event_type_a, .content = content_str };
                } else {
                    self.allocator.free(content_str);
                }
            }

            if (result_b) |r| return r;
            if (result_a) |r| return r;
        }

        return null; // timeout
    }

    /// Wait for the other device to send m.key.verification.ready (accepting our request).
    fn waitForVerificationReady(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        txn_id: []const u8,
        timeout_ms: u64,
    ) !bool {
        const content = try self.pollSyncForToDevice(transport, "m.key.verification.ready", txn_id, timeout_ms);
        if (content) |c| {
            self.allocator.free(c);
            return true;
        }
        return false;
    }

    /// Wait for the other device to send m.key.verification.done (completing verification).
    fn waitForVerificationDone(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        txn_id: []const u8,
        timeout_ms: u64,
    ) !bool {
        const content = try self.pollSyncForToDevice(transport, "m.key.verification.done", txn_id, timeout_ms);
        if (content) |c| {
            self.allocator.free(c);
            return true;
        }
        return false;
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
        var bw = std.fs.File.stdout().writer(&stdout_buf);
        const w = &bw.interface;

        // Step 1: Find other verified devices that can verify us
        const verified_devices = try self.findVerifiedDevices(transport);
        defer {
            for (verified_devices) |d| self.allocator.free(d);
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
        for (verified_devices, 0..) |device_id, i| {
            try w.print("  [{d}] {s}\n", .{ i + 1, device_id });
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
        const target_device = verified_devices[device_idx];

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
        const wait_result = try self.pollSyncForEitherEvent(
            transport,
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
        var sas_kp = olm_mod.SasKeyPair.generate();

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
        const accept_content = try self.waitForEvent(transport, "m.key.verification.accept", session_txn_id, 120_000);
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
        const key_content = try self.waitForEvent(transport, "m.key.verification.key", session_txn_id, 120_000);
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

        const shared_secret = try sas_kp.ecdh(their_pubkey_b64);
        try session.noteKeysExchanged(session_txn_id);
        const emoji = try device_verification_messages.deriveEmoji(self.allocator, .{
            .shared_secret = shared_secret[0..],
            .initiator_user_id = self.user_id,
            .initiator_device_id = self.device_id,
            .initiator_pubkey_b64 = our_pubkey_b64,
            .responder_user_id = self.user_id,
            .responder_device_id = target_device,
            .responder_pubkey_b64 = their_pubkey_b64,
            .transaction_id = session_txn_id,
        });
        self.debugCheckpoint("sas=derived method={s}", .{try session.getNegotiatedShortAuthenticationString()});
        try self.displayNegotiatedSAS(
            try session.getNegotiatedShortAuthenticationString(),
            &shared_secret,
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
        const mac_wait_result = self.waitForMacEvent(transport, session_txn_id, 120_000) catch |err| {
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
            self.user_id,
            target_device,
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
            const done_content = try self.waitForEvent(transport, "m.key.verification.done", session_txn_id, 60_000);
            if (done_content) |dc| {
                self.allocator.free(dc);
            } else {
                try session.noteFailed(session_txn_id);
                self.state = .failed;
                return error.MissingDoneEvent;
            }
        }
        try session.noteDone(session_txn_id);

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
        var sas_kp = olm_mod.SasKeyPair.generate();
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
        const their_key_content = try self.waitForEvent(transport, "m.key.verification.key", session_txn_id, 120_000);
        if (their_key_content == null) {
            try w.print("Timed out waiting for the other device's key.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        defer self.allocator.free(their_key_content.?);
        const their_pubkey_b64 = try self.extractStringField(their_key_content.?, "key");
        defer self.allocator.free(their_pubkey_b64);

        const shared_secret = try sas_kp.ecdh(their_pubkey_b64);
        try session.noteKeysExchanged(session_txn_id);
        const emoji = try device_verification_messages.deriveEmoji(self.allocator, .{
            .shared_secret = shared_secret[0..],
            .initiator_user_id = self.user_id,
            .initiator_device_id = target_device,
            .initiator_pubkey_b64 = their_pubkey_b64,
            .responder_user_id = self.user_id,
            .responder_device_id = self.device_id,
            .responder_pubkey_b64 = our_pubkey_b64,
            .transaction_id = session_txn_id,
        });
        self.debugCheckpoint("sas=derived method={s}", .{try session.getNegotiatedShortAuthenticationString()});
        try self.displayNegotiatedSAS(
            try session.getNegotiatedShortAuthenticationString(),
            &shared_secret,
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
            target_device,
            self.user_id,
            self.device_id,
        );

        // Wait for their MAC.
        const mac_wait_result = self.waitForMacEvent(transport, session_txn_id, 120_000) catch |err| {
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
            const done = try self.waitForEvent(transport, "m.key.verification.done", session_txn_id, 60_000);
            if (done) |d| {
                self.allocator.free(d);
            } else {
                try session.noteFailed(session_txn_id);
                self.state = .failed;
                return error.MissingDoneEvent;
            }
        }
        try session.noteDone(session_txn_id);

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

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const resp = try transport(self.allocator, .{
            .method = "PUT",
            .url = url,
            .body = body,
            .headers = &headers,
        });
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

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const resp = try transport(self.allocator, .{
            .method = "PUT",
            .url = url,
            .body = body,
            .headers = &headers,
        });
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

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const resp = try transport(self.allocator, .{
            .method = "PUT",
            .url = url,
            .body = body,
            .headers = &headers,
        });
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
        initiator_user_id: []const u8,
        initiator_device_id: []const u8,
        responder_user_id: []const u8,
        responder_device_id: []const u8,
    ) !void {
        // Retrieve our cached Ed25519 pubkey (set by uploadDeviceKeys).
        const our_ed25519_pubkey = self.ed25519_pubkey orelse return error.Ed25519PubkeyNotAvailable;

        const key_id = try std.fmt.allocPrint(self.allocator, "ed25519:{s}", .{self.device_id});
        defer self.allocator.free(key_id);

        // --- Per-key MAC ---
        // HKDF info = base prefix + sender + sender_device + receiver + receiver_device + txn_id + key_id
        // Message   = our Ed25519 public key (base64, no padding)
        const mac_info_key = try std.fmt.allocPrint(
            self.allocator,
            "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}{s}",
            .{ initiator_user_id, initiator_device_id, responder_user_id, responder_device_id, txn_id, key_id },
        );
        defer self.allocator.free(mac_info_key);

        const per_key_mac_key = try self.deriveHkdfKey(sas_kp, their_pubkey_b64, txn_id, mac_info_key);
        defer self.allocator.free(per_key_mac_key);

        const key_mac_b64 = try self.calculateVerificationMac(mac_method, per_key_mac_key, our_ed25519_pubkey);
        defer self.allocator.free(key_mac_b64);

        // --- KEY_IDS MAC ---
        // HKDF info = base prefix + sender + sender_device + receiver + receiver_device + txn_id + "KEY_IDS"
        // Message   = comma-separated sorted list of key IDs (e.g. "ed25519:DEVICEID")
        const mac_info_key_ids = try std.fmt.allocPrint(
            self.allocator,
            "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}KEY_IDS",
            .{ initiator_user_id, initiator_device_id, responder_user_id, responder_device_id, txn_id },
        );
        defer self.allocator.free(mac_info_key_ids);

        const key_ids_mac_key = try self.deriveHkdfKey(sas_kp, their_pubkey_b64, txn_id, mac_info_key_ids);
        defer self.allocator.free(key_ids_mac_key);

        // Single key: message is just the key_id (no sorting needed for one entry).
        const keys_mac = try self.calculateVerificationMac(mac_method, key_ids_mac_key, key_id);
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

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const resp = try transport(self.allocator, .{
            .method = "PUT",
            .url = url,
            .body = body,
            .headers = &headers,
        });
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

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const resp = try transport(self.allocator, .{
            .method = "PUT",
            .url = url,
            .body = body,
            .headers = &headers,
        });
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

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const resp = try transport(self.allocator, .{
            .method = "PUT",
            .url = url,
            .body = body,
            .headers = &headers,
        });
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

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const resp = try transport(self.allocator, .{
            .method = "POST",
            .url = url,
            .body = request_body,
            .headers = &headers,
        });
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

    fn verifyReceivedMac(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        mac_content: []const u8,
        mac_method: []const u8,
        sas_kp: *olm_mod.SasKeyPair,
        their_pubkey_b64: []const u8,
        their_user_id: []const u8,
        their_device_id: []const u8,
        initiator_user_id: []const u8,
        initiator_device_id: []const u8,
        responder_user_id: []const u8,
        responder_device_id: []const u8,
        txn_id: []const u8,
    ) !bool {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, mac_content, .{});
        defer parsed.deinit();

        const root = parsed.value.object;
        const keys_mac = (root.get("keys") orelse return error.InvalidMacPayload).string;
        const mac_map = (root.get("mac") orelse return error.InvalidMacPayload).object;

        const remote_key_id = try std.fmt.allocPrint(self.allocator, "ed25519:{s}", .{their_device_id});
        defer self.allocator.free(remote_key_id);

        const remote_key_mac = switch (mac_map.get(remote_key_id) orelse return error.InvalidMacPayload) {
            .string => |value| value,
            else => return error.InvalidMacPayload,
        };

        const remote_ed25519 = try self.queryDeviceEd25519Key(
            transport,
            their_user_id,
            their_device_id,
        );
        defer self.allocator.free(remote_ed25519);

        const mac_info_key = try std.fmt.allocPrint(
            self.allocator,
            "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}{s}",
            .{ initiator_user_id, initiator_device_id, responder_user_id, responder_device_id, txn_id, remote_key_id },
        );
        defer self.allocator.free(mac_info_key);

        const per_key_mac_key = try self.deriveHkdfKey(sas_kp, their_pubkey_b64, txn_id, mac_info_key);
        defer self.allocator.free(per_key_mac_key);

        const expected_remote_key_mac = try self.calculateVerificationMac(mac_method, per_key_mac_key, remote_ed25519);
        defer self.allocator.free(expected_remote_key_mac);
        if (!std.mem.eql(u8, expected_remote_key_mac, remote_key_mac)) return false;

        const mac_info_key_ids = try std.fmt.allocPrint(
            self.allocator,
            "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}KEY_IDS",
            .{ initiator_user_id, initiator_device_id, responder_user_id, responder_device_id, txn_id },
        );
        defer self.allocator.free(mac_info_key_ids);

        const key_ids_mac_key = try self.deriveHkdfKey(sas_kp, their_pubkey_b64, txn_id, mac_info_key_ids);
        defer self.allocator.free(key_ids_mac_key);

        const expected_keys_mac = try self.calculateVerificationMac(mac_method, key_ids_mac_key, remote_key_id);
        defer self.allocator.free(expected_keys_mac);
        return std.mem.eql(u8, expected_keys_mac, keys_mac);
    }

    /// Extract a string field from a JSON object string.
    /// Returns an owned copy of the value. Returns error if not found.
    fn extractStringField(self: *DeviceVerification, json: []const u8, field: []const u8) ![]u8 {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, json, .{});
        defer parsed.deinit();
        const val = parsed.value.object.get(field) orelse return error.MissingField;
        return try self.allocator.dupe(u8, val.string);
    }

    /// Generic single-event waiter — wraps pollSyncForToDevice.
    fn waitForEvent(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        event_type: []const u8,
        txn_id: []const u8,
        timeout_ms: u64,
    ) !?[]u8 {
        return self.pollSyncForToDevice(transport, event_type, txn_id, timeout_ms);
    }

    const MacWaitResult = struct {
        mac_content: []u8,
        peer_done_received: bool,
    };

    fn waitForMacEvent(
        self: *DeviceVerification,
        transport: matrix_client_mod.TransportFn,
        txn_id: []const u8,
        timeout_ms: u64,
    ) !?MacWaitResult {
        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{.{ "Authorization", auth_header }};

        const deadline_ms: u64 = @intCast(std.time.milliTimestamp() + @as(i64, @intCast(timeout_ms)));
        var since: ?[]u8 = null;
        defer if (since) |s| self.allocator.free(s);

        while (@as(u64, @intCast(std.time.milliTimestamp())) < deadline_ms) {
            const url = if (since) |s|
                try std.fmt.allocPrint(self.allocator, "{s}/_matrix/client/v3/sync?timeout=5000&since={s}", .{ self.homeserver, s })
            else
                try std.fmt.allocPrint(self.allocator, "{s}/_matrix/client/v3/sync?timeout=5000", .{self.homeserver});
            defer self.allocator.free(url);

            const resp = transport(self.allocator, .{
                .method = "GET",
                .url = url,
                .headers = &headers,
            }) catch |err| {
                std.log.warn("waitForMacEvent: sync failed: {}", .{err});
                std.Thread.sleep(2 * std.time.ns_per_s);
                continue;
            };
            defer self.allocator.free(resp.body);

            if (resp.status != 200) {
                std.log.warn("waitForMacEvent: sync returned {d}", .{resp.status});
                std.Thread.sleep(2 * std.time.ns_per_s);
                continue;
            }

            const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{}) catch {
                std.Thread.sleep(2 * std.time.ns_per_s);
                continue;
            };
            defer parsed.deinit();

            if (parsed.value.object.get("next_batch")) |nb| {
                if (since) |s| self.allocator.free(s);
                since = try self.allocator.dupe(u8, nb.string);
            }

            const to_device = parsed.value.object.get("to_device") orelse continue;
            const events = to_device.object.get("events") orelse continue;

            var mac_content: ?[]u8 = null;
            var peer_done_received = false;

            for (events.array.items) |ev| {
                const ev_type = ev.object.get("type") orelse continue;
                const content = ev.object.get("content") orelse continue;
                const ev_txn = content.object.get("transaction_id") orelse continue;
                if (!std.mem.eql(u8, ev_txn.string, txn_id)) continue;

                if (std.mem.eql(u8, ev_type.string, "m.key.verification.cancel")) {
                    if (mac_content) |owned| self.allocator.free(owned);
                    return error.VerificationCancelled;
                }
                if (std.mem.eql(u8, ev_type.string, "m.key.verification.done")) {
                    if (mac_content == null) return error.VerificationDoneBeforeMac;
                    peer_done_received = true;
                    continue;
                }
                if (!std.mem.eql(u8, ev_type.string, "m.key.verification.mac")) continue;

                if (mac_content == null) {
                    mac_content = try std.json.Stringify.valueAlloc(self.allocator, content, .{});
                }
            }

            if (mac_content) |owned| {
                return .{
                    .mac_content = owned,
                    .peer_done_received = peer_done_received,
                };
            }
        }

        return null;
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

    fn displayNegotiatedSAS(
        self: *DeviceVerification,
        short_authentication_string: []const u8,
        shared_secret: *const [32]u8,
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

        const decimal = try device_verification_messages.deriveDecimal(self.allocator, .{
            .shared_secret = shared_secret[0..],
            .initiator_user_id = initiator_user_id,
            .initiator_device_id = initiator_device_id,
            .initiator_pubkey_b64 = initiator_pubkey_b64,
            .responder_user_id = responder_user_id,
            .responder_device_id = responder_device_id,
            .responder_pubkey_b64 = responder_pubkey_b64,
            .transaction_id = txn_id,
        });

        var stdout_buf: [512]u8 = undefined;
        var bw = std.fs.File.stdout().writer(&stdout_buf);
        const w = &bw.interface;
        try w.print("\n", .{});
        try w.print("=== VERIFY THESE NUMBERS MATCH ON YOUR OTHER DEVICE ===\n", .{});
        try w.print("\n", .{});
        try w.print("  {d}  {d}  {d}\n", .{ decimal.first, decimal.second, decimal.third });
        try w.print("\n", .{});
        try w.print("Do the numbers match? [y/n]: ", .{});
        try w.flush();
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

    /// Fetch the SSSS default key ID and key info (iv, mac) for key check.
    /// Caller must free key_id, iv, mac.
    fn fetchSsssKeyInfo(self: *DeviceVerification, transport: matrix_client_mod.TransportFn) !SsssKeyInfo {
        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{
            .{ "Authorization", auth_header },
        };

        // Step 1: fetch default key ID
        const default_key_url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/user/{s}/account_data/m.secret_storage.default_key",
            .{ self.homeserver, self.user_id },
        );
        defer self.allocator.free(default_key_url);

        const resp1 = try transport(self.allocator, .{
            .method = "GET",
            .url = default_key_url,
            .headers = &headers,
        });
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

        const resp2 = try transport(self.allocator, .{
            .method = "GET",
            .url = key_info_url,
            .headers = &headers,
        });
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
        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{.{ "Authorization", auth_header }};

        const secret_url = try std.fmt.allocPrint(
            self.allocator,
            "{s}/_matrix/client/v3/user/{s}/account_data/{s}",
            .{ self.homeserver, self.user_id, secret_name },
        );
        defer self.allocator.free(secret_url);

        const resp = try transport(self.allocator, .{
            .method = "GET",
            .url = secret_url,
            .headers = &headers,
        });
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

        // We need our device's Ed25519 pubkey and curve25519 pubkey.
        // ed25519_pubkey was cached by uploadDeviceKeys.
        const our_ed25519 = self.ed25519_pubkey orelse return error.Ed25519PubkeyNotCached;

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

        const auth_header = try std.fmt.allocPrint(self.allocator, "Bearer {s}", .{self.access_token});
        defer self.allocator.free(auth_header);
        var headers = [_][2][]const u8{
            .{ "Content-Type", "application/json" },
            .{ "Authorization", auth_header },
        };

        const qresp = try transport(self.allocator, .{
            .method = "POST",
            .url = query_url,
            .body = query_body,
            .headers = &headers,
        });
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
                our_ed25519,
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
                our_ed25519,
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

        const uresp = try transport(self.allocator, .{
            .method = "POST",
            .url = upload_url,
            .body = upload_body,
            .headers = &headers,
        });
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

        // Validate recovery key format (base58 chars + optional spaces)
        if (!self.isValidRecoveryKeyFormat(key_str)) {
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

        // Decode the raw 32-byte key from the base58 recovery key string
        const raw_key = self.decodeRecoveryKey(key_str) catch |err| {
            std.log.warn("handleRecoveryKey: decodeRecoveryKey failed: {}", .{err});
            var stdout_buf: [256]u8 = undefined;
            var bw = std.fs.File.stdout().writer(&stdout_buf);
            const w = &bw.interface;
            try w.print("Invalid recovery key (bad parity or prefix).\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .recovery_key };
        };

        // Fetch SSSS default key ID + key check iv/mac
        const key_info = self.fetchSsssKeyInfo(transport) catch |err| {
            std.log.warn("handleRecoveryKey: fetchSsssKeyInfo failed: {}", .{err});
            self.state = .failed;
            return .{ .success = false, .method_used = .recovery_key };
        };
        defer {
            self.allocator.free(key_info.key_id);
            self.allocator.free(key_info.iv);
            self.allocator.free(key_info.mac);
        }

        // Decrypt the self-signing key from SSSS (this also validates the recovery key)
        const plaintext = self.decryptSsssSecret(
            transport,
            raw_key,
            key_info,
            "m.cross_signing.self_signing",
        ) catch |err| {
            std.log.warn("handleRecoveryKey: decryptSsssSecret failed: {}", .{err});
            var stdout_buf: [256]u8 = undefined;
            var bw = std.fs.File.stdout().writer(&stdout_buf);
            const w = &bw.interface;
            if (err == error.RecoveryKeyWrongMac) {
                try w.print("Recovery key does not match stored key check. Wrong key?\n", .{});
            } else {
                try w.print("Failed to decrypt secret storage: {}\n", .{err});
            }
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .recovery_key };
        };
        defer self.allocator.free(plaintext);

        // plaintext is the base64-encoded Ed25519 seed for the self-signing key
        const trimmed_plaintext = std.mem.trim(u8, plaintext, " \t\r\n");

        // Sign our device key and upload the cross-signing signature
        self.signAndUploadDeviceKey(transport, trimmed_plaintext) catch |err| {
            std.log.warn("handleRecoveryKey: signAndUploadDeviceKey failed: {}", .{err});
            var stdout_buf: [256]u8 = undefined;
            var bw = std.fs.File.stdout().writer(&stdout_buf);
            const w = &bw.interface;
            try w.print("Failed to upload cross-signing signature: {}\n", .{err});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .recovery_key };
        };

        var stdout_buf: [256]u8 = undefined;
        var bw = std.fs.File.stdout().writer(&stdout_buf);
        const w = &bw.interface;
        try w.print("Device cross-signed successfully using recovery key.\n", .{});
        try w.flush();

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
        var bw = std.fs.File.stdout().writer(&stdout_buf);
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
        \\{"device_keys":{"@alice:example.com":{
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
    if (std.mem.indexOf(u8, req.url, "keys/upload") != null) {
        // Verify the request body is valid JSON with device_keys and one_time_keys.
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, req.body.?, .{});
        defer parsed.deinit();
        _ = parsed.value.object.get("device_keys") orelse return error.MissingDeviceKeys;
        _ = parsed.value.object.get("one_time_keys") orelse return error.MissingOneTimeKeys;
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

    const per_key_mac_key = try dv.deriveHkdfKey(sender_sas_kp, their_pubkey_b64, txn_id, mac_info_key);
    defer allocator.free(per_key_mac_key);

    const key_mac_b64 = try dv.calculateVerificationMac(mac_method, per_key_mac_key, sender_ed25519);
    defer allocator.free(key_mac_b64);

    const mac_info_key_ids = try std.fmt.allocPrint(
        allocator,
        "MATRIX_KEY_VERIFICATION_MAC{s}{s}{s}{s}{s}KEY_IDS",
        .{ sender_user_id, sender_device_id, other_user_id, other_device_id, txn_id },
    );
    defer allocator.free(mac_info_key_ids);

    const key_ids_mac_key = try dv.deriveHkdfKey(sender_sas_kp, their_pubkey_b64, txn_id, mac_info_key_ids);
    defer allocator.free(key_ids_mac_key);

    const keys_mac = try dv.calculateVerificationMac(mac_method, key_ids_mac_key, key_id);
    defer allocator.free(keys_mac);

    return try std.fmt.allocPrint(
        allocator,
        "{{\"keys\":\"{s}\",\"mac\":{{\"{s}\":\"{s}\"}},\"transaction_id\":\"{s}\"}}",
        .{ keys_mac, key_id, key_mac_b64, txn_id },
    );
}

const ResponderTransportState = struct {
    allocator: std.mem.Allocator,
    expected_txn_id: []const u8,
    initiator_sas: *olm_mod.SasKeyPair,
    initiator_pubkey_b64: []const u8,
    initiator_ed25519: []const u8,
    responder_pubkey_b64: ?[]u8 = null,
    combine_mac_and_done: bool = false,
    sync_step: usize = 0,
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

var responder_transport_state: ?*ResponderTransportState = null;

fn responderTransportMock(
    allocator: std.mem.Allocator,
    req: matrix_client_mod.HttpRequest,
) anyerror!matrix_client_mod.HttpResponse {
    const state = responder_transport_state orelse return error.MissingResponderTransportState;

    if (std.mem.eql(u8, req.method, "POST") and std.mem.indexOf(u8, req.url, "keys/query") != null) {
        const body = try std.fmt.allocPrint(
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

    if (std.mem.eql(u8, req.method, "GET")) {
        const body = switch (state.sync_step) {
            0 => try std.fmt.allocPrint(
                allocator,
                "{{\"next_batch\":\"step-0\",\"to_device\":{{\"events\":[{{\"type\":\"m.key.verification.key\",\"content\":{{\"key\":\"{s}\",\"transaction_id\":\"{s}\"}}}}]}}}}",
                .{ state.initiator_pubkey_b64, state.expected_txn_id },
            ),
            1 => blk: {
                const responder_pubkey_b64 = state.responder_pubkey_b64 orelse return error.MissingResponderPubkey;
                const mac_content = try buildVerificationMacContentForTest(
                    allocator,
                    state.initiator_sas,
                    responder_pubkey_b64,
                    "hkdf-hmac-sha256.v2",
                    "@user:example.com",
                    "OTHER_DEV",
                    state.initiator_ed25519,
                    "@user:example.com",
                    "OUR_DEV",
                    state.expected_txn_id,
                );
                defer allocator.free(mac_content);

                if (state.combine_mac_and_done) {
                    break :blk try std.fmt.allocPrint(
                        allocator,
                        "{{\"next_batch\":\"step-1\",\"to_device\":{{\"events\":[{{\"type\":\"m.key.verification.mac\",\"content\":{s}}},{{\"type\":\"m.key.verification.done\",\"content\":{{\"transaction_id\":\"{s}\"}}}}]}}}}",
                        .{ mac_content, state.expected_txn_id },
                    );
                }

                break :blk try std.fmt.allocPrint(
                    allocator,
                    "{{\"next_batch\":\"step-1\",\"to_device\":{{\"events\":[{{\"type\":\"m.key.verification.mac\",\"content\":{s}}}]}}}}",
                    .{mac_content},
                );
            },
            else => try std.fmt.allocPrint(
                allocator,
                "{{\"next_batch\":\"step-2\",\"to_device\":{{\"events\":[{{\"type\":\"m.key.verification.done\",\"content\":{{\"transaction_id\":\"{s}\"}}}}]}}}}",
                .{state.expected_txn_id},
            ),
        };
        state.sync_step += 1;
        return .{
            .status = 200,
            .body = body,
        };
    }

    return .{
        .status = 404,
        .body = try allocator.dupe(u8, "not found"),
    };
}

const CancelTransportState = struct {
    allocator: std.mem.Allocator,
    txn_id: []const u8,
};

var cancel_transport_state: ?*CancelTransportState = null;

fn cancelTransportMock(
    allocator: std.mem.Allocator,
    req: matrix_client_mod.HttpRequest,
) anyerror!matrix_client_mod.HttpResponse {
    _ = req;
    const state = cancel_transport_state orelse return error.MissingCancelTransportState;
    const body = try std.fmt.allocPrint(
        allocator,
        "{{\"next_batch\":\"cancel-step\",\"to_device\":{{\"events\":[{{\"type\":\"m.key.verification.cancel\",\"content\":{{\"code\":\"m.user\",\"reason\":\"User cancelled\",\"transaction_id\":\"{s}\"}}}}]}}}}",
        .{state.txn_id},
    );
    return .{
        .status = 200,
        .body = body,
    };
}

const BadMacResponderTransportState = struct {
    allocator: std.mem.Allocator,
    expected_txn_id: []const u8,
    initiator_pubkey_b64: []const u8,
    sync_step: usize = 0,
    sends: std.ArrayListUnmanaged(CapturedSend) = .empty,

    fn deinit(self: *BadMacResponderTransportState) void {
        for (self.sends.items) |send| {
            self.allocator.free(send.url);
            self.allocator.free(send.body);
        }
        self.sends.deinit(self.allocator);
    }
};

var bad_mac_responder_transport_state: ?*BadMacResponderTransportState = null;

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

    if (std.mem.eql(u8, req.method, "GET")) {
        const body = switch (state.sync_step) {
            0 => try std.fmt.allocPrint(
                allocator,
                "{{\"next_batch\":\"step-0\",\"to_device\":{{\"events\":[{{\"type\":\"m.key.verification.key\",\"content\":{{\"key\":\"{s}\",\"transaction_id\":\"{s}\"}}}}]}}}}",
                .{ state.initiator_pubkey_b64, state.expected_txn_id },
            ),
            1 => try std.fmt.allocPrint(
                allocator,
                "{{\"next_batch\":\"step-1\",\"to_device\":{{\"events\":[{{\"type\":\"m.key.verification.mac\",\"content\":{{\"transaction_id\":\"{s}\"}}}}]}}}}",
                .{state.expected_txn_id},
            ),
            else => try std.fmt.allocPrint(
                allocator,
                "{{\"next_batch\":\"step-2\",\"to_device\":{{\"events\":[{{\"type\":\"m.key.verification.done\",\"content\":{{\"transaction_id\":\"{s}\"}}}}]}}}}",
                .{state.expected_txn_id},
            ),
        };
        state.sync_step += 1;
        return .{
            .status = 200,
            .body = body,
        };
    }

    return .{
        .status = 404,
        .body = try allocator.dupe(u8, "not found"),
    };
}

test "responder path uses initiator transaction id across accept key mac and done" {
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
    dv.ed25519_pubkey = try allocator.dupe(u8, "our-ed25519-pubkey");

    var initiator_sas = olm_mod.SasKeyPair.generate();
    const initiator_pubkey_b64 = try initiator_sas.publicKeyBase64(allocator);
    defer allocator.free(initiator_pubkey_b64);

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

    var stdout_buf: [512]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&stdout_buf);
    const result = try dv.handleEmojiResponder(
        responderTransportMock,
        "OTHER_DEV",
        start_content,
        &session,
        &bw.interface,
    );

    try std.testing.expect(result.success);
    try std.testing.expectEqual(@as(?VerificationMethod, .emoji), result.method_used);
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

    var dv = DeviceVerification.init(
        allocator,
        "https://example.com",
        "token",
        "OUR_DEV",
        "@user:example.com",
        false,
    );
    defer dv.deinit();
    dv.ed25519_pubkey = try allocator.dupe(u8, "our-ed25519-pubkey");

    var initiator_sas = olm_mod.SasKeyPair.generate();
    const initiator_pubkey_b64 = try initiator_sas.publicKeyBase64(allocator);
    defer allocator.free(initiator_pubkey_b64);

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

    var stdout_buf: [512]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&stdout_buf);
    const result = try dv.handleEmojiResponder(
        responderTransportMock,
        "OTHER_DEV",
        start_content,
        &session,
        &bw.interface,
    );

    try std.testing.expect(result.success);
    try std.testing.expectEqual(device_verification_session.SessionState.done, session.state);
    try std.testing.expectEqual(@as(usize, 4), transport_state.sends.items.len);
}

test "waitForEvent returns cancellation instead of timing out" {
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

    var transport_state = CancelTransportState{
        .allocator = allocator,
        .txn_id = "cancel-txn",
    };
    _ = transport_state.allocator;

    cancel_transport_state = &transport_state;
    defer cancel_transport_state = null;

    try std.testing.expectError(
        error.VerificationCancelled,
        dv.waitForEvent(cancelTransportMock, "m.key.verification.mac", "cancel-txn", 10),
    );
}

test "responder path rejects malformed mac payload before done" {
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
    dv.ed25519_pubkey = try allocator.dupe(u8, "our-ed25519-pubkey");

    var initiator_sas = olm_mod.SasKeyPair.generate();
    const initiator_pubkey_b64 = try initiator_sas.publicKeyBase64(allocator);
    defer allocator.free(initiator_pubkey_b64);

    var transport_state = BadMacResponderTransportState{
        .allocator = allocator,
        .expected_txn_id = "initiator-txn",
        .initiator_pubkey_b64 = initiator_pubkey_b64,
    };
    defer transport_state.deinit();

    bad_mac_responder_transport_state = &transport_state;
    defer bad_mac_responder_transport_state = null;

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

    var stdout_buf: [512]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&stdout_buf);
    try std.testing.expectError(
        error.InvalidMacPayload,
        dv.handleEmojiResponder(
            badMacResponderTransportMock,
            "OTHER_DEV",
            start_content,
            &session,
            &bw.interface,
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

    var responder_sas = olm_mod.SasKeyPair.generate();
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
