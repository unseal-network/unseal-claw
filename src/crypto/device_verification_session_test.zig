const std = @import("std");
const msg_mod = @import("device_verification_messages.zig");
const session_mod = @import("device_verification_session.zig");

fn expectEmojiListsEqual(expected: []const []const u8, actual: []const []const u8) !void {
    try std.testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |expected_item, actual_item| {
        try std.testing.expectEqualStrings(expected_item, actual_item);
    }
}

fn emojiListsEqual(lhs: [][]const u8, rhs: [][]const u8) bool {
    if (lhs.len != rhs.len) return false;
    for (lhs, rhs) |lhs_item, rhs_item| {
        if (!std.mem.eql(u8, lhs_item, rhs_item)) return false;
    }
    return true;
}

fn expectSnapshot(
    session: session_mod.VerificationSession,
    expected_state: session_mod.SessionState,
    expected_role: ?session_mod.SessionRole,
    expected_transaction_id: ?[]const u8,
    expected_their_device_id: ?[]const u8,
) !void {
    try std.testing.expectEqual(expected_state, session.state);
    try std.testing.expectEqual(expected_role, session.role);

    if (expected_transaction_id) |value| {
        try std.testing.expect(session.transaction_id != null);
        try std.testing.expectEqualStrings(value, session.transaction_id.?);
    } else {
        try std.testing.expect(session.transaction_id == null);
    }

    if (expected_their_device_id) |value| {
        try std.testing.expect(session.their_device_id != null);
        try std.testing.expectEqualStrings(value, session.their_device_id.?);
    } else {
        try std.testing.expect(session.their_device_id == null);
    }
}

test "session starts idle with no negotiated role" {
    var session = session_mod.VerificationSession.init(
        std.testing.allocator,
        "@rayson:topsecret.network",
        "D5KJ3PGM4Q",
    );
    defer session.deinit();

    try std.testing.expectEqual(session_mod.SessionState.idle, session.state);
    try std.testing.expect(session.role == null);
    try std.testing.expect(session.transaction_id == null);
}

test "initiator role owns the transaction id for the full session" {
    var session = session_mod.VerificationSession.init(
        std.testing.allocator,
        "@rayson:topsecret.network",
        "D5KJ3PGM4Q",
    );
    defer session.deinit();

    try session.noteRequestSent("txn-init", "anpFGWJwjE");
    try session.noteReadyReceived("txn-init", "anpFGWJwjE");
    try session.noteStartSent("txn-init");

    try std.testing.expectEqual(session_mod.SessionRole.initiator, session.role.?);
    try std.testing.expectEqualStrings("txn-init", session.transaction_id.?);
}

test "device-id mismatch does not mutate the session" {
    var session = session_mod.VerificationSession.init(
        std.testing.allocator,
        "@rayson:topsecret.network",
        "D5KJ3PGM4Q",
    );
    defer session.deinit();

    try session.noteRequestSent("txn-init", "anpFGWJwjE");
    try expectSnapshot(session, .requested, .initiator, "txn-init", "anpFGWJwjE");

    try std.testing.expectError(
        error.DeviceIdMismatch,
        session.noteReadyReceived("txn-init", "other-device"),
    );

    try expectSnapshot(session, .requested, .initiator, "txn-init", "anpFGWJwjE");
}

test "ready received rejects mismatched transaction id" {
    var session = session_mod.VerificationSession.init(
        std.testing.allocator,
        "@rayson:topsecret.network",
        "D5KJ3PGM4Q",
    );
    defer session.deinit();

    try session.noteRequestSent("txn-init", "anpFGWJwjE");
    try std.testing.expectError(
        error.TransactionIdMismatch,
        session.noteReadyReceived("txn-other", "anpFGWJwjE"),
    );
}

test "invalid transition ordering returns explicit error" {
    var session = session_mod.VerificationSession.init(
        std.testing.allocator,
        "@rayson:topsecret.network",
        "D5KJ3PGM4Q",
    );
    defer session.deinit();

    try std.testing.expectError(
        error.InvalidTransition,
        session.noteReadyReceived("txn-init", "anpFGWJwjE"),
    );

    try session.noteRequestSent("txn-init", "anpFGWJwjE");
    try std.testing.expectError(error.InvalidTransition, session.noteStartSent("txn-init"));
    try std.testing.expectError(error.InvalidTransition, session.noteStartReceived("txn-init", "anpFGWJwjE"));

    try expectSnapshot(session, .requested, .initiator, "txn-init", "anpFGWJwjE");
}

test "start sent rejects mismatched transaction id" {
    var session = session_mod.VerificationSession.init(
        std.testing.allocator,
        "@rayson:topsecret.network",
        "D5KJ3PGM4Q",
    );
    defer session.deinit();

    try session.noteRequestSent("txn-init", "anpFGWJwjE");
    try session.noteReadyReceived("txn-init", "anpFGWJwjE");
    try std.testing.expectError(error.TransactionIdMismatch, session.noteStartSent("txn-other"));
    try expectSnapshot(session, .ready, .initiator, "txn-init", "anpFGWJwjE");
}

test "responder path accepts start and locks role before SAS exchange" {
    var session = session_mod.VerificationSession.init(
        std.testing.allocator,
        "@rayson:topsecret.network",
        "D5KJ3PGM4Q",
    );
    defer session.deinit();

    try session.noteStartReceived("txn-start", "anpFGWJwjE");

    try std.testing.expectEqual(session_mod.SessionRole.responder, session.role.?);
    try std.testing.expectEqual(session_mod.SessionState.started, session.state);
    try std.testing.expectEqualStrings("txn-start", session.transaction_id.?);
}

test "canonical start content preserves matrix field order" {
    const allocator = std.testing.allocator;
    const content = try msg_mod.buildCanonicalStartContent(allocator, .{
        .from_device = "D5KJ3PGM4Q",
        .transaction_id = "txn-init",
    });
    defer allocator.free(content);

    try std.testing.expectEqualStrings(
        "{\"from_device\":\"D5KJ3PGM4Q\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\",\"hkdf-hmac-sha256\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"decimal\",\"emoji\"],\"transaction_id\":\"txn-init\"}",
        content,
    );
}

test "commitment uses responder public key plus canonical start content" {
    const allocator = std.testing.allocator;
    const responder_pubkey_b64 = "responder-pubkey-b64";
    const canonical_start_content =
        "{\"from_device\":\"D5KJ3PGM4Q\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\",\"hkdf-hmac-sha256\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"decimal\",\"emoji\"],\"transaction_id\":\"txn-init\"}";

    const commitment = try msg_mod.calculateCommitment(allocator, responder_pubkey_b64, canonical_start_content);
    defer allocator.free(commitment);

    try std.testing.expectEqualStrings("iabghrKAjiKoUyogdRcCHUXN7uKiqaAtPr7aV5UqUPM", commitment);
}

test "same negotiated session inputs derive identical emoji for initiator and responder" {
    const allocator = std.testing.allocator;

    var initiator_input = try msg_mod.TestSasInput.init(allocator, .{
        .is_initiator = true,
        .our_user_id = "@rayson:topsecret.network",
        .our_device_id = "D5KJ3PGM4Q",
        .our_pubkey_b64 = "initiator-pubkey-b64",
        .their_user_id = "@rayson:topsecret.network",
        .their_device_id = "anpFGWJwjE",
        .their_pubkey_b64 = "responder-pubkey-b64",
        .transaction_id = "txn-init",
    });
    defer initiator_input.deinit();

    var responder_input = try msg_mod.TestSasInput.init(allocator, .{
        .is_initiator = false,
        .our_user_id = "@rayson:topsecret.network",
        .our_device_id = "anpFGWJwjE",
        .our_pubkey_b64 = "responder-pubkey-b64",
        .their_user_id = "@rayson:topsecret.network",
        .their_device_id = "D5KJ3PGM4Q",
        .their_pubkey_b64 = "initiator-pubkey-b64",
        .transaction_id = "txn-init",
    });
    defer responder_input.deinit();

    const initiator_emoji = try msg_mod.deriveEmojiForTest(allocator, initiator_input);
    defer msg_mod.freeEmojiList(allocator, initiator_emoji);

    const responder_emoji = try msg_mod.deriveEmojiForTest(allocator, responder_input);
    defer msg_mod.freeEmojiList(allocator, responder_emoji);

    const expected_emoji = [_][]const u8{
            "emoji_5",
            "emoji_57",
            "emoji_32",
            "emoji_62",
            "emoji_24",
            "emoji_15",
            "emoji_28",
    };
    try expectEmojiListsEqual(expected_emoji[0..], initiator_emoji);
    try expectEmojiListsEqual(initiator_emoji, responder_emoji);

    var changed_input = try msg_mod.TestSasInput.init(allocator, .{
        .is_initiator = true,
        .our_user_id = "@rayson:topsecret.network",
        .our_device_id = "D5KJ3PGM4Q",
        .our_pubkey_b64 = "initiator-pubkey-b64",
        .their_user_id = "@rayson:topsecret.network",
        .their_device_id = "anpFGWJwjE",
        .their_pubkey_b64 = "responder-pubkey-b64",
        .transaction_id = "txn-next",
    });
    defer changed_input.deinit();

    const changed_emoji = try msg_mod.deriveEmojiForTest(allocator, changed_input);
    defer msg_mod.freeEmojiList(allocator, changed_emoji);

    try std.testing.expect(!emojiListsEqual(initiator_emoji, changed_emoji));
}

test "responder selects supported parameters from element style start content" {
    const allocator = std.testing.allocator;
    const start_content =
        "{\"from_device\":\"anpFGWJwjE\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256\",\"hkdf-hmac-sha256.v2\",\"org.matrix.msc3783.hkdf-hmac-sha256\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"decimal\",\"emoji\"],\"transaction_id\":\"txn-init\"}";

    var params = try msg_mod.parseAndSelectStartParameters(allocator, start_content);
    defer params.deinit(allocator);

    try std.testing.expectEqualStrings("sha256", params.hash);
    try std.testing.expectEqualStrings("curve25519-hkdf-sha256", params.key_agreement_protocol);
    try std.testing.expectEqualStrings("hkdf-hmac-sha256.v2", params.message_authentication_code);
    try std.testing.expectEqualStrings("emoji", params.short_authentication_string);
}

test "unsupported macs return explicit error" {
    const allocator = std.testing.allocator;
    const start_content =
        "{\"from_device\":\"anpFGWJwjE\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"unsupported-mac\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"decimal\",\"emoji\"],\"transaction_id\":\"txn-init\"}";

    try std.testing.expectError(error.NoSupportedMac, msg_mod.parseAndSelectStartParameters(allocator, start_content));
}

test "empty arrays return explicit error" {
    const allocator = std.testing.allocator;
    const start_content =
        "{\"from_device\":\"anpFGWJwjE\",\"hashes\":[],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"decimal\",\"emoji\"],\"transaction_id\":\"txn-init\"}";

    try std.testing.expectError(error.EmptyArray, msg_mod.parseAndSelectStartParameters(allocator, start_content));
}

test "malformed json shape returns explicit error" {
    const allocator = std.testing.allocator;
    const start_content = "[]";

    try std.testing.expectError(error.InvalidJsonShape, msg_mod.parseAndSelectStartParameters(allocator, start_content));
}

test "non emoji sas falls back to first supported short authentication string" {
    const allocator = std.testing.allocator;
    const start_content =
        "{\"from_device\":\"anpFGWJwjE\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"decimal\"],\"transaction_id\":\"txn-init\"}";

    var params = try msg_mod.parseAndSelectStartParameters(allocator, start_content);
    defer params.deinit(allocator);

    try std.testing.expectEqualStrings("decimal", params.short_authentication_string);
}

test "unsupported short authentication strings return explicit error" {
    const allocator = std.testing.allocator;
    const start_content =
        "{\"from_device\":\"anpFGWJwjE\",\"hashes\":[\"sha256\"],\"key_agreement_protocols\":[\"curve25519-hkdf-sha256\"],\"message_authentication_codes\":[\"hkdf-hmac-sha256.v2\"],\"method\":\"m.sas.v1\",\"short_authentication_string\":[\"binary\"],\"transaction_id\":\"txn-init\"}";

    try std.testing.expectError(
        error.NoSupportedShortAuthenticationString,
        msg_mod.parseAndSelectStartParameters(allocator, start_content),
    );
}
