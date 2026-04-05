//! Test suite root for tests directory

const std = @import("std");

// Import all test files
comptime {
    _ = @import("crypto/device_verification_test.zig");
}
