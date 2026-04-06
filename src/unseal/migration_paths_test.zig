const std = @import("std");

const setup_mod = @import("setup.zig");
const verification_ui_mod = @import("verification_ui.zig");
const a2d_mod = @import("protocol/a2d.zig");
const d2d_mod = @import("protocol/d2d.zig");
const session_mod = @import("crypto/device_verification_session.zig");

test "unseal canonical migration paths compile and expose expected APIs" {
    const allocator = std.testing.allocator;

    const pickle_path = try setup_mod.olmPicklePath(allocator, "/tmp/credentials.json");
    defer allocator.free(pickle_path);
    try std.testing.expectEqualStrings("/tmp/credentials.json.olm", pickle_path);

    _ = @TypeOf(verification_ui_mod.displayVerificationMenu);

    const context_request = try a2d_mod.serializeContextRequest(allocator, "migration");
    defer allocator.free(context_request);
    try std.testing.expect(std.mem.indexOf(u8, context_request, "context.request") != null);

    var auth_request = d2d_mod.D2DAuthRequestContent{
        .request_id = try allocator.dupe(u8, "req-migrate"),
        .task_id = try allocator.dupe(u8, "task-migrate"),
        .capability = try allocator.dupe(u8, "shell.exec"),
        .payload_preview = null,
        .requested_at = 1234,
        .timeout_ms = 5000,
    };
    defer auth_request.deinit(allocator);

    const auth_request_json = try d2d_mod.serializeD2DAuthRequest(allocator, auth_request);
    defer allocator.free(auth_request_json);
    try std.testing.expect(std.mem.indexOf(u8, auth_request_json, "req-migrate") != null);

    var session = session_mod.VerificationSession.init(
        allocator,
        "@user:example.com",
        "OUR_DEVICE",
    );
    defer session.deinit();

    try session.noteRequestSent("txn-migrate", "OTHER_DEVICE");
    try std.testing.expectEqual(session_mod.SessionState.requested, session.state);
}
