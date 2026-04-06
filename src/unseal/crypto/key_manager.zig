const std = @import("std");
const client_mod = @import("../matrix/client.zig");
const store_mod = @import("../matrix/store.zig");
const megolm = @import("megolm.zig");
const olm = @import("olm.zig");
const sessions = @import("sessions.zig");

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
};

pub const OTK_REPLENISH_THRESHOLD: u32 = 20;
pub const OTK_REPLENISH_COUNT: usize = 50;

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
            const account = try olm.OlmAccount.init(self.allocator);
            errdefer account.deinit(self.allocator);

            const keys_json = try account.identityKeys(self.allocator);
            defer self.allocator.free(keys_json);

            const identity_key = try self.allocator.dupe(u8, olm.extractCurve25519Key(keys_json));
            errdefer self.allocator.free(identity_key);
            const signing_key = try self.allocator.dupe(u8, try extractEd25519Key(keys_json));
            errdefer self.allocator.free(signing_key);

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

        self.session_cache.deinit();
        self.session_cache = restored_cache;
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

            try self.store.replaceOlmSession(entry.session_id, entry.sender_key, pickled_session);
            entry.dirty = false;
        }
    }

    pub fn generateA2DVirtualRoomID(
        self: *KeyManager,
        allocator: std.mem.Allocator,
        sender_device_id: []const u8,
    ) ![]u8 {
        return std.fmt.allocPrint(allocator, "!a2d_{s}_{s}:{s}", .{
            sender_device_id,
            self.device_id,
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

        const device_keys_json = try buildSignedDeviceKeysJson(
            self.allocator,
            account,
            whoami.user_id,
            self.device_id,
            identity_key,
            signing_key,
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
        const room_id = try self.generateA2DVirtualRoomID(allocator, sender_device_id);
        defer allocator.free(room_id);

        const row = (try self.store.loadMegolmInbound(self.allocator, session_id)) orelse return null;
        defer row.deinit(self.allocator);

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

    return std.fmt.allocPrint(
        allocator,
        "{{\"algorithms\":[\"m.olm.v1.curve25519-aes-sha2\",\"m.megolm.v1.aes-sha2\"]," ++
            "\"device_id\":{f}," ++
            "\"keys\":{{\"curve25519:{s}\":{f},\"ed25519:{s}\":{f}}}," ++
            "\"signatures\":{{{f}:{{\"ed25519:{s}\":{f}}}}}," ++
            "\"user_id\":{f}}}",
        .{
            std.json.fmt(device_id, .{}),
            device_id,
            std.json.fmt(identity_key, .{}),
            device_id,
            std.json.fmt(signing_key, .{}),
            std.json.fmt(user_id, .{}),
            device_id,
            std.json.fmt(signature, .{}),
            std.json.fmt(user_id, .{}),
        },
    );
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
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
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

test "KeyManager.replenishOTK uploads signed device keys when count is low" {
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();

    var transport_state = ScriptedTransportState{
        .allocator = std.testing.allocator,
        .whoami_user_id = "@me:hs",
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
        "{{\"type\":\"m.room_key\",\"content\":{{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"room_id\":\"!a2d_OTHERDEV_MYDEV:unseal.network\",\"session_id\":\"{s}\",\"session_key\":\"{s}\",\"signing_key\":\"sender-ed25519\"}}}}",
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

    try std.testing.expectEqualStrings("!a2d_OTHERDEV_MYDEV:unseal.network", stored.room_id);

    const row = (try store.loadMegolmInbound(std.testing.allocator, session_id)).?;
    defer row.deinit(std.testing.allocator);
    try std.testing.expect(row.is_a2d);
    try std.testing.expectEqualStrings("sender-ed25519", row.signing_key);

    const bad_content = try std.fmt.allocPrint(
        std.testing.allocator,
        "{{\"type\":\"m.room_key\",\"content\":{{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"room_id\":\"!a2d_WRONG_MYDEV:unseal.network\",\"session_id\":\"{s}\",\"session_key\":\"{s}\"}}}}",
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
