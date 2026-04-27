const std = @import("std");
const std_compat = @import("compat");
const client_mod = @import("../matrix/client.zig");
const store_mod = @import("../matrix/store.zig");
const megolm = @import("megolm.zig");
const olm = @import("olm.zig");
const room_key_backup = @import("room_key_backup.zig");
const sessions = @import("sessions.zig");
const log = std.log.scoped(.unseal_key_manager);

pub const KeyManagerError = error{
    AccountNotLoaded,
    IdentityKeyNotLoaded,
    SigningKeyNotLoaded,
    MissingEd25519Key,
    MissingCurve25519Map,
    MissingDeviceKeys,
    MissingOneTimeKeys,
    MissingSignatures,
    MissingSenderKey,
    MissingCiphertext,
    MissingContent,
    MissingSession,
    MissingKeysObject,
    MissingIdentityKey,
    MissingSigningKey,
    MissingOneTimeKey,
    NoTargetDevices,
};

pub const OTK_REPLENISH_THRESHOLD: u32 = 20;
pub const OTK_REPLENISH_COUNT: usize = 50;
const LEGACY_OLM_PICKLE_KEY = "nullclaw-olm-pickle-key-v1";

pub const PendingA2DEvent = struct {
    sender_key: []u8,
    session_id: []u8,
    sender: []u8,
    sender_device: []u8,
    content_json: []u8,

    pub fn deinit(self: PendingA2DEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.sender_key);
        allocator.free(self.session_id);
        allocator.free(self.sender);
        allocator.free(self.sender_device);
        allocator.free(self.content_json);
    }
};

pub const StoredKeyInfo = struct {
    room_id: []u8,
    session_id: []u8,
    sender_key: []u8,

    pub fn deinit(self: StoredKeyInfo, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.session_id);
        allocator.free(self.sender_key);
    }
};

const RefreshedDeviceKey = struct {
    device_id: []u8,
    identity_key: []u8,
    signing_key: []u8,
    keys_json: []u8,
    verified: bool,

    fn deinit(self: RefreshedDeviceKey, allocator: std.mem.Allocator) void {
        allocator.free(self.device_id);
        allocator.free(self.identity_key);
        allocator.free(self.signing_key);
        allocator.free(self.keys_json);
    }
};

const CrossSigningSignature = struct {
    key_id: []u8,
    signature: []u8,

    fn deinit(self: CrossSigningSignature, allocator: std.mem.Allocator) void {
        allocator.free(self.key_id);
        allocator.free(self.signature);
    }
};

const OutboundOlmMutation = struct {
    sender_key: []u8,
    previous_session_id: ?[]u8,
    previous_pickle: ?[]u8,
    previous_dirty: bool,

    fn deinit(self: OutboundOlmMutation, allocator: std.mem.Allocator) void {
        allocator.free(self.sender_key);
        if (self.previous_session_id) |value| allocator.free(value);
        if (self.previous_pickle) |value| allocator.free(value);
    }
};

const RoomKeyBackupUploadInput = struct {
    room_id: []const u8,
    session_id: []const u8,
    session_key: []const u8,
    sender_key: []const u8,
    sender_signing_key: []const u8,
    first_message_index: u32,
    is_verified: bool,
    forwarded_count: u32,
};

pub const KeyManager = struct {
    allocator: std.mem.Allocator,
    store: *store_mod.MatrixStore,
    client: *client_mod.MatrixClient,
    device_id: []const u8,
    server_name: []const u8,
    account: ?olm.OlmAccount,
    identity_key: ?[]u8,
    signing_key: ?[]u8,
    session_cache: sessions.SessionCache,
    pending_a2d: std.ArrayListUnmanaged(PendingA2DEvent),

    pub fn init(
        allocator: std.mem.Allocator,
        store: *store_mod.MatrixStore,
        client: *client_mod.MatrixClient,
        device_id: []const u8,
        server_name: []const u8,
    ) !KeyManager {
        return .{
            .allocator = allocator,
            .store = store,
            .client = client,
            .device_id = device_id,
            .server_name = server_name,
            .account = null,
            .identity_key = null,
            .signing_key = null,
            .session_cache = sessions.SessionCache.init(allocator),
            .pending_a2d = .empty,
        };
    }

    pub fn deinit(self: *KeyManager) void {
        if (self.account) |account| {
            account.deinit(self.allocator);
            self.account = null;
        }
        if (self.identity_key) |identity_key| {
            self.allocator.free(identity_key);
            self.identity_key = null;
        }
        if (self.signing_key) |signing_key| {
            self.allocator.free(signing_key);
            self.signing_key = null;
        }
        self.session_cache.deinit();
        for (self.pending_a2d.items) |event| event.deinit(self.allocator);
        self.pending_a2d.deinit(self.allocator);
    }

    pub fn loadFromStore(self: *KeyManager) !void {
        const pickle_key = self.derivePickleKey();
        var restored_cache = sessions.SessionCache.init(self.allocator);
        errdefer restored_cache.deinit();
        var restored_account = false;

        if (try self.store.loadOlmAccount(self.allocator)) |row| {
            defer row.deinit(self.allocator);

            const account = try olm.OlmAccount.fromPickle(self.allocator, row.pickle, &pickle_key);
            errdefer account.deinit(self.allocator);

            const identity_key = try self.allocator.dupe(u8, row.identity_key);
            errdefer self.allocator.free(identity_key);
            const signing_key = try self.allocator.dupe(u8, row.signing_key);
            errdefer self.allocator.free(signing_key);

            self.replaceLoadedState(account, identity_key, signing_key);
            restored_account = true;
        } else {
            try self.store.recordRecoveryNeeded("missing olm account");
            const account = try olm.OlmAccount.init(self.allocator);
            errdefer account.deinit(self.allocator);

            const keys_json = try account.identityKeys(self.allocator);
            defer self.allocator.free(keys_json);

            const identity_key = try self.allocator.dupe(u8, olm.extractCurve25519Key(keys_json));
            errdefer self.allocator.free(identity_key);
            const signing_key = try self.allocator.dupe(u8, try extractEd25519Key(keys_json));
            errdefer self.allocator.free(signing_key);

            const pickled_account = try account.pickle(self.allocator, &pickle_key);
            defer self.allocator.free(pickled_account);
            try self.store.saveOlmAccount(pickled_account, identity_key, signing_key);

            self.replaceLoadedState(account, identity_key, signing_key);
        }

        if (!restored_account) {
            self.session_cache.deinit();
            self.session_cache = restored_cache;
            return;
        }

        const rows = try self.store.listOlmSessions(self.allocator);
        defer {
            for (rows) |row| row.deinit(self.allocator);
            self.allocator.free(rows);
        }

        for (rows) |row| {
            const session = try olm.OlmSession.fromPickle(self.allocator, row.pickle, &pickle_key);
            errdefer session.deinit(self.allocator);
            try restored_cache.putRestored(row.sender_key, row.session_id, session);
        }

        const pending_rows = try self.store.listPendingOlmSessions(self.allocator);
        defer {
            for (pending_rows) |row| row.deinit(self.allocator);
            self.allocator.free(pending_rows);
        }

        for (pending_rows) |row| {
            const session = try olm.OlmSession.fromPickle(self.allocator, row.pickle, &pickle_key);
            errdefer session.deinit(self.allocator);
            try restored_cache.putRestored(row.sender_key, row.session_id, session);
            restored_cache.getEntry(row.sender_key).?.dirty = true;
        }

        self.session_cache.deinit();
        self.session_cache = restored_cache;
    }

    pub fn importLegacyOlmAccountIfPresent(self: *KeyManager, pickle_path: []const u8) !bool {
        if (try self.store.loadOlmAccount(self.allocator)) |row| {
            row.deinit(self.allocator);
            return false;
        }

        const pickled = std_compat.fs.cwd().readFileAlloc(self.allocator, pickle_path, 64 * 1024) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };
        defer self.allocator.free(pickled);

        const account = olm.OlmAccount.fromPickle(self.allocator, pickled, LEGACY_OLM_PICKLE_KEY) catch |err| {
            log.warn("legacy olm pickle import failed for {s}: {}", .{ pickle_path, err });
            return false;
        };
        defer account.deinit(self.allocator);

        const keys_json = try account.identityKeys(self.allocator);
        defer self.allocator.free(keys_json);

        const identity_key = try self.allocator.dupe(u8, olm.extractCurve25519Key(keys_json));
        defer self.allocator.free(identity_key);
        const signing_key = try self.allocator.dupe(u8, try extractEd25519Key(keys_json));
        defer self.allocator.free(signing_key);

        const pickle_key = self.derivePickleKey();
        const pickled_account = try account.pickle(self.allocator, &pickle_key);
        defer self.allocator.free(pickled_account);
        try self.store.saveOlmAccount(pickled_account, identity_key, signing_key);
        self.store.recordRecoveryRestore() catch |err| {
            log.warn("legacy olm account restore marker update failed for {s}: {}", .{ pickle_path, err });
        };
        return true;
    }

    pub fn persistToStore(self: *KeyManager) !void {
        const account = self.account orelse return KeyManagerError.AccountNotLoaded;
        const identity_key = self.identity_key orelse return KeyManagerError.IdentityKeyNotLoaded;
        const signing_key = self.signing_key orelse return KeyManagerError.SigningKeyNotLoaded;
        const pickle_key = self.derivePickleKey();

        const pickled_account = try account.pickle(self.allocator, &pickle_key);
        defer self.allocator.free(pickled_account);
        try self.store.saveOlmAccount(pickled_account, identity_key, signing_key);

        for (self.session_cache.entries.items) |*entry| {
            if (!entry.dirty) continue;

            const pickled_session = try entry.session.pickle(self.allocator, &pickle_key);
            defer self.allocator.free(pickled_session);

            try self.store.persistOlmSessionDurably(entry.session_id, entry.sender_key, pickled_session);
            entry.dirty = false;
        }
    }

    pub fn generateA2DVirtualRoomID(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_device_id: []const u8,
    ) ![]u8 {
        return std.fmt.allocPrint(allocator, "!a2d_{s}_{s}:{s}", .{
            self.device_id,
            sender_device_id,
            self.server_name,
        });
    }

    pub fn replenishOTK(self: *KeyManager, otk_counts: client_mod.OtkCounts) !void {
        const account = self.account orelse return KeyManagerError.AccountNotLoaded;
        const identity_key = self.identity_key orelse return KeyManagerError.IdentityKeyNotLoaded;
        const signing_key = self.signing_key orelse return KeyManagerError.SigningKeyNotLoaded;

        const current_count = otk_counts.signed_curve25519 orelse return;
        if (current_count >= OTK_REPLENISH_THRESHOLD) return;

        const needed_count = OTK_REPLENISH_COUNT - @as(usize, current_count);
        if (needed_count == 0) return;

        const whoami = try self.client.whoami();
        defer whoami.deinit(self.allocator);

        try account.generateOneTimeKeys(self.allocator, needed_count);

        const existing_cross_signatures = try fetchExistingCrossSigningSignatures(
            self.allocator,
            self.client,
            whoami.user_id,
            self.device_id,
        );
        defer {
            for (existing_cross_signatures) |entry| entry.deinit(self.allocator);
            self.allocator.free(existing_cross_signatures);
        }

        const device_keys_json = try buildSignedDeviceKeysJson(
            self.allocator,
            account,
            whoami.user_id,
            self.device_id,
            identity_key,
            signing_key,
            existing_cross_signatures,
        );
        defer self.allocator.free(device_keys_json);

        const raw_one_time_keys = try account.oneTimeKeys(self.allocator);
        defer self.allocator.free(raw_one_time_keys);
        const one_time_keys_json = try buildSignedOneTimeKeysJson(
            self.allocator,
            account,
            whoami.user_id,
            self.device_id,
            raw_one_time_keys,
        );
        defer self.allocator.free(one_time_keys_json);

        try self.client.uploadKeys(device_keys_json, one_time_keys_json);
        account.markOneTimeKeysAsPublished();
        try self.persistToStore();
    }

    pub fn olmDecryptToDevice(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_key: []const u8,
        ciphertext_json: []const u8,
    ) ![]u8 {
        const account = self.account orelse return KeyManagerError.AccountNotLoaded;
        const identity_key = self.identity_key orelse return KeyManagerError.IdentityKeyNotLoaded;

        const parsed_cipher = try parseOlmCiphertext(self.allocator, ciphertext_json, identity_key);
        defer self.allocator.free(parsed_cipher.sender_key);
        if (!std.mem.eql(u8, parsed_cipher.sender_key, sender_key)) return error.SenderKeyMismatch;

        const plaintext = try self.session_cache.decryptToDevice(account, sender_key, .{
            .msg_type = parsed_cipher.msg_type,
            .body = parsed_cipher.body,
        });
        defer self.allocator.free(plaintext);

        try self.persistToStore();
        return allocator.dupe(u8, plaintext);
    }

    pub fn storeMegolmInboundFromRoomKey(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_device_id: []const u8,
        sender_key: []const u8,
        room_key_content_json: []const u8,
    ) !StoredKeyInfo {
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, room_key_content_json, .{});
        defer parsed.deinit();

        const root = parsed.value.object;
        const content = if (root.get("content")) |value| value else parsed.value;
        const content_obj = content.object;

        const room_id = (content_obj.get("room_id") orelse return error.MissingRoomId).string;
        const session_id = (content_obj.get("session_id") orelse return error.MissingSessionId).string;
        const session_key = (content_obj.get("session_key") orelse return error.MissingSessionKey).string;

        if (std.mem.startsWith(u8, room_id, "!a2d_")) {
            const expected_room_id = try self.generateA2DVirtualRoomID(allocator, sender_device_id);
            defer allocator.free(expected_room_id);
            if (!std.mem.eql(u8, room_id, expected_room_id)) return error.RoomIdMismatch;
        }

        const inbound = try megolm.MegolmInboundSession.initFromKey(self.allocator, session_key);
        defer inbound.deinit(self.allocator);

        const pickle_key = self.derivePickleKey();
        const pickled = try inbound.pickle(self.allocator, &pickle_key);
        defer self.allocator.free(pickled);

        const signing_key = if (content_obj.get("signing_key")) |value| value.string else "";
        try self.store.saveMegolmInbound(
            session_id,
            room_id,
            sender_key,
            signing_key,
            pickled,
            0,
            std.mem.startsWith(u8, room_id, "!a2d_"),
        );

        return .{
            .room_id = try allocator.dupe(u8, room_id),
            .session_id = try allocator.dupe(u8, session_id),
            .sender_key = try allocator.dupe(u8, sender_key),
        };
    }

    pub fn retryPendingA2D(
        self: *KeyManager,
        sender_key: []const u8,
        session_id: []const u8,
    ) ![]PendingA2DEvent {
        var match_count: usize = 0;
        for (self.pending_a2d.items) |event| {
            if (std.mem.eql(u8, event.sender_key, sender_key) and
                std.mem.eql(u8, event.session_id, session_id))
            {
                match_count += 1;
            }
        }

        const drained = try self.allocator.alloc(PendingA2DEvent, match_count);
        errdefer self.allocator.free(drained);

        var kept_len: usize = 0;
        var drained_len: usize = 0;
        for (self.pending_a2d.items, 0..) |event, read_index| {
            if (std.mem.eql(u8, event.sender_key, sender_key) and
                std.mem.eql(u8, event.session_id, session_id))
            {
                drained[drained_len] = event;
                drained_len += 1;
            } else {
                if (kept_len != read_index) self.pending_a2d.items[kept_len] = event;
                kept_len += 1;
            }
        }

        self.pending_a2d.items.len = kept_len;
        return drained;
    }

    pub fn queuePendingA2D(
        self: *KeyManager,
        sender_key: []const u8,
        session_id: []const u8,
        sender: []const u8,
        sender_device: []const u8,
        content_json: []const u8,
    ) !void {
        var pending_event = PendingA2DEvent{
            .sender_key = try self.allocator.dupe(u8, sender_key),
            .session_id = undefined,
            .sender = undefined,
            .sender_device = undefined,
            .content_json = undefined,
        };
        errdefer self.allocator.free(pending_event.sender_key);

        pending_event.session_id = try self.allocator.dupe(u8, session_id);
        errdefer self.allocator.free(pending_event.session_id);

        pending_event.sender = try self.allocator.dupe(u8, sender);
        errdefer self.allocator.free(pending_event.sender);

        pending_event.sender_device = try self.allocator.dupe(u8, sender_device);
        errdefer self.allocator.free(pending_event.sender_device);

        pending_event.content_json = try self.allocator.dupe(u8, content_json);
        errdefer self.allocator.free(pending_event.content_json);

        try self.pending_a2d.append(self.allocator, pending_event);
    }

    pub fn freeRetriedPendingA2D(
        self: *KeyManager,
        events: []PendingA2DEvent,
    ) void {
        for (events) |event| event.deinit(self.allocator);
        self.allocator.free(events);
    }

    pub fn megolmDecryptA2D(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_device_id: []const u8,
        session_id: []const u8,
        sender_key: []const u8,
        ciphertext: []const u8,
    ) !?[]u8 {
        const row = (try self.store.loadMegolmInbound(self.allocator, session_id)) orelse return null;
        defer row.deinit(self.allocator);

        if (!row.is_a2d) return null;
        if (row.sender_key.len != 0 and !std.mem.eql(u8, row.sender_key, sender_key)) {
            return error.SenderKeyMismatch;
        }
        if (sender_device_id.len != 0) {
            const room_id = try self.generateA2DVirtualRoomID(allocator, sender_device_id);
            defer allocator.free(room_id);
            if (!std.mem.eql(u8, row.room_id, room_id)) return null;
        }

        const pickle_key = self.derivePickleKey();
        const inbound = try megolm.MegolmInboundSession.fromPickle(self.allocator, row.pickle, &pickle_key);
        defer inbound.deinit(self.allocator);

        const plaintext = try inbound.decrypt(allocator, ciphertext);
        errdefer allocator.free(plaintext);

        const repickled = try inbound.pickle(self.allocator, &pickle_key);
        defer self.allocator.free(repickled);

        try self.store.saveMegolmInbound(
            session_id,
            row.room_id,
            sender_key,
            row.signing_key,
            repickled,
            0,
            true,
        );

        return plaintext;
    }

    pub fn megolmDecryptRoomEvent(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        room_id: []const u8,
        session_id: []const u8,
        sender_key: []const u8,
        ciphertext: []const u8,
    ) !?[]u8 {
        const row = (try self.store.loadMegolmInbound(self.allocator, session_id)) orelse return null;
        defer row.deinit(self.allocator);

        if (row.is_a2d) return null;
        if (!std.mem.eql(u8, row.room_id, room_id)) return null;
        if (row.sender_key.len != 0 and !std.mem.eql(u8, row.sender_key, sender_key)) {
            return error.SenderKeyMismatch;
        }

        const pickle_key = self.derivePickleKey();
        const inbound = try megolm.MegolmInboundSession.fromPickle(self.allocator, row.pickle, &pickle_key);
        defer inbound.deinit(self.allocator);

        const plaintext = try inbound.decrypt(allocator, ciphertext);
        errdefer allocator.free(plaintext);

        const repickled = try inbound.pickle(self.allocator, &pickle_key);
        defer self.allocator.free(repickled);

        try self.store.saveMegolmInbound(
            session_id,
            row.room_id,
            sender_key,
            row.signing_key,
            repickled,
            0,
            false,
        );

        return plaintext;
    }

    pub fn refreshDeviceKeysForUser(self: *KeyManager, allocator: std.mem.Allocator, user_id: []const u8) !void {
        const user_ids = [_][]const u8{user_id};
        try self.refreshDeviceKeysForUsers(allocator, user_ids[0..]);
    }

    pub fn refreshDeviceKeysForUsers(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        user_ids: []const []const u8,
    ) !void {
        if (user_ids.len == 0) return;

        var query_body: std.ArrayListUnmanaged(u8) = .empty;
        defer query_body.deinit(allocator);
        var writer = query_body.writer(allocator);
        try writer.writeByte('{');
        for (user_ids, 0..) |user_id, index| {
            if (index != 0) try writer.writeByte(',');
            try writer.print("{f}:[]", .{std.json.fmt(user_id, .{})});
        }
        try writer.writeByte('}');

        const response_body = try self.client.queryKeys(query_body.items);
        defer self.allocator.free(response_body);

        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, response_body, .{});
        defer parsed.deinit();

        for (user_ids) |user_id| {
            const refreshed = try parseQueriedDeviceKeysFromRoot(allocator, parsed.value.object, user_id);
            defer {
                for (refreshed) |entry| entry.deinit(allocator);
                allocator.free(refreshed);
            }

            try self.store.deleteDeviceKeysForUser(user_id);
            for (refreshed) |entry| {
                try self.store.saveDeviceKey(
                    user_id,
                    entry.device_id,
                    entry.identity_key,
                    entry.signing_key,
                    entry.keys_json,
                    entry.verified,
                );
            }
        }
    }

    pub fn sendEncryptedToUserDevices(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        target_user_id: []const u8,
        target_device_id: ?[]const u8,
        event_type: []const u8,
        content_json: []const u8,
        txn_id: []const u8,
    ) !void {
        if (std.mem.eql(u8, event_type, "io.unseal.a2d")) {
            return self.sendEncryptedA2DToUserDevices(
                allocator,
                sender_user_id,
                target_user_id,
                target_device_id,
                content_json,
                txn_id,
            );
        }

        return self.sendEncryptedOlmToUserDevices(
            allocator,
            sender_user_id,
            target_user_id,
            target_device_id,
            event_type,
            content_json,
            txn_id,
        );
    }

    pub fn requestRoomKeyRepair(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        target_user_id: []const u8,
        target_device_id: []const u8,
        room_id: []const u8,
        sender_key: []const u8,
        session_id: []const u8,
        request_id: []const u8,
    ) !void {
        const body = try std.fmt.allocPrint(
            allocator,
            "{{\"action\":\"request\",\"body\":{{\"room_id\":{f},\"sender_key\":{f},\"session_id\":{f},\"algorithm\":\"m.megolm.v1.aes-sha2\"}},\"requesting_device_id\":{f},\"request_id\":{f}}}",
            .{
                std.json.fmt(room_id, .{}),
                std.json.fmt(sender_key, .{}),
                std.json.fmt(session_id, .{}),
                std.json.fmt(self.device_id, .{}),
                std.json.fmt(request_id, .{}),
            },
        );
        defer allocator.free(body);
        const messages_json = try std.fmt.allocPrint(
            allocator,
            "{{{f}:{{{f}:{s}}}}}",
            .{
                std.json.fmt(target_user_id, .{}),
                std.json.fmt(target_device_id, .{}),
                body,
            },
        );
        defer allocator.free(messages_json);

        try self.client.sendToDevice("m.room_key_request", request_id, messages_json);
    }

    fn sendEncryptedOlmToUserDevices(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        target_user_id: []const u8,
        target_device_id: ?[]const u8,
        event_type: []const u8,
        content_json: []const u8,
        txn_id: []const u8,
    ) !void {
        const account = self.account orelse return KeyManagerError.AccountNotLoaded;
        const our_identity_key = self.identity_key orelse return KeyManagerError.IdentityKeyNotLoaded;
        const our_signing_key = self.signing_key orelse return KeyManagerError.SigningKeyNotLoaded;

        const devices = try self.loadTargetDevices(allocator, target_user_id, target_device_id);
        defer {
            for (devices) |entry| entry.deinit(allocator);
            allocator.free(devices);
        }

        var messages_json: std.ArrayListUnmanaged(u8) = .empty;
        defer messages_json.deinit(allocator);
        var writer = messages_json.writer(allocator);

        try writer.print("{{{f}:{{", .{std.json.fmt(target_user_id, .{})});

        var first_device = true;
        var sent_count: usize = 0;
        var mutations: std.ArrayListUnmanaged(OutboundOlmMutation) = .empty;
        defer {
            for (mutations.items) |mutation| mutation.deinit(self.allocator);
            mutations.deinit(self.allocator);
        }

        errdefer self.rollbackOutboundOlmMutations(mutations.items);

        const pickle_key = self.derivePickleKey();

        for (devices) |device| {
            if (std.mem.eql(u8, sender_user_id, target_user_id) and std.mem.eql(u8, device.device_id, self.device_id)) {
                continue;
            }

            try self.ensureOutboundSession(allocator, account, target_user_id, device.device_id, device.identity_key);
            const entry = self.session_cache.getEntry(device.identity_key) orelse return KeyManagerError.MissingSession;

            const mutation = try snapshotOutboundOlmMutation(
                self.allocator,
                &pickle_key,
                device.identity_key,
                entry,
            );
            errdefer mutation.deinit(self.allocator);

            const plaintext = try buildOlmInnerEventJson(
                allocator,
                sender_user_id,
                self.device_id,
                target_user_id,
                device.signing_key,
                our_signing_key,
                event_type,
                content_json,
            );
            defer allocator.free(plaintext);

            const ciphertext = try entry.session.encrypt(self.allocator, plaintext);
            defer self.allocator.free(ciphertext.body);
            entry.dirty = true;

            const staged_pickle = try entry.session.pickle(self.allocator, &pickle_key);
            defer self.allocator.free(staged_pickle);
            try self.store.stagePendingOlmSession(entry.session_id, entry.sender_key, staged_pickle);

            try mutations.append(self.allocator, mutation);

            const encrypted_content = try buildOlmEncryptedContentJson(
                allocator,
                our_identity_key,
                device.identity_key,
                ciphertext,
            );
            defer allocator.free(encrypted_content);

            if (!first_device) try writer.writeByte(',');
            first_device = false;
            sent_count += 1;
            try writer.print("{f}:{s}", .{
                std.json.fmt(device.device_id, .{}),
                encrypted_content,
            });
        }

        if (sent_count == 0) return KeyManagerError.NoTargetDevices;

        try writer.writeAll("}}");
        const owned_messages_json = try messages_json.toOwnedSlice(allocator);
        defer allocator.free(owned_messages_json);

        try self.client.sendToDevice("m.room.encrypted", txn_id, owned_messages_json);
        self.persistToStore() catch |err| {
            log.warn("persist outbound sessions after send failed: {}", .{err});
        };
    }

    fn sendEncryptedA2DToUserDevices(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        target_user_id: []const u8,
        target_device_id: ?[]const u8,
        content_json: []const u8,
        txn_id: []const u8,
    ) !void {
        const signing_key = self.signing_key orelse return KeyManagerError.SigningKeyNotLoaded;
        const identity_key = self.identity_key orelse return KeyManagerError.IdentityKeyNotLoaded;

        const devices = try self.loadTargetDevices(allocator, target_user_id, target_device_id);
        defer {
            for (devices) |entry| entry.deinit(allocator);
            allocator.free(devices);
        }

        var messages_json: std.ArrayListUnmanaged(u8) = .empty;
        defer messages_json.deinit(allocator);
        var writer = messages_json.writer(allocator);
        try writer.print("{{{f}:{{", .{std.json.fmt(target_user_id, .{})});

        var first_device = true;
        var sent_count: usize = 0;

        for (devices) |device| {
            if (std.mem.eql(u8, sender_user_id, target_user_id) and std.mem.eql(u8, device.device_id, self.device_id)) {
                continue;
            }

            const virtual_room_id = try buildA2DVirtualRoomIDForSend(allocator, self.device_id, device.device_id, self.server_name);
            defer allocator.free(virtual_room_id);

            var outbound = try self.loadOrCreateOutboundMegolm(allocator, virtual_room_id);
            defer outbound.session.deinit(self.allocator);
            defer allocator.free(outbound.session_id);

            if (outbound.is_new) {
                const session_key = try outbound.session.getSessionKey(allocator);
                defer allocator.free(session_key);

                const room_key_content = try buildRoomKeyContentJson(
                    allocator,
                    virtual_room_id,
                    outbound.session_id,
                    session_key,
                    signing_key,
                );
                defer allocator.free(room_key_content);

                const key_txn_id = try std.fmt.allocPrint(allocator, "{s}-key-{s}", .{ txn_id, device.device_id });
                defer allocator.free(key_txn_id);

                try self.sendEncryptedOlmToUserDevices(
                    allocator,
                    sender_user_id,
                    target_user_id,
                    device.device_id,
                    "m.room_key",
                    room_key_content,
                    key_txn_id,
                );
            }

            const plaintext = try buildMegolmA2DPlaintextEventJson(
                allocator,
                virtual_room_id,
                "io.unseal.a2d",
                content_json,
            );
            defer allocator.free(plaintext);

            const ciphertext = try outbound.session.encrypt(allocator, plaintext);
            defer allocator.free(ciphertext);

            const pickle_key = self.derivePickleKey();
            const pickled = try outbound.session.pickle(self.allocator, &pickle_key);
            defer self.allocator.free(pickled);
            const message_index = outbound.session.getMessageIndex();
            try self.store.saveMegolmOutbound(
                virtual_room_id,
                outbound.session_id,
                pickled,
                message_index,
                outbound.created_at,
                true,
                outbound.rotation_messages,
                outbound.rotation_ms,
            );

            const encrypted_content = try buildMegolmEncryptedA2DContentJson(
                allocator,
                identity_key,
                self.device_id,
                outbound.session_id,
                ciphertext,
            );
            defer allocator.free(encrypted_content);

            if (!first_device) try writer.writeByte(',');
            first_device = false;
            sent_count += 1;
            try writer.print("{f}:{s}", .{
                std.json.fmt(device.device_id, .{}),
                encrypted_content,
            });
        }

        if (sent_count == 0) return KeyManagerError.NoTargetDevices;

        try writer.writeAll("}}");
        const owned_messages_json = try messages_json.toOwnedSlice(allocator);
        defer allocator.free(owned_messages_json);

        try self.client.sendToDevice("io.unseal.a2d", txn_id, owned_messages_json);
        self.persistToStore() catch |err| {
            log.warn("persist outbound a2d sessions after send failed: {}", .{err});
        };
    }

    pub fn sendRoomEvent(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        room_id: []const u8,
        event_type: []const u8,
        content_json: []const u8,
        txn_id: []const u8,
    ) ![]u8 {
        const room_state = try self.store.loadRoomState(allocator, room_id, "m.room.encryption", "");
        defer if (room_state) |*row| row.deinit(allocator);

        const state_algorithm = if (room_state) |state|
            extractMegolmAlgorithm(allocator, state.content_json) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => null,
            }
        else
            null;
        defer if (state_algorithm) |value| allocator.free(value);

        const room_algorithm = try self.store.loadRoomEncryptionAlgorithm(allocator, room_id);
        defer if (room_algorithm) |value| allocator.free(value);

        const state_uses_megolm = state_algorithm != null and std.mem.eql(u8, state_algorithm.?, "m.megolm.v1.aes-sha2");
        const room_uses_megolm = room_algorithm != null and std.mem.eql(u8, room_algorithm.?, "m.megolm.v1.aes-sha2");
        if (!state_uses_megolm and !room_uses_megolm) {
            return self.client.sendRoomEvent(room_id, event_type, content_json, txn_id);
        }

        const signing_key = self.signing_key orelse return KeyManagerError.SigningKeyNotLoaded;
        const identity_key = self.identity_key orelse return KeyManagerError.IdentityKeyNotLoaded;

        var outbound = try self.loadOrCreateOutboundMegolm(allocator, room_id);
        defer outbound.session.deinit(self.allocator);
        defer allocator.free(outbound.session_id);

        try self.shareRoomKeyToJoinedMembers(
            allocator,
            sender_user_id,
            room_id,
            outbound.session_id,
            &outbound.session,
            signing_key,
            txn_id,
        );

        const plaintext = try buildMegolmPlaintextEventJson(
            allocator,
            sender_user_id,
            self.device_id,
            signing_key,
            room_id,
            event_type,
            content_json,
        );
        defer allocator.free(plaintext);

        const first_message_index = outbound.session.getMessageIndex();
        const session_key_for_backup = outbound.session.getSessionKey(allocator) catch |err| blk: {
            self.recordRoomKeyBackupUploadError(err);
            log.warn("room key backup upload failed: {}", .{err});
            break :blk null;
        };
        defer if (session_key_for_backup) |value| allocator.free(value);

        const ciphertext = try outbound.session.encrypt(allocator, plaintext);
        defer allocator.free(ciphertext);

        const pickle_key = self.derivePickleKey();
        const pickled = try outbound.session.pickle(self.allocator, &pickle_key);
        defer self.allocator.free(pickled);
        const message_index = outbound.session.getMessageIndex();
        try self.store.saveMegolmOutbound(
            room_id,
            outbound.session_id,
            pickled,
            message_index,
            outbound.created_at,
            false,
            outbound.rotation_messages,
            outbound.rotation_ms,
        );

        const encrypted_content = try buildMegolmEncryptedRoomContentJson(
            allocator,
            identity_key,
            outbound.session_id,
            ciphertext,
        );
        defer allocator.free(encrypted_content);

        const event_id = try self.client.sendRoomEvent(room_id, "m.room.encrypted", encrypted_content, txn_id);

        const backup_session_key = session_key_for_backup orelse return event_id;
        self.uploadOutboundSessionToRoomKeyBackup(allocator, .{
            .room_id = room_id,
            .session_id = outbound.session_id,
            .session_key = backup_session_key,
            .sender_key = identity_key,
            .sender_signing_key = signing_key,
            .first_message_index = first_message_index,
            .is_verified = false,
            .forwarded_count = 0,
        }) catch |err| {
            self.recordRoomKeyBackupUploadError(err);
            log.warn("room key backup upload failed: {}", .{err});
        };

        return event_id;
    }

    fn uploadOutboundSessionToRoomKeyBackup(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        input: RoomKeyBackupUploadInput,
    ) !void {
        const local_status = try self.store.loadRoomKeyBackupStatus(allocator);
        defer local_status.deinit(allocator);

        if (!local_status.enabled or !local_status.trusted or local_status.version == null or local_status.public_key == null) {
            return error.MissingTrustedRoomKeyBackup;
        }

        const version_body = try self.client.getRoomKeyBackupVersion();
        defer self.client.allocator.free(version_body);

        const backup = try room_key_backup.parseBackupVersion(allocator, version_body, false);
        defer backup.deinit(allocator);

        const trusted_version = local_status.version.?;
        const trusted_public_key = local_status.public_key.?;

        if (!std.mem.eql(u8, backup.version, trusted_version)) {
            return error.RoomKeyBackupVersionMismatch;
        }
        if (!std.mem.eql(u8, backup.public_key, trusted_public_key)) {
            return error.RoomKeyBackupPublicKeyMismatch;
        }
        if (try self.store.hasRoomKeyBackupUpload(input.room_id, input.session_id, trusted_version)) return;

        const backup_payload = try room_key_backup.buildKeyBackupDataJson(allocator, .{
            .backup_public_key = trusted_public_key,
            .room_id = input.room_id,
            .session_id = input.session_id,
            .session_key = input.session_key,
            .sender_key = input.sender_key,
            .sender_signing_key = input.sender_signing_key,
            .first_message_index = input.first_message_index,
            .is_verified = input.is_verified,
            .forwarded_count = input.forwarded_count,
        });
        defer allocator.free(backup_payload);

        const response_body = try self.client.putRoomKeyBackupKey(
            input.room_id,
            input.session_id,
            trusted_version,
            backup_payload,
        );
        defer self.client.allocator.free(response_body);

        try self.store.recordRoomKeyBackupUpload(input.room_id, input.session_id, trusted_version);
    }

    fn recordRoomKeyBackupUploadError(self: *KeyManager, err: anyerror) void {
        const error_name = @errorName(err);
        const status = self.store.loadRoomKeyBackupStatus(self.allocator) catch {
            self.store.recordRoomKeyBackupStatus(.{
                .version = null,
                .public_key = null,
                .trusted = false,
                .enabled = false,
                .last_error = error_name,
            }) catch {};
            return;
        };
        defer status.deinit(self.allocator);

        self.store.recordRoomKeyBackupStatus(.{
            .version = status.version,
            .public_key = status.public_key,
            .trusted = status.trusted,
            .enabled = status.enabled,
            .last_error = error_name,
        }) catch {};
    }

    fn shareRoomKeyToJoinedMembers(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        room_id: []const u8,
        session_id: []const u8,
        outbound_session: *megolm.MegolmOutboundSession,
        signing_key: []const u8,
        txn_id: []const u8,
    ) !void {
        const session_key = try outbound_session.getSessionKey(allocator);
        defer allocator.free(session_key);
        const room_key_content = try buildRoomKeyContentJson(
            allocator,
            room_id,
            session_id,
            session_key,
            signing_key,
        );
        defer allocator.free(room_key_content);

        const members = try self.store.getRoomMembers(allocator, room_id);
        defer {
            for (members) |*member| member.deinit(allocator);
            allocator.free(members);
        }

        var share_index: usize = 0;
        for (members) |member| {
            if (!std.mem.eql(u8, member.membership, "join")) continue;

            const key_txn_id = try std.fmt.allocPrint(allocator, "{s}-key-{d}", .{ txn_id, share_index });
            defer allocator.free(key_txn_id);
            share_index += 1;

            self.sendEncryptedToUserDevices(
                allocator,
                sender_user_id,
                member.user_id,
                null,
                "m.room_key",
                room_key_content,
                key_txn_id,
            ) catch |err| switch (err) {
                KeyManagerError.NoTargetDevices,
                KeyManagerError.MissingOneTimeKey,
                KeyManagerError.MissingOneTimeKeys,
                => {
                    if (!std.mem.eql(u8, member.user_id, sender_user_id)) return err;
                },
                else => return err,
            };
        }
    }

    fn rollbackOutboundOlmMutations(self: *KeyManager, mutations: []const OutboundOlmMutation) void {
        const pickle_key = self.derivePickleKey();

        for (mutations) |mutation| {
            self.store.clearPendingOlmSession(mutation.sender_key) catch {};

            if (mutation.previous_pickle) |pickle| {
                const restored_session = olm.OlmSession.fromPickle(self.allocator, pickle, &pickle_key) catch continue;
                if (self.session_cache.getEntry(mutation.sender_key)) |entry| {
                    entry.session.deinit(self.allocator);
                    entry.session = restored_session;
                    if (mutation.previous_session_id) |session_id| {
                        const restored_session_id = self.allocator.dupe(u8, session_id) catch continue;
                        self.allocator.free(entry.session_id);
                        entry.session_id = restored_session_id;
                    }
                    entry.dirty = mutation.previous_dirty;
                } else {
                    restored_session.deinit(self.allocator);
                }
            } else {
                self.session_cache.remove(mutation.sender_key);
            }
        }
    }

    fn loadTargetDevices(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        user_id: []const u8,
        target_device_id: ?[]const u8,
    ) ![]store_mod.UserDeviceKeyRow {
        var devices = try self.store.listDeviceKeysForUser(allocator, user_id);
        if (!hasMatchingTargetDevice(devices, target_device_id)) {
            for (devices) |*entry| entry.deinit(allocator);
            allocator.free(devices);

            try self.refreshDeviceKeysForUser(allocator, user_id);
            devices = try self.store.listDeviceKeysForUser(allocator, user_id);
        }

        if (!hasMatchingTargetDevice(devices, target_device_id)) {
            for (devices) |*entry| entry.deinit(allocator);
            allocator.free(devices);
            return KeyManagerError.NoTargetDevices;
        }
        return devices;
    }

    fn ensureOutboundSession(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        account: olm.OlmAccount,
        user_id: []const u8,
        device_id: []const u8,
        identity_key: []const u8,
    ) !void {
        if (self.session_cache.getEntry(identity_key) != null) return;

        const claim_body = try std.fmt.allocPrint(
            allocator,
            "{{{f}:{{{f}:\"signed_curve25519\"}}}}",
            .{ std.json.fmt(user_id, .{}), std.json.fmt(device_id, .{}) },
        );
        defer allocator.free(claim_body);

        const response_body = try self.client.claimKeys(claim_body);
        defer self.allocator.free(response_body);

        const one_time_key = try parseClaimedOneTimeKey(allocator, response_body, user_id, device_id);
        defer allocator.free(one_time_key);

        const session = try olm.OlmSession.initOutbound(
            self.allocator,
            account,
            identity_key,
            one_time_key,
        );
        try self.session_cache.put(identity_key, session);
    }

    fn loadOrCreateOutboundMegolm(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        room_id: []const u8,
    ) !struct {
        session: megolm.MegolmOutboundSession,
        session_id: []u8,
        created_at: i64,
        rotation_messages: u32,
        rotation_ms: i64,
        is_new: bool,
    } {
        if (try self.store.loadMegolmOutbound(allocator, room_id)) |row| {
            defer row.deinit(allocator);
            const should_rotate = row.message_index >= row.rotation_messages or
                std_compat.time.milliTimestamp() - row.created_at >= row.rotation_ms;
            if (!should_rotate) {
                const pickle_key = self.derivePickleKey();
                const session = try megolm.MegolmOutboundSession.fromPickle(
                    self.allocator,
                    row.pickle,
                    &pickle_key,
                );
                return .{
                    .session = session,
                    .session_id = try allocator.dupe(u8, row.session_id),
                    .created_at = row.created_at,
                    .rotation_messages = row.rotation_messages,
                    .rotation_ms = row.rotation_ms,
                    .is_new = false,
                };
            }
        }

        const session = try megolm.MegolmOutboundSession.init(self.allocator);
        const session_id = try session.getSessionId(allocator);
        return .{
            .session = session,
            .session_id = session_id,
            .created_at = std_compat.time.milliTimestamp(),
            .rotation_messages = 100,
            .rotation_ms = 7 * 24 * 60 * 60 * 1000,
            .is_new = true,
        };
    }

    pub fn derivePickleKey(self: *const KeyManager) [32]u8 {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update("nullclaw.matrix.pickle.v1");
        hasher.update("\x00");
        hasher.update(self.client.base_url);
        hasher.update("\x00");
        hasher.update(self.device_id);
        hasher.update("\x00");
        hasher.update(self.server_name);

        var digest: [32]u8 = undefined;
        hasher.final(&digest);
        return digest;
    }

    fn replaceLoadedState(
        self: *KeyManager,
        new_account: olm.OlmAccount,
        new_identity_key: []u8,
        new_signing_key: []u8,
    ) void {
        self.clearLoadedState();
        self.account = new_account;
        self.identity_key = new_identity_key;
        self.signing_key = new_signing_key;
    }

    fn clearLoadedState(self: *KeyManager) void {
        if (self.account) |account| {
            account.deinit(self.allocator);
            self.account = null;
        }
        if (self.identity_key) |identity_key| {
            self.allocator.free(identity_key);
            self.identity_key = null;
        }
        if (self.signing_key) |signing_key| {
            self.allocator.free(signing_key);
            self.signing_key = null;
        }
    }
};

fn hasMatchingTargetDevice(devices: []const store_mod.UserDeviceKeyRow, target_device_id: ?[]const u8) bool {
    if (target_device_id == null) return devices.len > 0;

    for (devices) |device| {
        if (std.mem.eql(u8, device.device_id, target_device_id.?)) return true;
    }
    return false;
}

fn snapshotOutboundOlmMutation(
    allocator: std.mem.Allocator,
    pickle_key: *const [32]u8,
    sender_key: []const u8,
    entry: *sessions.SessionEntry,
) !OutboundOlmMutation {
    const previous_session_id = try allocator.dupe(u8, entry.session_id);
    errdefer allocator.free(previous_session_id);

    const previous_pickle = try entry.session.pickle(allocator, pickle_key);
    errdefer allocator.free(previous_pickle);

    return .{
        .sender_key = try allocator.dupe(u8, sender_key),
        .previous_session_id = previous_session_id,
        .previous_pickle = previous_pickle,
        .previous_dirty = entry.dirty,
    };
}

fn parseQueriedDeviceKeys(
    allocator: std.mem.Allocator,
    user_id: []const u8,
    response_body: []const u8,
) ![]RefreshedDeviceKey {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, response_body, .{});
    defer parsed.deinit();

    return parseQueriedDeviceKeysFromRoot(allocator, parsed.value.object, user_id);
}

fn parseQueriedDeviceKeysFromRoot(
    allocator: std.mem.Allocator,
    root: std.json.ObjectMap,
    user_id: []const u8,
) ![]RefreshedDeviceKey {
    const device_keys_value = root.get("device_keys") orelse return KeyManagerError.MissingDeviceKeys;
    if (device_keys_value != .object) return error.ExpectedJsonObject;

    var refreshed: std.ArrayListUnmanaged(RefreshedDeviceKey) = .empty;
    errdefer {
        for (refreshed.items) |entry| entry.deinit(allocator);
        refreshed.deinit(allocator);
    }

    const user_devices_value = device_keys_value.object.get(user_id) orelse return try refreshed.toOwnedSlice(allocator);
    if (user_devices_value != .object) return error.ExpectedJsonObject;

    var it = user_devices_value.object.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.* != .object) continue;
        const device_id = entry.key_ptr.*;
        const device_obj = entry.value_ptr.*.object;
        const keys_value = device_obj.get("keys") orelse return KeyManagerError.MissingKeysObject;
        if (keys_value != .object) return error.ExpectedJsonObject;

        const curve_field = try std.fmt.allocPrint(allocator, "curve25519:{s}", .{device_id});
        defer allocator.free(curve_field);
        const ed_field = try std.fmt.allocPrint(allocator, "ed25519:{s}", .{device_id});
        defer allocator.free(ed_field);

        const identity_key = switch (keys_value.object.get(curve_field) orelse return KeyManagerError.MissingIdentityKey) {
            .string => |value| try allocator.dupe(u8, value),
            else => return error.ExpectedJsonString,
        };
        errdefer allocator.free(identity_key);

        const signing_key = switch (keys_value.object.get(ed_field) orelse return KeyManagerError.MissingSigningKey) {
            .string => |value| try allocator.dupe(u8, value),
            else => return error.ExpectedJsonString,
        };
        errdefer allocator.free(signing_key);

        const keys_json = try std.json.Stringify.valueAlloc(allocator, entry.value_ptr.*, .{});
        errdefer allocator.free(keys_json);

        const verified = deviceHasCurrentCrossSigningSignature(root, device_obj, user_id, device_id);

        try refreshed.append(allocator, .{
            .device_id = try allocator.dupe(u8, device_id),
            .identity_key = identity_key,
            .signing_key = signing_key,
            .keys_json = keys_json,
            .verified = verified,
        });
    }

    return try refreshed.toOwnedSlice(allocator);
}

fn lookupCurrentSelfSigningKeyId(root: std.json.ObjectMap, user_id: []const u8) ?[]const u8 {
    const self_signing_keys_value = root.get("self_signing_keys") orelse return null;
    if (self_signing_keys_value != .object) return null;
    const user_self_signing_value = self_signing_keys_value.object.get(user_id) orelse return null;
    if (user_self_signing_value != .object) return null;
    const keys_value = user_self_signing_value.object.get("keys") orelse return null;
    if (keys_value != .object) return null;
    var it = keys_value.object.iterator();
    if (it.next()) |entry| return entry.key_ptr.*;
    return null;
}

fn deviceHasCurrentCrossSigningSignature(
    root: std.json.ObjectMap,
    device_obj: std.json.ObjectMap,
    user_id: []const u8,
    device_id: []const u8,
) bool {
    const current_self_signing_key_id = lookupCurrentSelfSigningKeyId(root, user_id) orelse return false;
    const signatures_value = device_obj.get("signatures") orelse return false;
    if (signatures_value != .object) return false;
    const user_sigs_value = signatures_value.object.get(user_id) orelse return false;
    if (user_sigs_value != .object) return false;
    _ = device_id;
    return user_sigs_value.object.contains(current_self_signing_key_id);
}

fn fetchExistingCrossSigningSignatures(
    allocator: std.mem.Allocator,
    client: *client_mod.MatrixClient,
    user_id: []const u8,
    device_id: []const u8,
) ![]CrossSigningSignature {
    const query_body = try std.fmt.allocPrint(allocator, "{{{f}:[]}}", .{std.json.fmt(user_id, .{})});
    defer allocator.free(query_body);

    const response_body = client.queryKeys(query_body) catch |err| switch (err) {
        error.QueryKeysFailed => return allocator.alloc(CrossSigningSignature, 0),
        else => return err,
    };
    defer allocator.free(response_body);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, response_body, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    const device_keys_value = root.get("device_keys") orelse return allocator.alloc(CrossSigningSignature, 0);
    if (device_keys_value != .object) return error.ExpectedJsonObject;
    const user_devices_value = device_keys_value.object.get(user_id) orelse return allocator.alloc(CrossSigningSignature, 0);
    if (user_devices_value != .object) return error.ExpectedJsonObject;
    const device_value = user_devices_value.object.get(device_id) orelse return allocator.alloc(CrossSigningSignature, 0);
    if (device_value != .object) return error.ExpectedJsonObject;

    const signatures_value = device_value.object.get("signatures") orelse return allocator.alloc(CrossSigningSignature, 0);
    if (signatures_value != .object) return error.ExpectedJsonObject;
    const user_sigs_value = signatures_value.object.get(user_id) orelse return allocator.alloc(CrossSigningSignature, 0);
    if (user_sigs_value != .object) return error.ExpectedJsonObject;

    var entries: std.ArrayListUnmanaged(CrossSigningSignature) = .empty;
    errdefer {
        for (entries.items) |entry| entry.deinit(allocator);
        entries.deinit(allocator);
    }

    var self_sig_key_buf: [128]u8 = undefined;
    const self_sig_key = try std.fmt.bufPrint(&self_sig_key_buf, "ed25519:{s}", .{device_id});

    var it = user_sigs_value.object.iterator();
    while (it.next()) |entry| {
        if (std.mem.eql(u8, entry.key_ptr.*, self_sig_key)) continue;
        const signature = switch (entry.value_ptr.*) {
            .string => |value| value,
            else => continue,
        };
        try entries.append(allocator, .{
            .key_id = try allocator.dupe(u8, entry.key_ptr.*),
            .signature = try allocator.dupe(u8, signature),
        });
    }

    return entries.toOwnedSlice(allocator);
}

fn parseClaimedOneTimeKey(
    allocator: std.mem.Allocator,
    response_body: []const u8,
    user_id: []const u8,
    device_id: []const u8,
) ![]u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, response_body, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    const one_time_keys_value = root.get("one_time_keys") orelse return KeyManagerError.MissingOneTimeKeys;
    if (one_time_keys_value != .object) return error.ExpectedJsonObject;
    const user_value = one_time_keys_value.object.get(user_id) orelse return KeyManagerError.MissingOneTimeKey;
    if (user_value != .object) return error.ExpectedJsonObject;
    const device_value = user_value.object.get(device_id) orelse return KeyManagerError.MissingOneTimeKey;
    if (device_value != .object) return error.ExpectedJsonObject;

    var it = device_value.object.iterator();
    while (it.next()) |entry| {
        switch (entry.value_ptr.*) {
            .string => |value| return allocator.dupe(u8, value),
            .object => |object| {
                const key_value = object.get("key") orelse continue;
                if (key_value != .string) return error.ExpectedJsonString;
                return allocator.dupe(u8, key_value.string);
            },
            else => continue,
        }
    }

    return KeyManagerError.MissingOneTimeKey;
}

fn buildOlmInnerEventJson(
    allocator: std.mem.Allocator,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    recipient_user_id: []const u8,
    recipient_signing_key: []const u8,
    sender_signing_key: []const u8,
    event_type: []const u8,
    content_json: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{{\"type\":{f},\"sender\":{f},\"sender_device\":{f},\"recipient\":{f},\"keys\":{{\"ed25519\":{f}}},\"recipient_keys\":{{\"ed25519\":{f}}},\"content\":{s}}}",
        .{
            std.json.fmt(event_type, .{}),
            std.json.fmt(sender_user_id, .{}),
            std.json.fmt(sender_device_id, .{}),
            std.json.fmt(recipient_user_id, .{}),
            std.json.fmt(sender_signing_key, .{}),
            std.json.fmt(recipient_signing_key, .{}),
            content_json,
        },
    );
}

fn buildOlmEncryptedContentJson(
    allocator: std.mem.Allocator,
    sender_key: []const u8,
    recipient_identity_key: []const u8,
    ciphertext: olm.CipherMessage,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{{\"algorithm\":\"m.olm.v1.curve25519-aes-sha2\",\"sender_key\":{f},\"ciphertext\":{{{f}:{{\"body\":{f},\"type\":{d}}}}}}}",
        .{
            std.json.fmt(sender_key, .{}),
            std.json.fmt(recipient_identity_key, .{}),
            std.json.fmt(ciphertext.body, .{}),
            @intFromEnum(ciphertext.msg_type),
        },
    );
}

fn extractMegolmAlgorithm(allocator: std.mem.Allocator, content_json: []const u8) !?[]u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, content_json, .{});
    defer parsed.deinit();
    const algorithm_value = parsed.value.object.get("algorithm") orelse return null;
    if (algorithm_value != .string) return error.ExpectedJsonString;
    return @as(?[]u8, try allocator.dupe(u8, algorithm_value.string));
}

fn buildRoomKeyContentJson(
    allocator: std.mem.Allocator,
    room_id: []const u8,
    session_id: []const u8,
    session_key: []const u8,
    signing_key: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"room_id\":{f},\"session_id\":{f},\"session_key\":{f},\"signing_key\":{f}}}",
        .{
            std.json.fmt(room_id, .{}),
            std.json.fmt(session_id, .{}),
            std.json.fmt(session_key, .{}),
            std.json.fmt(signing_key, .{}),
        },
    );
}

fn buildMegolmPlaintextEventJson(
    allocator: std.mem.Allocator,
    sender_user_id: []const u8,
    sender_device_id: []const u8,
    signing_key: []const u8,
    room_id: []const u8,
    event_type: []const u8,
    content_json: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{{\"room_id\":{f},\"type\":{f},\"sender\":{f},\"sender_device\":{f},\"keys\":{{\"ed25519\":{f}}},\"content\":{s}}}",
        .{
            std.json.fmt(room_id, .{}),
            std.json.fmt(event_type, .{}),
            std.json.fmt(sender_user_id, .{}),
            std.json.fmt(sender_device_id, .{}),
            std.json.fmt(signing_key, .{}),
            content_json,
        },
    );
}

fn buildMegolmA2DPlaintextEventJson(
    allocator: std.mem.Allocator,
    room_id: []const u8,
    event_type: []const u8,
    content_json: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{{\"room_id\":{f},\"type\":{f},\"content\":{s}}}",
        .{
            std.json.fmt(room_id, .{}),
            std.json.fmt(event_type, .{}),
            content_json,
        },
    );
}

fn buildMegolmEncryptedRoomContentJson(
    allocator: std.mem.Allocator,
    sender_key: []const u8,
    session_id: []const u8,
    ciphertext: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"sender_key\":{f},\"session_id\":{f},\"ciphertext\":{f}}}",
        .{
            std.json.fmt(sender_key, .{}),
            std.json.fmt(session_id, .{}),
            std.json.fmt(ciphertext, .{}),
        },
    );
}

fn buildMegolmEncryptedA2DContentJson(
    allocator: std.mem.Allocator,
    sender_key: []const u8,
    sender_device_id: []const u8,
    session_id: []const u8,
    ciphertext: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "{{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"sender_key\":{f},\"device_id\":{f},\"session_id\":{f},\"ciphertext\":{f}}}",
        .{
            std.json.fmt(sender_key, .{}),
            std.json.fmt(sender_device_id, .{}),
            std.json.fmt(session_id, .{}),
            std.json.fmt(ciphertext, .{}),
        },
    );
}

fn buildA2DVirtualRoomIDForSend(
    allocator: std.mem.Allocator,
    local_device_id: []const u8,
    target_device_id: []const u8,
    server_name: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(allocator, "!a2d_{s}_{s}:{s}", .{
        local_device_id,
        target_device_id,
        server_name,
    });
}

fn extractEd25519Key(keys_json: []const u8) ![]const u8 {
    const marker = "\"ed25519\":\"";
    const start = std.mem.indexOf(u8, keys_json, marker) orelse return KeyManagerError.MissingEd25519Key;
    const key_start = start + marker.len;
    const key_end = std.mem.indexOfPos(u8, keys_json, key_start, "\"") orelse return KeyManagerError.MissingEd25519Key;
    return keys_json[key_start..key_end];
}

const ParsedOlmCiphertext = struct {
    sender_key: []u8,
    body: []u8,
    msg_type: olm.MessageType,
};

fn parseOlmCiphertext(
    allocator: std.mem.Allocator,
    ciphertext_json: []const u8,
    recipient_identity_key: []const u8,
) !ParsedOlmCiphertext {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, ciphertext_json, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;

    const sender_key = try allocator.dupe(
        u8,
        (obj.get("sender_key") orelse return error.MissingSenderKey).string,
    );
    errdefer allocator.free(sender_key);

    const ciphertext_map = (obj.get("ciphertext") orelse return error.MissingCiphertext).object;
    const entry_value = ciphertext_map.get(recipient_identity_key) orelse return error.MissingCiphertext;
    const entry = entry_value.object;
    const body = try allocator.dupe(u8, (entry.get("body") orelse return error.MissingCiphertext).string);
    errdefer allocator.free(body);
    const msg_type_int = (entry.get("type") orelse return error.MissingType).integer;

    return .{
        .sender_key = sender_key,
        .body = body,
        .msg_type = switch (msg_type_int) {
            0 => .pre_key,
            1 => .message,
            else => return error.InvalidCiphertextType,
        },
    };
}

fn buildSignedDeviceKeysJson(
    allocator: std.mem.Allocator,
    account: olm.OlmAccount,
    user_id: []const u8,
    device_id: []const u8,
    identity_key: []const u8,
    signing_key: []const u8,
    existing_cross_signatures: []const CrossSigningSignature,
) ![]u8 {
    const unsigned = try std.fmt.allocPrint(
        allocator,
        "{{\"algorithms\":[\"m.olm.v1.curve25519-aes-sha2\",\"m.megolm.v1.aes-sha2\"]," ++
            "\"device_id\":{f}," ++
            "\"keys\":{{\"curve25519:{s}\":{f},\"ed25519:{s}\":{f}}}," ++
            "\"user_id\":{f}}}",
        .{
            std.json.fmt(device_id, .{}),
            device_id,
            std.json.fmt(identity_key, .{}),
            device_id,
            std.json.fmt(signing_key, .{}),
            std.json.fmt(user_id, .{}),
        },
    );
    defer allocator.free(unsigned);

    const signature = try account.sign(allocator, unsigned);
    defer allocator.free(signature);

    var rendered = std.array_list.Managed(u8).init(allocator);
    errdefer rendered.deinit();
    const writer = rendered.writer();

    try writer.print(
        "{{\"algorithms\":[\"m.olm.v1.curve25519-aes-sha2\",\"m.megolm.v1.aes-sha2\"]," ++
            "\"device_id\":{f}," ++
            "\"keys\":{{\"curve25519:{s}\":{f},\"ed25519:{s}\":{f}}}," ++
            "\"signatures\":{{{f}:{{\"ed25519:{s}\":{f}",
        .{
            std.json.fmt(device_id, .{}),
            device_id,
            std.json.fmt(identity_key, .{}),
            device_id,
            std.json.fmt(signing_key, .{}),
            std.json.fmt(user_id, .{}),
            device_id,
            std.json.fmt(signature, .{}),
        },
    );
    for (existing_cross_signatures) |entry| {
        try writer.writeByte(',');
        try writer.print("{f}:{f}", .{
            std.json.fmt(entry.key_id, .{}),
            std.json.fmt(entry.signature, .{}),
        });
    }
    try writer.print("}}}},\"user_id\":{f}}}", .{std.json.fmt(user_id, .{})});
    return rendered.toOwnedSlice();
}

fn buildSignedOneTimeKeysJson(
    allocator: std.mem.Allocator,
    account: olm.OlmAccount,
    user_id: []const u8,
    device_id: []const u8,
    raw_one_time_keys_json: []const u8,
) ![]u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, raw_one_time_keys_json, .{});
    defer parsed.deinit();

    const curve25519 = parsed.value.object.get("curve25519") orelse return KeyManagerError.MissingCurve25519Map;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    const writer = out.writer(allocator);

    try writer.writeByte('{');
    var it = curve25519.object.iterator();
    var first = true;
    while (it.next()) |entry| {
        if (!first) try writer.writeByte(',');
        first = false;

        const key_id = entry.key_ptr.*;
        const key_value = entry.value_ptr.*.string;
        const unsigned = try std.fmt.allocPrint(allocator, "{{\"key\":{f}}}", .{std.json.fmt(key_value, .{})});
        defer allocator.free(unsigned);
        const signature = try account.sign(allocator, unsigned);
        defer allocator.free(signature);

        try writer.print(
            "\"signed_curve25519:{s}\":{{\"key\":{f},\"signatures\":{{{f}:{{\"ed25519:{s}\":{f}}}}}}}",
            .{
                key_id,
                std.json.fmt(key_value, .{}),
                std.json.fmt(user_id, .{}),
                device_id,
                std.json.fmt(signature, .{}),
            },
        );
    }
    try writer.writeByte('}');
    return out.toOwnedSlice(allocator);
}

fn mockNoOpTransport(
    allocator: std.mem.Allocator,
    req: client_mod.HttpRequest,
) !client_mod.HttpResponse {
    _ = req;
    return .{
        .status = 200,
        .body = try allocator.dupe(u8, "{}"),
    };
}

fn mockFailIfCalledTransport(
    allocator: std.mem.Allocator,
    req: client_mod.HttpRequest,
) !client_mod.HttpResponse {
    _ = allocator;
    _ = req;
    return error.TransportShouldNotBeCalled;
}

const ScriptedTransportState = struct {
    allocator: std.mem.Allocator,
    whoami_user_id: ?[]const u8 = null,
    upload_calls: usize = 0,
    last_upload_body: ?[]u8 = null,
    keys_query_body: ?[]const u8 = null,

    fn deinit(self: *ScriptedTransportState) void {
        if (self.last_upload_body) |body| {
            self.allocator.free(body);
            self.last_upload_body = null;
        }
    }
};

var scripted_transport_state: ?*ScriptedTransportState = null;

fn scriptedTransport(
    allocator: std.mem.Allocator,
    req: client_mod.HttpRequest,
) !client_mod.HttpResponse {
    const state = scripted_transport_state orelse return error.TestTransportStateNotSet;

    if (std.mem.indexOf(u8, req.url, "/account/whoami") != null) {
        const user_id = state.whoami_user_id orelse return error.TestWhoamiUserIdNotSet;
        return .{
            .status = 200,
            .body = try std.fmt.allocPrint(allocator, "{{\"user_id\":\"{s}\"}}", .{user_id}),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/upload") != null) {
        state.upload_calls += 1;
        if (state.last_upload_body) |body| state.allocator.free(body);
        state.last_upload_body = if (req.body) |body|
            try state.allocator.dupe(u8, body)
        else
            try state.allocator.dupe(u8, "");
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{}"),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/keys/query") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, state.keys_query_body orelse "{\"device_keys\":{}}"),
        };
    }

    return error.UnexpectedRequest;
}

test "KeyManager.retryPendingA2D drains matching events in queue order" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        mockNoOpTransport,
    );
    defer client.deinit();

    var km = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "unseal.network");
    defer km.deinit();

    try km.pending_a2d.append(std.testing.allocator, .{
        .sender_key = try std.testing.allocator.dupe(u8, "KEY1"),
        .session_id = try std.testing.allocator.dupe(u8, "SID1"),
        .sender = try std.testing.allocator.dupe(u8, "@a:hs"),
        .sender_device = try std.testing.allocator.dupe(u8, "DEV1"),
        .content_json = try std.testing.allocator.dupe(u8, "{\"seq\":1}"),
    });
    try km.pending_a2d.append(std.testing.allocator, .{
        .sender_key = try std.testing.allocator.dupe(u8, "KEYX"),
        .session_id = try std.testing.allocator.dupe(u8, "SIDX"),
        .sender = try std.testing.allocator.dupe(u8, "@x:hs"),
        .sender_device = try std.testing.allocator.dupe(u8, "DEVX"),
        .content_json = try std.testing.allocator.dupe(u8, "{\"seq\":99}"),
    });
    try km.pending_a2d.append(std.testing.allocator, .{
        .sender_key = try std.testing.allocator.dupe(u8, "KEY1"),
        .session_id = try std.testing.allocator.dupe(u8, "SID1"),
        .sender = try std.testing.allocator.dupe(u8, "@a:hs"),
        .sender_device = try std.testing.allocator.dupe(u8, "DEV1"),
        .content_json = try std.testing.allocator.dupe(u8, "{\"seq\":2}"),
    });

    const drained = try km.retryPendingA2D("KEY1", "SID1");
    defer {
        for (drained) |event| event.deinit(std.testing.allocator);
        std.testing.allocator.free(drained);
    }

    try std.testing.expectEqual(@as(usize, 2), drained.len);
    try std.testing.expectEqualStrings("{\"seq\":1}", drained[0].content_json);
    try std.testing.expectEqualStrings("{\"seq\":2}", drained[1].content_json);
    try std.testing.expectEqual(@as(usize, 1), km.pending_a2d.items.len);
    try std.testing.expectEqualStrings("SIDX", km.pending_a2d.items[0].session_id);
}

test "KeyManager.queuePendingA2D uses key manager allocator ownership" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        mockNoOpTransport,
    );
    defer client.deinit();

    var km = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "unseal.network");
    defer km.deinit();

    try km.queuePendingA2D("KEY1", "SID1", "@a:hs", "DEV1", "{\"seq\":1}");

    try std.testing.expectEqual(@as(usize, 1), km.pending_a2d.items.len);
    try std.testing.expectEqualStrings("KEY1", km.pending_a2d.items[0].sender_key);
    try std.testing.expectEqualStrings("SID1", km.pending_a2d.items[0].session_id);
}

test "KeyManager.queuePendingA2D frees partial duplicates on out of memory" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        mockNoOpTransport,
    );
    defer client.deinit();

    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var km = try KeyManager.init(failing.allocator(), &store, &client, "MYDEV", "unseal.network");
    defer km.deinit();

    failing.fail_index = failing.alloc_index + 2;
    try std.testing.expectError(
        error.OutOfMemory,
        km.queuePendingA2D("KEY1", "SID1", "@a:hs", "DEV1", "{\"seq\":1}"),
    );
    try std.testing.expectEqual(@as(usize, 0), km.pending_a2d.items.len);
}

test "KeyManager.persistToStore and loadFromStore keep restored sessions clean" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        mockNoOpTransport,
    );
    defer client.deinit();

    var writer = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "unseal.network");
    defer writer.deinit();
    try writer.loadFromStore();

    const remote_account = try olm.OlmAccount.init(std.testing.allocator);
    defer remote_account.deinit(std.testing.allocator);
    try remote_account.generateOneTimeKeys(std.testing.allocator, 1);

    const remote_identity_keys = try remote_account.identityKeys(std.testing.allocator);
    defer std.testing.allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(std.testing.allocator);
    defer std.testing.allocator.free(remote_otk_keys);

    const sender_key = olm.extractCurve25519Key(remote_identity_keys);
    const one_time_key = olm.extractOneTimeKey(remote_otk_keys);
    const session = try olm.OlmSession.initOutbound(
        std.testing.allocator,
        writer.account.?,
        sender_key,
        one_time_key,
    );
    const expected_session_id = try session.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(expected_session_id);

    try writer.session_cache.put(sender_key, session);
    try writer.persistToStore();
    try std.testing.expect(!writer.session_cache.entries.items[0].dirty);

    var reader = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "unseal.network");
    defer reader.deinit();
    try reader.loadFromStore();

    const restored = reader.session_cache.getEntry(sender_key).?;
    try std.testing.expectEqualStrings(expected_session_id, restored.session_id);
    try std.testing.expect(!restored.dirty);
}

test "KeyManager.loadFromStore persists a fresh account on first boot" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        mockNoOpTransport,
    );
    defer client.deinit();

    var km = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "unseal.network");
    defer km.deinit();

    try km.loadFromStore();

    try std.testing.expect(km.account != null);
    const row = try store.loadOlmAccount(std.testing.allocator);
    try std.testing.expect(row != null);
    defer row.?.deinit(std.testing.allocator);
}

test "KeyManager imports a legacy sidecar account into store once" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const allocator = std.testing.allocator;
    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const pickle_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json.olm" });
    defer allocator.free(pickle_path);

    var legacy_account = try olm.OlmAccount.init(allocator);
    defer legacy_account.deinit(allocator);

    const legacy_pickle_key = "nullclaw-olm-pickle-key-v1";
    const pickled = try legacy_account.pickle(allocator, legacy_pickle_key);
    defer allocator.free(pickled);

    const file = try std_compat.fs.cwd().createFile(pickle_path, .{});
    defer file.close();
    try file.writeAll(pickled);

    var store = try store_mod.MatrixStore.open(allocator, ":memory:");
    defer store.close();

    var client = client_mod.MatrixClient.init(
        allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        mockNoOpTransport,
    );
    defer client.deinit();

    var km = try KeyManager.init(allocator, &store, &client, "MYDEV", "unseal.network");
    defer km.deinit();

    try std.testing.expect(try km.importLegacyOlmAccountIfPresent(pickle_path));
    try km.loadFromStore();

    try std.testing.expect(km.account != null);
    const row = try store.loadOlmAccount(allocator);
    try std.testing.expect(row != null);
    defer row.?.deinit(allocator);
}

test "KeyManager.loadFromStore recovers staged outbound Olm session after persist failure" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);

    var store = try store_mod.MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        mockNoOpTransport,
    );
    defer client.deinit();

    var writer = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "unseal.network");
    defer writer.deinit();
    try writer.loadFromStore();

    const remote_account = try olm.OlmAccount.init(std.testing.allocator);
    defer remote_account.deinit(std.testing.allocator);
    try remote_account.generateOneTimeKeys(std.testing.allocator, 1);

    const remote_identity_keys = try remote_account.identityKeys(std.testing.allocator);
    defer std.testing.allocator.free(remote_identity_keys);
    const remote_otk_keys = try remote_account.oneTimeKeys(std.testing.allocator);
    defer std.testing.allocator.free(remote_otk_keys);

    const sender_key = olm.extractCurve25519Key(remote_identity_keys);
    const one_time_key = olm.extractOneTimeKey(remote_otk_keys);
    const session = try olm.OlmSession.initOutbound(
        std.testing.allocator,
        writer.account.?,
        sender_key,
        one_time_key,
    );
    try writer.session_cache.put(sender_key, session);
    try writer.persistToStore();

    const entry = writer.session_cache.getEntry(sender_key).?;
    const ciphertext = try entry.session.encrypt(std.testing.allocator, "{\"type\":\"m.room_key\"}");
    defer std.testing.allocator.free(ciphertext.body);
    entry.dirty = true;

    const pickle_key = writer.derivePickleKey();
    const advanced_pickle = try entry.session.pickle(std.testing.allocator, &pickle_key);
    defer std.testing.allocator.free(advanced_pickle);

    // Regression: a successful outbound send must remain recoverable even if the
    // follow-up session persist fails before the primary olm_sessions row updates.
    store.test_hooks.fail_after_stage_pending_olm_session = true;
    try std.testing.expectError(error.TestInjectedPendingOlmPersistFailure, writer.persistToStore());
    store.test_hooks.fail_after_stage_pending_olm_session = false;

    var reader = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "unseal.network");
    defer reader.deinit();
    try reader.loadFromStore();

    const restored = reader.session_cache.getEntry(sender_key).?;
    const restored_pickle = try restored.session.pickle(std.testing.allocator, &pickle_key);
    defer std.testing.allocator.free(restored_pickle);

    try std.testing.expectEqualStrings(advanced_pickle, restored_pickle);
    try std.testing.expect(restored.dirty);
}

test "KeyManager.replenishOTK uploads signed device keys when count is low" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var transport_state = ScriptedTransportState{
        .allocator = std.testing.allocator,
        .whoami_user_id = "@me:hs",
        .keys_query_body =
        \\{"device_keys":{"@me:hs":{"MYDEV":{"user_id":"@me:hs","device_id":"MYDEV","keys":{"curve25519:MYDEV":"curve-self","ed25519:MYDEV":"sign-self"},"signatures":{"@me:hs":{"ed25519:MYDEV":"selfsig","ed25519:CROSS":"crosssig"}}}}}}
        ,
    };
    defer transport_state.deinit();
    scripted_transport_state = &transport_state;
    defer scripted_transport_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        scriptedTransport,
    );
    defer client.deinit();

    var km = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "hs");
    defer km.deinit();
    try km.loadFromStore();

    try km.replenishOTK(.{ .signed_curve25519 = OTK_REPLENISH_THRESHOLD - 1 });
    try std.testing.expectEqual(@as(usize, 1), transport_state.upload_calls);
    try std.testing.expect(transport_state.last_upload_body != null);

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, transport_state.last_upload_body.?, .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    try std.testing.expect(root.get("device_keys") != null);
    try std.testing.expect(root.get("one_time_keys") != null);
    try std.testing.expect(std.mem.indexOf(u8, transport_state.last_upload_body.?, "\"ed25519:CROSS\":\"crosssig\"") != null);
}

test "KeyManager.refreshDeviceKeysForUser marks cross signed device as verified from server response" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var transport_state = ScriptedTransportState{
        .allocator = std.testing.allocator,
        .keys_query_body =
        \\{"self_signing_keys":{"@alice:hs":{"user_id":"@alice:hs","usage":["self_signing"],"keys":{"ed25519:SELF_SIGNING":"self-signing-pub"}}},"device_keys":{"@alice:hs":{"ALICEDEV":{"user_id":"@alice:hs","device_id":"ALICEDEV","keys":{"curve25519:ALICEDEV":"curve-alice","ed25519:ALICEDEV":"sign-alice"},"signatures":{"@alice:hs":{"ed25519:ALICEDEV":"selfsig","ed25519:SELF_SIGNING":"crosssig"}}}}}}
        ,
    };
    defer transport_state.deinit();
    scripted_transport_state = &transport_state;
    defer scripted_transport_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        scriptedTransport,
    );
    defer client.deinit();

    var km = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "hs");
    defer km.deinit();
    try km.loadFromStore();

    try km.refreshDeviceKeysForUser(std.testing.allocator, "@alice:hs");
    const row = (try store.loadDeviceKey(std.testing.allocator, "@alice:hs", "ALICEDEV")).?;
    defer row.deinit(std.testing.allocator);
    try std.testing.expect(row.verified);
}

test "KeyManager.refreshDeviceKeysForUsers refreshes multiple users from one query" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var transport_state = ScriptedTransportState{
        .allocator = std.testing.allocator,
        .keys_query_body =
        \\{"device_keys":{"@alice:hs":{"ALICEDEV":{"user_id":"@alice:hs","device_id":"ALICEDEV","keys":{"curve25519:ALICEDEV":"curve-alice","ed25519:ALICEDEV":"sign-alice"}}},"@bob:hs":{"BOBDEV":{"user_id":"@bob:hs","device_id":"BOBDEV","keys":{"curve25519:BOBDEV":"curve-bob","ed25519:BOBDEV":"sign-bob"}}}}}
        ,
    };
    defer transport_state.deinit();
    scripted_transport_state = &transport_state;
    defer scripted_transport_state = null;

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        scriptedTransport,
    );
    defer client.deinit();

    var km = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "hs");
    defer km.deinit();
    try km.loadFromStore();

    try km.refreshDeviceKeysForUsers(std.testing.allocator, &.{ "@alice:hs", "@bob:hs" });

    const alice_row = (try store.loadDeviceKey(std.testing.allocator, "@alice:hs", "ALICEDEV")).?;
    defer alice_row.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("curve-alice", alice_row.identity_key);

    const bob_row = (try store.loadDeviceKey(std.testing.allocator, "@bob:hs", "BOBDEV")).?;
    defer bob_row.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("curve-bob", bob_row.identity_key);
}

test "KeyManager.replenishOTK no-ops when signed_curve25519 count is high enough" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        mockFailIfCalledTransport,
    );
    defer client.deinit();

    var km = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "hs");
    defer km.deinit();
    try km.loadFromStore();

    try km.replenishOTK(.{ .signed_curve25519 = OTK_REPLENISH_THRESHOLD });
}

test "KeyManager.storeMegolmInboundFromRoomKey saves A2D session and rejects mismatched room_id" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "tok",
        "MYDEV",
        mockNoOpTransport,
    );
    defer client.deinit();

    var km = try KeyManager.init(std.testing.allocator, &store, &client, "MYDEV", "unseal.network");
    defer km.deinit();
    try km.loadFromStore();

    const outbound = try megolm.MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);
    const session_key = try outbound.getSessionKey(std.testing.allocator);
    defer std.testing.allocator.free(session_key);
    const session_id = try outbound.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(session_id);

    const room_key_content = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"type\":\"m.room_key\",\"content\":{{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"room_id\":\"!a2d_MYDEV_OTHERDEV:unseal.network\",\"session_id\":\"{s}\",\"session_key\":\"{s}\",\"signing_key\":\"sender-ed25519\"}}}}",
        .{ session_id, session_key },
    );
    defer std.testing.allocator.free(room_key_content);

    const stored = try km.storeMegolmInboundFromRoomKey(
        std.testing.allocator,
        "OTHERDEV",
        "sender-curve",
        room_key_content,
    );
    defer stored.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("!a2d_MYDEV_OTHERDEV:unseal.network", stored.room_id);

    const row = (try store.loadMegolmInbound(std.testing.allocator, session_id)).?;
    defer row.deinit(std.testing.allocator);
    try std.testing.expect(row.is_a2d);
    try std.testing.expectEqualStrings("sender-ed25519", row.signing_key);

    const bad_content = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"type\":\"m.room_key\",\"content\":{{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"room_id\":\"!a2d_MYDEV_WRONG:unseal.network\",\"session_id\":\"{s}\",\"session_key\":\"{s}\"}}}}",
        .{ session_id, session_key },
    );
    defer std.testing.allocator.free(bad_content);

    try std.testing.expectError(
        error.RoomIdMismatch,
        km.storeMegolmInboundFromRoomKey(std.testing.allocator, "OTHERDEV", "sender-curve", bad_content),
    );
}

test "KeyManager.megolmDecryptRoomEvent decrypts stored inbound session" {
    var sender_store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer sender_store.close();
    var receiver_store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer receiver_store.close();

    var sender_client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "sender-token",
        "ALICEDEV",
        mockNoOpTransport,
    );
    defer sender_client.deinit();
    var receiver_client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "receiver-token",
        "BOBDEV",
        mockNoOpTransport,
    );
    defer receiver_client.deinit();

    var sender_km = try KeyManager.init(std.testing.allocator, &sender_store, &sender_client, "ALICEDEV", "hs");
    defer sender_km.deinit();
    try sender_km.loadFromStore();

    var receiver_km = try KeyManager.init(std.testing.allocator, &receiver_store, &receiver_client, "BOBDEV", "hs");
    defer receiver_km.deinit();
    try receiver_km.loadFromStore();

    const room_id = "!room:hs";
    const outbound = try megolm.MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);
    const session_key = try outbound.getSessionKey(std.testing.allocator);
    defer std.testing.allocator.free(session_key);
    const session_id = try outbound.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(session_id);

    const room_key_content = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"type\":\"m.room_key\",\"content\":{{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"room_id\":\"{s}\",\"session_id\":\"{s}\",\"session_key\":\"{s}\"}}}}",
        .{ room_id, session_id, session_key },
    );
    defer std.testing.allocator.free(room_key_content);

    const stored = try receiver_km.storeMegolmInboundFromRoomKey(
        std.testing.allocator,
        "ALICEDEV",
        sender_km.identity_key.?,
        room_key_content,
    );
    defer stored.deinit(std.testing.allocator);

    const plaintext = "{\"msgtype\":\"m.text\",\"body\":\"hello room\"}";
    const ciphertext = try outbound.encrypt(std.testing.allocator, plaintext);
    defer std.testing.allocator.free(ciphertext);

    const decrypted = (try receiver_km.megolmDecryptRoomEvent(
        std.testing.allocator,
        room_id,
        session_id,
        sender_km.identity_key.?,
        ciphertext,
    )).?;
    defer std.testing.allocator.free(decrypted);

    try std.testing.expectEqualStrings(plaintext, decrypted);
}

test "KeyManager.megolmDecryptA2D decrypts stored A2D session without sender device hint" {
    var sender_store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer sender_store.close();
    var receiver_store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer receiver_store.close();

    var sender_client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "sender-token",
        "ALICEDEV",
        mockNoOpTransport,
    );
    defer sender_client.deinit();
    var receiver_client = client_mod.MatrixClient.init(
        std.testing.allocator,
        "https://hs.example.com",
        "receiver-token",
        "BOBDEV",
        mockNoOpTransport,
    );
    defer receiver_client.deinit();

    var sender_km = try KeyManager.init(std.testing.allocator, &sender_store, &sender_client, "ALICEDEV", "hs");
    defer sender_km.deinit();
    try sender_km.loadFromStore();

    var receiver_km = try KeyManager.init(std.testing.allocator, &receiver_store, &receiver_client, "BOBDEV", "hs");
    defer receiver_km.deinit();
    try receiver_km.loadFromStore();

    const outbound = try megolm.MegolmOutboundSession.init(std.testing.allocator);
    defer outbound.deinit(std.testing.allocator);
    const session_key = try outbound.getSessionKey(std.testing.allocator);
    defer std.testing.allocator.free(session_key);
    const session_id = try outbound.getSessionId(std.testing.allocator);
    defer std.testing.allocator.free(session_id);

    const room_key_content = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"type\":\"m.room_key\",\"content\":{{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"room_id\":\"!a2d_BOBDEV_ALICEDEV:hs\",\"session_id\":\"{s}\",\"session_key\":\"{s}\"}}}}",
        .{ session_id, session_key },
    );
    defer std.testing.allocator.free(room_key_content);

    const stored = try receiver_km.storeMegolmInboundFromRoomKey(
        std.testing.allocator,
        "ALICEDEV",
        sender_km.identity_key.?,
        room_key_content,
    );
    defer stored.deinit(std.testing.allocator);

    const plaintext = "{\"msgtype\":\"task.execute\",\"content\":{\"prompt\":\"hello a2d\"}}";
    const ciphertext = try outbound.encrypt(std.testing.allocator, plaintext);
    defer std.testing.allocator.free(ciphertext);

    // Regression: cloud A2D payloads may omit device_id. Existing stored inbound
    // A2D sessions should still decrypt via session_id + sender_key.
    const decrypted = (try receiver_km.megolmDecryptA2D(
        std.testing.allocator,
        "",
        session_id,
        sender_km.identity_key.?,
        ciphertext,
    )).?;
    defer std.testing.allocator.free(decrypted);

    try std.testing.expectEqualStrings(plaintext, decrypted);
}
