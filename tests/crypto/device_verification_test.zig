const std = @import("std");
const nullclaw = @import("nullclaw");
const device_verification = nullclaw.crypto.device_verification;

test "DeviceVerification init" {
    const dv = device_verification.DeviceVerification.init(
        std.testing.allocator,
        "https://example.com",
        "token123",
        "DEVICE123",
        "@user:example.com",
    );

    try std.testing.expectEqual(.check_status, dv.state);
    try std.testing.expectEqualStrings("https://example.com", dv.homeserver);
}

test "VerificationState transitions" {
    const state = device_verification.VerificationState.check_status;
    try std.testing.expectEqual(.check_status, state);
}
