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
        false,
    );

    try std.testing.expectEqual(.check_status, dv.state);
    try std.testing.expectEqualStrings("https://example.com", dv.homeserver);
}

test "DeviceVerification generateQRData returns properly formatted string" {
    var dv = device_verification.DeviceVerification.init(
        std.testing.allocator,
        "https://example.com",
        "token123",
        "DEVICE123",
        "@user:example.com",
        false,
    );

    const qr_data = try dv.generateQRData();
    defer std.testing.allocator.free(qr_data);

    // Verify QR data starts with MATRIX:VERIFICATION prefix
    try std.testing.expect(std.mem.startsWith(u8, qr_data, "MATRIX:VERIFICATION:"));

    // Verify the QR data contains expected components (user_id, device_id)
    try std.testing.expect(std.mem.indexOf(u8, qr_data, "@user:example.com") != null);
    try std.testing.expect(std.mem.indexOf(u8, qr_data, "DEVICE123") != null);
}
