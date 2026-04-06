const std = @import("std");

const setup_mod = @import("unseal/setup.zig");
const verification_ui_mod = @import("unseal/verification_ui.zig");
const device_verification_mod = @import("unseal/crypto/device_verification.zig");
const device_verification_messages_mod = @import("unseal/crypto/device_verification_messages.zig");
const device_verification_session_mod = @import("unseal/crypto/device_verification_session.zig");
const device_verification_session_test_mod = @import("unseal/crypto/device_verification_session_test.zig");
const device_verification_debug_mod = @import("unseal/crypto/device_verification_debug.zig");
const a2d_mod = @import("unseal/protocol/a2d.zig");
const d2d_mod = @import("unseal/protocol/d2d.zig");
const migration_paths_test_mod = @import("unseal/migration_paths_test.zig");

test {
    std.testing.refAllDecls(@This());
    _ = setup_mod;
    _ = verification_ui_mod;
    _ = device_verification_mod;
    _ = device_verification_messages_mod;
    _ = device_verification_session_mod;
    _ = device_verification_session_test_mod;
    _ = device_verification_debug_mod;
    _ = a2d_mod;
    _ = d2d_mod;
    _ = migration_paths_test_mod;
}
