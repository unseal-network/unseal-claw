const std = @import("std");
const builtin = @import("builtin");

const build_options = if (builtin.is_test)
    struct {
        pub const version = "0.0.0-test";
    }
else
    @import("build_options");

pub const version = build_options.version;
pub const user_agent = std.fmt.comptimePrint("unseal/{s}", .{build_options.version});
pub const device_display_name = std.fmt.comptimePrint("unseal {s}", .{build_options.version});
