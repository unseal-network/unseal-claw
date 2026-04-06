const std = @import("std");

pub const SessionRole = enum {
    initiator,
    responder,
};

pub const SessionState = enum {
    idle,
    requested,
    ready,
    started,
    keys_exchanged,
    sas_confirmed_local,
    mac_exchanged,
    done,
    cancelled,
    failed,
};

pub const SessionError = error{
    OutOfMemory,
    TransactionIdMismatch,
    DeviceIdMismatch,
    InvalidRole,
    MissingTransactionId,
    MissingCanonicalStartContent,
    CanonicalStartContentMismatch,
    InvalidTransition,
};

pub const VerificationSession = struct {
    allocator: std.mem.Allocator,
    our_user_id: []const u8,
    our_device_id: []const u8,
    their_device_id: ?[]u8 = null,
    transaction_id: ?[]u8 = null,
    canonical_start_content: ?[]u8 = null,
    negotiated_mac_method: ?[]u8 = null,
    negotiated_short_auth_string: ?[]u8 = null,
    role: ?SessionRole = null,
    state: SessionState = .idle,

    pub fn init(allocator: std.mem.Allocator, our_user_id: []const u8, our_device_id: []const u8) VerificationSession {
        return .{
            .allocator = allocator,
            .our_user_id = our_user_id,
            .our_device_id = our_device_id,
        };
    }

    pub fn deinit(self: *VerificationSession) void {
        if (self.their_device_id) |value| self.allocator.free(value);
        if (self.transaction_id) |value| self.allocator.free(value);
        if (self.canonical_start_content) |value| self.allocator.free(value);
        if (self.negotiated_mac_method) |value| self.allocator.free(value);
        if (self.negotiated_short_auth_string) |value| self.allocator.free(value);
        self.their_device_id = null;
        self.transaction_id = null;
        self.canonical_start_content = null;
        self.negotiated_mac_method = null;
        self.negotiated_short_auth_string = null;
        self.role = null;
        self.state = .idle;
    }

    fn copyOwned(self: *VerificationSession, value: []const u8) SessionError![]u8 {
        return self.allocator.dupe(u8, value) catch error.OutOfMemory;
    }

    fn ensureTransactionId(self: *VerificationSession, transaction_id: []const u8) SessionError!void {
        const current = self.transaction_id orelse return SessionError.MissingTransactionId;
        if (!std.mem.eql(u8, current, transaction_id)) return SessionError.TransactionIdMismatch;
    }

    fn ensurePeerDevice(self: *VerificationSession, their_device_id: []const u8) SessionError!void {
        if (self.their_device_id) |current| {
            if (!std.mem.eql(u8, current, their_device_id)) return SessionError.DeviceIdMismatch;
        }
    }

    fn validateRequestSent(self: *VerificationSession, transaction_id: []const u8, their_device_id: []const u8) SessionError!void {
        if (self.state != .idle) return SessionError.InvalidTransition;
        try self.ensurePeerDevice(their_device_id);
        _ = transaction_id;
    }

    fn commitRequestSent(self: *VerificationSession, transaction_id: []const u8, their_device_id: []const u8) SessionError!void {
        const transaction_copy = try self.copyOwned(transaction_id);
        errdefer self.allocator.free(transaction_copy);

        const device_copy = try self.copyOwned(their_device_id);
        errdefer self.allocator.free(device_copy);

        self.transaction_id = transaction_copy;
        self.their_device_id = device_copy;
        self.role = .initiator;
        self.state = .requested;
    }

    fn validateStartReceived(self: *VerificationSession, transaction_id: []const u8, their_device_id: []const u8) SessionError!void {
        if (self.state != .idle) return SessionError.InvalidTransition;
        _ = transaction_id;
        _ = their_device_id;
    }

    fn commitStartReceived(self: *VerificationSession, transaction_id: []const u8, their_device_id: []const u8) SessionError!void {
        const transaction_copy = try self.copyOwned(transaction_id);
        errdefer self.allocator.free(transaction_copy);

        const device_copy = try self.copyOwned(their_device_id);
        errdefer self.allocator.free(device_copy);

        self.transaction_id = transaction_copy;
        self.their_device_id = device_copy;
        self.role = .responder;
        self.state = .started;
    }

    pub fn noteRequestSent(self: *VerificationSession, transaction_id: []const u8, their_device_id: []const u8) !void {
        try self.validateRequestSent(transaction_id, their_device_id);
        try self.commitRequestSent(transaction_id, their_device_id);
    }

    pub fn noteReadyReceived(self: *VerificationSession, transaction_id: []const u8, their_device_id: []const u8) !void {
        if (self.state != .requested) return SessionError.InvalidTransition;
        try self.ensureTransactionId(transaction_id);
        try self.ensurePeerDevice(their_device_id);
        if (self.role != .initiator) return SessionError.InvalidRole;
        self.state = .ready;
    }

    pub fn noteStartSent(self: *VerificationSession, transaction_id: []const u8) !void {
        if (self.state != .ready) return SessionError.InvalidTransition;
        if (self.role != .initiator) return SessionError.InvalidRole;
        try self.ensureTransactionId(transaction_id);
        self.state = .started;
    }

    pub fn noteStartReceived(self: *VerificationSession, transaction_id: []const u8, their_device_id: []const u8) !void {
        try self.validateStartReceived(transaction_id, their_device_id);
        try self.commitStartReceived(transaction_id, their_device_id);
    }

    pub fn noteCancelled(self: *VerificationSession, transaction_id: []const u8) !void {
        try self.ensureTransactionId(transaction_id);
        self.state = .cancelled;
    }

    pub fn noteFailed(self: *VerificationSession, transaction_id: []const u8) !void {
        try self.ensureTransactionId(transaction_id);
        self.state = .failed;
    }

    pub fn noteKeysExchanged(self: *VerificationSession, transaction_id: []const u8) !void {
        try self.ensureTransactionId(transaction_id);
        if (self.state != .started) return SessionError.InvalidTransition;
        self.state = .keys_exchanged;
    }

    pub fn noteSasConfirmedLocal(self: *VerificationSession, transaction_id: []const u8) !void {
        try self.ensureTransactionId(transaction_id);
        if (self.state != .keys_exchanged) return SessionError.InvalidTransition;
        self.state = .sas_confirmed_local;
    }

    pub fn noteMacExchanged(self: *VerificationSession, transaction_id: []const u8) !void {
        try self.ensureTransactionId(transaction_id);
        if (self.state != .sas_confirmed_local) return SessionError.InvalidTransition;
        self.state = .mac_exchanged;
    }

    pub fn noteDone(self: *VerificationSession, transaction_id: []const u8) !void {
        try self.ensureTransactionId(transaction_id);
        if (self.state != .mac_exchanged) return SessionError.InvalidTransition;
        self.state = .done;
    }

    pub fn captureCanonicalStartContent(self: *VerificationSession, transaction_id: []const u8, canonical_start_content: []const u8) !void {
        try self.ensureTransactionId(transaction_id);

        if (self.canonical_start_content) |current| {
            if (!std.mem.eql(u8, current, canonical_start_content)) return SessionError.CanonicalStartContentMismatch;
            return;
        }

        self.canonical_start_content = try self.copyOwned(canonical_start_content);
    }

    pub fn getTransactionId(self: *const VerificationSession) SessionError![]const u8 {
        return self.transaction_id orelse SessionError.MissingTransactionId;
    }

    pub fn getCanonicalStartContent(self: *const VerificationSession) SessionError![]const u8 {
        return self.canonical_start_content orelse SessionError.MissingCanonicalStartContent;
    }

    pub fn captureNegotiatedParameters(
        self: *VerificationSession,
        transaction_id: []const u8,
        mac_method: []const u8,
        short_authentication_string: []const u8,
    ) !void {
        try self.ensureTransactionId(transaction_id);

        if (self.negotiated_mac_method) |value| self.allocator.free(value);
        self.negotiated_mac_method = null;
        errdefer {
            if (self.negotiated_mac_method) |value| self.allocator.free(value);
            self.negotiated_mac_method = null;
        }

        if (self.negotiated_short_auth_string) |value| self.allocator.free(value);
        self.negotiated_short_auth_string = null;
        errdefer {
            if (self.negotiated_short_auth_string) |value| self.allocator.free(value);
            self.negotiated_short_auth_string = null;
        }

        self.negotiated_mac_method = try self.copyOwned(mac_method);
        self.negotiated_short_auth_string = try self.copyOwned(short_authentication_string);
    }

    pub fn getNegotiatedMacMethod(self: *const VerificationSession) SessionError![]const u8 {
        return self.negotiated_mac_method orelse SessionError.InvalidTransition;
    }

    pub fn getNegotiatedShortAuthenticationString(self: *const VerificationSession) SessionError![]const u8 {
        return self.negotiated_short_auth_string orelse SessionError.InvalidTransition;
    }
};

test "responder session keeps initiator transaction id for later events" {
    var session = VerificationSession.init(
        std.testing.allocator,
        "@user:example.com",
        "OUR_DEV",
    );
    defer session.deinit();

    try session.noteStartReceived("initiator-txn", "OTHER_DEV");
    try session.captureCanonicalStartContent(
        "initiator-txn",
        "{\"from_device\":\"OTHER_DEV\",\"transaction_id\":\"initiator-txn\"}",
    );

    try std.testing.expectEqual(SessionRole.responder, session.role.?);
    try std.testing.expectEqual(SessionState.started, session.state);
    try std.testing.expectEqualStrings("initiator-txn", try session.getTransactionId());
    try std.testing.expectEqualStrings(
        "{\"from_device\":\"OTHER_DEV\",\"transaction_id\":\"initiator-txn\"}",
        try session.getCanonicalStartContent(),
    );
}

test "canonical start content is captured once and reused" {
    var session = VerificationSession.init(
        std.testing.allocator,
        "@user:example.com",
        "OUR_DEV",
    );
    defer session.deinit();

    try session.noteRequestSent("txn-init", "OTHER_DEV");
    try session.noteReadyReceived("txn-init", "OTHER_DEV");
    try session.noteStartSent("txn-init");

    const canonical =
        "{\"from_device\":\"OUR_DEV\",\"hashes\":[\"sha256\"],\"short_authentication_string\":[\"decimal\",\"emoji\"],\"transaction_id\":\"txn-init\"}";
    try session.captureCanonicalStartContent("txn-init", canonical);
    try session.captureCanonicalStartContent("txn-init", canonical);

    try std.testing.expectEqualStrings(canonical, try session.getCanonicalStartContent());
    try std.testing.expectError(
        error.CanonicalStartContentMismatch,
        session.captureCanonicalStartContent(
            "txn-init",
            "{\"from_device\":\"OUR_DEV\",\"hashes\":[\"sha256\"],\"short_authentication_string\":[\"emoji\",\"decimal\"],\"transaction_id\":\"txn-init\"}",
        ),
    );
}

test "negotiated accept parameters are tracked for later sas and mac steps" {
    var session = VerificationSession.init(
        std.testing.allocator,
        "@user:example.com",
        "OUR_DEV",
    );
    defer session.deinit();

    try session.noteRequestSent("txn-init", "OTHER_DEV");
    try session.noteReadyReceived("txn-init", "OTHER_DEV");
    try session.noteStartSent("txn-init");
    try session.captureNegotiatedParameters("txn-init", "hkdf-hmac-sha256", "decimal");

    try std.testing.expectEqualStrings("hkdf-hmac-sha256", try session.getNegotiatedMacMethod());
    try std.testing.expectEqualStrings("decimal", try session.getNegotiatedShortAuthenticationString());
}

test "session can transition to cancelled and failed terminal states" {
    var session = VerificationSession.init(
        std.testing.allocator,
        "@user:example.com",
        "OUR_DEV",
    );
    defer session.deinit();

    try session.noteRequestSent("txn-init", "OTHER_DEV");
    try session.noteCancelled("txn-init");
    try std.testing.expectEqual(SessionState.cancelled, session.state);

    var failed_session = VerificationSession.init(
        std.testing.allocator,
        "@user:example.com",
        "OUR_DEV",
    );
    defer failed_session.deinit();

    try failed_session.noteStartReceived("txn-failed", "OTHER_DEV");
    try failed_session.noteFailed("txn-failed");
    try std.testing.expectEqual(SessionState.failed, failed_session.state);
}

test "session tracks key sas mac and done phases in order" {
    var session = VerificationSession.init(
        std.testing.allocator,
        "@user:example.com",
        "OUR_DEV",
    );
    defer session.deinit();

    try session.noteRequestSent("txn-init", "OTHER_DEV");
    try session.noteReadyReceived("txn-init", "OTHER_DEV");
    try session.noteStartSent("txn-init");
    try session.noteKeysExchanged("txn-init");
    try session.noteSasConfirmedLocal("txn-init");
    try session.noteMacExchanged("txn-init");
    try session.noteDone("txn-init");

    try std.testing.expectEqual(SessionState.done, session.state);
}
