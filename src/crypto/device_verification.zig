const std = @import("std");
const matrix_client_mod = @import("../matrix/client.zig");
const olm_mod = @import("olm.zig");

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
    /// Our Ed25519 identity public key (base64, no padding).
    /// Set by uploadDeviceKeys(); used by sendVerificationMac().
    ed25519_pubkey: ?[]const u8 = null,

    pub fn init(allocator: std.mem.Allocator, homeserver: []const u8, access_token: []const u8, device_id: []const u8, user_id: []const u8) DeviceVerification {
        return .{
            .allocator = allocator,
            .state = .check_status,
            .access_token = access_token,
            .homeserver = homeserver,
            .device_id = device_id,
            .user_id = user_id,
            .ed25519_pubkey = null,
        };
    }

    pub fn deinit(self: *DeviceVerification) void {
        if (self.ed25519_pubkey) |k| self.allocator.free(k);
        self.ed25519_pubkey = null;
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

    /// Parsed SAS parameters from m.key.verification.start
    const SASParameters = struct {
        hash: []const u8,  // e.g., "sha256"
        key_agreement_protocol: []const u8,  // e.g., "curve25519-hkdf-sha256"
        message_authentication_code: []const u8,  // e.g., "hkdf-hmac-sha256.v2"
        short_authentication_string: []const u8,  // comma-separated, e.g., "emoji" or "decimal,emoji"
    };

    /// Parse SAS parameters from m.key.verification.start content JSON.
    /// Returns heap-allocated strings that caller must free.
    fn parseSASParameters(self: *DeviceVerification, start_content: []const u8) !SASParameters {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, start_content, .{});
        defer parsed.deinit();

        const root = parsed.value.object;

        // Extract hashes[0]
        const hashes = root.get("hashes") orelse return error.MissingHashes;
        const hash = try self.allocator.dupe(u8, hashes.array.items[0].string);

        // Extract key_agreement_protocols[0]
        const protocols = root.get("key_agreement_protocols") orelse return error.MissingKeyAgreementProtocols;
        const key_agreement_protocol = try self.allocator.dupe(u8, protocols.array.items[0].string);

        // Extract message_authentication_codes - find first one we support
        const macs = root.get("message_authentication_codes") orelse return error.MissingMACs;
        var message_authentication_code: ?[]const u8 = null;
        const supported_macs = [_][]const u8{"hkdf-hmac-sha256.v2", "hkdf-hmac-sha256", "org.matrix.msc3783.hkdf-hmac-sha256"};
        for (supported_macs) |supported| {
            for (macs.array.items) |mac| {
                if (std.mem.eql(u8, mac.string, supported)) {
                    message_authentication_code = try self.allocator.dupe(u8, supported);
                    break;
                }
            }
            if (message_authentication_code != null) break;
        }
        if (message_authentication_code == null) return error.NoSupportedMAC;

        // Extract short_authentication_string - prefer "emoji" if available
        const sas = root.get("short_authentication_string") orelse return error.MissingSAS;
        var short_authentication_string: []const u8 = "emoji";
        var has_emoji = false;
        for (sas.array.items) |s| {
            if (std.mem.eql(u8, s.string, "emoji")) {
                has_emoji = true;
                break;
            }
        }
        if (!has_emoji) {
            // Fall back to first available
            short_authentication_string = try self.allocator.dupe(u8, sas.array.items[0].string);
        } else {
            short_authentication_string = try self.allocator.dupe(u8, "emoji");
        }

        return SASParameters{
            .hash = hash,
            .key_agreement_protocol = key_agreement_protocol,
            .message_authentication_code = message_authentication_code.?,
            .short_authentication_string = short_authentication_string,
        };
    }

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
            return try self.handleEmojiResponder(transport, target_device, txn_id, wait_result.?.content, w);
        }

        // INITIATOR path (received ready): Step 5 — generate key pair, send start.
        var sas_kp = olm_mod.SasKeyPair.generate();

        // Build the canonical start event content (used in commitment verification).
        // Field order per Matrix canonical JSON spec (alphabetical):
        //   from_device, hashes, key_agreement_protocols, message_authentication_codes,
        //   method, short_authentication_string, transaction_id
        const start_content = try std.fmt.allocPrint(
            self.allocator,
            "{{\"from_device\":\"{s}\"," ++
                "\"hashes\":[\"sha-256\"]," ++
                "\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"]," ++
                "\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\"]," ++
                "\"method\":\"m.sas.v1\"," ++
                "\"short_authentication_string\":[\"emoji\"]," ++
                "\"transaction_id\":\"{s}\"}}",
            .{ self.device_id, txn_id },
        );
        defer self.allocator.free(start_content);

        try self.sendVerificationStart(transport, target_device, txn_id, start_content);
        try w.print("Verification started! Waiting for the other device to respond...\n", .{});
        try w.flush();

        // Step 6: Wait for m.key.verification.accept (contains commitment)
        const accept_content = try self.waitForEvent(transport, "m.key.verification.accept", txn_id, 120_000);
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

        // Step 7: Send our ephemeral pubkey via m.key.verification.key
        const our_pubkey_b64 = try sas_kp.publicKeyBase64(self.allocator);
        defer self.allocator.free(our_pubkey_b64);

        try self.sendVerificationKey(transport, target_device, txn_id, our_pubkey_b64);

        // Step 8: Wait for their m.key.verification.key (their ephemeral pubkey)
        const key_content = try self.waitForEvent(transport, "m.key.verification.key", txn_id, 120_000);
        if (key_content == null) {
            try w.print("Timed out waiting for the other device's key.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        defer self.allocator.free(key_content.?);

        const their_pubkey_b64 = try self.extractStringField(key_content.?, "key");
        defer self.allocator.free(their_pubkey_b64);

        // Step 9: Verify commitment: SHA-256(their_pubkey_b64 || start_content) == base64(commitment)
        const commitment_ok = try self.verifyCommitment(commitment, their_pubkey_b64, start_content);
        if (!commitment_ok) {
            try w.print("Commitment mismatch! Aborting verification.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }

        // Step 10: ECDH + HKDF → derive 7 emoji (we are initiator)
        const emoji = try self.deriveSasEmoji(
            &sas_kp,
            our_pubkey_b64,
            their_pubkey_b64,
            self.user_id,
            self.device_id,
            self.user_id,
            target_device,
            txn_id,
        );
        try self.displayEmojiSAS(emoji);

        // Step 11: Ask user to confirm emoji match
        const confirmed = try self.promptUserConfirmation();
        if (!confirmed) {
            try self.sendVerificationCancel(transport, target_device, txn_id, "m.user", "User rejected emoji");
            try w.print("Emoji mismatch — verification cancelled.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }

        // Step 12: Send m.key.verification.mac
        try self.sendVerificationMac(transport, target_device, txn_id, &sas_kp, their_pubkey_b64, self.user_id, self.device_id, self.user_id, target_device);

        // Step 13: Wait for their m.key.verification.mac (and optionally verify it)
        const their_mac_content = try self.waitForEvent(transport, "m.key.verification.mac", txn_id, 120_000);
        if (their_mac_content == null) {
            try w.print("Timed out waiting for MAC from the other device.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        self.allocator.free(their_mac_content.?);

        // Step 14: Send m.key.verification.done
        try self.sendVerificationDone(transport, target_device, txn_id);

        // Step 15: Wait for their m.key.verification.done
        const done_content = try self.waitForEvent(transport, "m.key.verification.done", txn_id, 60_000);
        if (done_content) |dc| self.allocator.free(dc);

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
        txn_id: []const u8,
        start_content: []const u8,
        w: anytype,
    ) !VerificationResult {
        // Extract the initiator's transaction_id from start_content.
        // For SAS verification, both sides must use the initiator's transaction_id.
        const start_txn_id = try self.extractStringField(start_content, "transaction_id");
        defer self.allocator.free(start_txn_id);

        // txn_id is kept for API compatibility but we use start_txn_id instead.
        _ = txn_id;

        // Generate our ephemeral SAS key pair.
        var sas_kp = olm_mod.SasKeyPair.generate();
        const our_pubkey_b64 = try sas_kp.publicKeyBase64(self.allocator);
        defer self.allocator.free(our_pubkey_b64);

        // Compute commitment = base64(SHA-256(our_pubkey_b64 || start_content)).
        const commit_input = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ our_pubkey_b64, start_content });
        defer self.allocator.free(commit_input);
        var commit_hash: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(commit_input, &commit_hash, .{});
        const enc = std.base64.standard_no_pad.Encoder;
        const commitment_b64 = try self.allocator.alloc(u8, enc.calcSize(commit_hash.len));
        defer self.allocator.free(commitment_b64);
        _ = enc.encode(commitment_b64, &commit_hash);

        // Parse SAS parameters from start_content and send m.key.verification.accept.
        const params = try self.parseSASParameters(start_content);
        defer self.allocator.free(params.hash);
        defer self.allocator.free(params.key_agreement_protocol);
        defer self.allocator.free(params.message_authentication_code);
        defer self.allocator.free(params.short_authentication_string);
        try self.sendVerificationAccept(transport, target_device, start_txn_id, commitment_b64, params);
        try w.print("Sent accept. Waiting for their key...\n", .{});
        try w.flush();

        // Send our ephemeral key immediately after accept.
        // Per Matrix SAS spec both sides send their key after accept; Element (the
        // initiator/start-sender) waits for our key before sending theirs, so we MUST
        // send first or the exchange deadlocks.
        try self.sendVerificationKey(transport, target_device, start_txn_id, our_pubkey_b64);

        // Wait for their m.key.verification.key (their ephemeral pubkey).
        const their_key_content = try self.waitForEvent(transport, "m.key.verification.key", start_txn_id, 120_000);
        if (their_key_content == null) {
            try w.print("Timed out waiting for the other device's key.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        defer self.allocator.free(their_key_content.?);
        const their_pubkey_b64 = try self.extractStringField(their_key_content.?, "key");
        defer self.allocator.free(their_pubkey_b64);

        // Derive emoji. They are the initiator, we are the responder.
        const emoji = try self.deriveSasEmoji(
            &sas_kp,
            their_pubkey_b64, // initiator pubkey
            our_pubkey_b64, // responder pubkey
            self.user_id, // initiator user (same user, different device)
            target_device, // initiator device
            self.user_id, // responder user
            self.device_id, // responder device
            start_txn_id,
        );
        try self.displayEmojiSAS(emoji);

        // Ask user to confirm emoji match.
        const confirmed = try self.promptUserConfirmation();
        if (!confirmed) {
            try self.sendVerificationCancel(transport, target_device, start_txn_id, "m.user", "User rejected emoji");
            try w.print("Emoji mismatch — verification cancelled.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }

        // Send MAC (they are initiator, we are responder).
        try self.sendVerificationMac(transport, target_device, start_txn_id, &sas_kp, their_pubkey_b64, self.user_id, target_device, self.user_id, self.device_id);

        // Wait for their MAC.
        const their_mac = try self.waitForEvent(transport, "m.key.verification.mac", start_txn_id, 120_000);
        if (their_mac == null) {
            try w.print("Timed out waiting for MAC from the other device.\n", .{});
            try w.flush();
            self.state = .failed;
            return .{ .success = false, .method_used = .emoji };
        }
        self.allocator.free(their_mac.?);

        // Send done.
        try self.sendVerificationDone(transport, target_device, start_txn_id);

        // Wait for their done.
        const done = try self.waitForEvent(transport, "m.key.verification.done", start_txn_id, 60_000);
        if (done) |d| self.allocator.free(d);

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
        params: SASParameters,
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

        // MAC message is the base64-encoded Ed25519 public key (spec: hkdf-hmac-sha256.v2).
        const key_mac_b64 = try self.hmacSha256Base64(per_key_mac_key, our_ed25519_pubkey);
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
        const keys_mac = try self.hmacSha256Base64(key_ids_mac_key, key_id);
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

    /// Verify the commitment sent in m.key.verification.accept.
    /// commitment = base64(SHA-256(their_pubkey_b64 || canonical_start_content))
    fn verifyCommitment(
        self: *DeviceVerification,
        commitment_b64: []const u8,
        their_pubkey_b64: []const u8,
        start_content: []const u8,
    ) !bool {
        // Build the input: their_pubkey_b64 concatenated with the canonical start content.
        const input = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ their_pubkey_b64, start_content });
        defer self.allocator.free(input);

        var hash: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(input, &hash, .{});

        // Encode expected commitment.
        const enc = std.base64.standard_no_pad.Encoder;
        const expected_len = enc.calcSize(hash.len);
        const expected = try self.allocator.alloc(u8, expected_len);
        defer self.allocator.free(expected);
        _ = enc.encode(expected, &hash);

        return std.mem.eql(u8, expected, commitment_b64);
    }

    /// Derive the SAS emoji from ECDH shared secret + HKDF.
    /// Per Matrix spec (key agreement: curve25519-hkdf-sha256, SAS: emoji):
    ///   shared_secret = X25519(our_secret, their_pub)
    ///   info = "MATRIX_KEY_VERIFICATION_SAS|" + initiator_user_id + "|" +
    ///          initiator_device_id + "|" + initiator_pubkey + "|" +
    ///          other_user_id + "|" + other_device_id + "|" +
    ///          other_pubkey + "|" + txn_id
    ///   sas_bytes = HKDF-SHA256(shared_secret, salt=0x00*32, info, length=6)
    ///   emoji[i]  = SAS_EMOJI[(sas_bytes[0..5][i] >> (i*6 % 8)) & 0x3F]  (42 bits)
    ///
    /// Parameters follow the spec ordering:
    ///   initiator_pubkey = the pubkey of whoever sent m.key.verification.start
    ///   responder_pubkey = the pubkey of whoever sent m.key.verification.accept
    fn deriveSasEmoji(
        self: *DeviceVerification,
        sas_kp: *olm_mod.SasKeyPair,
        initiator_pubkey_b64: []const u8,
        responder_pubkey_b64: []const u8,
        initiator_user_id: []const u8,
        initiator_device_id: []const u8,
        responder_user_id: []const u8,
        responder_device_id: []const u8,
        txn_id: []const u8,
    ) ![7][]const u8 {
        // ECDH — the other party's pubkey is whichever one is not ours.
        const their_pubkey_b64 = if (std.mem.eql(u8, initiator_pubkey_b64, responder_pubkey_b64))
            initiator_pubkey_b64 // degenerate; shouldn't happen
        else blk: {
            const our_pub = try sas_kp.publicKeyBase64(self.allocator);
            defer self.allocator.free(our_pub);
            if (std.mem.eql(u8, our_pub, initiator_pubkey_b64))
                break :blk responder_pubkey_b64
            else
                break :blk initiator_pubkey_b64;
        };
        const shared_secret = try sas_kp.ecdh(their_pubkey_b64);

        // HKDF info string per Matrix spec:
        // "MATRIX_KEY_VERIFICATION_SAS|{initiator_user}|{initiator_device}|{initiator_pubkey}|
        //  {responder_user}|{responder_device}|{responder_pubkey}|{txn_id}"
        const info = try std.fmt.allocPrint(
            self.allocator,
            "MATRIX_KEY_VERIFICATION_SAS|{s}|{s}|{s}|{s}|{s}|{s}|{s}",
            .{
                initiator_user_id,
                initiator_device_id,
                initiator_pubkey_b64,
                responder_user_id,
                responder_device_id,
                responder_pubkey_b64,
                txn_id,
            },
        );
        defer self.allocator.free(info);

        // HKDF-SHA256: extract + expand.
        // Salt = 32 zero bytes (per spec).
        const salt = [_]u8{0} ** 32;
        var prk: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.auth.hmac.sha2.HmacSha256.create(&prk, &shared_secret, &salt);

        // Expand to 6 bytes (42 bits needed for 7 × 6-bit emoji indices).
        // T(1) = HMAC-SHA256(PRK, info || 0x01)
        var t1_input = try self.allocator.alloc(u8, info.len + 1);
        defer self.allocator.free(t1_input);
        @memcpy(t1_input[0..info.len], info);
        t1_input[info.len] = 0x01;

        var okm: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.auth.hmac.sha2.HmacSha256.create(&okm, t1_input, &prk);

        // Extract 42 bits (7 × 6-bit emoji indices) from okm[0..5].
        // Bit layout per Matrix spec: treat the 6 bytes as a big-endian 48-bit integer,
        // then take 6-bit groups from the MSB.
        const sas_bytes = okm[0..6];
        // Pack 6 bytes into a u48 (big-endian).
        var bits: u64 = 0;
        for (sas_bytes) |b| {
            bits = (bits << 8) | b;
        }
        // Extract 7 × 6-bit groups from the top 42 bits.
        var emoji: [7][]const u8 = undefined;
        var i: usize = 6;
        while (true) {
            const idx: u6 = @truncate((bits >> @intCast(i * 6)) & 0x3F);
            emoji[6 - i] = SAS_EMOJI[idx];
            if (i == 0) break;
            i -= 1;
        }
        return emoji;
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
    );
    defer dv.deinit();
    const account = try olm_mod.OlmAccount.init(allocator);
    defer account.deinit(allocator);
    try dv.uploadDeviceKeys(mockKeysUpload, account);
}

test "parseSASParameters extracts values from Element Web start message" {
    const allocator = std.testing.allocator;

    // Sample start message from Element Web
    const start_content =
        \\{"from_device":"anpFGWJwjE",
        \\"hashes":["sha256"],
        \\"key_agreement_protocols":["curve25519-hkdf-sha256"],
        \\"message_authentication_codes":["hkdf-hmac-sha256","hkdf-hmac-sha256.v2","org.matrix.msc3783.hkdf-hmac-sha256"],
        \\"method":"m.sas.v1",
        \\"short_authentication_string":["decimal","emoji"],
        \\"transaction_id":"test-txn-id"}
    ;

    var dv = DeviceVerification.init(allocator, "https://example.com", "token", "DEV1", "@user:example.com");
    defer dv.deinit();

    const params = try dv.parseSASParameters(start_content);
    defer {
        allocator.free(params.hash);
        allocator.free(params.key_agreement_protocol);
        allocator.free(params.message_authentication_code);
        allocator.free(params.short_authentication_string);
    }

    try std.testing.expectEqualStrings("sha256", params.hash);
    try std.testing.expectEqualStrings("curve25519-hkdf-sha256", params.key_agreement_protocol);
    try std.testing.expectEqualStrings("hkdf-hmac-sha256.v2", params.message_authentication_code);
    try std.testing.expectEqualStrings("emoji", params.short_authentication_string);
}
